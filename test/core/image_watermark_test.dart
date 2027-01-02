import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/image/image_watermark.dart';

img.Image _solid(int width, int height, int r, int g, int b, {int? a}) {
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
  group('позиции и параметры', () {
    test('parseWatermarkPosition: все позиции, алиасы и ошибка', () {
      expect(parseWatermarkPosition(null), WatermarkPosition.bottomRight);
      expect(parseWatermarkPosition(''), WatermarkPosition.bottomRight);
      expect(parseWatermarkPosition('topLeft'), WatermarkPosition.topLeft);
      expect(parseWatermarkPosition('top-left'), WatermarkPosition.topLeft);
      expect(parseWatermarkPosition('TOP_CENTER'), WatermarkPosition.topCenter);
      expect(parseWatermarkPosition('topRight'), WatermarkPosition.topRight);
      expect(
        parseWatermarkPosition('middleLeft'),
        WatermarkPosition.middleLeft,
      );
      expect(parseWatermarkPosition('center'), WatermarkPosition.center);
      expect(
        parseWatermarkPosition('middleRight'),
        WatermarkPosition.middleRight,
      );
      expect(
        parseWatermarkPosition('bottomLeft'),
        WatermarkPosition.bottomLeft,
      );
      expect(
        parseWatermarkPosition('bottomCenter'),
        WatermarkPosition.bottomCenter,
      );
      expect(
        parseWatermarkPosition('bottomRight'),
        WatermarkPosition.bottomRight,
      );
      expect(parseWatermarkPosition('tile'), WatermarkPosition.tile);
      expect(parseWatermarkPosition('tiled'), WatermarkPosition.tile);
      final error = _expectError(() => parseWatermarkPosition('diagonal'));
      expect(error.message, contains('Неизвестная позиция'));
      expect(error.message, contains('tile'));
    });

    test('validateOptions: значения по умолчанию', () {
      final options = ImageWatermark.validateOptions();
      expect(options.position, WatermarkPosition.bottomRight);
      expect(options.opacity, 50);
      expect(options.scale, 25);
      expect(options.rotation, 0);
      expect(options.margin, 16);
    });

    test('validateOptions: диапазоны и сообщения', () {
      final cases = <(Map<String, Object?>, String)>[
        (<String, Object?>{'opacity': 101}, 'Прозрачность'),
        (<String, Object?>{'opacity': -1}, 'Прозрачность'),
        (<String, Object?>{'scale': 0}, 'Масштаб'),
        (<String, Object?>{'scale': 101}, 'Масштаб'),
        (<String, Object?>{'rotation': 181}, 'Поворот'),
        (<String, Object?>{'rotation': -181}, 'Поворот'),
        (<String, Object?>{'margin': -1}, 'Отступ'),
        (<String, Object?>{'margin': 513}, 'Отступ'),
        (<String, Object?>{'position': 'nowhere'}, 'позиция'),
      ];
      for (final (values, expected) in cases) {
        final error = _expectError(() {
          ImageWatermark.validateOptions(
            position: values['position'] as String?,
            opacity: (values['opacity'] as num?)?.toDouble(),
            scale: (values['scale'] as num?)?.toDouble(),
            rotation: (values['rotation'] as num?)?.toDouble(),
            margin: values['margin'] as int?,
          );
        });
        expect(error.message, contains(expected));
      }
      final ok = ImageWatermark.validateOptions(
        position: 'tile',
        opacity: 0,
        scale: 100,
        rotation: -180,
        margin: 512,
      );
      expect(ok.position, WatermarkPosition.tile);
      expect(ok.opacity, 0);
      expect(ok.rotation, -180);
      expect(ok.margin, 512);
    });

    test('validateFontSize: 8..512, по умолчанию 32', () {
      expect(ImageWatermark.validateFontSize(null), 32);
      expect(ImageWatermark.validateFontSize(8), 8);
      expect(ImageWatermark.validateFontSize(512), 512);
      expect(
        _expectError(() => ImageWatermark.validateFontSize(7)).message,
        contains('8–512'),
      );
      expect(
        _expectError(() => ImageWatermark.validateFontSize(513)).message,
        contains('8–512'),
      );
    });
  });

  group('чистое Dart-ядро: текст, поворот, масштаб', () {
    test('renderAsciiTextLayer: размеры, альфа и ошибки', () {
      final layer = ImageWatermark.renderAsciiTextLayer(
        'AB',
        fontSize: 24,
        color: const RgbColor(255, 0, 0),
      );
      expect(layer.height, 24);
      expect(layer.width, greaterThan(0));
      expect(layer.numChannels, 4);
      var maxAlpha = 0;
      var minAlpha = 255;
      var redPixels = 0;
      for (final pixel in layer) {
        maxAlpha = pixel.a.toInt() > maxAlpha ? pixel.a.toInt() : maxAlpha;
        minAlpha = pixel.a.toInt() < minAlpha ? pixel.a.toInt() : minAlpha;
        if (pixel.a.toInt() > 128) {
          redPixels++;
          expect(pixel.r.toInt(), greaterThan(200));
          expect(pixel.g.toInt(), lessThan(40));
        }
      }
      expect(maxAlpha, 255);
      expect(minAlpha, 0);
      expect(redPixels, greaterThan(10));

      final multiline = ImageWatermark.renderAsciiTextLayer(
        'A\nB',
        fontSize: 16,
        color: const RgbColor(0, 0, 0),
      );
      expect(multiline.height, 32);

      expect(
        _expectError(
          () => ImageWatermark.renderAsciiTextLayer(
            'Привет',
            fontSize: 20,
            color: const RgbColor(0, 0, 0),
          ),
        ).message,
        contains('ASCII'),
      );
      expect(
        _expectError(
          () => ImageWatermark.renderAsciiTextLayer(
            '   ',
            fontSize: 20,
            color: const RgbColor(0, 0, 0),
          ),
        ).message,
        contains('пустым'),
      );
    });

    test(
      'isAsciiText: латиница/цифры/переводы строк — да, кириллица — нет',
      () {
        expect(ImageWatermark.isAsciiText('Hello 123\nWorld!'), isTrue);
        expect(ImageWatermark.isAsciiText('Привет'), isFalse);
        expect(ImageWatermark.isAsciiText('Привет 123'), isFalse);
      },
    );

    test('rotateLayer: 90° по часовой стрелке', () {
      final layer = img.Image(width: 2, height: 2, numChannels: 4);
      layer.setPixelRgba(0, 0, 255, 0, 0, 255); // A — красный
      layer.setPixelRgba(1, 0, 0, 255, 0, 255); // B — зелёный
      layer.setPixelRgba(0, 1, 0, 0, 255, 255); // C — синий
      layer.setPixelRgba(1, 1, 255, 255, 0, 255); // D — жёлтый
      final rotated = ImageWatermark.rotateLayer(layer, 90);
      expect(rotated.width, 2);
      expect(rotated.height, 2);
      // [[A,B],[C,D]] по часовой → [[C,A],[D,B]].
      expect(_rgb(rotated, 0, 0), <int>[0, 0, 255]);
      expect(_rgb(rotated, 1, 0), <int>[255, 0, 0]);
      expect(_rgb(rotated, 0, 1), <int>[255, 255, 0]);
      expect(_rgb(rotated, 1, 1), <int>[0, 255, 0]);
      expect(rotated.getPixel(0, 0).a.toInt(), 255);

      final same = ImageWatermark.rotateLayer(layer, 0);
      expect(identical(same, layer), isTrue);
    });

    test('prepareImageLayer: масштаб от ширины, вписывание и поворот', () {
      final base = _solid(40, 20, 0, 0, 0);
      final watermark = _solid(8, 4, 255, 255, 255);
      final options = ImageWatermark.validateOptions(
        opacity: 100,
        scale: 25,
        margin: 0,
      );
      final layer = ImageWatermark.prepareImageLayer(base, watermark, options);
      expect(layer.width, 10);
      expect(layer.height, 5);

      final tall = _solid(8, 40, 255, 0, 0);
      final fitted = ImageWatermark.prepareImageLayer(
        base,
        tall,
        ImageWatermark.validateOptions(scale: 100, margin: 0),
      );
      expect(fitted.height, 20);
      expect(fitted.width, 4);

      final rotated = ImageWatermark.prepareTextLayer(
        base,
        img.Image(width: 6, height: 2, numChannels: 4),
        ImageWatermark.validateOptions(rotation: 90, margin: 0),
      );
      expect(rotated.width, 2);
      expect(rotated.height, 6);
    });

    test('prepareTextLayer: слой больше основы вписывается', () {
      final base = _solid(10, 10, 0, 0, 0);
      final label = _solid(40, 20, 255, 255, 255, a: 255);
      final layer = ImageWatermark.prepareTextLayer(
        base,
        label,
        ImageWatermark.validateOptions(margin: 0),
      );
      expect(layer.width, 10);
      expect(layer.height, 5);
    });
  });

  group('apply: позиции, прозрачность, плитка', () {
    test('прозрачность 50% и позиция bottomRight с отступом', () {
      final base = _solid(20, 20, 0, 0, 0);
      final layer = _solid(4, 4, 200, 100, 50, a: 255);
      final result = ImageWatermark.apply(
        base,
        layer,
        ImageWatermark.validateOptions(
          position: 'bottomRight',
          opacity: 50,
          margin: 2,
        ),
      );
      expect(result.width, 20);
      expect(result.height, 20);
      final inside = _rgb(result, 14, 14);
      expect(inside[0], closeTo(100, 1));
      expect(inside[1], closeTo(50, 1));
      expect(inside[2], closeTo(25, 1));
      expect(_rgb(result, 17, 17), inside);
      expect(_rgb(result, 18, 18), <int>[0, 0, 0]);
      expect(_rgb(result, 13, 13), <int>[0, 0, 0]);
      // Исходник не мутирован.
      expect(_rgb(base, 14, 14), <int>[0, 0, 0]);
    });

    test('альфа слоя и альфа 0', () {
      final base = _solid(10, 10, 0, 0, 0);
      final translucent = _solid(10, 10, 200, 0, 0, a: 128);
      final result = ImageWatermark.apply(
        base,
        translucent,
        ImageWatermark.validateOptions(
          position: 'center',
          opacity: 100,
          margin: 0,
        ),
      );
      expect(_rgb(result, 5, 5)[0], closeTo(100, 2));
      expect(_rgb(result, 5, 5)[1], 0);

      final invisible = ImageWatermark.apply(
        base,
        _solid(10, 10, 255, 255, 255, a: 255),
        ImageWatermark.validateOptions(opacity: 0),
      );
      expect(_rgb(invisible, 5, 5), <int>[0, 0, 0]);
    });

    test('все 9 якорных позиций', () {
      final base = _solid(20, 20, 0, 0, 0);
      final layer = _solid(2, 2, 255, 0, 0, a: 255);
      final expected = <String, (int, int)>{
        'topLeft': (1, 1),
        'topCenter': (9, 1),
        'topRight': (17, 1),
        'middleLeft': (1, 9),
        'center': (9, 9),
        'middleRight': (17, 9),
        'bottomLeft': (1, 17),
        'bottomCenter': (9, 17),
        'bottomRight': (17, 17),
      };
      for (final entry in expected.entries) {
        final result = ImageWatermark.apply(
          base,
          layer,
          ImageWatermark.validateOptions(
            position: entry.key,
            opacity: 100,
            margin: 1,
          ),
        );
        final (x, y) = entry.value;
        expect(_rgb(result, x, y), <int>[
          255,
          0,
          0,
        ], reason: '${entry.key} левый верхний угол');
        expect(_rgb(result, x + 1, y + 1), <int>[
          255,
          0,
          0,
        ], reason: '${entry.key} правый нижний угол');
        // Вне области знака — чёрный (берём угол, далёкий от позиции).
        final farX = x < 10 ? 19 : 0;
        final farY = y < 10 ? 19 : 0;
        expect(_rgb(result, farX, farY), <int>[0, 0, 0]);
      }
    });

    test('плитка: шаг = размер слоя + margin', () {
      final base = _solid(12, 8, 0, 0, 0);
      final layer = _solid(2, 2, 255, 255, 255, a: 255);
      final result = ImageWatermark.apply(
        base,
        layer,
        ImageWatermark.validateOptions(
          position: 'tile',
          opacity: 100,
          margin: 2,
        ),
      );
      expect(_rgb(result, 0, 0), <int>[255, 255, 255]);
      expect(_rgb(result, 1, 1), <int>[255, 255, 255]);
      expect(_rgb(result, 2, 2), <int>[0, 0, 0]);
      expect(_rgb(result, 4, 4), <int>[255, 255, 255]);
      expect(_rgb(result, 8, 4), <int>[255, 255, 255]);
      expect(_rgb(result, 9, 5), <int>[255, 255, 255]);
      expect(_rgb(result, 11, 7), <int>[0, 0, 0]);
      expect(_rgb(result, 8, 7), <int>[0, 0, 0]);
    });

    test('альфа-канал основы сохраняется', () {
      final base = _solid(6, 6, 10, 20, 30, a: 200);
      final layer = _solid(2, 2, 255, 0, 0, a: 255);
      final result = ImageWatermark.apply(
        base,
        layer,
        ImageWatermark.validateOptions(
          position: 'topLeft',
          opacity: 100,
          margin: 0,
        ),
      );
      expect(result.numChannels, 4);
      expect(result.getPixel(0, 0).a.toInt(), 200);
      expect(_rgb(result, 0, 0), <int>[255, 0, 0]);
      expect(result.getPixel(5, 5).a.toInt(), 200);
      expect(_rgb(result, 5, 5), <int>[10, 20, 30]);
    });
  });

  group('resolveWatermarkFontPath', () {
    test('находит Roboto из каталога проекта', () {
      final path = resolveWatermarkFontPath(
        workingDirectory: Directory.current.path,
      );
      expect(path, isNotNull);
      expect(path!.endsWith('Roboto-Regular.ttf'), isTrue);
      expect(File(path).existsSync(), isTrue);
    });

    test('учитывает OMNIFORGE_WATERMARK_FONT', () {
      final dir = Directory.systemTemp.createTempSync('of_wm_font_');
      try {
        final font = File('${dir.path}${Platform.pathSeparator}custom.ttf')
          ..writeAsBytesSync(<int>[0, 1, 2, 3]);
        final path = resolveWatermarkFontPath(
          workingDirectory: dir.path,
          environment: <String, String>{'OMNIFORGE_WATERMARK_FONT': font.path},
        );
        expect(path, font.path);
      } finally {
        dir.deleteSync(recursive: true);
      }
    });
  });
}
