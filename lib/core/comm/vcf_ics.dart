import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../mail/mail_charset.dart';
import '../mail/mail_headers.dart' show decodeQuotedPrintableText;
import '../ocr/csv_writer.dart';
import '../ocr/xlsx_writer.dart';

/// Ошибка разбора VCF-файла (возникает только в строгом режиме).
class VCardParseException implements Exception {
  const VCardParseException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => message;
}

/// Ошибка разбора ICS-файла (возникает только в строгом режиме).
class IcsParseException implements Exception {
  const IcsParseException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => message;
}

/// Парсер контактов vCard (VCF 2.1/3.0/4.0) с экспортом в сводную таблицу.
///
/// Политика обработки битых данных: по умолчанию ([strict] = false) карточки
/// без `END:VCARD`, пустые карточки и неразбираемые строки пропускаются.
/// В строгом режиме ([strict] = true) такие случаи дают
/// [VCardParseException] с русским сообщением.
abstract final class VcfParser {
  /// Ключи строк результата (в порядке колонок).
  static const List<String> columns = <String>[
    'fn',
    'last_name',
    'first_name',
    'middle_name',
    'org',
    'title',
    'tel',
    'email',
    'adr',
    'bday',
    'note',
    'url',
  ];

  /// Заголовки колонок CSV/XLSX (русские).
  static const List<String> csvHeaders = <String>[
    'ФИО',
    'Фамилия',
    'Имя',
    'Отчество',
    'Организация',
    'Должность',
    'Телефон',
    'Email',
    'Адрес',
    'День рождения',
    'Заметка',
    'Сайт',
  ];

  /// Разбирает VCF из строки (UTF-8/уже декодированный текст).
  static List<Map<String, String>> parse(String source, {bool strict = false}) {
    try {
      return _parseVcf(source, strict: strict);
    } on VCardParseException {
      rethrow;
    } catch (error) {
      throw VCardParseException(
        'Не удалось разобрать VCF: $error',
        cause: error,
      );
    }
  }

  /// Разбирает VCF из байтов (UTF-8 с/без BOM; иначе windows-1251).
  static List<Map<String, String>> parseBytes(
    List<int> bytes, {
    bool strict = false,
  }) {
    return parse(_decodeTextBytes(bytes), strict: strict);
  }

  /// Читает и разбирает VCF-файл.
  static Future<List<Map<String, String>>> parseFile(
    File file, {
    bool strict = false,
  }) async {
    try {
      final bytes = await file.readAsBytes();
      return parseBytes(bytes, strict: strict);
    } on VCardParseException {
      rethrow;
    } on FileSystemException catch (error) {
      throw VCardParseException(
        'Не удалось прочитать файл VCF: ${file.path}.',
        cause: error,
      );
    } catch (error) {
      throw VCardParseException(
        'Не удалось разобрать VCF: $error',
        cause: error,
      );
    }
  }

  /// Формирует CSV (RFC 4180, UTF-8 BOM, CRLF, русские заголовки).
  static Uint8List toCsv(List<Map<String, String>> rows) {
    return _buildCsv(csvHeaders, columns, rows);
  }

  /// Формирует XLSX (лист «Контакты», значения inlineStr).
  static Uint8List toXlsxBytes(List<Map<String, String>> rows) {
    return _buildXlsx('Контакты', csvHeaders, columns, rows);
  }
}

/// Парсер событий календаря iCalendar (VEVENT) с экспортом в таблицу.
///
/// VTIMEZONE и VALARM пропускаются; несколько событий в одном файле
/// поддерживаются. Политика битых данных аналогична [VcfParser]: по умолчанию
/// неразбираемые строки и пустые/незакрытые события пропускаются, при
/// [strict] = true — [IcsParseException].
abstract final class IcsParser {
  /// Ключи строк результата (в порядке колонок).
  static const List<String> columns = <String>[
    'summary',
    'start',
    'end',
    'location',
    'description',
    'organizer',
    'attendees',
    'uid',
    'rrule',
    'categories',
  ];

  /// Заголовки колонок CSV/XLSX (русские).
  static const List<String> csvHeaders = <String>[
    'Тема',
    'Начало',
    'Окончание',
    'Место',
    'Описание',
    'Организатор',
    'Участники',
    'UID',
    'Повторение',
    'Категории',
  ];

