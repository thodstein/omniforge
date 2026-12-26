/// Лист буклета (буклетная спуск-полоса, saddle-stitch).
///
/// Страницы указаны 0-based индексами исходного документа; `null` — пустая
/// страница-заполнитель, добавляемая до кратности 4.
class BookletSheet {
  const BookletSheet({
    required this.frontLeft,
    required this.frontRight,
    required this.backLeft,
    required this.backRight,
  });

  final int? frontLeft;
  final int? frontRight;
  final int? backLeft;
  final int? backRight;

  List<int?> get all => <int?>[frontLeft, frontRight, backLeft, backRight];
}

/// Расчёт порядка страниц для печати буклета (2 страницы на стороне листа).
///
/// Для 8 страниц: лист 1 (8, 1 | 2, 7), лист 2 (6, 3 | 4, 5).
abstract final class BookletPlanner {
  /// Количество страниц, дополненное до кратного 4.
  static int paddedPageCount(int pageCount) {
    if (pageCount < 0) {
      throw ArgumentError.value(pageCount, 'pageCount', 'Отрицательное число');
    }
    if (pageCount == 0) return 0;
    return ((pageCount + 3) ~/ 4) * 4;
  }

  /// Возвращает листы буклета в порядке печати (лицевая, затем оборотная).
  static List<BookletSheet> imposition(int pageCount) {
    final total = paddedPageCount(pageCount);
    if (total == 0) return const <BookletSheet>[];
    int? page(int index) => index >= 0 && index < pageCount ? index : null;
    final sheets = <BookletSheet>[];
    final sheetCount = total ~/ 4;
    for (var i = 0; i < sheetCount; i++) {
      sheets.add(
        BookletSheet(
          frontLeft: page(total - 1 - 2 * i),
          frontRight: page(2 * i),
          backLeft: page(2 * i + 1),
          backRight: page(total - 2 - 2 * i),
        ),
      );
    }
    return sheets;
  }

  /// Плоский порядок страниц для побочной (не буклетной) раскладки: например,
  /// [frontLeft, frontRight, backLeft, backRight] по всем листам.
  static List<int?> flatSequence(int pageCount) => <int?>[
    for (final sheet in imposition(pageCount)) ...sheet.all,
  ];
}
