import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/image/jpeg_exif_editor.dart';
import 'package:path/path.dart' as p;

const String _plainJpegBase64 =
    '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAUDBAQEAwUEBAQFBQUGBwwIBwcHBw8LCwkMEQ8SEhEPERETFhwXExQaFRERGCEYGh0dHx8fExciJCIeJBweHx7/wAALCAAIAAgBAREA/8QAFAABAAAAAAAAAAAAAAAAAAAACP/EABQQAQAAAAAAAAAAAAAAAAAAAAD/2gAIAQEAAD8AZb//2Q==';

Uint8List _plainJpeg() => base64Decode(_plainJpegBase64);

class _ExifView {
  const _ExifView({
    required this.ifd0,
    required this.gps,
    required this.little,
  });

  final Map<int, List<int>> ifd0;
  final Map<int, List<int>> gps;
  final bool little;

  static _ExifView parse(List<int> jpegBytes) {
    final bytes = Uint8List.fromList(jpegBytes);
    var position = 2;
    List<int>? tiff;
    while (position + 4 <= bytes.length) {
      if (bytes[position] != 0xFF) {
        throw StateError('Некорректный маркер JPEG');
      }
      final marker = bytes[position + 1];
      if (marker == 0xDA || marker == 0xD9) break;
      if (marker >= 0xD0 && marker <= 0xD7) {
        position += 2;
        continue;
      }
      final length = (bytes[position + 2] << 8) | bytes[position + 3];
      final payload = bytes.sublist(position + 4, position + 2 + length);
      if (marker == 0xE1 &&
          payload.length >= 6 &&
          ascii.decode(payload.sublist(0, 6), allowInvalid: true) ==
              'Exif\x00\x00') {
        tiff = payload.sublist(6);
        break;
      }
      position += 2 + length;
    }
    if (tiff == null) throw StateError('EXIF не найден');
    final little = tiff[0] == 0x49 && tiff[1] == 0x49;
    int u16(int off) => little
        ? tiff![off] | (tiff[off + 1] << 8)
        : (tiff![off] << 8) | tiff[off + 1];
    int u32(int off) => little
        ? tiff![off] |
              (tiff[off + 1] << 8) |
              (tiff[off + 2] << 16) |
              (tiff[off + 3] << 24)
        : (tiff![off] << 24) |
              (tiff[off + 1] << 16) |
              (tiff[off + 2] << 8) |
              tiff[off + 3];
    const typeSizes = <int, int>{
      1: 1,
      2: 1,
      3: 2,
      4: 4,
      5: 8,
      7: 1,
      9: 4,
      10: 8,
    };
    Map<int, List<int>> parseIfd(int offset) {
      final map = <int, List<int>>{};
      final count = u16(offset);
      for (var i = 0; i < count; i++) {
        final entry = offset + 2 + i * 12;
        final tag = u16(entry);
        final type = u16(entry + 2);
        final entryCount = u32(entry + 4);
        final size = (typeSizes[type] ?? 1) * entryCount;
        final List<int> data;
        if (size <= 4) {
          data = tiff!.sublist(entry + 8, entry + 8 + size);
        } else {
          final ext = u32(entry + 8);
          data = tiff!.sublist(ext, ext + size);
        }
        map[tag] = data;
      }
      return map;
    }

    final ifd0 = parseIfd(u32(4));
    var gps = <int, List<int>>{};
    final gpsPointer = ifd0[0x8825];
    if (gpsPointer != null && gpsPointer.length == 4) {
      final gpsOffset = little
          ? gpsPointer[0] |
                (gpsPointer[1] << 8) |
                (gpsPointer[2] << 16) |
                (gpsPointer[3] << 24)
          : (gpsPointer[0] << 24) |
                (gpsPointer[1] << 16) |
                (gpsPointer[2] << 8) |
                gpsPointer[3];
      gps = parseIfd(gpsOffset);
    }
    return _ExifView(ifd0: ifd0, gps: gps, little: little);
  }

