import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'ocr_models.dart';

/// Прямоугольник ячейки таблицы в пикселях исходного изображения
/// (левый верхний угол — начало координат).
typedef CellRect = ({double left, double right, double top, double bottom});

/// Настройки извлечения таблиц из изображения и OCR-блоков.
class TableExtractOptions {
  const TableExtractOptions({
    this.inkThreshold = 160,
    this.lineTolerance = 2,
    this.minRows = 2,
    this.minColumns = 2,
    this.minLineCoverage = 0.5,
    this.proseAverageLength = 35,
    this.detectGrid = true,
    this.detectBorderless = true,
  });

  /// Порог яркости (0–255), ниже которого пиксель считается тёмным (линией).
  final int inkThreshold;

  /// Допуск объединения близких линий/границ в пикселях.
  final int lineTolerance;

  /// Минимум строк в таблице.
  final int minRows;

  /// Минимум колонок в таблице.
  final int minColumns;

  /// Минимальная доля ширины/высоты таблицы для линии сетки.
  final double minLineCoverage;

  /// Средняя длина текста блока, выше которой таблица без явной сетки
  /// считается прозой и отбрасывается.
  final double proseAverageLength;

  /// Искать таблицы с линиями сетки.
  final bool detectGrid;

  /// Искать таблицы без линий по геометрии блоков.
  final bool detectBorderless;
}

/// Извлечённая таблица (строки × колонки, пустые ячейки — `''`).
class ExtractedTable {
  const ExtractedTable({
    required this.pageIndex,
    required this.rows,
    this.cellRects,
    required this.confidence,
  });

  final int pageIndex;
  final List<List<String>> rows;
  final List<List<CellRect>>? cellRects;
  final double confidence;
}

/// Эвристическое извлечение таблиц без ONNX Runtime (флаг метрик
/// `table_heuristic: true`, движок `heuristic`): по линиям сетки (проекции
/// тёмных пикселей) либо по геометрии OCR-блоков (кластеризация строк и
/// колонок). Модель `slanet_plus.onnx` не загружается и не используется.
///
/// Ограничения (осознанно честные):
/// * объединённые ячейки (colspan/rowspan) не определяются — в
///   [ExtractedTable] нет модели объединений, текст попадает в одну ячейку
///   (по центру или максимальному перекрытию), соседние ячейки остаются
///   пустыми/раздельными;
/// * безлинейные таблицы с переносами строк внутри ячейки могут разбиваться
///   на несколько строк или склеиваться с соседними;
/// * повёрнутые под углом таблицы и сложное оформление не поддерживаются.
abstract final class TableExtractor {
  static List<ExtractedTable> extract({
    required img.Image image,
    required List<OcrTextBlock> blocks,
    TableExtractOptions options = const TableExtractOptions(),
  }) {
    _validateOptions(options);
    final validIndices = <int>[];
    for (var i = 0; i < blocks.length; i++) {
      if (blocks[i].text.trim().isNotEmpty) validIndices.add(i);
    }
    if (validIndices.isEmpty) return const <ExtractedTable>[];
    final used = <int>{};
    final built = <_BuiltTable>[];

    if (options.detectGrid && image.width > 0 && image.height > 0) {
      final dark = _buildDarkMask(image, options.inkThreshold);
      final horizontal = _detectHorizontalLines(
        dark,
        image.width,
        image.height,
        options.lineTolerance,
      );
      final vertical = _detectVerticalLines(
        dark,
        image.width,
        image.height,
        options.lineTolerance,
      );
      final grids = List<_GridTable>.of(
        _detectGridTables(horizontal, vertical, options),
      );
      grids.sort((a, b) {
        final byTop = a.top.compareTo(b.top);
        if (byTop != 0) return byTop;
        return a.left.compareTo(b.left);
      });
      for (final grid in grids) {
        final table = _buildGridTable(
          grid,
          blocks,
          validIndices,
          used,
          options,
        );
        if (table != null) built.add(table);
      }
    }

    if (options.detectBorderless) {
      final remaining = validIndices
          .where((index) => !used.contains(index))
          .toList(growable: false);
      final borderless = _detectBorderless(blocks, remaining, options);
      for (final table in borderless) {
        built.add(table);
        used.addAll(table.usedIndices);
      }
    }

    built.sort((a, b) {
      final byTop = a.top.compareTo(b.top);
      if (byTop != 0) return byTop;
      return a.left.compareTo(b.left);
    });
    return built.map((item) => item.table).toList(growable: false);
  }

