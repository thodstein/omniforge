import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../core/app_version.dart';
import '../../core/jobs/job_queue.dart';
import '../../core/logging/app_logger.dart';
import '../../core/providers.dart';
import '../../core/storage/app_database.dart';
import '../../engines/base_engine.dart';
import '../lan_drop/lan_drop_service.dart';
import 'api_config.dart';
import 'api_models.dart';
import '../../core/security/api_tls.dart';
import 'api_tokens.dart';
import 'local_api_server.dart';
import 'webhooks.dart';

/// Ключи настроек локального API в `app_settings` и защищённом хранилище.
abstract final class ApiSettingKeys {
  static const String enabled = 'api.enabled';
  static const String allowLan = 'api.allowLan';
  static const String port = 'api.port';

  /// Разрешённые каталоги для файловых запросов API (переводы строк или `;`).
  static const String allowedRoots = 'api.allowedRoots';

  /// Ключ токена в `KeyStore` (`KeyStore.read/write`, не в БД).
  static const String token = 'omniforge.api.token';

  /// Ключ JSON-списка дополнительных токенов с ограниченными правами.
  static const String scopedTokens = 'omniforge.api.scopedTokens';

  /// Настройка «шифровать локальный API по HTTPS (самоподписанный сертификат)».
  static const String tlsEnabled = ApiTlsKeys.enabledSetting;

  /// Ключ самоподписанного TLS-сертификата и ключа в `KeyStore`.
  static const String tlsCertificate = ApiTlsKeys.certificateKey;

  static const int defaultPort = 48920;
  static const int minPort = 1024;
  static const int maxPort = 65535;
}

/// Максимальное число разрешённых каталогов API.
const int kMaxApiAllowedRoots = 64;

/// Разбирает сохранённое значение `api.allowedRoots` (строки/`;`).
List<String> parseAllowedRootsSetting(String? raw) {
  if (raw == null) return const <String>[];
  final result = <String>[];
  for (final part in raw.split(RegExp(r'[\r\n;]+'))) {
    final trimmed = part.trim();
    if (trimmed.isEmpty) continue;
    final normalized = p.normalize(trimmed);
    if (!result.contains(normalized)) result.add(normalized);
  }
  return List<String>.unmodifiable(result);
}

/// Проверяет и каноникализирует список разрешённых каталогов API.
///
/// Каждый элемент должен быть абсолютным существующим каталогом; ссылки
/// раскрываются (`resolveSymbolicLinksSync`), дубликаты удаляются. Пустой
/// список допустим (файловые запросы API будут отклоняться 403).
List<String> validateAllowedRoots(Iterable<String> roots) {
  final result = <String>[];
  for (final raw in roots) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) continue;
    if (trimmed.contains('\u0000')) {
      throw ArgumentError.value(
        raw,
        'allowedRoots',
        'Путь разрешённого каталога содержит недопустимые символы.',
      );
    }
    if (!p.isAbsolute(trimmed)) {
      throw ArgumentError.value(
        raw,
        'allowedRoots',
        'Разрешённый каталог должен быть абсолютным путём: $trimmed',
      );
    }
    final normalized = p.normalize(trimmed);
    final type = FileSystemEntity.typeSync(normalized, followLinks: true);
    if (type == FileSystemEntityType.notFound) {
      throw ArgumentError.value(
        raw,
        'allowedRoots',
        'Разрешённый каталог не найден: $normalized',
      );
    }
    if (type != FileSystemEntityType.directory) {
      throw ArgumentError.value(
        raw,
        'allowedRoots',
        'Разрешённый путь не является каталогом: $normalized',
      );
    }
    String canonical;
    try {
      canonical = p.normalize(Directory(normalized).resolveSymbolicLinksSync());
    } on FileSystemException {
      canonical = normalized;
    }
    if (!result.contains(canonical)) result.add(canonical);
  }
  if (result.length > kMaxApiAllowedRoots) {
    throw ArgumentError.value(
      roots,
      'allowedRoots',
      'Слишком много разрешённых каталогов (максимум $kMaxApiAllowedRoots).',
    );
  }
  return List<String>.unmodifiable(result);
}

