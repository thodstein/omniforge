import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart' as xml;

/// Ошибка чтения или обработки таблиц XLSX (повреждённый ZIP/OOXML,
/// неподдерживаемая структура, некорректные значения).
class SpreadsheetException implements Exception {
  const SpreadsheetException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => message;
}

/// Данные одного листа XLSX.
///
/// [rows] — строки ячеек (`List<Object?>`); значения ячеек: `String`, `int`,
/// `double`, `bool` или `null` (пустая клетка). Строки/колонки сохраняют
/// позиции из OOXML (пропущенные строки и колонки заполняются `null`/пустыми
/// списками), хвостовые пустые строки и пустые клетки в конце строки
/// отбрасываются.
class XlsxSheetData {
  const XlsxSheetData({required this.name, required this.rows});

  final String name;
  final List<List<Object?>> rows;
}

/// Синоним [XlsxWorkbook] для вызовов объединения книг.
typedef XlsxWorkbookData = XlsxWorkbook;

/// Прочитанная книга XLSX: список листов в порядке из `workbook.xml`.
class XlsxWorkbook {
  const XlsxWorkbook({required this.sheets});

  final List<XlsxSheetData> sheets;

  /// Лист по точному имени (без учёта регистра не ищет).
  XlsxSheetData? sheetByName(String name) {
    for (final sheet in sheets) {
      if (sheet.name == name) return sheet;
    }
    return null;
  }

  /// Читает XLSX из файла. [FileSystemException] и ошибки формата
  /// преобразуются в [SpreadsheetException].
  static Future<XlsxWorkbook> read(File file) async {
    final List<int> bytes;
    try {
      bytes = await file.readAsBytes();
    } on FileSystemException catch (error) {
      throw SpreadsheetException(
        'Не удалось прочитать файл XLSX «${file.path}»: ${error.message}',
        cause: error,
      );
    }
    return readBytes(bytes);
  }

  /// Синхронно разбирает XLSX из байтов ZIP-архива.
  static XlsxWorkbook readBytes(List<int> bytes) {
    if (bytes.length > _maxZipBytes) {
      throw const SpreadsheetException(
        'Файл XLSX слишком большой для разбора (лимит 256 МБ).',
      );
    }
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } on Object catch (error) {
      throw SpreadsheetException(
        'Не удалось открыть XLSX как ZIP-архив: $error',
        cause: error,
      );
    }

    final files = <String, ArchiveFile>{};
    for (final entry in archive.files) {
      if (entry.isFile) {
        files[entry.name.replaceAll('\\', '/')] = entry;
      }
    }

    final workbookDoc = _parseXmlPart(
      files,
      'xl/workbook.xml',
      label: 'книга',
    )!;
    final relsDoc = _parseXmlPart(
      files,
      'xl/_rels/workbook.xml.rels',
      label: 'связи книги',
    )!;

    final relationships = <String, String>{};
    final externalRelationships = <String>{};
    for (final rel in _elementsByLocal(relsDoc.rootElement, 'Relationship')) {
      final id = rel.getAttribute('Id')?.trim();
      final target = rel.getAttribute('Target')?.trim();
      if (id == null || id.isEmpty || target == null || target.isEmpty) {
        continue;
      }
      final mode = (rel.getAttribute('TargetMode') ?? '').trim().toLowerCase();
      if (mode == 'external') {
        externalRelationships.add(id);
        continue;
      }
      relationships[id] = _resolveWorkbookTarget(target);
    }

    final sharedStrings = <String>[];
    final sharedDoc = _parseXmlPart(
      files,
      'xl/sharedStrings.xml',
      label: 'общие строки',
      required: false,
    );
    if (sharedDoc != null) {
      for (final si in _elementsByLocal(sharedDoc.rootElement, 'si')) {
        sharedStrings.add(_collectText(si));
      }
    }

    final sheetsContainer = _firstDescendantByLocal(
      workbookDoc.rootElement,
      'sheets',
    );
    if (sheetsContainer == null) {
      throw const SpreadsheetException(
        'В книге XLSX отсутствует раздел листов (sheets).',
      );
    }
    final sheetElements = _childElementsByLocal(
      sheetsContainer,
      'sheet',
    ).toList(growable: false);
    if (sheetElements.isEmpty) {
      throw const SpreadsheetException('Книга XLSX не содержит листов.');
    }

