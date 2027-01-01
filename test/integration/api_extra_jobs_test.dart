import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/integration/api/api_config.dart';
import 'package:omniforge/integration/api/local_api_server.dart';
import 'package:path/path.dart' as p;

class _Recorded {
  _Recorded(this.kind, this.input);

  final String kind;
  final Map<String, Object?> input;
}

void main() {
  late Directory sandbox;
  late AppDatabase db;
  late TempFileManager tempManager;
  late JobQueueService queue;
  late LocalApiServer server;
  late HttpClient client;
  late List<_Recorded> recorded;
  const token = 'extra-tok-1234';

  Future<void> writeFile(String name, String content) async {
    final file = File(p.join(sandbox.path, name));
    await file.parent.create(recursive: true);
    await file.writeAsString(content, flush: true);
  }

  Future<Map<String, Object?>> post(
    String path,
    Object? body, {
    bool auth = true,
  }) async {
    final request = await client
        .postUrl(Uri.parse('http://127.0.0.1:${server.port}$path'))
        .timeout(const Duration(seconds: 5));
    request.headers.contentType = ContentType.json;
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    if (auth) request.headers.set('authorization', 'Bearer $token');
    request.write(jsonEncode(body));
    final response = await request.close().timeout(const Duration(seconds: 5));
    final text = await utf8.decoder.bind(response).join();
    final decoded = text.isEmpty ? <String, Object?>{} : jsonDecode(text);
    return <String, Object?>{
      'status': response.statusCode,
      'body': decoded is Map
          ? decoded.map((key, value) => MapEntry('$key', value))
          : decoded,
    };
  }

  Future<void> waitDone(String jobId) async {
    for (var i = 0; i < 200; i++) {
      final job = await db.jobById(jobId);
      if (job != null && JobStatus.finished.contains(job.status)) return;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('Задание $jobId не завершилось');
  }

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('omniforge_api_extra_');
    await writeFile('a.pdf', '%PDF-1.7 a');
    await writeFile('b.pdf', '%PDF-1.7 b');
    await writeFile('note.txt', 'not a pdf');
    await Directory(p.join(sandbox.path, 'out')).create(recursive: true);
    tempManager = TempFileManager(Directory(p.join(sandbox.path, 'temp')));
    db = AppDatabase.memory();
    queue = JobQueueService(database: db, tempFileManager: tempManager);
    recorded = <_Recorded>[];
    for (final kind in <String>['pdf.merge', 'pdf.compress']) {
      queue.registerHandler(kind, (context) async {
        recorded.add(
          _Recorded(context.kind, Map<String, Object?>.of(context.input)),
        );
        return const JobOutcome(outputs: <String>[], bytesIn: 1, bytesOut: 1);
      });
    }
    server = LocalApiServer(
      database: db,
      queue: queue,
      config: ApiConfig(port: 0, token: token),
      eventPollInterval: const Duration(milliseconds: 100),
      allowedRoots: <String>[sandbox.path],
    );
    await server.start();
    client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
  });

  tearDown(() async {
    client.close(force: true);
    await server.stop();
    queue.dispose();
    await db.close();
    if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
  });

  test('POST /api/v1/jobs/merge: валидация и постановка pdf.merge', () async {
    final a = p.join(sandbox.path, 'a.pdf');
    final b = p.join(sandbox.path, 'b.pdf');
    final out = p.join(sandbox.path, 'out');
    final ok = await post('/api/v1/jobs/merge', <String, Object?>{
      'source_paths': <String>[a, b],
      'output_dir': out,
    });
    expect(ok['status'], 202);
    final body = ok['body']! as Map<String, Object?>;
    final jobId = body['job_id']! as String;
    expect(body['status'], 'queued');
    await waitDone(jobId);
    expect(recorded, hasLength(1));
    expect(recorded.single.kind, 'pdf.merge');
    expect(recorded.single.input['sources'], hasLength(2));
    expect(recorded.single.input['outputDir'], p.normalize(out));

    // Алиас inputs.
    final alias = await post('/api/v1/jobs/merge', <String, Object?>{
      'inputs': <String>[a, b],
    });
    expect(alias['status'], 202);

    // Один файл, не-PDF, отсутствующий файл, не-массив, нет токена.
    expect(
      (await post('/api/v1/jobs/merge', <String, Object?>{
        'source_paths': <String>[a],
      }))['status'],
      400,
    );
    expect(
      (await post('/api/v1/jobs/merge', <String, Object?>{
        'source_paths': <String>[a, p.join(sandbox.path, 'note.txt')],
      }))['status'],
      400,
    );
    expect(
      (await post('/api/v1/jobs/merge', <String, Object?>{
        'source_paths': <String>[a, p.join(sandbox.path, 'missing.pdf')],
      }))['status'],
      400,
    );
    expect(
      (await post('/api/v1/jobs/merge', <String, Object?>{
        'source_paths': a,
      }))['status'],
      400,
    );
    expect(
      (await post('/api/v1/jobs/merge', <String, Object?>{
        'source_paths': <String>[a, b],
      }, auth: false))['status'],
      401,
    );
  });

  test('POST /api/v1/jobs/compress: контракт pdf.compress и ошибки', () async {
    final a = p.join(sandbox.path, 'a.pdf');
    final out = p.join(sandbox.path, 'out');
    final ok = await post('/api/v1/jobs/compress', <String, Object?>{
      'source_path': a,
      'max_size_bytes': 204800,
      'preset': 'screen',
      'jpeg_quality': 80,
      'dpi': 144,
      'bitonal_optimize': true,
      'output_dir': out,
    });
    expect(ok['status'], 202);
    await waitDone((ok['body']! as Map<String, Object?>)['job_id']! as String);
    expect(recorded.single.kind, 'pdf.compress');
    final input = recorded.single.input;
    expect(input['source'], p.normalize(a));
    expect(input['targetBytes'], 204800);
    expect(input['preset'], 'screen');
    expect(input['jpegQuality'], 80);
    expect(input['dpi'], 144);
    expect(input['bitonalOptimize'], isTrue);
    expect(input['outputDir'], p.normalize(out));

    recorded.clear();
    final kb = await post('/api/v1/jobs/compress', <String, Object?>{
      'source_path': a,
      'target_size_kb': 500,
    });
    expect(kb['status'], 202);
    await waitDone((kb['body']! as Map<String, Object?>)['job_id']! as String);
    expect(recorded.single.input['targetBytes'], 512000);
    expect(recorded.single.input['preset'], 'office');

    recorded.clear();
    final presetOnly = await post('/api/v1/jobs/compress', <String, Object?>{
      'source_path': a,
      'preset': 'ebook',
    });
    expect(presetOnly['status'], 202);
    await waitDone(
      (presetOnly['body']! as Map<String, Object?>)['job_id']! as String,
    );
    expect(recorded.single.input.containsKey('targetBytes'), isFalse);
    expect(recorded.single.input['preset'], 'ebook');

    // Ошибки.
    expect(
      (await post('/api/v1/jobs/compress', <String, Object?>{
        'source_path': p.join(sandbox.path, 'note.txt'),
      }))['status'],
      400,
    );
    final outsideOut = await post('/api/v1/jobs/compress', <String, Object?>{
      'source_path': a,
      'output_dir': p.join(Directory.current.path, 'build', 'outside_api_out'),
    });
    expect(outsideOut['status'], 403);
    expect((outsideOut['body']! as Map)['error'], 'path_not_allowed');
    final outsideSource = await post('/api/v1/jobs/merge', <String, Object?>{
      'source_paths': <String>[
        a,
        p.join('test', 'fixtures', 'signature', 'signed.pdf'),
      ],
    });
    expect(outsideSource['status'], 403);
    final badPreset = await post('/api/v1/jobs/compress', <String, Object?>{
      'source_path': a,
      'preset': 'ultra',
    });
    expect(badPreset['status'], 400);
    final badPresetBody = badPreset['body']! as Map<String, Object?>;
    final badPresetMessage = '${badPresetBody['message']}';
    expect(badPresetMessage, contains('screen'));
    expect(badPresetMessage, contains('office'));
    expect(badPresetMessage, contains('ebook'));
    expect(badPresetMessage, contains('print'));
    expect(badPresetMessage, contains('prepress'));
    expect(
      (await post('/api/v1/jobs/compress', <String, Object?>{
        'source_path': a,
        'max_size_bytes': 0,
      }))['status'],
      400,
    );
    expect(
      (await post('/api/v1/jobs/compress', <String, Object?>{
        'source_path': a,
        'bitonal_optimize': 'yes',
      }))['status'],
      400,
    );
  });
}
