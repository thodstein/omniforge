import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:xml/xml.dart';

/// Итог структурной проверки PDF/A (XMP-идентификатор, OutputIntent, ICC,
/// запрет шифрования и невстроенных шрифтов).
class PdfAValidationReport {
  const PdfAValidationReport({
    required this.valid,
    required this.part,
    required this.conformance,
    required this.hasXmpMarker,
    required this.hasOutputIntent,
    required this.hasIccProfile,
    required this.encrypted,
    required this.issues,
    this.warnings = const <String>[],
  });

  final bool valid;
  final int? part;
  final String? conformance;
  final bool hasXmpMarker;
  final bool hasOutputIntent;
  final bool hasIccProfile;
  final bool encrypted;
  final List<String> issues;

  /// Предупреждения, не влияющие на [valid] (например, структурная проверка
  /// не является сертификацией ISO 19005).
  final List<String> warnings;

  /// Проверка всегда структурная и не заменяет сертификацию PDF/A.
  bool get structuralOnly => true;

  String get versionLabel => part == null
      ? 'PDF/A не определён'
      : 'PDF/A-${part == 1 ? '' : part}${conformance ?? ''}';
}

/// Структурный валидатор PDF/A (без сертификации veraPDF/ISO 19005):
/// проверяет XMP-поток метаданных (XML, `pdfaid:part`/`pdfaid:conformance`),
/// OutputIntent `GTS_PDFA1` в каталоге документа, наличие ICC-профиля
/// `/DestOutputProfile`, отсутствие шифрования и невстроенных шрифтов.
///
/// Маркеры ищутся в разобранной структуре PDF (каталог, словари OutputIntent,
/// поток `/Metadata`), а не поиском подстрок по всему файлу — строки в
/// потоках содержимого страниц не дают ложных срабатываний.
abstract final class PdfAValidator {
  /// Предупреждение о структурном характере проверки.
  static const String structuralOnlyWarning =
      'Структурная проверка (XMP-маркер, OutputIntent, ICC, шрифты) не '
      'заменяет сертификацию соответствия ISO 19005 (PDF/A).';

  static const String _pdfaNs = 'http://www.aiim.org/pdfa/ns/id/';

  static final RegExp _partPattern = RegExp(r'^[123]$');
  static final RegExp _confPattern = RegExp(r'^[aAbBuU]$');

  static PdfAValidationReport analyze(
    Uint8List bytes, {
    bool encrypted = false,
    Iterable<String>? nonEmbeddedFonts,
    Iterable<String>? knownIssue,
  }) {
    final structure = _PdfAStructureParser.parse(bytes);
    final issues = <String>[];
    if (structure.xmpParseError) {
      issues.add('XMP-метаданные не удалось разобрать как XML.');
    }
    final part = structure.part;
    final conformance = structure.conformance;
    if (encrypted) {
      issues.add('PDF зашифрован — PDF/A не допускает шифрование.');
    }
    if (part == null) {
      issues.add('В XMP-метаданных отсутствует pdfaid:part.');
    }
    if (conformance == null) {
      issues.add('В XMP-метаданных отсутствует pdfaid:conformance.');
    }
    if (!structure.hasOutputIntent) {
      issues.add('Не найден OutputIntent с подтипом GTS_PDFA1.');
    }
    if (!structure.hasIccProfile) {
      issues.add('Не найден встроенный ICC-профиль DestOutputProfile.');
    }
    final nonEmbedded =
        nonEmbeddedFonts?.toList(growable: false) ?? const <String>[];
    if (nonEmbedded.isNotEmpty) {
      issues.add('Шрифты без встраивания: ${nonEmbedded.join(', ')}.');
    }
    if (knownIssue != null) issues.addAll(knownIssue);
    final hasXmpMarkers = part != null && conformance != null;
    return PdfAValidationReport(
      valid: issues.isEmpty,
      part: part,
      conformance: conformance,
      hasXmpMarker: hasXmpMarkers,
      hasOutputIntent: structure.hasOutputIntent,
      hasIccProfile: structure.hasIccProfile,
      encrypted: encrypted,
      issues: List<String>.unmodifiable(issues),
      warnings: const <String>[structuralOnlyWarning],
    );
  }

