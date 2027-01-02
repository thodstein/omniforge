import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Вид аннотации в «скриншот-студии» (скриншоты, разметка, приватность).
enum ImageAnnotationKind {
  rectangle,
  ellipse,
  arrow,
  line,
  highlight,
  text,
  blur,
  pixelate;

  static ImageAnnotationKind parse(String? raw) {
    final value = (raw ?? '').trim().toLowerCase();
    for (final kind in values) {
      if (kind.name == value) return kind;
    }
    return ImageAnnotationKind.rectangle;
  }
}

/// Аннотация к изображению в пиксельных координатах исходника.
///
/// Координаты `(x0, y0)`–`(x1, y1)` задают ограничивающий прямоугольник
/// (для стрелки/линии — начало и конец). Для текста `(x0, y0)` — левый
/// верхний угол блока. Цвет хранится как ARGB (`0xAARRGGBB`).
class ImageAnnotation {
  const ImageAnnotation({
    required this.id,
    required this.kind,
    required this.x0,
    required this.y0,
    required this.x1,
    required this.y1,
    this.colorArgb = 0xFFE53935,
    this.strokeWidth = 3,
    this.text = '',
    this.fontSize = 20,
    this.pixelSize = 12,
    this.blurSigma = 8,
  });

  final String id;
  final ImageAnnotationKind kind;
  final double x0;
  final double y0;
  final double x1;
  final double y1;
  final int colorArgb;
  final double strokeWidth;
  final String text;
  final double fontSize;
  final int pixelSize;
  final double blurSigma;

  double get left => math.min(x0, x1);
  double get top => math.min(y0, y1);
  double get right => math.max(x0, x1);
  double get bottom => math.max(y0, y1);
  double get width => (x1 - x0).abs();
  double get height => (y1 - y0).abs();

  /// Прямоугольник вырожден / не попадает в изображение [imageWidth]×[imageHeight].
  bool isDegenerateFor(int imageWidth, int imageHeight) {
    if (imageWidth <= 0 || imageHeight <= 0) return true;
    if (right <= 0 || bottom <= 0) return true;
    if (left >= imageWidth || top >= imageHeight) return true;
    switch (kind) {
      case ImageAnnotationKind.rectangle:
      case ImageAnnotationKind.ellipse:
      case ImageAnnotationKind.highlight:
      case ImageAnnotationKind.blur:
      case ImageAnnotationKind.pixelate:
        return width < 1 || height < 1;
      case ImageAnnotationKind.arrow:
      case ImageAnnotationKind.line:
        return width < 1 && height < 1;
      case ImageAnnotationKind.text:
        return text.trim().isEmpty;
    }
  }

  /// Аннотация, обрезанная по границам изображения.
  ImageAnnotation clampedTo(int imageWidth, int imageHeight) {
    final maxX = imageWidth <= 0 ? 0.0 : imageWidth.toDouble();
    final maxY = imageHeight <= 0 ? 0.0 : imageHeight.toDouble();
    return copyWith(
      x0: x0.clamp(0.0, maxX).toDouble(),
      y0: y0.clamp(0.0, maxY).toDouble(),
      x1: x1.clamp(0.0, maxX).toDouble(),
      y1: y1.clamp(0.0, maxY).toDouble(),
    );
  }

