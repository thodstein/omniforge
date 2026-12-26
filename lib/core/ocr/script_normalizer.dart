/// Режим нормализации скрипта при постобработке OCR.
enum OcrScriptMode {
  /// Контекстный: строки с кириллицей чинятся к кириллице, латинские строки не
  /// портятся (кроме числоподобных токенов).
  auto,

  /// Документ на кириллице (русский/смешанный): латинские омоглифы в словах
  /// приводятся к кириллице.
  cyrillic,

  /// Документ на латинице: текст не изменяется.
  latin,
}

enum _Script { cyrillic, latin }

enum _CaseStyle { upper, lower, capitalized }

/// Пост-нормализатор распознанного текста без внешних зависимостей.
///
/// Исправляет типичные ошибки OCR, связанные с омоглифами латиницы и
/// кириллицы (`pиBeT` → `привет`, `иHH` → `ИНН`, `HдC` → `НДС`,
/// `CyMMa` → `Сумма`, `POmашка` → `Ромашка`, `py6.` → `руб.`), цифробуквенные
/// реквизиты (`77O7O83893` → `7707083893`), но сохраняет латинские бренды и
/// английские строки (`OmniForge`, `Hello World`, `OCR 2026`, `INN`, `VAT`).
class ScriptNormalizer {
  const ScriptNormalizer._();

  static const Map<int, int> _latinToCyrillic = <int, int>{
    0x41: 0x0410, // A → А
    0x42: 0x0412, // B → В
    0x43: 0x0421, // C → С
    0x45: 0x0415, // E → Е
    0x48: 0x041D, // H → Н
    0x4B: 0x041A, // K → К
    0x4D: 0x041C, // M → М
    0x4F: 0x041E, // O → О
    0x50: 0x0420, // P → Р
    0x54: 0x0422, // T → Т
    0x58: 0x0425, // X → Х
    0x59: 0x0423, // Y → У
    0x61: 0x0430, // a → а
    0x63: 0x0441, // c → с
    0x65: 0x0435, // e → е
    0x6B: 0x043A, // k → к
    0x6D: 0x043C, // m → м
    0x6F: 0x043E, // o → о
    0x70: 0x0440, // p → р
    0x78: 0x0445, // x → х
    0x79: 0x0443, // y → у
  };

  static const Map<int, int> _cyrillicToLatin = <int, int>{
    0x0410: 0x41, // А → A
    0x0412: 0x42, // В → B
    0x0421: 0x43, // С → C
    0x0415: 0x45, // Е → E
    0x041D: 0x48, // Н → H
    0x041A: 0x4B, // К → K
    0x041C: 0x4D, // М → M
    0x041E: 0x4F, // О → O
    0x0420: 0x50, // Р → P
    0x0422: 0x54, // Т → T
    0x0425: 0x58, // Х → X
    0x0423: 0x59, // У → Y
    0x0430: 0x61, // а → a
    0x0441: 0x63, // с → c
    0x0435: 0x65, // е → e
    0x043A: 0x6B, // к → k
    0x043C: 0x6D, // м → m
    0x043E: 0x6F, // о → o
    0x0440: 0x70, // р → p
    0x0445: 0x78, // х → x
    0x0443: 0x79, // у → y
  };

  /// Путаемые с цифрами буквы (латиница и кириллица) для числоподобных токенов.
  static const Map<int, int> _numericConfusables = <int, int>{
    0x4F: 0x30, // O → 0
    0x6F: 0x30, // o → 0
    0x041E: 0x30, // О → 0
    0x043E: 0x30, // о → 0
    0x49: 0x31, // I → 1
    0x6C: 0x31, // l → 1
    0x53: 0x35, // S → 5
    0x73: 0x35, // s → 5
    0x42: 0x38, // B → 8
    0x0412: 0x38, // В → 8
    0x0417: 0x33, // З → 3
    0x0437: 0x33, // з → 3
    0x0431: 0x36, // б → 6
  };

  /// Нормализует многострочный текст (каждая строка — независимо, переводы
  /// строк и `\r` сохраняются).
  static String normalizeText(
    String text, {
    OcrScriptMode mode = OcrScriptMode.auto,
  }) {
    if (text.isEmpty || mode == OcrScriptMode.latin) return text;
    final parts = text.split('\n');
    if (parts.length == 1) return normalizeLine(text, mode: mode);
    final buffer = StringBuffer();
    for (var i = 0; i < parts.length; i++) {
      if (i > 0) buffer.write('\n');
      final part = parts[i];
      if (part.endsWith('\r')) {
        buffer
          ..write(normalizeLine(part.substring(0, part.length - 1), mode: mode))
          ..write('\r');
      } else {
        buffer.write(normalizeLine(part, mode: mode));
      }
    }
    return buffer.toString();
  }