    final result = <XlsxSheetData>[];
    for (final sheet in sheetElements) {
      final name = sheet.getAttribute('name')?.trim();
      if (name == null || name.isEmpty) {
        throw const SpreadsheetException('Лист XLSX без имени.');
      }
      final relId = _relationshipIdOf(sheet);
      if (relId == null || relId.isEmpty) {
        throw SpreadsheetException(
          'У листа «$name» отсутствует идентификатор связи r:id.',
        );
      }
      if (externalRelationships.contains(relId)) {
        throw SpreadsheetException(
          'Лист «$name» является внешней ссылкой и не поддерживается.',
        );
      }
      final target = relationships[relId];
      if (target == null) {
        throw SpreadsheetException(
          'Не найдена связь «$relId» для листа «$name».',
        );
      }
      final sheetDoc = _parseXmlPart(files, target, label: 'лист «$name»')!;
      final rows = _parseSheetRows(sheetDoc, sharedStrings, sheetName: name);
      result.add(XlsxSheetData(name: name, rows: rows));
    }
    return XlsxWorkbook(sheets: result);
  }
}

const int _maxZipBytes = 256 * 1024 * 1024;
const int _maxXmlPartBytes = 64 * 1024 * 1024;
const int _maxRowNumber = 1048576;
const int _maxColumnCount = 16384;

xml.XmlDocument? _parseXmlPart(
  Map<String, ArchiveFile> files,
  String name, {
  required String label,
  bool required = true,
}) {
  final entry = files[name];
  if (entry == null) {
    if (required) {
      throw SpreadsheetException(
        'В XLSX отсутствует обязательная часть $name ($label).',
      );
    }
    return null;
  }
  final Uint8List? raw;
  try {
    raw = entry.readBytes();
  } on Object catch (error) {
    throw SpreadsheetException(
      'Не удалось распаковать часть $name ($label): $error',
      cause: error,
    );
  }
  if (raw == null) {
    throw SpreadsheetException(
      'Не удалось прочитать содержимое части $name ($label).',
    );
  }
  if (raw.length > _maxXmlPartBytes) {
    throw SpreadsheetException(
      'Часть $name ($label) слишком большая для разбора (лимит 64 МБ).',
    );
  }
  final String text;
  try {
    text = utf8.decode(raw);
  } on FormatException catch (error) {
    throw SpreadsheetException(
      'Часть $name ($label) не является корректным UTF-8: ${error.message}',
      cause: error,
    );
  }
  try {
    return xml.XmlDocument.parse(text);
  } on Object catch (error) {
    throw SpreadsheetException(
      'Некорректный XML в части $name ($label): $error',
      cause: error,
    );
  }
}

String _resolveWorkbookTarget(String rawTarget) {
  final target = rawTarget.trim().replaceAll('\\', '/');
  if (target.isEmpty) {
    throw const SpreadsheetException('Пустой путь части XLSX в связях книги.');
  }
  final resolved = target.startsWith('/')
      ? p.posix.normalize(target.substring(1))
      : p.posix.normalize(p.posix.join('xl', target));
  if (resolved == '..' ||
      resolved.startsWith('../') ||
      resolved.startsWith('/')) {
    throw SpreadsheetException(
      'Некорректный путь части XLSX в связях книги: $rawTarget.',
    );
  }
  return resolved;
}

String? _relationshipIdOf(xml.XmlElement element) {
  for (final attr in element.attributes) {
    final name = attr.name;
    if (name.local == 'id' &&
        (name.prefix == 'r' ||
            (name.namespaceUri?.contains('relationships') ?? false))) {
      return attr.value;
    }
  }
  return element.getAttribute('r:id');
}

