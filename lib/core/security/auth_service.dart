import 'dart:convert';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';

import '../error/app_exception.dart';
import '../logging/app_logger.dart';
import '../storage/key_store.dart';
import 'pbkdf2.dart';

/// Результат проверки доступности биометрии.
class BiometricAvailability {
  const BiometricAvailability({
    required this.supported,
    required this.enrolled,
  });

  const BiometricAvailability.unsupported()
    : supported = false,
      enrolled = false;

  final bool supported;
  final bool enrolled;

  bool get ready => supported && enrolled;
}

/// Абстракция биометрической аутентификации (Windows Hello / BiometricPrompt).
abstract interface class BiometricAuthenticator {
  Future<BiometricAvailability> availability();
  Future<bool> authenticate(String reason);
}

/// Реализация через `local_auth` (Android BiometricPrompt, Windows Hello).
class LocalAuthBiometricAuthenticator implements BiometricAuthenticator {
  LocalAuthBiometricAuthenticator([LocalAuthentication? auth])
    : _auth = auth ?? LocalAuthentication();

  final LocalAuthentication _auth;

  @override
  Future<BiometricAvailability> availability() async {
    try {
      final supported = await _auth.isDeviceSupported();
      if (!supported) return const BiometricAvailability.unsupported();
      final enrolled = await _auth.getAvailableBiometrics();
      return BiometricAvailability(
        supported: true,
        enrolled: enrolled.isNotEmpty,
      );
    } on LocalAuthException catch (error) {
      AppLogger.info('auth', 'Биометрия недоступна: ${error.code.name}');
      return const BiometricAvailability.unsupported();
    } on PlatformException catch (error) {
      AppLogger.info('auth', 'Биометрия недоступна: ${error.code}');
      return const BiometricAvailability.unsupported();
    } on MissingPluginException {
      return const BiometricAvailability.unsupported();
    }
  }

  @override
  Future<bool> authenticate(String reason) async {
    try {
      return await _auth.authenticate(
        localizedReason: reason,
        biometricOnly: false,
      );
    } on LocalAuthException catch (error) {
      AppLogger.info(
        'auth',
        'Биометрическая проверка не пройдена: ${error.code.name}',
      );
      return false;
    } on PlatformException catch (error) {
      AppLogger.info('auth', 'Ошибка биометрии: ${error.code}');
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}

/// Запись о PIN-коде: соль, хеш PBKDF2-HMAC-SHA256 и число итераций.
class PinRecord {
  const PinRecord({
    required this.saltHex,
    required this.hashHex,
    required this.iterations,
  });

  final String saltHex;
  final String hashHex;
  final int iterations;

  Map<String, Object?> toJson() => <String, Object?>{
    'algo': 'pbkdf2-hmac-sha256',
    'salt': saltHex,
    'hash': hashHex,
    'iterations': iterations,
  };

  factory PinRecord.fromJson(Map<String, Object?> json) {
    return PinRecord(
      saltHex: (json['salt'] ?? '').toString(),
      hashHex: (json['hash'] ?? '').toString(),
      iterations: (json['iterations'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Сервис локальной аутентификации и ключей: PIN (PBKDF2 + соль), биометрия,
/// ключ шифрования базы данных.
///
/// Секреты хранятся только в [KeyStore] (защищённое хранилище ОС).
class AuthService {
  AuthService({required this.keyStore, BiometricAuthenticator? biometrics})
    : _biometrics = biometrics ?? LocalAuthBiometricAuthenticator();

  static const String pinKey = 'omniforge.pin.v1';
  static const String dbKeyName = 'omniforge.db.key.v1';
  static const int pinIterations = 210000;
  static const int minPinLength = 4;
  static const int maxPinLength = 12;
  static const int keyLengthBytes = 32;

  final KeyStore keyStore;
  final BiometricAuthenticator _biometrics;
  final Random _random = Random.secure();

  BiometricAuthenticator get biometrics => _biometrics;

  Future<BiometricAvailability> biometricAvailability() =>
      _biometrics.availability();

  Future<bool> authenticateWithBiometrics(String reason) =>
      _biometrics.authenticate(reason);

  /// Сохраняет PIN в виде PBKDF2-хеша. Бросает [AuthException] при слабом PIN.
  Future<void> setPin(String pin) async {
    _validatePinFormat(pin);
    final salt = Uint8List(16);
    for (var i = 0; i < salt.length; i++) {
      salt[i] = _random.nextInt(256);
    }
    final hash = pbkdf2HmacSha256(
      password: utf8.encode(pin),
      salt: salt,
      iterations: pinIterations,
      keyLength: 32,
    );
    final record = PinRecord(
      saltHex: toHex(salt),
      hashHex: toHex(hash),
      iterations: pinIterations,
    );
    await keyStore.write(pinKey, jsonEncode(record.toJson()));
  }

  Future<PinRecord?> readPinRecord() async {
    final raw = await keyStore.read(pinKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, Object?>) return null;
      final record = PinRecord.fromJson(decoded);
      if (record.saltHex.isEmpty || record.hashHex.isEmpty) return null;
      if (record.iterations < 1000) return null;
      return record;
    } on FormatException {
      return null;
    }
  }

  Future<bool> isPinConfigured() async => (await readPinRecord()) != null;

  /// Проверяет PIN за постоянное время. При отсутствии PIN возвращает `false`.
  Future<bool> verifyPin(String pin) async {
    final record = await readPinRecord();
    if (record == null) return false;
    final salt = fromHex(record.saltHex);
    final expected = fromHex(record.hashHex);
    if (salt == null || expected == null) return false;
    final actual = pbkdf2HmacSha256(
      password: utf8.encode(pin),
      salt: salt,
      iterations: record.iterations,
      keyLength: expected.length,
    );
    return constantTimeEquals(actual, expected);
  }

  Future<void> clearPin() => keyStore.delete(pinKey);

  /// Возвращает hex-ключ SQLCipher (32 байта), создавая его при первом запуске.
  ///
  /// Ключ хранится только в защищённом хранилище ОС и никогда не логируется.
  Future<String> databaseKeyHex() async {
    final existing = await keyStore.read(dbKeyName);
    if (existing != null && existing.length == keyLengthBytes * 2) {
      final decoded = fromHex(existing);
      if (decoded != null && decoded.length == keyLengthBytes) {
        return existing.toLowerCase();
      }
    }
    final key = Uint8List(keyLengthBytes);
    for (var i = 0; i < key.length; i++) {
      key[i] = _random.nextInt(256);
    }
    final hex = toHex(key);
    await keyStore.write(dbKeyName, hex);
    return hex;
  }

  void _validatePinFormat(String pin) {
    if (pin.length < minPinLength || pin.length > maxPinLength) {
      throw AuthException(
        'PIN должен содержать от $minPinLength до $maxPinLength цифр.',
      );
    }
    if (!RegExp(r'^\d+$').hasMatch(pin)) {
      throw const AuthException('PIN может содержать только цифры.');
    }
    if (pin.split('').toSet().length == 1) {
      throw const AuthException('PIN не должен состоять из одинаковых цифр.');
    }
  }
}