  String? text(int tag) {
    final data = ifd0[tag];
    if (data == null) return null;
    final end = data.indexOf(0);
    final slice = end >= 0 ? data.sublist(0, end) : data;
    return utf8.decode(slice, allowMalformed: true);
  }

  double? _rationalDegrees(List<int>? data) {
    if (data == null || data.length < 24) return null;
    int u32At(int offset) => little
        ? data[offset] |
              (data[offset + 1] << 8) |
              (data[offset + 2] << 16) |
              (data[offset + 3] << 24)
        : (data[offset] << 24) |
              (data[offset + 1] << 16) |
              (data[offset + 2] << 8) |
              data[offset + 3];
    double value(int index) {
      final num = u32At(index * 8);
      final den = u32At(index * 8 + 4);
      return den == 0 ? 0 : num / den;
    }

    return value(0) + value(1) / 60.0 + value(2) / 3600.0;
  }

  double? get latitude {
    final value = _rationalDegrees(gps[2]);
    if (value == null) return null;
    final ref = gps[1] == null ? '' : ascii.decode(gps[1]!, allowInvalid: true);
    return ref.startsWith('S') ? -value : value;
  }

  double? get longitude {
    final value = _rationalDegrees(gps[4]);
    if (value == null) return null;
    final ref = gps[3] == null ? '' : ascii.decode(gps[3]!, allowInvalid: true);
    return ref.startsWith('W') ? -value : value;
  }
}

List<int> _scanPayload(List<int> jpeg) {
  for (var i = 2; i + 1 < jpeg.length; i++) {
    if (jpeg[i] == 0xFF && jpeg[i + 1] == 0xDA) {
      return jpeg.sublist(i);
    }
  }
  throw StateError('SOS не найден');
}