  static PdfAValidationReport analyzeText(
    String utf8OrLatin1Text, {
    bool encrypted = false,
    Iterable<String>? nonEmbeddedFonts,
    Iterable<String>? knownIssue,
  }) => analyze(
    Uint8List.fromList(utf8.encode(utf8OrLatin1Text)),
    encrypted: encrypted,
    nonEmbeddedFonts: nonEmbeddedFonts,
    knownIssue: knownIssue,
  );
}

class _PdfAStructure {
  const _PdfAStructure({
    this.part,
    this.conformance,
    required this.hasOutputIntent,
    required this.hasIccProfile,
    this.xmpParseError = false,
  });

  final int? part;
  final String? conformance;
  final bool hasOutputIntent;
  final bool hasIccProfile;
  final bool xmpParseError;
}

abstract final class _PdfAStructureParser {
  static _PdfAStructure parse(Uint8List bytes) {
    final text = latin1.decode(bytes, allowInvalid: true);
    final entries = _PdfAScanner(text).scan();
    if (entries.isEmpty) return _parseFragment(text);
    _expandObjectStreams(text, entries);
    final byNumber = <int, _PdfAEntry>{};
    for (final entry in entries) {
      final existing = byNumber[entry.number];
      if (existing == null || entry.isLaterThan(existing)) {
        byNumber[entry.number] = entry;
      }
    }

    Object? resolve(Object? value, [int depth = 0]) {
      if (value is _PdfARef && depth < 32) {
        final target = byNumber[value.number];
        if (target == null) return value;
        return resolve(target.value, depth + 1);
      }
      return value;
    }

    _PdfAEntry? entryOf(Object? value) {
      if (value is _PdfARef) return byNumber[value.number];
      return null;
    }

    _PdfADict? catalog;
    final trailer = _findTrailer(text);
    if (trailer != null) {
      final root = resolve(trailer.entries['Root']);
      if (root is _PdfADict) catalog = root;
    }
    if (catalog == null) {
      for (final entry in entries) {
        final type = resolve(
          entry.value is _PdfADict
              ? (entry.value as _PdfADict).entries['Type']
              : null,
        );
        if (type is _PdfAName &&
            type.value == 'XRef' &&
            entry.value is _PdfADict) {
          final root = resolve((entry.value as _PdfADict).entries['Root']);
          if (root is _PdfADict) {
            catalog = root;
            break;
          }
        }
      }
    }
    if (catalog == null) {
      for (final entry in entries) {
        final value = entry.value;
        if (value is! _PdfADict) continue;
        final type = resolve(value.entries['Type']);
        if (type is _PdfAName && type.value == 'Catalog') {
          if (catalog == null || entry.offset > 0) catalog = value;
        }
      }
    }

    // XMP-метаданные: поток /Metadata из каталога либо объект /Type /Metadata.
    _PdfAEntry? metadataEntry;
    if (catalog != null) {
      metadataEntry = entryOf(catalog.entries['Metadata']);
      if (metadataEntry == null && catalog.entries['Metadata'] is _PdfADict) {
        // Встроенный словарь без ссылки не может содержать поток.
        metadataEntry = null;
      }
    }
    if (metadataEntry == null || metadataEntry.streamData == null) {
      metadataEntry = null;
      for (final entry in entries) {
        if (entry.streamData == null) continue;
        final value = entry.value;
        if (value is! _PdfADict) continue;
        final type = resolve(value.entries['Type']);
        if (type is _PdfAName && type.value == 'Metadata') {
          metadataEntry = entry;
          break;
        }
      }
    }
    int? part;
    String? conformance;
    var xmpParseError = false;
    if (metadataEntry != null && metadataEntry.streamData != null) {
      final value = metadataEntry.value;
      if (value is _PdfADict) {
        final decoded = _decodeStream(
          value,
          metadataEntry.streamData!,
          resolve,
        );
        if (decoded == null) {
          xmpParseError = true;
        } else {
          final xmlText = _decodeXmlBytes(decoded);
          try {
            final document = XmlDocument.parse(xmlText);
            final markers = _extractPdfaMarkers(document);
            part = markers.$1;
            conformance = markers.$2;
          } on XmlException {
            xmpParseError = true;
          }
        }
      }
    }

    var hasOutputIntent = false;
    var hasIccProfile = false;
    if (catalog != null) {
      final intents = resolve(catalog.entries['OutputIntents']);
      if (intents is List) {
        for (final raw in intents) {
          final item = resolve(raw);
          if (item is! _PdfADict) continue;
          final subtype = resolve(item.entries['S']);
          if (subtype is! _PdfAName || subtype.value != 'GTS_PDFA1') continue;
          hasOutputIntent = true;
          final profile = resolve(item.entries['DestOutputProfile']);
          if (profile is _PdfADict) hasIccProfile = true;
        }
      }
    }
    return _PdfAStructure(
      part: part,
      conformance: conformance,
      hasOutputIntent: hasOutputIntent,
      hasIccProfile: hasIccProfile,
      xmpParseError: xmpParseError,
    );
  }

