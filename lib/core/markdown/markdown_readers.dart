import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import 'markdown_tables.dart';

/// Чтение DOCX (OOXML) → Markdown без внешних движков.
///
/// Поддерживает заголовки (стили Heading/Title/outlineLvl), абзацы,
/// жирный/курсив/зачёркивание/код, ссылки, списки (нумерация из
/// numbering.xml), таблицы, блоки кода, переносы строк и alt-текст картинок.
abstract final class DocxToMarkdown {
  static String convert(List<int> bytes) {
    final files = _readZip(bytes, 'DOCX');
    final documentXml = _readTextPart(files, 'word/document.xml');
    if (documentXml == null) {
      throw const MarkdownException(
        'Файл не является DOCX: отсутствует word/document.xml.',
      );
    }
    final document = XmlDocument.parse(documentXml);
    final body = _firstDescendant(document.rootElement, 'body');
    if (body == null) {
      throw const MarkdownException('В DOCX отсутствует тело документа.');
    }
    final styles = _parseStyles(_readTextPart(files, 'word/styles.xml'));
    final numbering = _parseNumbering(
      _readTextPart(files, 'word/numbering.xml'),
    );
    final relationships = _parseRelationships(
      _readTextPart(files, 'word/_rels/document.xml.rels'),
    );
    final writer = _DocxMarkdownWriter(
      styles: styles,
      numbering: numbering,
      relationships: relationships,
    );
    writer.writeBlocks(body.children.whereType<XmlElement>());
    return writer.finish();
  }
}

Map<String, ArchiveFile> _readZip(List<int> bytes, String format) {
  if (bytes.isEmpty) {
    throw MarkdownException('Пустой файл $format.');
  }
  final Archive archive;
  try {
    archive = ZipDecoder().decodeBytes(bytes, verify: true, throwOnError: true);
  } catch (error) {
    throw MarkdownException(
      'Файл не является корректным $format-архивом.',
      cause: error,
    );
  }
  final files = <String, ArchiveFile>{};
  for (final file in archive.files) {
    if (!file.isFile) continue;
    files[file.name.replaceAll('\\', '/').toLowerCase()] = file;
  }
  return files;
}

String? _readTextPart(Map<String, ArchiveFile> files, String path) {
  final file = files[path.toLowerCase()];
  if (file == null) return null;
  try {
    final data = file.readBytes();
    if (data == null) return null;
    var text = utf8.decode(data);
    if (text.startsWith('\uFEFF')) text = text.substring(1);
    return text;
  } catch (error) {
    throw MarkdownException('Не удалось прочитать часть $path.', cause: error);
  }
}

Iterable<XmlElement> _children(XmlElement element, String local) => element
    .children
    .whereType<XmlElement>()
    .where((child) => child.name.local == local);

XmlElement? _firstChild(XmlElement? element, String local) {
  if (element == null) return null;
  for (final child in element.children.whereType<XmlElement>()) {
    if (child.name.local == local) return child;
  }
  return null;
}

XmlElement? _firstDescendant(XmlElement? element, String local) {
  if (element == null) return null;
  for (final descendant in element.descendantElements) {
    if (descendant.name.local == local) return descendant;
  }
  return null;
}

String? _attr(XmlElement? element, String local) {
  if (element == null) return null;
  for (final attribute in element.attributes) {
    if (attribute.name.local == local) return attribute.value;
  }
  return null;
}

String? _styleIdOfParagraph(XmlElement paragraph) {
  final pPr = _firstChild(paragraph, 'pPr');
  final pStyle = _firstChild(pPr, 'pStyle');
  return _attr(pStyle, 'val');
}

class _DocxStyle {
  const _DocxStyle({this.name = '', this.outlineLevel, this.basedOn = ''});

  final String name;
  final int? outlineLevel;
  final String basedOn;
}

