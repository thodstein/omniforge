import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/engines/base_engine.dart';
import 'package:omniforge/integration/api/api_config.dart';
import 'package:omniforge/integration/api/api_models.dart';
import 'package:omniforge/integration/api/local_api_server.dart';
import 'package:path/path.dart' as p;

const String _defaultToken = 'test-token-123';
final DateTime _fixedNow = DateTime.utc(2026, 12, 27, 10, 30, 0);

const List<String> _defaultJobKinds = <String>[
  'ocr.recognize',
  'ocr.searchablePdf',
  'ocr.tables',
  'ocr.requisites',
  'convert.file',
  'pipeline.run',
  'pdf.diff',
  'spreadsheet.diff',
  'pdf.redact',
  'speech.transcribe',
  'spreadsheet.mailMerge',
  'pdf.signatureStamp',
];

class _RecordedCall {
  _RecordedCall({required this.kind, required this.input, required this.jobId});

  final String kind;
  final Map<String, Object?> input;
  final String jobId;
}

class _HttpResult {
  _HttpResult({
    required this.statusCode,
    required this.body,
    required this.text,
    required this.headers,
  });

  final int statusCode;
  final Object? body;
  final String text;
  final HttpHeaders headers;

  Map<String, Object?> get jsonObject => _asMap(body);

  List<Map<String, Object?>> get jsonList =>
      (body as List).map(_asMap).toList(growable: false);
}

Map<String, Object?> _asMap(Object? value) {
  if (value is Map) {
    return value.map<String, Object?>((key, item) => MapEntry('$key', item));
  }
  fail('Ожидался JSON-объект, получено: $value');
}

Future<void> _waitFor(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 5),
  String reason = 'условие не выполнено вовремя',
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      fail(reason);
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

class _WsClient {
  _WsClient(this.socket) {
    // Подписка закрывается в [close].
    // ignore: cancel_subscriptions
    _subscription = socket.listen(
      (data) {
        final text = '$data';
        try {
          final decoded = jsonDecode(text);
          if (decoded is Map) messages.add(_asMap(decoded));
        } on FormatException {
          messages.add(<String, Object?>{'raw': text});
        }
      },
      onDone: () {
        closeCode = socket.closeCode;
        closeReason = socket.closeReason;
        if (!_closed.isCompleted) _closed.complete();
      },
      onError: (Object error) {
        closeError = error;
        if (!_closed.isCompleted) _closed.complete();
      },
    );
  }

  static Future<_WsClient> connect(Uri uri) async {
    // Сокет закрывается в [_WsClient.close].
    // ignore: close_sinks
    final socket = await WebSocket.connect(uri.toString());
    return _WsClient(socket);
  }

  final WebSocket socket;
  final List<Map<String, Object?>> messages = <Map<String, Object?>>[];
  final Completer<void> _closed = Completer<void>();
  StreamSubscription<dynamic>? _subscription;
  int? closeCode;
  String? closeReason;
  Object? closeError;

  Future<void> get closed => _closed.future;

  Future<void> close() async {
    await socket.close();
    await _subscription?.cancel();
    _subscription = null;
    if (!_closed.isCompleted) _closed.complete();
  }

  bool hasEvent(String event, {String? jobId}) {
    return messages.any((message) {
      if (message['event'] != event) return false;
      if (jobId == null) return true;
      final payload = message['payload'];
      return payload is Map && payload['job_id'] == jobId;
    });
  }

  Map<String, Object?>? findEvent(String event, {String? jobId}) {
    for (final message in messages) {
      if (message['event'] != event) continue;
      if (jobId != null) {
        final payload = message['payload'];
        if (payload is! Map || payload['job_id'] != jobId) continue;
      }
      return message;
    }
    return null;
  }
}

class _TestEnv {
  _TestEnv._({
    required this.sandbox,
    required this.tempManager,
    required this.db,
    required this.queue,
    required this.calls,
    required this.server,
    required this.defaultToken,
    required this.clockNow,
  }) : _client = HttpClient()..connectionTimeout = const Duration(seconds: 3);

  static Future<_TestEnv> start({
    ApiConfig? config,
    int maxConcurrent = 3,
    bool registerDefaultHandlers = true,
    void Function(
      JobQueueService queue,
      List<_RecordedCall> calls,
      String root,
    )?
    configureHandlers,
    Future<List<EngineHealth>> Function()? engineHealthProvider,
    Future<Map<String, Object?>> Function(Map<String, Object?> body)?
    lanDropShareHandler,
    Future<Map<String, Object?>> Function(
      File source, {
      String? detachedSignature,
      bool applyStamp,
    })?
    verifySignatureHandler,
    DateTime Function()? clock,
    Duration eventPollInterval = const Duration(milliseconds: 30),
    int maxBodyBytes = 1024 * 1024,
    bool restrictToSandbox = false,
  }) async {
    final sandbox = await Directory.systemTemp.createTemp('omniforge_api_it_');
    final tempManager = TempFileManager(
      Directory(p.join(sandbox.path, 'temp')),
    );
    final db = AppDatabase.memory();
    final queue = JobQueueService(
      database: db,
      tempFileManager: tempManager,
      maxConcurrent: maxConcurrent,
    );
    final calls = <_RecordedCall>[];
    final root = sandbox.path;
    if (registerDefaultHandlers) {
      for (final kind in _defaultJobKinds) {
        queue.registerHandler(kind, (context) async {
          calls.add(
            _RecordedCall(
              kind: context.kind,
              input: Map<String, Object?>.unmodifiable(context.input),
              jobId: context.jobId,
            ),
          );
          return JobOutcome(
            outputs: <String>[
              p.join(
                root,
                'out',
                'result_${context.kind.replaceAll('.', '_')}.dat',
              ),
            ],
            bytesIn: 10,
            bytesOut: 20,
            metrics: <String, Object?>{'fake': true, 'kind': context.kind},
          );
        });
      }
    }
    configureHandlers?.call(queue, calls, root);
    final effectiveConfig = config ?? ApiConfig(port: 0, token: _defaultToken);
    final effectiveClock = clock ?? () => _fixedNow;
    final server = LocalApiServer(
      database: db,
      queue: queue,
      config: effectiveConfig,
      appVersion: '1.2.3-test',
      engineHealthProvider: engineHealthProvider,
      lanDropShareHandler: lanDropShareHandler,
      verifySignatureHandler: verifySignatureHandler,
      clock: effectiveClock,
      eventPollInterval: eventPollInterval,
      maxBodyBytes: maxBodyBytes,
      allowedRoots: restrictToSandbox
          ? <String>[sandbox.path]
          : const <String>[],
    );
    try {
      await server.start();
    } on Object {
      queue.dispose();
      await db.close();
      if (await sandbox.exists()) await sandbox.delete(recursive: true);
      rethrow;
    }
    final env = _TestEnv._(
      sandbox: sandbox,
      tempManager: tempManager,
      db: db,
      queue: queue,
      calls: calls,
      server: server,
      defaultToken: effectiveConfig.token,
      clockNow: effectiveClock,
    );
    await env._createFixtures();
    return env;
  }

  final Directory sandbox;
  final TempFileManager tempManager;
  final AppDatabase db;
  final JobQueueService queue;
  final List<_RecordedCall> calls;
  final LocalApiServer server;
  final String? defaultToken;
  final DateTime Function() clockNow;
  final HttpClient _client;

  int get port => server.port!;

  String get baseUrl => 'http://127.0.0.1:$port';

  String path(String name) => p.join(sandbox.path, name);

  String absPath(String name) => p.normalize(File(path(name)).absolute.path);

  String absDir(String name) =>
      p.normalize(Directory(path(name)).absolute.path);

  Uri wsUri({String? token}) {
    final query = token == null
        ? ''
        : '?token=${Uri.encodeQueryComponent(token)}';
    return Uri.parse('ws://127.0.0.1:$port/api/v1/events$query');
  }

