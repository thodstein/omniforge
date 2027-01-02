import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/image/filter_library.dart';

img.Image _solid(int r, int g, int b, {int width = 6, int height = 6, int? a}) {
  final image = img.Image(
    width: width,
    height: height,
    numChannels: a == null ? 3 : 4,
  );
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      if (a == null) {
        image.setPixelRgb(x, y, r, g, b);
      } else {
        image.setPixelRgba(x, y, r, g, b, a);
      }
    }
  }
  return image;
}

img.Image _samples() {
  final image = img.Image(width: 3, height: 1, numChannels: 3);
  image.setPixelRgb(0, 0, 200, 120, 60);
  image.setPixelRgb(1, 0, 40, 80, 160);
  image.setPixelRgb(2, 0, 128, 128, 128);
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
  group('каталог пресетов', () {
    test('14 пресетов, у каждого есть русское название', () {
      expect(ImageFilterLibrary.presetNames, hasLength(14));
      expect(ImageFilterLibrary.presetNames.toSet(), <String>{
        'warm',
        'cool',
        'vintage',
        'noir',
        'fade',
        'vivid',
        'cinematic',
        'matte',
        'golden',
        'arctic',
        'sunset',
        'film',
        'dramatic',
        'soft',
      });
      for (final name in ImageFilterLibrary.presetNames) {
        expect(ImageFilterLibrary.presetTitles[name], isNotNull, reason: name);
        expect(ImageFilterLibrary.normalizePreset(name), name);
      }
      expect(ImageFilterLibrary.normalizePreset(' WARM '), 'warm');
    });

    test('ошибки имени пресета', () {
      expect(
        _expectError(() => ImageFilterLibrary.normalizePreset(null)).message,
        contains('Не указан фильтр'),
      );
      expect(
        _expectError(() => ImageFilterLibrary.normalizePreset('disco')).message,
        contains('Неизвестный фильтр'),
      );
      expect(
        _expectError(() => ImageFilterLibrary.normalizePreset('disco')).message,
        contains('warm'),
      );
    });
  });

  group('цветовые свойства пресетов', () {
    test('warm теплее, cool холоднее', () {
      final gray = _solid(128, 128, 128);
      final warm = _rgb(ImageFilterLibrary.apply(gray, preset: 'warm'), 0, 0);
      expect(warm[0], greaterThan(warm[2]));
      final cool = _rgb(ImageFilterLibrary.apply(gray, preset: 'cool'), 0, 0);
      expect(cool[2], greaterThan(cool[0]));
    });

    test('noir даёт r = g = b, vintage — тёплую сепию', () {
      final source = _samples();
      final noir = ImageFilterLibrary.apply(source, preset: 'noir');
      for (var x = 0; x < 3; x++) {
        final rgb = _rgb(noir, x, 0);
        expect(rgb[0], rgb[1]);
        expect(rgb[1], rgb[2]);
      }
      final vintage = ImageFilterLibrary.apply(
        _solid(128, 128, 128),
        preset: 'vintage',
      );
      final rgb = _rgb(vintage, 0, 0);
      expect(rgb[0], greaterThan(rgb[1]));
      expect(rgb[1], greaterThan(rgb[2]));
    });

    test('fade поднимает чёрный и снижает контраст белого', () {
      final black = _rgb(
        ImageFilterLibrary.apply(_solid(0, 0, 0), preset: 'fade'),
        0,
        0,
      );
      expect(black[0], greaterThan(20));
      expect(black[0], lessThan(120));
      final white = _rgb(
        ImageFilterLibrary.apply(_solid(255, 255, 255), preset: 'fade'),
        0,
        0,
      );
      expect(white[0], lessThan(255));
      expect(white[0], greaterThan(black[0]));
    });

    test('vivid повышает насыщенность', () {
      final source = _solid(200, 100, 100);
      final original = _rgb(source, 0, 0);
      final vivid = _rgb(
        ImageFilterLibrary.apply(source, preset: 'vivid'),
        0,
        0,
      );
      final originalGap = original[0] - original[1];
      final vividGap = vivid[0] - vivid[1];
      expect(vividGap, greaterThan(originalGap));
    });

    test('golden/sunset/arctic/film дают ожидаемые сдвиги на сером', () {
      final gray = _solid(128, 128, 128);
      final golden = _rgb(
        ImageFilterLibrary.apply(gray, preset: 'golden'),
        0,
        0,
      );
      expect(golden[0], greaterThan(golden[2]));
      final sunset = _rgb(
        ImageFilterLibrary.apply(gray, preset: 'sunset'),
        0,
        0,
      );
      expect(sunset[0], greaterThan(sunset[2]));
      final arctic = _rgb(
        ImageFilterLibrary.apply(gray, preset: 'arctic'),
        0,
        0,
      );
      expect(arctic[2], greaterThan(arctic[0]));
      final film = _rgb(
        ImageFilterLibrary.apply(_solid(0, 0, 0), preset: 'film'),
        0,
        0,
      );
      expect(film[0], greaterThan(5)); // подъём чёрного
    });

    test('dramatic затемняет углы (виньетка)', () {
      final source = _solid(128, 128, 128, width: 40, height: 40);
      final result = ImageFilterLibrary.apply(source, preset: 'dramatic');
      final center = _rgb(result, 20, 20);
      final corner = _rgb(result, 0, 0);
      expect(corner[0], lessThan(center[0]));
    });

    test('soft размывает и сохраняет размеры', () {
      final source = _solid(255, 255, 255, width: 9, height: 9);
      source.setPixelRgb(4, 4, 0, 0, 0);
      final result = ImageFilterLibrary.apply(source, preset: 'soft');
      expect(result.width, 9);
      expect(result.height, 9);
      expect(_rgb(result, 4, 4)[0], greaterThan(0));
      expect(_rgb(result, 4, 4)[0], lessThan(255));
    });

    test('все пресеты меняют контрольный набор пикселей и размеры', () {
      final source = _samples();
      for (final name in ImageFilterLibrary.presetNames) {
        final result = ImageFilterLibrary.apply(source, preset: name);
        expect(result.width, 3, reason: name);
        expect(result.height, 1, reason: name);
        var changed = false;
        for (var x = 0; x < 3; x++) {
          if (_rgb(result, x, 0).toString() != _rgb(source, x, 0).toString()) {
            changed = true;
            break;
          }
        }
        expect(changed, isTrue, reason: 'Пресет $name не изменил изображение');
      }
    });
  });

  group('strength и альфа', () {
    test('strength 0 — оригинал, 50 — между оригиналом и полным эффектом', () {
      final source = _solid(128, 128, 128);
      final original = _rgb(source, 0, 0);
      final zero = _rgb(
        ImageFilterLibrary.apply(source, preset: 'warm', strength: 0),
        0,
        0,
      );
      expect(zero, original);
      final full = _rgb(
        ImageFilterLibrary.apply(source, preset: 'warm', strength: 100),
        0,
        0,
      );
      final half = _rgb(
        ImageFilterLibrary.apply(source, preset: 'warm', strength: 50),
        0,
        0,
      );
      for (var channel = 0; channel < 3; channel++) {
        final expected = (original[channel] + full[channel]) / 2;
        expect(half[channel], closeTo(expected, 1), reason: 'канал $channel');
      }
    });

    test('альфа-канал сохраняется', () {
      final source = _solid(100, 120, 140, a: 99);
      final result = ImageFilterLibrary.apply(source, preset: 'warm');
      expect(result.getPixel(0, 0).a.toInt(), 99);
      expect(result.getPixel(5, 5).a.toInt(), 99);
    });

    test('ошибки strength', () {
      final source = _solid(10, 20, 30);
      expect(
        _expectError(
          () => ImageFilterLibrary.apply(source, preset: 'warm', strength: 101),
        ).message,
        contains('0–100'),
      );
      expect(
        _expectError(
          () => ImageFilterLibrary.apply(source, preset: 'warm', strength: -1),
        ).message,
        contains('0–100'),
      );
    });
  });
}