Map<String, _DocxStyle> _parseStyles(String? xml) {
  if (xml == null || xml.trim().isEmpty) return const {};
  try {
    final document = XmlDocument.parse(xml);
    final result = <String, _DocxStyle>{};
    for (final style in document.rootElement.descendantElements) {
      if (style.name.local != 'style') continue;
      final id = _attr(style, 'styleId');
      if (id == null) continue;
      final name = _attr(_firstChild(style, 'name'), 'val') ?? '';
      final basedOn = _attr(_firstChild(style, 'basedOn'), 'val') ?? '';
      int? outlineLevel;
      final pPr = _firstChild(style, 'pPr');
      final outline = _firstChild(pPr, 'outlineLvl');
      final rawLevel = _attr(outline, 'val');
      if (rawLevel != null) {
        final parsed = int.tryParse(rawLevel);
        if (parsed != null && parsed >= 0 && parsed <= 8) outlineLevel = parsed;
      }
      result[id] = _DocxStyle(
        name: name,
        outlineLevel: outlineLevel,
        basedOn: basedOn,
      );
    }
    return result;
  } on XmlException {
    return const {};
  }
}

Map<String, String> _parseNumbering(String? xml) {
  // Ключ: "$numId:$ilvl" или "$numId" → 'bullet' / 'decimal' и т.п.
  if (xml == null || xml.trim().isEmpty) return const {};
  try {
    final document = XmlDocument.parse(xml);
    final abstractByNum = <String, String>{};
    final abstractLevels = <String, Map<int, String>>{};
    final result = <String, String>{};
    for (final element in document.rootElement.descendantElements) {
      if (element.name.local == 'abstractNum') {
        final abstractId = _attr(element, 'abstractNumId');
        if (abstractId == null) continue;
        final levels = <int, String>{};
        for (final lvl in _children(element, 'lvl')) {
          final ilvl = int.tryParse(_attr(lvl, 'ilvl') ?? '');
          final numFmt = _attr(_firstChild(lvl, 'numFmt'), 'val');
          if (ilvl == null) continue;
          levels[ilvl] = numFmt?.toLowerCase() ?? 'bullet';
          if (ilvl == 0) {
            result['abs:$abstractId'] = numFmt?.toLowerCase() ?? 'bullet';
          }
        }
        abstractLevels[abstractId] = levels;
      }
    }
    for (final num in document.rootElement.descendantElements) {
      if (num.name.local != 'num') continue;
      final numId = _attr(num, 'numId');
      final abstractId = _attr(_firstChild(num, 'abstractNumId'), 'val');
      if (numId == null || abstractId == null) continue;
      abstractByNum[numId] = abstractId;
      final levels = abstractLevels[abstractId] ?? const <int, String>{};
      for (final entry in levels.entries) {
        result['$numId:${entry.key}'] = entry.value;
      }
      result.putIfAbsent(
        '$numId:0',
        () => result['abs:$abstractId'] ?? 'bullet',
      );
    }
    return result;
  } on XmlException {
    return const {};
  }
}

Map<String, String> _parseRelationships(String? xml) {
  if (xml == null || xml.trim().isEmpty) return const {};
  try {
    final document = XmlDocument.parse(xml);
    final result = <String, String>{};
    for (final rel in document.rootElement.descendantElements) {
      if (rel.name.local != 'Relationship') continue;
      final id = _attr(rel, 'Id');
      final target = _attr(rel, 'Target');
      if (id != null && target != null) result[id] = target;
    }
    return result;
  } on XmlException {
    return const {};
  }
}

class _DocxMarkdownWriter {
  _DocxMarkdownWriter({
    required this.styles,
    required this.numbering,
    required this.relationships,
  });

  final Map<String, _DocxStyle> styles;
  final Map<String, String> numbering;
  final Map<String, String> relationships;
  final List<String> _blocks = <String>[];
  final List<String> _listLines = <String>[];
  final Map<String, int> _orderedCounters = <String, int>{};

  void writeBlocks(Iterable<XmlElement> elements) {
    for (final element in elements) {
      if (element.name.local == 'p') {
        _writeParagraph(element);
      } else if (element.name.local == 'tbl') {
        _flushList();
        final table = _renderTable(element);
        if (table.isNotEmpty) _blocks.add(table);
      } else if (element.name.local == 'sdt') {
        final content = _firstChild(element, 'sdtContent');
        if (content != null) {
          writeBlocks(content.children.whereType<XmlElement>());
        }
      }
    }
    _flushList();
  }

