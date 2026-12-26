import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../../core/security/pbkdf2.dart';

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
    return ApiConfig._(
      bindAddress: address,
      allowLan: allowLan,
      port: port,
      token: effectiveToken,
      requireAuth: requireAuth,
    );
  }

  const ApiConfig._({
    required this.bindAddress,
    required this.allowLan,
    required this.port,
    required this.token,
    required this.requireAuth,
  });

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

  /// Задан ли непустой токен.
  bool get hasToken => token != null && token!.isNotEmpty;

  /// Будет ли сервер требовать токен для не-health эндпоинтов.
  ///
  /// В LAN-режиме авторизация обязательна всегда; в loopback — только при
  /// заданном токене и `requireAuth == true`.
  bool get authRequired => allowLan || (requireAuth && hasToken);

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
  }) {
    return ApiConfig(
      bindAddress: bindAddress ?? this.bindAddress,
      allowLan: allowLan ?? this.allowLan,
      port: port ?? this.port,
      token: clearToken ? null : (token ?? this.token),
      requireAuth: requireAuth ?? this.requireAuth,
    );
  }

  @override
  String toString() {
    final tokenState = hasToken ? 'token=<скрыт>' : 'token=нет';
    return 'ApiConfig(bind=${bindAddress.address}, allowLan=$allowLan, '
        'port=$port, requireAuth=$requireAuth, $tokenState)';
  }
}
