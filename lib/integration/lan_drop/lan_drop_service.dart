import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../core/error/app_exception.dart';
import '../../core/logging/app_logger.dart';

/// Ошибка запуска или работы Instant LAN Drop (сообщение на русском).
class LanDropException implements Exception {
  const LanDropException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => message;
}

/// Ошибка доступности TLS для LAN Drop: HTTPS включён, но сертификат
/// отсутствует, истёк или не удалось построить безопасный контекст.
///
/// Загрузчик [LanDropTlsContextLoader] возвращает `null` только когда HTTPS
/// явно выключен; при включённом HTTPS он должен бросать это исключение
/// (или другое), чтобы сервис не переходил молча на HTTP.
class LanDropTlsUnavailableException implements Exception {
  const LanDropTlsUnavailableException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => message;
}

/// Метаданные файла, опубликованного в LAN Drop (без содержимого).
class LanDropFile {
  const LanDropFile({required this.name, required this.size});

  final String name;
  final int size;

  @override
  String toString() => name;
}

/// Сессия публикации файлов по локальной сети.
///
/// Доступ к файлам возможен только по секретному токену; после истечения TTL
/// или исчерпания лимита скачиваний ссылка перестаёт отдавать файлы.
class LanDropSession {
  LanDropSession._(
    this.id,
    this.token,
    this.title,
    List<LanDropFile> files,
    List<File> sources,
    this.createdAt,
    this.expiresAt,
    this.maxDownloads,
    List<String> urls,
    this.landingUrl,
    this._clock,
    this._onClose,
  ) : _files = List<LanDropFile>.unmodifiable(files),
      _sources = List<File>.unmodifiable(sources),
      urls = List<String>.unmodifiable(urls);

  /// Идентификатор сессии (не является секретом).
  final String id;

  /// Секретный токен ссылки (не менее 256 бит случайных данных).
  final String token;

  /// Заголовок сессии для landing-страницы и UI.
  final String title;
  final DateTime createdAt;
  final DateTime expiresAt;
  final int maxDownloads;

  /// Адреса скачивания `http(s)://<ip>:<port>/d/<token>`.
  final List<String> urls;

  /// Адрес landing-страницы со списком файлов `http(s)://<ip>:<port>/s/<token>`.
  final String landingUrl;

  final List<LanDropFile> _files;
  final List<File> _sources;
  final DateTime Function() _clock;
  final void Function(LanDropSession session) _onClose;

  int _downloads = 0;
  bool _closed = false;

  /// Опубликованные файлы (имена и размеры на момент публикации).
  List<LanDropFile> get files => _files;

  /// Сколько скачиваний уже выполнено (HEAD-запросы не учитываются).
  int get downloads => _downloads;

  /// Сессия отменена или сервер остановлен.
  bool get isClosed => _closed;

  /// Срок действия истёк (по часам сервиса).
  bool get isExpired => !_clock().isBefore(expiresAt);

  /// Лимит скачиваний исчерпан.
  bool get isExhausted => _downloads >= maxDownloads;

  /// Сколько скачиваний ещё доступно (не меньше нуля).
  int get remainingDownloads {
    final remaining = maxDownloads - _downloads;
    return remaining < 0 ? 0 : remaining;
  }

  /// Сессия ещё может отдавать файлы.
  bool get isActive => !_closed && !isExpired && !isExhausted;

  /// Строка для QR-кода: ссылка на файл или landing-страница для нескольких.
  String get qrPayload => _files.length > 1 ? landingUrl : urls.first;

  /// Закрывает сессию и удаляет её регистрацию на сервере.
  ///
  /// Повторный вызов безопасен.
  Future<void> cancel() {
    if (_closed) return Future<void>.value();
    _closed = true;
    _onClose(this);
    return Future<void>.value();
  }

  /// Синоним [cancel] для освобождения ресурсов сессии.
  Future<void> dispose() => cancel();

  bool _consumeDownload() {
    if (_closed || isExpired || isExhausted) return false;
    _downloads++;
    return true;
  }

  void _markClosed() {
    _closed = true;
  }
}