  static void _validateOptions(TableExtractOptions options) {
    if (options.inkThreshold < 0 || options.inkThreshold > 255) {
      throw ArgumentError.value(
        options.inkThreshold,
        'options.inkThreshold',
        'Порог яркости должен быть в диапазоне 0–255',
      );
    }
    if (options.lineTolerance < 0) {
      throw ArgumentError.value(
        options.lineTolerance,
        'options.lineTolerance',
        'Допуск не может быть отрицательным',
      );
    }
    if (options.minRows < 1 || options.minColumns < 1) {
      throw ArgumentError(
        'Минимальное число строк и колонок должно быть не меньше 1',
      );
    }
    if (!options.minLineCoverage.isFinite ||
        options.minLineCoverage <= 0 ||
        options.minLineCoverage > 1) {
      throw ArgumentError.value(
        options.minLineCoverage,
        'options.minLineCoverage',
        'Доля покрытия линии должна быть в диапазоне (0, 1]',
      );
    }
  }

  static Uint8List _buildDarkMask(img.Image image, int threshold) {
    final width = image.width;
    final height = image.height;
    final dark = Uint8List(width * height);
    for (var y = 0; y < height; y++) {
      final offset = y * width;
      for (var x = 0; x < width; x++) {
        final pixel = image.getPixel(x, y);
        final luma = 0.299 * pixel.r + 0.587 * pixel.g + 0.114 * pixel.b;
        if (luma < threshold) dark[offset + x] = 1;
      }
    }
    return dark;
  }

  static List<_LineSegment> _detectHorizontalLines(
    Uint8List dark,
    int width,
    int height,
    int tolerance,
  ) {
    final minRun = math.max(12, (width * 0.02).round());
    final segments = <_LineSegment>[];
    for (var y = 0; y < height; y++) {
      final rowOffset = y * width;
      var x = 0;
      while (x < width) {
        if (dark[rowOffset + x] == 0) {
          x++;
          continue;
        }
        final start = x;
        while (x < width && dark[rowOffset + x] == 1) {
          x++;
        }
        final runLength = x - start;
        if (runLength >= minRun) {
          segments.add(
            _LineSegment(
              position: y.toDouble(),
              start: start.toDouble(),
              end: (x - 1).toDouble(),
            ),
          );
        }
      }
    }
    return _clusterSegments(segments, tolerance.toDouble());
  }

  static List<_LineSegment> _detectVerticalLines(
    Uint8List dark,
    int width,
    int height,
    int tolerance,
  ) {
    final minRun = math.max(12, (height * 0.02).round());
    final segments = <_LineSegment>[];
    for (var x = 0; x < width; x++) {
      var y = 0;
      while (y < height) {
        if (dark[y * width + x] == 0) {
          y++;
          continue;
        }
        final start = y;
        while (y < height && dark[y * width + x] == 1) {
          y++;
        }
        final runLength = y - start;
        if (runLength >= minRun) {
          segments.add(
            _LineSegment(
              position: x.toDouble(),
              start: start.toDouble(),
              end: (y - 1).toDouble(),
            ),
          );
        }
      }
    }
    return _clusterSegments(segments, tolerance.toDouble());
  }

