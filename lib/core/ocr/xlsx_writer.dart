import 'dart:typed_data';

import 'package:archive/archive.dart';

/// Лист для записи в XLSX. [rows] — строки ячеек; поддерживаются `String`,
/// `num`, `bool` и `null` (остальные значения пишутся как строки).
class XlsxSheet {
  const XlsxSheet({required this.name, required this.rows});

  final String name;
  final List<List<Object?>> rows;
}

/// Чистый OOXML-писатель XLSX (без пакета `excel`): ZIP через `archive`,
/// ручная сборка XML с экранированием. Строки хранятся как `inlineStr`
/// с `xml:space="preserve"`, числа и логические значения — как `<v>`.
abstract final class XlsxWriter {
  static const String _xmlHeader =
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>';
  static const String _mainNs =
      'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
  static const String _relNs =
      'http://schemas.openxmlformats.org/package/2006/relationships';
  static const String _officeRelBase =
      'http://schemas.openxmlformats.org/officeDocument/2006/relationships';

  static const String _contentTypesBase =
      '$_xmlHeader'
      '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
      '<Default Extension="rels" '
      'ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
      '<Default Extension="xml" ContentType="application/xml"/>'
      '<Override PartName="/xl/workbook.xml" '
      'ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
      '<Override PartName="/xl/styles.xml" '
      'ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>';

  static const String _rootRels =
      '$_xmlHeader'
      '<Relationships xmlns="$_relNs">'
      '<Relationship Id="rId1" '
      'Type="$_officeRelBase/officeDocument" Target="xl/workbook.xml"/>'
      '</Relationships>';

  static const String _stylesXml =
      '$_xmlHeader'
      '<styleSheet xmlns="$_mainNs">'
      '<fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>'
      '<fills count="2"><fill><patternFill patternType="none"/></fill>'
      '<fill><patternFill patternType="gray125"/></fill></fills>'
      '<borders count="1"><border><left/><right/><top/><bottom/>'
      '<diagonal/></border></borders>'
      '<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" '
      'borderId="0"/></cellStyleXfs>'
      '<cellXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" '
      'borderId="0" xfId="0"/></cellXfs>'
      '</styleSheet>';

  /// Собирает XLSX-файл. Требуется хотя бы один лист.
  static Uint8List write({required List<XlsxSheet> sheets}) {
    if (sheets.isEmpty) {
      throw ArgumentError.value(sheets, 'sheets', 'Нужен хотя бы один лист');
    }
    final usedNames = <String>{};
    final names = <String>[];
    for (var i = 0; i < sheets.length; i++) {
      names.add(_sanitizeSheetName(sheets[i].name, i, usedNames));
    }
    final contentTypes = StringBuffer(_contentTypesBase);
    for (var i = 0; i < sheets.length; i++) {
      contentTypes.write(
        '<Override PartName="/xl/worksheets/sheet${i + 1}.xml" '
        'ContentType="application/vnd.openxmlformats-officedocument.'
        'spreadsheetml.worksheet+xml"/>',
      );
    }
    contentTypes.write('</Types>');

    final workbook = StringBuffer()
      ..write(_xmlHeader)
      ..write('<workbook xmlns="$_mainNs" xmlns:r="$_officeRelBase">')
      ..write('<sheets>');
    for (var i = 0; i < sheets.length; i++) {
      workbook.write(
        '<sheet name="${_escapeXml(names[i])}" sheetId="${i + 1}" '
        'r:id="rId${i + 1}"/>',
      );
    }
    workbook
      ..write('</sheets>')
      ..write('</workbook>');

    final workbookRels = StringBuffer()
      ..write(_xmlHeader)
      ..write('<Relationships xmlns="$_relNs">');
    for (var i = 0; i < sheets.length; i++) {
      workbookRels.write(
        '<Relationship Id="rId${i + 1}" '
        'Type="$_officeRelBase/worksheet" '
        'Target="worksheets/sheet${i + 1}.xml"/>',
      );
    }
    workbookRels
      ..write(
        '<Relationship Id="rId${sheets.length + 1}" '
        'Type="$_officeRelBase/styles" Target="styles.xml"/>',
      )
      ..write('</Relationships>');

    final archive = Archive();
    archive.add(
      ArchiveFile.string('[Content_Types].xml', contentTypes.toString()),
    );
    archive.add(ArchiveFile.string('_rels/.rels', _rootRels));
    archive.add(ArchiveFile.string('xl/workbook.xml', workbook.toString()));
    archive.add(
      ArchiveFile.string('xl/_rels/workbook.xml.rels', workbookRels.toString()),
    );
    archive.add(ArchiveFile.string('xl/styles.xml', _stylesXml));
    for (var i = 0; i < sheets.length; i++) {
      archive.add(
        ArchiveFile.string(
          'xl/worksheets/sheet${i + 1}.xml',
          _buildSheetXml(sheets[i]),
        ),
      );
    }
    return ZipEncoder().encodeBytes(
      archive,
      level: DeflateLevel.bestCompression,
    );
  }