  ImageAnnotation copyWith({
    String? id,
    ImageAnnotationKind? kind,
    double? x0,
    double? y0,
    double? x1,
    double? y1,
    int? colorArgb,
    double? strokeWidth,
    String? text,
    double? fontSize,
    int? pixelSize,
    double? blurSigma,
  }) {
    return ImageAnnotation(
      id: id ?? this.id,
      kind: kind ?? this.kind,
      x0: x0 ?? this.x0,
      y0: y0 ?? this.y0,
      x1: x1 ?? this.x1,
      y1: y1 ?? this.y1,
      colorArgb: colorArgb ?? this.colorArgb,
      strokeWidth: strokeWidth ?? this.strokeWidth,
      text: text ?? this.text,
      fontSize: fontSize ?? this.fontSize,
      pixelSize: pixelSize ?? this.pixelSize,
      blurSigma: blurSigma ?? this.blurSigma,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'kind': kind.name,
    'x0': x0,
    'y0': y0,
    'x1': x1,
    'y1': y1,
    'color': colorArgb,
    'strokeWidth': strokeWidth,
    'text': text,
    'fontSize': fontSize,
    'pixelSize': pixelSize,
    'blurSigma': blurSigma,
  };

  static ImageAnnotation? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = '${raw['id'] ?? ''}'.trim();
    if (id.isEmpty) return null;
    double number(Object? value, double fallback) {
      if (value is num) return value.toDouble();
      return fallback;
    }

    return ImageAnnotation(
      id: id,
      kind: ImageAnnotationKind.parse('${raw['kind']}'),
      x0: number(raw['x0'], 0),
      y0: number(raw['y0'], 0),
      x1: number(raw['x1'], 0),
      y1: number(raw['y1'], 0),
      colorArgb: raw['color'] is int ? raw['color']! as int : 0xFFE53935,
      strokeWidth: number(raw['strokeWidth'], 3).clamp(1, 64).toDouble(),
      text: '${raw['text'] ?? ''}',
      fontSize: number(raw['fontSize'], 20).clamp(6, 256).toDouble(),
      pixelSize:
          (raw['pixelSize'] is num ? (raw['pixelSize']! as num).round() : 12)
              .clamp(2, 128),
      blurSigma: number(raw['blurSigma'], 8).clamp(0.5, 64).toDouble(),
    );
  }
}

/// Состояние редактора аннотаций (undo/redo, выделение, сериализация).
///
/// Не зависит от Flutter и UI: используется экраном и тестами.
class ImageAnnotationEditor {
  ImageAnnotationEditor({List<ImageAnnotation> initial = const []})
    : _annotations = List<ImageAnnotation>.from(initial);

  final List<ImageAnnotation> _annotations;
  final List<List<ImageAnnotation>> _undoStack = <List<ImageAnnotation>>[];
  final List<List<ImageAnnotation>> _redoStack = <List<ImageAnnotation>>[];
  String? _selectedId;

  static const int maxAnnotations = 200;
  static const int maxUndo = 50;

  List<ImageAnnotation> get annotations =>
      List<ImageAnnotation>.unmodifiable(_annotations);
  String? get selectedId => _selectedId;
  bool get canUndo => _undoStack.isNotEmpty;
  bool get canRedo => _redoStack.isNotEmpty;

  ImageAnnotation? get selected {
    final id = _selectedId;
    if (id == null) return null;
    for (final item in _annotations) {
      if (item.id == id) return item;
    }
    return null;
  }

  void select(String? id) {
    _selectedId = id;
  }

  void _pushUndo() {
    _undoStack.add(List<ImageAnnotation>.from(_annotations));
    if (_undoStack.length > maxUndo) {
      _undoStack.removeAt(0);
    }
    _redoStack.clear();
  }

  /// Добавляет аннотацию; возвращает `false`, если превышен лимит.
  bool add(ImageAnnotation annotation) {
    if (_annotations.length >= maxAnnotations) return false;
    _pushUndo();
    _annotations.add(annotation);
    _selectedId = annotation.id;
    return true;
  }

  /// Заменяет аннотацию с тем же id; возвращает `false`, если не найдена.
  bool update(ImageAnnotation annotation) {
    final index = _annotations.indexWhere((item) => item.id == annotation.id);
    if (index < 0) return false;
    _pushUndo();
    _annotations[index] = annotation;
    return true;
  }

  bool remove(String id) {
    final index = _annotations.indexWhere((item) => item.id == id);
    if (index < 0) return false;
    _pushUndo();
    _annotations.removeAt(index);
    if (_selectedId == id) _selectedId = null;
    return true;
  }

  bool clear() {
    if (_annotations.isEmpty) return false;
    _pushUndo();
    _annotations.clear();
    _selectedId = null;
    return true;
  }

  bool undo() {
    if (_undoStack.isEmpty) return false;
    _redoStack.add(List<ImageAnnotation>.from(_annotations));
    final previous = _undoStack.removeLast();
    _annotations
      ..clear()
      ..addAll(previous);
    if (_selectedId != null &&
        !_annotations.any((item) => item.id == _selectedId)) {
      _selectedId = null;
    }
    return true;
  }