  /// Совместимый разбор фрагментов без объектов PDF (`analyzeText`, простые
  /// синтетические входы): XMP-пакет и массив `/OutputIntents` ищем в тексте,
  /// но только вне потоков страниц (в объектном режиме туда не попадаем).
  static _PdfAStructure _parseFragment(String text) {
    int? part;
    String? conformance;
    var xmpParseError = false;
    final xmpStart = text.indexOf('<x:xmpmeta');
    if (xmpStart >= 0) {
      final xmpEnd = text.indexOf('</x:xmpmeta>', xmpStart);
      if (xmpEnd > xmpStart) {
        final xml = text.substring(xmpStart, xmpEnd + '</x:xmpmeta>'.length);
        try {
          final document = XmlDocument.parse(xml);
          final markers = _extractPdfaMarkers(document);
          part = markers.$1;
          conformance = markers.$2;
        } on XmlException {
          xmpParseError = true;
        }
      } else {
        xmpParseError = true;
      }
    }
    var hasOutputIntent = false;
    var hasIccProfile = false;
    for (final match in RegExp(r'/OutputIntents\s*\[').allMatches(text)) {
      final start = match.end - 1;
      var depth = 0;
      var end = -1;
      for (var i = start; i < text.length; i++) {
        final code = text.codeUnitAt(i);
        if (code == 0x5B) depth++;
        if (code == 0x5D) {
          depth--;
          if (depth == 0) {
            end = i;
            break;
          }
        }
      }
      if (end < 0) continue;
      final array = text.substring(start, end + 1);
      for (final intent in _splitTopLevelDicts(array)) {
        if (RegExp(r'/S\s*/GTS_PDFA1\b').hasMatch(intent)) {
          hasOutputIntent = true;
          if (RegExp(r'/DestOutputProfile\b').hasMatch(intent)) {
            hasIccProfile = true;
          }
        }
      }
    }
    return _PdfAStructure(
      part: part,
      conformance: conformance,
      hasOutputIntent: hasOutputIntent,
      hasIccProfile: hasIccProfile,
      xmpParseError: xmpParseError,
    );
  }