  String finish() {
    final text = _blocks
        .map((block) => block.trim())
        .where((block) => block.isNotEmpty)
        .join('\n\n')
        .trim();
    return text.isEmpty ? '' : '$text\n';
  }

  void _flushList() {
    if (_listLines.isEmpty) return;
    _blocks.add(_listLines.join('\n'));
    _listLines.clear();
    _orderedCounters.clear();
  }

  void _writeParagraph(XmlElement paragraph) {
    final text = _renderInlines(paragraph).trim();
    final numPr = _findParagraphProperty(paragraph, 'numPr');
    final styleId = _styleIdOfParagraph(paragraph);
    final style = styleId == null ? null : styles[styleId];
    final headingLevel = _headingLevel(styleId, style);
    final isQuote =
        (styleId ?? '').toLowerCase() == 'quote' ||
        (style?.name.toLowerCase().contains('quote') ?? false) ||
        (style?.name.toLowerCase().contains('цитат') ?? false);
    final isCode =
        (styleId ?? '').toLowerCase().contains('code') ||
        (style?.name.toLowerCase().contains('code') ?? false) ||
        (style?.name.toLowerCase().contains('код') ?? false);

    if (text.isEmpty) {
      if (numPr == null && _listLines.isNotEmpty) _flushList();
      return;
    }

    if (numPr != null) {
      final numId = _attr(_firstChild(numPr, 'numId'), 'val') ?? '0';
      final ilvl =
          int.tryParse(_attr(_firstChild(numPr, 'ilvl'), 'val') ?? '0') ?? 0;
      final format = numbering['$numId:$ilvl'] ?? numbering[numId] ?? 'bullet';
      final ordered = format != 'bullet' && format != 'none';
      String marker;
      if (ordered) {
        final key = '$numId:$ilvl';
        final next = (_orderedCounters[key] ?? 0) + 1;
        _orderedCounters[key] = next;
        for (final key2 in _orderedCounters.keys.toList()) {
          final parts = key2.split(':');
          if (parts[0] == numId && int.parse(parts[1]) > ilvl) {
            _orderedCounters.remove(key2);
          }
        }
        marker = '$next. ';
      } else {
        marker = '- ';
      }
      final indent = '  ' * ilvl;
      _listLines.add('$indent$marker$text');
      return;
    }
    _flushList();

    if (headingLevel != null) {
      _blocks.add('${'#' * headingLevel} $text');
    } else if (isCode) {
      _blocks.add(_codeBlock(text));
    } else if (isQuote) {
      _blocks.add(
        text
            .split('\n')
            .map((line) => line.trim().isEmpty ? '>' : '> $line')
            .join('\n'),
      );
    } else {
      _blocks.add(text);
    }
  }

  int? _headingLevel(String? styleId, _DocxStyle? style) {
    String? candidate = styleId;
    _DocxStyle? current = style;
    var guard = 0;
    while (guard++ < 8) {
      final lowerId = (candidate ?? '').toLowerCase();
      final lowerName = (current?.name ?? '').toLowerCase();
      final match =
          RegExp(r'heading\s*([1-6])').firstMatch(lowerId) ??
          RegExp(r'heading\s*([1-6])').firstMatch(lowerName) ??
          RegExp(r'заголовок\s*([1-6])').firstMatch(lowerName);
      if (match != null) return int.parse(match.group(1)!);
      if (lowerId == 'title' ||
          lowerName == 'title' ||
          lowerName == 'название') {
        return 1;
      }
      if (current?.outlineLevel != null && current!.outlineLevel! <= 5) {
        return current.outlineLevel! + 1;
      }
      final basedOn = current?.basedOn ?? '';
      if (basedOn.isEmpty) break;
      candidate = basedOn;
      current = styles[basedOn];
      if (current == null) {
        final match2 = RegExp(r'heading\s*([1-6])')
            .firstMatch(basedOn.toLowerCase());
        if (match2 != null) return int.parse(match2.group(1)!);
      }
    }
    return null;
  }

  XmlElement? _findParagraphProperty(XmlElement paragraph, String local) {
    final pPr = _firstChild(paragraph, 'pPr');
    return _firstChild(pPr, local);
  }

  String _codeBlock(String text) {
    final lines = text.split('\n');
    var maxRun = 0;
    var run = 0;
    for (final line in lines) {
      for (final code in line.codeUnits) {
        if (code == 0x60) {
          run++;
          if (run > maxRun) maxRun = run;
        } else {
          run = 0;
        }
      }
    }
    final fence = '`' * (maxRun < 3 ? 3 : maxRun + 1);
    return '$fence\n${lines.join('\n')}\n$fence';
  }

  String _renderInlines(XmlElement element) {
    final buffer = StringBuffer();
    void visit(XmlElement node) {
      final name = node.name.local;
      switch (name) {
        case 'r':
          buffer.write(_renderRun(node));
        case 'hyperlink':
          final id = _attr(node, 'id');
          final target = id == null ? null : relationships[id];
          final inner = StringBuffer();
          for (final child in node.children.whereType<XmlElement>()) {
            if (child.name.local == 'r') inner.write(_renderRun(child));
          }
          final text = inner.toString();
          if (target != null && target.isNotEmpty && text.trim().isNotEmpty) {
            buffer.write('[$text](${_linkTarget(target)})');
          } else {
            buffer.write(text);
          }
        case 'ins':
        case 'smartTag':
        case 'sdt':
        case 'sdtContent':
        case 'fldSimple':
        case 'customXml':
          for (final child in node.children.whereType<XmlElement>()) {
            visit(child);
          }
        case 'del':
          // Удалённый текст пропускаем.
          break;
        default:
          for (final child in node.children.whereType<XmlElement>()) {
            if (child.name.local == 'r') buffer.write(_renderRun(child));
          }
      }
    }

    for (final child in element.children.whereType<XmlElement>()) {
      visit(child);
    }
    return buffer.toString().replaceAll('\u00A0', ' ');
  }

  String _renderRun(XmlElement run) {
    final rPr = _firstChild(run, 'rPr');
    final bold =
        _firstChild(rPr, 'b') != null &&
        _attr(_firstChild(rPr, 'b'), 'val') != '0' &&
        _attr(_firstChild(rPr, 'b'), 'val') != 'false';
    final italic =
        _firstChild(rPr, 'i') != null &&
        _attr(_firstChild(rPr, 'i'), 'val') != '0' &&
        _attr(_firstChild(rPr, 'i'), 'val') != 'false';
    final strike =
        _firstChild(rPr, 'strike') != null ||
        _firstChild(rPr, 'dstrike') != null;
    final styleId = _attr(_firstChild(rPr, 'rStyle'), 'val') ?? '';
    final fonts = _firstChild(rPr, 'rFonts');
    final fontName =
        '${_attr(fonts, 'ascii') ?? ''} ${_attr(fonts, 'hAnsi') ?? ''}';
    final code =
        styleId.toLowerCase().contains('code') ||
        styleId.toLowerCase().contains('html') ||
        fontName.toLowerCase().contains('consolas') ||
        fontName.toLowerCase().contains('courier');
    final buffer = StringBuffer();
    for (final child in run.children.whereType<XmlElement>()) {
      final name = child.name.local;
      if (name == 't') {
        buffer.write(_escapeText(child.innerText));
      } else if (name == 'tab') {
        buffer.write(' ');
      } else if (name == 'br') {
        buffer.write('  \n');
      } else if (name == 'cr') {
        buffer.write('  \n');
      } else if (name == 'noBreakHyphen') {
        buffer.write('-');
      } else if (name == 'drawing') {
        final docPr = _firstDescendant(child, 'docPr');
        final alt = (_attr(docPr, 'descr') ?? _attr(docPr, 'name') ?? '')
            .trim();
        if (alt.isNotEmpty) buffer.write(_escapeText(alt));
      } else if (name == 'instrText' || name == 'delText') {
        // Служебный код поля / удалённый текст не выводим.
      } else if (name == 'sym') {
        final ch = _attr(child, 'char');
        final codePoint = ch == null ? null : int.tryParse(ch, radix: 16);
        if (codePoint != null) {
          buffer.write(String.fromCharCode(codePoint));
        }
      }
    }
    final raw = buffer.toString();
    if (raw.isEmpty) return '';
    final match = RegExp(r'^(\s*)([\s\S]*?)(\s*)$').firstMatch(raw);
    final leading = match?.group(1) ?? '';
    final core = match?.group(2) ?? raw;
    final trailing = match?.group(3) ?? '';
    if (core.isEmpty) return raw;
    var formatted = core;
    if (code) formatted = _codeSpan(formatted);
    if (strike) formatted = '~~$formatted~~';
    if (bold && italic) {
      formatted = '***$formatted***';
    } else if (bold) {
      formatted = '**$formatted**';
    } else if (italic) {
      formatted = '*$formatted*';
    }
    return '$leading$formatted$trailing';
  }

  String _renderTable(XmlElement table) {
    final rows = <List<Object?>>[];
    for (final tr in table.descendantElements) {
      if (tr.name.local != 'tr') continue;
      // Пропускаем строки вложенных таблиц.
      var parent = tr.parent;
      var nested = false;
      while (parent != null && parent != table) {
        if (parent is XmlElement && parent.name.local == 'tbl') {
          nested = true;
          break;
        }
        parent = parent.parent;
      }
      if (nested) continue;
      final cells = <Object?>[];
      for (final tc in _children(tr, 'tc')) {
        final cellBuffer = StringBuffer();
        for (final p in _children(tc, 'p')) {
          final text = _renderInlines(p).trim();
          if (text.isEmpty) continue;
          if (cellBuffer.isNotEmpty) cellBuffer.write('<br>');
          cellBuffer.write(text.replaceAll('\n', '<br>'));
        }
        if (cellBuffer.isEmpty) {
          final txbx = _firstDescendant(tc, 'txbxContent');
          if (txbx != null) {
            final texts = txbx.descendantElements
                .where((element) => element.name.local == 't')
                .map((element) => element.innerText)
                .join(' ');
            cellBuffer.write(_escapeText(texts));
          }
        }
        cells.add(cellBuffer.toString());
      }
      if (cells.isNotEmpty) rows.add(cells);
    }
    return MarkdownTables.renderRows(rows);
  }

  String _linkTarget(String target) {
    final cleaned = target.trim().replaceAll(' ', '%20');
    return cleaned;
  }

  String _codeSpan(String text) {
    var maxRun = 0;
    var run = 0;
    for (final code in text.codeUnits) {
      if (code == 0x60) {
        run++;
        if (run > maxRun) maxRun = run;
      } else {
        run = 0;
      }
    }
    final delimiter = '`' * (maxRun + 1);
    return '$delimiter$text$delimiter';
  }

  String _escapeText(String text) {
    final buffer = StringBuffer();
    for (final rune in text.runes) {
      final char = String.fromCharCode(rune);
      switch (char) {
        case '\\':
        case '*':
        case '_':
        case '`':
        case '[':
        case ']':
        case '~':
          buffer
            ..write('\\')
            ..write(char);
        case '<':
          buffer.write('&lt;');
        case '>':
          buffer.write('&gt;');
        default:
          buffer.write(char);
      }
    }
    return buffer.toString();
  }
}

/// Чтение PPTX (OOXML PresentationML) → Markdown без внешних движков.
abstract final class PptxToMarkdown {
  static String convert(List<int> bytes) {
    final files = _readZip(bytes, 'PPTX');
    final presentationXml = _readTextPart(files, 'ppt/presentation.xml');
    if (presentationXml == null) {
      throw const MarkdownException(
        'Файл не является PPTX: отсутствует ppt/presentation.xml.',
      );
    }
    final XmlDocument presentation;
    try {
      presentation = XmlDocument.parse(presentationXml);
    } on XmlException catch (error) {
      throw MarkdownException('Повреждён ppt/presentation.xml.', cause: error);
    }
    final rels = _parseRelationships(
      _readTextPart(files, 'ppt/_rels/presentation.xml.rels'),
    );
    final slidePaths = <String>[];
    for (final sldId in presentation.rootElement.descendantElements) {
      if (sldId.name.local != 'sldId') continue;
      String? relId;
      for (final attribute in sldId.attributes) {
        if (attribute.name.local == 'id' && attribute.name.prefix != null) {
          relId = attribute.value;
          break;
        }
      }
      if (relId == null) continue;
      final target = rels[relId];
      if (target == null || target.isEmpty) continue;
      var normalized = target.replaceAll('\\', '/');
      if (normalized.startsWith('/')) {
        normalized = normalized.substring(1);
      } else if (!normalized.startsWith('ppt/')) {
        normalized = 'ppt/$normalized';
      }
      // Нормализация ../ в пути.
      final segments = <String>[];
      for (final segment in normalized.split('/')) {
        if (segment.isEmpty || segment == '.') continue;
        if (segment == '..') {
          if (segments.isNotEmpty) segments.removeLast();
        } else {
          segments.add(segment);
        }
      }
      slidePaths.add(segments.join('/'));
    }
    if (slidePaths.isEmpty) {
      // Fallback: все slides/slideN.xml по порядку номеров.
      final slideFiles =
          files.keys
              .where(
                (path) => RegExp(r'^ppt/slides/slide\d+\.xml$').hasMatch(path),
              )
              .toList()
            ..sort((a, b) {
              int number(String path) =>
                  int.tryParse(
                    RegExp(r'slide(\d+)\.xml$').firstMatch(path)!.group(1)!,
                  ) ??
                  0;
              return number(a).compareTo(number(b));
            });
      slidePaths.addAll(slideFiles);
    }
    final blocks = <String>[];
    for (var i = 0; i < slidePaths.length; i++) {
      final xmlText = _readTextPart(files, slidePaths[i]);
      if (xmlText == null) continue;
      final slideMarkdown = _renderSlide(xmlText, i + 1);
      if (slideMarkdown.trim().isNotEmpty) blocks.add(slideMarkdown.trim());
    }
    final text = blocks.join('\n\n').trim();
    return text.isEmpty ? '' : '$text\n';
  }

