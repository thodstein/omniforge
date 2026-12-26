import 'dart:math' as math;

import 'ocr_models.dart';

/// Постобработка текста OCR: геометрическая сборка строк и абзацев,
/// устранение искусственных переносов, склейка дефисных слов и сохранение
/// списков/пустых строк.
///
/// Методы [reflow] и [normalizeParagraphs] статические; экземпляр класса
/// хранит настройки (например, [lineGapFactor]) для передачи в экспортёры
/// вроде Markdown.
class TextLayoutEngine {
  const TextLayoutEngine({this.lineGapFactor = 0.6});

  /// Порог разрыва абзаца как доля средней высоты строки.
  final double lineGapFactor;

  static const String _softHyphen = '\u00AD';

  /// Частицы и приставки, которые образуют составные слова с дефисом
  /// (`из-за`, `по-моему`, `кто-нибудь`, `во-первых` и т. п.). При переносе
  /// строки дефис после них сохраняется.
  static const Set<String> _hyphenatedParticles = <String>{
    'без',
    'бес',
    'в',
    'во',
    'все',
    'всё',
    'где',
    'до',
    'за',
    'из',
    'к',
    'как',
    'какая',
    'какие',
    'каких',
    'какой',
    'какое',
    'каком',
    'которое',
    'который',
    'которые',
    'которых',
    'ко',
    'кое',
    'кто',
    'куда',
    'либо',
    'на',
    'над',
    'надо',
    'не',
    'ни',
    'нибудь',
    'об',
    'обо',
    'от',
    'ото',
    'по',
    'под',
    'подо',
    'почему',
    'со',
    'с',
    'сколько',
    'столько',
    'таки',
    'такая',
    'такие',
    'такой',
    'такое',
    'то',
    'чей',
    'чья',
    'чьи',
    'что',
    'чтобы',
    'зачем',
    'откуда',
    'отчего',
    'потому',
    'поэтому',
  };

  static final RegExp _listLinePattern = RegExp(
    r'^\s*(?:[•●▪◦‣∙·]\s*|[-–—*](?:\s+|$)|\d+[.)](?:\s+|$))',
  );

  static final RegExp _spacesBeforePunctuation = RegExp(r'\s+([,.;:!?)\]»”])');
  static final RegExp _spacesAfterOpening = RegExp(r'([(\[«“])\s+');
  static final RegExp _multipleSpaces = RegExp(r'\s+');
  static final RegExp _trailingHyphenToken = RegExp(
    r'([A-Za-zА-Яа-яЁё0-9]+)-$',
  );
  static final RegExp _digits = RegExp(r'[0-9]');
  static final RegExp _blankLineSeparator = RegExp(r'\n[ \t]*\n+');

  /// Собирает аккуратный текст страницы из OCR-блоков по геометрии:
  /// строки объединяются в абзацы по вертикальному зазору
  /// ([lineGapFactor] от высоты строки), переносы и дефисы склеиваются,
  /// списки сохраняют построчное расположение.
  static String reflow(OcrPageResult page, {double lineGapFactor = 0.6}) {
    if (!lineGapFactor.isFinite || lineGapFactor < 0) {
      throw ArgumentError.value(
        lineGapFactor,
        'lineGapFactor',
        'Допустимо только неотрицательное конечное число',
      );
    }
    final blocks = page.blocks
        .where((block) => block.text.trim().isNotEmpty)
        .toList(growable: false);
    if (blocks.isEmpty) return '';
    final lines = _buildLines(blocks);
    if (lines.isEmpty) return '';
    final resultBlocks = <_ReflowBlock>[];
    var index = 0;
    while (index < lines.length) {
      final line = lines[index];
      if (_isListLine(line.text)) {
        var listItem = line.text;
        var next = index + 1;
        while (next < lines.length && !_isListLine(lines[next].text)) {
          if (!_insideSameParagraph(
            lines[next - 1],
            lines[next],
            lineGapFactor,
          )) {
            break;
          }
          listItem = _mergeWrappedLines(<String>[listItem, lines[next].text]);
          next++;
        }
        if (listItem.isNotEmpty) {
          resultBlocks.add(_ReflowBlock(listItem, isList: true));
        }
        index = next;
        continue;
      }
      final paragraphLines = <String>[line.text];
      var next = index + 1;
      while (next < lines.length && !_isListLine(lines[next].text)) {
        if (!_insideSameParagraph(
          lines[next - 1],
          lines[next],
          lineGapFactor,
        )) {
          break;
        }
        paragraphLines.add(lines[next].text);
        next++;
      }
      final merged = _mergeWrappedLines(paragraphLines);
      if (merged.isNotEmpty) {
        resultBlocks.add(_ReflowBlock(merged, isList: false));
      }
      index = next;
    }
    return _assembleReflow(resultBlocks);
  }

