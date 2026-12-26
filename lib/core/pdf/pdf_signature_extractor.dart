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
abstract final class PdfSignatureExtractor {
  static final RegExp _byteRangePattern = RegExp(
    r'ByteRange\s*\[\s*([^\]]+)\]',
  );
  static final RegExp _contentsPattern = RegExp(
    r'Contents\s*<([0-9A-Fa-f\s]+)>',
  );
  static final RegExp _fieldNamePattern = RegExp(
    r'/T\s*(?:\(((?:\\.|[^\\)])*)\)|<([0-9A-Fa-f\s]+)>)',
  );

  /// Находит все подписи в байтах PDF.
  static List<PdfEmbeddedSignature> extract(Uint8List pdfBytes) {
    final text = latin1.decode(pdfBytes, allowInvalid: true);
    final signatures = <PdfEmbeddedSignature>[];
    final seenContents = <int>{};
    for (final match in _byteRangePattern.allMatches(text)) {
      final rangeRaw = match.group(1) ?? '';
      final range = <int>[];
      for (final token in RegExp(r'\d+').allMatches(rangeRaw)) {
        final parsed = int.tryParse(token.group(0)!);
        if (parsed != null) range.add(parsed);
      }
      if (range.isEmpty || range.length.isOdd) continue;
      final windowStart = (match.start - 8192).clamp(0, text.length);
      final windowEnd = (match.end + 8192).clamp(0, text.length);
      final window = text.substring(windowStart, windowEnd);
      // Ищем ближайший /Contents <hex> к /ByteRange в пределах окна.
      _ContentsCandidate? best;
      for (final contentMatch in _contentsPattern.allMatches(window)) {
        final absoluteStart = windowStart + contentMatch.start;
        final distance = (absoluteStart - match.start).abs();
        if (best == null || distance < best.distance) {
          best = _ContentsCandidate(
            distance: distance,
            absoluteOffset: absoluteStart,
            hex: contentMatch.group(1) ?? '',
          );
        }
      }
      if (best == null || !seenContents.add(best.absoluteOffset)) continue;
      final hex = best.hex.replaceAll(RegExp(r'\s'), '');
      if (hex.isEmpty || hex.length.isOdd) continue;
      final bytes = Uint8List(hex.length ~/ 2);
      var ok = true;
      for (var i = 0; i < bytes.length; i++) {
        final value = int.tryParse(hex.substring(i * 2, i * 2 + 2), radix: 16);
        if (value == null) {
          ok = false;
          break;
        }
        bytes[i] = value;
      }
      if (!ok) continue;
      final fieldName = _findFieldName(text, match.start);
      signatures.add(
        PdfEmbeddedSignature(
          fieldName: fieldName,
          byteRange: range,
          contents: bytes,
          dictionaryOffset: match.start,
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

  static String _findFieldName(String text, int byteRangeOffset) {
    final start = (byteRangeOffset - 4096).clamp(0, text.length);
    final end = (byteRangeOffset + 4096).clamp(0, text.length);
    final window = text.substring(start, end);
    final matches = _fieldNamePattern.allMatches(window).toList();
    if (matches.isEmpty) return 'Signature';
    final nearest = matches.reduce((a, b) {
      final da = (start + a.start - byteRangeOffset).abs();
      final db = (start + b.start - byteRangeOffset).abs();
      return da <= db ? a : b;
    });
    final literal = nearest.group(1);
    if (literal != null) {
      return literal
          .replaceAll(r'\(', '(')
          .replaceAll(r'\)', ')')
          .replaceAll(r'\\', '\\')
          .trim();
    }
    final hex = (nearest.group(2) ?? '').replaceAll(RegExp(r'\s'), '');
    if (hex.isEmpty || hex.length.isOdd) return 'Signature';
    final bytes = <int>[];
    for (var i = 0; i < hex.length; i += 2) {
      final value = int.tryParse(hex.substring(i, i + 2), radix: 16);
      if (value != null) bytes.add(value);
    }
    return _decodePdfText(bytes);
  }

  static String _decodePdfText(List<int> bytes) {
    if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
      final units = <int>[];
      for (var i = 2; i + 1 < bytes.length; i += 2) {
        units.add((bytes[i] << 8) | bytes[i + 1]);
      }
      return String.fromCharCodes(units);
    }
    return latin1.decode(bytes, allowInvalid: true);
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

class _ContentsCandidate {
  const _ContentsCandidate({
    required this.distance,
    required this.absoluteOffset,
    required this.hex,
  });

  final int distance;
  final int absoluteOffset;
  final String hex;
}
