import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart' as xml;

import '../archive/zip_preflight.dart';
import '../logging/app_logger.dart';
import 'xlsx_table.dart';

/// Результат пакетной генерации документов Mail Merge.
class MailMergeResult {
  const MailMergeResult({
    required this.files,
    required this.rowCount,
    this.warnings = const <String>[],
  });

  /// Созданные DOCX-файлы в порядке строк данных.
  final List<File> files;

  /// Количество сгенерированных документов (непустых строк данных).
  final int rowCount;

  /// Предупреждения (например, о неизвестных плейсхолдерах).
  final List<String> warnings;
}

/// Пакетная генерация DOCX по шаблону и таблице XLSX/строкам (Mail Merge).
///
/// Шаблон — DOCX (ZIP, обязательны `[Content_Types].xml` и
/// `word/document.xml`); обрабатываются `word/document.xml`,
/// `word/header*.xml`, `word/footer*.xml`, `word/footnotes.xml`,
/// `word/endnotes.xml`. Плейсхолдеры
/// `{{Имя}}` и `{Имя}` (с необязательными пробелами внутри скобок) заменяются
/// значениями колонок; сопоставление имён колонок регистронезависимое.
/// Плейсхолдер может быть разбит на несколько `<w:t>`-ранов внутри одного
/// абзаца: текст абзаца склеивается, замены выполняются в склеенном тексте,
/// результат записывается в первый `<w:t>`, остальные очищаются; абзацы без
/// плейсхолдеров не изменяются (атрибуты/разрывы/табы/картинки сохраняются).
/// Неизвестные плейсхолдеры остаются как есть и попадают в [warnings].
///
/// Первая строка таблицы — заголовки колонок; пустые строки данных
/// пропускаются; повторяющиеся заголовки колонок и отсутствие заголовков —
/// [SpreadsheetException]. Значения ячеек форматируются через [formatXlsxCellValue]
/// (`null` → пустая строка, `bool` → `true`/`false`, числа без лишнего `.0`).
/// В имени файла дополнительно поддерживается встроенный `{row}`/`{{row}}` —
/// порядковый номер строки данных (1..N). По умолчанию имя файла —
/// `<имя шаблона без .docx>_<row>.docx`; имена санитизируются, недопустимые
/// символы заменяются на `_`, длина ограничена. Существующие файлы не
/// перезаписываются (при совпадении добавляется `_2`, `_3`, …), если
/// [overwrite] = false; внутри одного запуска имена всегда уникальны.
abstract final class MailMerge {
  /// Запускает Mail Merge.
  ///
  /// Нужно указать ровно один источник данных: [dataXlsx] (берётся первый лист
  /// или лист [sheetName]) либо [rows] (первая строка — заголовки).
  static Future<MailMergeResult> run({
    required File templateDocx,
    File? dataXlsx,
    List<List<Object?>>? rows,
    required Directory outputDir,
    String? fileNameTemplate,
    String? sheetName,
    bool overwrite = false,
  }) async {
    if (dataXlsx == null && rows == null) {
      throw const SpreadsheetException(
        'Для Mail Merge укажите файл XLSX (dataXlsx) или строки таблицы (rows).',
      );
    }
    if (dataXlsx != null && rows != null) {
      throw const SpreadsheetException(
        'Для Mail Merge укажите только один источник данных: dataXlsx или rows.',
      );
    }

    final tableRows = dataXlsx != null
        ? await _readXlsxRows(dataXlsx, sheetName)
        : rows!;
    final template = await _loadDocxTemplate(templateDocx);
    final table = _prepareTable(tableRows);

    final templateBase = _sanitizeFileName(
      p.basenameWithoutExtension(templateDocx.path),
    );
    final warnings = <String>[];
    final warnedKeys = <String>{};
    final usedFileNames = <String>{};
    final files = <File>[];

    try {
      await outputDir.create(recursive: true);
      for (final row in table.dataRows) {
        final changedParts = <String, Uint8List>{};
        for (final part in template.xmlParts.entries) {
          final document = xml.XmlDocument.parse(part.value);
          final changed = _applyReplacements(
            document,
            row.values,
            warnings: warnings,
            warnedKeys: warnedKeys,
          );
          if (changed) {
            changedParts[part.key] = Uint8List.fromList(
              utf8.encode(document.toXmlString()),
            );
          }
        }
        final baseName = _buildBaseName(
          fileNameTemplate: fileNameTemplate,
          templateBase: templateBase,
          row: row,
          warnings: warnings,
          warnedKeys: warnedKeys,
        );
        final fileName = await _uniqueFileName(
          outputDir,
          baseName,
          usedLower: usedFileNames,
          overwrite: overwrite,
        );
        final target = File(p.join(outputDir.path, fileName));
        files.add(target);
        final bytes = _buildDocxBytes(template.entries, changedParts);
        await target.writeAsBytes(bytes, flush: true);
      }
    } on Object catch (error) {
      await _cleanupCreated(files);
      if (error is SpreadsheetException) rethrow;
      throw SpreadsheetException(
        'Ошибка генерации документов Mail Merge: $error',
        cause: error,
      );
    }

    return MailMergeResult(
      files: files,
      rowCount: files.length,
      warnings: warnings,
    );
  }
}