  /// Нормализует сырой многострочный текст: убирает мягкие переносы,
  /// склеивает переносы строк (включая дефисные) в абзацах, одиночные
  /// переводы строк превращает в пробел, кроме списков, а пустые строки
  /// сохраняет как разделители абзацев (`\n\n`).
  static String normalizeParagraphs(String text) {
    final normalized = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    if (normalized.trim().isEmpty) return '';
    final rawBlocks = normalized.split(_blankLineSeparator);
    final outputBlocks = <String>[];
    for (final rawBlock in rawBlocks) {
      final lines = rawBlock
          .split('\n')
          .map((line) => line.trim())
          .where((line) => line.isNotEmpty)
          .toList(growable: false);
      if (lines.isEmpty) continue;
      final parts = <String>[];
      final paragraphLines = <String>[];
      final listItems = <String>[];

      void flushParagraph() {
        if (paragraphLines.isEmpty) return;
        final merged = _mergeWrappedLines(paragraphLines);
        paragraphLines.clear();
        if (merged.isNotEmpty) parts.add(merged);
      }

      void flushList() {
        if (listItems.isEmpty) return;
        parts.add(listItems.join('\n'));
        listItems.clear();
      }

      for (final line in lines) {
        if (_isListLine(line)) {
          flushParagraph();
          listItems.add(line);
        } else if (listItems.isNotEmpty) {
          final previous = listItems.removeLast();
          listItems.add(_mergeWrappedLines(<String>[previous, line]));
        } else {
          paragraphLines.add(line);
        }
      }
      flushParagraph();
      flushList();
      if (parts.isNotEmpty) outputBlocks.add(parts.join('\n'));
    }
    return outputBlocks.join('\n\n').trim();
  }

  static String _assembleReflow(List<_ReflowBlock> blocks) {
    final buffer = StringBuffer();
    for (var i = 0; i < blocks.length; i++) {
      if (i > 0) {
        final bothList = blocks[i].isList && blocks[i - 1].isList;
        buffer.write(bothList ? '\n' : '\n\n');
      }
      buffer.write(blocks[i].text);
    }
    return buffer.toString();
  }

  static bool _insideSameParagraph(
    _Line previous,
    _Line next,
    double lineGapFactor,
  ) {
    final gap = next.top - previous.bottom;
    final averageHeight = math.max(1.0, (previous.height + next.height) / 2);
    return gap <= lineGapFactor * averageHeight;
  }