  bool redo() {
    if (_redoStack.isEmpty) return false;
    _undoStack.add(List<ImageAnnotation>.from(_annotations));
    final next = _redoStack.removeLast();
    _annotations
      ..clear()
      ..addAll(next);
    return true;
  }

  String toJson() => jsonEncode(<String, Object?>{
    'format': 1,
    'annotations': _annotations.map((item) => item.toJson()).toList(),
  });

  static List<ImageAnnotation> parseJson(String raw, {int maxItems = 200}) {
    final decoded = jsonDecode(raw);
    final list = decoded is Map ? decoded['annotations'] : decoded;
    if (list is! List) return const <ImageAnnotation>[];
    final result = <ImageAnnotation>[];
    for (final item in list) {
      if (result.length >= maxItems) break;
      final parsed = ImageAnnotation.fromJson(item);
      if (parsed != null) result.add(parsed);
    }
    return result;
  }
}

/// Растеризация аннотаций в изображение (чистый Dart, без Flutter).
///
/// Текст рендерится встроенным растровым шрифтом только для ASCII/латиницы;
/// кириллица и произвольные шрифты отрисовываются UI-слоем (Flutter Canvas)
/// при экспорте из «скриншот-студии». Геометрия, приватность (blur/pixelate)
/// и кроп доступны и здесь — для заданий и тестов.
abstract final class ImageAnnotations {
  /// Применяет только пиксельные эффекты приватности (`blur`/`pixelate`) и
  /// геометрические фигуры/текст (ASCII) к изображению.
  static img.Image renderOnImage(
    img.Image source,
    List<ImageAnnotation> annotations,
  ) {
    final target = source.clone();
    for (final annotation in annotations) {
      if (annotation.isDegenerateFor(target.width, target.height)) continue;
      final item = annotation.clampedTo(target.width, target.height);
      switch (item.kind) {
        case ImageAnnotationKind.rectangle:
          _strokeRect(target, item);
        case ImageAnnotationKind.ellipse:
          _strokeEllipse(target, item);
        case ImageAnnotationKind.line:
          _drawLine(
            target,
            item.x0.round(),
            item.y0.round(),
            item.x1.round(),
            item.y1.round(),
            item.colorArgb,
            math.max(1, item.strokeWidth.round()),
          );
        case ImageAnnotationKind.arrow:
          _drawArrow(target, item);
        case ImageAnnotationKind.highlight:
          _fillRect(target, item, _withAlpha(item.colorArgb, 80));
          _strokeRect(target, item);
        case ImageAnnotationKind.blur:
          _applyRegion(
            target,
            item,
            (region) => _blurRegion(region, item.blurSigma),
          );
        case ImageAnnotationKind.pixelate:
          _applyRegion(
            target,
            item,
            (region) => _pixelateRegion(region, item.pixelSize),
          );
        case ImageAnnotationKind.text:
          _drawAsciiText(target, item);
      }
    }
    return target;
  }

  /// Кодирует PNG после применения [annotations].
  static Uint8List renderPng(
    Uint8List encodedImage,
    List<ImageAnnotation> annotations,
  ) {
    final decoded = img.decodeImage(encodedImage);
    if (decoded == null) {
      throw const FormatException('Не удалось декодировать изображение.');
    }
    final result = renderOnImage(decoded, annotations);
    return Uint8List.fromList(img.encodePng(result));
  }

  /// Обрезает изображение по пиксельному прямоугольнику (с ограничением).
  static img.Image crop(
    img.Image source,
    int left,
    int top,
    int width,
    int height,
  ) {
    if (width < 1 || height < 1) {
      throw ArgumentError('Ширина и высота обрезки должны быть больше нуля.');
    }
    final x = left.clamp(0, math.max(0, source.width - 1)).toInt();
    final y = top.clamp(0, math.max(0, source.height - 1)).toInt();
    final w = width.clamp(1, source.width - x).toInt();
    final h = height.clamp(1, source.height - y).toInt();
    return img.copyCrop(source, x: x, y: y, width: w, height: h);
  }

  static int _withAlpha(int argb, int alpha) =>
      ((alpha & 0xFF) << 24) | (argb & 0xFFFFFF);

