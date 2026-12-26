import 'dart:io';
import 'dart:typed_data';

import '../ocr/xlsx_writer.dart';
import 'xlsx_table.dart';

/// Стратегия объединения листов с одинаковыми именами (без учёта регистра).
enum XlsxMergeStrategy {
  /// Дописать строки входящего листа в существующий: заголовки колонок
  /// сопоставляются без учёта регистра и пробелов, новые колонки дописываются
  /// справа; при неоднозначных/повторяющихся заголовках — позиционно, без
  /// дублирования строки заголовка.
  appendRows,

  /// Не трогать существующий лист, а входящий с совпадающим именем добавить
  /// отдельным листом с уникальным именем (`Имя_2`, `Имя_3`, …; ≤ 31 символа).
  separateSheets,

  /// Заменить содержимое существующего листа входящим (имя и позиция листа
  /// сохраняются).
  replace,
}

/// Результат объединения книг XLSX.
class XlsxMergeResult {
  const XlsxMergeResult({
    required this.sheets,
    required this.sourceSheets,
    required this.strategy,
    this.warnings = const <String>[],
    this.outputFile,
  });

  /// Итоговые листы объединённой книги.
  final List<XlsxSheetData> sheets;

  /// Сколько листов было во всех входных книгах (до объединения).
  final int sourceSheets;
  final XlsxMergeStrategy strategy;

  /// Предупреждения (например, о позиционном добавлении строк).
  final List<String> warnings;

  /// Файл, в который был записан результат (если задан при вызове [XlsxMerger.merge]).
  final File? outputFile;

  int get mergedSheetCount => sheets.length;

  /// Суммарное число строк во всех итоговых листах.
  int get rowCount => sheets.fold(0, (sum, sheet) => sum + sheet.rows.length);

  /// Собирает итоговую книгу XLSX через [XlsxWriter].
  Uint8List toXlsxBytes() {
    return XlsxWriter.write(
      sheets: sheets
          .map((sheet) => XlsxSheet(name: sheet.name, rows: sheet.rows))
          .toList(growable: false),
    );
  }

  /// Записывает итоговую книгу в файл (с перезаписью).
  Future<File> writeToFile(File file) async {
    await file.parent.create(recursive: true);
    await file.writeAsBytes(toXlsxBytes(), flush: true);
    return file;
  }

  /// Записывает итоговую книгу по пути [path].
  Future<File> writeToPath(String path) => writeToFile(File(path));
}

/// Объединение нескольких книг XLSX в одну.
///
/// Значения ячеек переносятся без изменения типов (`String`, `num`, `bool`,
/// `null`); конфликты типов в одной колонке не являются ошибкой. Листы
/// сопоставляются по имени без учёта регистра. Итоговое имя листа и
/// заголовки колонок при необходимости очищаются/уникализируются.
abstract final class XlsxMerger {
  /// Читает [base] (если задан — идёт первым) и [inputs], объединяет и при
  /// необходимости записывает результат в [outputFile].
  static Future<XlsxMergeResult> merge({
    required List<File> inputs,
    File? base,
    XlsxMergeStrategy strategy = XlsxMergeStrategy.appendRows,
    File? outputFile,
  }) async {
    final workbooks = <XlsxWorkbook>[];
    if (base != null) {
      workbooks.add(await XlsxWorkbook.read(base));
    }
    for (final input in inputs) {
      workbooks.add(await XlsxWorkbook.read(input));
    }
    final result = mergeWorkbooks(workbooks, strategy: strategy);
    if (outputFile == null) return result;
    await result.writeToFile(outputFile);
    return XlsxMergeResult(
      sheets: result.sheets,
      sourceSheets: result.sourceSheets,
      strategy: result.strategy,
      warnings: result.warnings,
      outputFile: outputFile,
    );
  }