  /// Разбирает ICS из строки.
  static List<Map<String, String>> parse(String source, {bool strict = false}) {
    try {
      return _parseIcs(source, strict: strict);
    } on IcsParseException {
      rethrow;
    } catch (error) {
      throw IcsParseException('Не удалось разобрать ICS: $error', cause: error);
    }
  }

  /// Разбирает ICS из байтов (UTF-8 с/без BOM; иначе windows-1251).
  static List<Map<String, String>> parseBytes(
    List<int> bytes, {
    bool strict = false,
  }) {
    return parse(_decodeTextBytes(bytes), strict: strict);
  }

  /// Читает и разбирает ICS-файл.
  static Future<List<Map<String, String>>> parseFile(
    File file, {
    bool strict = false,
  }) async {
    try {
      final bytes = await file.readAsBytes();
      return parseBytes(bytes, strict: strict);
    } on IcsParseException {
      rethrow;
    } on FileSystemException catch (error) {
      throw IcsParseException(
        'Не удалось прочитать файл ICS: ${file.path}.',
        cause: error,
      );
    } catch (error) {
      throw IcsParseException('Не удалось разобрать ICS: $error', cause: error);
    }
  }

  /// Формирует CSV (RFC 4180, UTF-8 BOM, CRLF, русские заголовки).
  static Uint8List toCsv(List<Map<String, String>> rows) {
    return _buildCsv(csvHeaders, columns, rows);
  }

  /// Формирует XLSX (лист «События», значения inlineStr).
  static Uint8List toXlsxBytes(List<Map<String, String>> rows) {
    return _buildXlsx('События', csvHeaders, columns, rows);
  }
}

String _decodeTextBytes(List<int> bytes) {
  if (bytes.isEmpty) return '';
  var start = 0;
  if (bytes.length >= 3 &&
      (bytes[0] & 0xFF) == 0xEF &&
      (bytes[1] & 0xFF) == 0xBB &&
      (bytes[2] & 0xFF) == 0xBF) {
    start = 3;
  }
  final data = start == 0 ? bytes : bytes.sublist(start);
  if (data.length >= 2) {
    final b0 = data[0] & 0xFF;
    final b1 = data[1] & 0xFF;
    if (b0 == 0xFF && b1 == 0xFE) {
      return MailCharset.decodeUtf16(data, littleEndian: true);
    }
    if (b0 == 0xFE && b1 == 0xFF) {
      return MailCharset.decodeUtf16(data, littleEndian: false);
    }
  }
  try {
    final text = utf8.decode(data, allowMalformed: false);
    return text.startsWith('\uFEFF') ? text.substring(1) : text;
  } on FormatException {
    return MailCharset.decodeCp1251(data);
  }
}

Uint8List _buildCsv(
  List<String> headers,
  List<String> keys,
  List<Map<String, String>> rows,
) {
  final table = <List<String>>[
    List<String>.from(headers),
    for (final row in rows) <String>[for (final key in keys) row[key] ?? ''],
  ];
  return CsvWriter.write(table);
}

Uint8List _buildXlsx(
  String sheetName,
  List<String> headers,
  List<String> keys,
  List<Map<String, String>> rows,
) {
  final table = <List<Object?>>[
    List<Object?>.from(headers),
    for (final row in rows) <Object?>[for (final key in keys) row[key] ?? ''],
  ];
  return XlsxWriter.write(
    sheets: <XlsxSheet>[XlsxSheet(name: sheetName, rows: table)],
  );
}

/// Развёртка свёрнутых строк (продолжение начинается с пробела/таба) и
/// мягких переносов quoted-printable (строка заканчивается на `=`).
List<String> _unfoldLines(String source, {required bool qpAware}) {
  final normalized = source.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final physical = normalized.split('\n');
  final logical = <String>[];
  for (final line in physical) {
    if (line.isEmpty) continue;
    final startsWithWsp = line.startsWith(' ') || line.startsWith('\t');
    if (logical.isNotEmpty) {
      final prev = logical.last;
      if (startsWithWsp) {
        final continuation = line.substring(1);
        if (qpAware && prev.endsWith('=') && _looksLikeQpLine(prev)) {
          logical[logical.length - 1] = '$prev\r\n$continuation';
        } else {
          logical[logical.length - 1] = '$prev$continuation';
        }
        continue;
      }
      if (qpAware && prev.endsWith('=') && _looksLikeQpLine(prev)) {
        logical[logical.length - 1] = '$prev\r\n$line';
        continue;
      }
    }
    logical.add(line);
  }
  return logical;
}