  Future<void> _createFixtures() async {
    Future<void> write(String name, String content) async {
      await File(path(name)).writeAsString(content);
    }

    await write('doc.pdf', '%PDF-1.7\n% test document\n');
    await write('doc2.pdf', '%PDF-1.7\n% test document 2\n');
    await write('scan.png', 'png-bytes');
    await write('doc.docx', 'docx-bytes');
    await write('table.xlsx', 'xlsx-bytes');
    await write('table2.xlsx', 'xlsx-bytes-2');
    await write('sheet.csv', 'a,b\n1,2\n');
    await write('template.docx', 'template-bytes');
    await write('data.xlsx', 'data-bytes');
    await write('audio.mp3', 'mp3-bytes');
    await write('notes.txt', 'notes');
    await Directory(path('out')).create(recursive: true);
  }

  Future<_HttpResult> send(
    String method,
    String path, {
    Object? jsonBody,
    List<int>? rawBody,
    Map<String, String> headers = const <String, String>{},
    bool auth = true,
  }) async {
    final uri = Uri.parse('$baseUrl$path');
    final request = await _client
        .openUrl(method, uri)
        .timeout(const Duration(seconds: 5));
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    final mergedHeaders = <String, String>{...headers};
    final token = defaultToken;
    if (auth && token != null) {
      final hasAuthHeader = mergedHeaders.keys.any((key) {
        final lower = key.toLowerCase();
        return lower == 'authorization' || lower == 'x-api-token';
      });
      if (!hasAuthHeader) {
        mergedHeaders['authorization'] = 'Bearer $token';
      }
    }
    mergedHeaders.forEach(request.headers.set);
    List<int>? bytes;
    if (rawBody != null) {
      bytes = rawBody;
    } else if (jsonBody != null) {
      bytes = utf8.encode(jsonEncode(jsonBody));
      request.headers.contentType = ContentType.json;
    }
    if (bytes != null) {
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
    return _HttpResult(
      statusCode: response.statusCode,
      body: decoded,
      text: text,
      headers: response.headers,
    );
  }

  Future<void> dispose() async {
    _client.close(force: true);
    await server.stop();
    final deadline = DateTime.now().add(const Duration(seconds: 3));
    while (queue.isBusy && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    queue.dispose();
    await db.close();
    if (await sandbox.exists()) {
      await sandbox.delete(recursive: true);
    }
  }
}

void main() {
  group('LocalApiServer (loopback + токен)', () {
    late _TestEnv env;

    setUp(() async {
      env = await _TestEnv.start(
        engineHealthProvider: () async => const <EngineHealth>[
          EngineHealth(
            engineId: 'mutool',
            available: true,
            version: '1.28.5',
            path: 'C:/secret/mutool.exe',
          ),
          EngineHealth(
            engineId: 'whisper',
            available: false,
            message: 'не установлен',
            path: 'C:/secret/whisper-cli.exe',
          ),
        ],
      );
    });

    tearDown(() async {
      await env.dispose();
    });

    test('health открыт без токена и не раскрывает пути движков', () async {
      final res = await env.send('GET', '/api/v1/health', auth: false);
      expect(res.statusCode, 200);
      expect(
        res.headers.value(HttpHeaders.contentTypeHeader),
        'application/json; charset=utf-8',
      );
      final json = res.jsonObject;
      expect(json['status'], 'ready');
      expect(json['version'], '1.2.3-test');
      expect(json['host_platform'], contains(Platform.operatingSystem));
      expect(json['max_concurrent_jobs'], 3);
      final engines = _asMap(json['engines']);
      expect(engines['mutool'], <String, Object?>{
        'name': 'mutool',
        'available': true,
        'version': '1.28.5',
      });
      expect(engines['whisper'], <String, Object?>{
        'name': 'whisper',
        'available': false,
        'message': 'не установлен',
      });
      expect(res.text, isNot(contains('C:/secret')));
      expect(await env.db.recentAudit(), isEmpty);
    });

    test('авторизация: Bearer, X-API-Token, 401 и аудит без токена', () async {
      final noToken = await env.send('GET', '/api/v1/presets', auth: false);
      expect(noToken.statusCode, 401);
      expect(noToken.jsonObject['error'], 'unauthorized');

      final wrong = await env.send(
        'GET',
        '/api/v1/presets',
        auth: false,
        headers: const <String, String>{'authorization': 'Bearer wrong'},
      );
      expect(wrong.statusCode, 401);

      final bearer = await env.send('GET', '/api/v1/presets');
      expect(bearer.statusCode, 200);

      final xToken = await env.send(
        'GET',
        '/api/v1/presets',
        auth: false,
        headers: const <String, String>{'x-api-token': _defaultToken},
      );
      expect(xToken.statusCode, 200);

      final audits = await env.db.recentAudit();
      expect(
        audits.any(
          (entry) =>
              entry.interfaceName == 'REST' &&
              entry.operation == 'GET /api/v1/presets' &&
              entry.status == '401' &&
              entry.client == '127.0.0.1',
        ),
        isTrue,
      );
      expect(audits.any((entry) => entry.status == '200'), isTrue);
      for (final entry in audits) {
        final combined =
            '${entry.operation} ${entry.paths} ${entry.client} '
            '${entry.status}';
        expect(combined, isNot(contains(_defaultToken)));
        expect(combined, isNot(contains('wrong')));
      }
    });

    test('presets возвращает сохранённые пайплайны и граф', () async {
      await env.db.upsertPipeline(
        PipelinesCompanion.insert(
          id: 'preset-1',
          name: 'Сжать и OCR',
          description: const Value<String>('Описание пайплайна'),
          version: const Value<int>(2),
          graphJson: jsonEncode(<String, Object?>{
            'nodes': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'in',
                'type': 'input',
                'operation': 'input',
              },
            ],
            'edges': <Object?>[],
          }),
          isFavorite: const Value<bool>(true),
          createdAt: 1700000000000,
          updatedAt: 1700000005000,
        ),
      );
      await env.db.upsertPipeline(
        PipelinesCompanion.insert(
          id: 'preset-2',
          name: 'Битый граф',
          graphJson: '{not-json',
          createdAt: 1700000000000,
          updatedAt: 1700000000000,
        ),
      );

      final res = await env.send('GET', '/api/v1/presets');
      expect(res.statusCode, 200);
      final list = res.jsonList;
      expect(list, hasLength(2));
      final first = list.firstWhere((item) => item['id'] == 'preset-1');
      expect(first['name'], 'Сжать и OCR');
      expect(first['description'], 'Описание пайплайна');
      expect(first['is_favorite'], isTrue);
      expect(first['version'], 2);
      final graph = _asMap(first['graph']);
      expect(graph['nodes'], hasLength(1));
      final second = list.firstWhere((item) => item['id'] == 'preset-2');
      expect(second['graph'], isNull);
      expect(second['graph_json'], '{not-json');
    });

    test('search: FTS5, limit/offset и ошибки параметров', () async {
      await env.db.upsertOcrDocument(
        path: '/docs/dogovor.pdf',
        text: 'Договор оказания услуг № 148/24. Исполнитель Иванов.',
        title: 'Договор услуг',
      );
      await env.db.upsertOcrDocument(
        path: '/docs/akt.pdf',
        text: 'Договор аренды помещения. Акт приёма-передачи.',
        title: 'Договор аренды',
      );

      final res = await env.send(
        'GET',
        '/api/v1/search?q=${Uri.encodeQueryComponent('договор')}&limit=10',
      );
      expect(res.statusCode, 200);
      final json = res.jsonObject;
      expect(json['query'], 'договор');
      expect(json['count'], 2);
      final decodedHits = (json['hits'] as List).map(_asMap).toList();
      expect(decodedHits, hasLength(2));
      for (final hit in decodedHits) {
        expect(
          hit.keys,
          containsAll(<String>['id', 'path', 'title', 'snippet', 'rank']),
        );
        expect(hit['path'], startsWith('/docs/'));
        expect(hit['rank'], isA<num>());
      }

      final page = await env.send(
        'GET',
        '/api/v1/search?q=${Uri.encodeQueryComponent('договор')}'
            '&limit=1&offset=1',
      );
      expect(page.statusCode, 200);
      expect(page.jsonObject['count'], 1);
      expect((page.jsonObject['hits'] as List), hasLength(1));

      final clamped = await env.send(
        'GET',
        '/api/v1/search?q=${Uri.encodeQueryComponent('договор')}&limit=500',
      );
      expect(clamped.statusCode, 200);
      expect(clamped.jsonObject['limit'], 100);

      final empty = await env.send('GET', '/api/v1/search?q=');
      expect(empty.statusCode, 400);
      expect(empty.jsonObject['error'], 'invalid_request');

      final missing = await env.send('GET', '/api/v1/search');
      expect(missing.statusCode, 400);

      final badLimit = await env.send(
        'GET',
        '/api/v1/search?q=договор&limit=abc',
      );
      expect(badLimit.statusCode, 400);

      final badOffset = await env.send(
        'GET',
        '/api/v1/search?q=договор&offset=-1',
      );
      expect(badOffset.statusCode, 400);
    });

    test('jobs/ocr: форматы, языки, опции, валидация и аудит путей', () async {
      final outDir = env.path('out');
      final res1 = await env.send(
        'POST',
        '/api/v1/jobs/ocr',
        jsonBody: <String, Object?>{
          'source_path': env.path('scan.png'),
          'languages': <String>['ru', 'en'],
          'output_format': 'searchable_pdf',
          'extract_entities': false,
          'output_dir': outDir,
          'options': <String, Object?>{
            'max_side_len': 1280,
            'do_angle': true,
            'preprocess': true,
            'dpi': 150,
            'index': false,
          },
        },
      );
      expect(res1.statusCode, 202);
      final json1 = res1.jsonObject;
      expect(json1['status'], 'queued');
      expect(json1['created_at'], '2026-12-27T10:30:00.000Z');
      final jobId1 = json1['job_id'] as String;
      expect(jobId1, startsWith('job_'));
      await _waitFor(() => env.calls.isNotEmpty);
      final call1 = env.calls.last;
      expect(call1.kind, 'ocr.searchablePdf');
      expect(call1.jobId, jobId1);
      expect(call1.input, <String, Object?>{
        'source': env.absPath('scan.png'),
        'language': 'mixed',
        'maxSideLen': 1280,
        'doAngle': true,
        'preprocess': true,
        'dpi': 150,
        'extractRequisites': false,
        'index': false,
        'outputDir': env.absDir('out'),
      });

      final res2 = await env.send(
        'POST',
        '/api/v1/jobs/ocr',
        jsonBody: <String, Object?>{
          'source_path': env.path('doc.pdf'),
          'languages': <String>['en'],
        },
      );
      expect(res2.statusCode, 202);
      await _waitFor(() => env.calls.length >= 2);
      expect(env.calls.last.kind, 'ocr.recognize');
      expect(env.calls.last.input, <String, Object?>{
        'source': env.absPath('doc.pdf'),
        'language': 'english',
        'maxSideLen': 2048,
        'doAngle': false,
        'preprocess': false,
        'dpi': 200,
        'extractRequisites': true,
        'index': true,
      });

      final res3 = await env.send(
        'POST',
        '/api/v1/jobs/ocr',
        jsonBody: <String, Object?>{
          'source_path': env.path('scan.png'),
          'languages': 'ru,en',
          'output_format': 'tables',
        },
      );
      expect(res3.statusCode, 202);
      await _waitFor(() => env.calls.length >= 3);
      expect(env.calls.last.kind, 'ocr.tables');
      expect(env.calls.last.input['language'], 'mixed');

      final res4 = await env.send(
        'POST',
        '/api/v1/jobs/ocr',
        jsonBody: <String, Object?>{
          'source_path': env.path('scan.png'),
          'languages': <String>['ru'],
          'output_format': 'md',
        },
      );
      expect(res4.statusCode, 202);
      await _waitFor(() => env.calls.length >= 4);
      expect(env.calls.last.kind, 'ocr.recognize');
      expect(env.calls.last.input['language'], 'cyrillic');

      final res5 = await env.send(
        'POST',
        '/api/v1/jobs/ocr',
        jsonBody: <String, Object?>{
          'source_path': env.path('scan.png'),
          'options': <String, Object?>{'index': false, 'max_side_len': 640},
        },
      );
      expect(res5.statusCode, 202);
      await _waitFor(() => env.calls.length >= 5);
      expect(env.calls.last.input['language'], 'cyrillic');
      expect(env.calls.last.input['index'], false);
      expect(env.calls.last.input['maxSideLen'], 640);

      final audits = await env.db.recentAudit(limit: 50);
      final auditEntry = audits.firstWhere(
        (entry) =>
            entry.operation == 'POST /api/v1/jobs/ocr' && entry.status == '202',
      );
      final auditedPaths = (jsonDecode(auditEntry.paths) as List)
          .cast<String>();
      expect(auditedPaths, contains(env.absPath('scan.png')));
      expect(auditEntry.paths, isNot(contains('max_side_len')));

      final badFormat = await env.send(
        'POST',
        '/api/v1/jobs/ocr',
        jsonBody: <String, Object?>{
          'source_path': env.path('scan.png'),
          'output_format': 'unknown',
        },
      );
      expect(badFormat.statusCode, 400);

      final badLang = await env.send(
        'POST',
        '/api/v1/jobs/ocr',
        jsonBody: <String, Object?>{
          'source_path': env.path('scan.png'),
          'languages': <String>['de'],
        },
      );
      expect(badLang.statusCode, 400);

      final badOptions = await env.send(
        'POST',
        '/api/v1/jobs/ocr',
        jsonBody: <String, Object?>{
          'source_path': env.path('scan.png'),
          'options': <String, Object?>{'dpi': 50},
        },
      );
      expect(badOptions.statusCode, 400);

      final missingFile = await env.send(
        'POST',
        '/api/v1/jobs/ocr',
        jsonBody: <String, Object?>{'source_path': env.path('missing.png')},
      );
      expect(missingFile.statusCode, 400);
      expect(missingFile.jsonObject['error'], 'invalid_request');

      final directoryAsFile = await env.send(
        'POST',
        '/api/v1/jobs/ocr',
        jsonBody: <String, Object?>{'source_path': env.sandbox.path},
      );
      expect(directoryAsFile.statusCode, 400);

      final missingField = await env.send(
        'POST',
        '/api/v1/jobs/ocr',
        jsonBody: <String, Object?>{},
      );
      expect(missingField.statusCode, 400);
    });

    test('jobs/convert: kind convert.file и валидация target_format', () async {
      final res = await env.send(
        'POST',
        '/api/v1/jobs/convert',
        jsonBody: <String, Object?>{
          'source_path': env.path('doc.docx'),
          'target_format': '.PDF',
          'output_dir': env.path('out'),
          'sheet_name': 'Лист1',
        },
      );
      expect(res.statusCode, 202);
      expect(res.jsonObject['status'], 'queued');
      await _waitFor(() => env.calls.isNotEmpty);
      expect(env.calls.last.kind, 'convert.file');
      expect(env.calls.last.input, <String, Object?>{
        'source': env.absPath('doc.docx'),
        'targetFormat': 'pdf',
        'outputDir': env.absDir('out'),
        'sheetName': 'Лист1',
      });

      final missing = await env.send(
        'POST',
        '/api/v1/jobs/convert',
        jsonBody: <String, Object?>{
          'source_path': env.path('missing.docx'),
          'target_format': 'pdf',
        },
      );
      expect(missing.statusCode, 400);

      final badTarget = await env.send(
        'POST',
        '/api/v1/jobs/convert',
        jsonBody: <String, Object?>{
          'source_path': env.path('doc.docx'),
          'target_format': '../bad',
        },
      );
      expect(badTarget.statusCode, 400);

      final noTarget = await env.send(
        'POST',
        '/api/v1/jobs/convert',
        jsonBody: <String, Object?>{'source_path': env.path('doc.docx')},
      );
      expect(noTarget.statusCode, 400);
    });

    test(
      'jobs/pipeline: поиск по id и имени, inputs/source_path и ошибки',
      () async {
        await env.db.upsertPipeline(
          PipelinesCompanion.insert(
            id: 'pipe-1',
            name: 'Архивация',
            graphJson: jsonEncode(<String, Object?>{
              'nodes': <Object?>[],
              'edges': <Object?>[],
            }),
            createdAt: 1,
            updatedAt: 2,
          ),
        );
        final outDir = env.path('out');
        final res = await env.send(
          'POST',
          '/api/v1/jobs/pipeline/pipe-1',
          jsonBody: <String, Object?>{
            'inputs': <String>[env.path('doc.pdf'), env.path('scan.png')],
            'output_dir': outDir,
            'variables': <String, Object?>{'level': 3, 'flag': true},
            'stop_on_error': false,
          },
        );
        expect(res.statusCode, 202);
        final jobId = res.jsonObject['job_id'] as String;
        await _waitFor(() => env.calls.isNotEmpty);
        expect(env.calls.last.kind, 'pipeline.run');
        expect(env.calls.last.input, <String, Object?>{
          'pipelineId': 'pipe-1',
          'inputs': <String>[env.absPath('doc.pdf'), env.absPath('scan.png')],
          'outputDir': env.absDir('out'),
          'variables': <String, Object?>{'level': 3, 'flag': true},
          'stopOnError': false,
        });
        final job = await env.db.jobById(jobId);
        expect(job?.pipelineId, 'pipe-1');

        final byName = await env.send(
          'POST',
          '/api/v1/jobs/pipeline/${Uri.encodeComponent('Архивация')}',
          jsonBody: <String, Object?>{
            'source_path': env.path('doc.pdf'),
            'output_dir': outDir,
          },
        );
        expect(byName.statusCode, 202);
        await _waitFor(() => env.calls.length >= 2);
        expect(env.calls.last.input['pipelineId'], 'pipe-1');
        expect(env.calls.last.input['inputs'], <String>[
          env.absPath('doc.pdf'),
        ]);
        expect(env.calls.last.input['variables'], isEmpty);
        expect(env.calls.last.input['stopOnError'], true);

        final unknown = await env.send(
          'POST',
          '/api/v1/jobs/pipeline/unknown',
          jsonBody: <String, Object?>{
            'inputs': <String>[env.path('doc.pdf')],
            'output_dir': outDir,
          },
        );
        expect(unknown.statusCode, 404);
        expect(unknown.jsonObject['error'], 'preset_not_found');

        final noOutputDir = await env.send(
          'POST',
          '/api/v1/jobs/pipeline/pipe-1',
          jsonBody: <String, Object?>{
            'inputs': <String>[env.path('doc.pdf')],
          },
        );
        expect(noOutputDir.statusCode, 400);

        final emptyInputs = await env.send(
          'POST',
          '/api/v1/jobs/pipeline/pipe-1',
          jsonBody: <String, Object?>{
            'inputs': <String>[],
            'output_dir': outDir,
          },
        );
        expect(emptyInputs.statusCode, 400);

        final missingInput = await env.send(
          'POST',
          '/api/v1/jobs/pipeline/pipe-1',
          jsonBody: <String, Object?>{
            'inputs': <String>[env.path('missing.pdf')],
            'output_dir': outDir,
          },
        );
        expect(missingInput.statusCode, 400);

        final noInputs = await env.send(
          'POST',
          '/api/v1/jobs/pipeline/pipe-1',
          jsonBody: <String, Object?>{'output_dir': outDir},
        );
        expect(noInputs.statusCode, 400);
      },
    );

    test('jobs/diff: PDF (pdf.diff) и XLSX (spreadsheet.diff)', () async {
      final outDir = env.path('out');
      final pdfRes = await env.send(
        'POST',
        '/api/v1/jobs/diff',
        jsonBody: <String, Object?>{
          'source_path_original': env.path('doc.pdf'),
          'source_path_modified': env.path('doc2.pdf'),
          'granularity': 'word',
          'render_visual_overlay': false,
          'output_dir': outDir,
        },
      );
      expect(pdfRes.statusCode, 202);
      await _waitFor(() => env.calls.isNotEmpty);
      expect(env.calls.last.kind, 'pdf.diff');
      expect(env.calls.last.input, <String, Object?>{
        'sources': <String>[env.absPath('doc.pdf'), env.absPath('doc2.pdf')],
        'mode': 'text',
        'textMode': 'words',
        'outputDir': env.absDir('out'),
      });

      final pdf2 = await env.send(
        'POST',
        '/api/v1/jobs/diff',
        jsonBody: <String, Object?>{
          'source_path_original': env.path('doc.pdf'),
          'source_path_modified': env.path('doc2.pdf'),
          'mode': 'visual',
          'dpi': 150,
        },
      );
      expect(pdf2.statusCode, 202);
      await _waitFor(() => env.calls.length >= 2);
      expect(env.calls.last.input, <String, Object?>{
        'sources': <String>[env.absPath('doc.pdf'), env.absPath('doc2.pdf')],
        'mode': 'visual',
        'dpi': 150,
      });

      final pdfDefault = await env.send(
        'POST',
        '/api/v1/jobs/diff',
        jsonBody: <String, Object?>{
          'source_path_original': env.path('doc.pdf'),
          'source_path_modified': env.path('doc2.pdf'),
          'granularity': 'char',
        },
      );
      expect(pdfDefault.statusCode, 202);
      await _waitFor(() => env.calls.length >= 3);
      expect(env.calls.last.input['mode'], 'both');
      expect(env.calls.last.input['textMode'], 'chars');

      final xlsx = await env.send(
        'POST',
        '/api/v1/jobs/diff',
        jsonBody: <String, Object?>{
          'source_path_original': env.path('table.xlsx'),
          'source_path_modified': env.path('table2.xlsx'),
          'output_dir': outDir,
        },
      );
      expect(xlsx.statusCode, 202);
      await _waitFor(() => env.calls.length >= 4);
      expect(env.calls.last.kind, 'spreadsheet.diff');
      expect(env.calls.last.input, <String, Object?>{
        'left': env.absPath('table.xlsx'),
        'right': env.absPath('table2.xlsx'),
        'outputDir': env.absDir('out'),
      });

      final badGranularity = await env.send(
        'POST',
        '/api/v1/jobs/diff',
        jsonBody: <String, Object?>{
          'source_path_original': env.path('doc.pdf'),
          'source_path_modified': env.path('doc2.pdf'),
          'granularity': 'line',
        },
      );
      expect(badGranularity.statusCode, 400);

      final csv = await env.send(
        'POST',
        '/api/v1/jobs/diff',
        jsonBody: <String, Object?>{
          'source_path_original': env.path('sheet.csv'),
          'source_path_modified': env.path('sheet.csv'),
        },
      );
      expect(csv.statusCode, 400);

      final mismatch = await env.send(
        'POST',
        '/api/v1/jobs/diff',
        jsonBody: <String, Object?>{
          'source_path_original': env.path('doc.pdf'),
          'source_path_modified': env.path('table.xlsx'),
        },
      );
      expect(mismatch.statusCode, 400);
    });

    test(
      'jobs/redact: правила PII, manual_regions, fill_color и ошибки',
      () async {
        final res = await env.send(
          'POST',
          '/api/v1/jobs/redact',
          jsonBody: <String, Object?>{
            'source_path': env.path('doc.pdf'),
            'rules': <String, Object?>{
              'redact_inn': true,
              'redact_snils': true,
              'redact_passport': true,
              'pii_types': <String>['email', 'bank_card'],
              'custom_regex': <String>[],
            },
            'manual_regions': <Map<String, Object?>>[
              <String, Object?>{
                'page': 2,
                'x': 10,
                'y': 20,
                'width': 100,
                'height': 30,
              },
            ],
            'fill_color': '#112233',
            'output_dir': env.path('out'),
          },
        );
        expect(res.statusCode, 202);
        await _waitFor(() => env.calls.isNotEmpty);
        expect(env.calls.last.kind, 'pdf.redact');
        expect(env.calls.last.input, <String, Object?>{
          'source': env.absPath('doc.pdf'),
          'autoPii': true,
          'piiTypes': <String>[
            'inn',
            'snils',
            'passportRf',
            'email',
            'bankCard',
          ],
          'regions': <Map<String, Object?>>[
            <String, Object?>{
              'pageIndex': 1,
              'left': 10.0,
              'top': 20.0,
              'right': 110.0,
              'bottom': 50.0,
              'fillArgb': 0xFF112233,
            },
          ],
          'outputDir': env.absDir('out'),
        });

        final manualOnly = await env.send(
          'POST',
          '/api/v1/jobs/redact',
          jsonBody: <String, Object?>{
            'source_path': env.path('doc.pdf'),
            'manual_regions': <Map<String, Object?>>[
              <String, Object?>{
                'page': 1,
                'x': 0,
                'y': 0,
                'width': 5,
                'height': 5,
              },
            ],
          },
        );
        expect(manualOnly.statusCode, 202);
        await _waitFor(() => env.calls.length >= 2);
        expect(env.calls.last.input['autoPii'], false);
        expect(env.calls.last.input.containsKey('piiTypes'), isFalse);
        expect(env.calls.last.input['regions'], <Map<String, Object?>>[
          <String, Object?>{
            'pageIndex': 0,
            'left': 0.0,
            'top': 0.0,
            'right': 5.0,
            'bottom': 5.0,
            'fillArgb': 0xFF000000,
          },
        ]);

        final customRegex = await env.send(
          'POST',
          '/api/v1/jobs/redact',
          jsonBody: <String, Object?>{
            'source_path': env.path('doc.pdf'),
            'rules': <String, Object?>{
              'custom_regex': <String>[r'\d+'],
            },
          },
        );
        expect(customRegex.statusCode, 400);
        expect(customRegex.jsonObject['error'], 'unsupported_rule');

        final noRules = await env.send(
          'POST',
          '/api/v1/jobs/redact',
          jsonBody: <String, Object?>{'source_path': env.path('doc.pdf')},
        );
        expect(noRules.statusCode, 400);

        final badPage = await env.send(
          'POST',
          '/api/v1/jobs/redact',
          jsonBody: <String, Object?>{
            'source_path': env.path('doc.pdf'),
            'rules': <String, Object?>{'redact_inn': true},
            'manual_regions': <Map<String, Object?>>[
              <String, Object?>{
                'page': 0,
                'x': 0,
                'y': 0,
                'width': 1,
                'height': 1,
              },
            ],
          },
        );
        expect(badPage.statusCode, 400);

        final badPii = await env.send(
          'POST',
          '/api/v1/jobs/redact',
          jsonBody: <String, Object?>{
            'source_path': env.path('doc.pdf'),
            'rules': <String, Object?>{
              'pii_types': <String>['unknown'],
            },
          },
        );
        expect(badPii.statusCode, 400);

        final badColor = await env.send(
          'POST',
          '/api/v1/jobs/redact',
          jsonBody: <String, Object?>{
            'source_path': env.path('doc.pdf'),
            'rules': <String, Object?>{'redact_inn': true},
            'fill_color': 'red',
          },
        );
        expect(badColor.statusCode, 400);
      },
    );

    test('jobs/transcribe: txt/srt/vtt, md → 400, model_path → 400', () async {
      final resTxt = await env.send(
        'POST',
        '/api/v1/jobs/transcribe',
        jsonBody: <String, Object?>{
          'source_path': env.path('audio.mp3'),
          'language': 'RU',
          'format': 'txt',
          'translate': true,
          'threads': 4,
          'output_dir': env.path('out'),
        },
      );
      expect(resTxt.statusCode, 202);
      await _waitFor(() => env.calls.isNotEmpty);
      expect(env.calls.last.kind, 'speech.transcribe');
      expect(env.calls.last.input, <String, Object?>{
        'source': env.absPath('audio.mp3'),
        'language': 'ru',
        'translate': true,
        'threads': 4,
        'txt': true,
        'srt': false,
        'vtt': false,
        'outputDir': env.absDir('out'),
      });

      final resSrt = await env.send(
        'POST',
        '/api/v1/jobs/transcribe',
        jsonBody: <String, Object?>{
          'source_path': env.path('audio.mp3'),
          'format': <String>['srt', 'vtt'],
        },
      );
      expect(resSrt.statusCode, 202);
      await _waitFor(() => env.calls.length >= 2);
      expect(env.calls.last.input, <String, Object?>{
        'source': env.absPath('audio.mp3'),
        'language': 'auto',
        'translate': false,
        'txt': false,
        'srt': true,
        'vtt': true,
      });

      final resDefault = await env.send(
        'POST',
        '/api/v1/jobs/transcribe',
        jsonBody: <String, Object?>{'source_path': env.path('audio.mp3')},
      );
      expect(resDefault.statusCode, 202);
      await _waitFor(() => env.calls.length >= 3);
      expect(env.calls.last.input['txt'], true);
      expect(env.calls.last.input['srt'], true);
      expect(env.calls.last.input['vtt'], false);

      final md = await env.send(
        'POST',
        '/api/v1/jobs/transcribe',
        jsonBody: <String, Object?>{
          'source_path': env.path('audio.mp3'),
          'format': 'md',
        },
      );
      expect(md.statusCode, 400);
      expect(md.text, contains('txt'));

      final mdInList = await env.send(
        'POST',
        '/api/v1/jobs/transcribe',
        jsonBody: <String, Object?>{
          'source_path': env.path('audio.mp3'),
          'format': <String>['txt', 'md'],
        },
      );
      expect(mdInList.statusCode, 400);

      final badThreads = await env.send(
        'POST',
        '/api/v1/jobs/transcribe',
        jsonBody: <String, Object?>{
          'source_path': env.path('audio.mp3'),
          'threads': 0,
        },
      );
      expect(badThreads.statusCode, 400);

      final badLanguage = await env.send(
        'POST',
        '/api/v1/jobs/transcribe',
        jsonBody: <String, Object?>{
          'source_path': env.path('audio.mp3'),
          'language': 'russian',
        },
      );
      expect(badLanguage.statusCode, 400);

      final modelPath = await env.send(
        'POST',
        '/api/v1/jobs/transcribe',
        jsonBody: <String, Object?>{
          'source_path': env.path('audio.mp3'),
          'model_path': '/models/ggml-small.bin',
        },
      );
      expect(modelPath.statusCode, 400);
      expect(modelPath.jsonObject['error'], 'unsupported_option');
    });

    test('jobs/mail-merge: spreadsheet.mailMerge', () async {
      final res = await env.send(
        'POST',
        '/api/v1/jobs/mail-merge',
        jsonBody: <String, Object?>{
          'template_path': env.path('template.docx'),
          'data_path': env.path('data.xlsx'),
          'output_dir': env.path('out'),
          'file_name_template': 'Акт_{{Номер}}',
          'sheet_name': 'Реестр',
        },
      );
      expect(res.statusCode, 202);
      await _waitFor(() => env.calls.isNotEmpty);
      expect(env.calls.last.kind, 'spreadsheet.mailMerge');
      expect(env.calls.last.input, <String, Object?>{
        'template': env.absPath('template.docx'),
        'data': env.absPath('data.xlsx'),
        'outputDir': env.absDir('out'),
        'fileNameTemplate': 'Акт_{{Номер}}',
        'sheetName': 'Реестр',
      });

      final missing = await env.send(
        'POST',
        '/api/v1/jobs/mail-merge',
        jsonBody: <String, Object?>{
          'template_path': env.path('missing.docx'),
          'data_path': env.path('data.xlsx'),
        },
      );
      expect(missing.statusCode, 400);
    });

    test('GET /api/v1/jobs/{id}: 202 → done, outputs/metrics, 404', () async {
      final created = await env.send(
        'POST',
        '/api/v1/jobs/convert',
        jsonBody: <String, Object?>{
          'source_path': env.path('doc.docx'),
          'target_format': 'pdf',
        },
      );
      expect(created.statusCode, 202);
      final jobId = created.jsonObject['job_id'] as String;
      await _waitFor(() => !env.queue.isBusy);

      final res = await env.send('GET', '/api/v1/jobs/$jobId');
      expect(res.statusCode, 200);
      final json = res.jsonObject;
      expect(json['job_id'], jobId);
      expect(json['kind'], 'convert.file');
      expect(json['status'], 'done');
      expect(json['progress'], 1.0);
      expect(json['error'], isNull);
      expect(json['outputs'], <String>[
        p.join(env.sandbox.path, 'out', 'result_convert_file.dat'),
      ]);
      expect(json['metrics'], <String, Object?>{
        'fake': true,
        'kind': 'convert.file',
      });
      expect(json['bytes_in'], 10);
      expect(json['bytes_out'], 20);
      expect(json.containsKey('input'), isFalse);
      expect(json.containsKey('input_json'), isFalse);
      expect(json['created_at'], isA<String>());
      expect(json['started_at'], isA<String>());
      expect(json['finished_at'], isA<String>());
      expect(json['duration_ms'], isA<int>());

      final missing = await env.send('GET', '/api/v1/jobs/job_missing');
      expect(missing.statusCode, 404);
      expect(missing.jsonObject['error'], 'not_found');
    });

    test('ошибки: 405, 404, невалидный JSON, лимит тела 413', () async {
      final wrongMethod = await env.send('DELETE', '/api/v1/presets');
      expect(wrongMethod.statusCode, 405);
      expect(wrongMethod.jsonObject['error'], 'method_not_allowed');
      expect(wrongMethod.headers.value('allow'), 'GET');
      expect(
        wrongMethod.headers.value(HttpHeaders.contentTypeHeader),
        'application/json; charset=utf-8',
      );

      final getJobAction = await env.send('GET', '/api/v1/jobs/ocr');
      expect(getJobAction.statusCode, 405);
      expect(getJobAction.headers.value('allow'), 'POST');

      final notFound = await env.send('GET', '/api/v1/unknown');
      expect(notFound.statusCode, 404);
      expect(notFound.jsonObject['error'], 'not_found');

      final unknownNoToken = await env.send(
        'GET',
        '/api/v1/unknown',
        auth: false,
      );
      expect(unknownNoToken.statusCode, 401);

      final outside = await env.send('GET', '/other', auth: false);
      expect(outside.statusCode, 404);

      final badJson = await env.send(
        'POST',
        '/api/v1/jobs/convert',
        rawBody: utf8.encode('{bad'),
        headers: const <String, String>{'content-type': 'application/json'},
      );
      expect(badJson.statusCode, 400);
      expect(badJson.jsonObject['error'], 'invalid_json');

      final notObject = await env.send(
        'POST',
        '/api/v1/jobs/convert',
        rawBody: utf8.encode('[1,2]'),
      );
      expect(notObject.statusCode, 400);

      final emptyBody = await env.send('POST', '/api/v1/jobs/convert');
      expect(emptyBody.statusCode, 400);

      final bigBody = utf8.encode(
        jsonEncode(<String, Object?>{
          'source_path': env.path('doc.pdf'),
          'pad': 'x' * (1024 * 1024),
        }),
      );
      expect(bigBody.length, greaterThan(1024 * 1024));
      final tooLarge = await env.send(
        'POST',
        '/api/v1/jobs/convert',
        rawBody: bigBody,
      );
      expect(tooLarge.statusCode, 413);
      expect(tooLarge.jsonObject['error'], 'payload_too_large');
      expect(env.calls, isEmpty);
    });

    test('lan-drop/share без обработчика возвращает 503', () async {
      final res = await env.send(
        'POST',
        '/api/v1/lan-drop/share',
        jsonBody: <String, Object?>{
          'path': env.path('doc.pdf'),
          'ttl_sec': 120,
        },
      );
      expect(res.statusCode, 503);
      expect(res.jsonObject['error'], 'lan_drop_unavailable');
    });

    test(
      'verify-signature: встроенная подпись PDF, detached CMS и ошибки',
      () async {
        final signedPdf = File('test/fixtures/signature/signed.pdf');
        expect(await signedPdf.exists(), isTrue);

        final pdfRes = await env.send(
          'POST',
          '/api/v1/jobs/verify-signature',
          jsonBody: <String, Object?>{'source_path': signedPdf.path},
        );
        expect(pdfRes.statusCode, 200);
        final pdfJson = pdfRes.jsonObject;
        expect(pdfJson['valid'], true);
        final signatures = (pdfJson['signatures'] as List).map(_asMap).toList();
        expect(signatures, hasLength(1));
        expect(signatures.single['kind'], 'pdf_embedded');
        expect(signatures.single['field_name'], 'Signature1');
        expect(signatures.single['valid'], true);
        final signers = (signatures.single['signers'] as List)
            .map(_asMap)
            .toList();
        expect(signers.single['status'], 'valid');
        expect(signers.single['common_name'], contains('OmniForge Test'));

        final docBin = File('test/fixtures/signature/doc.bin');
        final detached = File('test/fixtures/signature/detached.p7s');
        final detachedRes = await env.send(
          'POST',
          '/api/v1/jobs/verify-signature',
          jsonBody: <String, Object?>{
            'source_path': docBin.path,
            'detached_signature_path': detached.path,
          },
        );
        expect(detachedRes.statusCode, 200);
        expect(detachedRes.jsonObject['valid'], true);
        final detachedSignatures =
            (detachedRes.jsonObject['signatures'] as List).map(_asMap).toList();
        expect(detachedSignatures.single['kind'], 'cms_detached');
        final detachedSigners = (detachedSignatures.single['signers'] as List)
            .map(_asMap)
            .toList();
        expect(detachedSigners.single['status'], 'valid');

        final tampered = File(p.join(env.sandbox.path, 'tampered.bin'));
        final originalBytes = await docBin.readAsBytes();
        final tamperedBytes = List<int>.from(originalBytes);
        tamperedBytes[0] = tamperedBytes[0] ^ 0xFF;
        await tampered.writeAsBytes(tamperedBytes, flush: true);
        final tamperedRes = await env.send(
          'POST',
          '/api/v1/jobs/verify-signature',
          jsonBody: <String, Object?>{
            'source_path': tampered.path,
            'detached_signature_path': detached.path,
          },
        );
        expect(tamperedRes.statusCode, 200);
        expect(tamperedRes.jsonObject['valid'], false);

        final missing = await env.send(
          'POST',
          '/api/v1/jobs/verify-signature',
          jsonBody: <String, Object?>{'source_path': env.path('missing.pdf')},
        );
        expect(missing.statusCode, 400);

        final nonPdfNoSignature = await env.send(
          'POST',
          '/api/v1/jobs/verify-signature',
          jsonBody: <String, Object?>{'source_path': docBin.path},
        );
        expect(nonPdfNoSignature.statusCode, 400);

        final badCms = File(p.join(env.sandbox.path, 'bad.p7s'));
        await badCms.writeAsString('not a cms', flush: true);
        final badCmsRes = await env.send(
          'POST',
          '/api/v1/jobs/verify-signature',
          jsonBody: <String, Object?>{
            'source_path': docBin.path,
            'detached_signature_path': badCms.path,
          },
        );
        expect(badCmsRes.statusCode, 400);
        expect(badCmsRes.jsonObject['error'], 'invalid_signature');

        final stampRes = await env.send(
          'POST',
          '/api/v1/jobs/verify-signature',
          jsonBody: <String, Object?>{
            'source_path': signedPdf.path,
            'apply_stamp': true,
            'output_dir': env.path('out'),
          },
        );
        expect(stampRes.statusCode, 202);
        final stampJson = stampRes.jsonObject;
        expect(stampJson['valid'], true);
        expect(stampJson['job_id'], startsWith('job_'));
        await _waitFor(
          () => env.calls.any((call) => call.kind == 'pdf.signatureStamp'),
        );
        final stampCall = env.calls.firstWhere(
          (call) => call.kind == 'pdf.signatureStamp',
        );
        expect(stampCall.input['source'], p.normalize(signedPdf.absolute.path));
        final lines = (stampCall.input['lines'] as List).cast<String>();
        expect(lines, contains('Подпись действительна'));
        expect(lines.join(' '), contains('OmniForge Test'));
        expect(stampCall.input['outputDir'], env.absDir('out'));

        final stampNonPdf = await env.send(
          'POST',
          '/api/v1/jobs/verify-signature',
          jsonBody: <String, Object?>{
            'source_path': docBin.path,
            'detached_signature_path': detached.path,
            'apply_stamp': true,
          },
        );
        expect(stampNonPdf.statusCode, 400);
      },
    );

    test(
      'WebSocket: hello, события задачи и остановка опроса после отключения',
      () async {
        final ws = await _WsClient.connect(env.wsUri(token: _defaultToken));
        final broadcastEvents = <Map<String, Object?>>[];
        final eventSub = env.server.events.listen(broadcastEvents.add);
        try {
          await _waitFor(
            () => ws.hasEvent('hello'),
            reason: 'приветствие WebSocket не получено',
          );
          expect(
            _asMap(ws.findEvent('hello')!['payload'])['version'],
            '1.2.3-test',
          );
          expect(env.server.connectedEventClients, 1);
          expect(env.server.isEventPolling, isTrue);

          final created = await env.send(
            'POST',
            '/api/v1/jobs/convert',
            jsonBody: <String, Object?>{
              'source_path': env.path('doc.docx'),
              'target_format': 'pdf',
            },
          );
          expect(created.statusCode, 202);
          final jobId = created.jsonObject['job_id'] as String;
          await _waitFor(
            () => ws.hasEvent('job.done', jobId: jobId),
            reason: 'событие job.done не получено',
          );
          final done = ws.findEvent('job.done', jobId: jobId)!;
          expect(done['timestamp'], '2026-12-27T10:30:00.000Z');
          final payload = _asMap(done['payload']);
          expect(payload['job_id'], jobId);
          expect(payload['status'], 'done');
          expect(payload['percentage'], 100);
          expect(payload['outputs'], <String>[
            p.join(env.sandbox.path, 'out', 'result_convert_file.dat'),
          ]);
          expect(payload['metrics'], <String, Object?>{
            'fake': true,
            'kind': 'convert.file',
          });
          expect(
            broadcastEvents.any((event) => event['event'] == 'job.done'),
            isTrue,
          );

          final audits = await env.db.recentAudit(limit: 50);
          expect(
            audits.any(
              (entry) =>
                  entry.operation == 'GET /api/v1/events' &&
                  entry.status == '101',
            ),
            isTrue,
          );
        } finally {
          await eventSub.cancel();
          await ws.close();
        }
        await _waitFor(
          () =>
              !env.server.isEventPolling &&
              env.server.connectedEventClients == 0,
          reason: 'опрос событий не остановлен после отключения клиента',
        );
      },
    );

    test('WebSocket: 401 до upgrade, 400 без Upgrade-заголовков', () async {
      final wrongQuery = await env.send(
        'GET',
        '/api/v1/events?token=wrong',
        auth: false,
      );
      expect(wrongQuery.statusCode, 401);
      expect(wrongQuery.jsonObject['error'], 'unauthorized');

      final wrongHeader = await env.send(
        'GET',
        '/api/v1/events',
        auth: false,
        headers: const <String, String>{'authorization': 'Bearer wrong'},
      );
      expect(wrongHeader.statusCode, 401);

      final noUpgrade = await env.send(
        'GET',
        '/api/v1/events?token=$_defaultToken',
        auth: false,
      );
      expect(noUpgrade.statusCode, 400);
      expect(noUpgrade.jsonObject['error'], 'upgrade_required');
    });

    test(
      'WebSocket: stop закрывает сокет кодом 1001, stop идемпотентен',
      () async {
        final ws = await _WsClient.connect(env.wsUri(token: _defaultToken));
        await _waitFor(() => ws.hasEvent('hello'));
        final closed = ws.closed;
        await env.server.stop();
        expect(env.server.isRunning, isFalse);
        expect(env.server.port, isNull);
        expect(env.server.loopbackUrl, isNull);
        expect(env.server.isEventPolling, isFalse);
        expect(env.server.connectedEventClients, 0);
        await closed.timeout(const Duration(seconds: 5));
        expect(ws.closeCode, WebSocketStatus.goingAway);
        await env.server.stop();
        await ws.close();
      },
    );

    test('ошибка запуска при занятом порте → ApiServerException', () async {
      final blocker = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final sandbox = await Directory.systemTemp.createTemp('omniforge_busy_');
      final temp = TempFileManager(Directory(p.join(sandbox.path, 'temp')));
      final db = AppDatabase.memory();
      final queue = JobQueueService(database: db, tempFileManager: temp);
      final server = LocalApiServer(
        database: db,
        queue: queue,
        config: ApiConfig(port: blocker.port, token: 'busy-token'),
      );
      try {
        await expectLater(server.start(), throwsA(isA<ApiServerException>()));
        expect(server.isRunning, isFalse);
        expect(server.port, isNull);
      } finally {
        await server.stop();
        await blocker.close(force: true);
        queue.dispose();
        await db.close();
        if (await sandbox.exists()) {
          await sandbox.delete(recursive: true);
        }
      }
    });
  });

