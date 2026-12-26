/// Тип персональных данных для редакции PDF.
enum PiiType {
  email,
  bankCard,
  ogrn,
  inn,
  snils,
  passportRf,
  bankAccount,
  phone,
}

extension PiiTypeInfo on PiiType {
  String get labelKey {
    switch (this) {
      case PiiType.email:
        return 'pdf.pii.email';
      case PiiType.bankCard:
        return 'pdf.pii.bankCard';
      case PiiType.ogrn:
        return 'pdf.pii.ogrn';
      case PiiType.inn:
        return 'pdf.pii.inn';
      case PiiType.snils:
        return 'pdf.pii.snils';
      case PiiType.passportRf:
        return 'pdf.pii.passportRf';
      case PiiType.bankAccount:
        return 'pdf.pii.bankAccount';
      case PiiType.phone:
        return 'pdf.pii.phone';
    }
  }

  int get priority {
    switch (this) {
      case PiiType.email:
        return 100;
      case PiiType.bankCard:
        return 95;
      case PiiType.ogrn:
        return 90;
      case PiiType.inn:
        return 85;
      case PiiType.snils:
        return 80;
      case PiiType.bankAccount:
        return 75;
      case PiiType.passportRf:
        return 70;
      case PiiType.phone:
        return 60;
    }
  }
}

/// Найденный фрагмент персональных данных в тексте.
class PiiMatch {
  const PiiMatch({
    required this.type,
    required this.value,
    required this.start,
    required this.end,
  });

  final PiiType type;
  final String value;
  final int start;
  final int end;

  Map<String, Object?> toJson() => <String, Object?>{
    'type': type.name,
    'value': value,
    'start': start,
    'end': end,
  };
}

/// Детерминированный офлайн-детектор чувствительных данных (для True Redaction).
///
/// Ищет e-mail, телефоны РФ, номера банковских карт (Луна), СНИЛС, ИНН (10/12),
/// ОГРН (13/15), паспорт РФ (серия 4 + номер 6) и 20-значные счета. Числовые
/// совпадения проверяются контрольными суммами и границами цифр; пересечения
/// разрешаются по приоритету типа.
abstract final class PiiDetector {
  static final RegExp _email = RegExp(
    r'[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-zА-Яа-я]{2,}',
  );
  static final RegExp _phone = RegExp(
    r'(?:\+7|8)[\s\-()]{0,2}\d{3}[\s\-()]{0,2}\d{3}[\s\-()]{0,2}\d{2}[\s\-()]{0,2}\d{2}',
  );
  static final RegExp _snils = RegExp(
    r'\d{3}[\s\-]?\d{3}[\s\-]?\d{3}[\s\-]?\d{2}',
  );
  static final RegExp _inn10 = RegExp(r'\d{10}');
  static final RegExp _inn12 = RegExp(r'\d{12}');
  static final RegExp _ogrn13 = RegExp(r'\d{13}');
  static final RegExp _ogrn15 = RegExp(r'\d{15}');
  static final RegExp _card = RegExp(
    r'\d{4}[\s\-]?\d{4}[\s\-]?\d{4}[\s\-]?\d{4}(?:[\s\-]?\d{1,3})?',
  );
  static final RegExp _account = RegExp(r'\d{20}');
  static final RegExp _passport = RegExp(
    r'\d{2}\s?\d{2}\s*(?:№\s*|N\s*)?\d{6}',
  );