  /// Делит содержимое массива OutputIntents на элементы верхнего уровня,
  /// чтобы `/S /GTS_PDFA1` и `/DestOutputProfile` относились к одному словарю.
  static List<String> _splitTopLevelDicts(String array) {
    final content = array.substring(1, array.length - 1);
    if (!content.contains('<<')) {
      // Фрагмент без словарей (синтетический вход): проверяем массив целиком.
      return <String>[content];
    }
    final result = <String>[];
    final buffer = StringBuffer();
    var depth = 0;
    var inString = false;
    for (var i = 0; i < content.length; i++) {
      final ch = content[i];
      if (inString) {
        if (depth > 0) buffer.write(ch);
        if (ch == r'\' && i + 1 < content.length) {
          if (depth > 0) buffer.write(content[++i]);
        } else if (ch == ')') {
          inString = false;
        }
        continue;
      }
      if (ch == '(') {
        inString = true;
        if (depth > 0) buffer.write(ch);
        continue;
      }
      if (ch == '<' && i + 1 < content.length && content[i + 1] == '<') {
        depth++;
        if (depth == 1) buffer.clear();
        buffer.write('<<');
        i++;
        continue;
      }
      if (ch == '>' && i + 1 < content.length && content[i + 1] == '>') {
        depth--;
        buffer.write('>>');
        i++;
        if (depth <= 0) {
          result.add(buffer.toString());
          buffer.clear();
          depth = 0;
        }
        continue;
      }
      if (depth > 0) buffer.write(ch);
    }
    if (buffer.toString().trim().isNotEmpty) result.add(buffer.toString());
    return result;
  }

  static (int?, String?) _extractPdfaMarkers(XmlDocument document) {
    String? rawPart;
    String? rawConformance;
    for (final element in document.descendants.whereType<XmlElement>()) {
      if (element.name.namespaceUri == PdfAValidator._pdfaNs) {
        final text = element.innerText.trim();
        if (element.name.local == 'part' &&
            rawPart == null &&
            text.isNotEmpty) {
          rawPart = text;
        }
        if (element.name.local == 'conformance' &&
            rawConformance == null &&
            text.isNotEmpty) {
          rawConformance = text;
        }
      }
      for (final attribute in element.attributes) {
        if (attribute.name.namespaceUri != PdfAValidator._pdfaNs) continue;
        final value = attribute.value.trim();
        if (attribute.name.local == 'part' &&
            rawPart == null &&
            value.isNotEmpty) {
          rawPart = value;
        }
        if (attribute.name.local == 'conformance' &&
            rawConformance == null &&
            value.isNotEmpty) {
          rawConformance = value;
        }
      }
    }
    final part = rawPart != null && PdfAValidator._partPattern.hasMatch(rawPart)
        ? int.tryParse(rawPart)
        : null;
    final conformance =
        rawConformance != null &&
            PdfAValidator._confPattern.hasMatch(rawConformance)
        ? rawConformance.toLowerCase()
        : null;
    return (part, conformance);
  }

  static _PdfADict? _findTrailer(String text) {
    var search = 0;
    _PdfADict? last;
    while (true) {
      final index = text.indexOf('trailer', search);
      if (index < 0) break;
      final parser = _PdfAParser(text)..pos = index + 'trailer'.length;
      try {
        final value = parser.parseValue();
        if (value is _PdfADict) last = value;
      } on _PdfAParseException {
        // Пробуем следующее вхождение.
      }
      search = index + 'trailer'.length;
    }
    return last;
  }

  static String _decodeXmlBytes(Uint8List bytes) {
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
    return utf8.decode(bytes, allowMalformed: true);
  }

