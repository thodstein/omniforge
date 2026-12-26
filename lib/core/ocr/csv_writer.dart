import 'dart:convert';
import 'dart:typed_data';

/// Экспорт таблицы в CSV по RFC 4180: UTF-8 (с BOM по умолчанию),
/// разделитель запятая, переводы строк CRLF, поля с разделителем,
/// кавычками или переводом строки заключаются в двойные кавычки,
/// внутренние кавычки удваиваются.
abstract final class CsvWriter {
  static Uint8List write(
    List<List<String>> rows, {
    String delimiter = ',',
    bool bom = true,
  }) {
    if (delimiter.runes.length != 1) {
      throw ArgumentError.value(
        delimiter,
        'delimiter',
        'Разделитель должен состоять ровно из одного символа',
      );
    }
    final buffer = StringBuffer();
    for (final row in rows) {
      for (var i = 0; i < row.length; i++) {
        if (i > 0) buffer.write(delimiter);
        buffer.write(_escapeField(row[i], delimiter));
      }
      buffer.write('\r\n');
    }
    final body = utf8.encode(buffer.toString());
    if (!bom) return Uint8List.fromList(body);
    final result = Uint8List(body.length + 3);
    result[0] = 0xEF;
    result[1] = 0xBB;
    result[2] = 0xBF;
    result.setRange(3, result.length, body);
    return result;
  }

  static String _escapeField(String value, String delimiter) {
    final needsQuotes =
        value.contains(delimiter) ||
        value.contains('"') ||
        value.contains('\n') ||
        value.contains('\r');
    if (!needsQuotes) return value;
    return '"${value.replaceAll('"', '""')}"';
  }
}
