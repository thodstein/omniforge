import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/features/pdf_tools/pdf_plan_codec.dart';

void main() {
  group('parsePdfPageRanges: ключевое слово End/конец', () {
    test('1-5, 8, 11-End эквивалентно 11-', () {
      final withKeyword = parsePdfPageRanges('1-5, 8, 11-End', 12);
      final withOpenEnd = parsePdfPageRanges('1-5, 8, 11-', 12);
      expect(withKeyword.map((selection) => selection.label).toList(), <String>[
        '1-5',
        '8',
        '11-12',
      ]);
      expect(
        withKeyword.map((selection) => selection.pages).toList(),
        withOpenEnd.map((selection) => selection.pages).toList(),
      );
      expect(withKeyword[2].pages, <int>[10, 11]);
    });

    test('регистронезависимо: End, end, КОНЕЦ, конец', () {
      for (final keyword in <String>[
        'End',
        'end',
        'END',
        'EnD',
        'конец',
        'КОНЕЦ',
        'Конец',
      ]) {
        final ranges = parsePdfPageRanges('2-$keyword', 4);
        expect(ranges, hasLength(1), reason: keyword);
        expect(ranges.single.label, '2-4', reason: keyword);
        expect(ranges.single.pages, <int>[1, 2, 3], reason: keyword);
      }
    });

    test('пробелы, длинное тире и открытое начало с ключевым словом', () {
      final spaced = parsePdfPageRanges(' 1 - End ; 3–КОНЕЦ ', 6);
      expect(spaced.map((selection) => selection.label).toList(), <String>[
        '1-6',
        '3-6',
      ]);
      expect(spaced[0].pages, <int>[0, 1, 2, 3, 4, 5]);
      expect(spaced[1].pages, <int>[2, 3, 4, 5]);
    });

    test('End как отдельная страница и диапазон -End', () {
      final last = parsePdfPageRanges('End', 5);
      expect(last.single.label, '5');
      expect(last.single.pages, <int>[4]);

      final all = parsePdfPageRanges('-конец', 5);
      expect(all.single.label, '1-5');
      expect(all.single.pages, <int>[0, 1, 2, 3, 4]);
    });

    test('отклоняет неизвестные слова и некорректные диапазоны', () {
      expect(
        () => parsePdfPageRanges('1-бесконечность', 5),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => parsePdfPageRanges('Ends', 5),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => parsePdfPageRanges('End-2', 5),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => parsePdfPageRanges('3-конец', 2),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => parsePdfPageRanges('конец', 0),
        throwsA(isA<EngineException>()),
      );
    });
  });
}
