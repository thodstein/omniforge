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
          final charWidth = line.width / text.length;
          final left = line.x + charWidth * start - padding;
          final right = line.x + charWidth * end + padding;
          final top = line.y - padding;
          final bottom = line.y + line.height + padding;
          regions.add(
            PdfRedactionRegion(
              pageIndex: page.pageIndex,
              left: left / page.width,
              top: top / page.height,
              right: right / page.width,
              bottom: bottom / page.height,
              label: match.type.name,
            ).normalized(),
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
}