Future<List<List<Object?>>> _readXlsxRows(File file, String? sheetName) async {
  final workbook = await XlsxWorkbook.read(file);
  final normalizedName = sheetName?.trim();
  if (normalizedName != null && normalizedName.isNotEmpty) {
    final sheet = workbook.sheetByName(normalizedName);
    if (sheet == null) {
      throw SpreadsheetException(
        'Лист «$normalizedName» не найден в книге XLSX.',
      );
    }
    return sheet.rows;
  }
  if (workbook.sheets.isEmpty) {
    throw const SpreadsheetException('Книга XLSX не содержит листов.');
  }
  return workbook.sheets.first.rows;
}

class _DocxTemplate {
  _DocxTemplate({required this.entries, required this.xmlParts});

  final List<_DocxEntry> entries;

  /// Исходный XML обрабатываемых частей (UTF-8 строка).
  final Map<String, String> xmlParts;
}

class _DocxEntry {
  _DocxEntry.file(this.name, this.bytes) : isDirectory = false;
  _DocxEntry.directory(this.name) : isDirectory = true, bytes = null;

  final String name;
  final Uint8List? bytes;
  final bool isDirectory;
}

final RegExp _placeholderPattern = RegExp(
  r'\{\{\s*([^{}\r\n]+?)\s*\}\}|\{\s*([^{}\r\n]+?)\s*\}',
);
final RegExp _headerPartPattern = RegExp(r'^word/header\d*\.xml$');
final RegExp _footerPartPattern = RegExp(r'^word/footer\d*\.xml$');
const Set<String> _extraTextParts = <String>{
  'word/footnotes.xml',
  'word/endnotes.xml',
};
const Set<String> _reservedWindowsNames = <String>{
  'con',
  'prn',
  'aux',
  'nul',
  'com1',
  'com2',
  'com3',
  'com4',
  'com5',
  'com6',
  'com7',
  'com8',
  'com9',
  'lpt1',
  'lpt2',
  'lpt3',
  'lpt4',
  'lpt5',
  'lpt6',
  'lpt7',
  'lpt8',
  'lpt9',
};

bool _isTargetXmlPart(String name) {
  return name == 'word/document.xml' ||
      _headerPartPattern.hasMatch(name) ||
      _footerPartPattern.hasMatch(name) ||
      _extraTextParts.contains(name);
}

/// Максимальный размер файла шаблона DOCX (защита от переполнения памяти).
const int maxMailMergeTemplateBytes = 64 * 1024 * 1024;
const int maxMailMergeZipEntries = 512;
const int maxMailMergeZipUncompressedBytes = 64 * 1024 * 1024;

