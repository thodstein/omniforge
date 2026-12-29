import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../error/app_exception.dart';
import 'image_encoding.dart';

/// Один фрагмент изображения, полученный при разрезании на сетку.
class ImageSplitTile {
  const ImageSplitTile({
    required this.row,
    required this.column,
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    required this.bytes,
  });

  /// Номер строки (с 1, сверху вниз).
  final int row;

  /// Номер колонки (с 1, слева направо).
  final int column;

  /// Координаты левого верхнего угла фрагмента в исходном изображении.
  final int x;
  final int y;

  /// Размеры фрагмента в пикселях.
  final int width;
  final int height;

  /// Закодированные байты фрагмента.
  final Uint8List bytes;
}

/// Результат разрезания изображения на прямоугольную сетку.
class ImageGridSplitResult {
  const ImageGridSplitResult({
    required this.sourceWidth,
    required this.sourceHeight,
    required this.rowHeights,
    required this.columnWidths,
    required this.format,
    required this.extension,
    required this.tiles,
  });

  final int sourceWidth;
  final int sourceHeight;

  /// Высоты строк и ширины колонок (сумма равна размеру исходника).
  final List<int> rowHeights;
  final List<int> columnWidths;

  /// Канонический формат кодирования (`jpg`, `png`, `webp`, ...).
  final String format;

  /// Расширение файла без точки.
  final String extension;

  /// Фрагменты в порядке «строка за строкой» (сверху вниз, слева направо).
  final List<ImageSplitTile> tiles;
}

/// Чистое (без файлового ввода-вывода) разрезание изображения на сетку.
abstract final class ImageGridSplitter {
  static const int minParts = 1;
  static const int maxParts = 20;

  /// Проверяет размеры сетки: 1..20 по обеим осям, не 1×1.
  static void validateGrid(int rows, int columns) {
    if (rows < minParts || rows > maxParts) {
      throw const EngineException('Число строк должно быть в диапазоне 1–20.');
    }
    if (columns < minParts || columns > maxParts) {
      throw const EngineException(
        'Число колонок должно быть в диапазоне 1–20.',
      );
    }
    if (rows == 1 && columns == 1) {
      throw const EngineException(
        'Число строк и колонок не может одновременно быть равно 1.',
      );
    }
  }

  /// Проверяет список процентов: если задан — длина равна числу частей,
  /// все значения конечные и строго положительные.
  static void validatePercentages(
    List<double>? percentages, {
    required int expectedCount,
    required String key,
    required String partLabel,
  }) {
    if (percentages == null || percentages.isEmpty) return;
    if (percentages.length != expectedCount) {
      throw EngineException(
        'Количество значений $key (${percentages.length}) должно совпадать '
        'с числом $partLabel ($expectedCount).',
      );
    }
    for (var i = 0; i < percentages.length; i++) {
      final value = percentages[i];
      if (!value.isFinite || value <= 0) {
        throw EngineException(
          'Значения $key должны быть положительными числами '
          '(элемент ${i + 1}: $value).',
        );
      }
    }
  }