  static void _setPixelSafe(
    img.Image image,
    int x,
    int y,
    int argb, {
    int alpha = 255,
  }) {
    if (x < 0 || y < 0 || x >= image.width || y >= image.height) return;
    final a = (((argb >> 24) & 0xFF) * alpha ~/ 255).clamp(0, 255);
    final r = (argb >> 16) & 0xFF;
    final g = (argb >> 8) & 0xFF;
    final b = argb & 0xFF;
    if (a >= 255) {
      image.setPixelRgb(x, y, r, g, b);
      return;
    }
    if (a <= 0) return;
    final existing = image.getPixel(x, y);
    final nr = (r * a + existing.r * (255 - a)) ~/ 255;
    final ng = (g * a + existing.g * (255 - a)) ~/ 255;
    final nb = (b * a + existing.b * (255 - a)) ~/ 255;
    image.setPixelRgb(x, y, nr, ng, nb);
  }

  static void _strokeRect(img.Image image, ImageAnnotation item) {
    final left = item.left.round();
    final top = item.top.round();
    final right = item.right.round();
    final bottom = item.bottom.round();
    final thickness = math.max(1, item.strokeWidth.round());
    for (var t = 0; t < thickness; t++) {
      for (var x = left; x <= right; x++) {
        _setPixelSafe(image, x, top + t, item.colorArgb);
        _setPixelSafe(image, x, bottom - t, item.colorArgb);
      }
      for (var y = top; y <= bottom; y++) {
        _setPixelSafe(image, left + t, y, item.colorArgb);
        _setPixelSafe(image, right - t, y, item.colorArgb);
      }
    }
  }

  static void _fillRect(img.Image image, ImageAnnotation item, int argb) {
    final left = item.left.round().clamp(0, image.width).toInt();
    final top = item.top.round().clamp(0, image.height).toInt();
    final right = item.right.round().clamp(0, image.width).toInt();
    final bottom = item.bottom.round().clamp(0, image.height).toInt();
    for (var y = top; y < bottom; y++) {
      for (var x = left; x < right; x++) {
        _setPixelSafe(image, x, y, argb);
      }
    }
  }

  static void _strokeEllipse(img.Image image, ImageAnnotation item) {
    final left = item.left.round();
    final top = item.top.round();
    final right = item.right.round();
    final bottom = item.bottom.round();
    final cx = (left + right) / 2;
    final cy = (top + bottom) / 2;
    final rx = math.max(1.0, (right - left) / 2);
    final ry = math.max(1.0, (bottom - top) / 2);
    final steps = math.max(32, (math.max(rx, ry) * 6).round());
    final thickness = math.max(1, item.strokeWidth.round());
    for (var i = 0; i < steps; i++) {
      final angle = 2 * math.pi * i / steps;
      final x = (cx + rx * math.cos(angle)).round();
      final y = (cy + ry * math.sin(angle)).round();
      for (var dx = -thickness ~/ 2; dx <= thickness ~/ 2; dx++) {
        for (var dy = -thickness ~/ 2; dy <= thickness ~/ 2; dy++) {
          _setPixelSafe(image, x + dx, y + dy, item.colorArgb);
        }
      }
    }
  }

  static void _drawLine(
    img.Image image,
    int x0,
    int y0,
    int x1,
    int y1,
    int argb,
    int thickness,
  ) {
    final dx = (x1 - x0).abs();
    final dy = (y1 - y0).abs();
    final steps = math.max(dx, dy);
    if (steps == 0) {
      _setPixelSafe(image, x0, y0, argb);
      return;
    }
    for (var i = 0; i <= steps; i++) {
      final t = i / steps;
      final x = (x0 + (x1 - x0) * t).round();
      final y = (y0 + (y1 - y0) * t).round();
      final half = thickness ~/ 2;
      for (var ox = -half; ox <= half; ox++) {
        for (var oy = -half; oy <= half; oy++) {
          _setPixelSafe(image, x + ox, y + oy, argb);
        }
      }
    }
  }

