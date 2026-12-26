import 'dart:convert';
import 'dart:typed_data';

import 'email_message.dart';
import 'mail_charset.dart';

/// Развёртка и разбор заголовков RFC 5322, декодирование encoded-words
/// (RFC 2047), адресов, дат, параметров Content-Type/Content-Disposition
/// (включая RFC 2231/5987) и transfer-кодирования (base64, quoted-printable).
///
/// Все функции устойчивы к битым данным: не бросают исключений на некорректном
/// входе, а возвращают максимально возможный результат.

/// Декодирует base64 с игнорированием пробелов/мусора, без обязательного
/// padding и с поддержкой URL-safe алфавита. Битые блоки пропускаются.
Uint8List decodeBase64Lenient(List<int> input) {
  final codes = <int>[];
  for (final raw in input) {
    if (raw < 0 || raw > 255) continue;
    final b = raw;
    if (b == 0x2D) {
      codes.add(0x2B);
    } else if (b == 0x5F) {
      codes.add(0x2F);
    } else if ((b >= 0x41 && b <= 0x5A) ||
        (b >= 0x61 && b <= 0x7A) ||
        (b >= 0x30 && b <= 0x39) ||
        b == 0x2B ||
        b == 0x2F) {
      codes.add(b);
    } else if (b == 0x3D) {
      break;
    }
  }
  if (codes.length % 4 == 1) codes.removeLast();
  while (codes.length % 4 != 0) {
    codes.add(0x3D);
  }
  if (codes.isEmpty) return Uint8List(0);
  try {
    return base64.decode(String.fromCharCodes(codes));
  } on FormatException {
    final out = BytesBuilder(copy: false);
    for (var i = 0; i + 4 <= codes.length; i += 4) {
      try {
        out.add(base64.decode(String.fromCharCodes(codes.sublist(i, i + 4))));
      } on FormatException {
        // Битый 4-символьный блок пропускаем, продолжая разбор остальных.
      }
    }
    return out.takeBytes();
  }
}

/// Декодирует quoted-printable (RFC 2045) или Q-кодирование заголовка
/// (RFC 2047) в байты.
///
/// Мягкие переносы `=\r\n`, `=\n`, `=\r` удаляются; `=XX` (верхний или нижний
/// регистр) превращается в байт; одиночный `=` перед не-hex сохраняется.
/// При [headerQ] символ `_` заменяется пробелом (Q-encoding заголовков).
Uint8List decodeQuotedPrintable(List<int> input, {bool headerQ = false}) {
  final out = BytesBuilder(copy: false);
  var i = 0;
  while (i < input.length) {
    final b = input[i] & 0xFF;
    if (b == 0x3D) {
      if (i + 1 >= input.length) {
        i++;
        continue;
      }
      final n1 = input[i + 1] & 0xFF;
      if (n1 == 0x0D) {
        if (i + 2 < input.length && (input[i + 2] & 0xFF) == 0x0A) {
          i += 3;
        } else {
          i += 2;
        }
        continue;
      }
      if (n1 == 0x0A) {
        i += 2;
        continue;
      }
      if (i + 2 < input.length) {
        final h1 = _hexValue(n1);
        final h2 = _hexValue(input[i + 2] & 0xFF);
        if (h1 >= 0 && h2 >= 0) {
          out.addByte((h1 << 4) | h2);
          i += 3;
          continue;
        }
      }
      out.addByte(0x3D);
      i++;
      continue;
    }
    if (headerQ && b == 0x5F) {
      out.addByte(0x20);
      i++;
      continue;
    }
    out.addByte(b);
    i++;
  }
  return out.takeBytes();
}

/// Декодирует quoted-printable-значение (String) с указанной кодировкой.
String decodeQuotedPrintableText(
  String input, {
  String? charset,
  bool headerQ = false,
}) {
  final bytes = <int>[];
  final runes = input.runes.toList(growable: false);
  for (var i = 0; i < runes.length; i++) {
    final rune = runes[i];
    if (rune <= 0xFF) {
      bytes.add(rune);
    } else {
      bytes.addAll(utf8.encode(String.fromCharCode(rune)));
    }
  }
  final decoded = decodeQuotedPrintable(bytes, headerQ: headerQ);
  return MailCharset.decode(decoded, charset);
}

