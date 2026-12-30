import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/integration/api/api_config.dart';
import 'package:omniforge/integration/api/api_multipart.dart';
import 'package:omniforge/integration/api/local_api_server.dart';
import 'package:path/path.dart' as p;

const String _token = 'mp-test-token';
final DateTime _fixedNow = DateTime.utc(2026, 12, 31, 8, 0, 0);

const List<String> _defaultKinds = <String>[
  'ocr.recognize',
  'ocr.searchablePdf',
  'ocr.tables',
  'ocr.requisites',
  'convert.file',
  'pdf.compress',
  'pdf.merge',
  'pdf.diff',
  'spreadsheet.diff',
  'spreadsheet.mailMerge',
  'pdf.redact',
  'speech.transcribe',
  'pipeline.run',
  'pdf.signatureStamp',
  'archive.extract',
];

class _Multipart {
  _Multipart()
    : boundary = '----OmniForgeTest${DateTime.now().microsecondsSinceEpoch}';

  final String boundary;
  final BytesBuilder _builder = BytesBuilder(copy: false);

  void field(String name, String value) {
    _builder.add(
      utf8.encode(
        '--$boundary\r\n'
        'Content-Disposition: form-data; name="$name"\r\n\r\n'
        '$value\r\n',
      ),
    );
  }

  void file(
    String name,
    String filename,
    List<int> bytes, {
    String contentType = 'application/octet-stream',
  }) {
    _builder.add(
      utf8.encode(
        '--$boundary\r\n'
        'Content-Disposition: form-data; name="$name"; filename="$filename"\r\n'
        'Content-Type: $contentType\r\n\r\n',
      ),
    );
    _builder.add(bytes);
    _builder.add(utf8.encode('\r\n'));
  }

  List<int> build() {
    _builder.add(utf8.encode('--$boundary--\r\n'));
    return _builder.takeBytes();
  }

  String get contentType => 'multipart/form-data; boundary=$boundary';
}

class _Recorded {
  _Recorded(this.kind, this.input, this.fileBytes);

  final String kind;
  final Map<String, Object?> input;
  final Map<String, List<int>> fileBytes;
}

class _HttpResult {
  _HttpResult(this.statusCode, this.body, this.text);

  final int statusCode;
  final Object? body;
  final String text;

  Map<String, Object?> get json {
    final decoded = body;
    if (decoded is Map) {
      return decoded.map((key, value) => MapEntry('$key', value));
    }
    return <String, Object?>{};
  }
}

Future<void> _waitFor(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 5),
  String reason = 'условие не выполнено вовремя',
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) fail(reason);
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

class _Env {
  _Env._({
    required this.sandbox,
    required this.tempManager,
    required this.db,
    required this.queue,
    required this.calls,
    required this.server,
    required this.client,
  });