  /// Нормализует одну строку текста.
  static String normalizeLine(
    String line, {
    OcrScriptMode mode = OcrScriptMode.auto,
  }) {
    if (line.isEmpty || mode == OcrScriptMode.latin) return line;
    var lineHasCyrillic = false;
    var lineHasLatin = false;
    for (final rune in line.runes) {
      if (_isCyrillicLetter(rune)) {
        lineHasCyrillic = true;
      } else if (_isLatinLetter(rune)) {
        lineHasLatin = true;
      }
      if (lineHasCyrillic && lineHasLatin) break;
    }
    final runes = line.runes.toList(growable: false);
    final buffer = StringBuffer();
    var index = 0;
    while (index < runes.length) {
      final rune = runes[index];
      if (!_isTokenRune(rune)) {
        buffer.writeCharCode(rune);
        index++;
        continue;
      }
      final start = index;
      while (index < runes.length && _isTokenRune(runes[index])) {
        index++;
      }
      final token = String.fromCharCodes(runes.sublist(start, index));
      buffer.write(
        _normalizeToken(
          token,
          mode: mode,
          lineHasCyrillic: lineHasCyrillic,
          lineHasLatin: lineHasLatin,
        ),
      );
    }
    return buffer.toString();
  }

  // ------------------------------------------------------------- internals

  static bool _isLatinLetter(int rune) =>
      (rune >= 0x41 && rune <= 0x5A) ||
      (rune >= 0x61 && rune <= 0x7A) ||
      (rune >= 0xC0 && rune <= 0x24F && rune != 0xD7 && rune != 0xF7);

  static bool _isCyrillicLetter(int rune) => rune >= 0x0400 && rune <= 0x04FF;

  static bool _isDigit(int rune) => rune >= 0x30 && rune <= 0x39;

  static bool _isTokenRune(int rune) =>
      _isLatinLetter(rune) || _isCyrillicLetter(rune) || _isDigit(rune);

  static bool _isUpperLetter(int rune) =>
      (rune >= 0x41 && rune <= 0x5A) ||
      (rune >= 0x0410 && rune <= 0x042F) ||
      rune == 0x0401;

  static bool _isLowerLetter(int rune) =>
      (rune >= 0x61 && rune <= 0x7A) ||
      (rune >= 0x0430 && rune <= 0x044F) ||
      rune == 0x0451;

  static int _toUpper(int rune) {
    if (_isLowerLetter(rune)) {
      if (rune == 0x0451) return 0x0401;
      return rune - 0x20;
    }
    return rune;
  }

  static int _toLower(int rune) {
    if (_isUpperLetter(rune)) {
      if (rune == 0x0401) return 0x0451;
      return rune + 0x20;
    }
    return rune;
  }

  static String _normalizeToken(
    String token, {
    required OcrScriptMode mode,
    required bool lineHasCyrillic,
    required bool lineHasLatin,
  }) {
    final normalized = _normalizeTokenScript(
      token,
      mode: mode,
      lineHasCyrillic: lineHasCyrillic,
      lineHasLatin: lineHasLatin,
    );
    return _splitDigitsFromLetters(normalized);
  }

