import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/image/image_compare.dart';

img.Image _rect(int width, int height, int Function(int x, int y) color) {
  final image = img.Image(width: width, height: height, numChannels: 3);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final value = color(x, y);
      image.setPixelRgb(
        x,
        y,
        (value >> 16) & 0xFF,
        (value >> 8) & 0xFF,
        value & 0xFF,
      );
    }
  }
  return image;
}

List<int> _rgb(img.Image image, int x, int y) {
  final pixel = image.getPixel(x, y);
  return <int>[pixel.r.toInt(), pixel.g.toInt(), pixel.b.toInt()];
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
  group('parseImageCompareMode', () {
    test('режимы, алиасы и ошибка', () {
      expect(parseImageCompareMode(null), ImageCompareMode.sideBySide);
      expect(parseImageCompareMode(''), ImageCompareMode.sideBySide);
      expect(parseImageCompareMode('sideBySide'), ImageCompareMode.sideBySide);
      expect(
        parseImageCompareMode('side_by_side'),
        ImageCompareMode.sideBySide,
      );
      expect(parseImageCompareMode('difference'), ImageCompareMode.difference);
      expect(parseImageCompareMode('diff'), ImageCompareMode.difference);
      expect(parseImageCompareMode('blend'), ImageCompareMode.blend);
      expect(imageCompareModeName(ImageCompareMode.difference), 'difference');
      expect(
        _expectError(() => parseImageCompareMode('melt')).message,
        contains('sideBySide'),
      );
    });
  });

  group('ImageCompare.compare', () {
    test('идентичные изображения: sideBySide и нулевые метрики', () {
      final a = _rect(4, 2, (x, y) => x < 2 ? 0xC81E28 : 0x141EDC);
      final b = _rect(4, 2, (x, y) => x < 2 ? 0xC81E28 : 0x141EDC);
      final result = ImageCompare.compare(a, b);
      expect(result.width, 4);
      expect(result.height, 2);
      expect(result.output.width, 8);
      expect(result.output.height, 2);
      expect(result.differentPixels, 0);
      expect(result.differentPercent, 0);
      expect(result.meanAbsDiff, 0);
      expect(result.maxAbsDiff, 0);
      expect(_rgb(result.output, 0, 0), <int>[200, 30, 40]);
      expect(_rgb(result.output, 4, 0), <int>[200, 30, 40]);
      expect(_rgb(result.output, 6, 0), <int>[20, 30, 220]);
    });

    test('difference: усиление ×4 и точные метрики', () {
      final a = _rect(2, 2, (x, y) => 0x0A141E);
      final b = _rect(2, 2, (x, y) => x == 0 && y == 0 ? 0x14281E : 0x0A141E);
      final result = ImageCompare.compare(
        a,
        b,
        mode: ImageCompareMode.difference,
      );
      // (0,0): dr=10, dg=20, db=0 → d=20 → усиление ×4: (40, 80, 0).
      expect(result.output.width, 2);
      expect(result.output.height, 2);
      expect(_rgb(result.output, 0, 0), <int>[40, 80, 0]);
      expect(_rgb(result.output, 1, 0), <int>[0, 0, 0]);
      expect(result.differentPixels, 1);
      expect(result.differentPercent, closeTo(25, 1e-9));
      expect(result.meanAbsDiff, closeTo(5, 1e-9));
      expect(result.maxAbsDiff, 20);
    });

    test('tolerance исключает малые различия', () {
      final a = _rect(2, 2, (x, y) => 0x0A141E);
      final b = _rect(2, 2, (x, y) => x == 0 && y == 0 ? 0x14281E : 0x0A141E);
      final strict = ImageCompare.compare(
        a,
        b,
        mode: ImageCompareMode.difference,
        tolerance: 19,
      );
      expect(strict.differentPixels, 1);
      final tolerant = ImageCompare.compare(
        a,
        b,
        mode: ImageCompareMode.difference,
        tolerance: 20,
      );
      expect(tolerant.differentPixels, 0);
      expect(tolerant.maxAbsDiff, 20);
      expect(tolerant.meanAbsDiff, closeTo(5, 1e-9));
    });

    test('blend: среднее 50/50', () {
      final a = _rect(1, 1, (x, y) => 0x640000); // (100, 0, 0)
      final b = _rect(1, 1, (x, y) => 0x00C864); // (0, 200, 100)
      final result = ImageCompare.compare(a, b, mode: ImageCompareMode.blend);
      expect(_rgb(result.output, 0, 0), <int>[50, 100, 50]);
      expect(result.maxAbsDiff, 200);
      expect(result.differentPixels, 1);
    });

    test('разные размеры: центральный кроп до min(width) × min(height)', () {
      // A 4×2: x=0,1 красные; x=2,3 синие (300,30,40 / 20,30,220).
      final a = _rect(4, 2, (x, y) => x < 2 ? 0xC81E28 : 0x141EDC);
      // B 2×2: обе колонки красные.
      final b = _rect(2, 8, (x, y) => 0xC81E28);
      final result = ImageCompare.compare(a, b);
      expect(result.width, 2);
      expect(result.height, 2);
      expect(result.sourceWidthA, 4);
      expect(result.sourceHeightA, 2);
      expect(result.sourceWidthB, 2);
      expect(result.sourceHeightB, 8);
      expect(result.output.width, 4);
      expect(result.output.height, 2);
      // Центральный кроп A: x=1 (красный) и x=2 (синий).
      // Различия только во второй колонке: dr=180, dg=0, db=180 → d=180.
      expect(result.differentPixels, 2);
      expect(result.differentPercent, closeTo(50, 1e-9));
      expect(result.meanAbsDiff, closeTo(90, 1e-9));
      expect(result.maxAbsDiff, 180);
      // sideBySide: слева кроп A, справа B.
      expect(_rgb(result.output, 0, 0), <int>[200, 30, 40]);
      expect(_rgb(result.output, 1, 0), <int>[20, 30, 220]);
      expect(_rgb(result.output, 2, 0), <int>[200, 30, 40]);
      expect(_rgb(result.output, 3, 0), <int>[200, 30, 40]);
    });

    test('ошибки: пустое изображение и tolerance вне 0..255', () {
      final image = _rect(2, 2, (x, y) => 0);
      expect(
        _expectError(() => ImageCompare.compare(image, image, tolerance: 256))
            .message,
        contains('0–255'),
      );
      expect(
        _expectError(() => ImageCompare.compare(image, image, tolerance: -1))
            .message,
        contains('0–255'),
      );
      expect(
        _expectError(
          () => ImageCompare.compare(img.Image(width: 0, height: 0), image),
        ).message,
        contains('Пустое'),
      );
    });
  });
}