  /// Размеры частей по одной оси.
  ///
  /// Без процентов делит поровну: остаток пикселей добавляется последней
  /// части (5 px на 2 части → 2 и 3). С процентами веса нормализуются к их
  /// сумме, границы считаются по накопленной доле с округлением; каждая
  /// часть получает минимум 1 px, последняя забирает остаток — сумма размеров
  /// всегда равна [totalSize].
  static List<int> computePartSizes({
    required int totalSize,
    required int count,
    List<double>? percentages,
  }) {
    if (count < minParts || count > maxParts) {
      throw const EngineException('Число частей должно быть в диапазоне 1–20.');
    }
    if (totalSize < count) {
      throw EngineException(
        'Размер изображения ($totalSize px) меньше числа частей ($count).',
      );
    }
    if (percentages == null || percentages.isEmpty) {
      final base = totalSize ~/ count;
      return List<int>.generate(
        count,
        (index) => index == count - 1 ? totalSize - base * (count - 1) : base,
      );
    }
    if (percentages.length != count) {
      throw EngineException(
        'Количество процентов (${percentages.length}) должно совпадать '
        'с числом частей ($count).',
      );
    }
    var sum = 0.0;
    for (var i = 0; i < percentages.length; i++) {
      final value = percentages[i];
      if (!value.isFinite || value <= 0) {
        throw EngineException(
          'Проценты должны быть положительными числами '
          '(элемент ${i + 1}: $value).',
        );
      }
      sum += value;
    }
    final sizes = <int>[];
    var used = 0;
    var cumulative = 0.0;
    for (var i = 0; i < count; i++) {
      if (i == count - 1) {
        sizes.add(totalSize - used);
        break;
      }
      cumulative += percentages[i] / sum;
      final remainingParts = count - i - 1;
      final rawBoundary = (totalSize * cumulative).round();
      final minBoundary = used + 1;
      final maxBoundary = totalSize - remainingParts;
      final boundary = rawBoundary < minBoundary
          ? minBoundary
          : (rawBoundary > maxBoundary ? maxBoundary : rawBoundary);
      sizes.add(boundary - used);
      used = boundary;
    }
    return sizes;
  }

  /// Разрезает изображение из памяти на сетку [rows]×[columns].
  ///
  /// [format] — `keep` (расширение из [sourceExtension]) или `jpg`/`png`/`webp`;
  /// [quality] — 1..100 для jpg/webp. Фрагменты нумеруются с 1.
  static ImageGridSplitResult splitBytes(
    List<int> bytes, {
    required String sourceExtension,
    required int rows,
    required int columns,
    List<double>? rowPercentages,
    List<double>? columnPercentages,
    String format = 'keep',
    int? quality,
    void Function(int processed, int total)? onTileProgress,
  }) {
    validateGrid(rows, columns);
    validatePercentages(
      rowPercentages,
      expectedCount: rows,
      key: 'rowPercentages',
      partLabel: 'строк',
    );
    validatePercentages(
      columnPercentages,
      expectedCount: columns,
      key: 'columnPercentages',
      partLabel: 'колонок',
    );
    validateImageEncodeQuality(quality);
    final resolved = resolveImageOutputFormat(
      sourceExtension: sourceExtension,
      requested: format,
    );
    final decoded = decodeImageBytes(bytes);
    if (rows > decoded.height) {
      throw EngineException(
        'Число строк ($rows) больше высоты изображения '
        '(${decoded.height} px).',
      );
    }
    if (columns > decoded.width) {
      throw EngineException(
        'Число колонок ($columns) больше ширины изображения '
        '(${decoded.width} px).',
      );
    }
    final rowHeights = computePartSizes(
      totalSize: decoded.height,
      count: rows,
      percentages: rowPercentages,
    );
    final columnWidths = computePartSizes(
      totalSize: decoded.width,
      count: columns,
      percentages: columnPercentages,
    );
    final total = rows * columns;
    final tiles = <ImageSplitTile>[];
    var y = 0;
    for (var r = 0; r < rows; r++) {
      final height = rowHeights[r];
      var x = 0;
      for (var c = 0; c < columns; c++) {
        final width = columnWidths[c];
        final crop = img.copyCrop(
          decoded,
          x: x,
          y: y,
          width: width,
          height: height,
        );
        final tileBytes = encodeImageOutput(
          crop,
          format: resolved.format,
          quality: quality,
        );
        tiles.add(
          ImageSplitTile(
            row: r + 1,
            column: c + 1,
            x: x,
            y: y,
            width: width,
            height: height,
            bytes: tileBytes,
          ),
        );
        x += width;
        onTileProgress?.call(tiles.length, total);
      }
      y += height;
    }
    return ImageGridSplitResult(
      sourceWidth: decoded.width,
      sourceHeight: decoded.height,
      rowHeights: rowHeights,
      columnWidths: columnWidths,
      format: resolved.format,
      extension: resolved.extension,
      tiles: tiles,
    );
  }
}
