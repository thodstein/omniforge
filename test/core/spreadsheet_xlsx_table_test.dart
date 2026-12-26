import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/ocr/xlsx_writer.dart';
import 'package:omniforge/core/spreadsheet/xlsx_table.dart';

Uint8List _buildZip(Map<String, String> parts) {
  final archive = Archive();
  for (final entry in parts.entries) {
    archive.add(ArchiveFile.string(entry.key, entry.value));
  }
  return ZipEncoder().encodeBytes(archive);
}

Map<String, String> _baseWorkbookParts({
  required String sheetsXml,
  required String workbookRels,
  String? sharedStrings,
  Map<String, String> extra = const <String, String>{},
}) {
  final parts = <String, String>{
    '[Content_Types].xml':
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/></Types>',
    '_rels/.rels':
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>'
        '</Relationships>',
    'xl/workbook.xml':
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        '<sheets>$sheetsXml</sheets></workbook>',
    'xl/_rels/workbook.xml.rels':
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        '$workbookRels</Relationships>',
  };
  if (sharedStrings != null) {
    parts['xl/sharedStrings.xml'] = sharedStrings;
  }
  parts.addAll(extra);
  return parts;
}

void main() {
  group('XlsxWorkbook roundtrip через XlsxWriter', () {
    test(
      'несколько листов, кириллица, числа, bool, null, пустая строка',
      () async {
        final sandbox = await Directory.systemTemp.createTemp(
          'omniforge_xlsx_table_',
        );
        addTearDown(() async {
          if (await sandbox.exists()) await sandbox.delete(recursive: true);
        });

        final bytes = XlsxWriter.write(
          sheets: <XlsxSheet>[
            XlsxSheet(
              name: 'Отчёт: 2026/07',
              rows: <List<Object?>>[
                <Object?>['Товар', 'Сумма', 'Флаг', 'Пусто', 'Пробел'],
                <Object?>[
                  '<Бумага> & "кавычки" \'апостроф\'',
                  1250,
                  true,
                  null,
                  '  край  ',
                ],
                <Object?>['=SUM(A1:A2)', 2.5, false, '', 'Строка 1\nСтрока 2'],
                <Object?>[null, -17],
              ],
            ),
            XlsxSheet(
              name: 'Данные',
              rows: <List<Object?>>[
                <Object?>['Ключ', 'Значение'],
                <Object?>['Ёлка', 0.1],
                <Object?>['Флаг', false],
              ],
            ),
          ],
        );
        final file = File(
          '${sandbox.path}${Platform.pathSeparator}report.xlsx',
        );
        await file.writeAsBytes(bytes);

        final workbook = await XlsxWorkbook.read(file);
        final fromBytes = XlsxWorkbook.readBytes(bytes);
        expect(workbook.sheets, hasLength(2));
        expect(fromBytes.sheets, hasLength(2));
        expect(workbook.sheets[0].name, 'Отчёт_ 2026_07');
        expect(workbook.sheets[1].name, 'Данные');

        final rows = workbook.sheets[0].rows;
        expect(rows, hasLength(4));
        expect(rows[0], <Object?>['Товар', 'Сумма', 'Флаг', 'Пусто', 'Пробел']);
        expect(rows[1], <Object?>[
          '<Бумага> & "кавычки" \'апостроф\'',
          1250,
          true,
          null,
          '  край  ',
        ]);
        expect(rows[1][1], isA<int>());
        expect(rows[1][2], isA<bool>());
        expect(rows[2], <Object?>[
          '=SUM(A1:A2)',
          2.5,
          false,
          '',
          'Строка 1\nСтрока 2',
        ]);
        expect(rows[2][1], isA<double>());
        expect(rows[3], <Object?>[null, -17]);
        expect(rows[3][0], isNull);

        final dataRows = workbook.sheets[1].rows;
        expect(dataRows[1], <Object?>['Ёлка', 0.1]);
        expect(dataRows[2], <Object?>['Флаг', false]);
        expect(workbook.sheetByName('Данные'), isNotNull);
        expect(workbook.sheetByName('данные'), isNull);
      },
    );
  });

  group('XlsxWorkbook разбор OOXML', () {
    test('sharedStrings с rich text, формулы, типы, пропуски, абсолютный Target', () {
      final sharedStrings =
          '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
          '<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="3" uniqueCount="3">'
          '<si><t>Привет</t></si>'
          '<si><r><t>Мир </t></r><r><rPr><b/></rPr><t>жирный</t></r>'
          '<rPh sb="0" eb="1"><t>phonetic</t></rPh></si>'
          '<si><t xml:space="preserve">  пробелы  </t></si>'
          '</sst>';
      final sheet1 =
          '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
          '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
          '<sheetData>'
          '<row r="1">'
          '<c r="A1" t="s"><v>0</v></c>'
          '<c r="B1" t="s"><v>1</v></c>'
          '<c r="D1"><f>SUM(1,2)</f><v>3</v></c>'
          '</row>'
          '<row r="2">'
          '<c r="A2" t="str"><f>CONCAT("a","b")</f><v>ab</v></c>'
          '<c r="B2" t="b"><v>1</v></c>'
          '<c r="C2" t="e"><v>#DIV/0!</v></c>'
          '<c r="D2" t="d"><v>2026-01-02T03:04:05Z</v></c>'
          '</row>'
          '<row r="4">'
          '<c t="inlineStr"><is><r><t>Без </t></r><r><t>ссылки</t></r></is></c>'
          '<c t="b"><v>0</v></c>'
          '<c t="n"><v>2</v></c>'
          '<c t="inlineStr"><is><r><t>Rich</t></r><r><t> Text</t></r></is></c>'
          '</row>'
          '<row r="5"/>'
          '</sheetData></worksheet>';
      final sheet2 =
          '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
          '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
          '<sheetData><row r="1">'
          '<c r="A1" t="s"><v>2</v></c>'
          '<c r="B1"><v>1.5</v></c>'
          '</row></sheetData></worksheet>';
      final bytes = _buildZip(
        _baseWorkbookParts(
          sheetsXml:
              '<sheet name="Данные" sheetId="1" r:id="rId1"/>'
              '<sheet name="Второй" sheetId="2" r:id="rId2"/>',
          workbookRels:
              '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>'
              '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="/xl/worksheets/sheet2.xml"/>',
          sharedStrings: sharedStrings,
          extra: <String, String>{
            'xl/worksheets/sheet1.xml': sheet1,
            'xl/worksheets/sheet2.xml': sheet2,
          },
        ),
      );

      final workbook = XlsxWorkbook.readBytes(bytes);
      expect(workbook.sheets.map((sheet) => sheet.name), <String>[
        'Данные',
        'Второй',
      ]);
      final rows = workbook.sheets[0].rows;
      expect(rows, hasLength(4));
      expect(rows[0], <Object?>['Привет', 'Мир жирный', null, 3]);
      expect(rows[0][3], isA<int>());
      expect(rows[1], <Object?>['ab', true, '#DIV/0!', '2026-01-02T03:04:05Z']);
      expect(rows[1][1], isA<bool>());
      expect(rows[2], isEmpty);
      expect(rows[3], <Object?>['Без ссылки', false, 2, 'Rich Text']);
      expect(rows[3][3], isA<String>());

      expect(workbook.sheets[1].rows, <List<Object?>>[
        <Object?>['  пробелы  ', 1.5],
      ]);
      expect(workbook.sheets[1].rows[0][1], isA<double>());
    });

    test('отсутствие dimension и необязательного sharedStrings допустимо', () {
      final bytes = _buildZip(
        _baseWorkbookParts(
          sheetsXml: '<sheet name="Лист1" sheetId="1" r:id="rId1"/>',
          workbookRels: '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>',
          extra: <String, String>{
            'xl/worksheets/sheet1.xml':
                '<worksheet><sheetData><row><c><v>7</v></c>'
                '<c t="inlineStr"><is><t>ок</t></is></c></row></sheetData></worksheet>',
          },
        ),
      );
      final workbook = XlsxWorkbook.readBytes(bytes);
      expect(workbook.sheets.single.rows, <List<Object?>>[
        <Object?>[7, 'ок'],
      ]);
    });
  });

  group('XlsxWorkbook ошибки', () {
    test('не ZIP и отсутствующий файл дают SpreadsheetException', () async {
      expect(
        () => XlsxWorkbook.readBytes(utf8.encode('это не zip')),
        throwsA(isA<SpreadsheetException>()),
      );
      final missing = File(
        '${Directory.systemTemp.path}${Platform.pathSeparator}'
        'omniforge_no_such_xlsx_${DateTime.now().microsecondsSinceEpoch}.xlsx',
      );
      await expectLater(
        XlsxWorkbook.read(missing),
        throwsA(isA<SpreadsheetException>()),
      );
    });

    test('отсутствует xl/workbook.xml', () {
      final bytes = _buildZip(<String, String>{
        '[Content_Types].xml': '<Types/>',
      });
      expect(
        () => XlsxWorkbook.readBytes(bytes),
        throwsA(
          isA<SpreadsheetException>().having(
            (error) => error.message,
            'message',
            contains('workbook.xml'),
          ),
        ),
      );
    });

    test('некорректный индекс sharedStrings и тип ячейки', () {
      final badShared = _buildZip(
        _baseWorkbookParts(
          sheetsXml: '<sheet name="Л" sheetId="1" r:id="rId1"/>',
          workbookRels: '<Relationship Id="rId1" Type="x" Target="worksheets/sheet1.xml"/>',
          sharedStrings: '<sst><si><t>один</t></si></sst>',
          extra: <String, String>{
            'xl/worksheets/sheet1.xml':
                '<worksheet><sheetData><row r="1">'
                '<c r="A1" t="s"><v>5</v></c>'
                '</row></sheetData></worksheet>',
          },
        ),
      );
      expect(
        () => XlsxWorkbook.readBytes(badShared),
        throwsA(
          isA<SpreadsheetException>().having(
            (error) => error.message,
            'message',
            contains('sharedStrings'),
          ),
        ),
      );

      final badType = _buildZip(
        _baseWorkbookParts(
          sheetsXml: '<sheet name="Л" sheetId="1" r:id="rId1"/>',
          workbookRels: '<Relationship Id="rId1" Type="x" Target="worksheets/sheet1.xml"/>',
          extra: <String, String>{
            'xl/worksheets/sheet1.xml':
                '<worksheet><sheetData><row r="1">'
                '<c r="A1" t="неизвестный"><v>1</v></c>'
                '</row></sheetData></worksheet>',
          },
        ),
      );
      expect(
        () => XlsxWorkbook.readBytes(badType),
        throwsA(isA<SpreadsheetException>()),
      );
    });

    test('некорректное число, bool, XML и отсутствующая часть листа', () {
      final badNumber = _buildZip(
        _baseWorkbookParts(
          sheetsXml: '<sheet name="Л" sheetId="1" r:id="rId1"/>',
          workbookRels: '<Relationship Id="rId1" Type="x" Target="worksheets/sheet1.xml"/>',
          extra: <String, String>{
            'xl/worksheets/sheet1.xml':
                '<worksheet><sheetData><row r="1">'
                '<c r="A1"><v>12abc</v></c>'
                '</row></sheetData></worksheet>',
          },
        ),
      );
      expect(
        () => XlsxWorkbook.readBytes(badNumber),
        throwsA(isA<SpreadsheetException>()),
      );

      final badBool = _buildZip(
        _baseWorkbookParts(
          sheetsXml: '<sheet name="Л" sheetId="1" r:id="rId1"/>',
          workbookRels: '<Relationship Id="rId1" Type="x" Target="worksheets/sheet1.xml"/>',
          extra: <String, String>{
            'xl/worksheets/sheet1.xml':
                '<worksheet><sheetData><row r="1">'
                '<c r="A1" t="b"><v>может быть</v></c>'
                '</row></sheetData></worksheet>',
          },
        ),
      );
      expect(
        () => XlsxWorkbook.readBytes(badBool),
        throwsA(isA<SpreadsheetException>()),
      );

      final badXml = _buildZip(
        _baseWorkbookParts(
          sheetsXml: '<sheet name="Л" sheetId="1" r:id="rId1"/>',
          workbookRels: '<Relationship Id="rId1" Type="x" Target="worksheets/sheet1.xml"/>',
          extra: <String, String>{
            'xl/worksheets/sheet1.xml': '<worksheet><sheetData>',
          },
        ),
      );
      expect(
        () => XlsxWorkbook.readBytes(badXml),
        throwsA(isA<SpreadsheetException>()),
      );

      final missingSheet = _buildZip(
        _baseWorkbookParts(
          sheetsXml: '<sheet name="Л" sheetId="1" r:id="rId1"/>',
          workbookRels: '<Relationship Id="rId1" Type="x" Target="worksheets/sheet1.xml"/>',
        ),
      );
      expect(
        () => XlsxWorkbook.readBytes(missingSheet),
        throwsA(isA<SpreadsheetException>()),
      );
    });
  });

  group('Вспомогательные функции таблиц', () {
    test('сравнение значений с учётом типов', () {
      expect(xlsxCellValuesEqual(null, null), isTrue);
      expect(xlsxCellValuesEqual(null, ''), isFalse);
      expect(xlsxCellValuesEqual(1, 1.0), isTrue);
      expect(xlsxCellValuesEqual(1, '1'), isFalse);
      expect(xlsxCellValuesEqual(true, 1), isFalse);
      expect(xlsxCellValuesEqual(true, true), isTrue);
      expect(xlsxCellValuesEqual(false, 0), isFalse);
      expect(xlsxCellValuesEqual('Ёж', 'Ёж'), isTrue);
      expect(xlsxCellValuesEqual('Ёж', 'еж'), isFalse);
      expect(xlsxCellValuesEqual(double.nan, double.nan), isTrue);
    });

    test('форматирование значений', () {
      expect(formatXlsxCellValue(null), '');
      expect(formatXlsxCellValue(null, nullText: '—'), '—');
      expect(formatXlsxCellValue('текст'), 'текст');
      expect(formatXlsxCellValue(true), 'true');
      expect(formatXlsxCellValue(false), 'false');
      expect(formatXlsxCellValue(42), '42');
      expect(formatXlsxCellValue(2.0), '2');
      expect(formatXlsxCellValue(2.5), '2.5');
      expect(formatXlsxCellValue(-0.0), '0');
    });

    test('имена колонок и нормализация строк', () {
      expect(xlsxColumnName(0), 'A');
      expect(xlsxColumnName(25), 'Z');
      expect(xlsxColumnName(26), 'AA');
      expect(xlsxColumnName(701), 'ZZ');
      expect(xlsxColumnName(702), 'AAA');
      expect(() => xlsxColumnName(-1), throwsArgumentError);
      expect(
        normalizeXlsxRows(<List<Object?>>[
          <Object?>[1, null, null],
          <Object?>[],
          <Object?>[null],
        ]),
        <List<Object?>>[
          <Object?>[1],
        ],
      );
    });
  });
}
