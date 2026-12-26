/// Общие модели результатов OCR (используются движками, экспортом, таблицами и
/// извлечением реквизитов). Координаты — в пикселях исходного изображения,
/// начало координат в левом верхнем углу.
class OcrPoint {
  const OcrPoint(this.x, this.y);

  final double x;
  final double y;

  Map<String, Object?> toJson() => <String, Object?>{'x': x, 'y': y};
}

/// Распознанный текстовый блок (строка/фрагмент) с ограничивающим прямоугольником.
class OcrTextBlock {
  const OcrTextBlock({
    required this.text,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
    this.score = 0,
    this.pageIndex = 0,
    this.polygon,
  });

  final String text;
  final double left;
  final double top;
  final double right;
  final double bottom;
  final double score;
  final int pageIndex;
  final List<OcrPoint>? polygon;

  double get width => (right - left).abs();
  double get height => (bottom - top).abs();
  double get centerX => (left + right) / 2;
  double get centerY => (top + bottom) / 2;

  OcrTextBlock copyWith({int? pageIndex, String? text}) => OcrTextBlock(
    text: text ?? this.text,
    left: left,
    top: top,
    right: right,
    bottom: bottom,
    score: score,
    pageIndex: pageIndex ?? this.pageIndex,
    polygon: polygon,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'text': text,
    'score': score,
    'left': left,
    'top': top,
    'right': right,
    'bottom': bottom,
    'pageIndex': pageIndex,
    if (polygon != null) 'polygon': polygon!.map((p) => p.toJson()).toList(),
  };
}

/// Результат OCR одной страницы/изображения.
class OcrPageResult {
  const OcrPageResult({
    required this.width,
    required this.height,
    required this.blocks,
    this.pageIndex = 0,
    this.durationMs = 0,
  });

  final int width;
  final int height;
  final List<OcrTextBlock> blocks;
  final int pageIndex;
  final int durationMs;

  /// Простой текст страницы: блоки сверху вниз, затем слева направо.
  String get text {
    final sorted = List<OcrTextBlock>.of(blocks)
      ..sort((a, b) {
        final delta = a.top - b.top;
        if (delta.abs() > 2) return delta < 0 ? -1 : 1;
        return a.left.compareTo(b.left);
      });
    return sorted.map((block) => block.text).join('\n');
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'width': width,
    'height': height,
    'pageIndex': pageIndex,
    'durationMs': durationMs,
    'blocks': blocks.map((block) => block.toJson()).toList(),
  };
}

/// Результат OCR многостраничного документа.
class OcrDocumentResult {
  const OcrDocumentResult({
    required this.pages,
    required this.engineId,
    required this.language,
  });

  final List<OcrPageResult> pages;
  final String engineId;
  final String language;

  String get text => pages.map((page) => page.text).join('\n\f\n');

  int get blockCount =>
      pages.fold<int>(0, (sum, page) => sum + page.blocks.length);
}
