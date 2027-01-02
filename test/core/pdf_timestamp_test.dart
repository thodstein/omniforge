import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:omniforge/core/crypto/cms_inspector.dart';
import 'package:omniforge/core/pdf/der_codec.dart';
import 'package:omniforge/core/pdf/pades_signer.dart';
import 'package:omniforge/core/pdf/pdf_signature_extractor.dart';
import 'package:omniforge/core/pdf/pdf_timestamp.dart';
import 'package:omniforge/core/security/api_tls.dart';

String _minimalPdf() {
  final buffer = StringBuffer('%PDF-1.7\n');
  final offsets = <int>[];
  void addObject(int number, String body) {
    offsets.add(buffer.length);
    buffer
      ..write('$number 0 obj\n')
      ..write(body)
      ..write('\nendobj\n');
  }

  addObject(1, '<< /Type /Catalog /Pages 2 0 R >>');
  addObject(2, '<< /Type /Pages /Kids [3 0 R] /Count 1 >>');
  addObject(3, '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] >>');
  final xrefOffset = buffer.length;
  buffer.write('xref\n0 4\n0000000000 65535 f \n');
  for (final offset in offsets) {
    buffer.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  buffer
    ..write('trailer\n<< /Size 4 /Root 1 0 R >>\n')
    ..write('startxref\n$xrefOffset\n%%EOF\n');
  return buffer.toString();
}

Uint8List _buildTstInfo({
  required Uint8List hashAlgorithmDer,
  required Uint8List messageImprint,
  required BigInt nonce,
  String genTime = '20270102123045Z',
  String policyOid = '1.2.3.4.5',
  BigInt? serial,
}) {
  return Der.sequence(<List<int>>[
    Der.integer(BigInt.one),
    Der.oid(policyOid),
    Der.sequence(<List<int>>[
      hashAlgorithmDer,
      Der.octetString(messageImprint),
    ]),
    Der.integer(serial ?? BigInt.from(42)),
    Der.encodeTlv(Der.tagGeneralizedTime, ascii.encode(genTime)),
    Der.integer(nonce),
  ]);
}

Uint8List _buildTimestampToken(Uint8List tstInfoDer) {
  final signedData = Der.sequence(<List<int>>[
    Der.integer(BigInt.one),
    Der.setOf(const <List<int>>[]),
    Der.sequence(<List<int>>[
      Der.oid(TimestampClient.tstInfoOid),
      Der.explicitContext(0, Der.octetString(tstInfoDer)),
    ]),
    Der.setOf(const <List<int>>[]),
  ]);
  return Der.sequence(<List<int>>[
    Der.oid(TimestampClient.signedDataOid),
    Der.explicitContext(0, signedData),
  ]);
}

Uint8List _buildTimeStampResp({
  required int status,
  Uint8List? tokenDer,
  int? failBitIndex,
  List<String> statusStrings = const <String>[],
}) {
  final statusInfo = <List<int>>[
    Der.integer(BigInt.from(status)),
    if (statusStrings.isNotEmpty)
      Der.sequence(<List<int>>[
        for (final text in statusStrings)
          Der.encodeTlv(0x0C, utf8.encode(text)),
      ]),
    if (failBitIndex != null)
      Der.bitString(
        Uint8List.fromList(<int>[0x80 >> failBitIndex]),
        unusedBits: 7 - failBitIndex,
      ),
  ];
  return Der.sequence(<List<int>>[Der.sequence(statusInfo), ?tokenDer]);
}

({BigInt nonce, Uint8List imprint, Uint8List hashAlgorithmDer, bool certReq})
_parseRequest(Uint8List requestDer) {
  final root = Der.parse(requestDer);
  expect(root.tag, Der.tagSequence);
  final parts = root.children();
  expect(Der.readInteger(parts[0].value), BigInt.one);
  final imprintParts = parts[1].children();
  final hashAlgorithmDer = Uint8List.fromList(imprintParts[0].bytes);
  expect(
    Der.readOid(imprintParts[0].children()[0].value),
    TimestampClient.hashSha256Oid,
  );
  final imprint = Uint8List.fromList(imprintParts[1].octetStringValue());
  final nonce = Der.readInteger(parts[2].value);
  final certReq = parts.length > 3 && parts[3].tag == Der.tagBoolean;
  return (
    nonce: nonce,
    imprint: imprint,
    hashAlgorithmDer: hashAlgorithmDer,
    certReq: certReq,
  );
}

bool _containsSubsequence(Uint8List haystack, List<int> needle) {
  if (needle.isEmpty || needle.length > haystack.length) return false;
  outer:
  for (var i = 0; i <= haystack.length - needle.length; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) continue outer;
    }
    return true;
  }
  return false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const tsaUrl = 'https://tsa.example.test/tsp';
  final data = Uint8List.fromList(utf8.encode('document bytes to timestamp'));

  Uint8List responseForRequest(Uint8List requestBody) {
    final parsed = _parseRequest(requestBody);
    final knownNonce = parsed.nonce;
    final tstInfo = _buildTstInfo(
      hashAlgorithmDer: parsed.hashAlgorithmDer,
      messageImprint: parsed.imprint,
      nonce: knownNonce,
    );
    return _buildTimeStampResp(
      status: 0,
      tokenDer: _buildTimestampToken(tstInfo),
    );
  }

  group('TimestampClient', () {
    test(
      'строит TimeStampReq и разбирает TimeStampResp (MockClient)',
      () async {
        late Map<String, String> capturedHeaders;
        var calls = 0;
        final mock = MockClient((request) async {
          calls++;
          expect(request.method, 'POST');
          expect(request.url.toString(), tsaUrl);
          capturedHeaders = request.headers;
          final parsed = _parseRequest(request.bodyBytes);
          expect(parsed.certReq, isTrue);
          expect(parsed.nonce.bitLength, greaterThanOrEqualTo(64));
          expect(
            parsed.imprint,
            equals(Uint8List.fromList(crypto.sha256.convert(data).bytes)),
          );
          final response = responseForRequest(request.bodyBytes);
          return http.Response.bytes(
            response,
            200,
            headers: const <String, String>{
              'content-type': 'application/timestamp-reply',
            },
          );
        });
        final client = TimestampClient(client: mock);
        final token = await client.request(Uri.parse(tsaUrl), data: data);
        expect(calls, 1);
        final contentTypeHeader = capturedHeaders.entries
            .where((entry) => entry.key.toLowerCase() == 'content-type')
            .map((entry) => entry.value)
            .firstOrNull;
        expect(contentTypeHeader, TimestampClient.contentType);
        expect(token.status, 0);
        expect(token.policyOid, '1.2.3.4.5');
        expect(token.genTime, DateTime.utc(2027, 1, 2, 12, 30, 45));
        expect(
          token.messageImprint,
          equals(Uint8List.fromList(crypto.sha256.convert(data).bytes)),
        );
        expect(token.hashAlgorithmOid, TimestampClient.hashSha256Oid);
        expect(token.nonce.bitLength, greaterThanOrEqualTo(64));
        final parsedTst = TimestampClient.parseTstInfo(token.tstInfoDer);
        expect(parsedTst.policyOid, '1.2.3.4.5');
        expect(parsedTst.nonce, token.nonce);
        expect(parsedTst.genTime, token.genTime);
        expect(token.tokenDer.first, Der.tagSequence);
        expect(
          TimestampClient.parseResponse(
            _buildTimeStampResp(
              status: 1,
              tokenDer: _buildTimestampToken(
                _buildTstInfo(
                  hashAlgorithmDer: Der.sequence(<List<int>>[
                    Der.oid(TimestampClient.hashSha256Oid),
                    Der.nullValue(),
                  ]),
                  messageImprint: Uint8List.fromList(<int>[1, 2, 3]),
                  nonce: BigInt.parse('12345678901234567890'),
                ),
              ),
            ),
            expectedNonce: BigInt.parse('12345678901234567890'),
            expectedMessageImprint: Uint8List.fromList(<int>[1, 2, 3]),
            expectedHashAlgorithmOid: TimestampClient.hashSha256Oid,
          ).status,
          1,
        );
      },
    );

    test('отклоняет неверный nonce, imprint, алгоритм и статус', () {
      final parsed = _parseRequest(
        TimestampClient.buildRequestDer(
          messageImprint: Uint8List.fromList(crypto.sha256.convert(data).bytes),
          nonce: BigInt.parse('123456789012345678901'),
        ),
      );
      final validTst = _buildTstInfo(
        hashAlgorithmDer: parsed.hashAlgorithmDer,
        messageImprint: parsed.imprint,
        nonce: parsed.nonce,
      );
      final validResp = _buildTimeStampResp(
        status: 0,
        tokenDer: _buildTimestampToken(validTst),
      );

      expect(
        () => TimestampClient.parseResponse(
          validResp,
          expectedNonce: BigInt.parse('999'),
          expectedMessageImprint: parsed.imprint,
          expectedHashAlgorithmOid: TimestampClient.hashSha256Oid,
        ),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('Nonce'),
          ),
        ),
      );

      final wrongImprintResp = _buildTimeStampResp(
        status: 0,
        tokenDer: _buildTimestampToken(
          _buildTstInfo(
            hashAlgorithmDer: parsed.hashAlgorithmDer,
            messageImprint: Uint8List.fromList(<int>[9, 9, 9]),
            nonce: parsed.nonce,
          ),
        ),
      );
      expect(
        () => TimestampClient.parseResponse(
          wrongImprintResp,
          expectedNonce: parsed.nonce,
          expectedMessageImprint: parsed.imprint,
          expectedHashAlgorithmOid: TimestampClient.hashSha256Oid,
        ),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('Отпечаток сообщения'),
          ),
        ),
      );

      final wrongAlgResp = _buildTimeStampResp(
        status: 0,
        tokenDer: _buildTimestampToken(
          _buildTstInfo(
            hashAlgorithmDer: Der.sequence(<List<int>>[
              Der.oid(TimestampClient.hashSha1Oid),
              Der.nullValue(),
            ]),
            messageImprint: parsed.imprint,
            nonce: parsed.nonce,
          ),
        ),
      );
      expect(
        () => TimestampClient.parseResponse(
          wrongAlgResp,
          expectedNonce: parsed.nonce,
          expectedMessageImprint: parsed.imprint,
          expectedHashAlgorithmOid: TimestampClient.hashSha256Oid,
        ),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('Алгоритм хеширования'),
          ),
        ),
      );

      final rejected = _buildTimeStampResp(
        status: 2,
        failBitIndex: 1,
        statusStrings: const <String>['Отклонено TSA'],
      );
      expect(
        () => TimestampClient.parseResponse(
          rejected,
          expectedNonce: parsed.nonce,
          expectedMessageImprint: parsed.imprint,
          expectedHashAlgorithmOid: TimestampClient.hashSha256Oid,
        ),
        throwsA(
          isA<TimestampException>().having(
            (error) => error.message,
            'message',
            allOf(contains('отклонила'), contains('некорректный запрос')),
          ),
        ),
      );

      final grantedWithoutToken = _buildTimeStampResp(status: 0);
      expect(
        () => TimestampClient.parseResponse(
          grantedWithoutToken,
          expectedNonce: parsed.nonce,
          expectedMessageImprint: parsed.imprint,
          expectedHashAlgorithmOid: TimestampClient.hashSha256Oid,
        ),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('не содержит токена'),
          ),
        ),
      );

      expect(
        () => TimestampClient.parseResponse(
          Uint8List.fromList(<int>[0x05, 0x00]),
          expectedNonce: parsed.nonce,
          expectedMessageImprint: parsed.imprint,
        ),
        throwsA(isA<FormatException>()),
      );
    });

    test(
      'ошибки транспорта: HTTP, таймаут, мусор, URL, пустые данные',
      () async {
        final http500 = TimestampClient(
          client: MockClient((request) async => http.Response('error', 500)),
        );
        await expectLater(
          http500.request(Uri.parse(tsaUrl), data: data),
          throwsA(
            isA<TimestampException>().having(
              (error) => error.message,
              'message',
              contains('HTTP 500'),
            ),
          ),
        );

        final slow = TimestampClient(
          client: MockClient((request) async {
            await Future<void>.delayed(const Duration(milliseconds: 250));
            return http.Response('', 200);
          }),
          timeout: const Duration(milliseconds: 15),
        );
        await expectLater(
          slow.request(Uri.parse(tsaUrl), data: data),
          throwsA(
            isA<TimestampException>().having(
              (error) => error.message,
              'message',
              contains('не ответила'),
            ),
          ),
        );

        final garbage = TimestampClient(
          client: MockClient(
            (request) async =>
                http.Response.bytes(<int>[0x30, 0x05, 0x01], 200),
          ),
        );
        await expectLater(
          garbage.request(Uri.parse(tsaUrl), data: data),
          throwsA(
            isA<TimestampException>().having(
              (error) => error.message,
              'message',
              contains('Некорректный ответ'),
            ),
          ),
        );

        final wrongNonce = TimestampClient(
          client: MockClient((request) async {
            final parsed = _parseRequest(request.bodyBytes);
            final response = _buildTimeStampResp(
              status: 0,
              tokenDer: _buildTimestampToken(
                _buildTstInfo(
                  hashAlgorithmDer: parsed.hashAlgorithmDer,
                  messageImprint: parsed.imprint,
                  nonce: parsed.nonce + BigInt.one,
                ),
              ),
            );
            return http.Response.bytes(response, 200);
          }),
        );
        await expectLater(
          wrongNonce.request(Uri.parse(tsaUrl), data: data),
          throwsA(
            isA<TimestampException>().having(
              (error) => error.message,
              'message',
              contains('Nonce'),
            ),
          ),
        );

        final rejecting = TimestampClient(
          client: MockClient(
            (request) async => http.Response.bytes(
              _buildTimeStampResp(status: 2, failBitIndex: 3),
              200,
            ),
          ),
        );
        await expectLater(
          rejecting.request(Uri.parse(tsaUrl), data: data),
          throwsA(
            isA<TimestampException>().having(
              (error) => error.message,
              'message',
              contains('неподдерживаемая политика'),
            ),
          ),
        );

        final client = TimestampClient(
          client: MockClient((request) async {
            fail('Сетевой запрос не должен выполняться');
          }),
        );
        await expectLater(
          client.request(Uri.parse('ftp://tsa.example.test/'), data: data),
          throwsA(isA<TimestampException>()),
        );
        await expectLater(
          client.request(Uri.parse(tsaUrl), data: Uint8List(0)),
          throwsA(isA<TimestampException>()),
        );
      },
    );
  });

  group('PAdES + RFC 3161', () {
    test(
      'встраивает токен TSA как unsigned-атрибут и подпись валидна',
      () async {
        final creds = await generateApiTlsCertificate(
          commonName: 'TSA Test Signer',
          organization: 'OmniForge TSA',
          validityDays: 30,
        );
        final identity = PadesCredentialLoader.load(
          certOrStoreBytes: Uint8List.fromList(
            utf8.encode(creds.certificatePem),
          ),
          privateKeyBytes: Uint8List.fromList(utf8.encode(creds.privateKeyPem)),
        );
        late Uint8List issuedTokenDer;
        var requests = 0;
        final mock = MockClient((request) async {
          requests++;
          expect(request.headers['content-type'], TimestampClient.contentType);
          final parsed = _parseRequest(request.bodyBytes);
          final tstInfo = _buildTstInfo(
            hashAlgorithmDer: parsed.hashAlgorithmDer,
            messageImprint: parsed.imprint,
            nonce: parsed.nonce,
            genTime: '20270102101530Z',
          );
          issuedTokenDer = _buildTimestampToken(tstInfo);
          return http.Response.bytes(
            _buildTimeStampResp(status: 0, tokenDer: issuedTokenDer),
            200,
          );
        });
        final result = await PadesSigner.sign(
          pdfBytes: Uint8List.fromList(utf8.encode(_minimalPdf())),
          identity: identity,
          options: const PadesSignOptions(
            timestampUrl: tsaUrl,
            reason: 'Метка времени',
          ),
          timestampClient: TimestampClient(
            client: mock,
            random: Random(42),
            timeout: const Duration(seconds: 5),
          ),
        );
        expect(requests, 1);
        expect(result.timestamped, isTrue);
        expect(result.timestampUrl, tsaUrl);
        expect(result.timestampGenTime, '2027-01-02T10:15:30.000Z');

        // Токен встроен в unsignedAttrs [1] SignerInfo как
        // id-aa-signatureTimeStampToken.
        final contentInfo = Der.parse(result.cmsBytes);
        final signedDataWrapper = contentInfo.children()[1];
        final signedData = Der.parse(signedDataWrapper.value);
        final signedDataParts = signedData.children();
        final signerInfos = signedDataParts.last;
        expect(signerInfos.tag, Der.tagSet);
        final signerInfo = signerInfos.children().single;
        final signerFields = signerInfo.children();
        final unsignedAttrs = signerFields.last;
        expect(unsignedAttrs.tag, 0xA1);
        final attribute = Der.parse(unsignedAttrs.value);
        final attrParts = attribute.children();
        expect(
          Der.readOid(attrParts[0].value),
          PadesSigner.signatureTimestampAttrOid,
        );
        final attrValues = attrParts[1].children();
        expect(attrValues, hasLength(1));
        expect(attrValues.single.bytes, equals(issuedTokenDer));

        // Подпись по-прежнему валидна через CmsInspector/PdfSignatureExtractor.
        final signatures = PdfSignatureExtractor.extract(result.pdfBytes);
        expect(signatures, hasLength(1));
        expect(signatures.single.fieldName, 'Signature1');
        final inspection = CmsInspector.inspectDetachedRanges(
          fullFile: result.pdfBytes,
          byteRanges: signatures.single.byteRange,
          cmsContents: signatures.single.contents,
        );
        expect(inspection.allValid, isTrue);
        expect(inspection.signers.single.commonName, 'TSA Test Signer');
        expect(inspection.signers.single.digestAlgorithm, 'SHA-256');
      },
    );

    test('отказ TSA даёт понятную ошибку подписания', () async {
      final creds = await generateApiTlsCertificate(
        commonName: 'TSA Failure Signer',
        organization: 'OmniForge TSA',
        validityDays: 30,
      );
      final identity = PadesCredentialLoader.load(
        certOrStoreBytes: Uint8List.fromList(utf8.encode(creds.certificatePem)),
        privateKeyBytes: Uint8List.fromList(utf8.encode(creds.privateKeyPem)),
      );
      final mock = MockClient(
        (request) async => http.Response.bytes(
          _buildTimeStampResp(status: 2, failBitIndex: 1),
          200,
        ),
      );
      await expectLater(
        PadesSigner.sign(
          pdfBytes: Uint8List.fromList(utf8.encode(_minimalPdf())),
          identity: identity,
          options: const PadesSignOptions(timestampUrl: tsaUrl),
          timestampClient: TimestampClient(client: mock),
        ),
        throwsA(
          isA<PadesSignException>().having(
            (error) => error.message,
            'message',
            allOf(contains('отклонила'), contains('некорректный запрос')),
          ),
        ),
      );
    });

    test('без timestampUrl переданный транспорт не используется', () async {
      final creds = await generateApiTlsCertificate(
        commonName: 'No TSA Signer',
        organization: 'OmniForge TSA',
        validityDays: 30,
      );
      final identity = PadesCredentialLoader.load(
        certOrStoreBytes: Uint8List.fromList(utf8.encode(creds.certificatePem)),
        privateKeyBytes: Uint8List.fromList(utf8.encode(creds.privateKeyPem)),
      );
      var networkCalls = 0;
      final client = TimestampClient(
        client: MockClient((request) async {
          networkCalls++;
          throw StateError('Сеть не должна использоваться');
        }),
      );
      final result = await PadesSigner.sign(
        pdfBytes: Uint8List.fromList(utf8.encode(_minimalPdf())),
        identity: identity,
        timestampClient: client,
      );
      expect(networkCalls, 0);
      expect(result.timestamped, isFalse);
      // В CMS нет OID атрибута метки времени.
      expect(
        _containsSubsequence(
          result.cmsBytes,
          Der.oid(PadesSigner.signatureTimestampAttrOid),
        ),
        isFalse,
      );
    });

    test('некорректный timestampUrl отклоняется до подписи', () async {
      final creds = await generateApiTlsCertificate(
        commonName: 'Bad URL Signer',
        organization: 'OmniForge TSA',
        validityDays: 30,
      );
      final identity = PadesCredentialLoader.load(
        certOrStoreBytes: Uint8List.fromList(utf8.encode(creds.certificatePem)),
        privateKeyBytes: Uint8List.fromList(utf8.encode(creds.privateKeyPem)),
      );
      await expectLater(
        PadesSigner.sign(
          pdfBytes: Uint8List.fromList(utf8.encode(_minimalPdf())),
          identity: identity,
          options: const PadesSignOptions(timestampUrl: 'not-a-url'),
        ),
        throwsA(
          isA<PadesSignException>().having(
            (error) => error.message,
            'message',
            contains('Некорректный адрес службы меток времени'),
          ),
        ),
      );
    });
  });
}
