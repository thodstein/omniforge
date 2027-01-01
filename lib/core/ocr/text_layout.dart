import 'dart:math' as math;

import 'ocr_models.dart';

/// Режим раскладки текста OCR (совместим с парсерами Umi-OCR `tbpu`).
///
/// `single_*` — одноколоночная раскладка (строки определяются по y/перекрытию),
/// `multi_*` — многоколоночная (X-Y cut через дерево вертикальных разрывов
/// GapTree): сначала колонка слева сверху вниз, затем следующая.
enum OcrTextLayoutMode {
  /// Без обработки: сырые блоки в исходном порядке, каждый с новой строки.
  none('none'),

  /// Многоколоночная раскладка с абзацами внутри каждой колонки.
  multiPara('multi_para'),

  /// Многоколоночная раскладка, каждая строка отдельно.
  multiLine('multi_line'),

  /// Многоколоночная раскладка без переносов строк (склейка через разделитель).
  multiNone('multi_none'),

  /// Одноколоночная раскладка с абзацами (текущий [TextLayoutEngine.reflow]).
  singlePara('single_para'),

  /// Одноколоночная раскладка, каждая строка отдельно.
  singleLine('single_line'),

  /// Одноколоночная раскладка без переносов строк (склейка через разделитель).
  singleNone('single_none'),

  /// Одноколоночный код: отступы пробелами по относительному x.
  singleCode('single_code');

  const OcrTextLayoutMode(this.id);

  /// Строковый идентификатор режима (как в Umi-OCR `tbpu.parser`).
  final String id;

  /// Псевдоним режима по умолчанию (текущий `reflow`).
  static const String autoId = 'auto';

  /// Разбирает строковый идентификатор режима.
  ///
  /// Пустая строка, `null` и `auto` возвращают [OcrTextLayoutMode.singlePara]
  /// (поведение текущего [TextLayoutEngine.reflow]). Неизвестное значение
  /// возвращает `null`; регистр и дефисы (`multi-para`) нормализуются.
  static OcrTextLayoutMode? tryParse(String? raw) {
    final value = (raw ?? '').trim().toLowerCase().replaceAll('-', '_');
    if (value.isEmpty || value == autoId) {
      return OcrTextLayoutMode.singlePara;
    }
    for (final mode in values) {
      if (mode.id == value) return mode;
    }
    return null;
  }

  /// Как [tryParse], но для неизвестного значения бросает [FormatException]
  /// с перечислением допустимых идентификаторов.
  static OcrTextLayoutMode parse(String? raw) {
    final mode = tryParse(raw);
    if (mode == null) {
      throw FormatException(
        'Неизвестный режим раскладки текста «$raw» '
        '(допустимо: $autoId, ${values.map((mode) => mode.id).join(', ')}).',
      );
    }
    return mode;
  }
}

/// Строка текста с геометрией в координатах страницы после раскладки.
class OcrLayoutLine {
  const OcrLayoutLine({
    required this.text,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
    required this.height,
  });

  final String text;
  final double left;
  final double top;
  final double right;
  final double bottom;
  final double height;

  double get width => (right - left).abs();
}

/// Группа строк в порядке чтения: колонка/абзац/сырой блок или страница целиком.
class OcrLayoutGroup {
  const OcrLayoutGroup({required this.lines, required this.text});

  /// Строки группы в порядке чтения.
  final List<OcrLayoutLine> lines;

  /// Готовый текст группы, склеенный по правилам выбранного режима.
  final String text;
}

/// Постобработка текста OCR: геометрическая сборка строк и абзацев,
/// устранение искусственных переносов, склейка дефисных слов и сохранение
/// списков/пустых строк.
///
/// Методы [reflow] и [normalizeParagraphs] статические; экземпляр класса
/// хранит настройки (например, [lineGapFactor] и [mode]) для передачи в
/// экспортёры вроде Markdown.
class TextLayoutEngine {
  const TextLayoutEngine({
    this.lineGapFactor = 0.6,
    this.mode = OcrTextLayoutMode.singlePara,
  });

  /// Порог разрыва абзаца как доля средней высоты строки.
  final double lineGapFactor;

  /// Режим раскладки по умолчанию для экспортёра ([singlePara] — текущий reflow).
  final OcrTextLayoutMode mode;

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
    final verticalColumns = detectVerticalColumns(blocks);
    if (verticalColumns != null) {
      return verticalColumns
          .map(
            (column) => _joinWithWordSeparator(
              column
                  .map((block) => _normalizeLayoutFragment(block.text))
                  .where((text) => text.isNotEmpty),
            ),
          )
          .where((text) => text.isNotEmpty)
          .join('\n');
    }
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

