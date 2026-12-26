import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/extract/rf_validators.dart';

void main() {
  group('RfValidators: ИНН', () {
    test('валидные 10 и 12 цифр', () {
      expect(RfValidators.validateInn10('7707083893'), isTrue);
      expect(RfValidators.validateInn('7707083893'), isTrue);
      expect(RfValidators.validateInn12('500100732259'), isTrue);
      expect(RfValidators.validateInn('500100732259'), isTrue);
    });

    test('невалидные контрольные разряды, длина и символы', () {
      expect(RfValidators.validateInn10('7707083894'), isFalse);
      expect(RfValidators.validateInn12('500100732258'), isFalse);
      expect(RfValidators.validateInn('770708389'), isFalse);
      expect(RfValidators.validateInn('77070838930'), isFalse);
      expect(RfValidators.validateInn('77070838А3'), isFalse);
    });
  });

  group('RfValidators: ОГРН', () {
    test('валидные ОГРН ЮЛ и ОГРНИП', () {
      expect(RfValidators.validateOgrn13('1027700132195'), isTrue);
      expect(RfValidators.validateOgrn('1027700132195'), isTrue);
      expect(RfValidators.validateOgrn15('304500116000157'), isTrue);
      expect(RfValidators.validateOgrn('304500116000157'), isTrue);
    });

    test('первая цифра и контрольная сумма', () {
      expect(RfValidators.validateOgrn13('1027700132196'), isFalse);
      expect(RfValidators.validateOgrn13('2027700132194'), isFalse);
      expect(RfValidators.validateOgrn13('6027700132194'), isFalse);
      expect(RfValidators.validateOgrn15('304500116000158'), isFalse);
      expect(RfValidators.validateOgrn15('104500116000158'), isFalse);
      expect(RfValidators.validateOgrn15('30450011600015'), isFalse);
    });
  });

  group('RfValidators: СНИЛС', () {
    test('валидный и невалидные', () {
      expect(RfValidators.validateSnils('11223344595'), isTrue);
      expect(RfValidators.validateSnils('11223344594'), isFalse);
      expect(RfValidators.validateSnils('1122334459'), isFalse);
      expect(RfValidators.validateSnils('112-233-445-95'), isFalse);
    });
  });

  group('RfValidators: карта и Луна', () {
    test('валидные номера карт', () {
      expect(RfValidators.validateBankCard('4111111111111111'), isTrue);
      expect(RfValidators.validateLuhn('4111111111111111'), isTrue);
      expect(RfValidators.validateBankCard('5555555555554444'), isTrue);
    });

    test('невалидные номера и однообразные цифры', () {
      expect(RfValidators.validateBankCard('4111111111111112'), isFalse);
      expect(RfValidators.validateBankCard('0000000000000000'), isFalse);
      expect(RfValidators.validateBankCard('411111111111111'), isFalse);
      expect(RfValidators.validateBankCard('41111111111111111111'), isFalse);
      expect(RfValidators.validateLuhn('12'), isFalse);
    });
  });

  group('RfValidators: паспорт РФ и телефон', () {
    test('паспорт: регион 01..99 и длина 10 цифр', () {
      expect(RfValidators.validatePassportRf('4508123456'), isTrue);
      expect(RfValidators.validatePassportRf('0108123456'), isTrue);
      expect(RfValidators.validatePassportRf('0008123456'), isFalse);
      expect(RfValidators.validatePassportRf('450812345'), isFalse);
      expect(RfValidators.validatePassportRf('45081234А6'), isFalse);
    });

    test('телефон РФ: 11 цифр, первая 7 или 8', () {
      expect(RfValidators.validatePhoneRf('79123456789'), isTrue);
      expect(RfValidators.validatePhoneRf('89123456789'), isTrue);
      expect(RfValidators.validatePhoneRf('69123456789'), isFalse);
      expect(RfValidators.validatePhoneRf('7912345678'), isFalse);
    });
  });

  group('RfValidators: КПП и БИК', () {
    test('КПП: NNNNPPSSS, PP 01..99, SSS 001..999', () {
      expect(RfValidators.validateKpp('770201001'), isTrue);
      expect(RfValidators.validateKpp('500108001'), isTrue);
      expect(RfValidators.validateKpp('770200001'), isFalse);
      expect(RfValidators.validateKpp('770201000'), isFalse);
      expect(RfValidators.validateKpp('77020101'), isFalse);
      expect(RfValidators.validateKpp('7702010010'), isFalse);
      expect(RfValidators.validateKpp('7702А1001'), isFalse);
    });

    test('БИК: 9 цифр, начинается с 04', () {
      expect(RfValidators.validateBik('044525225'), isTrue);
      expect(RfValidators.validateBik('049805000'), isTrue);
      expect(RfValidators.validateBik('054525225'), isFalse);
      expect(RfValidators.validateBik('04452522'), isFalse);
      expect(RfValidators.validateBik('04452522A'), isFalse);
    });
  });

  group('RfValidators: контрольный ключ счёта по БИК (№ 515)', () {
    test('официальные примеры РКЦ валидны', () {
      final first = RfValidators.validateAccountKey(
        '30101810800000000746',
        '049805000',
      );
      expect(first.valid, isTrue);
      expect(first.expectedKey, 8);
      expect(first.mode, AccountKeyModes.rkc);

      final second = RfValidators.validateAccountKey(
        '30101810400000000225',
        '044525225',
      );
      expect(second.valid, isTrue);
      expect(second.expectedKey, 4);
      expect(second.mode, AccountKeyModes.rkc);

      final third = RfValidators.validateAccountKey(
        '30101810145250000974',
        '044525974',
      );
      expect(third.valid, isTrue);
      expect(third.expectedKey, 1);
      expect(third.mode, AccountKeyModes.rkc);
    });

    test('испорченная ключевая или последняя цифра отклоняются', () {
      final corruptedKey = RfValidators.validateAccountKey(
        '30101810900000000746',
        '049805000',
      );
      expect(corruptedKey.valid, isFalse);
      expect(corruptedKey.expectedKey, 8);

      final corruptedLast = RfValidators.validateAccountKey(
        '30101810800000000747',
        '049805000',
      );
      expect(corruptedLast.valid, isFalse);
    });

    test('счёт 407 в банковском режиме и явный выбор режима', () {
      final heuristic = RfValidators.validateAccountKey(
        '40702810938000012345',
        '044525225',
      );
      expect(heuristic.valid, isTrue);
      expect(heuristic.expectedKey, 9);
      expect(heuristic.mode, AccountKeyModes.bank);

      final bank = RfValidators.validateAccountKey(
        '40702810938000012345',
        '044525225',
        mode: AccountKeyModes.bank,
      );
      expect(bank.valid, isTrue);
      expect(bank.expectedKey, 9);
      expect(bank.mode, AccountKeyModes.bank);

      final rkc = RfValidators.validateAccountKey(
        '40702810938000012345',
        '044525225',
        mode: AccountKeyModes.rkc,
      );
      expect(rkc.valid, isFalse);
      expect(rkc.expectedKey, 7);
      expect(rkc.mode, AccountKeyModes.rkc);

      expect(
        RfValidators.computeAccountKey(
          '40702810938000012345',
          '044525225',
          mode: AccountKeyModes.bank,
        ),
        9,
      );
      expect(
        RfValidators.computeAccountKey(
          '40702810938000012345',
          '044525225',
          mode: AccountKeyModes.rkc,
        ),
        7,
      );
    });

    test('эвристика: 301 проверяется как РКЦ, при неудаче — банк', () {
      const account = '30101810899999999999';
      final fallback = RfValidators.validateAccountKey(account, '044525225');
      expect(fallback.valid, isTrue);
      expect(fallback.expectedKey, 8);
      expect(fallback.mode, AccountKeyModes.bank);

      final forcedRkc = RfValidators.validateAccountKey(
        account,
        '044525225',
        mode: AccountKeyModes.rkc,
      );
      expect(forcedRkc.valid, isFalse);
    });

    test('некорректные входные данные', () {
      expect(
        RfValidators.validateAccountKey('123', '044525225').valid,
        isFalse,
      );
      expect(
        RfValidators.validateAccountKey(
          '40702810938000012345',
          '123456789',
        ).valid,
        isFalse,
      );
      expect(
        RfValidators.computeAccountKey(
          '40702810938000012345',
          '044525225',
          mode: 'unknown',
        ),
        isNull,
      );
      expect(
        RfValidators.validateAccountKey(
          '40702810938000012345',
          '044525225',
          mode: 'unknown',
        ).valid,
        isFalse,
      );
    });
  });
}
