import 'dart:convert';
import 'dart:typed_data';

import 'package:markdown/markdown.dart' as md;

import '../data/structured_data.dart';
import '../ocr/xlsx_writer.dart';
import 'html_to_markdown.dart';

/// Ошибка конвертации Markdown/таблиц (понятное русское сообщение).
class MarkdownException implements Exception {
  const MarkdownException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => message;
}

/// Извлечённая из Markdown GFM-таблица (plain-text значения ячеек).
class MarkdownTable {
  const MarkdownTable({
    required this.title,
    required this.headers,
    required this.rows,
  });

  final String title;
  final List<String> headers;
  final List<List<String>> rows;

  int get columnCount => headers.length;

  List<List<Object?>> toGrid() {
    return <List<Object?>>[
      <Object?>[...headers],
      for (final row in rows)
        <Object?>[
          for (var i = 0; i < headers.length; i++) i < row.length ? row[i] : '',
        ],
    ];
  }
}

/// Конвертация Markdown ↔ таблицы/структурированные данные (JSON/YAML/XML).
abstract final class MarkdownTables {
  static final RegExp _headingPattern = RegExp(r'^\s{0,3}#{1,6}\s+(.*)$');
  static final RegExp _separatorCell = RegExp(r'^:?-{3,}:?$');
  static final RegExp _pipeSplit = RegExp(r'(?<!\\)\|');

  /// Извлекает все GFM-таблицы из [markdown]. Заголовок таблицы — ближайший
  /// предшествующий заголовок Markdown (или «Таблица N»).
  static List<MarkdownTable> extract(String markdown) {
    final lines = markdown
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .split('\n');
    final tables = <MarkdownTable>[];
    String? currentHeading;
    var index = 0;
    while (index < lines.length) {
      final line = lines[index];
      final headingMatch = _headingPattern.firstMatch(line);
      if (headingMatch != null) {
        currentHeading = _plainInline(headingMatch.group(1)!.trim());
        index++;
        continue;
      }
      if (index + 1 >= lines.length ||
          !_looksLikeTableRow(line) ||
          !_isSeparatorLine(lines[index + 1])) {
        index++;
        continue;
      }
      final headerCells = _splitRow(line);
      final separatorCells = _splitRow(lines[index + 1]);
      if (separatorCells.isEmpty) {
        index++;
        continue;
      }
      final rows = <List<String>>[];
      var cursor = index + 2;
      while (cursor < lines.length) {
        final candidate = lines[cursor];
        if (candidate.trim().isEmpty) break;
        if (!_looksLikeTableRow(candidate)) break;
        if (_headingPattern.hasMatch(candidate)) break;
        if (cursor + 1 < lines.length && _isSeparatorLine(lines[cursor + 1])) {
          break;
        }
        final cells = _splitRow(candidate).map(_plainInline).toList();
        rows.add(cells);
        cursor++;
      }
      final headers = headerCells.map(_plainInline).toList();
      final columns = headers.length;
      tables.add(
        MarkdownTable(
          title: (currentHeading == null || currentHeading.isEmpty)
              ? 'Таблица ${tables.length + 1}'
              : currentHeading,
          headers: List<String>.generate(
            columns,
            (i) => i < headers.length ? headers[i] : '',
          ),
          rows: rows
              .map(
                (row) => List<String>.generate(
                  columns,
                  (i) => i < row.length ? row[i] : '',
                ),
              )
              .toList(growable: false),
        ),
      );
      index = cursor;
    }
    return tables;
  }