  /// Раскладывает текст страницы по режиму [mode] (Umi-OCR `tbpu`).
  ///
  /// [OcrTextLayoutMode.singlePara] совпадает с [reflow] (обратная
  /// совместимость), [OcrTextLayoutMode.none] возвращает сырые блоки,
  /// `multi_*` учитывают колонки через X-Y cut (GapTree), `single_code`
  /// сохраняет отступы кода.
  static String reflowWithMode(
    OcrPageResult page,
    OcrTextLayoutMode mode, {
    double lineGapFactor = 0.6,
  }) {
    if (!lineGapFactor.isFinite || lineGapFactor < 0) {
      throw ArgumentError.value(
        lineGapFactor,
        'lineGapFactor',
        'Допустимо только неотрицательное конечное число',
      );
    }
    if (mode == OcrTextLayoutMode.singlePara) {
      return reflow(page, lineGapFactor: lineGapFactor);
    }
    final groups = layoutGroups(page, mode, lineGapFactor: lineGapFactor);
    if (groups.isEmpty) return '';
    switch (mode) {
      case OcrTextLayoutMode.none:
      case OcrTextLayoutMode.singleLine:
      case OcrTextLayoutMode.singleNone:
      case OcrTextLayoutMode.singleCode:
        return groups
            .map((group) => group.text)
            .where((text) => text.isNotEmpty)
            .join('\n');
      case OcrTextLayoutMode.multiPara:
        return groups
            .map((group) => group.text)
            .where((text) => text.trim().isNotEmpty)
            .join('\n\n');
      case OcrTextLayoutMode.multiLine:
        return groups
            .expand((group) => group.lines)
            .map((line) => line.text)
            .where((text) => text.isNotEmpty)
            .join('\n');
      case OcrTextLayoutMode.multiNone:
        return groups
            .map((group) => group.text)
            .where((text) => text.isNotEmpty)
            .join(' ');
      case OcrTextLayoutMode.singlePara:
        return reflow(page, lineGapFactor: lineGapFactor);
    }
  }

