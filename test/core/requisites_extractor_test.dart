import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/extract/requisites_extractor.dart';
import 'package:omniforge/core/ocr/ocr_models.dart';

void main() {
  group('RequisitesExtractor: даты', () {
    test('форматы, типы и дедупликация', () {
      const text =
          'Договор от 24 октября 2024 г. действует до 24 октября 2025 года '
          'включительно. Подписан 14.05.2024, повтор 14.05.2024, '
          'ISO 2024-05-14, slash 14/05/2024. '
          'Невалидные: 31.02.2024 и 29.02.2023. Високосный 29.02.2024.';
      final result = RequisitesExtractor.extract(text);
      final byKey = <String, ExtractedDate>{
        for (final date in result.dates) '${date.dateIso}|${date.type}': date,
      };
      expect(result.dates.where((d) => d.dateIso == '2024-10-24').length, 1);
      expect(byKey['2024-10-24|issue_date'], isNotNull);
      expect(
        byKey['2024-10-24|issue_date']!.rawText,
        contains('24 октября 2024 г.'),
      );
      expect(byKey['2025-10-24|valid_until'], isNotNull);
      expect(
        byKey['2025-10-24|valid_until']!.rawText,
        contains('24 октября 2025 года'),
      );
      expect(byKey['2024-05-14|document_date'], isNotNull);
      expect(result.dates.where((d) => d.dateIso == '2024-05-14').length, 1);
      expect(byKey['2024-02-29|document_date'], isNotNull);
      expect(result.dates.where((d) => d.dateIso == '2024-02-31'), isEmpty);
      expect(result.dates.where((d) => d.dateIso == '2023-02-29'), isEmpty);
    });

    test('ISO и слэш-формат без контекста — document_date', () {
      final result = RequisitesExtractor.extract(
        'Дата 2024-12-31 и 01/02/2024.',
      );
      expect(
        result.dates.map((d) => '${d.dateIso}:${d.type}').toList(),
        <String>['2024-12-31:document_date', '2024-02-01:document_date'],
      );
    });

    test('русские даты: падежные формы, суффикс дня, «г.» без точки', () {
      const text =
          'Договор от 14 мая 2024 г. действует до 14 мая 2024. '
          'Подписан 5.03.2024, 1 января 2024 года и 14-го февраля 2024 г. '
          'Отчёт за 2 май 2024. Отчёт 9 сентябре 2024г.';
      final result = RequisitesExtractor.extract(text);
      final byKey = <String, ExtractedDate>{
        for (final date in result.dates) '${date.dateIso}|${date.type}': date,
      };
      expect(byKey['2024-05-14|issue_date'], isNotNull);
      expect(
        byKey['2024-05-14|issue_date']!.rawText,
        contains('14 мая 2024 г.'),
      );
      expect(byKey['2024-05-14|valid_until'], isNotNull);
      expect(byKey['2024-05-14|valid_until']!.rawText, '14 мая 2024');
      expect(byKey['2024-03-05|document_date'], isNotNull);
      expect(byKey['2024-01-01|document_date'], isNotNull);
      expect(byKey['2024-02-14|document_date'], isNotNull);
      expect(
        byKey['2024-02-14|document_date']!.rawText,
        contains('14-го февраля'),
      );
      expect(byKey['2024-05-02|document_date'], isNotNull);
      expect(byKey['2024-09-09|document_date'], isNotNull);
      expect(byKey['2024-09-09|document_date']!.rawText, contains('2024г.'));
    });

    test('все месяцы и падежные формы нормализуются в ISO', () {
      const formsByMonth = <int, List<String>>{
        1: <String>[
          'январь',
          'января',
          'январю',
          'январем',
          'январём',
          'январе',
        ],
        2: <String>[
          'февраль',
          'февраля',
          'февралю',
          'февралем',
          'февралём',
          'феврале',
        ],
        3: <String>['март', 'марта', 'марту', 'мартом', 'марте'],
        4: <String>['апрель', 'апреля', 'апрелю', 'апрелем', 'апреле'],
        5: <String>['май', 'мая', 'маю', 'маем', 'мае'],
        6: <String>['июнь', 'июня', 'июню', 'июнем', 'июне'],
        7: <String>['июль', 'июля', 'июлю', 'июлем', 'июле'],
        8: <String>['август', 'августа', 'августу', 'августом', 'августе'],
        9: <String>[
          'сентябрь',
          'сентября',
          'сентябрю',
          'сентябрем',
          'сентябрём',
          'сентябре',
        ],
        10: <String>[
          'октябрь',
          'октября',
          'октябрю',
          'октябрем',
          'октябрём',
          'октябре',
        ],
        11: <String>[
          'ноябрь',
          'ноября',
          'ноябрю',
          'ноябрем',
          'ноябрём',
          'ноябре',
        ],
        12: <String>[
          'декабрь',
          'декабря',
          'декабрю',
          'декабрем',
          'декабрём',
          'декабре',
        ],
      };
      for (final entry in formsByMonth.entries) {
        for (final form in entry.value) {
          final month = entry.key.toString().padLeft(2, '0');
          final result = RequisitesExtractor.extract('Дата 10 $form 2025');
          expect(result.dates.map((date) => date.dateIso).toList(), <String>[
            '2025-$month-10',
          ], reason: 'форма «$form»');
        }
      }
    });
  });

  group('RequisitesExtractor: номера документов', () {
    test('все категории, нормализация и дедупликация', () {
      const text =
          'ДОГОВОР ОКАЗАНИЯ УСЛУГ № 148/24\n'
          'Контракт N 15-А\n'
          'Соглашение # 7-к\n'
          'АКТ СДАЧИ-ПРИЁМКИ № 12-А\n'
          'Акт выполненных работ № 3\n'
          'ПРИКАЗ № 45-к\n'
          'Счёт-фактура № 77/1\n'
          'Счёт на оплату № 10\n'
          'Товарная накладная № 88-н\n'
          'Доверенность № 5-д\n'
          'Полис ОСАГО № 1234567890\n'
          'Повтор договора № 148 / 24\n'
          'Расчётный счёт № 40702810938000012345\n';
      final result = RequisitesExtractor.extract(text);
      final valuesByCategory = <String, List<String>>{};
      for (final number in result.documentNumbers) {
        valuesByCategory
            .putIfAbsent(number.category, () => <String>[])
            .add(number.value);
      }
      expect(valuesByCategory['contract'], <String>['148/24', '15-А', '7-к']);
      expect(valuesByCategory['act'], <String>['12-А', '3']);
      expect(valuesByCategory['order'], <String>['45-к']);
      expect(valuesByCategory['invoice'], <String>['77/1', '10']);
      expect(valuesByCategory['waybill'], <String>['88-н']);
      expect(valuesByCategory['power_of_attorney'], <String>['5-д']);
      expect(valuesByCategory['policy'], <String>['1234567890']);
      expect(result.documentNumbers.length, 11);
      final first = result.documentNumbers.first;
      expect(first.category, 'contract');
      expect(first.value, '148/24');
      expect(first.context, 'ДОГОВОР ОКАЗАНИЯ УСЛУГ № 148/24');
    });
  });

  group('RequisitesExtractor: суммы и НДС', () {
    test('форматы тысяч, валюты и контекст', () {
      const text =
          'Итого: 12 500,00 руб. Аванс 15\u00A0000,50\u00A0₽. '
          'Курс 1\u202F234\u202F567.89 USD. '
          'Цена \$ 1 000.00 и € 250,5. '
          'Сумма 1.234.567,89 руб. и 1,234,567.89 EUR.';
      final result = RequisitesExtractor.extract(text);
      final byAmount = <String, List<ExtractedAmount>>{};
      for (final amount in result.amounts) {
        byAmount
            .putIfAbsent(amount.amount, () => <ExtractedAmount>[])
            .add(amount);
      }
      final total = byAmount['12500.00']!.single;
      expect(total.currency, 'RUB');
      expect(total.context, 'total');
      expect(total.rawText, contains('12 500,00 руб.'));
      expect(byAmount['15000.50']!.single.currency, 'RUB');
      expect(
        byAmount['1234567.89']!.map((a) => a.currency),
        containsAll(<String>['USD', 'RUB', 'EUR']),
      );
      expect(byAmount['1000.00']!.single.currency, 'USD');
      expect(byAmount['250.50']!.single.currency, 'EUR');
      expect(byAmount['1000.00']!.single.context, 'amount');
    });

    test('НДС 20% с итогом и отдельной суммой НДС', () {
      const text =
          'Стоимость услуг 100 000,00 руб., в том числе НДС 20% — '
          '16 666,67 руб.';
      final result = RequisitesExtractor.extract(text);
      expect(result.vatRate, 20);
      expect(result.vatAmount, '16666.67');
      expect(result.amounts.length, 2);
      final total = result.amounts.first;
      expect(total.amount, '100000.00');
      expect(total.context, 'total');
      expect(total.vatRate, 20);
      expect(total.vatAmount, '16666.67');
      final vat = result.amounts.last;
      expect(vat.amount, '16666.67');
      expect(vat.currency, 'RUB');
      expect(vat.context, 'vat');
      expect(vat.vatRate, 20);
    });

    test('НДС без валюты: валюта берётся из контекста/по умолчанию RUB', () {
      const text = 'Итого: 15 000,00 руб. в том числе НДС 20% — 2 500,00';
      final result = RequisitesExtractor.extract(text);
      expect(result.vatRate, 20);
      expect(result.vatAmount, '2500.00');
      expect(result.amounts.length, 2);
      final total = result.amounts.first;
      expect(total.amount, '15000.00');
      expect(total.context, 'total');
      expect(total.vatRate, 20);
      expect(total.vatAmount, '2500.00');
      final vat = result.amounts.last;
      expect(vat.amount, '2500.00');
      expect(vat.currency, 'RUB');
      expect(vat.context, 'vat');
      expect(vat.rawText, contains('2 500,00'));
    });

    test('ставки НДС берутся из текста, а не хардкодятся', () {
      for (final rate in <int>[5, 7, 10, 20]) {
        final result = RequisitesExtractor.extract(
          'Итого: 110,00 руб. НДС $rate% — 10,00 руб.',
        );
        expect(result.vatRate, rate, reason: 'ставка $rate%');
        expect(result.vatAmount, '10.00', reason: 'ставка $rate%');
        final total = result.amounts.firstWhere((a) => a.amount == '110.00');
        expect(total.vatRate, rate);
        expect(total.vatAmount, '10.00');
        final vat = result.amounts.firstWhere((a) => a.amount == '10.00');
        expect(vat.context, 'vat');
        expect(vat.vatRate, rate);
      }
    });

    test('сумма с НДС — итоговая, а не сумма налога', () {
      for (final rate in <int>[5, 7, 10, 20]) {
        final result = RequisitesExtractor.extract(
          'Сумма с НДС $rate%: 1 100,00 руб.',
        );
        expect(result.vatRate, rate);
        expect(result.vatAmount, isNull);
        expect(result.amounts.length, 1);
        final amount = result.amounts.single;
        expect(amount.amount, '1100.00');
        expect(amount.context, 'total');
        expect(amount.vatRate, rate);
        expect(amount.vatAmount, isNull);
      }
    });

    test('без НДС и НДС не облагается → ставка 0', () {
      final first = RequisitesExtractor.extract('Цена: 5 000,00 руб. без НДС.');
      expect(first.vatRate, 0);
      expect(first.vatAmount, isNull);
      expect(first.amounts.single.amount, '5000.00');
      expect(first.amounts.single.vatRate, 0);

      final second = RequisitesExtractor.extract(
        'НДС не облагается. Стоимость 1 000,00 руб.',
      );
      expect(second.vatRate, 0);
      expect(second.vatAmount, isNull);
      expect(second.amounts.single.amount, '1000.00');
    });

    test('числа без валюты и проценты не становятся суммами', () {
      final result = RequisitesExtractor.extract(
        'Количество 100 шт., срок 30 дней, ставка 15%.',
      );
      expect(result.amounts, isEmpty);
      expect(result.vatRate, isNull);
      expect(result.vatAmount, isNull);
    });

    test('валюты: евро, доллары и сокращение «р.»', () {
      const text =
          'Цена 1 000,00 евро и 2 500,50 долларов США, '
          'доставка 300 р. и 450 руб.';
      final result = RequisitesExtractor.extract(text);
      final byAmount = <String, ExtractedAmount>{
        for (final amount in result.amounts) amount.amount: amount,
      };
      expect(byAmount['1000.00']!.currency, 'EUR');
      expect(byAmount['1000.00']!.rawText, contains('евро'));
      expect(byAmount['2500.50']!.currency, 'USD');
      expect(byAmount['2500.50']!.rawText, contains('долларов'));
      expect(byAmount['300.00']!.currency, 'RUB');
      expect(byAmount['300.00']!.rawText, contains('р.'));
      expect(byAmount['450.00']!.currency, 'RUB');
    });

    test('НДС в скобках и валютные итоги', () {
      const text =
          'Итого: 120 000,00 руб., в том числе НДС (20%) — 20 000,00 руб.';
      final result = RequisitesExtractor.extract(text);
      expect(result.vatRate, 20);
      expect(result.vatAmount, '20000.00');
      expect(result.amounts, hasLength(2));
      final total = result.amounts.first;
      expect(total.amount, '120000.00');
      expect(total.context, 'total');
      expect(total.vatRate, 20);
      expect(total.vatAmount, '20000.00');
      final vat = result.amounts.last;
      expect(vat.amount, '20000.00');
      expect(vat.context, 'vat');
      expect(vat.vatRate, 20);

      final euro = RequisitesExtractor.extract(
        'Стоимость с НДС (10%): 1 100,00 евро',
      );
      expect(euro.vatRate, 10);
      expect(euro.vatAmount, isNull);
      expect(euro.amounts, hasLength(1));
      final amount = euro.amounts.single;
      expect(amount.amount, '1100.00');
      expect(amount.currency, 'EUR');
      expect(amount.context, 'total');
      expect(amount.vatRate, 10);
    });
  });

  group('RequisitesExtractor: банковские реквизиты', () {
    test('ИНН, КПП, ОГРН, СНИЛС, БИК и счета с проверкой ключа', () {
      const text =
          'ИНН 7707083893, КПП 770201001, ОГРН 1027700132195, '
          'СНИЛС 112-233-445 95. БИК 044525225, расчётный счёт '
          '40702810938000012345. Корреспондентский счёт '
          '30101810800000000746, БИК 049805000.';
      final result = RequisitesExtractor.extract(text);
      final bank = result.bankDetails;
      expect(bank.inn, <String>['7707083893']);
      expect(bank.kpp, <String>['770201001']);
      expect(bank.ogrn, <String>['1027700132195']);
      expect(bank.snils, <String>['11223344595']);
      expect(bank.bik, <String>['044525225', '049805000']);
      expect(bank.accounts.length, 2);

      final settlement = bank.accounts[0];
      expect(settlement.account, '40702810938000012345');
      expect(settlement.accountType, 'settlement');
      expect(settlement.bik, '044525225');
      expect(settlement.validKey, isTrue);
      expect(settlement.keyMode, 'bank');

      final correspondent = bank.accounts[1];
      expect(correspondent.account, '30101810800000000746');
      expect(correspondent.accountType, 'correspondent');
      expect(correspondent.bik, '049805000');
      expect(correspondent.validKey, isTrue);
      expect(correspondent.keyMode, 'rkc');
    });

    test('невалидные ИНН/КПП и КПП без контекста отсеиваются', () {
      const text =
          'ИНН 7707083894, 770201001, КПП 770200001, КПП 770201000, '
          'ОГРН 1027700132196, СНИЛС 112-233-445 94.';
      final result = RequisitesExtractor.extract(text);
      expect(result.bankDetails.inn, isEmpty);
      expect(result.bankDetails.kpp, isEmpty);
      expect(result.bankDetails.ogrn, isEmpty);
      expect(result.bankDetails.snils, isEmpty);
    });

    test('счёт без БИК: ключ не проверяется, тип берётся из префикса', () {
      final result = RequisitesExtractor.extract(
        'Счёт 40702810938000012345 и счёт 30101810800000000746.',
      );
      expect(result.bankDetails.bik, isEmpty);
      expect(result.bankDetails.accounts.length, 2);
      final first = result.bankDetails.accounts[0];
      expect(first.accountType, 'settlement');
      expect(first.bik, isNull);
      expect(first.validKey, isNull);
      final second = result.bankDetails.accounts[1];
      expect(second.accountType, 'correspondent');
      expect(second.bik, isNull);
      expect(second.validKey, isNull);
    });

    test('неверный контрольный ключ счёта помечается validKey=false', () {
      final result = RequisitesExtractor.extract(
        'БИК 044525225, р/с 40702810938000012346.',
      );
      expect(result.bankDetails.accounts, hasLength(1));
      final account = result.bankDetails.accounts.single;
      expect(account.bik, '044525225');
      expect(account.validKey, isFalse);
    });

    test('блоки OCR: текст из блоков и пространственный контекст', () {
      final blocks = <OcrTextBlock>[
        const OcrTextBlock(
          text: 'р/с 40702810938000012345',
          left: 10,
          top: 100,
          right: 260,
          bottom: 120,
        ),
        const OcrTextBlock(
          text: 'БИК 044525225',
          left: 270,
          top: 100,
          right: 430,
          bottom: 120,
        ),
      ];
      final fromBlocks = RequisitesExtractor.extract('', blocks: blocks);
      expect(fromBlocks.bankDetails.bik, <String>['044525225']);
      expect(fromBlocks.bankDetails.accounts, hasLength(1));
      expect(fromBlocks.bankDetails.accounts.single.validKey, isTrue);

      final withText = RequisitesExtractor.extract(
        'р/с 40702810938000012345',
        blocks: blocks,
      );
      final account = withText.bankDetails.accounts.single;
      expect(account.bik, '044525225');
      expect(account.validKey, isTrue);
      expect(account.accountType, 'settlement');
    });

    test('блоки OCR: КПП по ярлыку в соседнем блоке', () {
      final blocks = <OcrTextBlock>[
        const OcrTextBlock(
          text: 'КПП',
          left: 10,
          top: 20,
          right: 50,
          bottom: 40,
        ),
        const OcrTextBlock(
          text: '770201001',
          left: 60,
          top: 20,
          right: 170,
          bottom: 40,
        ),
      ];
      final result = RequisitesExtractor.extract('770201001', blocks: blocks);
      expect(result.bankDetails.kpp, <String>['770201001']);
    });
  });

  group('RequisitesExtractor: организации', () {
    test('ОПФ, кавычки, ИНН/ОГРН рядом и дедупликация', () {
      const text =
          'ООО «Ромашка», ИНН 7707083893, ОГРН 1027700132195. '
          'ООО "Василёк" ИНН 500100732259. '
          'АО Ромашка, ИНН 7707083893. '
          'ООО является партнёром. '
          'Повтор: ООО «Ромашка».';
      final result = RequisitesExtractor.extract(text);
      expect(result.organizations, hasLength(3));
      final romashka = result.organizations[0];
      expect(romashka.name, 'ООО «Ромашка»');
      expect(romashka.opf, 'ООО');
      expect(romashka.inn, '7707083893');
      expect(romashka.ogrn, '1027700132195');

      final vasilek = result.organizations[1];
      expect(vasilek.name, 'ООО «Василёк»');
      expect(vasilek.inn, '500100732259');

      final ao = result.organizations[2];
      expect(ao.name, 'АО Ромашка');
      expect(ao.opf, 'АО');
      expect(ao.inn, '7707083893');
      expect(
        result.organizations.where((o) => o.name.contains('является')),
        isEmpty,
      );
    });
  });

  group('RequisitesExtractor: физлица', () {
    test('ФИО, инициалы, роли и стоп-слова', () {
      const text =
          'Генеральный директор ООО «Ромашка» Иванов Иван Иванович\n'
          'Главный бухгалтер: Петров П.П.\n'
          'Исполнитель: И.И. Сидоров\n'
          'Договор Оказания Услуг\n'
          'Акт Выполненных Работ\n';
      final result = RequisitesExtractor.extract(text);
      expect(result.persons, hasLength(3));
      final byName = <String, ExtractedPerson>{
        for (final person in result.persons) person.name: person,
      };
      expect(byName.containsKey('Иванов Иван Иванович'), isTrue);
      expect(byName['Иванов Иван Иванович']!.role, 'генеральный директор');
      expect(byName['Петров П.П.']!.role, 'главный бухгалтер');
      expect(byName['И.И. Сидоров']!.role, 'исполнитель');
      expect(
        result.persons.where(
          (p) => p.name.contains('Оказания') || p.name.contains('Выполненных'),
        ),
        isEmpty,
      );
    });

    test('ФИО без роли и дедупликация', () {
      const text =
          'Иванов Иван Иванович подписал документ. '
          'Повторно: Иванов Иван Иванович.';
      final result = RequisitesExtractor.extract(text);
      expect(result.persons, hasLength(1));
      expect(result.persons.single.name, 'Иванов Иван Иванович');
      expect(result.persons.single.role, isNull);
    });
  });

  group('RequisitesExtractor: категория и сущности', () {
    test('определение категории документа', () {
      expect(
        RequisitesExtractor.extract('ДОГОВОР ОКАЗАНИЯ УСЛУГ № 148/24')
            .documentCategory,
        'contract',
      );
      expect(
        RequisitesExtractor.extract('АКТ СДАЧИ-ПРИЁМКИ № 12-А')
            .documentCategory,
        'act',
      );
      expect(
        RequisitesExtractor.extract('СЧЁТ-ФАКТУРА № 77/1').documentCategory,
        'invoice',
      );
      expect(
        RequisitesExtractor.extract('ПРИКАЗ № 45-к').documentCategory,
        'order',
      );
      expect(
        RequisitesExtractor.extract('СТРАХОВОЙ ПОЛИС ОСАГО').documentCategory,
        'policy',
      );
      expect(
        RequisitesExtractor.extract('ДОВЕРЕННОСТЬ № 5-д').documentCategory,
        'power_of_attorney',
      );
      expect(
        RequisitesExtractor.extract('Просто заметка без реквизитов')
            .documentCategory,
        'other',
      );
    });

    test('плоский список сущностей, keywords и toJson', () {
      const text =
          'ДОГОВОР ОКАЗАНИЯ УСЛУГ № 148/24 от 24 октября 2024 г.\n'
          'Исполнитель: Иванов Иван Иванович\n'
          'ООО «Ромашка», ИНН 7707083893, КПП 770201001, '
          'ОГРН 1027700132195, СНИЛС 112-233-445 95\n'
          'БИК 044525225, р/с 40702810938000012345\n'
          'Итого: 12 500,00 руб. НДС 20% — 2 500,00 руб.\n';
      final result = RequisitesExtractor.extract(text);
      final entityTypes = result.entities.map((e) => e.type).toSet();
      expect(
        entityTypes,
        containsAll(<String>[
          'date',
          'document_number',
          'amount',
          'inn',
          'kpp',
          'ogrn',
          'snils',
          'bik',
          'bank_account',
          'organization',
          'person',
        ]),
      );
      expect(result.keywords, contains('оказания услуг'));
      expect(result.keywords, contains('исполнитель'));
      expect(result.keywords, contains('инн'));
      final json = result.toJson();
      expect(
        json.keys,
        containsAll(<String>[
          'dates',
          'document_numbers',
          'amounts',
          'bank_details',
          'organizations',
          'persons',
          'document_category',
          'keywords',
          'entities',
          'vat_rate',
          'vat_amount',
        ]),
      );
      final entityJson = (json['entities']! as List<Object?>)
          .cast<Map<String, Object?>>();
      expect(entityJson.any((e) => e['type'] == 'date'), isTrue);
      expect(
        entityJson.firstWhere((e) => e['type'] == 'date')['normalized'],
        'issue_date',
      );
    });

    test('пустой, мусорный и очень длинный текст не падают', () {
      final empty = RequisitesExtractor.extract('');
      expect(empty.isEmpty, isTrue);
      expect(empty.documentCategory, 'other');
      expect(empty.toJson()['dates'], isEmpty);

      final garbage = RequisitesExtractor.extract('!!! ??? @@@ ### %%% ***');
      expect(garbage.dates, isEmpty);
      expect(garbage.documentNumbers, isEmpty);
      expect(garbage.amounts, isEmpty);
      expect(garbage.organizations, isEmpty);
      expect(garbage.persons, isEmpty);
      expect(garbage.documentCategory, 'other');

      final longText = List<String>.filled(
        4000,
        'Обычный текст без реквизитов 0000 и дат. ',
      ).join();
      expect(longText.length, greaterThan(100000));
      final longResult = RequisitesExtractor.extract(longText);
      expect(longResult.isEmpty, isTrue);

      final digits = List<String>.filled(100000, '9').join();
      final digitsResult = RequisitesExtractor.extract(digits);
      expect(digitsResult.isEmpty, isTrue);
    });
  });
}