  group('LocalApiServer (loopback без токена)', () {
    late _TestEnv env;

    setUp(() async {
      env = await _TestEnv.start(config: ApiConfig(port: 0));
    });

    tearDown(() async {
      await env.dispose();
    });

    test('запросы без авторизации разрешены, аудит ведётся', () async {
      expect(env.defaultToken, isNull);
      final presets = await env.send('GET', '/api/v1/presets');
      expect(presets.statusCode, 200);
      final convert = await env.send(
        'POST',
        '/api/v1/jobs/convert',
        jsonBody: <String, Object?>{
          'source_path': env.path('doc.docx'),
          'target_format': 'pdf',
        },
      );
      expect(convert.statusCode, 202);
      final audits = await env.db.recentAudit();
      expect(
        audits.where(
          (entry) =>
              entry.operation == 'POST /api/v1/jobs/convert' &&
              entry.status == '202',
        ),
        isNotEmpty,
      );
      final health = await env.send('GET', '/api/v1/health');
      expect(health.statusCode, 200);
      expect(health.jsonObject['engines'], isEmpty);
      expect(env.server.lanUrls, isEmpty);
    });

    test('WebSocket без токена подключается и получает hello', () async {
      final ws = await _WsClient.connect(env.wsUri());
      try {
        await _waitFor(() => ws.hasEvent('hello'));
        expect(
          _asMap(ws.findEvent('hello')!['payload'])['version'],
          '1.2.3-test',
        );
      } finally {
        await ws.close();
      }
    });

    test('stop идемпотентен и допускает повторный start', () async {
      await env.server.stop();
      await env.server.stop();
      expect(env.server.isRunning, isFalse);
      await env.server.start();
      expect(env.server.isRunning, isTrue);
      expect(env.server.port, isNotNull);
      final res = await env.send('GET', '/api/v1/presets');
      expect(res.statusCode, 200);
    });
  });