/// Загрузчик TLS-контекста для LAN Drop.
///
/// Возвращает `null` только когда HTTPS явно выключен в настройках.
/// Если HTTPS включён, но сертификат отсутствует/истёк/не читается,
/// загрузчик обязан бросить [LanDropTlsUnavailableException] (или другое
/// исключение): сервис вернёт явную ошибку и не откатится на HTTP.
typedef LanDropTlsContextLoader = Future<SecurityContext?> Function();

/// Локальный одноразовый сервер для Instant LAN Drop (HTTP или HTTPS).
///
/// Сервер поднимается лениво при первом [shareFiles], слушает LAN-интерфейс
/// (по умолчанию `0.0.0.0`) и отдаёт только файлы зарегистрированных сессий
/// по секретному токену. Внешние сети и облака не используются. Если задан
/// [tlsContextLoader] и он вернул контекст, сервер работает по HTTPS (тот же
/// самоподписанный сертификат, что и локальный API). Если HTTPS включён, но
/// контекст недоступен/истёк (загрузчик бросил ошибку или [tlsRequired] и
/// загрузчик вернул `null`), [shareFiles] выбрасывает [LanDropException] и не
/// откатывается молча на HTTP.
class LanDropService {
  LanDropService({
    this.port = 0,
    InternetAddress? bindAddress,
    this.defaultTtl = const Duration(minutes: 10),
    this.defaultMaxDownloads = 1,
    this.tlsContextLoader,
    this.tlsRequired = false,
    DateTime Function()? clock,
  }) : bindAddress = bindAddress ?? InternetAddress.anyIPv4,
       _clock = clock ?? DateTime.now;

  static const String _logTag = 'LanDrop';
  static const Duration _expiredRetention = Duration(minutes: 5);

  /// Настроенный порт (`0` — эфемерный порт ОС).
  final int port;

  /// Адрес прослушивания (по умолчанию все IPv4-интерфейсы).
  final InternetAddress bindAddress;
  final Duration defaultTtl;
  final int defaultMaxDownloads;
  final LanDropTlsContextLoader? tlsContextLoader;

  /// Требовать HTTPS: если контекст недоступен (загрузчик не задан, вернул
  /// `null` или бросил ошибку), [shareFiles] завершается [LanDropException]
  /// без молчаливого перехода на HTTP.
  final bool tlsRequired;
  final DateTime Function() _clock;

  HttpServer? _server;
  StreamSubscription<HttpRequest>? _serverSubscription;
  Future<HttpServer>? _startFuture;
  int _epoch = 0;
  bool _serverUsesTls = false;
  bool _tlsDirty = false;
  final Map<String, LanDropSession> _sessions = <String, LanDropSession>{};
  final Map<String, Timer> _cleanupTimers = <String, Timer>{};
  final Random _random = Random.secure();

  /// Запущен ли сейчас HTTP-сервер.
  bool get isRunning => _server != null;

  /// Фактический порт прослушивания (после запуска).
  int? get boundPort => _server?.port;

  /// Работает ли текущий сервер LAN Drop по HTTPS.
  bool get isTls => _serverUsesTls;

  /// Помечает TLS-конфигурацию изменённой: следующий [shareFiles] перезапустит
  /// сервер с актуальным сертификатом (например, после включения HTTPS API или
  /// перегенерации сертификата).
  void invalidateTls() {
    _tlsDirty = true;
  }

  /// Активные и недавно истёкшие сессии.
  List<LanDropSession> get sessions =>
      List<LanDropSession>.unmodifiable(_sessions.values);