int _hexValue(int b) {
  if (b >= 0x30 && b <= 0x39) return b - 0x30;
  if (b >= 0x41 && b <= 0x46) return b - 0x41 + 10;
  if (b >= 0x61 && b <= 0x66) return b - 0x61 + 10;
  return -1;
}

/// Декодирует encoded-words RFC 2047 (`=?charset?B?...?=`, `=?charset?Q?...?=`).
///
/// Соседние encoded-words, разделённые только пробелами/переводами строк,
/// склеиваются без пробела; слова с одинаковой кодировкой объединяются на
/// уровне байтов (корректно переносит многобайтовые символы, разрезанные
/// между словами). При [decodeRawBytes] не-ASCII литеральные фрагменты
/// перекодируются из байтов (UTF-8 строго, иначе windows-1251).
String decodeEncodedWords(String input, {bool decodeRawBytes = false}) {
  if (input.isEmpty) return input;
  final regex = RegExp(r'=\?([^?]+)\?([bBqQ])\?([^?]*)\?=');
  final matches = regex.allMatches(input).toList(growable: false);
  if (matches.isEmpty) {
    return decodeRawBytes ? _decodeRawChunk(input) : input;
  }
  final out = StringBuffer();
  var cursor = 0;
  var pendingCharset = '';
  var pendingBytes = <int>[];
  var hasPending = false;

  void flushPending() {
    if (!hasPending) return;
    out.write(MailCharset.decode(pendingBytes, pendingCharset));
    pendingBytes = <int>[];
    pendingCharset = '';
    hasPending = false;
  }

  void writeLiteral(String chunk) {
    if (chunk.isEmpty) return;
    out.write(decodeRawBytes ? _decodeRawChunk(chunk) : chunk);
  }

  for (final match in matches) {
    final gap = input.substring(cursor, match.start);
    final charsetRaw = match.group(1)!;
    final encoding = match.group(2)!.toUpperCase();
    final payload = match.group(3)!;
    final normalizedCharset = MailCharset.normalizeName(charsetRaw);
    if (hasPending) {
      final gapIsWhitespace = gap.trim().isEmpty;
      if (!gapIsWhitespace) {
        flushPending();
        writeLiteral(gap);
      } else if (normalizedCharset != pendingCharset) {
        flushPending();
        // Пробел между словами с разными кодировками сохраняем.
        if (gap.isNotEmpty) writeLiteral(' ');
      }
    } else {
      writeLiteral(gap);
    }
    List<int> bytes;
    if (encoding == 'B') {
      bytes = decodeBase64Lenient(payload.codeUnits);
    } else {
      bytes = decodeQuotedPrintable(payload.codeUnits, headerQ: true);
    }
    if (hasPending && normalizedCharset == pendingCharset) {
      pendingBytes.addAll(bytes);
    } else {
      flushPending();
      pendingCharset = normalizedCharset;
      pendingBytes = List<int>.of(bytes);
      hasPending = true;
    }
    cursor = match.end;
  }
  flushPending();
  if (cursor < input.length) {
    writeLiteral(input.substring(cursor));
  }
  return out.toString();
}

String _decodeRawChunk(String chunk) {
  var hasHigh = false;
  for (final cu in chunk.codeUnits) {
    if (cu > 0x7F) {
      hasHigh = true;
      break;
    }
  }
  if (!hasHigh) return chunk;
  final bytes = <int>[];
  for (final rune in chunk.runes) {
    if (rune <= 0xFF) {
      bytes.add(rune);
    } else {
      bytes.addAll(utf8.encode(String.fromCharCode(rune)));
    }
  }
  return MailCharset.decodeAuto(bytes);
}

/// Разворачивает свёрнутые строки заголовков (CRLF/LF + пробел/таб).
///
/// Возвращает логические строки: продолжение (начинается с WSP) приклеивается
/// к предыдущей без перевода строки (ведущий пробел/таб сохраняется, как в
/// RFC 5322 unfolding).
List<String> unfoldHeaderLines(String text) {
  final physical = splitLines(text);
  final logical = <String>[];
  for (final line in physical) {
    if (line.isEmpty) continue;
    if ((line.startsWith(' ') || line.startsWith('\t')) && logical.isNotEmpty) {
      logical[logical.length - 1] = '${logical.last}$line';
    } else {
      logical.add(line);
    }
  }
  return logical;
}

