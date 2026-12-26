import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/books/book_document.dart';
import 'package:omniforge/core/books/fb2_reader.dart';
import 'package:path/path.dart' as p;

const String _fb2Sample = '''<?xml version="1.0" encoding="UTF-8"?>
<FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0" xmlns:l="http://www.w3.org/1999/xlink">
  <description>
    <title-info>
      <genre>sf</genre>
      <author>
        <first-name>Лев</first-name>
        <middle-name>Николаевич</middle-name>
        <last-name>Толстой</last-name>
      </author>
      <author>
        <nickname>Редактор</nickname>
      </author>
      <book-title>Война и мир</book-title>
      <lang>ru</lang>
    </title-info>
  </description>
  <body>
    <title><p>Том первый</p></title>
    <section>
      <title><p>Глава 1</p></title>
      <epigraph>
        <p>Эпиграф первый</p>
        <p>Второй стих эпиграфа</p>
      </epigraph>
      <p>Первый <emphasis>абзац</emphasis> с <strong>выделением</strong>.</p>
      <p>Второй абзац &amp; &lt;тег&gt;.</p>
      <empty-line/>
      <subtitle>Подзаголовок</subtitle>
      <poem>
        <title><p>Стих</p></title>
        <stanza>
          <v>Строка один</v>
          <v>Строка два</v>
        </stanza>
        <text-author>Автор стиха</text-author>
      </poem>
      <image l:href="#pic.jpg" alt="Портрет"/>
      <section>
        <title><p>Подраздел</p></title>
        <p>Текст подраздела.</p>
      </section>
    </section>
    <section>
      <title><p>Глава 2</p></title>
      <p>Прощай.</p>
      <a l:href="#note1">Сноска</a>
    </section>
  </body>
  <body name="notes">
    <section id="note1">
      <title><p>Примечание</p></title>
      <p>Текст примечания.</p>
    </section>
  </body>
  <binary id="pic.jpg" content-type="image/jpeg">!!!notbase64</binary>
</FictionBook>''';

int? _cp1251Code(int rune) {
  if (rune < 0x80) return rune;
  if (rune >= 0x410 && rune <= 0x42F) return 0xC0 + (rune - 0x410);
  if (rune >= 0x430 && rune <= 0x44F) return 0xE0 + (rune - 0x430);
  const special = <int, int>{
    0x401: 0xA8,
    0x451: 0xB8,
    0x2014: 0x97,
    0x2013: 0x96,
    0x2026: 0x85,
    0x00AB: 0xAB,
    0x00BB: 0xBB,
    0x2116: 0xB9,
  };
  return special[rune];
}

Uint8List _encodeCp1251(String text) {
  final bytes = <int>[];
  for (final rune in text.runes) {
    final code = _cp1251Code(rune);
    if (code == null) {
      throw StateError(
        'Символ U+${rune.toRadixString(16)} не входит в тестовый набор CP1251.',
      );
    }
    bytes.add(code);
  }
  return Uint8List.fromList(bytes);
}