  /// Публикует файлы для передачи по локальной сети.
  ///
  /// Для одного файла ссылка [`LanDropSession.urls`] ведёт сразу к скачиванию,
  /// для нескольких — `GET /d/<token>` и [`LanDropSession.landingUrl`] отдают
  /// landing-страницу со списком ссылок `/d/<token>/<index>`.
  Future<LanDropSession> shareFiles(
    List<File> files, {
    String? title,
    Duration? ttl,
    int? maxDownloads,
  }) async {
    if (files.isEmpty) {
      throw const LanDropException('Не выбрано ни одного файла для отправки.');
    }
    final effectiveTtl = ttl ?? defaultTtl;
    if (effectiveTtl <= Duration.zero) {
      throw const LanDropException(
        'Срок действия ссылки должен быть больше нуля.',
      );
    }
    final requestedLimit = maxDownloads ?? defaultMaxDownloads;
    if (requestedLimit < 1) {
      throw const LanDropException(
        'Лимит скачиваний должен быть не меньше одного.',
      );
    }
    _pruneSessions();

    final fileInfos = <LanDropFile>[];
    final sources = <File>[];
    for (final file in files) {
      final name = p.basename(file.path);
      final type = await FileSystemEntity.type(file.path, followLinks: true);
      if (type == FileSystemEntityType.notFound) {
        throw LanDropException('Файл не найден: $name');
      }
      if (type == FileSystemEntityType.directory) {
        throw LanDropException('Нельзя отправить каталог: $name');
      }
      if (type != FileSystemEntityType.file) {
        throw LanDropException('Файл недоступен для отправки: $name');
      }
      final int size;
      try {
        size = await file.length();
      } on FileSystemException catch (error) {
        throw LanDropException(
          'Не удалось прочитать файл $name: ${error.message}',
          cause: error,
        );
      }
      if (size <= 0) {
        throw LanDropException('Файл пуст: $name');
      }
      fileInfos.add(LanDropFile(name: name, size: size));
      sources.add(file);
    }
    // Для набора файлов каждый файл скачивается отдельной ссылкой; если лимит
    // не задан явно, он не должен быть меньше числа файлов.
    final limit =
        maxDownloads ??
        (defaultMaxDownloads < fileInfos.length
            ? fileInfos.length
            : defaultMaxDownloads);

    final server = await _ensureStarted();
    if (!identical(_server, server)) {
      throw const LanDropException('Сервер LAN Drop остановлен.');
    }
    final hosts = await _resolveHosts();
    final actualPort = server.port;
    final scheme = _serverUsesTls ? 'https' : 'http';
    final token = _generateToken(32);
    final id = _generateToken(12);
    final createdAt = _clock();
    final expiresAt = createdAt.add(effectiveTtl);
    final resolvedTitle = title != null && title.trim().isNotEmpty
        ? title.trim()
        : (fileInfos.length == 1
              ? fileInfos.first.name
              : 'Файлы OmniForge (${fileInfos.length})');
    final urls = <String>[
      for (final host in hosts) '$scheme://$host:$actualPort/d/$token',
    ];
    final landingUrl = '$scheme://${hosts.first}:$actualPort/s/$token';

    final session = LanDropSession._(
      id,
      token,
      resolvedTitle,
      fileInfos,
      sources,
      createdAt,
      expiresAt,
      limit,
      urls,
      landingUrl,
      _clock,
      _removeSession,
    );
    _sessions[token] = session;
    _cleanupTimers[token] = Timer(effectiveTtl + _expiredRetention, () {
      _cleanupTimers.remove(token);
      final current = _sessions[token];
      if (current != null && current.isExpired) {
        _sessions.remove(token);
        current._markClosed();
      }
    });
    return session;
  }

  /// Останавливает HTTP-сервер и закрывает все сессии.
  ///
  /// После [stop] сервис можно использовать снова: следующий [shareFiles]
  /// лениво поднимет сервер заново.
  Future<void> stop() async {
    _epoch++;
    final pendingStart = _startFuture;
    if (pendingStart != null) {
      try {
        await pendingStart;
      } on Object {
        // Запуск уже отменён/не удался — ниже всё равно чистим состояние.
      }
    }
    try {
      await _serverSubscription?.cancel();
    } on Object catch (error) {
      AppLogger.debug(_logTag, 'Отмена подписки сервера: ${error.runtimeType}');
    }
    _serverSubscription = null;
    final server = _server;
    _server = null;
    _serverUsesTls = false;
    for (final timer in _cleanupTimers.values) {
      timer.cancel();
    }
    _cleanupTimers.clear();
    final active = _sessions.values.toList(growable: false);
    _sessions.clear();
    for (final session in active) {
      session._markClosed();
    }
    if (server != null) {
      try {
        await server.close(force: true);
      } on Object catch (error) {
        AppLogger.debug(
          _logTag,
          'Закрытие сервера LAN Drop: ${error.runtimeType}',
        );
      }
      AppLogger.info(_logTag, 'Сервер LAN Drop остановлен');
    }
  }

