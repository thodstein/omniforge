import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../crypto/cms_inspector.dart';

/// Встроенная в PDF подпись (словарь `/Sig` с `/ByteRange` и `/Contents`).
class PdfEmbeddedSignature {
  const PdfEmbeddedSignature({
    required this.fieldName,
    required this.byteRange,
    required this.contents,
    required this.dictionaryOffset,
  });

  final String fieldName;
  final List<int> byteRange;
  final Uint8List contents;
  final int dictionaryOffset;

  /// Приблизительный размер подписи в байтах (без хвостовых нулей CMS).
  int get cmsLength {
    var end = contents.length;
    while (end > 0 && contents[end - 1] == 0) {
      end--;
    }
    return end;
  }
}

/// Результат проверки встроенной подписи PDF.
class PdfSignatureInspection {
  const PdfSignatureInspection({
    required this.signature,
    this.inspection,
    this.error,
  });

  final PdfEmbeddedSignature signature;
  final CmsInspectionResult? inspection;
  final String? error;

  bool get verified => inspection?.allValid ?? false;
}

/// Извлечение и проверка встроенных ЭП PDF (`/ByteRange` + `/Contents`).
///
/// Сканирует файл целиком как последовательность PDF-объектов (без фиксированных
/// окон вокруг `/ByteRange`), поддерживает hex- и литеральные `(…)`-строки
/// произвольной длины (с экранированием, октальными кодами и вложенными
/// скобками), несколько подписей и объекты из сжатых объектных потоков
/// (`/ObjStm`). Имена полей определяются по ссылкам `/V` из словарей виджетов
/// и полей формы.
abstract final class PdfSignatureExtractor {
  /// Находит все подписи в байтах PDF.
  static List<PdfEmbeddedSignature> extract(Uint8List pdfBytes) {
    final text = latin1.decode(pdfBytes, allowInvalid: true);
    final entries = _PdfFileScanner(text).scan();
    _expandObjectStreams(text, entries);

    final byNumber = <int, _PdfObjectEntry>{};
    for (final entry in entries) {
      final existing = byNumber[entry.number];
      if (existing == null || entry.isLaterThan(existing)) {
        byNumber[entry.number] = entry;
      }
    }

    final candidates = <_SignatureCandidate>[];
    void visit(Object? value, _PdfObjectEntry? entry) {
      if (value is _PdfDict) {
        if (value.entries.containsKey('ByteRange') &&
            value.entries.containsKey('Contents')) {
          candidates.add(_SignatureCandidate(dictionary: value, entry: entry));
        }
        for (final child in value.entries.values) {
          visit(child, entry);
        }
      } else if (value is List) {
        for (final child in value) {
          visit(child, entry);
        }
      }
    }

    for (final entry in entries) {
      visit(entry.value, entry);
    }
    if (entries.isEmpty) {
      // Фрагменты без полноценных объектов (`N G obj … endobj`) — например,
      // синтетические входы или усечённые файлы: ищем словари по всему тексту.
      _scanFragmentDictionaries(text, candidates);
    }

    final signatures = <PdfEmbeddedSignature>[];
    for (final candidate in candidates) {
      final dictionary = candidate.dictionary;
      final byteRange = _parseByteRange(
        _resolve(dictionary.entries['ByteRange'], byNumber),
      );
      if (byteRange == null) continue;
      final contentsValue = _resolve(dictionary.entries['Contents'], byNumber);
      if (contentsValue is! _PdfString || contentsValue.bytes.isEmpty) {
        continue;
      }
      final dictionaryOffset = candidate.offset;
      final fieldName = _resolveFieldName(
        dictionary,
        candidate.entry,
        byNumber,
        dictionaryOffset,
      );
      signatures.add(
        PdfEmbeddedSignature(
          fieldName: fieldName,
          byteRange: byteRange,
          contents: contentsValue.bytes,
          dictionaryOffset: dictionaryOffset,
        ),
      );
    }
    signatures.sort((a, b) => a.dictionaryOffset.compareTo(b.dictionaryOffset));
    if (signatures.length <= 1) return signatures;
    final unique = <PdfEmbeddedSignature>[];
    for (final item in signatures) {
      final duplicate = unique.any(
        (other) =>
            other.dictionaryOffset == item.dictionaryOffset ||
            (other.byteRange.length == item.byteRange.length &&
                _sameRange(other.byteRange, item.byteRange)),
      );
      if (!duplicate) unique.add(item);
    }
    return unique;
  }