List<List<Object?>> _parseSheetRows(
  xml.XmlDocument doc,
  List<String> sharedStrings, {
  required String sheetName,
}) {
  final sheetData = _firstDescendantByLocal(doc.rootElement, 'sheetData');
  if (sheetData == null) return <List<Object?>>[];
  final rows = <List<Object?>>[];
  var nextRowNumber = 1;
  for (final rowElement in _childElementsByLocal(sheetData, 'row')) {
    final rowAttr = rowElement.getAttribute('r')?.trim();
    final int rowNumber;
    if (rowAttr == null || rowAttr.isEmpty) {
      rowNumber = nextRowNumber;
    } else {
      final parsed = int.tryParse(rowAttr);
      if (parsed == null || parsed < 1 || parsed > _maxRowNumber) {
        throw SpreadsheetException(
          'Лист «$sheetName»: некорректный номер строки «$rowAttr».',
        );
      }
      rowNumber = parsed;
    }
    nextRowNumber = rowNumber + 1;
    while (rows.length < rowNumber) {
      rows.add(<Object?>[]);
    }
    final row = rows[rowNumber - 1];
    var nextColumn = 0;
    for (final cell in _childElementsByLocal(rowElement, 'c')) {
      final ref = cell.getAttribute('r')?.trim();
      final int column;
      if (ref != null && ref.isNotEmpty) {
        column = _parseCellColumn(ref, sheetName: sheetName);
      } else {
        column = nextColumn;
      }
      if (column < 0 || column >= _maxColumnCount) {
        throw SpreadsheetException(
          'Лист «$sheetName»: колонка ${ref ?? column + 1} вне допустимого диапазона XLSX.',
        );
      }
      nextColumn = column + 1;
      final value = _parseCellValue(
        cell,
        sharedStrings,
        sheetName: sheetName,
        cellRef: ref ?? '${xlsxColumnName(column)}$rowNumber',
      );
      if (value != null) {
        while (row.length <= column) {
          row.add(null);
        }
        row[column] = value;
      }
    }
    while (row.isNotEmpty && row.last == null) {
      row.removeLast();
    }
  }
  while (rows.isNotEmpty && rows.last.isEmpty) {
    rows.removeLast();
  }
  return rows;
}

int _parseCellColumn(String ref, {required String sheetName}) {
  final match = RegExp(r'^([A-Za-z]+)(\d+)$').firstMatch(ref);
  if (match == null) {
    throw SpreadsheetException(
      'Лист «$sheetName»: некорректная ссылка ячейки «$ref».',
    );
  }
  final letters = match.group(1)!.toUpperCase();
  var column = 0;
  for (final code in letters.codeUnits) {
    column = column * 26 + (code - 0x40);
  }
  return column - 1;
}

Object? _parseCellValue(
  xml.XmlElement cell,
  List<String> sharedStrings, {
  required String sheetName,
  required String cellRef,
}) {
  final type = cell.getAttribute('t')?.trim();
  final vElements = _childElementsByLocal(cell, 'v').toList(growable: false);
  final vText = vElements.isEmpty ? null : vElements.first.innerText;
  switch (type) {
    case null:
    case '':
    case 'n':
      return _parseNumber(vText, sheetName: sheetName, cellRef: cellRef);
    case 's':
      final indexText = vText?.trim();
      if (indexText == null || indexText.isEmpty) return null;
      final index = int.tryParse(indexText);
      if (index == null || index < 0 || index >= sharedStrings.length) {
        throw SpreadsheetException(
          'Лист «$sheetName», ячейка $cellRef: некорректный индекс sharedStrings «$indexText».',
        );
      }
      return sharedStrings[index];
    case 'inlineStr':
      final isElements = _childElementsByLocal(
        cell,
        'is',
      ).toList(growable: false);
      if (isElements.isEmpty) return null;
      return _collectText(isElements.first);
    case 'str':
      return vText;
    case 'b':
      final raw = vText?.trim().toLowerCase();
      if (raw == null || raw.isEmpty) return null;
      if (raw == '1' || raw == 'true') return true;
      if (raw == '0' || raw == 'false') return false;
      throw SpreadsheetException(
        'Лист «$sheetName», ячейка $cellRef: некорректное логическое значение «$raw».',
      );
    case 'e':
      final raw = vText?.trim();
      return raw == null || raw.isEmpty ? null : raw;
    case 'd':
      final raw = vText?.trim();
      return raw == null || raw.isEmpty ? null : raw;
    default:
      throw SpreadsheetException(
        'Лист «$sheetName», ячейка $cellRef: неподдерживаемый тип ячейки t="$type".',
      );
  }
}

