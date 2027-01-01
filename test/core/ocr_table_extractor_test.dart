import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/ocr/ocr_models.dart';
import 'package:omniforge/core/ocr/table_extractor.dart';

void main() {
  img.Image whiteCanvas(int width, int height) {
    final image = img.Image(width: width, height: height, numChannels: 3);
    img.fill(image, color: img.ColorRgb8(255, 255, 255));
    return image;
  }

  void drawHLine(img.Image image, int x1, int x2, int y) {
    for (var x = x1; x <= x2; x++) {
      image.setPixelRgb(x, y, 0, 0, 0);
      image.setPixelRgb(x, y + 1, 0, 0, 0);
    }
  }

  void drawVLine(img.Image image, int x, int y1, int y2) {
    for (var y = y1; y <= y2; y++) {
      image.setPixelRgb(x, y, 0, 0, 0);
      image.setPixelRgb(x + 1, y, 0, 0, 0);
    }
  }

  OcrTextBlock block(
    String text,
    double left,
    double top,
    double right,
    double bottom, {
    double score = 0.95,
    int pageIndex = 2,
  }) {
    return OcrTextBlock(
      text: text,
      left: left,
      top: top,
      right: right,
      bottom: bottom,
      score: score,
      pageIndex: pageIndex,
    );
  }

  img.Image gridImage() {
    final image = whiteCanvas(700, 420);
    const xBounds = <int>[40, 195, 350, 505, 660];
    const yBounds = <int>[40, 145, 250, 360];
    for (final y in yBounds) {
      drawHLine(image, xBounds.first, xBounds.last, y);
    }
    for (final x in xBounds) {
      drawVLine(image, x, yBounds.first, yBounds.last);
    }
    return image;
  }

  test('таблица 3×4 с линиями сетки, многострочная и пустая ячейки', () {
    final image = gridImage();
    final blocks = <OcrTextBlock>[
      block('Товар', 60, 70, 170, 95),
      block('Кол-во', 210, 70, 330, 95),
      block('Цена', 365, 70, 480, 95),
      block('Сумма', 520, 70, 640, 95),
      block('Бумага', 60, 175, 160, 200),
      block('Лист', 215, 160, 270, 182),
      block('А4', 215, 205, 245, 227),
      block('10', 380, 175, 420, 200),
      block('2 500,00', 530, 175, 630, 200),
      block('Итого', 215, 275, 290, 300),
      block('10', 380, 275, 420, 300),
      block('2 500,00', 530, 275, 630, 300),
    ];

    final tables = TableExtractor.extract(image: image, blocks: blocks);
    expect(tables, hasLength(1));
    final table = tables.single;
    expect(table.pageIndex, 2);
    expect(table.rows, hasLength(3));
    for (final row in table.rows) {
      expect(row, hasLength(4));
    }
    expect(table.rows[0], <String>['Товар', 'Кол-во', 'Цена', 'Сумма']);
    expect(table.rows[1][0], 'Бумага');
    expect(table.rows[1][1], 'Лист\nА4');
    expect(table.rows[1][2], '10');
    expect(table.rows[1][3], '2 500,00');
    expect(table.rows[2], <String>['', 'Итого', '10', '2 500,00']);
    expect(table.cellRects, isNotNull);
    expect(table.cellRects!, hasLength(3));
    expect(table.cellRects![0], hasLength(4));
    expect(table.cellRects![1][1].left, closeTo(195.5, 2));
    expect(table.cellRects![1][1].top, closeTo(145.5, 2));
    expect(table.cellRects![2][3].right, closeTo(660.5, 2));
    expect(table.confidence, closeTo(0.95, 0.001));
  });

  test('таблица без линий: кластеризация строк и колонок 2×3', () {
    final image = whiteCanvas(600, 300);
    final blocks = <OcrTextBlock>[
      block('Имя', 60, 60, 140, 90),
      block('Город', 260, 60, 380, 90),
      block('Балл', 480, 60, 540, 90),
      block('Иван', 60, 130, 130, 160),
      block('Москва', 260, 130, 370, 160),
      block('95', 480, 130, 510, 160),
    ];

    final tables = TableExtractor.extract(image: image, blocks: blocks);
    expect(tables, hasLength(1));
    final table = tables.single;
    expect(table.pageIndex, 2);
    expect(table.rows, <List<String>>[
      <String>['Имя', 'Город', 'Балл'],
      <String>['Иван', 'Москва', '95'],
    ]);
    expect(table.cellRects, isNotNull);
    expect(table.cellRects!, hasLength(2));
    expect(table.cellRects![0], hasLength(3));
    expect(table.confidence, greaterThan(0));
    expect(table.confidence, lessThanOrEqualTo(1));
  });

  test('проза из длинных строк не принимается за таблицу', () {
    final image = whiteCanvas(700, 500);
    final blocks = <OcrTextBlock>[
      block(
        'Это длинная строка обычного текста без признаков таблицы, '
        'которая занимает почти всю ширину страницы.',
        40,
        60,
        660,
        84,
        score: 0.9,
      ),
      block(
        'Второй абзац продолжает повествование и не содержит колонок '
        'или выровненных ячеек.',
        40,
        110,
        650,
        134,
        score: 0.9,
      ),
      block(
        'Третий абзац также оформлен как обычный текст документа '
        'и должен быть отсеян.',
        40,
        160,
        640,
        184,
        score: 0.9,
      ),
      block(
        'Четвёртый абзац завершает прозаический фрагмент и не является '
        'таблицей.',
        40,
        210,
        650,
        234,
        score: 0.9,
      ),
    ];

    final tables = TableExtractor.extract(image: image, blocks: blocks);
    expect(tables, isEmpty);
  });

  test('пустые блоки и пустой текст дают пустой результат', () {
    final image = gridImage();
    expect(
      TableExtractor.extract(image: image, blocks: const <OcrTextBlock>[]),
      isEmpty,
    );
    expect(
      TableExtractor.extract(
        image: image,
        blocks: <OcrTextBlock>[
          block('   ', 60, 70, 170, 95),
          block('\n\t', 210, 70, 330, 95),
        ],
      ),
      isEmpty,
    );
  });

  test('несколько таблиц без линий разделяются по вертикальному разрыву', () {
    final image = whiteCanvas(600, 520);
    final blocks = <OcrTextBlock>[
      block('A', 60, 40, 120, 65),
      block('B', 260, 40, 320, 65),
      block('1', 60, 95, 100, 120),
      block('2', 260, 95, 300, 120),
      block('C', 60, 350, 120, 375),
      block('D', 260, 350, 320, 375),
      block('3', 60, 405, 100, 430),
      block('4', 260, 405, 300, 430),
    ];

    final tables = TableExtractor.extract(image: image, blocks: blocks);
    expect(tables, hasLength(2));
    expect(tables[0].rows, <List<String>>[
      <String>['A', 'B'],
      <String>['1', '2'],
    ]);
    expect(tables[1].rows, <List<String>>[
      <String>['C', 'D'],
      <String>['3', '4'],
    ]);
  });

  test('несколько таблиц с линиями сетки на одном изображении', () {
    final image = whiteCanvas(700, 700);
    void drawGrid(int left, int top) {
      const xs = <int>[0, 120, 240];
      const ys = <int>[0, 70, 140];
      for (final dx in xs) {
        if (dx == 0) {
          drawVLine(image, left, top, top + ys.last);
        } else if (dx == xs.last) {
          drawVLine(image, left + dx, top, top + ys.last);
        } else {
          drawVLine(image, left + dx, top, top + ys.last);
        }
      }
      for (final dy in ys) {
        drawHLine(image, left, left + xs.last, top + dy);
      }
    }

    drawGrid(50, 40);
    drawGrid(50, 380);
    final blocks = <OcrTextBlock>[
      block('H1', 80, 60, 130, 85),
      block('H2', 200, 60, 250, 85),
      block('v1', 80, 130, 120, 155),
      block('v2', 200, 130, 240, 155),
      block('H3', 80, 400, 130, 425),
      block('H4', 200, 400, 250, 425),
      block('v3', 80, 470, 120, 495),
      block('v4', 200, 470, 240, 495),
    ];

    final tables = TableExtractor.extract(image: image, blocks: blocks);
    expect(tables, hasLength(2));
    expect(tables[0].rows, <List<String>>[
      <String>['H1', 'H2'],
      <String>['v1', 'v2'],
    ]);
    expect(tables[1].rows, <List<String>>[
      <String>['H3', 'H4'],
      <String>['v3', 'v4'],
    ]);
  });

  test(
    'объединённая ячейка (colspan) не определяется — ограничение эвристики',
    () {
      final image = whiteCanvas(400, 320);
      const xBounds = <int>[40, 360];
      const yBounds = <int>[40, 140, 200, 260];
      for (final y in yBounds) {
        drawHLine(image, xBounds.first, xBounds.last, y);
      }
      for (final x in xBounds) {
        drawVLine(image, x, yBounds.first, yBounds.last);
      }
      // Внутренняя вертикальная линия только в нижних двух строках:
      // верхняя строка — одна объединённая ячейка без разделителя.
      drawVLine(image, 200, 140, 260);
      final blocks = <OcrTextBlock>[
        block('Объединённый заголовок', 80, 75, 320, 105),
        block('A1', 60, 155, 140, 185),
        block('B1', 230, 155, 320, 185),
        block('A2', 60, 215, 140, 245),
        block('B2', 230, 215, 320, 245),
      ];

      final tables = TableExtractor.extract(image: image, blocks: blocks);
      expect(tables, hasLength(1));
      final table = tables.single;
      // Текст объединённой ячейки попадает в одну колонку (по центру), вторая
      // остаётся пустой; модель colspan/rowspan отсутствует.
      expect(table.rows, <List<String>>[
        <String>['Объединённый заголовок', ''],
        <String>['A1', 'B1'],
        <String>['A2', 'B2'],
      ]);
      expect(table.cellRects, isNotNull);
      expect(table.cellRects![0], hasLength(2));
    },
  );
}
