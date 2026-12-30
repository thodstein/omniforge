import 'dart:math' as math;

import '../ocr/ocr_models.dart';
import 'rf_validators.dart';

/// Найденная дата документа.
class ExtractedDate {
  const ExtractedDate({
    required this.dateIso,
    required this.type,
    required this.rawText,
    required this.confidence,
  });

  /// Дата в формате `YYYY-MM-DD`.
  final String dateIso;

  /// Тип: `issue_date` (после «от»), `valid_until` (после «до»),
  /// `document_date` (без уточняющего контекста).
  final String type;

  /// Исходный фрагмент текста с датой.
  final String rawText;

  /// Детерминированная эвристическая уверенность (зависит от формата даты).
  final double confidence;

  Map<String, Object?> toJson() => <String, Object?>{
    'date_iso': dateIso,
    'type': type,
    'raw_text': rawText,
    'confidence': confidence,
  };
}

/// Номер документа с категорией.
class ExtractedDocumentNumber {
  const ExtractedDocumentNumber({
    required this.category,
    required this.value,
    required this.context,
  });

  /// Категория: `contract`, `act`, `order`, `invoice`, `waybill`,
  /// `power_of_attorney`, `policy`.
  final String category;

  /// Нормализованное значение номера (без пробелов вокруг разделителей).
  final String value;

  /// Фрагмент текста с якорем и номером.
  final String context;

  Map<String, Object?> toJson() => <String, Object?>{
    'category': category,
    'value': value,
    'context': context,
  };
}

/// Денежная сумма (или сумма НДС).
class ExtractedAmount {
  const ExtractedAmount({
    required this.amount,
    required this.currency,
    required this.rawText,
    required this.context,
    required this.confidence,
    this.vatRate,
    this.vatAmount,
  });

  /// Десятичная строка с точкой и двумя знаками после запятой, например
  /// `12500.00`.
  final String amount;

  /// Валюта: `RUB`, `USD` или `EUR`.
  final String currency;

  /// Исходный фрагмент суммы с валютой (если она указана в тексте).
  final String rawText;

  /// Контекст: `total`, `vat` или `amount`.
  final String context;

  final double confidence;

  /// Ставка НДС в процентах, если она указана или привязана к сумме.
  final int? vatRate;

  /// Сумма НДС (десятичная строка) для итоговой суммы, если указана.
  final String? vatAmount;

  Map<String, Object?> toJson() => <String, Object?>{
    'amount': amount,
    'currency': currency,
    'raw_text': rawText,
    'context': context,
    'confidence': confidence,
    'vat_rate': vatRate,
    'vat_amount': vatAmount,
  };
}

/// Банковский счёт (20 цифр) с определённым типом и проверкой ключа.
class ExtractedBankAccount {
  const ExtractedBankAccount({
    required this.account,
    required this.accountType,
    this.bik,
    this.validKey,
    this.keyMode,
  });

  /// Номер счёта (20 цифр).
  final String account;

  /// `settlement`, `correspondent` или `unknown`.
  final String accountType;

  /// БИК, рядом с которым найден счёт (если определён).
  final String? bik;

  /// Результат проверки контрольного ключа по БИК; `null`, если БИК рядом
  /// не найден и проверка не выполнялась.
  final bool? validKey;

  /// Режим расчёта ключа (`rkc`/`bank`), использованный при проверке.
  final String? keyMode;

  Map<String, Object?> toJson() => <String, Object?>{
    'account': account,
    'account_type': accountType,
    'bik': bik,
    'valid_key': validKey,
    'key_mode': keyMode,
  };
}

/// Банковские реквизиты документа (значения нормализованы до цифр).
class ExtractedBankDetails {
  const ExtractedBankDetails({
    required this.inn,
    required this.ogrn,
    required this.snils,
    required this.kpp,
    required this.bik,
    required this.accounts,
  });

  final List<String> inn;
  final List<String> ogrn;
  final List<String> snils;
  final List<String> kpp;
  final List<String> bik;
  final List<ExtractedBankAccount> accounts;

  Map<String, Object?> toJson() => <String, Object?>{
    'inn': inn,
    'ogrn': ogrn,
    'snils': snils,
    'kpp': kpp,
    'bik': bik,
    'accounts': accounts.map((account) => account.toJson()).toList(),
  };
}

/// Организация, найденная по ОПФ и названию.
class ExtractedOrganization {
  const ExtractedOrganization({
    required this.name,
    required this.opf,
    this.inn,
    this.ogrn,
    required this.confidence,
  });

  /// Наименование вместе с ОПФ (кавычки нормализованы к «…»).
  final String name;

  /// Организационно-правовая форма (`ООО`, `АО`, `ИП` и т.п.).
  final String opf;

  final String? inn;
  final String? ogrn;
  final double confidence;

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'opf': opf,
    'inn': inn,
    'ogrn': ogrn,
    'confidence': confidence,
  };
}

/// Физическое лицо (ФИО и предполагаемая роль).
class ExtractedPerson {
  const ExtractedPerson({
    required this.name,
    this.role,
    required this.confidence,
  });

  final String name;
  final String? role;
  final double confidence;

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'role': role,
    'confidence': confidence,
  };
}

/// Плоская сущность для UI/БД: [value] — каноническое значение,
/// [normalized] — уточняющий атрибут (тип даты, категория номера, валюта,
/// ОПФ, роль и т.п.).
class ExtractedEntity {
  const ExtractedEntity({
    required this.type,
    required this.value,
    this.normalized,
    this.confidence,
  });

  final String type;
  final String value;
  final String? normalized;
  final double? confidence;

  Map<String, Object?> toJson() => <String, Object?>{
    'type': type,
    'value': value,
    if (normalized != null) 'normalized': normalized,
    if (confidence != null) 'confidence': confidence,
  };
}

/// Результат детерминированного извлечения реквизитов.
class RequisitesResult {
  const RequisitesResult({
    required this.dates,
    required this.documentNumbers,
    required this.amounts,
    required this.bankDetails,
    required this.organizations,
    required this.persons,
    required this.documentCategory,
    required this.keywords,
    required this.entities,
    this.vatRate,
    this.vatAmount,
  });

  final List<ExtractedDate> dates;
  final List<ExtractedDocumentNumber> documentNumbers;
  final List<ExtractedAmount> amounts;
  final ExtractedBankDetails bankDetails;
  final List<ExtractedOrganization> organizations;
  final List<ExtractedPerson> persons;
  final String documentCategory;
  final List<String> keywords;
  final List<ExtractedEntity> entities;
  final int? vatRate;
  final String? vatAmount;

  bool get isEmpty =>
      dates.isEmpty &&
      documentNumbers.isEmpty &&
      amounts.isEmpty &&
      bankDetails.inn.isEmpty &&
      bankDetails.ogrn.isEmpty &&
      bankDetails.snils.isEmpty &&
      bankDetails.kpp.isEmpty &&
      bankDetails.bik.isEmpty &&
      bankDetails.accounts.isEmpty &&
      organizations.isEmpty &&
      persons.isEmpty;

  Map<String, Object?> toJson() => <String, Object?>{
    'dates': dates.map((date) => date.toJson()).toList(),
    'document_numbers': documentNumbers
        .map((number) => number.toJson())
        .toList(),
    'amounts': amounts.map((amount) => amount.toJson()).toList(),
    'bank_details': bankDetails.toJson(),
    'organizations': organizations.map((org) => org.toJson()).toList(),
    'persons': persons.map((person) => person.toJson()).toList(),
    'document_category': documentCategory,
    'keywords': keywords,
    'entities': entities.map((entity) => entity.toJson()).toList(),
    'vat_rate': vatRate,
    'vat_amount': vatAmount,
  };
}

/// Детерминированный офлайн-экстрактор реквизитов из текста документа.
///
/// Не использует сеть, случайные числа и нативные зависимости; эвристики
/// описаны в комментариях к соответствующим разделам. Если передан [blocks]
/// и основной текст пуст, текст собирается из блоков OCR; при непустом
/// тексте блоки используются как пространственный контекст рядом со
/// значением (ярлыки «КПП», «СНИЛС», роль подписанта, БИК и т.п.).
abstract final class RequisitesExtractor {
  static RequisitesResult extract(String text, {List<OcrTextBlock>? blocks}) {
    final layout = blocks == null || blocks.isEmpty
        ? null
        : _BlockLayout(blocks);
    final effectiveText = text.trim().isEmpty
        ? (layout?.readingOrderText ?? '')
        : text;
    if (effectiveText.trim().isEmpty) {
      return const RequisitesResult(
        dates: <ExtractedDate>[],
        documentNumbers: <ExtractedDocumentNumber>[],
        amounts: <ExtractedAmount>[],
        bankDetails: ExtractedBankDetails(
          inn: <String>[],
          ogrn: <String>[],
          snils: <String>[],
          kpp: <String>[],
          bik: <String>[],
          accounts: <ExtractedBankAccount>[],
        ),
        organizations: <ExtractedOrganization>[],
        persons: <ExtractedPerson>[],
        documentCategory: 'other',
        keywords: <String>[],
        entities: <ExtractedEntity>[],
      );
    }

    final dates = _extractDates(effectiveText);
    final documentNumbers = _extractDocumentNumbers(effectiveText);
    final amountsResult = _extractAmounts(effectiveText, layout);
    final bankDetails = _extractBankDetails(effectiveText, layout);
    final organizations = _extractOrganizations(effectiveText);
    final persons = _extractPersons(effectiveText, layout);
    final documentCategory = _detectDocumentCategory(effectiveText);
    final keywords = _extractKeywords(effectiveText);
    final entities = _buildEntities(
      dates: dates,
      documentNumbers: documentNumbers,
      amounts: amountsResult.amounts,
      bankDetails: bankDetails,
      organizations: organizations,
      persons: persons,
    );

    return RequisitesResult(
      dates: dates,
      documentNumbers: documentNumbers,
      amounts: amountsResult.amounts,
      bankDetails: bankDetails,
      organizations: organizations,
      persons: persons,
      documentCategory: documentCategory,
      keywords: keywords,
      entities: entities,
      vatRate: amountsResult.vatRate,
      vatAmount: amountsResult.vatAmount,
    );
  }

  // ------------------------------------------------------------------ даты