void main() {
  late Directory sandbox;
  late File richFixture;
  late List<int> richBytes;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('omniforge_exif_test_');
    richFixture = File(p.join('test', 'fixtures', 'exif_rich.jpg'));
    expect(richFixture.existsSync(), isTrue);
    richBytes = await richFixture.readAsBytes();
  });

  tearDown(() async {
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  test('parseExifGpsDegrees разбирает рациональные тройки и ссылки', () {
    expect(
      parseExifGpsDegrees('48/1,12/1,30/1', 'N'),
      closeTo(48.2083333, 1e-6),
    );
    expect(
      parseExifGpsDegrees('48/1,12/1,30/1', 'S'),
      closeTo(-48.2083333, 1e-6),
    );
    expect(
      parseExifGpsDegrees('16/1,22/1,15/1', 'W'),
      closeTo(-16.3708333, 1e-6),
    );
    expect(parseExifGpsDegrees('55.7558', 'N'), closeTo(55.7558, 1e-9));
    expect(parseExifGpsDegrees('', 'N'), isNull);
    expect(parseExifGpsDegrees('abc', 'N'), isNull);
    expect(parseExifGpsDegrees('1/1,2/0,3/1', 'N'), isNull);
  });

  test('parseExifGpsFromMetadata извлекает координаты из карты identify', () {
    final gps = parseExifGpsFromMetadata(const <String, String>{
      'exif:Make': 'T8RIN',
      'exif:GPSLatitude': '48/1,12/1,30/1',
      'exif:GPSLatitudeRef': 'N',
      'exif:GPSLongitude': '16/1,22/1,15/1',
      'exif:GPSLongitudeRef': 'E',
    });
    expect(gps.hasCoordinates, isTrue);
    expect(gps.latitude, closeTo(48.2083333, 1e-6));
    expect(gps.longitude, closeTo(16.3708333, 1e-6));
  });

  test(
    'редактирует описательные теги и GPS без перекодирования JPEG',
    () async {
      final input = File(p.join(sandbox.path, 'rich.jpg'));
      await input.writeAsBytes(richBytes);
      final before = _ExifView.parse(richBytes);
      expect(before.text(0x013B), 'Malik Mukhametzyanov');
      expect(before.latitude, closeTo(48.2083333, 1e-6));

      final target = File(p.join(sandbox.path, 'edited.jpg'));
      await JpegExifEditor.updateMetadata(
        input,
        target,
        request: const ExifEditRequest(
          imageDescription: 'Новое описание',
          artist: 'Иван Иванов',
          copyright: '',
          software: 'OmniForge 0.2',
          dateTime: '2026:12:26 10:30:00',
          latitude: 55.7558,
          longitude: 37.6173,
        ),
      );

      final outputBytes = await target.readAsBytes();
      expect(outputBytes.sublist(0, 2), <int>[0xFF, 0xD8]);
      expect(outputBytes.sublist(outputBytes.length - 2), <int>[0xFF, 0xD9]);
      expect(_scanPayload(outputBytes), _scanPayload(richBytes));
      expect((await input.readAsBytes()), richBytes);

      final view = _ExifView.parse(outputBytes);
      expect(view.text(0x010E), 'Новое описание');
      expect(view.text(0x013B), 'Иван Иванов');
      expect(view.ifd0.containsKey(0x8298), isFalse);
      expect(view.text(0x0131), 'OmniForge 0.2');
      expect(view.text(0x0132), '2026:12:26 10:30:00');
      expect(view.text(0x010F), 'T8RIN');
      expect(view.ifd0[0x8769], isNotNull);
      expect(view.latitude, closeTo(55.7558, 1e-4));
      expect(view.longitude, closeTo(37.6173, 1e-4));
      expect(ascii.decode(view.gps[1]!), startsWith('N'));
      expect(ascii.decode(view.gps[3]!), startsWith('E'));

      final outputText = utf8.decode(outputBytes, allowMalformed: true);
      expect(outputText.contains('Malik Mukhametzyanov'), isFalse);
      expect(outputText.contains('Copyright 2026 T8RIN'), isFalse);
    },
  );

  test('удаляет GPS-блок с затиранием старых рациональных данных', () async {
    final input = File(p.join(sandbox.path, 'rich.jpg'));
    await input.writeAsBytes(richBytes);
    final before = _ExifView.parse(richBytes);
    final oldLatitudeBytes = before.gps[2]!;
    final oldLongitudeBytes = before.gps[4]!;

    final target = File(p.join(sandbox.path, 'no_gps.jpg'));
    await JpegExifEditor.updateMetadata(
      input,
      target,
      request: const ExifEditRequest(removeGps: true),
    );

    final outputBytes = await target.readAsBytes();
    expect(_scanPayload(outputBytes), _scanPayload(richBytes));
    final view = _ExifView.parse(outputBytes);
    expect(view.ifd0.containsKey(0x8825), isFalse);
    expect(view.gps, isEmpty);
    expect(view.latitude, isNull);
    expect(view.longitude, isNull);
    expect(_containsSequence(outputBytes, oldLatitudeBytes), isFalse);
    expect(_containsSequence(outputBytes, oldLongitudeBytes), isFalse);
    expect(view.text(0x013B), 'Malik Mukhametzyanov');
  });

  test(
    'создаёт EXIF с нуля для JPEG без метаданных (включая южную широту)',
    () async {
      final input = File(p.join(sandbox.path, 'plain.jpg'));
      await input.writeAsBytes(_plainJpeg());
      final target = File(p.join(sandbox.path, 'with_exif.jpg'));
      await JpegExifEditor.updateMetadata(
        input,
        target,
        request: const ExifEditRequest(
          artist: 'New Author',
          latitude: -33.8688,
          longitude: 151.2093,
        ),
      );
      final outputBytes = await target.readAsBytes();
      expect(_scanPayload(outputBytes), _scanPayload(_plainJpeg()));
      final view = _ExifView.parse(outputBytes);
      expect(view.text(0x013B), 'New Author');
      expect(view.latitude, closeTo(-33.8688, 1e-4));
      expect(view.longitude, closeTo(151.2093, 1e-4));
      expect(ascii.decode(view.gps[1]!), startsWith('S'));
      expect(ascii.decode(view.gps[3]!), startsWith('E'));
      expect(view.gps[0], <int>[2, 3, 0, 0]);
    },
  );

  test('удаляет устаревшие XMP-сегменты при редактировании EXIF', () async {
    final plain = _plainJpeg();
    final xmpPayload = utf8.encode(
      'http://ns.adobe.com/xap/1.0/\x00<x:xmpmeta>OLD-ARTIST</x:xmpmeta>',
    );
    final xmpSegment = <int>[
      0xFF,
      0xE1,
      ((xmpPayload.length + 2) >> 8) & 0xFF,
      (xmpPayload.length + 2) & 0xFF,
      ...xmpPayload,
    ];
    final withXmp = <int>[
      ...plain.sublist(0, 2),
      ...xmpSegment,
      ...plain.sublist(2),
    ];
    final input = File(p.join(sandbox.path, 'xmp.jpg'));
    await input.writeAsBytes(withXmp);
    final target = File(p.join(sandbox.path, 'edited_xmp.jpg'));
    await JpegExifEditor.updateMetadata(
      input,
      target,
      request: const ExifEditRequest(artist: 'Fresh Artist'),
    );
    final outputBytes = await target.readAsBytes();
    final text = utf8.decode(outputBytes, allowMalformed: true);
    expect(text.contains('OLD-ARTIST'), isFalse);
    expect(text.contains('xmpmeta'), isFalse);
    expect(_scanPayload(outputBytes), _scanPayload(plain));
    expect(_ExifView.parse(outputBytes).text(0x013B), 'Fresh Artist');
  });

  test('отклоняет не-JPEG, неполные координаты, диапазон и дату', () async {
    final notJpeg = File(p.join(sandbox.path, 'note.jpg'));
    await notJpeg.writeAsString('plain text');
    final target = File(p.join(sandbox.path, 'out.jpg'));
    await expectLater(
      JpegExifEditor.updateMetadata(
        notJpeg,
        target,
        request: const ExifEditRequest(artist: 'X'),
      ),
      throwsA(isA<EngineException>()),
    );

    final plain = File(p.join(sandbox.path, 'plain.jpg'));
    await plain.writeAsBytes(_plainJpeg());

    await expectLater(
      JpegExifEditor.updateMetadata(
        plain,
        target,
        request: const ExifEditRequest(latitude: 55.0),
      ),
      throwsA(isA<EngineException>()),
    );
    await expectLater(
      JpegExifEditor.updateMetadata(
        plain,
        target,
        request: const ExifEditRequest(latitude: 95.0, longitude: 37.0),
      ),
      throwsA(isA<EngineException>()),
    );
    await expectLater(
      JpegExifEditor.updateMetadata(
        plain,
        target,
        request: const ExifEditRequest(dateTime: '26.12.2026'),
      ),
      throwsA(isA<EngineException>()),
    );
    await expectLater(
      JpegExifEditor.updateMetadata(
        plain,
        target,
        request: const ExifEditRequest(latitude: 55.0, longitude: 200.0),
      ),
      throwsA(isA<EngineException>()),
    );
  });
}

bool _containsSequence(List<int> data, List<int> pattern) {
  if (pattern.isEmpty || pattern.length > data.length) return false;
  for (var i = 0; i <= data.length - pattern.length; i++) {
    var matched = true;
    for (var j = 0; j < pattern.length; j++) {
      if (data[i + j] != pattern[j]) {
        matched = false;
        break;
      }
    }
    if (matched) return true;
  }
  return false;
}