  /// Возвращает строки страницы, сгруппированные в порядке чтения для [mode].
  ///
  /// Для `multiPara`/`multiLine`/`multiNone` группы соответствуют колонкам
  /// (узлам GapTree), для `none` — исходным блокам, для `single_*` — одна
  /// группа со всеми строками страницы. Используется [MarkdownWriter] и
  /// [reflowWithMode].
  static List<OcrLayoutGroup> layoutGroups(
    OcrPageResult page,
    OcrTextLayoutMode mode, {
    double lineGapFactor = 0.6,
  }) {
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
    if (blocks.isEmpty) return const <OcrLayoutGroup>[];
    switch (mode) {
      case OcrTextLayoutMode.none:
        final groups = <OcrLayoutGroup>[];
        for (final block in blocks) {
          final text = _rawBlockText(block);
          if (text.isEmpty) continue;
          final left = math.min(block.left, block.right);
          final top = math.min(block.top, block.bottom);
          final right = math.max(block.left, block.right);
          final bottom = math.max(block.top, block.bottom);
          groups.add(
            OcrLayoutGroup(
              lines: <OcrLayoutLine>[
                OcrLayoutLine(
                  text: text,
                  left: left,
                  top: top,
                  right: right,
                  bottom: bottom,
                  height: math.max(1.0, bottom - top),
                ),
              ],
              text: text,
            ),
          );
        }
        return groups;
      case OcrTextLayoutMode.singlePara:
        final legacy = _buildLines(blocks);
        final lines = legacy
            .map(
              (line) => OcrLayoutLine(
                text: line.text,
                left: line.left,
                top: line.top,
                right: line.right,
                bottom: line.bottom,
                height: line.height,
              ),
            )
            .toList(growable: false);
        return <OcrLayoutGroup>[
          OcrLayoutGroup(
            lines: lines,
            text: reflow(page, lineGapFactor: lineGapFactor),
          ),
        ];
      case OcrTextLayoutMode.singleCode:
        final lines = _layoutCodeLines(blocks);
        final laid = lines
            .map((line) => _toOcrLayoutLine(line))
            .toList(growable: false);
        return <OcrLayoutGroup>[
          OcrLayoutGroup(
            lines: laid,
            text: laid
                .map((line) => line.text)
                .where((text) => text.trim().isNotEmpty)
                .join('\n'),
          ),
        ];
      case OcrTextLayoutMode.singleLine:
      case OcrTextLayoutMode.singleNone:
        final positioned = _normalizeBlocks(blocks);
        final lines = _sortedSingleColumnLines(
          positioned,
          splitWideGaps: false,
        );
        final laid = lines
            .map((line) => _toOcrLayoutLine(line))
            .toList(growable: false);
        final text = mode == OcrTextLayoutMode.singleNone
            ? _joinWithWordSeparator(lines.map((line) => line.text))
            : laid
                  .map((line) => line.text)
                  .where((text) => text.isNotEmpty)
                  .join('\n');
        return <OcrLayoutGroup>[OcrLayoutGroup(lines: laid, text: text)];
      case OcrTextLayoutMode.multiPara:
      case OcrTextLayoutMode.multiLine:
      case OcrTextLayoutMode.multiNone:
        final positioned = _normalizeBlocks(blocks);
        final lines = _sortedSingleColumnLines(positioned, splitWideGaps: true);
        final tree = _GapTree.sortLines(lines);
        if (mode == OcrTextLayoutMode.multiNone) {
          final ordered = tree.allLines;
          final laid = ordered
              .map((line) => _toOcrLayoutLine(line))
              .toList(growable: false);
          final text = _joinWithWordSeparator(ordered.map((line) => line.text));
          return <OcrLayoutGroup>[OcrLayoutGroup(lines: laid, text: text)];
        }
        final groups = <OcrLayoutGroup>[];
        for (final nodeLines in tree.nodeGroups) {
          if (nodeLines.isEmpty) continue;
          final ordered = List<_LayoutLine>.of(nodeLines)
            ..sort((a, b) {
              final byTop = a.top.compareTo(b.top);
              if (byTop != 0) return byTop;
              return a.left.compareTo(b.left);
            });
          final laid = ordered
              .map((line) => _toOcrLayoutLine(line))
              .toList(growable: false);
          final String text;
          if (mode == OcrTextLayoutMode.multiPara) {
            text = _reflowColumn(ordered, lineGapFactor);
          } else {
            text = laid
                .map((line) => line.text)
                .where((text) => text.isNotEmpty)
                .join('\n');
          }
          if (text.trim().isEmpty) continue;
          groups.add(OcrLayoutGroup(lines: laid, text: text));
        }
        return groups;
    }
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

  /* ------------------------------------------------ вертикальные колонки */

  /// Минимальное отношение высоты блока к ширине для вертикального текста.
  static const double _verticalBlockAspect = 1.5;

  /// Минимальная доля вытянутых по вертикали блоков на странице.
  static const double _verticalBlockRatio = 0.8;

  /// Определяет вертикальные колонки текста (вертикальная письменность):
  /// блоки вытянуты по вертикали (высота ≥ 1,5 ширины), колонки читаются
  /// справа налево, внутри колонки — сверху вниз.
  ///
  /// Возвращает колонки в порядке чтения (справа налево) либо `null`, если
  /// страница не выглядит вертикальной. Эвристика: не менее 2 непустых
  /// блоков, не менее 80% блоков вытянуты по вертикали и найдено не менее
  /// 2 горизонтально разделённых колонок. Горизонтальные блоки (ширина
  /// больше высоты) никогда не считаются вертикальными, поэтому обычный
  /// текст обрабатывается прежним конвейером.
  static List<List<OcrTextBlock>>? detectVerticalColumns(
    List<OcrTextBlock> blocks,
  ) {
    final valid = <OcrTextBlock>[];
    for (final block in blocks) {
      if (block.text.trim().isEmpty) continue;
      if (!block.left.isFinite ||
          !block.right.isFinite ||
          !block.top.isFinite ||
          !block.bottom.isFinite) {
        continue;
      }
      final width = (block.right - block.left).abs();
      final height = (block.bottom - block.top).abs();
      if (width <= 0 || height <= 0) continue;
      valid.add(block);
    }
    if (valid.length < 2) return null;
    var tallCount = 0;
    for (final block in valid) {
      final width = (block.right - block.left).abs();
      final height = (block.bottom - block.top).abs();
      if (height >= width * _verticalBlockAspect) tallCount++;
    }
    if (tallCount / valid.length < _verticalBlockRatio) return null;
    final sorted = List<OcrTextBlock>.of(valid)
      ..sort((a, b) {
        final byCenterX = b.centerX.compareTo(a.centerX);
        if (byCenterX != 0) return byCenterX;
        return a.top.compareTo(b.top);
      });
    final columns = <_VerticalColumn>[];
    for (final block in sorted) {
      final left = math.min(block.left, block.right);
      final right = math.max(block.left, block.right);
      _VerticalColumn? best;
      var bestOverlap = 0.0;
      for (final column in columns) {
        final overlap =
            math.min(right, column.right) - math.max(left, column.left);
        if (overlap <= 0) continue;
        final minWidth = math.min(right - left, column.width);
        if (minWidth <= 0) continue;
        final ratio = overlap / minWidth;
        if (ratio >= 0.5 && ratio > bestOverlap) {
          bestOverlap = ratio;
          best = column;
        }
      }
      if (best != null) {
        best.add(block);
      } else {
        columns.add(_VerticalColumn(block));
      }
    }
    if (columns.length < 2) return null;
    columns.sort((a, b) => b.centerX.compareTo(a.centerX));
    final result = <List<OcrTextBlock>>[];
    for (final column in columns) {
      final ordered = List<OcrTextBlock>.of(column.blocks)
        ..sort((a, b) {
          final byTop = a.top.compareTo(b.top);
          if (byTop != 0) return byTop;
          return a.left.compareTo(b.left);
        });
      result.add(List<OcrTextBlock>.unmodifiable(ordered));
    }
    return result;
  }

  /* ------------------------------------------------ режимы раскладки Umi */

  static String _rawBlockText(OcrTextBlock block) {
    return block.text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').trim();
  }

  static OcrLayoutLine _toOcrLayoutLine(_LayoutLine line) {
    return OcrLayoutLine(
      text: line.text,
      left: line.left,
      top: line.top,
      right: line.right,
      bottom: line.bottom,
      height: line.height,
    );
  }

  static List<_PositionedBlock> _normalizeBlocks(List<OcrTextBlock> blocks) {
    const thresholdRad = 3 * math.pi / 180;
    final rotation = _estimateRotation(blocks);
    if (rotation.abs() <= thresholdRad) {
      final result = <_PositionedBlock>[];
      for (final block in blocks) {
        final points = _boxPoints(block);
        var minX = double.infinity;
        var minY = double.infinity;
        var maxX = double.negativeInfinity;
        var maxY = double.negativeInfinity;
        for (final point in points) {
          minX = math.min(minX, point.x);
          minY = math.min(minY, point.y);
          maxX = math.max(maxX, point.x);
          maxY = math.max(maxY, point.y);
        }
        if (!minX.isFinite ||
            !minY.isFinite ||
            !maxX.isFinite ||
            !maxY.isFinite) {
          continue;
        }
        result.add(
          _PositionedBlock(
            block: block,
            left: minX,
            top: minY,
            right: maxX,
            bottom: maxY,
          ),
        );
      }
      return result;
    }
    final cosAngle = math.cos(-rotation);
    final sinAngle = math.sin(-rotation);
    var globalMinX = double.infinity;
    var globalMinY = double.infinity;
    final temp =
        <({OcrTextBlock block, double l, double t, double r, double b})>[];
    for (final block in blocks) {
      final points = _boxPoints(block);
      var minX = double.infinity;
      var minY = double.infinity;
      var maxX = double.negativeInfinity;
      var maxY = double.negativeInfinity;
      for (final point in points) {
        final rx = cosAngle * point.x - sinAngle * point.y;
        final ry = sinAngle * point.x + cosAngle * point.y;
        minX = math.min(minX, rx);
        minY = math.min(minY, ry);
        maxX = math.max(maxX, rx);
        maxY = math.max(maxY, ry);
      }
      if (!minX.isFinite ||
          !minY.isFinite ||
          !maxX.isFinite ||
          !maxY.isFinite) {
        continue;
      }
      globalMinX = math.min(globalMinX, minX);
      globalMinY = math.min(globalMinY, minY);
      temp.add((block: block, l: minX, t: minY, r: maxX, b: maxY));
    }
    final shiftX = globalMinX < 0 ? -globalMinX : 0.0;
    final shiftY = globalMinY < 0 ? -globalMinY : 0.0;
    return <_PositionedBlock>[
      for (final item in temp)
        _PositionedBlock(
          block: item.block,
          left: item.l + shiftX,
          top: item.t + shiftY,
          right: item.r + shiftX,
          bottom: item.b + shiftY,
        ),
    ];
  }

  static List<_Pt> _boxPoints(OcrTextBlock block) {
    final polygon = block.polygon;
    if (polygon != null && polygon.length == 4) {
      return <_Pt>[
        _Pt(polygon[0].x, polygon[0].y),
        _Pt(polygon[1].x, polygon[1].y),
        _Pt(polygon[2].x, polygon[2].y),
        _Pt(polygon[3].x, polygon[3].y),
      ];
    }
    return <_Pt>[
      _Pt(block.left, block.top),
      _Pt(block.right, block.top),
      _Pt(block.right, block.bottom),
      _Pt(block.left, block.bottom),
    ];
  }

  static double _distance(_Pt a, _Pt b) {
    final dx = b.x - a.x;
    final dy = b.y - a.y;
    return math.sqrt(dx * dx + dy * dy);
  }

  static double _estimateRotation(List<OcrTextBlock> blocks) {
    const thresholdRad = 3 * math.pi / 180;
    final angles = <double>[];
    for (final block in blocks) {
      final polygon = block.polygon;
      if (polygon == null || polygon.length != 4) continue;
      final p0 = _Pt(polygon[0].x, polygon[0].y);
      final p1 = _Pt(polygon[1].x, polygon[1].y);
      final p2 = _Pt(polygon[2].x, polygon[2].y);
      final width = _distance(p0, p1);
      final height = _distance(p1, p2);
      var angle = width < height
          ? math.atan2(p2.y - p1.y, p2.x - p1.x)
          : math.atan2(p1.y - p0.y, p1.x - p0.x);
      if (angle < -math.pi / 2 + thresholdRad) {
        angle += math.pi;
      } else if (angle >= math.pi / 2 + thresholdRad) {
        angle -= math.pi;
      }
      if (angle.isFinite) angles.add(angle);
    }
    if (angles.isEmpty) return 0;
    angles.sort();
    final middle = angles.length ~/ 2;
    if (angles.length.isOdd) return angles[middle];
    return (angles[middle - 1] + angles[middle]) / 2;
  }

  static List<_LayoutLine> _sortedSingleColumnLines(
    List<_PositionedBlock> blocks, {
    required bool splitWideGaps,
    bool code = false,
  }) {
    final lines = _buildLayoutLines(
      blocks,
      splitWideGaps: splitWideGaps,
      code: code,
    );
    lines.sort((a, b) {
      final byTop = a.top.compareTo(b.top);
      if (byTop != 0) return byTop;
      return a.left.compareTo(b.left);
    });
    return lines;
  }

  static List<_LayoutLine> _buildLayoutLines(
    List<_PositionedBlock> blocks, {
    required bool splitWideGaps,
    bool code = false,
  }) {
    if (blocks.isEmpty) return <_LayoutLine>[];
    final sorted = List<_PositionedBlock>.of(blocks)
      ..sort((a, b) {
        final byTop = a.top.compareTo(b.top);
        if (byTop != 0) return byTop;
        return a.left.compareTo(b.left);
      });
    final accumulators = <_LayoutLineAccumulator>[];
    for (final block in sorted) {
      final height = math.max(1.0, block.bottom - block.top);
      _LayoutLineAccumulator? best;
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
        accumulators.add(_LayoutLineAccumulator(block));
      }
    }
    final lines = <_LayoutLine>[];
    for (final accumulator in accumulators) {
      final ordered = accumulator.orderedBlocks();
      if (splitWideGaps) {
        for (final chunk in _splitWideGapChunks(ordered, accumulator.height)) {
          final line = _buildLayoutLineFromBlocks(chunk, code: code);
          if (line != null) lines.add(line);
        }
      } else {
        final line = _buildLayoutLineFromBlocks(ordered, code: code);
        if (line != null) lines.add(line);
      }
    }
    lines.sort((a, b) {
      final byTop = a.top.compareTo(b.top);
      if (byTop != 0) return byTop;
      return a.left.compareTo(b.left);
    });
    return lines;
  }

