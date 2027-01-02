import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart' show CryptoUtils, Pkcs12Utils;
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/crypto/cms_inspector.dart';
import 'package:omniforge/core/pdf/der_codec.dart';
import 'package:omniforge/core/pdf/pades_signer.dart';
import 'package:omniforge/core/pdf/pdf_signature_extractor.dart';
import 'package:omniforge/core/security/api_tls.dart';
import 'package:path/path.dart' as p;
import 'package:pointycastle/export.dart' as pc;

String _buildMinimalPdf({
  String catalogExtras = '',
  Map<int, String> extraObjects = const <int, String>{},
  int? acroFormObject,
  bool encrypt = false,
}) {
  final objects = <int, String>{
    1:
        '<< /Type /Catalog /Pages 2 0 R '
        '${catalogExtras.trim().isNotEmpty ? '${catalogExtras.trim()} ' : ''}'
        '${acroFormObject != null ? '/AcroForm $acroFormObject 0 R ' : ''}>>',
    2: '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    3: '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] >>',
    ...extraObjects,
  };
  if (encrypt) {
    objects[9] = '<< /Filter /Standard /V 1 /R 2 /O (x) /U (y) /P -4 >>';
  }
  final maxNumber = objects.keys.reduce((a, b) => a > b ? a : b);
  final buffer = StringBuffer('%PDF-1.7\n');
  final offsets = List<int>.filled(maxNumber + 1, 0);
  for (var number = 1; number <= maxNumber; number++) {
    final body = objects[number];
    if (body == null) continue;
    offsets[number] = buffer.length;
    buffer
      ..write('$number 0 obj\n')
      ..write(body)
      ..write('\nendobj\n');
  }
  final xrefOffset = buffer.length;
  buffer
    ..write('xref\n')
    ..write('0 ${maxNumber + 1}\n')
    ..write('0000000000 65535 f \n');
  for (var number = 1; number <= maxNumber; number++) {
    if (objects[number] == null) {
      buffer.write('0000000000 65535 f \n');
    } else {
      buffer.write('${offsets[number].toString().padLeft(10, '0')} 00000 n \n');
    }
  }
  buffer
    ..write('trailer\n')
    ..write(
      '<< /Size ${maxNumber + 1} /Root 1 0 R '
      '/ID [<0123456789ABCDEF0123456789ABCDEF> '
      '<0123456789ABCDEF0123456789ABCDEF>]'
      '${encrypt ? ' /Encrypt 9 0 R' : ''} >>\n',
    )
    ..write('startxref\n')
    ..write('$xrefOffset\n')
    ..write('%%EOF\n');
  return buffer.toString();
}

String _objectBody(String pdfText, int number) {
  final match = RegExp(
    '(?:^|\\n)${number.toString()} 0 obj\\n([\\s\\S]*?)\\nendobj',
  ).firstMatch(pdfText);
  if (match == null) {
    fail('Объект $number не найден в PDF');
  }
  return match.group(1)!;
}

Future<Uint8List> _readPemDer(String pem) async => Uint8List.fromList(
  CmsInspector.decodePemOrDer(Uint8List.fromList(utf8.encode(pem))),
);

Uint8List _pemEncode(String label, Uint8List der) {
  final base64Text = base64.encode(der);
  final lines = <String>[];
  for (var i = 0; i < base64Text.length; i += 64) {
    lines.add(
      base64Text.substring(
        i,
        i + 64 > base64Text.length ? base64Text.length : i + 64,
      ),
    );
  }
  return Uint8List.fromList(
    utf8.encode(
      '-----BEGIN $label-----\n${lines.join('\n')}\n-----END $label-----\n',
    ),
  );
}

