import 'dart:math' as math;

import 'package:image/image.dart' as img;

import '../error/app_exception.dart';
import 'image_pixel_utils.dart';

/// Режим сравнения двух изображений.
enum ImageCompareMode {
  /// Два изображения рядом (горизонтально, общая высота).
  sideBySide,

  /// Попиксельная разница (абсолютная, усиленная в [ImageCompare.differenceAmplify] раз).
  difference,

  /// Полупрозрачное наложение 50/50.
  blend,
}

/// Каноническое имя режима сравнения.
String imageCompareModeName(ImageCompareMode mode) => switch (mode) {
  ImageCompareMode.sideBySide => 'sideBySide',
  ImageCompareMode.difference => 'difference',
  ImageCompareMode.blend => 'blend',
};

/// Разбирает режим сравнения (`sideBySide`, `difference`, `blend`).
ImageCompareMode parseImageCompareMode(Object? raw) {
  final text = raw == null ? '' : '$raw';
  final normalized = text.trim().toLowerCase().replaceAll(
    RegExp(r'[\s_\-]'),
    '',
  );
  if (normalized.isEmpty) return ImageCompareMode.sideBySide;
  switch (normalized) {
    case 'sidebyside':
      return ImageCompareMode.sideBySide;
    case 'difference':
    case 'diff':
      return ImageCompareMode.difference;
    case 'blend':
    case 'mix':
      return ImageCompareMode.blend;
    default:
      throw EngineException(
        'Неизвестный режим сравнения «$text». Доступны: sideBySide, '
        'difference, blend.',
      );
  }
}

/// Результат сравнения: итоговое изображение и метрики различий.
class ImageCompareResult {
  const ImageCompareResult({
    required this.output,
    required this.width,
    required this.height,
    required this.differentPixels,
    required this.differentPercent,
    required this.meanAbsDiff,
    required this.maxAbsDiff,
    required this.sourceWidthA,
    required this.sourceHeightA,
    required this.sourceWidthB,
    required this.sourceHeightB,
  });

  /// Итоговое изображение в зависимости от режима.
  final img.Image output;

  /// Размеры общей области сравнения (минимальные ширина/высота входов).
  final int width;
  final int height;

  /// Число пикселей, где максимальная разница каналов превысила порог.
  final int differentPixels;

  /// Доля различающихся пикселей, %.
  final double differentPercent;

  /// Средняя по пикселям максимальная разница каналов (0..255).
  final double meanAbsDiff;

  /// Максимальная разница каналов среди пикселей (0..255).
  final int maxAbsDiff;

  final int sourceWidthA;
  final int sourceHeightA;
  final int sourceWidthB;
  final int sourceHeightB;
}

/// Чистое (без файлового ввода-вывода) сравнение изображений.
///
/// Если размеры входов различаются, оба изображения приводятся к общей
/// области `min(width) × min(height)` центральным кропом — метрики считаются
/// по пересекающейся центральной части, без ошибки на несовпадении размеров.
abstract final class ImageCompare {
  /// Во сколько раз усиливается разница в режиме `difference`.
  static const int differenceAmplify = 4;

  static ImageCompareResult compare(
    img.Image a,
    img.Image b, {
    ImageCompareMode mode = ImageCompareMode.sideBySide,
    int tolerance = 0,
  }) {
    checkIntRange(tolerance, 0, 255, 'Порог различий');
    if (a.width <= 0 || a.height <= 0 || b.width <= 0 || b.height <= 0) {
      throw const EngineException('Пустое изображение для сравнения.');
    }
    final width = math.min(a.width, b.width);
    final height = math.min(a.height, b.height);
    final cropA = _centerCrop(a, width, height);
    final cropB = _centerCrop(b, width, height);
    final total = width * height;
    final output = switch (mode) {
      ImageCompareMode.sideBySide => img.Image(
        width: width * 2,
        height: height,
        numChannels: 3,
      ),
      ImageCompareMode.difference || ImageCompareMode.blend => img.Image(
        width: width,
        height: height,
        numChannels: 3,
      ),
    };
    var sum = 0;
    var maxDiff = 0;
    var different = 0;
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final pa = cropA.getPixel(x, y);
        final pb = cropB.getPixel(x, y);
        final ar = (pa.rNormalized * 255).round();
        final ag = (pa.gNormalized * 255).round();
        final ab = (pa.bNormalized * 255).round();
        final br = (pb.rNormalized * 255).round();
        final bg = (pb.gNormalized * 255).round();
        final bb = (pb.bNormalized * 255).round();
        final dr = (ar - br).abs();
        final dg = (ag - bg).abs();
        final db = (ab - bb).abs();
        final pixelDiff = math.max(dr, math.max(dg, db));
        sum += pixelDiff;
        if (pixelDiff > maxDiff) maxDiff = pixelDiff;
        if (pixelDiff > tolerance) different++;
        switch (mode) {
          case ImageCompareMode.sideBySide:
            output.setPixelRgb(x, y, ar, ag, ab);
            output.setPixelRgb(x + width, y, br, bg, bb);
          case ImageCompareMode.blend:
            output.setPixelRgb(
              x,
              y,
              (ar + br) ~/ 2,
              (ag + bg) ~/ 2,
              (ab + bb) ~/ 2,
            );
          case ImageCompareMode.difference:
            output.setPixelRgb(
              x,
              y,
              math.min(255, dr * differenceAmplify),
              math.min(255, dg * differenceAmplify),
              math.min(255, db * differenceAmplify),
            );
        }
      }
    }
    return ImageCompareResult(
      output: output,
      width: width,
      height: height,
      differentPixels: different,
      differentPercent: total == 0 ? 0 : different / total * 100,
      meanAbsDiff: total == 0 ? 0 : sum / total,
      maxAbsDiff: maxDiff,
      sourceWidthA: a.width,
      sourceHeightA: a.height,
      sourceWidthB: b.width,
      sourceHeightB: b.height,
    );
  }

  static img.Image _centerCrop(img.Image source, int width, int height) {
    final rgb = source.convert(numChannels: 3);
    if (rgb.width == width && rgb.height == height) return rgb;
    final x = (rgb.width - width) ~/ 2;
    final y = (rgb.height - height) ~/ 2;
    return img.copyCrop(rgb, x: x, y: y, width: width, height: height);
  }
}