  /// Останавливает сервер и закрывает все сессии (синоним [stop]).
  ///
  /// Повторный вызов безопасен; следующий [shareFiles] снова поднимет сервер.
  Future<void> dispose() => stop();

  void _removeSession(LanDropSession session) {
    final existing = _sessions[session.token];
    if (identical(existing, session)) {
      _sessions.remove(session.token);
    }
    _cleanupTimers.remove(session.token)?.cancel();
  }

  void _pruneSessions() {
    final now = _clock();
    final obsolete = <String>[];
    for (final entry in _sessions.entries) {
      final session = entry.value;
      if (session.isClosed ||
          !now.isBefore(session.expiresAt.add(_expiredRetention))) {
        obsolete.add(entry.key);
      }
    }
    for (final token in obsolete) {
      final removed = _sessions.remove(token);
      removed?._markClosed();
      _cleanupTimers.remove(token)?.cancel();
    }
  }

  Future<SecurityContext?> _resolveTlsContext() async {
    final loader = tlsContextLoader;
    if (loader == null) {
      if (tlsRequired) {
        throw const LanDropException(
          'HTTPS для LAN Drop включён, но загрузчик TLS-сертификата не '
          'настроен. Укажите действующий сертификат или отключите HTTPS; '
          'переход на HTTP без шифрования не выполняется.',
        );
      }
      return null;
    }
    final SecurityContext? context;
    try {
      context = await loader();
    } on LanDropTlsUnavailableException catch (error) {
      throw LanDropException(error.message, cause: error);
    } on LanDropException {
      rethrow;
    } on Object catch (error) {
      AppLogger.warn(
        _logTag,
        'Не удалось загрузить TLS-контекст LAN Drop: ${error.runtimeType}',
      );
      throw LanDropException(
        'Не удалось подготовить HTTPS для LAN Drop: '
        '${_describeTlsError(error)}. Проверьте сертификат в настройках '
        'HTTPS или отключите HTTPS; переход на HTTP без шифрования не '
        'выполняется.',
        cause: error,
      );
    }
    if (context == null && tlsRequired) {
      throw const LanDropException(
        'HTTPS для LAN Drop включён, но TLS-сертификат недоступен или истёк. '
        'Обновите сертификат в настройках HTTPS или отключите HTTPS; '
        'переход на HTTP без шифрования не выполняется.',
      );
    }
    return context;
  }

  String _describeTlsError(Object error) {
    if (error is LanDropTlsUnavailableException) return error.message;
    if (error is AppException) return error.message;
    final text = '$error'.trim();
    return text.isEmpty ? error.runtimeType.toString() : text;
  }

  Future<HttpServer> _ensureStarted() async {
    final tlsContext = await _resolveTlsContext();
    final existing = _server;
    if (existing != null) {
      if (!_tlsDirty && _serverUsesTls == (tlsContext != null)) {
        return existing;
      }
      await stop();
    }
    _tlsDirty = false;
    final pending = _startFuture;
    if (pending != null) return pending;
    final future = _startServer(tlsContext);
    _startFuture = future;
    try {
      return await future;
    } finally {
      if (identical(_startFuture, future)) {
        _startFuture = null;
      }
    }
  }

  Future<HttpServer> _startServer(SecurityContext? tlsContext) async {
    if (tlsRequired && tlsContext == null) {
      throw const LanDropException(
        'HTTPS для LAN Drop включён, но TLS-контекст недоступен; '
        'переход на HTTP без шифрования не выполняется.',
      );
    }
    final epoch = _epoch;
    final HttpServer server;
    try {
      if (tlsContext != null) {
        server = await HttpServer.bindSecure(bindAddress, port, tlsContext);
      } else {
        server = await HttpServer.bind(bindAddress, port);
      }
    } on SocketException catch (error) {
      throw LanDropException(
        'Не удалось запустить локальный сервер LAN Drop: '
        '${error.osError?.message ?? error.message}',
        cause: error,
      );
    } on Object catch (error) {
      throw LanDropException(
        'Не удалось запустить локальный сервер LAN Drop: $error',
        cause: error,
      );
    }
    if (epoch != _epoch) {
      try {
        await server.close(force: true);
      } on Object {
        // Сервер остановлен во время bind — закрываем безшумно.
      }
      throw const LanDropException('Сервер LAN Drop остановлен.');
    }
    _server = server;
    _serverUsesTls = tlsContext != null;
    _serverSubscription = server.listen(
      _onRequest,
      onError: (Object error) {
        AppLogger.debug(
          _logTag,
          'Ошибка сервера LAN Drop: ${error.runtimeType}',
        );
      },
    );
    AppLogger.info(
      _logTag,
      'Сервер LAN Drop запущен на порту ${server.port} '
      '(${tlsContext != null ? 'HTTPS' : 'HTTP'})',
    );
    return server;
  }

