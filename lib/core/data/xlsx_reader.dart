import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart' as xml;

import 'structured_exception.dart';

/// Прочитанный лист XLSX: имя листа и строки клеток.
///
/// Типы значений: `String` (включая ошибки `#...`, даты `t="d"` и строки
/// формул), `int`/`double` (числа; стили/форматы дат не интерпретируются —
/// дата остаётся числом Excel), `bool`, `null` (пустая клетка/пропуск).
class XlsxSheetData {
  const XlsxSheetData({required this.name, required this.rows});

  final String name;
  final List<List<Object?>> rows;
}

/// Прочитанная книга XLSX (порядок листов — как в `xl/workbook.xml`).
class XlsxDocument {
  const XlsxDocument({required this.sheets});

  final List<XlsxSheetData> sheets;

  /// Находит лист по имени (сначала точное совпадение, затем без учёта
  /// регистра). Возвращает `null`, если лист не найден.
  XlsxSheetData? findSheet(String name) {
    for (final sheet in sheets) {
      if (sheet.name == name) return sheet;
    }
    final lower = name.toLowerCase();
    for (final sheet in sheets) {
      if (sheet.name.toLowerCase() == lower) return sheet;
    }
    return null;
  }
}

/// Чтение XLSX без пакета `excel` и без Python: ZIP (`archive`) + OOXML (`xml`).
///
/// Поддерживается: `xl/workbook.xml` + `xl/_rels/workbook.xml.rels`,
/// `xl/sharedStrings.xml` (включая rich-text runs), `xl/worksheets/sheet*.xml`
/// (inlineStr, shared strings, числа int/double, bool, формулы по кэшу `<v>`,
/// ошибки `#...` и даты `t="d"` как строки, пустые клетки; разреженные
/// строки/столбцы по ссылкам `A1`). Формулы без кэшированного значения дают
/// `null`.
abstract final class XlsxReader {
  /// Читает все листы книги. Любая ошибка структуры/архива/XML —
  /// [StructuredDataException].
  static XlsxDocument read(List<int> bytes) {
    if (bytes.isEmpty) {
      throw const StructuredDataException('Пустой файл XLSX.');
    }
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(
        bytes,
        verify: true,
        throwOnError: true,
      );
    } catch (error) {
      throw StructuredDataException(
        'Файл не является корректным XLSX-архивом (ошибка чтения ZIP).',
        cause: error,
      );
    }
    final files = <String, ArchiveFile>{};
    for (final file in archive.files) {
      if (!file.isFile) continue;
      final normalized = _normalizeZipPath(file.name.replaceAll(r'\', '/'));
      files[normalized.toLowerCase()] = file;
    }

    String? readPart(String path) {
      final file = files[_normalizeZipPath(path).toLowerCase()];
      if (file == null) return null;
      try {
        final data = file.readBytes();
        if (data == null) {
          throw const StructuredDataException('Не удалось распаковать часть.');
        }
        var text = utf8.decode(data);
        if (text.startsWith('\uFEFF')) text = text.substring(1);
        return text;
      } catch (error) {
        if (error is StructuredDataException) rethrow;
        throw StructuredDataException(
          'Не удалось прочитать часть XLSX «$path».',
          cause: error,
        );
      }
    }

    xml.XmlDocument parseXml(String path, String content) {
      try {
        return xml.XmlDocument.parse(content);
      } catch (error) {
        throw StructuredDataException(
          'Некорректный XML в части XLSX «$path».',
          cause: error,
        );
      }
    }

    final workbookText = readPart('xl/workbook.xml');
    if (workbookText == null) {
      throw const StructuredDataException(
        'В XLSX отсутствует xl/workbook.xml.',
      );
    }
    final workbook = parseXml('xl/workbook.xml', workbookText);

    final rels = <String, String>{};
    final relsText = readPart('xl/_rels/workbook.xml.rels');
    if (relsText != null) {
      final relsDoc = parseXml('xl/_rels/workbook.xml.rels', relsText);
      for (final rel in _elementsByLocal(relsDoc, 'Relationship')) {
        final id = _attribute(rel, 'Id');
        final target = _attribute(rel, 'Target');
        if (id != null && target != null) {
          rels[id] = _resolveTarget(target);
        }
      }
    }

    final sheetEntries = <({String name, String path})>[];
    var sheetOrdinal = 0;
    for (final sheet in _elementsByLocal(workbook, 'sheet')) {
      final name = _attribute(sheet, 'name') ?? 'Sheet${sheetOrdinal + 1}';
      String? relId;
      for (final attr in sheet.attributes) {
        if (attr.name.qualified == 'r:id' || attr.name.local == 'id') {
          relId = attr.value;
          break;
        }
      }
      final path =
          (relId != null ? rels[relId] : null) ??
          'xl/worksheets/sheet${sheetOrdinal + 1}.xml';
      sheetEntries.add((name: name, path: path));
      sheetOrdinal++;
    }
    if (sheetEntries.isEmpty) {
      throw const StructuredDataException('В книге XLSX нет листов.');
    }

    final sharedStrings = <String>[];
    final sharedText = readPart('xl/sharedStrings.xml');
    if (sharedText != null) {
      final sharedDoc = parseXml('xl/sharedStrings.xml', sharedText);
      for (final si in _elementsByLocal(sharedDoc, 'si')) {
        sharedStrings.add(_collectRichText(si));
      }
    }

    final sheets = <XlsxSheetData>[];
    for (final entry in sheetEntries) {
      final sheetText = readPart(entry.path);
      if (sheetText == null) {
        throw StructuredDataException(
          'В XLSX отсутствует часть листа «${entry.path}».',
        );
      }
      final sheetDoc = parseXml(entry.path, sheetText);
      sheets.add(
        XlsxSheetData(
          name: entry.name,
          rows: _parseSheet(sheetDoc, sharedStrings, entry.path),
        ),
      );
    }
    return XlsxDocument(sheets: sheets);
  }

  static List<List<Object?>> _parseSheet(
    xml.XmlDocument document,
    List<String> sharedStrings,
    String partPath,
  ) {
    final rows = <List<Object?>>[];
    var nextRowIndex = 0;
    for (final rowElement in _elementsByLocal(document, 'row')) {
      final rowRef = _attribute(rowElement, 'r');
      final parsedRow = rowRef == null ? null : int.tryParse(rowRef.trim());
      int targetRow;
      if (parsedRow != null && parsedRow >= 1) {
        targetRow = parsedRow - 1;
        if (targetRow < rows.length) targetRow = rows.length;
      } else {
        targetRow = nextRowIndex;
      }
      if (targetRow - rows.length > 100000) {
        throw StructuredDataException(
          'Слишком большой пропуск строк в части «$partPath» '
          '(${rows.length + 1} → ${targetRow + 1}).',
        );
      }
      while (rows.length <= targetRow) {
        rows.add(<Object?>[]);
      }
      nextRowIndex = targetRow + 1;
      final cells = rows[targetRow];
      for (final cell in rowElement.childElements) {
        if (cell.name.local != 'c') continue;
        var colIndex = _columnIndexFromRef(_attribute(cell, 'r'));
        colIndex ??= cells.length;
        final value = _readCell(cell, sharedStrings, partPath);
        while (cells.length <= colIndex) {
          cells.add(null);
        }
        cells[colIndex] = value;
      }
      while (cells.isNotEmpty && cells.last == null) {
        cells.removeLast();
      }
    }
    while (rows.isNotEmpty && rows.last.isEmpty) {
      rows.removeLast();
    }
    return rows;
  }

  static Object? _readCell(
    xml.XmlElement cell,
    List<String> sharedStrings,
    String partPath,
  ) {
    final type = _attribute(cell, 't');
    String? valueText;
    xml.XmlElement? inlineElement;
    for (final child in cell.childElements) {
      final local = child.name.local;
      if (local == 'v') {
        valueText = child.innerText;
      } else if (local == 'is') {
        inlineElement = child;
      }
    }
    switch (type) {
      case 'inlineStr':
        if (inlineElement == null) return null;
        return _collectRichText(inlineElement);
      case 's':
        if (valueText == null || valueText.trim().isEmpty) return null;
        final index = int.tryParse(valueText.trim());
        if (index == null || index < 0 || index >= sharedStrings.length) {
          throw StructuredDataException(
            'Некорректная ссылка на общую строку XLSX: «${valueText.trim()}» '
            '(часть «$partPath»).',
          );
        }
        return sharedStrings[index];
      case 'str':
        return valueText ?? '';
      case 'b':
        if (valueText == null || valueText.trim().isEmpty) return null;
        final normalized = valueText.trim().toLowerCase();
        if (normalized == '1' || normalized == 'true') return true;
        if (normalized == '0' || normalized == 'false') return false;
        throw StructuredDataException(
          'Некорректное логическое значение XLSX: «${valueText.trim()}» '
          '(часть «$partPath»).',
        );
      case 'e':
        return valueText ?? '';
      case 'd':
        return valueText;
      case 'n':
      case null:
        if (valueText == null) return null;
        final trimmed = valueText.trim();
        if (trimmed.isEmpty) return null;
        if (RegExp(r'^[+-]?\d+$').hasMatch(trimmed)) {
          final parsedInt = int.tryParse(trimmed);
          if (parsedInt != null) return parsedInt;
        }
        final parsedDouble = double.tryParse(trimmed);
        if (parsedDouble != null && parsedDouble.isFinite) return parsedDouble;
        return trimmed;
      default:
        // Неизвестный тип клетки: сохраняем текст как строку, не теряем данные.
        return valueText;
    }
  }

  static String _collectRichText(xml.XmlElement element) {
    final buffer = StringBuffer();
    void visit(xml.XmlElement current) {
      for (final child in current.childElements) {
        final local = child.name.local;
        if (local == 't') {
          buffer.write(child.innerText);
        } else if (local == 'r') {
          visit(child);
        }
        // rPh / phoneticPr и прочие служебные узлы пропускаются.
      }
    }

    visit(element);
    return buffer.toString();
  }

  static void _visitElements(
    xml.XmlNode node,
    String local,
    List<xml.XmlElement> out,
  ) {
    if (node is xml.XmlElement) {
      if (node.name.local == local) out.add(node);
      for (final child in node.children) {
        _visitElements(child, local, out);
      }
    } else if (node is xml.XmlDocument) {
      for (final child in node.children) {
        _visitElements(child, local, out);
      }
    }
  }

  static List<xml.XmlElement> _elementsByLocal(xml.XmlNode node, String local) {
    final result = <xml.XmlElement>[];
    _visitElements(node, local, result);
    return result;
  }

  static String? _attribute(xml.XmlElement element, String name) {
    for (final attr in element.attributes) {
      if (attr.name.qualified == name || attr.name.local == name) {
        return attr.value;
      }
    }
    return null;
  }

  static int? _columnIndexFromRef(String? ref) {
    if (ref == null || ref.isEmpty) return null;
    var index = 0;
    var sawLetter = false;
    for (final code in ref.codeUnits) {
      if (code >= 0x41 && code <= 0x5A) {
        sawLetter = true;
        index = index * 26 + (code - 0x41 + 1);
      } else if (code >= 0x61 && code <= 0x7A) {
        sawLetter = true;
        index = index * 26 + (code - 0x61 + 1);
      } else {
        break;
      }
    }
    if (!sawLetter) return null;
    return index - 1;
  }

  static String _resolveTarget(String target) {
    var path = target.replaceAll(r'\', '/');
    if (path.startsWith('/')) {
      path = path.substring(1);
    } else if (!path.toLowerCase().startsWith('xl/')) {
      path = 'xl/$path';
    }
    final parts = path.split('/');
    final out = <String>[];
    for (final part in parts) {
      if (part.isEmpty || part == '.') continue;
      if (part == '..') {
        if (out.isNotEmpty) out.removeLast();
        continue;
      }
      out.add(part);
    }
    return out.join('/');
  }

  static String _normalizeZipPath(String path) {
    var value = path.replaceAll(r'\', '/');
    if (value.startsWith('/')) value = value.substring(1);
    final parts = value.split('/');
    final out = <String>[];
    for (final part in parts) {
      if (part.isEmpty || part == '.') continue;
      if (part == '..') {
        if (out.isNotEmpty) out.removeLast();
        continue;
      }
      out.add(part);
    }
    return out.join('/');
  }
}
