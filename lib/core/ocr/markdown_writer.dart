import 'dart:math' as math;

import 'ocr_models.dart';
import 'table_extractor.dart';
import 'text_layout.dart';

/// Экспорт результата OCR в Markdown: заголовки h1–h4 по высоте/позиции,
/// списки, цитаты, абзацы и таблицы из [ExtractedTable] в виде pipe-таблиц.
abstract final class MarkdownWriter {
  static final RegExp _bulletPattern = RegExp(
    r'^(\s*)(?:[•●▪◦‣∙·]\s*|[-–—*]\s+)(.+)$',
  );
  static final RegExp _orderedPattern = RegExp(r'^(\s*)(\d+)[.)]\s+(.+)$');
  static final RegExp _listPattern = RegExp(
    r'^\s*(?:[•●▪◦‣∙·]\s*|[-–—*]\s+|\d+[.)]\s+)',
  );
  static final RegExp _quotePattern = RegExp(r'^\s*>\s?(.*)$');
  static final RegExp _sentenceEnding = RegExp(r'[.!?]$');

  static String fromOcrDocument(
    OcrDocumentResult doc, {
    TextLayoutEngine? layout,
    OcrTextLayoutMode? mode,
    List<ExtractedTable> tables = const <ExtractedTable>[],
  }) {
    final gapFactor = layout?.lineGapFactor ?? 0.6;
    if (!gapFactor.isFinite || gapFactor < 0) {
      throw ArgumentError.value(
        gapFactor,
        'layout.lineGapFactor',
        'Допустимо только неотрицательное конечное число',
      );
    }
    final effectiveMode = mode ?? layout?.mode;
    final allBlocks = doc.pages
        .expand((page) => page.blocks)
        .where((block) => block.text.trim().isNotEmpty && block.height > 0)
        .toList(growable: false);
    final medianHeight = _lowerMedian(
      allBlocks.map((block) => block.height).toList(growable: false),
    );
    final tablesByPage = <int, List<ExtractedTable>>{};
    for (final table in tables) {
      tablesByPage
          .putIfAbsent(table.pageIndex, () => <ExtractedTable>[])
          .add(table);
    }
    final usedPageIndexes = <int>{};
    final output = <String>[];
    for (
      var pagePosition = 0;
      pagePosition < doc.pages.length;
      pagePosition++
    ) {
      final page = doc.pages[pagePosition];
      usedPageIndexes.add(page.pageIndex);
      final List<String> pageBlocks;
      if (effectiveMode == null ||
          effectiveMode == OcrTextLayoutMode.singlePara) {
        pageBlocks = _pageToMarkdownBlocks(
          page,
          medianHeight,
          gapFactor,
          isFirstPage: pagePosition == 0,
        );
      } else {
        pageBlocks = _pageToMarkdownBlocksForMode(
          page,
          effectiveMode,
          medianHeight,
          gapFactor,
          isFirstPage: pagePosition == 0,
        );
      }
      output.addAll(pageBlocks);
      final pageTables = tablesByPage[page.pageIndex];
      if (pageTables != null) {
        for (final table in _sortTablesByPosition(pageTables)) {
          final markdown = _tableToMarkdown(table);
          if (markdown.isNotEmpty) output.add(markdown);
        }
      }
    }
    for (final entry in tablesByPage.entries) {
      if (usedPageIndexes.contains(entry.key)) continue;
      for (final table in _sortTablesByPosition(entry.value)) {
        final markdown = _tableToMarkdown(table);
        if (markdown.isNotEmpty) output.add(markdown);
      }
    }
    return output.join('\n\n').trim();
  }

  static double _lowerMedian(List<double> values) {
    if (values.isEmpty) return 0;
    final sorted = List<double>.of(values)..sort();
    return sorted[(sorted.length - 1) ~/ 2];
  }

  static List<ExtractedTable> _sortTablesByPosition(
    List<ExtractedTable> tables,
  ) {
    final indexed = <({int index, ExtractedTable table, double top})>[
      for (var i = 0; i < tables.length; i++)
        (index: i, table: tables[i], top: _tableTop(tables[i])),
    ];
    indexed.sort((a, b) {
      final byTop = a.top.compareTo(b.top);
      if (byTop != 0) return byTop;
      return a.index.compareTo(b.index);
    });
    return indexed.map((item) => item.table).toList(growable: false);
  }