/// Разбивает текст на строки по CRLF, LF или CR (без пустого хвоста).
List<String> splitLines(String text) {
  final normalized = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final lines = normalized.split('\n');
  if (lines.isNotEmpty && lines.last.isEmpty) {
    lines.removeLast();
  }
  return lines;
}

/// Разбирает блок заголовков из строки (уже декодированной) в карту
/// `имя (нижний регистр) → список значений`.
Map<String, List<String>> parseHeaderBlock(
  String text, {
  bool decodeRawBytes = false,
}) {
  final result = <String, List<String>>{};
  for (final line in unfoldHeaderLines(text)) {
    final colon = line.indexOf(':');
    if (colon <= 0) continue;
    final name = line.substring(0, colon).trim().toLowerCase();
    if (!_isValidHeaderName(name)) continue;
    final rawValue = line.substring(colon + 1).trim();
    final value = decodeEncodedWords(rawValue, decodeRawBytes: decodeRawBytes);
    result.putIfAbsent(name, () => <String>[]).add(value);
  }
  return result;
}

/// Разбирает блок заголовков из сырых байтов (байты сохраняются через
/// Latin-1, затем не-ASCII значения перекодируются).
Map<String, List<String>> parseHeaderBlockBytes(List<int> bytes) {
  final text = latin1.decode(bytes);
  return parseHeaderBlock(text, decodeRawBytes: true);
}

bool _isValidHeaderName(String name) {
  if (name.isEmpty) return false;
  for (final cu in name.codeUnits) {
    if (cu < 33 || cu > 126 || cu == 58) return false;
  }
  return true;
}

/// Параметры заголовка Content-Type / Content-Disposition.
class MailContentType {
  const MailContentType({
    required this.type,
    required this.subtype,
    this.parameters = const <String, String>{},
  });

  final String type;
  final String subtype;
  final Map<String, String> parameters;

  String get mimeType => '$type/$subtype';

  String? param(String name) => parameters[name.toLowerCase()];
}

/// Разбирает `Content-Type` (с параметрами boundary/charset/name и RFC 2231).
MailContentType parseContentType(String? headerValue) {
  final raw = (headerValue ?? '').trim();
  if (raw.isEmpty) {
    return const MailContentType(type: 'text', subtype: 'plain');
  }
  final segments = _splitSemicolon(raw);
  var mime = segments.isEmpty ? '' : segments.first.trim().toLowerCase();
  if (mime.isEmpty) mime = 'text/plain';
  final slash = mime.indexOf('/');
  String type;
  String subtype;
  if (slash > 0 && slash < mime.length - 1) {
    type = mime.substring(0, slash).trim();
    subtype = mime.substring(slash + 1).trim();
    if (type.isEmpty) type = 'text';
    if (subtype.isEmpty) subtype = 'plain';
  } else {
    type = 'text';
    subtype = 'plain';
  }
  final parameters = _parseParameters(
    segments.length > 1 ? segments.sublist(1) : const <String>[],
  );
  return MailContentType(type: type, subtype: subtype, parameters: parameters);
}

/// Разбирает `Content-Disposition` (`attachment`/`inline` + параметры).
MailContentType parseContentDisposition(String? headerValue) {
  final raw = (headerValue ?? '').trim();
  if (raw.isEmpty) {
    return const MailContentType(type: '', subtype: '');
  }
  final segments = _splitSemicolon(raw);
  final disposition = segments.isEmpty
      ? ''
      : segments.first.trim().toLowerCase();
  final parameters = _parseParameters(
    segments.length > 1 ? segments.sublist(1) : const <String>[],
  );
  return MailContentType(
    type: disposition,
    subtype: '',
    parameters: parameters,
  );
}

