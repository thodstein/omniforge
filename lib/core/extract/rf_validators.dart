/// Режимы расчёта контрольного ключа двадцатизначного счёта по БИК.
///
/// Значения используются в [AccountKeyValidation.mode]:
/// * [rkc] — счёт открыт в подразделении Банка России (РКЦ): условный номер
///   формируется из 5–6 разрядов БИК с ведущим нулём;
/// * [bank] — счёт открыт в кредитной организации: условный номер
///   формируется из 7–9 разрядов БИК.
abstract final class AccountKeyModes {
  static const String rkc = 'rkc';
  static const String bank = 'bank';
}

/// Результат проверки контрольного ключа счёта по БИК.
///
/// Алгоритм — Положение Банка России № 515 от 08.09.1997: 23 позиции
/// (3 разряда условного номера + 20 цифр счёта), веса `7, 1, 3` повторяются,
/// суммируются младшие разряды произведений цифр на веса; контрольный ключ
/// (9-я цифра счёта) равен `(сумма % 10 * 3) % 10`. Официальная проверка
/// эквивалентна тому, что та же сумма с учётом фактической ключевой цифры
/// оканчивается на 0.
class AccountKeyValidation {
  const AccountKeyValidation({
    required this.valid,
    this.expectedKey,
    this.mode,
  });

  /// Прошёл ли счёт проверку по контрольному ключу.
  final bool valid;

  /// Рассчитанный контрольный ключ (9-я цифра счёта), если входные данные
  /// корректны. Для невалидного счёта с корректным форматом содержит ключ,
  /// ожидаемый для проверенного режима.
  final int? expectedKey;

  /// Режим проверки ([AccountKeyModes.rkc] или [AccountKeyModes.bank]).
  final String? mode;

  Map<String, Object?> toJson() => <String, Object?>{
    'valid': valid,
    'expected_key': expectedKey,
    'mode': mode,
  };
}

/// Детерминированные офлайн-валидаторы российских реквизитов.
///
/// Все функции чистые, не обращаются к сети и не используют генераторы
/// случайных чисел. Строковые валидаторы ожидают цифровую запись без
/// разделителей (нормализацию `112-233-445 95` → `11223344595` выполняет
/// вызывающий код).
abstract final class RfValidators {
  static final RegExp _digitsOnly = RegExp(r'^\d+$');
  static final RegExp _bikPattern = RegExp(r'^04\d{7}$');

  /// Только цифры и непустая строка.
  static bool isDigitsOnly(String value) =>
      value.isNotEmpty && _digitsOnly.hasMatch(value);

  /// ИНН: 10 цифр (юридическое лицо) или 12 цифр (физическое лицо /
  /// индивидуальный предприниматель) с контрольными разрядами.
  static bool validateInn(String value) {
    if (value.length == 10) return validateInn10(value);
    if (value.length == 12) return validateInn12(value);
    return false;
  }

  /// ИНН из 10 цифр: веса `2,4,10,3,5,9,4,6,8`, контрольный разряд
  /// `(сумма % 11) % 10`.
  static bool validateInn10(String value) {
    if (value.length != 10 || !isDigitsOnly(value)) return false;
    const weights = <int>[2, 4, 10, 3, 5, 9, 4, 6, 8];
    var sum = 0;
    for (var i = 0; i < 9; i++) {
      sum += (value.codeUnitAt(i) - 0x30) * weights[i];
    }
    final check = (sum % 11) % 10;
    return check == value.codeUnitAt(9) - 0x30;
  }

  /// ИНН из 12 цифр: два контрольных разряда с весами
  /// `7,2,4,10,3,5,9,4,6,8` и `3,7,2,4,10,3,5,9,4,6,8`.
  static bool validateInn12(String value) {
    if (value.length != 12 || !isDigitsOnly(value)) return false;
    const weights1 = <int>[7, 2, 4, 10, 3, 5, 9, 4, 6, 8];
    const weights2 = <int>[3, 7, 2, 4, 10, 3, 5, 9, 4, 6, 8];
    var sum1 = 0;
    for (var i = 0; i < 10; i++) {
      sum1 += (value.codeUnitAt(i) - 0x30) * weights1[i];
    }
    final check1 = (sum1 % 11) % 10;
    if (check1 != value.codeUnitAt(10) - 0x30) return false;
    var sum2 = 0;
    for (var i = 0; i < 11; i++) {
      sum2 += (value.codeUnitAt(i) - 0x30) * weights2[i];
    }
    final check2 = (sum2 % 11) % 10;
    return check2 == value.codeUnitAt(11) - 0x30;
  }

  /// ОГРН: 13 цифр (юридическое лицо) или 15 цифр (индивидуальный
  /// предприниматель).
  static bool validateOgrn(String value) {
    if (value.length == 13) return validateOgrn13(value);
    if (value.length == 15) return validateOgrn15(value);
    return false;
  }