  static String _normalizeTokenScript(
    String token, {
    required OcrScriptMode mode,
    required bool lineHasCyrillic,
    required bool lineHasLatin,
  }) {
    final runes = token.runes.toList(growable: false);
    var latinCount = 0;
    var cyrillicCount = 0;
    var digitCount = 0;
    var unambigLatin = 0;
    var unambigCyrillic = 0;
    var hasNumericConfusable = false;
    var numericConfusableOnly = true;

    for (final rune in runes) {
      if (_isDigit(rune)) {
        digitCount++;
        continue;
      }
      if (_isLatinLetter(rune)) {
        latinCount++;
        if (!_latinToCyrillic.containsKey(rune)) {
          unambigLatin++;
        }
        if (_numericConfusables.containsKey(rune)) {
          hasNumericConfusable = true;
        } else {
          numericConfusableOnly = false;
        }
        continue;
      }
      if (_isCyrillicLetter(rune)) {
        cyrillicCount++;
        if (!_cyrillicToLatin.containsKey(rune)) {
          unambigCyrillic++;
        }
        if (_numericConfusables.containsKey(rune)) {
          hasNumericConfusable = true;
        } else {
          numericConfusableOnly = false;
        }
        continue;
      }
      numericConfusableOnly = false;
    }

    if (latinCount + cyrillicCount == 0) {
      // Только цифры — не трогаем.
      return token;
    }

    // Числоподобные реквизиты: много цифр и только путаемые буквы.
    if (digitCount >= 3 &&
        runes.length >= 4 &&
        hasNumericConfusable &&
        numericConfusableOnly) {
      return _fixNumericToken(runes);
    }

    // Одиночная заглавная латинская буква — обозначение (15-A, пункт B), не трогаем.
    if (runes.length == 1 &&
        _isUpperLetter(runes.first) &&
        _isLatinLetter(runes.first)) {
      return token;
    }

    _Script? target;
    if (_isRublesToken(runes)) {
      target = _Script.cyrillic;
    } else if (mode == OcrScriptMode.cyrillic) {
      target = unambigCyrillic >= unambigLatin
          ? _Script.cyrillic
          : _Script.latin;
    } else if (unambigCyrillic > 0 || unambigLatin > 0) {
      if (unambigCyrillic == 0) {
        target = _Script.latin;
      } else if (unambigLatin == 0) {
        target = _Script.cyrillic;
      } else if (unambigCyrillic > unambigLatin) {
        target = _Script.cyrillic;
      } else if (unambigLatin > unambigCyrillic) {
        target = _Script.latin;
      } else {
        target = lineHasCyrillic ? _Script.cyrillic : _Script.latin;
      }
    } else if (lineHasCyrillic) {
      target = _Script.cyrillic;
    } else if (lineHasLatin) {
      target = _Script.latin;
    }

    if (target == null) return token;

    final converted = <int>[];
    var changed = false;
    for (final rune in runes) {
      final mapped = target == _Script.cyrillic
          ? (_latinToCyrillic[rune] ?? rune)
          : (_cyrillicToLatin[rune] ?? rune);
      if (mapped != rune) changed = true;
      converted.add(mapped);
    }
    var word = String.fromCharCodes(converted);

    if (target == _Script.cyrillic) {
      final fixed = _fixCyrillicBoundaryDigits(word);
      if (fixed != word) {
        word = fixed;
        changed = true;
      }
    }
    final fixedRuns = _fixEmbeddedNumericRuns(word);
    if (fixedRuns != word) {
      word = fixedRuns;
      changed = true;
    }
    if (!changed) return token;

    final hasForeignLetters = word.runes.any(
      (rune) => target == _Script.cyrillic
          ? _isLatinLetter(rune)
          : _isCyrillicLetter(rune),
    );
    if (hasForeignLetters) return word;
    // В латинских словах сохраняем внутренние заглавные (бренды OmniForge),
    // но чиним аббревиатуры с «затесавшимися» кириллическими омоглифами (OсR).
    if (target == _Script.latin) {
      return _applyCase(word, runes, preserveInternalCaps: true);
    }
    return _applyCase(word, runes);
  }

  static bool _isRublesToken(List<int> runes) {
    if (runes.length != 3) return false;
    final first = _toLower(runes[0]);
    final second = _toLower(runes[1]);
    final third = _toLower(runes[2]);
    final firstOk = first == 0x70 || first == 0x0440; // p / р
    final secondOk = second == 0x79 || second == 0x0443; // y / у
    final thirdOk = third == 0x36 || third == 0x0431; // 6 / б
    return firstOk && secondOk && thirdOk;
  }

  static String _fixNumericToken(List<int> runes) {
    final buffer = StringBuffer();
    for (final rune in runes) {
      buffer.writeCharCode(_numericConfusables[rune] ?? rune);
    }
    return buffer.toString();
  }

  static bool _isNumericish(int rune) =>
      _isDigit(rune) || _numericConfusables.containsKey(rune);

  /// Чинит цифробуквенные сегменты внутри слитных токенов OCR
  /// (`инн77о7оз3893` → `инн7707033893`).
  static String _fixEmbeddedNumericRuns(String word) {
    final runes = word.runes.toList(growable: false);
    final out = <int>[];
    var index = 0;
    var changed = false;
    while (index < runes.length) {
      if (!_isNumericish(runes[index])) {
        out.add(runes[index]);
        index++;
        continue;
      }
      final start = index;
      var digits = 0;
      var confusableLetters = 0;
      while (index < runes.length && _isNumericish(runes[index])) {
        if (_isDigit(runes[index])) {
          digits++;
        } else {
          confusableLetters++;
        }
        index++;
      }
      final segment = runes.sublist(start, index);
      if (digits >= 2 && confusableLetters > 0) {
        for (final rune in segment) {
          final mapped = _numericConfusables[rune] ?? rune;
          if (mapped != rune) changed = true;
          out.add(mapped);
        }
      } else {
        out.addAll(segment);
      }
    }
    return changed ? String.fromCharCodes(out) : word;
  }

