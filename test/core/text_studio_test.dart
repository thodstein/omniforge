import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/text/text_studio.dart';

void main() {
  group('TextStudio.regex', () {
    test('regexFindAll: позиции, текст, группы и именованные группы', () {
      final matches = TextStudio.regexFindAll(
        'Привет 123, мир 456',
        r'([А-Яа-я]+)\s+(\d+)',
      );
      expect(matches, hasLength(2));
      expect(matches[0].text, 'Привет 123');
      expect(matches[0].offset, 0);
      expect(matches[0].length, 10);
      expect(matches[0].groups, <String?>['Привет', '123']);
      expect(matches[0].namedGroups, isEmpty);
      expect(matches[1].offset, 12);
      expect(matches[1].text, 'мир 456');
      expect(matches[1].groups, <String?>['мир', '456']);
    });

    test('regexFindAll: именованные группы', () {
      final matches = TextStudio.regexFindAll(
        'код 42',
        r'(?<word>[А-Яа-я]+)\s+(?<num>\d+)',
      );
      expect(matches.single.namedGroups['word'], 'код');
      expect(matches.single.namedGroups['num'], '42');
    });

    test('флаги: регистр, многострочность, точка = перевод строки', () {
      expect(
        TextStudio.regexFindAll('ABC abc', 'abc').map((m) => m.text).toList(),
        <String>['abc'],
      );
      expect(
        TextStudio.regexFindAll(
          'ABC abc',
          'abc',
          caseSensitive: false,
        ).map((m) => m.text).toList(),
        <String>['ABC', 'abc'],
      );
      expect(TextStudio.regexFindAll('a1\nb2', r'^\w').length, 1);
      expect(
        TextStudio.regexFindAll('a1\nb2', r'^\w', multiline: true).length,
        2,
      );
      expect(TextStudio.regexFindAll('a\nb', r'a.b').length, 0);
      expect(TextStudio.regexFindAll('a\nb', r'a.b', dotAll: true).length, 1);
    });

    test(r'regexReplace: $1, ${name}, $0, $$ и только первое совпадение', () {
      expect(
        TextStudio.regexReplace(
          'Привет 123, мир 456',
          r'([А-Яа-я]+)\s+(\d+)',
          r'$2:$1',
        ),
        '123:Привет, 456:мир',
      );
      expect(
        TextStudio.regexReplace(
          'код 42',
          r'(?<word>[А-Яа-я]+)\s+(?<num>\d+)',
          r'${num}-${word}',
        ),
        '42-код',
      );
      expect(TextStudio.regexReplace('abc', 'b', r'[$0$$]'), r'a[b$]c');
      expect(
        TextStudio.regexReplace('a1 a2', r'a(\d)', r'x$1', all: false),
        'x1 a2',
      );
      expect(
        TextStudio.regexReplace('ABC', 'abc', 'x', caseSensitive: false),
        'x',
      );
    });

    test('валидация regex: пустой и некорректный шаблон → FormatException', () {
      expect(
        () => TextStudio.compileRegex(''),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('не может быть пустым'),
          ),
        ),
      );
      expect(
        () => TextStudio.validateRegex('('),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('Некорректное регулярное выражение'),
          ),
        ),
      );
      expect(
        () => TextStudio.regexFindAll('x', '[a-'),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('TextStudio: JSON/YAML/XML', () {
    test('JSON: pretty, minify и validate', () {
      const input = '{ "b": 1, "a": [2, 3] }';
      expect(
        TextStudio.jsonPretty(input),
        '{\n  "b": 1,\n  "a": [\n    2,\n    3\n  ]\n}',
      );
      expect(TextStudio.jsonMinify(input), '{"b":1,"a":[2,3]}');
      final decoded = TextStudio.jsonValidate('{"x":true}') as Map;
      expect(decoded['x'], isTrue);
      expect(
        () => TextStudio.jsonPretty('{'),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('Некорректный JSON'),
          ),
        ),
      );
      expect(
        () => TextStudio.jsonValidate('   '),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('Введите JSON'),
          ),
        ),
      );
    });

    test('YAML: pretty, validate и конвертация JSON↔YAML', () {
      const yamlInput = 'b: 1\na:\n  - x\n  - y\n';
      expect(TextStudio.yamlPretty(yamlInput), contains('a:\n  - x'));
      final decoded = TextStudio.yamlValidate(yamlInput) as Map;
      expect(decoded['b'], 1);
      expect(
        () => TextStudio.yamlValidate('a: [1'),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('Некорректный YAML'),
          ),
        ),
      );
      expect(TextStudio.jsonToYaml('{"a": 1, "b": [2, 3]}'), contains('a: 1'));
      expect(
        TextStudio.yamlToJson('a: 1\nb:\n  - 2\n', pretty: false),
        '{"a":1,"b":[2]}',
      );
      expect(TextStudio.yamlToJson('a: 1'), contains('"a": 1'));
    });

    test('XML: pretty и validate', () {
      expect(
        TextStudio.xmlPretty('<root><a>1</a><b>2</b></root>'),
        '<root>\n  <a>1</a>\n  <b>2</b>\n</root>',
      );
      TextStudio.xmlValidate('<?xml version="1.0"?><root/>');
      expect(
        () => TextStudio.xmlValidate('<root>'),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('Некорректный XML'),
          ),
        ),
      );
    });
  });

  group('TextStudio.diffLines', () {
    test('одинаковые тексты: все строки same, статистика нулевая', () {
      final result = TextStudio.diffLines('a\nb\nc', 'a\nb\nc');
      expect(result.identical, isTrue);
      expect(result.lines, hasLength(3));
      expect(
        result.lines.every((line) => line.kind == DiffLineKind.same),
        isTrue,
      );
      expect(result.added, 0);
      expect(result.removed, 0);
      expect(result.changed, 0);
      expect(result.unchanged, 3);
      expect(result.lines.first.lineA, 1);
      expect(result.lines.first.lineB, 1);
    });

    test('удаление, добавление и замена с номерами строк', () {
      final result = TextStudio.diffLines(
        'первая\nвторая\nтретья\nчетвёртая',
        'первая\nновая\nтретья\nчетвёртая',
      );
      expect(result.identical, isFalse);
      expect(result.unchanged, 3);
      expect(result.removed, 1);
      expect(result.added, 1);
      expect(result.changed, 1);
      final removed = result.lines.where(
        (line) => line.kind == DiffLineKind.removed,
      );
      expect(removed.single.text, 'вторая');
      expect(removed.single.lineA, 2);
      expect(removed.single.lineB, isNull);
      final added = result.lines.where(
        (line) => line.kind == DiffLineKind.added,
      );
      expect(added.single.text, 'новая');
      expect(added.single.lineB, 2);
      expect(added.single.lineA, isNull);
      final formatted = TextStudio.formatDiff(result, withLineNumbers: true);
      expect(formatted, contains('-    2    0 | вторая'));
      expect(formatted, contains('+    0    2 | новая'));
      expect(formatted, contains('  2'));
      final plain = TextStudio.formatDiff(result);
      expect(plain, contains('  первая'));
      expect(plain, contains('- вторая'));
      expect(plain, contains('+ новая'));
    });

    test('пустые тексты и нормализация CRLF', () {
      expect(TextStudio.diffLines('', '').lines, isEmpty);
      final added = TextStudio.diffLines('', 'a\r\nb\r\n');
      expect(added.added, 2);
      expect(added.removed, 0);
      expect(added.lines.map((line) => line.text).toList(), <String>['a', 'b']);
      final removed = TextStudio.diffLines('a\nb', '');
      expect(removed.removed, 2);
      expect(removed.added, 0);
    });
  });

  group('TextStudio.batch', () {
    test('batchTransform применяет функцию к каждому элементу', () {
      final result = TextStudio.batchTransform(<String>[
        ' a ',
        'b',
        ' c',
      ], (value) => value.trim().toUpperCase());
      expect(result, <String>['A', 'B', 'C']);
    });

    test('splitBlocks и batchTransformText по разделителю ---', () {
      expect(TextStudio.splitBlocks('один\n---\nдва\n---\n  \n'), <String>[
        'один',
        'два',
      ]);
      expect(TextStudio.splitBlocks('   '), isEmpty);
      expect(
        TextStudio.batchTransformText('a\n---\nb', (value) => '[$value]'),
        '[a]\n---\n[b]',
      );
    });
  });
}