  static List<_LineSegment> _clusterSegments(
    List<_LineSegment> segments,
    double tolerance,
  ) {
    final clusters = <_LineSegment>[];
    for (final segment in segments) {
      _LineSegment? match;
      for (final cluster in clusters) {
        final nearPosition =
            (segment.position - cluster.minPosition).abs() <= tolerance ||
            (segment.position - cluster.maxPosition).abs() <= tolerance;
        if (!nearPosition) continue;
        final overlap =
            math.min(segment.end, cluster.end) -
            math.max(segment.start, cluster.start);
        final minLength = math.min(segment.length, cluster.length);
        if (minLength <= 0 || overlap < 0.5 * minLength) continue;
        match = cluster;
        break;
      }
      if (match != null) {
        match.merge(segment);
      } else {
        clusters.add(
          _LineSegment(
            position: segment.position,
            start: segment.start,
            end: segment.end,
          ),
        );
      }
    }
    return clusters;
  }

  static List<_GridTable> _detectGridTables(
    List<_LineSegment> horizontal,
    List<_LineSegment> vertical,
    TableExtractOptions options,
  ) {
    if (horizontal.length < 2 || vertical.length < 2) {
      return const <_GridTable>[];
    }
    final groups = <_HorizontalGroup>[];
    for (final line in horizontal) {
      _HorizontalGroup? match;
      for (final group in groups) {
        final tolerance = math.max(4.0, 0.03 * math.max(1.0, group.width));
        if ((line.start - group.start).abs() <= tolerance &&
            (line.end - group.end).abs() <= tolerance) {
          match = group;
          break;
        }
      }
      if (match != null) {
        match.add(line);
      } else {
        groups.add(_HorizontalGroup(line));
      }
    }
    final result = <_GridTable>[];
    final xTolerance = math.max(4.0, options.lineTolerance * 2.0);
    for (final group in groups) {
      final groupWidth = group.width;
      if (groupWidth <= 0) continue;
      final minLength = options.minLineCoverage * groupWidth;
      final lines =
          group.lines.where((line) => line.length >= minLength).toList()
            ..sort((a, b) => a.position.compareTo(b.position));
      if (lines.length < 2) continue;
      final left = _average(lines.map((line) => line.start));
      final right = _average(lines.map((line) => line.end));
      final ys = _dedupePositions(
        lines.map((line) => line.position),
        options.lineTolerance.toDouble(),
      );
      if (ys.length < 2) continue;
      final subgroups = <List<double>>[];
      var current = <double>[ys.first];
      for (var i = 1; i < ys.length; i++) {
        final gapTop = ys[i - 1];
        final gapBottom = ys[i];
        final hasVerticalCoverage = vertical.any((line) {
          if (line.position < left - xTolerance ||
              line.position > right + xTolerance) {
            return false;
          }
          return line.start <= gapTop + options.lineTolerance &&
              line.end >= gapBottom - options.lineTolerance;
        });
        if (!hasVerticalCoverage) {
          subgroups.add(current);
          current = <double>[ys[i]];
        } else {
          current.add(ys[i]);
        }
      }
      subgroups.add(current);
      for (final subgroup in subgroups) {
        if (subgroup.length - 1 < options.minRows) continue;
        final top = subgroup.first;
        final bottom = subgroup.last;
        final height = bottom - top;
        if (height <= 0) continue;
        final minVertical = options.minLineCoverage * height;
        final candidates =
            vertical
                .where((line) {
                  if (line.position < left - xTolerance ||
                      line.position > right + xTolerance) {
                    return false;
                  }
                  final overlap =
                      math.min(line.end, bottom) - math.max(line.start, top);
                  return overlap >= minVertical && line.length >= minVertical;
                })
                .map((line) => line.position)
                .toList()
              ..sort();
        final xs = _dedupePositions(
          candidates,
          options.lineTolerance.toDouble(),
        );
        if (xs.length - 1 < options.minColumns) continue;
        result.add(
          _GridTable(
            left: left,
            right: right,
            top: top,
            bottom: bottom,
            xs: xs,
            ys: List<double>.of(subgroup),
          ),
        );
      }
    }
    return result;
  }

  static List<double> _dedupePositions(
    Iterable<double> positions,
    double tolerance,
  ) {
    final sorted = positions.toList()..sort();
    final result = <double>[];
    for (final position in sorted) {
      if (result.isEmpty || (position - result.last).abs() > tolerance) {
        result.add(position);
      } else {
        result[result.length - 1] = (result.last + position) / 2;
      }
    }
    return result;
  }

