import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/image/image_adjustments.dart';

List<int> _rgb(img.Image image, int x, int y) {
  final pixel = image.getPixel(x, y);
  return <int>[pixel.r.toInt(), pixel.g.toInt(), pixel.b.toInt()];
}

img.Image _solid(int r, int g, int b, {int width = 4, int height = 4}) {
  final image = img.Image(width: width, height: height, numChannels: 3);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      image.setPixelRgb(x, y, r, g, b);
    }
  }
  return image;
}

img.Image _fromPixels(List<List<int>> pixels) {
  final height = pixels.length;
  final width = pixels.first.length;
  final image = img.Image(width: width, height: height, numChannels: 3);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final value = pixels[y][x];
      image.setPixelRgb(x, y, value, value, value);
    }
  }
  return image;
}

EngineException _capture(void Function() action) {
  try {
    action();
  } on EngineException catch (error) {
    return error;
  }
  fail('Ожидалось EngineException');
}

void main() {
  group('пресеты', () {
    test('grayscale делает r = g = b', () {
      final source = _solid(200, 100, 50);
      final result = ImageAdjustments.apply(source, preset: 'grayscale');
      for (final pixel in result) {
        expect(pixel.r, pixel.g);
        expect(pixel.g, pixel.b);
      }
      // Luminance ≈ 0.299*200 + 0.587*100 + 0.114*50 ≈ 124.
      expect(result.getPixel(0, 0).r, closeTo(124, 2));
    });

    test('invert заменяет канал на 255 - v', () {
      final source = img.Image(width: 2, height: 1, numChannels: 3);
      source.setPixelRgb(0, 0, 10, 100, 250);
      source.setPixelRgb(1, 0, 0, 128, 255);
      final result = ImageAdjustments.apply(source, preset: 'invert');
      expect(_rgb(result, 0, 0), <int>[245, 155, 5]);
      expect(_rgb(result, 1, 0), <int>[255, 127, 0]);
    });

    test('sepia даёт тёплый оттенок (r > g > b)', () {
      final result = ImageAdjustments.apply(
        _solid(100, 100, 100),
        preset: 'sepia',
      );
      final rgb = _rgb(result, 0, 0);
      expect(rgb[0], greaterThan(rgb[1]));
      expect(rgb[1], greaterThan(rgb[2]));
    });

    test('threshold делает изображение строго бинарным', () {
      final source = _fromPixels(<List<int>>[
        <int>[0, 100, 160, 255],
      ]);
      final result = ImageAdjustments.apply(source, preset: 'threshold');
      expect(_rgb(result, 0, 0), <int>[0, 0, 0]);
      expect(_rgb(result, 1, 0), <int>[0, 0, 0]);
      expect(_rgb(result, 2, 0), <int>[255, 255, 255]);
      expect(_rgb(result, 3, 0), <int>[255, 255, 255]);
      for (final pixel in result) {
        final rgb = <int>[pixel.r.toInt(), pixel.g.toInt(), pixel.b.toInt()];
        final black = rgb[0] == 0 && rgb[1] == 0 && rgb[2] == 0;
        final white = rgb[0] == 255 && rgb[1] == 255 && rgb[2] == 255;
        expect(
          black || white,
          isTrue,
          reason: 'pixel (${pixel.x},${pixel.y}) = $rgb',
        );
      }
    });

    test('solarize инвертирует светлые пиксели выше порога 128', () {
      // Подбираем цвета так, чтобы после инверсии диапазон остался 0..255
      // (пакет solarize дополнительно растягивает контраст).
      final source = img.Image(width: 3, height: 1, numChannels: 3);
      source.setPixelRgb(0, 0, 10, 100, 10); // g ≤ 128 — не меняется
      source.setPixelRgb(1, 0, 255, 200, 0); // g > 128 — инверсия
      source.setPixelRgb(2, 0, 255, 255, 255); // g > 128 — инверсия
      final result = ImageAdjustments.apply(source, preset: 'solarize');
      expect(_rgb(result, 0, 0), <int>[10, 100, 10]);
      expect(_rgb(result, 1, 0), <int>[0, 55, 255]);
      expect(_rgb(result, 2, 0), <int>[0, 0, 0]);
    });

    test('blur сохраняет размеры и размывает резкую границу', () {
      final source = _solid(255, 255, 255, width: 9, height: 9);
      source.setPixelRgb(4, 4, 0, 0, 0);
      final result = ImageAdjustments.apply(source, preset: 'blur');
      expect(result.width, 9);
      expect(result.height, 9);
      expect(_rgb(result, 4, 4)[0], lessThan(255));
      expect(_rgb(result, 3, 4)[0], lessThan(255));
      expect(_rgb(result, 0, 0)[0], 255);
    });

    test('pixelate сохраняет размеры и усредняет блоки', () {
      final source = _solid(0, 0, 0, width: 24, height: 24);
      for (var y = 0; y < 24; y++) {
        for (var x = 12; x < 24; x++) {
          source.setPixelRgb(x, y, 255, 255, 255);
        }
      }
      final result = ImageAdjustments.apply(source, preset: 'pixelate');
      expect(result.width, 24);
      expect(result.height, 24);
      expect(_rgb(result, 0, 0), <int>[0, 0, 0]);
      expect(_rgb(result, 11, 11), <int>[0, 0, 0]);
      expect(_rgb(result, 12, 0), <int>[255, 255, 255]);
      expect(_rgb(result, 23, 23), <int>[255, 255, 255]);
    });

    test('vignette затемняет углы сильнее центра', () {
      final source = _solid(255, 255, 255, width: 31, height: 31);
      final result = ImageAdjustments.apply(source, preset: 'vignette');
      expect(result.width, 31);
      expect(result.height, 31);
      final center = _rgb(result, 15, 15)[0];
      final corner = _rgb(result, 0, 0)[0];
      expect(center, greaterThan(corner));
      expect(corner, lessThan(200));
    });

    test('sketch, sobel и emboss меняют изображение с границей', () {
      final source = _solid(255, 255, 255, width: 9, height: 9);
      for (var y = 0; y < 9; y++) {
        for (var x = 0; x < 4; x++) {
          source.setPixelRgb(x, y, 0, 0, 0);
        }
      }
      final baseline = source.clone();
      for (final preset in <String>['sketch', 'sobel', 'emboss']) {
        final result = ImageAdjustments.apply(source.clone(), preset: preset);
        expect(result.width, 9, reason: preset);
        expect(result.height, 9, reason: preset);
        var changed = 0;
        for (var y = 0; y < 9; y++) {
          for (var x = 0; x < 9; x++) {
            if (_rgb(result, x, y).join(',') !=
                _rgb(baseline, x, y).join(',')) {
              changed++;
            }
          }
        }
        expect(changed, greaterThan(0), reason: preset);
      }
    });

    test(
      'auto и normalize расширяют диапазон низкоконтрастного изображения',
      () {
        final source = img.Image(width: 16, height: 16, numChannels: 3);
        for (var y = 0; y < 16; y++) {
          for (var x = 0; x < 16; x++) {
            final value = 100 + x;
            source.setPixelRgb(x, y, value, value, value);
          }
        }
        int rangeOf(img.Image image) {
          var minV = 255;
          var maxV = 0;
          for (final pixel in image) {
            final v = pixel.r.toInt();
            if (v < minV) minV = v;
            if (v > maxV) maxV = v;
          }
          return maxV - minV;
        }

        final beforeRange = rangeOf(source);
        expect(beforeRange, lessThanOrEqualTo(15));
        final auto = ImageAdjustments.apply(source.clone(), preset: 'auto');
        final normalized = ImageAdjustments.apply(
          source.clone(),
          preset: 'normalize',
        );
        expect(auto.width, 16);
        expect(normalized.width, 16);
        expect(rangeOf(auto), greaterThan(beforeRange));
        expect(rangeOf(normalized), greaterThan(beforeRange));
      },
    );
  });

  group('ручные параметры', () {
    test('brightness меняет яркость в диапазоне -100..100', () {
      final brighter = ImageAdjustments.apply(
        _solid(100, 100, 100),
        brightness: 50,
      );
      expect(_rgb(brighter, 0, 0), <int>[150, 150, 150]);

      final darker = ImageAdjustments.apply(
        _solid(100, 100, 100),
        brightness: -50,
      );
      expect(_rgb(darker, 0, 0), <int>[50, 50, 50]);

      final black = ImageAdjustments.apply(
        _solid(100, 100, 100),
        brightness: -100,
      );
      expect(_rgb(black, 0, 0), <int>[0, 0, 0]);

      final doubled = ImageAdjustments.apply(
        _solid(100, 100, 100),
        brightness: 100,
      );
      expect(_rgb(doubled, 0, 0), <int>[200, 200, 200]);
    });

    test('contrast раздвигает и сжимает тона', () {
      final source = _fromPixels(<List<int>>[
        <int>[60, 195],
      ]);
      final spreadBefore = 195 - 60;
      final more = ImageAdjustments.apply(source.clone(), contrast: 50);
      final less = ImageAdjustments.apply(source.clone(), contrast: -50);
      final darkMore = _rgb(more, 0, 0)[0];
      final lightMore = _rgb(more, 1, 0)[0];
      final darkLess = _rgb(less, 0, 0)[0];
      final lightLess = _rgb(less, 1, 0)[0];
      expect(lightMore - darkMore, greaterThan(spreadBefore));
      expect(lightLess - darkLess, lessThan(spreadBefore));
    });

    test('saturation: 0 — серый, 2 — насыщеннее', () {
      final source = _solid(180, 120, 120, width: 2, height: 2);
      final gray = ImageAdjustments.apply(source.clone(), saturation: 0);
      expect(_rgb(gray, 0, 0)[0], _rgb(gray, 0, 0)[1]);
      expect(_rgb(gray, 0, 0)[1], _rgb(gray, 0, 0)[2]);

      final vivid = ImageAdjustments.apply(source.clone(), saturation: 2);
      final original = _rgb(source, 0, 0);
      final saturated = _rgb(vivid, 0, 0);
      expect(
        saturated[0] - saturated[2],
        greaterThan(original[0] - original[2]),
      );
    });

    test('gamma: <1 светлее, >1 темнее', () {
      final lighter = ImageAdjustments.apply(_solid(100, 100, 100), gamma: 0.5);
      final darker = ImageAdjustments.apply(_solid(100, 100, 100), gamma: 2);
      expect(_rgb(lighter, 0, 0)[0], closeTo(159, 2));
      expect(_rgb(darker, 0, 0)[0], closeTo(39, 2));
    });

    test('exposure умножает на 2^exposure', () {
      final result = ImageAdjustments.apply(_solid(100, 100, 100), exposure: 1);
      expect(_rgb(result, 0, 0)[0], closeTo(200, 1));
      final half = ImageAdjustments.apply(_solid(100, 100, 100), exposure: 0.5);
      expect(_rgb(half, 0, 0)[0], closeTo(141, 2));
    });

    test('hue сдвигает оттенок в градусах', () {
      final red = _solid(255, 0, 0, width: 2, height: 2);
      final green = ImageAdjustments.apply(red.clone(), hue: 120);
      final greenRgb = _rgb(green, 0, 0);
      expect(greenRgb[1], greaterThan(200));
      expect(greenRgb[0], lessThan(60));
      expect(greenRgb[2], lessThan(60));

      final blue = ImageAdjustments.apply(red.clone(), hue: -120);
      final blueRgb = _rgb(blue, 0, 0);
      expect(blueRgb[2], greaterThan(200));
      expect(blueRgb[0], lessThan(60));
    });

    test('пресет применяется до ручных поправок', () {
      final gray = ImageAdjustments.apply(
        _solid(100, 100, 100),
        preset: 'grayscale',
      );
      expect(_rgb(gray, 0, 0), <int>[100, 100, 100]);

      final grayBright = ImageAdjustments.apply(
        _solid(150, 50, 50),
        preset: 'grayscale',
        brightness: 50,
      );
      final rgb = _rgb(grayBright, 0, 0);
      expect(rgb[0], rgb[1]);
      expect(rgb[1], rgb[2]);
      // Luminance(150,50,50) ≈ 79; *1.5 ≈ 119.
      expect(rgb[0], closeTo(119, 3));
    });
  });

  group('валидация', () {
    test('неизвестный пресет — понятная ошибка', () {
      final error = _capture(
        () => ImageAdjustments.apply(_solid(10, 20, 30), preset: 'disco'),
      );
      expect(error.message, contains('пресет'));
      expect(error.message, contains('disco'));
      expect(error.message, contains('grayscale'));
    });

    test('диапазоны ручных параметров', () {
      final cases = <(String, void Function(img.Image))>[
        ('Яркость', (image) => ImageAdjustments.apply(image, brightness: 101)),
        ('Яркость', (image) => ImageAdjustments.apply(image, brightness: -101)),
        (
          'Контрастность',
          (image) => ImageAdjustments.apply(image, contrast: 101),
        ),
        (
          'Контрастность',
          (image) => ImageAdjustments.apply(image, contrast: -101),
        ),
        (
          'Насыщенность',
          (image) => ImageAdjustments.apply(image, saturation: -0.1),
        ),
        (
          'Насыщенность',
          (image) => ImageAdjustments.apply(image, saturation: 2.1),
        ),
        ('Гамма', (image) => ImageAdjustments.apply(image, gamma: 0.05)),
        ('Гамма', (image) => ImageAdjustments.apply(image, gamma: 5.1)),
        (
          'Экспозиция',
          (image) => ImageAdjustments.apply(image, exposure: -0.1),
        ),
        ('Экспозиция', (image) => ImageAdjustments.apply(image, exposure: 2.1)),
        ('Оттенок', (image) => ImageAdjustments.apply(image, hue: 181)),
        ('Оттенок', (image) => ImageAdjustments.apply(image, hue: -181)),
        (
          'Яркость',
          (image) => ImageAdjustments.apply(image, brightness: double.nan),
        ),
      ];
      for (final (label, action) in cases) {
        final error = _capture(() => action(_solid(10, 20, 30)));
        expect(error.message, contains(label), reason: label);
        expect(error.message, contains('диапазоне'), reason: label);
      }
      final gammaError = _capture(
        () => ImageAdjustments.apply(_solid(10, 20, 30), gamma: 0.05),
      );
      expect(gammaError.message, contains('0,1'));
      expect(gammaError.message, contains('5'));
    });

    test('без пресета и ручных поправок — ошибка «Не заданы параметры»', () {
      for (final action in <void Function()>[
        () => ImageAdjustments.apply(_solid(10, 20, 30)),
        () => ImageAdjustments.apply(_solid(10, 20, 30), preset: 'none'),
        () => ImageAdjustments.apply(_solid(10, 20, 30), brightness: 0),
        () => ImageAdjustments.apply(_solid(10, 20, 30), contrast: 0),
        () => ImageAdjustments.apply(_solid(10, 20, 30), saturation: 1),
        () => ImageAdjustments.apply(_solid(10, 20, 30), gamma: 1),
        () => ImageAdjustments.apply(_solid(10, 20, 30), exposure: 0),
        () => ImageAdjustments.apply(_solid(10, 20, 30), hue: 0),
      ]) {
        final error = _capture(action);
        expect(error.message, contains('Не заданы параметры'));
      }
    });

    test('normalizePreset понимает регистр и алиасы', () {
      expect(ImageAdjustments.normalizePreset(' Grayscale '), 'grayscale');
      expect(ImageAdjustments.normalizePreset(''), 'none');
      expect(ImageAdjustments.normalizePreset('none'), 'none');
      expect(ImageAdjustments.normalizePreset('autoContrast'), 'auto');
      expect(ImageAdjustments.normalizePreset('equalize'), 'normalize');
      expect(ImageAdjustments.validate(preset: 'INVERT'), 'invert');
      expect(ImageAdjustments.validate(brightness: 12.5), 'none');
    });
  });

  group('applyBytes', () {
    test('PNG keep: инверсия пикселей и метаданные результата', () {
      final source = _solid(10, 100, 250, width: 3, height: 2);
      final result = ImageAdjustments.applyBytes(
        img.encodePng(source),
        sourceExtension: 'png',
        preset: 'invert',
      );
      expect(result.width, 3);
      expect(result.height, 2);
      expect(result.format, 'png');
      expect(result.extension, 'png');
      final decoded = img.decodeImage(result.bytes)!;
      expect(decoded.width, 3);
      expect(decoded.height, 2);
      expect(_rgb(decoded, 0, 0), <int>[245, 155, 5]);
      expect(_rgb(decoded, 2, 1), <int>[245, 155, 5]);
    });

    test('форматы jpg/webp/keep(jpeg,bmp) и алиасы', () {
      final source = _solid(60, 120, 180, width: 16, height: 16);
      final pngBytes = img.encodePng(source);

      final jpg = ImageAdjustments.applyBytes(
        pngBytes,
        sourceExtension: 'png',
        preset: 'grayscale',
        format: 'jpg',
        quality: 85,
      );
      expect(jpg.format, 'jpg');
      expect(jpg.extension, 'jpg');
      expect(jpg.bytes.sublist(0, 3), <int>[0xFF, 0xD8, 0xFF]);
      expect(img.decodeImage(jpg.bytes)!.width, 16);

      final jpegAlias = ImageAdjustments.applyBytes(
        pngBytes,
        sourceExtension: 'png',
        preset: 'invert',
        format: 'jpeg',
      );
      expect(jpegAlias.format, 'jpg');
      expect(jpegAlias.extension, 'jpg');

      final webp = ImageAdjustments.applyBytes(
        pngBytes,
        sourceExtension: 'png',
        preset: 'sepia',
        format: 'webp',
        quality: 80,
      );
      expect(webp.format, 'webp');
      expect(webp.extension, 'webp');
      expect(String.fromCharCodes(webp.bytes.sublist(0, 4)), 'RIFF');
      expect(String.fromCharCodes(webp.bytes.sublist(8, 12)), 'WEBP');
      expect(img.decodeImage(webp.bytes)!.height, 16);

      final keepJpeg = ImageAdjustments.applyBytes(
        pngBytes,
        sourceExtension: '.jpeg',
        preset: 'invert',
        format: 'keep',
      );
      expect(keepJpeg.format, 'jpg');
      expect(keepJpeg.extension, 'jpeg');
      expect(keepJpeg.bytes.sublist(0, 3), <int>[0xFF, 0xD8, 0xFF]);
      expect(img.decodeImage(keepJpeg.bytes), isNotNull);

      final keepBmp = ImageAdjustments.applyBytes(
        pngBytes,
        sourceExtension: 'bmp',
        preset: 'invert',
      );
      expect(keepBmp.format, 'bmp');
      expect(keepBmp.extension, 'bmp');
      expect(String.fromCharCodes(keepBmp.bytes.sublist(0, 2)), 'BM');
      expect(img.decodeImage(keepBmp.bytes)!.width, 16);
    });

    test('ошибки формата, качества и декодирования', () {
      final pngBytes = img.encodePng(_solid(10, 20, 30, width: 4, height: 4));

      final unsupportedKeep = _capture(
        () => ImageAdjustments.applyBytes(
          pngBytes,
          sourceExtension: 'psd',
          preset: 'invert',
        ),
      );
      expect(unsupportedKeep.message, contains('psd'));
      expect(unsupportedKeep.message, contains('не поддерживается'));

      final emptyExt = _capture(
        () => ImageAdjustments.applyBytes(
          pngBytes,
          sourceExtension: '',
          preset: 'invert',
        ),
      );
      expect(emptyExt.message, contains('формат'));

      for (final format in <String>['bmp', 'gif', 'tiff', 'heic']) {
        final error = _capture(
          () => ImageAdjustments.applyBytes(
            pngBytes,
            sourceExtension: 'png',
            preset: 'invert',
            format: format,
          ),
        );
        expect(error.message, contains('не поддерживается'));
      }

      for (final quality in <int>[0, 101]) {
        final error = _capture(
          () => ImageAdjustments.applyBytes(
            pngBytes,
            sourceExtension: 'png',
            preset: 'invert',
            quality: quality,
          ),
        );
        expect(error.message, contains('Качество'));
      }

      final invalidBytes = _capture(
        () => ImageAdjustments.applyBytes(
          Uint8List.fromList(<int>[1, 2, 3, 4]),
          sourceExtension: 'png',
          preset: 'invert',
        ),
      );
      expect(invalidBytes.message, contains('декодировать'));

      final noAdjust = _capture(
        () => ImageAdjustments.applyBytes(pngBytes, sourceExtension: 'png'),
      );
      expect(noAdjust.message, contains('Не заданы параметры'));

      // Валидация параметров выполняется раньше декодирования.
      final presetFirst = _capture(
        () => ImageAdjustments.applyBytes(
          Uint8List.fromList(<int>[1, 2, 3, 4]),
          sourceExtension: 'png',
          preset: 'disco',
        ),
      );
      expect(presetFirst.message, contains('пресет'));
    });
  });
}