  static bool _sameRange(List<int> a, List<int> b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static List<int>? _parseByteRange(Object? value) {
    if (value is! List) return null;
    final range = <int>[];
    for (final item in value) {
      if (item is int) {
        range.add(item);
      } else if (item is double &&
          item.isFinite &&
          item == item.roundToDouble()) {
        range.add(item.toInt());
      } else {
        return null;
      }
    }
    if (range.isEmpty || range.length.isOdd) return null;
    return range;
  }

  static Object? _resolve(
    Object? value,
    Map<int, _PdfObjectEntry> byNumber, [
    int depth = 0,
  ]) {
    if (value is _PdfRef && depth < 32) {
      final target = byNumber[value.number];
      if (target == null) return value;
      return _resolve(target.value, byNumber, depth + 1);
    }
    return value;
  }

  static String _resolveFieldName(
    _PdfDict dictionary,
    _PdfObjectEntry? entry,
    Map<int, _PdfObjectEntry> byNumber,
    int dictionaryOffset,
  ) {
    final direct = _decodeFieldName(dictionary.entries['T']);
    if (direct != null && direct.trim().isNotEmpty) return direct.trim();
    final signatureNumber = entry?.number;
    if (signatureNumber != null) {
      String? bestName;
      var bestScore = 1 << 62;
      for (final candidate in byNumber.values) {
        final value = candidate.value;
        if (value is! _PdfDict) continue;
        final reference = value.entries['V'];
        if (reference is! _PdfRef || reference.number != signatureNumber) {
          continue;
        }
        final name = _decodeFieldName(value.entries['T']);
        if (name == null || name.trim().isEmpty) continue;
        final distance = candidate.offset <= dictionaryOffset
            ? dictionaryOffset - candidate.offset
            : (1 << 50) + candidate.offset;
        if (distance < bestScore) {
          bestName = name.trim();
          bestScore = distance;
        }
      }
      if (bestName != null) return bestName;
    }
    return 'Signature';
  }

  static String? _decodeFieldName(Object? value) {
    if (value is _PdfString) return _decodePdfText(value.bytes);
    if (value is _PdfName) return value.value;
    return null;
  }

  static String _decodePdfText(List<int> bytes) {
    if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
      final units = <int>[];
      for (var i = 2; i + 1 < bytes.length; i += 2) {
        units.add((bytes[i] << 8) | bytes[i + 1]);
      }
      return String.fromCharCodes(units);
    }
    if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
      final units = <int>[];
      for (var i = 2; i + 1 < bytes.length; i += 2) {
        units.add(bytes[i] | (bytes[i + 1] << 8));
      }
      return String.fromCharCodes(units);
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      return utf8.decode(bytes.sublist(3), allowMalformed: true);
    }
    return latin1.decode(bytes, allowInvalid: true);
  }

  static void _scanFragmentDictionaries(
    String text,
    List<_SignatureCandidate> candidates,
  ) {
    var search = 0;
    while (search < text.length) {
      final index = text.indexOf('<<', search);
      if (index < 0) break;
      final parser = _PdfParser(text)..pos = index;
      try {
        final value = parser.parseValue();
        if (value is _PdfDict &&
            value.entries.containsKey('ByteRange') &&
            value.entries.containsKey('Contents')) {
          candidates.add(_SignatureCandidate(dictionary: value));
          search = parser.pos;
          continue;
        }
      } on _PdfParseException {
        // Пробуем следующий словарь.
      }
      search = index + 2;
    }
  }

  /// Разворачивает объектные потоки `/ObjStm` в отдельные записи объектов.
  static void _expandObjectStreams(String text, List<_PdfObjectEntry> entries) {
    final regular = List<_PdfObjectEntry>.of(entries);
    final byNumber = <int, _PdfObjectEntry>{};
    for (final entry in regular) {
      final existing = byNumber[entry.number];
      if (existing == null || entry.isLaterThan(existing)) {
        byNumber[entry.number] = entry;
      }
    }
    var order = entries.length;
    for (final entry in regular) {
      final value = entry.value;
      final rawStream = entry.streamData;
      if (value is! _PdfDict || rawStream == null) continue;
      final type = _resolve(value.entries['Type'], byNumber);
      if (type is! _PdfName || type.value != 'ObjStm') continue;
      final decoded = _decodeStreamBytes(value, rawStream, byNumber);
      if (decoded == null) continue;
      final count = _resolve(value.entries['N'], byNumber);
      final first = _resolve(value.entries['First'], byNumber);
      if (count is! int || first is! int || count <= 0 || first <= 0) {
        continue;
      }
      final decodedText = latin1.decode(decoded, allowInvalid: true);
      if (first > decodedText.length) continue;
      final header = decodedText.substring(0, first);
      final tokens = RegExp(r'\d+')
          .allMatches(header)
          .map((match) => int.tryParse(match.group(0)!))
          .toList(growable: false);
      if (tokens.length < count * 2) continue;
      for (var i = 0; i < count; i++) {
        final number = tokens[i * 2];
        final relativeOffset = tokens[i * 2 + 1];
        if (number == null || relativeOffset == null) continue;
        final start = first + relativeOffset;
        if (start < 0 || start >= decodedText.length) continue;
        final parser = _PdfParser(decodedText)..pos = start;
        try {
          final parsed = parser.parseValue();
          entries.add(
            _PdfObjectEntry(
              number: number,
              generation: 0,
              offset: entry.offset + i + 1,
              value: parsed,
              order: order++,
              fromObjectStream: true,
            ),
          );
        } on _PdfParseException {
          // Повреждённый объект внутри ObjStm пропускаем.
        }
      }
    }
  }

  static Uint8List? _decodeStreamBytes(
    _PdfDict dictionary,
    String rawStream,
    Map<int, _PdfObjectEntry> byNumber,
  ) {
    var bytes = Uint8List.fromList(<int>[
      for (final code in rawStream.codeUnits) code & 0xFF,
    ]);
    final filterRaw = _resolve(dictionary.entries['Filter'], byNumber);
    final filters = <String>[];
    if (filterRaw is _PdfName) {
      filters.add(filterRaw.value);
    } else if (filterRaw is List) {
      for (final item in filterRaw) {
        final resolved = _resolve(item, byNumber);
        if (resolved is _PdfName) filters.add(resolved.value);
      }
    }
    for (final filter in filters) {
      if (filter == 'FlateDecode' || filter == 'Fl') {
        try {
          bytes = Uint8List.fromList(ZLibDecoder().convert(bytes));
        } on Object {
          return null;
        }
      } else {
        return null;
      }
    }
    return bytes;
  }

  /// Проверяет все встроенные подписи файла.
  static Future<List<PdfSignatureInspection>> inspectFile(File file) async {
    final bytes = await file.readAsBytes();
    final signatures = extract(bytes);
    final results = <PdfSignatureInspection>[];
    for (final signature in signatures) {
      try {
        final inspection = CmsInspector.inspectDetachedRanges(
          fullFile: bytes,
          byteRanges: signature.byteRange,
          cmsContents: signature.contents,
        );
        results.add(
          PdfSignatureInspection(signature: signature, inspection: inspection),
        );
      } on FormatException catch (error) {
        results.add(
          PdfSignatureInspection(signature: signature, error: error.message),
        );
      }
    }
    return results;
  }
}

