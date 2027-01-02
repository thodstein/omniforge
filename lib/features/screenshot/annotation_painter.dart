import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/image/image_annotations.dart';
import '../../core/theme/app_theme.dart';

/// Рисует аннотацию на [Canvas] в масштабе [scale] (1.0 — пиксели исходника).
///
/// Используется и для предпросмотра в экране, и для экспорта в PNG: так
/// векторные фигуры и текст (включая кириллицу) выглядят одинаково.
/// Пиксельные эффекты (`blur`/`pixelate`) предварительно применяются к
/// исходному растру через [ImageAnnotations]; здесь рисуется только рамка.
void paintImageAnnotation(
  Canvas canvas,
  ImageAnnotation annotation,
  double scale,
) {
  final paint = Paint()
    ..color = Color(annotation.colorArgb)
    ..strokeWidth = math.max(1.0, annotation.strokeWidth * scale)
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  final rect = Rect.fromLTRB(
    annotation.left * scale,
    annotation.top * scale,
    annotation.right * scale,
    annotation.bottom * scale,
  );
  switch (annotation.kind) {
    case ImageAnnotationKind.rectangle:
      canvas.drawRect(rect, paint);
    case ImageAnnotationKind.ellipse:
      canvas.drawOval(rect, paint);
    case ImageAnnotationKind.highlight:
      final fill = Paint()
        ..color = Color(annotation.colorArgb).withValues(alpha: 0.35)
        ..style = PaintingStyle.fill;
      canvas.drawRect(rect, fill);
      canvas.drawRect(rect, paint);
    case ImageAnnotationKind.line:
      canvas.drawLine(
        Offset(annotation.x0 * scale, annotation.y0 * scale),
        Offset(annotation.x1 * scale, annotation.y1 * scale),
        paint,
      );
    case ImageAnnotationKind.arrow:
      final start = Offset(annotation.x0 * scale, annotation.y0 * scale);
      final end = Offset(annotation.x1 * scale, annotation.y1 * scale);
      canvas.drawLine(start, end, paint);
      final angle = math.atan2(end.dy - start.dy, end.dx - start.dx);
      final head = math.max(10.0, annotation.strokeWidth * 4) * scale;
      for (final spread in <double>[math.pi * 0.82, -math.pi * 0.82]) {
        canvas.drawLine(
          end,
          end +
              Offset(math.cos(angle + spread), math.sin(angle + spread)) * head,
          paint,
        );
      }
    case ImageAnnotationKind.blur:
    case ImageAnnotationKind.pixelate:
      final fill = Paint()
        ..color = Color(annotation.colorArgb).withValues(alpha: 0.14)
        ..style = PaintingStyle.fill;
      canvas.drawRect(rect, fill);
      canvas.drawRect(rect, paint);
    case ImageAnnotationKind.text:
      final text = annotation.text.trim();
      if (text.isEmpty) return;
      final painter =
          TextPainter(
            text: TextSpan(
              text: text,
              style: TextStyle(
                color: Color(annotation.colorArgb),
                fontSize: math.max(6.0, annotation.fontSize * scale),
                fontFamily: AppTheme.bodyFont,
                fontWeight: FontWeight.w600,
                height: 1.15,
              ),
            ),
            textDirection: TextDirection.ltr,
            maxLines: 20,
          )..layout(
            maxWidth: math.max(40.0, rect.width > 0 ? rect.width : 600 * scale),
          );
      final bounds = painter.size;
      final origin = Offset(rect.left, rect.top);
      final shadow = Paint()
        ..color = const Color(0x99000000)
        ..style = PaintingStyle.fill;
      canvas.drawRect(
        Rect.fromLTWH(
          origin.dx - 3 * scale,
          origin.dy - 2 * scale,
          bounds.width + 6 * scale,
          bounds.height + 4 * scale,
        ),
        shadow,
      );
      painter.paint(canvas, origin);
  }
}

/// Слой предпросмотра аннотаций поверх изображения.
class AnnotationOverlayPainter extends CustomPainter {
  const AnnotationOverlayPainter({
    required this.annotations,
    required this.scale,
    this.draft,
    this.cropRect,
  });

  final List<ImageAnnotation> annotations;
  final double scale;
  final ImageAnnotation? draft;
  final Rect? cropRect;

  @override
  void paint(Canvas canvas, Size size) {
    for (final annotation in annotations) {
      paintImageAnnotation(canvas, annotation, scale);
    }
    final draftAnnotation = draft;
    if (draftAnnotation != null) {
      paintImageAnnotation(canvas, draftAnnotation, scale);
    }
    final crop = cropRect;
    if (crop != null) {
      final paint = Paint()
        ..color = const Color(0xFFFFFFFF)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5;
      final scaled = Rect.fromLTRB(
        crop.left * scale,
        crop.top * scale,
        crop.right * scale,
        crop.bottom * scale,
      );
      canvas.drawRect(scaled, paint);
      final shade = Paint()
        ..color = const Color(0x66000000)
        ..style = PaintingStyle.fill;
      canvas.drawRect(Rect.fromLTRB(0, 0, size.width, scaled.top), shade);
      canvas.drawRect(
        Rect.fromLTRB(0, scaled.bottom, size.width, size.height),
        shade,
      );
      canvas.drawRect(
        Rect.fromLTRB(0, scaled.top, scaled.left, scaled.bottom),
        shade,
      );
      canvas.drawRect(
        Rect.fromLTRB(scaled.right, scaled.top, size.width, scaled.bottom),
        shade,
      );
    }
  }

  @override
  bool shouldRepaint(covariant AnnotationOverlayPainter oldDelegate) =>
      oldDelegate.annotations != annotations ||
      oldDelegate.scale != scale ||
      oldDelegate.draft != draft ||
      oldDelegate.cropRect != cropRect;
}