  static void _expandObjectStreams(String text, List<_PdfAEntry> entries) {
    final regular = List<_PdfAEntry>.of(entries);
    final byNumber = <int, _PdfAEntry>{};
    for (final entry in regular) {
      final existing = byNumber[entry.number];
      if (existing == null || entry.isLaterThan(existing)) {
        byNumber[entry.number] = entry;
      }
    }
    Object? resolve(Object? value, [int depth = 0]) {
      if (value is _PdfARef && depth < 32) {
        final target = byNumber[value.number];
        if (target == null) return value;
        return resolve(target.value, depth + 1);
      }
      return value;
    }

    var order = entries.length;
    for (final entry in regular) {
      final value = entry.value;
      final rawStream = entry.streamData;
      if (value is! _PdfADict || rawStream == null) continue;
      final type = resolve(value.entries['Type']);
      if (type is! _PdfAName || type.value != 'ObjStm') continue;
      final decoded = _decodeStream(value, rawStream, resolve);
      if (decoded == null) continue;
      final count = resolve(value.entries['N']);
      final first = resolve(value.entries['First']);
      if (count is! int || first is! int || count <= 0 || first <= 0) {
        continue;
      }
      final decodedText = latin1.decode(decoded, allowInvalid: true);
      if (first > decodedText.length) continue;
      final tokens = RegExp(r'\d+')
          .allMatches(decodedText.substring(0, first))
          .map((match) => int.tryParse(match.group(0)!))
          .toList(growable: false);
      if (tokens.length < count * 2) continue;
      for (var i = 0; i < count; i++) {
        final number = tokens[i * 2];
        final relativeOffset = tokens[i * 2 + 1];
        if (number == null || relativeOffset == null) continue;
        final start = first + relativeOffset;
        if (start < 0 || start >= decodedText.length) continue;
        final parser = _PdfAParser(decodedText)..pos = start;
        try {
          final parsed = parser.parseValue();
          entries.add(
            _PdfAEntry(
              number: number,
              generation: 0,
              offset: entry.offset + i + 1,
              value: parsed,
              order: order++,
            ),
          );
        } on _PdfAParseException {
          // Повреждённый объект внутри ObjStm пропускаем.
        }
      }
    }
  }