  String _generateToken(int byteLength) {
    final bytes = Uint8List(byteLength);
    for (var i = 0; i < byteLength; i++) {
      bytes[i] = _random.nextInt(256);
    }
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  Future<List<String>> _resolveHosts() async {
    if (bindAddress.isLoopback) {
      return <String>['127.0.0.1'];
    }
    final address = bindAddress.address;
    if (address != InternetAddress.anyIPv4.address && address != '::') {
      return <String>[address];
    }
    final hosts = <String>[];
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final interface in interfaces) {
        for (final addr in interface.addresses) {
          if (addr.isLoopback) continue;
          final value = addr.address;
          if (value.isEmpty || hosts.contains(value)) continue;
          hosts.add(value);
        }
      }
    } on Object catch (error) {
      AppLogger.debug(
        _logTag,
        'Список сетевых интерфейсов недоступен: ${error.runtimeType}',
      );
    }
    if (hosts.isEmpty) {
      return <String>['127.0.0.1'];
    }
    hosts.sort(
      (a, b) => _lanAddressPriority(a).compareTo(_lanAddressPriority(b)),
    );
    return hosts;
  }

  int _lanAddressPriority(String address) {
    final parts = address.split('.');
    if (parts.length != 4) return 3;
    final first = int.tryParse(parts[0]);
    final second = int.tryParse(parts[1]);
    if (first == null) return 3;
    if (first == 192 && second == 168) return 0;
    if (first == 10) return 1;
    if (first == 172 && second != null && second >= 16 && second <= 31) {
      return 2;
    }
    return 3;
  }

  void _onRequest(HttpRequest request) {
    unawaited(_handleRequest(request));
  }

  Future<void> _handleRequest(HttpRequest request) async {
    try {
      await _dispatch(request);
    } on Object catch (error) {
      AppLogger.warn(
        _logTag,
        'Ошибка обработки запроса LAN Drop: ${error.runtimeType}',
      );
      try {
        await _sendText(
          request,
          HttpStatus.internalServerError,
          'Внутренняя ошибка сервера LAN Drop.',
        );
      } on Object catch (closeError) {
        AppLogger.debug(
          _logTag,
          'Не удалось закрыть ответ: ${closeError.runtimeType}',
        );
      }
    }
  }

  Future<void> _dispatch(HttpRequest request) async {
    final method = request.method.toUpperCase();
    final isHead = method == 'HEAD';
    if (method != 'GET' && !isHead) {
      await _sendText(
        request,
        HttpStatus.methodNotAllowed,
        'Метод не поддерживается.',
        extraHeaders: const <String, String>{
          HttpHeaders.allowHeader: 'GET, HEAD',
        },
      );
      return;
    }
    final segments = request.uri.pathSegments;
    if (segments.length == 2 && segments[0] == 'd') {
      await _handleDownload(request, segments[1], null, head: isHead);
      return;
    }
    if (segments.length == 3 && segments[0] == 'd') {
      final index = int.tryParse(segments[2]);
      if (index == null || index < 0) {
        await _sendText(
          request,
          HttpStatus.notFound,
          'Файл не найден.',
          head: isHead,
        );
        return;
      }
      await _handleDownload(request, segments[1], index, head: isHead);
      return;
    }
    if (segments.length == 2 && segments[0] == 's') {
      await _handleLanding(request, segments[1], head: isHead);
      return;
    }
    await _sendText(
      request,
      HttpStatus.notFound,
      'Страница не найдена.',
      head: isHead,
    );
  }

  Future<void> _handleLanding(
    HttpRequest request,
    String token, {
    required bool head,
  }) async {
    final session = _findSession(token);
    if (session == null || session.isClosed) {
      await _sendText(
        request,
        HttpStatus.notFound,
        'Ссылка не найдена или уже недействительна.',
        head: head,
      );
      return;
    }
    if (session.isExpired) {
      await _sendText(
        request,
        HttpStatus.gone,
        'Срок действия ссылки истёк.',
        head: head,
      );
      return;
    }
    await _sendLandingHtml(request, session, head: head);
  }

  Future<void> _handleDownload(
    HttpRequest request,
    String token,
    int? index, {
    required bool head,
  }) async {
    final session = _findSession(token);
    if (session == null || session.isClosed) {
      await _sendText(
        request,
        HttpStatus.notFound,
        'Ссылка не найдена или уже недействительна.',
        head: head,
      );
      return;
    }
    if (session.isExpired) {
      await _sendText(
        request,
        HttpStatus.gone,
        'Срок действия ссылки истёк.',
        head: head,
      );
      return;
    }
    final total = session._sources.length;
    if (total > 1 && index == null) {
      await _sendLandingHtml(request, session, head: head);
      return;
    }
    final fileIndex = index ?? 0;
    if (fileIndex < 0 || fileIndex >= total) {
      await _sendText(
        request,
        HttpStatus.notFound,
        'Файл не найден.',
        head: head,
      );
      return;
    }
    if (session.isExhausted) {
      await _sendText(
        request,
        HttpStatus.gone,
        'Лимит скачиваний по ссылке исчерпан.',
        head: head,
      );
      return;
    }
    final source = session._sources[fileIndex];
    final info = session._files[fileIndex];
    final int size;
    try {
      final type = await FileSystemEntity.type(source.path, followLinks: true);
      if (type != FileSystemEntityType.file) {
        await _sendText(
          request,
          HttpStatus.gone,
          'Файл больше недоступен для отправки.',
          head: head,
        );
        return;
      }
      size = await source.length();
    } on FileSystemException catch (error) {
      AppLogger.warn(_logTag, 'Файл LAN Drop недоступен: ${error.runtimeType}');
      await _sendText(
        request,
        HttpStatus.gone,
        'Файл больше недоступен для отправки.',
        head: head,
      );
      return;
    }
    final mime = _mimeTypeFor(info.name);
    final disposition = _contentDisposition(info.name);
    if (head) {
      final response = request.response;
      response.statusCode = HttpStatus.ok;
      _applyCommonHeaders(response);
      response.headers.set(HttpHeaders.contentTypeHeader, mime);
      response.headers.set('content-disposition', disposition);
      response.contentLength = size;
      await response.close();
      return;
    }
    if (!session._consumeDownload()) {
      await _sendText(
        request,
        HttpStatus.gone,
        'Лимит скачиваний по ссылке исчерпан.',
      );
      return;
    }
    final response = request.response;
    response.statusCode = HttpStatus.ok;
    _applyCommonHeaders(response);
    response.headers.set(HttpHeaders.contentTypeHeader, mime);
    response.headers.set('content-disposition', disposition);
    response.contentLength = size;
    try {
      await response.addStream(source.openRead());
      await response.close();
    } on Object catch (error) {
      AppLogger.debug(_logTag, 'Передача файла прервана: ${error.runtimeType}');
      try {
        await response.close();
      } on Object catch (closeError) {
        AppLogger.debug(
          _logTag,
          'Не удалось закрыть ответ: ${closeError.runtimeType}',
        );
      }
    }
  }

  Future<void> _sendLandingHtml(
    HttpRequest request,
    LanDropSession session, {
    required bool head,
  }) async {
    final html = _buildLandingHtml(session);
    final response = request.response;
    response.statusCode = HttpStatus.ok;
    _applyCommonHeaders(response);
    response.headers.set(
      HttpHeaders.contentTypeHeader,
      'text/html; charset=utf-8',
    );
    response.headers.set(
      'Content-Security-Policy',
      "default-src 'none'; style-src 'unsafe-inline'",
    );
    if (head) {
      await response.close();
      return;
    }
    final bytes = utf8.encode(html);
    response.contentLength = bytes.length;
    response.add(bytes);
    await response.close();
  }

  Future<void> _sendText(
    HttpRequest request,
    int status,
    String message, {
    bool head = false,
    Map<String, String> extraHeaders = const <String, String>{},
  }) async {
    final response = request.response;
    response.statusCode = status;
    _applyCommonHeaders(response);
    response.headers.set(
      HttpHeaders.contentTypeHeader,
      'text/plain; charset=utf-8',
    );
    extraHeaders.forEach(response.headers.set);
    if (head) {
      await response.close();
      return;
    }
    final bytes = utf8.encode(message);
    response.contentLength = bytes.length;
    response.add(bytes);
    await response.close();
  }

  void _applyCommonHeaders(HttpResponse response) {
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    response.headers.set('X-Content-Type-Options', 'nosniff');
    response.headers.set('Referrer-Policy', 'no-referrer');
  }

  LanDropSession? _findSession(String token) {
    LanDropSession? found;
    for (final session in _sessions.values) {
      if (_constantTimeEquals(session.token, token)) {
        found = session;
      }
    }
    return found;
  }

  bool _constantTimeEquals(String a, String b) {
    final aUnits = a.codeUnits;
    final bUnits = b.codeUnits;
    final maxLength = aUnits.length > bUnits.length
        ? aUnits.length
        : bUnits.length;
    var diff = aUnits.length ^ bUnits.length;
    for (var i = 0; i < maxLength; i++) {
      final ca = i < aUnits.length ? aUnits[i] : 0;
      final cb = i < bUnits.length ? bUnits[i] : 0;
      diff |= ca ^ cb;
    }
    return diff == 0;
  }

  String _buildLandingHtml(LanDropSession session) {
    final escapedTitle = _escapeHtml(session.title);
    final buffer = StringBuffer()
      ..write('<!DOCTYPE html>\n<html lang="ru">\n<head>\n')
      ..write('<meta charset="utf-8">\n')
      ..write(
        '<meta name="viewport" '
        'content="width=device-width, initial-scale=1">\n',
      )
      ..write('<title>OmniForge — $escapedTitle</title>\n')
      ..write(
        '<style>body{font-family:system-ui,sans-serif;margin:24px;'
        'max-width:720px}a{display:block;padding:10px 0;font-size:18px}'
        'li{margin:8px 0}</style>\n',
      )
      ..write('</head>\n<body>\n<h1>$escapedTitle</h1>\n');
    if (session._files.length == 1) {
      final file = session._files.first;
      buffer.write(
        '<p><a href="/d/${session.token}">${_escapeHtml(file.name)}</a> '
        '(${_formatSize(file.size)})</p>\n',
      );
    } else {
      buffer.write('<ul>\n');
      for (var i = 0; i < session._files.length; i++) {
        final file = session._files[i];
        buffer.write(
          '<li><a href="/d/${session.token}/$i">${_escapeHtml(file.name)}</a> '
          '(${_formatSize(file.size)})</li>\n',
        );
      }
      buffer.write('</ul>\n');
    }
    final remaining = session.remainingDownloads;
    buffer.write(
      '<p>Ссылка действует до ${_formatDateTime(session.expiresAt)}',
    );
    if (remaining > 0) {
      buffer.write('. Осталось скачиваний: $remaining');
    } else {
      buffer.write('. Лимит скачиваний исчерпан');
    }
    buffer.write('.</p>\n');
    buffer.write(
      '<p>Файлы передаются напрямую по локальной сети, без интернета.</p>\n',
    );
    buffer.write('</body>\n</html>\n');
    return buffer.toString();
  }

  String _escapeHtml(String value) {
    return value
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&#39;');
  }

  String _formatSize(int bytes) {
    if (bytes < 1024) return '$bytes Б';
    const units = <String>['КБ', 'МБ', 'ГБ', 'ТБ'];
    var value = bytes / 1024;
    var unitIndex = 0;
    while (value >= 1024 && unitIndex < units.length - 1) {
      value /= 1024;
      unitIndex++;
    }
    final text = value >= 100
        ? value.toStringAsFixed(0)
        : value.toStringAsFixed(1);
    return '$text ${units[unitIndex]}';
  }

  String _formatDateTime(DateTime value) {
    final local = value.toLocal();
    String two(int part) => part.toString().padLeft(2, '0');
    return '${local.year.toString().padLeft(4, '0')}-${two(local.month)}-'
        '${two(local.day)} ${two(local.hour)}:${two(local.minute)}';
  }

  String _mimeTypeFor(String filename) {
    final extension = p.extension(filename).toLowerCase();
    if (extension.isEmpty) return 'application/octet-stream';
    return _mimeByExtension[extension.substring(1)] ??
        'application/octet-stream';
  }

  String _contentDisposition(String filename) {
    final cleaned = filename.replaceAll(RegExp(r'[\x00-\x1F\x7F]'), ' ').trim();
    final safeName = cleaned.isEmpty ? 'file' : cleaned;
    final asciiBuffer = StringBuffer();
    for (final rune in safeName.runes) {
      if (rune >= 0x20 && rune <= 0x7E && rune != 0x22 && rune != 0x5C) {
        asciiBuffer.writeCharCode(rune);
      } else {
        asciiBuffer.write('_');
      }
    }
    final ascii = asciiBuffer.toString().isEmpty
        ? 'file'
        : asciiBuffer.toString();
    final encoded = _rfc5987Encode(safeName);
    return "attachment; filename=\"$ascii\"; filename*=UTF-8''$encoded";
  }

  String _rfc5987Encode(String value) {
    const attrChars = r'!#$&+-.^_`|~';
    final buffer = StringBuffer();
    for (final byte in utf8.encode(value)) {
      final isAlpha =
          (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A);
      final isDigit = byte >= 0x30 && byte <= 0x39;
      final char = String.fromCharCode(byte);
      if (isAlpha || isDigit || attrChars.contains(char)) {
        buffer.write(char);
      } else {
        buffer.write(
          '%${byte.toRadixString(16).padLeft(2, '0').toUpperCase()}',
        );
      }
    }
    return buffer.toString();
  }
}

