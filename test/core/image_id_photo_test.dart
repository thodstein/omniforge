import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/image/image_encoding.dart';
import 'package:omniforge/core/image/image_id_photo.dart';

img.Image _solid(int width, int height, int r, int g, int b) {
  final image = img.Image(width: width, height: height, numChannels: 3);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      image.setPixelRgb(x, y, r, g, b);
    }
  }
  return image;
}

img.Image _topBottom(int width, int height) {
  final image = img.Image(width: width, height: height, numChannels: 3);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      if (y < height / 2) {
        image.setPixelRgb(x, y, 255, 0, 0);
      } else {
        image.setPixelRgb(x, y, 0, 0, 255);
      }
    }
  }
  return image;
}

img.Image _leftRight(int width, int height) {
  final image = img.Image(width: width, height: height, numChannels: 3);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      if (x < width / 2) {
        image.setPixelRgb(x, y, 255, 0, 0);
      } else {
        image.setPixelRgb(x, y, 0, 0, 255);
      }
    }
  }
  return image;
}

EngineException _expectError(void Function() action) {
  try {
    action();
  } on EngineException catch (error) {
    return error;
  }
  fail('Ожидалась EngineException');
}

void main() {
  group('IdPhotoPreset', () {
    test('пресеты и размеры в мм', () {
      expect(IdPhotoPreset.values, hasLength(5));
      final ids = IdPhotoPreset.values.map((preset) => preset.id).toList();
      expect(ids, <String>['3x4', '35x45', '35x45-eu', '2x2in', '4x6']);
      expect(IdPhotoPreset.parse(null).id, '3x4');
      expect(IdPhotoPreset.parse('').id, '3x4');
      expect(IdPhotoPreset.parse('35X45').id, '35x45');
      expect(IdPhotoPreset.parse('35×45').id, '35x45');
      expect(IdPhotoPreset.parse(' 2X2IN ').id, '2x2in');
      expect(IdPhotoPreset.parse('4x6').widthMm, 40);
      expect(IdPhotoPreset.parse('4x6').heightMm, 60);
      expect(IdPhotoPreset.parse('2x2in').widthMm, 50.8);
      expect(IdPhotoPreset.parse('3x4').widthMm, 30);
      expect(IdPhotoPreset.parse('3x4').heightMm, 40);
      expect(IdPhotoPreset.parse('35x45-eu').widthMm, 35);
      expect(IdPhotoPreset.parse('35x45-eu').heightMm, 45);
      final error = _expectError(() => IdPhotoPreset.parse('11x11'));
      expect(error.message, contains('Неизвестный пресет'));
      expect(error.message, contains('35x45-eu'));
    });

    test('pixelSize при 150/300/600 DPI и ошибки DPI', () {
      final p3x4 = IdPhotoPreset.parse('3x4');
      final p3545 = IdPhotoPreset.parse('35x45');
      final p2x2 = IdPhotoPreset.parse('2x2in');
      final p4x6 = IdPhotoPreset.parse('4x6');
      final at300 = IdPhotoMaker.pixelSize(p3x4, 300);
      expect((at300.width, at300.height), (354, 472));
      final p3545At300 = IdPhotoMaker.pixelSize(p3545, 300);
      expect((p3545At300.width, p3545At300.height), (413, 531));
      final square = IdPhotoMaker.pixelSize(p2x2, 300);
      expect((square.width, square.height), (600, 600));
      final p4x6At300 = IdPhotoMaker.pixelSize(p4x6, 300);
      expect((p4x6At300.width, p4x6At300.height), (472, 709));
      final at150 = IdPhotoMaker.pixelSize(p3x4, 150);
      expect((at150.width, at150.height), (177, 236));

      expect(
        _expectError(() => IdPhotoMaker.pixelSize(p3x4, 100)).message,
        contains('150–600'),
      );
      expect(
        _expectError(() => IdPhotoMaker.pixelSize(p3x4, 700)).message,
        contains('150–600'),
      );
    });
  });

  group('IdPhotoMaker.compose', () {
    test('центрированный кроп по аспекту пресета', () {
      final source = _topBottom(600, 800);
      final result = IdPhotoMaker.compose(
        source,
        preset: IdPhotoPreset.parse('35x45'),
      );
      expect(result.width, 413);
      expect(result.height, 531);
      expect(result.dpi, 300);
      expect(result.sourceWidth, 600);
      expect(result.sourceHeight, 800);
      expect(result.cropX, 0);
      expect(result.cropWidth, 600);
      // 600 / (413/531) ≈ 771.4 → 771; запас 29 px → y = 14.
      expect(result.cropY, 14);
      expect(result.cropHeight, 771);
      expect(result.offsetX, 0);
      expect(result.offsetY, 0);
      expect(result.image.width, 413);
      expect(result.image.height, 531);
      // Верх результата — красный, низ — синий.
      expect(result.image.getPixel(200, 5).r.toInt(), greaterThan(180));
      expect(result.image.getPixel(200, 5).b.toInt(), lessThan(80));
      expect(result.image.getPixel(200, 525).b.toInt(), greaterThan(180));
      expect(result.image.getPixel(200, 525).r.toInt(), lessThan(80));
      expect(result.image.exif.isEmpty, isTrue);
    });

    test('сдвиги offsetX/offsetY используют запас кадра', () {
      // Широкий исходник 800×600 → пресет 3x4 @150 (аспект 0.75).
      final wide = _leftRight(800, 600);
      final preset = IdPhotoPreset.parse('3x4');
      final center = IdPhotoMaker.compose(wide, preset: preset, dpi: 150);
      expect(center.width, 177);
      expect(center.height, 236);
      // cropWidth = 600 * 0.75 = 450, запас 350 → центр x = 175.
      expect(center.cropWidth, 450);
      expect(center.cropHeight, 600);
      expect(center.cropX, 175);
      expect(center.cropY, 0);

      final left = IdPhotoMaker.compose(
        wide,
        preset: preset,
        dpi: 150,
        offsetX: -100,
      );
      expect(left.cropX, 0);
      // Левый край — красный (левая половина исходника).
      expect(left.image.getPixel(5, 100).r.toInt(), greaterThan(180));
      expect(left.image.getPixel(5, 100).b.toInt(), lessThan(80));

      final right = IdPhotoMaker.compose(
        wide,
        preset: preset,
        dpi: 150,
        offsetX: 100,
      );
      // x = 350 (запас 350) → правый край — синий.
      expect(right.cropX, 350);
      expect(right.image.getPixel(170, 100).b.toInt(), greaterThan(180));
      expect(right.image.getPixel(170, 100).r.toInt(), lessThan(80));

      final tall = _topBottom(600, 800);
      final top = IdPhotoMaker.compose(
        tall,
        preset: IdPhotoPreset.parse('35x45'),
        offsetY: -100,
      );
      expect(top.cropY, 0);
      final bottom = IdPhotoMaker.compose(
        tall,
        preset: IdPhotoPreset.parse('35x45'),
        offsetY: 100,
      );
      expect(bottom.cropY, 29);
      expect(bottom.image.getPixel(200, 526).b.toInt(), greaterThan(180));
    });

    test('ошибки: маленький исходник и диапазоны', () {
      final small = _solid(100, 100, 10, 20, 30);
      final error = _expectError(
        () => IdPhotoMaker.compose(small, preset: IdPhotoPreset.parse('35x45')),
      );
      expect(error.message, contains('слишком маленькое'));
      expect(error.message, contains('413×531'));
      expect(error.message, contains('100×100'));

      final ok = _solid(600, 800, 10, 20, 30);
      final preset = IdPhotoPreset.parse('3x4');
      expect(
        _expectError(
          () => IdPhotoMaker.compose(ok, preset: preset, offsetX: 101),
        ).message,
        contains('Сдвиг по X'),
      );
      expect(
        _expectError(
          () => IdPhotoMaker.compose(ok, preset: preset, offsetY: -101),
        ).message,
        contains('Сдвиг по Y'),
      );
      expect(
        _expectError(() => IdPhotoMaker.compose(ok, preset: preset, dpi: 99))
            .message,
        contains('150–600'),
      );
    });

    test('EXIF Orientation=6: кадрирование по прямому кадру', () {
      final stored = _leftRight(236, 177);
      stored.exif.imageIfd.orientation = 6;
      final jpegBytes = img.encodeJpg(stored, quality: 95);
      final oriented = decodeImageBytes(jpegBytes);
      expect(oriented.width, 177);
      expect(oriented.height, 236);
      final result = IdPhotoMaker.compose(
        oriented,
        preset: IdPhotoPreset.parse('3x4'),
        dpi: 150,
      );
      expect(result.width, 177);
      expect(result.height, 236);
      expect(result.cropWidth, 177);
      expect(result.cropHeight, 236);
      expect(result.image.exif.isEmpty, isTrue);
      // Верх прямого кадра — красный (левая половина исходного файла).
      expect(result.image.getPixel(88, 5).r.toInt(), greaterThan(180));
      expect(result.image.getPixel(88, 5).b.toInt(), lessThan(80));
      expect(result.image.getPixel(88, 230).b.toInt(), greaterThan(180));
    });
  });
}
