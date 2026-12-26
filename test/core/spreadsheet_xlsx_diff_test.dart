import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/ocr/xlsx_writer.dart';
import 'package:omniforge/core/spreadsheet/xlsx_diff.dart';
import 'package:omniforge/core/spreadsheet/xlsx_table.dart';

Future<File> _writeXlsx(
  Directory dir,
  String name,
  List<XlsxSheet> sheets,
) async {
  final file = File('${dir.path}${Platform.pathSeparator}$name');
  await file.writeAsBytes(XlsxWriter.write(sheets: sheets));
  return file;
}

void main() {
  late Directory sandbox;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp(
      'omniforge_xlsx_diff_test_',
    );
  });

  tearDown(() async {
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  test(
    'сравнение листов: added/removed/changed, новые/удалённые листы',
    () async {
      final left = await _writeXlsx(sandbox, 'left.xlsx', <XlsxSheet>[
        XlsxSheet(
          name: 'Реестр',
          rows: <List<Object?>>[
            <Object?>['№', 'Наименование', 'Сумма', 'Флаг', 'Пусто'],
            <Object?>[1, 'Товар А', 100, true, null],
            <Object?>[2, 'Товар Б', 200.0, false, ''],
            <Object?>[3, 'Товар В', 300, true, null],
          ],
        ),
        XlsxSheet(
          name: 'Удалённый',
          rows: <List<Object?>>[
            <Object?>['X', 1],
            <Object?>['Y', 2],
          ],
        ),
      ]);
      final right = await _writeXlsx(sandbox, 'right.xlsx', <XlsxSheet>[
        XlsxSheet(
          name: 'Новый',
          rows: <List<Object?>>[
            <Object?>['Заголовок', 'Значение'],
            <Object?>['Тест', 'Да'],
          ],
        ),
        XlsxSheet(
          name: 'Реестр',
          rows: <List<Object?>>[
            <Object?>['№', 'Наименование', 'Сумма', 'Флаг', 'Пусто'],
            <Object?>[1, 'Товар А', 100.0, true, null],
            <Object?>[2, 'Товар Б v2', 250, false, ''],
            <Object?>[3, 'Товар В', null, true, null],
            <Object?>[4, 'Новый товар', 50, true, null],
          ],
        ),
      ]);

      final result = await XlsxDiff.compare(left, right);
      expect(result.hasChanges, isTrue);
      expect(result.totalChanges, 15);
      expect(result.sheets.map((sheet) => sheet.sheetName), <String>[
        'Реестр',
        'Удалённый',
        'Новый',
      ]);

      final registry = result.sheets[0];
      expect(registry.sheetAdded, isFalse);
      expect(registry.sheetRemoved, isFalse);
      expect(registry.statusLabel, 'изменён');
      expect(registry.changes, hasLength(7));
      expect(registry.addedCount, 4);
      expect(registry.removedCount, 1);
      expect(registry.changedCount, 2);
      expect(registry.rowsAdded, 1);
      expect(registry.rowsRemoved, 0);

      final first = registry.changes[0];
      expect(first.sheet, 'Реестр');
      expect(first.row, 3);
      expect(first.column, 2);
      expect(first.columnLetter, 'B');
      expect(first.kind, XlsxChangeKind.changed);
      expect(first.before, 'Товар Б');
      expect(first.after, 'Товар Б v2');

      final second = registry.changes[1];
      expect(second.row, 3);
      expect(second.column, 3);
      expect(second.kind, XlsxChangeKind.changed);
      expect(second.before, 200.0);
      expect(second.after, 250);

      final third = registry.changes[2];
      expect(third.row, 4);
      expect(third.column, 3);
      expect(third.kind, XlsxChangeKind.removed);
      expect(third.before, 300);
      expect(third.after, isNull);

      final addedRow = registry.changes.sublist(3);
      expect(addedRow.map((change) => change.column), <int>[1, 2, 3, 4]);
      expect(
        addedRow.every((change) => change.kind == XlsxChangeKind.added),
        isTrue,
      );
      expect(addedRow[0].before, isNull);
      expect(addedRow[0].after, 4);
      expect(addedRow[1].after, 'Новый товар');
      expect(addedRow[2].after, 50);
      expect(addedRow[3].after, true);
      expect(addedRow.every((change) => change.row == 5), isTrue);

      // Равные числом 100 (int) и 100.0 (double) изменением не считаются.
      expect(registry.changes.any((change) => change.row == 2), isFalse);

      final removedSheet = result.sheets[1];
      expect(removedSheet.sheetRemoved, isTrue);
      expect(removedSheet.statusLabel, 'лист удалён');
      expect(removedSheet.changes, hasLength(4));
      expect(removedSheet.rowsRemoved, 2);
      expect(removedSheet.removedCount, 4);
      expect(removedSheet.changes.first.kind, XlsxChangeKind.removed);
      expect(removedSheet.changes.first.before, 'X');

      final addedSheet = result.sheets[2];
      expect(addedSheet.sheetAdded, isTrue);
      expect(addedSheet.statusLabel, 'лист добавлен');
      expect(addedSheet.changes, hasLength(4));
      expect(addedSheet.rowsAdded, 2);
      expect(addedSheet.addedCount, 4);
      expect(addedSheet.changes.first.after, 'Заголовок');

      final csvRows = result.toCsvRows();
      expect(csvRows.first, <Object?>[
        'Лист',
        'Строка',
        'Колонка',
        'Тип',
        'Было',
        'Стало',
      ]);
      expect(csvRows, hasLength(16));
      expect(csvRows[1], <Object?>[
        'Реестр',
        3,
        'B',
        'изменено',
        'Товар Б',
        'Товар Б v2',
      ]);
      expect(csvRows[2], <Object?>['Реестр', 3, 'C', 'изменено', '200', '250']);
      expect(csvRows[3], <Object?>['Реестр', 4, 'C', 'удалено', '300', '']);
      expect(csvRows[4], <Object?>['Реестр', 5, 'A', 'добавлено', '', '4']);

      final summary = result.summaryRows;
      expect(summary, hasLength(5));
      expect(summary[0], <Object?>[
        'Лист',
        'Статус',
        'Добавлено',
        'Удалено',
        'Изменено',
        'Строк добавлено',
        'Строк удалено',
      ]);
      expect(summary[1], <Object?>['Реестр', 'изменён', 4, 1, 2, 1, 0]);
      expect(summary[2], <Object?>['Удалённый', 'лист удалён', 0, 4, 0, 0, 2]);
      expect(summary[3], <Object?>['Новый', 'лист добавлен', 4, 0, 0, 2, 0]);
      expect(summary[4], <Object?>['ИТОГО', '', 8, 5, 2, 3, 2]);

      final reportBytes = result.toXlsxBytes();
      final report = XlsxWorkbook.readBytes(reportBytes);
      expect(report.sheets.map((sheet) => sheet.name), <String>[
        'Изменения',
        'Сводка',
      ]);
      expect(report.sheets[0].rows, hasLength(16));
      expect(report.sheets[0].rows[0], <Object?>[
        'Лист',
        'Строка',
        'Колонка',
        'Тип',
        'Было',
        'Стало',
      ]);
      expect(report.sheets[0].rows[1][0], 'Реестр');
      expect(report.sheets[0].rows[1][1], 3);
      expect(report.sheets[0].rows[1][2], 'B');
      expect(report.sheets[1].rows, summary);

      final reportFile = File(
        '${sandbox.path}${Platform.pathSeparator}diff.xlsx',
      );
      final written = await result.writeXlsx(reportFile);
      expect(await written.exists(), isTrue);
      final reread = await XlsxWorkbook.read(reportFile);
      expect(reread.sheets[1].rows.last[0], 'ИТОГО');
    },
  );

  test('одинаковые книги не имеют изменений', () async {
    final file = await _writeXlsx(sandbox, 'same.xlsx', <XlsxSheet>[
      XlsxSheet(
        name: 'Лист',
        rows: <List<Object?>>[
          <Object?>['Колонка', 'Значение'],
          <Object?>['Ключ', 'Ёж'],
        ],
      ),
    ]);
    final result = await XlsxDiff.compare(file, file);
    expect(result.hasChanges, isFalse);
    expect(result.totalChanges, 0);
    expect(result.sheets, hasLength(1));
    expect(result.sheets.single.changes, isEmpty);
    expect(result.sheets.single.statusLabel, 'без изменений');
    expect(result.toCsvRows(), hasLength(1));
    expect(result.summaryRows, hasLength(3));
    expect(result.summaryRows.last, <Object?>['ИТОГО', '', 0, 0, 0, 0, 0]);
  });

  test('семантика типов: числа, bool, строка, null и пустая строка', () async {
    final left = await _writeXlsx(sandbox, 'types_left.xlsx', <XlsxSheet>[
      XlsxSheet(
        name: 'Типы',
        rows: <List<Object?>>[
          <Object?>['int', 'double', 'bool', 'mismatch', 'пусто', 'строка'],
          <Object?>[1, 1.0, true, true, null, '1'],
          <Object?>[2, 2.5, false, false, '', '01'],
        ],
      ),
    ]);
    final right = await _writeXlsx(sandbox, 'types_right.xlsx', <XlsxSheet>[
      XlsxSheet(
        name: 'Типы',
        rows: <List<Object?>>[
          <Object?>['int', 'double', 'bool', 'mismatch', 'пусто', 'строка'],
          <Object?>[1, 1, true, 1, '', '1'],
          <Object?>[2, 2.5, false, 'false', '01', '1'],
        ],
      ),
    ]);
    final result = await XlsxDiff.compare(left, right);
    final changes = result.sheets.single.changes;
    expect(changes, hasLength(5));
    expect(changes[0].row, 2);
    expect(changes[0].column, 4);
    expect(changes[0].kind, XlsxChangeKind.changed);
    expect(changes[0].before, true);
    expect(changes[0].after, 1);
    expect(changes[1].row, 2);
    expect(changes[1].column, 5);
    expect(changes[1].kind, XlsxChangeKind.added);
    expect(changes[1].before, isNull);
    expect(changes[1].after, '');
    expect(changes[2].row, 3);
    expect(changes[2].column, 4);
    expect(changes[2].before, false);
    expect(changes[2].after, 'false');
    expect(changes[3].row, 3);
    expect(changes[3].column, 5);
    expect(changes[3].before, '');
    expect(changes[3].after, '01');
    expect(changes[4].row, 3);
    expect(changes[4].column, 6);
    expect(changes[4].before, '01');
    expect(changes[4].after, '1');
    expect(result.sheets.single.rowsAdded, 0);
    expect(result.sheets.single.rowsRemoved, 0);
  });

  test('позиционное сравнение учитывает пропущенные строки', () async {
    final left = await _writeXlsx(sandbox, 'gaps_left.xlsx', <XlsxSheet>[
      XlsxSheet(
        name: 'Позиции',
        rows: <List<Object?>>[
          <Object?>['H'],
          <Object?>['A'],
          <Object?>[],
          <Object?>['C'],
        ],
      ),
    ]);
    final right = await _writeXlsx(sandbox, 'gaps_right.xlsx', <XlsxSheet>[
      XlsxSheet(
        name: 'Позиции',
        rows: <List<Object?>>[
          <Object?>['H'],
          <Object?>['A'],
          <Object?>['C'],
        ],
      ),
    ]);
    final result = await XlsxDiff.compare(left, right);
    final sheet = result.sheets.single;
    expect(sheet.changes, hasLength(2));
    expect(sheet.changes[0].row, 3);
    expect(sheet.changes[0].kind, XlsxChangeKind.added);
    expect(sheet.changes[0].after, 'C');
    expect(sheet.changes[1].row, 4);
    expect(sheet.changes[1].kind, XlsxChangeKind.removed);
    expect(sheet.changes[1].before, 'C');
    expect(sheet.rowsRemoved, 1);
  });

  test('ошибки чтения файлов дают SpreadsheetException', () async {
    final broken = File('${sandbox.path}${Platform.pathSeparator}broken.xlsx');
    await broken.writeAsString('не xlsx');
    final valid = await _writeXlsx(sandbox, 'valid.xlsx', <XlsxSheet>[
      XlsxSheet(
        name: 'Л',
        rows: <List<Object?>>[
          <Object?>['A'],
        ],
      ),
    ]);
    await expectLater(
      XlsxDiff.compare(broken, valid),
      throwsA(isA<SpreadsheetException>()),
    );
    await expectLater(
      XlsxDiff.compare(valid, broken),
      throwsA(isA<SpreadsheetException>()),
    );
  });
}
