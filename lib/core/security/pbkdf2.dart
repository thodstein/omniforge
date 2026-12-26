import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// PBKDF2-HMAC-SHA256 (RFC 2898 / RFC 8018).
///
/// Используется для безопасного хранения PIN-кода (соль + большое число
/// итераций). Чистая реализация на Dart без внешних зависимостей.
Uint8List pbkdf2HmacSha256({
  required List<int> password,
  required List<int> salt,
  required int iterations,
  required int keyLength,
}) {
  if (iterations < 1) {
    throw ArgumentError.value(iterations, 'iterations', 'должно быть >= 1');
  }
  if (keyLength < 1) {
    throw ArgumentError.value(keyLength, 'keyLength', 'должно быть >= 1');
  }
  final hmac = Hmac(sha256, password);
  const hashLength = 32;
  final blocks = (keyLength + hashLength - 1) ~/ hashLength;
  final output = Uint8List(blocks * hashLength);

  for (var block = 1; block <= blocks; block++) {
    final blockSalt = Uint8List(salt.length + 4);
    blockSalt.setRange(0, salt.length, salt);
    blockSalt[salt.length] = (block >> 24) & 0xff;
    blockSalt[salt.length + 1] = (block >> 16) & 0xff;
    blockSalt[salt.length + 2] = (block >> 8) & 0xff;
    blockSalt[salt.length + 3] = block & 0xff;

    var u = Uint8List.fromList(hmac.convert(blockSalt).bytes);
    final t = Uint8List.fromList(u);
    for (var i = 1; i < iterations; i++) {
      u = Uint8List.fromList(hmac.convert(u).bytes);
      for (var j = 0; j < hashLength; j++) {
        t[j] ^= u[j];
      }
    }
    output.setRange((block - 1) * hashLength, block * hashLength, t);
  }
  return Uint8List.sublistView(output, 0, keyLength);
}

/// Сравнение байтов за постоянное время (защита от timing-атак).
bool constantTimeEquals(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

/// Кодирует байты в hex-строку.
String toHex(List<int> bytes) {
  final buffer = StringBuffer();
  for (final byte in bytes) {
    buffer.write(byte.toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}

/// Декодирует hex-строку в байты (возвращает `null` при неверном формате).
Uint8List? fromHex(String hex) {
  if (hex.length.isOdd) return null;
  try {
    final out = Uint8List(hex.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  } on FormatException {
    return null;
  }
}

/// Base64-строка из UTF-8.
String base64Of(String value) => base64Encode(utf8.encode(value));