/// Состояние локального API-сервера для UI настроек (immutable).
class ApiServerState {
  const ApiServerState({
    required this.enabled,
    required this.running,
    required this.allowLan,
    required this.port,
    required this.token,
    this.allowedRoots = const <String>[],
    this.scopedTokens = const <ApiScopedToken>[],
    this.tlsEnabled = false,
    this.tlsFingerprint,
    this.tlsCertificatePem,
    this.tlsSubjectAltNames = const <String>[],
    this.tlsNotAfter,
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

  /// Разрешённые каталоги для файловых запросов API (пусто — запрещено всё).
  final List<String> allowedRoots;

  /// Дополнительные токены с ограниченными правами (scope-based access).
  final List<ApiScopedToken> scopedTokens;

  /// Включён ли локальный HTTPS (самоподписанный сертификат).
  final bool tlsEnabled;

  /// SHA-256 отпечаток локального TLS-сертификата (hex).
  final String? tlsFingerprint;

  /// PEM-сертификат (публичная часть, можно копировать/экспортировать).
  final String? tlsCertificatePem;

  /// SAN сертификата (`DNS:…`, `IP:…`).
  final List<String> tlsSubjectAltNames;

  /// Срок действия TLS-сертификата (UTC).
  final DateTime? tlsNotAfter;

  /// Адрес `http://127.0.0.1:<port>` или `https://…`, пока сервер запущен.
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
    List<String>? allowedRoots,
    List<ApiScopedToken>? scopedTokens,
    bool? tlsEnabled,
    String? tlsFingerprint,
    String? tlsCertificatePem,
    List<String>? tlsSubjectAltNames,
    DateTime? tlsNotAfter,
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
      allowedRoots: allowedRoots ?? this.allowedRoots,
      scopedTokens: scopedTokens ?? this.scopedTokens,
      tlsEnabled: tlsEnabled ?? this.tlsEnabled,
      tlsFingerprint: tlsFingerprint ?? this.tlsFingerprint,
      tlsCertificatePem: tlsCertificatePem ?? this.tlsCertificatePem,
      tlsSubjectAltNames: tlsSubjectAltNames ?? this.tlsSubjectAltNames,
      tlsNotAfter: tlsNotAfter ?? this.tlsNotAfter,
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
    required this.allowedRoots,
    required this.tlsEnabled,
  });

  final bool enabled;
  final bool allowLan;
  final int port;
  final List<String> allowedRoots;
  final bool tlsEnabled;
}

