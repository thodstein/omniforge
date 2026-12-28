import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../../core/security/pbkdf2.dart';
import 'api_tokens.dart';

/// Ошибка конфигурации локального REST/WebSocket API OmniForge.
class ApiConfigException implements Exception {
  const ApiConfigException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => 'ApiConfigException: $message';
}

/// Генерирует криптостойкий токен доступа к локальному API.
///
/// Использует [Random.secure]; минимум 32 случайных байта (256 бит).
/// Результат — hex-строка (64 символа для значения по умолчанию).
String generateApiToken({int byteLength = 32}) {
  if (byteLength < 32) {
    throw ArgumentError.value(
      byteLength,
      'byteLength',
      'Токен API должен содержать не менее 32 случайных байт',
    );
  }
  final random = Random.secure();
  final bytes = List<int>.generate(
    byteLength,
    (_) => random.nextInt(256),
    growable: false,
  );
  return toHex(bytes);
}

/// Сравнение строковых токенов за постоянное время.
///
/// Сравниваются SHA-256-дайджесты (фиксированная длина 32 байта), поэтому
/// время сравнения не зависит от длины токена и позиции первого несовпадения.
bool constantTimeTokenEquals(String expected, String provided) {
  final a = sha256.convert(utf8.encode(expected)).bytes;
  final b = sha256.convert(utf8.encode(provided)).bytes;
  return constantTimeEquals(a, b);
}

/// Конфигурация локального API ([LocalApiServer]).
///
/// * По умолчанию сервер слушает loopback `127.0.0.1` (внешние подключения
///   невозможны). Если задан [token], он проверяется для всех эндпоинтов кроме
///   `GET /api/v1/health`; без токена loopback-режим открыт только локально.
/// * [allowLan] = `true` переключает сервер на LAN-контур: адрес по умолчанию
///   `0.0.0.0` (или явно переданный [bindAddress], например VPN-интерфейс) и
///   **обязательный** непустой [token] (иначе [ApiConfigException]).
/// * Токен не логируется и не сериализуется; хранить его — задача слоя настроек
///   (защищённое хранилище ОС).
class ApiConfig {
  factory ApiConfig({
    InternetAddress? bindAddress,
    bool allowLan = false,
    int port = 48920,
    String? token,
    bool requireAuth = true,
    List<ApiScopedToken> scopedTokens = const <ApiScopedToken>[],
    SecurityContext? securityContext,
  }) {
    if (port < 0 || port > 65535) {
      throw ApiConfigException(
        'Некорректный порт локального API: $port (допустимо 0…65535).',
      );
    }
    final trimmedToken = token?.trim();
    final effectiveToken = trimmedToken == null || trimmedToken.isEmpty
        ? null
        : trimmedToken;
    if (allowLan) {
      if (!requireAuth) {
        throw const ApiConfigException(
          'LAN-режим API требует обязательной авторизации (requireAuth = true).',
        );
      }
      if (effectiveToken == null) {
        throw const ApiConfigException(
          'LAN-режим API требует непустой токен доступа (token).',
        );
      }
    }
    final address =
        bindAddress ??
        (allowLan ? InternetAddress.anyIPv4 : InternetAddress.loopbackIPv4);
    final validScoped = _validateScopedTokens(scopedTokens, effectiveToken);
    return ApiConfig._(
      bindAddress: address,
      allowLan: allowLan,
      port: port,
      token: effectiveToken,
      requireAuth: requireAuth,
      scopedTokens: validScoped,
      securityContext: securityContext,
    );
  }

  const ApiConfig._({
    required this.bindAddress,
    required this.allowLan,
    required this.port,
    required this.token,
    required this.requireAuth,
    required this.scopedTokens,
    required this.securityContext,
  });

  static List<ApiScopedToken> _validateScopedTokens(
    List<ApiScopedToken> tokens,
    String? mainToken,
  ) {
    if (tokens.isEmpty) return const <ApiScopedToken>[];
    if (tokens.length > kMaxApiScopedTokens) {
      throw const ApiConfigException(
        'Слишком много дополнительных токенов API '
        '(максимум $kMaxApiScopedTokens).',
      );
    }
    final ids = <String>{};
    final secrets = <String>{};
    if (mainToken != null) secrets.add(mainToken);
    final result = <ApiScopedToken>[];
    for (final token in tokens) {
      if (token.id.trim().isEmpty || token.label.trim().isEmpty) {
        throw const ApiConfigException(
          'Токен API должен иметь непустые id и имя.',
        );
      }
      if (token.token.trim().length < 16) {
        throw const ApiConfigException(
          'Секрет дополнительного токена API слишком короткий.',
        );
      }
      final scopes = normalizeScopes(token.scopes);
      if (scopes.isEmpty) {
        throw const ApiConfigException(
          'Дополнительный токен API не имеет ни одной области доступа.',
        );
      }
      if (!ids.add(token.id)) {
        throw ApiConfigException(
          'Дублирующийся идентификатор токена API: ${token.id}.',
        );
      }
      if (!secrets.add(token.token)) {
        throw const ApiConfigException(
          'Секреты токенов API должны быть уникальными.',
        );
      }
      result.add(
        ApiScopedToken(
          id: token.id,
          label: token.label,
          token: token.token,
          scopes: scopes,
          createdAt: token.createdAt,
        ),
      );
    }
    return List<ApiScopedToken>.unmodifiable(result);
  }

