import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:asn1lib/asn1lib.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/crypto/cms_inspector.dart';
import 'package:path/path.dart' as p;

const String _dataOid = '1.2.840.113549.1.7.1';
const String _signedDataOid = '1.2.840.113549.1.7.2';

Uint8List _fixture(String name) =>
    File(p.join('test', 'fixtures', 'signature', name)).readAsBytesSync();

final Uint8List _document = _fixture('doc.bin');

Uint8List _clone(Uint8List source) => Uint8List.fromList(source);

Uint8List _buildMinimalSignedDataCms({
  required String digestOid,
  required String signatureOid,
}) {
  final digestAlgorithm = ASN1Sequence()
    ..add(ASN1ObjectIdentifier.fromComponentString(digestOid))
    ..add(ASN1Null());
  final signatureAlgorithm = ASN1Sequence()
    ..add(ASN1ObjectIdentifier.fromComponentString(signatureOid));
  final signerInfo = ASN1Sequence()
    ..add(ASN1Integer(BigInt.one))
    ..add(ASN1OctetString(Uint8List.fromList(<int>[1, 2, 3]), tag: 0x80))
    ..add(digestAlgorithm)
    ..add(signatureAlgorithm)
    ..add(ASN1OctetString(Uint8List(0)));
  final digestAlgorithms = ASN1Set()..add(digestAlgorithm);
  final signerInfos = ASN1Set()..add(signerInfo);
  final encapContentInfo = ASN1Sequence()
    ..add(ASN1ObjectIdentifier.fromComponentString(_dataOid));
  final signedData = ASN1Sequence()
    ..add(ASN1Integer(BigInt.one))
    ..add(digestAlgorithms)
    ..add(encapContentInfo)
    ..add(signerInfos);
  final contentInfo = ASN1Sequence()
    ..add(ASN1ObjectIdentifier.fromComponentString(_signedDataOid))
    ..add(ASN1Sequence(tag: 0xA0)..add(signedData));
  return contentInfo.encodedBytes;
}

Uint8List _buildNonSignedDataCms() {
  final contentInfo = ASN1Sequence()
    ..add(ASN1ObjectIdentifier.fromComponentString('1.2.840.113549.1.7.3'))
    ..add(ASN1Sequence(tag: 0xA0)..add(ASN1Integer(BigInt.zero)));
  return contentInfo.encodedBytes;
}

Uint8List _tlv(int tag, List<int> content) {
  final length = <int>[];
  if (content.length < 0x80) {
    length.add(content.length);
  } else if (content.length <= 0xFF) {
    length.addAll(<int>[0x81, content.length]);
  } else {
    length.addAll(<int>[
      0x82,
      (content.length >> 8) & 0xFF,
      content.length & 0xFF,
    ]);
  }
  return Uint8List.fromList(<int>[tag, ...length, ...content]);
}

List<int> _join(List<List<int>> parts) {
  final result = <int>[];
  for (final part in parts) {
    result.addAll(part);
  }
  return result;
}

Uint8List _oid(String value) =>
    ASN1ObjectIdentifier.fromComponentString(value).encodedBytes;

List<int> _utf16be(String value) {
  final result = <int>[];
  for (final unit in value.codeUnits) {
    result.add((unit >> 8) & 0xFF);
    result.add(unit & 0xFF);
  }
  return result;
}

