import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/image/image_curves.dart';

img.Image _image(List<List<int>> pixels) {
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

img.Image _rgbImage(List<List<int>> pixels) {
  final height = pixels.length;
  final width = pixels.first.length;
  final image = img.Image(width: width, height: height, numChannels: 3);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final value = pixels[y][x];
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

double _expectedPiecewise(double x) {
  if (x <= 0.5) return x / 0.5 * 0.6;
  return 0.6 + (x - 0.5) / 0.5 * 0.4;
}

void main() {
  group('normalizeChannel', () {
    test('каналы, алиасы и ошибка', () {
      expect(ImageCurves.normalizeChannel(null), 'rgb');
      expect(ImageCurves.normalizeChannel(''), 'rgb');
      expect(ImageCurves.normalizeChannel('RGB'), 'rgb');
      expect(ImageCurves.normalizeChannel('all'), 'rgb');
      expect(ImageCurves.normalizeChannel('master'), 'rgb');
      expect(ImageCurves.normalizeChannel('R'), 'r');
      expect(ImageCurves.normalizeChannel('green'), 'g');
      expect(ImageCurves.normalizeChannel('blue'), 'b');
      expect(
        _expectError(() => ImageCurves.normalizeChannel('alpha')).message,
        contains('rgb, r, g, b'),
      );
    });
  });

  group('parsePoints', () {
    test('строка, список и объекты', () {
      final fromString = ImageCurves.parsePoints('0:0, 0.5:0.6, 1:1')!;
      expect(fromString, hasLength(3));
      expect(fromString[1].x, 0.5);
      expect(fromString[1].y, 0.6);
      expect(ImageCurves.formatPoints(fromString), '0:0,0.5:0.6,1:1');
      expect(ImageCurves.formatPoints(null), '');

      final fromList = ImageCurves.parsePoints(<Object?>[
        '0:0',
        <Object?>[0.5, 0.6],
        <String, Object?>{'x': 1, 'y': 1},
      ])!;
      expect(fromList, hasLength(3));
      expect(fromList[1].x, 0.5);
      expect(fromList[2].y, 1);

      expect(ImageCurves.parsePoints(null), isNull);
      expect(ImageCurves.parsePoints(''), isNull);
      expect(ImageCurves.parsePoints(<Object?>[]), isNull);
    });

    test('ошибки формата и значений', () {
      expect(
        _expectError(() => ImageCurves.parsePoints('0:0')).message,
        contains('от 2 до 17'),
      );
      final many = List<String>.generate(18, (i) => '${i / 17}:0.5').join(',');
      expect(
        _expectError(() => ImageCurves.parsePoints(many)).message,
        contains('от 2 до 17'),
      );
      expect(
        _expectError(() => ImageCurves.parsePoints('0.5:0.2,0.5:0.8')).message,
        contains('возрастать'),
      );
      expect(
        _expectError(() => ImageCurves.parsePoints('0.7:0.2,0.5:0.8')).message,
        contains('возрастать'),
      );
      expect(
        _expectError(() => ImageCurves.parsePoints('0:0,1.5:1')).message,
        contains('0…1'),
      );
      expect(
        _expectError(() => ImageCurves.parsePoints('0:-0.1,1:1')).message,
        contains('0…1'),
      );
      expect(
        _expectError(() => ImageCurves.parsePoints('0:0,1')).message,
        contains('x:y'),
      );
      expect(
        _expectError(() => ImageCurves.parsePoints('0:0,1:abc')).message,
        contains('числом'),
      );
      expect(
        _expectError(
          () => ImageCurves.parsePoints(<Object?>[
            <Object?>[0, 0],
            <Object?>[0.5],
          ]),
        ).message,
        contains('два числа'),
      );
      expect(
        _expectError(
          () => ImageCurves.parsePoints(<Object?>[
            <String, Object?>{'x': 0},
            <String, Object?>{'x': 1, 'y': 1},
          ]),
        ).message,
        contains('x и y'),
      );
    });
  });

  group('buildLut', () {
    test('кусочно-линейная интерполяция по точкам', () {
      final points = ImageCurves.parsePoints('0:0,0.5:0.6,1:1');
      final lut = ImageCurves.buildLut(points: points);
      expect(lut[0], 0);
      expect(lut[255], 255);
      for (final index in <int>[10, 64, 127, 128, 200, 240]) {
        final x = index / 255;
        final expected = (_expectedPiecewise(x) * 255).round();
        expect(lut[index], expected, reason: 'LUT[$index]');
      }
    });

    test('уровни black/white и гамма', () {
      final levels = ImageCurves.buildLut(black: 0.2, white: 0.8);
      expect(levels[0], 0);
      expect(levels[51], 0); // 0.2 → 0
      expect(levels[204], 255); // 0.8 → 1
      final mid = ((128 / 255 - 0.2) / 0.6 * 255).round();
      expect(levels[128], closeTo(mid, 1));

      final gamma = ImageCurves.buildLut(gamma: 2);
      final expected128 = (0.50196 * 0 + _powRoot(128 / 255, 2) * 255).round();
      expect(gamma[128], expected128);
      expect(gamma[0], 0);
      expect(gamma[255], 255);
      expect(gamma[128], greaterThan(128)); // gamma > 1 — светлее
    });

    test('ошибки уровней', () {
      expect(
        _expectError(() => ImageCurves.validateLevels(black: 0.5, white: 0.5))
            .message,
        contains('меньше белой'),
      );
      expect(
        _expectError(() => ImageCurves.validateLevels(black: 0.9, white: 0.1))
            .message,
        contains('меньше белой'),
      );
      expect(
        _expectError(() => ImageCurves.validateLevels(black: -0.1)).message,
        contains('Чёрная точка'),
      );
      expect(
        _expectError(() => ImageCurves.validateLevels(white: 1.1)).message,
        contains('Белая точка'),
      );
      expect(
        _expectError(() => ImageCurves.validateLevels(gamma: 0.05)).message,
        contains('Гамма'),
      );
      expect(
        _expectError(() => ImageCurves.validateLevels(gamma: 6)).message,
        contains('Гамма'),
      );
    });
  });

  group('apply', () {
    test('канал r: инверсия только красного', () {
      final source = _rgbImage(<List<int>>[
        <int>[0x6496C8], // (100, 150, 200)
      ]);
      final result = ImageCurves.apply(
        source,
        channel: 'r',
        points: ImageCurves.parsePoints('0:1,1:0'),
      );
      final invertedR = ((1 - 100 / 255) * 255).round();
      expect(_rgb(result, 0, 0), <int>[invertedR, 150, 200]);
      expect(_rgb(source, 0, 0), <int>[100, 150, 200]);
    });

    test('канал rgb: инверсия всех каналов и сохранение альфы', () {
      final source = img.Image(width: 1, height: 1, numChannels: 4);
      source.setPixelRgba(0, 0, 100, 150, 200, 99);
      final result = ImageCurves.apply(
        source,
        points: ImageCurves.parsePoints('0:1,1:0'),
      );
      expect(result.getPixel(0, 0).a.toInt(), 99);
      final pixel = result.getPixel(0, 0);
      expect(pixel.r.toInt(), ((1 - 100 / 255) * 255).round());
      expect(pixel.g.toInt(), ((1 - 150 / 255) * 255).round());
      expect(pixel.b.toInt(), ((1 - 200 / 255) * 255).round());
    });

    test('уровни и гамма в apply, identity без параметров', () {
      final source = _image(<List<int>>[
        <int>[51, 128, 204],
      ]);
      final leveled = ImageCurves.apply(source, black: 0.2, white: 0.8);
      final mid = ((128 / 255 - 0.2) / 0.6 * 255).clamp(0, 255).round();
      expect(_rgb(leveled, 0, 0), <int>[0, 0, 0]);
      expect(_rgb(leveled, 1, 0), <int>[mid, mid, mid]);
      expect(_rgb(leveled, 2, 0), <int>[255, 255, 255]);

      final gamma = ImageCurves.apply(source, gamma: 2);
      expect(_rgb(gamma, 1, 0)[1], greaterThan(128));
      expect(_rgb(gamma, 0, 0)[1], closeTo(114, 1));

      final identity = ImageCurves.apply(source);
      expect(_rgb(identity, 0, 0), <int>[51, 51, 51]);
      expect(_rgb(identity, 1, 0), <int>[128, 128, 128]);
      expect(_rgb(identity, 2, 0), <int>[204, 204, 204]);
    });
  });
}

double _powRoot(double value, double gamma) {
  // (value)^(1/gamma) для gamma = 2.
  if (value <= 0) return 0;
  var x = value;
  for (var i = 0; i < 60; i++) {
    x = 0.5 * (x + value / x);
  }
  return x;
}