  static List<List<_PositionedBlock>> _splitWideGapChunks(
    List<_PositionedBlock> blocks,
    double lineHeight,
  ) {
    if (blocks.length <= 1) return <List<_PositionedBlock>>[blocks];
    final threshold = math.max(1.0, lineHeight) * 1.5;
    final chunks = <List<_PositionedBlock>>[];
    var current = <_PositionedBlock>[blocks.first];
    var currentRight = blocks.first.right;
    for (var i = 1; i < blocks.length; i++) {
      final block = blocks[i];
      if (block.left - currentRight > threshold) {
        chunks.add(current);
        current = <_PositionedBlock>[block];
        currentRight = block.right;
      } else {
        current.add(block);
        if (block.right > currentRight) currentRight = block.right;
      }
    }
    chunks.add(current);
    return chunks;
  }

  static _LayoutLine? _buildLayoutLineFromBlocks(
    List<_PositionedBlock> blocks, {
    required bool code,
  }) {
    if (blocks.isEmpty) return null;
    final ordered = List<_PositionedBlock>.of(blocks)
      ..sort((a, b) {
        final byLeft = a.left.compareTo(b.left);
        if (byLeft != 0) return byLeft;
        return a.top.compareTo(b.top);
      });
    var left = double.infinity;
    var top = double.infinity;
    var right = double.negativeInfinity;
    var bottom = double.negativeInfinity;
    final heights = <double>[];
    for (final block in ordered) {
      left = math.min(left, block.left);
      top = math.min(top, block.top);
      right = math.max(right, block.right);
      bottom = math.max(bottom, block.bottom);
      heights.add(math.max(1.0, block.bottom - block.top));
    }
    heights.sort();
    final lineHeight = heights[heights.length ~/ 2];
    final text = code
        ? _composeCodeLineText(ordered)
        : _composeLineText(ordered, lineHeight);
    if (text.trim().isEmpty) return null;
    return _LayoutLine(
      text: text,
      blocks: ordered,
      left: left,
      top: top,
      right: right,
      bottom: bottom,
      height: lineHeight,
    );
  }

