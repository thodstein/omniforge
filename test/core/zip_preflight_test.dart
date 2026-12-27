import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/archive/zip_preflight.dart';

Uint8List _zip(Map<String, String> entries) {
  final archive = Archive();
  for (final entry in entries.entries) {
    final data = Uint8List.fromList(utf8.encode(entry.value));
    archive.addFile(ArchiveFile(entry.key, data.length, data));
  }
  return Uint8List.fromList(ZipEncoder().encodeBytes(archive));
}

int _centralOffset(Uint8List bytes, String entryName) {
  final nameBytes = utf8.encode(entryName);
  for (var i = 0; i + 4 <= bytes.length; i++) {
    if (bytes[i] == 0x50 &&
        bytes[i + 1] == 0x4b &&
        bytes[i + 2] == 0x01 &&
        bytes[i + 3] == 0x02) {
      final nameLen = bytes[i + 28] | (bytes[i + 29] << 8);
      if (nameLen == nameBytes.length) {
        var match = true;
        for (var j = 0; j < nameLen; j++) {
          if (bytes[i + 46 + j] != nameBytes[j]) {
            match = false;
            break;
          }
        }
        if (match) return i;
      }
    }
  }
  fail('Центральная запись $entryName не найдена');
}

void main() {
  group('ZipPreflight', () {
    test('корректный ZIP проходит проверку', () {
      final bytes = _zip(<String, String>{
        '[Content_Types].xml': '<Types/>',
        'word/document.xml': '<w:document/>',
      });
      final result = inspectZipBytes(bytes);
      expect(result.entryCount, 2);
      expect(result.totalUncompressedBytes, greaterThan(0));
    });

    test('превышение числа записей отклоняется', () {
      final bytes = _zip(<String, String>{
        for (var i = 0; i < 6; i++) 'part$i.xml': '<x/>',
      });
      expect(
        () => inspectZipBytes(bytes, maxEntries: 5),
        throwsA(isA<ZipPreflightException>()),
      );
    });

    test('symlink-запись (Unix mode 0120777) отклоняется', () {
      final bytes = _zip(<String, String>{'word/document.xml': '<w:d/>'});
      final off = _centralOffset(bytes, 'word/document.xml');
      bytes[off + 4] = 0; // version made by low byte
      bytes[off + 5] = 3; // Unix host
      // external attrs: mode 0120777 (0xA1FF)
      bytes[off + 38] = 0;
      bytes[off + 39] = 0;
      bytes[off + 40] = 0xFF;
      bytes[off + 41] = 0xA1;
      expect(
        () => inspectZipBytes(bytes),
        throwsA(
          isA<ZipPreflightException>().having(
            (error) => error.message,
            'message',
            contains('ссылк'),
          ),
        ),
      );
    });

    test('заявленный распакованный размер сверх лимита отклоняется', () {
      final bytes = _zip(<String, String>{
        'word/document.xml': 'x' * 100,
        'other.bin': 'y' * 100,
      });
      final off = _centralOffset(bytes, 'other.bin');
      // 0x08000000 = 128 МиБ (не ZIP64, но больше лимита 64 МиБ)
      bytes[off + 24] = 0;
      bytes[off + 25] = 0;
      bytes[off + 26] = 0;
      bytes[off + 27] = 0x08;
      expect(
        () => inspectZipBytes(bytes),
        throwsA(isA<ZipPreflightException>()),
      );
      expect(
        () => inspectZipBytes(
          bytes,
          maxTotalUncompressedBytes: 200 * 1024 * 1024,
        ),
        returnsNormally,
      );
    });

    test('шифрованная запись, ZIP64-маркер и мусор отклоняются', () {
      final encrypted = _zip(<String, String>{'word/document.xml': '<x/>'});
      final off = _centralOffset(encrypted, 'word/document.xml');
      encrypted[off + 8] |= 0x01;
      expect(
        () => inspectZipBytes(encrypted),
        throwsA(isA<ZipPreflightException>()),
      );

      final zip64 = _zip(<String, String>{'word/document.xml': '<x/>'});
      final off64 = _centralOffset(zip64, 'word/document.xml');
      zip64[off64 + 20] = 0xFF;
      zip64[off64 + 21] = 0xFF;
      zip64[off64 + 22] = 0xFF;
      zip64[off64 + 23] = 0xFF;
      expect(
        () => inspectZipBytes(zip64),
        throwsA(isA<ZipPreflightException>()),
      );

      expect(
        () => inspectZipBytes(Uint8List.fromList(utf8.encode('not a zip'))),
        throwsA(isA<ZipPreflightException>()),
      );
    });
  });
}
