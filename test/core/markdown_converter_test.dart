import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/books/books.dart';
import 'package:omniforge/core/data/structured_data.dart';
import 'package:omniforge/core/markdown/markdown.dart';
import 'package:omniforge/core/mail/email_message.dart';
import 'package:omniforge/core/pdf/pdf_overlay_builder.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    PdfFonts.loader = (asset) async {
      final bytes = await File(asset).readAsBytes();
      return ByteData.sublistView(bytes);
    };
    PdfFonts.resetCache();
  });

  group('HtmlToMarkdown', () {
    test('заголовки, абзацы, форматирование, ссылки, изображения, списки', () {
      const html = '''
<html><head><title>Скрытый</title><style>p{color:red}</style></head>
<body>
  <h1>Заголовок</h1>
  <p>Текст с <strong>жирным</strong>, <em>курсивом</em>, <code>кодом</code> и
  <a href="https://example.com" title="Пример">ссылкой</a>.<br>Вторая строка.</p>
  <ul>
    <li>Первый</li>
    <li>Второй
      <ul><li>Вложенный</li></ul>
    </li>
  </ul>
  <ol start="3"><li>Третий</li><li>Четвёртый</li></ol>
  <blockquote><p>Цитата</p></blockquote>
  <pre><code class="language-dart">void main() {\n  print('ok');\n}</code></pre>
  <hr>
  <p><img src="pic.png" alt="Картинка" title="Подпись"></p>
  <p><input type="checkbox" checked> Готово</p>
</body></html>
''';
      final markdown = HtmlToMarkdown.convert(html);
      expect(markdown, contains('# Заголовок'));
      expect(markdown, contains('**жирным**'));
      expect(markdown, contains('*курсивом*'));
      expect(markdown, contains('`кодом`'));
      expect(markdown, contains('[ссылкой](https://example.com "Пример")'));
      expect(markdown, contains('  \nВторая строка.'));
      expect(markdown, contains('- Первый'));
      expect(markdown, contains('- Второй'));
      expect(markdown, contains('  - Вложенный'));
      expect(markdown, contains('3. Третий'));
      expect(markdown, contains('4. Четвёртый'));
      expect(markdown, contains('> Цитата'));
      expect(markdown, contains('```dart'));
      expect(markdown, contains("void main() {"));
      expect(markdown, contains('---'));
      expect(markdown, contains('![Картинка](pic.png "Подпись")'));
      expect(markdown, isNot(contains('Скрытый')));
      expect(markdown, isNot(contains('color:red')));
    });

    test('таблицы: GFM-заголовок, выравнивание, colspan, экранирование', () {
      const html = '''
<table>
  <caption>Отчёт</caption>
  <thead><tr><th align="left">Имя</th><th align="center">Сумма</th><th align="right">Доля</th></tr></thead>
  <tbody>
    <tr><td>Иван</td><td>100 | 200</td><td>50%</td></tr>
    <tr><td colspan="2">Объединено</td><td>100%</td></tr>
  </tbody>
</table>
''';
      final markdown = HtmlToMarkdown.convert(html);
      expect(markdown, contains('**Отчёт**'));
      expect(markdown, contains('| Имя | Сумма | Доля |'));
      expect(markdown, contains('| :--- | :---: | ---: |'));
      expect(markdown, contains(r'100 \| 200'));
      expect(markdown, contains('| Объединено |  | 100% |'));
    });

    test(
      'безопасность: скрипты/стили/on*-атрибуты и javascript: удаляются',
      () {
        const html =
            '<p onclick="evil()">Текст<script>alert(1)</script>'
            '<a href="javascript:alert(2)">плохая</a></p>';
        final markdown = HtmlToMarkdown.convert(html);
        expect(markdown, contains('Текст'));
        expect(markdown, contains('плохая'));
        expect(markdown, isNot(contains('alert')));
        expect(markdown, isNot(contains('javascript')));
        expect(markdown, isNot(contains('onclick')));
      },
    );

    test('toXml даёт корректный XHTML без опасных тегов', () {
      final xml = MarkdownHtml.toXml(
        MarkdownHtml.parseFragmentNodes(
          '<p onclick="x()">Привет <strong>мир</strong><br><img src="a.png" onerror="y()"></p>',
        ).first,
      );
      expect(xml, contains('<strong>мир</strong>'));
      expect(xml, contains('<br />'));
      expect(xml, contains('<img src="a.png" />'));
      expect(xml, isNot(contains('onclick')));
      expect(xml, isNot(contains('onerror')));
    });
  });

  group('MarkdownConverter: из Markdown', () {
    const sample = '''
# Отчёт

Абзац с **жирным**, *курсивом* и `кодом`.

- пункт 1
- пункт 2

| Имя | Значение |
| --- | ---: |
| A | 1 |
| B | 2 |
''';

    test('HTML и текст', () {
      final html = MarkdownConverter.toHtmlDocument(sample);
      expect(html, contains('<!DOCTYPE html>'));
      expect(html, contains('<h1>Отчёт</h1>'));
      expect(html, contains('<strong>жирным</strong>'));
      expect(html, contains('<table>'));
      expect(html, contains('<title>Отчёт</title>'));

      final text = MarkdownConverter.toPlainText(sample);
      expect(text, contains('Отчёт'));
      expect(text, contains('жирным'));
      expect(text, isNot(contains('**')));
      expect(text, isNot(contains('| ---')));
    });

    test('DOCX: OOXML-архив и обратное чтение DocxToMarkdown', () {
      final bytes = MarkdownConverter.toDocx(sample, title: 'Отчёт');
      expect(String.fromCharCodes(bytes.sublist(0, 2)), 'PK');
      final back = DocxToMarkdown.convert(bytes);
      expect(back, contains('# Отчёт'));
      expect(back, contains('**жирным**'));
      expect(back, contains('*курсивом*'));
      expect(back, contains('`кодом`'));
      expect(back, contains('- пункт 1'));
      expect(back, contains('- пункт 2'));
      expect(back, contains('| Имя | Значение |'));
      expect(back, contains('| A | 1 |'));
    });

    test('DOCX: ссылка сохраняется гиперссылкой', () {
      const md = '# Ссылки\n\n[Сайт](https://example.com/page)\n';
      final bytes = MarkdownConverter.toDocx(md);
      final back = DocxToMarkdown.convert(bytes);
      expect(back, contains('[Сайт](https://example.com/page)'));
    });

    test('EPUB: читается EpubReader, заголовок и содержимое на месте', () {
      final bytes = MarkdownConverter.toEpub(sample, title: 'Отчёт');
      final book = EpubReader.readBytes(bytes, sourceName: 'report.epub');
      expect(book.title, 'Отчёт');
      expect(book.chapters, isNotEmpty);
      final markdown = book.toMarkdown();
      expect(markdown, contains('жирным'));
      expect(markdown, contains('пункт 1'));
      expect(markdown, contains('| Имя | Значение |'));
    });

    test('FB2: читается Fb2Reader, секции и текст', () {
      final bytes = MarkdownConverter.toFb2(sample, title: 'Отчёт');
      final book = Fb2Reader.readBytes(bytes, sourceName: 'report.fb2');
      expect(book.title, 'Отчёт');
      final markdown = book.toMarkdown();
      expect(markdown, contains('Отчёт'));
      expect(markdown, contains('жирным'));
      expect(markdown, contains('пункт 1'));
      expect(markdown, contains('A'));
    });

    test('PPTX: OOXML-архив и обратное чтение PptxToMarkdown', () {
      final bytes = MarkdownConverter.toPptx(sample, title: 'Отчёт');
      expect(String.fromCharCodes(bytes.sublist(0, 2)), 'PK');
      final back = PptxToMarkdown.convert(bytes);
      expect(back, contains('## Отчёт'));
      expect(back, contains('жирным'));
      expect(back, contains('пункт 1'));
      expect(back, contains('| Имя | Значение |'));
      expect(back, contains('| A | 1 |'));
    });

    test('PDF: валидный %PDF, %%EOF и страницы', () async {
      final bytes = await MarkdownConverter.toPdf(sample, title: 'Отчёт');
      expect(bytes.length, greaterThan(1000));
      final header = latin1.decode(bytes.sublist(0, 5), allowInvalid: true);
      final tail = latin1.decode(
        bytes.sublist(bytes.length - 16),
        allowInvalid: true,
      );
      expect(header, '%PDF-');
      expect(tail, contains('%%EOF'));
      final text = latin1.decode(bytes, allowInvalid: true);
      expect(RegExp(r'/Type\s*/Page\b').allMatches(text), isNotEmpty);
    });

    test('XLSX/CSV/TSV: извлечение GFM-таблиц и обратное чтение', () {
      final xlsx = MarkdownConverter.toXlsx(sample);
      final back = MarkdownConverter.fromXlsx(xlsx);
      expect(back, contains('| Имя | Значение |'));
      expect(back, contains('| A | 1 |'));
      expect(back, contains('| B | 2 |'));

      final csv = utf8.decode(
        MarkdownConverter.toDelimited(sample, tsv: false),
      );
      expect(csv, contains('Имя,Значение'));
      expect(csv, contains('A,1'));
      final fromCsv = MarkdownConverter.fromDelimited(
        utf8.encode(csv),
        StructuredFormat.csv,
      );
      expect(fromCsv, contains('| Имя | Значение |'));

      final tsv = utf8.decode(MarkdownConverter.toDelimited(sample, tsv: true));
      expect(tsv, contains('Имя\tЗначение'));
    });

    test('пустой/без таблиц Markdown: понятные ошибки', () {
      expect(
        () => MarkdownConverter.toXlsx('# Без таблиц\n\nТекст'),
        throwsA(isA<MarkdownException>()),
      );
      expect(
        () => MarkdownConverter.fromPlainText('  \n\t '),
        throwsA(isA<MarkdownException>()),
      );
      expect(
        () => MarkdownConverter.fromHtml('<html><body></body></html>'),
        throwsA(isA<MarkdownException>()),
      );
    });
  });

  group('MarkdownConverter: в Markdown', () {
    test('JSON/YAML/XML → Markdown: заголовки, списки, таблицы', () {
      final json = utf8.encode(
        jsonEncode(<String, Object?>{
          'Отчёт': <String, Object?>{
            'Автор': 'Иван',
            'Строки': <Map<String, Object?>>[
              <String, Object?>{'Имя': 'A', 'Сумма': 10},
              <String, Object?>{'Имя': 'B', 'Сумма': 20},
            ],
          },
        }),
      );
      final md = MarkdownConverter.fromStructured(json, StructuredFormat.json);
      expect(md, contains('## Отчёт'));
      expect(md, contains('- **Автор**: Иван'));
      expect(md, contains('| Имя | Сумма |'));
      expect(md, contains('| A | 10 |'));

      final yaml = utf8.encode('город: Москва\nгод: 2026\n');
      final fromYaml = MarkdownConverter.fromStructured(
        yaml,
        StructuredFormat.yaml,
      );
      expect(fromYaml, contains('## город'));
      expect(fromYaml, contains('Москва'));

      const xml =
          '<?xml version="1.0" encoding="UTF-8"?><root><name>Тест</name><n>2</n></root>';
      final fromXml = MarkdownConverter.fromStructured(
        utf8.encode(xml),
        StructuredFormat.xml,
      );
      expect(fromXml, contains('Тест'));
    });

    test('EML-письмо (EmailMessage) → Markdown: шапка, тело, вложения', () {
      final message = EmailMessage(
        subject: 'Отчёт за месяц',
        from: const EmailAddress(name: 'Иван', email: 'ivan@example.com'),
        to: const <EmailAddress>[
          EmailAddress(name: 'Мария', email: 'maria@example.com'),
        ],
        date: DateTime.utc(2026, 12, 29, 10, 30),
        htmlBody:
            '<p>Привет, <strong>Мария</strong>!</p><ul><li>Пункт 1</li></ul>',
        attachments: <EmailAttachment>[
          EmailAttachment(
            filename: 'report.pdf',
            contentType: 'application/pdf',
            bytes: Uint8List.fromList(<int>[1, 2, 3]),
            size: 3072,
          ),
        ],
      );
      final md = MarkdownConverter.fromEmail(message);
      expect(md, contains('# Отчёт за месяц'));
      expect(md, contains('- **От:** Иван <ivan@example.com>'));
      expect(md, contains('- **Кому:** Мария <maria@example.com>'));
      expect(md, contains('2026-12-29T10:30:00.000Z'));
      expect(md, contains('**Мария**'));
      expect(md, contains('- Пункт 1'));
      expect(md, contains('## Вложения'));
      expect(md, contains('report.pdf (application/pdf), 3.0 КБ'));
    });

    test('PPTX → Markdown: заголовок слайда, списки, таблица', () {
      final bytes = _minimalPptx();
      final md = MarkdownConverter.fromPptx(bytes);
      expect(md, contains('## Первый слайд'));
      expect(md, contains('Подзаголовок'));
      expect(md, contains('- Пункт A'));
      expect(md, contains('- Пункт B'));
      expect(md, contains('| Колонка | Значение |'));
      expect(md, contains('| X | 42 |'));
      expect(md, contains('## Второй слайд'));
    });

    test('TXT → Markdown: нормализация переводов строк', () {
      final md = MarkdownConverter.fromPlainText('Строка 1\r\nСтрока 2\r\n');
      expect(md, 'Строка 1\nСтрока 2\n');
    });
  });
}