  static String _normalizeLayoutFragment(String text) {
    return _normalizeInline(
      text.replaceAll(_softHyphen, '').replaceAll(RegExp(r'[\r\n\t]+'), ' '),
    );
  }

  static String _normalizeCodeFragment(String text) {
    return text
        .replaceAll(_softHyphen, '')
        .replaceAll(RegExp(r'[\r\n\t]+'), ' ')
        .trim();
  }

  static String _composeLineText(
    List<_PositionedBlock> blocks,
    double lineHeight,
  ) {
    if (blocks.isEmpty) return '';
    final buffer = StringBuffer();
    _PositionedBlock? previous;
    int? previousLastRune;
    for (final block in blocks) {
      final fragment = _normalizeLayoutFragment(block.block.text);
      if (fragment.isEmpty) continue;
      final firstRune = fragment.runes.first;
      final lastRune = fragment.runes.last;
      if (buffer.isNotEmpty && previous != null && previousLastRune != null) {
        final gap = block.left - previous.right;
        final bothWord =
            _isLetterOrDigit(previousLastRune) && _isLetterOrDigit(firstRune);
        if (!(gap <= 0.12 * lineHeight && bothWord)) {
          buffer.write(_wordSeparator(previousLastRune, firstRune));
        }
      }
      buffer.write(fragment);
      previous = block;
      previousLastRune = lastRune;
    }
    return _normalizeInline(buffer.toString());
  }

  static String _composeCodeLineText(List<_PositionedBlock> blocks) {
    final buffer = StringBuffer();
    double? currentRight;
    double? averageHeight;
    for (final block in blocks) {
      final text = _normalizeCodeFragment(block.block.text);
      if (text.isEmpty) continue;
      final height = math.max(1.0, block.bottom - block.top);
      if (buffer.isEmpty) {
        buffer.write(text);
        currentRight = block.right;
        averageHeight = height;
        continue;
      }
      averageHeight = (averageHeight! + height) / 2;
      final right = currentRight ?? block.left;
      var spaces = 0;
      if (block.left > right) {
        spaces = ((block.left - right) / averageHeight).round();
        if (spaces < 0) spaces = 0;
      }
      if (spaces > 0) buffer.write('  ' * spaces);
      buffer.write(text);
      currentRight = math.max(right, block.right);
    }
    return buffer.toString().trimRight();
  }

