import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Variable;
import 'package:path/path.dart' as p;

import '../../core/crypto/cms_inspector.dart';
import '../../core/error/app_exception.dart';
import '../../core/jobs/job_queue.dart';
import '../../core/logging/app_logger.dart';
import '../../core/pdf/pdf_signature_extractor.dart';
import '../../core/pipeline/pipeline_catalog.dart';
import '../../core/search/ocr_models.dart';
import '../../core/search/ru_text_normalizer.dart';
import '../../core/security/path_guard.dart';
import '../../core/storage/app_database.dart';
import '../../engines/base_engine.dart';
import 'api_config.dart';
import 'api_job_form.dart';
import 'api_models.dart';
import 'api_multipart.dart';
import 'api_tokens.dart';
import 'mcp_protocol.dart';

/// Обработчик создания сессии Instant LAN Drop (`POST /api/v1/lan-drop/share`).
///
/// Получает проверенное тело запроса (пути `path`/`paths` нормализованы и
/// существуют) и возвращает JSON-объект для ответа `201 Created`.
typedef LanDropShareHandler = Future<Map<String, Object?>> Function(
  Map<String, Object?> body,
);

/// Обработчик проверки электронной подписи (`POST /api/v1/jobs/verify-signature`).
///
/// [source] — проверенный файл документа, [detachedSignature] — проверенный файл
/// откреплённой подписи (или `null`). Возвращает JSON-объект для ответа `200 OK`.
typedef VerifySignatureHandler = Future<Map<String, Object?>> Function(
  File source, {
  String? detachedSignature,
  bool applyStamp,
});

/// Локальный интеграционный REST/WebSocket-сервер OmniForge (Этап 7).
///
/// Реализован на `dart:io` (`HttpServer`, `WebSocketTransformer`) без внешних
/// зависимостей. Все эндпоинты — в `INTEGRATION_API.md` §2.1.
///
/// Особенности:
/// * **Offline-First:** слушает `127.0.0.1` по умолчанию; LAN-режим
///   ([ApiConfig.allowLan]) требует токен и проверяет его для всех эндпоинтов,
///   кроме `GET /api/v1/health`.
/// * **Авторизация:** `Authorization: Bearer <token>` или `X-API-Token`;
///   для WebSocket дополнительно `?token=<token>`. Сравнение токена —
///   за постоянное время (SHA-256 + XOR-цикл).
/// * **Аудит:** каждый внешний вызов (кроме `GET /api/v1/health`) пишется в
///   таблицу `audit_logs` (`interface = 'REST'`, операция `МЕТОД путь`,
///   `client` — IP, `paths` — JSON-массив путей, `status` — HTTP-код).
///   Токены, пароли и содержимое документов в аудит и логи не попадают.
/// * **Ограничения:** тело JSON-запроса — до [maxBodyBytes] (по умолчанию
///   1 МиБ); `multipart/form-data` принимается для эндпоинтов заданий с
///   лимитами [maxMultipartFileBytes] на файл и [maxMultipartRequestBytes]
///   на запрос. Загруженные файлы сохраняются в
///   `<tempRoot>/api_uploads/<uploadId>/`, удаляются после завершения задания
///   или по истечении [uploadTtl]. LAN TLS-сертификат не реализован
///   (LAN-режим — для доверенной локальной сети/VPN, см.
///   `INTEGRATION_API.md` §2.1).
/// * **Жизненный цикл:** [start] можно вызывать повторно (например, после
///   [stop]); [stop] идемпотентен, закрывает WebSocket-клиентов (код 1001),
///   таймер опроса событий, подписку на очередь и HTTP-сервер.
class LocalApiServer {
  LocalApiServer({
    required this.database,
    required this.queue,
    required this.config,
    this.appVersion = '0.0.0',
    this.engineHealthProvider,
    this.maxConcurrentJobs,
    this.lanDropShareHandler,
    this.verifySignatureHandler,
    DateTime Function()? clock,
    Duration eventPollInterval = const Duration(milliseconds: 500),
    this.maxBodyBytes = 1024 * 1024,
    this.maxMultipartFileBytes = 512 * 1024 * 1024,
    this.maxMultipartRequestBytes = 1024 * 1024 * 1024,
    Duration uploadTtl = const Duration(hours: 24),
    Duration uploadSweepInterval = const Duration(minutes: 5),
    List<String> allowedRoots = const <String>[],
  }) : _clock = clock ?? DateTime.now,
       _eventPollInterval = eventPollInterval,
       _uploadTtl = uploadTtl,
       _uploadSweepInterval = uploadSweepInterval,
       _allowedRoots = List<String>.unmodifiable(allowedRoots),
       _pathGuard = PathGuard(allowedRoots) {
    if (eventPollInterval <= Duration.zero) {
      throw ArgumentError.value(
        eventPollInterval,
        'eventPollInterval',
        'Интервал опроса событий должен быть положительным',
      );
    }
    if (maxBodyBytes < 1024) {
      throw ArgumentError.value(
        maxBodyBytes,
        'maxBodyBytes',
        'Лимит тела запроса должен быть не менее 1024 байт',
      );
    }
    if (maxMultipartFileBytes <= 0) {
      throw ArgumentError.value(
        maxMultipartFileBytes,
        'maxMultipartFileBytes',
        'Лимит файла multipart должен быть положительным',
      );
    }
    if (maxMultipartRequestBytes <= 0) {
      throw ArgumentError.value(
        maxMultipartRequestBytes,
        'maxMultipartRequestBytes',
        'Лимит multipart-запроса должен быть положительным',
      );
    }
    if (uploadTtl <= Duration.zero) {
      throw ArgumentError.value(
        uploadTtl,
        'uploadTtl',
        'TTL временных загрузок должен быть положительным',
      );
    }
    if (uploadSweepInterval <= Duration.zero) {
      throw ArgumentError.value(
        uploadSweepInterval,
        'uploadSweepInterval',
        'Интервал очистки загрузок должен быть положительным',
      );
    }
  }

  static const String _logTag = 'api';
  static const int _maxDrainBytes = 16 * 1024 * 1024;
  static const int _maxSignatureBytes = 16 * 1024 * 1024;
  static const int _maxMailMergeTemplateBytes = 64 * 1024 * 1024;
  static const int _maxMailMergeDataBytes = 128 * 1024 * 1024;

  final AppDatabase database;
  final JobQueueService queue;
  final ApiConfig config;
  final String appVersion;

  /// Провайдер состояния движков для `GET /api/v1/health` (пути не раскрываются).
  final Future<List<EngineHealth>> Function()? engineHealthProvider;

  /// Провайдер значения `max_concurrent_jobs` (по умолчанию `queue.maxConcurrent`).
  final int Function()? maxConcurrentJobs;

  /// Обработчик `POST /api/v1/lan-drop/share` (при отсутствии — `503`).
  final LanDropShareHandler? lanDropShareHandler;

  /// Обработчик `POST /api/v1/jobs/verify-signature` (при отсутствии —
  /// встроенная проверка через `PdfSignatureExtractor`/`CmsInspector`).
  final VerifySignatureHandler? verifySignatureHandler;

  /// Максимальный размер JSON-тела запроса (и текстового поля multipart) в байтах.
  final int maxBodyBytes;

  /// Максимальный размер одного загружаемого файла multipart в байтах.
  final int maxMultipartFileBytes;

  /// Максимальный размер всего `multipart/form-data`-запроса в байтах.
  final int maxMultipartRequestBytes;

  final DateTime Function() _clock;
  final Duration _eventPollInterval;
  final Duration _uploadTtl;
  final Duration _uploadSweepInterval;
  final List<String> _allowedRoots;
  final PathGuard _pathGuard;

  /// Разрешённые каталоги для файловых запросов API (пусто — все файловые
  /// запросы отклоняются 403 `path_not_allowed`).
  List<String> get allowedRoots => _allowedRoots;

  HttpServer? _server;

  // Подписка и контроллер закрываются в [stop]; анализатор не отслеживает
  // отмену через локальные копии в асинхронном методе.
  // ignore: cancel_subscriptions
  StreamSubscription<HttpRequest>? _serverSubscription;
  List<String> _lanUrls = const <String>[];
  // ignore: close_sinks
  StreamController<Map<String, Object?>>? _eventsController;

  final Set<WebSocket> _wsClients = <WebSocket>{};
  final Map<WebSocket, StreamSubscription<dynamic>> _wsSubscriptions =
      <WebSocket, StreamSubscription<dynamic>>{};
  final Map<String, DateTime> _lastUnauthorizedAuditAt = <String, DateTime>{};
  final Map<String, DateTime> _lastInvalidPathAuditAt = <String, DateTime>{};
  Timer? _eventTimer;
  bool _queueListenerAttached = false;
  Map<String, ApiJobSnapshot>? _jobSnapshots;
  Future<void>? _baselineFuture;
  bool _pollInProgress = false;
  final Set<String> _trustedUploadFiles = <String>{};
  final List<_ApiUploadBatch> _uploadBatches = <_ApiUploadBatch>[];
  final Map<String, List<_ApiUploadBatch>> _uploadsByJobId =
      <String, List<_ApiUploadBatch>>{};
  // Подписка и таймер закрываются в [stop].
  // ignore: cancel_subscriptions
  StreamSubscription<Job>? _terminalJobsSubscription;
  Timer? _uploadSweepTimer;
  bool _uploadSweepInProgress = false;

  /// Запущен ли HTTP-сервер.
  bool get isRunning => _server != null;

  /// Фактический порт прослушивания (после [start]); `null`, если сервер остановлен.
  int? get port => _server?.port;

  /// URL для локальных клиентов `http://127.0.0.1:<port>` или
  /// `https://127.0.0.1:<port>` в TLS-режиме (или `null`).
  String? get loopbackUrl {
    final server = _server;
    if (server == null) return null;
    return '${config.scheme}://127.0.0.1:${server.port}';
  }

  /// LAN-адреса сервера `<scheme>://<ipv4>:<port>` (только IPv4 non-loopback).
  List<String> get lanUrls => List<String>.unmodifiable(_lanUrls);

  /// Включён ли HTTPS для этого сервера.
  bool get isTls => config.isTls;

  /// Поток событий сервера (копия того, что рассылается WebSocket-клиентам).
  ///
  /// Broadcast-поток; закрывается в [stop] (после повторного [start] создаётся
  /// новый поток).
  Stream<Map<String, Object?>> get events =>
      (_eventsController ??= StreamController<Map<String, Object?>>.broadcast())
          .stream;

  /// Число активных WebSocket-клиентов `/api/v1/events`.
  int get connectedEventClients => _wsClients.length;

  /// Активен ли периодический опрос заданий для WebSocket-событий.
  bool get isEventPolling => _eventTimer != null;

  /// Запускает HTTP-сервер.
  ///
  /// При занятом порте или ошибке привязки бросает [ApiServerException].
  /// Повторный вызов при уже запущенном сервере — no-op.
  Future<void> start() async {
    if (_server != null) return;
    final HttpServer server;
    try {
      final securityContext = config.securityContext;
      if (securityContext != null) {
        server = await HttpServer.bindSecure(
          config.bindAddress,
          config.port,
          securityContext,
          shared: false,
        );
      } else {
        server = await HttpServer.bind(
          config.bindAddress,
          config.port,
          shared: false,
        );
      }
    } on SocketException catch (error) {
      throw ApiServerException(
        'Не удалось запустить локальный API на '
        '${config.bindAddress.address}:${config.port}: '
        '${error.osError?.message ?? error.message}',
        cause: error,
      );
    } on Object catch (error) {
      throw ApiServerException(
        'Не удалось запустить локальный API на '
        '${config.bindAddress.address}:${config.port}: $error',
        cause: error,
      );
    }
    _server = server;
    _serverSubscription = server.listen(
      (request) => unawaited(_handleRequest(request)),
      onError: (Object error) {
        AppLogger.warn(
          _logTag,
          'Ошибка HTTP-сервера локального API: ${error.runtimeType}',
        );
      },
    );
    final urls = await _discoverLanUrls();
    if (_server == null) return;
    _lanUrls = config.bindAddress.isLoopback ? const <String>[] : urls;
    _startUploadMaintenance();
    AppLogger.info(
      _logTag,
      'Локальный API запущен на ${config.bindAddress.address}:${server.port} '
      '(${config.isTls ? 'HTTPS' : 'HTTP'})',
    );
  }

  /// Останавливает сервер: закрывает WebSocket-клиентов с кодом 1001,
  /// отменяет таймеры/подписки и закрывает HTTP-сервер.
  ///
  /// Идемпотентен; после остановки сервер можно снова запустить через [start].
  /// HTTP-сервер закрывается (освобождая порт) до ожидания WebSocket-клиентов,
  /// чтобы медленное закрытие сокетов не блокировало перезапуск.
  Future<void> stop() async {
    final server = _server;
    _server = null;
    _stopEventPolling();
    await _stopUploadMaintenance();
    _trustedUploadFiles.clear();
    _lastUnauthorizedAuditAt.clear();
    _lastInvalidPathAuditAt.clear();
    Future<void>? serverCloseFuture;
    if (server != null) {
      try {
        serverCloseFuture = server.close(force: false);
      } on Object catch (error) {
        AppLogger.debug(
          _logTag,
          'Начальное закрытие HTTP-сервера: ${error.runtimeType}',
        );
      }
    }
    final clients = List<WebSocket>.of(_wsClients);
    _wsClients.clear();
    final subscriptions = List<StreamSubscription<dynamic>>.of(
      _wsSubscriptions.values,
    );
    _wsSubscriptions.clear();
    for (final ws in clients) {
      try {
        await ws
            .close(WebSocketStatus.goingAway, 'Сервер остановлен')
            .timeout(const Duration(seconds: 2));
      } on Object catch (error) {
        AppLogger.debug(_logTag, 'Закрытие WebSocket: ${error.runtimeType}');
      }
    }
    for (final subscription in subscriptions) {
      try {
        await subscription.cancel();
      } on Object catch (error) {
        AppLogger.debug(
          _logTag,
          'Отмена подписки WebSocket: ${error.runtimeType}',
        );
      }
    }
    final controller = _eventsController;
    _eventsController = null;
    if (controller != null && !controller.isClosed) {
      try {
        await controller.close();
      } on Object catch (error) {
        AppLogger.debug(
          _logTag,
          'Закрытие потока событий: ${error.runtimeType}',
        );
      }
    }
    final serverSubscription = _serverSubscription;
    _serverSubscription = null;
    if (serverSubscription != null) {
      try {
        await serverSubscription.cancel();
      } on Object catch (error) {
        AppLogger.debug(
          _logTag,
          'Отмена подписки HTTP-сервера: ${error.runtimeType}',
        );
      }
    }
    if (server != null) {
      try {
        if (serverCloseFuture != null) await serverCloseFuture;
        await server.close(force: true);
      } on Object catch (error) {
        AppLogger.warn(
          _logTag,
          'Закрытие HTTP-сервера локального API: ${error.runtimeType}',
        );
      }
      AppLogger.info(_logTag, 'Локальный API остановлен');
    }
    _lanUrls = const <String>[];
    _jobSnapshots = null;
    _baselineFuture = null;
  }

  /* ----------------------------------------------------------- HTTP-запросы */