List<String> _splitSemicolon(String input) {
  final parts = <String>[];
  final buffer = StringBuffer();
  var inQuote = false;
  var escaped = false;
  for (final unit in input.codeUnits) {
    if (escaped) {
      buffer.writeCharCode(unit);
      escaped = false;
      continue;
    }
    if (unit == 0x5C && inQuote) {
      escaped = true;
      continue;
    }
    if (unit == 0x22) {
      inQuote = !inQuote;
      buffer.writeCharCode(unit);
      continue;
    }
    if (unit == 0x3B && !inQuote) {
      parts.add(buffer.toString());
      buffer.clear();
      continue;
    }
    buffer.writeCharCode(unit);
  }
  parts.add(buffer.toString());
  return parts;
}

String _unquote(String value) {
  var text = value.trim();
  if (text.length >= 2 && text.startsWith('"') && text.endsWith('"')) {
    text = text.substring(1, text.length - 1);
    final out = StringBuffer();
    var escaped = false;
    for (final cu in text.codeUnits) {
      if (escaped) {
        out.writeCharCode(cu);
        escaped = false;
      } else if (cu == 0x5C) {
        escaped = true;
      } else {
        out.writeCharCode(cu);
      }
    }
    return out.toString();
  }
  return text;
}

class _ContinuationSegment {
  const _ContinuationSegment({
    required this.index,
    required this.encoded,
    required this.value,
  });

  final int index;
  final bool encoded;
  final String value;
}

Map<String, String> _parseParameters(List<String> segments) {
  final simple = <String, String>{};
  final extended = <String, String>{};
  final continuations = <String, List<_ContinuationSegment>>{};
  final continuationRegex = RegExp(r'^([^*]+)\*(\d+)(\*?)$');
  for (final segment in segments) {
    final trimmed = segment.trim();
    if (trimmed.isEmpty) continue;
    final eq = trimmed.indexOf('=');
    if (eq <= 0) continue;
    final name = trimmed.substring(0, eq).trim().toLowerCase();
    final value = _unquote(trimmed.substring(eq + 1));
    final cont = continuationRegex.firstMatch(name);
    if (cont != null) {
      final base = cont.group(1)!;
      final index = int.tryParse(cont.group(2)!) ?? 0;
      continuations
          .putIfAbsent(base, () => <_ContinuationSegment>[])
          .add(
            _ContinuationSegment(
              index: index,
              encoded: cont.group(3) == '*',
              value: value,
            ),
          );
      continue;
    }
    if (name.endsWith('*')) {
      extended[name.substring(0, name.length - 1)] = value;
      continue;
    }
    simple.putIfAbsent(name, () => decodeEncodedWords(value));
  }
  final result = <String, String>{...simple};

  // RFC 2231 continuations: filename*0*=utf-8''...; filename*1=...
  for (final entry in continuations.entries) {
    final list = entry.value.toList(growable: false)
      ..sort((a, b) => a.index.compareTo(b.index));
    final bytes = <int>[];
    var charset = '';
    var first = true;
    for (final segment in list) {
      var value = segment.value;
      if (first && segment.encoded) {
        final prefix = _splitRfc2231Prefix(value);
        if (prefix != null) {
          charset = prefix.charset;
          value = prefix.value;
        }
      }
      first = false;
      if (segment.encoded) {
        bytes.addAll(_percentDecodeBytes(value));
      } else {
        for (final rune in value.runes) {
          if (rune <= 0xFF) {
            bytes.add(rune);
          } else {
            bytes.addAll(utf8.encode(String.fromCharCode(rune)));
          }
        }
      }
    }
    result[entry.key] = MailCharset.decode(
      bytes,
      charset.isEmpty ? MailCharset.utf8Name : charset,
    );
  }

  // RFC 5987 extended parameter: filename*=UTF-8''%D0%9F...
  for (final entry in extended.entries) {
    final value = entry.value;
    final prefix = _splitRfc2231Prefix(value);
    if (prefix != null) {
      result[entry.key] = MailCharset.decode(
        _percentDecodeBytes(prefix.value),
        prefix.charset,
      );
    } else {
      result[entry.key] = MailCharset.decode(_percentDecodeBytes(value), null);
    }
  }

  // Некоторые клиенты кладут RFC 2231-значение в обычный параметр filename.
  for (final key in result.keys.toList(growable: false)) {
    final value = result[key]!;
    if (value.contains('%') && !extended.containsKey(key)) {
      final prefix = _splitRfc2231Prefix(value);
      if (prefix != null) {
        result[key] = MailCharset.decode(
          _percentDecodeBytes(prefix.value),
          prefix.charset,
        );
      }
    }
  }
  return result;
}