  /// Заменяет цифры на краях кириллического слова: `6`→`б`/`Б` (ру6 → руб,
  /// 6удет → будет) и `3`→`з`/`З` (3нание → знание, ра3 → раз).
  static String _fixCyrillicBoundaryDigits(String word) {
    final runes = word.runes.toList(growable: false);
    if (runes.length < 3) return word;
    final first = runes.first;
    final last = runes.last;
    final boundaryDigit = _isDigit(first) && (first == 0x36 || first == 0x33)
        ? first
        : (_isDigit(last) && (last == 0x36 || last == 0x33) ? last : null);
    if (boundaryDigit == null) return word;
    var digits = 0;
    var otherDigits = 0;
    var cyrillicLetters = 0;
    var hasCyrillic = false;
    var uppercase = 0;
    var lowercase = 0;
    for (final rune in runes) {
      if (_isDigit(rune)) {
        digits++;
        if (rune != 0x36 && rune != 0x33) otherDigits++;
      } else if (_isCyrillicLetter(rune)) {
        hasCyrillic = true;
        cyrillicLetters++;
        if (_isUpperLetter(rune)) {
          uppercase++;
        } else if (_isLowerLetter(rune)) {
          lowercase++;
        }
      }
    }
    if (digits == 0 || otherDigits > 0 || !hasCyrillic || cyrillicLetters < 2) {
      return word;
    }
    final upper = uppercase > lowercase;
    final int replacement = boundaryDigit == 0x36
        ? (upper ? 0x0411 : 0x0431) // Б / б
        : (upper ? 0x0417 : 0x0437); // З / з
    return String.fromCharCodes(
      runes.map((rune) => rune == boundaryDigit ? replacement : rune),
    );
  }

  /// Вставляет пробел между буквенным окончанием (≥2 букв) и следующим за ним
  /// цифровым блоком (≥4 цифр): `ИНН7707083893` → `ИНН 7707083893`.
  static String _splitDigitsFromLetters(String word) {
    final runes = word.runes.toList(growable: false);
    if (runes.length < 6) return word;
    for (var i = 2; i <= runes.length - 4; i++) {
      if (!(_isLetterRune(runes[i - 1]) && _isLetterRune(runes[i - 2]))) {
        continue;
      }
      var digitsRun = true;
      for (var k = 0; k < 4; k++) {
        if (!_isDigit(runes[i + k])) {
          digitsRun = false;
          break;
        }
      }
      if (!digitsRun) continue;
      return String.fromCharCodes(<int>[
        ...runes.sublist(0, i),
        0x20,
        ...runes.sublist(i),
      ]);
    }
    return word;
  }

  static bool _isLetterRune(int rune) =>
      _isLatinLetter(rune) || _isCyrillicLetter(rune);

  static String _applyCase(
    String word,
    List<int> originalRunes, {
    bool preserveInternalCaps = false,
  }) {
    final wordRunes = word.runes.toList(growable: false);
    final origLetters = <int>[];
    final limit = wordRunes.length < originalRunes.length
        ? wordRunes.length
        : originalRunes.length;
    for (var i = 0; i < limit; i++) {
      if (_isLetterRune(wordRunes[i]) && _isLetterRune(originalRunes[i])) {
        origLetters.add(originalRunes[i]);
      }
    }
    if (origLetters.isEmpty) return word;
    var upper = 0;
    var lower = 0;
    for (final rune in origLetters) {
      if (_isUpperLetter(rune)) {
        upper++;
      } else if (_isLowerLetter(rune)) {
        lower++;
      }
    }
    final firstUpper = _isUpperLetter(origLetters.first);
    final restAllLower = origLetters
        .skip(1)
        .every((rune) => !_isUpperLetter(rune));
    _CaseStyle style;
    if (upper == 0) {
      style = _CaseStyle.lower;
    } else if (lower == 0) {
      style = _CaseStyle.upper;
    } else if (firstUpper && restAllLower) {
      style = _CaseStyle.capitalized;
    } else if (upper >= 2 && upper > lower && origLetters.length <= 4) {
      style = _CaseStyle.upper;
    } else if (firstUpper) {
      style = _CaseStyle.capitalized;
    } else {
      style = _CaseStyle.lower;
    }
    if (preserveInternalCaps &&
        style != _CaseStyle.upper &&
        !(firstUpper && restAllLower)) {
      return word;
    }
    final buffer = StringBuffer();
    var seenLetter = false;
    for (final rune in wordRunes) {
      if (!_isLatinLetter(rune) && !_isCyrillicLetter(rune)) {
        buffer.writeCharCode(rune);
        continue;
      }
      switch (style) {
        case _CaseStyle.upper:
          buffer.writeCharCode(_toUpper(rune));
        case _CaseStyle.lower:
          buffer.writeCharCode(_toLower(rune));
        case _CaseStyle.capitalized:
          buffer.writeCharCode(seenLetter ? _toLower(rune) : _toUpper(rune));
      }
      seenLetter = true;
    }
    return buffer.toString();
  }
}
