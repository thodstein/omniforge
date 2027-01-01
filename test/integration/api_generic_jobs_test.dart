import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/integration/api/api_config.dart';
import 'package:omniforge/integration/api/local_api_server.dart';
import 'package:path/path.dart' as p;

const String _token = 'gen-test-token';

class _Multipart {
  _Multipart()
    : boundary = '----OmniForgeGeneric${DateTime.now().microsecondsSinceEpoch}';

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

  void file(String name, String filename, List<int> bytes) {
    _builder.add(
      utf8.encode(
        '--$boundary\r\n'
        'Content-Disposition: form-data; name="$name"; filename="$filename"\r\n'
        'Content-Type: application/octet-stream\r\n\r\n',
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

  Map<String, Object?> get json => body is Map
      ? (body! as Map).map((key, value) => MapEntry('$key', value))
      : <String, Object?>{};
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

  static Future<_Env> start() async {
    final sandbox = await Directory.systemTemp.createTemp('omniforge_generic_');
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
    const kinds = <String>[
      'convert.file',
      'ocr.recognize',
      'pdf.merge',
      'spreadsheet.mailMerge',
      'pipeline.run',
      'archive.create',
    ];
    for (final kind in kinds) {
      queue.registerHandler(kind, (context) async {
        final bytes = <String, List<int>>{};
        Future<void> capture(Object? raw) async {
          if (raw is! String || raw.trim().isEmpty) return;
          final path = p.normalize(File(raw.trim()).absolute.path);
          try {
            final file = File(path);
            if (await file.exists() && await FileSystemEntity.isFile(path)) {
              bytes[path] = await file.readAsBytes();
            }
          } on FileSystemException {
            // Фикстура может отсутствовать.
          }
        }

        await capture(context.sourcePath);
        for (final key in const <String>[
          'sources',
          'inputs',
          'inputPaths',
          'template',
          'data',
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
        return const JobOutcome(outputs: <String>[], bytesIn: 1, bytesOut: 1);
      });
    }
    // Зарегистрирован, но не входит в allowlist универсального эндпоинта.
    queue.registerHandler('test.custom', (context) async {
      return const JobOutcome(outputs: <String>[]);
    });
    final server = LocalApiServer(
      database: db,
      queue: queue,
      config: ApiConfig(port: 0, token: _token),
      eventPollInterval: const Duration(milliseconds: 30),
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
    await File(env.path('doc.docx')).writeAsString('docx');
    await File(env.path('a.pdf')).writeAsString('%PDF-1.7 a');
    await File(env.path('b.pdf')).writeAsString('%PDF-1.7 b');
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

  String get baseUrl => 'http://127.0.0.1:${server.port}';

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

  Future<_HttpResult> sendJson(
    String method,
    String urlPath, {
    Object? body,
  }) async {
    final request = await client
        .openUrl(method, Uri.parse('$baseUrl$urlPath'))
        .timeout(const Duration(seconds: 5));
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $_token');
    List<int>? bytes;
    if (body != null) {
      bytes = utf8.encode(jsonEncode(body));
      request.headers.contentType = ContentType.json;
      request.contentLength = bytes.length;
      request.add(bytes);
    }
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

  Future<_HttpResult> sendMultipart(String urlPath, _Multipart mp) async {
    final bytes = mp.build();
    final request = await client
        .openUrl('POST', Uri.parse('$baseUrl$urlPath'))
        .timeout(const Duration(seconds: 5));
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $_token');
    request.headers.set(HttpHeaders.contentTypeHeader, mp.contentType);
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
  group('POST /api/v1/jobs (универсальный)', () {
    test('JSON: input-объект и поля верхнего уровня с алиасами', () async {
      final env = await _Env.start();
      try {
        final nested = await env.sendJson(
          'POST',
          '/api/v1/jobs',
          body: <String, Object?>{
            'kind': 'convert.file',
            'input': <String, Object?>{
              'source': env.path('doc.docx'),
              'targetFormat': 'pdf',
              'outputDir': env.path('out'),
              'sheetName': 'Лист1',
            },
          },
        );
        expect(nested.statusCode, 202, reason: nested.text);
        expect(nested.json['status'], 'queued');
        expect(nested.json['job_id'], startsWith('job_'));
        await _waitFor(() => env.calls.isNotEmpty);
        final first = env.calls.single;
        expect(first.kind, 'convert.file');
        expect(first.input, <String, Object?>{
          'source': env.absPath('doc.docx'),
          'targetFormat': 'pdf',
          'outputDir': env.absDir('out'),
          'sheetName': 'Лист1',
        });
        final audit = (await env.db.recentAudit(limit: 20)).firstWhere(
          (entry) =>
              entry.operation == 'POST /api/v1/jobs' && entry.status == '202',
        );
        final auditPaths = (jsonDecode(audit.paths) as List).cast<String>();
        expect(auditPaths, contains(env.absPath('doc.docx')));
        expect(auditPaths, contains(env.absDir('out')));

        final topLevel = await env.sendJson(
          'POST',
          '/api/v1/jobs',
          body: <String, Object?>{
            'kind': 'convert.file',
            'source_path': env.path('doc.docx'),
            'target_format': 'pdf',
            'output_dir': env.path('out'),
            'sheet_name': 'Лист2',
          },
        );
        expect(topLevel.statusCode, 202, reason: topLevel.text);
        await _waitFor(() => env.calls.length >= 2);
        expect(env.calls.last.input, <String, Object?>{
          'source': env.absPath('doc.docx'),
          'targetFormat': 'pdf',
          'outputDir': env.absDir('out'),
          'sheetName': 'Лист2',
        });

        final dirInput = await env.sendJson(
          'POST',
          '/api/v1/jobs',
          body: <String, Object?>{
            'kind': 'archive.create',
            'input': <String, Object?>{
              'inputs': <String>[env.path('out')],
              'format': 'zip',
            },
          },
        );
        expect(dirInput.statusCode, 202, reason: dirInput.text);
        await _waitFor(() => env.calls.length >= 3);
        expect(env.calls.last.kind, 'archive.create');
        expect(env.calls.last.input['inputs'], <String>[env.absDir('out')]);
      } finally {
        await env.dispose();
      }
    });

    test('multipart: kind + поля + файлы, маппинг слотов и очистка', () async {
      final env = await _Env.start();
      try {
        final convert = _Multipart()
          ..field('kind', 'convert.file')
          ..field('target_format', 'pdf')
          ..field('output_dir', env.path('out'))
          ..file('file', 'doc.docx', <int>[1, 2, 3]);
        final convertRes = await env.sendMultipart('/api/v1/jobs', convert);
        expect(convertRes.statusCode, 202, reason: convertRes.text);
        await _waitFor(() => env.calls.isNotEmpty);
        final first = env.calls.single;
        expect(first.kind, 'convert.file');
        final source = first.input['source'] as String;
        expect(p.isWithin(env.uploadsPath, source), isTrue);
        expect(p.basename(source), 'doc.docx');
        expect(first.fileBytes[source], <int>[1, 2, 3]);
        expect(first.input['targetFormat'], 'pdf');
        expect(first.input['outputDir'], env.absDir('out'));
        await _waitFor(() => env.uploadDirs().isEmpty);

        final merge = _Multipart()
          ..field('kind', 'pdf.merge')
          ..field('output_dir', env.path('out'))
          ..file('files', 'a.pdf', <int>[1])
          ..file('files', 'b.pdf', <int>[2]);
        final mergeRes = await env.sendMultipart('/api/v1/jobs', merge);
        expect(mergeRes.statusCode, 202, reason: mergeRes.text);
        await _waitFor(() => env.calls.length >= 2);
        expect(env.calls.last.kind, 'pdf.merge');
        final sources = (env.calls.last.input['sources'] as List)
            .cast<String>();
        expect(sources, hasLength(2));
        expect(p.basename(sources[0]), 'a.pdf');
        expect(p.basename(sources[1]), 'b.pdf');
        await _waitFor(() => env.uploadDirs().isEmpty);

        final mailMerge = _Multipart()
          ..field('kind', 'spreadsheet.mailMerge')
          ..field('output_dir', env.path('out'))
          ..file('template', 'tpl.docx', <int>[4])
          ..file('data', 'rows.xlsx', <int>[5]);
        final mmRes = await env.sendMultipart('/api/v1/jobs', mailMerge);
        expect(mmRes.statusCode, 202, reason: mmRes.text);
        await _waitFor(() => env.calls.length >= 3);
        expect(env.calls.last.kind, 'spreadsheet.mailMerge');
        expect(
          p.basename(env.calls.last.input['template'] as String),
          'tpl.docx',
        );
        expect(p.basename(env.calls.last.input['data'] as String), 'rows.xlsx');
        await _waitFor(() => env.uploadDirs().isEmpty);

        final pipeline = _Multipart()
          ..field('kind', 'pipeline.run')
          ..field('pipelineId', 'pipe-1')
          ..field('output_dir', env.path('out'))
          ..field('stop_on_error', 'false')
          ..field('variables[level]', '3')
          ..file('file', 'doc.docx', <int>[6, 6]);
        final pipeRes = await env.sendMultipart('/api/v1/jobs', pipeline);
        expect(pipeRes.statusCode, 202, reason: pipeRes.text);
        await _waitFor(() => env.calls.length >= 4);
        final pipeCall = env.calls.last;
        expect(pipeCall.kind, 'pipeline.run');
        expect(pipeCall.input['pipelineId'], 'pipe-1');
        expect(pipeCall.input['outputDir'], env.absDir('out'));
        expect(pipeCall.input['stopOnError'], false);
        expect(pipeCall.input['variables'], <String, Object?>{'level': '3'});
        final inputs = (pipeCall.input['inputs'] as List).cast<String>();
        expect(inputs, hasLength(1));
        expect(p.basename(inputs.single), 'doc.docx');
        expect(pipeCall.fileBytes[inputs.single], <int>[6, 6]);
        await _waitFor(() => env.uploadDirs().isEmpty);

        // Явный source_path имеет приоритет над загруженным файлом.
        final explicit = _Multipart()
          ..field('kind', 'convert.file')
          ..field('source_path', env.path('doc.docx'))
          ..field('target_format', 'pdf')
          ..file('file', 'ignored.docx', <int>[7]);
        final explicitRes = await env.sendMultipart('/api/v1/jobs', explicit);
        expect(explicitRes.statusCode, 202, reason: explicitRes.text);
        await _waitFor(() => env.calls.length >= 5);
        expect(env.calls.last.input['source'], env.absPath('doc.docx'));
        await _waitFor(() => env.uploadDirs().isEmpty);
      } finally {
        await env.dispose();
      }
    });

    test('валидация kind, путей, allowlist и multipart-ошибок', () async {
      final env = await _Env.start();
      try {
        final missingKind = await env.sendJson(
          'POST',
          '/api/v1/jobs',
          body: <String, Object?>{'input': <String, Object?>{}},
        );
        expect(missingKind.statusCode, 400);

        final unknownKind = await env.sendJson(
          'POST',
          '/api/v1/jobs',
          body: <String, Object?>{
            'kind': 'test.custom',
            'input': <String, Object?>{},
          },
        );
        expect(unknownKind.statusCode, 400);
        expect(unknownKind.json['error'], 'invalid_request');

        final badInput = await env.sendJson(
          'POST',
          '/api/v1/jobs',
          body: <String, Object?>{
            'kind': 'convert.file',
            'input': <Object?>['bad'],
          },
        );
        expect(badInput.statusCode, 400);

        final outsideSource = await env.sendJson(
          'POST',
          '/api/v1/jobs',
          body: <String, Object?>{
            'kind': 'convert.file',
            'input': <String, Object?>{
              'source': p.join('test', 'fixtures', 'signature', 'doc.bin'),
              'targetFormat': 'pdf',
            },
          },
        );
        expect(outsideSource.statusCode, 403);
        expect(outsideSource.json['error'], 'path_not_allowed');

        final missingSource = await env.sendJson(
          'POST',
          '/api/v1/jobs',
          body: <String, Object?>{
            'kind': 'convert.file',
            'input': <String, Object?>{
              'source': env.path('missing.docx'),
              'targetFormat': 'pdf',
            },
          },
        );
        expect(missingSource.statusCode, 400);

        final outsideOutput = await env.sendJson(
          'POST',
          '/api/v1/jobs',
          body: <String, Object?>{
            'kind': 'convert.file',
            'input': <String, Object?>{
              'source': env.path('doc.docx'),
              'targetFormat': 'pdf',
              'outputDir': p.join(Directory.current.path, 'build', 'outside'),
            },
          },
        );
        expect(outsideOutput.statusCode, 403);
        expect(outsideOutput.json['error'], 'path_not_allowed');

        final outsideSources = await env.sendJson(
          'POST',
          '/api/v1/jobs',
          body: <String, Object?>{
            'kind': 'pdf.merge',
            'input': <String, Object?>{
              'sources': <String>[
                env.path('a.pdf'),
                p.join('test', 'fixtures', 'signature', 'signed.pdf'),
              ],
            },
          },
        );
        expect(outsideSources.statusCode, 403);
        expect(outsideSources.json['error'], 'path_not_allowed');

        final wrongMethod = await env.sendJson('GET', '/api/v1/jobs');
        expect(wrongMethod.statusCode, 405);
        expect(wrongMethod.text, contains('method_not_allowed'));

        final mpOutside = _Multipart()
          ..field('kind', 'convert.file')
          ..field('source_path', p.join('pubspec.yaml'))
          ..field('target_format', 'pdf')
          ..file('file', 'doc.docx', <int>[1]);
        final forbidden = await env.sendMultipart('/api/v1/jobs', mpOutside);
        expect(forbidden.statusCode, 403, reason: forbidden.text);
        expect(forbidden.json['error'], 'path_not_allowed');
        await _waitFor(() => env.uploadDirs().isEmpty);
        expect(env.calls, isEmpty);
      } finally {
        await env.dispose();
      }
    });

    test(
      'allowlist: customModel/customKeys OCR и встроенный граф pipeline.run',
      () async {
        final env = await _Env.start();
        try {
          final outside = p.join(Directory.current.path, 'pubspec.yaml');

          final badModel = await env.sendJson(
            'POST',
            '/api/v1/jobs',
            body: <String, Object?>{
              'kind': 'ocr.recognize',
              'input': <String, Object?>{
                'source': env.path('doc.docx'),
                'customModel': outside,
                'customKeys': env.path('doc.docx'),
              },
            },
          );
          expect(badModel.statusCode, 403, reason: badModel.text);
          expect(badModel.json['error'], 'path_not_allowed');

          final badKeys = await env.sendJson(
            'POST',
            '/api/v1/jobs',
            body: <String, Object?>{
              'kind': 'ocr.recognize',
              'input': <String, Object?>{
                'source': env.path('doc.docx'),
                'customModel': env.path('doc.docx'),
                'customKeys': outside,
              },
            },
          );
          expect(badKeys.statusCode, 403, reason: badKeys.text);
          expect(badKeys.json['error'], 'path_not_allowed');

          await File(env.path('custom.onnx')).writeAsString('model');
          await File(env.path('custom.txt')).writeAsString('keys');
          final okModel = await env.sendJson(
            'POST',
            '/api/v1/jobs',
            body: <String, Object?>{
              'kind': 'ocr.recognize',
              'input': <String, Object?>{
                'source': env.path('doc.docx'),
                'customModel': env.path('custom.onnx'),
                'customKeys': env.path('custom.txt'),
              },
            },
          );
          expect(okModel.statusCode, 202, reason: okModel.text);
          await _waitFor(() => env.calls.isNotEmpty);
          expect(
            env.calls.last.input['customModel'],
            env.absPath('custom.onnx'),
          );
          expect(env.calls.last.input['customKeys'], env.absPath('custom.txt'));

          await File(env.path('tpl.docx')).writeAsString('tpl');
          await File(env.path('rows.xlsx')).writeAsString('rows');
          await File(env.path('i1.png')).writeAsString('1');
          await File(env.path('i2.png')).writeAsString('2');

          Map<String, Object?> mailMergeGraph({
            required String template,
            required String data,
          }) => <String, Object?>{
            'nodes': <Object?>[
              <String, Object?>{
                'id': 'in',
                'type': 'input',
                'operation': 'input.files',
              },
              <String, Object?>{
                'id': 'mm',
                'type': 'transform',
                'operation': 'spreadsheet.mailMerge',
                'params': <String, Object?>{'template': template, 'data': data},
              },
              <String, Object?>{
                'id': 'out',
                'type': 'output',
                'operation': 'output.save',
              },
            ],
            'edges': <Object?>[
              <String, Object?>{'from': 'in', 'to': 'mm'},
              <String, Object?>{'from': 'mm', 'to': 'out'},
            ],
          };

          final badMailMerge = await env.sendJson(
            'POST',
            '/api/v1/jobs',
            body: <String, Object?>{
              'kind': 'pipeline.run',
              'input': <String, Object?>{
                'inputs': <String>[env.path('doc.docx')],
                'outputDir': env.path('out'),
                'graph': mailMergeGraph(
                  template: outside,
                  data: env.path('rows.xlsx'),
                ),
              },
            },
          );
          expect(badMailMerge.statusCode, 403, reason: badMailMerge.text);
          expect(badMailMerge.json['error'], 'path_not_allowed');

          final badStitch = await env.sendJson(
            'POST',
            '/api/v1/jobs',
            body: <String, Object?>{
              'kind': 'pipeline.run',
              'input': <String, Object?>{
                'inputs': <String>[env.path('i1.png')],
                'outputDir': env.path('out'),
                'graph': <String, Object?>{
                  'nodes': <Object?>[
                    <String, Object?>{
                      'id': 'in',
                      'type': 'input',
                      'operation': 'input.files',
                    },
                    <String, Object?>{
                      'id': 'stitch',
                      'type': 'transform',
                      'operation': 'image.stitch',
                      'params': <String, Object?>{
                        'inputs': <String>[env.path('i1.png'), outside],
                      },
                    },
                    <String, Object?>{
                      'id': 'out',
                      'type': 'output',
                      'operation': 'output.save',
                    },
                  ],
                  'edges': <Object?>[
                    <String, Object?>{'from': 'in', 'to': 'stitch'},
                    <String, Object?>{'from': 'stitch', 'to': 'out'},
                  ],
                },
              },
            },
          );
          expect(badStitch.statusCode, 403, reason: badStitch.text);
          expect(badStitch.json['error'], 'path_not_allowed');

          final callsBefore = env.calls.length;
          final okGraph = await env.sendJson(
            'POST',
            '/api/v1/jobs',
            body: <String, Object?>{
              'kind': 'pipeline.run',
              'input': <String, Object?>{
                'inputs': <String>[env.path('doc.docx')],
                'outputDir': env.path('out'),
                'graph': mailMergeGraph(
                  template: env.path('tpl.docx'),
                  data: env.path('rows.xlsx'),
                ),
              },
            },
          );
          expect(okGraph.statusCode, 202, reason: okGraph.text);
          await _waitFor(() => env.calls.length > callsBefore);
          final graph = env.calls.last.input['graph']! as Map<String, Object?>;
          final mmNode = (graph['nodes']! as List)
              .cast<Map<String, Object?>>()[1];
          final params = mmNode['params']! as Map<String, Object?>;
          expect(params['template'], env.absPath('tpl.docx'));
          expect(params['data'], env.absPath('rows.xlsx'));

          final missingOutput = await env.sendJson(
            'POST',
            '/api/v1/jobs',
            body: <String, Object?>{
              'kind': 'pipeline.run',
              'input': <String, Object?>{
                'inputs': <String>[env.path('doc.docx')],
                'graph': mailMergeGraph(
                  template: env.path('tpl.docx'),
                  data: env.path('rows.xlsx'),
                ),
              },
            },
          );
          expect(missingOutput.statusCode, 400, reason: missingOutput.text);

          final badVariables = await env.sendJson(
            'POST',
            '/api/v1/jobs',
            body: <String, Object?>{
              'kind': 'pipeline.run',
              'input': <String, Object?>{
                'inputs': <String>[env.path('doc.docx')],
                'outputDir': env.path('out'),
                'variables': 'not-an-object',
              },
            },
          );
          expect(badVariables.statusCode, 400, reason: badVariables.text);
        } finally {
          await env.dispose();
        }
      },
    );
  });
}