  static double _average(Iterable<double> values) {
    var sum = 0.0;
    var count = 0;
    for (final value in values) {
      sum += value;
      count++;
    }
    return count == 0 ? 0 : sum / count;
  }

  static _BuiltTable? _buildGridTable(
    _GridTable grid,
    List<OcrTextBlock> blocks,
    List<int> indices,
    Set<int> used,
    TableExtractOptions options,
  ) {
    final rowCount = grid.ys.length - 1;
    final colCount = grid.xs.length - 1;
    if (rowCount < options.minRows || colCount < options.minColumns) {
      return null;
    }
    final cells = List<List<List<OcrTextBlock>>>.generate(
      rowCount,
      (_) =>
          List<List<OcrTextBlock>>.generate(colCount, (_) => <OcrTextBlock>[]),
    );
    final usedInTable = <int>[];
    final tolerance = options.lineTolerance.toDouble() + 1.0;
    for (final index in indices) {
      if (used.contains(index)) continue;
      final block = blocks[index];
      if (!_finiteBlock(block)) continue;
      final centerX = block.centerX;
      final centerY = block.centerY;
      if (centerX < grid.left - tolerance ||
          centerX > grid.right + tolerance ||
          centerY < grid.top - tolerance ||
          centerY > grid.bottom + tolerance) {
        continue;
      }
      var row = _intervalIndex(grid.ys, centerY);
      var col = _intervalIndex(grid.xs, centerX);
      if (row < 0 || col < 0) {
        final fallback = _bestOverlapCell(grid, block);
        if (fallback == null) continue;
        row = fallback.$1;
        col = fallback.$2;
      }
      cells[row][col].add(block);
      used.add(index);
      usedInTable.add(index);
    }
    if (usedInTable.isEmpty) return null;
    final rows = <List<String>>[];
    final rects = <List<CellRect>>[];
    for (var r = 0; r < rowCount; r++) {
      final values = <String>[];
      final rowRects = <CellRect>[];
      for (var c = 0; c < colCount; c++) {
        values.add(_joinCellBlocks(cells[r][c]));
        rowRects.add((
          left: grid.xs[c],
          right: grid.xs[c + 1],
          top: grid.ys[r],
          bottom: grid.ys[r + 1],
        ));
      }
      rows.add(values);
      rects.add(rowRects);
    }
    final pageIndex = blocks[usedInTable.first].pageIndex;
    return _BuiltTable(
      table: ExtractedTable(
        pageIndex: pageIndex,
        rows: rows,
        cellRects: rects,
        confidence: _confidence(usedInTable.map((index) => blocks[index]), 0.9),
      ),
      top: grid.top,
      left: grid.left,
      usedIndices: usedInTable,
    );
  }

  static int _intervalIndex(List<double> bounds, double value) {
    for (var i = 0; i < bounds.length - 1; i++) {
      if (value >= bounds[i] && value <= bounds[i + 1]) return i;
    }
    return -1;
  }

  static (int, int)? _bestOverlapCell(_GridTable grid, OcrTextBlock block) {
    final left = math.min(block.left, block.right);
    final right = math.max(block.left, block.right);
    final top = math.min(block.top, block.bottom);
    final bottom = math.max(block.top, block.bottom);
    final blockArea = math.max(1.0, (right - left) * (bottom - top));
    var bestRow = -1;
    var bestCol = -1;
    var bestArea = 0.0;
    for (var r = 0; r < grid.ys.length - 1; r++) {
      for (var c = 0; c < grid.xs.length - 1; c++) {
        final overlapX =
            math.min(right, grid.xs[c + 1]) - math.max(left, grid.xs[c]);
        final overlapY =
            math.min(bottom, grid.ys[r + 1]) - math.max(top, grid.ys[r]);
        if (overlapX <= 0 || overlapY <= 0) continue;
        final area = overlapX * overlapY;
        if (area > bestArea) {
          bestArea = area;
          bestRow = r;
          bestCol = c;
        }
      }
    }
    if (bestArea <= 0 || bestArea < 0.2 * blockArea) return null;
    return (bestRow, bestCol);
  }