void main() {
  late Directory sandbox;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('omniforge_fb2_test_');
  });

  tearDown(() async {
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  Future<File> writeBytes(String name, List<int> bytes) async {
    final file = File(p.join(sandbox.path, name));
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  test('FB2 UTF-8: метаданные, секции, вложенность, стихи, эпиграфы, ссылки, картинки', () async {
    final file = await writeBytes('sample.fb2', utf8.encode(_fb2Sample));
    final book = await Fb2Reader.read(file);

    expect(book.sourceFormat, 'fb2');
    expect(book.title, 'Война и мир');
    expect(book.authors, <String>['Лев Николаевич Толстой', 'Редактор']);
    expect(book.language, 'ru');
    expect(book.chapters, hasLength(3));
    expect(book.chapters.map((chapter) => chapter.title).toList(), <String>[
      'Глава 1',
      'Глава 2',
      'Примечание',
    ]);
    expect(book.assets, isEmpty);

    final first = book.chapters[0];
    expect(first.html, contains('<blockquote>'));
    expect(first.html, contains('<em>абзац</em>'));
    expect(first.html, contains('<strong>выделением</strong>'));
    expect(first.html, contains('<img src="#pic.jpg" alt="Портрет">'));
    expect(first.html, contains('<h3>Подраздел</h3>'));
    expect(first.text, contains('Эпиграф первый'));
    expect(first.text, contains('Второй стих эпиграфа'));
    expect(first.text, contains('Первый абзац с выделением.'));
    expect(first.text, contains('Второй абзац & <тег>.'));
    expect(first.text, contains('Подзаголовок'));
    expect(first.text, contains('Строка один'));
    expect(first.text, contains('Строка два'));
    expect(first.text, contains('Автор стиха'));
    expect(first.text, contains('Портрет'));
    expect(first.text, contains('Подраздел'));
    expect(first.text, contains('Текст подраздела.'));
    expect(first.text, isNot(contains('notbase64')));

    final firstMarkdown = first.markdownBody;
    expect(firstMarkdown, contains('> Эпиграф первый'));
    expect(firstMarkdown, contains('*абзац*'));
    expect(firstMarkdown, contains('**выделением**'));
    expect(firstMarkdown, contains('#### Подзаголовок'));
    expect(firstMarkdown, contains('#### Стих'));
    expect(firstMarkdown, contains('Строка один'));
    expect(firstMarkdown, contains('Строка два'));
    expect(firstMarkdown, contains('![Портрет](#pic.jpg)'));
    expect(firstMarkdown, contains('### Подраздел'));

    final second = book.chapters[1];
    expect(second.text, contains('Прощай.'));
    expect(second.text, contains('Сноска'));
    expect(second.markdownBody, contains('[Сноска](#note1)'));

    final notes = book.chapters[2];
    expect(notes.text, contains('Текст примечания.'));

    final allText = book.toPlainText();
    expect(allText, contains('Война и мир'));
    expect(allText, contains('Лев Николаевич Толстой, Редактор'));
    expect(allText, isNot(contains('notbase64')));
  });

  test(
    'FB2 windows-1251: XML-декларация и собственная таблица CP1251',
    () async {
      const xml = '''<?xml version="1.0" encoding="windows-1251"?>
<FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0">
  <description>
    <title-info>
      <author><first-name>Иван</first-name><last-name>Петров</last-name></author>
      <book-title>Привет, мир</book-title>
      <lang>ru</lang>
    </title-info>
  </description>
  <body>
    <section>
      <title><p>Глава</p></title>
      <p>Ёжик и ёлка — №1 «тест».</p>
    </section>
  </body>
</FictionBook>''';
      final file = await writeBytes('cp1251.fb2', _encodeCp1251(xml));
      final book = await Fb2Reader.read(file);
      expect(book.title, 'Привет, мир');
      expect(book.authors, <String>['Иван Петров']);
      expect(book.chapters, hasLength(1));
      expect(book.chapters.single.title, 'Глава');
      expect(book.chapters.single.text, contains('Ёжик и ёлка — №1 «тест».'));

      expect(
        Fb2Reader.decodeWindows1251(<int>[0xCF, 0xF0, 0xE8, 0xE2, 0xE5, 0xF2]),
        'Привет',
      );
      expect(
        Fb2Reader.decodeWindows1251(<int>[0xB8, 0xA8, 0xB9, 0x97, 0xAB, 0xBB]),
        'ёЁ№—«»',
      );
    },
  );

  test(
    'FB2: заголовок по умолчанию из имени файла, если book-title отсутствует',
    () async {
      const xml = '''<?xml version="1.0" encoding="UTF-8"?>
<FictionBook><body><section><p>Только текст.</p></section></body></FictionBook>''';
      final file = await writeBytes('my-book.fb2', utf8.encode(xml));
      final book = await Fb2Reader.read(file);
      expect(book.title, 'my-book');
      expect(book.chapters.single.title, '');
      expect(book.chapters.single.text, contains('Только текст.'));
    },
  );

  test(
    'FB2: ошибки отсутствия файла, XML, корня, кодировки и содержимого',
    () async {
      await expectLater(
        Fb2Reader.read(File(p.join(sandbox.path, 'missing.fb2'))),
        throwsA(
          isA<BookFormatException>().having(
            (error) => error.message,
            'message',
            contains('не найден'),
          ),
        ),
      );

      final invalidXml = await writeBytes(
        'bad.fb2',
        utf8.encode('<FictionBook><body>'),
      );
      await expectLater(
        Fb2Reader.read(invalidXml),
        throwsA(isA<BookFormatException>()),
      );

      final wrongRoot = await writeBytes(
        'wrong.fb2',
        utf8.encode('<html><body>not fb2</body></html>'),
      );
      await expectLater(
        Fb2Reader.read(wrongRoot),
        throwsA(
          isA<BookFormatException>().having(
            (error) => error.message,
            'message',
            contains('не является FB2'),
          ),
        ),
      );

      final badEncoding = await writeBytes(
        'koi8.fb2',
        ascii.encode(
          '<?xml version="1.0" encoding="koi8-r"?><FictionBook><body><section><p>x</p></section></body></FictionBook>',
        ),
      );
      await expectLater(
        Fb2Reader.read(badEncoding),
        throwsA(
          isA<BookFormatException>().having(
            (error) => error.message,
            'message',
            contains('кодировка'),
          ),
        ),
      );

      final noBody = await writeBytes(
        'nobody.fb2',
        utf8.encode(
          '<?xml version="1.0" encoding="UTF-8"?><FictionBook><description/></FictionBook>',
        ),
      );
      await expectLater(
        Fb2Reader.read(noBody),
        throwsA(
          isA<BookFormatException>().having(
            (error) => error.message,
            'message',
            contains('body'),
          ),
        ),
      );

      final emptySections = await writeBytes(
        'empty.fb2',
        utf8.encode(
          '<?xml version="1.0" encoding="UTF-8"?><FictionBook><body><section/></body></FictionBook>',
        ),
      );
      await expectLater(
        Fb2Reader.read(emptySections),
        throwsA(
          isA<BookFormatException>().having(
            (error) => error.message,
            'message',
            contains('глав'),
          ),
        ),
      );
    },
  );
}
