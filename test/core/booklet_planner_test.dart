import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/pdf/booklet_planner.dart';

void main() {
  group('BookletPlanner', () {
    test('дополняет число страниц до кратного 4', () {
      expect(BookletPlanner.paddedPageCount(0), 0);
      expect(BookletPlanner.paddedPageCount(1), 4);
      expect(BookletPlanner.paddedPageCount(4), 4);
      expect(BookletPlanner.paddedPageCount(5), 8);
      expect(BookletPlanner.paddedPageCount(8), 8);
      expect(BookletPlanner.paddedPageCount(9), 12);
      expect(
        () => BookletPlanner.paddedPageCount(-1),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('8 страниц: классический буклетный спуск', () {
      final sheets = BookletPlanner.imposition(8);
      expect(sheets, hasLength(2));
      expect(
        <int?>[
          sheets[0].frontLeft,
          sheets[0].frontRight,
          sheets[0].backLeft,
          sheets[0].backRight,
        ],
        <int?>[7, 0, 1, 6],
      );
      expect(
        <int?>[
          sheets[1].frontLeft,
          sheets[1].frontRight,
          sheets[1].backLeft,
          sheets[1].backRight,
        ],
        <int?>[5, 2, 3, 4],
      );
      expect(BookletPlanner.flatSequence(8), <int?>[7, 0, 1, 6, 5, 2, 3, 4]);
    });

    test('5 страниц: пустые места вместо отсутствующих страниц', () {
      final sheets = BookletPlanner.imposition(5);
      expect(sheets, hasLength(2));
      expect(sheets[0].frontLeft, isNull);
      expect(sheets[0].frontRight, 0);
      expect(sheets[0].backLeft, 1);
      expect(sheets[0].backRight, isNull);
      expect(sheets[1].frontLeft, isNull);
      expect(sheets[1].frontRight, 2);
      expect(sheets[1].backLeft, 3);
      expect(sheets[1].backRight, 4);
      final used = BookletPlanner.flatSequence(5).whereType<int>().toList()
        ..sort();
      expect(used, <int>[0, 1, 2, 3, 4]);
    });

    test('пустой документ не даёт листов', () {
      expect(BookletPlanner.imposition(0), isEmpty);
      expect(BookletPlanner.flatSequence(0), isEmpty);
    });
  });
}