  static List<_BuiltTable> _detectBorderless(
    List<OcrTextBlock> blocks,
    List<int> indices,
    TableExtractOptions options,
  ) {
    if (indices.length < options.minRows * options.minColumns ||
        indices.length < 2) {
      return const <_BuiltTable>[];
    }
    final rows = _groupIndicesIntoRows(blocks, indices);
    if (rows.length < options.minRows) return const <_BuiltTable>[];
    final heights = rows.map((row) => row.height).toList()..sort();
    final medianHeight = heights[heights.length ~/ 2];
    final gaps = <double>[];
    for (var i = 1; i < rows.length; i++) {
      gaps.add(rows[i].top - rows[i - 1].bottom);
    }
    var splitThreshold = math.max(3 * medianHeight, 24.0);
    if (gaps.isNotEmpty) {
      final sortedGaps = List<double>.of(gaps)..sort();
      splitThreshold = math.max(
        splitThreshold,
        3 * sortedGaps[sortedGaps.length ~/ 2],
      );
    }
    final groups = <List<_IndexRow>>[];
    var current = <_IndexRow>[rows.first];
    for (var i = 1; i < rows.length; i++) {
      final gap = rows[i].top - rows[i - 1].bottom;
      if (gap > splitThreshold) {
        groups.add(current);
        current = <_IndexRow>[rows[i]];
      } else {
        current.add(rows[i]);
      }
    }
    groups.add(current);
    final built = <_BuiltTable>[];
    for (final group in groups) {
      if (group.length < options.minRows) continue;
      final table = _buildBorderlessTable(blocks, group, options);
      if (table != null) built.add(table);
    }
    return built;
  }

