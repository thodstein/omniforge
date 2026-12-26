import 'dart:convert';

import 'structured_exception.dart';
import 'text_encoding.dart';

/// Строгий парсер/сериализатор CSV/TSV по RFC 4180 (с поддержкой TSV через
/// табуляцию как разделитель).
///
/// Клетки таблицы в канонической модели — строки; при `inferTypes: true`
/// распознаются целые (`-?(0|[1-9]\d*)`), дробные/экспоненциальные числа
/// (конечные double) и `true`/`false`; строки с ведущими нулями, даты,
/// проценты и т.п. остаются строками. Пустая клетка — пустая строка `''`.
///
/// Экспорт: RFC 4180 (кавычки для полей с разделителем/кавычками/переводами
/// строк, удвоение внутренних кавычек), UTF-8 BOM добавляется на уровне байтов
/// в [StructuredDataCodec], переводы строк — CRLF по умолчанию.
abstract final class DelimitedCodec {
  static const String csvDelimiter = ',';
  static const String tsvDelimiter = '\t';

  static void validateDelimiter(String delimiter) {
    final runes = delimiter.runes.toList(growable: false);
    if (runes.length != 1) {
      throw StructuredDataException(
        'Разделитель должен состоять ровно из одного символа, '
        'получено: «$delimiter».',
      );
    }
    final rune = runes.first;
    if (rune == 0x22 || rune == 0x0A || rune == 0x0D || rune > 0xFFFF) {
      throw StructuredDataException(
        'Недопустимый разделитель таблицы: «$delimiter».',
      );
    }
  }

  /// Разбирает CSV/TSV-текст в строки клеток (значения — `String` или, при
  /// `inferTypes: true`, распознанные `int`/`double`/`bool`). BOM UTF-8 в
  /// начале текста игнорируется. Некорректные кавычки и незакрытые поля —
  /// [StructuredDataException].
  static List<List<Object?>> decode(
    String text, {
    String delimiter = csvDelimiter,
    bool inferTypes = false,
  }) {
    validateDelimiter(delimiter);
    final delimiterCode = delimiter.runes.first;
    var source = text;
    if (source.startsWith('\uFEFF')) {
      source = source.substring(1);
    }
    final rows = <List<Object?>>[];
    var row = <Object?>[];
    final field = StringBuffer();
    var inQuotes = false;
    var closedQuote = false;
    var atFieldStart = true;
    var recordStarted = false;
    var line = 1;
    var i = 0;
    final length = source.length;

    void endField() {
      final raw = field.toString();
      field.clear();
      row.add(inferTypes ? _inferCell(raw) : raw);
      atFieldStart = true;
      closedQuote = false;
    }

    void endRow() {
      endField();
      rows.add(row);
      row = <Object?>[];
      recordStarted = false;
    }

    while (i < length) {
      final code = source.codeUnitAt(i);
      if (inQuotes) {
        if (code == 0x22) {
          if (i + 1 < length && source.codeUnitAt(i + 1) == 0x22) {
            field.write('"');
            i += 2;
          } else {
            inQuotes = false;
            closedQuote = true;
            i++;
          }
          continue;
        }
        field.writeCharCode(code);
        if (code == 0x0A) {
          line++;
        } else if (code == 0x0D) {
          if (i + 1 < length && source.codeUnitAt(i + 1) == 0x0A) {
            // CRLF внутри поля сохраняется как есть; счётчик строк учтём по LF.
          } else {
            line++;
          }
        }
        i++;
        continue;
      }
      if (closedQuote) {
        if (code == delimiterCode) {
          endField();
          recordStarted = true;
          i++;
          continue;
        }
        if (code == 0x0D || code == 0x0A) {
          endRow();
          i = _skipNewline(source, i);
          line++;
          continue;
        }
        throw StructuredDataException(
          'Лишние символы после закрывающей кавычки (строка $line).',
        );
      }
      if (code == 0x22) {
        if (atFieldStart) {
          inQuotes = true;
          atFieldStart = false;
          recordStarted = true;
          i++;
          continue;
        }
        throw StructuredDataException(
          'Неожиданная кавычка внутри неэкранированного поля '
          '(строка $line). Поля с кавычками должны быть заключены в кавычки.',
        );
      }
      if (code == delimiterCode) {
        recordStarted = true;
        endField();
        i++;
        continue;
      }
      if (code == 0x0D || code == 0x0A) {
        endRow();
        i = _skipNewline(source, i);
        line++;
        continue;
      }
      field.writeCharCode(code);
      atFieldStart = false;
      recordStarted = true;
      i++;
    }
    if (inQuotes) {
      throw StructuredDataException(
        'Незакрытая кавычка в поле CSV/TSV (строка $line).',
      );
    }
    if (closedQuote ||
        !atFieldStart ||
        field.isNotEmpty ||
        row.isNotEmpty ||
        recordStarted) {
      endRow();
    }
    return rows;
  }

