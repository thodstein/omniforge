import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/pdf/pdfa_validator.dart';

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

Uint8List _pdfBytes(List<List<int>> objects) {
  final builder = BytesBuilder(copy: false)..add(latin1.encode('%PDF-1.7\n'));
  for (var i = 0; i < objects.length; i++) {
    builder
      ..add(latin1.encode('${i + 1} 0 obj\n'))
      ..add(objects[i])
      ..add(latin1.encode('\nendobj\n'));
  }
  builder.add(
    latin1.encode(
      'trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\n%%EOF\n',
    ),
  );
  return builder.toBytes();
}

List<int> _streamObject(List<int> data, {String extraDictionaryEntries = ''}) {
  final header =
      '<< /Length ${data.length}'
      '${extraDictionaryEntries.isEmpty ? '' : ' $extraDictionaryEntries'} >>\n'
      'stream\n';
  return <int>[
    ...latin1.encode(header),
    ...data,
    ...latin1.encode('\nendstream'),
  ];
}

Uint8List _validPdf({
  String xmp = _validXmp,
  bool compressXmp = false,
  String content = 'BT /F1 12 Tf 72 720 Td (Document) Tj ET',
}) {
  final xmpBytes = utf8.encode(xmp);
  final metadataData = compressXmp ? ZLibEncoder().convert(xmpBytes) : xmpBytes;
  return _pdfBytes(<List<int>>[
    latin1.encode(
      '<< /Type /Catalog /Pages 2 0 R /Metadata 4 0 R '
      '/OutputIntents [5 0 R] >>',
    ),
    latin1.encode('<< /Type /Pages /Kids [3 0 R] /Count 1 >>'),
    latin1.encode(
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] '
      '/Contents 6 0 R >>',
    ),
    _streamObject(
      metadataData,
      extraDictionaryEntries:
          '/Type /Metadata /Subtype /XML'
          '${compressXmp ? ' /Filter /FlateDecode' : ''}',
    ),
    latin1.encode(
      '<< /Type /OutputIntent /S /GTS_PDFA1 '
      '/OutputConditionIdentifier (sRGB) /DestOutputProfile 7 0 R >>',
    ),
    _streamObject(latin1.encode(content)),
    _streamObject(<int>[0, 1, 2, 3], extraDictionaryEntries: '/N 3'),
  ]);
}