/// Контроллер локального REST/WebSocket API: настройки в Drift, токен в
/// `KeyStore`, жизненный цикл [LocalApiServer].
///
/// Сервер создаётся и перезапускается только в ответ на явные действия
/// пользователя/настройки; сеть наружу не используется. Ошибки привязки порта
/// и конфигурации сохраняются в [ApiServerState.error] и не роняют провайдер.
class ApiServerController extends AsyncNotifier<ApiServerState> {
  ApiServerController({
    this.healthCacheTtl = const Duration(seconds: 30),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  static const String _logTag = 'api';
  static const Duration _pendingStopWait = Duration(seconds: 5);
  static final Map<int, Future<void>> _pendingStopsByPort =
      <int, Future<void>>{};

  /// Время жизни кэша `engineRegistry.probeAll()` для `GET /health`.
  final Duration healthCacheTtl;
  final DateTime Function() _clock;

  LocalApiServer? _server;
  bool _active = true;
  Future<void> _tail = Future<void>.value();
  Future<void>? _stopping;
  List<EngineHealth>? _engineHealthCache;
  DateTime? _engineHealthCacheAt;
  Future<List<EngineHealth>>? _engineHealthProbe;

  @override
  Future<ApiServerState> build() async {
    _active = true;
    ref.onDispose(() {
      _active = false;
      final server = _server;
      _server = null;
      if (server != null) {
        unawaited(_stopServerAndWait(server));
      }
    });
    final database = await ref.watch(databaseProvider.future);
    if (!_active) return _defaultState();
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
    bool? tlsEnabled,
  }) async {
    _validatePort(port);
    await _locked(() async {
      final database = await _databaseOrNull();
      if (database == null) return;
      await database.setSetting(
        ApiSettingKeys.enabled,
        enabled ? 'true' : 'false',
      );
      await database.setSetting(
        ApiSettingKeys.allowLan,
        allowLan ? 'true' : 'false',
      );
      await database.setSetting(ApiSettingKeys.port, '$port');
      if (tlsEnabled != null) {
        await database.setSetting(
          ApiSettingKeys.tlsEnabled,
          tlsEnabled ? 'true' : 'false',
        );
        ref.read(lanDropServiceProvider).invalidateTls();
      }
      if (!_active) return;
      final allowedRootsRaw = await database.getSetting(
        ApiSettingKeys.allowedRoots,
      );
      final storedTls =
          tlsEnabled ??
          ((await database.getSetting(ApiSettingKeys.tlsEnabled)) == 'true');
      if (!_active) return;
      final token = await _ensureToken();
      if (!_active) return;
      final scopedTokens = await _loadScopedTokens();
      if (!_active) return;
      final base = await _composeState(
        enabled: enabled,
        allowLan: allowLan,
        port: port,
        token: token,
        allowedRoots: parseAllowedRootsSetting(allowedRootsRaw),
        scopedTokens: scopedTokens,
        tlsEnabled: storedTls,
        busy: true,
      );
      _setState(base);
      final result = await _finishApply(database, base);
      if (!_active) return;
      _setState(result);
    });
  }

  /// Включает/выключает локальный API, сохраняя остальные настройки.
  Future<void> setEnabled(bool value) async {
    final database = await _databaseOrNull();
    if (database == null) return;
    final current = await _readSettings(database);
    if (!_active) return;
    await applyConfig(
      enabled: value,
      allowLan: current.allowLan,
      port: current.port,
    );
  }

  /// Включает/выключает LAN-режим (требует токен, который всегда задан).
  Future<void> setAllowLan(bool value) async {
    final database = await _databaseOrNull();
    if (database == null) return;
    final current = await _readSettings(database);
    if (!_active) return;
    await applyConfig(
      enabled: current.enabled,
      allowLan: value,
      port: current.port,
    );
  }

  /// Включает/выключает локальный HTTPS (самоподписанный сертификат).
  Future<void> setTlsEnabled(bool value) async {
    final database = await _databaseOrNull();
    if (database == null) return;
    final current = await _readSettings(database);
    if (!_active) return;
    await applyConfig(
      enabled: current.enabled,
      allowLan: current.allowLan,
      port: current.port,
      tlsEnabled: value,
    );
  }

  /// Перегенерирует self-signed TLS-сертификат (новые SAN/срок/ключ).
  Future<void> regenerateTlsCertificate() async {
    await _locked(() async {
      final database = await _databaseOrNull();
      if (database == null) return;
      final current = await _readSettings(database);
      if (!_active) return;
      try {
        await _ensureTlsCertificate(forceRegenerate: true);
      } on Object catch (error) {
        final message = error is ApiTlsException
            ? error.message
            : 'Не удалось перегенерировать TLS-сертификат: $error';
        final existing = await _composeState(
          enabled: current.enabled,
          allowLan: current.allowLan,
          port: current.port,
          token: await _ensureToken(),
          allowedRoots: current.allowedRoots,
          scopedTokens: await _loadScopedTokens(),
          tlsEnabled: current.tlsEnabled,
        );
        if (_active) _setState(existing.copyWith(error: message));
        return;
      }
      if (!_active) return;
      final token = await _ensureToken();
      if (!_active) return;
      final base = await _composeState(
        enabled: current.enabled,
        allowLan: current.allowLan,
        port: current.port,
        token: token,
        allowedRoots: current.allowedRoots,
        scopedTokens: await _loadScopedTokens(),
        tlsEnabled: current.tlsEnabled,
        busy: true,
      );
      _setState(base);
      final result = await _finishApply(database, base);
      if (!_active) return;
      _setState(result);
    });
  }

  /// Меняет порт и перезапускает сервер при необходимости.
  Future<void> setPort(int value) async {
    _validatePort(value);
    final database = await _databaseOrNull();
    if (database == null) return;
    final current = await _readSettings(database);
    if (!_active) return;
    await applyConfig(
      enabled: current.enabled,
      allowLan: current.allowLan,
      port: value,
    );
  }

  /// Сохраняет разрешённые каталоги API (allowlist) и применяет их.
  ///
  /// Каждый путь должен быть абсолютным существующим каталогом; пустой список
  /// допустим (файловые запросы API будут отклоняться 403).
  Future<void> setAllowedRoots(List<String> roots) async {
    final normalized = validateAllowedRoots(roots);
    await _locked(() async {
      final database = await _databaseOrNull();
      if (database == null) return;
      final current = await _readSettings(database);
      if (!_active) return;
      await database.setSetting(
        ApiSettingKeys.allowedRoots,
        normalized.join('\n'),
      );
      if (!_active) return;
      final token = await _ensureToken();
      if (!_active) return;
      final scopedTokens = await _loadScopedTokens();
      if (!_active) return;
      final base = await _composeState(
        enabled: current.enabled,
        allowLan: current.allowLan,
        port: current.port,
        token: token,
        allowedRoots: normalized,
        scopedTokens: scopedTokens,
        tlsEnabled: current.tlsEnabled,
        busy: true,
      );
      _setState(base);
      final result = await _finishApply(database, base);
      if (!_active) return;
      _setState(result);
    });
  }

  /// Генерирует новый токен, сохраняет его в `KeyStore` и перезапускает
  /// работающий сервер (существующие клиенты теряют доступ).
  Future<void> regenerateToken() async {
    await _locked(() async {
      final database = await _databaseOrNull();
      if (database == null) return;
      final current = await _readSettings(database);
      if (!_active) return;
      final token = generateApiToken();
      await ref.read(keyStoreProvider).write(ApiSettingKeys.token, token);
      if (!_active) return;
      final scopedTokens = await _loadScopedTokens();
      if (!_active) return;
      final base = await _composeState(
        enabled: current.enabled,
        allowLan: current.allowLan,
        port: current.port,
        token: token,
        allowedRoots: current.allowedRoots,
        scopedTokens: scopedTokens,
        tlsEnabled: current.tlsEnabled,
        busy: true,
      );
      _setState(base);
      final result = await _finishApply(database, base);
      if (!_active) return;
      _setState(result);
    });
  }

  /// Перечитывает настройки из БД и перезапускает сервер при необходимости.
  Future<void> restart() async {
    await _locked(() async {
      final database = await _databaseOrNull();
      if (database == null) return;
      final result = await _buildFromSettings(database);
      if (!_active) return;
      _setState(result);
    });
  }

  /// Обновляет состояние (синоним [restart]).
  Future<void> refresh() => restart();

  /* ------------------------------------------------------------ внутреннее */

  static ApiServerState _defaultState() => const ApiServerState(
    enabled: false,
    running: false,
    allowLan: false,
    port: ApiSettingKeys.defaultPort,
    token: '',
  );

  Future<AppDatabase?> _databaseOrNull() async {
    if (!_active) return null;
    final database = await ref.read(databaseProvider.future);
    return _active ? database : null;
  }

  Future<List<EngineHealth>> _cachedEngineHealth() {
    final now = _clock();
    final cached = _engineHealthCache;
    final cachedAt = _engineHealthCacheAt;
    if (cached != null && cachedAt != null) {
      final age = now.difference(cachedAt);
      if (!age.isNegative && age < healthCacheTtl) {
        return Future<List<EngineHealth>>.value(cached);
      }
    }
    final inFlight = _engineHealthProbe;
    if (inFlight != null) return inFlight;
    final future = () async {
      try {
        final registry = ref.read(engineRegistryProvider);
        final result = await registry.probeAll();
        _engineHealthCache = List<EngineHealth>.unmodifiable(result);
        _engineHealthCacheAt = _clock();
        return _engineHealthCache!;
      } on Object catch (error) {
        // Ошибка опроса не должна ломать /health: отдаём последний кэш или
        // пустой список движков.
        AppLogger.warn(
          _logTag,
          'Не удалось опросить движки для /health: ${error.runtimeType}',
        );
        return _engineHealthCache ?? const <EngineHealth>[];
      } finally {
        _engineHealthProbe = null;
      }
    }();
    _engineHealthProbe = future;
    return future;
  }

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
    final rootsRaw = await database.getSetting(ApiSettingKeys.allowedRoots);
    final tlsEnabled =
        (await database.getSetting(ApiSettingKeys.tlsEnabled)) == 'true';
    final parsed = _parsePort(portRaw);
    return _ApiSettings(
      enabled: enabled,
      allowLan: allowLan,
      port: parsed ?? ApiSettingKeys.defaultPort,
      allowedRoots: parseAllowedRootsSetting(rootsRaw),
      tlsEnabled: tlsEnabled,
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

  Future<List<ApiScopedToken>> _loadScopedTokens() async {
    final keyStore = ref.read(keyStoreProvider);
    return parseApiScopedTokens(
      await keyStore.read(ApiSettingKeys.scopedTokens),
    );
  }

  Future<ApiTlsCertificate?> _loadTlsCertificate() async {
    final keyStore = ref.read(keyStoreProvider);
    return ApiTlsCertificate.fromStorageJson(
      await keyStore.read(ApiSettingKeys.tlsCertificate),
    );
  }

  /// Загружает действующий самоподписанный TLS-сертификат или генерирует
  /// новый (с SAN для localhost, loopback и локальных интерфейсов).
  Future<ApiTlsCertificate> _ensureTlsCertificate({
    bool forceRegenerate = false,
  }) async {
    final keyStore = ref.read(keyStoreProvider);
    if (!forceRegenerate) {
      final existing = await _loadTlsCertificate();
      if (existing != null && !existing.isExpired) return existing;
    }
    final names = await collectLocalTlsSubjectNames();
    final generated = await generateApiTlsCertificate(
      dnsNames: names.dnsNames,
      ipAddresses: names.ipAddresses,
    );
    await keyStore.write(
      ApiSettingKeys.tlsCertificate,
      generated.toStorageJson(),
    );
    ref.read(lanDropServiceProvider).invalidateTls();
    return generated;
  }

  Future<ApiServerState> _composeState({
    required bool enabled,
    required bool allowLan,
    required int port,
    required String token,
    required List<String> allowedRoots,
    required List<ApiScopedToken> scopedTokens,
    required bool tlsEnabled,
    bool busy = false,
  }) async {
    ApiTlsCertificate? cert;
    if (tlsEnabled) {
      try {
        cert = await _loadTlsCertificate();
        if (cert == null || cert.isExpired) {
          cert = await _ensureTlsCertificate(forceRegenerate: cert != null);
        }
      } on Object catch (error) {
        AppLogger.warn(
          _logTag,
          'Не удалось подготовить TLS-сертификат API: ${error.runtimeType}',
        );
      }
    }
    return ApiServerState(
      enabled: enabled,
      running: false,
      allowLan: allowLan,
      port: port,
      token: token,
      allowedRoots: allowedRoots,
      scopedTokens: scopedTokens,
      tlsEnabled: tlsEnabled,
      tlsFingerprint: cert?.fingerprintSha256,
      tlsCertificatePem: cert?.certificatePem,
      tlsSubjectAltNames: cert?.subjectAltNames ?? const <String>[],
      tlsNotAfter: cert?.notAfter,
      busy: busy,
    );
  }

  /// Создаёт дополнительный токен с ограниченными правами, сохраняет его в
  /// защищённом хранилище и перезапускает работающий сервер.
  Future<ApiScopedToken> createScopedToken({
    required String label,
    required List<String> scopes,
  }) {
    return _locked<ApiScopedToken>(() async {
      final database = await _databaseOrNull();
      if (database == null) {
        throw const ApiServerException('Локальный API недоступен.');
      }
      final current = await _readSettings(database);
      if (!_active) {
        throw const ApiServerException('Локальный API недоступен.');
      }
      final existing = await _loadScopedTokens();
      if (existing.length >= kMaxApiScopedTokens) {
        throw ArgumentError(
          'Достигнут предел количества дополнительных токенов API '
          '($kMaxApiScopedTokens).',
        );
      }
      var created = ApiScopedToken.generate(label: label, scopes: scopes);
      final usedSecrets = <String>{
        await _ensureToken(),
        for (final token in existing) token.token,
      };
      var attempts = 0;
      while (usedSecrets.contains(created.token) && attempts < 4) {
        created = ApiScopedToken.generate(
          label: label,
          scopes: scopes,
          id: created.id,
        );
        attempts++;
      }
      final updated = <ApiScopedToken>[...existing, created];
      await ref
          .read(keyStoreProvider)
          .write(ApiSettingKeys.scopedTokens, encodeApiScopedTokens(updated));
      if (!_active) return created;
      final token = await _ensureToken();
      if (!_active) return created;
      final base = await _composeState(
        enabled: current.enabled,
        allowLan: current.allowLan,
        port: current.port,
        token: token,
        allowedRoots: current.allowedRoots,
        scopedTokens: updated,
        tlsEnabled: current.tlsEnabled,
        busy: true,
      );
      _setState(base);
      final result = await _finishApply(database, base);
      if (_active) _setState(result);
      return created;
    });
  }

  /// Отзывает дополнительный токен по [id]; работающий сервер перезапускается.
  Future<void> revokeScopedToken(String id) {
    return _locked<void>(() async {
      final database = await _databaseOrNull();
      if (database == null) return;
      final current = await _readSettings(database);
      if (!_active) return;
      final existing = await _loadScopedTokens();
      final updated = existing
          .where((token) => token.id != id)
          .toList(growable: false);
      if (updated.length == existing.length) return;
      await ref
          .read(keyStoreProvider)
          .write(ApiSettingKeys.scopedTokens, encodeApiScopedTokens(updated));
      if (!_active) return;
      final token = await _ensureToken();
      if (!_active) return;
      final base = await _composeState(
        enabled: current.enabled,
        allowLan: current.allowLan,
        port: current.port,
        token: token,
        allowedRoots: current.allowedRoots,
        scopedTokens: updated,
        tlsEnabled: current.tlsEnabled,
        busy: true,
      );
      _setState(base);
      final result = await _finishApply(database, base);
      if (_active) _setState(result);
    });
  }

  Future<ApiServerState> _buildFromSettings(AppDatabase database) async {
    final settings = await _readSettings(database);
    if (!_active) return _defaultState();
    final token = await _ensureToken();
    if (!_active) return _defaultState();
    final scopedTokens = await _loadScopedTokens();
    if (!_active) return _defaultState();
    final base = await _composeState(
      enabled: settings.enabled,
      allowLan: settings.allowLan,
      port: settings.port,
      token: token,
      allowedRoots: settings.allowedRoots,
      scopedTokens: scopedTokens,
      tlsEnabled: settings.tlsEnabled,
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
    await _waitForPendingStops(base.port);
    if (!_active) {
      return base.copyWith(
        running: false,
        clearLoopbackUrl: true,
        lanUrls: const <String>[],
        busy: false,
      );
    }
    SecurityContext? securityContext;
    ApiTlsCertificate? tlsCertificate;
    if (base.tlsEnabled) {
      try {
        var cert = await _loadTlsCertificate();
        if (cert == null || cert.isExpired) {
          cert = await _ensureTlsCertificate(forceRegenerate: cert != null);
        }
        tlsCertificate = cert;
        securityContext = cert.toServerContext();
      } on Object catch (error) {
        return base.copyWith(
          running: false,
          clearLoopbackUrl: true,
          lanUrls: const <String>[],
          error: error is ApiTlsException
              ? error.message
              : 'Не удалось подготовить TLS-сертификат: ${_describeError(error)}',
          busy: false,
        );
      }
    }
    final ApiConfig config;
    try {
      config = ApiConfig(
        allowLan: base.allowLan,
        port: base.port,
        token: base.token,
        scopedTokens: base.scopedTokens,
        securityContext: securityContext,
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
    if (!_active) {
      return base.copyWith(
        running: false,
        clearLoopbackUrl: true,
        lanUrls: const <String>[],
        busy: false,
      );
    }
    final AppVersion version = ref.read(currentVersionProvider);
    final server = LocalApiServer(
      database: database,
      queue: queue,
      config: config,
      appVersion: version.semver,
      engineHealthProvider: _cachedEngineHealth,
      maxConcurrentJobs: () => queue.maxConcurrent,
      lanDropShareHandler: _handleLanDropShare,
      eventPollInterval: const Duration(milliseconds: 500),
      allowedRoots: base.allowedRoots,
    );
    _server = server;
    if (!_active) {
      if (identical(_server, server)) _server = null;
      return base.copyWith(
        running: false,
        clearLoopbackUrl: true,
        lanUrls: const <String>[],
        busy: false,
      );
    }
    try {
      await server.start();
      if (!_active || !identical(_server, server)) {
        if (identical(_server, server)) _server = null;
        await _stopServerAndWait(server);
        return base.copyWith(
          running: false,
          clearLoopbackUrl: true,
          lanUrls: const <String>[],
          busy: false,
        );
      }
      return base.copyWith(
        running: server.isRunning,
        token: base.token,
        loopbackUrl: server.loopbackUrl,
        lanUrls: server.lanUrls,
        tlsFingerprint:
            tlsCertificate?.fingerprintSha256 ?? base.tlsFingerprint,
        tlsCertificatePem:
            tlsCertificate?.certificatePem ?? base.tlsCertificatePem,
        tlsSubjectAltNames:
            tlsCertificate?.subjectAltNames ?? base.tlsSubjectAltNames,
        tlsNotAfter: tlsCertificate?.notAfter ?? base.tlsNotAfter,
        clearError: true,
        busy: false,
      );
    } on Object catch (error) {
      AppLogger.warn(
        _logTag,
        'Не удалось запустить локальный API: ${error.runtimeType}',
      );
      if (identical(_server, server)) _server = null;
      await _stopServerAndWait(server);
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
      await _stopServerAndWait(server);
    }
    final stopping = _stopping;
    if (stopping != null) {
      try {
        await stopping;
      } on Object catch (_) {
        // Ошибки остановки уже залогированы в _stopServerQuietly.
      }
    }
  }

  Future<void> _waitForPendingStops(int port) async {
    final stopping = _stopping;
    if (stopping != null) {
      try {
        await stopping;
      } on Object catch (_) {
        // Ошибки остановки уже залогированы.
      }
    }
    if (port <= 0) return;
    final pending = _pendingStopsByPort[port];
    if (pending != null) {
      try {
        await pending.timeout(_pendingStopWait);
      } on Object catch (_) {
        // Не блокируем запуск дольше таймаута; новый bind вернёт ошибку,
        // если порт всё ещё удерживается.
      }
    }
  }

  Future<void> _stopServerAndWait(LocalApiServer server) {
    final port = server.port;
    final stopFuture = _stopServerQuietly(server);
    final previous = _stopping;
    final Future<void> tracked;
    if (previous != null && !identical(previous, stopFuture)) {
      tracked = () async {
        try {
          await previous;
        } on Object catch (_) {
          // Предыдущая остановка уже обработана.
        }
        await stopFuture;
      }();
    } else {
      tracked = stopFuture;
    }
    _stopping = tracked;
    if (port != null && port > 0) {
      _pendingStopsByPort[port] = tracked;
    }
    unawaited(
      tracked.whenComplete(() {
        if (identical(_stopping, tracked)) _stopping = null;
        if (port != null &&
            port > 0 &&
            identical(_pendingStopsByPort[port], tracked)) {
          _pendingStopsByPort.remove(port);
        }
      }),
    );
    return tracked;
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
      () => ApiServerController(),
    );

/// Провайдер диспетчера локальных webhooks (слушает завершения заданий).
final webhookDispatcherProvider = FutureProvider<WebhookDispatcher>((
  ref,
) async {
  final database = await ref.watch(databaseProvider.future);
  final queue = await ref.watch(jobQueueProvider.future);
  final dispatcher = WebhookDispatcher(database: database, queue: queue);
  ref.onDispose(() {
    unawaited(dispatcher.dispose());
  });
  dispatcher.start();
  return dispatcher;
});
