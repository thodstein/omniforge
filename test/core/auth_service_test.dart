import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/security/auth_service.dart';
import 'package:omniforge/core/storage/key_store.dart';

class _FakeBiometrics implements BiometricAuthenticator {
  _FakeBiometrics({
    this.availabilityResult = const BiometricAvailability.unsupported(),
    this.result = false,
  });

  BiometricAvailability availabilityResult;
  bool result;
  int calls = 0;

  @override
  Future<BiometricAvailability> availability() async => availabilityResult;

  @override
  Future<bool> authenticate(String reason) async {
    calls++;
    return result;
  }
}

void main() {
  group('AuthService: PIN', () {
    test('сохраняет PBKDF2-хеш с солью и проверяет PIN', () async {
      final store = InMemoryKeyStore();
      final auth = AuthService(keyStore: store, biometrics: _FakeBiometrics());
      expect(await auth.isPinConfigured(), isFalse);
      expect(await auth.verifyPin('1234'), isFalse);

      await auth.setPin('482913');
      expect(await auth.isPinConfigured(), isTrue);
      expect(await auth.verifyPin('482913'), isTrue);
      expect(await auth.verifyPin('000000'), isFalse);

      final raw = await store.read(AuthService.pinKey);
      expect(raw, isNotNull);
      expect(
        raw,
        isNot(contains('482913')),
        reason: 'PIN не должен храниться в открытом виде',
      );
      final record = await auth.readPinRecord();
      expect(record, isNotNull);
      expect(record!.iterations, greaterThanOrEqualTo(210000));
      expect(record.saltHex.length, 32);
      expect(record.hashHex.length, 64);
    });

    test('отклоняет слабый PIN', () async {
      final auth = AuthService(
        keyStore: InMemoryKeyStore(),
        biometrics: _FakeBiometrics(),
      );
      await expectLater(auth.setPin('12'), throwsA(isA<AuthException>()));
      await expectLater(auth.setPin('12ab'), throwsA(isA<AuthException>()));
      await expectLater(auth.setPin('111111'), throwsA(isA<AuthException>()));
      await expectLater(
        auth.setPin('1234567890123'),
        throwsA(isA<AuthException>()),
      );
      expect(await auth.isPinConfigured(), isFalse);
    });

    test('clearPin удаляет PIN', () async {
      final store = InMemoryKeyStore();
      final auth = AuthService(keyStore: store, biometrics: _FakeBiometrics());
      await auth.setPin('12345');
      await auth.clearPin();
      expect(await auth.isPinConfigured(), isFalse);
      expect(await auth.verifyPin('12345'), isFalse);
    });

    test('повреждённая запись PIN считается отсутствующей', () async {
      final store = InMemoryKeyStore();
      await store.write(AuthService.pinKey, '{not-json');
      final auth = AuthService(keyStore: store, biometrics: _FakeBiometrics());
      expect(await auth.isPinConfigured(), isFalse);
      await store.write(
        AuthService.pinKey,
        '{"salt":"","hash":"","iterations":10}',
      );
      expect(await auth.isPinConfigured(), isFalse);
    });
  });

  group('AuthService: ключ БД', () {
    test('создаёт 32-байтный ключ один раз и переиспользует его', () async {
      final store = InMemoryKeyStore();
      final auth = AuthService(keyStore: store, biometrics: _FakeBiometrics());
      final first = await auth.databaseKeyHex();
      expect(first, matches(RegExp(r'^[0-9a-f]{64}$')));
      final second = await auth.databaseKeyHex();
      expect(second, first);
      expect(await store.read(AuthService.dbKeyName), first);
    });

    test('разные хранилища получают разные ключи', () async {
      final a = await AuthService(
        keyStore: InMemoryKeyStore(),
        biometrics: _FakeBiometrics(),
      ).databaseKeyHex();
      final b = await AuthService(
        keyStore: InMemoryKeyStore(),
        biometrics: _FakeBiometrics(),
      ).databaseKeyHex();
      expect(a, isNot(b));
    });

    test('повреждённый ключ заменяется новым', () async {
      final store = InMemoryKeyStore();
      await store.write(AuthService.dbKeyName, 'zz');
      final auth = AuthService(keyStore: store, biometrics: _FakeBiometrics());
      final key = await auth.databaseKeyHex();
      expect(key, matches(RegExp(r'^[0-9a-f]{64}$')));
    });
  });

  group('AuthService: биометрия', () {
    test(
      'делегирует доступность и проверку подключаемому аутентификатору',
      () async {
        final fake = _FakeBiometrics(
          availabilityResult: const BiometricAvailability(
            supported: true,
            enrolled: true,
          ),
          result: true,
        );
        final auth = AuthService(
          keyStore: InMemoryKeyStore(),
          biometrics: fake,
        );
        final availability = await auth.biometricAvailability();
        expect(availability.ready, isTrue);
        expect(await auth.authenticateWithBiometrics('тест'), isTrue);
        expect(fake.calls, 1);
      },
    );
  });
}