  static double _tableTop(ExtractedTable table) {
    final rects = table.cellRects;
    if (rects == null || rects.isEmpty) return double.infinity;
    double? minTop;
    for (final row in rects) {
      for (final rect in row) {
        if (minTop == null || rect.top < minTop) minTop = rect.top;
      }
    }
    return minTop ?? double.infinity;
  }

  static List<String> _pageToMarkdownBlocks(
    OcrPageResult page,
    double medianHeight,
    double gapFactor, {
    required bool isFirstPage,
  }) {
    final lines = _buildLines(page.blocks);
    return _renderMarkdownLines(
      lines,
      medianHeight,
      gapFactor,
      isFirstPage: isFirstPage,
      allowParagraphMerge: true,
    );
  }

  static List<String> _pageToMarkdownBlocksForMode(
    OcrPageResult page,
    OcrTextLayoutMode mode,
    double medianHeight,
    double gapFactor, {
    required bool isFirstPage,
  }) {
    if (page.blocks.every((block) => block.text.trim().isEmpty)) {
      return const <String>[];
    }
    if (mode == OcrTextLayoutMode.none) {
      final lines = <_MarkLine>[];
      for (final block in page.blocks) {
        final text = _cleanInline(
          block.text.replaceAll(RegExp(r'[\r\n\t]+'), ' '),
        );
        if (text.isEmpty) continue;
        lines.add(
          _MarkLine(
            text: text,
            top: block.top,
            bottom: block.bottom,
            left: block.left,
            right: block.right,
            height: math.max(1.0, block.height),
          ),
        );
      }
      return _renderMarkdownLines(
        lines,
        medianHeight,
        gapFactor,
        isFirstPage: isFirstPage,
        allowParagraphMerge: false,
      );
    }
    if (mode == OcrTextLayoutMode.singleCode) {
      final groups = TextLayoutEngine.layoutGroups(
        page,
        mode,
        lineGapFactor: gapFactor,
      );
      final blocks = <String>[];
      for (final group in groups) {
        final code = group.text.trimRight();
        if (code.trim().isEmpty) continue;
        blocks.add(_fencedCodeBlock(code));
      }
      return blocks;
    }
    final groups = TextLayoutEngine.layoutGroups(
      page,
      mode,
      lineGapFactor: gapFactor,
    );
    final blocks = <String>[];
    for (var groupIndex = 0; groupIndex < groups.length; groupIndex++) {
      final group = groups[groupIndex];
      final useGroupText =
          mode == OcrTextLayoutMode.singleNone ||
          mode == OcrTextLayoutMode.multiNone;
      final allowMerge = mode == OcrTextLayoutMode.multiPara && !useGroupText;
      List<_MarkLine> lines;
      if (useGroupText) {
        final line = _markLineFromGroupText(group);
        if (line == null) continue;
        lines = <_MarkLine>[line];
      } else {
        lines = group.lines
            .map(_markLineFromLayout)
            .where((line) => line.text.isNotEmpty)
            .toList(growable: false);
        if (lines.isEmpty) continue;
      }
      blocks.addAll(
        _renderMarkdownLines(
          lines,
          medianHeight,
          gapFactor,
          isFirstPage: isFirstPage && groupIndex == 0,
          allowParagraphMerge: allowMerge,
        ),
      );
    }
    return blocks;
  }

  static _MarkLine _markLineFromLayout(OcrLayoutLine line) {
    return _MarkLine(
      text: _cleanInline(line.text),
      top: line.top,
      bottom: line.bottom,
      left: line.left,
      right: line.right,
      height: math.max(1.0, line.height),
    );
  }