  /// Возвращает непересекающиеся совпадения, отсортированные по позиции.
  static List<PiiMatch> detect(String text, {bool validate = true}) {
    if (text.isEmpty) return const <PiiMatch>[];
    final candidates = <PiiMatch>[];

    for (final match in _overlappingMatches(_email, text)) {
      final value = match.value;
      if (value.length >= 5) {
        candidates.add(
          PiiMatch(
            type: PiiType.email,
            value: value,
            start: match.start,
            end: match.end,
          ),
        );
      }
    }

    void addNumeric(
      RegExp pattern,
      PiiType type,
      bool Function(String digits) validator, {
      int minLength = 1,
      int? maxLength,
    }) {
      for (final match in _overlappingMatches(pattern, text)) {
        final raw = match.value;
        if (_isDigitBoundaryAdjacent(text, match.start, match.end)) continue;
        if (_overlapsRawDigitRun(text, match.start, match.end, minLength)) {
          continue;
        }
        final digits = raw.replaceAll(RegExp(r'\D'), '');
        if (digits.length < minLength) continue;
        if (maxLength != null && digits.length > maxLength) continue;
        if (validate && !validator(digits)) continue;
        candidates.add(
          PiiMatch(type: type, value: raw, start: match.start, end: match.end),
        );
      }
    }

    addNumeric(
      _account,
      PiiType.bankAccount,
      _alwaysValid,
      minLength: 20,
      maxLength: 20,
    );
    addNumeric(
      _card,
      PiiType.bankCard,
      _validLuhn,
      minLength: 16,
      maxLength: 19,
    );
    addNumeric(
      _ogrn13,
      PiiType.ogrn,
      _validOgrn13,
      minLength: 13,
      maxLength: 13,
    );
    addNumeric(
      _ogrn15,
      PiiType.ogrn,
      _validOgrn15,
      minLength: 15,
      maxLength: 15,
    );
    addNumeric(_inn10, PiiType.inn, _validInn10, minLength: 10, maxLength: 10);
    addNumeric(_inn12, PiiType.inn, _validInn12, minLength: 12, maxLength: 12);
    addNumeric(
      _snils,
      PiiType.snils,
      _validSnils,
      minLength: 11,
      maxLength: 11,
    );
    addNumeric(
      _phone,
      PiiType.phone,
      _validPhone,
      minLength: 11,
      maxLength: 11,
    );
    addNumeric(
      _passport,
      PiiType.passportRf,
      _validPassport,
      minLength: 10,
      maxLength: 10,
    );

    candidates.sort((a, b) {
      final byStart = a.start.compareTo(b.start);
      if (byStart != 0) return byStart;
      final byPriority = b.type.priority.compareTo(a.type.priority);
      if (byPriority != 0) return byPriority;
      return (b.end - b.start).compareTo(a.end - a.start);
    });

    final accepted = <PiiMatch>[];
    for (final candidate in candidates) {
      final overlaps = accepted.any(
        (existing) =>
            candidate.start < existing.end && candidate.end > existing.start,
      );
      if (!overlaps) accepted.add(candidate);
    }
    accepted.sort((a, b) => a.start.compareTo(b.start));
    return accepted;
  }

  /// Ищет совпадения с перекрытиями (обычный `allMatches` «съедает» хвост
  /// предыдущего числа, например `259 112-233-44` вместо СНИЛС после ИНН).
  static Iterable<_RawMatch> _overlappingMatches(
    RegExp pattern,
    String text,
  ) sync* {
    var from = 0;
    while (from < text.length) {
      final match = pattern.firstMatch(text.substring(from));
      if (match == null) return;
      final start = from + match.start;
      final end = from + match.end;
      if (end <= start) {
        from++;
        continue;
      }
      yield _RawMatch(start, end, text.substring(start, end));
      from = start + 1;
    }
  }

  static const bool Function(String) _alwaysValid = _validAlways;

  static bool _validAlways(String _) => true;

  static bool _isDigitBoundaryAdjacent(String text, int start, int end) {
    if (start > 0 && _isDigit(text.codeUnitAt(start - 1))) return true;
    if (end < text.length && _isDigit(text.codeUnitAt(end))) return true;
    return false;
  }

