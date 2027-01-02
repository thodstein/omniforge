import 'dart:math' as math;

import 'package:image/image.dart' as img;

import '../error/app_exception.dart';
import 'image_pixel_utils.dart';

export 'image_pixel_utils.dart' show RgbColor;

/// Чистая (без файлового ввода-вывода) сборка коллажа из изображений.
///
/// Равномерная сетка: [columns] колонок, число строк —
/// `ceil(изображений / columns)`. Ячейки квадратные `cellSize × cellSize`;
/// [spacing] задаёт одновременно внешние поля и промежутки между ячейками:
/// `width = columns * cellSize + (columns + 1) * spacing`.
abstract final class ImageCollage {
  static const int minColumns = 1;
  static const int maxColumns = 12;
  static const int minSpacing = 0;
  static const int maxSpacing = 256;
  static const int minCellSize = 64;
  static const int maxCellSize = 4096;
  static const int defaultCellSize = 256;
  static const int defaultSpacing = 8;
  static const int defaultColumns = 2;

  /// Режимы вписывания: `cover` (заполнить с центральным кропом) или
  /// `contain` (вписать целиком, центрировать, фон — цвет коллажа).
  static const Set<String> fits = <String>{'cover', 'contain'};

  /// Приводит режим к `cover`/`contain` (алиасы `fill`/`fit` допускаются).
  static String normalizeFit(Object? raw) {
    final text = raw == null ? 'cover' : '$raw'.trim().toLowerCase();
    if (text.isEmpty) return 'cover';
    switch (text) {
      case 'cover':
      case 'fill':
        return 'cover';
      case 'contain':
      case 'fit':
        return 'contain';
      default:
        throw EngineException(
          'Неизвестный режим вписывания «$raw». Доступны: cover, contain.',
        );
    }
  }

  /// Собирает коллаж из декодированных изображений.
  static img.Image compose(
    List<img.Image> images, {
    int columns = defaultColumns,
    int spacing = defaultSpacing,
    RgbColor background = rgbWhite,
    int cellSize = defaultCellSize,
    String fit = 'cover',
  }) {
    if (images.isEmpty) {
      throw const EngineException('Нет изображений для коллажа.');
    }
    checkIntRange(columns, minColumns, maxColumns, 'Число колонок');
    checkIntRange(spacing, minSpacing, maxSpacing, 'Отступ');
    checkIntRange(cellSize, minCellSize, maxCellSize, 'Размер ячейки');
    final fitMode = normalizeFit(fit);
    final rows = (images.length + columns - 1) ~/ columns;
    final width = columns * cellSize + (columns + 1) * spacing;
    final height = rows * cellSize + (rows + 1) * spacing;
    final canvas = img.Image(width: width, height: height, numChannels: 3);
    img.fill(canvas, color: background.color);
    for (var i = 0; i < images.length; i++) {
      final row = i ~/ columns;
      final column = i % columns;
      final cellX = spacing + column * (cellSize + spacing);
      final cellY = spacing + row * (cellSize + spacing);
      final cell = _renderCell(
        images[i],
        cellSize: cellSize,
        fit: fitMode,
        background: background,
      );
      _copyPixels(canvas, cell, cellX, cellY);
    }
    return canvas;
  }

  /// Число строк сетки для [count] изображений при [columns] колонках.
  static int rowsFor(int count, int columns) {
    if (count <= 0) return 0;
    if (columns <= 0) {
      throw const EngineException(
        'Число колонок должно быть в диапазоне 1–12.',
      );
    }
    return (count + columns - 1) ~/ columns;
  }

  static img.Image _renderCell(
    img.Image source, {
    required int cellSize,
    required String fit,
    required RgbColor background,
  }) {
    if (source.width <= 0 || source.height <= 0) {
      throw const EngineException('Пустое изображение в коллаже.');
    }
    final rgb = source.convert(numChannels: 3);
    if (fit == 'cover') {
      final scale = math.max(cellSize / rgb.width, cellSize / rgb.height);
      final resizedWidth = math.max(cellSize, (rgb.width * scale).ceil());
      final resizedHeight = math.max(cellSize, (rgb.height * scale).ceil());
      final resized = (resizedWidth == rgb.width && resizedHeight == rgb.height)
          ? rgb
          : img.copyResize(
              rgb,
              width: resizedWidth,
              height: resizedHeight,
              interpolation: img.Interpolation.linear,
            );
      final cropX = (resizedWidth - cellSize) ~/ 2;
      final cropY = (resizedHeight - cellSize) ~/ 2;
      return img.copyCrop(
        resized,
        x: cropX,
        y: cropY,
        width: cellSize,
        height: cellSize,
      );
    }
    final scale = math.min(cellSize / rgb.width, cellSize / rgb.height);
    final resizedWidth = math.max(
      1,
      math.min(cellSize, (rgb.width * scale).round()),
    );
    final resizedHeight = math.max(
      1,
      math.min(cellSize, (rgb.height * scale).round()),
    );
    final resized = (resizedWidth == rgb.width && resizedHeight == rgb.height)
        ? rgb
        : img.copyResize(
            rgb,
            width: resizedWidth,
            height: resizedHeight,
            interpolation: img.Interpolation.linear,
          );
    final cell = img.Image(width: cellSize, height: cellSize, numChannels: 3);
    img.fill(cell, color: background.color);
    final offsetX = (cellSize - resizedWidth) ~/ 2;
    final offsetY = (cellSize - resizedHeight) ~/ 2;
    _copyPixels(cell, resized, offsetX, offsetY);
    return cell;
  }

  static void _copyPixels(img.Image dst, img.Image src, int dx, int dy) {
    for (var y = 0; y < src.height; y++) {
      final targetY = dy + y;
      if (targetY < 0 || targetY >= dst.height) continue;
      for (var x = 0; x < src.width; x++) {
        final targetX = dx + x;
        if (targetX < 0 || targetX >= dst.width) continue;
        final sourcePixel = src.getPixel(x, y);
        final targetPixel = dst.getPixel(targetX, targetY);
        targetPixel.r = sourcePixel.r;
        targetPixel.g = sourcePixel.g;
        targetPixel.b = sourcePixel.b;
      }
    }
  }
}
