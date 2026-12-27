import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/pdf/pdf_extraction.dart';
import 'package:omniforge/engines/pdf/pdf_engine.dart';

PdfTextLine _line(
  String text,
  double x,
  double y, {
  double width = 60,
  double height = 10,
  int pageIndex = 0,
}) {
  return PdfTextLine(
    pageIndex: pageIndex,
    text: text,
    x: x,
    y: y,
    width: width,
    height: height,
  );
}

void main() {
  group('PdfTextExport', () {
    test('нормализация страниц: CRLF→LF, form feed, пустые края', () {
      const raw =
          'Первая строка  \r\nВторая\r\n\r\n\f\r\nСтраница 2\r\n\r\n\f\r\n';
      expect(PdfTextExport.hasText(raw), isTrue);
      expect(PdfTextExport.pagesOf(raw), <String>[
        'Первая строка\nВторая',
        'Страница 2',
      ]);

      expect(PdfTextExport.hasText(' \r\n \f \t \f '), isFalse);
      expect(PdfTextExport.pagesOf(' \f '), isEmpty);
      // Внутренняя пустая страница сохраняется.
      expect(PdfTextExport.pagesOf('A\f\fC'), <String>['A', '', 'C']);
    });

    test('toPlainText: страницы через form feed на отдельной строке', () {
      expect(
        PdfTextExport.toPlainText('Первая\r\n\fВторая'),
        'Первая\n\f\nВторая\n',
      );
      expect(PdfTextExport.toPlainText('Одна страница'), 'Одна страница\n');
      expect(PdfTextExport.toPlainText(''), '');
    });

    test('toMarkdown: заголовок и разделитель страниц ---', () {
      const raw = 'Стр. 1\fСтр. 2';
      expect(
        PdfTextExport.toMarkdown(raw, title: 'Отчёт  2026\nгод'),
        '# Отчёт 2026 год\n\nСтр. 1\n\n---\n\nСтр. 2\n',
      );
      expect(
        PdfTextExport.toMarkdown('Одна', title: '  '),
        '# Документ\n\nОдна\n',
      );
    });

    test('toHtml: валидный каркас, экранирование и <hr> между страницами', () {
      const raw = '<script>alert("x")</script> & Co\fВторая \'строка\'';
      final html = PdfTextExport.toHtml(raw, title: 'Отчёт <1>');
      expect(html, startsWith('<!doctype html>\n<html lang="ru">\n'));
      expect(html, contains('<meta charset="utf-8">'));
      expect(html, contains('<title>Отчёт &lt;1&gt;</title>'));
      expect(html, contains('<h1>Отчёт &lt;1&gt;</h1>'));
      expect(
        html,
        contains(
          '<pre>&lt;script&gt;alert(&quot;x&quot;)&lt;/script&gt; &amp; Co</pre>',
        ),
      );
      expect(html, contains('<hr>'));
      expect(html, contains('<pre>Вторая &#39;строка&#39;</pre>'));
      expect(html, isNot(contains('<script>')));
      expect(html, endsWith('</body>\n</html>\n'));

      expect(PdfTextExport.htmlEscape('&<>"\'`'), '&amp;&lt;&gt;&quot;&#39;`');
    });
  });

  group('PdfTableExtractor', () {
    test('строки по y, колонки по x-разрывам и 2+ пробелам, CSV', () {
      final structured = PdfStructuredText(
        pages: <PdfTextPage>[
          PdfTextPage(
            pageIndex: 0,
            width: 595,
            height: 842,
            lines: <PdfTextLine>[
              _line('Заголовок раздела', 40, 80, width: 120),
              _line('Наименование', 40, 100, width: 90),
              _line('Кол-во', 200, 100.5, width: 40),
              _line('Цена', 300, 101, width: 30),
              _line('Товар А', 40, 120, width: 60),
              _line('2', 205, 120, width: 8),
              _line('100,00', 300, 121, width: 36),
              _line('Итого:', 40, 140, width: 40),
              _line('200,00', 300, 140, width: 40),
              _line('Позиция    Количество', 40, 160, width: 180),
              _line('Товар "Б", шт    3    300', 40, 180, width: 200),
            ],
          ),
          PdfTextPage(
            pageIndex: 1,
            width: 595,
            height: 842,
            lines: <PdfTextLine>[
              _line('A', 40, 50, width: 10, pageIndex: 1),
              _line('B', 120, 50, width: 10, pageIndex: 1),
              _line('C', 200, 50, width: 10, pageIndex: 1),
            ],
          ),
        ],
      );
      final result = PdfTableExtractor.extract(structured);
      expect(result.hasTables, isTrue);
      expect(result.columnCount, 3);
      expect(result.tablePages, 2);
      expect(result.rowCount, 6);
      expect(result.rows[0].pageNumber, 1);
      expect(result.rows[0].rowNumber, 1);
      expect(result.rows[0].cells, <String>['Наименование', 'Кол-во', 'Цена']);
      expect(result.rows[1].cells, <String>['Товар А', '2', '100,00']);
      expect(result.rows[2].cells, <String>['Итого:', '200,00', '']);
      expect(result.rows[3].cells, <String>['Позиция', 'Количество', '']);
      expect(result.rows[4].cells, <String>['Товар "Б", шт', '3', '300']);
      expect(result.rows[5].pageNumber, 2);
      expect(result.rows[5].cells, <String>['A', 'B', 'C']);

      final bytes = result.toCsvBytes();
      expect(bytes.sublist(0, 3), <int>[0xEF, 0xBB, 0xBF]);
      final csv = result.toCsv();
      expect(csv, startsWith('page,row,column_1,column_2,column_3\r\n'));
      expect(csv, contains('1,1,Наименование,Кол-во,Цена\r\n'));
      expect(csv, contains('1,2,Товар А,2,"100,00"\r\n'));
      expect(csv, contains('1,3,Итого:,"200,00",\r\n'));
      expect(csv, contains('1,5,"Товар ""Б"", шт",3,300\r\n'));
      expect(csv, contains('2,1,A,B,C\r\n'));
    });

    test('близкие фрагменты на одной строке склеиваются в одну ячейку', () {
      final structured = PdfStructuredText(
        pages: <PdfTextPage>[
          PdfTextPage(
            pageIndex: 0,
            width: 595,
            height: 842,
            lines: <PdfTextLine>[
              // «ООО» + «Ромашка» с разрывом 4 pt ≤ 12 → одна ячейка.
              _line('ООО', 40, 100, width: 20),
              _line('Ромашка', 64, 100, width: 40),
              _line('100', 220, 100, width: 20),
              _line('АО', 40, 120, width: 16),
              _line('Вектор', 60, 120, width: 36),
              _line('200', 220, 120, width: 20),
            ],
          ),
        ],
      );
      final result = PdfTableExtractor.extract(structured);
      expect(result.columnCount, 2);
      expect(result.rowCount, 2);
      expect(result.rows[0].cells, <String>['ООО Ромашка', '100']);
      expect(result.rows[1].cells, <String>['АО Вектор', '200']);
    });

    test('одноколоночный текст не считается таблицей', () {
      final structured = PdfStructuredText(
        pages: <PdfTextPage>[
          PdfTextPage(
            pageIndex: 0,
            width: 595,
            height: 842,
            lines: <PdfTextLine>[
              _line('Обычный абзац текста', 40, 100, width: 200),
              _line('Вторая строка абзаца', 40, 120, width: 200),
            ],
          ),
        ],
      );
      final result = PdfTableExtractor.extract(structured);
      expect(result.hasTables, isFalse);
      expect(result.rows, isEmpty);
      expect(result.columnCount, 0);
      expect(result.toCsvBytes(), isEmpty); // пустой результат не пишется
    });

    test('валидация допусков', () {
      const empty = PdfStructuredText(pages: <PdfTextPage>[]);
      expect(
        () => PdfTableExtractor.extract(empty, yTolerance: 0),
        throwsArgumentError,
      );
      expect(
        () => PdfTableExtractor.extract(empty, columnGap: -1),
        throwsArgumentError,
      );
      expect(PdfTableExtractor.extract(empty).hasTables, isFalse);
    });
  });
}