  /// Строгая каноникализация пути запроса до проверки авторизации.
  ///
  /// Отклоняет пустые сегменты (`//`), `.`/`..`, обратные слэши, NUL,
  /// закодированные `%2F`/`%5C` и сегменты, декодирование которых меняет
  /// структуру пути. Допускается только один безопасный завершающий `/`.
  static _CanonicalRequestPath? _canonicalizeRequestPath(Uri uri) {
    final rawPath = uri.path;
    if (rawPath.isEmpty || !rawPath.startsWith('/')) return null;
    if (rawPath.contains('\\') || rawPath.contains('\u0000')) return null;
    if (RegExp(r'%(?:2f|5c|00)', caseSensitive: false).hasMatch(rawPath)) {
      return null;
    }
    var trimmed = rawPath;
    if (trimmed.length > 1 && trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    if (trimmed == '/') {
      return const _CanonicalRequestPath('/', <String>[]);
    }
    if (trimmed.contains('//') || trimmed.endsWith('/')) return null;
    final rawSegments = trimmed.substring(1).split('/');
    if (rawSegments.isEmpty) return null;
    final decoded = <String>[];
    for (final segment in rawSegments) {
      if (segment.isEmpty) return null;
      final String value;
      try {
        value = Uri.decodeComponent(segment);
      } on Object {
        return null;
      }
      if (value.isEmpty || value == '.' || value == '..') return null;
      if (value.contains('/') ||
          value.contains('\\') ||
          value.contains('\u0000')) {
        return null;
      }
      decoded.add(value);
    }
    // Сверяем с декодированными сегментами Uri: они должны совпадать.
    final uriSegments = List<String>.of(uri.pathSegments);
    if (uriSegments.isNotEmpty && uriSegments.last.isEmpty) {
      uriSegments.removeLast();
    }
    if (uriSegments.length != decoded.length) return null;
    for (var i = 0; i < decoded.length; i++) {
      if (uriSegments[i] != decoded[i]) return null;
    }
    final canonicalPath = '/${decoded.join('/')}';
    return _CanonicalRequestPath(
      canonicalPath,
      List<String>.unmodifiable(decoded),
    );
  }

  static String _safeAuditPath(String raw) {
    var text = raw.replaceAll(RegExp(r'[\x00-\x1F\x7F]'), '');
    if (text.length > 120) text = '${text.substring(0, 120)}…';
    return text;
  }

  static String _clientInterfaceFor(HttpRequest request) {
    final raw = request.headers.value('x-omniforge-client')?.trim();
    return raw != null && raw.toLowerCase() == 'cli' ? 'CLI' : 'REST';
  }

  Future<void> _handleRequest(HttpRequest request) async {
    final clientIp = request.connectionInfo?.remoteAddress.address ?? 'unknown';
    final method = request.method.toUpperCase();
    final clientInterface = _clientInterfaceFor(request);
    final canonical = _canonicalizeRequestPath(request.uri);
    if (canonical == null) {
      final safePath = _safeAuditPath(request.uri.path);
      if (_shouldRecordInvalidPathAudit(clientIp)) {
        await _recordAudit(
          clientIp: clientIp,
          interfaceName: clientInterface,
          operation: '$method $safePath',
          paths: const <String>[],
          status: 400,
        );
      }
      await _safeWriteReply(
        request,
        _ApiReply.error(
          400,
          'invalid_path',
          'Некорректный путь запроса: не допускаются двойные слэши, «.»/«..», '
              'обратные слэши и закодированные разделители.',
        ),
      );
      return;
    }
    final path = canonical.path;
    final segments = canonical.segments;

    // Health доступен всегда (без токена) и не пишется в аудит.
    if (path == '/api/v1/health') {
      final _ApiReply reply;
      if (method == 'GET') {
        reply = await _handleHealth();
      } else {
        reply = _ApiReply.error(
          405,
          'method_not_allowed',
          'Метод не поддерживается.',
          headers: const <String, String>{'allow': 'GET'},
        );
      }
      await _safeWriteReply(request, reply);
      return;
    }

    final operation = '$method $path';
    if (_requiresAuthFor(path)) {
      final scopes = _resolveRequestScopes(request, path);
      if (scopes == null) {
        if (_shouldRecordUnauthorizedAudit(clientIp)) {
          await _recordAudit(
            clientIp: clientIp,
            interfaceName: clientInterface,
            operation: operation,
            paths: const <String>[],
            status: 401,
          );
        }
        await _safeWriteReply(
          request,
          _ApiReply.error(
            401,
            'unauthorized',
            'Требуется авторизация: заголовок Authorization: Bearer <token> '
                'или X-API-Token.',
          ),
        );
        return;
      }
      final requiredScope = _requiredScopeFor(method, path, segments);
      final scopeAllowed =
          requiredScope == null ||
          scopes.contains(ApiScopes.jobsAll) ||
          scopes.contains(requiredScope);
      if (!scopeAllowed) {
        await _recordAudit(
          clientIp: clientIp,
          interfaceName: clientInterface,
          operation: operation,
          paths: const <String>[],
          status: 403,
        );
        await _safeWriteReply(
          request,
          _ApiReply.error(
            403,
            'insufficient_scope',
            'Недостаточно прав токена: требуется область '
                '«$requiredScope».',
          ),
        );
        return;
      }
    }

    if (path == '/api/v1/events' && method == 'GET') {
      await _handleEventUpgrade(
        request,
        clientIp: clientIp,
        interfaceName: clientInterface,
      );
      return;
    }

    final auditPaths = <String>[];
    final uploads = _ApiRequestUploads();
    _ApiReply reply;
    try {
      try {
        reply = await _dispatch(
          request,
          method,
          path,
          segments,
          auditPaths,
          uploads,
        );
      } on ApiHttpException catch (error) {
        reply = _ApiReply.error(
          error.statusCode,
          error.code,
          error.message,
          headers: error.headers,
          extra: error.extra,
        );
      } on PathNotAllowedException catch (error) {
        reply = _ApiReply.error(403, 'path_not_allowed', error.message);
      } on EngineException catch (error) {
        reply = _ApiReply.error(409, 'engine_error', error.message);
      } on AppException catch (error) {
        reply = _ApiReply.error(422, 'job_error', error.message);
      } on Object catch (error) {
        AppLogger.error(
          _logTag,
          'Ошибка обработки запроса $operation',
          error: error,
        );
        reply = _ApiReply.error(
          500,
          'internal_error',
          'Внутренняя ошибка сервера.',
        );
      }
      if (uploads.batches.isNotEmpty) {
        final jobId = _uploadJobIdFromReply(reply);
        if (jobId != null) {
          await _attachUploadsToJob(jobId, uploads.batches);
        } else {
          await _discardUploads(uploads.batches);
        }
      }
    } finally {
      for (final batch in uploads.batches) {
        _trustedUploadFiles.removeAll(batch.files);
      }
    }
    await _recordAudit(
      clientIp: clientIp,
      interfaceName: clientInterface,
      operation: operation,
      paths: auditPaths,
      status: reply.status,
    );
    await _safeWriteReply(request, reply);
  }

  Future<_ApiReply> _dispatch(
    HttpRequest request,
    String method,
    String path,
    List<String> segments,
    List<String> auditPaths,
    _ApiRequestUploads uploads,
  ) async {
    if (path == '/api/v1/presets') {
      if (method != 'GET') {
        throw const ApiHttpException(
          405,
          'method_not_allowed',
          'Метод не поддерживается.',
          headers: <String, String>{'allow': 'GET'},
        );
      }
      return _handlePresets();
    }
    if (path == '/api/v1/search') {
      if (method != 'GET') {
        throw const ApiHttpException(
          405,
          'method_not_allowed',
          'Метод не поддерживается.',
          headers: <String, String>{'allow': 'GET'},
        );
      }
      return _handleSearch(request);
    }
    if (path == '/api/v1/events') {
      throw const ApiHttpException(
        405,
        'method_not_allowed',
        'Метод не поддерживается.',
        headers: <String, String>{'allow': 'GET'},
      );
    }
    if (path == '/api/v1/mcp') {
      if (method != 'POST') {
        throw const ApiHttpException(
          405,
          'method_not_allowed',
          'Метод не поддерживается.',
          headers: <String, String>{'allow': 'POST'},
        );
      }
      final body = await _readJsonBody(request);
      return _handleMcp(body, auditPaths);
    }
    if (path == '/api/v1/lan-drop/share') {
      if (method != 'POST') {
        throw const ApiHttpException(
          405,
          'method_not_allowed',
          'Метод не поддерживается.',
          headers: <String, String>{'allow': 'POST'},
        );
      }
      final body = await _readJsonBody(request);
      return _handleLanDropShare(body, auditPaths);
    }
    if (path == '/api/v1/jobs') {
      if (method != 'POST') {
        throw const ApiHttpException(
          405,
          'method_not_allowed',
          'Метод не поддерживается.',
          headers: <String, String>{'allow': 'POST'},
        );
      }
      final body = await _readJobBody(request, uploads, endpoint: 'jobs');
      return _handleGenericJob(body, auditPaths);
    }
    if (path == '/api/v1/jobs/ocr') {
      if (method != 'POST') {
        throw const ApiHttpException(
          405,
          'method_not_allowed',
          'Метод не поддерживается.',
          headers: <String, String>{'allow': 'POST'},
        );
      }
      final body = await _readJobBody(request, uploads, endpoint: 'ocr');
      return _handleOcrJob(body, auditPaths);
    }
    if (path == '/api/v1/jobs/convert') {
      if (method != 'POST') {
        throw const ApiHttpException(
          405,
          'method_not_allowed',
          'Метод не поддерживается.',
          headers: <String, String>{'allow': 'POST'},
        );
      }
      final body = await _readJobBody(request, uploads, endpoint: 'convert');
      return _handleConvertJob(body, auditPaths);
    }
    if (path == '/api/v1/jobs/compress') {
      if (method != 'POST') {
        throw const ApiHttpException(
          405,
          'method_not_allowed',
          'Метод не поддерживается.',
          headers: <String, String>{'allow': 'POST'},
        );
      }
      final body = await _readJobBody(request, uploads, endpoint: 'compress');
      return _handleCompressJob(body, auditPaths);
    }
    if (path == '/api/v1/jobs/merge') {
      if (method != 'POST') {
        throw const ApiHttpException(
          405,
          'method_not_allowed',
          'Метод не поддерживается.',
          headers: <String, String>{'allow': 'POST'},
        );
      }
      final body = await _readJobBody(request, uploads, endpoint: 'merge');
      return _handleMergeJob(body, auditPaths);
    }
    if (path == '/api/v1/jobs/diff') {
      if (method != 'POST') {
        throw const ApiHttpException(
          405,
          'method_not_allowed',
          'Метод не поддерживается.',
          headers: <String, String>{'allow': 'POST'},
        );
      }
      final body = await _readJobBody(request, uploads, endpoint: 'diff');
      return _handleDiffJob(body, auditPaths);
    }
    if (path == '/api/v1/jobs/redact') {
      if (method != 'POST') {
        throw const ApiHttpException(
          405,
          'method_not_allowed',
          'Метод не поддерживается.',
          headers: <String, String>{'allow': 'POST'},
        );
      }
      final body = await _readJobBody(request, uploads, endpoint: 'redact');
      return _handleRedactJob(body, auditPaths);
    }
    if (path == '/api/v1/jobs/transcribe') {
      if (method != 'POST') {
        throw const ApiHttpException(
          405,
          'method_not_allowed',
          'Метод не поддерживается.',
          headers: <String, String>{'allow': 'POST'},
        );
      }
      final body = await _readJobBody(request, uploads, endpoint: 'transcribe');
      return _handleTranscribeJob(body, auditPaths);
    }
    if (path == '/api/v1/jobs/mail-merge') {
      if (method != 'POST') {
        throw const ApiHttpException(
          405,
          'method_not_allowed',
          'Метод не поддерживается.',
          headers: <String, String>{'allow': 'POST'},
        );
      }
      final body = await _readJobBody(request, uploads, endpoint: 'mail-merge');
      return _handleMailMergeJob(body, auditPaths);
    }
    if (path == '/api/v1/jobs/verify-signature') {
      if (method != 'POST') {
        throw const ApiHttpException(
          405,
          'method_not_allowed',
          'Метод не поддерживается.',
          headers: <String, String>{'allow': 'POST'},
        );
      }
      final body = await _readJobBody(
        request,
        uploads,
        endpoint: 'verify-signature',
      );
      return _handleVerifySignature(body, auditPaths);
    }

    if (segments.length == 5 &&
        segments[0] == 'api' &&
        segments[1] == 'v1' &&
        segments[2] == 'jobs' &&
        segments[3] == 'pipeline') {
      if (method != 'POST') {
        throw const ApiHttpException(
          405,
          'method_not_allowed',
          'Метод не поддерживается.',
          headers: <String, String>{'allow': 'POST'},
        );
      }
      final body = await _readJobBody(request, uploads, endpoint: 'pipeline');
      return _handlePipelineJob(body, segments[4], auditPaths);
    }
    if (segments.length == 4 &&
        segments[0] == 'api' &&
        segments[1] == 'v1' &&
        segments[2] == 'jobs') {
      if (method != 'GET') {
        throw const ApiHttpException(
          405,
          'method_not_allowed',
          'Метод не поддерживается.',
          headers: <String, String>{'allow': 'GET'},
        );
      }
      return _handleJobStatus(segments[3]);
    }
    throw const ApiHttpException(404, 'not_found', 'Эндпоинт не найден.');
  }

  /* --------------------------------------------------------------- health */

  Future<_ApiReply> _handleHealth() async {
    final engines = await _collectEngineHealth();
    final maxJobs = maxConcurrentJobs?.call() ?? queue.maxConcurrent;
    return _ApiReply.json(200, <String, Object?>{
      'status': 'ready',
      'version': appVersion,
      'host_platform': _hostPlatform(),
      'engines': engines,
      'max_concurrent_jobs': maxJobs,
    });
  }

  Future<Map<String, Object?>> _collectEngineHealth() async {
    final provider = engineHealthProvider;
    if (provider == null) return <String, Object?>{};
    try {
      final list = await provider();
      final result = <String, Object?>{};
      for (final health in list) {
        // Наружу не отдаём message/details/path: они могут содержать пути
        // установки и имя пользователя.
        result[health.engineId] = <String, Object?>{
          'name': health.engineId,
          'available': health.available,
          if (health.version != null && health.version!.trim().isNotEmpty)
            'version': health.version!.trim(),
        };
      }
      return result;
    } on Object catch (error) {
      AppLogger.warn(
        _logTag,
        'Не удалось получить состояние движков: ${error.runtimeType}',
      );
      return <String, Object?>{};
    }
  }

  String _hostPlatform() {
    final match = RegExp(r'on "([^"]+)"').firstMatch(Platform.version);
    if (match != null) {
      final raw = match.group(1)!.trim();
      if (raw.isNotEmpty) return raw.replaceAll('_', '-');
    }
    return Platform.operatingSystem;
  }

  /* -------------------------------------------------------------- presets */

  Future<_ApiReply> _handlePresets() async {
    final pipelines = await database.listPipelines();
    final list = <Map<String, Object?>>[];
    for (final pipeline in pipelines) {
      final safeGraphJson = PipelineCatalog.redactSecretParamsInGraphJson(
        pipeline.graphJson,
      );
      Object? graph;
      String? graphRaw;
      try {
        graph = jsonDecode(safeGraphJson);
      } on FormatException {
        graphRaw = safeGraphJson;
      }
      list.add(<String, Object?>{
        'id': pipeline.id,
        'name': pipeline.name,
        'description': pipeline.description,
        'is_favorite': pipeline.isFavorite,
        'version': pipeline.version,
        'graph': graph,
        'graph_json': ?graphRaw,
        'created_at': isoUtcFromMillis(pipeline.createdAt),
        'updated_at': isoUtcFromMillis(pipeline.updatedAt),
      });
    }
    return _ApiReply.json(200, list);
  }

  /* --------------------------------------------------------------- search */

  Future<_ApiReply> _handleSearch(HttpRequest request) =>
      _handleSearchParams(request.uri.queryParameters);

  Future<_ApiReply> _handleSearchParams(Map<String, String> params) async {
    final query = (params['q'] ?? '').trim();
    if (query.isEmpty) {
      throw const ApiHttpException(
        400,
        'invalid_request',
        'Параметр запроса «q» обязателен и не должен быть пустым.',
      );
    }
    final limitRaw = params['limit'];
    int limit = 20;
    if (limitRaw != null && limitRaw.trim().isNotEmpty) {
      final parsed = int.tryParse(limitRaw.trim());
      if (parsed == null) {
        throw const ApiHttpException(
          400,
          'invalid_request',
          'Параметр «limit» должен быть целым числом.',
        );
      }
      limit = parsed.clamp(1, 100).toInt();
    }
    final offsetRaw = params['offset'];
    int offset = 0;
    if (offsetRaw != null && offsetRaw.trim().isNotEmpty) {
      final parsed = int.tryParse(offsetRaw.trim());
      if (parsed == null || parsed < 0 || parsed > 10000) {
        throw const ApiHttpException(
          400,
          'invalid_request',
          'Параметр «offset» должен быть целым числом от 0 до 10000.',
        );
      }
      offset = parsed;
    }
    final categoryRaw = params['category']?.trim();
    if (categoryRaw != null && categoryRaw.isNotEmpty) {
      throw const ApiHttpException(
        400,
        'unsupported_filter',
        'Фильтр «category» не поддерживается: категория документа не хранится '
            'в индексе OCR. Доступны фильтры date_from и date_to.',
      );
    }
    final fromMs = _parseSearchDate(
      params['date_from'],
      'date_from',
      endOfDay: false,
    );
    final toMs = _parseSearchDate(params['date_to'], 'date_to', endOfDay: true);
    if (fromMs != null && toMs != null && fromMs > toMs) {
      throw const ApiHttpException(
        400,
        'invalid_request',
        'Параметр «date_from» не может быть позже «date_to».',
      );
    }
    final List<OcrSearchHit> hits;
    if (fromMs == null && toMs == null) {
      hits = await database.searchOcrDocuments(query, limit: limit + offset);
    } else {
      hits = await _searchOcrDocumentsFiltered(
        query,
        limit: limit + offset,
        fromMs: fromMs,
        toMs: toMs,
      );
    }
    final page = hits.skip(offset).take(limit).toList(growable: false);
    return _ApiReply.json(200, <String, Object?>{
      'query': query,
      'count': page.length,
      'limit': limit,
      'offset': offset,
      'hits': page
          .map(
            (hit) => <String, Object?>{
              'id': hit.id,
              'path': hit.path,
              'title': hit.title,
              'snippet': hit.snippet,
              'rank': hit.rank,
            },
          )
          .toList(growable: false),
    });
  }

  /* ---------------------------------------------------------------- MCP */

  Future<_ApiReply> _handleMcp(
    Map<String, Object?> body,
    List<String> auditPaths,
  ) async {
    final id = body['id'];
    if (body['jsonrpc'] != '2.0') {
      return _ApiReply.json(
        200,
        mcpError(
          id,
          -32600,
          'Некорректный JSON-RPC-запрос: ожидается jsonrpc="2.0".',
        ),
      );
    }
    final method = body['method'];
    if (method is! String || method.isEmpty) {
      return _ApiReply.json(
        200,
        mcpError(
          id,
          -32600,
          'Некорректный JSON-RPC-запрос: отсутствует method.',
        ),
      );
    }
    final rawParams = body['params'];
    final params = rawParams is Map
        ? <String, Object?>{
            for (final entry in rawParams.entries) '${entry.key}': entry.value,
          }
        : <String, Object?>{};
    // Уведомления (без id) не требуют тела ответа по протоколу MCP.
    if (id == null && method.startsWith('notifications/')) {
      return const _ApiReply(status: 202, body: <String, Object?>{});
    }
    if (id == null) {
      return _ApiReply.json(
        200,
        mcpError(null, -32600, 'У JSON-RPC-запроса отсутствует id.'),
      );
    }
    try {
      switch (method) {
        case 'initialize':
          final requested = params['protocolVersion'];
          final version = negotiateMcpProtocolVersion(
            requested is String ? requested : null,
          );
          return _ApiReply.json(
            200,
            mcpResult(id, <String, Object?>{
              'protocolVersion': version,
              'capabilities': <String, Object?>{
                'tools': <String, Object?>{'listChanged': false},
              },
              'serverInfo': <String, Object?>{
                'name': kMcpServerName,
                'version': appVersion,
              },
              'instructions':
                  'Локальный офлайн-сервер OmniForge: задания OCR, PDF, '
                  'конвертации и поиск. Пути — только из разрешённых каталогов.',
            }),
          );
        case 'ping':
          return _ApiReply.json(200, mcpResult(id, <String, Object?>{}));
        case 'tools/list':
          return _ApiReply.json(
            200,
            mcpResult(id, <String, Object?>{'tools': mcpToolDefinitions()}),
          );
        case 'tools/call':
          return await _handleMcpToolCall(id, params, auditPaths);
        default:
          return _ApiReply.json(
            200,
            mcpError(
              id,
              -32601,
              'Метод «$method» не поддерживается MCP-сервером OmniForge.',
            ),
          );
      }
    } on ApiHttpException catch (error) {
      return _ApiReply.json(
        200,
        mcpError(
          id,
          -32602,
          error.message,
          data: <String, Object?>{
            'status': error.statusCode,
            'code': error.code,
          },
        ),
      );
    } on Object catch (error) {
      AppLogger.warn(_logTag, 'Ошибка MCP-запроса: ${error.runtimeType}');
      return _ApiReply.json(
        200,
        mcpError(id, -32603, 'Внутренняя ошибка MCP-сервера.'),
      );
    }
  }

  Future<_ApiReply> _handleMcpToolCall(
    Object? id,
    Map<String, Object?> params,
    List<String> auditPaths,
  ) async {
    final name = params['name'];
    if (name is! String || name.isEmpty) {
      return _ApiReply.json(
        200,
        mcpError(
          id,
          -32602,
          'В tools/call отсутствует имя инструмента (name).',
        ),
      );
    }
    final rawArgs = params['arguments'];
    final args = rawArgs is Map
        ? <String, Object?>{
            for (final entry in rawArgs.entries) '${entry.key}': entry.value,
          }
        : <String, Object?>{};
    _ApiReply? result;
    try {
      switch (name) {
        case 'omniforge_health':
          result = await _handleHealth();
        case 'omniforge_list_presets':
          result = await _handlePresets();
        case 'omniforge_search':
          final queryParams = <String, String>{
            for (final entry in args.entries)
              if (entry.value != null) entry.key: '${entry.value}',
          };
          result = await _handleSearchParams(queryParams);
        case 'omniforge_get_job':
          final jobId = args['id'];
          if (jobId is! String || jobId.trim().isEmpty) {
            return _ApiReply.json(
              200,
              mcpError(id, -32602, 'Для omniforge_get_job нужен параметр id.'),
            );
          }
          result = await _handleJobStatus(jobId.trim());
        case 'omniforge_run_job':
          result = await _handleGenericJob(args, auditPaths);
        case 'omniforge_ocr':
          result = await _handleOcrJob(args, auditPaths);
        case 'omniforge_convert':
          result = await _handleConvertJob(args, auditPaths);
        case 'omniforge_compress':
          result = await _handleCompressJob(args, auditPaths);
        case 'omniforge_merge':
          result = await _handleMergeJob(args, auditPaths);
        case 'omniforge_redact':
          result = await _handleRedactJob(args, auditPaths);
        default:
          return _ApiReply.json(
            200,
            mcpError(id, -32602, 'Неизвестный инструмент MCP: «$name».'),
          );
      }
    } on ApiHttpException catch (error) {
      return _ApiReply.json(
        200,
        mcpResult(
          id,
          mcpToolCallResult(<String, Object?>{
            'status': error.statusCode,
            'error': error.code,
            'message': error.message,
          }, isError: true),
        ),
      );
    } on Object catch (error) {
      AppLogger.warn(_logTag, 'Ошибка инструмента MCP: ${error.runtimeType}');
      return _ApiReply.json(
        200,
        mcpResult(
          id,
          mcpToolCallResult(<String, Object?>{
            'error': 'internal_error',
            'message': 'Внутренняя ошибка инструмента MCP.',
          }, isError: true),
        ),
      );
    }
    final resolved = result;
    final isError = resolved.status >= 400;
    final payload = isError
        ? resolved.body
        : <String, Object?>{'status': resolved.status, 'data': resolved.body};
    return _ApiReply.json(
      200,
      mcpResult(id, mcpToolCallResult(payload, isError: isError)),
    );
  }

  /// Разбирает дату фильтра поиска: ISO-8601 (`YYYY-MM-DD` / с временем) или
  /// epoch (секунды/миллисекунды). Для `date_to` без времени берётся конец
  /// дня UTC включительно.
  int? _parseSearchDate(String? raw, String field, {required bool endOfDay}) {
    if (raw == null) return null;
    final text = raw.trim();
    if (text.isEmpty) return null;
    final epoch = int.tryParse(text);
    if (epoch != null) {
      if (epoch < 0) {
        throw ApiHttpException(
          400,
          'invalid_request',
          'Параметр «$field» должен быть неотрицательным временем epoch.',
        );
      }
      // До 1e11 — секунды, иначе миллисекунды.
      return epoch < 100000000000 ? epoch * 1000 : epoch;
    }
    final dateOnly = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(text);
    if (dateOnly != null) {
      final year = int.parse(dateOnly.group(1)!);
      final month = int.parse(dateOnly.group(2)!);
      final day = int.parse(dateOnly.group(3)!);
      final date = DateTime.utc(year, month, day);
      if (date.year != year || date.month != month || date.day != day) {
        throw ApiHttpException(
          400,
          'invalid_request',
          'Параметр «$field» содержит некорректную дату «$text».',
        );
      }
      if (endOfDay) {
        return date
            .add(const Duration(days: 1))
            .subtract(const Duration(milliseconds: 1))
            .millisecondsSinceEpoch;
      }
      return date.millisecondsSinceEpoch;
    }
    final parsed = DateTime.tryParse(text);
    if (parsed == null) {
      throw ApiHttpException(
        400,
        'invalid_request',
        'Параметр «$field» должен быть датой ISO-8601 (например, '
            '2026-12-27 или 2026-12-27T10:00:00Z) либо epoch.',
      );
    }
    return parsed.toUtc().millisecondsSinceEpoch;
  }

  Future<List<OcrSearchHit>> _searchOcrDocumentsFiltered(
    String query, {
    required int limit,
    int? fromMs,
    int? toMs,
  }) async {
    final match = RuTextNormalizer.buildFtsMatchQuery(query);
    if (match == null || limit <= 0) return const <OcrSearchHit>[];
    final where = StringBuffer('ocr_fts MATCH ?');
    final variables = <Variable<Object>>[Variable<String>(match)];
    if (fromMs != null) {
      where.write(' AND d.created_at >= ?');
      variables.add(Variable<int>(fromMs));
    }
    if (toMs != null) {
      where.write(' AND d.created_at <= ?');
      variables.add(Variable<int>(toMs));
    }
    variables.add(Variable<int>(limit));
    final rows = await database
        .customSelect(
          'SELECT d.id AS id, d.path AS path, d.title AS title, '
          "snippet(ocr_fts, 0, '[', ']', '…', 12) AS snippet, "
          'bm25(ocr_fts) AS rank '
          'FROM ocr_fts '
          'JOIN ocr_documents d ON d.id = ocr_fts.rowid '
          'WHERE $where '
          'ORDER BY rank '
          'LIMIT ?',
          variables: variables,
        )
        .get();
    return rows
        .map((row) {
          final title = row.data['title'];
          final snippet = row.data['snippet'];
          final rank = row.data['rank'];
          return OcrSearchHit(
            id: row.read<int>('id'),
            path: row.read<String>('path'),
            title: title is String ? title : null,
            snippet: snippet is String ? snippet : '',
            rank: rank is num ? rank.toDouble() : 0.0,
          );
        })
        .toList(growable: false);
  }

  /* --------------------------------------------------------------- jobs */

  Future<_ApiReply> _handleOcrJob(
    Map<String, Object?> body,
    List<String> auditPaths,
  ) async {
    final sourcePath = await _requireExistingFile(
      body['source_path'],
      'source_path',
      auditPaths: auditPaths,
    );
    final language = _selectOcrLanguage(body['languages']);
    final formatRaw = _asOptionalString(body['output_format'], 'output_format');
    final outputFormat = (formatRaw ?? 'text').toLowerCase();
    final bool formatIsSearchable =
        outputFormat == 'searchable_pdf' ||
        outputFormat == 'searchable' ||
        outputFormat == 'searchablepdf';
    final bool formatIsTables =
        outputFormat == 'tables' ||
        outputFormat == 'table' ||
        outputFormat == 'xlsx';
    final bool formatIsText =
        outputFormat == 'text' ||
        outputFormat == 'txt' ||
        outputFormat == 'md' ||
        outputFormat == 'markdown' ||
        outputFormat == 'recognize';
    if (!formatIsSearchable && !formatIsTables && !formatIsText) {
      throw ApiHttpException(
        400,
        'invalid_request',
        'Неизвестный output_format «$formatRaw» '
            '(допустимо: text, md, searchable_pdf, tables).',
      );
    }
    final extractEntities = _asOptionalBool(
      body['extract_entities'],
      'extract_entities',
    );
    final outputDir = _optionalOutputDir(
      body['output_dir'],
      auditPaths: auditPaths,
    );
    final options = _asOptionalMap(body['options'], 'options');
    const allowedOptionKeys = <String>{
      'max_side_len',
      'maxSideLen',
      'do_angle',
      'doAngle',
      'preprocess',
      'dpi',
      'index',
      'deskew',
      'enhance_contrast',
      'enhanceContrast',
      'detect_tables',
      'detectTables',
    };
    for (final key in options.keys) {
      if (!allowedOptionKeys.contains(key)) {
        throw ApiHttpException(
          400,
          'invalid_request',
          'Неизвестная опция OCR «$key» в поле «options» '
              '(допустимо: max_side_len, do_angle, preprocess, dpi, index, '
              'deskew, enhance_contrast, detect_tables).',
        );
      }
    }
    final maxSideLen =
        _asOptionalInt(
          _firstPresent(options, const <String>['max_side_len', 'maxSideLen']),
          'options.max_side_len',
          min: 640,
          max: 4096,
        ) ??
        2048;
    final deskew =
        _asOptionalBool(
          _firstPresent(options, const <String>['deskew']),
          'options.deskew',
        ) ??
        false;
    final enhanceContrast =
        _asOptionalBool(
          _firstPresent(options, const <String>[
            'enhance_contrast',
            'enhanceContrast',
          ]),
          'options.enhance_contrast',
        ) ??
        false;
    final detectTables =
        _asOptionalBool(
          _firstPresent(options, const <String>[
            'detect_tables',
            'detectTables',
          ]),
          'options.detect_tables',
        ) ??
        false;
    final doAngleOption = _asOptionalBool(
      _firstPresent(options, const <String>['do_angle', 'doAngle']),
      'options.do_angle',
    );
    final preprocessOption = _asOptionalBool(
      _firstPresent(options, const <String>['preprocess']),
      'options.preprocess',
    );
    final doAngle = doAngleOption ?? deskew;
    final preprocess = preprocessOption ?? (deskew || enhanceContrast);
    final dpi =
        _asOptionalInt(
          _firstPresent(options, const <String>['dpi']),
          'options.dpi',
          min: 72,
          max: 600,
        ) ??
        200;
    final index =
        _asOptionalBool(
          _firstPresent(options, const <String>['index']),
          'options.index',
        ) ??
        true;
    final String kind;
    if (detectTables) {
      if (formatIsSearchable) {
        throw const ApiHttpException(
          400,
          'invalid_request',
          'Параметр options.detect_tables несовместим с '
              'output_format searchable_pdf: укажите output_format tables '
              'или text.',
        );
      }
      kind = 'ocr.tables';
    } else if (formatIsSearchable) {
      kind = 'ocr.searchablePdf';
    } else if (formatIsTables) {
      kind = 'ocr.tables';
    } else {
      kind = 'ocr.recognize';
    }
    final input = <String, Object?>{
      'source': sourcePath,
      'language': language,
      'maxSideLen': maxSideLen,
      'doAngle': doAngle,
      'preprocess': preprocess,
      'dpi': dpi,
      'extractRequisites': extractEntities ?? true,
      'index': index,
      'outputDir': ?outputDir,
    };
    return _enqueue(kind: kind, input: input);
  }

  String _selectOcrLanguage(Object? raw) {
    final tokens = <String>[];
    if (raw == null) {
      return 'cyrillic';
    }
    if (raw is String) {
      tokens.addAll(
        raw
            .toLowerCase()
            .split(RegExp(r'[\s,;+]+'))
            .where((token) => token.isNotEmpty),
      );
    } else if (raw is List) {
      for (var i = 0; i < raw.length; i++) {
        final item = raw[i];
        if (item is! String) {
          throw ApiHttpException(
            400,
            'invalid_request',
            'Элемент languages[$i] должен быть строкой с кодом языка.',
          );
        }
        tokens.addAll(
          item
              .toLowerCase()
              .split(RegExp(r'[\s,;+]+'))
              .where((token) => token.isNotEmpty),
        );
      }
    } else {
      throw const ApiHttpException(
        400,
        'invalid_request',
        'Поле «languages» должно быть массивом строк или строкой.',
      );
    }
    final normalized = <String>{};
    for (final token in tokens) {
      if (token == 'ru' ||
          token == 'rus' ||
          token == 'russian' ||
          token == 'cyrillic' ||
          token == 'русский' ||
          token == 'кириллица') {
        normalized.add('ru');
      } else if (token == 'en' ||
          token == 'eng' ||
          token == 'english' ||
          token == 'lat' ||
          token == 'latin') {
        normalized.add('en');
      } else if (token == 'mixed' || token == 'ru+en' || token == 'ru-en') {
        normalized.add('mixed');
      } else {
        throw ApiHttpException(
          400,
          'invalid_request',
          'Неизвестный код языка OCR «$token» (допустимо: ru, en, mixed).',
        );
      }
    }
    if (normalized.isEmpty) return 'cyrillic';
    if (normalized.contains('mixed')) return 'mixed';
    if (normalized.length > 1) return 'mixed';
    if (normalized.contains('en')) return 'english';
    return 'cyrillic';
  }

  /// Разбирает уровень PDF/A (`1b`, `2b`, `2u`, `3b`, `PDF/A-2b`, ...).
  String? _parsePdfaLevel(Object? raw, String field) {
    if (raw == null) return null;
    if (raw is! String) {
      throw ApiHttpException(
        400,
        'invalid_request',
        'Поле «$field» должно быть строкой с уровнем PDF/A (1b, 2b, 2u, 3b).',
      );
    }
    final text = raw.trim().toLowerCase();
    if (text.isEmpty) {
      throw ApiHttpException(
        400,
        'invalid_request',
        'Поле «$field» не должно быть пустым.',
      );
    }
    final match = RegExp(r'^(?:pdf/?a[-_/]?)?([123][bu])$').firstMatch(text);
    if (match == null) {
      throw ApiHttpException(
        400,
        'invalid_request',
        'Некорректный уровень PDF/A «$raw» в поле «$field» '
            '(допустимо: 1b, 2b, 2u, 3b или PDF/A-2b).',
      );
    }
    return match.group(1);
  }

  Future<_ApiReply> _handleConvertJob(
    Map<String, Object?> body,
    List<String> auditPaths,
  ) async {
    final sourcePath = await _requireExistingFile(
      body['source_path'],
      'source_path',
      auditPaths: auditPaths,
    );
    final targetRaw = _requireStringValue(
      body['target_format'],
      'target_format',
    );
    var target = targetRaw.trim().toLowerCase();
    while (target.startsWith('.')) {
      target = target.substring(1);
    }
    final pdfaMatch = RegExp(r'^(?:pdf/?a|pdfa)(?:[-_/]?([123][bu]))?$')
        .firstMatch(target);
    final isPdfaTarget = pdfaMatch != null;
    if (!isPdfaTarget &&
        (target.isEmpty ||
            !RegExp(r'^[a-z0-9][a-z0-9._-]*$').hasMatch(target))) {
      throw ApiHttpException(
        400,
        'invalid_request',
        'Поле «target_format» содержит недопустимый формат «$targetRaw».',
      );
    }
    if (!isPdfaTarget && body['pdfa_level'] != null) {
      throw const ApiHttpException(
        400,
        'invalid_request',
        'Параметр «pdfa_level» допустим только для target_format '
            '«pdfa» или «pdf/a».',
      );
    }
    if (body['rasterize_fallback_dpi'] != null) {
      _requireIntValue(
        body['rasterize_fallback_dpi'],
        'rasterize_fallback_dpi',
      );
      throw const ApiHttpException(
        400,
        'unsupported_option',
        'Параметр «rasterize_fallback_dpi» не поддерживается заданием '
            'convert.file; сначала выполните конвертацию в PDF, затем '
            'сжатие/растеризацию отдельным заданием.',
      );
    }
    final outputDir = _optionalOutputDir(
      body['output_dir'],
      auditPaths: auditPaths,
    );
    final isPdfSource = p.extension(sourcePath).toLowerCase() == '.pdf';
    if (isPdfaTarget && body['target_size_kb'] != null) {
      throw const ApiHttpException(
        400,
        'invalid_request',
        'Параметр «target_size_kb» не поддерживается для target_format PDF/A: '
            'сначала выполните конвертацию в PDF/A, затем сожмите файл '
            'отдельным заданием.',
      );
    }
    if (isPdfaTarget) {
      final targetLevel = pdfaMatch.group(1);
      final explicitLevel = _parsePdfaLevel(body['pdfa_level'], 'pdfa_level');
      if (targetLevel != null &&
          explicitLevel != null &&
          targetLevel != explicitLevel) {
        throw ApiHttpException(
          400,
          'invalid_request',
          'Уровень PDF/A в target_format ($targetLevel) не совпадает с '
              'pdfa_level ($explicitLevel).',
        );
      }
      final level = explicitLevel ?? targetLevel ?? '2b';
      if (!isPdfSource) {
        throw const ApiHttpException(
          400,
          'invalid_request',
          'Конвертация в PDF/A (pdf.toPdfA) поддерживается только для '
              'PDF-источников. Для других форматов сначала конвертируйте '
              'документ в PDF (target_format «pdf»), затем в PDF/A.',
        );
      }
      return _enqueue(
        kind: 'pdf.toPdfA',
        input: <String, Object?>{
          'source': sourcePath,
          'conformance': level,
          'outputDir': ?outputDir,
        },
      );
    }
    if (body['target_size_kb'] != null) {
      final kb = _requireIntValue(body['target_size_kb'], 'target_size_kb');
      if (kb <= 0) {
        throw const ApiHttpException(
          400,
          'invalid_request',
          'Поле «target_size_kb» должно быть больше нуля.',
        );
      }
      if (!isPdfSource) {
        throw const ApiHttpException(
          400,
          'invalid_request',
          'Параметр «target_size_kb» поддерживается только для PDF-файлов; '
              'используйте /api/v1/jobs/compress для PDF.',
        );
      }
      return _enqueue(
        kind: 'pdf.compress',
        input: <String, Object?>{
          'source': sourcePath,
          'targetBytes': kb * 1024,
          'outputDir': ?outputDir,
        },
      );
    }
    final sheetName = _asOptionalString(body['sheet_name'], 'sheet_name');
    final input = <String, Object?>{
      'source': sourcePath,
      'targetFormat': target,
      'outputDir': ?outputDir,
      'sheetName': ?sheetName,
    };
    return _enqueue(kind: 'convert.file', input: input);
  }

  Future<_ApiReply> _handleCompressJob(
    Map<String, Object?> body,
    List<String> auditPaths,
  ) async {
    final sourcePath = await _requireExistingFile(
      body['source_path'],
      'source_path',
      auditPaths: auditPaths,
    );
    if (!sourcePath.toLowerCase().endsWith('.pdf')) {
      throw const ApiHttpException(
        400,
        'invalid_request',
        'Сжатие поддерживается только для PDF-файлов.',
      );
    }
    final outputDir = _optionalOutputDir(
      body['output_dir'],
      auditPaths: auditPaths,
    );
    final presetRaw = _asOptionalString(body['preset'], 'preset');
    final preset = (presetRaw ?? 'office').toLowerCase();
    if (!const <String>{
      'screen',
      'office',
      'ebook',
      'print',
      'prepress',
    }.contains(preset)) {
      throw ApiHttpException(
        400,
        'invalid_request',
        'Неизвестный пресет сжатия «$presetRaw» '
            '(допустимо: screen, office, ebook, print, prepress).',
      );
    }
    int? targetBytes;
    if (body.containsKey('max_size_bytes') && body['max_size_bytes'] != null) {
      targetBytes = _requireIntValue(body['max_size_bytes'], 'max_size_bytes');
      if (targetBytes <= 0) {
        throw const ApiHttpException(
          400,
          'invalid_request',
          'Поле «max_size_bytes» должно быть больше нуля.',
        );
      }
    } else if (body.containsKey('target_size_kb') &&
        body['target_size_kb'] != null) {
      final kb = _requireIntValue(body['target_size_kb'], 'target_size_kb');
      if (kb <= 0) {
        throw const ApiHttpException(
          400,
          'invalid_request',
          'Поле «target_size_kb» должно быть больше нуля.',
        );
      }
      targetBytes = kb * 1024;
    }
    final jpegQuality = _asOptionalInt(body['jpeg_quality'], 'jpeg_quality');
    final dpi = _asOptionalInt(body['dpi'], 'dpi');
    final bitonal = body['bitonal_optimize'];
    if (bitonal != null && bitonal is! bool) {
      throw const ApiHttpException(
        400,
        'invalid_request',
        'Поле «bitonal_optimize» должно быть логическим.',
      );
    }
    final linearize = body['linearize'];
    if (linearize != null && linearize is! bool) {
      throw const ApiHttpException(
        400,
        'invalid_request',
        'Поле «linearize» должно быть логическим.',
      );
    }
    final input = <String, Object?>{
      'source': sourcePath,
      'preset': preset,
      'targetBytes': ?targetBytes,
      'outputDir': ?outputDir,
      'jpegQuality': ?jpegQuality,
      'dpi': ?dpi,
      if (bitonal is bool) 'bitonalOptimize': bitonal,
      if (linearize is bool) 'linearize': linearize,
    };
    return _enqueue(kind: 'pdf.compress', input: input);
  }

  Future<_ApiReply> _handleMergeJob(
    Map<String, Object?> body,
    List<String> auditPaths,
  ) async {
    final raw = body['source_paths'] ?? body['inputs'];
    if (raw is! List || raw.isEmpty) {
      throw const ApiHttpException(
        400,
        'invalid_request',
        'Поле «source_paths» должно быть непустым массивом путей.',
      );
    }
    if (raw.length < 2) {
      throw const ApiHttpException(
        400,
        'invalid_request',
        'Для объединения нужно не менее двух PDF-файлов.',
      );
    }
    if (raw.length > 100) {
      throw const ApiHttpException(
        400,
        'invalid_request',
        'Слишком много файлов для объединения (максимум 100).',
      );
    }
    final sources = <String>[];
    for (var i = 0; i < raw.length; i++) {
      final item = raw[i];
      if (item is! String || item.trim().isEmpty) {
        throw ApiHttpException(
          400,
          'invalid_request',
          'Элемент «source_paths[$i]» должен быть непустой строкой.',
        );
      }
      final path = await _requireExistingFile(
        item,
        'source_paths[$i]',
        auditPaths: auditPaths,
      );
      if (!path.toLowerCase().endsWith('.pdf')) {
        throw ApiHttpException(
          400,
          'invalid_request',
          'Объединять можно только PDF-файлы: $item',
        );
      }
      sources.add(path);
    }
    final outputDir = _optionalOutputDir(
      body['output_dir'],
      auditPaths: auditPaths,
    );
    final input = <String, Object?>{
      'sources': sources,
      'outputDir': ?outputDir,
    };
    return _enqueue(kind: 'pdf.merge', input: input);
  }

  Future<_ApiReply> _handleDiffJob(
    Map<String, Object?> body,
    List<String> auditPaths,
  ) async {
    final original = await _requireExistingFile(
      body['source_path_original'],
      'source_path_original',
      auditPaths: auditPaths,
    );
    final modified = await _requireExistingFile(
      body['source_path_modified'],
      'source_path_modified',
      auditPaths: auditPaths,
    );
    final outputDir = _optionalOutputDir(
      body['output_dir'],
      auditPaths: auditPaths,
    );
    final extA = p.extension(original).toLowerCase();
    final extB = p.extension(modified).toLowerCase();
    if (extA == '.pdf' && extB == '.pdf') {
      final modeRaw = _asOptionalString(body['mode'], 'mode');
      final granularityRaw =
          _asOptionalString(body['granularity'], 'granularity') ??
          _asOptionalString(body['text_mode'], 'text_mode') ??
          _asOptionalString(body['textMode'], 'textMode');
      final renderOverlay = _asOptionalBool(
        body['render_visual_overlay'],
        'render_visual_overlay',
      );
      String? mode = modeRaw?.toLowerCase();
      if (mode != null &&
          mode != 'text' &&
          mode != 'visual' &&
          mode != 'both') {
        throw const ApiHttpException(
          400,
          'invalid_request',
          'Поле «mode» должно быть text, visual или both.',
        );
      }
      mode ??= renderOverlay == false ? 'text' : 'both';
      String? textMode;
      if (granularityRaw != null) {
        final granularity = granularityRaw.toLowerCase();
        if (granularity == 'word' || granularity == 'words') {
          textMode = 'words';
        } else if (granularity == 'char' ||
            granularity == 'chars' ||
            granularity == 'character') {
          textMode = 'chars';
        } else {
          throw const ApiHttpException(
            400,
            'invalid_request',
            'Поле «granularity» должно быть word или char.',
          );
        }
      }
      final dpi = _asOptionalInt(body['dpi'], 'dpi', min: 24, max: 300);
      final input = <String, Object?>{
        'sources': <String>[original, modified],
        'mode': mode,
        'textMode': ?textMode,
        'dpi': ?dpi,
        'outputDir': ?outputDir,
      };
      return _enqueue(kind: 'pdf.diff', input: input);
    }
    if (extA == '.xlsx' && extB == '.xlsx') {
      return _enqueue(
        kind: 'spreadsheet.diff',
        input: <String, Object?>{
          'left': original,
          'right': modified,
          'outputDir': ?outputDir,
        },
      );
    }
    if (extA == '.csv' && extB == '.csv') {
      throw const ApiHttpException(
        400,
        'invalid_request',
        'Сравнение CSV не поддерживается обработчиком spreadsheet.diff: '
            'требуется пара файлов XLSX.',
      );
    }
    throw ApiHttpException(
      400,
      'invalid_request',
      'Сравнение поддерживается только для пар PDF→PDF или XLSX→XLSX '
          '(получено ${extA.isEmpty ? 'без расширения' : extA} и '
          '${extB.isEmpty ? 'без расширения' : extB}).',
    );
  }

  Future<_ApiReply> _handleRedactJob(
    Map<String, Object?> body,
    List<String> auditPaths,
  ) async {
    final sourcePath = await _requireExistingFile(
      body['source_path'],
      'source_path',
      auditPaths: auditPaths,
    );
    final outputDir = _optionalOutputDir(
      body['output_dir'],
      auditPaths: auditPaths,
    );
    final fillArgb = _parseFillColor(body['fill_color']);
    final rules = _asOptionalMap(body['rules'], 'rules');
    final customPatterns = <String>[];
    final customRegex = rules['custom_regex'];
    if (customRegex != null) {
      if (customRegex is! List) {
        throw const ApiHttpException(
          400,
          'invalid_request',
          'Поле «rules.custom_regex» должно быть массивом строк.',
        );
      }
      if (customRegex.length > 32) {
        throw const ApiHttpException(
          400,
          'invalid_request',
          'Поле «rules.custom_regex» содержит слишком много правил '
              '(максимум 32).',
        );
      }
      for (var i = 0; i < customRegex.length; i++) {
        final item = customRegex[i];
        if (item is! String) {
          throw ApiHttpException(
            400,
            'invalid_request',
            'Элемент rules.custom_regex[$i] должен быть строкой.',
          );
        }
        final pattern = item.trim();
        if (pattern.isEmpty) {
          throw ApiHttpException(
            400,
            'invalid_request',
            'Элемент rules.custom_regex[$i] не должен быть пустым.',
          );
        }
        if (pattern.length > 512) {
          throw ApiHttpException(
            400,
            'invalid_request',
            'Элемент rules.custom_regex[$i] длиннее 512 символов.',
          );
        }
        try {
          RegExp(pattern);
        } on FormatException catch (error) {
          throw ApiHttpException(
            400,
            'invalid_request',
            'Некорректное регулярное выражение в rules.custom_regex[$i]: '
                '${error.message}',
          );
        }
        customPatterns.add(pattern);
      }
    }
    final piiTypes = <String>[];
    void addPiiType(String rawName, String field) {
      final canonical = _canonicalPiiType(rawName, field);
      if (!piiTypes.contains(canonical)) piiTypes.add(canonical);
    }

    const ruleFlags = <String, String>{
      'redact_inn': 'inn',
      'redact_snils': 'snils',
      'redact_passport': 'passportRf',
      'redact_email': 'email',
      'redact_phone': 'phone',
      'redact_card': 'bankCard',
      'redact_bank_card': 'bankCard',
      'redact_ogrn': 'ogrn',
      'redact_account': 'bankAccount',
      'redact_bank_account': 'bankAccount',
    };
    for (final entry in ruleFlags.entries) {
      final value = _asOptionalBool(rules[entry.key], 'rules.${entry.key}');
      if (value == true) addPiiType(entry.value, 'rules.${entry.key}');
    }
    final piiTypesRaw = rules['pii_types'];
    if (piiTypesRaw != null) {
      if (piiTypesRaw is! List) {
        throw const ApiHttpException(
          400,
          'invalid_request',
          'Поле «rules.pii_types» должно быть массивом строк.',
        );
      }
      for (var i = 0; i < piiTypesRaw.length; i++) {
        final item = piiTypesRaw[i];
        if (item is! String) {
          throw ApiHttpException(
            400,
            'invalid_request',
            'Элемент rules.pii_types[$i] должен быть строкой.',
          );
        }
        addPiiType(item, 'rules.pii_types[$i]');
      }
    }
    final regions = <Map<String, Object?>>[];
    final manualRaw = body['manual_regions'];
    if (manualRaw != null) {
      if (manualRaw is! List) {
        throw const ApiHttpException(
          400,
          'invalid_request',
          'Поле «manual_regions» должно быть массивом.',
        );
      }
      for (var i = 0; i < manualRaw.length; i++) {
        final raw = manualRaw[i];
        final fieldPrefix = 'manual_regions[$i]';
        if (raw is! Map) {
          throw ApiHttpException(
            400,
            'invalid_request',
            'Область $fieldPrefix должна быть объектом.',
          );
        }
        final map = <String, Object?>{
          for (final entry in raw.entries) '${entry.key}': entry.value,
        };
        final page = _requireIntValue(map['page'], '$fieldPrefix.page');
        if (page < 1) {
          throw ApiHttpException(
            400,
            'invalid_request',
            'Поле «$fieldPrefix.page» должно быть ≥ 1 '
                '(нумерация страниц с 1).',
          );
        }
        final x = _requireFiniteValue(map['x'], '$fieldPrefix.x');
        final y = _requireFiniteValue(map['y'], '$fieldPrefix.y');
        final width = _requireFiniteValue(map['width'], '$fieldPrefix.width');
        final height = _requireFiniteValue(
          map['height'],
          '$fieldPrefix.height',
        );
        if (x < 0 || y < 0) {
          throw ApiHttpException(
            400,
            'invalid_request',
            'Координаты области $fieldPrefix не могут быть отрицательными.',
          );
        }
        if (width <= 0 || height <= 0) {
          throw ApiHttpException(
            400,
            'invalid_request',
            'Размеры области $fieldPrefix должны быть положительными.',
          );
        }
        final label = _asOptionalString(map['label'], '$fieldPrefix.label');
        regions.add(<String, Object?>{
          'pageIndex': page - 1,
          'left': x,
          'top': y,
          'right': x + width,
          'bottom': y + height,
          'fillArgb': fillArgb,
          'label': ?label,
        });
      }
    }
    final autoPii = piiTypes.isNotEmpty;
    if (!autoPii && regions.isEmpty && customPatterns.isEmpty) {
      throw const ApiHttpException(
        400,
        'invalid_request',
        'Не заданы правила редакции (rules) или области (manual_regions).',
      );
    }
    return _enqueue(
      kind: 'pdf.redact',
      input: <String, Object?>{
        'source': sourcePath,
        'autoPii': autoPii,
        if (piiTypes.isNotEmpty) 'piiTypes': piiTypes,
        if (customPatterns.isNotEmpty) 'customRegex': customPatterns,
        if (regions.isNotEmpty) 'regions': regions,
        'outputDir': ?outputDir,
      },
    );
  }

  String _canonicalPiiType(String raw, String field) {
    final key = raw.trim().toLowerCase().replaceAll(RegExp(r'[_\s-]+'), '');
    final String? canonical;
    if (key == 'email') {
      canonical = 'email';
    } else if (key == 'phone') {
      canonical = 'phone';
    } else if (key == 'bankcard' || key == 'card') {
      canonical = 'bankCard';
    } else if (key == 'ogrn') {
      canonical = 'ogrn';
    } else if (key == 'inn') {
      canonical = 'inn';
    } else if (key == 'snils') {
      canonical = 'snils';
    } else if (key == 'passportrf' || key == 'passport') {
      canonical = 'passportRf';
    } else if (key == 'bankaccount' || key == 'account') {
      canonical = 'bankAccount';
    } else {
      canonical = null;
    }
    if (canonical == null) {
      throw ApiHttpException(
        400,
        'invalid_request',
        'Неизвестный тип PII «$raw» в поле «$field» (допустимо: email, phone, '
            'bankCard, ogrn, inn, snils, passportRf, bankAccount).',
      );
    }
    return canonical;
  }

  int _parseFillColor(Object? raw) {
    if (raw == null) return 0xFF000000;
    if (raw is int) return raw & 0xFFFFFFFF;
    if (raw is String) {
      var text = raw.trim();
      if (text.startsWith('#')) text = text.substring(1);
      if (text.length == 6) text = 'FF$text';
      if (text.length == 8) {
        final parsed = int.tryParse(text, radix: 16);
        if (parsed != null) return parsed & 0xFFFFFFFF;
      }
    }
    throw const ApiHttpException(
      400,
      'invalid_request',
      'Поле «fill_color» должно быть цветом вида #RRGGBB или #AARRGGBB.',
    );
  }

  Future<_ApiReply> _handleTranscribeJob(
    Map<String, Object?> body,
    List<String> auditPaths,
  ) async {
    final sourcePath = await _requireExistingFile(
      body['source_path'],
      'source_path',
      auditPaths: auditPaths,
    );
    final outputDir = _optionalOutputDir(
      body['output_dir'],
      auditPaths: auditPaths,
    );
    final modelRaw = _asOptionalString(body['model'], 'model');
    final modelPathRaw = _asOptionalString(body['model_path'], 'model_path');
    if (modelRaw != null && modelPathRaw != null) {
      throw const ApiHttpException(
        400,
        'invalid_request',
        'Укажите что-то одно: «model» (small/medium) или «model_path» '
            '(путь к файлу модели).',
      );
    }
    String? resolvedModelPath;
    if (modelRaw != null) {
      final value = modelRaw.trim().toLowerCase();
      if (value != 'small' && value != 'medium') {
        throw ApiHttpException(
          400,
          'invalid_request',
          'Поле «model» должно быть small или medium (получено «$modelRaw»).',
        );
      }
      resolvedModelPath = value;
    } else if (modelPathRaw != null) {
      resolvedModelPath = await _requireExistingFile(
        modelPathRaw,
        'model_path',
        auditPaths: auditPaths,
      );
    }
    final languageRaw =
        _asOptionalString(body['language'], 'language') ?? 'auto';
    final language = languageRaw.toLowerCase().replaceAll('_', '-');
    if (language != 'auto' &&
        !RegExp(r'^[a-z]{2,3}(-[a-z0-9]{2,8})?$').hasMatch(language)) {
      throw ApiHttpException(
        400,
        'invalid_request',
        'Некорректный код языка «$languageRaw» (ожидается auto, ru, en и т.п.).',
      );
    }
    final translate = _asOptionalBool(body['translate'], 'translate') ?? false;
    final threads = _asOptionalInt(
      body['threads'],
      'threads',
      min: 1,
      max: 256,
    );
    var wantTxt = false;
    var wantSrt = false;
    var wantVtt = false;
    var wantMd = false;
    void applyFormatToken(String raw, String field) {
      final value = raw.trim().toLowerCase();
      if (value.isEmpty) return;
      if (value == 'txt') {
        wantTxt = true;
      } else if (value == 'srt') {
        wantSrt = true;
      } else if (value == 'vtt') {
        wantVtt = true;
      } else if (value == 'md' || value == 'markdown') {
        wantMd = true;
      } else {
        throw ApiHttpException(
          400,
          'invalid_request',
          'Неизвестный формат транскрибации «$raw» в поле «$field» '
              '(допустимо: txt, md, srt, vtt).',
        );
      }
    }

    void applyFormatField(Object? raw, String field) {
      if (raw is String) {
        final parts = raw.split(',');
        var any = false;
        for (final part in parts) {
          final value = part.trim();
          if (value.isEmpty) continue;
          any = true;
          applyFormatToken(value, field);
        }
        if (!any) {
          throw ApiHttpException(
            400,
            'invalid_request',
            'Поле «$field» не должно быть пустым.',
          );
        }
      } else if (raw is List) {
        if (raw.isEmpty) {
          throw ApiHttpException(
            400,
            'invalid_request',
            'Поле «$field» не должно быть пустым массивом.',
          );
        }
        for (var i = 0; i < raw.length; i++) {
          final item = raw[i];
          if (item is! String) {
            throw ApiHttpException(
              400,
              'invalid_request',
              'Элемент $field[$i] должен быть строкой.',
            );
          }
          for (final part in item.split(',')) {
            final value = part.trim();
            if (value.isEmpty) continue;
            applyFormatToken(value, '$field[$i]');
          }
        }
      } else {
        throw ApiHttpException(
          400,
          'invalid_request',
          'Поле «$field» должно быть строкой или массивом строк '
              '(txt, md, srt, vtt).',
        );
      }
    }

    final hasFormat = body['format'] != null;
    final hasFormats = body['formats'] != null;
    if (!hasFormat && !hasFormats) {
      wantTxt = true;
      wantSrt = true;
    } else {
      if (hasFormat) applyFormatField(body['format'], 'format');
      if (hasFormats) applyFormatField(body['formats'], 'formats');
    }
    if (!wantTxt && !wantSrt && !wantVtt && !wantMd) {
      throw const ApiHttpException(
        400,
        'invalid_request',
        'Не выбран ни один формат расшифровки (txt, md, srt, vtt).',
      );
    }
    return _enqueue(
      kind: 'speech.transcribe',
      input: <String, Object?>{
        'source': sourcePath,
        'language': language,
        'translate': translate,
        'threads': ?threads,
        'modelPath': ?resolvedModelPath,
        'txt': wantTxt,
        'srt': wantSrt,
        'vtt': wantVtt,
        'md': wantMd,
        'outputDir': ?outputDir,
      },
    );
  }

  Future<_ApiReply> _handleMailMergeJob(
    Map<String, Object?> body,
    List<String> auditPaths,
  ) async {
    final template = await _requireExistingFile(
      body['template_path'],
      'template_path',
      auditPaths: auditPaths,
    );
    final data = await _requireExistingFile(
      body['data_path'],
      'data_path',
      auditPaths: auditPaths,
    );
    await _ensureFileSizeAtMost(
      template,
      _maxMailMergeTemplateBytes,
      field: 'template_path',
      label: 'Шаблон mail-merge',
    );
    await _ensureFileSizeAtMost(
      data,
      _maxMailMergeDataBytes,
      field: 'data_path',
      label: 'Таблица данных mail-merge',
    );
    final outputDir = _optionalOutputDir(
      body['output_dir'],
      auditPaths: auditPaths,
    );
    final fileNameTemplate = _asOptionalString(
      body['file_name_template'],
      'file_name_template',
    );
    final sheetName = _asOptionalString(body['sheet_name'], 'sheet_name');
    return _enqueue(
      kind: 'spreadsheet.mailMerge',
      input: <String, Object?>{
        'template': template,
        'data': data,
        'outputDir': ?outputDir,
        'fileNameTemplate': ?fileNameTemplate,
        'sheetName': ?sheetName,
      },
    );
  }

  Future<_ApiReply> _handlePipelineJob(
    Map<String, Object?> body,
    String presetId,
    List<String> auditPaths,
  ) async {
    final key = presetId.trim();
    if (key.isEmpty) {
      throw const ApiHttpException(
        404,
        'preset_not_found',
        'Идентификатор пайплайна не указан.',
      );
    }
    final pipelines = await database.listPipelines();
    Pipeline? pipeline;
    for (final item in pipelines) {
      if (item.id == key) {
        pipeline = item;
        break;
      }
    }
    if (pipeline == null) {
      for (final item in pipelines) {
        if (item.name == key) {
          pipeline = item;
          break;
        }
      }
    }
    if (pipeline == null) {
      throw ApiHttpException(
        404,
        'preset_not_found',
        'Пайплайн «$key» не найден.',
      );
    }
    final inputs = <String>[];
    final inputsRaw = body['inputs'];
    final sourceRaw = body['source_path'];
    if (inputsRaw != null) {
      if (inputsRaw is! List) {
        throw const ApiHttpException(
          400,
          'invalid_request',
          'Поле «inputs» должно быть массивом путей к файлам.',
        );
      }
      if (inputsRaw.isEmpty) {
        throw const ApiHttpException(
          400,
          'invalid_request',
          'Поле «inputs» не должно быть пустым.',
        );
      }
      for (var i = 0; i < inputsRaw.length; i++) {
        inputs.add(
          await _requireExistingFile(
            inputsRaw[i],
            'inputs[$i]',
            auditPaths: auditPaths,
          ),
        );
      }
    } else if (sourceRaw != null) {
      inputs.add(
        await _requireExistingFile(
          sourceRaw,
          'source_path',
          auditPaths: auditPaths,
        ),
      );
    } else {
      throw const ApiHttpException(
        400,
        'invalid_request',
        'Укажите «inputs» (массив путей) или «source_path» (один файл).',
      );
    }
    final outputDir = _optionalOutputDir(
      body['output_dir'],
      auditPaths: auditPaths,
    );
    if (outputDir == null) {
      throw const ApiHttpException(
        400,
        'invalid_request',
        'Поле «output_dir» обязательно для запуска пайплайна.',
      );
    }
    final variables = _asOptionalMap(body['variables'], 'variables');
    final stopOnErrorRaw = body['stop_on_error'] ?? body['stopOnError'];
    final stopOnError =
        _asOptionalBool(stopOnErrorRaw, 'stop_on_error') ?? true;
    final threads = _asOptionalInt(
      body['threads'],
      'threads',
      min: 1,
      max: 256,
    );
    return _enqueue(
      kind: 'pipeline.run',
      pipelineId: pipeline.id,
      input: <String, Object?>{
        'pipelineId': pipeline.id,
        'inputs': inputs,
        'outputDir': outputDir,
        'variables': variables,
        'stopOnError': stopOnError,
        'threads': ?threads,
      },
    );
  }

  Future<_ApiReply> _handleJobStatus(String jobId) async {
    final id = jobId.trim();
    if (id.isEmpty) {
      throw const ApiHttpException(404, 'not_found', 'Задание не найдено.');
    }
    final job = await database.jobById(id);
    if (job == null) {
      throw ApiHttpException(404, 'not_found', 'Задание «$id» не найдено.');
    }
    return _ApiReply.json(200, jobToApiJson(job));
  }

  /* ------------------------------------------------------ verify-signature */

  Future<_ApiReply> _handleVerifySignature(
    Map<String, Object?> body,
    List<String> auditPaths,
  ) async {
    final sourcePath = await _requireExistingFile(
      body['source_path'],
      'source_path',
      auditPaths: auditPaths,
    );
    final detachedRaw = _asOptionalString(
      body['detached_signature_path'],
      'detached_signature_path',
    );
    String? detachedPath;
    if (detachedRaw != null) {
      detachedPath = await _requireExistingFile(
        detachedRaw,
        'detached_signature_path',
        auditPaths: auditPaths,
      );
    }
    if (detachedPath != null) {
      await _ensureFileSizeAtMost(
        detachedPath,
        _maxSignatureBytes,
        field: 'detached_signature_path',
        label: 'Файл откреплённой подписи',
      );
    }
    final sourceExt = p.extension(sourcePath).toLowerCase();
    if (sourceExt == '.p7s' || sourceExt == '.sig') {
      await _ensureFileSizeAtMost(
        sourcePath,
        _maxSignatureBytes,
        field: 'source_path',
        label: 'Файл подписи',
      );
    }
    final applyStamp =
        _asOptionalBool(body['apply_stamp'], 'apply_stamp') ?? false;
    final outputDir = _optionalOutputDir(
      body['output_dir'],
      auditPaths: auditPaths,
    );
    final sourceFile = File(sourcePath);
    final handler = verifySignatureHandler;
    if (handler != null) {
      final result = await handler(
        sourceFile,
        detachedSignature: detachedPath,
        applyStamp: applyStamp,
      );
      return _ApiReply.json(200, result);
    }
    final verification = await _verifySignatureInternal(
      sourceFile: sourceFile,
      detachedPath: detachedPath,
    );
    if (!applyStamp) return _ApiReply.json(200, verification);
    if (p.extension(sourcePath).toLowerCase() != '.pdf') {
      throw const ApiHttpException(
        400,
        'invalid_request',
        'Штамп ЭП (apply_stamp) поддерживается только для PDF-документов.',
      );
    }
    final lines = _stampLinesFromVerification(verification);
    if (lines.isEmpty) {
      throw const ApiHttpException(
        400,
        'invalid_request',
        'Не удалось извлечь реквизиты подписи для штампа (подписанты не найдены).',
      );
    }
    try {
      final jobId = await queue.enqueue(
        JobRequest(
          kind: 'pdf.signatureStamp',
          input: <String, Object?>{
            'source': sourcePath,
            'lines': lines,
            'outputDir': ?outputDir,
          },
        ),
      );
      return _ApiReply.json(202, <String, Object?>{
        ...verification,
        'job_id': jobId,
        'status': JobStatus.queued,
        'created_at': _isoNow(),
        'estimated_duration_sec': await _estimateDurationSeconds(
          'pdf.signatureStamp',
          <String, Object?>{'source': sourcePath},
        ),
      });
    } on EngineException catch (error) {
      throw ApiHttpException(
        501,
        'apply_stamp_unavailable',
        'Штамп ЭП недоступен: обработчик pdf.signatureStamp не зарегистрирован '
            '(${error.message}).',
      );
    }
  }

  Future<Map<String, Object?>> _verifySignatureInternal({
    required File sourceFile,
    required String? detachedPath,
  }) async {
    final ext = p.extension(sourceFile.path).toLowerCase();
    if (detachedPath != null) {
      await _ensureFileSizeAtMost(
        detachedPath,
        _maxSignatureBytes,
        field: 'detached_signature_path',
        label: 'Файл откреплённой подписи',
      );
      final Uint8List sourceBytes = await sourceFile.readAsBytes();
      final Uint8List signatureBytes = await File(detachedPath).readAsBytes();
      CmsInspectionResult inspection;
      try {
        inspection = CmsInspector.inspect(
          cmsBytes: signatureBytes,
          detachedContent: sourceBytes,
        );
      } on FormatException catch (error) {
        throw ApiHttpException(
          400,
          'invalid_signature',
          'Не удалось разобрать CMS/PKCS#7 из detached_signature_path: '
              '${error.message}',
        );
      }
      return <String, Object?>{
        'valid': inspection.allValid,
        'source': sourceFile.path,
        'detached_signature': detachedPath,
        'signatures': <Map<String, Object?>>[
          _cmsSignatureToJson(inspection, kind: 'cms_detached'),
        ],
      };
    }
    if (ext == '.p7s' || ext == '.sig') {
      await _ensureFileSizeAtMost(
        sourceFile.path,
        _maxSignatureBytes,
        field: 'source_path',
        label: 'Файл подписи',
      );
      final signatureBytes = await sourceFile.readAsBytes();
      CmsInspectionResult inspection;
      try {
        inspection = CmsInspector.inspect(cmsBytes: signatureBytes);
      } on FormatException catch (error) {
        throw ApiHttpException(
          400,
          'invalid_signature',
          'Не удалось разобрать CMS/PKCS#7: ${error.message}',
        );
      }
      return <String, Object?>{
        'valid': inspection.allValid,
        'source': sourceFile.path,
        'signatures': <Map<String, Object?>>[
          _cmsSignatureToJson(
            inspection,
            kind: inspection.detached ? 'cms_detached' : 'cms_attached',
          ),
        ],
      };
    }
    if (ext != '.pdf') {
      throw const ApiHttpException(
        400,
        'invalid_request',
        'Для не-PDF файла укажите detached_signature_path (.sig/.p7s).',
      );
    }
    final List<PdfSignatureInspection> inspections;
    try {
      inspections = await PdfSignatureExtractor.inspectFile(sourceFile);
    } on Object catch (error) {
      throw ApiHttpException(
        400,
        'invalid_request',
        'Не удалось прочитать PDF: $error',
      );
    }
    final signatures = <Map<String, Object?>>[];
    for (final item in inspections) {
      final map = _cmsSignatureToJson(
        item.inspection,
        kind: 'pdf_embedded',
        fieldName: item.signature.fieldName,
        error: item.error,
      );
      map['valid'] = item.verified;
      signatures.add(map);
    }
    final valid =
        inspections.isNotEmpty && inspections.every((item) => item.verified);
    return <String, Object?>{
      'valid': valid,
      'source': sourceFile.path,
      'signatures': signatures,
      if (inspections.isEmpty)
        'message': 'Встроенные подписи в PDF не найдены.',
    };
  }

  Map<String, Object?> _cmsSignatureToJson(
    CmsInspectionResult? inspection, {
    required String kind,
    String? fieldName,
    String? error,
  }) {
    final signers = <Map<String, Object?>>[];
    if (inspection != null) {
      for (final signer in inspection.signers) {
        signers.add(<String, Object?>{
          'index': signer.index,
          'status': signer.status,
          'common_name': signer.commonName,
          'organization': signer.organization,
          'inn': signer.inn,
          'ogrn': signer.ogrn,
          'snils': signer.snils,
          'email': signer.email,
          'serial_hex': signer.serialHex,
          'not_before': signer.notBefore?.toUtc().toIso8601String(),
          'not_after': signer.notAfter?.toUtc().toIso8601String(),
          'digest_algorithm': signer.digestAlgorithm,
          'signature_algorithm': signer.signatureAlgorithm,
          'content_digest_valid': signer.contentDigestValid,
          'signature_valid': signer.signatureValid,
          'error': signer.error,
        });
      }
    }
    return <String, Object?>{
      'kind': kind,
      'field_name': ?fieldName,
      'valid': inspection?.allValid ?? false,
      'detached': inspection?.detached,
      'content_type_oid': inspection?.contentTypeOid,
      'certificate_count': inspection?.certificateCount ?? 0,
      'signers': signers,
      'error': error,
    };
  }

  List<String> _stampLinesFromVerification(Map<String, Object?> verification) {
    final lines = <String>[];
    void addLine(Object? value) {
      if (value is! String) return;
      final text = value.trim();
      if (text.isEmpty || lines.contains(text)) return;
      lines.add(text);
    }

    final signatures = verification['signatures'];
    if (signatures is! List) return lines;
    for (final signature in signatures) {
      if (signature is! Map) continue;
      final signers = signature['signers'];
      if (signers is! List) continue;
      for (final signer in signers) {
        if (signer is! Map) continue;
        addLine(signer['common_name']);
        addLine(signer['organization']);
        final status = signer['status'];
        if (status is String) {
          addLine(
            status == 'valid'
                ? 'Подпись действительна'
                : 'Подпись не подтверждена',
          );
        }
        final serial = signer['serial_hex'];
        if (serial is String && serial.trim().isNotEmpty) {
          addLine('Сертификат: ${serial.trim()}');
        }
        break;
      }
    }
    return lines;
  }

  /* ----------------------------------------------------------- LAN Drop */

  Future<_ApiReply> _handleLanDropShare(
    Map<String, Object?> body,
    List<String> auditPaths,
  ) async {
    final handler = lanDropShareHandler;
    if (handler == null) {
      throw const ApiHttpException(
        503,
        'lan_drop_unavailable',
        'Instant LAN Drop недоступен: обработчик lanDropShareHandler не настроен.',
      );
    }
    final prepared = <String, Object?>{...body};
    final rawPath = body['path'];
    final rawPaths = body['paths'];
    if (rawPath == null && rawPaths == null) {
      throw const ApiHttpException(
        400,
        'invalid_request',
        'Укажите «path» (файл) или «paths» (массив файлов).',
      );
    }
    if (rawPath != null) {
      prepared['path'] = await _requireExistingFile(
        rawPath,
        'path',
        auditPaths: auditPaths,
      );
    }
    if (rawPaths != null) {
      if (rawPaths is! List) {
        throw const ApiHttpException(
          400,
          'invalid_request',
          'Поле «paths» должно быть массивом путей к файлам.',
        );
      }
      if (rawPaths.isEmpty) {
        throw const ApiHttpException(
          400,
          'invalid_request',
          'Поле «paths» не должно быть пустым.',
        );
      }
      final normalized = <String>[];
      for (var i = 0; i < rawPaths.length; i++) {
        normalized.add(
          await _requireExistingFile(
            rawPaths[i],
            'paths[$i]',
            auditPaths: auditPaths,
          ),
        );
      }
      prepared['paths'] = normalized;
    }
    final ttl = _asOptionalInt(body['ttl_sec'], 'ttl_sec', min: 1, max: 86400);
    if (ttl != null) prepared['ttl_sec'] = ttl;
    final result = await handler(prepared);
    return _ApiReply.json(201, result);
  }

  /* ------------------------------------------------------- WebSocket */

  Future<void> _handleEventUpgrade(
    HttpRequest request, {
    required String clientIp,
    required String interfaceName,
  }) async {
    const operation = 'GET /api/v1/events';
    if (!WebSocketTransformer.isUpgradeRequest(request)) {
      await _recordAudit(
        clientIp: clientIp,
        interfaceName: interfaceName,
        operation: operation,
        paths: const <String>[],
        status: 400,
      );
      await _safeWriteReply(
        request,
        _ApiReply.error(
          400,
          'upgrade_required',
          'Ожидается WebSocket-подключение (заголовки Upgrade/Connection).',
        ),
      );
      return;
    }
    final WebSocket ws;
    try {
      ws = await WebSocketTransformer.upgrade(request);
    } on Object catch (error) {
      AppLogger.warn(
        _logTag,
        'Не удалось обновить соединение до WebSocket: ${error.runtimeType}',
      );
      await _recordAudit(
        clientIp: clientIp,
        interfaceName: interfaceName,
        operation: operation,
        paths: const <String>[],
        status: 500,
      );
      await _safeWriteReply(
        request,
        _ApiReply.error(
          500,
          'websocket_upgrade_failed',
          'Не удалось открыть WebSocket-соединение.',
        ),
      );
      return;
    }
    await _recordAudit(
      clientIp: clientIp,
      interfaceName: interfaceName,
      operation: operation,
      paths: const <String>[],
      status: 101,
    );
    _registerWsClient(ws);
  }

  void _registerWsClient(WebSocket ws) {
    _wsClients.add(ws);
    // Подписка сохраняется в _wsSubscriptions и отменяется в [stop] /
    // [_unregisterWsClient].
    // ignore: cancel_subscriptions
    final subscription = ws.listen(
      (_) {},
      onDone: () => _unregisterWsClient(ws),
      onError: (Object error) => _unregisterWsClient(ws),
      cancelOnError: true,
    );
    _wsSubscriptions[ws] = subscription;
    unawaited(_sendHelloAndActivate(ws));
  }

  Future<void> _sendHelloAndActivate(WebSocket ws) async {
    await _activateEventStreaming();
    if (!_wsClients.contains(ws)) return;
    _sendWs(
      ws,
      _eventEnvelope('hello', <String, Object?>{'version': appVersion}),
    );
  }

  void _unregisterWsClient(WebSocket ws) {
    if (!_wsClients.remove(ws)) return;
    final subscription = _wsSubscriptions.remove(ws);
    if (subscription != null) {
      unawaited(_cancelSubscription(subscription));
    }
    if (_wsClients.isEmpty) {
      _stopEventPolling();
    }
  }

  Future<void> _cancelSubscription(StreamSubscription<dynamic> sub) async {
    try {
      await sub.cancel();
    } on Object catch (error) {
      AppLogger.debug(_logTag, 'Отмена подписки: ${error.runtimeType}');
    }
  }

  Future<void> _activateEventStreaming() async {
    if (!isRunning || _wsClients.isEmpty) return;
    await _ensureBaseline();
    if (!isRunning || _wsClients.isEmpty) return;
    if (_jobSnapshots == null) return;
    if (!_queueListenerAttached) {
      queue.addListener(_onQueueChanged);
      _queueListenerAttached = true;
    }
    _eventTimer ??= Timer.periodic(_eventPollInterval, (_) {
      unawaited(_pollJobs());
    });
  }

  Future<void> _ensureBaseline() {
    final existing = _baselineFuture;
    if (existing != null) return existing;
    final future = _loadBaseline();
    _baselineFuture = future;
    return future;
  }

  Future<void> _loadBaseline() async {
    final snapshots = <String, ApiJobSnapshot>{};
    try {
      final jobs = await database.recentJobs(limit: 100);
      for (final job in jobs) {
        snapshots[job.id] = ApiJobSnapshot.fromJob(job);
      }
    } on Object catch (error) {
      AppLogger.warn(
        _logTag,
        'Не удалось загрузить снимок заданий: ${error.runtimeType}',
      );
    }
    if (!isRunning || _wsClients.isEmpty) return;
    _jobSnapshots = snapshots;
  }

  void _onQueueChanged() {
    if (!isRunning || _wsClients.isEmpty) return;
    unawaited(_pollJobs());
  }

  void _stopEventPolling() {
    _eventTimer?.cancel();
    _eventTimer = null;
    if (_queueListenerAttached) {
      queue.removeListener(_onQueueChanged);
      _queueListenerAttached = false;
    }
    _jobSnapshots = null;
    _baselineFuture = null;
  }

  Future<void> _pollJobs() async {
    if (_pollInProgress || !isRunning || _wsClients.isEmpty) return;
    final snapshots = _jobSnapshots;
    if (snapshots == null) return;
    _pollInProgress = true;
    try {
      final jobs = await database.recentJobs(limit: 100);
      if (!isRunning || _wsClients.isEmpty) return;
      final currentIds = <String>{};
      for (final job in jobs) {
        currentIds.add(job.id);
        final next = ApiJobSnapshot.fromJob(job);
        final previous = snapshots[job.id];
        if (previous != null && previous.sameAs(next)) continue;
        snapshots[job.id] = next;
        for (final event in _buildJobEvents(job, previous)) {
          _emitEvent(event);
        }
      }
      snapshots.removeWhere((id, _) => !currentIds.contains(id));
    } on Object catch (error) {
      AppLogger.warn(
        _logTag,
        'Не удалось опросить задания для WebSocket: ${error.runtimeType}',
      );
    } finally {
      _pollInProgress = false;
    }
  }

  List<Map<String, Object?>> _buildJobEvents(
    Job job,
    ApiJobSnapshot? previous,
  ) {
    final events = <Map<String, Object?>>[];
    final status = job.status;
    final sameStatus = previous != null && previous.status == status;
    final terminal =
        status == JobStatus.done ||
        status == JobStatus.failed ||
        status == JobStatus.cancelled;
    if (sameStatus && terminal) return events;
    final progressChanged =
        previous == null ||
        previous.progress != job.progress ||
        previous.stage != job.stage;
    String? statusEvent;
    if (status == JobStatus.done) {
      statusEvent = 'job.done';
    } else if (status == JobStatus.failed) {
      statusEvent = 'job.failed';
    } else if (status == JobStatus.cancelled) {
      statusEvent = 'job.cancelled';
    } else if (status == JobStatus.queued) {
      if (!sameStatus) statusEvent = 'job.queued';
    } else if (status == JobStatus.running || status == JobStatus.paused) {
      if (!sameStatus) statusEvent = 'job.status';
    } else if (!sameStatus) {
      statusEvent = 'job.status';
    }
    if (statusEvent != null) {
      events.addAll(
        _jobEventEnvelopes(statusEvent, job, includeResult: terminal),
      );
    }
    if (!terminal && status == JobStatus.running && progressChanged) {
      events.addAll(
        _jobEventEnvelopes('job.progress', job, includeResult: false),
      );
    }
    return events;
  }

  /// Строит событие `job.*` и совместимый алиас (`JOB_STARTED`,
  /// `PROGRESS_UPDATED`, `JOB_COMPLETED`, `JOB_FAILED`, `JOB_CANCELLED`) с тем
  /// же payload и временной меткой.
  List<Map<String, Object?>> _jobEventEnvelopes(
    String eventName,
    Job job, {
    required bool includeResult,
  }) {
    final payload = _jobPayload(job, includeResult: includeResult);
    final timestamp = _isoNow();
    final events = <Map<String, Object?>>[
      <String, Object?>{
        'event': eventName,
        'timestamp': timestamp,
        'payload': payload,
      },
    ];
    final compatible = _compatibleJobEventName(eventName, job.status);
    if (compatible != null) {
      events.add(<String, Object?>{
        'event': compatible,
        'timestamp': timestamp,
        'payload': payload,
      });
    }
    return events;
  }

  String? _compatibleJobEventName(String eventName, String status) {
    switch (eventName) {
      case 'job.status':
        return status == JobStatus.running ? 'JOB_STARTED' : null;
      case 'job.progress':
        return 'PROGRESS_UPDATED';
      case 'job.done':
        return 'JOB_COMPLETED';
      case 'job.failed':
        return 'JOB_FAILED';
      case 'job.cancelled':
        return 'JOB_CANCELLED';
      default:
        return null;
    }
  }

  Map<String, Object?> _jobPayload(Job job, {required bool includeResult}) {
    final status = job.status;
    final progress = job.progress.isFinite ? job.progress.clamp(0.0, 1.0) : 0.0;
    final payload = <String, Object?>{
      'job_id': job.id,
      'kind': job.kind,
      'status': job.status,
      'percentage': (progress * 100).round(),
      'current_stage': job.stage,
    };
    if (includeResult && status == JobStatus.done) {
      final output = parseJobOutputJson(job.outputJson);
      payload['outputs'] = output.outputs;
      payload['metrics'] = output.metrics;
      payload['bytes_in'] = job.bytesIn;
      payload['bytes_out'] = job.bytesOut;
    }
    if (status == JobStatus.failed || status == JobStatus.cancelled) {
      payload['error'] = job.error;
    }
    if (job.startedAt != null) {
      payload['started_at'] = isoUtcFromMillis(job.startedAt!);
    }
    if (job.finishedAt != null) {
      payload['finished_at'] = isoUtcFromMillis(job.finishedAt!);
    }
    return payload;
  }

  Map<String, Object?> _eventEnvelope(
    String event,
    Map<String, Object?> payload,
  ) {
    return <String, Object?>{
      'event': event,
      'timestamp': _isoNow(),
      'payload': payload,
    };
  }

  void _emitEvent(Map<String, Object?> event) {
    final controller = _eventsController;
    if (controller != null && !controller.isClosed) {
      controller.add(event);
    }
    if (_wsClients.isEmpty) return;
    final encoded = jsonEncode(event);
    for (final ws in List<WebSocket>.of(_wsClients)) {
      try {
        ws.add(encoded);
      } on Object catch (error) {
        AppLogger.debug(
          _logTag,
          'Отправка события WebSocket не удалась: ${error.runtimeType}',
        );
        _unregisterWsClient(ws);
      }
    }
  }

  void _sendWs(WebSocket ws, Map<String, Object?> event) {
    try {
      ws.add(jsonEncode(event));
    } on Object catch (error) {
      AppLogger.debug(
        _logTag,
        'Отправка сообщения WebSocket не удалась: ${error.runtimeType}',
      );
      _unregisterWsClient(ws);
    }
  }

  /* --------------------------------------------------------- авторизация */

  bool _requiresAuthFor(String path) {
    final isApi = path == '/api/v1' || path.startsWith('/api/v1/');
    if (!isApi) return false;
    if (path == '/api/v1/health') return false;
    if (config.allowLan) return true;
    if (!config.requireAuth) return false;
    return config.hasAnyToken;
  }

  /// Определяет область доступа (scope), необходимую для запроса.
  ///
  /// `null` означает, что достаточно любого валидного токена: так устроены
  /// опрос статуса задания и подписка на события WebSocket (клиенту с
  /// `jobs:ocr` нужно видеть прогресс запущенной им задачи). Для остальных
  /// эндпоинтов требуется соответствующая область, а `jobs:all` покрывает все.
  String? _requiredScopeFor(String method, String path, List<String> segments) {
    if (path == '/api/v1/presets') return ApiScopes.readPresets;
    if (path == '/api/v1/mcp') return ApiScopes.jobsAll;
    if (method == 'POST' && path == '/api/v1/jobs/ocr') {
      return ApiScopes.jobsOcr;
    }
    if (method == 'POST' && path == '/api/v1/jobs/redact') {
      return ApiScopes.jobsRedact;
    }
    if (method == 'POST' && path == '/api/v1/jobs') {
      return ApiScopes.jobsAll;
    }
    if (path == '/api/v1/events') return null;
    if (method == 'GET' &&
        segments.length == 4 &&
        segments[0] == 'api' &&
        segments[1] == 'v1' &&
        segments[2] == 'jobs') {
      return null;
    }
    return ApiScopes.jobsAll;
  }

  Set<String>? _resolveRequestScopes(HttpRequest request, String path) {
    if (!config.hasAnyToken) return null;
    final provided = _extractToken(
      request,
      allowQuery: path == '/api/v1/events',
    );
    if (provided == null) return null;
    return config.resolveScopes(provided);
  }

  String? _extractToken(HttpRequest request, {required bool allowQuery}) {
    final authorization = request.headers
        .value(HttpHeaders.authorizationHeader)
        ?.trim();
    if (authorization != null && authorization.isNotEmpty) {
      final match = RegExp(
        r'^Bearer\s+(.+)$',
        caseSensitive: false,
      ).firstMatch(authorization);
      if (match != null) {
        final token = match.group(1)!.trim();
        if (token.isNotEmpty) return token;
      }
    }
    final headerToken = request.headers.value('x-api-token')?.trim();
    if (headerToken != null && headerToken.isNotEmpty) return headerToken;
    if (allowQuery) {
      final queryToken = request.uri.queryParameters['token']?.trim();
      if (queryToken != null && queryToken.isNotEmpty) return queryToken;
    }
    return null;
  }

  /* ------------------------------------------------------------- аудит */

  /// Не более одной записи аудита о 401 на clientIp за ~5 секунд.
  static const Duration _unauthorizedAuditThrottle = Duration(seconds: 5);

  /// Не более одной записи аудита о 400 `invalid_path` (до авторизации) на
  /// clientIp за ~5 секунд.
  static const Duration _invalidPathAuditThrottle = Duration(seconds: 5);

  bool _shouldRecordUnauthorizedAudit(String clientIp) =>
      _shouldRecordThrottledAudit(
        _lastUnauthorizedAuditAt,
        clientIp,
        _unauthorizedAuditThrottle,
      );

  bool _shouldRecordInvalidPathAudit(String clientIp) =>
      _shouldRecordThrottledAudit(
        _lastInvalidPathAuditAt,
        clientIp,
        _invalidPathAuditThrottle,
      );

  bool _shouldRecordThrottledAudit(
    Map<String, DateTime> lastByClient,
    String clientIp,
    Duration throttle,
  ) {
    final now = _clock();
    final last = lastByClient[clientIp];
    if (last != null) {
      final age = now.difference(last);
      if (!age.isNegative && age < throttle) return false;
    }
    lastByClient[clientIp] = now;
    if (lastByClient.length > 128) {
      lastByClient.removeWhere(
        (_, timestamp) =>
            now.difference(timestamp) >= const Duration(minutes: 10) ||
            now.isBefore(timestamp),
      );
    }
    return true;
  }

  Future<void> _recordAudit({
    required String clientIp,
    required String operation,
    required List<String> paths,
    required int status,
    String interfaceName = 'REST',
  }) async {
    if (operation == 'GET /api/v1/health') return;
    try {
      await database.addAuditEntry(
        interfaceName: interfaceName,
        operation: operation,
        client: clientIp,
        paths: paths.isEmpty ? '' : jsonEncode(paths),
        status: '$status',
      );
    } on Object catch (error) {
      // Ошибка аудита не должна ломать ответ внешнему клиенту.
      AppLogger.warn(
        _logTag,
        'Не удалось записать запись аудита API: ${error.runtimeType}',
      );
    }
  }

  /* ------------------------------------------------------- тело запроса */

  Future<Map<String, Object?>> _readJsonBody(HttpRequest request) async {
    final builder = BytesBuilder(copy: false);
    var exceeded = false;
    var drained = 0;
    await for (final chunk in request) {
      if (exceeded) {
        drained += chunk.length;
        if (drained > _maxDrainBytes) break;
        continue;
      }
      builder.add(chunk);
      if (builder.length > maxBodyBytes) {
        exceeded = true;
        builder.clear();
      }
    }
    if (exceeded) {
      throw ApiHttpException(
        413,
        'payload_too_large',
        'Размер тела запроса превышает лимит $maxBodyBytes байт.',
      );
    }
    final bytes = builder.takeBytes();
    if (bytes.isEmpty) {
      throw const ApiHttpException(
        400,
        'invalid_json',
        'Ожидается JSON-тело запроса.',
      );
    }
    final String text;
    try {
      text = utf8.decode(bytes);
    } on FormatException {
      throw const ApiHttpException(
        400,
        'invalid_json',
        'Тело запроса не является корректным UTF-8.',
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException catch (error) {
      throw ApiHttpException(
        400,
        'invalid_json',
        'Некорректный JSON: ${error.message}',
      );
    }
    if (decoded is! Map) {
      throw const ApiHttpException(
        400,
        'invalid_json',
        'Тело запроса должно быть JSON-объектом.',
      );
    }
    return <String, Object?>{
      for (final entry in decoded.entries) '${entry.key}': entry.value,
    };
  }

  /// Читает тело эндпоинта задания: JSON (как раньше) или `multipart/form-data`
  /// с загрузкой файлов и приведением полей формы к контракту [endpoint].
  Future<Map<String, Object?>> _readJobBody(
    HttpRequest request,
    _ApiRequestUploads uploads, {
    required String endpoint,
  }) async {
    final contentTypeHeader = request.headers.value(
      HttpHeaders.contentTypeHeader,
    );
    if (contentTypeHeader != null) {
      final mediaType = contentTypeHeader.split(';').first.trim().toLowerCase();
      if (mediaType == 'multipart/form-data') {
        final boundary = extractMultipartBoundary(contentTypeHeader);
        if (boundary == null) {
          throw const ApiHttpException(
            400,
            'invalid_multipart',
            'В заголовке Content-Type multipart/form-data отсутствует или '
                'некорректен параметр boundary.',
          );
        }
        final declaredLength = request.contentLength;
        if (declaredLength > maxMultipartRequestBytes) {
          throw ApiHttpException(
            413,
            'payload_too_large',
            'Размер multipart-запроса превышает лимит '
                '$maxMultipartRequestBytes байт.',
          );
        }
        final result = await parseApiMultipart(
          body: request,
          boundary: boundary,
          uploadRoot: queue.tempFileManager.rootDir,
          maxFileBytes: maxMultipartFileBytes,
          maxRequestBytes: maxMultipartRequestBytes,
          maxFieldBytes: maxBodyBytes,
        );
        final directory = result.uploadDirectory;
        if (directory != null) {
          final batch = _ApiUploadBatch(
            directory: directory,
            files: <String>[for (final file in result.files) file.path],
            createdAt: DateTime.now(),
          );
          uploads.batches.add(batch);
          _uploadBatches.add(batch);
          _trustedUploadFiles.addAll(batch.files);
        }
        return ApiJobFormMapper.map(
          endpoint: endpoint,
          fields: result.fields,
          files: result.files,
        );
      }
      if (mediaType.startsWith('multipart/')) {
        throw ApiHttpException(
          415,
          'unsupported_media_type',
          'Поддерживается только multipart/form-data (получено «$mediaType»).',
        );
      }
    }
    return _readJsonBody(request);
  }

  /* ------------------------------------------------- универсальное задание */

  Future<_ApiReply> _handleGenericJob(
    Map<String, Object?> body,
    List<String> auditPaths,
  ) async {
    final kind = _requireStringValue(body['kind'], 'kind');
    if (!_genericJobKinds.contains(kind)) {
      throw ApiHttpException(
        400,
        'invalid_request',
        'Неподдерживаемый тип задания «$kind» для POST /api/v1/jobs.',
      );
    }
    final rawInput = <String, Object?>{};
    final nested = body['input'];
    if (nested != null) {
      rawInput.addAll(_asOptionalMap(nested, 'input'));
    }
    for (final entry in body.entries) {
      if (entry.key == 'kind' || entry.key == 'input') continue;
      rawInput[entry.key] = entry.value;
    }
    final normalized = ApiJobFormMapper.normalizeGenericInput(rawInput);
    final input = await _validateGenericJobInput(kind, normalized, auditPaths);
    return _enqueue(kind: kind, input: input);
  }

  Future<Map<String, Object?>> _validateGenericJobInput(
    String kind,
    Map<String, Object?> input,
    List<String> auditPaths,
  ) async {
    final out = <String, Object?>{...input};
    Future<String> existingPath(
      Object? raw,
      String field, {
      bool allowDirectory = false,
    }) {
      return _requireExistingFile(
        raw,
        field,
        auditPaths: auditPaths,
        allowDirectory: allowDirectory,
      );
    }

    Future<void> normalizePath(
      String key, {
      bool allowDirectory = false,
    }) async {
      if (!out.containsKey(key)) return;
      final raw = out[key];
      if (raw == null) return;
      if (raw is! String) {
        throw ApiHttpException(
          400,
          'invalid_request',
          'Поле «$key» должно быть строкой с путём.',
        );
      }
      out[key] = await existingPath(raw, key, allowDirectory: allowDirectory);
    }

    Future<void> normalizePathList(
      String key, {
      bool allowDirectory = false,
    }) async {
      if (!out.containsKey(key)) return;
      final raw = out[key];
      if (raw == null) return;
      final List<Object?> items;
      if (raw is List) {
        items = List<Object?>.from(raw);
      } else if (raw is String) {
        items = <Object?>[raw];
      } else {
        throw ApiHttpException(
          400,
          'invalid_request',
          'Поле «$key» должно быть массивом путей.',
        );
      }
      final normalized = <String>[];
      for (var i = 0; i < items.length; i++) {
        normalized.add(
          await existingPath(
            items[i],
            '$key[$i]',
            allowDirectory: allowDirectory,
          ),
        );
      }
      out[key] = normalized;
    }

    Future<Object?> normalizeGraphPathValue(
      Object? raw, {
      required String field,
      required String key,
      required bool allowDirectory,
    }) async {
      if (raw == null) return null;
      if (raw is String) {
        final trimmed = raw.trim();
        if (trimmed.isEmpty) return raw;
        if (_inlineGraphListPathKeys.contains(key)) {
          final parts = _parseInlineGraphPathList(trimmed);
          final normalized = <String>[];
          for (var i = 0; i < parts.length; i++) {
            normalized.add(
              await existingPath(
                parts[i],
                '$field[$i]',
                allowDirectory: allowDirectory,
              ),
            );
          }
          return normalized;
        }
        return existingPath(trimmed, field, allowDirectory: allowDirectory);
      }
      if (raw is List) {
        final normalized = <String>[];
        for (var i = 0; i < raw.length; i++) {
          final item = raw[i];
          if (item is! String) {
            throw ApiHttpException(
              400,
              'invalid_request',
              'Элемент «$field[$i]» должен быть строкой с путём.',
            );
          }
          final trimmed = item.trim();
          if (trimmed.isEmpty) continue;
          normalized.add(
            await existingPath(
              trimmed,
              '$field[$i]',
              allowDirectory: allowDirectory,
            ),
          );
        }
        return normalized;
      }
      throw ApiHttpException(
        400,
        'invalid_request',
        'Поле «$field» должно быть строкой или массивом строк с путями.',
      );
    }

    Future<Object?> walkInlineGraph(
      Object? value,
      String field, {
      String? operation,
    }) async {
      if (value is Map) {
        final currentOperation = value['operation'] is String
            ? (value['operation'] as String).trim()
            : operation;
        final normalized = <String, Object?>{};
        for (final entry in value.entries) {
          final key = '${entry.key}';
          final childField = '$field.$key';
          if (_isInlineGraphPathKey(key)) {
            final rawValue = entry.value;
            if (key == 'model' &&
                rawValue is String &&
                _isInlineModelAlias(rawValue)) {
              normalized[key] = rawValue;
              continue;
            }
            normalized[key] = await normalizeGraphPathValue(
              rawValue,
              field: childField,
              key: key,
              allowDirectory:
                  key == 'inputs' && currentOperation == 'archive.create',
            );
          } else {
            normalized[key] = await walkInlineGraph(
              entry.value,
              childField,
              operation: currentOperation,
            );
          }
        }
        return normalized;
      }
      if (value is List) {
        final normalized = <Object?>[];
        for (var i = 0; i < value.length; i++) {
          normalized.add(
            await walkInlineGraph(value[i], '$field[$i]', operation: operation),
          );
        }
        return normalized;
      }
      return value;
    }

    if (out.containsKey('source') && out['source'] != null) {
      await normalizePath('source');
    }
    await normalizePathList('sources');
    await normalizePathList('inputs', allowDirectory: kind == 'archive.create');
    await normalizePathList('inputPaths');
    if (kind == 'spreadsheet.diff') {
      await normalizePath('left');
      await normalizePath('right');
    }
    if (kind == 'spreadsheet.mailMerge') {
      await normalizePath('template');
      await normalizePath('data');
    }
    if (kind == 'spreadsheet.merge') {
      await normalizePath('base');
    }
    if (kind == 'pdf.signatureStamp') {
      await normalizePath('imagePath');
    }
    if (kind == 'pdf.toPdfA' || kind == 'pdf.validatePdfA') {
      await normalizePath('iccPath');
    }
    if (kind == 'speech.transcribe') {
      for (final key in const <String>['modelPath', 'model']) {
        final raw = out[key];
        if (raw is! String) continue;
        final value = raw.trim().toLowerCase();
        if (value.isEmpty || value == 'small' || value == 'medium') continue;
        await normalizePath(key);
      }
    }
    if (kind == 'ocr.recognize' ||
        kind == 'ocr.searchablePdf' ||
        kind == 'ocr.tables' ||
        kind == 'ocr.requisites' ||
        kind == 'ocr.books') {
      await normalizePath('customModel');
      await normalizePath('customKeys');
    }
    if (kind == 'image.watermark') {
      await normalizePath('watermarkImage');
    }
    if (kind == 'image.lut') {
      await normalizePath('lutPath');
    }
    if (kind == 'image.compare') {
      await normalizePath('compareWith');
    }
    if (kind == 'pdf.sign') {
      await normalizePath('certPath');
      await normalizePath('keyPath');
    }
    for (final key in const <String>['outputDir', 'baseDir']) {
      if (!out.containsKey(key)) continue;
      final raw = out[key];
      if (raw == null) continue;
      final normalized = _optionalAllowedDir(raw, key, auditPaths: auditPaths);
      if (normalized == null) {
        out.remove(key);
      } else {
        out[key] = normalized;
      }
    }
    if (kind == 'pipeline.run') {
      final variables = out['variables'];
      if (variables != null && variables is! Map) {
        throw const ApiHttpException(
          400,
          'invalid_request',
          'Поле «variables» должно быть объектом (JSON-объект).',
        );
      }
      final outputDir = out['outputDir'];
      if (outputDir is! String || outputDir.trim().isEmpty) {
        throw const ApiHttpException(
          400,
          'invalid_request',
          'Поле «outputDir» обязательно для запуска пайплайна (pipeline.run).',
        );
      }
      final rawGraph = out['graph'];
      if (rawGraph != null) {
        Object? graphValue = rawGraph;
        if (graphValue is String) {
          final trimmed = graphValue.trim();
          if (trimmed.isEmpty) {
            throw const ApiHttpException(
              400,
              'invalid_request',
              'Поле «graph» должно быть JSON-объектом графа.',
            );
          }
          final Object? decoded;
          try {
            decoded = jsonDecode(trimmed);
          } on FormatException catch (error) {
            throw ApiHttpException(
              400,
              'invalid_request',
              'Поле «graph» содержит некорректный JSON: ${error.message}',
            );
          }
          if (decoded is! Map) {
            throw const ApiHttpException(
              400,
              'invalid_request',
              'Поле «graph» должно быть JSON-объектом графа.',
            );
          }
          graphValue = decoded;
        }
        if (graphValue is! Map) {
          throw const ApiHttpException(
            400,
            'invalid_request',
            'Поле «graph» должно быть объектом графа.',
          );
        }
        out['graph'] = await walkInlineGraph(graphValue, 'graph');
      }
    }
    return out;
  }

  /* --------------------------------------------- временные загрузки API */

  Directory get _uploadsRoot =>
      Directory(p.join(queue.tempFileManager.rootDir.path, 'api_uploads'));

  void _startUploadMaintenance() {
    _terminalJobsSubscription ??= queue.terminalJobs.listen(
      _onTerminalJob,
      onError: (Object error) {
        AppLogger.debug(
          _logTag,
          'Поток завершённых заданий API: ${error.runtimeType}',
        );
      },
    );
    _uploadSweepTimer ??= Timer.periodic(_uploadSweepInterval, (_) {
      unawaited(_sweepExpiredUploads());
    });
    unawaited(_sweepExpiredUploads());
  }

  Future<void> _stopUploadMaintenance() async {
    final subscription = _terminalJobsSubscription;
    _terminalJobsSubscription = null;
    if (subscription != null) {
      try {
        await subscription.cancel();
      } on Object catch (error) {
        AppLogger.debug(
          _logTag,
          'Отмена подписки на завершённые задания: ${error.runtimeType}',
        );
      }
    }
    _uploadSweepTimer?.cancel();
    _uploadSweepTimer = null;
  }

  void _onTerminalJob(Job job) {
    final batches = _uploadsByJobId.remove(job.id);
    if (batches == null) return;
    for (final batch in batches) {
      unawaited(_cleanupUploadBatch(batch));
    }
  }

  String? _uploadJobIdFromReply(_ApiReply reply) {
    if (reply.status != 202) return null;
    final body = reply.body;
    if (body is! Map) return null;
    final id = body['job_id'];
    if (id is! String) return null;
    final trimmed = id.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  Future<void> _attachUploadsToJob(
    String jobId,
    List<_ApiUploadBatch> batches,
  ) async {
    for (final batch in batches) {
      if (batch.cleaned) continue;
      batch.jobId = jobId;
      _uploadsByJobId.putIfAbsent(jobId, () => <_ApiUploadBatch>[]).add(batch);
    }
    try {
      final job = await database.jobById(jobId);
      if (job == null) return;
      if (JobStatus.finished.contains(job.status)) {
        final finished =
            _uploadsByJobId.remove(jobId) ?? const <_ApiUploadBatch>[];
        for (final batch in List<_ApiUploadBatch>.of(finished)) {
          await _cleanupUploadBatch(batch);
        }
      }
    } on Object catch (error) {
      AppLogger.warn(
        _logTag,
        'Не удалось проверить статус задания $jobId для очистки загрузок: '
        '${error.runtimeType}',
      );
    }
  }

  Future<void> _discardUploads(List<_ApiUploadBatch> batches) async {
    for (final batch in batches) {
      await _cleanupUploadBatch(batch);
    }
  }

  Future<void> _cleanupUploadBatch(_ApiUploadBatch batch) async {
    if (batch.cleaned) return;
    batch.cleaned = true;
    _uploadBatches.remove(batch);
    final jobId = batch.jobId;
    if (jobId != null) {
      final list = _uploadsByJobId[jobId];
      if (list != null) {
        list.remove(batch);
        if (list.isEmpty) _uploadsByJobId.remove(jobId);
      }
    }
    for (final path in batch.files) {
      _trustedUploadFiles.remove(path);
    }
    try {
      if (await batch.directory.exists()) {
        await batch.directory.delete(recursive: true);
      }
    } on Object catch (error) {
      AppLogger.warn(
        _logTag,
        'Не удалось удалить временные загрузки API: ${error.runtimeType}',
      );
    }
  }

  Future<void> _sweepExpiredUploads() async {
    if (_uploadSweepInProgress) return;
    _uploadSweepInProgress = true;
    try {
      final now = DateTime.now();
      final expired = <_ApiUploadBatch>[];
      for (final batch in List<_ApiUploadBatch>.of(_uploadBatches)) {
        if (batch.cleaned) continue;
        final age = now.difference(batch.createdAt);
        final jobId = batch.jobId;
        if (jobId == null) {
          if (age >= _uploadTtl) expired.add(batch);
          continue;
        }
        try {
          final job = await database.jobById(jobId);
          if (job == null) {
            if (age >= _uploadTtl) expired.add(batch);
          } else if (JobStatus.finished.contains(job.status)) {
            expired.add(batch);
          }
        } on Object catch (error) {
          AppLogger.debug(
            _logTag,
            'Проверка задания при очистке загрузок: ${error.runtimeType}',
          );
        }
      }
      for (final batch in expired) {
        await _cleanupUploadBatch(batch);
      }
      final root = _uploadsRoot;
      if (!await root.exists()) return;
      final tracked = <String>{
        for (final batch in _uploadBatches)
          if (!batch.cleaned) p.basename(batch.directory.path),
      };
      await for (final entity in root.list(followLinks: false)) {
        if (entity is! Directory) continue;
        if (tracked.contains(p.basename(entity.path))) continue;
        try {
          final stat = await entity.stat();
          if (now.difference(stat.modified) < _uploadTtl) continue;
          await entity.delete(recursive: true);
        } on Object catch (error) {
          AppLogger.debug(
            _logTag,
            'Очистка устаревшей загрузки API: ${error.runtimeType}',
          );
        }
      }
    } on Object catch (error) {
      AppLogger.warn(
        _logTag,
        'Очистка временных загрузок API не удалась: ${error.runtimeType}',
      );
    } finally {
      _uploadSweepInProgress = false;
    }
  }

  /* ---------------------------------------------------- валидация полей */

  Future<void> _ensureFileSizeAtMost(
    String path,
    int maxBytes, {
    required String field,
    required String label,
  }) async {
    final length = await File(path).length();
    if (length > maxBytes) {
      final limitMiB = maxBytes ~/ (1024 * 1024);
      throw ApiHttpException(
        413,
        'payload_too_large',
        '$label превышает допустимый размер $limitMiB МиБ ($field).',
      );
    }
  }

  String _guardAllowedPath(String normalized, String field) {
    if (_allowedRoots.isEmpty) {
      throw PathNotAllowedException(
        'Файловые операции локального API запрещены: не заданы разрешённые '
        'каталоги (api.allowedRoots) для поля «$field». Добавьте каталог в '
        '«Настройки → Локальный API → Разрешённые каталоги».',
      );
    }
    try {
      return _pathGuard.validate(normalized);
    } on PathNotAllowedException catch (error) {
      throw PathNotAllowedException(
        'Доступ к пути запрещён (вне разрешённых каталогов, $field): '
        '${error.message}',
      );
    }
  }

  Future<String> _requireExistingFile(
    Object? raw,
    String field, {
    required List<String> auditPaths,
    bool allowDirectory = false,
  }) async {
    final normalized = _normalizePathValue(raw, field);
    final path = _trustedUploadFiles.contains(normalized)
        ? normalized
        : _guardAllowedPath(normalized, field);
    if (!auditPaths.contains(path)) auditPaths.add(path);
    final type = await FileSystemEntity.type(path, followLinks: true);
    if (type == FileSystemEntityType.notFound) {
      throw ApiHttpException(
        400,
        'invalid_request',
        'Файл не найден ($field): $path',
      );
    }
    if (type == FileSystemEntityType.directory) {
      if (allowDirectory) return path;
      throw ApiHttpException(
        400,
        'invalid_request',
        'Ожидается файл, а не каталог ($field): $path',
      );
    }
    if (type != FileSystemEntityType.file) {
      throw ApiHttpException(
        400,
        'invalid_request',
        'Ожидается обычный файл ($field): $path',
      );
    }
    return path;
  }

  String _normalizePathValue(Object? raw, String field) {
    if (raw is! String) {
      throw ApiHttpException(
        400,
        'invalid_request',
        'Поле «$field» обязательно и должно быть строкой с путём.',
      );
    }
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw ApiHttpException(
        400,
        'invalid_request',
        'Поле «$field» не должно быть пустым.',
      );
    }
    if (trimmed.contains('\u0000')) {
      throw ApiHttpException(
        400,
        'invalid_request',
        'Поле «$field» содержит недопустимые символы.',
      );
    }
    return p.normalize(File(trimmed).absolute.path);
  }

  String? _optionalOutputDir(Object? raw, {required List<String> auditPaths}) {
    return _optionalAllowedDir(raw, 'output_dir', auditPaths: auditPaths);
  }

  String? _optionalAllowedDir(
    Object? raw,
    String field, {
    required List<String> auditPaths,
  }) {
    if (raw == null) return null;
    if (raw is! String) {
      throw ApiHttpException(
        400,
        'invalid_request',
        'Поле «$field» должно быть строкой с путём к каталогу.',
      );
    }
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.contains('\u0000')) {
      throw ApiHttpException(
        400,
        'invalid_request',
        'Поле «$field» содержит недопустимые символы.',
      );
    }
    final normalized = _guardAllowedPath(
      p.normalize(Directory(trimmed).absolute.path),
      field,
    );
    if (!auditPaths.contains(normalized)) auditPaths.add(normalized);
    final type = FileSystemEntity.typeSync(normalized, followLinks: true);
    if (type == FileSystemEntityType.file) {
      throw ApiHttpException(
        400,
        'invalid_request',
        'Поле «$field» указывает на файл, а не каталог: $normalized',
      );
    }
    return normalized;
  }

  Object? _firstPresent(Map<String, Object?> map, List<String> keys) {
    for (final key in keys) {
      if (map.containsKey(key) && map[key] != null) return map[key];
    }
    return null;
  }

  String _requireStringValue(Object? raw, String field) {
    if (raw is! String) {
      throw ApiHttpException(
        400,
        'invalid_request',
        'Поле «$field» обязательно и должно быть строкой.',
      );
    }
    final value = raw.trim();
    if (value.isEmpty) {
      throw ApiHttpException(
        400,
        'invalid_request',
        'Поле «$field» не должно быть пустым.',
      );
    }
    return value;
  }

  String? _asOptionalString(Object? raw, String field) {
    if (raw == null) return null;
    if (raw is! String) {
      throw ApiHttpException(
        400,
        'invalid_request',
        'Поле «$field» должно быть строкой.',
      );
    }
    final value = raw.trim();
    return value.isEmpty ? null : value;
  }

  bool? _asOptionalBool(Object? raw, String field) {
    if (raw == null) return null;
    if (raw is! bool) {
      throw ApiHttpException(
        400,
        'invalid_request',
        'Поле «$field» должно быть логическим (true/false).',
      );
    }
    return raw;
  }

  int? _asOptionalInt(Object? raw, String field, {int? min, int? max}) {
    if (raw == null) return null;
    int? value;
    if (raw is int) {
      value = raw;
    } else if (raw is num) {
      if (raw.isFinite && raw == raw.roundToDouble()) {
        value = raw.toInt();
      }
    } else if (raw is String) {
      value = int.tryParse(raw.trim());
    }
    if (value == null) {
      throw ApiHttpException(
        400,
        'invalid_request',
        'Поле «$field» должно быть целым числом.',
      );
    }
    if ((min != null && value < min) || (max != null && value > max)) {
      final range = min != null && max != null
          ? ' ($min…$max)'
          : (min != null ? ' (≥ $min)' : ' (≤ $max)');
      throw ApiHttpException(
        400,
        'invalid_request',
        'Поле «$field» вне допустимого диапазона$range.',
      );
    }
    return value;
  }

  int _requireIntValue(Object? raw, String field) {
    final value = _asOptionalInt(raw, field);
    if (value == null) {
      throw ApiHttpException(
        400,
        'invalid_request',
        'Поле «$field» обязательно и должно быть целым числом.',
      );
    }
    return value;
  }

  double _requireFiniteValue(Object? raw, String field) {
    if (raw is num) {
      if (raw.isFinite) return raw.toDouble();
    } else if (raw is String) {
      final parsed = double.tryParse(raw.trim().replaceAll(',', '.'));
      if (parsed != null && parsed.isFinite) return parsed;
    }
    throw ApiHttpException(
      400,
      'invalid_request',
      'Поле «$field» обязательно и должно быть числом.',
    );
  }

  Map<String, Object?> _asOptionalMap(Object? raw, String field) {
    if (raw == null) return <String, Object?>{};
    if (raw is! Map) {
      throw ApiHttpException(
        400,
        'invalid_request',
        'Поле «$field» должно быть объектом.',
      );
    }
    return <String, Object?>{
      for (final entry in raw.entries) '${entry.key}': entry.value,
    };
  }

  /* ------------------------------------------------------ ответы и утилиты */

  Future<_ApiReply> _enqueue({
    required String kind,
    required Map<String, Object?> input,
    String? pipelineId,
  }) async {
    final jobId = await queue.enqueue(
      JobRequest(kind: kind, input: input, pipelineId: pipelineId),
    );
    return _ApiReply.json(202, <String, Object?>{
      'job_id': jobId,
      'status': JobStatus.queued,
      'created_at': _isoNow(),
      'estimated_duration_sec': await _estimateDurationSeconds(kind, input),
    });
  }

  /// Оценка времени выполнения задания (секунды, `estimated_duration_sec`).
  ///
  /// Консервативная эвристика по типу задания и размеру первого входного
  /// файла; не является гарантией и не блокирует ответ.
  Future<double> _estimateDurationSeconds(
    String kind,
    Map<String, Object?> input,
  ) async {
    const base = <String, double>{
      'ocr.recognize': 6.0,
      'ocr.searchablePdf': 8.0,
      'ocr.tables': 7.0,
      'ocr.requisites': 5.0,
      'pdf.merge': 2.0,
      'pdf.split': 1.5,
      'pdf.compress': 5.0,
      'pdf.diff': 4.0,
      'pdf.redact': 4.0,
      'pdf.extract': 3.0,
      'pdf.toPdfA': 4.0,
      'pdf.signatureStamp': 2.0,
      'convert.file': 3.0,
      'media.transcode': 8.0,
      'speech.transcribe': 30.0,
      'pipeline.run': 10.0,
    };
    var estimate = base[kind] ?? 2.0;
    String? sourcePath;
    final source = input['source'];
    if (source is String && source.trim().isNotEmpty) {
      sourcePath = source.trim();
    } else {
      final sources = input['sources'];
      if (sources is List) {
        for (final item in sources) {
          if (item is String && item.trim().isNotEmpty) {
            sourcePath = item.trim();
            break;
          }
        }
      }
    }
    if (sourcePath != null) {
      try {
        final file = File(sourcePath);
        if (await file.exists()) {
          final mb = (await file.length()) / (1024 * 1024);
          final factor = kind.startsWith('speech.') ? 0.5 : 0.15;
          estimate += mb.clamp(0.0, 4096.0) * factor;
        }
      } on FileSystemException {
        // Оценка не должна мешать постановке задания.
      }
    }
    final clamped = estimate.clamp(0.5, 600.0);
    return (clamped * 10).round() / 10;
  }

  String _isoNow() => _clock().toUtc().toIso8601String();

  Future<List<String>> _discoverLanUrls() async {
    final portValue = _server?.port;
    if (portValue == null) return const <String>[];
    if (config.bindAddress.isLoopback) return const <String>[];
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      final urls = <String>[];
      for (final interface in interfaces) {
        for (final address in interface.addresses) {
          if (address.type != InternetAddressType.IPv4) continue;
          if (address.isLoopback) continue;
          final url = '${config.scheme}://${address.address}:$portValue';
          if (!urls.contains(url)) urls.add(url);
        }
      }
      urls.sort();
      return urls;
    } on Object catch (error) {
      AppLogger.debug(
        _logTag,
        'Список сетевых интерфейсов недоступен: ${error.runtimeType}',
      );
      return const <String>[];
    }
  }

  Future<void> _writeReply(HttpRequest request, _ApiReply reply) async {
    final response = request.response;
    response.statusCode = reply.status;
    response.headers.set(
      HttpHeaders.contentTypeHeader,
      'application/json; charset=utf-8',
    );
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    response.headers.set('X-Content-Type-Options', 'nosniff');
    for (final entry in reply.headers.entries) {
      response.headers.set(entry.key, entry.value);
    }
    final bytes = utf8.encode(jsonEncode(reply.body));
    response.contentLength = bytes.length;
    response.add(bytes);
    await response.close();
  }

  Future<void> _safeWriteReply(HttpRequest request, _ApiReply reply) async {
    try {
      await _writeReply(request, reply);
    } on Object catch (error) {
      AppLogger.debug(
        _logTag,
        'Не удалось отправить HTTP-ответ: ${error.runtimeType}',
      );
    }
  }
}

/// Ключи параметров узлов встроенного графа `pipeline.run`, значения которых
/// являются путями к файлам и проверяются через allowlist `api.allowedRoots`.
const Set<String> _inlineGraphPathKeys = <String>{
  'source',
  'sources',
  'inputs',
  'inputPaths',
  'left',
  'right',
  'template',
  'data',
  'base',
  'imagePath',
  'iccPath',
  'model',
  'modelPath',
  'customModel',
  'customKeys',
};

/// Ключи путей, допускающие список (массив или многострочный текст).
const Set<String> _inlineGraphListPathKeys = <String>{
  'sources',
  'inputs',
  'inputPaths',
};

bool _isInlineGraphPathKey(String key) =>
    _inlineGraphPathKeys.contains(key) ||
    key.endsWith('Path') ||
    key.endsWith('Paths');

bool _isInlineModelAlias(String raw) {
  final value = raw.trim().toLowerCase();
  return value.isEmpty || value == 'small' || value == 'medium';
}

List<String> _parseInlineGraphPathList(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return const <String>[];
  if (trimmed.startsWith('[')) {
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is List) {
        return decoded
            .map((item) => item == null ? '' : '$item'.trim())
            .where((item) => item.isNotEmpty)
            .toList(growable: false);
      }
    } on FormatException {
      // Не JSON-массив — разбираем как многострочный список путей.
    }
  }
  return trimmed
      .split(RegExp(r'\r?\n'))
      .map((item) => item.trim())
      .where((item) => item.isNotEmpty)
      .toList(growable: false);
}

