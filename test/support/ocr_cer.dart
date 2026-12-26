/// Поддержка тестов OCR: CER (character error rate) и читаемый diff.
///
/// Чистый Dart без зависимостей: сравнение по рунам Unicode, расстояние
/// Левенштейна, `CER = (S + D + I) / N`, где `N` — длина эталона в рунах.
library;

/// Тип редакционного исправления.
enum CerEditType { substitution, deletion, insertion }

/// Одно исправление при выравнивании эталона и распознанного текста.
class CerEdit {
  const CerEdit({
    required this.type,
    required this.position,
    this.expected,
    this.actual,
  });

  final CerEditType type;

  /// Позиция в нормализованном эталоне (в рунах).
  final int position;

  /// Символ эталона (для замены/пропуска).
  final String? expected;

  /// Символ гипотезы (для замены/вставки).
  final String? actual;

  String describe() {
    switch (type) {
      case CerEditType.substitution:
        return 'замена «${expected ?? ''}»→«${actual ?? ''}» @$position';
      case CerEditType.deletion:
        return 'пропуск «${expected ?? ''}» @$position';
      case CerEditType.insertion:
        return 'вставка «${actual ?? ''}» @$position';
    }
  }

  @override
  String toString() => describe();
}

/// Числовой результат сравнения (CER).
class CerResult {
  const CerResult({
    required this.referenceLength,
    required this.substitutions,
    required this.deletions,
    required this.insertions,
  });

  /// Длина эталона в рунах (`N`).
  final int referenceLength;
  final int substitutions;
  final int deletions;
  final int insertions;

  /// Суммарное расстояние редактирования `S + D + I`.
  int get distance => substitutions + deletions + insertions;

  /// `CER = (S + D + I) / N` (0 для пустого эталона и пустой гипотезы).
  double get cer {
    if (referenceLength == 0) {
      return distance == 0 ? 0 : 1;
    }
    return distance / referenceLength;
  }

  @override
  String toString() =>
      'CER=${cer.toStringAsFixed(4)} (S=$substitutions, D=$deletions, '
      'I=$insertions, N=$referenceLength)';
}

/// Полное сравнение эталона и гипотезы: метрика, правки и читаемый diff.
class CerComparison {
  const CerComparison({
    required this.reference,
    required this.hypothesis,
    required this.result,
    required this.edits,
  });

  final String reference;
  final String hypothesis;
  final CerResult result;
  final List<CerEdit> edits;

  /// Текстовое описание: метрика и первые [maxEdits] расхождений.
  String describe({int maxEdits = 20}) {
    final buffer = StringBuffer()
      ..writeln(
        '${result.toString()} [${reference.length}→${hypothesis.length} симв.]',
      );
    if (edits.isEmpty) {
      buffer.writeln('Расхождений нет.');
      return buffer.toString();
    }
    final shown = edits.take(maxEdits).toList(growable: false);
    for (final edit in shown) {
      buffer.writeln('  - ${edit.describe()}');
    }
    if (edits.length > shown.length) {
      buffer.writeln('  … ещё ${edits.length - shown.length} расхождений');
    }
    return buffer.toString();
  }

  @override
  String toString() => '${result.toString()} (${edits.length} правок)';
}

/// Нормализация текста перед сравнением CER.
///
/// По умолчанию: нижний регистр, `ё→е`, схлопывание любых пробельных
/// последовательностей (включая переводы строк) в один пробел и обрезка краёв.
/// При [stripPunctuation] удаляются все символы, кроме букв, цифр и пробелов.
String normalizeOcrTextForCer(
  String text, {
  bool lowercase = true,
  bool yoToE = true,
  bool collapseWhitespace = true,
  bool stripPunctuation = false,
  bool trim = true,
}) {
  var result = text;
  if (yoToE) {
    result = result.replaceAll('Ё', 'Е').replaceAll('ё', 'е');
  }
  if (lowercase) {
    result = result.toLowerCase();
  }
  if (stripPunctuation) {
    final buffer = StringBuffer();
    for (final rune in result.runes) {
      final isSpace =
          rune == 0x20 || rune == 0x0A || rune == 0x0D || rune == 0x09;
      final isDigit = rune >= 0x30 && rune <= 0x39;
      final isLatin =
          (rune >= 0x41 && rune <= 0x5A) ||
          (rune >= 0x61 && rune <= 0x7A) ||
          (rune >= 0xC0 && rune <= 0x24F && rune != 0xD7 && rune != 0xF7);
      final isCyrillic = rune >= 0x0400 && rune <= 0x04FF;
      if (isSpace || isDigit || isLatin || isCyrillic) {
        buffer.writeCharCode(rune);
      }
    }
    result = buffer.toString();
  }
  if (collapseWhitespace) {
    result = result.replaceAll(RegExp(r'\s+'), ' ');
  }
  if (trim) {
    result = result.trim();
  }
  return result;
}