  static int _skipNewline(String source, int index) {
    final code = source.codeUnitAt(index);
    if (code == 0x0D &&
        index + 1 < source.length &&
        source.codeUnitAt(index + 1) == 0x0A) {
      return index + 2;
    }
    return index + 1;
  }

  static final RegExp _intPattern = RegExp(r'^[+-]?(0|[1-9]\d*)$');
  static final RegExp _doublePattern = RegExp(
    r'^[+-]?(?:(?:0|[1-9]\d*)\.\d*|\.\d+|(?:0|[1-9]\d*)(?:\.\d*)?[eE][+-]?\d+)$',
  );

  static Object? _inferCell(String raw) {
    if (raw.isEmpty) return raw;
    if (raw == 'true') return true;
    if (raw == 'false') return false;
    if (_intPattern.hasMatch(raw)) {
      final parsed = int.tryParse(raw);
      if (parsed != null) return parsed;
      return raw;
    }
    if (_doublePattern.hasMatch(raw)) {
      final parsed = double.tryParse(raw);
      if (parsed != null && parsed.isFinite) return parsed;
    }
    return raw;
  }

  /// Текстовое представление клетки таблицы. `null` → пустая строка;
  /// `bool` → `true`/`false`; вложенные `List`/`Map` сериализуются в JSON.
  static String stringifyCell(Object? value) {
    if (value == null) return '';
    if (value is String) return value;
    if (value is bool) return value ? 'true' : 'false';
    if (value is int) return value.toString();
    if (value is double) {
      if (!value.isFinite) {
        throw StructuredDataException(
          'Нечисловое значение $value нельзя записать в таблицу.',
        );
      }
      return value.toString();
    }
    if (value is List || value is Map) {
      try {
        return jsonEncode(value);
      } catch (error) {
        throw StructuredDataException(
          'Не удалось сериализовать вложенное значение ячейки таблицы.',
          cause: error,
        );
      }
    }
    throw StructuredDataException(
      'Неподдерживаемый тип значения ячейки таблицы: ${value.runtimeType}.',
    );
  }

  /// Экранирует одно поле по RFC 4180.
  static String escapeField(String value, String delimiter) {
    final needsQuotes =
        value.contains(delimiter) ||
        value.contains('"') ||
        value.contains('\n') ||
        value.contains('\r');
    if (!needsQuotes) return value;
    return '"${value.replaceAll('"', '""')}"';
  }

  /// Сериализует строки клеток в CSV/TSV-текст (без BOM; BOM добавляется в
  /// [StructuredDataCodec.encode]). Каждая строка (включая последнюю при
  /// `trailingNewline: true`) завершается [lineEnding].
  static String encode(
    List<List<Object?>> rows, {
    String delimiter = csvDelimiter,
    LineEnding lineEnding = LineEnding.crlf,
    bool trailingNewline = true,
  }) {
    validateDelimiter(delimiter);
    final buffer = StringBuffer();
    for (var r = 0; r < rows.length; r++) {
      final row = rows[r];
      for (var c = 0; c < row.length; c++) {
        if (c > 0) buffer.write(delimiter);
        buffer.write(escapeField(stringifyCell(row[c]), delimiter));
      }
      if (r < rows.length - 1 || trailingNewline) {
        buffer.write(lineEnding.sequence);
      }
    }
    return buffer.toString();
  }
}
