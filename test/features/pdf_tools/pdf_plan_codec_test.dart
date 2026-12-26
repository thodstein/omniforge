import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/engines/pdf/pdf_engine.dart';
import 'package:omniforge/features/pdf_tools/pdf_plan_codec.dart';

void main() {
  group('parsePdfPageRanges', () {
    test('разбирает диапазоны, отдельные страницы и открытый конец', () {
      final ranges = parsePdfPageRanges('1-3, 5; 8-', 10);
      expect(ranges, hasLength(3));
      expect(ranges[0].label, '1-3');
      expect(ranges[0].pages, <int>[0, 1, 2]);
      expect(ranges[1].label, '5');
      expect(ranges[1].pages, <int>[4]);
      expect(ranges[2].label, '8-10');
      expect(ranges[2].pages, <int>[7, 8, 9]);
    });

    test('поддерживает диапазон с открытым началом и длинное тире', () {
      final ranges = parsePdfPageRanges('-2, 4–5', 5);
      expect(ranges[0].label, '1-2');
      expect(ranges[0].pages, <int>[0, 1]);
      expect(ranges[1].label, '4-5');
      expect(ranges[1].pages, <int>[3, 4]);
    });

    test('уникализирует повторяющиеся метки', () {
      final ranges = parsePdfPageRanges('1, 1, 2-2', 3);
      expect(ranges.map((r) => r.label).toList(), <String>['1', '1_2', '2']);
      expect(ranges[1].pages, <int>[0]);
    });

    test(
      'отклоняет пустой ввод, мусор, обратный порядок и выход за границы',
      () {
        expect(
          () => parsePdfPageRanges('  , ; ', 5),
          throwsA(isA<EngineException>()),
        );
        expect(
          () => parsePdfPageRanges('abc', 5),
          throwsA(isA<EngineException>()),
        );
        expect(
          () => parsePdfPageRanges('5-2', 5),
          throwsA(isA<EngineException>()),
        );
        expect(
          () => parsePdfPageRanges('0', 5),
          throwsA(isA<EngineException>()),
        );
        expect(
          () => parsePdfPageRanges('1-6', 5),
          throwsA(isA<EngineException>()),
        );
        expect(
          () => parsePdfPageRanges('-', 5),
          throwsA(isA<EngineException>()),
        );
        expect(
          () => parsePdfPageRanges('1', 0),
          throwsA(isA<EngineException>()),
        );
      },
    );
  });

  group('parsePdfPagePlan / encodePdfPagePlanItem', () {
    test(
      'разбирает исходные страницы, обрезку, нормализацию и пустые листы',
      () {
        final plan = parsePdfPagePlan(<dynamic>[
          <String, Object?>{
            'sourcePage': 2,
            'rotation': 90,
            'crop': <String, Object?>{
              'left': '10',
              'top': 5,
              'right': 10.5,
              'bottom': 0,
            },
            'autoTrim': true,
            'normalize': <String, Object?>{'width': 595.28, 'height': 841.89},
          },
          <String, Object?>{
            'sourcePage': null,
            'rotation': 180,
            'blankSize': <String, Object?>{'width': 612, 'height': 792},
            'background': 'grid',
          },
        ]);
        expect(plan, hasLength(2));
        final first = plan[0];
        expect(first.sourcePage, 2);
        expect(first.rotation, 90);
        expect(first.crop?.left, 10);
        expect(first.crop?.top, 5);
        expect(first.crop?.right, 10.5);
        expect(first.crop?.bottom, 0);
        expect(first.autoTrim, isTrue);
        expect(first.normalize?.width, 595.28);
        expect(first.normalize?.height, 841.89);
        final blank = plan[1];
        expect(blank.isBlank, isTrue);
        expect(blank.blankSize.width, 612);
        expect(blank.blankSize.height, 792);
        expect(blank.background, PdfBackgroundStyle.grid);
        expect(blank.rotation, 180);

        final roundTrip = parsePdfPagePlan(<dynamic>[
          for (final item in plan) encodePdfPagePlanItem(item),
        ]);
        expect(roundTrip[0].sourcePage, 2);
        expect(roundTrip[0].rotation, 90);
        expect(roundTrip[0].autoTrim, isTrue);
        expect(roundTrip[0].normalize?.height, 841.89);
        expect(roundTrip[1].isBlank, isTrue);
        expect(roundTrip[1].background, PdfBackgroundStyle.grid);
      },
    );

    test('значения по умолчанию и ruled-подложка', () {
      final plan = parsePdfPagePlan(<dynamic>[
        <String, Object?>{'sourcePage': 0},
        <String, Object?>{'background': 'ruled'},
      ]);
      expect(plan[0].rotation, 0);
      expect(plan[0].crop, isNull);
      expect(plan[0].autoTrim, isFalse);
      expect(plan[0].normalize, isNull);
      expect(plan[1].background, PdfBackgroundStyle.ruled);
      expect(plan[1].blankSize.width, 595.28);
    });

    test('отклоняет некорректный план', () {
      expect(
        () => parsePdfPagePlan(<dynamic>[]),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => parsePdfPagePlan(<dynamic>['bad']),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => parsePdfPagePlan(<dynamic>[
          <String, Object?>{'sourcePage': -1},
        ]),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => parsePdfPagePlan(<dynamic>[
          <String, Object?>{'sourcePage': 0, 'rotation': 45},
        ]),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => parsePdfPagePlan(<dynamic>[
          <String, Object?>{
            'sourcePage': 0,
            'crop': <String, Object?>{'left': -1},
          },
        ]),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => parsePdfPagePlan(<dynamic>[
          <String, Object?>{
            'sourcePage': 0,
            'normalize': <String, Object?>{'width': 0, 'height': 100},
          },
        ]),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => parsePdfPagePlan(<dynamic>[
          <String, Object?>{'background': 'dots'},
        ]),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => parsePdfPagePlan(<dynamic>[
          <String, Object?>{'sourcePage': 0, 'rotation': 'abc'},
        ]),
        throwsA(isA<EngineException>()),
      );
    });
  });

  group('pdfSafeFileSlug', () {
    test('очищает недопустимые символы и ограничивает длину', () {
      expect(pdfSafeFileSlug('  Счёт № 12/2026  '), 'Счёт_№_12_2026');
      expect(pdfSafeFileSlug(r'a\\b/c:d*e?f"g<h>i|j'), 'a_b_c_d_e_f_g_h_i_j');
      expect(pdfSafeFileSlug('***'), 'part');
      expect(
        pdfSafeFileSlug('длинное_название_пачки', maxLength: 8),
        'длинное',
      );
      expect(pdfSafeFileSlug('abc   ', maxLength: 3), 'abc');
      expect(
        () => pdfSafeFileSlug('x', maxLength: 0),
        throwsA(isA<ArgumentError>()),
      );
    });
  });
}
