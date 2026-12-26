import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import '../ocr/xlsx_writer.dart';
import 'xlsx_table.dart';

export 'xlsx_merger.dart';

/// Вид поячеечного изменения при сравнении таблиц XLSX.
enum XlsxChangeKind {
  added('добавлено'),
  removed('удалено'),
  changed('изменено');

  const XlsxChangeKind(this.label);

  /// Подпись для отчёта (русский).
  final String label;
}

/// Одно поячеечное изменение.
///
/// [row] и [column] — 1-based номера строки и колонки (как в Excel: строка 1,
/// колонка 1 = `A`). [sheet] — имя листа. [before] — значение в левой книге,
/// [after] — в правой. Для `added` [before] = `null`, для `removed`
/// [after] = `null`.
class XlsxCellChange {
  const XlsxCellChange({
    required this.sheet,
    required this.row,
    required this.column,
    required this.kind,
    this.before,
    this.after,
  });

  final String sheet;

  /// Номер строки (1-based).
  final int row;

  /// Номер колонки (1-based).
  final int column;
  final XlsxChangeKind kind;
  final Object? before;
  final Object? after;

  /// Буквенное имя колонки (`A`, `B`, …, `AA`).
  String get columnLetter => xlsxColumnName(column - 1);

  @override
  String toString() =>
      'XlsxCellChange($sheet! $columnLetter$row ${kind.name}: '
      '$before → $after)';
}

/// Сравнение одного листа (или факта его наличия только с одной стороны).
///
/// Сравнение позиционное: ячейка с одинаковыми координатами (строка/колонка)
/// сравнивается с ячейкой на той же позиции; вставка/удаление строки в
/// середине листа даёт изменения для сдвинутых строк.
///
/// [rowsAdded] — количество строк, присутствующих только справа (для
/// общего листа — разница числа строк; для добавленного листа — все его
/// строки). [rowsRemoved] — симметрично для строк только слева.
class XlsxSheetDiff {
  const XlsxSheetDiff({
    required this.sheetName,
    required this.changes,
    this.rowsAdded = 0,
    this.rowsRemoved = 0,
    this.sheetAdded = false,
    this.sheetRemoved = false,
  });

  final String sheetName;
  final List<XlsxCellChange> changes;
  final int rowsAdded;
  final int rowsRemoved;

  /// Лист есть только в правой книге.
  final bool sheetAdded;

  /// Лист есть только в левой книге.
  final bool sheetRemoved;

  bool get hasChanges => changes.isNotEmpty || sheetAdded || sheetRemoved;

  int get addedCount =>
      changes.where((change) => change.kind == XlsxChangeKind.added).length;

  int get removedCount =>
      changes.where((change) => change.kind == XlsxChangeKind.removed).length;

  int get changedCount =>
      changes.where((change) => change.kind == XlsxChangeKind.changed).length;

  /// Статус листа для сводки.
  String get statusLabel {
    if (sheetAdded) return 'лист добавлен';
    if (sheetRemoved) return 'лист удалён';
    if (changes.isNotEmpty) return 'изменён';
    return 'без изменений';
  }
}

/// Результат сравнения двух книг XLSX.
class XlsxDiffResult {
  const XlsxDiffResult({required this.sheets});

  /// Диффы всех листов: сначала в порядке левой книги, затем добавленные
  /// листы в порядке правой книги.
  final List<XlsxSheetDiff> sheets;

  bool get hasChanges => sheets.any((sheet) => sheet.hasChanges);

  /// Суммарное количество поячеечных изменений (без учёта пустых
  /// добавленных/удалённых листов).
  int get totalChanges =>
      sheets.fold(0, (sum, sheet) => sum + sheet.changes.length);

  /// Строки листа «Сводка» (с заголовком и итоговой строкой).
  List<List<Object?>> get summaryRows {
    final rows = <List<Object?>>[
      <Object?>[
        'Лист',
        'Статус',
        'Добавлено',
        'Удалено',
        'Изменено',
        'Строк добавлено',
        'Строк удалено',
      ],
    ];
    var totalAdded = 0;
    var totalRemoved = 0;
    var totalChanged = 0;
    var totalRowsAdded = 0;
    var totalRowsRemoved = 0;
    for (final sheet in sheets) {
      final added = sheet.addedCount;
      final removed = sheet.removedCount;
      final changed = sheet.changedCount;
      totalAdded += added;
      totalRemoved += removed;
      totalChanged += changed;
      totalRowsAdded += sheet.rowsAdded;
      totalRowsRemoved += sheet.rowsRemoved;
      rows.add(<Object?>[
        sheet.sheetName,
        sheet.statusLabel,
        added,
        removed,
        changed,
        sheet.rowsAdded,
        sheet.rowsRemoved,
      ]);
    }
    rows.add(<Object?>[
      'ИТОГО',
      '',
      totalAdded,
      totalRemoved,
      totalChanged,
      totalRowsAdded,
      totalRowsRemoved,
    ]);
    return rows;
  }

  /// Строки отчёта «Изменения» (заголовок + все поячеечные изменения):
  /// `Лист, Строка, Колонка, Тип, Было, Стало`.
  List<List<Object?>> toCsvRows() {
    final rows = <List<Object?>>[
      <Object?>['Лист', 'Строка', 'Колонка', 'Тип', 'Было', 'Стало'],
    ];
    for (final sheet in sheets) {
      for (final change in sheet.changes) {
        rows.add(<Object?>[
          change.sheet,
          change.row,
          change.columnLetter,
          change.kind.label,
          formatXlsxCellValue(change.before),
          formatXlsxCellValue(change.after),
        ]);
      }
    }
    return rows;
  }