  /// Адрес прослушивания: `127.0.0.1` (loopback) или `0.0.0.0`/адрес интерфейса (LAN).
  final InternetAddress bindAddress;

  /// Разрешён ли приём подключений из локальной сети.
  final bool allowLan;

  /// Настроенный порт (`0` — эфемерный порт ОС, фактический доступен в `LocalApiServer.port`).
  final int port;

  /// Токен доступа (нормализованный, без пробелов по краям) или `null`.
  final String? token;

  /// Требовать ли токен в loopback-режиме, если он задан.
  final bool requireAuth;

  /// Дополнительные токены с ограниченными правами (scope-based access).
  final List<ApiScopedToken> scopedTokens;

  /// Контекст TLS для LAN-режима (`null` — обычный HTTP).
  final SecurityContext? securityContext;

  /// Включён ли HTTPS (самоподписанный локальный сертификат).
  bool get isTls => securityContext != null;

  /// Схема URL локального API (`http` или `https`).
  String get scheme => isTls ? 'https' : 'http';

  /// Задан ли непустой основной токен.
  bool get hasToken => token != null && token!.isNotEmpty;

  /// Заданы ли какие-либо токены (основной или дополнительные).
  bool get hasAnyToken => hasToken || scopedTokens.isNotEmpty;

  /// Находит области доступа для предъявленного токена [provided].
  ///
  /// Возвращает `null`, если токен не совпадает ни с основным, ни с одним из
  /// дополнительных. Основной токен всегда имеет полный доступ (`jobs:all`).
  /// Сравнение выполняется за постоянное время для каждого кандидата без
  /// раннего выхода по совпадению.
  Set<String>? resolveScopes(String provided) {
    if (provided.isEmpty) return null;
    final primary = token;
    var isPrimary = false;
    if (primary != null && primary.isNotEmpty) {
      isPrimary = constantTimeTokenEquals(primary, provided);
    }
    Set<String>? matched;
    for (final scoped in scopedTokens) {
      final equal = constantTimeTokenEquals(scoped.token, provided);
      if (equal && !isPrimary) {
        matched = scoped.scopes.toSet();
      }
    }
    if (isPrimary) return ApiScopes.all.toSet();
    return matched;
  }

  /// Будет ли сервер требовать токен для не-health эндпоинтов.
  ///
  /// В LAN-режиме авторизация обязательна всегда; в loopback — только при
  /// заданном токене и `requireAuth == true`.
  bool get authRequired => allowLan || (requireAuth && hasAnyToken);

  /// Копия конфигурации с переопределёнными полями.
  ///
  /// [clearToken] позволяет явно снять токен (в LAN-режиме это вызовет
  /// [ApiConfigException]).
  ApiConfig copyWith({
    InternetAddress? bindAddress,
    bool? allowLan,
    int? port,
    String? token,
    bool clearToken = false,
    bool? requireAuth,
    List<ApiScopedToken>? scopedTokens,
    SecurityContext? securityContext,
    bool clearSecurityContext = false,
  }) {
    return ApiConfig(
      bindAddress: bindAddress ?? this.bindAddress,
      allowLan: allowLan ?? this.allowLan,
      port: port ?? this.port,
      token: clearToken ? null : (token ?? this.token),
      requireAuth: requireAuth ?? this.requireAuth,
      scopedTokens: scopedTokens ?? this.scopedTokens,
      securityContext: clearSecurityContext
          ? null
          : (securityContext ?? this.securityContext),
    );
  }

  @override
  String toString() {
    final tokenState = hasToken ? 'token=<скрыт>' : 'token=нет';
    final scopedState = scopedTokens.isEmpty
        ? ''
        : ', scopedTokens=${scopedTokens.length}';
    return 'ApiConfig(bind=${bindAddress.address}, allowLan=$allowLan, '
        'port=$port, requireAuth=$requireAuth, $tokenState$scopedState, '
        'tls=$isTls)';
  }
}
