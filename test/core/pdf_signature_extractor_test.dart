import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/pdf/pdf_signature_extractor.dart';

void main() {
  final fixture = File('test/fixtures/signature/signed.pdf');

  group('PdfSignatureExtractor', () {
    test('извлекает /ByteRange и /Contents из подписанного PDF', () {
      final bytes = fixture.readAsBytesSync();
      final signatures = PdfSignatureExtractor.extract(bytes);
      expect(signatures, hasLength(1));
      final signature = signatures.single;
      expect(signature.fieldName, 'Signature1');
      expect(signature.byteRange, <int>[0, 756, 6758, 287]);
      // CMS DER + хвостовые нули до размера /Contents.
      expect(signature.cmsLength, greaterThan(1000));
      expect(signature.cmsLength, lessThan(signature.contents.length));
      expect(signature.contents[signature.cmsLength], 0);
      // Подпись покрывает весь файл, кроме <hex>.
      final range = signature.byteRange;
      expect(range[0], 0);
      expect(range[2], greaterThan(range[1]));
      expect(range[2] + range[3], bytes.length);
      expect(range[2] - range[1], signature.contents.length * 2 + 2);
    });

    test('проверка встроенной подписи криптографически валидна', () async {
      final results = await PdfSignatureExtractor.inspectFile(fixture);
      expect(results, hasLength(1));
      final result = results.single;
      expect(result.error, isNull);
      expect(result.verified, isTrue);
      final inspection = result.inspection!;
      expect(inspection.detached, isTrue);
      expect(inspection.signers, hasLength(1));
      expect(inspection.signers.single.status, 'valid');
      expect(
        inspection.certificates.single.commonName,
        contains('OmniForge Test'),
      );
      expect(inspection.certificates.single.email, 'test@omniforge.local');
    });

    test('изменение содержимого PDF ломает проверку подписи', () async {
      final bytes = fixture.readAsBytesSync();
      final tampered = Uint8List.fromList(bytes);
      final signature = PdfSignatureExtractor.extract(bytes).single;
      final targetIndex = signature.byteRange[1] - 10;
      tampered[targetIndex] = tampered[targetIndex] == 0x20 ? 0x21 : 0x20;
      final dir = await Directory.systemTemp.createTemp('of_sig_tamper_');
      try {
        final file = File('${dir.path}/tampered.pdf')
          ..writeAsBytesSync(tampered);
        final results = await PdfSignatureExtractor.inspectFile(file);
        expect(results, hasLength(1));
        expect(results.single.verified, isFalse);
        expect(results.single.inspection!.signers.single.status, 'invalid');
      } finally {
        await dir.delete(recursive: true);
      }
    });

    test('обычный PDF и повреждённые /Contents не дают подписей', () {
      final plain = Uint8List.fromList(
        '%PDF-1.7\n1 0 obj << /Type /Catalog >> endobj\n%%EOF\n'.codeUnits,
      );
      expect(PdfSignatureExtractor.extract(plain), isEmpty);
      final noHex = Uint8List.fromList(
        '<< /ByteRange [0 10 20 30] /Contents <zz> >>'.codeUnits,
      );
      expect(PdfSignatureExtractor.extract(noHex), isEmpty);
      final oddRange = Uint8List.fromList(
        '<< /ByteRange [0 10 20] /Contents <0102> >>'.codeUnits,
      );
      expect(PdfSignatureExtractor.extract(oddRange), isEmpty);
    });
  });
}