  static List<ExtractedDate> _extractDates(String text) {
    final candidates = <_DateCandidate>[];

    for (final match in _isoDateRe.allMatches(text)) {
      final year = int.tryParse(match.group(1)!);
      final month = int.tryParse(match.group(2)!);
      final day = int.tryParse(match.group(3)!);
      if (year == null || month == null || day == null) continue;
      if (!_isValidDate(year, month, day)) continue;
      candidates.add(
        _DateCandidate(
          start: match.start,
          iso: _formatIso(year, month, day),
          rawText: match.group(0)!.trim(),
          type: _dateType(text, match.start),
          confidence: 0.99,
        ),
      );
    }

    for (final match in _numericDateRe.allMatches(text)) {
      final day = int.tryParse(match.group(1)!);
      final month = int.tryParse(match.group(2)!);
      final year = int.tryParse(match.group(3)!);
      if (year == null || month == null || day == null) continue;
      if (!_isValidDate(year, month, day)) continue;
      candidates.add(
        _DateCandidate(
          start: match.start,
          iso: _formatIso(year, month, day),
          rawText: match.group(0)!.trim(),
          type: _dateType(text, match.start),
          confidence: 0.97,
        ),
      );
    }

    for (final match in _textualDateRe.allMatches(text)) {
      final day = int.tryParse(match.group(1)!);
      final monthName = _lowerNormalized(match.group(2)!);
      final month = _monthsByCase[monthName];
      final year = int.tryParse(match.group(3)!);
      if (year == null || month == null || day == null) continue;
      if (!_isValidDate(year, month, day)) continue;
      candidates.add(
        _DateCandidate(
          start: match.start,
          iso: _formatIso(year, month, day),
          rawText: match.group(0)!.trim(),
          type: _dateType(text, match.start),
          confidence: 0.95,
        ),
      );
    }

    candidates.sort((a, b) => a.start.compareTo(b.start));
    final seen = <String>{};
    final result = <ExtractedDate>[];
    for (final candidate in candidates) {
      if (!seen.add('${candidate.iso}|${candidate.type}')) continue;
      result.add(
        ExtractedDate(
          dateIso: candidate.iso,
          type: candidate.type,
          rawText: candidate.rawText,
          confidence: candidate.confidence,
        ),
      );
    }
    return result;
  }

  static bool _isValidDate(int year, int month, int day) {
    if (year < 1000 || year > 2999) return false;
    if (month < 1 || month > 12) return false;
    if (day < 1 || day > 31) return false;
    final date = DateTime.utc(year, month, day);
    return date.year == year && date.month == month && date.day == day;
  }

  static String _formatIso(int year, int month, int day) =>
      '${year.toString().padLeft(4, '0')}-'
      '${month.toString().padLeft(2, '0')}-'
      '${day.toString().padLeft(2, '0')}';

  static String _dateType(String text, int start) {
    final from = math.max(0, start - 40);
    final prefix = _lowerNormalized(text.substring(from, start));
    final match = _datePrefixRe.firstMatch(prefix);
    if (match == null) return 'document_date';
    return match.group(1) == 'до' ? 'valid_until' : 'issue_date';
  }

  // ----------------------------------------------------------- номера документов

  static List<ExtractedDocumentNumber> _extractDocumentNumbers(String text) {
    final candidates = <_NumberCandidate>[];
    for (final spec in _docAnchorSpecs) {
      final pattern = RegExp(
        r'(?<![А-Яа-яЁёA-Za-z])(?:' +
            spec.anchor +
            r')(?![А-Яа-яЁёA-Za-z])' +
            r'(?:[ \t\u00A0\u202F]+' +
            _docFillerWord +
            r'){0,8}?[ \t\u00A0\u202F]*(?:№|No\.?|N|#)[ \t\u00A0\u202F]*(' +
            _docValuePattern +
            r')(?![0-9A-Za-zА-Яа-яЁё])',
        caseSensitive: false,
      );
      for (final match in pattern.allMatches(text)) {
        final rawValue = match.group(1);
        if (rawValue == null) continue;
        final value = rawValue.replaceAll(
          RegExp(r'[ \t\u00A0\u202F\u2009]'),
          '',
        );
        if (value.isEmpty || value.length > 40) continue;
        if (spec.category == 'invoice') {
          if (RegExp(r'^\d{20}$').hasMatch(value)) continue;
          final before = _lowerNormalized(
            text.substring(math.max(0, match.start - 35), match.start),
          );
          if (_invoiceBankBeforeRe.hasMatch(before)) continue;
        }
        final context = _normalizeContext(match.group(0)!);
        candidates.add(
          _NumberCandidate(
            start: match.start,
            category: spec.category,
            value: value,
            context: context,
          ),
        );
      }
    }

    candidates.sort((a, b) => a.start.compareTo(b.start));
    final seen = <String>{};
    final result = <ExtractedDocumentNumber>[];
    for (final candidate in candidates) {
      final key = '${candidate.category}|${candidate.value.toLowerCase()}';
      if (!seen.add(key)) continue;
      result.add(
        ExtractedDocumentNumber(
          category: candidate.category,
          value: candidate.value,
          context: candidate.context,
        ),
      );
    }
    return result;
  }

  // ---------------------------------------------------------------- суммы

  static _AmountsExtraction _extractAmounts(String text, _BlockLayout? layout) {
    final vatScan = _scanVat(text);
    final regularScans = _scanRegularAmounts(text);

    final rates = List<_VatRateMention>.of(vatScan.rates)
      ..sort((a, b) => a.position.compareTo(b.position));
    final vatRecords = List<_VatAmountRecord>.of(vatScan.amounts)
      ..sort((a, b) => a.numberStart.compareTo(b.numberStart));

    int? documentVatRate;
    if (rates.isNotEmpty) {
      documentVatRate = rates.first.rate;
    } else if (vatScan.noVatPositions.isNotEmpty) {
      documentVatRate = 0;
    }

    final regularDrafts = <_AmountDraft>[];
    for (final scan in regularScans) {
      final overlapsVat = vatRecords.any(
        (record) =>
            scan.numberStart < record.numberEnd &&
            scan.numberEnd > record.numberStart,
      );
      if (overlapsVat) continue;
      final context = _amountContext(text, scan, layout);
      regularDrafts.add(
        _AmountDraft(
          numberStart: scan.numberStart,
          numberEnd: scan.numberEnd,
          amount: scan.amount,
          currency: scan.currency,
          rawText: scan.rawText,
          context: context,
          confidence: context == 'total' ? 0.95 : 0.9,
          isVat: false,
        ),
      );
    }

    final vatDrafts = <_AmountDraft>[];
    for (final record in vatRecords) {
      vatDrafts.add(
        _AmountDraft(
          numberStart: record.numberStart,
          numberEnd: record.numberEnd,
          amount: record.amount,
          currency: record.currency,
          rawText: record.rawText,
          context: 'vat',
          confidence: record.currencyExplicit ? 0.98 : 0.88,
          vatRate: record.rate ?? documentVatRate,
          isVat: true,
        ),
      );
    }

    // Привязка суммы НДС к ближайшей обычной сумме (приоритет — итоговая).
    for (var i = 0; i < vatRecords.length; i++) {
      final record = vatRecords[i];
      _AmountDraft? best;
      var bestScore = double.infinity;
      for (final draft in regularDrafts) {
        final distance = _rangeDistance(
          record.numberStart,
          record.numberEnd,
          draft.numberStart,
          draft.numberEnd,
        );
        if (distance > 180) continue;
        final score = distance - (draft.context == 'total' ? 60 : 0);
        if (score < bestScore) {
          bestScore = score;
          best = draft;
        }
      }
      if (best != null) {
        best.vatAmount = record.amount;
        best.vatRate ??= record.rate ?? documentVatRate;
      }
      if (vatDrafts[i].vatRate == null) {
        vatDrafts[i].vatRate = documentVatRate;
      }
    }

    // Привязка ставки НДС к суммам без отдельной суммы НДС
    // (например, «Стоимость с НДС 20%: 15 000,00 руб.»).
    for (final draft in regularDrafts) {
      if (draft.vatRate != null) continue;
      if (draft.context != 'total' && regularDrafts.length > 1) continue;
      _VatRateMention? nearest;
      var bestDistance = 100;
      for (final mention in rates) {
        final distance = (mention.position - draft.numberStart).abs();
        if (distance <= bestDistance) {
          bestDistance = distance;
          nearest = mention;
        }
      }
      if (nearest != null) {
        draft.vatRate = nearest.rate;
      }
    }

    // «Без НДС» / «НДС не облагается» → ставка 0 у ближайшей суммы.
    for (final position in vatScan.noVatPositions) {
      _AmountDraft? best;
      var bestDistance = 120;
      for (final draft in regularDrafts) {
        if (draft.vatRate != null) continue;
        final distance = _pointToRangeDistance(
          position,
          draft.numberStart,
          draft.numberEnd,
        );
        if (distance <= bestDistance) {
          bestDistance = distance;
          best = draft;
        }
      }
      if (best != null && best.vatRate == null) {
        best.vatRate = 0;
      }
    }

    final allDrafts = <_AmountDraft>[...regularDrafts, ...vatDrafts]
      ..sort((a, b) => a.numberStart.compareTo(b.numberStart));

    final amounts = allDrafts
        .map(
          (draft) => ExtractedAmount(
            amount: draft.amount,
            currency: draft.currency,
            rawText: draft.rawText,
            context: draft.context,
            confidence: draft.confidence,
            vatRate: draft.vatRate,
            vatAmount: draft.vatAmount,
          ),
        )
        .toList();

    String? documentVatAmount;
    if (vatDrafts.isNotEmpty) {
      documentVatAmount = vatDrafts.first.amount;
    }

    return _AmountsExtraction(
      amounts: amounts,
      vatRate: documentVatRate,
      vatAmount: documentVatAmount,
    );
  }

  static List<_AmountScan> _scanRegularAmounts(String text) {
    final result = <_AmountScan>[];
    for (final match in _amountNumberRe.allMatches(text)) {
      final numberStart = match.start;
      final numberEnd = match.end;
      if (!_isAmountBoundary(text, numberStart, numberEnd)) continue;
      final token = match.group(0)!;
      if (token.length > 40) continue;
      final prefix = _detectCurrencyBefore(text, numberStart);
      final suffix = _detectCurrencyAfter(text, numberEnd);
      if (prefix == null && suffix == null) continue;
      final normalized = _normalizeAmountToken(token);
      if (normalized == null) continue;
      final currency = prefix?.currency ?? suffix!.currency;
      final rawStart = prefix?.start ?? numberStart;
      final rawEnd = suffix != null && suffix.end > numberEnd
          ? suffix.end
          : numberEnd;
      final rawText = text.substring(rawStart, rawEnd).trim();
      result.add(
        _AmountScan(
          numberStart: numberStart,
          numberEnd: numberEnd,
          rawStart: rawStart,
          rawEnd: rawEnd,
          amount: normalized,
          currency: currency,
          rawText: rawText,
        ),
      );
    }
    return result;
  }

  static _VatScan _scanVat(String text) {
    final records = <_VatAmountRecord>[];
    final rates = <_VatRateMention>[];
    final noVatPositions = <int>[];

    for (final match in _noVatRe.allMatches(text)) {
      noVatPositions.add(match.start);
    }

    for (final token in _vatTokenRe.allMatches(text)) {
      final tokenStart = token.start;
      final tokenEnd = token.end;
      final before = _lowerNormalized(
        text.substring(math.max(0, tokenStart - 45), tokenStart),
      );
      if (_vatWithoutPrepositionRe.hasMatch(before)) {
        continue;
      }

      final tail = text.substring(
        tokenEnd,
        math.min(text.length, tokenEnd + 60),
      );
      final rateMatch = _vatRateAfterRe.firstMatch(tail);
      if (rateMatch != null) {
        final rateText = rateMatch.group(1)!;
        final rate = int.tryParse(rateText);
        if (rate != null && rate >= 0 && rate <= 99) {
          final ratePosition =
              tokenEnd +
              rateMatch.start +
              rateMatch.group(0)!.indexOf(rateText);
          rates.add(_VatRateMention(rate, ratePosition));
          final totalPhrase = _vatTotalBeforeRe.hasMatch(before);
          if (!totalPhrase) {
            final parsed = _parseVatAmountAfter(text, tokenEnd + rateMatch.end);
            if (parsed != null) {
              records.add(
                _VatAmountRecord(
                  numberStart: parsed.number.start,
                  numberEnd: parsed.number.end,
                  amount: parsed.amount,
                  currency: parsed.currency,
                  currencyExplicit: parsed.currencyExplicit,
                  rate: rate,
                  rawText: parsed.rawText,
                ),
              );
            }
          }
        }
        continue;
      }

      final direct = _parseVatDirectAmount(text, tokenEnd);
      if (direct != null) {
        records.add(
          _VatAmountRecord(
            numberStart: direct.number.start,
            numberEnd: direct.number.end,
            amount: direct.amount,
            currency: direct.currency,
            currencyExplicit: direct.currencyExplicit,
            rate: null,
            rawText: direct.rawText,
          ),
        );
      }
    }

    return _VatScan(
      amounts: records,
      rates: rates,
      noVatPositions: noVatPositions,
    );
  }