  static int _bisectLeft(List<double> sorted, double value) {
    var low = 0;
    var high = sorted.length;
    while (low < high) {
      final middle = (low + high) >> 1;
      if (sorted[middle] < value) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low;
  }

  static List<_LayoutLine> _layoutCodeLines(List<OcrTextBlock> blocks) {
    final positioned = _normalizeBlocks(blocks);
    final lines = _sortedSingleColumnLines(
      positioned,
      splitWideGaps: false,
      code: true,
    );
    if (lines.isEmpty) return <_LayoutLine>[];
    var averageHeight = 0.0;
    var xMin = double.infinity;
    var xMax = double.negativeInfinity;
    for (final line in lines) {
      averageHeight += math.max(0.0, line.bottom - line.top);
      xMin = math.min(xMin, line.left);
      xMax = math.max(xMax, line.left);
    }
    averageHeight /= lines.length;
    if (!averageHeight.isFinite || averageHeight <= 0) averageHeight = 1.0;
    final levels = <double>[];
    var levelX = xMin;
    while (levelX < xMax) {
      levels.add(levelX);
      levelX += averageHeight;
    }
    final result = <_LayoutLine>[];
    for (final line in lines) {
      final target = line.left + averageHeight / 2;
      final index = _bisectLeft(levels, target) - 1;
      final level = index < 0 ? 0 : index;
      result.add(
        _LayoutLine(
          text: '${'  ' * level}${line.text}',
          blocks: line.blocks,
          left: line.left,
          top: line.top,
          right: line.right,
          bottom: line.bottom,
          height: line.height,
        ),
      );
    }
    return result;
  }

  static String _reflowColumn(List<_LayoutLine> lines, double lineGapFactor) {
    final filtered = lines
        .where((line) => line.text.trim().isNotEmpty)
        .toList(growable: false);
    if (filtered.isEmpty) return '';
    final resultBlocks = <_ReflowBlock>[];
    var index = 0;
    while (index < filtered.length) {
      final line = filtered[index];
      if (_isListLine(line.text)) {
        var listItem = line.text;
        var next = index + 1;
        while (next < filtered.length && !_isListLine(filtered[next].text)) {
          if (!_layoutInsideSameParagraph(
            filtered[next - 1],
            filtered[next],
            lineGapFactor,
          )) {
            break;
          }
          listItem = _mergeWrappedLines(<String>[
            listItem,
            filtered[next].text,
          ]);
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
      while (next < filtered.length && !_isListLine(filtered[next].text)) {
        if (!_layoutInsideSameParagraph(
          filtered[next - 1],
          filtered[next],
          lineGapFactor,
        )) {
          break;
        }
        paragraphLines.add(filtered[next].text);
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

  static bool _layoutInsideSameParagraph(
    _LayoutLine previous,
    _LayoutLine next,
    double lineGapFactor,
  ) {
    final gap = next.top - previous.bottom;
    final averageHeight = math.max(1.0, (previous.height + next.height) / 2);
    return gap <= lineGapFactor * averageHeight;
  }

  static String _joinWithWordSeparator(Iterable<String> texts) {
    final buffer = StringBuffer();
    int? previousLastRune;
    for (final raw in texts) {
      final text = raw.trim();
      if (text.isEmpty) continue;
      final firstRune = text.runes.first;
      if (buffer.isNotEmpty && previousLastRune != null) {
        buffer.write(_wordSeparator(previousLastRune, firstRune));
      }
      buffer.write(text);
      previousLastRune = text.runes.last;
    }
    return buffer.toString();
  }

  static String _wordSeparator(int previousRune, int nextRune) {
    if (_isCjkRune(previousRune) && _isCjkRune(nextRune)) return '';
    if (previousRune == 0x2D) return '';
    if (_isPunctuationRune(nextRune)) return '';
    return ' ';
  }

  static bool _isCjkRune(int rune) {
    return (rune >= 0x4E00 && rune <= 0x9FFF) ||
        (rune >= 0x3040 && rune <= 0x30FF) ||
        (rune >= 0x1100 && rune <= 0x11FF) ||
        (rune >= 0x3130 && rune <= 0x318F) ||
        (rune >= 0xAC00 && rune <= 0xD7AF) ||
        (rune >= 0x3000 && rune <= 0x303F) ||
        (rune >= 0xFE30 && rune <= 0xFE4F) ||
        (rune >= 0xFF00 && rune <= 0xFFEF);
  }

  static bool _isPunctuationRune(int rune) {
    if (rune >= 0x21 && rune <= 0x2F) return true;
    if (rune >= 0x3A && rune <= 0x40) return true;
    if (rune >= 0x5B && rune <= 0x60) return true;
    if (rune >= 0x7B && rune <= 0x7E) return true;
    if (rune >= 0x00A1 && rune <= 0x00BF) return true;
    if (rune >= 0x2000 && rune <= 0x206F) return true;
    if (rune >= 0x3000 && rune <= 0x303F) return true;
    if (rune >= 0xFF00 && rune <= 0xFFEF) return true;
    return false;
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

class _Pt {
  const _Pt(this.x, this.y);

  final double x;
  final double y;
}

class _VerticalColumn {
  _VerticalColumn(OcrTextBlock first) {
    add(first);
  }

  final List<OcrTextBlock> blocks = <OcrTextBlock>[];
  double left = double.infinity;
  double right = double.negativeInfinity;

  double get width => right - left;
  double get centerX => (left + right) / 2;

  void add(OcrTextBlock block) {
    blocks.add(block);
    left = math.min(left, math.min(block.left, block.right));
    right = math.max(right, math.max(block.left, block.right));
  }
}

class _PositionedBlock {
  const _PositionedBlock({
    required this.block,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
  });

  final OcrTextBlock block;
  final double left;
  final double top;
  final double right;
  final double bottom;

  double get height => math.max(1.0, bottom - top);
  double get centerY => (top + bottom) / 2;
}

class _LayoutLine {
  const _LayoutLine({
    required this.text,
    required this.blocks,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
    required this.height,
  });

  final String text;
  final List<_PositionedBlock> blocks;
  final double left;
  final double top;
  final double right;
  final double bottom;
  final double height;
}

class _LayoutLineAccumulator {
  _LayoutLineAccumulator(_PositionedBlock first) {
    _add(first);
  }

  final List<_PositionedBlock> _blocks = <_PositionedBlock>[];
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

  void add(_PositionedBlock block) => _add(block);

  void _add(_PositionedBlock block) {
    _blocks.add(block);
    _top = math.min(_top, block.top);
    _bottom = math.max(_bottom, block.bottom);
    _heights.add(block.height);
  }

  List<_PositionedBlock> orderedBlocks() {
    final ordered = List<_PositionedBlock>.of(_blocks)
      ..sort((a, b) {
        final byLeft = a.left.compareTo(b.left);
        if (byLeft != 0) return byLeft;
        return a.top.compareTo(b.top);
      });
    return ordered;
  }
}

class _RawGap {
  const _RawGap(this.left, this.right, this.rowStart);

  final double left;
  final double right;
  final int rowStart;
}

class _GapCut {
  const _GapCut(this.left, this.right, this.rowStart, this.rowEnd);

  final double left;
  final double right;
  final int rowStart;
  final int rowEnd;
}

class _GapNode {
  _GapNode({
    required this.xLeft,
    required this.xRight,
    required this.rTop,
    required this.rBottom,
  });

  final double xLeft;
  final double xRight;
  final int rTop;
  int rBottom;
  final List<_LayoutLine> units = <_LayoutLine>[];
  final List<_GapNode> children = <_GapNode>[];
}

class _GapTreeResult {
  const _GapTreeResult({required this.allLines, required this.nodeGroups});

  final List<_LayoutLine> allLines;
  final List<List<_LayoutLine>> nodeGroups;
}

/// X-Y cut сортировка блоков по колонкам (порт GapTree_Sort_Algorithm
/// hiroi-sora, Umi-OCR `tbpu/parser_tools/gap_tree.py`).
class _GapTree {
  const _GapTree._();

  static _GapTreeResult sortLines(List<_LayoutLine> lines) {
    if (lines.isEmpty) {
      return const _GapTreeResult(
        allLines: <_LayoutLine>[],
        nodeGroups: <List<_LayoutLine>>[],
      );
    }
    final units = List<_LayoutLine>.of(lines);
    var pageL = double.infinity;
    var pageR = double.negativeInfinity;
    for (final unit in units) {
      pageL = math.min(pageL, unit.left);
      pageR = math.max(pageR, unit.right);
    }
    units.sort((a, b) {
      final byTop = a.top.compareTo(b.top);
      if (byTop != 0) return byTop;
      return a.left.compareTo(b.left);
    });
    final cutsRows = _getCutsRows(units, pageL, pageR);
    final root = _getLayoutTree(cutsRows.cuts, cutsRows.rows);
    if (root == null) {
      return _GapTreeResult(
        allLines: units,
        nodeGroups: <List<_LayoutLine>>[
          <_LayoutLine>[...units],
        ],
      );
    }
    final nodes = _preorder(root);
    final ordered = <_LayoutLine>[];
    final groups = <List<_LayoutLine>>[];
    for (final node in nodes) {
      if (node.units.isEmpty) continue;
      final group = List<_LayoutLine>.of(node.units);
      ordered.addAll(group);
      groups.add(group);
    }
    return _GapTreeResult(allLines: ordered, nodeGroups: groups);
  }

  static ({List<_GapCut> cuts, List<List<_LayoutLine>> rows}) _getCutsRows(
    List<_LayoutLine> units,
    double pageL,
    double pageR,
  ) {
    pageL -= 1;
    pageR += 1;
    final rows = <List<_LayoutLine>>[];
    final completedCuts = <_GapCut>[];
    var gaps = <_RawGap>[];
    var rowIndex = 0;
    var unitIndex = 0;
    while (unitIndex < units.length) {
      final unit = units[unitIndex];
      final unitBottom = unit.bottom;
      final row = <_LayoutLine>[unit];
      for (var i = unitIndex + 1; i < units.length; i++) {
        final next = units[i];
        if (next.top > unitBottom) break;
        row.add(next);
        unitIndex = i;
      }
      row.sort((a, b) {
        final byLeft = a.left.compareTo(b.left);
        if (byLeft != 0) return byLeft;
        return a.right.compareTo(b.right);
      });
      final rowGaps = <_RawGap>[];
      var searchStart = pageL;
      for (final rowUnit in row) {
        final l = rowUnit.left;
        final r = rowUnit.right;
        if (l > searchStart) {
          rowGaps.add(_RawGap(searchStart, l, rowIndex));
        }
        if (r > searchStart) searchStart = r;
      }
      rowGaps.add(_RawGap(searchStart, pageR, rowIndex));
      final update = _updateGaps(gaps, rowGaps);
      gaps = update.remaining;
      final rowMax = rowIndex - 1;
      for (final gap in update.completed) {
        completedCuts.add(_GapCut(gap.left, gap.right, gap.rowStart, rowMax));
      }
      rows.add(row);
      unitIndex += 1;
      rowIndex += 1;
    }
    final rowMax = rows.length - 1;
    for (final gap in gaps) {
      completedCuts.add(_GapCut(gap.left, gap.right, gap.rowStart, rowMax));
    }
    completedCuts.sort((a, b) => a.left.compareTo(b.left));
    return (cuts: completedCuts, rows: rows);
  }

  static ({List<_RawGap> remaining, List<_RawGap> completed}) _updateGaps(
    List<_RawGap> gaps1,
    List<_RawGap> gaps2,
  ) {
    final flags1 = List<bool>.filled(gaps1.length, true);
    final flags2 = List<bool>.filled(gaps2.length, true);
    final newGaps1 = <_RawGap>[];
    for (var i1 = 0; i1 < gaps1.length; i1++) {
      final g1 = gaps1[i1];
      for (var i2 = 0; i2 < gaps2.length; i2++) {
        final g2 = gaps2[i2];
        final interL = math.max(g1.left, g2.left);
        final interR = math.min(g1.right, g2.right);
        if (interL <= interR) {
          newGaps1.add(_RawGap(interL, interR, g1.rowStart));
          flags1[i1] = false;
          flags2[i2] = false;
        }
      }
    }
    for (var i2 = 0; i2 < gaps2.length; i2++) {
      if (flags2[i2]) newGaps1.add(gaps2[i2]);
    }
    final completed = <_RawGap>[];
    for (var i1 = 0; i1 < gaps1.length; i1++) {
      if (flags1[i1]) completed.add(gaps1[i1]);
    }
    return (remaining: newGaps1, completed: completed);
  }

  static _GapNode? _getLayoutTree(
    List<_GapCut> cuts,
    List<List<_LayoutLine>> rows,
  ) {
    if (cuts.isEmpty || rows.isEmpty) return null;
    final rowsGaps = List<List<_GapCut>>.generate(
      rows.length,
      (_) => <_GapCut>[],
      growable: false,
    );
    for (final cut in cuts) {
      for (var r = cut.rowStart; r <= cut.rowEnd; r++) {
        if (r < 0 || r >= rows.length) continue;
        rowsGaps[r].add(cut);
      }
    }
    final root = _GapNode(
      xLeft: cuts.first.left - 1,
      xRight: cuts.last.right + 1,
      rTop: -1,
      rBottom: -1,
    );
    final completedNodes = <_GapNode>[root];
    var nowNodes = <_GapNode>[];

    void complete(_GapNode node) {
      final nodeR = node.xRight - 2;
      _GapNode? maxNode;
      var maxR = -2;
      for (final comNode in completedNodes) {
        if (nodeR < comNode.xLeft || nodeR > comNode.xRight + 0.0001) {
          continue;
        }
        if (comNode.rBottom >= node.rTop) continue;
        if (comNode.rBottom > maxR) {
          maxR = comNode.rBottom;
          maxNode = comNode;
        } else if (comNode.rBottom == maxR) {
          if (maxNode == null || comNode.xRight > maxNode.xRight) {
            maxNode = comNode;
          }
        }
      }
      final parent = maxNode ?? root;
      parent.children.add(node);
      completedNodes.add(node);
    }

    for (var rIndex = 0; rIndex < rows.length; rIndex++) {
      final row = rows[rIndex];
      final rowGaps = rowsGaps[rIndex];
      var uIndex = 0;
      var gIndex = 0;
      final newNodes = <_GapNode>[];
      for (final node in nowNodes) {
        var lFlag = false;
        var rFlag = false;
        var completedFlag = false;
        final xLeft = node.xLeft;
        final xRight = node.xRight;
        for (final gap in rowGaps) {
          if (gap.right == xLeft) lFlag = true;
          if (gap.left == xRight) rFlag = true;
          if ((xLeft < gap.left && gap.left < xRight) ||
              (xLeft < gap.right && gap.right < xRight)) {
            completedFlag = true;
            break;
          }
        }
        if (!lFlag || !rFlag) completedFlag = true;
        if (completedFlag) {
          complete(node);
        } else {
          node.rBottom = rIndex;
          newNodes.add(node);
        }
      }
      nowNodes = newNodes;

      while (uIndex < row.length) {
        if (gIndex + 1 >= rowGaps.length) {
          uIndex += 1;
          continue;
        }
        final unit = row[uIndex];
        final xL = rowGaps[gIndex].right;
        final xR = rowGaps[gIndex + 1].left;
        if (unit.left + 0.0001 > xR) {
          gIndex += 1;
          continue;
        }
        var found = false;
        for (final node in nowNodes) {
          if (node.xLeft == xL && node.xRight == xR) {
            node.units.add(unit);
            found = true;
            break;
          }
        }
        if (found) {
          uIndex += 1;
          continue;
        }
        nowNodes.add(
          _GapNode(xLeft: xL, xRight: xR, rTop: rIndex, rBottom: rIndex)
            ..units.add(unit),
        );
        uIndex += 1;
      }
    }
    for (final node in nowNodes) {
      complete(node);
    }
    for (final node in completedNodes) {
      node.children.sort((a, b) {
        final byLeft = a.xLeft.compareTo(b.xLeft);
        if (byLeft != 0) return byLeft;
        final byTop = a.rTop.compareTo(b.rTop);
        if (byTop != 0) return byTop;
        return a.xRight.compareTo(b.xRight);
      });
      node.units.sort((a, b) {
        final byTop = a.top.compareTo(b.top);
        if (byTop != 0) return byTop;
        return a.left.compareTo(b.left);
      });
    }
    return root;
  }

  static List<_GapNode> _preorder(_GapNode root) {
    final stack = <_GapNode>[root];
    final result = <_GapNode>[];
    while (stack.isNotEmpty) {
      final node = stack.removeLast();
      result.add(node);
      for (var i = node.children.length - 1; i >= 0; i--) {
        stack.add(node.children[i]);
      }
    }
    return result;
  }
}
