import 'tool_catalog.dart';

/// Нормализует строку поиска инструментов: нижний регистр, `ё` → `е`.
///
/// Русские пользователи часто набирают `е` вместо `ё` (и наоборот), поэтому
/// обе буквы считаются эквивалентными при поиске по каталогу.
String normalizeToolSearchText(String input) =>
    input.toLowerCase().replaceAll('ё', 'е');

/// Разбивает запрос на нормализованные токены (без пустых).
List<String> toolSearchTokens(String query) =>
    normalizeToolSearchText(query)
        .trim()
        .split(RegExp(r'\s+'))
        .where((token) => token.isNotEmpty)
        .toList(growable: false);

/// Оценка совпадения инструмента с запросом; `-1` — инструмент не подходит.
///
/// Совпадения в названии весят больше, чем в описании и ключевых словах;
/// дополнительный вес получает название, начинающееся с токена, и полное
/// совпадение запроса с названием.
int scoreToolMatch({
  required ToolEntry tool,
  required List<String> tokens,
  required String title,
  required String description,
}) {
  if (tokens.isEmpty) return 0;
  final normalizedTitle = normalizeToolSearchText(title);
  final normalizedDescription = normalizeToolSearchText(description);
  final normalizedKeywords = normalizeToolSearchText(tool.keywords.join(' '));
  var score = 0;
  for (final token in tokens) {
    final inTitle = normalizedTitle.contains(token);
    final inDescription = normalizedDescription.contains(token);
    final inKeywords = normalizedKeywords.contains(token);
    if (!inTitle && !inDescription && !inKeywords) return -1;
    if (inTitle) {
      score += 10;
      if (normalizedTitle.startsWith(token)) score += 6;
    }
    if (inDescription) score += 3;
    if (inKeywords) score += 2;
  }
  final wholeQuery = tokens.join(' ');
  if (normalizedTitle.contains(wholeQuery)) score += 8;
  return score;
}

/// Фильтрует и сортирует инструменты по запросу, категории и подборке.
///
/// При пустом запросе сохраняется исходный порядок каталога. При непустом —
/// результаты сортируются по убыванию [scoreToolMatch] (устойчиво: при равных
/// оценках сохраняется порядок каталога).
List<ToolEntry> filterToolEntries({
  required Iterable<ToolEntry> entries,
  String query = '',
  ToolCategory? category,
  Set<String>? allowedIds,
  required String Function(ToolEntry tool) titleOf,
  required String Function(ToolEntry tool) descriptionOf,
}) {
  final tokens = toolSearchTokens(query);
  final scored = <({ToolEntry tool, int index, int score})>[];
  var index = 0;
  for (final tool in entries) {
    final currentIndex = index++;
    if (category != null && tool.category != category) continue;
    if (allowedIds != null && !allowedIds.contains(tool.id)) continue;
    final score = scoreToolMatch(
      tool: tool,
      tokens: tokens,
      title: titleOf(tool),
      description: descriptionOf(tool),
    );
    if (score < 0) continue;
    scored.add((tool: tool, index: currentIndex, score: score));
  }
  if (tokens.isNotEmpty) {
    scored.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      return a.index.compareTo(b.index);
    });
  }
  return <ToolEntry>[for (final item in scored) item.tool];
}