  static _ParsedVatAmount? _parseVatAmountAfter(String text, int index) {
    if (index >= text.length) return null;
    final tailEnd = math.min(text.length, index + 60);
    final tail = text.substring(index, tailEnd);
    final separator = _vatAfterRateSeparatorRe.firstMatch(tail);
    if (separator == null) return null;
    final number = _matchNumberAt(text, index + separator.end);
    if (number == null) return null;
    if (_isPercentAfter(text, number.end)) return null;
    final normalized = _normalizeAmountToken(number.token);
    if (normalized == null) return null;
    final resolved = _resolveCurrency(text, number, allowInference: true);
    if (resolved == null) return null;
    return _ParsedVatAmount(
      number: number,
      amount: normalized,
      currency: resolved.currency,
      currencyExplicit: resolved.explicit,
      rawText: text.substring(resolved.rawStart, resolved.rawEnd).trim(),
    );
  }

  static _ParsedVatAmount? _parseVatDirectAmount(String text, int index) {
    if (index >= text.length) return null;
    final tailEnd = math.min(text.length, index + 60);
    final tail = text.substring(index, tailEnd);
    final prefix = _vatDirectPrefixRe.firstMatch(tail);
    if (prefix == null) return null;
    final separator = prefix.group(1);
    final number = _matchNumberAt(text, index + prefix.end);
    if (number == null) return null;
    if (_isPercentAfter(text, number.end)) return null;
    final hasFormat = RegExp(r'[., \t\u00A0\u202F\u2009]')
        .hasMatch(number.token);
    final resolved = _resolveCurrency(text, number, allowInference: false);
    if (resolved == null && separator == null && !hasFormat) return null;
    final normalized = _normalizeAmountToken(number.token);
    if (normalized == null) return null;
    final effective =
        resolved ??
        _ResolvedCurrency(
          _inferCurrency(text, number.start),
          false,
          number.start,
          number.end,
        );
    return _ParsedVatAmount(
      number: number,
      amount: normalized,
      currency: effective.currency,
      currencyExplicit: effective.explicit,
      rawText: text.substring(effective.rawStart, effective.rawEnd).trim(),
    );
  }

  static _NumberAt? _matchNumberAt(String text, int index) {
    if (index < 0 || index >= text.length) return null;
    final windowEnd = math.min(text.length, index + 64);
    final window = text.substring(index, windowEnd);
    final match = _amountNumberRe.firstMatch(window);
    if (match == null || match.start != 0) return null;
    final start = index;
    final end = index + match.end;
    if (!_isAmountBoundary(text, start, end)) return null;
    final token = text.substring(start, end);
    if (token.isEmpty || token.length > 40) return null;
    return _NumberAt(start, end, token);
  }

  static bool _isAmountBoundary(String text, int start, int end) {
    if (start > 0) {
      final previous = text.codeUnitAt(start - 1);
      if (_isDigitCode(previous)) return false;
      if ((previous == 0x2C || previous == 0x2E) &&
          start >= 2 &&
          _isDigitCode(text.codeUnitAt(start - 2))) {
        return false;
      }
    }
    if (end < text.length) {
      final next = text.codeUnitAt(end);
      if (_isDigitCode(next)) return false;
      if ((next == 0x2C || next == 0x2E) &&
          end + 1 < text.length &&
          _isDigitCode(text.codeUnitAt(end + 1))) {
        return false;
      }
    }
    return true;
  }

  static bool _isPercentAfter(String text, int end) {
    var index = end;
    while (index < text.length && _isLocalSpace(text.codeUnitAt(index))) {
      index++;
    }
    return index < text.length && text.codeUnitAt(index) == 0x25;
  }

  static String? _normalizeAmountToken(String token) {
    final compact = token.replaceAll(RegExp(r'[ \t\u00A0\u202F\u2009]'), '');
    if (compact.isEmpty) return null;
    final lastDot = compact.lastIndexOf('.');
    final lastComma = compact.lastIndexOf(',');
    String? decimalSeparator;
    if (lastDot >= 0 && lastComma >= 0) {
      decimalSeparator = lastDot > lastComma ? '.' : ',';
    } else if (lastDot >= 0 || lastComma >= 0) {
      final separator = lastDot >= 0 ? '.' : ',';
      final parts = compact.split(separator);
      final lastLength = parts.last.length;
      final middleGroupsValid = parts.length <= 2
          ? true
          : parts
                .sublist(1, parts.length - 1)
                .every((part) => part.length == 3);
      if (parts.length == 2 && lastLength <= 2) {
        decimalSeparator = separator;
      } else if (lastLength == 3 &&
          middleGroupsValid &&
          parts.first.isNotEmpty &&
          parts.first.length <= 3) {
        decimalSeparator = null;
      } else if (lastLength <= 2 && middleGroupsValid) {
        decimalSeparator = separator;
      } else {
        return null;
      }
    }

    String integerPart;
    String fractionPart;
    if (decimalSeparator == null) {
      integerPart = compact.replaceAll(RegExp(r'[.,]'), '');
      fractionPart = '';
    } else {
      final separatorIndex = compact.lastIndexOf(decimalSeparator);
      integerPart = compact
          .substring(0, separatorIndex)
          .replaceAll(RegExp(r'[.,]'), '');
      fractionPart = compact.substring(separatorIndex + 1);
      if (fractionPart.length > 2) return null;
    }
    if (integerPart.isEmpty) integerPart = '0';
    if (!RegExp(r'^\d+$').hasMatch(integerPart)) return null;
    if (fractionPart.isNotEmpty && !RegExp(r'^\d+$').hasMatch(fractionPart)) {
      return null;
    }
    var firstNonZero = 0;
    while (firstNonZero < integerPart.length - 1 &&
        integerPart.codeUnitAt(firstNonZero) == 0x30) {
      firstNonZero++;
    }
    final normalizedInteger = integerPart.substring(firstNonZero);
    if (normalizedInteger.length > 15) return null;
    final normalizedFraction = fractionPart.padRight(2, '0');
    return '$normalizedInteger.$normalizedFraction';
  }

  static String _inferCurrency(String text, int position) {
    final from = math.max(0, position - 120);
    final to = math.min(text.length, position + 120);
    final window = text.substring(from, to);
    final relative = position - from;
    String? best;
    var bestDistance = double.infinity;
    for (final match in _anyCurrencyRe.allMatches(window)) {
      final distance = ((match.start + match.end) / 2 - relative).abs();
      if (distance < bestDistance) {
        final mapped = _mapCurrency(match.group(0)!);
        if (mapped != null) {
          bestDistance = distance;
          best = mapped;
        }
      }
    }
    return best ?? 'RUB';
  }

  static _CurrencySpan? _detectCurrencyBefore(String text, int index) {
    final from = math.max(0, index - 20);
    final window = text.substring(from, index);
    final match = _currencyBeforeRe.firstMatch(window);
    if (match == null) return null;
    final token = match.group(1);
    if (token == null) return null;
    final currency = _mapCurrency(token);
    if (currency == null) return null;
    return _CurrencySpan(currency, from + match.start, from + match.end);
  }

  static _CurrencySpan? _detectCurrencyAfter(String text, int index) {
    final to = math.min(text.length, index + 20);
    final window = text.substring(index, to);
    final match = _currencyAfterRe.firstMatch(window);
    if (match == null) return null;
    final currency = _mapCurrency(match.group(1)!);
    if (currency == null) return null;
    return _CurrencySpan(currency, index, index + match.end);
  }

  static _ResolvedCurrency? _resolveCurrency(
    String text,
    _NumberAt number, {
    required bool allowInference,
  }) {
    final prefix = _detectCurrencyBefore(text, number.start);
    final suffix = _detectCurrencyAfter(text, number.end);
    if (prefix == null && suffix == null) {
      if (!allowInference) return null;
      return _ResolvedCurrency(
        _inferCurrency(text, number.start),
        false,
        number.start,
        number.end,
      );
    }
    final currency = prefix?.currency ?? suffix!.currency;
    final rawStart = prefix?.start ?? number.start;
    final rawEnd = suffix != null && suffix.end > number.end
        ? suffix.end
        : number.end;
    return _ResolvedCurrency(currency, true, rawStart, rawEnd);
  }

  static String? _mapCurrency(String token) {
    final lower = token.toLowerCase();
    if (lower == 'rub' ||
        lower.startsWith('руб') ||
        lower == 'р.' ||
        token == '₽') {
      return 'RUB';
    }
    if (lower == 'usd' || token == r'$' || lower.startsWith('долл')) {
      return 'USD';
    }
    if (lower == 'eur' || token == '€' || lower == 'евро') return 'EUR';
    return null;
  }

  static String _amountContext(
    String text,
    _AmountScan scan,
    _BlockLayout? layout,
  ) {
    final rawBefore = _lowerNormalized(
      text.substring(math.max(0, scan.rawStart - 80), scan.rawStart),
    );
    final before = _sentenceTail(rawBefore);
    final numberRaw = text.substring(scan.numberStart, scan.numberEnd);
    final block = layout?.neighborhoodForValue(numberRaw) ?? '';
    final combined = '$before ${_lowerNormalized(_sentenceTail(block))}';
    if (_amountTotalRe.hasMatch(combined)) return 'total';
    return 'amount';
  }

  /// Оставляет фрагмент после последней границы предложения/строки, чтобы
  /// контекст «Итого» из предыдущего предложения не влиял на следующую сумму.
  static String _sentenceTail(String value) {
    final boundary = RegExp(r'[.!?;]\s+|\n');
    var result = value;
    for (final match in boundary.allMatches(value)) {
      result = value.substring(match.end);
    }
    return result;
  }

  static double _rangeDistance(
    int firstStart,
    int firstEnd,
    int secondStart,
    int secondEnd,
  ) {
    if (firstEnd <= secondStart) return (secondStart - firstEnd).toDouble();
    if (secondEnd <= firstStart) return (firstStart - secondEnd).toDouble();
    return 0;
  }

  static int _pointToRangeDistance(int point, int start, int end) {
    if (point < start) return start - point;
    if (point > end) return point - end;
    return 0;
  }

  // ------------------------------------------------------ банковские реквизиты

