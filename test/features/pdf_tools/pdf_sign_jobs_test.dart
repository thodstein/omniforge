import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart' show Pkcs12Utils;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/crypto/cms_inspector.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/pdf/der_codec.dart';
import 'package:omniforge/core/pdf/pdf_signature_extractor.dart';
import 'package:omniforge/core/pdf/pdf_timestamp.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/security/api_tls.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/engines/pdf/pdf_engine.dart';
import 'package:omniforge/features/pdf_tools/pdf_jobs.dart';
import 'package:path/path.dart' as p;

import '../../support/fake_pdf_engine.dart';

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

  addObject(
    1,
    '<< /Type /Catalog /Pages 2 0 R /Lang (ru-RU) '
    '/MarkInfo << /Marked true >> /StructTreeRoot 5 0 R '
    '/ViewerPreferences << /DisplayDocTitle true >> >>',
  );
  addObject(2, '<< /Type /Pages /Kids [3 0 R] /Count 1 /Tabs /S >>');
  addObject(3, '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] >>');
  addObject(5, '<< /Type /StructTreeRoot /K [6 0 R] >>');
  addObject(6, '<< /Type /Figure /Alt (Scheme) >>');
  final xrefOffset = buffer.length;
  buffer.write('xref\n0 7\n0000000000 65535 f \n');
  for (var number = 1; number <= 6; number++) {
    if (number == 4) {
      buffer.write('0000000000 65535 f \n');
    } else {
      final offset = number <= 3 ? offsets[number - 1] : offsets[number - 2];
      buffer.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
    }
  }
  buffer
    ..write('trailer\n<< /Size 7 /Root 1 0 R >>\n')
    ..write('startxref\n$xrefOffset\n%%EOF\n');
  return buffer.toString();
}

Uint8List _paddedWhitePngWithInk() {
  final image = img.Image(width: 32, height: 32, numChannels: 3);
  img.fill(image, color: img.ColorRgb8(255, 255, 255));
  img.fillRect(
    image,
    x1: 8,
    y1: 8,
    x2: 16,
    y2: 16,
    color: img.ColorRgb8(0, 0, 0),
  );
  return Uint8List.fromList(img.encodePng(image));
}

Uint8List _tsaResponse(Uint8List requestBytes) {
  final request = Der.parse(requestBytes);
  final parts = request.children();
  final imprintParts = parts[1].children();
  final hashAlgorithm = imprintParts[0];
  final imprint = imprintParts[1];
  final nonce = Der.readInteger(parts[2].value);
  final tstInfo = Der.sequence(<List<int>>[
    Der.integer(BigInt.one),
    Der.oid('1.2.3.4.5'),
    Der.sequence(<List<int>>[
      Uint8List.fromList(hashAlgorithm.bytes),
      Uint8List.fromList(imprint.bytes),
    ]),
    Der.integer(BigInt.one),
    Der.encodeTlv(Der.tagGeneralizedTime, ascii.encode('20270102090000Z')),
    Der.integer(nonce),
  ]);
  final signedData = Der.sequence(<List<int>>[
    Der.integer(BigInt.one),
    Der.setOf(const <List<int>>[]),
    Der.sequence(<List<int>>[
      Der.oid('1.2.840.113549.1.9.16.1.4'),
      Der.explicitContext(0, Der.octetString(tstInfo)),
    ]),
    Der.setOf(const <List<int>>[]),
  ]);
  final token = Der.sequence(<List<int>>[
    Der.oid('1.2.840.113549.1.7.2'),
    Der.explicitContext(0, signedData),
  ]);
  return Der.sequence(<List<int>>[
    Der.sequence(<List<int>>[Der.integer(BigInt.zero)]),
    token,
  ]);
}

class _BlankPagesEngine extends FakePdfEngine {
  _BlankPagesEngine({required this.blankPages, super.pageCount});

  final Set<int> blankPages;