Uint8List _encryptPkcs8Pbse2(Uint8List privateKeyInfoDer, String password) {
  final salt = Uint8List.fromList(List<int>.generate(16, (i) => i + 1));
  final iv = Uint8List.fromList(List<int>.generate(16, (i) => 0xA0 + i));
  const iterations = 2048;
  final hmac = pc.HMac.withDigest(pc.Digest('SHA-256'));
  final derivator = pc.PBKDF2KeyDerivator(hmac)
    ..init(pc.Pbkdf2Parameters(salt, iterations, 32));
  final key = derivator.process(Uint8List.fromList(utf8.encode(password)));
  final padded = <int>[
    ...privateKeyInfoDer,
    ...List<int>.filled(
      16 - (privateKeyInfoDer.length % 16),
      16 - (privateKeyInfoDer.length % 16),
    ),
  ];
  final cbc = pc.CBCBlockCipher(pc.AESEngine())
    ..init(true, pc.ParametersWithIV(pc.KeyParameter(key), iv));
  final ciphertext = Uint8List(padded.length);
  for (var offset = 0; offset < padded.length; offset += 16) {
    cbc.processBlock(
      Uint8List.fromList(padded.sublist(offset, offset + 16)),
      0,
      ciphertext,
      offset,
    );
  }
  final algorithm = Der.sequence(<List<int>>[
    Der.oid('1.2.840.113549.1.5.13'),
    Der.sequence(<List<int>>[
      Der.sequence(<List<int>>[
        Der.oid('1.2.840.113549.1.5.12'),
        Der.sequence(<List<int>>[
          Der.octetString(salt),
          Der.integer(BigInt.from(iterations)),
          Der.sequence(<List<int>>[
            Der.oid('1.2.840.113549.2.9'),
            Der.nullValue(),
          ]),
        ]),
      ]),
      Der.sequence(<List<int>>[
        Der.oid('2.16.840.1.101.3.4.1.42'),
        Der.octetString(iv),
      ]),
    ]),
  ]);
  return Der.sequence(<List<int>>[algorithm, Der.octetString(ciphertext)]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ApiTlsCertificate mainCreds;
  late ApiTlsCertificate otherCreds;
  late ApiTlsCertificate expiredCreds;
  late Uint8List uuidDer;

  setUpAll(() async {
    mainCreds = await generateApiTlsCertificate(
      commonName: 'Test Signer',
      organization: 'OmniForge Test',
      validityDays: 30,
    );
    otherCreds = await generateApiTlsCertificate(
      commonName: 'Other Signer',
      organization: 'Other Org',
      validityDays: 30,
    );
    expiredCreds = await generateApiTlsCertificate(
      commonName: 'Expired Signer',
      organization: 'Old Org',
      validityDays: 1,
      notBefore: DateTime.now().subtract(const Duration(days: 400)),
    );
    uuidDer = await _readPemDer(mainCreds.certificatePem);
  });

  group('PadesCredentialLoader', () {
    test('PEM: сертификат и PKCS#8 ключ отдельно и в одном файле', () {
      final identity = PadesCredentialLoader.load(
        certOrStoreBytes: Uint8List.fromList(
          utf8.encode(mainCreds.certificatePem),
        ),
        privateKeyBytes: Uint8List.fromList(
          utf8.encode(mainCreds.privateKeyPem),
        ),
      );
      expect(identity.commonName, 'Test Signer');
      expect(identity.organization, 'OmniForge Test');
      expect(identity.expired, isFalse);
      expect(identity.notYetValid, isFalse);
      expect(identity.validNow, isTrue);
      expect(identity.certificateDer, equals(uuidDer));

      final combinedPem = utf8.encode(
        '${mainCreds.certificatePem}\n${mainCreds.privateKeyPem}',
      );
      final combined = PadesCredentialLoader.load(
        certOrStoreBytes: Uint8List.fromList(combinedPem),
      );
      expect(combined.commonName, 'Test Signer');
    });

    test('PEM: PKCS#1 ключ и DER-сертификат + DER PKCS#8 ключ', () {
      final rsaKey = CryptoUtils.rsaPrivateKeyFromPem(mainCreds.privateKeyPem);
      final pkcs1Pem = CryptoUtils.encodeRSAPrivateKeyToPemPkcs1(rsaKey);
      final pkcs1Identity = PadesCredentialLoader.load(
        certOrStoreBytes: Uint8List.fromList(
          utf8.encode(mainCreds.certificatePem),
        ),
        privateKeyBytes: Uint8List.fromList(utf8.encode(pkcs1Pem)),
      );
      expect(pkcs1Identity.commonName, 'Test Signer');

      final keyDer = CmsInspector.decodePemOrDer(
        Uint8List.fromList(utf8.encode(mainCreds.privateKeyPem)),
      );
      final derIdentity = PadesCredentialLoader.load(
        certOrStoreBytes: uuidDer,
        privateKeyBytes: Uint8List.fromList(keyDer),
      );
      expect(derIdentity.commonName, 'Test Signer');
    });

    test('PKCS#12: пароль верный и неверный, unencrypted, PEM-ключ', () {
      final p12 = Pkcs12Utils.generatePkcs12(
        mainCreds.privateKeyPem,
        <String>[mainCreds.certificatePem],
        password: 'secret-pass',
        friendlyName: 'signer',
      );
      final identity = PadesCredentialLoader.load(
        certOrStoreBytes: p12,
        certPassword: 'secret-pass',
      );
      expect(identity.commonName, 'Test Signer');
      expect(identity.organization, 'OmniForge Test');
      expect(identity.expired, isFalse);

      final automatic = PadesCredentialLoader.load(
        certOrStoreBytes: p12,
        certPassword: 'secret-pass',
      );
      expect(automatic.commonName, 'Test Signer');

      expect(
        () => PadesCredentialLoader.load(
          certOrStoreBytes: p12,
          certPassword: 'wrong-pass',
        ),
        throwsA(
          isA<PadesSignException>().having(
            (error) => error.message,
            'message',
            contains('Неверный пароль PKCS#12'),
          ),
        ),
      );
      expect(
        () => PadesCredentialLoader.load(certOrStoreBytes: p12, pkcs12: true),
        throwsA(isA<PadesSignException>()),
      );

      final plain = Pkcs12Utils.generatePkcs12(
        mainCreds.privateKeyPem,
        <String>[mainCreds.certificatePem],
        keyPbe: 'NONE',
        certPbe: 'NONE',
        friendlyName: 'plain',
      );
      final plainIdentity = PadesCredentialLoader.load(certOrStoreBytes: plain);
      expect(plainIdentity.commonName, 'Test Signer');
    });

    test('зашифрованный PKCS#8 ключ (PBES2/AES-256-CBC)', () {
      final keyDer = CmsInspector.decodePemOrDer(
        Uint8List.fromList(utf8.encode(mainCreds.privateKeyPem)),
      );
      final encrypted = _encryptPkcs8Pbse2(keyDer, 'key-secret');
      final encryptedPem = _pemEncode('ENCRYPTED PRIVATE KEY', encrypted);
      final identity = PadesCredentialLoader.load(
        certOrStoreBytes: Uint8List.fromList(
          utf8.encode(mainCreds.certificatePem),
        ),
        privateKeyBytes: encryptedPem,
        keyPassword: 'key-secret',
      );
      expect(identity.commonName, 'Test Signer');
      expect(
        () => PadesCredentialLoader.load(
          certOrStoreBytes: Uint8List.fromList(
            utf8.encode(mainCreds.certificatePem),
          ),
          privateKeyBytes: encryptedPem,
          keyPassword: 'wrong-secret',
        ),
        throwsA(
          isA<PadesSignException>().having(
            (error) => error.message,
            'message',
            contains('неверный пароль'),
          ),
        ),
      );
      expect(
        () => PadesCredentialLoader.load(
          certOrStoreBytes: Uint8List.fromList(
            utf8.encode(mainCreds.certificatePem),
          ),
          privateKeyBytes: encryptedPem,
        ),
        throwsA(
          isA<PadesSignException>().having(
            (error) => error.message,
            'message',
            contains('укажите пароль'),
          ),
        ),
      );
    });

    test('ошибки: несовпадение ключа и сертификата, мусор, истёкший', () {
      expect(
        () => PadesCredentialLoader.load(
          certOrStoreBytes: Uint8List.fromList(
            utf8.encode(mainCreds.certificatePem),
          ),
          privateKeyBytes: Uint8List.fromList(
            utf8.encode(otherCreds.privateKeyPem),
          ),
        ),
        throwsA(
          isA<PadesSignException>().having(
            (error) => error.message,
            'message',
            contains('не соответствует'),
          ),
        ),
      );
      expect(
        () => PadesCredentialLoader.load(
          certOrStoreBytes: Uint8List.fromList(utf8.encode('not a cert')),
          privateKeyBytes: Uint8List.fromList(
            utf8.encode(mainCreds.privateKeyPem),
          ),
        ),
        throwsA(isA<PadesSignException>()),
      );

      final expired = PadesCredentialLoader.load(
        certOrStoreBytes: Uint8List.fromList(
          utf8.encode(expiredCreds.certificatePem),
        ),
        privateKeyBytes: Uint8List.fromList(
          utf8.encode(expiredCreds.privateKeyPem),
        ),
      );
      expect(expired.expired, isTrue);
      expect(expired.validNow, isFalse);
    });
  });

  group('PadesSigner', () {
    PadesSigningIdentity identityFrom(ApiTlsCertificate creds) =>
        PadesCredentialLoader.load(
          certOrStoreBytes: Uint8List.fromList(
            utf8.encode(creds.certificatePem),
          ),
          privateKeyBytes: Uint8List.fromList(utf8.encode(creds.privateKeyPem)),
        );

    test('подписывает синтетический PDF и проходит проверку CmsInspector', () async {
      final identity = identityFrom(mainCreds);
      final original = Uint8List.fromList(
        utf8.encode(_buildMinimalPdf(catalogExtras: '/Lang (ru-RU)')),
      );
      final result = await PadesSigner.sign(
        pdfBytes: original,
        identity: identity,
        options: PadesSignOptions(
          reason: 'Согласование документа',
          location: 'Москва',
          contactInfo: 'signer@example.org',
          signingTime: DateTime.utc(2027, 1, 2, 12, 30, 45),
        ),
      );

      expect(result.fieldName, 'Signature1');
      expect(result.algorithm, 'sha256WithRSAEncryption');
      expect(result.timestamped, isFalse);
      expect(result.byteRange, hasLength(4));
      expect(result.byteRange[0], 0);
      expect(result.byteRange[1], greaterThan(original.length));
      expect(result.byteRange[2] + result.byteRange[3], result.pdfBytes.length);
      // Инкрементальное обновление: префикс исходного PDF не изменён.
      expect(result.pdfBytes.sublist(0, original.length), equals(original));

      final fullText = latin1.decode(result.pdfBytes);
      expect(fullText, contains('/SubFilter /adobe.pkcs7.detached'));
      expect(fullText, contains('/Filter /Adobe.PPKLite'));
      expect(fullText, contains('/T (Signature1)'));
      expect(fullText, contains('/Reason <FEFF'));
      expect(fullText, contains('/Location <FEFF'));
      expect(fullText, contains('/ContactInfo (signer@example.org)'));
      expect(fullText, contains('/ByteRange [0 '));
      expect(fullText, contains('/Prev '));
      final catalogMatch = RegExp(r'/AcroForm (\d+) 0 R')
          .allMatches(fullText)
          .last;
      final acroBody = _objectBody(fullText, int.parse(catalogMatch.group(1)!));
      expect(acroBody, contains('/SigFlags 3'));
      expect(acroBody, contains('/Fields ['));

      // ByteRange-байты: пересчёт digest.
      final builder = BytesBuilder(copy: false);
      builder.add(
        Uint8List.sublistView(
          result.pdfBytes,
          result.byteRange[0],
          result.byteRange[0] + result.byteRange[1],
        ),
      );
      builder.add(
        Uint8List.sublistView(
          result.pdfBytes,
          result.byteRange[2],
          result.byteRange[2] + result.byteRange[3],
        ),
      );
      final recomputed = crypto.sha256.convert(builder.takeBytes()).toString();
      expect(result.digestSha256Hex, recomputed);

      final signatures = PdfSignatureExtractor.extract(result.pdfBytes);
      expect(signatures, hasLength(1));
      expect(signatures.single.fieldName, 'Signature1');
      expect(signatures.single.byteRange, equals(result.byteRange));
      expect(
        signatures.single.contents.sublist(0, result.cmsBytes.length),
        equals(result.cmsBytes),
      );
      expect(
        signatures.single.contents
            .skip(result.cmsBytes.length)
            .every((byte) => byte == 0),
        isTrue,
      );

      final inspection = CmsInspector.inspectDetachedRanges(
        fullFile: result.pdfBytes,
        byteRanges: result.byteRange,
        cmsContents: result.cmsBytes,
      );
      expect(inspection.detached, isTrue);
      expect(inspection.allValid, isTrue);
      expect(inspection.signers.single.commonName, 'Test Signer');
      expect(inspection.signers.single.organization, 'OmniForge Test');
      expect(inspection.signers.single.digestAlgorithm, 'SHA-256');
      expect(inspection.signers.single.signatureAlgorithm, 'RSA PKCS#1 v1.5');
      expect(inspection.signers.single.contentDigestValid, isTrue);
      expect(inspection.signers.single.signatureValid, isTrue);

      // Проверка через файл (PdfSignatureExtractor.inspectFile).
      final tempDir = Directory.systemTemp.createTempSync(
        'omniforge_pades_test_',
      );
      try {
        final signedFile = File(p.join(tempDir.path, 'signed.pdf'));
        signedFile.writeAsBytesSync(result.pdfBytes);
        final fileInspections = await PdfSignatureExtractor.inspectFile(
          signedFile,
        );
        expect(fileInspections, hasLength(1));
        expect(fileInspections.single.verified, isTrue);
        expect(fileInspections.single.signature.fieldName, 'Signature1');

        // Tamper-детект: изменение байта в подписанном диапазоне ломает digest.
        final tampered = Uint8List.fromList(result.pdfBytes);
        tampered[result.byteRange[1] ~/ 2] ^= 0x01;
        tampered[20] ^= 0x01;
        final tamperedResult = CmsInspector.inspectDetachedRanges(
          fullFile: tampered,
          byteRanges: result.byteRange,
          cmsContents: result.cmsBytes,
        );
        expect(tamperedResult.allValid, isFalse);
        expect(tamperedResult.signers.single.status, 'invalid');
        expect(tamperedResult.signers.single.contentDigestValid, isFalse);

        // Изменение байта подписи в CMS ломает проверку.
        final tamperedCms = Uint8List.fromList(result.cmsBytes);
        tamperedCms[tamperedCms.length - 1] ^= 0x40;
        final cmsBroken = CmsInspector.inspectDetachedRanges(
          fullFile: result.pdfBytes,
          byteRanges: result.byteRange,
          cmsContents: tamperedCms,
        );
        expect(cmsBroken.allValid, isFalse);
      } finally {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('повторная подпись: Signature2, оба поля и обе подписи валидны', () async {
      final identity = identityFrom(mainCreds);
      final original = Uint8List.fromList(utf8.encode(_buildMinimalPdf()));
      final first = await PadesSigner.sign(
        pdfBytes: original,
        identity: identity,
      );
      expect(first.fieldName, 'Signature1');
      final second = await PadesSigner.sign(
        pdfBytes: first.pdfBytes,
        identity: identity,
      );
      expect(second.fieldName, 'Signature2');
      expect(second.byteRange[0], 0);
      expect(second.byteRange[1], greaterThan(first.pdfBytes.length));

      final signatures = PdfSignatureExtractor.extract(second.pdfBytes);
      expect(signatures, hasLength(2));
      final fieldNames = signatures.map((sig) => sig.fieldName).toSet();
      expect(fieldNames, containsAll(<String>['Signature1', 'Signature2']));
      for (final signature in signatures) {
        final inspection = CmsInspector.inspectDetachedRanges(
          fullFile: second.pdfBytes,
          byteRanges: signature.byteRange,
          cmsContents: signature.contents,
        );
        expect(
          inspection.allValid,
          isTrue,
          reason:
              '${signature.fieldName}: ${inspection.signers.map((s) => s.error)}',
        );
      }
      final fullText = latin1.decode(second.pdfBytes);
      // Поля сохраняются: новое поле Signature2 добавлено к существующему.
      expect(fullText, contains('/T (Signature1)'));
      expect(fullText, contains('/T (Signature2)'));
      final lastCatalog = RegExp(r'/AcroForm (\d+) 0 R')
          .allMatches(fullText)
          .last;
      final acroBody = _objectBody(fullText, int.parse(lastCatalog.group(1)!));
      expect(
        RegExp(r'\d+ 0 R')
            .allMatches(acroBody.split('/Fields [')[1].split(']')[0])
            .length,
        2,
      );

      // Явное дублирующееся имя поля — ошибка.
      await expectLater(
        PadesSigner.sign(
          pdfBytes: second.pdfBytes,
          identity: identity,
          options: const PadesSignOptions(fieldName: 'Signature1'),
        ),
        throwsA(
          isA<PadesSignException>().having(
            (error) => error.message,
            'message',
            contains('уже существует'),
          ),
        ),
      );
    });

    test(
      'сохраняет существующий AcroForm (Fields и дополнительные ключи)',
      () async {
        final identity = identityFrom(mainCreds);
        final original = Uint8List.fromList(
          utf8.encode(
            _buildMinimalPdf(
              acroFormObject: 5,
              extraObjects: const <int, String>{
                5: '<< /Fields [6 0 R] /SigFlags 3 /DA (/Helv 0 Tf 0 g) >>',
                6:
                    '<< /Type /Annot /Subtype /Widget /FT /Tx '
                    '/T (ExistingField) /Rect [0 0 0 0] >>',
              },
            ),
          ),
        );
        final result = await PadesSigner.sign(
          pdfBytes: original,
          identity: identity,
          options: const PadesSignOptions(fieldName: 'Approval'),
        );
        final fullText = latin1.decode(result.pdfBytes);
        final catalogMatch = RegExp(r'/AcroForm (\d+) 0 R')
            .allMatches(fullText)
            .last;
        final acroNumber = int.parse(catalogMatch.group(1)!);
        final acroBody = _objectBody(fullText, acroNumber);
        expect(acroBody, contains('/Fields [6 0 R '));
        expect(acroBody, contains('/SigFlags 3'));
        expect(acroBody, contains('/DA (/Helv 0 Tf 0 g)'));
        final fieldsInner = acroBody.split('/Fields [')[1].split(']')[0];
        expect(fieldsInner, startsWith('6 0 R '));
        expect(RegExp(r'\d+ 0 R').allMatches(fieldsInner), hasLength(2));
        // Поле Approval ссылается на словарь /Sig.
        final allObjects = RegExp(r'(\d+) 0 obj\n([\s\S]*?)\nendobj')
            .allMatches(fullText)
            .map(
              (match) => MapEntry(int.parse(match.group(1)!), match.group(2)!),
            )
            .toList();
        final fieldEntry = allObjects
            .where((entry) => entry.value.contains('/T (Approval)'))
            .last;
        expect(fieldEntry.value, contains('/FT /Sig'));
        final sigRef = RegExp(r'/V (\d+) 0 R').firstMatch(fieldEntry.value);
        expect(sigRef, isNotNull);
        final sigBody = allObjects
            .where((entry) => entry.key == int.parse(sigRef!.group(1)!))
            .last
            .value;
        expect(sigBody, contains('/Type /Sig'));
        final signatures = PdfSignatureExtractor.extract(result.pdfBytes);
        expect(signatures.single.fieldName, 'Approval');
        final inspection = CmsInspector.inspectDetachedRanges(
          fullFile: result.pdfBytes,
          byteRanges: signatures.single.byteRange,
          cmsContents: signatures.single.contents,
        );
        expect(inspection.allValid, isTrue);
      },
    );

    test(
      'истёкший сертификат допустим для подписи (expired в identity)',
      () async {
        final identity = identityFrom(expiredCreds);
        expect(identity.expired, isTrue);
        final result = await PadesSigner.sign(
          pdfBytes: Uint8List.fromList(utf8.encode(_buildMinimalPdf())),
          identity: identity,
        );
        final signatures = PdfSignatureExtractor.extract(result.pdfBytes);
        final inspection = CmsInspector.inspectDetachedRanges(
          fullFile: result.pdfBytes,
          byteRanges: signatures.single.byteRange,
          cmsContents: signatures.single.contents,
        );
        expect(inspection.allValid, isTrue);
        expect(inspection.signers.single.commonName, 'Expired Signer');
      },
    );

    test('ошибки: не PDF, зашифрованный PDF, неверное имя поля', () async {
      final identity = identityFrom(mainCreds);
      await expectLater(
        PadesSigner.sign(
          pdfBytes: Uint8List.fromList(utf8.encode('hello world')),
          identity: identity,
        ),
        throwsA(
          isA<PadesSignException>().having(
            (error) => error.message,
            'message',
            contains('не является PDF'),
          ),
        ),
      );
      await expectLater(
        PadesSigner.sign(
          pdfBytes: Uint8List.fromList(
            utf8.encode(_buildMinimalPdf(encrypt: true)),
          ),
          identity: identity,
        ),
        throwsA(
          isA<PadesSignException>().having(
            (error) => error.message,
            'message',
            contains('зашифрованных'),
          ),
        ),
      );
      for (final badName in <String>['', '   ', 'Bad/Name', 'A.B', 'X' * 65]) {
        await expectLater(
          PadesSigner.sign(
            pdfBytes: Uint8List.fromList(utf8.encode(_buildMinimalPdf())),
            identity: identity,
            options: PadesSignOptions(fieldName: badName),
          ),
          throwsA(isA<PadesSignException>()),
        );
      }
      expect(PadesSigner.validateFieldName(' Signature_1 '), 'Signature_1');
      expect(PadesSigner.validateFieldName('Подпись-1'), 'Подпись-1');
    });

    test('без timestampUrl сеть не используется', () async {
      final identity = identityFrom(mainCreds);
      final result = await PadesSigner.sign(
        pdfBytes: Uint8List.fromList(utf8.encode(_buildMinimalPdf())),
        identity: identity,
      );
      expect(result.timestamped, isFalse);
      expect(result.timestampUrl, isNull);
      expect(result.timestampGenTime, isNull);
    });
  });
}
