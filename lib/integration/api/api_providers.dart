import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_version.dart';
import '../../core/jobs/job_queue.dart';
import '../../core/logging/app_logger.dart';
import '../../core/providers.dart';
import '../../core/storage/app_database.dart';
import '../lan_drop/lan_drop_service.dart';
import 'api_config.dart';
import 'api_models.dart';
import 'local_api_server.dart';

/// Ключи настроек локального API в `app_settings` и защищённом хранилище.
abstract final class ApiSettingKeys {
  static const String enabled = 'api.enabled';
  static const String allowLan = 'api.allowLan';
  static const String port = 'api.port';

  /// Ключ токена в `KeyStore` (`KeyStore.read/write`, не в БД).
  static const String token = 'omniforge.api.token';

  static const int defaultPort = 48920;
  static const int minPort = 1024;
  static const int maxPort = 65535;
}

/// Состояние локального API-сервера для UI настроек (immutable).
class ApiServerState {
  const ApiServerState({
    required this.enabled,
    required this.running,
    required this.allowLan,
    required this.port,
    required this.token,
    this.loopbackUrl,
    this.lanUrls = const <String>[],
    this.error,
    this.busy = false,
  });

  /// Пользовательская настройка «запускать локальный API».
  final bool enabled;

  /// Сервер фактически слушает порт.
  final bool running;

  /// Разрешён ли приём подключений из локальной сети.
  final bool allowLan;

  /// Настроенный порт (1024..65535).
  final int port;

  /// Токен доступа (не логируется).
  final String token;

  /// Адрес `http://127.0.0.1:<port>`, пока сервер запущен.
  final String? loopbackUrl;

  /// LAN-адреса сервера, пока сервер запущен в LAN-режиме.
  final List<String> lanUrls;

  /// Последняя ошибка запуска/конфигурации (сообщение на русском).
  final String? error;

  /// Выполняется перезапуск/применение настроек.
  final bool busy;

  ApiServerState copyWith({
    bool? enabled,
    bool? running,
    bool? allowLan,
    int? port,
    String? token,
    String? loopbackUrl,
    bool clearLoopbackUrl = false,
    List<String>? lanUrls,
    String? error,
    bool clearError = false,
    bool? busy,
  }) {
    return ApiServerState(
      enabled: enabled ?? this.enabled,
      running: running ?? this.running,
      allowLan: allowLan ?? this.allowLan,
      port: port ?? this.port,
      token: token ?? this.token,
      loopbackUrl: clearLoopbackUrl ? null : (loopbackUrl ?? this.loopbackUrl),
      lanUrls: lanUrls ?? this.lanUrls,
      error: clearError ? null : (error ?? this.error),
      busy: busy ?? this.busy,
    );
  }
}

class _ApiSettings {
  const _ApiSettings({
    required this.enabled,
    required this.allowLan,
    required this.port,
  });

  final bool enabled;
  final bool allowLan;
  final int port;
}

/// Контроллер локального REST/WebSocket API: настройки в Drift, токен в
/// `KeyStore`, жизненный цикл [LocalApiServer].
///
/// Сервер создаётся и перезапускается только в ответ на явные действия
/// пользователя/настройки; сеть наружу не используется. Ошибки привязки порта
/// и конфигурации сохраняются в [ApiServerState.error] и не роняют провайдер.
class ApiServerController extends AsyncNotifier<ApiServerState> {
  static const String _logTag = 'api';

  LocalApiServer? _server;
  bool _active = false;
  Future<void> _tail = Future<void>.value();

  @override
  Future<ApiServerState> build() async {
    _active = true;
    ref.onDispose(() {
      _active = false;
      final server = _server;
      _server = null;
      if (server != null) {
        unawaited(_stopServerQuietly(server));
      }
    });
    final database = await ref.watch(databaseProvider.future);
    return _locked(() => _buildFromSettings(database));
  }

