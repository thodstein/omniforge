import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/integration/api/api_config.dart';

void main() {
  group('ApiConfig', () {
    test('по умолчанию слушает loopback и не требует токен', () {
      final config = ApiConfig();
      expect(config.bindAddress.address, '127.0.0.1');
      expect(config.bindAddress.isLoopback, isTrue);
      expect(config.allowLan, isFalse);
      expect(config.port, 48920);
      expect(config.token, isNull);
      expect(config.hasToken, isFalse);
      expect(config.requireAuth, isTrue);
      expect(config.authRequired, isFalse);
    });

    test('loopback с токеном требует авторизацию', () {
      final config = ApiConfig(port: 0, token: '  secret-token  ');
      expect(config.bindAddress.isLoopback, isTrue);
      expect(config.token, 'secret-token');
      expect(config.hasToken, isTrue);
      expect(config.authRequired, isTrue);
      expect(config.toString(), isNot(contains('secret-token')));
    });

    test('loopback с requireAuth=false не требует токен', () {
      final config = ApiConfig(token: 'secret', requireAuth: false);
      expect(config.allowLan, isFalse);
      expect(config.authRequired, isFalse);
    });

    test('LAN-режим без токена бросает ApiConfigException', () {
      expect(
        () => ApiConfig(allowLan: true),
        throwsA(isA<ApiConfigException>()),
      );
      expect(
        () => ApiConfig(allowLan: true, token: '   '),
        throwsA(isA<ApiConfigException>()),
      );
    });

    test('LAN-режим не допускает requireAuth=false', () {
      expect(
        () => ApiConfig(allowLan: true, token: 'secret', requireAuth: false),
        throwsA(isA<ApiConfigException>()),
      );
    });

    test('LAN-режим с токеном слушает 0.0.0.0 и требует авторизацию', () {
      final config = ApiConfig(allowLan: true, token: 'lan-secret');
      expect(config.allowLan, isTrue);
      expect(config.bindAddress.address, '0.0.0.0');
      expect(config.authRequired, isTrue);
      expect(config.hasToken, isTrue);
    });

    test('LAN-режим уважает явный bindAddress (VPN-интерфейс)', () {
      final address = InternetAddress.loopbackIPv4;
      final config = ApiConfig(
        allowLan: true,
        bindAddress: address,
        token: 'lan-secret',
        port: 0,
      );
      expect(config.bindAddress, same(address));
      expect(config.port, 0);
    });

    test('пустой токен нормализуется в null', () {
      final config = ApiConfig(token: '   ');
      expect(config.token, isNull);
      expect(config.hasToken, isFalse);
    });

    test('некорректный порт бросает ApiConfigException', () {
      expect(() => ApiConfig(port: -1), throwsA(isA<ApiConfigException>()));
      expect(() => ApiConfig(port: 70000), throwsA(isA<ApiConfigException>()));
    });

    test('copyWith сохраняет и сбрасывает токен', () {
      final base = ApiConfig(port: 0, token: 'first');
      final copied = base.copyWith(port: 12345, allowLan: false);
      expect(copied.port, 12345);
      expect(copied.token, 'first');
      expect(copied.bindAddress.address, '127.0.0.1');
      final cleared = copied.copyWith(clearToken: true);
      expect(cleared.token, isNull);
      expect(cleared.authRequired, isFalse);
      expect(
        () =>
            ApiConfig(allowLan: true, token: 'lan').copyWith(clearToken: true),
        throwsA(isA<ApiConfigException>()),
      );
    });
  });

  group('generateApiToken', () {
    test('возвращает 64 hex-символа и уникален', () {
      final first = generateApiToken();
      final second = generateApiToken();
      expect(first, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(second, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(first, isNot(second));
    });

    test('поддерживает нестандартную длину не менее 32 байт', () {
      final token = generateApiToken(byteLength: 48);
      expect(token.length, 96);
      expect(token, matches(RegExp(r'^[0-9a-f]{96}$')));
    });

    test('отклоняет длину менее 32 байт', () {
      expect(() => generateApiToken(byteLength: 16), throwsArgumentError);
    });
  });

  group('constantTimeTokenEquals', () {
    test('сравнивает равные и разные токены', () {
      expect(constantTimeTokenEquals('abc', 'abc'), isTrue);
      expect(constantTimeTokenEquals('abc', 'abd'), isFalse);
      expect(constantTimeTokenEquals('abc', 'abcd'), isFalse);
      expect(constantTimeTokenEquals('', ''), isTrue);
      expect(constantTimeTokenEquals('', 'a'), isFalse);
    });
  });
}