  group('LocalApiServer (LAN-режим)', () {
    test('LAN-режим требует токен для эндпоинтов, health открыт', () async {
      final env = await _TestEnv.start(
        config: ApiConfig(
          allowLan: true,
          bindAddress: InternetAddress.loopbackIPv4,
          port: 0,
          token: 'lan-secret',
        ),
      );
      try {
        expect(env.server.config.allowLan, isTrue);
        final noToken = await env.send('GET', '/api/v1/presets', auth: false);
        expect(noToken.statusCode, 401);
        final wrong = await env.send(
          'GET',
          '/api/v1/presets',
          auth: false,
          headers: const <String, String>{'authorization': 'Bearer lan-wrong'},
        );
        expect(wrong.statusCode, 401);
        final ok = await env.send(
          'GET',
          '/api/v1/presets',
          auth: false,
          headers: const <String, String>{'authorization': 'Bearer lan-secret'},
        );
        expect(ok.statusCode, 200);
        final health = await env.send('GET', '/api/v1/health', auth: false);
        expect(health.statusCode, 200);
        final wsHealth = await env.send(
          'GET',
          '/api/v1/jobs/job_missing',
          auth: false,
        );
        expect(wsHealth.statusCode, 401);
      } finally {
        await env.dispose();
      }
    });
  });

