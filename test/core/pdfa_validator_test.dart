import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/pdf/pdfa_validator.dart';

Uint8List _bytes(String text) => Uint8List.fromList(utf8.encode(text));

const String _validXmp = '''
<x:xmpmeta xmlns:x="adobe:ns:meta/">
 <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
  <rdf:Description rdf:about="" xmlns:pdfaid="http://www.aiim.org/pdfa/ns/id/">
   <pdfaid:part>2</pdfaid:part>
   <pdfaid:conformance>B</pdfaid:conformance>
  </rdf:Description>
 </rdf:RDF>
</x:xmpmeta>
''';

void main() {
  group('PdfAValidator', () {
    test('валидный структурный PDF/A-2b', () {
      final raw =
          '$_validXmp\n/OutputIntents [ << /Type /OutputIntent /S /GTS_PDFA1 '
          '/DestOutputProfile 9 0 R >> ]\n';
      final report = PdfAValidator.analyze(_bytes(raw));
      expect(report.valid, isTrue, reason: report.issues.join('; '));
      expect(report.part, 2);
      expect(report.conformance, 'b');
      expect(report.hasXmpMarker, isTrue);
      expect(report.hasOutputIntent, isTrue);
      expect(report.hasIccProfile, isTrue);
      expect(report.encrypted, isFalse);
      expect(report.issues, isEmpty);
      expect(report.versionLabel, 'PDF/A-2b');
    });

    test('поддерживает атрибутную форму XMP и conformance u', () {
      final raw =
          '<rdf:Description pdfaid:part="3" pdfaid:conformance="u"/>'
          '/GTS_PDFA1 /OutputIntents /DestOutputProfile';
      final report = PdfAValidator.analyze(_bytes(raw));
      expect(report.valid, isTrue);
      expect(report.part, 3);
      expect(report.conformance, 'u');
      expect(report.versionLabel, 'PDF/A-3u');
    });

    test('обычный PDF: перечисляет все нарушения', () {
      final report = PdfAValidator.analyze(_bytes('%PDF-1.7\nplain document'));
      expect(report.valid, isFalse);
      expect(report.part, isNull);
      expect(report.conformance, isNull);
      expect(report.hasXmpMarker, isFalse);
      expect(report.issues, hasLength(4));
      expect(
        report.issues.any((issue) => issue.contains('pdfaid:part')),
        isTrue,
      );
      expect(report.issues.any((issue) => issue.contains('GTS_PDFA1')), isTrue);
      expect(report.versionLabel, 'PDF/A не определён');
    });

    test('шифрование и невстроенные шрифты делают PDF/A невалидным', () {
      final raw =
          '$_validXmp /GTS_PDFA1 /OutputIntents /DestOutputProfile /N 3';
      final report = PdfAValidator.analyze(
        _bytes(raw),
        encrypted: true,
        nonEmbeddedFonts: const <String>['Helvetica', 'Times'],
      );
      expect(report.valid, isFalse);
      expect(report.encrypted, isTrue);
      expect(
        report.issues.any((issue) => issue.contains('зашифрован')),
        isTrue,
      );
      expect(
        report.issues.any((issue) => issue.contains('Helvetica, Times')),
        isTrue,
      );
    });

    test('analyzeText и knownIssue', () {
      final report = PdfAValidator.analyzeText(
        '$_validXmp /GTS_PDFA1 /OutputIntents /DestOutputProfile',
        knownIssue: const <String>['Прозрачность не проверена.'],
      );
      expect(report.valid, isFalse);
      expect(report.issues, contains('Прозрачность не проверена.'));
    });
  });
}