  static String _renderSlide(String xmlText, int slideNumber) {
    final XmlDocument document;
    try {
      document = XmlDocument.parse(xmlText);
    } on XmlException {
      return '';
    }
    String? title;
    final subtitleLines = <String>[];
    final bodyBlocks = <String>[];
    final shapeBlocks = <String>[];

    void visitShapes(XmlElement parent) {
      for (final element in parent.children.whereType<XmlElement>()) {
        final name = element.name.local;
        if (name == 'grpSp') {
          visitShapes(element);
        } else if (name == 'sp') {
          final ph = _firstDescendant(element, 'ph');
          final phType = (_attr(ph, 'type') ?? '').toLowerCase();
          final txBody = _firstChild(element, 'txBody');
          if (txBody == null) {
            // Фигура без текста: ищем таблицу внутри?
            continue;
          }
          final paragraphs = _renderPptxTextBody(
            txBody,
            isTitle: phType == 'title' || phType == 'ctrtitle',
          );
          if (phType == 'title' || phType == 'ctrtitle') {
            final joined = paragraphs.join(' ').trim();
            if (joined.isNotEmpty) title ??= joined;
          } else if (phType == 'subtitle') {
            for (final p in paragraphs) {
              final trimmed = p.trim();
              if (trimmed.isNotEmpty) {
                subtitleLines.add(trimmed.replaceFirst(RegExp(r'^- '), ''));
              }
            }
          } else {
            if (paragraphs.isNotEmpty) bodyBlocks.add(paragraphs.join('\n'));
          }
        } else if (name == 'graphicFrame') {
          final table = _firstDescendant(element, 'tbl');
          if (table != null) {
            final rendered = _renderPptxTable(table);
            if (rendered.isNotEmpty) shapeBlocks.add(rendered);
          }
        } else if (name == 'pic') {
          final cNvPr = _firstDescendant(element, 'cNvPr');
          final descr = (_attr(cNvPr, 'descr') ?? _attr(cNvPr, 'name') ?? '')
              .trim();
          if (descr.isNotEmpty) {
            shapeBlocks.add('_Изображение: ${descr}_');
          }
        } else if (name == 'AlternateContent') {
          final choice =
              _firstChild(element, 'Choice') ??
              _firstChild(element, 'Fallback');
          if (choice != null) visitShapes(choice);
        }
      }
    }

    final spTree = _firstDescendant(document.rootElement, 'spTree');
    if (spTree != null) visitShapes(spTree);

    final buffer = StringBuffer();
    final heading = (title == null || title!.trim().isEmpty)
        ? 'Слайд $slideNumber'
        : title!.trim();
    buffer.writeln('## $heading');
    if (subtitleLines.isNotEmpty) {
      buffer
        ..writeln()
        ..writeln('*${subtitleLines.join(' — ')}*');
    }
    if (bodyBlocks.isNotEmpty) {
      buffer
        ..writeln()
        ..writeln(
          bodyBlocks.where((block) => block.trim().isNotEmpty).join('\n\n'),
        );
    }
    if (shapeBlocks.isNotEmpty) {
      buffer
        ..writeln()
        ..writeln(shapeBlocks.join('\n\n'));
    }
    return buffer.toString().trim();
  }