  static _MarkLine? _markLineFromGroupText(OcrLayoutGroup group) {
    final text = _cleanInline(group.text);
    if (text.isEmpty) return null;
    if (group.lines.isEmpty) {
      return _MarkLine(
        text: text,
        top: 0,
        bottom: 1,
        left: 0,
        right: 1,
        height: 1,
      );
    }
    var left = double.infinity;
    var top = double.infinity;
    var right = double.negativeInfinity;
    var bottom = double.negativeInfinity;
    var height = 1.0;
    for (final line in group.lines) {
      left = math.min(left, line.left);
      top = math.min(top, line.top);
      right = math.max(right, line.right);
      bottom = math.max(bottom, line.bottom);
      height = math.max(height, line.height);
    }
    return _MarkLine(
      text: text,
      top: top,
      bottom: bottom,
      left: left,
      right: right,
      height: height,
    );
  }

  static String _fencedCodeBlock(String code) {
    var longestRun = 0;
    for (final match in RegExp(r'`+').allMatches(code)) {
      if (match.group(0)!.length > longestRun) {
        longestRun = match.group(0)!.length;
      }
    }
    final fence = '`' * math.max(3, longestRun + 1);
    return '$fence\n$code\n$fence';
  }

  static List<String> _renderMarkdownLines(
    List<_MarkLine> lines,
    double medianHeight,
    double gapFactor, {
    required bool isFirstPage,
    required bool allowParagraphMerge,
  }) {
    if (lines.isEmpty) return const <String>[];
    final blocks = <String>[];
    var index = 0;
    while (index < lines.length) {
      final line = lines[index];
      final heading = _headingOf(
        line,
        medianHeight,
        isFirstLine: isFirstPage && index == 0,
      );
      if (heading != null) {
        blocks.add('${'#' * heading.level} ${heading.text}');
        index++;
        continue;
      }
      if (_quotePattern.hasMatch(line.text)) {
        final quoteLines = <String>[];
        var next = index;
        while (next < lines.length &&
            _quotePattern.hasMatch(lines[next].text)) {
          final match = _quotePattern.firstMatch(lines[next].text)!;
          final content = _cleanInline(match.group(1) ?? '');
          if (content.isNotEmpty) quoteLines.add('> $content');
          next++;
        }
        if (quoteLines.isNotEmpty) blocks.add(quoteLines.join('\n'));
        index = next;
        continue;
      }
      if (_isListLine(line.text)) {
        final runLines = <String>[line.text];
        var next = index + 1;
        while (next < lines.length) {
          final current = lines[next];
          if (_headingOf(current, medianHeight, isFirstLine: false) != null) {
            break;
          }
          if (_quotePattern.hasMatch(current.text)) break;
          if (_isListLine(current.text)) {
            runLines.add(current.text);
            next++;
            continue;
          }
          if (!allowParagraphMerge) break;
          final gap = current.top - lines[next - 1].bottom;
          final averageHeight = math.max(
            1.0,
            (current.height + lines[next - 1].height) / 2,
          );
          if (gap > gapFactor * averageHeight) break;
          runLines.add(current.text);
          next++;
        }
        final normalized = TextLayoutEngine.normalizeParagraphs(
          runLines.join('\n'),
        );
        final items = <String>[];
        for (final rawItem in normalized.split('\n')) {
          final item = rawItem.trim();
          if (item.isEmpty) continue;
          final markdown = _listItemToMarkdown(item);
          if (markdown != null) {
            items.add(markdown);
          } else if (items.isNotEmpty) {
            items[items.length - 1] = '${items.last} ${_cleanInline(item)}';
          } else {
            items.add(_cleanInline(item));
          }
        }
        if (items.isNotEmpty) blocks.add(items.join('\n'));
        index = next;
        continue;
      }
      final paragraphLines = <String>[line.text];
      var next = index + 1;
      while (allowParagraphMerge && next < lines.length) {
        final current = lines[next];
        if (_headingOf(current, medianHeight, isFirstLine: false) != null) {
          break;
        }
        if (_quotePattern.hasMatch(current.text)) break;
        if (_isListLine(current.text)) break;
        final gap = current.top - lines[next - 1].bottom;
        final averageHeight = math.max(
          1.0,
          (current.height + lines[next - 1].height) / 2,
        );
        if (gap > gapFactor * averageHeight) break;
        paragraphLines.add(current.text);
        next++;
      }
      final normalized = TextLayoutEngine.normalizeParagraphs(
        paragraphLines.join('\n'),
      );
      if (normalized.isNotEmpty) blocks.add(normalized);
      index = next;
    }
    return blocks;
  }

  static _HeadingInfo? _headingOf(
    _MarkLine line,
    double medianHeight, {
    required bool isFirstLine,
  }) {
    final text = _cleanInline(line.text);
    if (text.isEmpty) return null;
    if (_isListLine(text) || _quotePattern.hasMatch(text)) return null;
    if (text.length > 120) return null;
    final ratio = medianHeight > 0 ? line.height / medianHeight : 1.0;
    var level = 0;
    if (ratio >= 2.2) {
      level = 1;
    } else if (ratio >= 1.6) {
      level = 2;
    } else if (ratio >= 1.3) {
      level = 3;
    } else if (ratio >= 1.12) {
      level = 4;
    }
    if (isFirstLine &&
        ratio >= 1.08 &&
        text.length <= 80 &&
        !text.endsWith('.') &&
        !text.endsWith(',')) {
      final topLevel = ratio >= 1.8 ? 1 : (ratio >= 1.25 ? 2 : 3);
      if (level == 0 || topLevel < level) level = topLevel;
    }
    if (level == 0) return null;
    if (text.length > 60 && text.endsWith('.')) return null;
    if (text.length > 80 && _sentenceEnding.hasMatch(text)) return null;
    return _HeadingInfo(level, text);
  }

  static bool _isListLine(String text) => _listPattern.hasMatch(text);

  static String? _listItemToMarkdown(String line) {
    final bullet = _bulletPattern.firstMatch(line);
    if (bullet != null) {
      final content = _cleanInline(bullet.group(2) ?? '');
      if (content.isEmpty) return null;
      return '- $content';
    }
    final ordered = _orderedPattern.firstMatch(line);
    if (ordered != null) {
      final content = _cleanInline(ordered.group(3) ?? '');
      if (content.isEmpty) return null;
      return '${ordered.group(2)}. $content';
    }
    return null;
  }

  static String _tableToMarkdown(ExtractedTable table) {
    final rows = table.rows;
    if (rows.isEmpty) return '';
    var columnCount = 0;
    var hasContent = false;
    for (final row in rows) {
      columnCount = math.max(columnCount, row.length);
      for (final cell in row) {
        if (cell.trim().isNotEmpty) hasContent = true;
      }
    }
    if (columnCount == 0 || !hasContent) return '';
    List<String> formatRow(List<String> row) {
      return <String>[
        for (var c = 0; c < columnCount; c++)
          _escapeTableCell(c < row.length ? row[c] : ''),
      ];
    }

    final header = formatRow(rows.first);
    final lines = <String>[
      '| ${header.join(' | ')} |',
      '| ${List<String>.filled(columnCount, '---').join(' | ')} |',
    ];
    for (var r = 1; r < rows.length; r++) {
      lines.add('| ${formatRow(rows[r]).join(' | ')} |');
    }
    return lines.join('\n');
  }

  static String _escapeTableCell(String value) {
    var text = value
        .replaceAll('\r\n', ' ')
        .replaceAll('\r', ' ')
        .replaceAll('\n', ' ');
    text = text.replaceAll(RegExp(r'[ \t]+'), ' ').trim();
    text = text.replaceAll(r'\', r'\\');
    text = text.replaceAll('|', r'\|');
    return text;
  }

  static List<_MarkLine> _buildLines(List<OcrTextBlock> blocks) {
    final sorted =
        blocks
            .where((block) => block.text.trim().isNotEmpty)
            .toList(growable: false)
          ..sort((a, b) {
            final byTop = a.top.compareTo(b.top);
            if (byTop != 0) return byTop;
            return a.left.compareTo(b.left);
          });
    final accumulators = <_MarkLineAccumulator>[];
    for (final block in sorted) {
      final height = math.max(1.0, block.height);
      _MarkLineAccumulator? best;
      var bestScore = double.negativeInfinity;
      for (final accumulator in accumulators) {
        final overlap =
            math.min(block.bottom, accumulator.bottom) -
            math.max(block.top, accumulator.top);
        if (overlap <= 0) continue;
        final minHeight = math.min(height, accumulator.height);
        final ratio = overlap / minHeight;
        final centerDelta = (block.centerY - accumulator.centerY).abs();
        final sameLine =
            ratio >= 0.5 || (ratio >= 0.25 && centerDelta <= 0.5 * minHeight);
        if (!sameLine) continue;
        final score = ratio - centerDelta / math.max(1.0, minHeight);
        if (score > bestScore) {
          bestScore = score;
          best = accumulator;
        }
      }
      if (best != null) {
        best.add(block);
      } else {
        accumulators.add(_MarkLineAccumulator(block));
      }
    }
    final lines =
        accumulators
            .map((accumulator) => accumulator.build())
            .where((line) => line.text.isNotEmpty)
            .toList()
          ..sort((a, b) {
            final byTop = a.top.compareTo(b.top);
            if (byTop != 0) return byTop;
            return a.left.compareTo(b.left);
          });
    return lines;
  }

  static String _cleanInline(String text) {
    var result = text.replaceAll(RegExp(r'\s+'), ' ');
    result = result.replaceAllMapped(
      RegExp(r'\s+([,.;:!?)\]»])'),
      (match) => match.group(1)!,
    );
    result = result.replaceAllMapped(
      RegExp(r'([(\[«])\s+'),
      (match) => match.group(1)!,
    );
    return result.trim();
  }
}

/// Псевдоним [MarkdownWriter] для вызывающего кода экспорта.
abstract final class MarkdownExport {
  static String fromOcrDocument(
    OcrDocumentResult doc, {
    TextLayoutEngine? layout,
    OcrTextLayoutMode? mode,
    List<ExtractedTable> tables = const <ExtractedTable>[],
  }) {
    return MarkdownWriter.fromOcrDocument(
      doc,
      layout: layout,
      mode: mode,
      tables: tables,
    );
  }
}

class _HeadingInfo {
  const _HeadingInfo(this.level, this.text);

  final int level;
  final String text;
}

class _MarkLine {
  const _MarkLine({
    required this.text,
    required this.top,
    required this.bottom,
    required this.left,
    required this.right,
    required this.height,
  });

  final String text;
  final double top;
  final double bottom;
  final double left;
  final double right;
  final double height;
}

class _MarkLineAccumulator {
  _MarkLineAccumulator(OcrTextBlock first) {
    add(first);
  }

  final List<OcrTextBlock> _blocks = <OcrTextBlock>[];
  double _top = double.infinity;
  double _bottom = double.negativeInfinity;
  double _left = double.infinity;
  double _right = double.negativeInfinity;
  double _maxHeight = 1;

  double get top => _top;
  double get bottom => _bottom;
  double get centerY => (_top + _bottom) / 2;
  double get height => _maxHeight;

  void add(OcrTextBlock block) {
    _blocks.add(block);
    _top = math.min(_top, block.top);
    _bottom = math.max(_bottom, block.bottom);
    _left = math.min(_left, block.left);
    _right = math.max(_right, block.right);
    _maxHeight = math.max(_maxHeight, math.max(1.0, block.height));
  }

  _MarkLine build() {
    final ordered = List<OcrTextBlock>.of(_blocks)
      ..sort((a, b) {
        final byLeft = a.left.compareTo(b.left);
        if (byLeft != 0) return byLeft;
        return a.top.compareTo(b.top);
      });
    final buffer = StringBuffer();
    for (final block in ordered) {
      final fragment = MarkdownWriter._cleanInline(
        block.text.replaceAll(RegExp(r'[\r\n\t]+'), ' '),
      );
      if (fragment.isEmpty) continue;
      if (buffer.isNotEmpty) buffer.write(' ');
      buffer.write(fragment);
    }
    return _MarkLine(
      text: MarkdownWriter._cleanInline(buffer.toString()),
      top: _top,
      bottom: _bottom,
      left: _left,
      right: _right,
      height: height,
    );
  }
}