  /// Объединяет уже прочитанные книги по выбранной [strategy].
  static XlsxMergeResult mergeWorkbooks(
    List<XlsxWorkbook> workbooks, {
    XlsxMergeStrategy strategy = XlsxMergeStrategy.appendRows,
  }) {
    if (workbooks.isEmpty) {
      throw const SpreadsheetException(
        'Не выбрано ни одной книги XLSX для объединения.',
      );
    }
    final sheets = <XlsxSheetData>[];
    final indexByName = <String, int>{};
    final usedNames = <String>{};
    final warnings = <String>[];
    var sourceSheets = 0;

    for (final workbook in workbooks) {
      sourceSheets += workbook.sheets.length;
      for (final incoming in workbook.sheets) {
        final key = incoming.name.toLowerCase();
        final existingIndex = indexByName[key];
        if (existingIndex == null) {
          final uniqueName = _uniqueSheetName(incoming.name, usedNames);
          usedNames.add(uniqueName.toLowerCase());
          indexByName[uniqueName.toLowerCase()] = sheets.length;
          sheets.add(
            XlsxSheetData(name: uniqueName, rows: _cloneRows(incoming.rows)),
          );
          continue;
        }
        final existing = sheets[existingIndex];
        switch (strategy) {
          case XlsxMergeStrategy.appendRows:
            final mergedRows = _appendRows(
              existing.rows,
              incoming.rows,
              sheetName: existing.name,
              warnings: warnings,
            );
            sheets[existingIndex] = XlsxSheetData(
              name: existing.name,
              rows: mergedRows,
            );
          case XlsxMergeStrategy.separateSheets:
            final uniqueName = _uniqueSheetName(incoming.name, usedNames);
            usedNames.add(uniqueName.toLowerCase());
            indexByName[uniqueName.toLowerCase()] = sheets.length;
            sheets.add(
              XlsxSheetData(name: uniqueName, rows: _cloneRows(incoming.rows)),
            );
          case XlsxMergeStrategy.replace:
            sheets[existingIndex] = XlsxSheetData(
              name: existing.name,
              rows: _cloneRows(incoming.rows),
            );
        }
      }
    }
    return XlsxMergeResult(
      sheets: sheets,
      sourceSheets: sourceSheets,
      strategy: strategy,
      warnings: warnings,
    );
  }
}

List<List<Object?>> _appendRows(
  List<List<Object?>> baseRows,
  List<List<Object?>> incomingRows, {
  required String sheetName,
  required List<String> warnings,
}) {
  final incoming = _cloneRows(incomingRows);
  if (incoming.isEmpty) return _cloneRows(baseRows);
  if (baseRows.isEmpty) return incoming;
  final base = _cloneRows(baseRows);
  final baseHeaderCount = _countHeaderCells(base.first);
  final incomingHeaderCount = _countHeaderCells(incoming.first);

  if (incomingHeaderCount == 0) {
    _appendPositional(
      base,
      incoming,
      sheetName: sheetName,
      warnings: warnings,
      skipFirst: false,
    );
    return base;
  }
  final baseHeaders = _buildHeaderMap(base.first);
  final incomingHeaders = _buildHeaderMap(incoming.first);
  if (baseHeaderCount == 0 || baseHeaders == null || incomingHeaders == null) {
    _appendPositional(
      base,
      incoming,
      sheetName: sheetName,
      warnings: warnings,
      skipFirst: true,
    );
    return base;
  }
  _appendAligned(base, incoming, baseHeaders: baseHeaders);
  return base;
}

void _appendPositional(
  List<List<Object?>> base,
  List<List<Object?>> incoming, {
  required String sheetName,
  required List<String> warnings,
  required bool skipFirst,
}) {
  final start = skipFirst ? 1 : 0;
  var appended = 0;
  for (var r = start; r < incoming.length; r++) {
    final row = _trimTrailingNulls(incoming[r]);
    if (_isRowEmpty(row)) continue;
    base.add(row);
    appended++;
  }
  if (skipFirst && appended > 0) {
    final message =
        'Лист «$sheetName»: заголовки колонок не совпали — строки добавлены позиционно.';
    if (!warnings.contains(message)) warnings.add(message);
  }
}