class _Rfc2231Prefix {
  const _Rfc2231Prefix(this.charset, this.value);

  final String charset;
  final String value;
}

_Rfc2231Prefix? _splitRfc2231Prefix(String value) {
  final first = value.indexOf("'");
  if (first <= 0) return null;
  final second = value.indexOf("'", first + 1);
  if (second < 0) return null;
  final charset = value.substring(0, first);
  if (!RegExp(r'^[A-Za-z0-9_.\-]+$').hasMatch(charset)) return null;
  return _Rfc2231Prefix(charset, value.substring(second + 1));
}

List<int> _percentDecodeBytes(String value) {
  final bytes = <int>[];
  final units = value.codeUnits;
  var i = 0;
  while (i < units.length) {
    final unit = units[i];
    if (unit == 0x25 && i + 2 < units.length) {
      final h1 = _hexValue(units[i + 1]);
      final h2 = _hexValue(units[i + 2]);
      if (h1 >= 0 && h2 >= 0) {
        bytes.add((h1 << 4) | h2);
        i += 3;
        continue;
      }
    }
    if (unit <= 0xFF) {
      bytes.add(unit);
    } else {
      bytes.addAll(utf8.encode(String.fromCharCode(unit)));
    }
    i++;
  }
  return bytes;
}

/// Разбирает список адресов из заголовка (`To`, `Cc`, `From`, `Reply-To`).
///
/// Поддерживает `"Имя, Фамилия" <a@b>`, `Имя <a@b>`, `a@b`, комментарии
/// `a@b (Имя)`, группы `Название: a@b, c@d;` (участники группы
/// разворачиваются, имя группы отбрасывается). Некорректные фрагменты
/// пропускаются.
List<EmailAddress> parseAddressList(String input) {
  final result = <EmailAddress>[];
  for (final token in _splitAddressTokens(input)) {
    final address = parseAddressToken(token);
    if (address != null) result.add(address);
  }
  return result;
}

/// Разбирает один адрес (первый из списка) или возвращает `null`.
EmailAddress? parseSingleAddress(String input) {
  final list = parseAddressList(input);
  return list.isEmpty ? null : list.first;
}

List<String> _splitAddressTokens(String input) {
  final tokens = <String>[];
  final buffer = StringBuffer();
  var inQuote = false;
  var escaped = false;
  var angleDepth = 0;
  var parenDepth = 0;
  for (final unit in input.codeUnits) {
    if (escaped) {
      buffer.writeCharCode(unit);
      escaped = false;
      continue;
    }
    if (unit == 0x5C && (inQuote || parenDepth > 0)) {
      buffer.writeCharCode(unit);
      escaped = true;
      continue;
    }
    if (unit == 0x22 && parenDepth == 0) {
      inQuote = !inQuote;
      buffer.writeCharCode(unit);
      continue;
    }
    if (!inQuote) {
      if (unit == 0x3C) angleDepth++;
      if (unit == 0x3E && angleDepth > 0) angleDepth--;
      if (unit == 0x28 && angleDepth == 0) parenDepth++;
      if (unit == 0x29 && parenDepth > 0) parenDepth--;
      if ((unit == 0x2C || unit == 0x3B) &&
          angleDepth == 0 &&
          parenDepth == 0) {
        tokens.add(buffer.toString());
        buffer.clear();
        continue;
      }
    }
    buffer.writeCharCode(unit);
  }
  tokens.add(buffer.toString());
  return tokens;
}