Future<_DocxTemplate> _loadDocxTemplate(File file) async {
  final int declaredSize;
  try {
    declaredSize = await file.length();
  } on FileSystemException catch (error) {
    throw SpreadsheetException(
      'Не удалось прочитать шаблон DOCX «${file.path}»: ${error.message}',
      cause: error,
    );
  }
  if (declaredSize > maxMailMergeTemplateBytes) {
    throw SpreadsheetException(
      'Шаблон DOCX «${p.basename(file.path)}» слишком большой '
      '(лимит ${maxMailMergeTemplateBytes ~/ (1024 * 1024)} МБ).',
    );
  }
  final Uint8List bytes;
  try {
    bytes = await file.readAsBytes();
  } on FileSystemException catch (error) {
    throw SpreadsheetException(
      'Не удалось прочитать шаблон DOCX «${file.path}»: ${error.message}',
      cause: error,
    );
  }
  final ZipPreflightResult zip;
  try {
    zip = inspectZipBytes(
      bytes,
      maxEntries: maxMailMergeZipEntries,
      maxTotalUncompressedBytes: maxMailMergeZipUncompressedBytes,
    );
  } on ZipPreflightException catch (error) {
    throw SpreadsheetException(
      'Недопустимый DOCX-шаблон: ${error.message}',
      cause: error,
    );
  }

  final entries = <_DocxEntry>[];
  final xmlParts = <String, String>{};
  var hasDocument = false;
  var hasContentTypes = false;
  for (final archiveEntry in zip.entries) {
    final name = archiveEntry.name.replaceAll('\\', '/');
    if (archiveEntry.isDirectory) {
      entries.add(_DocxEntry.directory(name));
      continue;
    }
    Uint8List data;
    try {
      data = await readZipEntryLimited(
        bytes,
        archiveEntry,
        maxBytes: maxMailMergeZipUncompressedBytes,
      );
    } on ZipPreflightException catch (error) {
      throw SpreadsheetException(
        'Не удалось безопасно распаковать часть шаблона DOCX $name: '
        '${error.message}',
        cause: error,
      );
    }
    if (name == '[Content_Types].xml') hasContentTypes = true;
    if (name == 'word/document.xml') hasDocument = true;
    if (_isTargetXmlPart(name)) {
      final String text;
      try {
        text = utf8.decode(data);
      } on FormatException catch (error) {
        throw SpreadsheetException(
          'Часть шаблона DOCX $name не является корректным UTF-8: ${error.message}',
          cause: error,
        );
      }
      try {
        xml.XmlDocument.parse(text);
      } on Object catch (error) {
        throw SpreadsheetException(
          'Некорректный XML в части шаблона DOCX $name: $error',
          cause: error,
        );
      }
      xmlParts[name] = text;
    }
    entries.add(_DocxEntry.file(name, data));
  }
  if (!hasContentTypes) {
    throw const SpreadsheetException(
      'Шаблон DOCX не содержит [Content_Types].xml.',
    );
  }
  if (!hasDocument) {
    throw const SpreadsheetException(
      'Шаблон DOCX не содержит word/document.xml.',
    );
  }
  return _DocxTemplate(entries: entries, xmlParts: xmlParts);
}

class _DataRow {
  _DataRow({required this.ordinal, required this.values});

  final int ordinal;
  final Map<String, Object?> values;
}

class _PreparedTable {
  _PreparedTable({required this.dataRows});

  final List<_DataRow> dataRows;
}

