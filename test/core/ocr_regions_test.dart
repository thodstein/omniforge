import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/ocr/ocr_models.dart';
import 'package:omniforge/core/ocr/ocr_regions.dart';

OcrTextBlock _block(
  String text, {
  double left = 10,
  double top = 10,
  double right = 100,
  double bottom = 40,
  List<OcrPoint>? polygon,
}) {
  return OcrTextBlock(
    text: text,
    left: left,
    top: top,
    right: right,
    bottom: bottom,
    score: 0.9,
    polygon: polygon,
  );
}

void main() {
  group('OcrIgnoreRegion', () {
    test('нормализует координаты и допускает границы 0 и 1', () {
      final swapped = OcrIgnoreRegion(x0: 0.8, y0: 0.9, x1: 0.2, y1: 0.1);
      expect(swapped.x0, 0.2);
      expect(swapped.y0, 0.1);
      expect(swapped.x1, 0.8);
      expect(swapped.y1, 0.9);

      final full = OcrIgnoreRegion(x0: 0, y0: 0, x1: 1, y1: 1);
      expect(full.x0, 0);
      expect(full.y1, 1);
      expect(full.toJson(), <String, Object?>{
        'x0': 0.0,
        'y0': 0.0,
        'x1': 1.0,
        'y1': 1.0,
      });
    });

    test('отвергает выход за 0..1 и нечисловые координаты', () {
      expect(
        () => OcrIgnoreRegion(x0: -0.01, y0: 0, x1: 1, y1: 1),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => OcrIgnoreRegion(x0: 0, y0: 0, x1: 1.01, y1: 1),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => OcrIgnoreRegion(x0: 0, y0: double.nan, x1: 1, y1: 1),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => OcrIgnoreRegion(x0: 0, y0: 0, x1: 1, y1: double.infinity),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('содержание: только целиком внутри, частичное пересечение нет', () {
      final region = OcrIgnoreRegion(x0: 0.1, y0: 0.1, x1: 0.5, y1: 0.5);
      expect(region.containsNormalizedRect(0.2, 0.2, 0.4, 0.4), isTrue);
      expect(region.containsNormalizedRect(0.1, 0.1, 0.5, 0.5), isTrue);
      expect(region.containsNormalizedRect(0.4, 0.4, 0.2, 0.2), isTrue);
      expect(region.containsNormalizedRect(0.3, 0.3, 0.7, 0.7), isFalse);
      expect(region.containsNormalizedRect(0.05, 0.2, 0.4, 0.4), isFalse);
      expect(region.containsNormalizedRect(0.6, 0.6, 0.8, 0.8), isFalse);
      expect(
        isNormalizedRectIgnored(0.2, 0.2, 0.4, 0.4, <OcrIgnoreRegion>[region]),
        isTrue,
      );
      expect(
        isNormalizedRectIgnored(0.3, 0.3, 0.7, 0.7, <OcrIgnoreRegion>[region]),
        isFalse,
      );
    });
  });

  group('isBlockIgnored', () {
    final region = OcrIgnoreRegion(x0: 0.1, y0: 0.1, x1: 0.5, y1: 0.5);

    test('блок целиком внутри области удаляется', () {
      expect(
        isBlockIgnored(
          _block('внутри', left: 200, top: 100, right: 400, bottom: 200),
          <OcrIgnoreRegion>[region],
          pageWidth: 1000,
          pageHeight: 500,
        ),
        isTrue,
      );
      // Ровно на границах области.
      expect(
        isBlockIgnored(
          _block('границы', left: 100, top: 50, right: 500, bottom: 250),
          <OcrIgnoreRegion>[region],
          pageWidth: 1000,
          pageHeight: 500,
        ),
        isTrue,
      );
    });

    test('частичное пересечение и блок вне области сохраняются', () {
      expect(
        isBlockIgnored(
          _block('частично', left: 200, top: 100, right: 600, bottom: 200),
          <OcrIgnoreRegion>[region],
          pageWidth: 1000,
          pageHeight: 500,
        ),
        isFalse,
      );
      expect(
        isBlockIgnored(
          _block(
            'чуть за границей',
            left: 100,
            top: 50,
            right: 501,
            bottom: 250,
          ),
          <OcrIgnoreRegion>[region],
          pageWidth: 1000,
          pageHeight: 500,
        ),
        isFalse,
      );
      expect(
        isBlockIgnored(
          _block('ниже', left: 200, top: 300, right: 400, bottom: 350),
          <OcrIgnoreRegion>[region],
          pageWidth: 1000,
          pageHeight: 500,
        ),
        isFalse,
      );
    });

    test('без размеров страницы или блока фильтр пропускается', () {
      final block = _block(
        'блок',
        left: 200,
        top: 100,
        right: 400,
        bottom: 200,
      );
      expect(
        isBlockIgnored(
          block,
          <OcrIgnoreRegion>[region],
          pageWidth: 0,
          pageHeight: 500,
        ),
        isFalse,
      );
      expect(
        isBlockIgnored(
          block,
          <OcrIgnoreRegion>[region],
          pageWidth: 1000,
          pageHeight: 0,
        ),
        isFalse,
      );
      final zero = _block(
        'нулевой',
        left: 200,
        top: 100,
        right: 200,
        bottom: 200,
      );
      expect(
        isBlockIgnored(
          zero,
          <OcrIgnoreRegion>[region],
          pageWidth: 1000,
          pageHeight: 500,
        ),
        isFalse,
      );
      expect(
        isBlockIgnored(
          block,
          const <OcrIgnoreRegion>[],
          pageWidth: 1000,
          pageHeight: 500,
        ),
        isFalse,
      );
    });

    test('учитывает polygon повёрнутого блока', () {
      final rotated = _block(
        'повёрнут',
        left: 0,
        top: 0,
        right: 1000,
        bottom: 500,
        polygon: const <OcrPoint>[
          OcrPoint(200, 100),
          OcrPoint(400, 100),
          OcrPoint(400, 200),
          OcrPoint(200, 200),
        ],
      );
      expect(
        isBlockIgnored(
          rotated,
          <OcrIgnoreRegion>[region],
          pageWidth: 1000,
          pageHeight: 500,
        ),
        isTrue,
      );
    });
  });

  group('парсинг областей', () {
    test('список из 4 чисел и список списков', () {
      final single = parseOcrIgnoreRegions(<Object?>[0, 0, 1, 0.2]);
      expect(single, hasLength(1));
      expect(single.single.y1, 0.2);

      final multiple = parseOcrIgnoreRegions(<Object?>[
        <Object?>[0, 0, 1, 0.2],
        <Object?>[0.1, 0.1, 0.5, 0.5],
      ]);
      expect(multiple, hasLength(2));
      expect(multiple.first.x1, 1);
      expect(multiple.last.x0, 0.1);
    });

    test('map-форма и JSON-строка, включая swap', () {
      final maps = parseOcrIgnoreRegions(<Object?>[
        <String, Object?>{'x0': 1, 'y0': 1, 'x1': 0, 'y1': 0},
        <String, Object?>{'x0': '0.2', 'y0': 0.3, 'x1': 0.4, 'y1': 0.5},
      ]);
      expect(maps, hasLength(2));
      expect(maps.first.x0, 0);
      expect(maps.first.y1, 1);
      expect(maps.last.x0, 0.2);
      expect(maps.last.y1, 0.5);

      final singleMap = parseOcrIgnoreRegions(<String, Object?>{
        'x0': 0,
        'y0': 0,
        'x1': 1,
        'y1': 0.1,
      });
      expect(singleMap, hasLength(1));
      expect(singleMap.single.y1, 0.1);

      final fromJsonString = parseOcrIgnoreRegions('[[0, 0, 1, 0.25]]');
      expect(fromJsonString, hasLength(1));
      expect(fromJsonString.single.y1, 0.25);
      expect(parseOcrIgnoreRegions(null), isEmpty);
      expect(parseOcrIgnoreRegions(''), isEmpty);
      expect(parseOcrIgnoreRegions(const <Object?>[]), isEmpty);
    });

    test('ошибки парсинга — по-русски и с указанием параметра/индекса', () {
      expect(
        () => parseOcrIgnoreRegions(<Object?>[
          <Object?>[0, 0, 1],
        ]),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            allOf(contains('ignoreRegions[0]'), contains('4 числа')),
          ),
        ),
      );
      expect(
        () => parseOcrIgnoreRegions(<Object?>[
          <Object?>['x', 0, 1, 1],
        ]),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('числом'),
          ),
        ),
      );
      expect(
        () => parseOcrIgnoreRegions(<Object?>[
          <Object?>[0, 0, 1.5, 1],
        ]),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('0…1'),
          ),
        ),
      );
      expect(
        () => parseOcrIgnoreRegions('не json'),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('ignoreRegions'),
          ),
        ),
      );
      expect(
        () => parseOcrIgnoreRegions(42),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('списком областей'),
          ),
        ),
      );
      expect(
        () => parseOcrIgnoreRegions(<Object?>[
          <String, Object?>{'x0': 0, 'y0': 0, 'x1': 1},
        ]),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('отсутствует поле'),
          ),
        ),
      );
    });
  });

  group('процентные полосы', () {
    test('0..40 допустимы, вне диапазона — ошибка с именем параметра', () {
      expect(parseOcrIgnorePercent(0, name: 'ignoreTopPercent'), 0);
      expect(parseOcrIgnorePercent(40, name: 'ignoreBottomPercent'), 40);
      expect(parseOcrIgnorePercent('12.5', name: 'ignoreTopPercent'), 12.5);
      expect(parseOcrIgnorePercent(null, name: 'ignoreTopPercent'), 0);
      expect(
        () => parseOcrIgnorePercent(40.5, name: 'ignoreTopPercent'),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            allOf(contains('ignoreTopPercent'), contains('0…40')),
          ),
        ),
      );
      expect(
        () => parseOcrIgnorePercent(-1, name: 'ignoreBottomPercent'),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('ignoreBottomPercent'),
          ),
        ),
      );
      expect(
        () => parseOcrIgnorePercent('abc', name: 'ignoreTopPercent'),
        throwsA(isA<FormatException>()),
      );
    });

    test('buildOcrIgnoreRegions создаёт верхнюю и нижнюю полосы', () {
      final regions = buildOcrIgnoreRegions(
        ignoreTopPercent: 20,
        ignoreBottomPercent: 10,
      );
      expect(regions, hasLength(2));
      expect(regions.first.x0, 0);
      expect(regions.first.y0, 0);
      expect(regions.first.x1, 1);
      expect(regions.first.y1, closeTo(0.2, 1e-12));
      expect(regions.last.x0, 0);
      expect(regions.last.y0, closeTo(0.9, 1e-12));
      expect(regions.last.x1, 1);
      expect(regions.last.y1, 1);

      final combined = buildOcrIgnoreRegions(
        ignoreRegions: <Object?>[
          <Object?>[0.1, 0.4, 0.3, 0.6],
        ],
        ignoreTopPercent: 5,
      );
      expect(combined, hasLength(2));

      expect(buildOcrIgnoreRegions(), isEmpty);
    });

    test('верхняя полоса удаляет только полностью попавшие блоки', () {
      final regions = buildOcrIgnoreRegions(ignoreTopPercent: 20);
      expect(
        isBlockIgnored(
          _block('верх', left: 20, top: 10, right: 980, bottom: 190),
          regions,
          pageWidth: 1000,
          pageHeight: 1000,
        ),
        isTrue,
      );
      expect(
        isBlockIgnored(
          _block('граница', left: 20, top: 190, right: 980, bottom: 220),
          regions,
          pageWidth: 1000,
          pageHeight: 1000,
        ),
        isFalse,
      );
      expect(
        isBlockIgnored(
          _block('тело', left: 20, top: 300, right: 980, bottom: 350),
          regions,
          pageWidth: 1000,
          pageHeight: 1000,
        ),
        isFalse,
      );
    });
  });
}