  static bool _overlapsRawDigitRun(
    String text,
    int start,
    int end,
    int minLength,
  ) {
    // Защита от совпадений внутри более длинных цифровых/алфавитных токенов
    // (например, ИНН внутри 20-значного счёта или карты).
    var left = start;
    while (left > 0 && _isAlnum(text.codeUnitAt(left - 1))) {
      left--;
    }
    var right = end;
    while (right < text.length && _isAlnum(text.codeUnitAt(right))) {
      right++;
    }
    if (left == start && right == end) return false;
    final token = text.substring(left, right);
    final digitsOnly = RegExp(r'^[\d\s\-()№N]+$').hasMatch(token);
    if (!digitsOnly) return false;
    final digitCount = token.replaceAll(RegExp(r'\D'), '').length;
    return digitCount > (end - start) + 2 || digitCount < minLength;
  }

  static bool _isDigit(int code) => code >= 0x30 && code <= 0x39;

  static bool _isAlnum(int code) =>
      _isDigit(code) ||
      (code >= 0x41 && code <= 0x5A) ||
      (code >= 0x61 && code <= 0x7A) ||
      (code >= 0x410 && code <= 0x44F) ||
      code == 0x451 ||
      code == 0x401;

  static bool _validLuhn(String digits) {
    if (digits.length < 16 || digits.length > 19) return false;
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
    return sum % 10 == 0 && _notAllSame(digits);
  }

  static bool _notAllSame(String digits) {
    final first = digits[0];
    for (var i = 1; i < digits.length; i++) {
      if (digits[i] != first) return true;
    }
    return false;
  }

  static bool _validInn10(String digits) {
    const weights = <int>[2, 4, 10, 3, 5, 9, 4, 6, 8];
    var sum = 0;
    for (var i = 0; i < 9; i++) {
      sum += (digits.codeUnitAt(i) - 0x30) * weights[i];
    }
    final check = (sum % 11) % 10;
    return check == digits.codeUnitAt(9) - 0x30;
  }

  static bool _validInn12(String digits) {
    const weights1 = <int>[7, 2, 4, 10, 3, 5, 9, 4, 6, 8];
    const weights2 = <int>[3, 7, 2, 4, 10, 3, 5, 9, 4, 6, 8];
    var sum1 = 0;
    for (var i = 0; i < 10; i++) {
      sum1 += (digits.codeUnitAt(i) - 0x30) * weights1[i];
    }
    final check1 = (sum1 % 11) % 10;
    if (check1 != digits.codeUnitAt(10) - 0x30) return false;
    var sum2 = 0;
    for (var i = 0; i < 11; i++) {
      sum2 += (digits.codeUnitAt(i) - 0x30) * weights2[i];
    }
    final check2 = (sum2 % 11) % 10;
    return check2 == digits.codeUnitAt(11) - 0x30;
  }

  static bool _validOgrn13(String digits) {
    final body = int.tryParse(digits.substring(0, 12));
    if (body == null) return false;
    final control = (body % 11) % 10;
    return control == digits.codeUnitAt(12) - 0x30;
  }

  static bool _validOgrn15(String digits) {
    final body = int.tryParse(digits.substring(0, 14));
    if (body == null) return false;
    final control = (body % 13) % 10;
    return control == digits.codeUnitAt(14) - 0x30;
  }

  static bool _validSnils(String digits) {
    var sum = 0;
    for (var i = 0; i < 9; i++) {
      sum += (digits.codeUnitAt(i) - 0x30) * (9 - i);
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
    final actual = int.parse(digits.substring(9));
    return check == actual;
  }

  static bool _validPhone(String digits) {
    if (digits.length != 11) return false;
    final first = digits.codeUnitAt(0) - 0x30;
    return first == 7 || first == 8;
  }

  static bool _validPassport(String digits) {
    if (digits.length != 10) return false;
    // Серия паспорта РФ: 4 цифры (первые две — код региона 01..99).
    final region = int.parse(digits.substring(0, 2));
    return region >= 1 && region <= 99;
  }
}

class _RawMatch {
  const _RawMatch(this.start, this.end, this.value);

  final int start;
  final int end;
  final String value;
}