  static Future<_Env> start({
    int maxMultipartFileBytes = 512 * 1024 * 1024,
    int maxMultipartRequestBytes = 1024 * 1024 * 1024,
    Duration uploadTtl = const Duration(hours: 24),
    Duration uploadSweepInterval = const Duration(minutes: 5),
    int maxBodyBytes = 1024 * 1024,
    void Function(JobQueueService queue, List<_Recorded> calls, String root)?
    configureHandlers,
  }) async {
    final sandbox = await Directory.systemTemp.createTemp('omniforge_mp_');
    final tempManager = TempFileManager(
      Directory(p.join(sandbox.path, 'temp')),
    );
    final db = AppDatabase.memory();
    final queue = JobQueueService(
      database: db,
      tempFileManager: tempManager,
      maxConcurrent: 2,
    );
    final calls = <_Recorded>[];
    for (final kind in _defaultKinds) {
      queue.registerHandler(kind, (context) async {
        final bytes = <String, List<int>>{};
        Future<void> capture(Object? rawPath) async {
          if (rawPath is! String || rawPath.trim().isEmpty) return;
          final path = p.normalize(File(rawPath.trim()).absolute.path);
          try {
            final file = File(path);
            if (await file.exists()) {
              bytes[path] = await file.readAsBytes();
            }
          } on FileSystemException {
            // Файлы-исходники в тестовых фикстурах могут отсутствовать.
          }
        }

        await capture(context.sourcePath);
        for (final key in const <String>[
          'sources',
          'inputs',
          'inputPaths',
          'template',
          'data',
          'left',
          'right',
        ]) {
          final raw = context.input[key];
          if (raw is List) {
            for (final item in raw) {
              await capture(item);
            }
          } else {
            await capture(raw);
          }
        }
        calls.add(
          _Recorded(
            context.kind,
            Map<String, Object?>.unmodifiable(context.input),
            bytes,
          ),
        );
        return JobOutcome(
          outputs: <String>[p.join(sandbox.path, 'out', 'result.dat')],
          bytesIn: 1,
          bytesOut: 1,
          metrics: const <String, Object?>{'fake': true},
        );
      });
    }
    configureHandlers?.call(queue, calls, sandbox.path);
    final server = LocalApiServer(
      database: db,
      queue: queue,
      config: ApiConfig(port: 0, token: _token),
      appVersion: '1.2.3-test',
      clock: () => _fixedNow,
      eventPollInterval: const Duration(milliseconds: 30),
      maxBodyBytes: maxBodyBytes,
      maxMultipartFileBytes: maxMultipartFileBytes,
      maxMultipartRequestBytes: maxMultipartRequestBytes,
      uploadTtl: uploadTtl,
      uploadSweepInterval: uploadSweepInterval,
      allowedRoots: <String>[sandbox.path],
    );
    await server.start();
    final env = _Env._(
      sandbox: sandbox,
      tempManager: tempManager,
      db: db,
      queue: queue,
      calls: calls,
      server: server,
      client: HttpClient()..connectionTimeout = const Duration(seconds: 5),
    );
    await File(env.path('doc.pdf')).writeAsString('%PDF-1.7\n');
    await File(env.path('doc2.pdf')).writeAsString('%PDF-1.7 2\n');
    await File(env.path('doc.docx')).writeAsString('docx');
    await Directory(env.path('out')).create(recursive: true);
    return env;
  }

  final Directory sandbox;
  final TempFileManager tempManager;
  final AppDatabase db;
  final JobQueueService queue;
  final List<_Recorded> calls;
  final LocalApiServer server;
  final HttpClient client;

  int get port => server.port!;

  String get baseUrl => 'http://127.0.0.1:$port';

  String path(String name) => p.join(sandbox.path, name);

  String absPath(String name) => p.normalize(File(path(name)).absolute.path);

  String absDir(String name) =>
      p.normalize(Directory(path(name)).absolute.path);

  String get uploadsPath => p.join(tempManager.rootDir.path, 'api_uploads');

  List<Directory> uploadDirs() {
    final root = Directory(uploadsPath);
    if (!root.existsSync()) return const <Directory>[];
    return root
        .listSync(followLinks: false)
        .whereType<Directory>()
        .toList(growable: false);
  }

  Future<_HttpResult> sendMultipart(
    String urlPath,
    _Multipart multipart, {
    bool auth = true,
  }) async {
    final bytes = multipart.build();
    final request = await client
        .openUrl('POST', Uri.parse('$baseUrl$urlPath'))
        .timeout(const Duration(seconds: 5));
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    request.headers.set(HttpHeaders.contentTypeHeader, multipart.contentType);
    if (auth) {
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $_token');
    }
    request.contentLength = bytes.length;
    request.add(bytes);
    final response = await request.close().timeout(const Duration(seconds: 5));
    final responseBytes = await response.fold<List<int>>(
      <int>[],
      (buffer, chunk) => buffer..addAll(chunk),
    );
    final text = utf8.decode(responseBytes, allowMalformed: true);
    Object? decoded;
    if (text.isNotEmpty) {
      try {
        decoded = jsonDecode(text);
      } on FormatException {
        decoded = null;
      }
    }
    return _HttpResult(response.statusCode, decoded, text);
  }