const Map<String, String> _mimeByExtension = <String, String>{
  'pdf': 'application/pdf',
  'png': 'image/png',
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'gif': 'image/gif',
  'webp': 'image/webp',
  'bmp': 'image/bmp',
  'tif': 'image/tiff',
  'tiff': 'image/tiff',
  'svg': 'image/svg+xml',
  'ico': 'image/x-icon',
  'heic': 'image/heic',
  'txt': 'text/plain; charset=utf-8',
  'md': 'text/markdown; charset=utf-8',
  'csv': 'text/csv; charset=utf-8',
  'tsv': 'text/tab-separated-values; charset=utf-8',
  'json': 'application/json',
  'xml': 'application/xml',
  'html': 'text/html; charset=utf-8',
  'htm': 'text/html; charset=utf-8',
  'css': 'text/css; charset=utf-8',
  'js': 'text/javascript; charset=utf-8',
  'zip': 'application/zip',
  '7z': 'application/x-7z-compressed',
  'rar': 'application/vnd.rar',
  'tar': 'application/x-tar',
  'gz': 'application/gzip',
  'bz2': 'application/x-bzip2',
  'xz': 'application/x-xz',
  'zst': 'application/zstd',
  'doc': 'application/msword',
  'docx':
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'xls': 'application/vnd.ms-excel',
  'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  'ppt': 'application/vnd.ms-powerpoint',
  'pptx': 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  'odt': 'application/vnd.oasis.opendocument.text',
  'ods': 'application/vnd.oasis.opendocument.spreadsheet',
  'odp': 'application/vnd.oasis.opendocument.presentation',
  'rtf': 'application/rtf',
  'epub': 'application/epub+zip',
  'fb2': 'application/x-fictionbook+xml',
  'mobi': 'application/x-mobipocket-ebook',
  'djvu': 'image/vnd.djvu',
  'eml': 'message/rfc822',
  'msg': 'application/vnd.ms-outlook',
  'ics': 'text/calendar; charset=utf-8',
  'vcf': 'text/vcard; charset=utf-8',
  'mp3': 'audio/mpeg',
  'wav': 'audio/wav',
  'flac': 'audio/flac',
  'ogg': 'audio/ogg',
  'm4a': 'audio/mp4',
  'aac': 'audio/aac',
  'opus': 'audio/opus',
  'mp4': 'video/mp4',
  'mkv': 'video/x-matroska',
  'avi': 'video/x-msvideo',
  'mov': 'video/quicktime',
  'webm': 'video/webm',
  'apk': 'application/vnd.android.package-archive',
  'exe': 'application/vnd.microsoft.portable-executable',
};
