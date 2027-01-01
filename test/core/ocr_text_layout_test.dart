import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/ocr/ocr_models.dart';
import 'package:omniforge/core/ocr/text_layout.dart';

OcrTextBlock _block(
  String text, {
  double left = 40,
  double top = 40,
  double right = 300,
  double bottom = 65,
  double score = 0.9,
}) {
  return OcrTextBlock(
    text: text,
    left: left,
    top: top,
    right: right,
    bottom: bottom,
    score: score,
  );
}

OcrPageResult _page(List<OcrTextBlock> blocks) {
  return OcrPageResult(width: 1000, height: 1400, blocks: blocks);
}

void main() {
  group('TextLayoutEngine.reflow', () {
    test('собирает строки и абзацы по геометрии, склеивает переносы', () {
      final page = _page(<OcrTextBlock>[
        _block('Информа-', top: 60, bottom: 85, right: 160),
        _block('ция о документе', top: 90, bottom: 115, right: 320),
        _block('продолжает абзац.', top: 120, bottom: 145, right: 250),
        _block('Второй абзац', top: 190, bottom: 215, right: 220),
        _block('начинается ниже.', top: 220, bottom: 245, right: 230),
      ]);

      final text = TextLayoutEngine.reflow(page);
      expect(
        text,
        'Информация о документе продолжает абзац.\n\n'
        'Второй абзац начинается ниже.',
      );
    });

    test('сохраняет дефисные составные слова, заглавные и цифры', () {
      final page = _page(<OcrTextBlock>[
        _block('Это из-', top: 40, bottom: 65, right: 100),
        _block('за теста', top: 65, bottom: 90, right: 200),
        _block('и по-', top: 90, bottom: 115, right: 100),
        _block('моему тоже', top: 115, bottom: 140, right: 230),
        _block('Санкт-', top: 140, bottom: 165, right: 110),
        _block('Петербург', top: 165, bottom: 190, right: 220),
        _block('телефон 8-800-', top: 190, bottom: 215, right: 220),
        _block('555-35-35', top: 215, bottom: 240, right: 320),
      ]);

      final text = TextLayoutEngine.reflow(page);
      expect(text, contains('из-за теста'));
      expect(text, contains('по-моему тоже'));
      expect(text, contains('Санкт-Петербург'));
      expect(text, contains('8-800-555-35-35'));
    });

    test('убирает мягкие переносы и склеивает части слова', () {
      final page = _page(<OcrTextBlock>[
        _block('мяг\u00AD', top: 40, bottom: 65, right: 100),
        _block('кий перенос', top: 65, bottom: 90, right: 220),
        _block('инфор-', top: 90, bottom: 115, right: 110),
        _block('мация', top: 115, bottom: 140, right: 180),
      ]);

      final text = TextLayoutEngine.reflow(page);
      expect(text, 'мягкий перенос информация');
      expect(text, isNot(contains('\u00AD')));
    });

    test('объединяет блоки одной строки и чистит пробелы', () {
      final page = _page(<OcrTextBlock>[
        _block('Сумма', left: 40, top: 40, right: 110, bottom: 65),
        _block(':', left: 114, top: 40, right: 120, bottom: 65),
        _block('1 250,50', left: 150, top: 40, right: 260, bottom: 65),
        _block('руб.', left: 264, top: 40, right: 310, bottom: 65),
        _block('  Иванов   И.И.  ', left: 40, top: 70, right: 240, bottom: 95),
      ]);

      final text = TextLayoutEngine.reflow(page);
      expect(text, 'Сумма: 1 250,50 руб. Иванов И.И.');
    });

    test('сохраняет списки построчно и отделяет их абзацами', () {
      final page = _page(<OcrTextBlock>[
        _block('Список дел:', top: 30, bottom: 55, right: 160),
        _block('• Первый пункт', top: 60, bottom: 85, right: 240),
        _block('• Второй пункт', top: 90, bottom: 115, right: 240),
        _block('1. Третий пункт', top: 120, bottom: 145, right: 240),
        _block('Обычный текст ниже.', top: 190, bottom: 215, right: 260),
      ]);

      final text = TextLayoutEngine.reflow(page);
      expect(
        text,
        'Список дел:\n\n'
        '• Первый пункт\n'
        '• Второй пункт\n'
        '1. Третий пункт\n\n'
        'Обычный текст ниже.',
      );
    });

    test('переносит продолжение пункта списка и учитывает lineGapFactor', () {
      final page = _page(<OcrTextBlock>[
        _block('• Длинный пункт', top: 40, bottom: 65, right: 220),
        _block('с продолжением', top: 65, bottom: 90, right: 220),
        _block('• Второй', top: 95, bottom: 120, right: 140),
      ]);

      final text = TextLayoutEngine.reflow(page, lineGapFactor: 0.6);
      expect(text, '• Длинный пункт с продолжением\n• Второй');

      final tight = TextLayoutEngine.reflow(page, lineGapFactor: 0);
      expect(tight, contains('• Второй'));
    });

    test('пустая страница и некорректный параметр', () {
      expect(TextLayoutEngine.reflow(_page(const <OcrTextBlock>[])), isEmpty);
      expect(
        TextLayoutEngine.reflow(_page(<OcrTextBlock>[_block('   ')])),
        isEmpty,
      );
      expect(
        () => TextLayoutEngine.reflow(
          _page(const <OcrTextBlock>[]),
          lineGapFactor: -0.1,
        ),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => TextLayoutEngine.reflow(
          _page(const <OcrTextBlock>[]),
          lineGapFactor: double.nan,
        ),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('конструктор хранит настройку lineGapFactor', () {
      const engine = TextLayoutEngine(lineGapFactor: 0.75);
      expect(engine.lineGapFactor, 0.75);
    });
  });

  group('TextLayoutEngine.normalizeParagraphs', () {
    test('склеивает переносы, дефисы и мягкие переносы в абзацах', () {
      final raw =
          'Съешь ещё этих\r\n'
          'мягких французских\r\n'
          'булок-то да выпей\r\n'
          'чаю.\r\n'
          '\r\n'
          'Это из-\r\n'
          'за теста, а по-\r\n'
          'моему — Санкт-\r\n'
          'Петербург.\r\n'
          '\r\n'
          'Код 8-800-\r\n'
          '555-35-35 и мяг\u00AD\r\n'
          'кий перенос инфор-\r\n'
          'мация.';

      final normalized = TextLayoutEngine.normalizeParagraphs(raw);
      expect(
        normalized,
        'Съешь ещё этих мягких французских булок-то да выпей чаю.\n\n'
        'Это из-за теста, а по-моему — Санкт-Петербург.\n\n'
        'Код 8-800-555-35-35 и мягкий перенос информация.',
      );
      expect(normalized, isNot(contains('\u00AD')));
    });

    test('сохраняет списки и пустые строки, чистит лишние пробелы', () {
      const raw =
          '  Вступление   с   пробелами  \n'
          '\n'
          '\n'
          '- пункт один\n'
          '- пункт два\n'
          '  с переносом\n'
          '1) первый\n'
          '2. второй\n'
          '• маркер\n'
          '\n'
          'Заключительный абзац.';

      final normalized = TextLayoutEngine.normalizeParagraphs(raw);
      expect(
        normalized,
        'Вступление с пробелами\n\n'
        '- пункт один\n'
        '- пункт два с переносом\n'
        '1) первый\n'
        '2. второй\n'
        '• маркер\n\n'
        'Заключительный абзац.',
      );
    });

    test('пустой ввод и строка без переносов', () {
      expect(TextLayoutEngine.normalizeParagraphs(''), isEmpty);
      expect(TextLayoutEngine.normalizeParagraphs('   \n\t\n '), isEmpty);
      expect(
        TextLayoutEngine.normalizeParagraphs('Одна строка'),
        'Одна строка',
      );
    });

    test('не склеивает отрицательные числа и версии как списки', () {
      const raw = 'Значение -5.2\nи версия 1.2.3\nостаются текстом.';
      expect(
        TextLayoutEngine.normalizeParagraphs(raw),
        'Значение -5.2 и версия 1.2.3 остаются текстом.',
      );
    });
  });

  group('OcrTextLayoutMode', () {
    test('parse/tryParse: идентификаторы Umi, auto и неизвестные', () {
      expect(OcrTextLayoutMode.tryParse('none'), OcrTextLayoutMode.none);
      expect(
        OcrTextLayoutMode.tryParse('multi_para'),
        OcrTextLayoutMode.multiPara,
      );
      expect(
        OcrTextLayoutMode.tryParse('multi-line'),
        OcrTextLayoutMode.multiLine,
      );
      expect(
        OcrTextLayoutMode.tryParse('MULTI_NONE'),
        OcrTextLayoutMode.multiNone,
      );
      expect(
        OcrTextLayoutMode.tryParse('single_para'),
        OcrTextLayoutMode.singlePara,
      );
      expect(
        OcrTextLayoutMode.tryParse('single_line'),
        OcrTextLayoutMode.singleLine,
      );
      expect(
        OcrTextLayoutMode.tryParse('single_none'),
        OcrTextLayoutMode.singleNone,
      );
      expect(
        OcrTextLayoutMode.tryParse('single_code'),
        OcrTextLayoutMode.singleCode,
      );
      expect(OcrTextLayoutMode.tryParse('auto'), OcrTextLayoutMode.singlePara);
      expect(OcrTextLayoutMode.tryParse(''), OcrTextLayoutMode.singlePara);
      expect(OcrTextLayoutMode.tryParse(null), OcrTextLayoutMode.singlePara);
      expect(OcrTextLayoutMode.tryParse('unknown'), isNull);
      expect(
        () => OcrTextLayoutMode.parse('unknown'),
        throwsA(isA<FormatException>()),
      );
      expect(OcrTextLayoutMode.values.map((mode) => mode.id).toList(), <String>[
        'none',
        'multi_para',
        'multi_line',
        'multi_none',
        'single_para',
        'single_line',
        'single_none',
        'single_code',
      ]);
    });

    test('multi_para: левая колонка целиком, затем правая', () {
      final page = _page(<OcrTextBlock>[
        _block(
          'Левая колонка первая строка',
          left: 40,
          top: 100,
          right: 440,
          bottom: 125,
        ),
        _block(
          'Правая колонка первая строка',
          left: 560,
          top: 100,
          right: 960,
          bottom: 125,
        ),
        _block(
          'Левая колонка вторая строка',
          left: 40,
          top: 130,
          right: 430,
          bottom: 155,
        ),
        _block(
          'Правая колонка вторая строка',
          left: 560,
          top: 130,
          right: 950,
          bottom: 155,
        ),
      ]);

      expect(
        TextLayoutEngine.reflowWithMode(page, OcrTextLayoutMode.multiPara),
        'Левая колонка первая строка Левая колонка вторая строка\n\n'
        'Правая колонка первая строка Правая колонка вторая строка',
      );
    });

    test('multi_line и multi_none сохраняют порядок колонок', () {
      final page = _page(<OcrTextBlock>[
        _block('Левая один', left: 40, top: 100, right: 200, bottom: 125),
        _block('Правая один', left: 560, top: 100, right: 720, bottom: 125),
        _block('Левая два', left: 40, top: 140, right: 200, bottom: 165),
        _block('Правая два', left: 560, top: 140, right: 720, bottom: 165),
      ]);

      expect(
        TextLayoutEngine.reflowWithMode(page, OcrTextLayoutMode.multiLine),
        'Левая один\nЛевая два\nПравая один\nПравая два',
      );
      expect(
        TextLayoutEngine.reflowWithMode(page, OcrTextLayoutMode.multiNone),
        'Левая один Левая два Правая один Правая два',
      );
    });

    test('single_line: строки по y, фрагменты одной строки склеиваются', () {
      final page = _page(<OcrTextBlock>[
        _block('Левая первая', left: 40, top: 40, right: 200, bottom: 65),
        _block('Правая первая', left: 560, top: 40, right: 720, bottom: 65),
        _block('Левая вторая', left: 40, top: 70, right: 200, bottom: 95),
      ]);

      expect(
        TextLayoutEngine.reflowWithMode(page, OcrTextLayoutMode.singleLine),
        'Левая первая Правая первая\nЛевая вторая',
      );
    });

    test('single_none: одна строка без переносов, дефис не отрывается', () {
      final page = _page(<OcrTextBlock>[
        _block('Это из-', left: 40, top: 40, right: 130, bottom: 65),
        _block('за теста', left: 40, top: 70, right: 160, bottom: 95),
      ]);
      final text = TextLayoutEngine.reflowWithMode(
        page,
        OcrTextLayoutMode.singleNone,
      );
      expect(text, 'Это из-за теста');
      expect(text.contains('\n'), isFalse);
    });

    test('single_code сохраняет отступы по относительному x', () {
      final page = _page(<OcrTextBlock>[
        _block('void main() {', left: 40, top: 40, right: 180, bottom: 60),
        _block("print('hi');", left: 80, top: 64, right: 180, bottom: 84),
        _block('}', left: 40, top: 88, right: 60, bottom: 108),
      ]);
      expect(
        TextLayoutEngine.reflowWithMode(page, OcrTextLayoutMode.singleCode),
        "void main() {\n  print('hi');\n}",
      );
    });

    test('none: сырые блоки в исходном порядке', () {
      final page = _page(<OcrTextBlock>[
        _block('Вторая строка', left: 40, top: 100, right: 200, bottom: 125),
        _block('Первая строка', left: 40, top: 40, right: 200, bottom: 65),
      ]);
      expect(
        TextLayoutEngine.reflowWithMode(page, OcrTextLayoutMode.none),
        'Вторая строка\nПервая строка',
      );
      expect(
        TextLayoutEngine.layoutGroups(
          page,
          OcrTextLayoutMode.none,
        ).map((group) => group.text).toList(),
        <String>['Вторая строка', 'Первая строка'],
      );
    });

    test('single_para совпадает с текущим reflow', () {
      final page = _page(<OcrTextBlock>[
        _block('Информа-', left: 40, top: 60, right: 160, bottom: 85),
        _block('ция о документе', left: 40, top: 90, right: 320, bottom: 115),
        _block('Второй абзац', left: 40, top: 190, right: 220, bottom: 215),
      ]);
      expect(
        TextLayoutEngine.reflowWithMode(page, OcrTextLayoutMode.singlePara),
        TextLayoutEngine.reflow(page),
      );
      expect(
        TextLayoutEngine.reflowWithMode(page, OcrTextLayoutMode.singlePara),
        'Информация о документе\n\nВторой абзац',
      );
    });

    test('учитывает повёрнутые боксы (polygon) при сборке строк', () {
      const angleDegrees = 8.0;
      final angle = angleDegrees * math.pi / 180;
      final cosA = math.cos(angle);
      final sinA = math.sin(angle);
      OcrPoint rotate(double dx, double dy) {
        return OcrPoint(dx * cosA - dy * sinA, dx * sinA + dy * cosA);
      }

      OcrTextBlock rotatedBlock(
        String text, {
        required double originX,
        required double originY,
        required double width,
        double height = 20,
      }) {
        final corners = <OcrPoint>[
          rotate(0, 0),
          rotate(width, 0),
          rotate(width, height),
          rotate(0, height),
        ];
        final polygon = corners
            .map((point) => OcrPoint(point.x + originX, point.y + originY))
            .toList();
        var left = polygon.first.x;
        var top = polygon.first.y;
        var right = polygon.first.x;
        var bottom = polygon.first.y;
        for (final point in polygon.skip(1)) {
          left = math.min(left, point.x);
          top = math.min(top, point.y);
          right = math.max(right, point.x);
          bottom = math.max(bottom, point.y);
        }
        return OcrTextBlock(
          text: text,
          left: left,
          top: top,
          right: right,
          bottom: bottom,
          score: 0.9,
          polygon: polygon,
        );
      }

      final perpX = -sinA;
      final perpY = cosA;
      final first = rotatedBlock(
        'Повёрнутая',
        originX: 100,
        originY: 200,
        width: 120,
      );
      final second = rotatedBlock(
        'строка',
        originX: 100 + 130 * cosA,
        originY: 200 + 130 * sinA,
        width: 80,
      );
      final third = rotatedBlock(
        'Вторая строка',
        originX: 100 + 35 * perpX,
        originY: 200 + 35 * perpY,
        width: 140,
      );
      final page = _page(<OcrTextBlock>[third, second, first]);

      expect(
        TextLayoutEngine.reflowWithMode(page, OcrTextLayoutMode.singleLine),
        'Повёрнутая строка\nВторая строка',
      );
    });
  });

  group('вертикальные колонки', () {
    test(
      'detectVerticalColumns: справа налево, внутри колонки сверху вниз',
      () {
        final blocks = <OcrTextBlock>[
          _block('右', left: 320, top: 40, right: 348, bottom: 120),
          _block('上', left: 320, top: 145, right: 348, bottom: 225),
          _block('中', left: 100, top: 145, right: 128, bottom: 225),
          _block('左', left: 100, top: 40, right: 128, bottom: 120),
        ];
        final columns = TextLayoutEngine.detectVerticalColumns(blocks);
        expect(columns, isNotNull);
        expect(columns, hasLength(2));
        expect(columns![0].map((block) => block.text).toList(), <String>[
          '右',
          '上',
        ]);
        expect(columns[1].map((block) => block.text).toList(), <String>[
          '左',
          '中',
        ]);
      },
    );

    test('reflow автоматически читает вертикальные колонки справа налево', () {
      final page = _page(<OcrTextBlock>[
        _block('一二', left: 320, top: 40, right: 348, bottom: 160),
        _block('三四', left: 100, top: 40, right: 128, bottom: 160),
      ]);
      expect(TextLayoutEngine.reflow(page), '一二\n三四');
      expect(
        TextLayoutEngine.reflowWithMode(page, OcrTextLayoutMode.singlePara),
        '一二\n三四',
      );
    });

    test(
      'вертикальные колонки из слов разделяются пробелом внутри колонки',
      () {
        final page = _page(<OcrTextBlock>[
          _block('Правая первая', left: 330, top: 40, right: 360, bottom: 160),
          _block('Правая вторая', left: 330, top: 180, right: 360, bottom: 300),
          _block('Левая первая', left: 60, top: 40, right: 90, bottom: 160),
          _block('Левая вторая', left: 60, top: 180, right: 90, bottom: 300),
        ]);
        expect(
          TextLayoutEngine.reflow(page),
          'Правая первая Правая вторая\nЛевая первая Левая вторая',
        );
      },
    );

    test('горизонтальный текст не принимается за вертикальные колонки', () {
      final page = _page(<OcrTextBlock>[
        _block('Левая колонка', left: 40, top: 40, right: 300, bottom: 65),
        _block('Правая колонка', left: 400, top: 40, right: 660, bottom: 65),
      ]);
      expect(TextLayoutEngine.detectVerticalColumns(page.blocks), isNull);
      expect(TextLayoutEngine.reflow(page), 'Левая колонка Правая колонка');
    });

    test(
      'смешанные блоки (меньше 80% вытянутых) не считаются вертикальными',
      () {
        final blocks = <OcrTextBlock>[
          _block('Вертикальный', left: 320, top: 40, right: 348, bottom: 200),
          _block(
            'Горизонтальный блок',
            left: 40,
            top: 40,
            right: 280,
            bottom: 65,
          ),
          _block(
            'Ещё горизонтальный',
            left: 40,
            top: 90,
            right: 280,
            bottom: 115,
          ),
        ];
        expect(TextLayoutEngine.detectVerticalColumns(blocks), isNull);
      },
    );
  });
}