_PreparedTable _prepareTable(List<List<Object?>> rows) {
  if (rows.isEmpty) {
    throw const SpreadsheetException('Таблица данных для Mail Merge пуста.');
  }
  final headerRow = rows.first;
  final headerMap = <String, int>{};
  for (var c = 0; c < headerRow.length; c++) {
    final raw = formatXlsxCellValue(headerRow[c]).trim();
    if (raw.isEmpty) continue;
    final key = raw.toLowerCase();
    if (headerMap.containsKey(key)) {
      throw SpreadsheetException(
        'Дублирующийся заголовок колонки «$raw» в таблице данных.',
      );
    }
    headerMap[key] = c;
  }
  if (headerMap.isEmpty) {
    throw const SpreadsheetException(
      'В первой строке таблицы данных не найдены заголовки колонок.',
    );
  }

  final dataRows = <_DataRow>[];
  for (var r = 1; r < rows.length; r++) {
    final row = rows[r];
    if (_isRowEmpty(row)) continue;
    final values = <String, Object?>{};
    for (final entry in headerMap.entries) {
      final index = entry.value;
      values[entry.key] = index < row.length ? row[index] : null;
    }
    dataRows.add(_DataRow(ordinal: dataRows.length + 1, values: values));
  }
  if (dataRows.isEmpty) {
    throw const SpreadsheetException(
      'В таблице данных нет строк для генерации документов (нужна хотя бы одна строка после заголовка).',
    );
  }
  return _PreparedTable(dataRows: dataRows);
}

bool _isRowEmpty(List<Object?> row) {
  for (final value in row) {
    if (value == null) continue;
    if (value is String && value.isEmpty) continue;
    return false;
  }
  return true;
}

bool _applyReplacements(
  xml.XmlDocument document,
  Map<String, Object?> values, {
  required List<String> warnings,
  required Set<String> warnedKeys,
}) {
  var changed = false;
  for (final runs in _paragraphTextRuns(document.rootElement)) {
    if (runs.isEmpty) continue;
    final combined = runs.map((run) => run.innerText).join();
    if (!combined.contains('{')) continue;
    final replaced = _replacePlaceholders(
      combined,
      values,
      warnings: warnings,
      warnedKeys: warnedKeys,
      encode: _sanitizeXmlText,
    );
    if (replaced == combined) continue;
    runs.first.innerText = replaced;
    for (var i = 1; i < runs.length; i++) {
      runs[i].innerText = '';
    }
    changed = true;
  }
  return changed;
}

List<List<xml.XmlElement>> _paragraphTextRuns(xml.XmlElement root) {
  final paragraphs = <List<xml.XmlElement>>[];
  List<xml.XmlElement>? current;
  void walk(xml.XmlNode node) {
    if (node is xml.XmlElement) {
      if (node.name.local == 'p') {
        final runs = <xml.XmlElement>[];
        paragraphs.add(runs);
        final previous = current;
        current = runs;
        for (final child in node.children) {
          walk(child);
        }
        current = previous;
        return;
      }
      if (node.name.local == 't') {
        if (current != null) current!.add(node);
        return;
      }
    }
    for (final child in node.children) {
      walk(child);
    }
  }

  walk(root);
  return paragraphs;
}

String _replacePlaceholders(
  String input,
  Map<String, Object?> values, {
  required List<String> warnings,
  required Set<String> warnedKeys,
  required String Function(String value) encode,
}) {
  return input.replaceAllMapped(_placeholderPattern, (match) {
    final raw = match.group(0)!;
    final rawName = (match.group(1) ?? match.group(2) ?? '').trim();
    if (rawName.isEmpty) return raw;
    final key = rawName.toLowerCase();
    if (values.containsKey(key)) {
      return encode(formatXlsxCellValue(values[key]));
    }
    if (warnedKeys.add(key)) {
      warnings.add('Неизвестный плейсхолдер «$raw» — оставлен без замены.');
    }
    return raw;
  });
}

String _sanitizeXmlText(String value) {
  final buffer = StringBuffer();
  for (final rune in value.runes) {
    final valid =
        rune == 0x09 ||
        rune == 0x0A ||
        rune == 0x0D ||
        (rune >= 0x20 && rune <= 0xD7FF) ||
        (rune >= 0xE000 && rune <= 0xFFFD) ||
        (rune >= 0x10000 && rune <= 0x10FFFF);
    if (valid) buffer.writeCharCode(rune);
  }
  return buffer.toString();
}