  static _BuiltTable? _buildBorderlessTable(
    List<OcrTextBlock> blocks,
    List<_IndexRow> rows,
    TableExtractOptions options,
  ) {
    final allIndices = <int>[];
    for (final row in rows) {
      allIndices.addAll(row.indices);
    }
    if (allIndices.isEmpty) return null;

    final columns = <_ColumnCluster>[];
    final sortedIndices = List<int>.of(allIndices)
      ..sort((a, b) {
        final byLeft = blocks[a].left.compareTo(blocks[b].left);
        if (byLeft != 0) return byLeft;
        return blocks[a].top.compareTo(blocks[b].top);
      });
    for (final index in sortedIndices) {
      final block = blocks[index];
      _ColumnCluster? best;
      var bestScore = 0.0;
      for (final column in columns) {
        final overlap =
            math.min(block.right, column.right) -
            math.max(block.left, column.left);
        final minWidth = math.min(
          math.max(1.0, block.width),
          math.max(1.0, column.width),
        );
        var score = overlap > 0 ? overlap / minWidth : 0.0;
        if (score == 0) {
          final centerDelta = (block.centerX - column.centerX).abs();
          final maxWidth = math.max(block.width, column.width);
          if (centerDelta <= 0.35 * maxWidth) {
            score = 0.1 * (1 - centerDelta / math.max(1.0, maxWidth));
          }
        }
        if (score > bestScore) {
          bestScore = score;
          best = column;
        }
      }
      if (best != null) {
        best.add(index, block);
      } else {
        columns.add(_ColumnCluster(index, block));
      }
    }

    var hasMerged = true;
    while (hasMerged) {
      hasMerged = false;
      columns.sort((a, b) => a.left.compareTo(b.left));
      for (var i = 0; i < columns.length - 1; i++) {
        final first = columns[i];
        final second = columns[i + 1];
        final overlap =
            math.min(first.right, second.right) -
            math.max(first.left, second.left);
        final minWidth = math.min(first.width, second.width);
        if (minWidth > 0 && overlap > 0.5 * minWidth) {
          first.merge(second);
          columns.removeAt(i + 1);
          hasMerged = true;
          break;
        }
      }
    }
    columns.sort((a, b) => a.left.compareTo(b.left));
    if (columns.length < options.minColumns) return null;

    final columnOf = <int, int>{};
    for (var c = 0; c < columns.length; c++) {
      for (final index in columns[c].indices) {
        columnOf[index] = c;
      }
    }
    final matrix = List<List<List<OcrTextBlock>>>.generate(
      rows.length,
      (_) => List<List<OcrTextBlock>>.generate(
        columns.length,
        (_) => <OcrTextBlock>[],
      ),
    );
    var multiColumnRows = 0;
    for (var r = 0; r < rows.length; r++) {
      final usedColumns = <int>{};
      for (final index in rows[r].indices) {
        final column = columnOf[index];
        if (column == null) continue;
        matrix[r][column].add(blocks[index]);
        usedColumns.add(column);
      }
      if (usedColumns.length >= 2) multiColumnRows++;
    }
    if (multiColumnRows < options.minRows) return null;

    final totalLength = allIndices.fold<int>(
      0,
      (sum, index) => sum + blocks[index].text.trim().length,
    );
    final averageLength = totalLength / allIndices.length;
    final columnsSeparated = _columnsSeparated(columns);
    final strongGrid =
        columns.length >= 3 ||
        (columns.length == 2 &&
            rows.length >= 3 &&
            multiColumnRows >= 3 &&
            columnsSeparated);
    if (averageLength >= options.proseAverageLength) {
      if (!strongGrid || !columnsSeparated) return null;
    }

    final resultRows = <List<String>>[];
    final rects = <List<CellRect>>[];
    for (var r = 0; r < rows.length; r++) {
      final values = <String>[];
      final rowRects = <CellRect>[];
      for (var c = 0; c < columns.length; c++) {
        final cellBlocks = matrix[r][c];
        values.add(_joinCellBlocks(cellBlocks));
        if (cellBlocks.isEmpty) {
          rowRects.add((
            left: columns[c].left,
            right: columns[c].right,
            top: rows[r].top,
            bottom: rows[r].bottom,
          ));
        } else {
          rowRects.add((
            left: cellBlocks
                .map((block) => math.min(block.left, block.right))
                .reduce(math.min),
            right: cellBlocks
                .map((block) => math.max(block.left, block.right))
                .reduce(math.max),
            top: cellBlocks
                .map((block) => math.min(block.top, block.bottom))
                .reduce(math.min),
            bottom: cellBlocks
                .map((block) => math.max(block.top, block.bottom))
                .reduce(math.max),
          ));
        }
      }
      resultRows.add(values);
      rects.add(rowRects);
    }
    final pageIndex = blocks[allIndices.first].pageIndex;
    return _BuiltTable(
      table: ExtractedTable(
        pageIndex: pageIndex,
        rows: resultRows,
        cellRects: rects,
        confidence: _confidence(allIndices.map((index) => blocks[index]), 0.75),
      ),
      top: rows.first.top,
      left: columns.first.left,
      usedIndices: allIndices,
    );
  }

  static bool _columnsSeparated(List<_ColumnCluster> columns) {
    for (var i = 0; i < columns.length - 1; i++) {
      if (columns[i + 1].left < columns[i].right) return false;
    }
    return true;
  }

  static List<_IndexRow> _groupIndicesIntoRows(
    List<OcrTextBlock> blocks,
    List<int> indices,
  ) {
    final sorted = List<int>.of(indices)
      ..sort((a, b) {
        final blockA = blocks[a];
        final blockB = blocks[b];
        final byTop = blockA.top.compareTo(blockB.top);
        if (byTop != 0) return byTop;
        return blockA.left.compareTo(blockB.left);
      });
    final rows = <_IndexRow>[];
    for (final index in sorted) {
      final block = blocks[index];
      final height = math.max(1.0, block.height);
      _IndexRow? best;
      var bestScore = double.negativeInfinity;
      for (final row in rows) {
        final overlap =
            math.min(block.bottom, row.bottom) - math.max(block.top, row.top);
        if (overlap <= 0) continue;
        final minHeight = math.min(height, row.height);
        final ratio = overlap / minHeight;
        final centerDelta = (block.centerY - row.centerY).abs();
        final sameRow =
            ratio >= 0.5 || (ratio >= 0.25 && centerDelta <= 0.5 * minHeight);
        if (!sameRow) continue;
        final score = ratio - centerDelta / math.max(1.0, minHeight);
        if (score > bestScore) {
          bestScore = score;
          best = row;
        }
      }
      if (best != null) {
        best.add(index, block);
      } else {
        rows.add(_IndexRow(index, block));
      }
    }
    rows.sort((a, b) {
      final byTop = a.top.compareTo(b.top);
      if (byTop != 0) return byTop;
      return a.centerY.compareTo(b.centerY);
    });
    return rows;
  }

