import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/data/structured_data.dart';
import 'package:omniforge/core/ocr/xlsx_writer.dart';

List<int> _makeZip(Map<String, String> parts) {
  final archive = Archive();
  for (final entry in parts.entries) {
    archive.add(ArchiveFile.string(entry.key, entry.value));
  }
  return ZipEncoder().encodeBytes(archive);
}

Map<String, String> _manualXlsxParts({String? sheet1Override}) {
  return <String, String>{
    'xl/workbook.xml':
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        '<sheets>'
        '<sheet name="Данные" sheetId="1" r:id="rId1"/>'
        '<sheet name="Второй" sheetId="2" r:id="rId2"/>'
        '</sheets></workbook>',
    'xl/_rels/workbook.xml.rels':
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>'
        '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="/xl/worksheets/sheet2.xml"/>'
        '</Relationships>',
    'xl/sharedStrings.xml':
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="3" uniqueCount="3">'
        '<si><t>Привет, </t></si>'
        '<si><r><t>Жир</t></r><r><rPr><b/></rPr><t>ный</t></r><rPh><t>phone</t></rPh></si>'
        '<si><t xml:space="preserve"> пробел </t></si>'
        '</sst>',
    'xl/worksheets/sheet1.xml':
        sheet1Override ??
        '<?xml version="1.0" encoding="UTF-8"?>'
            '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
            '<sheetData>'
            '<row r="1">'
            '<c r="A1" t="s"><v>0</v></c>'
            '<c r="B1" t="s"><v>1</v></c>'
            '<c r="C1" t="s"><v>2</v></c>'
            '<c r="D1"><v>42</v></c>'
            '<c r="E1"><v>-3.5</v></c>'
            '<c r="F1" t="b"><v>1</v></c>'
            '<c r="G1" t="b"><v>0</v></c>'
            '<c r="H1" t="e"><v>#DIV/0!</v></c>'
            '<c r="I1" t="d"><v>2026-12-27T10:00:00</v></c>'
            '<c r="J1" t="str"><f>CONCAT("a","b")</f><v>ab</v></c>'
            '<c r="K1" t="inlineStr"><is><r><t>Инлайн </t></r><r><t>строка</t></r></is></c>'
            '<c r="L1"><f>SUM(D1:E1)</f><v>38.5</v></c>'
            '<c r="M1"/>'
            '</row>'
            '<row r="3"><c r="B3" t="inlineStr"><is><t>разреженная</t></is></c></row>'
            '</sheetData></worksheet>',
    'xl/worksheets/sheet2.xml':
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
        '<sheetData><row r="1"><c r="A1" t="inlineStr"><is><t>Второй лист</t></is></c></row></sheetData>'
        '</worksheet>',
  };
}