String _buildBaseName({
  required String? fileNameTemplate,
  required String templateBase,
  required _DataRow row,
  required List<String> warnings,
  required Set<String> warnedKeys,
}) {
  final template = fileNameTemplate?.trim();
  if (template == null || template.isEmpty) {
    return '${templateBase}_${row.ordinal}';
  }
  var stripped = template;
  if (stripped.toLowerCase().endsWith('.docx')) {
    stripped = stripped.substring(0, stripped.length - 5);
  }
  final values = <String, Object?>{...row.values, 'row': row.ordinal};
  final hadPlaceholder = _placeholderPattern.hasMatch(stripped);
  final replaced = _replacePlaceholders(
    stripped,
    values,
    warnings: warnings,
    warnedKeys: warnedKeys,
    encode: (value) => value,
  );
  final withRow = hadPlaceholder ? replaced : '${replaced}_${row.ordinal}';
  final sanitized = _sanitizeFileName(withRow);
  if (sanitized.isEmpty || sanitized == 'document' && withRow.trim().isEmpty) {
    return '${templateBase}_${row.ordinal}';
  }
  return sanitized;
}

Future<String> _uniqueFileName(
  Directory outputDir,
  String baseName, {
  required Set<String> usedLower,
  required bool overwrite,
}) async {
  var candidate = _sanitizeFileName(baseName);
  var attempt = 1;
  while (true) {
    final fileName = '$candidate.docx';
    final key = fileName.toLowerCase();
    final exists = await File(p.join(outputDir.path, fileName)).exists();
    if (!usedLower.contains(key) && (overwrite || !exists)) {
      usedLower.add(key);
      return fileName;
    }
    attempt++;
    final suffix = '_$attempt';
    final truncated = _truncateRunes(candidate, 120 - suffix.length);
    candidate = '$truncated$suffix';
  }
}

String _sanitizeFileName(String raw) {
  final buffer = StringBuffer();
  for (final rune in raw.runes) {
    if (rune < 0x20 || rune == 0x7F) continue;
    if (rune == 0x3C ||
        rune == 0x3E ||
        rune == 0x3A ||
        rune == 0x22 ||
        rune == 0x2F ||
        rune == 0x5C ||
        rune == 0x7C ||
        rune == 0x3F ||
        rune == 0x2A) {
      buffer.write('_');
    } else {
      buffer.writeCharCode(rune);
    }
  }
  var name = buffer.toString().trim();
  name = _truncateRunes(name, 120);
  name = name.replaceAll(RegExp(r'[. ]+$'), '');
  name = name.trim();
  if (name.isEmpty) return 'document';
  if (_reservedWindowsNames.contains(name.toLowerCase())) {
    return '_$name';
  }
  return name;
}

String _truncateRunes(String value, int maxRunes) {
  if (maxRunes <= 0) return '';
  final runes = value.runes.toList(growable: false);
  if (runes.length <= maxRunes) return value;
  return String.fromCharCodes(runes.take(maxRunes));
}

Uint8List _buildDocxBytes(
  List<_DocxEntry> entries,
  Map<String, Uint8List> changedParts,
) {
  final archive = Archive();
  for (final entry in entries) {
    if (entry.isDirectory) {
      archive.add(ArchiveFile.directory(entry.name));
    } else {
      final bytes = changedParts[entry.name] ?? entry.bytes!;
      archive.add(ArchiveFile.bytes(entry.name, bytes));
    }
  }
  return ZipEncoder().encodeBytes(archive, level: DeflateLevel.bestCompression);
}

Future<void> _cleanupCreated(List<File> files) async {
  for (final file in files) {
    try {
      if (await file.exists()) await file.delete();
    } on Object catch (error) {
      AppLogger.debug(
        'spreadsheet',
        'Не удалось удалить неполный результат ${file.path}: $error',
      );
    }
  }
}
