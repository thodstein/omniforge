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
}