/// Сканирует файл целиком на объекты `N G obj … endobj` и потоки.
class _PdfFileScanner {
  _PdfFileScanner(this.data);

  final String data;

  List<_PdfObjectEntry> scan() {
    final entries = <_PdfObjectEntry>[];
    var search = 0;
    var order = 0;
    while (search < data.length) {
      final objectIndex = data.indexOf('obj', search);
      if (objectIndex < 0) break;
      final header = _parseObjectHeader(objectIndex);
      if (header == null) {
        search = objectIndex + 3;
        continue;
      }
      final parser = _PdfParser(data)..pos = objectIndex + 3;
      try {
        parser.skipWhitespaceAndComments();
        final value = parser.parseValue();
        var pos = parser.skipWhitespaceAndCommentsFrom(parser.pos);
        String? streamData;
        if (_matchKeywordAt(data, pos, 'stream')) {
          pos += 6;
          // После ключевого слова stream идёт CRLF или LF (иногда CR).
          if (pos < data.length && data.codeUnitAt(pos) == 0x0D) {
            pos++;
            if (pos < data.length && data.codeUnitAt(pos) == 0x0A) pos++;
          } else if (pos < data.length && data.codeUnitAt(pos) == 0x0A) {
            pos++;
          }
          int? declaredLength;
          if (value is _PdfDict) {
            final lengthValue = value.entries['Length'];
            if (lengthValue is int) {
              declaredLength = lengthValue;
            } else if (lengthValue is double &&
                lengthValue.isFinite &&
                lengthValue == lengthValue.roundToDouble()) {
              declaredLength = lengthValue.toInt();
            }
          }
          final streamStart = pos;
          int streamEnd;
          if (declaredLength != null &&
              declaredLength >= 0 &&
              streamStart + declaredLength <= data.length) {
            streamEnd = streamStart + declaredLength;
            final endStreamIndex = data.indexOf('endstream', streamEnd);
            pos = endStreamIndex < 0 ? data.length : endStreamIndex + 9;
          } else {
            final endStreamIndex = data.indexOf('endstream', streamStart);
            if (endStreamIndex < 0) {
              streamEnd = data.length;
              pos = data.length;
            } else {
              var length = endStreamIndex - streamStart;
              if (length > 0 &&
                  data.codeUnitAt(streamStart + length - 1) == 0x0A) {
                length--;
              }
              if (length > 0 &&
                  data.codeUnitAt(streamStart + length - 1) == 0x0D) {
                length--;
              }
              streamEnd = streamStart + length;
              pos = endStreamIndex + 9;
            }
          }
          streamData = data.substring(streamStart, streamEnd);
        }
        pos = parser.skipWhitespaceAndCommentsFrom(pos);
        if (_matchKeywordAt(data, pos, 'endobj')) pos += 6;
        entries.add(
          _PdfObjectEntry(
            number: header.number,
            generation: header.generation,
            offset: header.offset,
            value: value,
            streamData: streamData,
            order: order++,
          ),
        );
        search = pos > objectIndex + 3 ? pos : objectIndex + 3;
      } on _PdfParseException {
        search = objectIndex + 3;
      }
    }
    return entries;
  }