void main() {
  group('PdfAValidator', () {
    test('валидный структурный PDF/A-2b: XMP, OutputIntent и ICC', () {
      final report = PdfAValidator.analyze(_validPdf());
      expect(report.valid, isTrue, reason: report.issues.join('; '));
      expect(report.part, 2);
      expect(report.conformance, 'b');
      expect(report.hasXmpMarker, isTrue);
      expect(report.hasOutputIntent, isTrue);
      expect(report.hasIccProfile, isTrue);
      expect(report.encrypted, isFalse);
      expect(report.issues, isEmpty);
      expect(report.versionLabel, 'PDF/A-2b');
      expect(report.structuralOnly, isTrue);
      expect(report.warnings, contains(PdfAValidator.structuralOnlyWarning));
    });

    test('поддерживает атрибутную форму XMP, сжатый поток и conformance u', () {
      const attrXmp =
          '<x:xmpmeta xmlns:x="adobe:ns:meta/">'
          '<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">'
          '<rdf:Description rdf:about="" '
          'xmlns:pdfaid="http://www.aiim.org/pdfa/ns/id/" '
          'pdfaid:part="3" pdfaid:conformance="u"/>'
          '</rdf:RDF></x:xmpmeta>';
      final report = PdfAValidator.analyze(
        _validPdf(xmp: attrXmp, compressXmp: true),
      );
      expect(report.valid, isTrue, reason: report.issues.join('; '));
      expect(report.part, 3);
      expect(report.conformance, 'u');
      expect(report.versionLabel, 'PDF/A-3u');
    });

    test('строки-маркеры в потоке содержимого не дают ложных срабатываний', () {
      const fakeContent =
          'BT /F1 12 Tf 72 720 Td '
          '(/%GTS_PDFA1 /OutputIntents [ << /S /GTS_PDFA1 /DestOutputProfile 9 0 R >> ] '
          '<x:xmpmeta><rdf:Description pdfaid:part="2" pdfaid:conformance="B"/>'
          '</x:xmpmeta>) Tj ET';
      // Каталог без /Metadata и /OutputIntents: маркеры есть только в контенте.
      final bytes = _pdfBytes(<List<int>>[
        latin1.encode('<< /Type /Catalog /Pages 2 0 R >>'),
        latin1.encode('<< /Type /Pages /Kids [3 0 R] /Count 1 >>'),
        latin1.encode(
          '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] '
          '/Contents 4 0 R >>',
        ),
        _streamObject(latin1.encode(fakeContent)),
      ]);
      final report = PdfAValidator.analyze(bytes);
      expect(report.valid, isFalse);
      expect(report.hasXmpMarker, isFalse);
      expect(report.part, isNull);
      expect(report.hasOutputIntent, isFalse);
      expect(report.hasIccProfile, isFalse);
      expect(
        report.issues.any((issue) => issue.contains('pdfaid:part')),
        isTrue,
      );
      expect(report.issues.any((issue) => issue.contains('GTS_PDFA1')), isTrue);
      expect(
        report.issues.any((issue) => issue.contains('DestOutputProfile')),
        isTrue,
      );
    });

    test('обычный PDF: перечисляет все нарушения', () {
      final bytes = _pdfBytes(<List<int>>[
        latin1.encode('<< /Type /Catalog /Pages 2 0 R >>'),
        latin1.encode('<< /Type /Pages /Kids [3 0 R] /Count 1 >>'),
        latin1.encode(
          '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] >>',
        ),
      ]);
      final report = PdfAValidator.analyze(bytes);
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
      final report = PdfAValidator.analyze(
        _validPdf(),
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

    test('повреждённый XMP-поток: сообщает об ошибке разбора', () {
      final bytes = _pdfBytes(<List<int>>[
        latin1.encode(
          '<< /Type /Catalog /Pages 2 0 R /Metadata 4 0 R '
          '/OutputIntents [5 0 R] >>',
        ),
        latin1.encode('<< /Type /Pages /Kids [3 0 R] /Count 1 >>'),
        latin1.encode(
          '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] >>',
        ),
        _streamObject(
          latin1.encode('<x:xmpmeta><broken'),
          extraDictionaryEntries: '/Type /Metadata /Subtype /XML',
        ),
        latin1.encode(
          '<< /Type /OutputIntent /S /GTS_PDFA1 /DestOutputProfile 6 0 R >>',
        ),
        _streamObject(<int>[0, 1, 2, 3], extraDictionaryEntries: '/N 3'),
      ]);
      final report = PdfAValidator.analyze(bytes);
      expect(report.valid, isFalse);
      expect(
        report.issues.any(
          (issue) => issue.contains('не удалось разобрать как XML'),
        ),
        isTrue,
      );
    });

    test('analyzeText (фрагмент) и knownIssue', () {
      const raw =
          '$_validXmp\n'
          '/OutputIntents [ << /Type /OutputIntent /S /GTS_PDFA1 '
          '/DestOutputProfile 9 0 R >> ]';
      final report = PdfAValidator.analyzeText(
        raw,
        knownIssue: const <String>['Прозрачность не проверена.'],
      );
      expect(report.valid, isFalse);
      expect(report.hasXmpMarker, isTrue);
      expect(report.hasOutputIntent, isTrue);
      expect(report.hasIccProfile, isTrue);
      expect(report.issues, contains('Прозрачность не проверена.'));
      expect(report.warnings, contains(PdfAValidator.structuralOnlyWarning));
    });
  });
}
