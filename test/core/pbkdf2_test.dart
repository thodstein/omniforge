import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/security/pbkdf2.dart';

void main() {
  group('PBKDF2-HMAC-SHA256', () {
    test('совпадает с эталонным вектором (password/salt/1/32)', () {
      final derived = pbkdf2HmacSha256(
        password: utf8.encode('password'),
        salt: utf8.encode('salt'),
        iterations: 1,
        keyLength: 32,
      );
      expect(
        toHex(derived),
        '120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b',
      );
    });

    test('совпадает с эталонным вектором (password/salt/2/32)', () {
      final derived = pbkdf2HmacSha256(
        password: utf8.encode('password'),
        salt: utf8.encode('salt'),
        iterations: 2,
        keyLength: 32,
      );
      expect(
        toHex(derived),
        'ae4d0c95af6b46d32d0adff928f06dd02a303f8ef3c251dfd6e2d85a95474c43',
      );
    });

    test(
      'поддерживает произвольную длину ключа и отклоняет неверные параметры',
      () {
        final derived = pbkdf2HmacSha256(
          password: utf8.encode('pass'),
          salt: utf8.encode('salt'),
          iterations: 3,
          keyLength: 64,
        );
        expect(derived.length, 64);
        expect(
          () => pbkdf2HmacSha256(
            password: <int>[1],
            salt: <int>[2],
            iterations: 0,
            keyLength: 16,
          ),
          throwsArgumentError,
        );
        expect(
          () => pbkdf2HmacSha256(
            password: <int>[1],
            salt: <int>[2],
            iterations: 1,
            keyLength: 0,
          ),
          throwsArgumentError,
        );
      },
    );

    test('constantTimeEquals и hex-кодирование', () {
      final a = Uint8List.fromList(<int>[1, 2, 3, 255]);
      final b = Uint8List.fromList(<int>[1, 2, 3, 255]);
      final c = Uint8List.fromList(<int>[1, 2, 3, 254]);
      expect(constantTimeEquals(a, b), isTrue);
      expect(constantTimeEquals(a, c), isFalse);
      expect(constantTimeEquals(a, Uint8List.fromList(<int>[1, 2])), isFalse);
      expect(toHex(a), '010203ff');
      expect(fromHex('010203ff'), a);
      expect(fromHex('zz'), isNull);
      expect(fromHex('abc'), isNull);
    });
  });
}