  /// ОГРН юридического лица: 13 цифр, первая цифра `1` или `5`,
  /// контрольный разряд `(первые 12 цифр % 11) % 10`.
  static bool validateOgrn13(String value) {
    if (value.length != 13 || !isDigitsOnly(value)) return false;
    final first = value.codeUnitAt(0) - 0x30;
    if (first != 1 && first != 5) return false;
    final body = int.tryParse(value.substring(0, 12));
    if (body == null) return false;
    final control = (body % 11) % 10;
    return control == value.codeUnitAt(12) - 0x30;
  }

  /// ОГРНИП: 15 цифр, первая цифра `3`, контрольный разряд
  /// `(первые 14 цифр % 13) % 10`.
  static bool validateOgrn15(String value) {
    if (value.length != 15 || !isDigitsOnly(value)) return false;
    if (value.codeUnitAt(0) != 0x33) return false;
    final body = int.tryParse(value.substring(0, 14));
    if (body == null) return false;
    final control = (body % 13) % 10;
    return control == value.codeUnitAt(14) - 0x30;
  }

  /// СНИЛС: 11 цифр (9 цифр номера + 2 контрольных разряда).
  ///
  /// Веса `9..1` для первых девяти цифр; если сумма меньше 100, контрольное
  /// число равно сумме; для 100 и 101 — 0; иначе остаток от деления на 101
  /// (остаток 100 приводится к 0).
  static bool validateSnils(String value) {
    if (value.length != 11 || !isDigitsOnly(value)) return false;
    var sum = 0;
    for (var i = 0; i < 9; i++) {
      sum += (value.codeUnitAt(i) - 0x30) * (9 - i);
    }
    int check;
    if (sum < 100) {
      check = sum;
    } else if (sum == 100 || sum == 101) {
      check = 0;
    } else {
      final mod = sum % 101;
      check = mod == 100 ? 0 : mod;
    }
    final actual = int.parse(value.substring(9));
    return check == actual;
  }

  /// Проверка контрольной суммы Луна для строки цифр (без проверки длины
  /// карты и однообразия цифр).
  static bool validateLuhn(String digits) {
    if (digits.length < 2 || !isDigitsOnly(digits)) return false;
    var sum = 0;
    var doubleIt = false;
    for (var i = digits.length - 1; i >= 0; i--) {
      var value = digits.codeUnitAt(i) - 0x30;
      if (doubleIt) {
        value *= 2;
        if (value > 9) value -= 9;
      }
      sum += value;
      doubleIt = !doubleIt;
    }
    return sum % 10 == 0;
  }

  /// Номер банковской карты: 16–19 цифр, проходит Луна и не состоит из
  /// одинаковых цифр (отсев `0000...` и аналогичных заглушек).
  static bool validateBankCard(String value) {
    if (value.length < 16 || value.length > 19) return false;
    if (!isDigitsOnly(value)) return false;
    if (!validateLuhn(value)) return false;
    final first = value[0];
    for (var i = 1; i < value.length; i++) {
      if (value[i] != first) return true;
    }
    return false;
  }

  /// Паспорт РФ (серия + номер): 10 цифр, первые две — код региона `01..99`.
  static bool validatePassportRf(String value) {
    if (value.length != 10 || !isDigitsOnly(value)) return false;
    final region = int.tryParse(value.substring(0, 2));
    return region != null && region >= 1 && region <= 99;
  }

  /// Телефон РФ: 11 цифр, первая `7` или `8`.
  static bool validatePhoneRf(String value) {
    if (value.length != 11 || !isDigitsOnly(value)) return false;
    final first = value.codeUnitAt(0) - 0x30;
    return first == 7 || first == 8;
  }

  /// КПП: ровно 9 цифр вида `NNNNPPSSS`, где:
  /// * `NNNN` — код налогового органа (проверяется только как 4 цифры,
  ///   без сверки с реестром ФНС — приложение офлайн);
  /// * `PP` — причина постановки на учёт, `01..99` (не `00`);
  /// * `SSS` — порядковый номер, `001..999` (не `000`).
  ///
  /// Контрольной суммы у КПП нет.
  static bool validateKpp(String value) {
    if (value.length != 9 || !isDigitsOnly(value)) return false;
    final reason = int.tryParse(value.substring(4, 6));
    if (reason == null || reason < 1 || reason > 99) return false;
    final serial = int.tryParse(value.substring(6, 9));
    if (serial == null || serial < 1 || serial > 999) return false;
    return true;
  }

  /// БИК кредитной организации РФ: ровно 9 цифр, начинается с `04`.
  static bool validateBik(String value) => _bikPattern.hasMatch(value);