  Future<_HttpResult> sendRaw(
    String urlPath,
    List<int> bytes, {
    Map<String, String> headers = const <String, String>{},
    bool auth = true,
  }) async {
    final request = await client
        .openUrl('POST', Uri.parse('$baseUrl$urlPath'))
        .timeout(const Duration(seconds: 5));
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    if (auth) {
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $_token');
    }
    headers.forEach(request.headers.set);
    request.contentLength = bytes.length;
    request.add(bytes);
    final response = await request.close().timeout(const Duration(seconds: 5));
    final responseBytes = await response.fold<List<int>>(
      <int>[],
      (buffer, chunk) => buffer..addAll(chunk),
    );
    final text = utf8.decode(responseBytes, allowMalformed: true);
    Object? decoded;
    if (text.isNotEmpty) {
      try {
        decoded = jsonDecode(text);
      } on FormatException {
        decoded = null;
      }
    }
    return _HttpResult(response.statusCode, decoded, text);
  }

  Future<void> dispose() async {
    client.close(force: true);
    await server.stop();
    final deadline = DateTime.now().add(const Duration(seconds: 3));
    while (queue.isBusy && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    queue.dispose();
    await db.close();
    for (var i = 0; i < 20; i++) {
      try {
        if (await sandbox.exists()) await sandbox.delete(recursive: true);
        break;
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
    }
  }
}

void main() {
  group('multipart/form-data', () {
    test('OCR: поля формы, файл, аудит и очистка после завершения', () async {
      final env = await _Env.start();
      try {
        final mp = _Multipart()
          ..field('languages', 'ru')
          ..field('languages', 'en')
          ..field('output_format', 'text')
          ..field('extract_entities', 'false')
          ..field('options[deskew]', 'true')
          ..field('options[max_side_len]', '1280')
          ..field('options[dpi]', '150')
          ..field('output_dir', env.path('out'))
          ..file('file', 'scan.png', <int>[1, 2, 3, 4, 5]);
        final res = await env.sendMultipart('/api/v1/jobs/ocr', mp);
        expect(res.statusCode, 202, reason: res.text);
        final jobId = res.json['job_id'] as String;
        expect(jobId, startsWith('job_'));
        await _waitFor(() => env.calls.isNotEmpty);
        final call = env.calls.single;
        expect(call.kind, 'ocr.recognize');
        final source = call.input['source'] as String;
        expect(p.isWithin(env.uploadsPath, source), isTrue);
        expect(p.basename(source), 'scan.png');
        expect(call.fileBytes[source], <int>[1, 2, 3, 4, 5]);
        expect(call.input, <String, Object?>{
          'source': source,
          'language': 'mixed',
          'maxSideLen': 1280,
          'doAngle': true,
          'preprocess': true,
          'dpi': 150,
          'extractRequisites': false,
          'index': true,
          'outputDir': env.absDir('out'),
        });
        await _waitFor(
          () => env.uploadDirs().isEmpty,
          reason: 'каталог загрузок не удалён после завершения задания',
        );
        expect(File(source).existsSync(), isFalse);

        final job = await env.db.jobById(jobId);
        expect(job?.status, 'done');
        final audit = (await env.db.recentAudit(limit: 20)).firstWhere(
          (entry) =>
              entry.operation == 'POST /api/v1/jobs/ocr' &&
              entry.status == '202',
        );
        final auditedPaths = (jsonDecode(audit.paths) as List).cast<String>();
        expect(auditedPaths, contains(source));
        expect(auditedPaths, contains(env.absDir('out')));
      } finally {
        await env.dispose();
      }
    });

    test(
      'безопасные имена файлов: path traversal и зарезервированные имена',
      () async {
        expect(
          sanitizeUploadFileName('../../evil/..\\scan.png', index: 1),
          'scan.png',
        );
        expect(sanitizeUploadFileName('', index: 2), 'file_2');
        expect(sanitizeUploadFileName('..', index: 3), 'file_3');
        expect(sanitizeUploadFileName('CON.txt', index: 4), 'file_4_CON.txt');
        expect(
          sanitizeUploadFileName('.hidden.png', index: 5),
          'file_5_.hidden.png',
        );
        final longName = sanitizeUploadFileName('${'a' * 200}.png', index: 6);
        expect(longName.length, lessThanOrEqualTo(120));
        expect(longName, endsWith('.png'));

        final env = await _Env.start();
        try {
          final mp = _Multipart()
            ..file('file', '../../outside.png', <int>[9, 8, 7]);
          final res = await env.sendMultipart('/api/v1/jobs/ocr', mp);
          expect(res.statusCode, 202, reason: res.text);
          await _waitFor(() => env.calls.isNotEmpty);
          final source = env.calls.single.input['source'] as String;
          expect(p.isWithin(env.uploadsPath, source), isTrue);
          expect(p.basename(source), 'outside.png');
          expect(
            File(p.join(env.sandbox.path, 'outside.png')).existsSync(),
            isFalse,
          );
          await _waitFor(() => env.uploadDirs().isEmpty);
        } finally {
          await env.dispose();
        }
      },
    );

    test(
      'явный source_path имеет приоритет и проверяется по allowlist',
      () async {
        final env = await _Env.start();
        try {
          final explicit = env.path('doc.pdf');
          final mp = _Multipart()
            ..field('source_path', explicit)
            ..field('languages', 'en')
            ..file('file', 'uploaded.png', <int>[1, 2]);
          final res = await env.sendMultipart('/api/v1/jobs/ocr', mp);
          expect(res.statusCode, 202, reason: res.text);
          await _waitFor(() => env.calls.isNotEmpty);
          final call = env.calls.single;
          expect(call.input['source'], env.absPath('doc.pdf'));
          expect(call.input['language'], 'english');
          expect(
            call.fileBytes.keys.where((path) => path.contains('api_uploads')),
            isEmpty,
            reason:
                'обработчик не должен получать загруженный файл при явном пути',
          );
          await _waitFor(() => env.uploadDirs().isEmpty);

          final outside = p.join('test', 'fixtures', 'signature', 'doc.bin');
          final forbidden = _Multipart()
            ..field('source_path', outside)
            ..file('file', 'scan.png', <int>[3, 4]);
          final forbiddenRes = await env.sendMultipart(
            '/api/v1/jobs/ocr',
            forbidden,
          );
          expect(forbiddenRes.statusCode, 403, reason: forbiddenRes.text);
          expect(forbiddenRes.json['error'], 'path_not_allowed');
          expect(env.calls, hasLength(1));
          await _waitFor(
            () => env.uploadDirs().isEmpty,
            reason: 'загрузка не удалена после ошибки валидации',
          );

          final missing = _Multipart()..field('languages', 'ru');
          final missingRes = await env.sendMultipart(
            '/api/v1/jobs/ocr',
            missing,
          );
          expect(missingRes.statusCode, 400);
          expect(missingRes.json['error'], 'invalid_request');
        } finally {
          await env.dispose();
        }
      },
    );

    test(
      'merge: несколько файлов в порядке частей и явные source_paths',
      () async {
        final env = await _Env.start();
        try {
          final mp = _Multipart()
            ..field('output_dir', env.path('out'))
            ..file('files', 'a.pdf', <int>[1, 1, 1])
            ..file('files', 'b.pdf', <int>[2, 2, 2, 2]);
          final res = await env.sendMultipart('/api/v1/jobs/merge', mp);
          expect(res.statusCode, 202, reason: res.text);
          await _waitFor(() => env.calls.isNotEmpty);
          final call = env.calls.single;
          expect(call.kind, 'pdf.merge');
          final sources = (call.input['sources'] as List).cast<String>();
          expect(sources, hasLength(2));
          expect(p.basename(sources[0]), 'a.pdf');
          expect(p.basename(sources[1]), 'b.pdf');
          expect(call.fileBytes[sources[0]], <int>[1, 1, 1]);
          expect(call.fileBytes[sources[1]], <int>[2, 2, 2, 2]);
          expect(call.input['outputDir'], env.absDir('out'));
          await _waitFor(() => env.uploadDirs().isEmpty);

          final explicitMp = _Multipart()
            ..field('source_paths', env.path('doc.pdf'))
            ..field('source_paths', env.path('doc2.pdf'))
            ..file('files', 'ignored.pdf', <int>[5, 5]);
          final explicitRes = await env.sendMultipart(
            '/api/v1/jobs/merge',
            explicitMp,
          );
          expect(explicitRes.statusCode, 202, reason: explicitRes.text);
          await _waitFor(() => env.calls.length >= 2);
          expect(env.calls.last.input['sources'], <String>[
            env.absPath('doc.pdf'),
            env.absPath('doc2.pdf'),
          ]);
          await _waitFor(() => env.uploadDirs().isEmpty);
        } finally {
          await env.dispose();
        }
      },
    );

    test('diff, mail-merge и verify-signature: сопоставление файлов', () async {
      final env = await _Env.start();
      try {
        final diffMp = _Multipart()
          ..field('output_dir', env.path('out'))
          ..file('original', 'doc.pdf', <int>[1, 2])
          ..file('modified', 'doc2.pdf', <int>[3, 4, 5]);
        final diffRes = await env.sendMultipart('/api/v1/jobs/diff', diffMp);
        expect(diffRes.statusCode, 202, reason: diffRes.text);
        await _waitFor(() => env.calls.isNotEmpty);
        final diffCall = env.calls.last;
        expect(diffCall.kind, 'pdf.diff');
        final sources = (diffCall.input['sources'] as List).cast<String>();
        expect(sources, hasLength(2));
        expect(p.basename(sources[0]), 'doc.pdf');
        expect(p.basename(sources[1]), 'doc2.pdf');
        expect(diffCall.fileBytes[sources[0]], <int>[1, 2]);
        expect(diffCall.fileBytes[sources[1]], <int>[3, 4, 5]);
        await _waitFor(() => env.uploadDirs().isEmpty);

        final mmMp = _Multipart()
          ..field('output_dir', env.path('out'))
          ..file('template', 'template.docx', <int>[7, 7])
          ..file('data', 'data.xlsx', <int>[8, 8, 8]);
        final mmRes = await env.sendMultipart('/api/v1/jobs/mail-merge', mmMp);
        expect(mmRes.statusCode, 202, reason: mmRes.text);
        await _waitFor(() => env.calls.length >= 2);
        final mmCall = env.calls.last;
        expect(mmCall.kind, 'spreadsheet.mailMerge');
        final template = mmCall.input['template'] as String;
        final data = mmCall.input['data'] as String;
        expect(p.basename(template), 'template.docx');
        expect(p.basename(data), 'data.xlsx');
        expect(mmCall.fileBytes[template], <int>[7, 7]);
        expect(mmCall.fileBytes[data], <int>[8, 8, 8]);
        await _waitFor(() => env.uploadDirs().isEmpty);

        final signed = await File('test/fixtures/signature/signed.pdf')
            .readAsBytes();
        final sigMp = _Multipart()..file('file', 'signed.pdf', signed);
        final sigRes = await env.sendMultipart(
          '/api/v1/jobs/verify-signature',
          sigMp,
        );
        expect(sigRes.statusCode, 200, reason: sigRes.text);
        expect(sigRes.json['valid'], true);
        await _waitFor(
          () => env.uploadDirs().isEmpty,
          reason: 'загрузка verify-signature не удалена после ответа 200',
        );
      } finally {
        await env.dispose();
      }
    });

    test('лимиты, ошибки multipart и типов полей', () async {
      final env = await _Env.start(
        maxMultipartFileBytes: 64,
        maxMultipartRequestBytes: 400,
      );
      try {
        final bigFile = _Multipart()
          ..file('file', 'big.png', List<int>.filled(65, 1));
        final fileTooLarge = await env.sendMultipart(
          '/api/v1/jobs/ocr',
          bigFile,
        );
        expect(fileTooLarge.statusCode, 413, reason: fileTooLarge.text);
        expect(fileTooLarge.json['error'], 'payload_too_large');
        expect(env.calls, isEmpty);
        await _waitFor(() => env.uploadDirs().isEmpty);

        final bigRequest = _Multipart()
          ..field('languages', 'x' * 450)
          ..file('file', 'scan.png', <int>[1]);
        final requestTooLarge = await env.sendMultipart(
          '/api/v1/jobs/ocr',
          bigRequest,
        );
        expect(requestTooLarge.statusCode, 413, reason: requestTooLarge.text);
        expect(requestTooLarge.json['error'], 'payload_too_large');
        expect(env.calls, isEmpty);

        final noBoundary = await env.sendRaw(
          '/api/v1/jobs/ocr',
          utf8.encode('--x--\r\n'),
          headers: const <String, String>{
            'content-type': 'multipart/form-data',
          },
        );
        expect(noBoundary.statusCode, 400);
        expect(noBoundary.json['error'], 'invalid_multipart');

        final malformedMp = _Multipart();
        final malformed = await env.sendRaw(
          '/api/v1/jobs/ocr',
          utf8.encode('not a multipart body'),
          headers: <String, String>{'content-type': malformedMp.contentType},
        );
        expect(malformed.statusCode, 400, reason: malformed.text);
        expect(malformed.json['error'], 'invalid_multipart');

        final badHeader = await env.sendRaw(
          '/api/v1/jobs/ocr',
          utf8.encode(
            '--b\r\n'
            'Bad Header: x\r\n\r\n'
            'abc\r\n'
            '--b--\r\n',
          ),
          headers: const <String, String>{
            'content-type': 'multipart/form-data; boundary=b',
          },
        );
        expect(badHeader.statusCode, 400, reason: badHeader.text);
        expect(badHeader.json['error'], 'invalid_multipart');

        final unsupportedType = await env.sendRaw(
          '/api/v1/jobs/ocr',
          utf8.encode('body'),
          headers: const <String, String>{
            'content-type': 'multipart/mixed; boundary=x',
          },
        );
        expect(unsupportedType.statusCode, 415);
        expect(unsupportedType.json['error'], 'unsupported_media_type');

        final badBool = _Multipart()
          ..field('extract_entities', 'maybe')
          ..file('file', 'scan.png', <int>[1, 2]);
        final badBoolRes = await env.sendMultipart('/api/v1/jobs/ocr', badBool);
        expect(badBoolRes.statusCode, 400, reason: badBoolRes.text);
        expect(badBoolRes.json['error'], 'invalid_request');
        expect(env.calls, isEmpty);
        await _waitFor(() => env.uploadDirs().isEmpty);
      } finally {
        await env.dispose();
      }
    });

    test('multipart только с полями не создаёт каталог загрузок', () async {
      final env = await _Env.start();
      try {
        final res = await env.sendMultipart(
          '/api/v1/jobs/ocr',
          _Multipart()
            ..field('source_path', env.path('doc.pdf'))
            ..field('output_format', 'text'),
        );
        expect(res.statusCode, 202, reason: res.text);
        await _waitFor(() => env.calls.isNotEmpty);
        expect(env.calls.single.input['source'], env.absPath('doc.pdf'));
        expect(File(env.uploadsPath).existsSync(), isFalse);
      } finally {
        await env.dispose();
      }
    });

    test(
      'очистка загрузок при ошибке задания и TTL устаревших каталогов',
      () async {
        final env = await _Env.start(
          uploadTtl: const Duration(milliseconds: 150),
          uploadSweepInterval: const Duration(milliseconds: 40),
          configureHandlers: (queue, calls, root) {
            queue.registerHandler('ocr.recognize', (context) async {
              calls.add(
                _Recorded(
                  context.kind,
                  Map<String, Object?>.unmodifiable(context.input),
                  const <String, List<int>>{},
                ),
              );
              throw const EngineException('Тестовый сбой');
            });
          },
        );
        try {
          final mp = _Multipart()
            ..field('languages', 'ru')
            ..file('file', 'fail.png', <int>[1, 2, 3]);
          final res = await env.sendMultipart('/api/v1/jobs/ocr', mp);
          expect(res.statusCode, 202, reason: res.text);
          final jobId = res.json['job_id'] as String;
          await _waitFor(() => env.calls.isNotEmpty);
          final source = env.calls.single.input['source'] as String;
          await _waitFor(
            () => env.uploadDirs().isEmpty,
            reason: 'загрузка не удалена после ошибки задания',
          );
          expect(File(source).existsSync(), isFalse);
          final deadline = DateTime.now().add(const Duration(seconds: 5));
          Job? job;
          while (DateTime.now().isBefore(deadline)) {
            job = await env.db.jobById(jobId);
            if (job?.status == 'failed') break;
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          expect(job?.status, 'failed');

          final stale = Directory(p.join(env.uploadsPath, 'stale_orphan'));
          await stale.create(recursive: true);
          await File(p.join(stale.path, 'old.bin')).writeAsBytes(<int>[1]);
          await _waitFor(
            () => !stale.existsSync(),
            timeout: const Duration(seconds: 3),
            reason: 'устаревший каталог загрузок не удалён по TTL',
          );
        } finally {
          await env.dispose();
        }
      },
    );
  });
}