  static ExtractedBankDetails _extractBankDetails(
    String text,
    _BlockLayout? layout,
  ) {
    final inn = <_IdCandidate>[];
    final ogrn = <_IdCandidate>[];
    final kpp = <_IdCandidate>[];
    final bik = <_IdCandidate>[];
    final accounts = <_IdCandidate>[];
    final snils = <_IdCandidate>[];

    for (final match in _snilsRe.allMatches(text)) {
      final raw = match.group(0)!;
      final digits =
          '${match.group(1)!}${match.group(2)!}'
          '${match.group(3)!}${match.group(4)!}';
      if (!RfValidators.validateSnils(digits)) continue;
      final hasSeparators = raw != digits;
      final phoneLike =
          !hasSeparators && (digits.startsWith('7') || digits.startsWith('8'));
      final hasContext = _contextHasPattern(
        text,
        match.start,
        match.end,
        _snilsLabelPattern,
        layout,
        raw,
      );
      if (phoneLike && !hasContext) continue;
      snils.add(_IdCandidate(match.start, match.end, digits));
    }

    for (final match in _digitRunRe.allMatches(text)) {
      final value = match.group(0)!;
      final start = match.start;
      final end = match.end;
      if (value.length == 9) {
        final hasKppLabel = _hasKppLabel(text, start, end, layout, value);
        if (hasKppLabel) {
          if (RfValidators.validateKpp(value)) {
            kpp.add(_IdCandidate(start, end, value));
          }
        } else if (RfValidators.validateBik(value)) {
          bik.add(_IdCandidate(start, end, value));
        }
      } else if (value.length == 10) {
        if (RfValidators.validateInn10(value)) {
          inn.add(_IdCandidate(start, end, value));
        }
      } else if (value.length == 12) {
        if (RfValidators.validateInn12(value)) {
          inn.add(_IdCandidate(start, end, value));
        }
      } else if (value.length == 13) {
        if (RfValidators.validateOgrn13(value)) {
          ogrn.add(_IdCandidate(start, end, value));
        }
      } else if (value.length == 15) {
        if (RfValidators.validateOgrn15(value)) {
          ogrn.add(_IdCandidate(start, end, value));
        }
      } else if (value.length == 20) {
        accounts.add(_IdCandidate(start, end, value));
      }
    }

    inn.sort((a, b) => a.start.compareTo(b.start));
    ogrn.sort((a, b) => a.start.compareTo(b.start));
    kpp.sort((a, b) => a.start.compareTo(b.start));
    bik.sort((a, b) => a.start.compareTo(b.start));
    snils.sort((a, b) => a.start.compareTo(b.start));
    accounts.sort((a, b) => a.start.compareTo(b.start));

    final accountModels = <ExtractedBankAccount>[];
    final seenAccounts = <String>{};
    for (final account in accounts) {
      if (!seenAccounts.add(account.value)) continue;
      final accountType = _detectAccountType(
        text,
        account.start,
        account.end,
        account.value,
        layout,
      );
      final bikValue = _findNearbyBik(text, account, bik, layout);
      bool? validKey;
      String? keyMode;
      if (bikValue != null) {
        final validation = RfValidators.validateAccountKey(
          account.value,
          bikValue,
        );
        validKey = validation.valid;
        keyMode = validation.mode;
      }
      accountModels.add(
        ExtractedBankAccount(
          account: account.value,
          accountType: accountType,
          bik: bikValue,
          validKey: validKey,
          keyMode: keyMode,
        ),
      );
    }

    return ExtractedBankDetails(
      inn: _dedupeValues(inn),
      ogrn: _dedupeValues(ogrn),
      snils: _dedupeValues(snils),
      kpp: _dedupeValues(kpp),
      bik: _dedupeValues(bik),
      accounts: accountModels,
    );
  }

  static List<String> _dedupeValues(List<_IdCandidate> candidates) {
    final seen = <String>{};
    final result = <String>[];
    for (final candidate in candidates) {
      if (seen.add(candidate.value)) result.add(candidate.value);
    }
    return result;
  }

  static bool _hasKppLabel(
    String text,
    int start,
    int end,
    _BlockLayout? layout,
    String rawValue,
  ) {
    final before = _lowerNormalized(
      text.substring(math.max(0, start - 30), start),
    );
    if (_kppBeforeRe.hasMatch(before)) return true;
    final after = _lowerNormalized(
      text.substring(end, math.min(text.length, end + 12)),
    );
    if (_kppAfterRe.hasMatch(after)) return true;
    final block = layout?.neighborhoodForValue(rawValue);
    if (block == null) return false;
    final lower = _lowerNormalized(block);
    final kppIndex = lower.lastIndexOf('кпп');
    if (kppIndex < 0) return false;
    final tailStart = math.min(lower.length, kppIndex + 3);
    final near = lower.substring(
      tailStart,
      math.min(lower.length, tailStart + 40),
    );
    return !_kppNeighbourLabelRe.hasMatch(near);
  }

  static bool _contextHasPattern(
    String text,
    int start,
    int end,
    String pattern,
    _BlockLayout? layout,
    String rawValue, {
    int before = 45,
    int after = 20,
  }) {
    final from = math.max(0, start - before);
    final to = math.min(text.length, end + after);
    final window = text.substring(from, to);
    final regex = RegExp(pattern);
    if (regex.hasMatch(window)) return true;
    final block = layout?.neighborhoodForValue(rawValue);
    return block != null && regex.hasMatch(block);
  }

  static String? _findNearbyBik(
    String text,
    _IdCandidate account,
    List<_IdCandidate> bikCandidates,
    _BlockLayout? layout,
  ) {
    String? bestValue;
    var bestDistance = 260.0;
    for (final candidate in bikCandidates) {
      final distance = _rangeDistance(
        candidate.start,
        candidate.end,
        account.start,
        account.end,
      );
      if (distance < bestDistance) {
        bestDistance = distance;
        bestValue = candidate.value;
      }
    }
    if (bestValue != null) return bestValue;
    if (layout == null) return null;
    final block = layout.neighborhoodForValue(account.value);
    if (block == null) return null;
    for (final match in RegExp(r'\d{9}').allMatches(block)) {
      final candidate = match.group(0)!;
      if (RfValidators.validateBik(candidate)) return candidate;
    }
    return null;
  }

  static String _detectAccountType(
    String text,
    int start,
    int end,
    String value,
    _BlockLayout? layout,
  ) {
    final before = _lowerNormalized(
      text.substring(math.max(0, start - 100), start),
    );
    final after = _lowerNormalized(
      text.substring(end, math.min(text.length, end + 45)),
    );
    final correspondentBefore = _lastMatchEnd(_correspondentPattern, before);
    final settlementBefore = _lastMatchEnd(_settlementPattern, before);
    if (correspondentBefore != null || settlementBefore != null) {
      if (correspondentBefore != null && settlementBefore != null) {
        final corrDistance = before.length - correspondentBefore;
        final settleDistance = before.length - settlementBefore;
        return corrDistance <= settleDistance ? 'correspondent' : 'settlement';
      }
      return correspondentBefore != null ? 'correspondent' : 'settlement';
    }

    final corrAfter = RegExp(_correspondentPattern).firstMatch(after);
    final settleAfter = RegExp(_settlementPattern).firstMatch(after);
    if (corrAfter != null && settleAfter == null) return 'correspondent';
    if (settleAfter != null && corrAfter == null) return 'settlement';
    if (corrAfter != null && settleAfter != null) {
      return corrAfter.start <= settleAfter.start
          ? 'correspondent'
          : 'settlement';
    }

    final block = layout?.neighborhoodForValue(value);
    if (block != null) {
      final lower = _lowerNormalized(block);
      final corr = RegExp(_correspondentPattern).firstMatch(lower);
      final settle = RegExp(_settlementPattern).firstMatch(lower);
      if (corr != null && settle == null) return 'correspondent';
      if (settle != null && corr == null) return 'settlement';
      if (corr != null && settle != null) {
        return corr.start <= settle.start ? 'correspondent' : 'settlement';
      }
    }

    if (value.startsWith('301')) return 'correspondent';
    if (value.startsWith('407') || value.startsWith('408')) return 'settlement';
    return 'unknown';
  }

  static int? _lastMatchEnd(String pattern, String text) {
    final regex = RegExp(pattern);
    int? result;
    for (final match in regex.allMatches(text)) {
      result = match.end;
    }
    return result;
  }

  // ---------------------------------------------------------- организации

  static List<ExtractedOrganization> _extractOrganizations(String text) {
    final matches = _opfRe.allMatches(text).toList();
    final drafts = <_OrgDraft>[];
    for (var i = 0; i < matches.length; i++) {
      final match = matches[i];
      final opf = match.group(1)!.toUpperCase();
      final parsed = _parseOrganizationName(text, match.end, opf);
      if (parsed == null) continue;
      final nextOpfStart = i + 1 < matches.length
          ? matches[i + 1].start
          : text.length;
      final previousOpfEnd = i > 0 ? matches[i - 1].end : 0;
      final inn = _findLabeledInn(
        text,
        parsed.end,
        nextOpfStart,
        math.max(previousOpfEnd, match.start - 60),
      );
      final ogrn = _findLabeledOgrn(
        text,
        parsed.end,
        nextOpfStart,
        math.max(previousOpfEnd, match.start - 60),
      );
      final baseConfidence = parsed.quoted ? 0.95 : 0.85;
      final bonus = (inn != null || ogrn != null) ? 0.03 : 0.0;
      drafts.add(
        _OrgDraft(
          start: match.start,
          name: parsed.name,
          opf: opf,
          inn: inn,
          ogrn: ogrn,
          confidence: math.min(0.98, baseConfidence + bonus),
        ),
      );
    }

    drafts.sort((a, b) => a.start.compareTo(b.start));
    final result = <ExtractedOrganization>[];
    final indexByName = <String, int>{};
    for (final draft in drafts) {
      final key = _lowerNormalized(draft.name);
      final existingIndex = indexByName[key];
      if (existingIndex == null) {
        indexByName[key] = result.length;
        result.add(
          ExtractedOrganization(
            name: draft.name,
            opf: draft.opf,
            inn: draft.inn,
            ogrn: draft.ogrn,
            confidence: draft.confidence,
          ),
        );
      } else {
        final existing = result[existingIndex];
        if ((existing.inn == null && draft.inn != null) ||
            (existing.ogrn == null && draft.ogrn != null)) {
          result[existingIndex] = ExtractedOrganization(
            name: existing.name,
            opf: existing.opf,
            inn: existing.inn ?? draft.inn,
            ogrn: existing.ogrn ?? draft.ogrn,
            confidence: math.max(existing.confidence, draft.confidence),
          );
        }
      }
    }
    return result;
  }

