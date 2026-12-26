import 'dart:convert';
import 'dart:typed_data';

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
  });

  final bool valid;
  final int? part;
  final String? conformance;
  final bool hasXmpMarker;
  final bool hasOutputIntent;
  final bool hasIccProfile;
  final bool encrypted;
  final List<String> issues;

  String get versionLabel => part == null
      ? 'PDF/A не определён'
      : 'PDF/A-${part == 1 ? '' : part}${conformance ?? ''}';
}

/// Структурный валидатор PDF/A (без сертификации veraPDF): проверяет
/// XMP-маркер `pdfaid:part`/`pdfaid:conformance`, OutputIntent `GTS_PDFA1`,
/// наличие ICC-профиля `/DestOutputProfile` и отсутствие шифрования.
///
/// Не заменяет полную валидацию ISO 19005 (шрифты, цветовые пространства,
/// прозрачность и т.п.); используется для экспресс-контроля экспорта.
abstract final class PdfAValidator {
  static final RegExp _partPattern = RegExp(
    r'''pdfaid:part\s*(?:=\s*["']([123])["']|>\s*([123])\s*<)''',
  );
  static final RegExp _confPattern = RegExp(
    r'''pdfaid:conformance\s*(?:=\s*["']([abuABU])["']|>\s*([abuABU])\s*<)''',
  );

  static PdfAValidationReport analyze(
    Uint8List bytes, {
    bool encrypted = false,
    Iterable<String>? nonEmbeddedFonts,
    Iterable<String>? knownIssue,
  }) {
    final text = latin1.decode(bytes, allowInvalid: true);
    final partMatch = _partPattern.firstMatch(text);
    final confMatch = _confPattern.firstMatch(text);
    final rawPart = partMatch?.group(1) ?? partMatch?.group(2);
    final part = int.tryParse(rawPart ?? '');
    final conformance = (confMatch?.group(1) ?? confMatch?.group(2))
        ?.toLowerCase();
    final hasOutputIntent = text.contains('/GTS_PDFA1');
    final hasIccProfile =
        text.contains('/DestOutputProfile') && text.contains('/OutputIntents');
    final issues = <String>[];
    if (encrypted) {
      issues.add('PDF зашифрован — PDF/A не допускает шифрование.');
    }
    if (part == null) {
      issues.add('В XMP-метаданных отсутствует pdfaid:part.');
    }
    if (conformance == null) {
      issues.add('В XMP-метаданных отсутствует pdfaid:conformance.');
    }
    if (!hasOutputIntent) {
      issues.add('Не найден OutputIntent с подтипом GTS_PDFA1.');
    }
    if (!hasIccProfile) {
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
      hasOutputIntent: hasOutputIntent,
      hasIccProfile: hasIccProfile,
      encrypted: encrypted,
      issues: List<String>.unmodifiable(issues),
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