  static List<List<OcrTextBlock>> _groupBlocksIntoLines(
    List<OcrTextBlock> blocks,
  ) {
    final sorted = List<OcrTextBlock>.of(blocks)
      ..sort((a, b) {
        final byTop = a.top.compareTo(b.top);
        if (byTop != 0) return byTop;
        return a.left.compareTo(b.left);
      });
    final lines = <_BlockRow>[];
    for (final block in sorted) {
      final height = math.max(1.0, block.height);
      _BlockRow? best;
      var bestScore = double.negativeInfinity;
      for (final line in lines) {
        final overlap =
            math.min(block.bottom, line.bottom) - math.max(block.top, line.top);
        if (overlap <= 0) continue;
        final minHeight = math.min(height, line.height);
        final ratio = overlap / minHeight;
        final centerDelta = (block.centerY - line.centerY).abs();
        if (ratio >= 0.5 || (ratio >= 0.25 && centerDelta <= 0.5 * minHeight)) {
          final score = ratio - centerDelta / math.max(1.0, minHeight);
          if (score > bestScore) {
            bestScore = score;
            best = line;
          }
        }
      }
      if (best != null) {
        best.add(block);
      } else {
        lines.add(_BlockRow(block));
      }
    }
    lines.sort((a, b) => a.top.compareTo(b.top));
    return lines.map((line) => line.blocks).toList(growable: false);
  }

  static String _joinCellBlocks(List<OcrTextBlock> blocks) {
    final valid = blocks
        .where((block) => block.text.trim().isNotEmpty)
        .toList(growable: false);
    if (valid.isEmpty) return '';
    final lines = _groupBlocksIntoLines(valid);
    final output = <String>[];
    final spacesBeforePunctuation = RegExp(r'\s+([,.;:!?)\]])');
    for (final line in lines) {
      final sorted = List<OcrTextBlock>.of(line)
        ..sort((a, b) => a.left.compareTo(b.left));
      if (sorted.length == 1) {
        final cleaned = _cleanCellText(sorted.first.text);
        if (cleaned.isNotEmpty) output.add(cleaned);
        continue;
      }
      final buffer = StringBuffer();
      for (final block in sorted) {
        final text = _cleanCellText(block.text).replaceAll('\n', ' ').trim();
        if (text.isEmpty) continue;
        if (buffer.isNotEmpty) buffer.write(' ');
        buffer.write(text);
      }
      final joined = _cleanCellText(
        buffer.toString().replaceAll(spacesBeforePunctuation, r'$1'),
      ).replaceAll('\n', ' ').trim();
      if (joined.isNotEmpty) output.add(joined);
    }
    return output.join('\n');
  }

  static String _cleanCellText(String text) {
    final normalized = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    return normalized
        .split('\n')
        .map((line) => line.replaceAll(RegExp(r'[ \t]+'), ' ').trim())
        .where((line) => line.isNotEmpty)
        .join('\n');
  }

  static bool _finiteBlock(OcrTextBlock block) {
    return block.left.isFinite &&
        block.right.isFinite &&
        block.top.isFinite &&
        block.bottom.isFinite;
  }

  static double _confidence(
    Iterable<OcrTextBlock> blocks,
    double geometricFallback,
  ) {
    final scores = <double>[];
    for (final block in blocks) {
      if (block.score > 0) {
        final normalized = block.score > 1 ? block.score / 100 : block.score;
        scores.add(normalized.clamp(0.0, 1.0).toDouble());
      }
    }
    if (scores.isEmpty) return geometricFallback;
    final sum = scores.fold<double>(0, (acc, value) => acc + value);
    return sum / scores.length;
  }
}

