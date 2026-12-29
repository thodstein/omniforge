import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/ocr/markdown_writer.dart';
import 'package:omniforge/core/ocr/ocr_models.dart';
import 'package:omniforge/core/ocr/table_extractor.dart';
import 'package:omniforge/core/ocr/text_layout.dart';

OcrTextBlock _block(
  String text,
  double left,
  double top,
  double right,
  double bottom, {
  int pageIndex = 0,
}) {
  return OcrTextBlock(
    text: text,
    left: left,
    top: top,
    right: right,
    bottom: bottom,
    score: 0.9,
    pageIndex: pageIndex,
  );
}

OcrDocumentResult _doc(List<OcrPageResult> pages) {
  return OcrDocumentResult(pages: pages, engineId: 'test-ocr', language: 'ru');
}

void main() {
  test('Markdown: заголовки h1–h4, абзацы, списки, цитаты и таблица', () {
    final page = OcrPageResult(
      width: 1000,
      height: 1400,
      blocks: <OcrTextBlock>[
        _block('Отчёт за 2026 год', 40, 20, 320, 56),
        _block('Раздел первый', 40, 80, 260, 104),
        _block('Подраздел', 40, 120, 220, 138),
        _block('Примечание', 40, 150, 200, 164),
        _block('Это длинный абзац,', 40, 180, 240, 192),
        _block('который переносится', 40, 194, 240, 206),
        _block('на следующую строку.', 40, 208, 250, 220),
        _block('Второй абзац.', 40, 250, 180, 262),
        _block('• Пункт один', 40, 280, 180, 292),
        _block('• Пункт два', 40, 294, 180, 306),
        _block('1) Нумерованный', 40, 308, 210, 320),
        _block('> Важная цитата', 40, 340, 200, 352),
        _block('> Вторая строка', 40, 354, 200, 366),
      ],
    );
    final table = ExtractedTable(
      pageIndex: 0,
      rows: <List<String>>[
        <String>['Имя', 'Сумма'],
        <String>['Иванов|Петров', '1 000'],
        <String>['Лист\nА4', '2.5'],
      ],
      confidence: 0.9,
    );

    final markdown = MarkdownWriter.fromOcrDocument(
      _doc(<OcrPageResult>[page]),
      tables: <ExtractedTable>[table],
    );

    expect(
      markdown,
      '# Отчёт за 2026 год\n\n'
      '## Раздел первый\n\n'
      '### Подраздел\n\n'
      '#### Примечание\n\n'
      'Это длинный абзац, который переносится на следующую строку.\n\n'
      'Второй абзац.\n\n'
      '- Пункт один\n'
      '- Пункт два\n'
      '1. Нумерованный\n\n'
      '> Важная цитата\n'
      '> Вторая строка\n\n'
      '| Имя | Сумма |\n'
      '| --- | --- |\n'
      r'| Иванов\|Петров | 1 000 |'
      '\n'
      '| Лист А4 | 2.5 |',
    );
    expect(markdown.contains('# '), isTrue);
    expect(markdown.contains('## \n'), isFalse);
  });

  test('Markdown: переносы строк, layout и MarkdownExport', () {
    final page = OcrPageResult(
      width: 800,
      height: 1000,
      blocks: <OcrTextBlock>[
        _block('Информа-', 40, 40, 140, 52),
        _block('ция продолжается.', 40, 54, 240, 66),
        _block('Санкт-', 40, 68, 120, 80),
        _block('Петербург.', 40, 82, 180, 94),
      ],
    );
    final doc = _doc(<OcrPageResult>[page]);
    const layout = TextLayoutEngine(lineGapFactor: 0.6);
    final markdown = MarkdownWriter.fromOcrDocument(doc, layout: layout);
    expect(markdown, 'Информация продолжается. Санкт-Петербург.');
    expect(MarkdownExport.fromOcrDocument(doc, layout: layout), markdown);
    expect(
      () => MarkdownWriter.fromOcrDocument(
        doc,
        layout: const TextLayoutEngine(lineGapFactor: -1),
      ),
      throwsA(isA<ArgumentError>()),
    );
  });

  test('Markdown: заголовок вверху по позиции и отсутствие ложных '
      'заголовков', () {
    final headingDoc = _doc(<OcrPageResult>[
      OcrPageResult(
        width: 800,
        height: 1000,
        blocks: <OcrTextBlock>[
          _block('Верхний заголовок', 40, 20, 300, 40),
          _block('Обычный текст один.', 40, 70, 260, 86),
          _block('Обычный текст два.', 40, 100, 260, 116),
          _block('Обычный текст три.', 40, 130, 260, 146),
        ],
      ),
    ]);
    final markdown = MarkdownWriter.fromOcrDocument(headingDoc);
    expect(markdown, startsWith('## Верхний заголовок\n\n'));

    final plainDoc = _doc(<OcrPageResult>[
      OcrPageResult(
        width: 800,
        height: 1000,
        blocks: <OcrTextBlock>[
          _block('Первая строка.', 40, 40, 260, 52),
          _block('Вторая строка.', 40, 54, 260, 66),
          _block('Третья строка.', 40, 68, 260, 80),
        ],
      ),
    ]);
    final plain = MarkdownWriter.fromOcrDocument(plainDoc);
    expect(plain, 'Первая строка. Вторая строка. Третья строка.');
    expect(plain.contains('#'), isFalse);
  });

  test('Markdown: экранирование pipe, выравнивание строк и пустые секции', () {
    final table = ExtractedTable(
      pageIndex: 0,
      rows: <List<String>>[
        <String>['A', 'B', 'C'],
        <String>['x|y', 'a\nb'],
      ],
      confidence: 0.8,
    );
    final doc = _doc(<OcrPageResult>[
      const OcrPageResult(width: 600, height: 800, blocks: <OcrTextBlock>[]),
    ]);
    final markdown = MarkdownWriter.fromOcrDocument(
      doc,
      tables: <ExtractedTable>[table],
    );
    expect(
      markdown,
      '| A | B | C |\n'
      '| --- | --- | --- |\n'
      r'| x\|y | a b |  |',
    );

    final emptyTable = ExtractedTable(
      pageIndex: 0,
      rows: <List<String>>[
        <String>['', ''],
        <String>['', ''],
      ],
      confidence: 0,
    );
    expect(
      MarkdownWriter.fromOcrDocument(doc, tables: <ExtractedTable>[emptyTable]),
      isEmpty,
    );
    expect(
      MarkdownWriter.fromOcrDocument(_doc(const <OcrPageResult>[])),
      isEmpty,
    );
  });

  test('Markdown: таблица без совпадающей страницы добавляется в конец', () {
    final page = OcrPageResult(
      width: 600,
      height: 800,
      blocks: <OcrTextBlock>[_block('Текст страницы.', 40, 40, 200, 52)],
    );
    final foreignTable = ExtractedTable(
      pageIndex: 7,
      rows: <List<String>>[
        <String>['X', 'Y'],
        <String>['1', '2'],
      ],
      confidence: 0.7,
    );
    final markdown = MarkdownWriter.fromOcrDocument(
      _doc(<OcrPageResult>[page]),
      tables: <ExtractedTable>[foreignTable],
    );
    expect(
      markdown,
      'Текст страницы.\n\n'
      '| X | Y |\n'
      '| --- | --- |\n'
      '| 1 | 2 |',
    );
  });

  test('Markdown: режим multi_para сохраняет колонки, заголовок и список', () {
    final page = OcrPageResult(
      width: 1000,
      height: 1400,
      blocks: <OcrTextBlock>[
        _block('Заголовок отчёта', 40, 20, 320, 60),
        _block('Левый абзац первая строка,', 40, 100, 430, 120),
        _block('продолжение слева.', 40, 122, 300, 142),
        _block('• Первый пункт', 40, 160, 300, 180),
        _block('• Второй пункт', 40, 182, 300, 202),
        _block('Правый абзац первая строка,', 560, 100, 800, 120),
        _block('продолжение справа.', 560, 122, 760, 142),
      ],
    );
    final table = ExtractedTable(
      pageIndex: 0,
      rows: <List<String>>[
        <String>['A', 'B'],
        <String>['1', '2'],
      ],
      confidence: 0.9,
    );
    final markdown = MarkdownWriter.fromOcrDocument(
      _doc(<OcrPageResult>[page]),
      mode: OcrTextLayoutMode.multiPara,
      tables: <ExtractedTable>[table],
    );
    expect(
      markdown,
      '# Заголовок отчёта\n\n'
      'Левый абзац первая строка, продолжение слева.\n\n'
      '- Первый пункт\n'
      '- Второй пункт\n\n'
      'Правый абзац первая строка, продолжение справа.\n\n'
      '| A | B |\n'
      '| --- | --- |\n'
      '| 1 | 2 |',
    );
    expect(
      MarkdownExport.fromOcrDocument(
        _doc(<OcrPageResult>[page]),
        mode: OcrTextLayoutMode.multiPara,
        tables: <ExtractedTable>[table],
      ),
      markdown,
    );
  });

  test('Markdown: режимы строк и none не склеивают абзацы', () {
    final page = OcrPageResult(
      width: 800,
      height: 600,
      blocks: <OcrTextBlock>[
        _block('Первая строка.', 40, 40, 220, 56),
        _block('Вторая строка.', 40, 60, 220, 76),
      ],
    );
    final doc = _doc(<OcrPageResult>[page]);
    expect(
      MarkdownWriter.fromOcrDocument(doc, mode: OcrTextLayoutMode.singleLine),
      'Первая строка.\n\nВторая строка.',
    );
    expect(
      MarkdownWriter.fromOcrDocument(doc, mode: OcrTextLayoutMode.none),
      'Первая строка.\n\nВторая строка.',
    );

    final columns = OcrPageResult(
      width: 800,
      height: 600,
      blocks: <OcrTextBlock>[
        _block('Левая строка.', 40, 40, 220, 56),
        _block('Правая строка.', 520, 40, 700, 56),
      ],
    );
    expect(
      MarkdownWriter.fromOcrDocument(
        _doc(<OcrPageResult>[columns]),
        mode: OcrTextLayoutMode.multiLine,
      ),
      'Левая строка.\n\nПравая строка.',
    );
    expect(
      MarkdownWriter.fromOcrDocument(
        _doc(<OcrPageResult>[page]),
        layout: const TextLayoutEngine(),
      ),
      'Первая строка. Вторая строка.',
    );
  });

  test('Markdown: режим single_code выводит блок кода с отступами', () {
    final page = OcrPageResult(
      width: 800,
      height: 600,
      blocks: <OcrTextBlock>[
        _block('void main() {', 40, 40, 180, 60),
        _block("print('hi');", 80, 64, 180, 84),
        _block('}', 40, 88, 60, 108),
      ],
    );
    final markdown = MarkdownWriter.fromOcrDocument(
      _doc(<OcrPageResult>[page]),
      mode: OcrTextLayoutMode.singleCode,
    );
    expect(
      markdown,
      '```\n'
      'void main() {\n'
      "  print('hi');\n"
      '}\n'
      '```',
    );
  });
}