  static _ParsedOrgName? _parseOrganizationName(
    String text,
    int start,
    String opf,
  ) {
    var position = start;
    while (position < text.length && _isLocalSpace(text.codeUnitAt(position))) {
      position++;
    }
    if (position >= text.length) return null;
    final firstChar = text[position];
    if (firstChar == '«' ||
        firstChar == '"' ||
        firstChar == '“' ||
        firstChar == '„') {
      final closing = firstChar == '«'
          ? <String>['»']
          : firstChar == '"'
          ? <String>['"']
          : <String>['”', '"'];
      final maxEnd = math.min(text.length, position + 140);
      for (var i = position + 1; i < maxEnd; i++) {
        final char = text[i];
        if (closing.contains(char)) {
          final inner = text
              .substring(position + 1, i)
              .replaceAll(RegExp(r'\s+'), ' ')
              .trim();
          if (inner.isEmpty) return null;
          return _ParsedOrgName(
            name: '$opf «$inner»',
            end: i + 1,
            quoted: true,
          );
        }
        if (char == '\n' || char == '\r') break;
      }
      return null;
    }

    if (!_isUpperLetter(text.codeUnitAt(position))) return null;
    final words = <String>[];
    var cursor = position;
    var lastEnd = position;
    while (words.length < 8 && cursor < text.length) {
      while (cursor < text.length && _isLocalSpace(text.codeUnitAt(cursor))) {
        cursor++;
      }
      if (cursor >= text.length) break;
      final wordMatch = _orgWordRe.matchAsPrefix(text, cursor);
      if (wordMatch == null) break;
      final word = wordMatch.group(0)!;
      final lowerWord = _lowerNormalized(word);
      if (_orgStopLabels.contains(lowerWord)) break;
      if (words.isNotEmpty) {
        if (!_isUpperLetter(word.codeUnitAt(0)) &&
            !_orgConnectors.contains(lowerWord)) {
          break;
        }
      }
      words.add(word);
      cursor = wordMatch.end;
      lastEnd = cursor;
      var look = cursor;
      while (look < text.length && _isLocalSpace(text.codeUnitAt(look))) {
        look++;
      }
      if (look >= text.length) break;
      final nextChar = text[look];
      if (nextChar == ',' ||
          nextChar == '.' ||
          nextChar == ';' ||
          nextChar == ':' ||
          nextChar == '\n' ||
          nextChar == '\r' ||
          nextChar == '!' ||
          nextChar == '?') {
        break;
      }
      final rest = _lowerNormalized(
        text.substring(look, math.min(text.length, look + 14)),
      );
      if (_labelAtStartRe.hasMatch(rest)) break;
    }
    if (words.isEmpty) return null;
    while (words.length > 1 &&
        _orgConnectors.contains(_lowerNormalized(words.last))) {
      words.removeLast();
    }
    return _ParsedOrgName(
      name: '$opf ${words.join(' ')}',
      end: lastEnd,
      quoted: false,
    );
  }

  static String? _findLabeledInn(
    String text,
    int from,
    int nextBoundary,
    int fallbackStart,
  ) {
    final forwardEnd = math.min(
      text.length,
      math.min(nextBoundary, from + 220),
    );
    final forward = _searchLabeled(
      text,
      from,
      forwardEnd,
      _innLabelRe,
      RfValidators.validateInn,
    );
    if (forward != null) return forward;
    if (from > fallbackStart) {
      return _searchLabeled(
        text,
        fallbackStart,
        from,
        _innLabelRe,
        RfValidators.validateInn,
      );
    }
    return null;
  }

  static String? _findLabeledOgrn(
    String text,
    int from,
    int nextBoundary,
    int fallbackStart,
  ) {
    final forwardEnd = math.min(
      text.length,
      math.min(nextBoundary, from + 220),
    );
    final forward = _searchLabeled(
      text,
      from,
      forwardEnd,
      _ogrnLabelRe,
      RfValidators.validateOgrn,
    );
    if (forward != null) return forward;
    if (from > fallbackStart) {
      return _searchLabeled(
        text,
        fallbackStart,
        from,
        _ogrnLabelRe,
        RfValidators.validateOgrn,
      );
    }
    return null;
  }

  static String? _searchLabeled(
    String text,
    int start,
    int end,
    RegExp regex,
    bool Function(String) validator,
  ) {
    if (end <= start) return null;
    final window = text.substring(start, end);
    for (final match in regex.allMatches(window)) {
      final value = match.group(1);
      if (value != null && validator(value)) return value;
    }
    return null;
  }

  // ------------------------------------------------------------- физлица

  static List<ExtractedPerson> _extractPersons(
    String text,
    _BlockLayout? layout,
  ) {
    final drafts = <_PersonDraft>[];

    for (final match in _fullNameRe.allMatches(text)) {
      final first = match.group(1)!;
      final second = match.group(2)!;
      final third = match.group(3)!;
      if (_isPersonStopWord(first) ||
          _isPersonStopWord(second) ||
          _isPersonStopWord(third)) {
        continue;
      }
      final name = '$first $second $third';
      final role = _detectRole(text, match.start, match.end, layout, name);
      drafts.add(
        _PersonDraft(
          start: match.start,
          canonicalKey: 'full:${_lowerNormalized(name)}',
          name: name,
          role: role,
          confidence: role != null ? 0.96 : 0.82,
        ),
      );
    }

    for (final match in _surnameInitialsRe.allMatches(text)) {
      final surname = match.group(1)!;
      if (_isPersonStopWord(surname)) continue;
      final firstInitial = match.group(2)!;
      final secondInitial = match.group(3)!;
      final name = '$surname $firstInitial.$secondInitial.';
      final role = _detectRole(text, match.start, match.end, layout, name);
      drafts.add(
        _PersonDraft(
          start: match.start,
          canonicalKey:
              'init:${_lowerNormalized(surname)}:$firstInitial$secondInitial',
          name: name,
          role: role,
          confidence: role != null ? 0.9 : 0.72,
        ),
      );
    }

    for (final match in _initialsSurnameRe.allMatches(text)) {
      final firstInitial = match.group(1)!;
      final secondInitial = match.group(2)!;
      final surname = match.group(3)!;
      if (_isPersonStopWord(surname)) continue;
      final name = '$firstInitial.$secondInitial. $surname';
      final role = _detectRole(text, match.start, match.end, layout, name);
      drafts.add(
        _PersonDraft(
          start: match.start,
          canonicalKey:
              'init:${_lowerNormalized(surname)}:$firstInitial$secondInitial',
          name: name,
          role: role,
          confidence: role != null ? 0.9 : 0.72,
        ),
      );
    }

    drafts.sort((a, b) => a.start.compareTo(b.start));
    final result = <ExtractedPerson>[];
    final indexByKey = <String, int>{};
    for (final draft in drafts) {
      final existingIndex = indexByKey[draft.canonicalKey];
      if (existingIndex == null) {
        indexByKey[draft.canonicalKey] = result.length;
        result.add(
          ExtractedPerson(
            name: draft.name,
            role: draft.role,
            confidence: draft.confidence,
          ),
        );
      } else {
        final existing = result[existingIndex];
        if (existing.role == null && draft.role != null) {
          result[existingIndex] = ExtractedPerson(
            name: existing.name,
            role: draft.role,
            confidence: math.max(existing.confidence, draft.confidence),
          );
        }
      }
    }
    return result;
  }

  static bool _isPersonStopWord(String word) =>
      _personStopWords.contains(_lowerNormalized(word));

  static String? _detectRole(
    String text,
    int start,
    int end,
    _BlockLayout? layout,
    String rawName,
  ) {
    final lineStartRaw = start > 0 ? text.lastIndexOf('\n', start - 1) : -1;
    final lineStart = lineStartRaw < 0
        ? math.max(0, start - 100)
        : math.max(lineStartRaw + 1, start - 100);
    final sameLineBefore = _lowerNormalized(text.substring(lineStart, start));
    final beforeRole = _lastRoleMatch(sameLineBefore);
    if (beforeRole != null &&
        !_hasRoleSentenceBoundary(
          sameLineBefore,
          beforeRole.end,
          start - lineStart,
        )) {
      return _normalizeRole(beforeRole.match.group(1)!);
    }
    if (lineStartRaw >= 0) {
      final previousLineStartRaw = lineStartRaw > 0
          ? text.lastIndexOf('\n', lineStartRaw - 1)
          : -1;
      final previousLineStart = previousLineStartRaw + 1;
      final previousLine = _lowerNormalized(
        text.substring(previousLineStart, lineStartRaw),
      ).trim();
      if (previousLine.isNotEmpty && previousLine.length <= 40) {
        final previousRole = _lastRoleMatch(previousLine);
        if (previousRole != null) {
          final match = previousRole.match;
          final remainder =
              '${previousLine.substring(0, match.start)}'
                      '${previousLine.substring(match.end)}'
                  .trim();
          if (RegExp(r'^[\s:—–\-.]*$').hasMatch(remainder)) {
            return _normalizeRole(match.group(1)!);
          }
        }
      }
    }

    final lineEndRaw = text.indexOf('\n', end);
    final lineEnd = lineEndRaw < 0
        ? math.min(text.length, end + 45)
        : math.min(lineEndRaw, end + 45);
    final sameLineAfter = _lowerNormalized(text.substring(end, lineEnd));
    final afterMatch = _roleAfterRe.firstMatch(sameLineAfter);
    if (afterMatch != null) {
      return _normalizeRole(afterMatch.group(1)!);
    }
    if (layout != null) {
      final block = layout.neighborhoodForValue(rawName);
      if (block != null) {
        final lower = _lowerNormalized(block);
        final blockRole = _lastRoleMatch('$lower ');
        if (blockRole != null) {
          return _normalizeRole(blockRole.match.group(1)!);
        }
      }
    }
    return null;
  }

  static _RoleMatch? _lastRoleMatch(String text) {
    _RoleMatch? result;
    for (final match in _roleBeforeRe.allMatches(text)) {
      result = _RoleMatch(match);
    }
    return result;
  }

  static bool _hasRoleSentenceBoundary(
    String before,
    int roleEnd,
    int nameStart,
  ) {
    if (roleEnd >= before.length || roleEnd >= nameStart) return false;
    final between = before.substring(roleEnd, nameStart);
    return RegExp(r'[.!?]\s+[А-ЯЁA-Z]').hasMatch(between);
  }

  static String _normalizeRole(String role) =>
      role.replaceAll(RegExp(r'\s+'), ' ').trim();

  // ------------------------------------------------- категория и ключевые слова

  static String _detectDocumentCategory(String text) {
    final lower = _lowerNormalized(text);
    final title = lower.substring(0, math.min(lower.length, 300));
    String bestCategory = 'other';
    var bestScore = 0;
    var bestEarliest = lower.length + 1;
    var bestPriority = _categoryPriority.length;

    for (final entry in _categoryRules.entries) {
      var score = 0;
      var earliest = lower.length + 1;
      for (final keyword in entry.value) {
        final regex = RegExp(keyword.pattern);
        final inText = regex.firstMatch(lower);
        final inTitle = regex.hasMatch(title);
        if (inText != null) {
          score += keyword.weight;
          if (inText.start < earliest) earliest = inText.start;
        }
        if (inTitle) score += keyword.weight;
      }
      if (score <= 0) continue;
      final priority = _categoryPriority.indexOf(entry.key);
      final isBetter =
          score > bestScore ||
          (score == bestScore && earliest < bestEarliest) ||
          (score == bestScore &&
              earliest == bestEarliest &&
              priority < bestPriority);
      if (isBetter) {
        bestCategory = entry.key;
        bestScore = score;
        bestEarliest = earliest;
        bestPriority = priority;
      }
    }
    return bestCategory;
  }

  static List<String> _extractKeywords(String text) {
    final lower = _lowerNormalized(text);
    final found = <_KeywordHit>[];
    for (final keyword in _keywordVocabulary) {
      final normalizedKeyword = _lowerNormalized(keyword);
      final RegExp regex;
      if (normalizedKeyword.contains(' ') || normalizedKeyword.contains('-')) {
        regex = RegExp(RegExp.escape(normalizedKeyword));
      } else {
        regex = RegExp(
          '(?<![а-яa-z])${RegExp.escape(normalizedKeyword)}[а-я]*',
        );
      }
      final match = regex.firstMatch(lower);
      if (match != null) {
        found.add(_KeywordHit(match.start, keyword));
      }
    }
    found.sort((a, b) => a.position.compareTo(b.position));
    final seen = <String>{};
    final result = <String>[];
    for (final hit in found) {
      final key = _lowerNormalized(hit.keyword);
      if (!seen.add(key)) continue;
      result.add(hit.keyword);
      if (result.length >= 12) break;
    }
    return result;
  }