  _ObjectHeader? _parseObjectHeader(int objectIndex) {
    var index = objectIndex - 1;
    if (index < 0 || !_isWhitespace(data.codeUnitAt(index))) return null;
    while (index >= 0 && _isWhitespace(data.codeUnitAt(index))) {
      index--;
    }
    final generationEnd = index + 1;
    while (index >= 0 && _isDigit(data.codeUnitAt(index))) {
      index--;
    }
    if (index + 1 >= generationEnd) return null;
    final generation = int.tryParse(data.substring(index + 1, generationEnd));
    if (generation == null) return null;
    if (index < 0 || !_isWhitespace(data.codeUnitAt(index))) return null;
    while (index >= 0 && _isWhitespace(data.codeUnitAt(index))) {
      index--;
    }
    final numberEnd = index + 1;
    while (index >= 0 && _isDigit(data.codeUnitAt(index))) {
      index--;
    }
    if (index + 1 >= numberEnd) return null;
    final numberStart = index + 1;
    final number = int.tryParse(data.substring(numberStart, numberEnd));
    if (number == null) return null;
    if (index >= 0 && _isRegularChar(data.codeUnitAt(index))) return null;
    final after = objectIndex + 3;
    if (after < data.length && _isRegularChar(data.codeUnitAt(after))) {
      return null;
    }
    return _ObjectHeader(number, generation, numberStart);
  }
}

