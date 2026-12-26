import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/books/book_document.dart';

void main() {
  group('BookHtml: HTML → Markdown/Text', () {
    const html = '''
<html>
<head>
  <title>Скрытый заголовок</title>
  <style>p { color: red; }</style>
  <script>alert("bad")</script>
</head>
<body>
  <h1>Заголовок &laquo;книги&raquo;</h1>
  <p>Текст&nbsp;&mdash; <strong>жирный</strong> и <em>курсив</em>.<br/>Вторая строка &amp; ещё.</p>
  <ul><li>Один</li><li>Два</li></ul>
  <ol><li>Первый</li><li>Второй</li></ol>
  <blockquote><p>Цитата</p></blockquote>
  <hr/>
  <p><a href="https://example.com">Ссылка</a> <img src="pic.png" alt="Картинка"/></p>
</body>
</html>
''';

    test(
      'Markdown: заголовки, абзацы, br, списки, цитаты, hr, ссылки, img alt',
      () {
        final markdown = BookHtml.toMarkdown(html);
        expect(markdown, contains('# Заголовок «книги»'));
        expect(markdown, contains('Текст — **жирный** и *курсив*.'));
        expect(markdown, contains('  \nВторая строка & ещё.'));
        expect(markdown, contains('- Один'));
        expect(markdown, contains('- Два'));
        expect(markdown, contains('1. Первый'));
        expect(markdown, contains('2. Второй'));
        expect(markdown, contains('> Цитата'));
        expect(markdown, contains('---'));
        expect(markdown, contains('[Ссылка](https://example.com)'));
        expect(markdown, contains('![Картинка](pic.png)'));
        expect(markdown, isNot(contains('alert')));
        expect(markdown, isNot(contains('color: red')));
        expect(markdown, isNot(contains('Скрытый заголовок')));
      },
    );

    test('простой текст: без разметки, script/style вырезаны', () {
      final text = BookHtml.toPlainText(html);
      expect(text, contains('Заголовок «книги»'));
      expect(text, contains('Текст — жирный и курсив.'));
      expect(text, contains('\nВторая строка & ещё.'));
      expect(text, contains('Один'));
      expect(text, contains('Два'));
      expect(text, contains('Первый'));
      expect(text, contains('Второй'));
      expect(text, contains('Цитата'));
      expect(text, contains('Ссылка (https://example.com)'));
      expect(text, contains('Картинка'));
      expect(text, isNot(contains('**')));
      expect(text, isNot(contains('alert')));
      expect(text, isNot(contains('color: red')));
      expect(text, isNot(contains('Скрытый заголовок')));
      expect(text, isNot(contains('<p>')));
    });

    test('HTML-сущности: именованные, десятичные и hex', () {
      expect(
        BookHtml.decodeEntities(
          '&lt;tag&gt; &amp; &#1046; &#x41; &laquo;цитата&raquo; &copy; &unknown;',
        ),
        '<tag> & Ж A «цитата» © &unknown;',
      );
      expect(
        BookHtml.toPlainText(
          '<p>&#1055;&#1088;&#1080;&#1074;&#1077;&#1090; &#x2116; 1</p>',
        ),
        'Привет № 1',
      );
      expect(BookHtml.decodeEntities('&nbsp;'), '\u00A0');
    });

    test('вложенные списки, ссылки без href, img без src', () {
      const source =
          '<ul><li>Внешний<ul><li>Вложенный</li></ul></li></ul>'
          '<p><a>Текст</a> <img alt="Только alt"/></p>';
      final markdown = BookHtml.toMarkdown(source);
      expect(markdown, contains('- Внешний'));
      expect(markdown, contains('  - Вложенный'));
      expect(markdown, contains('Текст'));
      expect(markdown, contains('Только alt'));

      final plain = BookHtml.toPlainText(source);
      expect(plain, contains('Внешний'));
      expect(plain, contains('Вложенный'));
      expect(plain, contains('Только alt'));
    });

    test('br, blockquote и pre/code', () {
      const source =
          '<p>Строка 1<br>Строка 2</p>'
          '<blockquote><p>Первая</p><p>Вторая</p></blockquote>'
          '<pre><code>a &lt; b\n  отступ</code></pre>';
      final markdown = BookHtml.toMarkdown(source);
      expect(markdown, contains('Строка 1  \nСтрока 2'));
      expect(markdown, contains('> Первая\n>\n> Вторая'));
      expect(markdown, contains('```\na < b\n  отступ\n```'));

      final plain = BookHtml.toPlainText(source);
      expect(plain, contains('Строка 1\nСтрока 2'));
      expect(plain, contains('Первая'));
      expect(plain, contains('Вторая'));
      expect(plain, contains('a < b\n  отступ'));
    });

    test('незакрытые теги не приводят к падению', () {
      const source = '<p>Первый<p>Второй <strong>жирный';
      final markdown = BookHtml.toMarkdown(source);
      expect(markdown, contains('Первый'));
      expect(markdown, contains('Второй'));
      expect(markdown, contains('**жирный**'));
    });

    test('escapeHtml экранирует спецсимволы', () {
      expect(
        BookHtml.escapeHtml('<a href="x">&\'</a>'),
        '&lt;a href=&quot;x&quot;&gt;&amp;&#39;&lt;/a&gt;',
      );
    });
  });

  group('BookDocument и BookChapter', () {
    test('BookChapter.fromHtml и markdownBody/plainBody', () {
      final chapter = BookChapter.fromHtml(
        '<h3>Раздел</h3><p>Текст <em>курсив</em></p>',
        title: 'Глава',
      );
      expect(chapter.title, 'Глава');
      expect(chapter.html, contains('<em>курсив</em>'));
      expect(chapter.text, contains('Раздел'));
      expect(chapter.text, contains('Текст курсив'));
      expect(chapter.markdownBody, contains('### Раздел'));
      expect(chapter.markdownBody, contains('*курсив*'));

      const fallbackChapter = BookChapter(
        title: 'Без текста',
        html: '<p>Из HTML</p>',
      );
      expect(fallbackChapter.plainBody, 'Из HTML');
      expect(fallbackChapter.markdownBody, 'Из HTML');

      const textOnly = BookChapter(title: 'T', text: 'Готовый текст');
      expect(textOnly.plainBody, 'Готовый текст');
      expect(textOnly.markdownBody, 'Готовый текст');
    });

    test('toPlainText / toMarkdown / toHtml и вложенные данные', () {
      final cover = Uint8List.fromList(<int>[1, 2, 3, 4]);
      final book = BookDocument(
        title: 'Книга <1> & "тест"',
        authors: const <String>['Иван Автор', 'Пётр Соавтор'],
        language: 'ru',
        sourceFormat: 'epub',
        coverAssetPath: 'OEBPS/images/cover.png',
        assets: <BookAsset>[
          BookAsset(
            path: 'OEBPS/images/cover.png',
            bytes: cover,
            mediaType: 'image/png',
          ),
        ],
        chapters: <BookChapter>[
          BookChapter.fromHtml(
            '<h3>Раздел</h3><p>Текст <em>курсив</em></p>',
            title: 'Глава первая',
          ),
          const BookChapter(
            title: 'Глава вторая',
            text: 'Опасно <tag> & "кавычки"\n\nВторой абзац',
          ),
        ],
      );

      expect(book.authorLine, 'Иван Автор, Пётр Соавтор');
      expect(book.coverAsset, isNotNull);
      expect(book.coverAsset!.bytes, cover);
      expect(book.hasContent, isTrue);
      expect(book.displayTitle, 'Книга <1> & "тест"');

      final plain = book.toPlainText();
      expect(
        plain,
        startsWith('Книга <1> & "тест"\n\nИван Автор, Пётр Соавтор'),
      );
      expect(plain, contains('Глава первая'));
      expect(plain, contains('Текст курсив'));
      expect(plain, contains('Глава вторая'));
      expect(plain, contains('Опасно <tag> & "кавычки"'));
      expect(plain, endsWith('\n'));

      final markdown = book.toMarkdown();
      expect(markdown, contains('# Книга <1> & "тест"'));
      expect(markdown, contains('*Иван Автор, Пётр Соавтор*'));
      expect(markdown, contains('## Глава первая'));
      expect(markdown, contains('### Раздел'));
      expect(markdown, contains('*курсив*'));
      expect(markdown, contains('## Глава вторая'));
      expect(markdown, contains('Второй абзац'));

      final html = book.toHtml();
      expect(html, startsWith('<!DOCTYPE html>'));
      expect(html, contains('<html lang="ru">'));
      expect(html, contains('<meta charset="utf-8">'));
      expect(
        html,
        contains('<title>Книга &lt;1&gt; &amp; &quot;тест&quot;</title>'),
      );
      expect(html, contains('<h1>Книга &lt;1&gt; &amp; &quot;тест&quot;</h1>'));
      expect(html, contains('<p class="authors">Иван Автор, Пётр Соавтор</p>'));
      expect(html, contains('<h2>Глава первая</h2>'));
      expect(html, contains('<h2>Глава вторая</h2>'));
      expect(
        html,
        contains('<p>Опасно &lt;tag&gt; &amp; &quot;кавычки&quot;</p>'),
      );
      expect(html, isNot(contains('<tag>')));
    });

    test('пустая книга: displayTitle и пустые тексты', () {
      const book = BookDocument();
      expect(book.displayTitle, BookDocument.untitled);
      expect(book.toPlainText(), '');
      expect(book.toMarkdown(), '');
      expect(book.hasContent, isFalse);
      expect(book.coverAsset, isNull);
      final html = book.toHtml();
      expect(html, contains('<!DOCTYPE html>'));
      expect(html, contains('<body>'));
    });

    test('coverAsset находит обложку по имени файла без coverAssetPath', () {
      final book = BookDocument(
        title: 'T',
        assets: <BookAsset>[
          BookAsset(
            path: 'img/cover-01.jpg',
            bytes: Uint8List.fromList(<int>[9]),
            mediaType: 'image/jpeg',
          ),
          BookAsset(
            path: 'img/other.jpg',
            bytes: Uint8List.fromList(<int>[8]),
            mediaType: 'image/jpeg',
          ),
        ],
      );
      expect(book.coverAsset?.path, 'img/cover-01.jpg');
    });
  });
}