Uint8List _minimalPptx() {
  const presentation =
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<p:presentation xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" '
      'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
      '<p:sldIdLst><p:sldId id="256" r:id="rId1"/><p:sldId id="257" r:id="rId2"/></p:sldIdLst>'
      '</p:presentation>';
  const rels =
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
      '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" Target="slides/slide1.xml"/>'
      '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" Target="slides/slide2.xml"/>'
      '</Relationships>';
  const slide1 =
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<p:sld xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" '
      'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">'
      '<p:cSld><p:spTree>'
      '<p:sp><p:nvSpPr><p:nvPr><p:ph type="title"/></p:nvPr></p:nvSpPr>'
      '<p:txBody><a:p><a:r><a:t>Первый слайд</a:t></a:r></a:p></p:txBody></p:sp>'
      '<p:sp><p:nvSpPr><p:nvPr><p:ph type="subTitle"/></p:nvPr></p:nvSpPr>'
      '<p:txBody><a:p><a:r><a:t>Подзаголовок</a:t></a:r></a:p></p:txBody></p:sp>'
      '<p:sp><p:nvSpPr><p:nvPr><p:ph type="body"/></p:nvPr></p:nvSpPr>'
      '<p:txBody>'
      '<a:p><a:pPr lvl="0"><a:buChar char="•"/></a:pPr><a:r><a:t>Пункт A</a:t></a:r></a:p>'
      '<a:p><a:pPr lvl="0"><a:buChar char="•"/></a:pPr><a:r><a:t>Пункт B</a:t></a:r></a:p>'
      '</p:txBody></p:sp>'
      '<p:graphicFrame><a:graphic><a:graphicData><a:tbl>'
      '<a:tr><a:tc><a:txBody><a:p><a:r><a:t>Колонка</a:t></a:r></a:p></a:txBody></a:tc>'
      '<a:tc><a:txBody><a:p><a:r><a:t>Значение</a:t></a:r></a:p></a:txBody></a:tc></a:tr>'
      '<a:tr><a:tc><a:txBody><a:p><a:r><a:t>X</a:t></a:r></a:p></a:txBody></a:tc>'
      '<a:tc><a:txBody><a:p><a:r><a:t>42</a:t></a:r></a:p></a:txBody></a:tc></a:tr>'
      '</a:tbl></a:graphicData></a:graphic></p:graphicFrame>'
      '</p:spTree></p:cSld></p:sld>';
  const slide2 =
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<p:sld xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" '
      'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">'
      '<p:cSld><p:spTree>'
      '<p:sp><p:nvSpPr><p:nvPr><p:ph type="title"/></p:nvPr></p:nvSpPr>'
      '<p:txBody><a:p><a:r><a:t>Второй слайд</a:t></a:r></a:p></p:txBody></p:sp>'
      '</p:spTree></p:cSld></p:sld>';
  final archive = Archive()
    ..add(ArchiveFile.string('ppt/presentation.xml', presentation))
    ..add(ArchiveFile.string('ppt/_rels/presentation.xml.rels', rels))
    ..add(ArchiveFile.string('ppt/slides/slide1.xml', slide1))
    ..add(ArchiveFile.string('ppt/slides/slide2.xml', slide2));
  return ZipEncoder().encodeBytes(archive);
}
