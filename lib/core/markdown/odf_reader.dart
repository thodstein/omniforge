import 'dart:convert';
import 'dart:typed_data';

import 'package:xml/xml.dart' as xml;

import '../archive/zip_preflight.dart';

/// Ошибка чтения ODF (ODT/ODS/ODP) в безопасном просмотре (на русском).
class OdfReadException implements Exception {
  const OdfReadException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Безопасное чтение OpenDocument (ODT/ODS/ODP) в читаемый текст/Markdown.
///
/// Читается только `content.xml` из ZIP-контейнера (с предполётной проверкой
/// [inspectZipBytes] и лимитом распаковки [readZipEntryLimited]); макросы,
/// скрипты, внешние ссылки и встроенные объекты не выполняются и не
/// загружаются. Поддерживаются заголовки, абзацы, списки, таблицы и слайды.
abstract final class OdfToMarkdown {
  static const int maxEntries = 512;
  static const int maxTotalUncompressedBytes = 64 * 1024 * 1024;
  static const int maxContentXmlBytes = 20 * 1024 * 1024;
  static const int _maxBlocks = 20000;
  static const int _maxOutputChars = 4 * 1024 * 1024;
  static const int _maxRepeatedColumns = 64;
  static const int _maxRepeatedRows = 100;
  static const int _maxRowsPerTable = 5000;

  /// Извлекает текст из ODF-файла (формат определяется по `content.xml`).
  static Future<String> convert(Uint8List bytes, {String? label}) async {
    final prefix = label == null || label.trim().isEmpty
        ? ''
        : ' «${label.trim()}»';
    final ZipPreflightResult zip;
    try {
      zip = inspectZipBytes(
        bytes,
        maxEntries: maxEntries,
        maxTotalUncompressedBytes: maxTotalUncompressedBytes,
      );
    } on ZipPreflightException catch (error) {
      throw OdfReadException('Недопустимый ODF$prefix: ${error.message}');
    }
    ZipEntryInfo? contentEntry;
    for (final entry in zip.entries) {
      if (entry.isDirectory) continue;
      if (entry.name.replaceAll('\\', '/').toLowerCase() == 'content.xml') {
        contentEntry = entry;
        break;
      }
    }
    if (contentEntry == null) {
      throw OdfReadException('В документе ODF$prefix отсутствует content.xml.');
    }
    if (contentEntry.uncompressedSize > maxContentXmlBytes) {
      throw OdfReadException(
        'Часть content.xml слишком большая для безопасного просмотра '
        '(лимит ${maxContentXmlBytes ~/ (1024 * 1024)} МБ).',
      );
    }
    final Uint8List raw;
    try {
      raw = await readZipEntryLimited(
        bytes,
        contentEntry,
        maxBytes: maxContentXmlBytes,
      );
    } on ZipPreflightException catch (error) {
      throw OdfReadException(
        'Не удалось безопасно распаковать content.xml: ${error.message}',
      );
    }
    if (raw.length > maxContentXmlBytes) {
      throw OdfReadException(
        'Часть content.xml слишком большая для безопасного просмотра '
        '(лимит ${maxContentXmlBytes ~/ (1024 * 1024)} МБ).',
      );
    }
    final String xmlText;
    try {
      var text = utf8.decode(raw);
      if (text.startsWith('\uFEFF')) text = text.substring(1);
      xmlText = text;
    } on FormatException catch (error) {
      throw OdfReadException(
        'content.xml не является корректным UTF-8: ${error.message}',
      );
    }
    final xml.XmlDocument document;
    try {
      document = xml.XmlDocument.parse(xmlText);
    } on Object catch (error) {
      throw OdfReadException('Повреждённый XML в content.xml: $error');
    }
    return _OdfTextBuilder().build(document);
  }
}

class _OdfTextBuilder {
  final List<String> _blocks = <String>[];
  bool _truncated = false;

  String build(xml.XmlDocument document) {
    final root = document.rootElement;
    final body =
        _firstDescendant(root, 'text') ??
        _firstDescendant(root, 'spreadsheet') ??
        _firstDescendant(root, 'presentation');
    if (body == null) {
      _collectFallback(root);
    } else {
      switch (body.name.local) {
        case 'spreadsheet':
          _writeSpreadsheet(body);
        case 'presentation':
          _writePresentation(body);
        default:
          _writeTextDocument(body);
      }
    }
    if (_truncated) {
      _blocks.add('…');
    }
    return _blocks.join('\n\n').trim();
  }

