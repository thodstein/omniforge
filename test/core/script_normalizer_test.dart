import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/ocr/script_normalizer.dart';

void main() {
  group('ScriptNormalizer', () {
    test('пустая строка и пробелы не меняются', () {
      expect(ScriptNormalizer.normalizeText(''), '');
      expect(ScriptNormalizer.normalizeLine(''), '');
      expect(ScriptNormalizer.normalizeText('   '), '   ');
      expect(ScriptNormalizer.normalizeText('\n\n'), '\n\n');
    });

    test('исправляет омоглифы в кириллических словах', () {
      expect(
        ScriptNormalizer.normalizeLine('HдC', mode: OcrScriptMode.cyrillic),
        'НДС',
      );
      expect(
        ScriptNormalizer.normalizeLine('иHH', mode: OcrScriptMode.cyrillic),
        'ИНН',
      );
      expect(
        ScriptNormalizer.normalizeLine('CyMMa', mode: OcrScriptMode.cyrillic),
        'Сумма',
      );
      expect(
        ScriptNormalizer.normalizeLine('POmашка', mode: OcrScriptMode.cyrillic),
        'Ромашка',
      );
      expect(
        ScriptNormalizer.normalizeLine('Пpивет', mode: OcrScriptMode.cyrillic),
        'Привет',
      );
      expect(
        ScriptNormalizer.normalizeLine('пpиBeT', mode: OcrScriptMode.cyrillic),
        'привет',
      );
      expect(
        ScriptNormalizer.normalizeLine('ИHфo', mode: OcrScriptMode.cyrillic),
        'Инфо',
      );
      expect(
        ScriptNormalizer.normalizeLine('иHфo', mode: OcrScriptMode.cyrillic),
        'инфо',
      );
    });

    test('py6. превращается в руб.', () {
      expect(
        ScriptNormalizer.normalizeLine(
          'Сумма: 100 py6.',
          mode: OcrScriptMode.cyrillic,
        ),
        'Сумма: 100 руб.',
      );
      expect(
        ScriptNormalizer.normalizeLine('Сумма: 100 py6.'),
        'Сумма: 100 руб.',
      );
      expect(ScriptNormalizer.normalizeLine('100 py6.'), '100 руб.');
      expect(
        ScriptNormalizer.normalizeLine('ру6.', mode: OcrScriptMode.cyrillic),
        'руб.',
      );
      expect(
        ScriptNormalizer.normalizeLine(
          '12 345,67 Py6.',
          mode: OcrScriptMode.cyrillic,
        ),
        '12 345,67 Руб.',
      );
      expect(
        ScriptNormalizer.normalizeLine(
          'стоимость 100 рyб.',
          mode: OcrScriptMode.cyrillic,
        ),
        'стоимость 100 руб.',
      );
    });

    test('цифробуквенные реквизиты: O→0, I/l→1, S→5, B→8', () {
      expect(
        ScriptNormalizer.normalizeLine(
          'ИНН 77O7O83893',
          mode: OcrScriptMode.cyrillic,
        ),
        'ИНН 7707083893',
      );
      expect(ScriptNormalizer.normalizeLine('77O7O83893'), '7707083893');
      expect(ScriptNormalizer.normalizeLine('77O7O33893'), '7707033893');
      expect(
        ScriptNormalizer.normalizeLine(
          'Счёт 4O7O28l0l00000012345',
          mode: OcrScriptMode.cyrillic,
        ),
        'Счёт 40702810100000012345',
      );
      expect(
        ScriptNormalizer.normalizeLine(
          'БИК O44525225',
          mode: OcrScriptMode.cyrillic,
        ),
        'БИК 044525225',
      );
      expect(
        ScriptNormalizer.normalizeLine('S123B', mode: OcrScriptMode.cyrillic),
        '51238',
      );
      // Короткие и обычные номера не искажаются.
      expect(
        ScriptNormalizer.normalizeLine('Дата: 27.12.2026'),
        'Дата: 27.12.2026',
      );
      expect(ScriptNormalizer.normalizeLine('Договор 15-A'), 'Договор 15-A');
      expect(ScriptNormalizer.normalizeLine('S1'), 'S1');
      expect(ScriptNormalizer.normalizeLine('2026'), '2026');
    });

    test('цифробуквенные сегменты внутри слитных токенов OCR чинятся', () {
      expect(
        ScriptNormalizer.normalizeLine(
          'иHH77о7оз3893',
          mode: OcrScriptMode.cyrillic,
        ),
        'ИНН 7707033893',
      );
      expect(
        ScriptNormalizer.normalizeLine(
          'иHH77O7O83893',
          mode: OcrScriptMode.cyrillic,
        ),
        'ИНН 7707083893',
      );
      expect(
        ScriptNormalizer.normalizeLine(
          'Счёт 4о7о28101о0оо012345',
          mode: OcrScriptMode.cyrillic,
        ),
        'Счёт 4070281010000012345',
      );
    });

    test('6 и 3 на краях русских слов заменяются на б и з', () {
      expect(
        ScriptNormalizer.normalizeLine(
          '6удет сделано',
          mode: OcrScriptMode.cyrillic,
        ),
        'будет сделано',
      );
      expect(ScriptNormalizer.normalizeLine('6удет сделано'), 'будет сделано');
      expect(ScriptNormalizer.normalizeLine('6'), '6');
      expect(ScriptNormalizer.normalizeLine('А6'), 'А6');
      expect(ScriptNormalizer.normalizeLine('6-НДФЛ'), '6-НДФЛ');
      expect(
        ScriptNormalizer.normalizeLine(
          '3нание — сила',
          mode: OcrScriptMode.cyrillic,
        ),
        'знание — сила',
      );
      expect(
        ScriptNormalizer.normalizeLine('ра3 два', mode: OcrScriptMode.cyrillic),
        'раз два',
      );
      expect(ScriptNormalizer.normalizeLine('3'), '3');
    });

    test('латинские строки и бренды не портятся', () {
      const samples = <String>[
        'Hello World',
        'OmniForge',
        'OCR 2026',
        'Invoice INN 7707083893',
        'VAT total: 100 USD',
        'PDF and DOCX',
        'The quick brown fox jumps over the lazy dog',
      ];
      for (final sample in samples) {
        expect(ScriptNormalizer.normalizeLine(sample), sample);
        expect(ScriptNormalizer.normalizeText(sample), sample);
        expect(
          ScriptNormalizer.normalizeLine(sample, mode: OcrScriptMode.latin),
          sample,
        );
      }
    });

    test('латинские бренды внутри русской строки сохраняются', () {
      const lines = <String>[
        'Это тестовый документ OmniForge.',
        'OCR распознаёт русский и английский текст.',
        'Hello World — привет мир',
        'Формат PDF и DOCX поддерживается',
        'Счёт в USD, оплата через SWIFT',
      ];
      for (final line in lines) {
        expect(ScriptNormalizer.normalizeLine(line), line);
        expect(
          ScriptNormalizer.normalizeLine(line, mode: OcrScriptMode.cyrillic),
          line,
        );
      }
    });

    test(
      'кириллические омоглифы внутри латинского слова чинятся к латинице',
      () {
        expect(ScriptNormalizer.normalizeLine('OmniFоrg'), 'OmniForg');
        expect(ScriptNormalizer.normalizeLine('Hello Wоrld'), 'Hello World');
      },
    );

    test('одиночный латинский омоглиф-токен в русской строке становится кириллицей', () {
      expect(
        ScriptNormalizer.normalizeLine(
          'Сумма: CyMMa',
          mode: OcrScriptMode.cyrillic,
        ),
        'Сумма: Сумма',
      );
      expect(ScriptNormalizer.normalizeLine('Сумма: CyMMa'), 'Сумма: Сумма');
      // Без кириллического контекста и в режиме auto не трогаем.
      expect(ScriptNormalizer.normalizeLine('CyMMa'), 'CyMMa');
    });

    test('режим latin отключает нормализацию', () {
      expect(
        ScriptNormalizer.normalizeText(
          'CyMMa 100 py6. 77O7O83893',
          mode: OcrScriptMode.latin,
        ),
        'CyMMa 100 py6. 77O7O83893',
      );
    });

    test(
      'многострочный текст: строки независимы, переводы строк сохранены',
      () {
        const input =
            'Привет, мир!\r\nHello World\r\nИНН 77O7O83893\r\nСумма: 100 py6.';
        const expected =
            'Привет, мир!\r\nHello World\r\nИНН 7707083893\r\nСумма: 100 руб.';
        expect(ScriptNormalizer.normalizeText(input), expected);
        expect(
          ScriptNormalizer.normalizeText(input, mode: OcrScriptMode.cyrillic),
          expected,
        );
      },
    );

    test('пунктуация и кавычки сохраняются', () {
      expect(
        ScriptNormalizer.normalizeLine(
          '«POmашка», 100 py6.; ООО "Ромашка"',
          mode: OcrScriptMode.cyrillic,
        ),
        '«Ромашка», 100 руб.; ООО "Ромашка"',
      );
    });

    test('смешанные реквизиты в документе', () {
      const text =
          'ИНН: 77O7O83893\nКПП: 77O7O1OO1\nБИК: O44525225\n'
          'Счёт: 4O7O28l0l00000012345\nСумма: 125 000,00 py6.\n'
          'Получатель: ООО «POmашка»\nHello World';
      const expected =
          'ИНН: 7707083893\nКПП: 770701001\nБИК: 044525225\n'
          'Счёт: 40702810100000012345\nСумма: 125 000,00 руб.\n'
          'Получатель: ООО «Ромашка»\nHello World';
      expect(
        ScriptNormalizer.normalizeText(text, mode: OcrScriptMode.cyrillic),
        expected,
      );
    });
  });
}