  @override
  Future<String> extractText(
    File source, {
    String? password,
    int? pageIndex,
    CancellationToken? cancel,
  }) async {
    await super.extractText(
      source,
      password: password,
      pageIndex: pageIndex,
      cancel: cancel,
    );
    if (pageIndex != null && blankPages.contains(pageIndex)) return ' \n\f ';
    return 'Текст страницы ${pageIndex == null ? '' : pageIndex + 1}';
  }
}

class _Harness {
  _Harness._({
    required this.sandbox,
    required this.inputDir,
    required this.outputDir,
    required this.tempManager,
    required this.database,
    required this.queue,
    required this.engine,
  });

  final Directory sandbox;
  final Directory inputDir;
  final Directory outputDir;
  final TempFileManager tempManager;
  final AppDatabase database;
  final JobQueueService queue;
  final FakePdfEngine engine;
  int _counter = 0;

  static Future<_Harness> create({
    FakePdfEngine? engine,
    TimestampClient? timestampClient,
  }) async {
    final sandbox = await Directory.systemTemp.createTemp(
      'omniforge_pdf_sign_jobs_',
    );
    final inputDir = Directory(p.join(sandbox.path, 'input'))
      ..createSync(recursive: true);
    final outputDir = Directory(p.join(sandbox.path, 'output'))
      ..createSync(recursive: true);
    final tempManager = TempFileManager(
      Directory(p.join(sandbox.path, 'temp')),
    );
    final database = AppDatabase.memory();
    final fakeEngine = engine ?? FakePdfEngine();
    final queue = JobQueueService(
      database: database,
      tempFileManager: tempManager,
      maxConcurrent: 2,
    );
    registerPdfJobHandlers(queue, fakeEngine, timestampClient: timestampClient);
    return _Harness._(
      sandbox: sandbox,
      inputDir: inputDir,
      outputDir: outputDir,
      tempManager: tempManager,
      database: database,
      queue: queue,
      engine: fakeEngine,
    );
  }