  static bool _looksLikeTableRow(String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) return false;
    if (!trimmed.contains('|')) return false;
    // Строка-разделитель сама по себе не является строкой данных.
    return _splitRow(trimmed).isNotEmpty;
  }

  static bool _isSeparatorLine(String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty || !trimmed.contains('|')) return false;
    final cells = _splitRow(trimmed);
    if (cells.isEmpty) return false;
    return cells.every((cell) => _separatorCell.hasMatch(cell.trim()));
  }

  static List<String> _splitRow(String line) {
    var value = line.trim();
    if (value.startsWith('|')) value = value.substring(1);
    if (value.endsWith('|') && !value.endsWith(r'\|')) {
      value = value.substring(0, value.length - 1);
    }
    if (value.isEmpty) return const <String>[];
    return value
        .split(_pipeSplit)
        .map((cell) => cell.replaceAll(r'\|', '|').trim())
        .toList(growable: false);
  }

  static String _plainInline(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final html = md.markdownToHtml(
      trimmed,
      extensionSet: md.ExtensionSet.gitHubFlavored,
      inlineOnly: true,
      enableTagfilter: true,
    );
    final text = HtmlToMarkdown.toPlainText('<p>$html</p>')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return text.replaceAll(' | ', ' | ');
  }

  /// Рендерит строки таблицы в GFM-Markdown (первая строка — заголовок).
  static String renderRows(List<List<Object?>> rows) {
    final nonEmpty = rows
        .where((row) => row.any((cell) => cell != null))
        .toList();
    if (nonEmpty.isEmpty) return '';
    var columns = 0;
    for (final row in nonEmpty) {
      if (row.length > columns) columns = row.length;
    }
    if (columns == 0) return '';
    String cell(List<Object?> row, int index) {
      if (index >= row.length) return '';
      return _escapeTableCell(formatCell(row[index]));
    }

    final buffer = StringBuffer();
    buffer.writeln(
      '| ${List<String>.generate(columns, (i) => cell(nonEmpty.first, i)).join(' | ')} |',
    );
    buffer.writeln('| ${List<String>.filled(columns, '---').join(' | ')} |');
    for (final row in nonEmpty.skip(1)) {
      buffer.writeln(
        '| ${List<String>.generate(columns, (i) => cell(row, i)).join(' | ')} |',
      );
    }
    return buffer.toString().trim();
  }

  static String _escapeTableCell(String value) => value
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .replaceAll('\n', '<br>')
      .replaceAll('|', r'\|')
      .trim();

  /// Строковое представление значения клетки для Markdown/CSV.
  static String formatCell(Object? value) {
    if (value == null) return '';
    if (value is String) return value;
    if (value is bool) return value ? 'true' : 'false';
    if (value is int) return value.toString();
    if (value is double) {
      if (!value.isFinite) return value.toString();
      if (value == value.roundToDouble() && value.abs() < 1e15) {
        return value.toStringAsFixed(0);
      }
      return value.toString();
    }
    if (value is DateTime) return value.toIso8601String();
    if (value is Map || value is List) {
      return jsonEncode(value);
    }
    return '$value';
  }

  /// Rows таблицы (первая строка — заголовки) → XLSX-байты.
  static Uint8List rowsToXlsx(List<MarkdownTable> tables) {
    if (tables.isEmpty) {
      throw const MarkdownException('В документе Markdown не найдены таблицы.');
    }
    return XlsxWriter.write(
      sheets: <XlsxSheet>[
        for (var i = 0; i < tables.length; i++)
          XlsxSheet(
            name: tables[i].title.trim().isEmpty
                ? 'Таблица ${i + 1}'
                : tables[i].title.trim(),
            rows: tables[i].toGrid(),
          ),
      ],
    );
  }

  /// Markdown-таблицы → CSV/TSV (UTF-8, CRLF). При нескольких таблицах
  /// блоки разделяются пустой строкой и заголовком таблицы.
  static String tablesToDelimited(
    List<MarkdownTable> tables, {
    required bool tsv,
  }) {
    if (tables.isEmpty) {
      throw const MarkdownException('В документе Markdown не найдены таблицы.');
    }
    final delimiter = tsv ? '\t' : ',';
    final rows = <List<Object?>>[];
    for (var i = 0; i < tables.length; i++) {
      final table = tables[i];
      if (tables.length > 1) {
        if (rows.isNotEmpty) rows.add(const <Object?>[]);
        rows.add(<Object?>[table.title]);
      }
      rows.addAll(table.toGrid());
    }
    final buffer = StringBuffer();
    String escape(Object? cell) {
      final text = formatCell(cell);
      if (text.contains(delimiter) ||
          text.contains('"') ||
          text.contains('\n') ||
          text.contains('\r')) {
        return '"${text.replaceAll('"', '""')}"';
      }
      return text;
    }

    for (final row in rows) {
      buffer
        ..write(row.map(escape).join(delimiter))
        ..write('\r\n');
    }
    return buffer.toString();
  }

  /// CSV/TSV → Markdown-таблица.
  static String fromDelimitedBytes(List<int> bytes, StructuredFormat format) {
    final decoded = StructuredDataCodec.decode(bytes, format);
    final grid = _asRows(decoded);
    if (grid.isEmpty) {
      throw const MarkdownException('Таблица CSV/TSV пуста.');
    }
    return '${renderRows(grid)}\n';
  }

  /// XLSX → Markdown (заголовки `## <лист>` при нескольких листах или при
  /// явном [includeSheetHeadings]).
  static String fromXlsxBytes(
    List<int> bytes, {
    String? sheetName,
    bool? includeSheetHeadings,
  }) {
    final document = XlsxReader.read(bytes);
    if (document.sheets.isEmpty) {
      throw const MarkdownException('В книге XLSX нет листов.');
    }
    List<XlsxSheetData> selected;
    if (sheetName != null && sheetName.trim().isNotEmpty) {
      final sheet = document.findSheet(sheetName.trim());
      if (sheet == null) {
        throw MarkdownException(
          'Лист «$sheetName» не найден. Доступные листы: '
          '${document.sheets.map((sheet) => sheet.name).join(', ')}.',
        );
      }
      selected = <XlsxSheetData>[sheet];
    } else {
      selected = document.sheets;
    }
    final headings = includeSheetHeadings ?? (selected.length > 1);
    final blocks = <String>[];
    for (final sheet in selected) {
      final table = renderRows(sheet.rows);
      final buffer = StringBuffer();
      if (headings) {
        final title = sheet.name.trim().isEmpty ? 'Лист' : sheet.name.trim();
        buffer.writeln('## $title');
        buffer.writeln();
      }
      if (table.isNotEmpty) {
        buffer.writeln(table);
      } else if (!headings) {
        buffer.writeln('_Лист пуст._');
      }
      blocks.add(buffer.toString().trim());
    }
    return '${blocks.where((block) => block.isNotEmpty).join('\n\n')}\n';
  }

  /// JSON/YAML/XML → читаемый Markdown (заголовки/списки/таблицы).
  static String fromStructuredBytes(List<int> bytes, StructuredFormat format) {
    final value = StructuredDataCodec.decode(bytes, format);
    return fromStructuredValue(value);
  }

  /// Каноническое значение (Map/List/scalar) → Markdown.
  static String fromStructuredValue(Object? value) {
    final buffer = StringBuffer();
    if (value is Map) {
      final map = value.cast<Object?, Object?>();
      if (map.isEmpty) {
        buffer.writeln('_Данные пусты._');
      } else {
        var first = true;
        for (final entry in map.entries) {
          if (!first) buffer.writeln();
          first = false;
          final key = '${entry.key}'.trim().isEmpty
              ? 'Без названия'
              : '${entry.key}'.trim();
          buffer.writeln('## $key');
          buffer.writeln();
          final body = _renderStructuredValue(entry.value, depth: 0);
          if (body.isNotEmpty) buffer.writeln(body);
        }
      }
    } else {
      final body = _renderStructuredValue(value, depth: 0);
      if (body.isNotEmpty) buffer.writeln(body);
    }
    final text = buffer.toString().trim();
    return text.isEmpty ? '' : '$text\n';
  }

  static String _renderStructuredValue(Object? value, {required int depth}) {
    if (value is Map) {
      final map = value.cast<Object?, Object?>();
      if (map.isEmpty) return '_пусто_';
      final indent = '  ' * depth;
      final buffer = StringBuffer();
      for (final entry in map.entries) {
        final key = '${entry.key}';
        final nested = entry.value;
        if (nested is Map || nested is List) {
          buffer.writeln('$indent- **$key**:');
          final inner = _renderStructuredValue(nested, depth: depth + 1);
          if (inner.isNotEmpty) buffer.writeln(inner);
        } else {
          buffer.writeln('$indent- **$key**: ${formatCell(nested)}');
        }
      }
      return buffer.toString().trimRight();
    }
    if (value is List) {
      if (value.isEmpty) return '_пусто_';
      if (value.every((item) => item is Map)) {
        final keys = <String>[];
        for (final item in value) {
          for (final key in (item as Map).keys) {
            final name = '$key';
            if (!keys.contains(name)) keys.add(name);
          }
        }
        final rows = <List<Object?>>[
          keys,
          for (final item in value)
            <Object?>[
              for (final key in keys)
                (item as Map)[key] ??
                    (item.containsKey(key)
                        ? null
                        : _lookupStringKey(item, key)),
            ],
        ];
        return renderRows(rows);
      }
      final indent = '  ' * depth;
      final buffer = StringBuffer();
      for (final item in value) {
        if (item is Map || item is List) {
          buffer.writeln('$indent-');
          final inner = _renderStructuredValue(item, depth: depth + 1);
          if (inner.isNotEmpty) buffer.writeln(inner);
        } else {
          buffer.writeln('$indent- ${formatCell(item)}');
        }
      }
      return buffer.toString().trimRight();
    }
    return formatCell(value);
  }

  static Object? _lookupStringKey(Map map, String key) {
    for (final entry in map.entries) {
      if ('${entry.key}' == key) return entry.value;
    }
    return null;
  }

  static List<List<Object?>> _asRows(Object? decoded) {
    if (decoded is List) {
      return decoded
          .map(
            (row) => row is List
                ? row.cast<Object?>().toList(growable: false)
                : <Object?>[row],
          )
          .toList(growable: false);
    }
    throw const MarkdownException('Ожидалась таблица (список строк).');
  }
}