  /// Собирает XLSX-отчёт с листами «Изменения» и «Сводка».
  Uint8List toXlsxBytes() {
    return XlsxWriter.write(
      sheets: <XlsxSheet>[
        XlsxSheet(name: 'Изменения', rows: toCsvRows()),
        XlsxSheet(name: 'Сводка', rows: summaryRows),
      ],
    );
  }

  /// Записывает XLSX-отчёт в файл (с перезаписью).
  Future<File> writeXlsx(File file) async {
    await file.parent.create(recursive: true);
    await file.writeAsBytes(toXlsxBytes(), flush: true);
    return file;
  }
}

/// Сравнение книг XLSX по листам и ячейкам.
///
/// Листы сопоставляются по точному имени; лист только слева помечается
/// `sheetRemoved`, только справа — `sheetAdded`. Значения сравниваются с
/// учётом типов: числа — математически (`1` равно `1.0`), строки — точно,
/// `bool` не равен числу (`true != 1`), пустая клетка `null` не равна пустой
/// строке `''`.
abstract final class XlsxDiff {
  /// Сравнивает два файла XLSX.
  static Future<XlsxDiffResult> compare(File left, File right) async {
    final leftBook = await XlsxWorkbook.read(left);
    final rightBook = await XlsxWorkbook.read(right);
    return compareWorkbooks(leftBook, rightBook);
  }

  /// Сравнивает две уже прочитанные книги.
  static XlsxDiffResult compareWorkbooks(
    XlsxWorkbook left,
    XlsxWorkbook right,
  ) {
    final rightByName = <String, XlsxSheetData>{
      for (final sheet in right.sheets) sheet.name: sheet,
    };
    final leftNames = <String>{for (final sheet in left.sheets) sheet.name};
    final diffs = <XlsxSheetDiff>[];
    for (final sheet in left.sheets) {
      final counterpart = rightByName[sheet.name];
      if (counterpart == null) {
        diffs.add(_removedSheet(sheet));
      } else {
        diffs.add(_diffSheet(sheet, counterpart));
      }
    }
    for (final sheet in right.sheets) {
      if (!leftNames.contains(sheet.name)) {
        diffs.add(_addedSheet(sheet));
      }
    }
    return XlsxDiffResult(sheets: diffs);
  }
}

XlsxSheetDiff _diffSheet(XlsxSheetData left, XlsxSheetData right) {
  final changes = <XlsxCellChange>[];
  final rowCount = math.max(left.rows.length, right.rows.length);
  for (var r = 0; r < rowCount; r++) {
    final leftRow = r < left.rows.length ? left.rows[r] : const <Object?>[];
    final rightRow = r < right.rows.length ? right.rows[r] : const <Object?>[];
    final columnCount = math.max(leftRow.length, rightRow.length);
    for (var c = 0; c < columnCount; c++) {
      final before = c < leftRow.length ? leftRow[c] : null;
      final after = c < rightRow.length ? rightRow[c] : null;
      if (xlsxCellValuesEqual(before, after)) continue;
      final XlsxChangeKind kind;
      if (before == null) {
        kind = XlsxChangeKind.added;
      } else if (after == null) {
        kind = XlsxChangeKind.removed;
      } else {
        kind = XlsxChangeKind.changed;
      }
      changes.add(
        XlsxCellChange(
          sheet: left.name,
          row: r + 1,
          column: c + 1,
          kind: kind,
          before: before,
          after: after,
        ),
      );
    }
  }
  return XlsxSheetDiff(
    sheetName: left.name,
    changes: changes,
    rowsAdded: math.max(0, right.rows.length - left.rows.length),
    rowsRemoved: math.max(0, left.rows.length - right.rows.length),
  );
}

XlsxSheetDiff _removedSheet(XlsxSheetData sheet) {
  final changes = <XlsxCellChange>[];
  for (var r = 0; r < sheet.rows.length; r++) {
    final row = sheet.rows[r];
    for (var c = 0; c < row.length; c++) {
      final value = row[c];
      if (value == null) continue;
      changes.add(
        XlsxCellChange(
          sheet: sheet.name,
          row: r + 1,
          column: c + 1,
          kind: XlsxChangeKind.removed,
          before: value,
        ),
      );
    }
  }
  return XlsxSheetDiff(
    sheetName: sheet.name,
    changes: changes,
    rowsRemoved: sheet.rows.length,
    sheetRemoved: true,
  );
}

XlsxSheetDiff _addedSheet(XlsxSheetData sheet) {
  final changes = <XlsxCellChange>[];
  for (var r = 0; r < sheet.rows.length; r++) {
    final row = sheet.rows[r];
    for (var c = 0; c < row.length; c++) {
      final value = row[c];
      if (value == null) continue;
      changes.add(
        XlsxCellChange(
          sheet: sheet.name,
          row: r + 1,
          column: c + 1,
          kind: XlsxChangeKind.added,
          after: value,
        ),
      );
    }
  }
  return XlsxSheetDiff(
    sheetName: sheet.name,
    changes: changes,
    rowsAdded: sheet.rows.length,
    sheetAdded: true,
  );
}