  Future<File> writeFile(String name, List<int> bytes) async {
    final file = File(p.join(inputDir.path, name));
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  Future<Job> runJob(
    String kind,
    Map<String, Object?> input, {
    bool expectDone = true,
  }) async {
    final id = await queue.enqueue(
      JobRequest(kind: kind, input: input, id: 'pdfsign_${_counter++}'),
    );
    final deadline = DateTime.now().add(const Duration(seconds: 60));
    while (true) {
      final job = await database.jobById(id);
      if (job != null && JobStatus.finished.contains(job.status)) {
        if (expectDone) expect(job.status, JobStatus.done, reason: job.error);
        return job;
      }
      if (DateTime.now().isAfter(deadline)) {
        fail('Задание $id не завершилось вовремя');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  Future<List<JobLog>> logsOf(String jobId) async {
    await Future<void>.delayed(const Duration(milliseconds: 30));
    return database.jobLogsFor(jobId);
  }

  Future<void> dispose() async {
    queue.dispose();
    await database.close();
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  }
}

Map<String, Object?> _result(Job job) {
  final raw = job.outputJson;
  if (raw == null || raw.isEmpty) return const <String, Object?>{};
  final decoded = jsonDecode(raw);
  return decoded is Map
      ? decoded.map((key, value) => MapEntry('$key', value))
      : const <String, Object?>{};
}

List<String> _outputs(Job job) {
  final raw = _result(job)['outputs'];
  if (raw is! List) return const <String>[];
  return raw.map((item) => '$item').toList(growable: false);
}

Map<String, Object?> _metrics(Job job) {
  final raw = _result(job)['metrics'];
  if (raw is! Map) return const <String, Object?>{};
  return raw.map((key, value) => MapEntry('$key', value));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ApiTlsCertificate mainCreds;
  late ApiTlsCertificate otherCreds;
  late ApiTlsCertificate expiredCreds;
  late Uint8List p12Bytes;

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
    p12Bytes = Pkcs12Utils.generatePkcs12(
      mainCreds.privateKeyPem,
      <String>[mainCreds.certificatePem],
      password: 'p12pass',
      friendlyName: 'signer',
    );
  });

  group('pdf.sign', () {
    test('PEM-подпись: метрики, валидный CMS, уникальное имя', () async {
      final harness = await _Harness.create();
      try {
        final cert = await harness.writeFile(
          'signer.pem',
          utf8.encode(mainCreds.certificatePem),
        );
        final key = await harness.writeFile(
          'signer.key',
          utf8.encode(mainCreds.privateKeyPem),
        );
        final source = await harness.writeFile(
          'doc.pdf',
          utf8.encode(_minimalPdf()),
        );
        final originalBytes = source.readAsBytesSync();

        final job = await harness.runJob('pdf.sign', <String, Object?>{
          'source': source.path,
          'certPath': cert.path,
          'keyPath': key.path,
          'reason': 'Согласование договора',
          'location': 'Москва',
          'contactInfo': 'signer@example.org',
          'outputDir': harness.outputDir.path,
        });
        final outputs = _outputs(job);
        expect(outputs, hasLength(1));
        final signedFile = File(outputs.single);
        expect(signedFile.existsSync(), isTrue);
        expect(p.basename(signedFile.path), 'doc_signed.pdf');
        expect(source.readAsBytesSync(), originalBytes);

        final metrics = _metrics(job);
        expect(metrics['signed'], isTrue);
        expect(metrics['field_name'], 'Signature1');
        expect(metrics['signer_name'], 'Test Signer');
        expect(metrics['signer_organization'], 'OmniForge Test');
        expect(metrics['algorithm'], 'sha256WithRSAEncryption');
        expect(metrics['digest_sha256'], matches(RegExp(r'^[0-9a-f]{64}$')));
        expect(metrics['timestamped'], isFalse);
        expect(metrics['timestamp_url'], isNull);
        expect(metrics['pages'], 3);
        expect(metrics['output_bytes'], signedFile.lengthSync());
        expect(metrics['certificate_expired'], isFalse);
        expect(metrics['certificate_not_yet_valid'], isFalse);
        expect(metrics['certificate_valid_now'], isTrue);
        expect(metrics['signature_bytes'], greaterThan(0));
        expect(metrics['byte_range'], isA<List<dynamic>>());
        final byteRange = (metrics['byte_range']! as List<dynamic>)
            .map((value) => (value as num).toInt())
            .toList();
        expect(byteRange, hasLength(4));
        expect(byteRange[0], 0);
        expect(byteRange[2] + byteRange[3], signedFile.lengthSync());

        final inspections = await PdfSignatureExtractor.inspectFile(signedFile);
        expect(inspections, hasLength(1));
        expect(inspections.single.verified, isTrue);
        expect(inspections.single.signature.fieldName, 'Signature1');
        expect(inspections.single.signature.byteRange, equals(byteRange));
        final cms = inspections.single.inspection!;
        expect(cms.detached, isTrue);
        expect(cms.signers.single.commonName, 'Test Signer');
        expect(cms.signers.single.organization, 'OmniForge Test');
        expect(cms.signers.single.digestAlgorithm, 'SHA-256');
        expect(cms.signers.single.signatureAlgorithm, 'RSA PKCS#1 v1.5');

        // Повторный запуск того же задания не перезаписывает результат.
        final secondJob = await harness.runJob('pdf.sign', <String, Object?>{
          'source': source.path,
          'certPath': cert.path,
          'keyPath': key.path,
          'outputDir': harness.outputDir.path,
        });
        final secondOutput = File(_outputs(secondJob).single);
        expect(p.basename(secondOutput.path), 'doc_signed_2.pdf');
        expect(secondOutput.existsSync(), isTrue);
        expect(signedFile.existsSync(), isTrue);
      } finally {
        await harness.dispose();
      }
    });

    test(
      'PKCS#12: пароль, повторная подпись Signature2, дубликат имени',
      () async {
        final harness = await _Harness.create();
        try {
          final p12 = await harness.writeFile('bundle.p12', p12Bytes);
          final source = await harness.writeFile(
            'doc.pdf',
            utf8.encode(_minimalPdf()),
          );

          final first = await harness.runJob('pdf.sign', <String, Object?>{
            'source': source.path,
            'certPath': p12.path,
            'certPassword': 'p12pass',
            'outputDir': harness.outputDir.path,
          });
          final firstFile = File(_outputs(first).single);
          expect(p.basename(firstFile.path), 'doc_signed.pdf');
          expect(_metrics(first)['field_name'], 'Signature1');
          expect(_metrics(first)['signer_name'], 'Test Signer');
          expect(_metrics(first)['signed'], isTrue);

          final second = await harness.runJob('pdf.sign', <String, Object?>{
            'source': firstFile.path,
            'certPath': p12.path,
            'certPassword': 'p12pass',
            'outputDir': harness.outputDir.path,
          });
          final secondFile = File(_outputs(second).single);
          expect(p.basename(secondFile.path), 'doc_signed_signed.pdf');
          expect(_metrics(second)['field_name'], 'Signature2');
          final signatures = PdfSignatureExtractor.extract(
            secondFile.readAsBytesSync(),
          );
          expect(signatures, hasLength(2));
          expect(
            signatures.map((signature) => signature.fieldName).toSet(),
            <String>{'Signature1', 'Signature2'},
          );
          for (final signature in signatures) {
            final inspection = CmsInspector.inspectDetachedRanges(
              fullFile: secondFile.readAsBytesSync(),
              byteRanges: signature.byteRange,
              cmsContents: signature.contents,
            );
            expect(inspection.allValid, isTrue, reason: '$inspection');
          }

          final duplicate = await harness.runJob('pdf.sign', <String, Object?>{
            'source': firstFile.path,
            'certPath': p12.path,
            'certPassword': 'p12pass',
            'fieldName': 'Signature1',
            'outputDir': harness.outputDir.path,
          }, expectDone: false);
          expect(duplicate.status, JobStatus.failed);
          expect(duplicate.error, contains('уже существует'));

          final wrongPassword = await harness.runJob(
            'pdf.sign',
            <String, Object?>{
              'source': source.path,
              'certPath': p12.path,
              'certPassword': 'wrong',
              'outputDir': harness.outputDir.path,
            },
            expectDone: false,
          );
          expect(wrongPassword.status, JobStatus.failed);
          expect(wrongPassword.error, contains('Неверный пароль PKCS#12'));
        } finally {
          await harness.dispose();
        }
      },
    );

    test('ошибки параметров и истёкший сертификат', () async {
      final harness = await _Harness.create();
      try {
        final cert = await harness.writeFile(
          'signer.pem',
          utf8.encode(mainCreds.certificatePem),
        );
        final key = await harness.writeFile(
          'signer.key',
          utf8.encode(mainCreds.privateKeyPem),
        );
        final otherCert = await harness.writeFile(
          'other.pem',
          utf8.encode(otherCreds.certificatePem),
        );
        final expiredCert = await harness.writeFile(
          'expired.pem',
          utf8.encode(expiredCreds.certificatePem),
        );
        final expiredKey = await harness.writeFile(
          'expired.key',
          utf8.encode(expiredCreds.privateKeyPem),
        );
        final source = await harness.writeFile(
          'doc.pdf',
          utf8.encode(_minimalPdf()),
        );
        final notPdf = await harness.writeFile(
          'broken.pdf',
          utf8.encode('plain text'),
        );

        final missingCert = await harness.runJob('pdf.sign', <String, Object?>{
          'source': source.path,
        }, expectDone: false);
        expect(missingCert.status, JobStatus.failed);
        expect(missingCert.error, contains('Укажите файл сертификата'));

        final noCertFile = await harness.runJob('pdf.sign', <String, Object?>{
          'source': source.path,
          'certPath': p.join(harness.inputDir.path, 'nope.pem'),
        }, expectDone: false);
        expect(noCertFile.error, contains('Файл сертификата не найден'));

        final garbage = await harness.runJob('pdf.sign', <String, Object?>{
          'source': notPdf.path,
          'certPath': cert.path,
          'keyPath': key.path,
          'outputDir': harness.outputDir.path,
        }, expectDone: false);
        expect(garbage.error, contains('не является PDF'));

        final badField = await harness.runJob('pdf.sign', <String, Object?>{
          'source': source.path,
          'certPath': cert.path,
          'keyPath': key.path,
          'fieldName': 'Bad/Name',
        }, expectDone: false);
        expect(badField.error, contains('Некорректное имя поля'));

        final mismatch = await harness.runJob('pdf.sign', <String, Object?>{
          'source': source.path,
          'certPath': otherCert.path,
          'keyPath': key.path,
        }, expectDone: false);
        expect(mismatch.error, contains('не соответствует'));

        final expiredJob = await harness.runJob('pdf.sign', <String, Object?>{
          'source': source.path,
          'certPath': expiredCert.path,
          'keyPath': expiredKey.path,
          'outputDir': harness.outputDir.path,
        });
        final expiredMetrics = _metrics(expiredJob);
        expect(expiredMetrics['signed'], isTrue);
        expect(expiredMetrics['certificate_expired'], isTrue);
        expect(expiredMetrics['certificate_valid_now'], isFalse);
        expect(expiredMetrics['signer_name'], 'Expired Signer');
        final logs = await harness.logsOf(expiredJob.id);
        expect(logs.any((log) => log.message.contains('истёк')), isTrue);
      } finally {
        await harness.dispose();
      }
    });

    test(
      'timestampUrl: внедрённый MockClient, метка в CMS, отказ TSA',
      () async {
        var requests = 0;
        final tsaClient = TimestampClient(
          client: MockClient((request) async {
            requests++;
            return http.Response.bytes(_tsaResponse(request.bodyBytes), 200);
          }),
        );
        final harness = await _Harness.create(timestampClient: tsaClient);
        try {
          final cert = await harness.writeFile(
            'signer.pem',
            utf8.encode(mainCreds.certificatePem),
          );
          final key = await harness.writeFile(
            'signer.key',
            utf8.encode(mainCreds.privateKeyPem),
          );
          final source = await harness.writeFile(
            'doc.pdf',
            utf8.encode(_minimalPdf()),
          );

          final job = await harness.runJob('pdf.sign', <String, Object?>{
            'source': source.path,
            'certPath': cert.path,
            'keyPath': key.path,
            'timestampUrl': 'https://tsa.example.test/tsp',
            'outputDir': harness.outputDir.path,
          });
          expect(requests, 1);
          final metrics = _metrics(job);
          expect(metrics['timestamped'], isTrue);
          expect(metrics['timestamp_url'], 'https://tsa.example.test/tsp');
          expect(metrics['timestamp_time'], '2027-01-02T09:00:00.000Z');
          final signed = File(_outputs(job).single);
          final inspections = await PdfSignatureExtractor.inspectFile(signed);
          expect(inspections.single.verified, isTrue);
          final signatures = PdfSignatureExtractor.extract(
            signed.readAsBytesSync(),
          );
          expect(signatures, hasLength(1));
          expect(
            _containsSubsequence(
              signatures.single.contents,
              Der.oid('1.2.840.113549.1.9.16.2.14'),
            ),
            isTrue,
          );
        } finally {
          await harness.dispose();
        }

        final failingClient = TimestampClient(
          client: MockClient(
            (request) async => http.Response.bytes(
              Der.sequence(<List<int>>[
                Der.sequence(<List<int>>[
                  Der.integer(BigInt.from(2)),
                  Der.bitString(Uint8List.fromList(<int>[0x40]), unusedBits: 6),
                ]),
              ]),
              200,
            ),
          ),
        );
        final failingHarness = await _Harness.create(
          timestampClient: failingClient,
        );
        try {
          final cert = await failingHarness.writeFile(
            'signer.pem',
            utf8.encode(mainCreds.certificatePem),
          );
          final key = await failingHarness.writeFile(
            'signer.key',
            utf8.encode(mainCreds.privateKeyPem),
          );
          final source = await failingHarness.writeFile(
            'doc.pdf',
            utf8.encode(_minimalPdf()),
          );
          final job = await failingHarness.runJob('pdf.sign', <String, Object?>{
            'source': source.path,
            'certPath': cert.path,
            'keyPath': key.path,
            'timestampUrl': 'https://tsa.example.test/tsp',
            'outputDir': failingHarness.outputDir.path,
          }, expectDone: false);
          expect(job.status, JobStatus.failed);
          expect(job.error, contains('отклонила'));
          expect(job.error, contains('некорректный запрос'));
        } finally {
          await failingHarness.dispose();
        }
      },
    );
  });

  group('pdf.accessibility', () {
    test('структурный отчёт JSON, метрики и замечания', () async {
      final engine =
          FakePdfEngine(
              metadata: const PdfMetadata(title: 'Документ доступности'),
              structuredLines: const <PdfTextLine>[
                PdfTextLine(
                  pageIndex: 0,
                  text: 'Текст первой страницы',
                  x: 40,
                  y: 80,
                  width: 200,
                  height: 12,
                ),
              ],
            )
            ..outlineItems = const <PdfOutlineItem>[
              PdfOutlineItem(
                title: 'Введение',
                pageIndex: 0,
                children: <PdfOutlineItem>[
                  PdfOutlineItem(title: 'Подраздел', pageIndex: 1),
                ],
              ),
              PdfOutlineItem(title: 'Заключение', pageIndex: 2),
            ];
      final harness = await _Harness.create(engine: engine);
      try {
        final source = await harness.writeFile(
          'doc.pdf',
          utf8.encode(_minimalPdf()),
        );
        final job = await harness.runJob('pdf.accessibility', <String, Object?>{
          'source': source.path,
          'outputDir': harness.outputDir.path,
        });
        final output = File(_outputs(job).single);
        expect(p.basename(output.path), 'doc_accessibility.json');
        final json =
            jsonDecode(output.readAsStringSync()) as Map<String, dynamic>;
        expect(json['format'], 1);
        expect(json['kind'], 'pdf.accessibility');
        expect(json['source'], 'doc.pdf');
        expect(json['disclaimer'], contains('не сертификация'));
        expect(json['pages'], 3);
        expect(json['tagged'], isTrue);
        expect(json['has_lang'], isTrue);
        expect(json['lang'], 'ru-RU');
        expect(json['has_struct_tree'], isTrue);
        expect(json['has_title'], isTrue);
        expect(json['title'], 'Документ доступности');
        expect(json['alt_texts_count'], 1);
        expect(json['bookmarks'], 3);
        expect(json['text_pages'], 1);
        expect(json['scanned_pages'], 2);
        expect(json['score'], 87);
        final findings = json['findings'] as List<dynamic>;
        expect(findings, hasLength(1));
        expect(
          (findings.single as Map<String, dynamic>)['code'],
          'scanned_pages',
        );

        final metrics = _metrics(job);
        expect(metrics['pages'], 3);
        expect(metrics['tagged'], isTrue);
        expect(metrics['has_lang'], isTrue);
        expect(metrics['lang'], 'ru-RU');
        expect(metrics['has_struct_tree'], isTrue);
        expect(metrics['has_title'], isTrue);
        expect(metrics['title'], 'Документ доступности');
        expect(metrics['alt_texts_count'], 1);
        expect(metrics['bookmarks'], 3);
        expect(metrics['text_pages'], 1);
        expect(metrics['scanned_pages'], 2);
        expect(metrics['score'], 87);
        expect(metrics['structural_only'], isTrue);
        expect(metrics['certified'], isFalse);
        final metricsFindings = metrics['findings']! as List<dynamic>;
        expect(metricsFindings.single, <String, Object?>{
          'code': 'scanned_pages',
          'severity': 'warning',
          'message':
              'Страниц без текстового слоя: 2 из 3 — доступность '
              'ограничена (требуется OCR).',
        });
      } finally {
        await harness.dispose();
      }
    });

    test('документ без разметки: tagged=false и замечания', () async {
      final engine = FakePdfEngine(
        metadata: const PdfMetadata(),
        structuredLines: const <PdfTextLine>[],
      );
      final harness = await _Harness.create(engine: engine);
      try {
        final source = await harness.writeFile(
          'plain.pdf',
          utf8.encode('%PDF-1.7\n1 0 obj << /Type /Catalog >> endobj\n'),
        );
        final job = await harness.runJob('pdf.accessibility', <String, Object?>{
          'source': source.path,
          'outputDir': harness.outputDir.path,
        });
        final metrics = _metrics(job);
        expect(metrics['tagged'], isFalse);
        expect(metrics['has_struct_tree'], isFalse);
        expect(metrics['has_lang'], isFalse);
        expect(metrics['has_title'], isFalse);
        expect(metrics['alt_texts_count'], 0);
        expect(metrics['bookmarks'], 0);
        expect(metrics['text_pages'], 0);
        expect(metrics['scanned_pages'], 3);
        expect(metrics['score'], 0);
        final findings = metrics['findings']! as List<dynamic>;
        final codes = findings
            .cast<Map<String, dynamic>>()
            .map((finding) => finding['code'])
            .toSet();
        expect(
          codes,
          containsAll(<String>[
            'not_tagged',
            'no_struct_tree',
            'no_lang',
            'no_title',
            'no_bookmarks',
            'scanned_pages',
            'no_alt_text',
          ]),
        );
      } finally {
        await harness.dispose();
      }
    });
  });

  group('pdf.removeBlank', () {
    test('удаляет пустые страницы и сохраняет непустые', () async {
      final engine = _BlankPagesEngine(blankPages: <int>{1}, pageCount: 4);
      final harness = await _Harness.create(engine: engine);
      try {
        final source = await harness.writeFile(
          'doc.pdf',
          utf8.encode(_minimalPdf()),
        );
        final job = await harness.runJob('pdf.removeBlank', <String, Object?>{
          'source': source.path,
          'outputDir': harness.outputDir.path,
        });
        final output = File(_outputs(job).single);
        expect(p.basename(output.path), 'doc_noblank.pdf');
        final metrics = _metrics(job);
        expect(metrics['source_pages'], 4);
        expect(metrics['kept_pages'], 3);
        expect(metrics['removed_pages'], 1);
        expect(metrics['removed_page_numbers'], <int>[2]);
        expect(metrics['threshold'], isNull);
        final extractCall = engine.calls.lastWhere(
          (call) => call['operation'] == 'extractPages',
        );
        expect(extractCall['pages'], <int>[0, 2, 3]);
      } finally {
        await harness.dispose();
      }
    });

    test('все страницы пустые — ошибка; threshold и валидация', () async {
      final allBlank = _BlankPagesEngine(
        blankPages: <int>{0, 1, 2, 3},
        pageCount: 4,
      );
      final harness = await _Harness.create(engine: allBlank);
      try {
        final source = await harness.writeFile(
          'blank.pdf',
          utf8.encode(_minimalPdf()),
        );
        final job = await harness.runJob('pdf.removeBlank', <String, Object?>{
          'source': source.path,
          'outputDir': harness.outputDir.path,
        }, expectDone: false);
        expect(job.status, JobStatus.failed);
        expect(job.error, contains('Не осталось непустых страниц'));

        final invalid = await harness.runJob(
          'pdf.removeBlank',
          <String, Object?>{'source': source.path, 'threshold': -1},
          expectDone: false,
        );
        expect(invalid.error, contains('Порог пустой страницы'));
        final tooBig = await harness.runJob(
          'pdf.removeBlank',
          <String, Object?>{'source': source.path, 'threshold': 1000001},
          expectDone: false,
        );
        expect(tooBig.error, contains('Порог пустой страницы'));
      } finally {
        await harness.dispose();
      }

      // Страница с «чернилами»: без текста, но с тёмным блоком на рендере.
      final inkEngine = _BlankPagesEngine(blankPages: <int>{0}, pageCount: 1)
        ..renderPngBytes = _paddedWhitePngWithInk();
      final inkHarness = await _Harness.create(engine: inkEngine);
      try {
        final source = await inkHarness.writeFile(
          'ink.pdf',
          utf8.encode(_minimalPdf()),
        );
        final kept = await inkHarness.runJob(
          'pdf.removeBlank',
          <String, Object?>{
            'source': source.path,
            'outputDir': inkHarness.outputDir.path,
          },
        );
        expect(_metrics(kept)['kept_pages'], 1);
        expect(_metrics(kept)['removed_pages'], 0);

        final removedWithStrictThreshold = await inkHarness.runJob(
          'pdf.removeBlank',
          <String, Object?>{
            'source': source.path,
            'threshold': 1000000,
            'outputDir': inkHarness.outputDir.path,
          },
          expectDone: false,
        );
        expect(removedWithStrictThreshold.status, JobStatus.failed);
        expect(
          removedWithStrictThreshold.error,
          contains('Не осталось непустых страниц'),
        );
      } finally {
        await inkHarness.dispose();
      }
    });
  });

  group('pdf.autoRotate', () {
    test(
      'вертикальные строки → поворот 90°, метрики и applyPagePlan',
      () async {
        final engine = FakePdfEngine(
          structuredLines: const <PdfTextLine>[
            PdfTextLine(
              pageIndex: 0,
              text: 'Строка 1',
              x: 30,
              y: 10,
              width: 8,
              height: 40,
            ),
            PdfTextLine(
              pageIndex: 0,
              text: 'Строка 2',
              x: 45,
              y: 20,
              width: 8,
              height: 40,
            ),
            PdfTextLine(
              pageIndex: 0,
              text: 'Строка 3',
              x: 60,
              y: 30,
              width: 8,
              height: 40,
            ),
          ],
        );
        final harness = await _Harness.create(engine: engine);
        try {
          final source = await harness.writeFile(
            'doc.pdf',
            utf8.encode(_minimalPdf()),
          );
          final job = await harness.runJob('pdf.autoRotate', <String, Object?>{
            'source': source.path,
            'outputDir': harness.outputDir.path,
          });
          final output = File(_outputs(job).single);
          expect(p.basename(output.path), 'doc_autorotated.pdf');
          final metrics = _metrics(job);
          expect(metrics['source_pages'], 3);
          expect(metrics['rotated_pages'], 1);
          expect(metrics['pages_with_text'], 1);
          final detected = metrics['detected_rotations']! as List<dynamic>;
          expect(detected, hasLength(1));
          expect(detected.single, <String, Object?>{
            'page': 1,
            'rotation': 90,
            'existing_rotation': 0,
            'vertical_lines': 3,
            'total_lines': 3,
            'reason': 'vertical_left',
          });
          final applyCall = engine.calls.lastWhere(
            (call) => call['operation'] == 'applyPagePlan',
          );
          expect(applyCall['pages'], 3);
          expect(applyCall['sourcePages'], <int>[0, 1, 2]);
          expect(applyCall['rotations'], <int>[90, 0, 0]);
        } finally {
          await harness.dispose();
        }
      },
    );

    test('без текста: страницы не поворачиваются', () async {
      final engine = FakePdfEngine(structuredLines: const <PdfTextLine>[]);
      final harness = await _Harness.create(engine: engine);
      try {
        final source = await harness.writeFile(
          'scan.pdf',
          utf8.encode(_minimalPdf()),
        );
        final job = await harness.runJob('pdf.autoRotate', <String, Object?>{
          'source': source.path,
          'outputDir': harness.outputDir.path,
        });
        final metrics = _metrics(job);
        expect(metrics['source_pages'], 3);
        expect(metrics['rotated_pages'], 0);
        expect(metrics['detected_rotations'], isEmpty);
        expect(metrics['pages_with_text'], 0);
        final applyCall = engine.calls.lastWhere(
          (call) => call['operation'] == 'applyPagePlan',
        );
        expect(applyCall['rotations'], <int>[0, 0, 0]);
      } finally {
        await harness.dispose();
      }
    });
  });
}

bool _containsSubsequence(List<int> haystack, List<int> needle) {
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