/// Разбирает один токен адреса. Групповой префикс `Группа:` отбрасывается.
EmailAddress? parseAddressToken(String token) {
  var text = token.trim();
  if (text.isEmpty) return null;

  // Группа: `Group Name: a@b` — имя группы не является адресом.
  final group = _stripGroupPrefix(text);
  text = group.trim();
  if (text.isEmpty) return null;

  // Комментарии `(Имя)` используем как запасное отображаемое имя.
  final comments = <String>[];
  final withoutComments = _stripComments(text, comments);
  text = withoutComments.trim();
  if (text.isEmpty) return null;

  String email;
  var name = '';
  final lt = text.lastIndexOf('<');
  final gt = text.lastIndexOf('>');
  if (lt >= 0 && gt > lt) {
    name = text.substring(0, lt).trim();
    email = text.substring(lt + 1, gt).trim();
  } else {
    email = text;
  }
  email = _unquote(email).trim();
  if (email.toLowerCase().startsWith('mailto:')) {
    email = email.substring(7).trim();
  }
  // Убираем угловые скобки-остатки и пробелы.
  email = email.replaceAll(RegExp(r'^[<\s]+|[>\s]+$'), '');
  if (email.isEmpty) return null;
  if (!email.contains('@')) {
    // Возможно, формат `Имя email@host` без угловых скобок.
    final match = RegExp(r'([^\s<>()",;]+@[^\s<>()",;]+)').firstMatch(email);
    if (match == null) {
      return null;
    }
    final found = match.group(1)!;
    final rest = email.replaceRange(match.start, match.end, '').trim();
    if (rest.isNotEmpty && name.isEmpty) name = rest;
    email = found;
  }
  if (name.isEmpty && comments.isNotEmpty) {
    name = comments.first;
  }
  name = _unquote(decodeEncodedWords(name.trim())).trim();
  name = name.replaceAll(RegExp(r'\s+'), ' ');
  return EmailAddress(name: name.isEmpty ? null : name, email: email);
}

String _stripGroupPrefix(String text) {
  var inQuote = false;
  var angleDepth = 0;
  for (var i = 0; i < text.length; i++) {
    final unit = text.codeUnitAt(i);
    if (unit == 0x22) {
      inQuote = !inQuote;
    } else if (unit == 0x5C && inQuote) {
      i++;
    } else if (!inQuote) {
      if (unit == 0x3C) angleDepth++;
      if (unit == 0x3E && angleDepth > 0) angleDepth--;
      if (unit == 0x3A && angleDepth == 0) {
        final prefix = text.substring(0, i);
        // Не считаем префиксом схему `mailto:`.
        if (prefix.trim().toLowerCase() != 'mailto') {
          return text.substring(i + 1);
        }
      }
    }
  }
  return text;
}

String _stripComments(String text, List<String> comments) {
  final out = StringBuffer();
  var depth = 0;
  final current = StringBuffer();
  var inQuote = false;
  var escaped = false;
  for (final unit in text.codeUnits) {
    if (escaped) {
      if (depth > 0) {
        current.writeCharCode(unit);
      } else {
        out.writeCharCode(unit);
      }
      escaped = false;
      continue;
    }
    if (unit == 0x5C && (depth > 0 || inQuote)) {
      if (depth > 0) {
        current.writeCharCode(unit);
      } else {
        out.writeCharCode(unit);
      }
      escaped = true;
      continue;
    }
    if (unit == 0x22 && depth == 0) {
      inQuote = !inQuote;
      out.writeCharCode(unit);
      continue;
    }
    if (!inQuote) {
      if (unit == 0x28) {
        if (depth > 0) current.writeCharCode(unit);
        depth++;
        continue;
      }
      if (unit == 0x29 && depth > 0) {
        depth--;
        if (depth == 0) {
          final comment = decodeEncodedWords(
            current.toString().replaceAll(RegExp(r'\s+'), ' ').trim(),
          );
          if (comment.isNotEmpty) comments.add(comment);
          current.clear();
        } else {
          current.writeCharCode(unit);
        }
        continue;
      }
    }
    if (depth > 0) {
      current.writeCharCode(unit);
    } else {
      out.writeCharCode(unit);
    }
  }
  return out.toString();
}

const Map<String, int> _monthNumbers = <String, int>{
  'jan': 1,
  'feb': 2,
  'mar': 3,
  'apr': 4,
  'may': 5,
  'jun': 6,
  'jul': 7,
  'aug': 8,
  'sep': 9,
  'oct': 10,
  'nov': 11,
  'dec': 12,
};

const Map<String, int> _zoneOffsets = <String, int>{
  'ut': 0,
  'utc': 0,
  'gmt': 0,
  'z': 0,
  'est': -300,
  'edt': -240,
  'cst': -360,
  'cdt': -300,
  'mst': -420,
  'mdt': -360,
  'pst': -480,
  'pdt': -420,
};