  static List<String> _renderPptxTextBody(
    XmlElement txBody, {
    required bool isTitle,
  }) {
    final lines = <String>[];
    for (final paragraph in _children(txBody, 'p')) {
      final pPr = _firstChild(paragraph, 'pPr');
      final lvl = int.tryParse(_attr(pPr, 'lvl') ?? '0') ?? 0;
      final hasBullet =
          _firstChild(pPr, 'buChar') != null ||
          _firstChild(pPr, 'buAutoNum') != null ||
          _firstChild(pPr, 'buNone') == null && !isTitle;
      final text = StringBuffer();
      for (final child in paragraph.children.whereType<XmlElement>()) {
        final name = child.name.local;
        if (name == 'r' || name == 'fld') {
          final rPr = _firstChild(child, 'rPr');
          final t = _firstChild(child, 't');
          if (t == null) continue;
          var value = t.innerText;
          if (!isTitle) {
            if (_attr(rPr, 'b') == '1') {
              value = '**$value**';
            }
            if (_attr(rPr, 'i') == '1') {
              value = '*$value*';
            }
          }
          text.write(value);
        } else if (name == 'br') {
          text.write('  \n');
        } else if (name == 'fld') {
          // Поля слайдов (номер и т.п.) пропускаем.
        }
      }
      final content = text.toString().trim();
      if (content.isEmpty) continue;
      if (isTitle) {
        lines.add(content);
      } else if (hasBullet) {
        final indent = '  ' * lvl;
        lines.add('$indent- $content');
      } else {
        lines.add(content);
      }
    }
    return lines;
  }

  static String _renderPptxTable(XmlElement table) {
    final rows = <List<Object?>>[];
    for (final tr in _children(table, 'tr')) {
      final cells = <Object?>[];
      for (final tc in _children(tr, 'tc')) {
        final txBody = _firstChild(tc, 'txBody');
        final text = txBody == null
            ? ''
            : _renderPptxTextBody(txBody, isTitle: false)
                  .map(
                    (line) => line.replaceFirst(RegExp(r'^\s*-\s*'), '').trim(),
                  )
                  .where((line) => line.isNotEmpty)
                  .join('<br>');
        cells.add(text);
      }
      if (cells.isNotEmpty) rows.add(cells);
    }
    return MarkdownTables.renderRows(rows);
  }
}