/// Зарегистрированные обработчики заданий, разрешённые для универсального
/// `POST /api/v1/jobs` (без внутренних/тестовых типов).
const Set<String> _genericJobKinds = <String>{
  'convert.file',
  'convert.zip',
  'text.encoding',
  'media.extractAudio',
  'media.trim',
  'media.normalize',
  'media.compress',
  'media.frames',
  'media.cover',
  'speech.transcribe',
  'spreadsheet.diff',
  'spreadsheet.merge',
  'spreadsheet.mailMerge',
  'archive.create',
  'archive.extract',
  'ocr.recognize',
  'ocr.searchablePdf',
  'ocr.tables',
  'ocr.requisites',
  'ocr.barcodes',
  'ocr.books',
  'image.convert',
  'image.toSize',
  'image.stripMetadata',
  'image.updateMetadata',
  'image.resize',
  'image.crop',
  'image.rotate',
  'image.identify',
  'image.deskew',
  'image.binarize',
  'image.preprocess',
  'image.stitch',
  'image.contactSheet',
  'image.split',
  'image.adjust',
  'image.watermark',
  'image.collage',
  'image.compare',
  'image.curves',
  'image.lut',
  'image.filter',
  'image.privacyRedact',
  'image.idPhoto',
  'image.vectorize',
  'pdf.merge',
  'pdf.split',
  'pdf.compress',
  'pdf.encrypt',
  'pdf.decrypt',
  'pdf.redact',
  'pdf.sanitizeMetadata',
  'pdf.toPdfA',
  'pdf.validatePdfA',
  'pdf.pagePlan',
  'pdf.watermark',
  'pdf.pageNumbers',
  'pdf.bates',
  'pdf.signatureStamp',
  'pdf.fillForm',
  'pdf.diff',
  'pdf.print',
  'pdf.qrSplit',
  'pdf.qrSheets',
  'pdf.repair',
  'pdf.linearize',
  'pdf.extract',
  'pdf.metadata',
  'pdf.toImages',
  'pdf.flatten',
  'pdf.sign',
  'pdf.accessibility',
  'pdf.removeBlank',
  'pdf.autoRotate',
  'pipeline.run',
};

class _ApiRequestUploads {
  final List<_ApiUploadBatch> batches = <_ApiUploadBatch>[];
}

class _ApiUploadBatch {
  _ApiUploadBatch({
    required this.directory,
    required this.files,
    required this.createdAt,
  });

  final Directory directory;
  final List<String> files;
  final DateTime createdAt;
  String? jobId;
  bool cleaned = false;
}

class _CanonicalRequestPath {
  const _CanonicalRequestPath(this.path, this.segments);

  final String path;
  final List<String> segments;
}

class _ApiReply {
  const _ApiReply({
    required this.status,
    required this.body,
    this.headers = const <String, String>{},
  });

  factory _ApiReply.json(
    int status,
    Object? body, {
    Map<String, String> headers = const <String, String>{},
  }) {
    return _ApiReply(status: status, body: body, headers: headers);
  }

  factory _ApiReply.error(
    int status,
    String code,
    String message, {
    Map<String, String> headers = const <String, String>{},
    Map<String, Object?> extra = const <String, Object?>{},
  }) {
    return _ApiReply(
      status: status,
      body: <String, Object?>{'error': code, 'message': message, ...extra},
      headers: headers,
    );
  }

  final int status;
  final Object? body;
  final Map<String, String> headers;
}