class _ObjectHeader {
  const _ObjectHeader(this.number, this.generation, this.offset);

  final int number;
  final int generation;
  final int offset;
}

class _PdfObjectEntry {
  _PdfObjectEntry({
    required this.number,
    required this.generation,
    required this.offset,
    required this.value,
    this.streamData,
    this.order = 0,
    this.fromObjectStream = false,
  });

  final int number;
  final int generation;
  final int offset;
  final Object? value;
  final String? streamData;
  final int order;
  final bool fromObjectStream;

  bool isLaterThan(_PdfObjectEntry other) {
    if (offset != other.offset) return offset > other.offset;
    return order > other.order;
  }
}

class _SignatureCandidate {
  const _SignatureCandidate({required this.dictionary, this.entry});

  final _PdfDict dictionary;
  final _PdfObjectEntry? entry;

  int get offset {
    if (entry != null && entry!.fromObjectStream) return entry!.offset;
    return dictionary.offset;
  }
}

class _PdfParseException implements Exception {
  const _PdfParseException();
}

class _PdfRef {
  const _PdfRef(this.number, this.generation);

  final int number;
  final int generation;
}

class _PdfName {
  const _PdfName(this.value);

  final String value;
}

class _PdfString {
  const _PdfString(this.bytes, {required this.isHex});

  final Uint8List bytes;
  final bool isHex;
}

class _PdfDict {
  _PdfDict(this.entries, this.offset);

  final Map<String, Object?> entries;
  final int offset;
}

class _PdfInvalid {
  const _PdfInvalid();
}

class _PdfParser {
  _PdfParser(this.data);

  final String data;
  int pos = 0;
  int _depth = 0;

  int get length => data.length;

  static const int _openParen = 0x28;
  static const int _closeParen = 0x29;
  static const int _slash = 0x2F;
  static const int _backslash = 0x5C;
  static const int _lessThan = 0x3C;
  static const int _greaterThan = 0x3E;

  void skipWhitespaceAndComments() {
    pos = skipWhitespaceAndCommentsFrom(pos);
  }

  int skipWhitespaceAndCommentsFrom(int start) {
    var index = start;
    while (index < data.length) {
      final code = data.codeUnitAt(index);
      if (_isWhitespace(code)) {
        index++;
        continue;
      }
      if (code == 0x25) {
        // Комментарий до конца строки.
        while (index < data.length &&
            data.codeUnitAt(index) != 0x0A &&
            data.codeUnitAt(index) != 0x0D) {
          index++;
        }
        continue;
      }
      break;
    }
    return index;
  }

  Object? parseValue() {
    skipWhitespaceAndComments();
    if (pos >= data.length) throw const _PdfParseException();
    if (_depth > 64) throw const _PdfParseException();
    final code = data.codeUnitAt(pos);
    if (code == _lessThan) {
      if (pos + 1 < data.length && data.codeUnitAt(pos + 1) == _lessThan) {
        return _parseDictionary();
      }
      final hex = _parseHexString();
      return hex ?? const _PdfInvalid();
    }
    if (code == 0x5B) return _parseArray();
    if (code == _openParen) return _parseLiteralString();
    if (code == _slash) return _parseName();
    if (code == 0x2B || code == 0x2D || code == 0x2E || _isDigit(code)) {
      return _parseNumberOrReference();
    }
    if (_isRegularChar(code)) {
      final keyword = _readRegularToken();
      if (keyword == 'true') return true;
      if (keyword == 'false') return false;
      if (keyword == 'null') return null;
      return _PdfInvalid();
    }
    throw const _PdfParseException();
  }

