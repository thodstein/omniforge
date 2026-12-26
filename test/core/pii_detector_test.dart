import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/pdf/pii_detector.dart';

void main() {
  group('PiiDetector', () {
    test(
      'находит e-mail, телефон, СНИЛС, ИНН, ОГРН, карту, паспорт и счёт',
      () {
        const text =
            'ИНН 7707083893, СНИЛС 112-233-445 95, ОГРН 1027700132195, '
            'карта 4111 1111 1111 1111, счёт 40702810938000012345, '
            'паспорт 45 08 №123456, тел. +7 (912) 345-67-89, '
            'почта ivan.petrov@example.ru';
        final matches = PiiDetector.detect(text);
        final byType = <PiiType, List<String>>{};
        for (final match in matches) {
          byType.putIfAbsent(match.type, () => <String>[]).add(match.value);
        }
        expect(byType[PiiType.inn], <String>['7707083893']);
        expect(byType[PiiType.snils], <String>['112-233-445 95']);
        expect(byType[PiiType.ogrn], <String>['1027700132195']);
        expect(byType[PiiType.bankCard], <String>['4111 1111 1111 1111']);
        expect(byType[PiiType.bankAccount], <String>['40702810938000012345']);
        expect(byType[PiiType.passportRf], contains('45 08 №123456'));
        expect(byType[PiiType.phone], <String>['+7 (912) 345-67-89']);
        expect(byType[PiiType.email], <String>['ivan.petrov@example.ru']);
      },
    );

    test('проверяет контрольные суммы ИНН (10/12), СНИЛС, ОГРН, Луна', () {
      const valid =
          '7707083893 500100732259 112-233-445 95 1027700132195 '
          '4111 1111 1111 1111';
      final matches = PiiDetector.detect(valid);
      expect(matches.where((m) => m.type == PiiType.inn).length, 2);
      expect(matches.where((m) => m.type == PiiType.snils).length, 1);
      expect(matches.where((m) => m.type == PiiType.ogrn).length, 1);
      expect(matches.where((m) => m.type == PiiType.bankCard).length, 1);

      const invalid =
          '7707083894 500100732258 112-233-445 00 1027700132196 '
          '4111 1111 1111 1112';
      final none = PiiDetector.detect(invalid);
      expect(none.where((m) => m.type == PiiType.inn), isEmpty);
      expect(none.where((m) => m.type == PiiType.snils), isEmpty);
      expect(none.where((m) => m.type == PiiType.ogrn), isEmpty);
      expect(none.where((m) => m.type == PiiType.bankCard), isEmpty);
    });

    test('не выдёргивает числовые шаблоны из длинных цифровых токенов', () {
      const text =
          'идентификатор 9997707083893123456 и счёт 40702810938000012345';
      final matches = PiiDetector.detect(text);
      expect(matches.map((m) => m.type).toList(), <PiiType>[
        PiiType.bankAccount,
      ]);
      expect(matches.single.value, '40702810938000012345');
    });

    test('не дублирует пересекающиеся совпадения и уважает приоритет', () {
      const text = 'Карта: 4111-1111-1111-1111, тел: 8 912 345 67 89';
      final matches = PiiDetector.detect(text);
      expect(matches, hasLength(2));
      expect(matches[0].type, PiiType.bankCard);
      expect(matches[1].type, PiiType.phone);
      for (var i = 1; i < matches.length; i++) {
        expect(matches[i].start, greaterThanOrEqualTo(matches[i - 1].end));
      }
    });

    test('пустой текст и обычный текст без PII не дают совпадений', () {
      expect(PiiDetector.detect(''), isEmpty);
      expect(
        PiiDetector.detect('Отчёт за 2026 год, 12 страниц, сумма 1500 руб.'),
        isEmpty,
      );
    });
  });
}