  /// Вычисляет контрольный ключ (9-ю цифру) счёта по БИК.
  ///
  /// Если [mode] не задан, используется эвристический выбор режима по
  /// балансовому счёту (см. `_preferredMode`). Возвращает `null` при
  /// некорректном счёте/БИК или неизвестном режиме.
  static int? computeAccountKey(String account20, String bik9, {String? mode}) {
    if (account20.length != 20 || !isDigitsOnly(account20)) return null;
    if (!validateBik(bik9)) return null;
    final target = mode ?? preferredAccountKeyMode(account20);
    if (target != AccountKeyModes.rkc && target != AccountKeyModes.bank) {
      return null;
    }
    return _computeKeyForMode(account20, bik9, target);
  }

  /// Эвристический выбор режима контрольного ключа по балансовому счёту:
  /// * `301`, `401`–`406` → [AccountKeyModes.rkc];
  /// * `407`, `408` → [AccountKeyModes.bank];
  /// * остальные — [AccountKeyModes.rkc] (первичная проверка), с проверкой
  ///   альтернативного режима в [validateAccountKey].
  static String preferredAccountKeyMode(String account20) {
    if (account20.length < 3 || !isDigitsOnly(account20.substring(0, 3))) {
      return AccountKeyModes.rkc;
    }
    final balance = int.parse(account20.substring(0, 3));
    if (balance == 301) return AccountKeyModes.rkc;
    if (balance >= 401 && balance <= 406) return AccountKeyModes.rkc;
    if (balance == 407 || balance == 408) return AccountKeyModes.bank;
    return AccountKeyModes.rkc;
  }

  /// Проверяет контрольный ключ 20-значного счёта по БИК.
  ///
  /// При явном [mode] проверяется только указанный режим. Без [mode]
  /// сначала проверяется эвристически выбранный режим, при неудаче —
  /// альтернативный; в результате возвращается фактически использованный
  /// режим. Если ни один режим не подошёл, возвращается невалидный результат
  /// с ожидаемым ключом основного режима.
  static AccountKeyValidation validateAccountKey(
    String account20,
    String bik9, {
    String? mode,
  }) {
    if (account20.length != 20 ||
        !isDigitsOnly(account20) ||
        !validateBik(bik9)) {
      return AccountKeyValidation(valid: false, mode: mode);
    }
    final actualKey = account20.codeUnitAt(8) - 0x30;
    if (mode != null) {
      if (mode != AccountKeyModes.rkc && mode != AccountKeyModes.bank) {
        return AccountKeyValidation(valid: false, mode: mode);
      }
      final expected = _computeKeyForMode(account20, bik9, mode);
      if (expected == null) {
        return AccountKeyValidation(valid: false, mode: mode);
      }
      return AccountKeyValidation(
        valid:
            actualKey == expected &&
            _sumWithKey(account20, bik9, mode) % 10 == 0,
        expectedKey: expected,
        mode: mode,
      );
    }

    final primary = preferredAccountKeyMode(account20);
    final primaryKey = _computeKeyForMode(account20, bik9, primary);
    if (primaryKey == null) {
      return const AccountKeyValidation(valid: false);
    }
    if (actualKey == primaryKey &&
        _sumWithKey(account20, bik9, primary) % 10 == 0) {
      return AccountKeyValidation(
        valid: true,
        expectedKey: primaryKey,
        mode: primary,
      );
    }
    final alternative = primary == AccountKeyModes.rkc
        ? AccountKeyModes.bank
        : AccountKeyModes.rkc;
    final alternativeKey = _computeKeyForMode(account20, bik9, alternative);
    if (alternativeKey != null &&
        actualKey == alternativeKey &&
        _sumWithKey(account20, bik9, alternative) % 10 == 0) {
      return AccountKeyValidation(
        valid: true,
        expectedKey: alternativeKey,
        mode: alternative,
      );
    }
    return AccountKeyValidation(
      valid: false,
      expectedKey: primaryKey,
      mode: primary,
    );
  }

  static int? _computeKeyForMode(String account20, String bik9, String mode) {
    final conditional = _conditionalNumber(bik9, mode);
    if (conditional.length != 3) return null;
    final zeroed = '${account20.substring(0, 8)}0${account20.substring(9)}';
    final digits = '$conditional$zeroed';
    var sum = 0;
    for (var i = 0; i < digits.length; i++) {
      final digit = digits.codeUnitAt(i) - 0x30;
      sum += (digit * _accountWeights[i % 3]) % 10;
    }
    return ((sum % 10) * 3) % 10;
  }

  static int _sumWithKey(String account20, String bik9, String mode) {
    final conditional = _conditionalNumber(bik9, mode);
    final digits = '$conditional$account20';
    var sum = 0;
    for (var i = 0; i < digits.length; i++) {
      final digit = digits.codeUnitAt(i) - 0x30;
      sum += (digit * _accountWeights[i % 3]) % 10;
    }
    return sum;
  }

  static String _conditionalNumber(String bik9, String mode) {
    if (mode == AccountKeyModes.rkc) {
      return '0${bik9.substring(4, 6)}';
    }
    if (mode == AccountKeyModes.bank) {
      return bik9.substring(6, 9);
    }
    return '';
  }

  static const List<int> _accountWeights = <int>[7, 1, 3];
}