void _appendAligned(
  List<List<Object?>> base,
  List<List<Object?>> incoming, {
  required Map<String, int> baseHeaders,
}) {
  if (incoming.length <= 1) return;
  var incomingWidth = 0;
  for (final row in incoming) {
    if (row.length > incomingWidth) incomingWidth = row.length;
  }
  if (incomingWidth == 0) return;

  var nextBaseColumn = 0;
  for (final row in base) {
    if (row.length > nextBaseColumn) nextBaseColumn = row.length;
  }

  final target = <int, int>{};
  final newHeaders = <int, Object?>{};
  for (var c = 0; c < incomingWidth; c++) {
    final headerValue = c < incoming.first.length ? incoming.first[c] : null;
    final key = _headerKey(headerValue);
    if (key != null && baseHeaders.containsKey(key)) {
      target[c] = baseHeaders[key]!;
    } else {
      final t = nextBaseColumn++;
      target[c] = t;
      newHeaders[t] = headerValue;
    }
  }

  final baseHeader = base.first;
  while (baseHeader.length < nextBaseColumn) {
    baseHeader.add(null);
  }
  for (final entry in newHeaders.entries) {
    baseHeader[entry.key] = entry.value;
  }
  while (baseHeader.isNotEmpty && baseHeader.last == null) {
    baseHeader.removeLast();
  }

  for (var r = 1; r < incoming.length; r++) {
    final incomingRow = incoming[r];
    final newRow = List<Object?>.filled(nextBaseColumn, null);
    for (var c = 0; c < incomingRow.length; c++) {
      final t = target[c];
      if (t == null) continue;
      final value = incomingRow[c];
      if (value != null) newRow[t] = value;
    }
    final trimmed = _trimTrailingNulls(newRow);
    if (_isRowEmpty(trimmed)) continue;
    base.add(trimmed);
  }
}

Map<String, int>? _buildHeaderMap(List<Object?> header) {
  final map = <String, int>{};
  for (var c = 0; c < header.length; c++) {
    final key = _headerKey(header[c]);
    if (key == null) continue;
    if (map.containsKey(key)) return null;
    map[key] = c;
  }
  return map;
}

String? _headerKey(Object? value) {
  if (value == null) return null;
  final text = formatXlsxCellValue(value).trim();
  if (text.isEmpty) return null;
  return text.toLowerCase();
}

int _countHeaderCells(List<Object?> row) {
  var count = 0;
  for (final value in row) {
    if (_headerKey(value) != null) count++;
  }
  return count;
}

List<List<Object?>> _cloneRows(List<List<Object?>> rows) {
  return rows.map((row) => List<Object?>.of(row)).toList(growable: true);
}

List<Object?> _trimTrailingNulls(List<Object?> row) {
  final copy = List<Object?>.of(row);
  while (copy.isNotEmpty && copy.last == null) {
    copy.removeLast();
  }
  return copy;
}

bool _isRowEmpty(List<Object?> row) {
  for (final value in row) {
    if (value == null) continue;
    if (value is String && value.isEmpty) continue;
    return false;
  }
  return true;
}

String _uniqueSheetName(String raw, Set<String> usedLower) {
  final base = _sanitizeSheetName(raw);
  var candidate = base;
  var suffix = 2;
  while (usedLower.contains(candidate.toLowerCase())) {
    final suffixText = '_$suffix';
    final truncated = _truncateRunes(base, 31 - suffixText.length);
    candidate = '$truncated$suffixText';
    suffix++;
  }
  return candidate;
}

String _sanitizeSheetName(String raw) {
  final buffer = StringBuffer();
  for (final rune in raw.runes) {
    if (rune < 0x20 || rune == 0x7F) continue;
    if (rune == 0x5C ||
        rune == 0x2F ||
        rune == 0x2A ||
        rune == 0x3F ||
        rune == 0x3A ||
        rune == 0x5B ||
        rune == 0x5D) {
      buffer.write('_');
    } else {
      buffer.writeCharCode(rune);
    }
  }
  var name = buffer.toString().trim();
  while (name.startsWith("'")) {
    name = name.substring(1);
  }
  while (name.endsWith("'")) {
    name = name.substring(0, name.length - 1);
  }
  name = name.trim();
  name = _truncateRunes(name, 31);
  if (name.isEmpty) return 'Sheet';
  return name;
}

String _truncateRunes(String value, int maxRunes) {
  if (maxRunes <= 0) return '';
  final runes = value.runes.toList(growable: false);
  if (runes.length <= maxRunes) return value;
  return String.fromCharCodes(runes.take(maxRunes));
}