  /// Применяет настройки (валидирует порт), сохраняет их в БД и перезапускает
  /// сервер, если он включён.
  ///
  /// Бросает [ArgumentError], если [port] вне диапазона 1024..65535.
  Future<void> applyConfig({
    required bool enabled,
    required bool allowLan,
    required int port,
  }) async {
    _validatePort(port);
    await _locked(() async {
      final database = await ref.read(databaseProvider.future);
      await database.setSetting(
        ApiSettingKeys.enabled,
        enabled ? 'true' : 'false',
      );
      await database.setSetting(
        ApiSettingKeys.allowLan,
        allowLan ? 'true' : 'false',
      );
      await database.setSetting(ApiSettingKeys.port, '$port');
      final token = await _ensureToken();
      final base = ApiServerState(
        enabled: enabled,
        running: false,
        allowLan: allowLan,
        port: port,
        token: token,
        busy: true,
      );
      _setState(base);
      final result = await _finishApply(database, base);
      _setState(result);
    });
  }

  /// Включает/выключает локальный API, сохраняя остальные настройки.
  Future<void> setEnabled(bool value) async {
    final database = await ref.read(databaseProvider.future);
    final current = await _readSettings(database);
    await applyConfig(
      enabled: value,
      allowLan: current.allowLan,
      port: current.port,
    );
  }

  /// Включает/выключает LAN-режим (требует токен, который всегда задан).
  Future<void> setAllowLan(bool value) async {
    final database = await ref.read(databaseProvider.future);
    final current = await _readSettings(database);
    await applyConfig(
      enabled: current.enabled,
      allowLan: value,
      port: current.port,
    );
  }

  /// Меняет порт и перезапускает сервер при необходимости.
  Future<void> setPort(int value) async {
    _validatePort(value);
    final database = await ref.read(databaseProvider.future);
    final current = await _readSettings(database);
    await applyConfig(
      enabled: current.enabled,
      allowLan: current.allowLan,
      port: value,
    );
  }

  /// Генерирует новый токен, сохраняет его в `KeyStore` и перезапускает
  /// работающий сервер (существующие клиенты теряют доступ).
  Future<void> regenerateToken() async {
    await _locked(() async {
      final database = await ref.read(databaseProvider.future);
      final current = await _readSettings(database);
      final token = generateApiToken();
      await ref.read(keyStoreProvider).write(ApiSettingKeys.token, token);
      final base = ApiServerState(
        enabled: current.enabled,
        running: false,
        allowLan: current.allowLan,
        port: current.port,
        token: token,
        busy: true,
      );
      _setState(base);
      final result = await _finishApply(database, base);
      _setState(result);
    });
  }

  /// Перечитывает настройки из БД и перезапускает сервер при необходимости.
  Future<void> restart() async {
    await _locked(() async {
      final database = await ref.read(databaseProvider.future);
      final result = await _buildFromSettings(database);
      _setState(result);
    });
  }

  /// Обновляет состояние (синоним [restart]).
  Future<void> refresh() => restart();

  /* ------------------------------------------------------------ внутреннее */

  void _setState(ApiServerState value) {
    if (!_active) return;
    state = AsyncData(value);
  }