  // ------------------------------------------------------------- сущности

  static List<ExtractedEntity> _buildEntities({
    required List<ExtractedDate> dates,
    required List<ExtractedDocumentNumber> documentNumbers,
    required List<ExtractedAmount> amounts,
    required ExtractedBankDetails bankDetails,
    required List<ExtractedOrganization> organizations,
    required List<ExtractedPerson> persons,
  }) {
    final entities = <ExtractedEntity>[];
    for (final date in dates) {
      entities.add(
        ExtractedEntity(
          type: 'date',
          value: date.dateIso,
          normalized: date.type,
          confidence: date.confidence,
        ),
      );
    }
    for (final number in documentNumbers) {
      entities.add(
        ExtractedEntity(
          type: 'document_number',
          value: number.value,
          normalized: number.category,
        ),
      );
    }
    for (final amount in amounts) {
      entities.add(
        ExtractedEntity(
          type: 'amount',
          value: amount.amount,
          normalized: amount.currency,
          confidence: amount.confidence,
        ),
      );
    }
    for (final value in bankDetails.inn) {
      entities.add(ExtractedEntity(type: 'inn', value: value));
    }
    for (final value in bankDetails.ogrn) {
      entities.add(ExtractedEntity(type: 'ogrn', value: value));
    }
    for (final value in bankDetails.snils) {
      entities.add(ExtractedEntity(type: 'snils', value: value));
    }
    for (final value in bankDetails.kpp) {
      entities.add(ExtractedEntity(type: 'kpp', value: value));
    }
    for (final value in bankDetails.bik) {
      entities.add(ExtractedEntity(type: 'bik', value: value));
    }
    for (final account in bankDetails.accounts) {
      entities.add(
        ExtractedEntity(
          type: 'bank_account',
          value: account.account,
          normalized: account.accountType,
        ),
      );
    }
    for (final organization in organizations) {
      entities.add(
        ExtractedEntity(
          type: 'organization',
          value: organization.name,
          normalized: organization.opf,
          confidence: organization.confidence,
        ),
      );
    }
    for (final person in persons) {
      entities.add(
        ExtractedEntity(
          type: 'person',
          value: person.name,
          normalized: person.role,
          confidence: person.confidence,
        ),
      );
    }
    return entities;
  }

  // ------------------------------------------------------------ утилиты

  static bool _isDigitCode(int code) => code >= 0x30 && code <= 0x39;

  static bool _isLocalSpace(int code) =>
      code == 0x20 ||
      code == 0x09 ||
      code == 0xA0 ||
      code == 0x202F ||
      code == 0x2009;

  static bool _isUpperLetter(int code) =>
      (code >= 0x410 && code <= 0x42F) ||
      code == 0x401 ||
      (code >= 0x41 && code <= 0x5A);

  static String _normalizeContext(String value) {
    final collapsed = value.replaceAll(RegExp(r'\s+'), ' ').trim();
    return collapsed.length <= 200 ? collapsed : collapsed.substring(0, 200);
  }

  static String _lowerNormalized(String value) =>
      value.toLowerCase().replaceAll('ё', 'е');
}

// ------------------------------------------------------------------ константы

/// Падежные формы русских месяцев (ключи нормализованы: нижний регистр,
/// `ё→е`; форма «январём» после нормализации совпадает с «январем»).
const Map<String, int> _monthsByCase = <String, int>{
  // январь
  'январь': 1,
  'января': 1,
  'январю': 1,
  'январем': 1,
  'январе': 1,
  // февраль
  'февраль': 2,
  'февраля': 2,
  'февралю': 2,
  'февралем': 2,
  'феврале': 2,
  // март
  'март': 3,
  'марта': 3,
  'марту': 3,
  'мартом': 3,
  'марте': 3,
  // апрель
  'апрель': 4,
  'апреля': 4,
  'апрелю': 4,
  'апрелем': 4,
  'апреле': 4,
  // май
  'май': 5,
  'мая': 5,
  'маю': 5,
  'маем': 5,
  'мае': 5,
  // июнь
  'июнь': 6,
  'июня': 6,
  'июню': 6,
  'июнем': 6,
  'июне': 6,
  // июль
  'июль': 7,
  'июля': 7,
  'июлю': 7,
  'июлем': 7,
  'июле': 7,
  // август
  'август': 8,
  'августа': 8,
  'августу': 8,
  'августом': 8,
  'августе': 8,
  // сентябрь
  'сентябрь': 9,
  'сентября': 9,
  'сентябрю': 9,
  'сентябрем': 9,
  'сентябре': 9,
  // октябрь
  'октябрь': 10,
  'октября': 10,
  'октябрю': 10,
  'октябрем': 10,
  'октябре': 10,
  // ноябрь
  'ноябрь': 11,
  'ноября': 11,
  'ноябрю': 11,
  'ноябрем': 11,
  'ноябре': 11,
  // декабрь
  'декабрь': 12,
  'декабря': 12,
  'декабрю': 12,
  'декабрем': 12,
  'декабре': 12,
};

/// Шаблон месяца с учётом `е/ё` (например, «январём»/«январем»).
final String _monthFormsPattern = () {
  final forms = _monthsByCase.keys.toList(growable: false)
    ..sort((a, b) => b.length.compareTo(a.length));
  return forms
      .map((form) => RegExp.escape(form).replaceAll('е', '[её]'))
      .join('|');
}();

final RegExp _isoDateRe = RegExp(r'(?<!\d)(\d{4})-(\d{2})-(\d{2})(?!\d)');
final RegExp _numericDateRe = RegExp(
  r'(?<!\d)(?<!\d[./])(\d{1,2})[./](\d{1,2})[./](\d{4})(?!\d)(?![./]\d)',
);
final String _textualDatePattern = <String>[
  r'(?<!\d)(\d{1,2})',
  r'(?:[ \t\u00A0\u202F]*[-–]?[ \t\u00A0\u202F]*(?:го|е|ое|ый|й))?',
  r'[ \t\u00A0\u202F]+(',
  _monthFormsPattern,
  r')',
  r'[ \t\u00A0\u202F]+(\d{4})',
  r'(?:[ \t\u00A0\u202F]*(?:года(?![А-Яа-яЁёA-Za-z])',
  r'|год(?![А-Яа-яЁёA-Za-z])',
  r'|г\.?(?![А-Яа-яЁёA-Za-z])))?',
  r'(?!\d)',
].join();
final RegExp _textualDateRe = RegExp(_textualDatePattern, caseSensitive: false);
final RegExp _datePrefixRe = RegExp(
  r'(?:^|[^a-zа-я])(до|от)[ \t\u00A0\u202F]+$',
);

const List<_DocAnchorSpec> _docAnchorSpecs = <_DocAnchorSpec>[
  _DocAnchorSpec(
    'contract',
    r'договор[а-яё]*|контракт[а-яё]*|соглашени[а-яё]*',
  ),
  _DocAnchorSpec('act', r'акт(?:а|у|ом|е|ы|ов|ам|ами|ах)?'),
  _DocAnchorSpec('order', r'приказ[а-яё]*'),
  _DocAnchorSpec('invoice', r'сч[её]т(?:-фактур[а-яё]*)?'),
  _DocAnchorSpec('waybill', r'накладн[а-яё]*'),
  _DocAnchorSpec('power_of_attorney', r'доверенност[а-яё]*'),
  _DocAnchorSpec('policy', r'полис(?:а|у|ом|е|ы|ов|ам|ами|ах)?'),
];

const String _docFillerWord = r'[А-Яа-яЁёA-Za-z0-9«»"()\-]{1,30}';
const String _docValuePattern =
    r'[0-9A-Za-zА-Яа-яЁё]+(?:[ \t\u00A0\u202F]*[/_.-][ \t\u00A0\u202F]*[0-9A-Za-zА-Яа-яЁё]+)*';

final RegExp _invoiceBankBeforeRe = RegExp(
  r'(?:расч|расчет|банк|корр|лицев|депозит|р/с|к/с|р\.\s*с|к\.\s*с)',
);

final RegExp _amountNumberRe = RegExp(
  r'(?<!\d)(?:\d{1,3}(?:[ \u00A0\u202F\u2009]\d{3})+(?:[.,]\d{1,2})?'
  r'|\d{1,3}(?:[.,]\d{3})+(?:[.,]\d{1,2})?'
  r'|\d+(?:[.,]\d{1,2})?)(?!\d)',
);

const String _currencyWordPattern =
    r'(?:руб(?:\.|лей|ля|ль)?|р\.|RUB|USD|EUR|евро'
    r'|долл(?:ар(?:ов|а)?)?\.?|[\$€₽])';
const String _currencyWordNoSymbolPattern =
    r'(?:руб(?:\.|лей|ля|ль)?|р\.|RUB|USD|EUR|евро'
    r'|долл(?:ар(?:ов|а)?)?\.?)';

final RegExp _currencyBeforeRe = RegExp(
  r'(?<![A-Za-zА-Яа-яЁё0-9])(' + _currencyWordPattern + r')[ \t\u00A0\u202F]*$',
  caseSensitive: false,
);

final RegExp _currencyAfterRe = RegExp(
  r'^[ \t\u00A0\u202F]*(' + _currencyWordPattern + r')(?![A-Za-zА-Яа-яЁё0-9])',
  caseSensitive: false,
);

final RegExp _anyCurrencyRe = RegExp(
  r'(?:(?<![А-Яа-яЁёA-Za-z])' +
      _currencyWordNoSymbolPattern +
      r'(?![А-Яа-яЁёA-Za-z])|[\$€₽])',
  caseSensitive: false,
);

final RegExp _vatTokenRe = RegExp(
  r'(?<![А-Яа-яЁёA-Za-z])НДС(?![А-Яа-яЁёA-Za-z])',
  caseSensitive: false,
);

final RegExp _vatRateAfterRe = RegExp(
  r'^[ \t\u00A0\u202F]*(?:по[ \t\u00A0\u202F]+ставке[ \t\u00A0\u202F]+)?'
  r'\(?(\d{1,2})[ \t\u00A0\u202F]*%\)?',
  caseSensitive: false,
);

final RegExp _vatTotalBeforeRe = RegExp(
  r'(?:^|[^а-яa-z])(?:с|со|с[ \t\u00A0\u202F]+учетом|включая)'
  r'[ \t\u00A0\u202F]+$',
);

final RegExp _vatWithoutPrepositionRe = RegExp(
  r'(?:^|[^а-яa-z])без[ \t\u00A0\u202F]+$',
);

final RegExp _vatAfterRateSeparatorRe = RegExp(
  r'^[ \t\u00A0\u202F]*(?:[-—–:=][ \t\u00A0\u202F]*)?'
  r'(?:составляет|равен|равна)?[ \t\u00A0\u202F]*',
  caseSensitive: false,
);