Object? _parseNumber(
  String? rawText, {
  required String sheetName,
  required String cellRef,
}) {
  if (rawText == null) return null;
  final raw = rawText.trim();
  if (raw.isEmpty) return null;
  final asInt = int.tryParse(raw);
  if (asInt != null) return asInt;
  final asDouble = double.tryParse(raw);
  if (asDouble != null && asDouble.isFinite) return asDouble;
  throw SpreadsheetException(
    'Лист «$sheetName», ячейка $cellRef: некорректное числовое значение «$raw».',
  );
}

String _collectText(xml.XmlElement root) {
  final buffer = StringBuffer();
  void visit(xml.XmlNode node) {
    if (node is xml.XmlElement) {
      final local = node.name.local;
      if (local == 'rPh') return;
      if (local == 't') {
        for (final child in node.children) {
          if (child is xml.XmlText || child is xml.XmlCDATA) {
            buffer.write(child.value);
          }
        }
        return;
      }
    }
    for (final child in node.children) {
      visit(child);
    }
  }

  visit(root);
  return buffer.toString();
}

Iterable<xml.XmlElement> _childElementsByLocal(
  xml.XmlElement parent,
  String local,
) sync* {
  for (final node in parent.children) {
    if (node is xml.XmlElement && node.name.local == local) {
      yield node;
    }
  }
}

List<xml.XmlElement> _elementsByLocal(xml.XmlElement root, String local) {
  final result = <xml.XmlElement>[];
  void visit(xml.XmlNode node) {
    if (node is xml.XmlElement) {
      if (node.name.local == local) result.add(node);
      for (final child in node.children) {
        visit(child);
      }
    }
  }

  visit(root);
  return result;
}

xml.XmlElement? _firstDescendantByLocal(xml.XmlElement root, String local) {
  if (root.name.local == local) return root;
  for (final node in root.children) {
    if (node is xml.XmlElement) {
      final found = _firstDescendantByLocal(node, local);
      if (found != null) return found;
    }
  }
  return null;
}

/// Сравнение значений ячеек XLSX: `null` равен только `null`, числа равны
/// математически (`1 == 1.0`), строки — точно (с учётом регистра и пробелов),
/// логические значения не равны числам (`true != 1`), `''` не равно `null`.
bool xlsxCellValuesEqual(Object? a, Object? b) {
  if (a == null || b == null) return a == null && b == null;
  if (a is num && b is num) {
    if (a is double && a.isNaN) return b is double && b.isNaN;
    if (b is double && b.isNaN) return false;
    return a == b;
  }
  if (a is bool || b is bool) {
    return a is bool && b is bool && a == b;
  }
  if (a is String || b is String) {
    return a is String && b is String && a == b;
  }
  return a == b;
}

/// Текстовое представление значения ячейки для отчётов, имён файлов и
/// подстановок: `null` → [nullText], `bool` → `true`/`false`, целые числа без
/// `.0`, остальные — `toString()`.
String formatXlsxCellValue(Object? value, {String nullText = ''}) {
  if (value == null) return nullText;
  if (value is String) return value;
  if (value is bool) return value ? 'true' : 'false';
  if (value is int) return value.toString();
  if (value is double) {
    if (value.isFinite &&
        value == value.truncateToDouble() &&
        value.abs() < 1e15) {
      return value.toInt().toString();
    }
    return value.toString();
  }
  return value.toString();
}

/// Буквенное имя колонки XLSX по 0-based индексу (`0` → `A`, `26` → `AA`).
String xlsxColumnName(int zeroBasedIndex) {
  if (zeroBasedIndex < 0) {
    throw ArgumentError.value(
      zeroBasedIndex,
      'zeroBasedIndex',
      'Индекс колонки не может быть отрицательным',
    );
  }
  var number = zeroBasedIndex + 1;
  final codes = <int>[];
  while (number > 0) {
    final remainder = (number - 1) % 26;
    codes.add(0x41 + remainder);
    number = (number - 1) ~/ 26;
  }
  return String.fromCharCodes(codes.reversed);
}

/// Копия строк с удалением хвостовых `null` в ячейках и пустых хвостовых строк.
List<List<Object?>> normalizeXlsxRows(List<List<Object?>> rows) {
  final result = <List<Object?>>[];
  for (final row in rows) {
    final copy = List<Object?>.of(row);
    while (copy.isNotEmpty && copy.last == null) {
      copy.removeLast();
    }
    result.add(copy);
  }
  while (result.isNotEmpty && result.last.isEmpty) {
    result.removeLast();
  }
  return result;
}
