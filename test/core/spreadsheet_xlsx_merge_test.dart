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
      'omniforge_xlsx_merge_test_',
    );
  });

  tearDown(() async {
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  test(
    'appendRows: объединение по заголовкам, новые колонки, кириллица и типы',
    () async {
      final baseFile = await _writeXlsx(sandbox, 'base.xlsx', <XlsxSheet>[
        XlsxSheet(
          name: 'Продажи',
          rows: <List<Object?>>[
            <Object?>['Товар', 'Сумма', 'Флаг'],
            <Object?>['Яблоко', 10, true],
            <Object?>['Груша', 20.5, false],
          ],
        ),
        XlsxSheet(
          name: 'Уникальный',
          rows: <List<Object?>>[
            <Object?>['A'],
            <Object?>['1'],
          ],
        ),
      ]);
      final secondFile = await _writeXlsx(sandbox, 'second.xlsx', <XlsxSheet>[
        XlsxSheet(
          name: 'продажи',
          rows: <List<Object?>>[
            <Object?>['Сумма', 'Товар', 'Примечание'],
            <Object?>[30, '<Слива> & "тест"', 'новинка'],
            <Object?>[null, 'Абрикос', null],
          ],
        ),
        XlsxSheet(
          name: 'Другое',
          rows: <List<Object?>>[
            <Object?>['B'],
            <Object?>['2'],
          ],
        ),
      ]);
      final thirdFile = await _writeXlsx(sandbox, 'third.xlsx', <XlsxSheet>[
        XlsxSheet(
          name: 'Продажи',
          rows: <List<Object?>>[
            <Object?>['Товар', 'Сумма', 'Флаг', 'Примечание'],
            <Object?>['Киви', 40, true, 'импорт'],
          ],
        ),
      ]);

      final outputFile = File(
        '${sandbox.path}${Platform.pathSeparator}merged.xlsx',
      );
      final result = await XlsxMerger.merge(
        inputs: <File>[secondFile, thirdFile],
        base: baseFile,
        outputFile: outputFile,
      );

      expect(result.strategy, XlsxMergeStrategy.appendRows);
      expect(result.sourceSheets, 5);
      expect(result.mergedSheetCount, 3);
      expect(result.warnings, isEmpty);
      expect(result.outputFile?.path, outputFile.path);
      expect(await outputFile.exists(), isTrue);
      expect(result.sheets.map((sheet) => sheet.name), <String>[
        'Продажи',
        'Уникальный',
        'Другое',
      ]);

      final sales = result.sheets[0];
      expect(sales.rows, <List<Object?>>[
        <Object?>['Товар', 'Сумма', 'Флаг', 'Примечание'],
        <Object?>['Яблоко', 10, true],
        <Object?>['Груша', 20.5, false],
        <Object?>['<Слива> & "тест"', 30, null, 'новинка'],
        <Object?>['Абрикос'],
        <Object?>['Киви', 40, true, 'импорт'],
      ]);
      expect(sales.rows[1][1], isA<int>());
      expect(sales.rows[2][1], isA<double>());
      expect(sales.rows[1][2], isA<bool>());
      expect(sales.rows[3][1], 30);
      expect(result.sheets[1].rows, <List<Object?>>[
        <Object?>['A'],
        <Object?>['1'],
      ]);
      expect(result.sheets[2].rows, <List<Object?>>[
        <Object?>['B'],
        <Object?>['2'],
      ]);
      expect(result.rowCount, 10);

      final bytes = result.toXlsxBytes();
      final reread = XlsxWorkbook.readBytes(bytes);
      expect(reread.sheets.map((sheet) => sheet.name), <String>[
        'Продажи',
        'Уникальный',
        'Другое',
      ]);
      expect(reread.sheets[0].rows, sales.rows);

      final fromFile = await XlsxWorkbook.read(outputFile);
      expect(fromFile.sheets[0].rows, sales.rows);
      expect(fromFile.sheets[2].rows, result.sheets[2].rows);
    },
  );

  test(
    'appendRows: позиционный fallback при повторяющихся заголовках',
    () async {
      final baseFile = await _writeXlsx(sandbox, 'dup_base.xlsx', <XlsxSheet>[
        XlsxSheet(
          name: 'Дубли',
          rows: <List<Object?>>[
            <Object?>['A', 'B'],
            <Object?>['x', 1],
          ],
        ),
      ]);
      final secondFile = await _writeXlsx(
        sandbox,
        'dup_second.xlsx',
        <XlsxSheet>[
          XlsxSheet(
            name: 'Дубли',
            rows: <List<Object?>>[
              <Object?>['A', 'A'],
              <Object?>['y', 2],
            ],
          ),
        ],
      );
      final result = await XlsxMerger.merge(
        inputs: <File>[secondFile],
        base: baseFile,
      );
      expect(result.sheets.single.rows, <List<Object?>>[
        <Object?>['A', 'B'],
        <Object?>['x', 1],
        <Object?>['y', 2],
      ]);
      expect(result.warnings, hasLength(1));
      expect(result.warnings.single, contains('позиционно'));
      expect(result.warnings.single, contains('Дубли'));
    },
  );

  test('separateSheets: совпадающие имена получают уникальные листы', () async {
    final baseFile = await _writeXlsx(sandbox, 'sep_base.xlsx', <XlsxSheet>[
      XlsxSheet(
        name: 'Отчёт',
        rows: <List<Object?>>[
          <Object?>['A'],
          <Object?>['1'],
        ],
      ),
    ]);
    final secondFile = await _writeXlsx(sandbox, 'sep_second.xlsx', <XlsxSheet>[
      XlsxSheet(
        name: 'отчёт',
        rows: <List<Object?>>[
          <Object?>['B'],
          <Object?>['2'],
        ],
      ),
    ]);
    final thirdFile = await _writeXlsx(sandbox, 'sep_third.xlsx', <XlsxSheet>[
      XlsxSheet(
        name: 'Отчёт',
        rows: <List<Object?>>[
          <Object?>['C'],
          <Object?>['3'],
        ],
      ),
    ]);
    final result = await XlsxMerger.merge(
      inputs: <File>[secondFile, thirdFile],
      base: baseFile,
      strategy: XlsxMergeStrategy.separateSheets,
    );
    expect(result.sheets.map((sheet) => sheet.name), <String>[
      'Отчёт',
      'отчёт_2',
      'Отчёт_3',
    ]);
    expect(result.sheets[0].rows, <List<Object?>>[
      <Object?>['A'],
      <Object?>['1'],
    ]);
    expect(result.sheets[1].rows, <List<Object?>>[
      <Object?>['B'],
      <Object?>['2'],
    ]);
    expect(result.sheets[2].rows, <List<Object?>>[
      <Object?>['C'],
      <Object?>['3'],
    ]);
    expect(result.sourceSheets, 3);
    expect(result.warnings, isEmpty);
  });

  test('separateSheets: длина имени листа не превышает 31 символ', () async {
    final longName = 'A' * 31;
    final baseFile = await _writeXlsx(sandbox, 'long_base.xlsx', <XlsxSheet>[
      XlsxSheet(
        name: longName,
        rows: <List<Object?>>[
          <Object?>['one'],
        ],
      ),
    ]);
    final secondFile = await _writeXlsx(
      sandbox,
      'long_second.xlsx',
      <XlsxSheet>[
        XlsxSheet(
          name: longName,
          rows: <List<Object?>>[
            <Object?>['two'],
          ],
        ),
      ],
    );
    final result = await XlsxMerger.merge(
      inputs: <File>[secondFile],
      base: baseFile,
      strategy: XlsxMergeStrategy.separateSheets,
    );
    expect(result.sheets, hasLength(2));
    expect(result.sheets[0].name, longName);
    expect(result.sheets[1].name, '${'A' * 29}_2');
    expect(result.sheets[1].name.runes.length, 31);
  });

  test(
    'replace: содержимое листа заменяется, имя и порядок сохраняются',
    () async {
      final baseFile = await _writeXlsx(sandbox, 'rep_base.xlsx', <XlsxSheet>[
        XlsxSheet(
          name: 'Лист',
          rows: <List<Object?>>[
            <Object?>['A'],
            <Object?>['1'],
          ],
        ),
        XlsxSheet(
          name: 'Ещё',
          rows: <List<Object?>>[
            <Object?>['E'],
            <Object?>['e'],
          ],
        ),
      ]);
      final secondFile = await _writeXlsx(
        sandbox,
        'rep_second.xlsx',
        <XlsxSheet>[
          XlsxSheet(
            name: 'лист',
            rows: <List<Object?>>[
              <Object?>['B'],
              <Object?>['2'],
            ],
          ),
          XlsxSheet(
            name: 'Ещё',
            rows: <List<Object?>>[
              <Object?>['F'],
              <Object?>['f'],
            ],
          ),
          XlsxSheet(
            name: 'Новый',
            rows: <List<Object?>>[
              <Object?>['N'],
            ],
          ),
        ],
      );
      final result = await XlsxMerger.merge(
        inputs: <File>[secondFile],
        base: baseFile,
        strategy: XlsxMergeStrategy.replace,
      );
      expect(result.sheets.map((sheet) => sheet.name), <String>[
        'Лист',
        'Ещё',
        'Новый',
      ]);
      expect(result.sheets[0].rows, <List<Object?>>[
        <Object?>['B'],
        <Object?>['2'],
      ]);
      expect(result.sheets[1].rows, <List<Object?>>[
        <Object?>['F'],
        <Object?>['f'],
      ]);
      expect(result.sheets[2].rows, <List<Object?>>[
        <Object?>['N'],
      ]);
      expect(result.warnings, isEmpty);
    },
  );

  test('конфликты типов в колонке не ломают объединение', () async {
    final baseFile = await _writeXlsx(sandbox, 'mix_base.xlsx', <XlsxSheet>[
      XlsxSheet(
        name: 'Конфликт',
        rows: <List<Object?>>[
          <Object?>['V'],
          <Object?>[1],
        ],
      ),
    ]);
    final secondFile = await _writeXlsx(sandbox, 'mix_second.xlsx', <XlsxSheet>[
      XlsxSheet(
        name: 'Конфликт',
        rows: <List<Object?>>[
          <Object?>['V'],
          <Object?>['текст'],
          <Object?>[true],
          <Object?>[2.5],
        ],
      ),
    ]);
    final result = await XlsxMerger.merge(
      inputs: <File>[secondFile],
      base: baseFile,
    );
    expect(result.sheets.single.rows, <List<Object?>>[
      <Object?>['V'],
      <Object?>[1],
      <Object?>['текст'],
      <Object?>[true],
      <Object?>[2.5],
    ]);
    expect(result.sheets.single.rows[1][0], isA<int>());
    expect(result.sheets.single.rows[2][0], isA<String>());
    expect(result.sheets.single.rows[3][0], isA<bool>());
    expect(result.sheets.single.rows[4][0], isA<double>());
    expect(result.warnings, isEmpty);
  });

  test('ошибки: пустой список книг и повреждённый файл', () async {
    await expectLater(
      XlsxMerger.merge(inputs: const <File>[]),
      throwsA(isA<SpreadsheetException>()),
    );
    final broken = File('${sandbox.path}${Platform.pathSeparator}broken.xlsx');
    await broken.writeAsString('не xlsx');
    await expectLater(
      XlsxMerger.merge(inputs: <File>[broken]),
      throwsA(isA<SpreadsheetException>()),
    );
  });
}