  static List<_Line> _buildLines(List<OcrTextBlock> blocks) {
    final sorted = List<OcrTextBlock>.of(blocks)
      ..sort((a, b) {
        final byTop = a.top.compareTo(b.top);
        if (byTop != 0) return byTop;
        return a.left.compareTo(b.left);
      });
    final accumulators = <_LineAccumulator>[];
    for (final block in sorted) {
      final height = math.max(1.0, block.height);
      _LineAccumulator? best;
      var bestScore = double.negativeInfinity;
      for (final accumulator in accumulators) {
        final overlap =
            math.min(block.bottom, accumulator.bottom) -
            math.max(block.top, accumulator.top);
        if (overlap <= 0) continue;
        final minHeight = math.min(height, accumulator.height);
        final overlapRatio = overlap / minHeight;
        final centerDelta = (block.centerY - accumulator.centerY).abs();
        final sameLine =
            overlapRatio >= 0.5 ||
            (overlapRatio >= 0.25 && centerDelta <= 0.5 * minHeight);
        if (!sameLine) continue;
        final score = overlapRatio - centerDelta / math.max(1.0, minHeight);
        if (score > bestScore) {
          bestScore = score;
          best = accumulator;
        }
      }
      if (best != null) {
        best.add(block);
      } else {
        accumulators.add(_LineAccumulator(block));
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

  static bool _isListLine(String text) => _listLinePattern.hasMatch(text);

  static String _mergeWrappedLines(List<String> lines) {
    var result = '';
    for (final rawLine in lines) {
      var line = rawLine.trim();
      if (line.isEmpty) continue;
      final endsSoft = line.endsWith(_softHyphen);
      if (endsSoft) line = line.substring(0, line.length - 1);
      line = line.replaceAll(_softHyphen, '');
      if (endsSoft) line = '$line$_softHyphen';
      if (result.isEmpty) {
        result = line;
        continue;
      }
      if (result.endsWith(_softHyphen)) {
        result = result.substring(0, result.length - 1) + line;
        continue;
      }
      if (result.endsWith('-')) {
        final match = _trailingHyphenToken.firstMatch(result);
        final previous = match?.group(1)?.toLowerCase() ?? '';
        final firstLetter = _firstLetter(line);
        final startsUpper = firstLetter != null && _isUpperLetter(firstLetter);
        final keepHyphen =
            previous.isEmpty ||
            _hyphenatedParticles.contains(previous) ||
            _digits.hasMatch(previous) ||
            startsUpper;
        if (keepHyphen) {
          result = '$result$line';
        } else {
          result = result.substring(0, result.length - 1) + line;
        }
        continue;
      }
      result = '$result $line';
    }
    return _normalizeInline(result).replaceAll(_softHyphen, '');
  }

  static String _normalizeInline(String text) {
    var result = text.replaceAll(_multipleSpaces, ' ');
    result = result.replaceAllMapped(
      _spacesBeforePunctuation,
      (match) => match.group(1)!,
    );
    result = result.replaceAllMapped(
      _spacesAfterOpening,
      (match) => match.group(1)!,
    );
    return result.trim();
  }

  static int? _firstLetter(String text) {
    for (final rune in text.runes) {
      if (rune == 0x20 || rune == 0x09 || rune == 0xA0) continue;
      if (rune == 0x22 ||
          rune == 0x27 ||
          rune == 0xAB ||
          rune == 0x201C ||
          rune == 0x201E ||
          rune == 0x28 ||
          rune == 0x5B) {
        continue;
      }
      if (_isLetter(rune)) return rune;
      return null;
    }
    return null;
  }

  static bool _isLetter(int rune) {
    return (rune >= 0x41 && rune <= 0x5A) ||
        (rune >= 0x61 && rune <= 0x7A) ||
        (rune >= 0x0410 && rune <= 0x044F) ||
        rune == 0x0401 ||
        rune == 0x0451;
  }

  static bool _isUpperLetter(int rune) {
    return (rune >= 0x41 && rune <= 0x5A) ||
        (rune >= 0x0410 && rune <= 0x042F) ||
        rune == 0x0401;
  }

  static bool _isLowerLetter(int rune) {
    return (rune >= 0x61 && rune <= 0x7A) ||
        (rune >= 0x0430 && rune <= 0x044F) ||
        rune == 0x0451;
  }

  static bool _isLetterOrDigit(int rune) {
    return _isLetter(rune) || (rune >= 0x30 && rune <= 0x39);
  }
}

class _ReflowBlock {
  const _ReflowBlock(this.text, {required this.isList});

  final String text;
  final bool isList;
}

class _Line {
  const _Line({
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

class _LineAccumulator {
  _LineAccumulator(OcrTextBlock first) {
    _add(first);
  }

  final List<OcrTextBlock> _blocks = <OcrTextBlock>[];
  double _top = double.infinity;
  double _bottom = double.negativeInfinity;
  double _left = double.infinity;
  double _right = double.negativeInfinity;
  final List<double> _heights = <double>[];

  double get top => _top;
  double get bottom => _bottom;
  double get left => _left;
  double get right => _right;
  double get centerY => (_top + _bottom) / 2;

  double get height {
    final sorted = List<double>.of(_heights)..sort();
    return sorted[sorted.length ~/ 2];
  }

  void add(OcrTextBlock block) => _add(block);

  void _add(OcrTextBlock block) {
    _blocks.add(block);
    _top = math.min(_top, block.top);
    _bottom = math.max(_bottom, block.bottom);
    _left = math.min(_left, block.left);
    _right = math.max(_right, block.right);
    _heights.add(math.max(1.0, block.height));
  }

  _Line build() {
    final ordered = List<OcrTextBlock>.of(_blocks)
      ..sort((a, b) {
        final byLeft = a.left.compareTo(b.left);
        if (byLeft != 0) return byLeft;
        return a.top.compareTo(b.top);
      });
    final lineHeight = math.max(1.0, height);
    final buffer = StringBuffer();
    OcrTextBlock? previous;
    for (final block in ordered) {
      final fragment = _normalizeFragment(block.text);
      if (fragment.isEmpty) continue;
      if (buffer.isNotEmpty && previous != null) {
        final previousText = buffer.toString();
        final previousLast = previousText.codeUnitAt(previousText.length - 1);
        final firstRune = fragment.runes.first;
        final gap = block.left - previous.right;
        final bothWord =
            TextLayoutEngine._isLetterOrDigit(previousLast) &&
            TextLayoutEngine._isLetterOrDigit(firstRune);
        final hyphenJoin =
            previousText.endsWith('-') &&
            TextLayoutEngine._isLowerLetter(firstRune);
        final smallGap = gap <= 0.12 * lineHeight;
        if (hyphenJoin || (smallGap && bothWord)) {
          buffer.write(fragment);
        } else {
          buffer
            ..write(' ')
            ..write(fragment);
        }
      } else {
        buffer.write(fragment);
      }
      previous = block;
    }
    final text = TextLayoutEngine._normalizeInline(buffer.toString());
    return _Line(
      text: text,
      top: _top,
      bottom: _bottom,
      left: _left,
      right: _right,
      height: lineHeight,
    );
  }

  static String _normalizeFragment(String text) {
    return TextLayoutEngine._normalizeInline(
      text.replaceAll(RegExp(r'[\r\n\t]+'), ' '),
    );
  }
}
