import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/data/structured_data.dart';

void main() {
  group('YAML: парсер', () {
    test('блочные отображения, последовательности, комментарии и типы', () {
      const yaml = '''
# Комментарий в начале
---
name: Привет, мир
count: 42
ratio: -3.5
exp: 1e3
enabled: true
nothing: null
tilde: ~
empty:
quoted: "строка\\nс\\tэкранированием \\"кавычки\\" \\\\ и \\u0401"
single: 'Он сказал ''привет'' # не комментарий'
url: https://example.com/a#b
list:
  - один
  - 2
  - false
  - null
  - key: value
    nested:
      - a
      - b
  - - nested1
    - nested2
flow: {a: 1, b: [true, "x", null], "c d": {e: 2.5}}
inlineFlowList: [1, 2, 3]
''';
      final value = YamlCodec.decode(yaml) as Map<String, Object?>;
      expect(value.keys.first, 'name');
      expect(value['name'], 'Привет, мир');
      expect(value['count'], 42);
      expect(value['count'], isA<int>());
      expect(value['ratio'], -3.5);
      expect(value['exp'], 1000.0);
      expect(value['exp'], isA<double>());
      expect(value['enabled'], true);
      expect(value.containsKey('nothing'), isTrue);
      expect(value['nothing'], isNull);
      expect(value['tilde'], isNull);
      expect(value.containsKey('empty'), isTrue);
      expect(value['empty'], isNull);
      expect(value['quoted'], 'строка\nс\tэкранированием "кавычки" \\ и Ё');
      expect(value['single'], "Он сказал 'привет' # не комментарий");
      expect(value['url'], 'https://example.com/a#b');
      expect(value['list'], <Object?>[
        'один',
        2,
        false,
        null,
        <String, Object?>{
          'key': 'value',
          'nested': <Object?>['a', 'b'],
        },
        <Object?>['nested1', 'nested2'],
      ]);
      expect(value['flow'], <String, Object?>{
        'a': 1,
        'b': <Object?>[true, 'x', null],
        'c d': <String, Object?>{'e': 2.5},
      });
      expect(value['inlineFlowList'], <Object?>[1, 2, 3]);
    });

    test('многострочные скаляры | и > и chomping', () {
      const yaml = '''
literal: |
  Строка 1
  Строка 2

  Абзац
folded: >
  Первая строка
  продолжение

  Новый абзац
strip: |-
  без финального перевода
keep: |+
  с переводами

indented: >
  обычная
    с отступом
  снова обычная
''';
      final value = YamlCodec.decode(yaml) as Map<String, Object?>;
      expect(value['literal'], 'Строка 1\nСтрока 2\n\nАбзац\n');
      expect(value['folded'], 'Первая строка продолжение\nНовый абзац\n');
      expect(value['strip'], 'без финального перевода');
      expect(value['keep'], 'с переводами\n\n');
      expect(value['indented'], 'обычная\n  с отступом\nснова обычная\n');
    });

    test('flow на нескольких строках и вложенные структуры', () {
      const yaml = '''
flowMulti: {
  a: 1,
  b: [2, 3, {c: "текст"}],
  d: []
}
- not mapping? 
''';
      // Отдельный корректный документ для многострочного flow.
      const valid = '''
flowMulti: {
  a: 1,
  b: [2, 3, {c: "текст"}],
  d: []
}
''';
      final value = YamlCodec.decode(valid) as Map<String, Object?>;
      expect(value['flowMulti'], <String, Object?>{
        'a': 1,
        'b': <Object?>[
          2,
          3,
          <String, Object?>{'c': 'текст'},
        ],
        'd': <Object?>[],
      });
      expect(
        () => YamlCodec.decode(yaml),
        throwsA(isA<StructuredDataException>()),
      );
    });

    test('корневая последовательность, скаляр и пустой документ', () {
      expect(YamlCodec.decode('- a\n- b: 1\n  c: 2\n'), <Object?>[
        'a',
        <String, Object?>{'b': 1, 'c': 2},
      ]);
      expect(YamlCodec.decode('--- 42'), 42);
      expect(YamlCodec.decode('--- "Привет"'), 'Привет');
      expect(YamlCodec.decode(''), isNull);
      expect(YamlCodec.decode('# только комментарий\n'), isNull);
      expect(YamlCodec.decode('---\n# пусто\n'), isNull);
      expect(YamlCodec.decode('...\n'), isNull);
      expect(YamlCodec.decode('---\nключ: значение\n...\n'), <String, Object?>{
        'ключ': 'значение',
      });
      expect(YamlCodec.decode('42'), 42);
      expect(YamlCodec.decode('true'), true);
      expect(YamlCodec.decode('~'), isNull);
    });

    test('ошибки: якоря, теги, дубликаты, табуляция, несколько документов', () {
      final bad = <String>[
        'a: &ref 1\n',
        'a: *ref\n',
        'a: !tag 1\n',
        'a: 1\na: 2\n',
        'a:\n\tb: 1\n',
        '---\na: 1\n---\nb: 2\n',
        'a: "незакрытая\n',
        'a: "\\q"\n',
        'a: [1, 2\n',
        'a: {b: 1, b: 2}\n',
        'a: |x\n  текст\n',
        'a: 1\n  b: 2\n',
        'a: - элемент\n',
        'a: 1\nлишний скаляр\n',
        '{} лишнее\n',
      ];
      for (final source in bad) {
        expect(
          () => YamlCodec.decode(source),
          throwsA(isA<StructuredDataException>()),
          reason:
              'Должен быть отклонён YAML: ${source.replaceAll('\n', r'\n')}',
        );
      }
    });

    test('round-trip сложной типизированной структуры', () {
      final sample = <String, Object?>{
        'name': 'Отчёт за 2026',
        'empty': '',
        'num': 42,
        'neg': -7,
        'double': 2.5,
        'wholeDouble': 5.0,
        'bigDouble': 1e21,
        'flag': true,
        'off': false,
        'nothing': null,
        'list': <Object?>[
          1,
          'два',
          null,
          true,
          3.5,
          <String, Object?>{
            'a': <Object?>[1, 2],
          },
          <Object?>[],
        ],
        'nested': <String, Object?>{
          'ключ': 'значение',
          'item': 1,
          'число-строкой': '001',
          'true': 'true',
          'null': 'null',
          'yes': 'yes',
          'multi': 'строка 1\nстрока 2',
          'leadingSpace': '  пробел  ',
        },
        'вложенный список': <Object?>[
          <Object?>[1, 2],
          <Object?>[3, 4],
        ],
        'special': 'a: b, c#d #e "quote" \'single\' {x} [y]',
        'cyr': 'Съешь же ещё этих мягких булок, да выпей чаю',
        'emptyMap': <String, Object?>{},
        'emptyList': <Object?>[],
      };

      final pretty = YamlCodec.encode(sample);
      final decodedPretty = YamlCodec.decode(pretty);
      expect(decodedPretty, equals(sample));
      // Проверка типов чисел после повторного разбора.
      final decodedMap = decodedPretty! as Map<String, Object?>;
      expect(decodedMap['num'], isA<int>());
      expect(decodedMap['double'], isA<double>());
      expect(decodedMap['wholeDouble'], isA<double>());
      expect(decodedMap['bigDouble'], isA<double>());
      expect((decodedMap['nested']! as Map<String, Object?>)['true'], 'true');
      expect((decodedMap['nested']! as Map<String, Object?>)['null'], 'null');
      expect((decodedMap['nested']! as Map<String, Object?>)['yes'], 'yes');

      final flow = YamlCodec.encode(sample, pretty: false);
      expect(YamlCodec.decode(flow), equals(sample));

      // Строковые/scalar-корни.
      for (final scalar in <Object?>[
        null,
        true,
        false,
        42,
        -3.5,
        'строка: с # символами',
        '',
        'true',
        '001',
      ]) {
        expect(
          YamlCodec.decode(YamlCodec.encode(scalar)),
          equals(scalar),
          reason: 'YAML scalar: $scalar',
        );
      }
      expect(YamlCodec.decode(YamlCodec.encode(<Object?>[])), <Object?>[]);
      expect(
        YamlCodec.decode(YamlCodec.encode(<String, Object?>{})),
        <String, Object?>{},
      );
    });

    test('кодирование YAML: кавычки для похожих на числа/bool/null строк', () {
      final text = YamlCodec.encode(<String, Object?>{
        'numberLike': '123',
        'boolLike': 'true',
        'nullLike': 'null',
        'specials': '# not comment: x, [y]',
        'cyr': 'Русский текст',
      });
      expect(text, contains('"123"'));
      expect(text, contains('"true"'));
      expect(text, contains('"null"'));
      expect(text, contains('Русский текст'));
      final decoded = YamlCodec.decode(text) as Map<String, Object?>;
      expect(decoded['numberLike'], '123');
      expect(decoded['boolLike'], 'true');
      expect(decoded['nullLike'], 'null');
      expect(decoded['specials'], '# not comment: x, [y]');
    });

    test('ошибки сериализации YAML: NaN и неподдерживаемый тип', () {
      expect(
        () => YamlCodec.encode(<String, Object?>{'x': double.nan}),
        throwsA(isA<StructuredDataException>()),
      );
      expect(
        () => YamlCodec.encode(<Object?, Object?>{1: 'a'}),
        throwsA(isA<StructuredDataException>()),
      );
      expect(
        () => YamlCodec.encode(<String, Object?>{'x': DateTime(2026)}),
        throwsA(isA<StructuredDataException>()),
      );
    });
  });

  group('XML: типизированный маппинг', () {
    final sample = <String, Object?>{
      'строка': 'Привет, <мир> & "кавычки" \'апостроф\'',
      'empty': '',
      'int': 42,
      'neg': -7,
      'double': 2.5,
      'doubleWhole': 5.0,
      'exp': 1e21,
      'flag': true,
      'off': false,
      'nothing': null,
      'list': <Object?>[
        1,
        'два',
        true,
        null,
        <String, Object?>{'k': 'v'},
        <Object?>[],
        <String, Object?>{},
      ],
      'объект с пробелом': <String, Object?>{
        'ключ-1': 'значение',
        'item': 5,
        'a.b': <Object?>[1, 2],
        'true': 'true',
        '1ключ': 'число в начале',
        'name': 'ключ name',
        'type': 'ключ type',
      },
      'emptyMap': <String, Object?>{},
      'emptyList': <Object?>[],
      'multiline': 'строка 1\nстрока 2\r\n\tтаб',
      'item': 'объект с ключом item',
    };

    test('round-trip JSON→XML→JSON (pretty и компактно)', () {
      for (final pretty in <bool>[true, false]) {
        final xmlText = XmlCodec.encode(sample, pretty: pretty);
        expect(xmlText, startsWith('<?xml version="1.0" encoding="UTF-8"?>'));
        expect(xmlText, contains('type="object"'));
        final decoded = XmlCodec.decode(xmlText);
        expect(decoded, equals(sample), reason: 'pretty=$pretty');
        final decodedMap = decoded! as Map<String, Object?>;
        expect(decodedMap['int'], isA<int>());
        expect(decodedMap['double'], isA<double>());
        expect(decodedMap['doubleWhole'], isA<double>());
        expect(decodedMap['exp'], isA<double>());
        expect(decodedMap['flag'], isA<bool>());
        expect(decodedMap['nothing'], isNull);
        expect(
          (decodedMap['объект с пробелом']! as Map<String, Object?>)['item'],
          5,
        );
        expect(decodedMap['item'], 'объект с ключом item');
      }
    });

    test('round-trip скаляров и коллекций на корне', () {
      final values = <Object?>[
        null,
        true,
        false,
        0,
        -7,
        5.0,
        1e21,
        'строка',
        '',
        <Object?>[],
        <String, Object?>{},
        <Object?>[
          1,
          <Object?>[2, 3],
        ],
        <String, Object?>{'item': 1},
      ];
      for (final value in values) {
        final decoded = XmlCodec.decode(XmlCodec.encode(value));
        expect(decoded, equals(value), reason: 'XML root: $value');
      }
      final list =
          XmlCodec.decode(XmlCodec.encode(<Object?>[1, 2, 3])) as List<Object?>;
      expect(list, <Object?>[1, 2, 3]);
      expect(list[0], isA<int>());
    });

    test('простой XML без типов: строки, списки, атрибуты, CDATA', () {
      expect(
        XmlCodec.decode('<root><a>1</a><b>2</b></root>'),
        <String, Object?>{'a': '1', 'b': '2'},
      );
      expect(
        XmlCodec.decode('<root><item>1</item><item>2</item></root>'),
        <Object?>['1', '2'],
      );
      expect(XmlCodec.decode('<root>  текст  </root>'), 'текст');
      expect(XmlCodec.decode('<root/>'), '');
      expect(
        XmlCodec.decode(
          '<root id="7"><name lang="ru">Привет</name><empty/></root>',
        ),
        <String, Object?>{
          '@id': '7',
          'name': <String, Object?>{'@lang': 'ru', '#text': 'Привет'},
          'empty': '',
        },
      );
      expect(
        XmlCodec.decode('<root><a><![CDATA[<b> & "x"]]></a></root>'),
        <String, Object?>{'a': '<b> & "x"'},
      );
      expect(
        XmlCodec.decode('<r><a>1</a><a>2</a><b>3</b></r>'),
        <String, Object?>{
          'a': <Object?>['1', '2'],
          'b': '3',
        },
      );
      expect(
        XmlCodec.decode(
          '<r><item type="number">1</item><item type="number">2</item></r>',
        ),
        <Object?>[1, 2],
      );
      // Неизвестный type трактуется как обычный атрибут.
      expect(
        XmlCodec.decode('<root type="foo">значение</root>'),
        <String, Object?>{'@type': 'foo', '#text': 'значение'},
      );
      expect(
        XmlCodec.decode('<root a="1">смешанный текст<x>2</x></root>'),
        <String, Object?>{'@a': '1', '#text': 'смешанный текст', 'x': '2'},
      );
    });

    test('ошибки XML: пустой, битый, неверные типизированные значения', () {
      final bad = <String>[
        '',
        '   ',
        '<!-- только комментарий -->',
        '<?xml version="1.0" encoding="UTF-8"?>',
        '<root>',
        '<root><a></root>',
        '<root><a type="number">abc</a></root>',
        '<root><a type="number"></a></root>',
        '<root><a type="boolean">maybe</a></root>',
      ];
      for (final source in bad) {
        expect(
          () => XmlCodec.decode(source),
          throwsA(isA<StructuredDataException>()),
          reason: 'Должен быть отклонён XML: $source',
        );
      }
      expect(
        () => XmlCodec.encode(<String, Object?>{'x': 'a\u0000b'}),
        throwsA(isA<StructuredDataException>()),
      );
      expect(
        () => XmlCodec.encode(<String, Object?>{'x': double.infinity}),
        throwsA(isA<StructuredDataException>()),
      );
      expect(
        () => XmlCodec.encode(<String, Object?>{'x': DateTime(2026)}),
        throwsA(isA<StructuredDataException>()),
      );
    });

    test('XML: спецсимволы в ключах и значениях, name-атрибут', () {
      final tricky = <String, Object?>{
        'a b': 1,
        'a_b': 2,
        'a b ': 3,
        'ключ': 4,
        'с "кавычками" & <угол>': 'значение & < > " \'',
        '<': 5,
        '': 6,
        'xml:lang': 7,
      };
      final xmlText = XmlCodec.encode(tricky);
      expect(xmlText, contains('name="a b"'));
      final decoded = XmlCodec.decode(xmlText);
      expect(decoded, equals(tricky));
    });
  });
}