Uint8List _buildSyntheticBmpCert() {
  final sigAlg = _tlv(
    0x30,
    _join(<List<int>>[
      _oid('1.2.840.113549.1.1.11'),
      _tlv(0x05, const <int>[]),
    ]),
  );
  final rdnCn = _tlv(
    0x31,
    _tlv(
      0x30,
      _join(<List<int>>[_oid('2.5.4.3'), _tlv(0x1E, _utf16be('Иванов Иван'))]),
    ),
  );
  final rdnInn = _tlv(
    0x31,
    _tlv(
      0x30,
      _join(<List<int>>[
        _oid('1.2.643.3.131.1.1'),
        _tlv(0x14, ascii.encode('7707083893')),
      ]),
    ),
  );
  final rdnOrg = _tlv(
    0x31,
    _tlv(
      0x30,
      _join(<List<int>>[_oid('2.5.4.10'), _tlv(0x0C, utf8.encode('ООО Тест'))]),
    ),
  );
  final rdnCustom = _tlv(
    0x31,
    _tlv(
      0x30,
      _join(<List<int>>[
        _oid('1.2.3.4.5'),
        _tlv(0x0C, utf8.encode('значение')),
      ]),
    ),
  );
  final name = _tlv(0x30, _join(<List<int>>[rdnCn, rdnInn, rdnOrg, rdnCustom]));
  final validity = _tlv(
    0x30,
    _join(<List<int>>[
      _tlv(0x17, ascii.encode('260101000000Z')),
      _tlv(0x18, ascii.encode('20360101000000Z')),
    ]),
  );
  final rsaAlg = _tlv(
    0x30,
    _join(<List<int>>[_oid('1.2.840.113549.1.1.1'), _tlv(0x05, const <int>[])]),
  );
  final rsaPublicKey = _tlv(
    0x30,
    _join(<List<int>>[
      _tlv(0x02, const <int>[0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08]),
      _tlv(0x02, const <int>[0x01, 0x00, 0x01]),
    ]),
  );
  final spki = _tlv(
    0x30,
    _join(<List<int>>[
      rsaAlg,
      _tlv(0x03, <int>[0x00, ...rsaPublicKey]),
    ]),
  );
  final tbs = _tlv(
    0x30,
    _join(<List<int>>[
      _tlv(0xA0, _tlv(0x02, const <int>[0x02])),
      _tlv(0x02, const <int>[0x2A]),
      sigAlg,
      name,
      validity,
      name,
      spki,
    ]),
  );
  final signatureValue = _tlv(0x03, const <int>[0x00, 0x00]);
  return _tlv(0x30, _join(<List<int>>[tbs, sigAlg, signatureValue]));
}