/// Разбирает дату письма RFC 5322 в UTC [DateTime].
///
/// Поддерживает `Mon, 27 Dec 2026 10:15:00 +0300`, зоны `GMT/UT/EST/…`,
/// отсутствие дня недели/секунд, комментарии `(MSK)`, двухзначный год.
/// Возвращает `null`, если строка не распознана.
DateTime? parseEmailDate(String? raw) {
  if (raw == null) return null;
  var text = raw.replaceAll(RegExp(r'\([^)]*\)'), ' ').trim();
  if (text.isEmpty) return null;
  // День недели `Mon,` в начале.
  text = text.replaceFirst(RegExp(r'^[A-Za-z]{3,9}\s*,\s*'), '');
  text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  final tokens = text.split(' ').where((t) => t.isNotEmpty).toList();
  if (tokens.length < 3) return null;
  var index = 0;
  // Токен дня может быть числом, а может сразу идти месяц (если день опущен).
  int? day;
  final firstAsInt = int.tryParse(tokens[0]);
  if (firstAsInt != null) {
    day = firstAsInt;
    index = 1;
  }
  if (index + 1 >= tokens.length) return null;
  final monthToken = tokens[index].toLowerCase();
  final monthKey = monthToken.length >= 3
      ? monthToken.substring(0, 3)
      : monthToken;
  final month = _monthNumbers[monthKey];
  if (month == null) return null;
  index++;
  final yearToken = tokens[index];
  var year = int.tryParse(yearToken);
  if (year == null) return null;
  if (year < 100) {
    year = year >= 50 ? 1900 + year : 2000 + year;
  } else if (year < 1000) {
    year += 1900;
  }
  index++;
  day ??= 1;
  if (day < 1 || day > 31 || month < 1 || month > 12) return null;
  if (year < 1900 || year > 9999) return null;

  var hour = 0;
  var minute = 0;
  var second = 0;
  if (index < tokens.length && tokens[index].contains(':')) {
    final timeParts = tokens[index].split(':');
    if (timeParts.length >= 2) {
      hour = int.tryParse(timeParts[0]) ?? 0;
      minute = int.tryParse(timeParts[1]) ?? 0;
      if (timeParts.length >= 3) {
        final secText = timeParts[2].replaceAll(RegExp(r'[^0-9]'), '');
        second = int.tryParse(secText) ?? 0;
      }
    }
    index++;
  }
  if (hour < 0 || hour > 23 || minute < 0 || minute > 59) return null;
  if (second < 0 || second > 60) return null;
  if (second == 60) second = 59;

  var offsetMinutes = 0;
  if (index < tokens.length) {
    final zone = tokens[index].trim();
    final numericZone = RegExp(r'^([+-])(\d{2}):?(\d{2})$').firstMatch(zone);
    if (numericZone != null) {
      final sign = numericZone.group(1) == '-' ? -1 : 1;
      final zh = int.tryParse(numericZone.group(2)!) ?? 0;
      final zm = int.tryParse(numericZone.group(3)!) ?? 0;
      offsetMinutes = sign * (zh * 60 + zm);
    } else {
      offsetMinutes = _zoneOffsets[zone.toLowerCase()] ?? 0;
    }
  }
  final base = DateTime.utc(year, month, day, hour, minute, second);
  return base.subtract(Duration(minutes: offsetMinutes));
}

/// Убирает обрамляющие `<` и `>` у идентификаторов Message-ID/Content-ID.
String stripAngleBrackets(String value) {
  var text = value.trim();
  if (text.startsWith('<')) text = text.substring(1);
  if (text.endsWith('>')) text = text.substring(0, text.length - 1);
  return text.trim();
}

/// Извлекает Message-ID из строки (первый токен в `<...>` или всё значение).
List<String> parseMessageIdList(String? raw) {
  if (raw == null) return const <String>[];
  final ids = RegExp(r'<([^<>]+)>')
      .allMatches(raw)
      .map((m) => m.group(0)!.trim())
      .toList(growable: false);
  if (ids.isNotEmpty) return ids;
  return raw
      .split(RegExp(r'\s+'))
      .where((s) => s.trim().isNotEmpty)
      .toList(growable: false);
}
