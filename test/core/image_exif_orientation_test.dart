import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/image/image_adjustments.dart';
import 'package:omniforge/core/image/image_encoding.dart';
import 'package:omniforge/core/image/image_grid_splitter.dart';

/// JPEG 4×2: левая половина красная, правая — синяя, EXIF Orientation=6
/// (для правильного отображения кадр нужно повернуть на 90° по часовой
/// стрелке: результат 2×4, сверху красное, снизу синее).
List<int> _orientedJpeg() {
  final image = img.Image(width: 4, height: 2, numChannels: 3);
  for (var y = 0; y < 2; y++) {
    for (var x = 0; x < 4; x++) {
      if (x < 2) {
        image.setPixelRgb(x, y, 255, 0, 0);
      } else {
        image.setPixelRgb(x, y, 0, 0, 255);
      }
    }
  }
  image.exif.imageIfd.orientation = 6;
  image.exif.imageIfd.software = 'OmniForge Test';
  return img.encodeJpg(image, quality: 100);
}

List<int> _rgb(img.Image image, int x, int y) {
  final pixel = image.getPixel(x, y);
  return <int>[pixel.r.toInt(), pixel.g.toInt(), pixel.b.toInt()];
}

void _expectReddish(List<int> rgb, String reason) {
  expect(rgb[0], greaterThan(180), reason: '$reason: $rgb');
  expect(rgb[1], lessThan(80), reason: '$reason: $rgb');
  expect(rgb[2], lessThan(80), reason: '$reason: $rgb');
}

void _expectBluish(List<int> rgb, String reason) {
  expect(rgb[2], greaterThan(180), reason: '$reason: $rgb');
  expect(rgb[0], lessThan(80), reason: '$reason: $rgb');
  expect(rgb[1], lessThan(80), reason: '$reason: $rgb');
}

void main() {
  group('EXIF orientation в decodeImageBytes', () {
    test('JPEG Orientation=6 декодируется прямым 2×4, тег сброшен', () {
      final decoded = decodeImageBytes(_orientedJpeg());
      expect(decoded.width, 2);
      expect(decoded.height, 4);
      expect(decoded.exif.imageIfd.orientation, isNull);
      expect(decoded.exif.imageIfd.software, 'OmniForge Test');
      _expectReddish(_rgb(decoded, 0, 0), 'верх (0,0)');
      _expectReddish(_rgb(decoded, 1, 1), 'верх (1,1)');
      _expectBluish(_rgb(decoded, 0, 2), 'низ (0,2)');
      _expectBluish(_rgb(decoded, 1, 3), 'низ (1,3)');
    });

    test('повторное кодирование сохраняет EXIF без Orientation', () {
      final fixture = _orientedJpeg();
      final fixtureExif = img.decodeJpgExif(Uint8List.fromList(fixture));
      expect(fixtureExif?.imageIfd.orientation, 6);
      expect(fixtureExif?.imageIfd.software, 'OmniForge Test');

      final decoded = decodeImageBytes(fixture);
      final reencoded = img.encodeJpg(decoded, quality: 100);
      final exif = img.decodeJpgExif(Uint8List.fromList(reencoded));
      expect(exif, isNotNull);
      expect(exif!.imageIfd.orientation, isNull);
      expect(exif.imageIfd.software, 'OmniForge Test');

      // Повторное декодирование не поворачивает изображение второй раз.
      final again = decodeImageBytes(reencoded);
      expect(again.width, 2);
      expect(again.height, 4);
      _expectReddish(_rgb(again, 0, 0), 'верх после перекодирования');
      _expectBluish(_rgb(again, 0, 3), 'низ после перекодирования');
    });

    test('JPEG без EXIF и без ориентации декодируется как есть', () {
      final image = img.Image(width: 3, height: 2, numChannels: 3);
      for (var y = 0; y < 2; y++) {
        for (var x = 0; x < 3; x++) {
          image.setPixelRgb(x, y, 10 + x * 20, 30, 200);
        }
      }
      final decoded = decodeImageBytes(img.encodePng(image));
      expect(decoded.width, 3);
      expect(decoded.height, 2);
      expect(decoded.exif.imageIfd.orientation, isNull);
    });
  });

  group('EXIF orientation в image.split', () {
    test(
      'splitBytes режет уже прямой JPEG (2×4) на 2 горизонтальные части',
      () {
        final result = ImageGridSplitter.splitBytes(
          _orientedJpeg(),
          sourceExtension: 'jpg',
          rows: 2,
          columns: 1,
          format: 'png',
        );
        expect(result.sourceWidth, 2);
        expect(result.sourceHeight, 4);
        expect(result.tiles, hasLength(2));
        final top = img.decodeImage(result.tiles[0].bytes)!;
        final bottom = img.decodeImage(result.tiles[1].bytes)!;
        expect(top.width, 2);
        expect(top.height, 2);
        expect(bottom.width, 2);
        expect(bottom.height, 2);
        _expectReddish(_rgb(top, 0, 0), 'верхняя часть');
        _expectReddish(_rgb(top, 1, 1), 'верхняя часть');
        _expectBluish(_rgb(bottom, 0, 0), 'нижняя часть');
        _expectBluish(_rgb(bottom, 1, 1), 'нижняя часть');
      },
    );

    test('keep-формат фрагментов сохраняет EXIF без Orientation', () {
      final result = ImageGridSplitter.splitBytes(
        _orientedJpeg(),
        sourceExtension: 'jpg',
        rows: 2,
        columns: 1,
        format: 'keep',
      );
      expect(result.format, 'jpg');
      expect(result.extension, 'jpg');
      final exif = img.decodeJpgExif(
        Uint8List.fromList(result.tiles.first.bytes),
      );
      expect(exif, isNotNull);
      expect(exif!.imageIfd.orientation, isNull);
      expect(exif.imageIfd.software, 'OmniForge Test');
    });
  });

  group('EXIF orientation в image.adjust', () {
    test('applyBytes применяет коррекцию к прямому изображению 2×4', () {
      final result = ImageAdjustments.applyBytes(
        _orientedJpeg(),
        sourceExtension: 'jpg',
        preset: 'grayscale',
        format: 'png',
      );
      expect(result.width, 2);
      expect(result.height, 4);
      final decoded = img.decodeImage(result.bytes)!;
      expect(decoded.width, 2);
      expect(decoded.height, 4);
      final top = _rgb(decoded, 0, 0);
      final bottom = _rgb(decoded, 0, 3);
      // Красный ярче синего после перевода в градации серого.
      expect(top[0], greaterThan(bottom[0] + 20));
      expect(top[0], inInclusiveRange(50, 110));
      expect(bottom[0], inInclusiveRange(0, 55));
      // Серый кадр: r = g = b.
      expect(top[1], top[0]);
      expect(top[2], top[0]);
      expect(bottom[1], bottom[0]);
      expect(bottom[2], bottom[0]);
    });

    test('keep-формат JPEG результата сохраняет EXIF без Orientation', () {
      final result = ImageAdjustments.applyBytes(
        _orientedJpeg(),
        sourceExtension: 'jpg',
        preset: 'grayscale',
        format: 'keep',
      );
      expect(result.format, 'jpg');
      final exif = img.decodeJpgExif(Uint8List.fromList(result.bytes));
      expect(exif, isNotNull);
      expect(exif!.imageIfd.orientation, isNull);
      expect(exif.imageIfd.software, 'OmniForge Test');
    });
  });
}