class _LineSegment {
  _LineSegment({
    required double position,
    required this.start,
    required this.end,
  }) : minPosition = position,
       maxPosition = position,
       _positionSum = position;

  double minPosition;
  double maxPosition;
  double _positionSum;
  int _count = 1;
  double start;
  double end;

  double get position => _positionSum / _count;
  double get length => end - start;

  void merge(_LineSegment other) {
    _positionSum += other.position;
    _count++;
    minPosition = math.min(minPosition, other.minPosition);
    maxPosition = math.max(maxPosition, other.maxPosition);
    start = math.min(start, other.start);
    end = math.max(end, other.end);
  }
}

class _HorizontalGroup {
  _HorizontalGroup(_LineSegment first) : lines = <_LineSegment>[first];

  final List<_LineSegment> lines;

  double get start =>
      lines.fold<double>(0, (sum, line) => sum + line.start) / lines.length;
  double get end =>
      lines.fold<double>(0, (sum, line) => sum + line.end) / lines.length;
  double get width => end - start;

  void add(_LineSegment line) => lines.add(line);
}

class _GridTable {
  const _GridTable({
    required this.left,
    required this.right,
    required this.top,
    required this.bottom,
    required this.xs,
    required this.ys,
  });

  final double left;
  final double right;
  final double top;
  final double bottom;
  final List<double> xs;
  final List<double> ys;
}

class _BuiltTable {
  const _BuiltTable({
    required this.table,
    required this.top,
    required this.left,
    required this.usedIndices,
  });

  final ExtractedTable table;
  final double top;
  final double left;
  final List<int> usedIndices;
}

class _IndexRow {
  _IndexRow(int index, OcrTextBlock block) {
    add(index, block);
  }

  final List<int> indices = <int>[];
  double _top = double.infinity;
  double _bottom = double.negativeInfinity;
  final List<double> _heights = <double>[];

  double get top => _top;
  double get bottom => _bottom;
  double get centerY => (_top + _bottom) / 2;

  double get height {
    final sorted = List<double>.of(_heights)..sort();
    return sorted[sorted.length ~/ 2];
  }

  void add(int index, OcrTextBlock block) {
    indices.add(index);
    _top = math.min(_top, math.min(block.top, block.bottom));
    _bottom = math.max(_bottom, math.max(block.top, block.bottom));
    _heights.add(math.max(1.0, block.height));
  }
}

class _ColumnCluster {
  _ColumnCluster(int index, OcrTextBlock block)
    : left = math.min(block.left, block.right),
      right = math.max(block.left, block.right),
      indices = <int>[index];

  double left;
  double right;
  final List<int> indices;

  double get width => right - left;
  double get centerX => (left + right) / 2;

  void add(int index, OcrTextBlock block) {
    indices.add(index);
    left = math.min(left, math.min(block.left, block.right));
    right = math.max(right, math.max(block.left, block.right));
  }

  void merge(_ColumnCluster other) {
    indices.addAll(other.indices);
    left = math.min(left, other.left);
    right = math.max(right, other.right);
  }
}

class _BlockRow {
  _BlockRow(OcrTextBlock block) {
    add(block);
  }

  final List<OcrTextBlock> blocks = <OcrTextBlock>[];
  double _top = double.infinity;
  double _bottom = double.negativeInfinity;
  final List<double> _heights = <double>[];

  double get top => _top;
  double get bottom => _bottom;
  double get centerY => (_top + _bottom) / 2;

  double get height {
    final sorted = List<double>.of(_heights)..sort();
    return sorted[sorted.length ~/ 2];
  }

  void add(OcrTextBlock block) {
    blocks.add(block);
    _top = math.min(_top, math.min(block.top, block.bottom));
    _bottom = math.max(_bottom, math.max(block.top, block.bottom));
    _heights.add(math.max(1.0, block.height));
  }
}