bool _looksLikeQpLine(String line) {
  final colon = _findColon(line);
  final head = (colon > 0 ? line.substring(0, colon) : line).toUpperCase();
  return head.contains('QUOTED-PRINTABLE');
}

int _findColon(String line) {
  var inQuote = false;
  for (var i = 0; i < line.length; i++) {
    final unit = line.codeUnitAt(i);
    if (unit == 0x22) {
      inQuote = !inQuote;
    } else if (unit == 0x3A && !inQuote) {
      return i;
    }
  }
  return -1;
}

class _ContentLine {
  _ContentLine({
    required this.name,
    required this.params,
    required this.bareParams,
    required this.value,
  });

  final String name;
  final Map<String, String> params;
  final Set<String> bareParams;
  final String value;
}

_ContentLine? _parseContentLine(String line) {
  final colon = _findColon(line);
  if (colon <= 0) return null;
  final head = line.substring(0, colon);
  final value = line.substring(colon + 1);
  final segments = _splitRespectingQuotes(head, 0x3B);
  if (segments.isEmpty) return null;
  var name = segments.first.trim();
  final dot = name.lastIndexOf('.');
  if (dot >= 0 && dot < name.length - 1) name = name.substring(dot + 1);
  name = name.trim().toUpperCase();
  if (name.isEmpty) return null;
  final params = <String, String>{};
  final bare = <String>{};
  for (var i = 1; i < segments.length; i++) {
    final segment = segments[i].trim();
    if (segment.isEmpty) continue;
    final eq = segment.indexOf('=');
    if (eq < 0) {
      final token = segment.toUpperCase();
      bare.add(token);
      final existing = params['TYPE'];
      if (existing == null || existing.isEmpty) {
        params['TYPE'] = token;
      } else if (!existing.toUpperCase().split(',').contains(token)) {
        params['TYPE'] = '$existing,$token';
      }
      continue;
    }
    final pName = segment.substring(0, eq).trim().toUpperCase();
    var pValue = segment.substring(eq + 1).trim();
    if (pValue.length >= 2 && pValue.startsWith('"') && pValue.endsWith('"')) {
      pValue = pValue.substring(1, pValue.length - 1);
    }
    if (pName.isNotEmpty) params[pName] = pValue;
  }
  return _ContentLine(
    name: name,
    params: params,
    bareParams: bare,
    value: value,
  );
}

List<String> _splitRespectingQuotes(String input, int separator) {
  final parts = <String>[];
  final buffer = StringBuffer();
  var inQuote = false;
  for (var i = 0; i < input.length; i++) {
    final unit = input.codeUnitAt(i);
    if (unit == 0x22) {
      inQuote = !inQuote;
      buffer.writeCharCode(unit);
      continue;
    }
    if (unit == separator && !inQuote) {
      parts.add(buffer.toString());
      buffer.clear();
      continue;
    }
    buffer.writeCharCode(unit);
  }
  parts.add(buffer.toString());
  return parts;
}

String _decodeTextValue(_ContentLine line) {
  var value = line.value;
  final encoding = (line.params['ENCODING'] ?? '').toUpperCase();
  final isQp =
      encoding.contains('QUOTED-PRINTABLE') ||
      line.bareParams.contains('QUOTED-PRINTABLE');
  if (isQp) {
    final charset = line.params['CHARSET'];
    value = decodeQuotedPrintableText(
      value,
      charset: (charset == null || charset.isEmpty) ? null : charset,
    );
  }
  return _unescapeText(value).trim();
}