final RegExp _vatDirectPrefixRe = RegExp(
  r'^[ \t\u00A0\u202F]*(?:к[ \t\u00A0\u202F]+уплате)?[ \t\u00A0\u202F]*'
  r'(?:([-—–:=])[ \t\u00A0\u202F]*)?',
  caseSensitive: false,
);

final RegExp _noVatRe = RegExp(
  r'(?<![А-Яа-яЁёA-Za-z])(?:без[ \t\u00A0\u202F]+НДС'
  r'|НДС[ \t\u00A0\u202F]+не[ \t\u00A0\u202F]+облага(?:ется|ют)'
  r'|НДС[ \t\u00A0\u202F]+не[ \t\u00A0\u202F]+предусмотрен[а-яё]*'
  r'|не[ \t\u00A0\u202F]+облагается[ \t\u00A0\u202F]+НДС)'
  r'(?![А-Яа-яЁёA-Za-z])',
  caseSensitive: false,
);

final RegExp _amountTotalRe = RegExp(
  r'(?:итого|всего|к\s+оплате|к\s+уплате|общая\s+сумма|общая\s+стоимость'
  r'|итоговая\s+сумма|сумма\s+договора|сумма\s+контракта|сумма\s+сч[её]та'
  r'|сумма\s+с\s+ндс|сумма\s+включая\s+ндс|стоимость|на\s+сумму'
  r'|в\s+сумме|цена\s+договора|цена\s+контракта|итого\s+с\s+ндс)',
);

final RegExp _snilsRe = RegExp(
  r'(?<!\d)(\d{3})[- \u00A0\u202F]?(\d{3})[- \u00A0\u202F]?'
  r'(\d{3})[- \u00A0\u202F]?(\d{2})(?!\d)',
);
final RegExp _digitRunRe = RegExp(r'\d+');
const String _snilsLabelPattern =
    r'(?<![А-Яа-яЁёA-Za-z])снилс(?![А-Яа-яЁёA-Za-z])';
final RegExp _kppBeforeRe = RegExp(
  r'(?:^|[^а-яa-z])кпп[ \t\u00A0\u202F:№.\-]*$',
);
final RegExp _kppAfterRe = RegExp(
  r'^[ \t\u00A0\u202F:№.\-]*кпп(?:[^а-яa-z]|$)',
);
final RegExp _kppNeighbourLabelRe = RegExp(r'бик|р/с|к/с|счет|счёт');

const String _correspondentPattern =
    r'(?<![а-яa-z])(?:корр[а-я]*|корреспондент[а-я]*|к/с|к\.\s*с)';
const String _settlementPattern =
    r'(?<![а-яa-z])(?:расч[а-я]*|расчет[а-я]*|р/с|р\.\s*с'
    r'|текущ[а-я]*|лицев[а-я]*|л/с|л\.\s*с)';

final RegExp _opfRe = RegExp(
  r'(?<![А-Яа-яЁёA-Za-z])'
  r'(ФГУП|ГУП|МУП|ООО|ОАО|ЗАО|ПАО|НКО|АНО|ТСЖ|СНТ|ИП|АО)'
  r'(?![А-Яа-яЁёA-Za-z])',
  caseSensitive: false,
);
final RegExp _orgWordRe = RegExp(r'[А-Яа-яЁёA-Za-z0-9][А-Яа-яЁёA-Za-z0-9\-]*');
final RegExp _labelAtStartRe = RegExp(
  r'^(?:инн|огрн|огрнип|кпп|бик|адрес|тел|телефон|факс|почта|email'
  r'|р/с|р\.с|к/с|к\.с)(?![а-яa-z])',
);
const Set<String> _orgStopLabels = <String>{
  'инн',
  'огрн',
  'огрнип',
  'кпп',
  'бик',
  'адрес',
  'тел',
  'телефон',
  'факс',
  'почта',
  'email',
  'р/с',
  'к/с',
};
const Set<String> _orgConnectors = <String>{
  'и',
  'им',
  'имени',
  'в',
  'на',
  'по',
  'от',
  'для',
  'с',
  'со',
};

final RegExp _innLabelRe = RegExp(
  r'(?<![А-Яа-яЁёA-Za-z])ИНН(?:/КПП)?[ \t\u00A0\u202F]*[:№]?'
  r'[ \t\u00A0\u202F]*(\d{12}|\d{10})(?!\d)',
  caseSensitive: false,
);
final RegExp _ogrnLabelRe = RegExp(
  r'(?<![А-Яа-яЁёA-Za-z])(?:ОГРНИП|ОГРН)[ \t\u00A0\u202F]*[:№]?'
  r'[ \t\u00A0\u202F]*(\d{15}|\d{13})(?!\d)',
  caseSensitive: false,
);

const String _personNameWord =
    r'(?:[А-ЯЁ][а-яё]+|[А-ЯЁ]{2,})(?:-(?:[А-ЯЁ][а-яё]+|[А-ЯЁ]{2,}))*';
final RegExp _fullNameRe = RegExp(
  '(?<![А-Яа-яЁёA-Za-z])($_personNameWord)'
  '[ \\t\\u00A0\\u202F]+($_personNameWord)'
  '[ \\t\\u00A0\\u202F]+($_personNameWord)'
  '(?![А-Яа-яЁёA-Za-z])',
);
final RegExp _surnameInitialsRe = RegExp(
  '(?<![А-Яа-яЁёA-Za-z])($_personNameWord)[ \\t\\u00A0\\u202F]+'
  '([А-ЯЁ])\\.(?:[ \\t\\u00A0\\u202F]*)([А-ЯЁ])\\.',
);
final RegExp _initialsSurnameRe = RegExp(
  '(?<![А-Яа-яЁёA-Za-z])([А-ЯЁ])\\.(?:[ \\t\\u00A0\\u202F]*)'
  '([А-ЯЁ])\\.[ \\t\\u00A0\\u202F]+($_personNameWord)'
  '(?![А-Яа-яЁёA-Za-z])',
);
final RegExp _roleBeforeRe = RegExp(
  r'(?:^|[^а-яa-z])'
  r'(генеральный[ \t\u00A0\u202F]+директор|главный[ \t\u00A0\u202F]+бухгалтер'
  r'|директор|исполнитель|заказчик|подписант|владелец)(?![а-яa-z])',
);
final RegExp _roleAfterRe = RegExp(
  r'^[ \t\u00A0\u202F]*(?:,|—|–|-)[ \t\u00A0\u202F]*'
  r'(генеральный[ \t\u00A0\u202F]+директор|главный[ \t\u00A0\u202F]+бухгалтер'
  r'|директор|исполнитель|заказчик|подписант|владелец)(?![а-яa-z])',
);

const Set<String> _personStopWords = <String>{
  'договор',
  'договора',
  'контракт',
  'контракта',
  'соглашение',
  'соглашения',
  'акт',
  'акта',
  'счет',
  'счета',
  'счет-фактура',
  'итого',
  'приказ',
  'приказа',
  'полис',
  'полиса',
  'организация',
  'организации',
  'общество',
  'общества',
  'ограниченной',
  'ответственностью',
  'акционерное',
  'публичное',
  'закрытое',
  'открытое',
  'индивидуальный',
  'предприниматель',
  'российская',
  'федерация',
  'российской',
  'федерации',
  'город',
  'москва',
  'санкт',
  'петербург',
  'область',
  'области',
  'край',
  'края',
  'район',
  'района',
  'улица',
  'улицы',
  'дом',
  'корпус',
  'строение',
  'офис',
  'телефон',
  'телефона',
  'банк',
  'банка',
  'филиал',
  'представительство',
  'исполнитель',
  'исполнителя',
  'заказчик',
  'заказчика',
  'подрядчик',
  'поставщик',
  'покупатель',
  'продавец',
  'директор',
  'директора',
  'генеральный',
  'генерального',
  'главный',
  'главного',
  'бухгалтер',
  'бухгалтера',
  'владелец',
  'подписант',
  'доверенность',
  'накладная',
  'приложение',
  'спецификация',
  'протокол',
  'решение',
  'устав',
  'отчет',
  'квитанция',
  'расписка',
  'заявление',
  'письмо',
  'уведомление',
  'требование',
  'претензия',
  'приемка',
  'сдача',
  'сдачи',
  'оказание',
  'оказания',
  'выполнение',
  'выполнения',
  'выполненных',
  'работ',
  'услуг',
  'товар',
  'товара',
  'сумма',
  'суммы',
  'стоимость',
  'стоимости',
  'цена',
  'цены',
  'дата',
  'даты',
  'подпись',
  'подписи',
  'расшифровка',
  'страховой',
  'страхования',
  'финансовый',
  'лицо',
  'лица',
  'гражданин',
  'гражданина',
  'паспорт',
  'серия',
  'номер',
  'выдан',
  'рождения',
  'место',
  'жительства',
  'адрес',
  'реквизиты',
  'банковские',
  'юридический',
  'фактический',
  'коммерческий',
  'управляющий',
  'председатель',
  'совета',
  'директоров',
  'учредитель',
  'участник',
  'свидетельство',
  'лицензия',
  'положение',
  'правила',
  'порядок',
  'основание',
  'документ',
  'документа',
  'раздел',
  'статья',
  'пункт',
  'часть',
  'таблица',
  'форма',
  'образец',
  'представитель',
  'стороны',
  'сторона',
  'заключили',
  'настоящий',
  'настоящего',
  'оказать',
  'выполнить',
  'поставить',
};

class _CategoryKeyword {
  const _CategoryKeyword(this.pattern, this.weight);

  final String pattern;
  final int weight;
}

