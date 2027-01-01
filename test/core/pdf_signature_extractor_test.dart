import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/pdf/pdf_signature_extractor.dart';

Uint8List _ascii(String text) => Uint8List.fromList(latin1.encode(text));

String _hex(List<int> bytes) =>
    bytes.map((value) => value.toRadixString(16).padLeft(2, '0')).join();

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

    test('hex /Contents > 16 КБ, две подписи и литеральная строка с экранированием', () {
      final bigCms = Uint8List.fromList(<int>[
        for (var i = 0; i < 20000; i++) (i * 31 + 7) & 0xFF,
      ]);
      expect(_hex(bigCms).length, greaterThan(16 * 1024));
      final literalRaw = _ascii(r'(abc\(nested (parens)\)\n\101\\end)');
      final builder = BytesBuilder(copy: false)
        ..add(_ascii('%PDF-1.7\n'))
        ..add(
          _ascii(
            '1 0 obj\n'
            '<< /Type /Sig /ByteRange [0 100 200 50] /Contents <${_hex(bigCms)}> >>\n'
            'endobj\n'
            '2 0 obj\n'
            '<< /Type /Annot /Subtype /Widget /FT /Sig /T (SigBig) /V 1 0 R >>\n'
            'endobj\n'
            '3 0 obj\n'
            '<< /Type /Sig /ByteRange [0 300 400 10] /Contents ',
          ),
        )
        ..add(literalRaw)
        ..add(
          _ascii(
            ' >>\n'
            'endobj\n'
            '4 0 obj\n'
            '<< /Type /Annot /Subtype /Widget /FT /Sig /T <FEFF0053006900670042> /V 3 0 R >>\n'
            'endobj\n'
            '%%EOF\n',
          ),
        );
      final bytes = builder.toBytes();
      final signatures = PdfSignatureExtractor.extract(bytes);
      expect(signatures, hasLength(2));
      expect(signatures[0].fieldName, 'SigBig');
      expect(signatures[0].byteRange, <int>[0, 100, 200, 50]);
      expect(signatures[0].contents, bigCms);
      expect(signatures[1].fieldName, 'SigB');
      expect(signatures[1].byteRange, <int>[0, 300, 400, 10]);
      expect(
        latin1.decode(signatures[1].contents),
        'abc(nested (parens))\nA\\end',
      );
    });

    test('находит подпись и имя поля из сжатого объектного потока /ObjStm', () {
      const body =
          '<< /Type /Annot /Subtype /Widget /FT /Sig /T (StoredSig) /V 7 0 R >>';
      final header = '10 0\n';
      final compressed = ZLibEncoder().convert(utf8.encode('$header$body'));
      final bytes = BytesBuilder(copy: false)
        ..add(
          _ascii(
            '%PDF-1.7\n'
            '5 0 obj\n'
            '<< /Type /ObjStm /N 1 /First ${header.length} '
            '/Filter /FlateDecode /Length ${compressed.length} >>\n'
            'stream\n',
          ),
        )
        ..add(compressed)
        ..add(
          _ascii(
            '\nendstream\nendobj\n'
            '7 0 obj\n'
            '<< /Type /Sig /ByteRange [0 50 120 20] /Contents <01020304> >>\n'
            'endobj\n'
            '%%EOF\n',
          ),
        );
      final signatures = PdfSignatureExtractor.extract(bytes.toBytes());
      expect(signatures, hasLength(1));
      expect(signatures.single.fieldName, 'StoredSig');
      expect(signatures.single.byteRange, <int>[0, 50, 120, 20]);
      expect(signatures.single.contents, <int>[1, 2, 3, 4]);
    });
  });
}