void main() {
  group('PEM/DER и сертификаты X.509', () {
    test('decodePemOrDer: PEM сертификата и CMS, DER копией, битый PEM', () {
      final certPem = _fixture('rsa-cert.pem');
      final certDer = CmsInspector.decodePemOrDer(certPem);
      expect(certDer.first, 0x30);
      expect(certDer, isNot(same(certPem)));
      final again = CmsInspector.decodePemOrDer(certDer);
      expect(again, equals(certDer));
      expect(again, isNot(same(certDer)));

      final cmsPem = _fixture('detached.pem');
      final cmsDer = CmsInspector.decodePemOrDer(cmsPem);
      expect(cmsDer, equals(_fixture('detached.p7s')));

      expect(
        () => CmsInspector.decodePemOrDer(Uint8List(0)),
        throwsFormatException,
      );
      expect(
        () => CmsInspector.decodePemOrDer(
          Uint8List.fromList(utf8.encode('-----BEGIN CMS-----\nAAAA\n')),
        ),
        throwsFormatException,
      );
      expect(
        () => CmsInspector.decodePemOrDer(
          Uint8List.fromList(
            utf8.encode('-----BEGIN CMS-----\n!!!!\n-----END CMS-----'),
          ),
        ),
        throwsFormatException,
      );
      expect(
        () => CmsInspector.decodePemOrDer(
          Uint8List.fromList(
            utf8.encode('-----BEGIN CMS-----\nAAAA\n-----END CERT-----'),
          ),
        ),
        throwsFormatException,
      );
    });

    test('parseCertificate: российские реквизиты RSA-сертификата', () {
      final cert = CmsInspector.parseCertificate(_fixture('rsa-cert.pem'));
      expect(cert.commonName, 'Иванов Иван Иванович');
      expect(cert.organization, 'ООО «ОмниФорж»');
      expect(cert.inn, '7707083893');
      expect(cert.ogrn, '1027700132195');
      expect(cert.snils, '12345678901');
      expect(cert.email, 'ivanov@example.com');

      expect(cert.subject['CN'], <String>['Иванов Иван Иванович']);
      expect(cert.subject['O'], <String>['ООО «ОмниФорж»']);
      expect(cert.subject['OU'], <String>['Отдел документов']);
      expect(cert.subject['C'], <String>['RU']);
      expect(cert.subject['ST'], <String>['Москва']);
      expect(cert.subject['L'], <String>['Москва']);
      expect(cert.subject['email'], <String>['ivanov@example.com']);
      expect(cert.subject['INN'], <String>['7707083893']);
      expect(cert.subject['OGRN'], <String>['1027700132195']);
      expect(cert.subject['SNILS'], <String>['12345678901']);

      expect(cert.issuer['CN'], <String>['Иванов Иван Иванович']);
      expect(cert.issuer['O'], <String>['ООО «ОмниФорж»']);
      expect(cert.issuer['INN'], <String>['7707083893']);

      expect(cert.serialHex, '1122334455667788');
      expect(cert.notBefore, DateTime.utc(2026, 12, 26, 13, 21, 15));
      expect(cert.notAfter, DateTime.utc(2036, 12, 23, 13, 21, 15));
      expect(cert.publicKeyDescription, 'RSA 2048 бит');
      expect(cert.signatureAlgorithmOid, '1.2.840.113549.1.1.11');
      expect(
        cert.sha256Thumbprint,
        'b5066ea93ab1929696cc4060e4776ccb560a00c861e08dce902344c3cbd323be',
      );
      expect(
        cert.certDer,
        equals(CmsInspector.decodePemOrDer(_fixture('rsa-cert.pem'))),
      );
      expect(cert.spkiDer.first, 0x30);
      expect(cert.spkiDer.length, greaterThan(200));
    });

    test('parseCertificate: ECDSA P-256 и OGRNIP', () {
      final cert = CmsInspector.parseCertificate(_fixture('ec-cert.pem'));
      expect(cert.commonName, 'Петров Пётр Петрович');
      expect(cert.organization, 'ИП Петров');
      expect(cert.inn, '7807083894');
      expect(cert.ogrn, isNull);
      expect(cert.snils, '10987654321');
      expect(cert.email, 'petrov@example.com');
      expect(cert.subject['OGRNIP'], <String>['304780000000011']);
      expect(cert.subject['OU'], <String>['Электронные услуги']);
      expect(cert.subject['ST'], <String>['Санкт-Петербург']);

      expect(cert.serialHex, '2233445566778899');
      expect(cert.notBefore, DateTime.utc(2026, 12, 26, 13, 21, 31));
      expect(cert.notAfter, DateTime.utc(2036, 12, 23, 13, 21, 31));
      expect(cert.publicKeyDescription, 'ECDSA P-256 (prime256v1)');
      expect(cert.signatureAlgorithmOid, '1.2.840.10045.4.3.2');
      expect(
        cert.sha256Thumbprint,
        '4728a2f24c61b833365e98cd8b6ddff9bbf9a5d5233ac2389669a58084aaed0f',
      );
    });

    test('CmsCertificate.isValidAt учитывает границы срока действия', () {
      final cert = CmsInspector.parseCertificate(_fixture('rsa-cert.pem'));
      final start = cert.notBefore!;
      final end = cert.notAfter!;
      expect(cert.isValidAt(start), isTrue);
      expect(cert.isValidAt(end), isTrue);
      expect(cert.isValidAt(DateTime.utc(2030, 6, 1)), isTrue);
      expect(
        cert.isValidAt(start.subtract(const Duration(seconds: 1))),
        isFalse,
      );
      expect(cert.isValidAt(end.add(const Duration(seconds: 1))), isFalse);
      expect(cert.isValidAt(DateTime.utc(2020, 1, 1)), isFalse);
      expect(cert.isValidAt(DateTime.utc(2050, 1, 1)), isFalse);
      // Локальное время приводится к UTC.
      expect(cert.isValidAt(DateTime.utc(2030, 6, 1).toLocal()), isTrue);
    });

    test('parseCertificate: BMPString, TeletexString, GeneralizedTime и неизвестный OID', () {
      final cert = CmsInspector.parseCertificate(_buildSyntheticBmpCert());
      expect(cert.commonName, 'Иванов Иван');
      expect(cert.organization, 'ООО Тест');
      expect(cert.inn, '7707083893');
      expect(cert.subject['CN'], <String>['Иванов Иван']);
      expect(cert.subject['INN'], <String>['7707083893']);
      expect(cert.subject['1.2.3.4.5'], <String>['значение']);
      expect(cert.issuer['CN'], <String>['Иванов Иван']);
      expect(cert.serialHex, '2A');
      expect(cert.notBefore, DateTime.utc(2026, 1, 1));
      expect(cert.notAfter, DateTime.utc(2036, 1, 1));
      expect(cert.publicKeyDescription, 'RSA 57 бит');
      expect(cert.signatureAlgorithmOid, '1.2.840.113549.1.1.11');
      expect(cert.sha256Thumbprint, hasLength(64));
      expect(cert.spkiDer, isNotEmpty);
      expect(cert.certDer, equals(_buildSyntheticBmpCert()));
    });

    test(
      'parseCertificate отклоняет мусор, обрезанные данные и не-сертификат',
      () {
        expect(
          () =>
              CmsInspector.parseCertificate(Uint8List.fromList(<int>[1, 2, 3])),
          throwsFormatException,
        );
        expect(
          () => CmsInspector.parseCertificate(Uint8List(0)),
          throwsFormatException,
        );
        expect(
          () => CmsInspector.parseCertificate(_fixture('detached.p7s')),
          throwsFormatException,
        );
        final der = CmsInspector.decodePemOrDer(_fixture('rsa-cert.pem'));
        expect(
          () => CmsInspector.parseCertificate(
            Uint8List.sublistView(der, 0, der.length - 30),
          ),
          throwsFormatException,
        );
      },
    );
  });

  group('CMS SignedData', () {
    test('detached DER .p7s: RSA SHA-256 действительна', () {
      final result = CmsInspector.inspect(
        cmsBytes: _fixture('detached.p7s'),
        detachedContent: _document,
      );
      expect(result.detached, isTrue);
      expect(result.contentTypeOid, _dataOid);
      expect(result.certificateCount, 1);
      expect(result.certificates, hasLength(1));
      expect(result.certificates.single.commonName, 'Иванов Иван Иванович');
      expect(result.signers, hasLength(1));
      final signer = result.signers.single;
      expect(signer.index, 0);
      expect(signer.status, 'valid');
      expect(signer.error, isNull);
      expect(signer.contentDigestValid, isTrue);
      expect(signer.signatureValid, isTrue);
      expect(signer.certificateIndex, 0);
      expect(signer.digestAlgorithm, 'SHA-256');
      expect(signer.signatureAlgorithm, 'RSA PKCS#1 v1.5');
      expect(signer.commonName, 'Иванов Иван Иванович');
      expect(signer.organization, 'ООО «ОмниФорж»');
      expect(signer.inn, '7707083893');
      expect(signer.ogrn, '1027700132195');
      expect(signer.snils, '12345678901');
      expect(signer.email, 'ivanov@example.com');
      expect(signer.serialHex, '1122334455667788');
      expect(signer.notBefore, DateTime.utc(2026, 12, 26, 13, 21, 15));
      expect(signer.notAfter, DateTime.utc(2036, 12, 23, 13, 21, 15));
      expect(result.allValid, isTrue);
      expect(result.anyValid, isTrue);
    });

    test('detached .sig (копия) и PEM дают валидный результат', () {
      final sig = CmsInspector.inspect(
        cmsBytes: _fixture('detached.sig'),
        detachedContent: _document,
      );
      final pem = CmsInspector.inspect(
        cmsBytes: _fixture('detached.pem'),
        detachedContent: _document,
      );
      expect(_fixture('detached.sig'), equals(_fixture('detached.p7s')));
      expect(sig.allValid, isTrue);
      expect(pem.allValid, isTrue);
      expect(pem.detached, isTrue);
      expect(pem.signers.single.status, 'valid');
      expect(pem.signers.single.commonName, 'Иванов Иван Иванович');
    });

    test('attached (-nodetach): используется встроенный eContent', () {
      final attached = _fixture('attached.p7s');
      final result = CmsInspector.inspect(cmsBytes: attached);
      expect(result.detached, isFalse);
      expect(result.contentTypeOid, _dataOid);
      expect(result.certificateCount, 1);
      expect(result.allValid, isTrue);
      final signer = result.signers.single;
      expect(signer.status, 'valid');
      expect(signer.contentDigestValid, isTrue);
      expect(signer.signatureValid, isTrue);

      // Для attached CMS переданный detachedContent игнорируется.
      final withOtherContent = CmsInspector.inspect(
        cmsBytes: attached,
        detachedContent: Uint8List.fromList(utf8.encode('другой документ')),
      );
      expect(withOtherContent.allValid, isTrue);
    });

    test('-noattr: подпись проверяется по содержимому напрямую', () {
      final result = CmsInspector.inspect(
        cmsBytes: _fixture('noattr.p7s'),
        detachedContent: _document,
      );
      expect(result.detached, isTrue);
      expect(result.allValid, isTrue);
      final signer = result.signers.single;
      expect(signer.status, 'valid');
      expect(signer.contentDigestValid, isNull);
      expect(signer.signatureValid, isTrue);
      expect(signer.digestAlgorithm, 'SHA-256');
      expect(signer.signatureAlgorithm, 'RSA PKCS#1 v1.5');

      final tampered = _clone(_document);
      tampered[tampered.length ~/ 2] ^= 0x01;
      final invalid = CmsInspector.inspect(
        cmsBytes: _fixture('noattr.p7s'),
        detachedContent: tampered,
      );
      expect(invalid.signers.single.status, 'invalid');
      expect(invalid.signers.single.contentDigestValid, isNull);
      expect(invalid.signers.single.signatureValid, isFalse);
      expect(invalid.signers.single.error, contains('подпись'));
      expect(invalid.allValid, isFalse);
    });

    test('SHA-384: подпись действительна', () {
      final result = CmsInspector.inspect(
        cmsBytes: _fixture('sha384.p7s'),
        detachedContent: _document,
      );
      expect(result.allValid, isTrue);
      final signer = result.signers.single;
      expect(signer.digestAlgorithm, 'SHA-384');
      expect(signer.signatureAlgorithm, 'RSA PKCS#1 v1.5');
      expect(signer.contentDigestValid, isTrue);
      expect(signer.signatureValid, isTrue);
    });

    test('SHA-512: подпись действительна', () {
      final result = CmsInspector.inspect(
        cmsBytes: _fixture('sha512.p7s'),
        detachedContent: _document,
      );
      expect(result.allValid, isTrue);
      final signer = result.signers.single;
      expect(signer.digestAlgorithm, 'SHA-512');
      expect(signer.contentDigestValid, isTrue);
      expect(signer.signatureValid, isTrue);
    });

    test('RSA-PSS SHA-256 (saltLength 32): подпись действительна', () {
      final result = CmsInspector.inspect(
        cmsBytes: _fixture('pss.p7s'),
        detachedContent: _document,
      );
      expect(result.allValid, isTrue);
      final signer = result.signers.single;
      expect(signer.status, 'valid');
      expect(signer.digestAlgorithm, 'SHA-256');
      expect(signer.signatureAlgorithm, 'RSA-PSS');
      expect(signer.contentDigestValid, isTrue);
      expect(signer.signatureValid, isTrue);
    });

    test('ECDSA P-256 SHA-256: подпись действительна', () {
      final result = CmsInspector.inspect(
        cmsBytes: _fixture('ec-sha256.p7s'),
        detachedContent: _document,
      );
      expect(result.detached, isTrue);
      expect(result.certificateCount, 1);
      expect(result.allValid, isTrue);
      final signer = result.signers.single;
      expect(signer.status, 'valid');
      expect(signer.digestAlgorithm, 'SHA-256');
      expect(signer.signatureAlgorithm, 'ECDSA');
      expect(signer.contentDigestValid, isTrue);
      expect(signer.signatureValid, isTrue);
      expect(signer.commonName, 'Петров Пётр Петрович');
      expect(signer.organization, 'ИП Петров');
      expect(signer.inn, '7807083894');
      expect(signer.ogrn, isNull);
      expect(signer.snils, '10987654321');
      expect(signer.email, 'petrov@example.com');
      expect(signer.serialHex, '2233445566778899');
      expect(
        result.certificates.single.publicKeyDescription,
        'ECDSA P-256 (prime256v1)',
      );
    });

    test('ECDSA P-256 SHA-384: подпись действительна', () {
      final result = CmsInspector.inspect(
        cmsBytes: _fixture('ec-sha384.p7s'),
        detachedContent: _document,
      );
      expect(result.allValid, isTrue);
      final signer = result.signers.single;
      expect(signer.digestAlgorithm, 'SHA-384');
      expect(signer.signatureAlgorithm, 'ECDSA');
      expect(signer.contentDigestValid, isTrue);
      expect(signer.signatureValid, isTrue);
      expect(signer.commonName, 'Петров Пётр Петрович');
    });

    test('multi-signer: RSA + ECDSA оба действительны', () {
      final result = CmsInspector.inspect(
        cmsBytes: _fixture('multi.p7s'),
        detachedContent: _document,
      );
      expect(result.detached, isTrue);
      expect(result.certificateCount, 2);
      expect(result.certificates, hasLength(2));
      expect(result.signers, hasLength(2));
      expect(result.allValid, isTrue);
      expect(result.anyValid, isTrue);
      expect(result.signers[0].index, 0);
      expect(result.signers[1].index, 1);
      expect(result.signers.every((s) => s.status == 'valid'), isTrue);
      expect(result.signers.map((s) => s.commonName).toSet(), <String>{
        'Иванов Иван Иванович',
        'Петров Пётр Петрович',
      });
      expect(result.signers.map((s) => s.signatureAlgorithm).toSet(), <String>{
        'RSA PKCS#1 v1.5',
        'ECDSA',
      });
      expect(result.signers.map((s) => s.certificateIndex).toSet(), <int?>{
        0,
        1,
      });
      expect(result.signers.every((s) => s.contentDigestValid == true), isTrue);
      expect(result.signers.every((s) => s.signatureValid == true), isTrue);
    });

    test(
      'подписант по subjectKeyIdentifier (-keyid) находится и проверяется',
      () {
        final result = CmsInspector.inspect(
          cmsBytes: _fixture('keyid.p7s'),
          detachedContent: _document,
        );
        expect(result.allValid, isTrue);
        final signer = result.signers.single;
        expect(signer.status, 'valid');
        expect(signer.certificateIndex, 0);
        expect(signer.commonName, 'Иванов Иван Иванович');
        expect(signer.serialHex, '1122334455667788');
      },
    );

    test('изменённый документ → invalid (несовпадение messageDigest)', () {
      final tampered = _clone(_document);
      tampered[10] ^= 0xFF;
      final result = CmsInspector.inspect(
        cmsBytes: _fixture('detached.p7s'),
        detachedContent: tampered,
      );
      final signer = result.signers.single;
      expect(signer.status, 'invalid');
      expect(signer.contentDigestValid, isFalse);
      expect(signer.signatureValid, isTrue);
      expect(signer.error, contains('messageDigest'));
      expect(result.allValid, isFalse);
      expect(result.anyValid, isFalse);
    });

    test('изменённая подпись → invalid', () {
      final cms = _clone(_fixture('detached.p7s'));
      cms[cms.length - 1] ^= 0x01;
      final result = CmsInspector.inspect(
        cmsBytes: cms,
        detachedContent: _document,
      );
      final signer = result.signers.single;
      expect(signer.status, 'invalid');
      expect(signer.contentDigestValid, isTrue);
      expect(signer.signatureValid, isFalse);
      expect(signer.error, contains('подпись'));
      expect(result.allValid, isFalse);
      expect(result.anyValid, isFalse);
    });

    test('повреждённая подпись ECDSA → invalid', () {
      final cms = _clone(_fixture('ec-sha256.p7s'));
      cms[cms.length - 1] ^= 0x01;
      final result = CmsInspector.inspect(
        cmsBytes: cms,
        detachedContent: _document,
      );
      final signer = result.signers.single;
      expect(signer.status, 'invalid');
      expect(signer.signatureValid, isFalse);
      expect(result.allValid, isFalse);
    });

    test('detached без содержимого → no-content', () {
      final result = CmsInspector.inspect(cmsBytes: _fixture('detached.p7s'));
      expect(result.detached, isTrue);
      final signer = result.signers.single;
      expect(signer.status, 'no-content');
      expect(signer.contentDigestValid, isNull);
      expect(signer.signatureValid, isNull);
      expect(signer.error, isNotNull);
      expect(signer.certificateIndex, 0);
      expect(signer.commonName, 'Иванов Иван Иванович');
      expect(signer.digestAlgorithm, 'SHA-256');
      expect(signer.signatureAlgorithm, 'RSA PKCS#1 v1.5');
      expect(result.allValid, isFalse);
      expect(result.anyValid, isFalse);
    });

    test('-nocerts → no-certificate', () {
      final result = CmsInspector.inspect(
        cmsBytes: _fixture('nocerts.p7s'),
        detachedContent: _document,
      );
      expect(result.detached, isTrue);
      expect(result.certificateCount, 0);
      expect(result.certificates, isEmpty);
      final signer = result.signers.single;
      expect(signer.status, 'no-certificate');
      expect(signer.certificateIndex, isNull);
      expect(signer.commonName, isNull);
      expect(signer.serialHex, isNull);
      expect(signer.contentDigestValid, isNull);
      expect(signer.signatureValid, isNull);
      expect(signer.digestAlgorithm, 'SHA-256');
      expect(signer.signatureAlgorithm, 'RSA PKCS#1 v1.5');
      expect(signer.error, contains('Сертификат'));
      expect(result.allValid, isFalse);
      expect(result.anyValid, isFalse);
    });

    test('хвостовые нули после DER (PDF /Contents) допускаются', () {
      final cms = _fixture('detached.p7s');
      final padded = Uint8List(cms.length + 32)..setRange(0, cms.length, cms);
      final result = CmsInspector.inspect(
        cmsBytes: padded,
        detachedContent: _document,
      );
      expect(result.allValid, isTrue);
      expect(result.signers.single.status, 'valid');
    });

    test(
      'inspectDetachedRanges: содержимое собирается из диапазонов ByteRange',
      () {
        final cms = _fixture('detached.p7s');
        final paddedCms = Uint8List(cms.length + 16)
          ..setRange(0, cms.length, cms);
        final split = _document.length ~/ 2;
        final prefix = Uint8List.sublistView(_document, 0, split);
        final suffix = Uint8List.sublistView(_document, split);
        final fullFile = BytesBuilder(copy: false)
          ..add(prefix)
          ..add(paddedCms)
          ..add(suffix);
        final file = fullFile.takeBytes();
        final result = CmsInspector.inspectDetachedRanges(
          fullFile: file,
          byteRanges: <int>[
            0,
            prefix.length,
            prefix.length + paddedCms.length,
            suffix.length,
          ],
          cmsContents: paddedCms,
        );
        expect(result.detached, isTrue);
        expect(result.allValid, isTrue);
        expect(result.signers.single.status, 'valid');
      },
    );

    test('inspectDetachedRanges отклоняет некорректные диапазоны', () {
      final cms = _fixture('detached.p7s');
      expect(
        () => CmsInspector.inspectDetachedRanges(
          fullFile: _document,
          byteRanges: <int>[0, 10, 20],
          cmsContents: cms,
        ),
        throwsFormatException,
      );
      expect(
        () => CmsInspector.inspectDetachedRanges(
          fullFile: _document,
          byteRanges: <int>[],
          cmsContents: cms,
        ),
        throwsFormatException,
      );
      expect(
        () => CmsInspector.inspectDetachedRanges(
          fullFile: _document,
          byteRanges: <int>[0, _document.length + 1, 0, 0],
          cmsContents: cms,
        ),
        throwsFormatException,
      );
      expect(
        () => CmsInspector.inspectDetachedRanges(
          fullFile: _document,
          byteRanges: <int>[-1, 4],
          cmsContents: cms,
        ),
        throwsFormatException,
      );
    });

    test('мусор, пустые и усечённые данные → FormatException', () {
      expect(
        () =>
            CmsInspector.inspect(cmsBytes: Uint8List.fromList(<int>[1, 2, 3])),
        throwsFormatException,
      );
      expect(
        () => CmsInspector.inspect(cmsBytes: Uint8List(0)),
        throwsFormatException,
      );
      expect(
        () => CmsInspector.inspect(
          cmsBytes: Uint8List.fromList(utf8.encode('not a cms')),
        ),
        throwsFormatException,
      );
      final cms = _fixture('detached.p7s');
      expect(
        () => CmsInspector.inspect(
          cmsBytes: Uint8List.sublistView(cms, 0, cms.length - 20),
          detachedContent: _document,
        ),
        throwsFormatException,
      );
      expect(
        () => CmsInspector.inspect(
          cmsBytes: Uint8List.fromList(<int>[0x30, 0x82, 0x01]),
          detachedContent: _document,
        ),
        throwsFormatException,
      );
    });

    test('ГОСТ OID алгоритма подписи → unsupported', () {
      final cms = _buildMinimalSignedDataCms(
        digestOid: '2.16.840.1.101.3.4.2.1',
        signatureOid: '1.2.643.7.1.1.1.1',
      );
      final result = CmsInspector.inspect(
        cmsBytes: cms,
        detachedContent: Uint8List.fromList(<int>[1, 2, 3]),
      );
      expect(result.detached, isTrue);
      expect(result.contentTypeOid, _dataOid);
      final signer = result.signers.single;
      expect(signer.status, 'unsupported');
      expect(signer.digestAlgorithm, 'SHA-256');
      expect(signer.signatureAlgorithm, contains('ГОСТ'));
      expect(signer.error, isNotNull);
      expect(signer.contentDigestValid, isNull);
      expect(signer.signatureValid, isNull);
      expect(result.allValid, isFalse);
      expect(result.anyValid, isFalse);
    });

    test('ГОСТ OID алгоритма хеширования → unsupported', () {
      final cms = _buildMinimalSignedDataCms(
        digestOid: '1.2.643.7.1.1.2.2',
        signatureOid: '1.2.840.113549.1.1.1',
      );
      final result = CmsInspector.inspect(
        cmsBytes: cms,
        detachedContent: Uint8List.fromList(<int>[1, 2, 3]),
      );
      final signer = result.signers.single;
      expect(signer.status, 'unsupported');
      expect(signer.digestAlgorithm, contains('ГОСТ'));
      expect(signer.error, contains('Неподдерживаемый алгоритм хеширования'));
      expect(result.allValid, isFalse);
    });

    test('ContentInfo не-SignedData → результат с error подписанта', () {
      final result = CmsInspector.inspect(cmsBytes: _buildNonSignedDataCms());
      expect(result.detached, isFalse);
      expect(result.contentTypeOid, '1.2.840.113549.1.7.3');
      expect(result.certificateCount, 0);
      expect(result.certificates, isEmpty);
      expect(result.signers, hasLength(1));
      expect(result.signers.single.status, 'error');
      expect(result.signers.single.error, contains('SignedData'));
      expect(result.allValid, isFalse);
      expect(result.anyValid, isFalse);
    });
  });
}
