import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../error/app_exception.dart';

/// Результат визуального сравнения двух изображений/страниц.
class ImageDiffResult {
  const ImageDiffResult({
    required this.file,
    required this.totalPixels,
    required this.removedPixels,
    required this.addedPixels,
  });

  final File file;
  final int totalPixels;
  final int removedPixels;
  final int addedPixels;

  double get changedFraction =>
      totalPixels == 0 ? 0 : (removedPixels + addedPixels) / totalPixels;
}

/// Результат визуального сравнения в виде PNG-байтов (без файлового ввода-
/// вывода — пригоден для выполнения в фоновом изоляте).
class ImageDiffBytesResult {
  const ImageDiffBytesResult({
    required this.pngBytes,
    required this.totalPixels,
    required this.removedPixels,
    required this.addedPixels,
  });

  final Uint8List pngBytes;
  final int totalPixels;
  final int removedPixels;
  final int addedPixels;

  double get changedFraction =>
      totalPixels == 0 ? 0 : (removedPixels + addedPixels) / totalPixels;
}

/// Визуальный Diff: совпадающие элементы серые, удалённые — красные,
/// добавленные — зелёные.
abstract final class ImageDiff {
  static Future<ImageDiffResult> compareFrames(
    File beforePng,
    File afterPng,
    File targetPng, {
    int inkThreshold = 235,
    int tolerance = 28,
  }) async {
    if (!await beforePng.exists() || !await afterPng.exists()) {
      throw const EngineException('Не найден файл для визуального сравнения.');
    }
    final result = comparePngBytes(
      await beforePng.readAsBytes(),
      await afterPng.readAsBytes(),
      inkThreshold: inkThreshold,
      tolerance: tolerance,
    );
    await targetPng.parent.create(recursive: true);
    await targetPng.writeAsBytes(result.pngBytes, flush: true);
    return ImageDiffResult(
      file: targetPng,
      totalPixels: result.totalPixels,
      removedPixels: result.removedPixels,
      addedPixels: result.addedPixels,
    );
  }

  /// Чистое сравнение двух PNG-изображений (без файловых операций).
  static ImageDiffBytesResult comparePngBytes(
    List<int> beforeBytes,
    List<int> afterBytes, {
    int inkThreshold = 235,
    int tolerance = 28,
  }) {
    final beforeData = beforeBytes is Uint8List
        ? beforeBytes
        : Uint8List.fromList(beforeBytes);
    final afterData = afterBytes is Uint8List
        ? afterBytes
        : Uint8List.fromList(afterBytes);
    final imageA = img.decodeImage(beforeData);
    final imageB = img.decodeImage(afterData);
    if (imageA == null || imageB == null) {
      throw const EngineException('Не удалось декодировать PNG для сравнения.');
    }
    final width = imageA.width > imageB.width ? imageA.width : imageB.width;
    final height = imageA.height > imageB.height
        ? imageA.height
        : imageB.height;
    final out = img.Image(width: width, height: height, numChannels: 3);
    var removed = 0;
    var added = 0;

    int lumaAt(img.Image image, int x, int y) {
      if (x >= image.width || y >= image.height) return 255;
      final pixel = image.getPixel(x, y);
      return (0.299 * pixel.r + 0.587 * pixel.g + 0.114 * pixel.b).round();
    }

    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final a = lumaAt(imageA, x, y);
        final b = lumaAt(imageB, x, y);
        final inkA = a < inkThreshold;
        final inkB = b < inkThreshold;
        if (!inkA && !inkB) {
          out.setPixelRgb(x, y, 255, 255, 255);
        } else if (inkA && inkB) {
          if ((a - b).abs() > tolerance) {
            // Оба содержат графику, но пиксели заметно отличаются: показываем
            // удалённый тон красным, добавленный — зелёным.
            final red = (255 - a).clamp(0, 255);
            out.setPixelRgb(x, y, (110 + red).clamp(0, 255), 110, 110);
            removed++;
          } else {
            final gray = (a * 0.5 + 120).round().clamp(0, 255);
            out.setPixelRgb(x, y, gray, gray, gray);
          }
        } else if (inkA) {
          final intensity = (255 - a).clamp(60, 255);
          out.setPixelRgb(x, y, 220, (255 - intensity).clamp(40, 210), 60);
          removed++;
        } else {
          final intensity = (255 - b).clamp(60, 255);
          out.setPixelRgb(x, y, 60, 180, (255 - intensity).clamp(40, 210));
          added++;
        }
      }
    }
    final png = Uint8List.fromList(img.encodePng(out));
    return ImageDiffBytesResult(
      pngBytes: png,
      totalPixels: width * height,
      removedPixels: removed,
      addedPixels: added,
    );
  }

  /// Имя файла визуального Diff рядом с исходным или в outputDir.
  static String suggestedName(String basePath, {String suffix = '_diff.png'}) {
    final name = p.basenameWithoutExtension(basePath);
    return '$name$suffix';
  }
}
