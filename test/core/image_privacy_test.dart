import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/image/image_privacy.dart';

img.Image _image(int width, int height, int Function(int x, int y) color) {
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
  group('parsePrivacyRegions', () {
    test('строка CSV, несколько областей через ; и значения по умолчанию', () {
      final single = parsePrivacyRegions('0.1,0.2,0.3,0.4,blur,20');
      expect(single, hasLength(1));
      expect(single.single.x, 0.1);
      expect(single.single.y, 0.2);
      expect(single.single.width, 0.3);
      expect(single.single.height, 0.4);
      expect(single.single.mode, PrivacyMode.blur);
      expect(single.single.strength, 20);

      final multi = parsePrivacyRegions(
        '0,0,0.5,0.5,blur;0.5,0.5,0.5,0.5,pixelate,8',
      );
      expect(multi, hasLength(2));
      expect(multi[0].strength, PrivacyRegion.defaultBlurRadius);
      expect(multi[1].mode, PrivacyMode.pixelate);
      expect(multi[1].strength, 8);

      final solidDefault = parsePrivacyRegions('0,0,1,1,solid');
      expect(solidDefault.single.mode, PrivacyMode.solid);
      expect(solidDefault.single.solidColor.hex, '#000000');
      final solidColor = parsePrivacyRegions('0,0,1,1,solid,#ff0000');
      expect(solidColor.single.solidColor.hex, '#FF0000');
    });

    test('JSON-строка и список объектов/строк/списков', () {
      final json =
          '[["0.1","0.1","0.2","0.2","pixelate","4"],'
          '{"x":0.5,"y":0.5,"width":0.25,"height":0.25,"mode":"blur",'
          '"strength":9},'
          '{"x":0,"y":0,"w":0.1,"h":0.1,"mode":"solid","color":"#00ff00"},'
          '{"x":0.2,"y":0.2,"w":0.1,"h":0.1},'
          '"0,0,0.2,0.2"]';
      final regions = parsePrivacyRegions(json);
      expect(regions, hasLength(5));
      expect(regions[0].mode, PrivacyMode.pixelate);
      expect(regions[0].strength, 4);
      expect(regions[1].mode, PrivacyMode.blur);
      expect(regions[1].strength, 9);
      expect(regions[1].width, 0.25);
      expect(regions[2].solidColor.hex, '#00FF00');
      expect(regions[3].mode, PrivacyMode.blur);
      expect(regions[3].strength, PrivacyRegion.defaultBlurRadius);
      expect(regions[4].width, 0.2);
      expect(regions[4].strength, PrivacyRegion.defaultBlurRadius);

      final singleList = parsePrivacyRegions(<Object?>[
        0.1,
        0.2,
        0.3,
        0.4,
        'blur',
        20,
      ]);
      expect(singleList.single.x, 0.1);
      expect(singleList.single.strength, 20);

      final mapOnly = parsePrivacyRegions(<String, Object?>{
        'x': 0,
        'y': 0,
        'w': 1,
        'h': 1,
        'mode': 'pixelate',
      });
      expect(mapOnly.single.mode, PrivacyMode.pixelate);
      expect(mapOnly.single.strength, PrivacyRegion.defaultPixelBlock);

      expect(parsePrivacyRegions(null), isEmpty);
      expect(parsePrivacyRegions(''), isEmpty);
      expect(parsePrivacyRegions(<Object?>[]), isEmpty);
    });

    test('ошибки формата и значений', () {
      expect(
        _expectError(() => parsePrivacyRegions('0,0,1')).message,
        contains('x,y,w,h'),
      );
      expect(
        _expectError(() => parsePrivacyRegions('1.2,0,0.3,0.3,blur')).message,
        contains('x'),
      );
      expect(
        _expectError(() => parsePrivacyRegions('0,-0.1,0.3,0.3,blur')).message,
        contains('y'),
      );
      expect(
        _expectError(() => parsePrivacyRegions('0,0,0,0.3,blur')).message,
        contains('ширина'),
      );
      expect(
        _expectError(() => parsePrivacyRegions('0,0,0.3,0,blur')).message,
        contains('высота'),
      );
      expect(
        _expectError(() => parsePrivacyRegions('0.8,0,0.3,0.3,blur')).message,
        contains('правую границу'),
      );
      expect(
        _expectError(() => parsePrivacyRegions('0,0.8,0.3,0.3,blur')).message,
        contains('нижнюю границу'),
      );
      expect(
        _expectError(() => parsePrivacyRegions('0,0,0.3,0.3,glow')).message,
        contains('blur, pixelate, solid'),
      );
      expect(
        _expectError(() => parsePrivacyRegions('0,0,0.3,0.3,blur,0')).message,
        contains('1–64'),
      );
      expect(
        _expectError(() => parsePrivacyRegions('0,0,0.3,0.3,blur,65')).message,
        contains('1–64'),
      );
      expect(
        _expectError(() => parsePrivacyRegions('0,0,0.3,0.3,pixelate,1'))
            .message,
        contains('2–128'),
      );
      expect(
        _expectError(() => parsePrivacyRegions('0,0,0.3,0.3,pixelate,129'))
            .message,
        contains('2–128'),
      );
      expect(
        _expectError(() => parsePrivacyRegions('0,0,0.3,0.3,solid,zzz'))
            .message,
        contains('#RRGGBB'),
      );
      expect(
        _expectError(() => parsePrivacyRegions('[не json')).message,
        contains('JSON'),
      );
      expect(
        _expectError(
          () => parsePrivacyRegions('[{"x":0,"y":0,"w":0.5,"h":0.5,"mode":1}]'),
        ).message,
        contains('режим'),
      );
    });
  });

  group('ImagePrivacyRedactor.apply', () {
    test('solid: заливка только внутри области', () {
      final source = _image(20, 10, (x, y) => 0x0A141E);
      final result = ImagePrivacyRedactor.apply(source, const <PrivacyRegion>[
        PrivacyRegion(
          x: 0.5,
          y: 0,
          width: 0.5,
          height: 1,
          mode: PrivacyMode.solid,
          solidColor: RgbColor(255, 0, 0),
        ),
      ]);
      expect(_rgb(result, 0, 0), <int>[10, 20, 30]);
      expect(_rgb(result, 9, 5), <int>[10, 20, 30]);
      expect(_rgb(result, 10, 0), <int>[255, 0, 0]);
      expect(_rgb(result, 19, 9), <int>[255, 0, 0]);
      expect(_rgb(source, 10, 0), <int>[10, 20, 30]);
    });

    test('pixelate: среднее по блокам внутри области', () {
      final source = _image(20, 20, (x, y) => 0);
      for (var y = 0; y < 20; y++) {
        for (var x = 0; x < 20; x++) {
          source.setPixelRgb(x, y, x * 12, y * 12, 0);
        }
      }
      final result = ImagePrivacyRedactor.apply(source, const <PrivacyRegion>[
        PrivacyRegion(
          x: 0,
          y: 0,
          width: 1,
          height: 1,
          mode: PrivacyMode.pixelate,
          strength: 4,
        ),
      ]);
      // Блок (0..3, 0..3): среднее r = (0+12+24+36)/4 = 18, g = 18.
      expect(_rgb(result, 0, 0), <int>[18, 18, 0]);
      expect(_rgb(result, 3, 3), <int>[18, 18, 0]);
      // Блок (4..7, 0..3): среднее r = (48+60+72+84)/4 = 66.
      expect(_rgb(result, 4, 0), <int>[66, 18, 0]);
      expect(_rgb(result, 7, 3), <int>[66, 18, 0]);
      // Второй блок по вертикали: g = 66.
      expect(_rgb(result, 0, 4), <int>[18, 66, 0]);
    });

    test('blur: размывает внутри области, не трогая соседние пиксели', () {
      final source = _image(20, 20, (x, y) => x < 10 ? 0x000000 : 0xFFFFFF);
      final region = const PrivacyRegion(
        x: 0.5,
        y: 0,
        width: 0.5,
        height: 1,
        mode: PrivacyMode.blur,
        strength: 4,
      );
      final result = ImagePrivacyRedactor.apply(source, <PrivacyRegion>[
        region,
      ]);
      // Слева от области — без изменений.
      expect(_rgb(result, 9, 5), <int>[0, 0, 0]);
      expect(_rgb(result, 0, 0), <int>[0, 0, 0]);
      // Край области у границы размывается (был белым, стал промежуточным).
      final edge = _rgb(result, 10, 5);
      expect(edge[0], greaterThan(0));
      expect(edge[0], lessThan(255));
      // Вдали от границы внутри области остаётся почти белым.
      final far = _rgb(result, 19, 5);
      expect(far[0], greaterThan(240));
      expect(far[0], greaterThan(edge[0]));
      // Исходник не мутирован.
      expect(_rgb(source, 10, 5), <int>[255, 255, 255]);
    });

    test('сбрасывает EXIF метаданные результата', () {
      final source = _image(4, 4, (x, y) => 0x808080);
      source.exif.imageIfd.orientation = 6;
      expect(source.exif.isEmpty, isFalse);
      final result = ImagePrivacyRedactor.apply(source, const <PrivacyRegion>[
        PrivacyRegion(
          x: 0,
          y: 0,
          width: 0.5,
          height: 0.5,
          mode: PrivacyMode.solid,
        ),
      ]);
      expect(result.exif.isEmpty, isTrue);
    });
  });
}