  void _addBlock(String value) {
    if (_blocks.length >= OdfToMarkdown._maxBlocks) {
      _truncated = true;
      return;
    }
    final text = value.trim();
    if (text.isEmpty) return;
    _blocks.add(text);
  }

  int get _totalChars {
    var total = 0;
    for (final block in _blocks) {
      total += block.length + 2;
    }
    return total;
  }

  bool _overLimit() {
    if (_totalChars >= OdfToMarkdown._maxOutputChars) {
      _truncated = true;
      return true;
    }
    return false;
  }

  // ---------------------------------------------------------------------------
  // ODT (office:text)
  // ---------------------------------------------------------------------------

  void _writeTextDocument(xml.XmlElement body) {
    _writeTextBlocks(body, indent: 0);
  }

  void _writeTextBlocks(xml.XmlElement container, {required int indent}) {
    for (final node in container.children.whereType<xml.XmlElement>()) {
      if (_overLimit()) return;
      final local = node.name.local;
      switch (local) {
        case 'h':
          final level = _headingLevel(node);
          final text = _paragraph(node);
          if (text.isNotEmpty) {
            _addBlock('${'#' * level} $text');
          }
        case 'p':
          final text = _paragraph(node);
          if (text.isNotEmpty) {
            final pad = '  ' * indent;
            _addBlock('$pad$text');
          }
        case 'list':
          _writeList(node, indent: indent);
        case 'table':
          _writeTable(node);
        case 'section':
        case 'frame':
        case 'text-box':
        case 'index-body':
        case 'list-item':
        case 'list-header':
          _writeTextBlocks(node, indent: indent);
        default:
          if (local == 'table-of-content') {
            _writeTextBlocks(node, indent: indent);
          }
      }
    }
  }

  void _writeList(xml.XmlElement list, {required int indent}) {
    for (final node in list.children.whereType<xml.XmlElement>()) {
      if (_overLimit()) return;
      final local = node.name.local;
      if (local != 'list-item' && local != 'list-header') continue;
      for (final child in node.children.whereType<xml.XmlElement>()) {
        if (_overLimit()) return;
        final childLocal = child.name.local;
        if (childLocal == 'p' || childLocal == 'h') {
          final text = _paragraph(child);
          if (text.isNotEmpty) {
            final pad = '  ' * indent;
            _addBlock('$pad- $text');
          }
        } else if (childLocal == 'list') {
          _writeList(child, indent: indent + 1);
        } else if (childLocal == 'table') {
          _writeTable(child);
        } else {
          _writeTextBlocks(child, indent: indent);
        }
      }
    }
  }

  void _writeTable(xml.XmlElement table) {
    final rows = <List<String>>[];
    void collectRows(xml.XmlElement container) {
      for (final node in container.children.whereType<xml.XmlElement>()) {
        if (_overLimit() || rows.length >= OdfToMarkdown._maxRowsPerTable) {
          _truncated = true;
          return;
        }
        final local = node.name.local;
        if (local == 'table-row') {
          final cells = _tableRowCells(node);
          if (cells.any((cell) => cell.isNotEmpty)) {
            rows.add(cells);
          }
        } else if (local == 'table-header-rows' ||
            local == 'table-row-group' ||
            local == 'table-rows') {
          collectRows(node);
        }
      }
    }

    collectRows(table);
    if (rows.isEmpty) return;
    final buffer = StringBuffer();
    for (final row in rows) {
      buffer.writeln(row.join(' | '));
    }
    _addBlock(buffer.toString());
  }

  List<String> _tableRowCells(xml.XmlElement row) {
    final cells = <String>[];
    for (final node in row.children.whereType<xml.XmlElement>()) {
      final local = node.name.local;
      if (local != 'table-cell' && local != 'covered-table-cell') continue;
      final repeats = _positiveInt(
        _attr(node, 'number-columns-repeated'),
        fallback: 1,
      );
      final text = _cellText(node);
      final copies = repeats.clamp(1, OdfToMarkdown._maxRepeatedColumns);
      for (var i = 0; i < copies; i++) {
        cells.add(text);
      }
    }
    while (cells.isNotEmpty && cells.last.isEmpty) {
      cells.removeLast();
    }
    return cells;
  }

  // ---------------------------------------------------------------------------
  // ODS (office:spreadsheet)
  // ---------------------------------------------------------------------------

  void _writeSpreadsheet(xml.XmlElement spreadsheet) {
    final sheets = spreadsheet.children
        .whereType<xml.XmlElement>()
        .where((element) => element.name.local == 'table')
        .toList(growable: false);
    for (final sheet in sheets) {
      if (_overLimit()) return;
      final name = (_attr(sheet, 'name') ?? '').trim();
      final rows = <List<String>>[];
      void collectRows(xml.XmlElement container) {
        for (final node in container.children.whereType<xml.XmlElement>()) {
          if (_overLimit() || rows.length >= OdfToMarkdown._maxRowsPerTable) {
            _truncated = true;
            return;
          }
          final local = node.name.local;
          if (local == 'table-row') {
            final cells = _tableRowCells(node);
            if (cells.any((cell) => cell.isNotEmpty)) {
              rows.add(cells);
              final repeat = _positiveInt(
                _attr(node, 'number-rows-repeated'),
                fallback: 1,
              );
              if (repeat > 1 && rows.length < OdfToMarkdown._maxRowsPerTable) {
                final copies = repeat.clamp(1, OdfToMarkdown._maxRepeatedRows);
                for (var i = 1; i < copies; i++) {
                  if (rows.length >= OdfToMarkdown._maxRowsPerTable) {
                    _truncated = true;
                    break;
                  }
                  rows.add(List<String>.of(cells));
                }
              }
            }
          } else if (local == 'table-header-rows' ||
              local == 'table-row-group' ||
              local == 'table-rows') {
            collectRows(node);
          }
        }
      }

      collectRows(sheet);
      if (rows.isEmpty) continue;
      final buffer = StringBuffer();
      if (name.isNotEmpty) {
        buffer.writeln('## $name');
        buffer.writeln();
      }
      for (final row in rows) {
        buffer.writeln(row.join(' | '));
      }
      _addBlock(buffer.toString());
    }
  }

  // ---------------------------------------------------------------------------
  // ODP (office:presentation)
  // ---------------------------------------------------------------------------

  void _writePresentation(xml.XmlElement presentation) {
    final pages = presentation.children
        .whereType<xml.XmlElement>()
        .where((element) => element.name.local == 'page')
        .toList(growable: false);
    for (var i = 0; i < pages.length; i++) {
      if (_overLimit()) return;
      final page = pages[i];
      final lines = <String>[];
      void visit(xml.XmlElement container, {required int listDepth}) {
        for (final node in container.children.whereType<xml.XmlElement>()) {
          final local = node.name.local;
          if (local == 'p') {
            final text = _paragraph(node);
            if (text.isNotEmpty) {
              final pad = '  ' * listDepth;
              lines.add('$pad$text');
            }
          } else if (local == 'list') {
            _collectListLines(node, lines, indent: listDepth);
          } else if (local == 'table') {
            final tableLines = <String>[];
            _writeTableLines(node, tableLines);
            lines.addAll(tableLines);
          } else if (local == 'notes') {
            // Заметки докладчика не показываем в тексте слайда.
            continue;
          } else {
            visit(node, listDepth: listDepth);
          }
        }
      }

      visit(page, listDepth: 0);
      if (lines.isEmpty) continue;
      final buffer = StringBuffer();
      buffer.writeln('## Слайд ${i + 1}');
      buffer.writeln();
      buffer.write(lines.join('\n'));
      _addBlock(buffer.toString());
    }
  }

  void _collectListLines(
    xml.XmlElement list,
    List<String> lines, {
    required int indent,
  }) {
    for (final node in list.children.whereType<xml.XmlElement>()) {
      final local = node.name.local;
      if (local != 'list-item' && local != 'list-header') continue;
      for (final child in node.children.whereType<xml.XmlElement>()) {
        final childLocal = child.name.local;
        if (childLocal == 'p' || childLocal == 'h') {
          final text = _paragraph(child);
          if (text.isNotEmpty) {
            lines.add('${'  ' * indent}- $text');
          }
        } else if (childLocal == 'list') {
          _collectListLines(child, lines, indent: indent + 1);
        } else {
          final text = _paragraph(child);
          if (text.isNotEmpty) lines.add('${'  ' * indent}$text');
        }
      }
    }
  }

  void _writeTableLines(xml.XmlElement table, List<String> lines) {
    void collect(xml.XmlElement container) {
      for (final node in container.children.whereType<xml.XmlElement>()) {
        final local = node.name.local;
        if (local == 'table-row') {
          final cells = _tableRowCells(node);
          if (cells.any((cell) => cell.isNotEmpty)) {
            lines.add(cells.join(' | '));
          }
        } else if (local == 'table-header-rows' ||
            local == 'table-row-group' ||
            local == 'table-rows') {
          collect(node);
        }
      }
    }

    collect(table);
  }

  // ---------------------------------------------------------------------------
  // Общее извлечение текста
  // ---------------------------------------------------------------------------

  void _collectFallback(xml.XmlElement root) {
    void visit(xml.XmlElement element) {
      if (_overLimit()) return;
      final local = element.name.local;
      if (local == 'p' || local == 'h') {
        final text = _paragraph(element);
        if (local == 'h') {
          _addBlock('## $text');
        } else if (text.isNotEmpty) {
          _addBlock(text);
        }
        return;
      }
      for (final child in element.children.whereType<xml.XmlElement>()) {
        visit(child);
      }
    }

    visit(root);
  }

  String _cellText(xml.XmlElement cell) {
    final parts = <String>[];
    void collect(xml.XmlElement container) {
      for (final node in container.children.whereType<xml.XmlElement>()) {
        final local = node.name.local;
        if (local == 'p' || local == 'h') {
          final text = _paragraph(node).replaceAll('\n', ' ');
          if (text.isNotEmpty) parts.add(text);
        } else if (local == 'list') {
          final lines = <String>[];
          _collectListLines(node, lines, indent: 0);
          parts.addAll(
            lines
                .map((line) => line.replaceFirst(RegExp(r'^\s*-\s*'), ''))
                .where((line) => line.isNotEmpty),
          );
        } else if (local == 'table') {
          final lines = <String>[];
          _writeTableLines(node, lines);
          parts.addAll(lines);
        } else {
          collect(node);
        }
      }
    }

    collect(cell);
    if (parts.isEmpty) {
      // Ячейки с типизированным значением без текстового абзаца.
      final value =
          _attr(cell, 'string-value') ??
          _attr(cell, 'value') ??
          _attr(cell, 'date-value') ??
          _attr(cell, 'boolean-value');
      if (value != null && value.trim().isNotEmpty) {
        return value.trim();
      }
    }
    return parts.join(' ').trim();
  }

  String _paragraph(xml.XmlElement element) {
    final raw = _inlineText(element);
    return _normalizeBlock(raw);
  }

  String _inlineText(xml.XmlElement element) {
    final buffer = StringBuffer();
    void visit(xml.XmlNode node, int depth) {
      if (depth > 64) return;
      if (node is xml.XmlText) {
        buffer.write(node.value);
        return;
      }
      if (node is! xml.XmlElement) return;
      final local = node.name.local;
      switch (local) {
        case 's':
          final count = int.tryParse(_attr(node, 'c') ?? '') ?? 1;
          buffer.write(' ' * count.clamp(1, 64));
          return;
        case 'tab':
          buffer.write('\t');
          return;
        case 'line-break':
          buffer.write('\n');
          return;
        case 'annotation':
        case 'annotation-end':
        case 'note':
          return;
        default:
          for (final child in node.children) {
            visit(child, depth + 1);
          }
      }
    }

    for (final child in element.children) {
      visit(child, 0);
    }
    return buffer.toString();
  }

  String _normalizeBlock(String raw) {
    final cleaned = <String>[];
    for (final line in raw.split('\n')) {
      final value = line.replaceAll(RegExp(r'[ \u00A0]+'), ' ').trim();
      if (value.isNotEmpty) cleaned.add(value);
    }
    return cleaned.join('\n').trim();
  }

  int _headingLevel(xml.XmlElement heading) {
    final raw = int.tryParse(_attr(heading, 'outline-level') ?? '');
    if (raw == null) return 1;
    return raw.clamp(1, 6);
  }

  int _positiveInt(String? raw, {required int fallback}) {
    final value = int.tryParse(raw?.trim() ?? '');
    if (value == null || value < 1) return fallback;
    return value;
  }

  static String? _attr(xml.XmlElement element, String local) {
    for (final attribute in element.attributes) {
      if (attribute.name.local == local) return attribute.value;
    }
    return null;
  }

  static xml.XmlElement? _firstDescendant(xml.XmlElement root, String local) {
    for (final element in root.descendantElements) {
      if (element.name.local == local) return element;
    }
    return null;
  }
}