  _PdfDict _parseDictionary() {
    final start = pos;
    pos += 2;
    _depth++;
    try {
      final entries = <String, Object?>{};
      while (true) {
        skipWhitespaceAndComments();
        if (pos >= data.length) throw const _PdfParseException();
        if (pos + 1 < data.length &&
            data.codeUnitAt(pos) == _greaterThan &&
            data.codeUnitAt(pos + 1) == _greaterThan) {
          pos += 2;
          return _PdfDict(entries, start);
        }
        String name;
        if (data.codeUnitAt(pos) == _slash) {
          name = _parseName().value;
        } else if (_isRegularChar(data.codeUnitAt(pos))) {
          // Повреждённый словарь (потерян ведущий `/` у ключа, например при
          // правке подписанного файла): читаем ключ как обычный токен, чтобы
          // всё же извлечь подпись и показать, что она недействительна.
          name = _readRegularToken();
        } else {
          throw const _PdfParseException();
        }
        skipWhitespaceAndComments();
        if (pos >= data.length) throw const _PdfParseException();
        // Ключ без значения (например, обрезанный словарь) — ошибка.
        entries[name] = parseValue();
      }
    } finally {
      _depth--;
    }
  }

  List<Object?> _parseArray() {
    pos++;
    _depth++;
    try {
      final values = <Object?>[];
      while (true) {
        skipWhitespaceAndComments();
        if (pos >= data.length) throw const _PdfParseException();
        if (data.codeUnitAt(pos) == 0x5D) {
          pos++;
          return values;
        }
        values.add(parseValue());
      }
    } finally {
      _depth--;
    }
  }

  _PdfString _parseLiteralString() {
    pos++;
    final bytes = <int>[];
    var depth = 1;
    while (pos < data.length) {
      final code = data.codeUnitAt(pos++);
      if (code == _backslash) {
        if (pos >= data.length) break;
        final next = data.codeUnitAt(pos++);
        switch (next) {
          case 0x6E:
            bytes.add(0x0A);
          case 0x72:
            bytes.add(0x0D);
          case 0x74:
            bytes.add(0x09);
          case 0x62:
            bytes.add(0x08);
          case 0x66:
            bytes.add(0x0C);
          case _openParen:
            bytes.add(_openParen);
          case _closeParen:
            bytes.add(_closeParen);
          case _backslash:
            bytes.add(_backslash);
          case 0x0D:
            if (pos < data.length && data.codeUnitAt(pos) == 0x0A) pos++;
          case 0x0A:
            break;
          default:
            if (next >= 0x30 && next <= 0x37) {
              var value = next - 0x30;
              for (var i = 0; i < 2 && pos < data.length; i++) {
                final digit = data.codeUnitAt(pos);
                if (digit >= 0x30 && digit <= 0x37) {
                  value = value * 8 + (digit - 0x30);
                  pos++;
                } else {
                  break;
                }
              }
              bytes.add(value & 0xFF);
            } else {
              bytes.add(next & 0xFF);
            }
        }
        continue;
      }
      if (code == _openParen) {
        depth++;
        bytes.add(_openParen);
        continue;
      }
      if (code == _closeParen) {
        depth--;
        if (depth == 0) {
          return _PdfString(Uint8List.fromList(bytes), isHex: false);
        }
        bytes.add(_closeParen);
        continue;
      }
      bytes.add(code & 0xFF);
    }
    throw const _PdfParseException();
  }

  _PdfString? _parseHexString() {
    pos++;
    final digits = <int>[];
    var invalid = false;
    while (pos < data.length) {
      final code = data.codeUnitAt(pos++);
      if (code == _greaterThan) {
        if (invalid) return null;
        final bytes = <int>[];
        for (var i = 0; i < digits.length; i += 2) {
          final high = digits[i];
          final low = i + 1 < digits.length ? digits[i + 1] : 0;
          bytes.add((high << 4) | low);
        }
        return _PdfString(Uint8List.fromList(bytes), isHex: true);
      }
      if (_isWhitespace(code)) continue;
      final value = _hexValue(code);
      if (value < 0) {
        invalid = true;
      } else {
        digits.add(value);
      }
    }
    return null;
  }