String _unescapeText(String value) {
  if (!value.contains('\\')) return value;
  final out = StringBuffer();
  var i = 0;
  while (i < value.length) {
    final ch = value.codeUnitAt(i);
    if (ch == 0x5C && i + 1 < value.length) {
      final next = value[i + 1];
      switch (next) {
        case 'n':
        case 'N':
          out.write('\n');
          i += 2;
          continue;
        case ',':
          out.write(',');
          i += 2;
          continue;
        case ';':
          out.write(';');
          i += 2;
          continue;
        case '\\':
          out.write(r'\');
          i += 2;
          continue;
        case ':':
          out.write(':');
          i += 2;
          continue;
      }
    }
    out.writeCharCode(ch);
    i++;
  }
  return out.toString();
}

List<String> _splitStructured(String value, {int separator = 0x3B}) {
  final parts = <String>[];
  final buffer = StringBuffer();
  var escaped = false;
  for (final unit in value.codeUnits) {
    if (escaped) {
      buffer.writeCharCode(0x5C);
      buffer.writeCharCode(unit);
      escaped = false;
      continue;
    }
    if (unit == 0x5C) {
      escaped = true;
      continue;
    }
    if (unit == separator) {
      parts.add(buffer.toString());
      buffer.clear();
      continue;
    }
    buffer.writeCharCode(unit);
  }
  if (escaped) buffer.writeCharCode(0x5C);
  parts.add(buffer.toString());
  return parts;
}

Map<String, String> _emptyRow(List<String> columns) {
  return <String, String>{for (final column in columns) column: ''};
}

List<Map<String, String>> _parseVcf(String source, {required bool strict}) {
  final lines = _unfoldLines(source, qpAware: true);
  final cards = <Map<String, String>>[];
  List<_ContentLine>? current;
  for (final line in lines) {
    final parsed = _parseContentLine(line);
    if (parsed == null) {
      if (current != null && strict) {
        throw VCardParseException('Некорректная строка VCARD: «$line».');
      }
      continue;
    }
    if (parsed.name == 'BEGIN' &&
        parsed.value.trim().toUpperCase() == 'VCARD') {
      if (current != null && strict) {
        throw const VCardParseException('Незакрытая карточка VCARD.');
      }
      current = <_ContentLine>[];
      continue;
    }
    if (parsed.name == 'END' && parsed.value.trim().toUpperCase() == 'VCARD') {
      if (current == null) {
        if (strict) {
          throw const VCardParseException('Найден END:VCARD без BEGIN:VCARD.');
        }
        continue;
      }
      final row = _buildVcfRow(current, strict: strict);
      if (row != null) cards.add(row);
      current = null;
      continue;
    }
    if (current != null) {
      current.add(parsed);
    }
  }
  if (current != null) {
    if (strict) {
      throw const VCardParseException(
        'Незакрытая карточка VCARD (нет END:VCARD).',
      );
    }
  }
  return cards;
}

Map<String, String>? _buildVcfRow(
  List<_ContentLine> lines, {
  required bool strict,
}) {
  final row = _emptyRow(VcfParser.columns);
  final tels = <String>[];
  final emails = <String>[];
  final adrs = <String>[];
  final urls = <String>[];
  final notes = <String>[];
  final orgs = <String>[];
  final titles = <String>[];
  var fn = '';
  var last = '';
  var first = '';
  var middle = '';
  var bday = '';
  var hasAnyKnownField = false;

  for (final line in lines) {
    switch (line.name) {
      case 'FN':
        final text = _decodeTextValue(line);
        if (text.isNotEmpty) {
          hasAnyKnownField = true;
          if (fn.isEmpty) fn = text;
        }
      case 'N':
        final parts = _splitStructured(line.value);
        if (parts.isNotEmpty) {
          hasAnyKnownField = true;
          last = _unescapeText(parts[0]).trim();
          if (parts.length > 1) first = _unescapeText(parts[1]).trim();
          if (parts.length > 2) middle = _unescapeText(parts[2]).trim();
        }
      case 'ORG':
        final parts = _splitStructured(line.value)
            .map((p) => _unescapeText(p).trim())
            .where((p) => p.isNotEmpty)
            .toList(growable: false);
        if (parts.isNotEmpty) {
          hasAnyKnownField = true;
          orgs.add(parts.join('; '));
        }
      case 'TITLE':
        final text = _decodeTextValue(line);
        if (text.isNotEmpty) {
          hasAnyKnownField = true;
          titles.add(text);
        }
      case 'TEL':
        var text = _decodeTextValue(line);
        if (text.toLowerCase().startsWith('tel:')) {
          text = text.substring(4).trim();
        }
        if (text.isNotEmpty) {
          hasAnyKnownField = true;
          tels.add(text);
        }
      case 'EMAIL':
        var text = _decodeTextValue(line);
        if (text.toLowerCase().startsWith('mailto:')) {
          text = text.substring(7).trim();
        }
        if (text.isNotEmpty) {
          hasAnyKnownField = true;
          emails.add(text);
        }
      case 'ADR':
        final parts = _splitStructured(line.value)
            .map((p) => _unescapeText(p).trim())
            .where((p) => p.isNotEmpty)
            .toList(growable: false);
        if (parts.isNotEmpty) {
          hasAnyKnownField = true;
          adrs.add(parts.join(', '));
        }
      case 'BDAY':
        final text = _normalizeVcfDate(_decodeTextValue(line));
        if (text.isNotEmpty) {
          hasAnyKnownField = true;
          if (bday.isEmpty) bday = text;
        }
      case 'NOTE':
        final text = _decodeTextValue(line);
        if (text.isNotEmpty) {
          hasAnyKnownField = true;
          notes.add(text);
        }
      case 'URL':
        final text = _decodeTextValue(line);
        if (text.isNotEmpty) {
          hasAnyKnownField = true;
          urls.add(text);
        }
    }
  }

  if (!hasAnyKnownField) {
    if (strict) {
      throw const VCardParseException(
        'Карточка VCARD не содержит известных полей.',
      );
    }
    return null;
  }
  if (fn.isEmpty) {
    final fromName = <String>[
      last,
      first,
      middle,
    ].where((p) => p.isNotEmpty).join(' ');
    if (fromName.isNotEmpty) {
      fn = fromName;
    } else if (orgs.isNotEmpty) {
      fn = orgs.first;
    } else if (emails.isNotEmpty) {
      fn = emails.first;
    } else if (tels.isNotEmpty) {
      fn = tels.first;
    }
  }
  row['fn'] = fn;
  row['last_name'] = last;
  row['first_name'] = first;
  row['middle_name'] = middle;
  row['org'] = orgs.join('; ');
  row['title'] = titles.join('; ');
  row['tel'] = tels.join('; ');
  row['email'] = emails.join('; ');
  row['adr'] = adrs.join('; ');
  row['bday'] = bday;
  row['note'] = notes.join('\n');
  row['url'] = urls.join('; ');
  return row;
}

String _normalizeVcfDate(String raw) {
  final value = raw.trim();
  if (value.isEmpty) return '';
  final compact = RegExp(r'^(\d{4})(\d{2})(\d{2})$').firstMatch(value);
  if (compact != null) {
    return '${compact.group(1)}-${compact.group(2)}-${compact.group(3)}';
  }
  return value;
}

List<Map<String, String>> _parseIcs(String source, {required bool strict}) {
  final lines = _unfoldLines(source, qpAware: false);
  final events = <Map<String, String>>[];
  List<_ContentLine>? current;
  var ignoredDepth = 0;
  for (final line in lines) {
    final parsed = _parseContentLine(line);
    if (parsed == null) {
      if (current != null && strict) {
        throw IcsParseException('Некорректная строка ICS: «$line».');
      }
      continue;
    }
    if (parsed.name == 'BEGIN') {
      final component = parsed.value.trim().toUpperCase();
      if (component == 'VEVENT') {
        if (current != null) {
          if (strict) {
            throw const IcsParseException('Вложенное событие VEVENT.');
          }
          continue;
        }
        current = <_ContentLine>[];
        ignoredDepth = 0;
      } else if (current != null) {
        ignoredDepth++;
      }
      continue;
    }
    if (parsed.name == 'END') {
      final component = parsed.value.trim().toUpperCase();
      if (component == 'VEVENT') {
        if (current == null || ignoredDepth > 0) continue;
        final row = _buildIcsRow(current, strict: strict);
        if (row != null) events.add(row);
        current = null;
        ignoredDepth = 0;
      } else if (current != null && ignoredDepth > 0) {
        ignoredDepth--;
      }
      continue;
    }
    if (current != null && ignoredDepth == 0) {
      current.add(parsed);
    }
  }
  if (current != null && strict) {
    throw const IcsParseException('Незакрытое событие VEVENT.');
  }
  return events;
}

Map<String, String>? _buildIcsRow(
  List<_ContentLine> lines, {
  required bool strict,
}) {
  final row = _emptyRow(IcsParser.columns);
  final attendees = <String>[];
  final descriptions = <String>[];
  final categories = <String>[];
  var hasAnyKnownField = false;
  for (final line in lines) {
    switch (line.name) {
      case 'SUMMARY':
        final text = _decodeTextValue(line);
        if (text.isNotEmpty) {
          hasAnyKnownField = true;
          if (row['summary']!.isEmpty) row['summary'] = text;
        }
      case 'DTSTART':
        hasAnyKnownField = true;
        row['start'] = _normalizeIcsDate(
          line.value.trim(),
          line.params['TZID'],
        );
      case 'DTEND':
        hasAnyKnownField = true;
        row['end'] = _normalizeIcsDate(line.value.trim(), line.params['TZID']);
      case 'LOCATION':
        final text = _decodeTextValue(line);
        if (text.isNotEmpty) {
          hasAnyKnownField = true;
          if (row['location']!.isEmpty) row['location'] = text;
        }
      case 'DESCRIPTION':
        final text = _decodeTextValue(line);
        if (text.isNotEmpty) {
          hasAnyKnownField = true;
          descriptions.add(text);
        }
      case 'ORGANIZER':
        final text = _formatCalAddress(
          _decodeTextValue(line),
          line.params['CN'],
        );
        if (text.isNotEmpty) {
          hasAnyKnownField = true;
          if (row['organizer']!.isEmpty) row['organizer'] = text;
        }
      case 'ATTENDEE':
        final text = _formatCalAddress(
          _decodeTextValue(line),
          line.params['CN'],
        );
        if (text.isNotEmpty) {
          hasAnyKnownField = true;
          attendees.add(text);
        }
      case 'UID':
        final text = line.value.trim();
        if (text.isNotEmpty) {
          hasAnyKnownField = true;
          row['uid'] = text;
        }
      case 'RRULE':
        final text = line.value.trim();
        if (text.isNotEmpty) {
          hasAnyKnownField = true;
          row['rrule'] = text;
        }
      case 'CATEGORIES':
        final text = _decodeTextValue(line);
        if (text.isNotEmpty) {
          hasAnyKnownField = true;
          categories.add(text);
        }
    }
  }
  if (!hasAnyKnownField) {
    if (strict) {
      throw const IcsParseException(
        'Событие VEVENT не содержит известных полей.',
      );
    }
    return null;
  }
  row['description'] = descriptions.join('\n');
  row['attendees'] = attendees.join('; ');
  row['categories'] = categories.join('; ');
  return row;
}

String _formatCalAddress(String raw, String? cn) {
  final value = raw.trim();
  final cnText = cn == null ? '' : _unescapeText(cn).trim();
  if (value.toLowerCase().startsWith('mailto:')) {
    final email = value.substring(7).trim();
    if (cnText.isNotEmpty) return '$cnText <$email>';
    return email;
  }
  if (cnText.isNotEmpty && value.isNotEmpty && !value.contains(cnText)) {
    return '$cnText <$value>';
  }
  return value;
}

String _normalizeIcsDate(String raw, String? tzid) {
  final value = raw.trim();
  if (value.isEmpty) return '';
  final zone = tzid?.trim() ?? '';
  final dateOnly = RegExp(r'^(\d{4})(\d{2})(\d{2})$').firstMatch(value);
  if (dateOnly != null) {
    return '${dateOnly.group(1)}-${dateOnly.group(2)}-${dateOnly.group(3)}';
  }
  final compact = RegExp(
    r'^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})?(Z)?$',
    caseSensitive: false,
  ).firstMatch(value);
  if (compact != null) {
    return _formatIcsDateTime(
      year: compact.group(1)!,
      month: compact.group(2)!,
      day: compact.group(3)!,
      hour: compact.group(4)!,
      minute: compact.group(5)!,
      second: compact.group(6),
      isUtc: compact.group(7) != null,
      zone: zone,
    );
  }
  final extended = RegExp(
    r'^(\d{4})-(\d{2})-(\d{2})(?:[T ](\d{2}):(\d{2})(?::(\d{2}))?(Z)?)?$',
    caseSensitive: false,
  ).firstMatch(value);
  if (extended != null) {
    if (extended.group(4) == null) {
      return '${extended.group(1)}-${extended.group(2)}-${extended.group(3)}';
    }
    return _formatIcsDateTime(
      year: extended.group(1)!,
      month: extended.group(2)!,
      day: extended.group(3)!,
      hour: extended.group(4)!,
      minute: extended.group(5)!,
      second: extended.group(6),
      isUtc: extended.group(7) != null,
      zone: zone,
    );
  }
  return value;
}

String _formatIcsDateTime({
  required String year,
  required String month,
  required String day,
  required String hour,
  required String minute,
  required String? second,
  required bool isUtc,
  required String zone,
}) {
  final date = '$year-$month-$day';
  var time = '$hour:$minute';
  if (second != null && second.isNotEmpty && second != '00') {
    time = '$time:$second';
  }
  if (isUtc) return '$date $time';
  if (zone.isNotEmpty) return '$date $time ($zone)';
  return '$date $time';
}