void main() {
  group('XlsxReader: OOXML без зависимостей от Excel', () {
    test('чтение XlsxWriter: типы, пустые клетки, строки и листы', () {
      final bytes = XlsxWriter.write(
        sheets: <XlsxSheet>[
          XlsxSheet(
            name: 'Данные: 2026/отчёт',
            rows: <List<Object?>>[
              <Object?>['Имя', 'Число', 'Дробь', 'Флаг', 'Пусто'],
              <Object?>['Иван', 1250, 2.5, true, null],
              <Object?>['<Бумага> & "кавычки"', -7, 3.0, false, ''],
              <Object?>[],
              <Object?>['строка\nс переводом', 0, 0.25, true, '  край  '],
            ],
          ),
          XlsxSheet(
            name: 'Второй',
            rows: <List<Object?>>[
              <Object?>['x'],
            ],
          ),
        ],
      );
      final document = XlsxReader.read(bytes);
      expect(document.sheets.map((sheet) => sheet.name), <String>[
        'Данные_ 2026_отчёт',
        'Второй',
      ]);
      final rows = document.sheets.first.rows;
      expect(rows, <List<Object?>>[
        <Object?>['Имя', 'Число', 'Дробь', 'Флаг', 'Пусто'],
        <Object?>['Иван', 1250, 2.5, true],
        <Object?>['<Бумага> & "кавычки"', -7, 3.0, false, ''],
        <Object?>[],
        <Object?>['строка\nс переводом', 0, 0.25, true, '  край  '],
      ]);
      expect(rows[1][1], isA<int>());
      expect(rows[1][2], isA<double>());
      expect(rows[1][3], isA<bool>());
      expect(rows[2][2], isA<double>());
      expect(rows[4][2], isA<double>());
      expect(document.findSheet('данные_ 2026_отчёт'), isNotNull);
      expect(document.findSheet('нет такого'), isNull);
      expect(document.sheets[1].rows, <List<Object?>>[
        <Object?>['x'],
      ]);
    });

    test(
      'sharedStrings, rich text, формулы, ошибки, даты, разреженные клетки',
      () {
        final bytes = _makeZip(_manualXlsxParts());
        final document = XlsxReader.read(bytes);
        expect(document.sheets.map((s) => s.name), <String>[
          'Данные',
          'Второй',
        ]);
        final rows = document.sheets.first.rows;
        expect(rows.length, 3);
        expect(rows[0], <Object?>[
          'Привет, ',
          'Жирный',
          ' пробел ',
          42,
          -3.5,
          true,
          false,
          '#DIV/0!',
          '2026-12-27T10:00:00',
          'ab',
          'Инлайн строка',
          38.5,
        ]);
        expect(rows[0][3], isA<int>());
        expect(rows[0][4], isA<double>());
        expect(rows[0][11], isA<double>());
        expect(rows[1], isEmpty);
        expect(rows[2], <Object?>[null, 'разреженная']);
        expect(document.sheets[1].rows, <List<Object?>>[
          <Object?>['Второй лист'],
        ]);
        expect(document.findSheet('Третий'), isNull);
        expect(document.findSheet('второй'), isNotNull);

        // Выбор листа и allSheets через StructuredDataCodec.decode.
        final first = StructuredDataCodec.decode(bytes, StructuredFormat.xlsx);
        expect(first, equals(rows));
        expect(
          StructuredDataCodec.decode(
            bytes,
            StructuredFormat.xlsx,
            sheetName: 'второй',
          ),
          <List<Object?>>[
            <Object?>['Второй лист'],
          ],
        );
        final all = StructuredDataCodec.decode(
          bytes,
          StructuredFormat.xlsx,
          allSheets: true,
        ) as Map<String, Object?>;
        expect(all.keys.toList(), <String>['Данные', 'Второй']);
        expect(all['Второй'], <List<Object?>>[
          <Object?>['Второй лист'],
        ]);
        expect(
          () => StructuredDataCodec.decode(
            bytes,
            StructuredFormat.xlsx,
            sheetName: 'Отсутствует',
          ),
          throwsA(isA<StructuredDataException>()),
        );
      },
    );

    test(
      'ошибки: пустой/битый ZIP, нет workbook, битый XML, чужая shared string',
      () {
        expect(
          () => XlsxReader.read(const <int>[]),
          throwsA(isA<StructuredDataException>()),
        );
        expect(
          () => XlsxReader.read(<int>[1, 2, 3, 4, 5, 6, 7, 8]),
          throwsA(isA<StructuredDataException>()),
        );
        final noWorkbook = _makeZip(<String, String>{
          'xl/worksheets/sheet1.xml': '<worksheet/>',
        });
        expect(
          () => XlsxReader.read(noWorkbook),
          throwsA(isA<StructuredDataException>()),
        );
        final brokenXml = _makeZip(<String, String>{
          'xl/workbook.xml': '<workbook><sheets>',
        });
        expect(
          () => XlsxReader.read(brokenXml),
          throwsA(isA<StructuredDataException>()),
        );
        final badShared = _makeZip(<String, String>{
          'xl/workbook.xml':
              '<workbook xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
              '<sheets><sheet name="A" sheetId="1" r:id="rId1"/></sheets></workbook>',
          'xl/_rels/workbook.xml.rels': '<Relationships><Relationship Id="rId1" Target="worksheets/sheet1.xml"/></Relationships>',
          'xl/worksheets/sheet1.xml':
              '<worksheet><sheetData><row r="1">'
              '<c r="A1" t="s"><v>5</v></c>'
              '</row></sheetData></worksheet>',
        });
        expect(
          () => XlsxReader.read(badShared),
          throwsA(isA<StructuredDataException>()),
        );
        final malformedSheet = _makeZip(
          _manualXlsxParts(sheet1Override: '<worksheet><sheetData>'),
        );
        expect(
          () => XlsxReader.read(malformedSheet),
          throwsA(isA<StructuredDataException>()),
        );
        final noSheetPart = _makeZip(<String, String>{
          'xl/workbook.xml':
              '<workbook xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
              '<sheets><sheet name="A" sheetId="1" r:id="rId1"/></sheets></workbook>',
        });
        expect(
          () => XlsxReader.read(noSheetPart),
          throwsA(isA<StructuredDataException>()),
        );
      },
    );

    test('несколько листов XlsxWriter: имена и значения после санитизации', () {
      final bytes = XlsxWriter.write(
        sheets: <XlsxSheet>[
          XlsxSheet(
            name: 'Отчёт: 2026/07 [итог]',
            rows: <List<Object?>>[
              <Object?>['Товар', 'Сумма'],
              <Object?>['Бумага', 1250],
            ],
          ),
          XlsxSheet(
            name: 'Отчёт: 2026/07 [итог]',
            rows: <List<Object?>>[
              <Object?>['дубль'],
            ],
          ),
          XlsxSheet(
            name: '',
            rows: <List<Object?>>[
              <Object?>[1, 2, 3],
            ],
          ),
        ],
      );
      final document = XlsxReader.read(bytes);
      expect(document.sheets.length, 3);
      expect(document.sheets[0].name, 'Отчёт_ 2026_07 _итог_');
      expect(document.sheets[1].name, contains('(2)'));
      expect(document.sheets[2].name, 'Sheet3');
      expect(document.sheets[0].rows, <List<Object?>>[
        <Object?>['Товар', 'Сумма'],
        <Object?>['Бумага', 1250],
      ]);
      expect(document.sheets[2].rows, <List<Object?>>[
        <Object?>[1, 2, 3],
      ]);
    });
  });

  group('XLSX ↔ JSON/CSV/TSV и многолистовые книги', () {
    test('JSON → XLSX → JSON сохраняет типы, кириллицу и null', () {
      final data = <Object?>[
        <String, Object?>{
          'Имя': 'Иван',
          'Возраст': 30,
          'Пусто': null,
          'Оценка': 4.5,
          'Активен': true,
          'Заметка': 'строка с "кавычками" и\nпереводом',
          'Код': '007',
        },
        <String, Object?>{
          'Имя': 'Пётр',
          'Возраст': 25,
          'Пусто': null,
          'Оценка': 3.0,
          'Активен': false,
          'Заметка': '<xml> & "text"',
          'Код': 'A-42',
        },
      ];
      final xlsxBytes = StructuredDataConverter.convert(
        bytes: utf8.encode(jsonEncode(data)),
        from: StructuredFormat.json,
        to: StructuredFormat.xlsx,
      );
      expect(xlsxBytes.sublist(0, 2), <int>[0x50, 0x4B]);

      final backBytes = StructuredDataConverter.convert(
        bytes: xlsxBytes,
        from: StructuredFormat.xlsx,
        to: StructuredFormat.json,
      );
      final back = jsonDecode(utf8.decode(backBytes)) as List<Object?>;
      expect(back, equals(data));
      final first = back[0]! as Map<String, Object?>;
      expect(first['Возраст'], isA<int>());
      expect(first['Оценка'], isA<double>());
      expect(first['Активен'], isA<bool>());
      expect(first['Пусто'], isNull);
      expect((back[1]! as Map<String, Object?>)['Оценка'], isA<double>());
    });

    test('CSV → XLSX → JSON: строки остаются строками без inferTypes', () {
      final csvBytes = utf8.encode('name,value,tag\nТест,42,007\n');
      final xlsx = StructuredDataConverter.convert(
        bytes: csvBytes,
        from: StructuredFormat.csv,
        to: StructuredFormat.xlsx,
      );
      final jsonBytes = StructuredDataConverter.convert(
        bytes: xlsx,
        from: StructuredFormat.xlsx,
        to: StructuredFormat.json,
      );
      expect(jsonDecode(utf8.decode(jsonBytes)), <Object?>[
        <String, Object?>{'name': 'Тест', 'value': '42', 'tag': '007'},
      ]);

      final xlsxTyped = StructuredDataConverter.convert(
        bytes: csvBytes,
        from: StructuredFormat.csv,
        to: StructuredFormat.xlsx,
        inferTypes: true,
      );
      final typedJson = StructuredDataConverter.convert(
        bytes: xlsxTyped,
        from: StructuredFormat.xlsx,
        to: StructuredFormat.json,
      );
      final typed = jsonDecode(utf8.decode(typedJson)) as List<Object?>;
      expect(typed, <Object?>[
        <String, Object?>{'name': 'Тест', 'value': 42, 'tag': '007'},
      ]);
      expect((typed[0]! as Map<String, Object?>)['value'], isA<int>());
    });

    test('XLSX → CSV/TSV: числа и bool в текст, null в пустую клетку', () {
      final xlsx = StructuredDataCodec.encode(<Object?>[
        <Object?>['a', 'b', 'c'],
        <Object?>[1, 'два', true],
        <Object?>[2.5, null, false],
      ], StructuredFormat.xlsx);
      final csvBytes = StructuredDataConverter.convert(
        bytes: xlsx,
        from: StructuredFormat.xlsx,
        to: StructuredFormat.csv,
      );
      expect(csvBytes.sublist(0, 3), <int>[0xEF, 0xBB, 0xBF]);
      expect(
        utf8.decode(csvBytes.sublist(3)),
        'a,b,c\r\n1,два,true\r\n2.5,,false\r\n',
      );
      final tsvBytes = StructuredDataConverter.convert(
        bytes: xlsx,
        from: StructuredFormat.xlsx,
        to: StructuredFormat.tsv,
        bom: false,
      );
      expect(
        utf8.decode(tsvBytes),
        'a\tb\tc\r\n1\tдва\ttrue\r\n2.5\t\tfalse\r\n',
      );
    });

    test('многолистовой словарь: XLSX → XLSX/JSON → XLSX', () {
      final multi = <String, Object?>{
        'Первый': <Object?>[
          <String, Object?>{'a': 1, 'b': 'x'},
          <String, Object?>{'a': 2, 'b': 'y'},
        ],
        'Второй': <Object?>[
          <Object?>['h1', 'h2'],
          <Object?>[true, 2.5],
        ],
      };
      final multiBytes = StructuredDataCodec.encode(
        multi,
        StructuredFormat.xlsx,
      );
      final decodedAll = StructuredDataCodec.decode(
        multiBytes,
        StructuredFormat.xlsx,
        allSheets: true,
      );
      expect(decodedAll, <String, Object?>{
        'Первый': <List<Object?>>[
          <Object?>['a', 'b'],
          <Object?>[1, 'x'],
          <Object?>[2, 'y'],
        ],
        'Второй': <List<Object?>>[
          <Object?>['h1', 'h2'],
          <Object?>[true, 2.5],
        ],
      });

      // XLSX → XLSX сохраняет все листы.
      final rewritten = StructuredDataConverter.convert(
        bytes: multiBytes,
        from: StructuredFormat.xlsx,
        to: StructuredFormat.xlsx,
      );
      expect(
        StructuredDataCodec.decode(
          rewritten,
          StructuredFormat.xlsx,
          allSheets: true,
        ),
        equals(decodedAll),
      );

      // XLSX → JSON со всеми листами и обратно.
      final multiJsonBytes = StructuredDataConverter.convert(
        bytes: multiBytes,
        from: StructuredFormat.xlsx,
        to: StructuredFormat.json,
        allSheets: true,
      );
      final multiJson = jsonDecode(utf8.decode(multiJsonBytes));
      expect(multiJson, <String, Object?>{
        'Первый': <Object?>[
          <String, Object?>{'a': 1, 'b': 'x'},
          <String, Object?>{'a': 2, 'b': 'y'},
        ],
        'Второй': <Object?>[
          <String, Object?>{'h1': true, 'h2': 2.5},
        ],
      });
      final backXlsx = StructuredDataConverter.convert(
        bytes: utf8.encode(jsonEncode(multiJson)),
        from: StructuredFormat.json,
        to: StructuredFormat.xlsx,
      );
      expect(
        StructuredDataCodec.decode(
          backXlsx,
          StructuredFormat.xlsx,
          allSheets: true,
        ),
        equals(decodedAll),
      );

      // Несколько листов нельзя записать в CSV/TSV.
      expect(
        () => StructuredDataConverter.convert(
          bytes: multiBytes,
          from: StructuredFormat.xlsx,
          to: StructuredFormat.csv,
          allSheets: true,
        ),
        throwsA(isA<StructuredDataException>()),
      );
    });

    test('выбор листа, объект верхнего уровня, массив массивов, ошибки', () {
      final xlsx = StructuredDataCodec.encode(
        <Object?>[
          <Object?>['h1', 'h2'],
          <Object?>['v1', 'v2'],
        ],
        StructuredFormat.xlsx,
        sheetName: 'Выбранный',
      );
      final jsonBytes = StructuredDataConverter.convert(
        bytes: xlsx,
        from: StructuredFormat.xlsx,
        to: StructuredFormat.json,
        sheetName: 'выбранный',
      );
      expect(jsonDecode(utf8.decode(jsonBytes)), <Object?>[
        <String, Object?>{'h1': 'v1', 'h2': 'v2'},
      ]);
      expect(
        () => StructuredDataConverter.convert(
          bytes: xlsx,
          from: StructuredFormat.xlsx,
          to: StructuredFormat.json,
          sheetName: 'Нет',
        ),
        throwsA(isA<StructuredDataException>()),
      );

      // JSON-объект верхнего уровня → одна строка данных.
      final objectXlsx = StructuredDataCodec.encode(<String, Object?>{
        'a': 1,
        'b': 'x',
      }, StructuredFormat.xlsx);
      expect(
        StructuredDataCodec.decode(objectXlsx, StructuredFormat.xlsx),
        <List<Object?>>[
          <Object?>['a', 'b'],
          <Object?>[1, 'x'],
        ],
      );

      // JSON-массив массивов → таблица как есть.
      final arraysXlsx = StructuredDataCodec.encode(<Object?>[
        <Object?>[1, 2],
        <Object?>[3, 4],
      ], StructuredFormat.xlsx);
      expect(
        StructuredDataCodec.decode(arraysXlsx, StructuredFormat.xlsx),
        <List<Object?>>[
          <Object?>[1, 2],
          <Object?>[3, 4],
        ],
      );

      expect(
        () => StructuredDataCodec.decodeText('x', StructuredFormat.xlsx),
        throwsA(isA<StructuredDataException>()),
      );
      expect(
        () =>
            StructuredDataCodec.encodeText(<Object?>[], StructuredFormat.xlsx),
        throwsA(isA<StructuredDataException>()),
      );
      expect(
        () => StructuredDataCodec.encode('скаляр', StructuredFormat.xlsx),
        throwsA(isA<StructuredDataException>()),
      );
    });
  });
}
