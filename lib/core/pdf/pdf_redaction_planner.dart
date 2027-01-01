import '../../engines/pdf/pdf_engine.dart';
import 'pii_detector.dart';

/// Результат планирования редакции по персональным данным.
class PiiRedactionPlan {
  const PiiRedactionPlan({
    required this.regions,
    required this.matches,
    required this.countsByType,
  });

  final List<PdfRedactionRegion> regions;
  final List<PiiMatch> matches;
  final Map<PiiType, int> countsByType;

  int get count => regions.length;
  bool get isEmpty => regions.isEmpty;
}

/// Преобразует найденные в текстовом слое PII в прямоугольники редакции
/// (нормированные координаты 0..1 от левого верхнего угла страницы).
///
/// Область редакции строится консервативно — на всю строку целиком
/// (`line.x … line.x + line.width` плюс отступ), а не на диапазон символов:
/// пропорциональные шрифты не позволяют вычислить границы подстроки по
/// средней ширине символа, и расчёт по индексам мог оставить часть PII
/// невидимой под редакцией. Если в одной строке найдено несколько совпадений,
/// для каждого добавляется консервативная область всей строки (перекрытие
/// областей безопасно и обрабатывается движком редакции идемпотентно).
abstract final class PdfRedactionPlanner {
  static PiiRedactionPlan fromPii(
    PdfStructuredText structured, {
    Set<PiiType>? types,
    double padding = 2,
  }) {
    if (padding < 0) {
      throw ArgumentError.value(padding, 'padding', 'Отрицательный отступ');
    }
    final regions = <PdfRedactionRegion>[];
    final matches = <PiiMatch>[];
    final counts = <PiiType, int>{};
    for (final page in structured.pages) {
      if (page.width <= 0 || page.height <= 0) continue;
      for (final line in page.lines) {
        final text = line.text;
        if (text.isEmpty) continue;
        final found = PiiDetector.detect(text);
        for (final match in found) {
          if (types != null && !types.contains(match.type)) continue;
          final start = match.start.clamp(0, text.length);
          final end = match.end.clamp(0, text.length);
          if (end <= start) continue;
          regions.add(
            _fullLineRegion(
              page: page,
              line: line,
              padding: padding,
              label: match.type.name,
            ),
          );
          matches.add(match);
          counts[match.type] = (counts[match.type] ?? 0) + 1;
        }
      }
    }
    return PiiRedactionPlan(
      regions: List<PdfRedactionRegion>.unmodifiable(regions),
      matches: List<PiiMatch>.unmodifiable(matches),
      countsByType: Map<PiiType, int>.unmodifiable(counts),
    );
  }

  /// Планирует области редакции по произвольным регулярным выражениям
  /// (правило API `rules.custom_regex`). Совпадения помечаются меткой `custom`.
  ///
  /// Как и для PII, каждая совпавшая строка редактируется целиком: границы
  /// символов в пропорциональном шрифте недостоверны, а полная строка
  /// гарантирует отсутствие утечки фрагмента совпадения.
  static PiiRedactionPlan fromCustomPatterns(
    PdfStructuredText structured,
    List<RegExp> patterns, {
    double padding = 2,
  }) {
    if (padding < 0) {
      throw ArgumentError.value(padding, 'padding', 'Отрицательный отступ');
    }
    final regions = <PdfRedactionRegion>[];
    for (final page in structured.pages) {
      if (page.width <= 0 || page.height <= 0) continue;
      for (final line in page.lines) {
        final text = line.text;
        if (text.isEmpty) continue;
        final ranges = <({int start, int end})>[];
        for (final pattern in patterns) {
          for (final match in pattern.allMatches(text)) {
            final start = match.start.clamp(0, text.length);
            final end = match.end.clamp(0, text.length);
            if (end > start) ranges.add((start: start, end: end));
          }
        }
        if (ranges.isEmpty) continue;
        ranges.sort((a, b) {
          final byStart = a.start.compareTo(b.start);
          return byStart != 0 ? byStart : a.end.compareTo(b.end);
        });
        var curEnd = ranges.first.end;
        void addRange() {
          regions.add(
            _fullLineRegion(
              page: page,
              line: line,
              padding: padding,
              label: 'custom',
            ),
          );
        }

        for (var i = 1; i < ranges.length; i++) {
          final next = ranges[i];
          if (next.start <= curEnd) {
            if (next.end > curEnd) curEnd = next.end;
          } else {
            addRange();
            curEnd = next.end;
          }
        }
        addRange();
      }
    }
    return PiiRedactionPlan(
      regions: List<PdfRedactionRegion>.unmodifiable(regions),
      matches: const <PiiMatch>[],
      countsByType: const <PiiType, int>{},
    );
  }

  /// Консервативная область всей строки (с отступом [padding] в точках),
  /// нормированная в 0..1 от левого верхнего угла страницы.
  static PdfRedactionRegion _fullLineRegion({
    required PdfTextPage page,
    required PdfTextLine line,
    required double padding,
    required String label,
  }) {
    final left = line.x - padding;
    final right = line.x + line.width + padding;
    final top = line.y - padding;
    final bottom = line.y + line.height + padding;
    return PdfRedactionRegion(
      pageIndex: page.pageIndex,
      left: left / page.width,
      top: top / page.height,
      right: right / page.width,
      bottom: bottom / page.height,
      label: label,
    ).normalized();
  }
}
