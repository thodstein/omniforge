/// Нормализация русского текста для полнотекстового индекса FTS5.
///
/// SQLite FTS5 в поставке OmniForge не содержит русского стеммера, поэтому
/// нормализация выполняется в Dart: нижний регистр, замена `ё` на `е`,
/// пунктуация и служебные символы заменяются пробелами, пробелы схлопываются.
/// Тот же нормализатор применяется к поисковому запросу, чтобы индекс и запрос
/// были согласованы.
abstract final class RuTextNormalizer {
  /// Последовательность символов, не являющихся буквами или цифрами Unicode.
  static final RegExp _nonTokenRun = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

  /// Токены запроса: только буквы и цифры Unicode.
  static final RegExp _tokenPattern = RegExp(r'[\p{L}\p{N}]+', unicode: true);

  /// Операторы FTS5 (распознаются в верхнем регистре) — не являются термами.
  static const Set<String> _ftsOperators = <String>{'OR', 'AND', 'NOT', 'NEAR'};

  /// Нормализует текст для записи в поисковый индекс.
  static String normalizeIndex(String text) {
    if (text.isEmpty) return '';
    final lowered = text.toLowerCase().replaceAll('ё', 'е');
    return lowered.replaceAll(_nonTokenRun, ' ').trim();
  }

  /// Нормализует поисковый запрос (те же правила, что и для индекса).
  static String normalizeQuery(String query) => normalizeIndex(query);

  /// Строит безопасную строку для `ocr_fts MATCH` из пользовательского запроса.
  ///
  /// Запрос разбивается на токены `[\p{L}\p{N}]+`; каждый токен очищается от
  /// спецсимволов FTS5 (`"`, `*`, `-`, `:`, `^`, скобки), приводится к нижнему
  /// регистру с заменой `ё → е` и превращается в префиксный терм `"токен"*`.
  /// Операторы верхнего регистра (`OR`, `AND`, `NOT`, `NEAR`) игнорируются как
  /// синтаксис; обычные слова `or`, `and`, `not`, `near` остаются термами.
  /// Термы объединяются через `AND`. Если термов нет, возвращается `null` —
  /// `MATCH` выполнять не нужно.
  static String? buildFtsMatchQuery(String query) {
    if (query.isEmpty) return null;
    final tokens = <String>[];
    final seen = <String>{};
    for (final match in _tokenPattern.allMatches(query)) {
      final raw = match.group(0)!;
      if (_ftsOperators.contains(raw)) continue;
      final normalized = normalizeQuery(raw);
      if (normalized.isEmpty) continue;
      if (seen.add(normalized)) {
        tokens.add(normalized);
      }
    }
    if (tokens.isEmpty) return null;
    return tokens.map((token) => '"$token"*').join(' AND ');
  }
}
