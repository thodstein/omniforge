import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/data/structured_data.dart';

void main() {
  test('StructuredFormat: расширения и алиасы', () {
    expect(StructuredFormat.tryParse('JSON'), StructuredFormat.json);
    expect(StructuredFormat.tryParse('.json'), StructuredFormat.json);
    expect(StructuredFormat.tryParse('yml'), StructuredFormat.yaml);
    expect(StructuredFormat.tryParse('.YAML'), StructuredFormat.yaml);
    expect(StructuredFormat.tryParse('xml'), StructuredFormat.xml);
    expect(StructuredFormat.tryParse('csv'), StructuredFormat.csv);
    expect(StructuredFormat.tryParse('tab'), StructuredFormat.tsv);
    expect(StructuredFormat.tryParse('.tsv'), StructuredFormat.tsv);
    expect(StructuredFormat.tryParse('xlsx'), StructuredFormat.xlsx);
    expect(StructuredFormat.tryFromExtension('.yml'), StructuredFormat.yaml);
    expect(StructuredFormat.tryParse('pdf'), isNull);
    expect(
      () => StructuredFormat.parse('pdf'),
      throwsA(isA<StructuredDataException>()),
    );
    expect(StructuredFormat.fromExtension('csv'), StructuredFormat.csv);
    expect(StructuredFormat.json.id, 'json');
    expect(StructuredFormat.csv.isTabular, isTrue);
    expect(StructuredFormat.tsv.isDelimited, isTrue);
    expect(StructuredFormat.xlsx.isDelimited, isFalse);
    expect(StructuredFormat.json.isTabular, isFalse);
  });

  group('JSON', () {
    test('декодирование: BOM, типы, порядок ключей, вложенность', () {
      final bytes = <int>[
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode(
          '{"z": 1, "a": [true, false, null, 2.5, "ёж"],'
          ' "nested": {"ключ": "значение", "num": -7}}',
        ),
      ];
      final decoded = StructuredDataCodec.decode(bytes, StructuredFormat.json);
      final map = decoded! as Map<String, Object?>;
      expect(map.keys.toList(), <String>['z', 'a', 'nested']);
      expect(map['z'], 1);
      expect(map['z'], isA<int>());
      expect(map['a'], <Object?>[true, false, null, 2.5, 'ёж']);
      expect((map['a']! as List<Object?>)[3], isA<double>());
      expect(map['nested'], <String, Object?>{'ключ': 'значение', 'num': -7});
      expect(
        StructuredDataCodec.decodeText(
          '\uFEFF[1, "два", null]',
          StructuredFormat.json,
        ),
        <Object?>[1, 'два', null],
      );
      expect(
        StructuredDataCodec.decodeText('null', StructuredFormat.json),
        isNull,
      );
    });

    test('кодирование: pretty/компактно, UTF-8 без BOM, ошибки', () {
      final data = <String, Object?>{
        'name': 'Отчёт',
        'items': <Object?>[1, true, null, 'строка'],
      };
      final pretty = StructuredDataCodec.encodeText(
        data,
        StructuredFormat.json,
      );
      expect(pretty, contains('\n  "name": "Отчёт"'));
      expect(pretty, contains('\n  "items": ['));
      expect(
        StructuredDataCodec.decodeText(pretty, StructuredFormat.json),
        equals(data),
      );
      final compact = StructuredDataCodec.encodeText(
        data,
        StructuredFormat.json,
        pretty: false,
      );
      expect(compact.contains('\n'), isFalse);
      expect(compact, '{"name":"Отчёт","items":[1,true,null,"строка"]}');

      final bytes = StructuredDataCodec.encode(data, StructuredFormat.json);
      expect(bytes.sublist(0, 1), <int>[0x7B]); // без BOM
      expect(utf8.decode(bytes), pretty);

      expect(
        () => StructuredDataCodec.decodeText('', StructuredFormat.json),
        throwsA(isA<StructuredDataException>()),
      );
      expect(
        () => StructuredDataCodec.decodeText('   ', StructuredFormat.json),
        throwsA(isA<StructuredDataException>()),
      );
      expect(
        () => StructuredDataCodec.decodeText('{битый', StructuredFormat.json),
        throwsA(isA<StructuredDataException>()),
      );
      expect(
        () => StructuredDataCodec.decodeText('[1,2,]', StructuredFormat.json),
        throwsA(isA<StructuredDataException>()),
      );
      expect(
        () => StructuredDataCodec.decodeText(
          '{"a":1} лишнее',
          StructuredFormat.json,
        ),
        throwsA(isA<StructuredDataException>()),
      );
      expect(
        () => StructuredDataCodec.decode(<int>[
          0xD0,
          0x20,
        ], StructuredFormat.json),
        throwsA(isA<StructuredDataException>()),
      );
    });

    test('валидация канонической модели при кодировании', () {
      expect(
        () => StructuredDataCodec.encodeText(<String, Object?>{
          'x': double.nan,
        }, StructuredFormat.json),
        throwsA(isA<StructuredDataException>()),
      );
      expect(
        () => StructuredDataCodec.encodeText(<String, Object?>{
          'x': double.infinity,
        }, StructuredFormat.json),
        throwsA(isA<StructuredDataException>()),
      );
      expect(
        () => StructuredDataCodec.encodeText(<Object?, Object?>{
          1: 'a',
        }, StructuredFormat.json),
        throwsA(isA<StructuredDataException>()),
      );
      expect(
        () => StructuredDataCodec.encodeText(<String, Object?>{
          'x': DateTime(2026),
        }, StructuredFormat.json),
        throwsA(isA<StructuredDataException>()),
      );
    });
  });

  test('текстовые форматы: не-UTF-8 байты и пустые входы', () {
    for (final format in <StructuredFormat>[
      StructuredFormat.json,
      StructuredFormat.yaml,
      StructuredFormat.xml,
      StructuredFormat.csv,
      StructuredFormat.tsv,
    ]) {
      expect(
        () => StructuredDataCodec.decode(<int>[0xD0, 0x20], format),
        throwsA(isA<StructuredDataException>()),
        reason: 'Битый UTF-8 для ${format.id}',
      );
    }
    expect(
      StructuredDataCodec.decode(const <int>[], StructuredFormat.csv),
      <List<Object?>>[],
    );
    expect(
      StructuredDataCodec.decode(const <int>[], StructuredFormat.tsv),
      <List<Object?>>[],
    );
    expect(
      StructuredDataCodec.decode(const <int>[], StructuredFormat.yaml),
      isNull,
    );
    expect(
      () => StructuredDataCodec.decode(const <int>[], StructuredFormat.json),
      throwsA(isA<StructuredDataException>()),
    );
    expect(
      () => StructuredDataCodec.decode(const <int>[], StructuredFormat.xml),
      throwsA(isA<StructuredDataException>()),
    );
  });

  test('Converter: цепочка форматов и выбор разделителя/листов', () {
    final json = utf8.encode(
      '[{"Имя":"Иван","Возраст":30,"Активен":true},'
      '{"Имя":"Пётр","Возраст":25,"Активен":false}]',
    );
    final yaml = StructuredDataConverter.convert(
      bytes: json,
      from: StructuredFormat.json,
      to: StructuredFormat.yaml,
    );
    final xml = StructuredDataConverter.convert(
      bytes: yaml,
      from: StructuredFormat.yaml,
      to: StructuredFormat.xml,
    );
    final csv = StructuredDataConverter.convert(
      bytes: xml,
      from: StructuredFormat.xml,
      to: StructuredFormat.csv,
    );
    expect(csv.sublist(0, 3), <int>[0xEF, 0xBB, 0xBF]);
    expect(
      utf8.decode(csv.sublist(3)),
      'Имя,Возраст,Активен\r\nИван,30,true\r\nПётр,25,false\r\n',
    );
    final tsv = StructuredDataConverter.convert(
      bytes: csv,
      from: StructuredFormat.csv,
      to: StructuredFormat.tsv,
      bom: false,
    );
    expect(
      utf8.decode(tsv),
      'Имя\tВозраст\tАктивен\r\nИван\t30\ttrue\r\nПётр\t25\tfalse\r\n',
    );
    final back = StructuredDataConverter.convert(
      bytes: tsv,
      from: StructuredFormat.tsv,
      to: StructuredFormat.json,
      inferTypes: true,
    );
    expect(jsonDecode(utf8.decode(back)), <Object?>[
      <String, Object?>{'Имя': 'Иван', 'Возраст': 30, 'Активен': true},
      <String, Object?>{'Имя': 'Пётр', 'Возраст': 25, 'Активен': false},
    ]);

    // Конвертация «сам в себя» нормализует представление.
    final brokenJson = StructuredDataConverter.convert(
      bytes: utf8.encode('{"b":2, "a":1}'),
      from: StructuredFormat.json,
      to: StructuredFormat.json,
      pretty: false,
    );
    expect(utf8.decode(brokenJson), '{"b":2,"a":1}');

    expect(
      () => StructuredDataConverter.convert(
        bytes: utf8.encode('"скаляр"'),
        from: StructuredFormat.json,
        to: StructuredFormat.csv,
      ),
      throwsA(isA<StructuredDataException>()),
    );
    expect(
      () => StructuredDataConverter.convert(
        bytes: utf8.encode('{"a": 1}'),
        from: StructuredFormat.json,
        to: StructuredFormat.csv,
        bom: false,
      ),
      returnsNormally,
    );
  });
}