  Future<T> _locked<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _tail = _tail.then((_) async {
      try {
        completer.complete(await action());
      } on Object catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  void _validatePort(int port) {
    if (port < ApiSettingKeys.minPort || port > ApiSettingKeys.maxPort) {
      throw ArgumentError.value(
        port,
        'port',
        'Порт должен быть в диапазоне ${ApiSettingKeys.minPort}–${ApiSettingKeys.maxPort}.',
      );
    }
  }

  Future<_ApiSettings> _readSettings(AppDatabase database) async {
    final enabled =
        (await database.getSetting(ApiSettingKeys.enabled)) == 'true';
    final allowLan =
        (await database.getSetting(ApiSettingKeys.allowLan)) == 'true';
    final portRaw = await database.getSetting(ApiSettingKeys.port);
    final parsed = _parsePort(portRaw);
    return _ApiSettings(
      enabled: enabled,
      allowLan: allowLan,
      port: parsed ?? ApiSettingKeys.defaultPort,
    );
  }

  int? _parsePort(String? raw) {
    if (raw == null) return null;
    final parsed = int.tryParse(raw.trim());
    if (parsed == null) return null;
    if (parsed < ApiSettingKeys.minPort || parsed > ApiSettingKeys.maxPort) {
      return null;
    }
    return parsed;
  }

  Future<String> _ensureToken() async {
    final keyStore = ref.read(keyStoreProvider);
    final existing = await keyStore.read(ApiSettingKeys.token);
    final trimmed = existing?.trim();
    if (trimmed != null && trimmed.isNotEmpty) return trimmed;
    final token = generateApiToken();
    await keyStore.write(ApiSettingKeys.token, token);
    return token;
  }

  Future<ApiServerState> _buildFromSettings(AppDatabase database) async {
    final settings = await _readSettings(database);
    final token = await _ensureToken();
    final base = ApiServerState(
      enabled: settings.enabled,
      running: false,
      allowLan: settings.allowLan,
      port: settings.port,
      token: token,
    );
    if (!settings.enabled) {
      await _stopCurrentServer();
      return base;
    }
    return _startServer(database, base);
  }

  Future<ApiServerState> _finishApply(
    AppDatabase database,
    ApiServerState base,
  ) async {
    if (!base.enabled) {
      await _stopCurrentServer();
      return base.copyWith(
        running: false,
        clearLoopbackUrl: true,
        lanUrls: const <String>[],
        clearError: true,
        busy: false,
      );
    }
    return _startServer(database, base);
  }

  Future<ApiServerState> _startServer(
    AppDatabase database,
    ApiServerState base,
  ) async {
    await _stopCurrentServer();
    final ApiConfig config;
    try {
      config = ApiConfig(
        allowLan: base.allowLan,
        port: base.port,
        token: base.token,
      );
    } on ApiConfigException catch (error) {
      return base.copyWith(
        running: false,
        clearLoopbackUrl: true,
        lanUrls: const <String>[],
        error: error.message,
        busy: false,
      );
    }
    final JobQueueService queue;
    try {
      queue = await ref.read(jobQueueProvider.future);
    } on Object catch (error) {
      return base.copyWith(
        running: false,
        clearLoopbackUrl: true,
        lanUrls: const <String>[],
        error: 'Очередь заданий недоступна: ${_describeError(error)}',
        busy: false,
      );
    }
    final AppVersion version = ref.read(currentVersionProvider);
    final server = LocalApiServer(
      database: database,
      queue: queue,
      config: config,
      appVersion: version.semver,
      engineHealthProvider: () => ref.read(engineRegistryProvider).probeAll(),
      maxConcurrentJobs: () => queue.maxConcurrent,
      lanDropShareHandler: _handleLanDropShare,
      eventPollInterval: const Duration(milliseconds: 500),
    );
    _server = server;
    try {
      await server.start();
      return base.copyWith(
        running: server.isRunning,
        token: base.token,
        loopbackUrl: server.loopbackUrl,
        lanUrls: server.lanUrls,
        clearError: true,
        busy: false,
      );
    } on Object catch (error) {
      AppLogger.warn(
        _logTag,
        'Не удалось запустить локальный API: ${error.runtimeType}',
      );
      await _stopServerQuietly(server);
      if (identical(_server, server)) _server = null;
      return base.copyWith(
        running: false,
        clearLoopbackUrl: true,
        lanUrls: const <String>[],
        error: _describeError(error),
        busy: false,
      );
    }
  }

  Future<void> _stopCurrentServer() async {
    final server = _server;
    _server = null;
    if (server != null) {
      await _stopServerQuietly(server);
    }
  }

  static Future<void> _stopServerQuietly(LocalApiServer server) async {
    try {
      await server.stop();
    } on Object catch (error) {
      AppLogger.debug(_logTag, 'Остановка сервера API: ${error.runtimeType}');
    }
  }

  static String _describeError(Object error) {
    if (error is ApiServerException) return error.message;
    if (error is ApiConfigException) return error.message;
    if (error is ArgumentError) {
      final message = '${error.message ?? ''}'.trim();
      if (message.isNotEmpty) return message;
    }
    final text = '$error'.trim();
    return text.isEmpty ? 'неизвестная ошибка' : text;
  }

  /// Обработчик `POST /api/v1/lan-drop/share`: публикует проверенные файлы
  /// через [LanDropService] и возвращает JSON-объект для ответа `201 Created`.
  Future<Map<String, Object?>> _handleLanDropShare(
    Map<String, Object?> body,
  ) async {
    final paths = <String>[];
    final rawPaths = body['paths'];
    final rawPath = body['path'];
    if (rawPaths is List) {
      for (final item in rawPaths) {
        if (item is String && item.trim().isNotEmpty) {
          paths.add(item.trim());
        } else {
          throw const ApiHttpException(
            400,
            'invalid_request',
            'Поле «paths» должно содержать пути к файлам.',
          );
        }
      }
    } else if (rawPath is String && rawPath.trim().isNotEmpty) {
      paths.add(rawPath.trim());
    } else if (rawPath != null) {
      throw const ApiHttpException(
        400,
        'invalid_request',
        'Поле «path» должно быть путём к файлу.',
      );
    }
    if (paths.isEmpty) {
      throw const ApiHttpException(
        400,
        'invalid_request',
        'Укажите «path» (файл) или «paths» (массив файлов).',
      );
    }
    final files = <File>[];
    for (final path in paths) {
      final type = await FileSystemEntity.type(path, followLinks: true);
      if (type == FileSystemEntityType.notFound) {
        throw ApiHttpException(400, 'invalid_request', 'Файл не найден: $path');
      }
      if (type == FileSystemEntityType.directory) {
        throw ApiHttpException(
          400,
          'invalid_request',
          'Нельзя отправить каталог: $path',
        );
      }
      if (type != FileSystemEntityType.file) {
        throw ApiHttpException(
          400,
          'invalid_request',
          'Файл недоступен: $path',
        );
      }
      files.add(File(path));
    }
    final ttlSec = _optionalInt(body['ttl_sec'], 'ttl_sec', min: 1, max: 86400);
    final maxDownloads = _optionalInt(
      body['max_downloads'],
      'max_downloads',
      min: 1,
      max: 1000000,
    );
    final rawTitle = body['title'];
    final title = rawTitle is String && rawTitle.trim().isNotEmpty
        ? rawTitle.trim()
        : null;
    final service = ref.read(lanDropServiceProvider);
    try {
      final session = await service.shareFiles(
        files,
        title: title,
        ttl: ttlSec == null ? null : Duration(seconds: ttlSec),
        maxDownloads: maxDownloads,
      );
      return <String, Object?>{
        'id': session.id,
        'urls': List<String>.of(session.urls),
        'landing_url': session.landingUrl,
        'qr_payload': session.qrPayload,
        'expires_at': session.expiresAt.toUtc().toIso8601String(),
        'max_downloads': session.maxDownloads,
        'files': <Map<String, Object?>>[
          for (final file in session.files)
            <String, Object?>{'name': file.name, 'size': file.size},
        ],
      };
    } on LanDropException catch (error) {
      if (error.cause is SocketException) {
        throw ApiHttpException(503, 'lan_drop_unavailable', error.message);
      }
      throw ApiHttpException(400, 'invalid_request', error.message);
    } on SocketException catch (error) {
      throw ApiHttpException(
        503,
        'lan_drop_unavailable',
        'Не удалось запустить локальный сервер LAN Drop: ${error.message}',
      );
    }
  }

  int? _optionalInt(
    Object? raw,
    String field, {
    required int min,
    required int max,
  }) {
    if (raw == null) return null;
    final int? value;
    if (raw is int) {
      value = raw;
    } else if (raw is num && raw == raw.roundToDouble()) {
      value = raw.toInt();
    } else if (raw is String) {
      value = int.tryParse(raw.trim());
    } else {
      value = null;
    }
    if (value == null || value < min || value > max) {
      throw ApiHttpException(
        400,
        'invalid_request',
        'Поле «$field» должно быть целым числом от $min до $max.',
      );
    }
    return value;
  }
}

/// Провайдер контроллера локального API.
final apiServerControllerProvider =
    AsyncNotifierProvider<ApiServerController, ApiServerState>(
      ApiServerController.new,
    );