  group('LocalApiServer (пользовательские обработчики)', () {
    test('lanDropShareHandler: 201, нормализация путей и валидация', () async {
      Map<String, Object?>? received;
      final env = await _TestEnv.start(
        lanDropShareHandler: (body) async {
          received = Map<String, Object?>.from(body);
          return <String, Object?>{
            'id': 'sess-1',
            'url': 'http://192.168.1.2:5000/d/token',
            'ttl_sec': body['ttl_sec'],
          };
        },
      );
      try {
        final res = await env.send(
          'POST',
          '/api/v1/lan-drop/share',
          jsonBody: <String, Object?>{
            'path': env.path('doc.pdf'),
            'ttl_sec': 300,
          },
        );
        expect(res.statusCode, 201);
        expect(res.jsonObject['id'], 'sess-1');
        expect(received?['path'], env.absPath('doc.pdf'));
        expect(received?['ttl_sec'], 300);

        final pathsRes = await env.send(
          'POST',
          '/api/v1/lan-drop/share',
          jsonBody: <String, Object?>{
            'paths': <String>[env.path('doc.pdf'), env.path('notes.txt')],
          },
        );
        expect(pathsRes.statusCode, 201);
        expect(received?['paths'], <String>[
          env.absPath('doc.pdf'),
          env.absPath('notes.txt'),
        ]);

        final missing = await env.send(
          'POST',
          '/api/v1/lan-drop/share',
          jsonBody: <String, Object?>{'path': env.path('missing.pdf')},
        );
        expect(missing.statusCode, 400);

        final noFiles = await env.send(
          'POST',
          '/api/v1/lan-drop/share',
          jsonBody: <String, Object?>{'ttl_sec': 10},
        );
        expect(noFiles.statusCode, 400);

        final badTtl = await env.send(
          'POST',
          '/api/v1/lan-drop/share',
          jsonBody: <String, Object?>{
            'path': env.path('doc.pdf'),
            'ttl_sec': 0,
          },
        );
        expect(badTtl.statusCode, 400);
      } finally {
        await env.dispose();
      }
    });

    test('verifySignatureHandler вызывается с проверенными файлами', () async {
      ({String source, String? detached, bool applyStamp})? captured;
      final env = await _TestEnv.start(
        verifySignatureHandler:
            (
              File source, {
              String? detachedSignature,
              bool applyStamp = false,
            }) async {
              captured = (
                source: source.path,
                detached: detachedSignature,
                applyStamp: applyStamp,
              );
              return <String, Object?>{
                'valid': true,
                'handler': true,
                'apply_stamp': applyStamp,
                'detached': detachedSignature,
              };
            },
      );
      try {
        final res = await env.send(
          'POST',
          '/api/v1/jobs/verify-signature',
          jsonBody: <String, Object?>{
            'source_path': env.path('doc.pdf'),
            'detached_signature_path': env.path('notes.txt'),
            'apply_stamp': true,
          },
        );
        expect(res.statusCode, 200);
        expect(res.jsonObject, <String, Object?>{
          'valid': true,
          'handler': true,
          'apply_stamp': true,
          'detached': env.absPath('notes.txt'),
        });
        expect(captured?.source, env.absPath('doc.pdf'));
        expect(captured?.detached, env.absPath('notes.txt'));
        expect(captured?.applyStamp, isTrue);

        final missing = await env.send(
          'POST',
          '/api/v1/jobs/verify-signature',
          jsonBody: <String, Object?>{'source_path': env.path('missing.pdf')},
        );
        expect(missing.statusCode, 400);
      } finally {
        await env.dispose();
      }
    });

    test(
      'WebSocket: job.queued/job.progress/job.done для медленного задания',
      () async {
        final gate = Completer<void>();
        final started = Completer<void>();
        final env = await _TestEnv.start(
          configureHandlers: (queue, calls, root) {
            queue.registerHandler('test.slow', (context) async {
              calls.add(
                _RecordedCall(
                  kind: context.kind,
                  input: Map<String, Object?>.from(context.input),
                  jobId: context.jobId,
                ),
              );
              context.progress(0.5, stage: 'Половина');
              if (!started.isCompleted) started.complete();
              await gate.future;
              return const JobOutcome(
                outputs: <String>['/tmp/slow.txt'],
                metrics: <String, Object?>{'slow': true},
              );
            });
          },
        );
        try {
          final ws = await _WsClient.connect(env.wsUri(token: _defaultToken));
          try {
            await _waitFor(() => ws.hasEvent('hello'));
            final jobId = await env.queue.enqueue(
              const JobRequest(
                kind: 'test.slow',
                input: <String, Object?>{'n': 1},
                id: 'job_slow_1',
              ),
            );
            expect(jobId, 'job_slow_1');
            await started.future.timeout(const Duration(seconds: 5));
            await _waitFor(
              () => ws.messages.any((message) {
                if (message['event'] != 'job.progress') return false;
                final payload = _asMap(message['payload']);
                return payload['job_id'] == 'job_slow_1' &&
                    payload['percentage'] == 50 &&
                    payload['current_stage'] == 'Половина';
              }),
              reason: 'событие job.progress не получено',
            );
            expect(
              ws.messages.any((message) {
                final event = message['event'];
                if (event != 'job.queued' && event != 'job.status') {
                  return false;
                }
                final payload = _asMap(message['payload']);
                return payload['job_id'] == 'job_slow_1';
              }),
              isTrue,
            );
            gate.complete();
            await _waitFor(
              () => ws.hasEvent('job.done', jobId: 'job_slow_1'),
              reason: 'событие job.done не получено',
            );
            final done = ws.findEvent('job.done', jobId: 'job_slow_1')!;
            final payload = _asMap(done['payload']);
            expect(payload['outputs'], <String>['/tmp/slow.txt']);
            expect(payload['metrics'], <String, Object?>{'slow': true});
          } finally {
            if (!gate.isCompleted) gate.complete();
            await ws.close();
          }
          await _waitFor(() => !env.server.isEventPolling);
        } finally {
          await env.dispose();
        }
      },
    );

    test('WebSocket: события job.failed и job.cancelled', () async {
      final env = await _TestEnv.start(
        registerDefaultHandlers: false,
        configureHandlers: (queue, calls, root) {
          queue.registerHandler('test.fail', (context) async {
            context.progress(0.4, stage: 'Перед сбоем');
            throw const EngineException('Сбой движка');
          });
        },
      );
      try {
        final ws = await _WsClient.connect(env.wsUri(token: _defaultToken));
        try {
          await _waitFor(() => ws.hasEvent('hello'));
          env.queue.pause();
          await env.queue.enqueue(
            const JobRequest(
              kind: 'test.fail',
              input: <String, Object?>{},
              id: 'job_cancel_1',
            ),
          );
          await _waitFor(
            () => ws.hasEvent('job.queued', jobId: 'job_cancel_1'),
            reason: 'событие job.queued не получено',
          );
          await env.queue.cancel('job_cancel_1');
          await _waitFor(
            () => ws.hasEvent('job.cancelled', jobId: 'job_cancel_1'),
            reason: 'событие job.cancelled не получено',
          );
          final cancelledPayload = _asMap(
            ws.findEvent('job.cancelled', jobId: 'job_cancel_1')!['payload'],
          );
          expect(cancelledPayload['status'], 'cancelled');

          env.queue.resume();
          await env.queue.enqueue(
            const JobRequest(
              kind: 'test.fail',
              input: <String, Object?>{},
              id: 'job_fail_1',
            ),
          );
          await _waitFor(
            () => ws.hasEvent('job.failed', jobId: 'job_fail_1'),
            reason: 'событие job.failed не получено',
          );
          final failedPayload = _asMap(
            ws.findEvent('job.failed', jobId: 'job_fail_1')!['payload'],
          );
          expect(failedPayload['status'], 'failed');
          expect(failedPayload['error'], 'Сбой движка');
        } finally {
          await ws.close();
        }
      } finally {
        await env.dispose();
      }
    });

    test(
      'allowedRoots: PathGuard отклоняет пути вне allowlist (403)',
      () async {
        final env = await _TestEnv.start(restrictToSandbox: true);
        try {
          final ok = await env.send(
            'POST',
            '/api/v1/jobs/convert',
            jsonBody: <String, Object?>{
              'source_path': env.path('doc.docx'),
              'target_format': 'pdf',
            },
          );
          expect(ok.statusCode, 202);
          final forbidden = await env.send(
            'POST',
            '/api/v1/jobs/convert',
            jsonBody: <String, Object?>{
              'source_path': 'test/fixtures/signature/doc.bin',
              'target_format': 'txt',
            },
          );
          expect(forbidden.statusCode, 403);
          expect(forbidden.jsonObject['error'], 'forbidden');
        } finally {
          await env.dispose();
        }
      },
    );
  });
}