  static void _drawArrow(img.Image image, ImageAnnotation item) {
    final thickness = math.max(1, item.strokeWidth.round());
    final x0 = item.x0.round();
    final y0 = item.y0.round();
    final x1 = item.x1.round();
    final y1 = item.y1.round();
    _drawLine(image, x0, y0, x1, y1, item.colorArgb, thickness);
    final angle = math.atan2((y1 - y0).toDouble(), (x1 - x0).toDouble());
    final headLength = math.max(10.0, item.strokeWidth * 4);
    for (final spread in <double>[math.pi * 0.82, -math.pi * 0.82]) {
      final hx = (x1 + headLength * math.cos(angle + spread)).round();
      final hy = (y1 + headLength * math.sin(angle + spread)).round();
      _drawLine(image, x1, y1, hx, hy, item.colorArgb, thickness);
    }
  }

  static void _drawAsciiText(img.Image image, ImageAnnotation item) {
    final text = item.text.trim();
    if (text.isEmpty) return;
    final asciiOnly = text.codeUnits.every((code) => code >= 32 && code < 127);
    if (!asciiOnly) return;
    final font = item.fontSize >= 32
        ? img.arial48
        : (item.fontSize >= 18 ? img.arial24 : img.arial14);
    final x = item.left.round();
    final y = item.top.round();
    img.drawString(
      image,
      text,
      font: font,
      x: x,
      y: y,
      color: img.ColorRgba8(
        (item.colorArgb >> 16) & 0xFF,
        (item.colorArgb >> 8) & 0xFF,
        item.colorArgb & 0xFF,
        255,
      ),
    );
  }

  static void _applyRegion(
    img.Image image,
    ImageAnnotation item,
    img.Image Function(img.Image region) effect,
  ) {
    final left = item.left.round().clamp(0, image.width).toInt();
    final top = item.top.round().clamp(0, image.height).toInt();
    final right = item.right.round().clamp(0, image.width).toInt();
    final bottom = item.bottom.round().clamp(0, image.height).toInt();
    final width = right - left;
    final height = bottom - top;
    if (width < 1 || height < 1) return;
    final region = img.copyCrop(
      image,
      x: left,
      y: top,
      width: width,
      height: height,
    );
    final processed = effect(region);
    img.compositeImage(image, processed, dstX: left, dstY: top);
  }

  static img.Image _blurRegion(img.Image region, double sigma) {
    final radius = math.max(1, sigma.ceil());
    // Быстрый box-blur с проходом по горизонтали и вертикали.
    var current = region.clone();
    for (var pass = 0; pass < 2; pass++) {
      current = _boxBlur(current, radius);
    }
    return current;
  }

  static img.Image _boxBlur(img.Image source, int radius) {
    final width = source.width;
    final height = source.height;
    final result = img.Image(width: width, height: height, numChannels: 3);
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        var r = 0, g = 0, b = 0, count = 0;
        for (var dy = -radius; dy <= radius; dy++) {
          final yy = y + dy;
          if (yy < 0 || yy >= height) continue;
          for (var dx = -radius; dx <= radius; dx++) {
            final xx = x + dx;
            if (xx < 0 || xx >= width) continue;
            final pixel = source.getPixel(xx, yy);
            r += pixel.r.toInt();
            g += pixel.g.toInt();
            b += pixel.b.toInt();
            count++;
          }
        }
        result.setPixelRgb(x, y, r ~/ count, g ~/ count, b ~/ count);
      }
    }
    return result;
  }

  static img.Image _pixelateRegion(img.Image region, int blockSize) {
    final size = blockSize.clamp(2, 128);
    final result = region.clone();
    for (var by = 0; by < region.height; by += size) {
      for (var bx = 0; bx < region.width; bx += size) {
        final maxX = math.min(bx + size, region.width);
        final maxY = math.min(by + size, region.height);
        var r = 0, g = 0, b = 0, count = 0;
        for (var y = by; y < maxY; y++) {
          for (var x = bx; x < maxX; x++) {
            final pixel = region.getPixel(x, y);
            r += pixel.r.toInt();
            g += pixel.g.toInt();
            b += pixel.b.toInt();
            count++;
          }
        }
        final ar = r ~/ count;
        final ag = g ~/ count;
        final ab = b ~/ count;
        for (var y = by; y < maxY; y++) {
          for (var x = bx; x < maxX; x++) {
            result.setPixelRgb(x, y, ar, ag, ab);
          }
        }
      }
    }
    return result;
  }
}