  static String _buildSheetXml(XlsxSheet sheet) {
    final buffer = StringBuffer()
      ..write(_xmlHeader)
      ..write('<worksheet xmlns="$_mainNs"><sheetData>');
    for (var r = 0; r < sheet.rows.length; r++) {
      final row = sheet.rows[r];
      final rowNumber = r + 1;
      if (row.isEmpty) {
        buffer.write('<row r="$rowNumber"/>');
        continue;
      }
      buffer.write('<row r="$rowNumber">');
      for (var c = 0; c < row.length; c++) {
        final value = row[c];
        if (value == null) continue;
        final ref = '${_columnName(c)}$rowNumber';
        if (value is String) {
          _writeInlineString(buffer, ref, value);
        } else if (value is bool) {
          buffer.write('<c r="$ref" t="b"><v>${value ? '1' : '0'}</v></c>');
        } else if (value is num) {
          if (value is double && !value.isFinite) {
            _writeInlineString(buffer, ref, value.toString());
          } else {
            buffer.write('<c r="$ref"><v>$value</v></c>');
          }
        } else {
          _writeInlineString(buffer, ref, value.toString());
        }
      }
      buffer.write('</row>');
    }
    buffer.write('</sheetData></worksheet>');
    return buffer.toString();
  }

  static void _writeInlineString(
    StringBuffer buffer,
    String ref,
    String value,
  ) {
    final text = _escapeXml(value);
    buffer.write(
      '<c r="$ref" t="inlineStr"><is>'
      '<t xml:space="preserve">$text</t></is></c>',
    );
  }

  static String _columnName(int index) {
    var number = index + 1;
    final codes = <int>[];
    while (number > 0) {
      final remainder = (number - 1) % 26;
      codes.add(0x41 + remainder);
      number = (number - 1) ~/ 26;
    }
    return String.fromCharCodes(codes.reversed);
  }

  static String _sanitizeSheetName(String raw, int index, Set<String> used) {
    final cleaned = StringBuffer();
    for (final rune in raw.runes) {
      if (rune < 0x20 || rune == 0x7F) continue;
      if (rune == 0x5C ||
          rune == 0x2F ||
          rune == 0x2A ||
          rune == 0x3F ||
          rune == 0x3A ||
          rune == 0x5B ||
          rune == 0x5D) {
        cleaned.write('_');
      } else {
        cleaned.writeCharCode(rune);
      }
    }
    var name = cleaned.toString().trim();
    while (name.startsWith("'")) {
      name = name.substring(1);
    }
    while (name.endsWith("'")) {
      name = name.substring(0, name.length - 1);
    }
    name = name.trim();
    if (name.isEmpty) name = 'Sheet${index + 1}';
    name = _truncateRunes(name, 31);
    if (name.isEmpty) name = 'Sheet${index + 1}';
    var candidate = name;
    var suffix = 2;
    while (used.any(
      (existing) => existing.toLowerCase() == candidate.toLowerCase(),
    )) {
      final suffixText = ' ($suffix)';
      final base = _truncateRunes(name, 31 - suffixText.length);
      candidate = '$base$suffixText';
      suffix++;
    }
    used.add(candidate);
    return candidate;
  }

  static String _truncateRunes(String value, int maxRunes) {
    final runes = value.runes.toList(growable: false);
    if (runes.length <= maxRunes) return value;
    return String.fromCharCodes(runes.take(maxRunes));
  }

  static String _escapeXml(String value) {
    final buffer = StringBuffer();
    for (final rune in value.runes) {
      final valid =
          rune == 0x09 ||
          rune == 0x0A ||
          rune == 0x0D ||
          (rune >= 0x20 && rune <= 0xD7FF) ||
          (rune >= 0xE000 && rune <= 0xFFFD) ||
          (rune >= 0x10000 && rune <= 0x10FFFF);
      if (!valid) continue;
      if (rune == 0x26) {
        buffer.write('&amp;');
      } else if (rune == 0x3C) {
        buffer.write('&lt;');
      } else if (rune == 0x3E) {
        buffer.write('&gt;');
      } else if (rune == 0x22) {
        buffer.write('&quot;');
      } else if (rune == 0x27) {
        buffer.write('&apos;');
      } else {
        buffer.writeCharCode(rune);
      }
    }
    return buffer.toString();
  }
}
