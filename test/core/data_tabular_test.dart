import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/data/structured_data.dart';
import 'package:omniforge/core/data/text_encoding.dart';

void main() {
  group('CSV/TSV: RFC 4180', () {
    test('кавычки, переводы строк, BOM, CRLF/LF/CR', () {
      const csv =
          '\uFEFF"Имя","Комментарий","Сумма"\r\n'
          '"Иванов, И.И.","Строка с ""кавычками""\nи переводом","1 250,50"\r\n'
          'Петров,"простой",42\n';
      final rows = DelimitedCodec.decode(csv);
      expect(rows, <List<Object?>>[
        <Object?>['Имя', 'Комментарий', 'Сумма'],
        <Object?>[
          'Иванов, И.И.',
          'Строка с "кавычками"\nи переводом',
          '1 250,50',
        ],
        <Object?>['Петров', 'простой', '42'],
      ]);
      expect(rows[1][1], isA<String>());
      expect(rows[2][2], isA<String>());

      // Одиночные CR, LF и CRLF как разделители записей.
      expect(DelimitedCodec.decode('a,b\rc,d\r\ne,f\ng,h'), <List<Object?>>[
        <Object?>['a', 'b'],
        <Object?>['c', 'd'],
        <Object?>['e', 'f'],
        <Object?>['g', 'h'],
      ]);

      // Другой разделитель.
      expect(
        DelimitedCodec.decode('a;"b;c";d', delimiter: ';'),
        <List<Object?>>[
          <Object?>['a', 'b;c', 'd'],
        ],
      );

      // TSV: табуляция и кавычки с табом/переводом строки внутри поля.
      expect(
        DelimitedCodec.decode(
          'a\tb\tc\n"x\ty"\t"z""1"\t"строка\n2"\n',
          delimiter: DelimitedCodec.tsvDelimiter,
        ),
        <List<Object?>>[
          <Object?>['a', 'b', 'c'],
          <Object?>['x\ty', 'z"1', 'строка\n2'],
        ],
      );
    });

    test(
      'пустой вход, пустые клетки, пустая строка, финальный разделитель',
      () {
        expect(DelimitedCodec.decode(''), <List<Object?>>[]);
        expect(DelimitedCodec.decode('\r\n'), <List<Object?>>[
          <Object?>[''],
        ]);
        expect(DelimitedCodec.decode('a,b,'), <List<Object?>>[
          <Object?>['a', 'b', ''],
        ]);
        expect(DelimitedCodec.decode('a,b\r\n\r\nc,d'), <List<Object?>>[
          <Object?>['a', 'b'],
          <Object?>[''],
          <Object?>['c', 'd'],
        ]);
        expect(DelimitedCodec.decode('"",x\n,y'), <List<Object?>>[
          <Object?>['', 'x'],
          <Object?>['', 'y'],
        ]);
      },
    );

    test('строгий разбор: ошибки кавычек с понятным сообщением', () {
      final bad = <String>['"a"b', 'a"b', 'a,"b"c', '"незакрытая', 'a,"b\nc'];
      for (final source in bad) {
        expect(
          () => DelimitedCodec.decode(source),
          throwsA(isA<StructuredDataException>()),
          reason: 'Должен быть отклонён CSV: $source',
        );
      }
    });

    test('inferTypes: числа/bool, ведущие нули и даты остаются строками', () {
      final rows = DelimitedCodec.decode(
        '42,-3.5,1e3,true,false,007,"1 250,50",2026-12-27,,0.0,trueX',
        inferTypes: true,
      );
      expect(rows.single, <Object?>[
        42,
        -3.5,
        1000.0,
        true,
        false,
        '007',
        '1 250,50',
        '2026-12-27',
        '',
        0.0,
        'trueX',
      ]);
      expect(rows.single[0], isA<int>());
      expect(rows.single[1], isA<double>());
      expect(rows.single[2], isA<double>());
      expect(rows.single[9], isA<double>());
      // Без inferTypes — всё строки.
      final plain = DelimitedCodec.decode('42,true,,1.5');
      expect(plain.single, <Object?>['42', 'true', '', '1.5']);
    });

    test(
      'сериализация: экранирование, BOM, CRLF/LF, без финального перевода',
      () {
        const rows = <List<Object?>>[
          <Object?>['Имя', 'Сумма', 'Флаг'],
          <Object?>['Иванов, И.И.', 1250, true],
          <Object?>['С "кавычками"', 2.5, null],
          <Object?>['Строка 1\nСтрока 2', '  пробелы  ', false],
        ];
        final text = DelimitedCodec.encode(rows);
        expect(
          text,
          'Имя,Сумма,Флаг\r\n'
          '"Иванов, И.И.",1250,true\r\n'
          '"С ""кавычками""",2.5,\r\n'
          '"Строка 1\nСтрока 2",  пробелы  ,false\r\n',
        );
        // Round-trip клеток (кроме null → пустая клетка).
        final decoded = DelimitedCodec.decode(text);
        expect(decoded, <List<Object?>>[
          <Object?>['Имя', 'Сумма', 'Флаг'],
          <Object?>['Иванов, И.И.', '1250', 'true'],
          <Object?>['С "кавычками"', '2.5', ''],
          <Object?>['Строка 1\nСтрока 2', '  пробелы  ', 'false'],
        ]);

        expect(
          DelimitedCodec.encode(
            <List<Object?>>[
              <Object?>['a;b', 'c,d'],
            ],
            delimiter: ';',
            lineEnding: LineEnding.lf,
            trailingNewline: false,
          ),
          '"a;b";c,d',
        );
        // Пустой список строк.
        expect(DelimitedCodec.encode(const <List<Object?>>[]), '');
        // Вложенные значения клеток — JSON-строка.
        expect(
          DelimitedCodec.stringifyCell(<String, Object?>{'a': 1}),
          '{"a":1}',
        );
        expect(DelimitedCodec.stringifyCell(null), '');
        expect(DelimitedCodec.stringifyCell(true), 'true');
        expect(
          () => DelimitedCodec.stringifyCell(double.nan),
          throwsA(isA<StructuredDataException>()),
        );
        expect(
          () => DelimitedCodec.encode(const <List<Object?>>[], delimiter: ''),
          throwsA(isA<StructuredDataException>()),
        );
        expect(
          () => DelimitedCodec.decode('a', delimiter: ';;'),
          throwsA(isA<StructuredDataException>()),
        );
        expect(
          () => DelimitedCodec.decode('a', delimiter: '"'),
          throwsA(isA<StructuredDataException>()),
        );
      },
    );

    test('StructuredDataCodec: BOM/CRLF байты для CSV и TSV', () {
      final csvBytes = StructuredDataCodec.encode(<Object?>[
        <Object?>['a', 'b'],
        <Object?>[1, 'два'],
      ], StructuredFormat.csv);
      expect(csvBytes.sublist(0, 3), <int>[0xEF, 0xBB, 0xBF]);
      expect(utf8.decode(csvBytes.sublist(3)), 'a,b\r\n1,два\r\n');
      expect(
        StructuredDataCodec.decode(csvBytes, StructuredFormat.csv),
        <Object?>[
          <Object?>['a', 'b'],
          <Object?>['1', 'два'],
        ],
      );

      final tsvBytes = StructuredDataCodec.encode(
        <Object?>[
          <Object?>['a', 'b'],
          <Object?>[1, 'два'],
        ],
        StructuredFormat.tsv,
        bom: false,
        lineEnding: LineEnding.lf,
      );
      expect(tsvBytes[0], isNot(0xEF));
      expect(utf8.decode(tsvBytes), 'a\tb\n1\tдва\n');

      // Делимитер-переопределение.
      final custom = StructuredDataCodec.encodeText(
        <Object?>[
          <Object?>['a', 'b'],
          <Object?>['1;2', 'x'],
        ],
        StructuredFormat.csv,
        delimiter: ';',
      );
      expect(custom, 'a;b\r\n"1;2";x\r\n');
      expect(
        StructuredDataCodec.decodeText(
          custom,
          StructuredFormat.csv,
          delimiter: ';',
        ),
        <Object?>[
          <Object?>['a', 'b'],
          <Object?>['1;2', 'x'],
        ],
      );
      expect(
        () => StructuredDataCodec.decodeText(
          '',
          StructuredFormat.csv,
          delimiter: '',
        ),
        throwsA(isA<StructuredDataException>()),
      );
    });
  });

  group('Табличные ↔ JSON/YAML/XML', () {
    test('JSON-массив объектов → CSV с объединением ключей', () {
      final data = <Object?>[
        <String, Object?>{'name': 'Иван', 'age': 30},
        <String, Object?>{'name': 'Пётр', 'city': 'Москва'},
      ];
      final bytes = StructuredDataCodec.encode(data, StructuredFormat.csv);
      expect(bytes.sublist(0, 3), <int>[0xEF, 0xBB, 0xBF]);
      expect(
        utf8.decode(bytes.sublist(3)),
        'name,age,city\r\n'
        'Иван,30,\r\n'
        'Пётр,,Москва\r\n',
      );
    });

    test(
      'CSV → JSON: заголовки, пустые и дублирующиеся имена, лишние клетки',
      () {
        final jsonBytes = StructuredDataConverter.convert(
          bytes: utf8.encode(',a,a,a_2\n1,2,3,4\n5,6,7,8,9'),
          from: StructuredFormat.csv,
          to: StructuredFormat.json,
        );
        final decoded = jsonDecode(utf8.decode(jsonBytes)) as List<Object?>;
        expect(decoded, <Object?>[
          <String, Object?>{
            'column_1': '1',
            'a': '2',
            'a_2': '3',
            'a_2_2': '4',
            'column_5': null,
          },
          <String, Object?>{
            'column_1': '5',
            'a': '6',
            'a_2': '7',
            'a_2_2': '8',
            'column_5': '9',
          },
        ]);

        // Недостающие клетки → null.
        final ragged = StructuredDataConverter.convert(
          bytes: utf8.encode('h1,h2\nv1\n,v2,v3\n'),
          from: StructuredFormat.csv,
          to: StructuredFormat.json,
        );
        expect(jsonDecode(utf8.decode(ragged)), <Object?>[
          <String, Object?>{'h1': 'v1', 'h2': null, 'column_3': null},
          <String, Object?>{'h1': '', 'h2': 'v2', 'column_3': 'v3'},
        ]);

        // Заголовки отсутствуют (первая строка — данные) → массив массивов.
        final rawGrid = StructuredDataConverter.convert(
          bytes: utf8.encode('1,2\n3,4\n'),
          from: StructuredFormat.csv,
          to: StructuredFormat.json,
          firstRowAsHeader: false,
        );
        expect(jsonDecode(utf8.decode(rawGrid)), <Object?>[
          <Object?>['1', '2'],
          <Object?>['3', '4'],
        ]);
      },
    );

    test('JSON → CSV и обратно: массив массивов, массив скаляров, объект', () {
      // Массив массивов → таблица как есть.
      final arraysCsv = StructuredDataCodec.encodeText(<Object?>[
        <Object?>['a', 'b'],
        <Object?>[1, true],
        <Object?>[null, 'x'],
      ], StructuredFormat.csv);
      expect(arraysCsv, 'a,b\r\n1,true\r\n,x\r\n');

      // Одна строка данных на объект верхнего уровня.
      final objectCsv = StructuredDataCodec.encodeText(<String, Object?>{
        'a': 1,
        'b': 'два',
      }, StructuredFormat.csv);
      expect(objectCsv, 'a,b\r\n1,два\r\n');
      // Пустой объект → пустая таблица.
      expect(
        StructuredDataCodec.encodeText(
          <String, Object?>{},
          StructuredFormat.csv,
        ),
        '',
      );

      // Массив скаляров → один столбец.
      final scalarsCsv = StructuredDataCodec.encodeText(<Object?>[
        'раз',
        'два',
        3,
      ], StructuredFormat.csv);
      expect(scalarsCsv, 'раз\r\nдва\r\n3\r\n');

      // Смешанный массив — ошибка.
      expect(
        () => StructuredDataCodec.encodeText(<Object?>[
          <String, Object?>{'a': 1},
          'строка',
        ], StructuredFormat.csv),
        throwsA(isA<StructuredDataException>()),
      );
      // Скаляр верхнего уровня — ошибка.
      expect(
        () => StructuredDataCodec.encodeText('скаляр', StructuredFormat.csv),
        throwsA(isA<StructuredDataException>()),
      );
      // Вложенные значения клеток → JSON-строки.
      final nested = StructuredDataCodec.encodeText(<Object?>[
        <Object?>['a', 'b'],
        <Object?>[
          <String, Object?>{'k': 1},
          <Object?>[1, 2],
        ],
      ], StructuredFormat.csv);
      expect(nested, 'a,b\r\n"{""k"":1}","[1,2]"\r\n');
    });

    test('типизированный цикл JSON → CSV → JSON (inferTypes)', () {
      final data = <Object?>[
        <String, Object?>{
          'name': 'Иван',
          'age': 30,
          'score': 4.5,
          'active': true,
          'code': '007',
        },
        <String, Object?>{
          'name': 'Пётр',
          'age': 25,
          'score': 3.0,
          'active': false,
          'code': 'A-42',
        },
      ];
      final csvBytes = StructuredDataConverter.convert(
        bytes: utf8.encode(jsonEncode(data)),
        from: StructuredFormat.json,
        to: StructuredFormat.csv,
      );
      // Без inferTypes числа становятся строками.
      final stringsBack = jsonDecode(
        utf8.decode(
          StructuredDataConverter.convert(
            bytes: csvBytes,
            from: StructuredFormat.csv,
            to: StructuredFormat.json,
          ),
        ),
      ) as List<Object?>;
      expect((stringsBack[0]! as Map<String, Object?>)['age'], '30');
      expect((stringsBack[0]! as Map<String, Object?>)['active'], 'true');
      expect((stringsBack[0]! as Map<String, Object?>)['code'], '007');

      // С inferTypes типы возвращаются (кроме null → пустая строка).
      final typedBack = jsonDecode(
        utf8.decode(
          StructuredDataConverter.convert(
            bytes: csvBytes,
            from: StructuredFormat.csv,
            to: StructuredFormat.json,
            inferTypes: true,
          ),
        ),
      ) as List<Object?>;
      expect(typedBack, equals(data));
      final first = typedBack[0]! as Map<String, Object?>;
      expect(first['age'], isA<int>());
      expect(first['score'], isA<double>());
      expect(first['active'], isA<bool>());
      expect(first['code'], '007');
    });

    test('CSV ↔ TSV, TSV → JSON, CSV → YAML/XML/TSV', () {
      final source = utf8.encode('Имя;Возраст\nИван;30\nПётр;25\n');
      final tsv = StructuredDataConverter.convert(
        bytes: source,
        from: StructuredFormat.csv,
        to: StructuredFormat.tsv,
        inputDelimiter: ';',
      );
      expect(
        utf8.decode(tsv.sublist(3)),
        'Имя\tВозраст\r\nИван\t30\r\nПётр\t25\r\n',
      );
      final tsvBack = StructuredDataConverter.convert(
        bytes: tsv,
        from: StructuredFormat.tsv,
        to: StructuredFormat.json,
        inferTypes: true,
      );
      expect(jsonDecode(utf8.decode(tsvBack)), <Object?>[
        <String, Object?>{'Имя': 'Иван', 'Возраст': 30},
        <String, Object?>{'Имя': 'Пётр', 'Возраст': 25},
      ]);

      // CSV → YAML и обратно в CSV (с сохранением строковых клеток).
      final yamlBytes = StructuredDataConverter.convert(
        bytes: utf8.encode('a,b\n1,"два, три"\n'),
        from: StructuredFormat.csv,
        to: StructuredFormat.yaml,
      );
      expect(utf8.decode(yamlBytes), '-\n  a: "1"\n  b: "два, три"\n');
      final yamlDecoded = YamlCodec.decode(utf8.decode(yamlBytes));
      expect(yamlDecoded, <Object?>[
        <String, Object?>{'a': '1', 'b': 'два, три'},
      ]);
      final csvBack = StructuredDataConverter.convert(
        bytes: yamlBytes,
        from: StructuredFormat.yaml,
        to: StructuredFormat.csv,
        bom: false,
      );
      expect(utf8.decode(csvBack), 'a,b\r\n1,"два, три"\r\n');

      // CSV → XML (типизированный маппинг) → JSON.
      final xmlBytes = StructuredDataConverter.convert(
        bytes: utf8.encode('a,b\n1,два\n'),
        from: StructuredFormat.csv,
        to: StructuredFormat.xml,
      );
      final jsonFromXml = StructuredDataConverter.convert(
        bytes: xmlBytes,
        from: StructuredFormat.xml,
        to: StructuredFormat.json,
      );
      expect(jsonDecode(utf8.decode(jsonFromXml)), <Object?>[
        <String, Object?>{'a': '1', 'b': 'два'},
      ]);
    });

    test('JSON ↔ YAML ↔ XML сохраняют типы и вложенность', () {
      final original = <String, Object?>{
        'title': 'Отчёт',
        'count': 3,
        'ratio': 0.5,
        'ok': true,
        'none': null,
        'rows': <Object?>[
          <String, Object?>{'id': 1, 'name': 'Альфа'},
          <String, Object?>{'id': 2, 'name': 'Бета'},
        ],
      };
      final jsonBytes = StructuredDataCodec.encode(
        original,
        StructuredFormat.json,
      );
      for (final format in <StructuredFormat>[
        StructuredFormat.yaml,
        StructuredFormat.xml,
      ]) {
        final converted = StructuredDataConverter.convert(
          bytes: jsonBytes,
          from: StructuredFormat.json,
          to: format,
        );
        final back = StructuredDataConverter.convert(
          bytes: converted,
          from: format,
          to: StructuredFormat.json,
        );
        expect(
          jsonDecode(utf8.decode(back)),
          equals(original),
          reason: 'JSON ↔ ${format.id}',
        );
      }
    });
  });
}