  _PdfName _parseName() {
    pos++;
    final buffer = StringBuffer();
    while (pos < data.length) {
      final code = data.codeUnitAt(pos);
      if (_isWhitespace(code) || _isDelimiter(code)) break;
      if (code == 0x23 && pos + 2 < data.length) {
        final high = _hexValue(data.codeUnitAt(pos + 1));
        final low = _hexValue(data.codeUnitAt(pos + 2));
        if (high >= 0 && low >= 0) {
          buffer.writeCharCode((high << 4) | low);
          pos += 3;
          continue;
        }
      }
      buffer.writeCharCode(code);
      pos++;
    }
    return _PdfName(buffer.toString());
  }

  Object _parseNumberOrReference() {
    final start = pos;
    var code = data.codeUnitAt(pos);
    if (code == 0x2B || code == 0x2D) pos++;
    var hasDigit = false;
    var hasDot = false;
    while (pos < data.length) {
      code = data.codeUnitAt(pos);
      if (_isDigit(code)) {
        hasDigit = true;
        pos++;
      } else if (code == 0x2E && !hasDot) {
        hasDot = true;
        pos++;
      } else {
        break;
      }
    }
    if (!hasDigit) throw const _PdfParseException();
    final token = data.substring(start, pos);
    if (hasDot) {
      final parsed = double.tryParse(token);
      if (parsed == null) throw const _PdfParseException();
      return parsed;
    }
    final integer = int.tryParse(token);
    if (integer == null) {
      final parsed = double.tryParse(token);
      if (parsed == null) throw const _PdfParseException();
      return parsed;
    }
    if (integer < 0) return integer;
    final saved = pos;
    skipWhitespaceAndComments();
    final generationStart = pos;
    while (pos < data.length && _isDigit(data.codeUnitAt(pos))) {
      pos++;
    }
    if (pos > generationStart) {
      final generationToken = data.substring(generationStart, pos);
      skipWhitespaceAndComments();
      if (pos < data.length && data.codeUnitAt(pos) == 0x52) {
        final after = pos + 1;
        if (after >= data.length || !_isRegularChar(data.codeUnitAt(after))) {
          final generation = int.tryParse(generationToken);
          if (generation != null) {
            pos = after;
            return _PdfRef(integer, generation);
          }
        }
      }
    }
    pos = saved;
    return integer;
  }

  String _readRegularToken() {
    final start = pos;
    while (pos < data.length && _isRegularChar(data.codeUnitAt(pos))) {
      pos++;
    }
    return data.substring(start, pos);
  }
}

bool _matchKeywordAt(String data, int pos, String keyword) {
  if (pos < 0 || pos + keyword.length > data.length) return false;
  if (data.substring(pos, pos + keyword.length) != keyword) return false;
  final after = pos + keyword.length;
  if (after < data.length && _isRegularChar(data.codeUnitAt(after))) {
    return false;
  }
  return true;
}

bool _isWhitespace(int code) =>
    code == 0x00 ||
    code == 0x09 ||
    code == 0x0A ||
    code == 0x0C ||
    code == 0x0D ||
    code == 0x20;

bool _isDelimiter(int code) =>
    code == 0x28 ||
    code == 0x29 ||
    code == 0x3C ||
    code == 0x3E ||
    code == 0x5B ||
    code == 0x5D ||
    code == 0x7B ||
    code == 0x7D ||
    code == 0x2F ||
    code == 0x25;

bool _isDigit(int code) => code >= 0x30 && code <= 0x39;

bool _isRegularChar(int code) => !_isWhitespace(code) && !_isDelimiter(code);

int _hexValue(int code) {
  if (code >= 0x30 && code <= 0x39) return code - 0x30;
  if (code >= 0x41 && code <= 0x46) return code - 0x41 + 10;
  if (code >= 0x61 && code <= 0x66) return code - 0x61 + 10;
  return -1;
}