/// Сравнивает эталон [reference] и распознанный [hypothesis] по CER.
CerComparison compareOcrTexts(
  String reference,
  String hypothesis, {
  bool normalize = true,
  bool stripPunctuation = false,
  bool lowercase = true,
  bool yoToE = true,
  bool collapseWhitespace = true,
}) {
  final ref = normalize
      ? normalizeOcrTextForCer(
          reference,
          stripPunctuation: stripPunctuation,
          lowercase: lowercase,
          yoToE: yoToE,
          collapseWhitespace: collapseWhitespace,
        )
      : reference;
  final hyp = normalize
      ? normalizeOcrTextForCer(
          hypothesis,
          stripPunctuation: stripPunctuation,
          lowercase: lowercase,
          yoToE: yoToE,
          collapseWhitespace: collapseWhitespace,
        )
      : hypothesis;
  final refRunes = ref.runes.toList(growable: false);
  final hypRunes = hyp.runes.toList(growable: false);
  final rows = refRunes.length + 1;
  final cols = hypRunes.length + 1;
  final dp = List<List<int>>.generate(rows, (_) => List<int>.filled(cols, 0));
  for (var i = 0; i < rows; i++) {
    dp[i][0] = i;
  }
  for (var j = 0; j < cols; j++) {
    dp[0][j] = j;
  }
  for (var i = 1; i < rows; i++) {
    for (var j = 1; j < cols; j++) {
      final cost = refRunes[i - 1] == hypRunes[j - 1] ? 0 : 1;
      final substitution = dp[i - 1][j - 1] + cost;
      final deletion = dp[i - 1][j] + 1;
      final insertion = dp[i][j - 1] + 1;
      var best = substitution;
      if (deletion < best) best = deletion;
      if (insertion < best) best = insertion;
      dp[i][j] = best;
    }
  }
  final editsReversed = <CerEdit>[];
  var i = refRunes.length;
  var j = hypRunes.length;
  while (i > 0 || j > 0) {
    if (i > 0 &&
        j > 0 &&
        refRunes[i - 1] == hypRunes[j - 1] &&
        dp[i][j] == dp[i - 1][j - 1]) {
      i--;
      j--;
      continue;
    }
    if (i > 0 && j > 0 && dp[i][j] == dp[i - 1][j - 1] + 1) {
      editsReversed.add(
        CerEdit(
          type: CerEditType.substitution,
          position: i - 1,
          expected: String.fromCharCode(refRunes[i - 1]),
          actual: String.fromCharCode(hypRunes[j - 1]),
        ),
      );
      i--;
      j--;
      continue;
    }
    if (i > 0 && dp[i][j] == dp[i - 1][j] + 1) {
      editsReversed.add(
        CerEdit(
          type: CerEditType.deletion,
          position: i - 1,
          expected: String.fromCharCode(refRunes[i - 1]),
        ),
      );
      i--;
      continue;
    }
    editsReversed.add(
      CerEdit(
        type: CerEditType.insertion,
        position: i,
        actual: String.fromCharCode(hypRunes[j - 1]),
      ),
    );
    j--;
  }
  final edits = editsReversed.reversed.toList(growable: false);
  var substitutions = 0;
  var deletions = 0;
  var insertions = 0;
  for (final edit in edits) {
    switch (edit.type) {
      case CerEditType.substitution:
        substitutions++;
      case CerEditType.deletion:
        deletions++;
      case CerEditType.insertion:
        insertions++;
    }
  }
  return CerComparison(
    reference: ref,
    hypothesis: hyp,
    result: CerResult(
      referenceLength: refRunes.length,
      substitutions: substitutions,
      deletions: deletions,
      insertions: insertions,
    ),
    edits: edits,
  );
}