final Map<String, List<_CategoryKeyword>> _categoryRules =
    <String, List<_CategoryKeyword>>{
      'contract': <_CategoryKeyword>[
        _CategoryKeyword(r'(?<![а-яa-z])договор[а-я]*(?![а-яa-z])', 3),
        _CategoryKeyword(r'(?<![а-яa-z])контракт[а-я]*(?![а-яa-z])', 3),
        _CategoryKeyword(r'(?<![а-яa-z])соглашени[а-я]*(?![а-яa-z])', 2),
        _CategoryKeyword(r'оказани[а-я]*[ \t\u00A0\u202F]+услуг', 1),
        _CategoryKeyword(r'выполнени[а-я]*[ \t\u00A0\u202F]+работ', 1),
        _CategoryKeyword(r'поставк[а-я]*[ \t\u00A0\u202F]+товар', 1),
        _CategoryKeyword(r'(?<![а-яa-z])подряд[а-я]*', 1),
        _CategoryKeyword(r'(?<![а-яa-z])аренд[а-я]*', 1),
        _CategoryKeyword(r'купл[а-я]*-продаж[а-я]*', 1),
        _CategoryKeyword(r'стороны[ \t\u00A0\u202F]+заключили', 2),
      ],
      'act': <_CategoryKeyword>[
        _CategoryKeyword(
          r'(?<![а-яa-z])акт(?:а|у|ом|е|ы|ов|ам|ами|ах)?(?![а-яa-z])',
          3,
        ),
        _CategoryKeyword(
          r'сдач[а-я]*[ \t\u00A0\u202F]*[-–]?[ \t\u00A0\u202F]*приемк[а-я]*',
          3,
        ),
        _CategoryKeyword(r'выполненн[а-я]*[ \t\u00A0\u202F]+работ', 2),
        _CategoryKeyword(r'оказанн[а-я]*[ \t\u00A0\u202F]+услуг', 2),
        _CategoryKeyword(
          r'прием[а-я]*[ \t\u00A0\u202F]*[-–]?[ \t\u00A0\u202F]*передач[а-я]*',
          2,
        ),
        _CategoryKeyword(
          r'составили[ \t\u00A0\u202F]+настоящий[ \t\u00A0\u202F]+акт',
          3,
        ),
      ],
      'order': <_CategoryKeyword>[
        _CategoryKeyword(r'(?<![а-яa-z])приказ[а-я]*(?![а-яa-z])', 4),
        _CategoryKeyword(r'(?<![а-яa-z])приказываю(?![а-яa-z])', 3),
        _CategoryKeyword(r'распоряжени[а-я]*', 2),
      ],
      'invoice': <_CategoryKeyword>[
        _CategoryKeyword(
          r'сч[её]т[ \t\u00A0\u202F]*[-–]?[ \t\u00A0\u202F]*фактур[а-я]*',
          4,
        ),
        _CategoryKeyword(
          r'сч[её]т[ \t\u00A0\u202F]+на[ \t\u00A0\u202F]+оплат[а-я]*',
          4,
        ),
        _CategoryKeyword(r'(?<![а-яa-z])сч[её]т(?![а-яa-z])', 1),
        _CategoryKeyword(r'(?<![а-яa-z])invoice(?![а-яa-z])', 2),
      ],
      'policy': <_CategoryKeyword>[
        _CategoryKeyword(r'(?<![а-яa-z])полис[а-я]*(?![а-яa-z])', 4),
        _CategoryKeyword(r'страхов[а-я]*', 2),
        _CategoryKeyword(r'осаго|каско', 3),
      ],
      'power_of_attorney': <_CategoryKeyword>[
        _CategoryKeyword(r'доверенност[а-я]*', 4),
        _CategoryKeyword(r'(?<![а-яa-z])доверяю(?![а-яa-z])', 3),
        _CategoryKeyword(r'настоящ[а-я]*[ \t\u00A0\u202F]+доверенностью', 4),
      ],
    };

const List<String> _categoryPriority = <String>[
  'contract',
  'act',
  'invoice',
  'order',
  'policy',
  'power_of_attorney',
];

const List<String> _keywordVocabulary = <String>[
  'оказание услуг',
  'оказания услуг',
  'выполнение работ',
  'выполненных работ',
  'поставка товаров',
  'исполнитель',
  'заказчик',
  'подрядчик',
  'поставщик',
  'покупатель',
  'продавец',
  'акт приема-передачи',
  'акт сдачи-приемки',
  'доверенность',
  'страхование',
  'страховой полис',
  'приказ',
  'счет-фактура',
  'оплата',
  'ндс',
  'банковские реквизиты',
  'юридический адрес',
  'подпись',
  'паспорт',
  'снилс',
  'инн',
  'огрн',
  'бик',
  'кпп',
];

// --------------------------------------------------------- внутренние модели

class _DateCandidate {
  const _DateCandidate({
    required this.start,
    required this.iso,
    required this.rawText,
    required this.type,
    required this.confidence,
  });

  final int start;
  final String iso;
  final String rawText;
  final String type;
  final double confidence;
}

class _NumberCandidate {
  const _NumberCandidate({
    required this.start,
    required this.category,
    required this.value,
    required this.context,
  });

  final int start;
  final String category;
  final String value;
  final String context;
}

class _DocAnchorSpec {
  const _DocAnchorSpec(this.category, this.anchor);

  final String category;
  final String anchor;
}

class _AmountsExtraction {
  const _AmountsExtraction({
    required this.amounts,
    required this.vatRate,
    required this.vatAmount,
  });

  final List<ExtractedAmount> amounts;
  final int? vatRate;
  final String? vatAmount;
}

class _AmountScan {
  const _AmountScan({
    required this.numberStart,
    required this.numberEnd,
    required this.rawStart,
    required this.rawEnd,
    required this.amount,
    required this.currency,
    required this.rawText,
  });

  final int numberStart;
  final int numberEnd;
  final int rawStart;
  final int rawEnd;
  final String amount;
  final String currency;
  final String rawText;
}

class _AmountDraft {
  _AmountDraft({
    required this.numberStart,
    required this.numberEnd,
    required this.amount,
    required this.currency,
    required this.rawText,
    required this.context,
    required this.confidence,
    this.vatRate,
    required this.isVat,
  });

  final int numberStart;
  final int numberEnd;
  final String amount;
  final String currency;
  final String rawText;
  final String context;
  final double confidence;
  int? vatRate;
  String? vatAmount;
  final bool isVat;
}

class _VatAmountRecord {
  const _VatAmountRecord({
    required this.numberStart,
    required this.numberEnd,
    required this.amount,
    required this.currency,
    required this.currencyExplicit,
    required this.rate,
    required this.rawText,
  });

  final int numberStart;
  final int numberEnd;
  final String amount;
  final String currency;
  final bool currencyExplicit;
  final int? rate;
  final String rawText;
}

class _VatRateMention {
  const _VatRateMention(this.rate, this.position);

  final int rate;
  final int position;
}

class _VatScan {
  const _VatScan({
    required this.amounts,
    required this.rates,
    required this.noVatPositions,
  });

  final List<_VatAmountRecord> amounts;
  final List<_VatRateMention> rates;
  final List<int> noVatPositions;
}

class _NumberAt {
  const _NumberAt(this.start, this.end, this.token);

  final int start;
  final int end;
  final String token;
}

class _ParsedVatAmount {
  const _ParsedVatAmount({
    required this.number,
    required this.amount,
    required this.currency,
    required this.currencyExplicit,
    required this.rawText,
  });

  final _NumberAt number;
  final String amount;
  final String currency;
  final bool currencyExplicit;
  final String rawText;
}

class _CurrencySpan {
  const _CurrencySpan(this.currency, this.start, this.end);

  final String currency;
  final int start;
  final int end;
}

class _ResolvedCurrency {
  const _ResolvedCurrency(
    this.currency,
    this.explicit,
    this.rawStart,
    this.rawEnd,
  );

  final String currency;
  final bool explicit;
  final int rawStart;
  final int rawEnd;
}

class _IdCandidate {
  const _IdCandidate(this.start, this.end, this.value);

  final int start;
  final int end;
  final String value;
}

class _OrgDraft {
  const _OrgDraft({
    required this.start,
    required this.name,
    required this.opf,
    required this.inn,
    required this.ogrn,
    required this.confidence,
  });

  final int start;
  final String name;
  final String opf;
  final String? inn;
  final String? ogrn;
  final double confidence;
}

class _ParsedOrgName {
  const _ParsedOrgName({
    required this.name,
    required this.end,
    required this.quoted,
  });

  final String name;
  final int end;
  final bool quoted;
}

class _PersonDraft {
  const _PersonDraft({
    required this.start,
    required this.canonicalKey,
    required this.name,
    required this.role,
    required this.confidence,
  });

  final int start;
  final String canonicalKey;
  final String name;
  final String? role;
  final double confidence;
}

class _RoleMatch {
  const _RoleMatch(this.match);

  final RegExpMatch match;

  int get end => match.end;
}

class _KeywordHit {
  const _KeywordHit(this.position, this.keyword);

  final int position;
  final String keyword;
}

// ---------------------------------------------------- OCR-контекст по блокам

class _BlockEntry {
  const _BlockEntry({
    required this.text,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
    required this.pageIndex,
  });

  final String text;
  final double left;
  final double top;
  final double right;
  final double bottom;
  final int pageIndex;

  double get width => (right - left).abs();
  double get height => (bottom - top).abs();
  double get centerY => (top + bottom) / 2;
}

/// Пространственный контекст OCR-блоков: соседние блоки одной строки и
/// ближайшие блоки сверху/снизу помогают связать ярлык и значение, даже если
/// они попали в разные блоки или переданный текст не содержит ярлыка.
class _BlockLayout {
  _BlockLayout(List<OcrTextBlock> blocks) : _entries = _sortedEntries(blocks);

  final List<_BlockEntry> _entries;

  static List<_BlockEntry> _sortedEntries(List<OcrTextBlock> blocks) {
    final entries = blocks
        .map(
          (block) => _BlockEntry(
            text: block.text,
            left: _finite(block.left),
            top: _finite(block.top),
            right: _finite(block.right),
            bottom: _finite(block.bottom),
            pageIndex: block.pageIndex,
          ),
        )
        .toList();
    entries.sort((a, b) {
      final byPage = a.pageIndex.compareTo(b.pageIndex);
      if (byPage != 0) return byPage;
      final byTop = a.top.compareTo(b.top);
      if (byTop != 0) return byTop;
      return a.left.compareTo(b.left);
    });
    return entries;
  }

  static double _finite(double value) => value.isFinite ? value : 0.0;

  String get readingOrderText => _entries
      .map((entry) => entry.text.trim())
      .where((text) => text.isNotEmpty)
      .join('\n');

  /// Текст блока, содержащего [value], вместе с соседями по строке и
  /// ближайшими блоками сверху/снизу.
  String? neighborhoodForValue(String value) {
    final needle = value.trim().toLowerCase();
    if (needle.isEmpty) return null;
    var targetIndex = -1;
    for (var i = 0; i < _entries.length; i++) {
      if (_entries[i].text.toLowerCase().contains(needle)) {
        targetIndex = i;
        break;
      }
    }
    if (targetIndex < 0) return null;
    final target = _entries[targetIndex];
    final selected = <int>{targetIndex};
    for (var i = 0; i < _entries.length; i++) {
      if (i == targetIndex) continue;
      final other = _entries[i];
      if (other.pageIndex != target.pageIndex) continue;
      final overlap =
          math.min(target.bottom, other.bottom) -
          math.max(target.top, other.top);
      final minHeight = math.min(target.height, other.height);
      final verticalOverlap =
          overlap > 0 && (minHeight <= 0 || overlap >= minHeight * 0.4);
      final centerAligned =
          (target.centerY - other.centerY).abs() <=
          math.max(target.height, other.height) * 0.6;
      if (!verticalOverlap && !centerAligned) continue;
      final gap =
          math.max(target.left, other.left) -
          math.min(target.right, other.right);
      if (gap <= math.max(400.0, (target.width + other.width) * 4)) {
        selected.add(i);
      }
    }
    if (targetIndex > 0 &&
        _entries[targetIndex - 1].pageIndex == target.pageIndex) {
      final previous = _entries[targetIndex - 1];
      if ((target.top - previous.bottom).abs() <=
          math.max(80.0, target.height * 4)) {
        selected.add(targetIndex - 1);
      }
    }
    if (targetIndex + 1 < _entries.length &&
        _entries[targetIndex + 1].pageIndex == target.pageIndex) {
      final next = _entries[targetIndex + 1];
      if ((next.top - target.bottom).abs() <=
          math.max(80.0, target.height * 4)) {
        selected.add(targetIndex + 1);
      }
    }
    final sorted = selected.toList()
      ..sort((a, b) {
        final byTop = _entries[a].top.compareTo(_entries[b].top);
        if (byTop != 0) return byTop;
        return _entries[a].left.compareTo(_entries[b].left);
      });
    return sorted
        .map((index) => _entries[index].text.trim())
        .where((text) => text.isNotEmpty)
        .join(' ');
  }
}