  static Uint8List? _decodeStream(
    _PdfADict dictionary,
    String rawStream,
    Object? Function(Object?) resolve,
  ) {
    var bytes = Uint8List.fromList(<int>[
      for (final code in rawStream.codeUnits) code & 0xFF,
    ]);
    final filterRaw = resolve(dictionary.entries['Filter']);
    final filters = <String>[];
    if (filterRaw is _PdfAName) {
      filters.add(filterRaw.value);
    } else if (filterRaw is List) {
      for (final item in filterRaw) {
        final resolved = resolve(item);
        if (resolved is _PdfAName) filters.add(resolved.value);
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
}

class _PdfAEntry {
  _PdfAEntry({
    required this.number,
    required this.generation,
    required this.offset,
    required this.value,
    this.streamData,
    this.order = 0,
  });

  final int number;
  final int generation;
  final int offset;
  final Object? value;
  final String? streamData;
  final int order;

  bool isLaterThan(_PdfAEntry other) {
    if (offset != other.offset) return offset > other.offset;
    return order > other.order;
  }
}

class _PdfAScanner {
  _PdfAScanner(this.data);

  final String data;

  List<_PdfAEntry> scan() {
    final entries = <_PdfAEntry>[];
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
      final parser = _PdfAParser(data)..pos = objectIndex + 3;
      try {
        parser.skipWhitespaceAndComments();
        final value = parser.parseValue();
        var pos = parser.skipWhitespaceAndCommentsFrom(parser.pos);
        String? streamData;
        if (_matchKeywordAt(data, pos, 'stream')) {
          pos += 6;
          if (pos < data.length && data.codeUnitAt(pos) == 0x0D) {
            pos++;
            if (pos < data.length && data.codeUnitAt(pos) == 0x0A) pos++;
          } else if (pos < data.length && data.codeUnitAt(pos) == 0x0A) {
            pos++;
          }
          int? declaredLength;
          if (value is _PdfADict) {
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
          _PdfAEntry(
            number: header.number,
            generation: header.generation,
            offset: header.offset,
            value: value,
            streamData: streamData,
            order: order++,
          ),
        );
        search = pos > objectIndex + 3 ? pos : objectIndex + 3;
      } on _PdfAParseException {
        search = objectIndex + 3;
      }
    }
    return entries;
  }

  _PdfAObjectHeader? _parseObjectHeader(int objectIndex) {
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
    return _PdfAObjectHeader(number, generation, numberStart);
  }
}

class _PdfAObjectHeader {
  const _PdfAObjectHeader(this.number, this.generation, this.offset);

  final int number;
  final int generation;
  final int offset;
}

class _PdfAParseException implements Exception {
  const _PdfAParseException();
}

class _PdfARef {
  const _PdfARef(this.number, this.generation);

  final int number;
  final int generation;
}

class _PdfAName {
  const _PdfAName(this.value);

  final String value;
}

class _PdfAString {
  const _PdfAString(this.bytes);

  final Uint8List bytes;
}

class _PdfADict {
  _PdfADict(this.entries, this.offset);

  final Map<String, Object?> entries;
  final int offset;
}

class _PdfAInvalid {
  const _PdfAInvalid();
}

class _PdfAParser {
  _PdfAParser(this.data);

  final String data;
  int pos = 0;
  int _depth = 0;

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
    if (pos >= data.length) throw const _PdfAParseException();
    if (_depth > 64) throw const _PdfAParseException();
    final code = data.codeUnitAt(pos);
    if (code == 0x3C) {
      if (pos + 1 < data.length && data.codeUnitAt(pos + 1) == 0x3C) {
        return _parseDictionary();
      }
      final hex = _parseHexString();
      return hex ?? const _PdfAInvalid();
    }
    if (code == 0x5B) return _parseArray();
    if (code == 0x28) return _parseLiteralString();
    if (code == 0x2F) return _parseName();
    if (code == 0x2B || code == 0x2D || code == 0x2E || _isDigit(code)) {
      return _parseNumberOrReference();
    }
    if (_isRegularChar(code)) {
      final keyword = _readRegularToken();
      if (keyword == 'true') return true;
      if (keyword == 'false') return false;
      if (keyword == 'null') return null;
      return _PdfAInvalid();
    }
    throw const _PdfAParseException();
  }

  _PdfADict _parseDictionary() {
    final start = pos;
    pos += 2;
    _depth++;
    try {
      final entries = <String, Object?>{};
      while (true) {
        skipWhitespaceAndComments();
        if (pos >= data.length) throw const _PdfAParseException();
        if (pos + 1 < data.length &&
            data.codeUnitAt(pos) == 0x3E &&
            data.codeUnitAt(pos + 1) == 0x3E) {
          pos += 2;
          return _PdfADict(entries, start);
        }
        if (data.codeUnitAt(pos) != 0x2F) {
          throw const _PdfAParseException();
        }
        final name = _parseName().value;
        skipWhitespaceAndComments();
        if (pos >= data.length) throw const _PdfAParseException();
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
        if (pos >= data.length) throw const _PdfAParseException();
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

  _PdfAString _parseLiteralString() {
    pos++;
    final bytes = <int>[];
    var depth = 1;
    while (pos < data.length) {
      final code = data.codeUnitAt(pos++);
      if (code == 0x5C) {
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
          case 0x28:
            bytes.add(0x28);
          case 0x29:
            bytes.add(0x29);
          case 0x5C:
            bytes.add(0x5C);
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
      if (code == 0x28) {
        depth++;
        bytes.add(code);
        continue;
      }
      if (code == 0x29) {
        depth--;
        if (depth == 0) return _PdfAString(Uint8List.fromList(bytes));
        bytes.add(code);
        continue;
      }
      bytes.add(code & 0xFF);
    }
    throw const _PdfAParseException();
  }

  _PdfAString? _parseHexString() {
    pos++;
    final digits = <int>[];
    var invalid = false;
    while (pos < data.length) {
      final code = data.codeUnitAt(pos++);
      if (code == 0x3E) {
        if (invalid) return null;
        final bytes = <int>[];
        for (var i = 0; i < digits.length; i += 2) {
          final high = digits[i];
          final low = i + 1 < digits.length ? digits[i + 1] : 0;
          bytes.add((high << 4) | low);
        }
        return _PdfAString(Uint8List.fromList(bytes));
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

  _PdfAName _parseName() {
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
    return _PdfAName(buffer.toString());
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
    if (!hasDigit) throw const _PdfAParseException();
    final token = data.substring(start, pos);
    if (hasDot) {
      final parsed = double.tryParse(token);
      if (parsed == null) throw const _PdfAParseException();
      return parsed;
    }
    final integer = int.tryParse(token);
    if (integer == null) {
      final parsed = double.tryParse(token);
      if (parsed == null) throw const _PdfAParseException();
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
            return _PdfARef(integer, generation);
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
