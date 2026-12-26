import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../logging/app_logger.dart';

/// Абстракция защищённого хранилища (Keychain/Keystore/DPAPI-совместимое).
///
/// В приложении используется [FlutterSecureKeyStore], в тестах — [InMemoryKeyStore].
abstract interface class KeyStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// Защищённое хранилище на базе `flutter_secure_storage`.
class FlutterSecureKeyStore implements KeyStore {
  FlutterSecureKeyStore([FlutterSecureStorage? storage])
    : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// Хранилище в памяти (только для тестов и изолированных сценариев).
class InMemoryKeyStore implements KeyStore {
  final Map<String, String> _values = <String, String>{};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _values.remove(key);
  }
}

/// Хранилище-заглушка на случай недоступности платформенного хранилища:
/// не сохраняет значения и пишет предупреждение в журнал.
///
/// Используется ТОЛЬКО для чтения некритичных настроек; секреты в него писать
/// запрещено (сервисы проверяют тип хранилища перед сохранением ключей).
class UnavailableKeyStore implements KeyStore {
  @override
  Future<String?> read(String key) async {
    AppLogger.warn('keystore', 'Защищённое хранилище недоступно (read $key)');
    return null;
  }

  @override
  Future<void> write(String key, String value) async {
    AppLogger.warn('keystore', 'Защищённое хранилище недоступно (write $key)');
  }

  @override
  Future<void> delete(String key) async {}
}
