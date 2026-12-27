import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/integration/cli/omniforge_cli.dart';
import 'package:path/path.dart' as p;

class _FakeReply {
  const _FakeReply(this.statusCode, this.body);

  final int statusCode;
  final Object? body;
}

class _RecordedRequest {
  _RecordedRequest({
    required this.method,
    required this.path,
    required this.pathSegments,
    required this.queryParameters,
    required this.headers,
    required this.rawBody,
    required this.jsonBody,
  });

  final String method;
  final String path;
  final List<String> pathSegments;
  final Map<String, String> queryParameters;
  final Map<String, String> headers;
  final String rawBody;
  final Object? jsonBody;

  Map<String, Object?> get jsonMap {
    final body = jsonBody;
    if (body is Map) {
      return <String, Object?>{
        for (final entry in body.entries) '${entry.key}': entry.value,
      };
    }
    fail('Ожидался JSON-объект в теле запроса, получено: $rawBody');
  }
}

typedef _FakeResponder = FutureOr<_FakeReply> Function(
  _RecordedRequest request,
  _FakeApiServer server,
);

class _FakeApiServer {
  _FakeApiServer._(this._server, this._responder);

  final HttpServer _server;
  final _FakeResponder _responder;
  final List<_RecordedRequest> requests = <_RecordedRequest>[];

  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  List<_RecordedRequest> requestsTo(String method, String path) {
    return requests
        .where((request) => request.method == method && request.path == path)
        .toList(growable: false);
  }

  Future<void> close() => _server.close(force: true);
}

Map<String, Object?> _jobBody(
  String id,
  String status, {
  String kind = 'job.test',
  String? error,
  List<String> outputs = const <String>[],
  int bytesIn = 10,
  int bytesOut = 20,
}) {
  return <String, Object?>{
    'job_id': id,
    'kind': kind,
    'status': status,
    'progress': status == 'done' ? 1.0 : 0.5,
    'stage': status == 'done' ? 'done' : 'processing',
    'pipeline_id': null,
    'created_at': '2026-12-27T10:30:00.000Z',
    'started_at': '2026-12-27T10:30:01.000Z',
    'finished_at': status == 'done' ? '2026-12-27T10:30:02.000Z' : null,
    'duration_ms': status == 'done' ? 1000 : null,
    'bytes_in': bytesIn,
    'bytes_out': status == 'done' ? bytesOut : 0,
    'error': error,
    'outputs': outputs,
    'metrics': <String, Object?>{'fake': true},
  };
}

FutureOr<_FakeReply> _defaultResponder(
  _RecordedRequest request,
  _FakeApiServer server,
) {
  if (request.method == 'GET' && request.path == '/api/v1/health') {
    return const _FakeReply(200, <String, Object?>{
      'status': 'ready',
      'version': '1.0.0-test',
      'host_platform': 'windows-x64',
      'engines': <String, Object?>{
        'ocr': <String, Object?>{
          'name': 'RapidOCR-json',
          'available': true,
          'version': '1.1.0',
        },
        'media': <String, Object?>{
          'name': 'FFmpeg',
          'available': false,
          'message': 'не установлен',
        },
      },
      'max_concurrent_jobs': 4,
    });
  }
  if (request.method == 'GET' && request.path == '/api/v1/search') {
    final query = request.queryParameters['q'] ?? '';
    final limitRaw = request.queryParameters['limit'];
    return _FakeReply(200, <String, Object?>{
      'query': query,
      'count': 1,
      'limit': int.tryParse(limitRaw ?? '') ?? 20,
      'offset': 0,
      'hits': <Object?>[
        <String, Object?>{
          'id': 'doc-1',
          'path': 'C:\\Docs\\Договор.pdf',
          'title': 'Договор поставки',
          'snippet': 'фрагмент про $query',
          'rank': 0.75,
        },
      ],
    });
  }
  if (request.method == 'POST' &&
      request.path == '/api/v1/jobs/verify-signature') {
    final body = request.jsonMap;
    if (body['apply_stamp'] == true) {
      return const _FakeReply(202, <String, Object?>{
        'valid': true,
        'source': 'C:\\Docs\\signed.pdf',
        'signatures': <Object?>[],
        'job_id': 'job_stamp_default',
        'status': 'queued',
        'created_at': '2026-12-27T10:30:00.000Z',
      });
    }
    return _FakeReply(200, <String, Object?>{
      'valid': true,
      'source': body['source_path'],
      'signatures': <Object?>[
        <String, Object?>{
          'kind': 'pdf_embedded',
          'field_name': 'Signature1',
          'valid': true,
          'signers': <Object?>[
            <String, Object?>{
              'common_name': 'ООО Тест',
              'organization': 'ООО Тест',
              'status': 'valid',
            },
          ],
        },
      ],
    });
  }
  if (request.method == 'POST' && request.path.startsWith('/api/v1/jobs/')) {
    return const _FakeReply(202, <String, Object?>{
      'job_id': 'job_default_1',
      'status': 'queued',
      'created_at': '2026-12-27T10:30:00.000Z',
    });
  }
  if (request.method == 'GET' &&
      request.pathSegments.length == 4 &&
      request.pathSegments[0] == 'api' &&
      request.pathSegments[1] == 'v1' &&
      request.pathSegments[2] == 'jobs') {
    return _FakeReply(
      200,
      _jobBody(
        request.pathSegments[3],
        'done',
        outputs: <String>['C:\\Out\\result.bin'],
      ),
    );
  }
  return const _FakeReply(404, <String, Object?>{
    'error': 'not_found',
    'message': 'Эндпоинт не найден.',
  });
}

Future<_FakeApiServer> _startFakeApi({_FakeResponder? responder}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final fake = _FakeApiServer._(server, responder ?? _defaultResponder);
  server.listen((request) async {
    try {
      final rawBody = await utf8.decodeStream(request);
      Object? jsonBody;
      final trimmedBody = rawBody.trim();
      if (trimmedBody.isNotEmpty) {
        try {
          jsonBody = jsonDecode(trimmedBody);
        } on FormatException {
          jsonBody = null;
        }
      }
      final headers = <String, String>{};
      request.headers.forEach((name, values) {
        headers[name.toLowerCase()] = values.join(',');
      });
      final recorded = _RecordedRequest(
        method: request.method,
        path: request.uri.path,
        pathSegments: List<String>.of(request.uri.pathSegments),
        queryParameters: Map<String, String>.of(request.uri.queryParameters),
        headers: headers,
        rawBody: rawBody,
        jsonBody: jsonBody,
      );
      fake.requests.add(recorded);
      final reply = await fake._responder(recorded, fake);
      final bytes = utf8.encode(jsonEncode(reply.body));
      request.response.statusCode = reply.statusCode;
      request.response.headers.set(
        HttpHeaders.contentTypeHeader,
        'application/json; charset=utf-8',
      );
      request.response.add(bytes);
      await request.response.close();
    } on Object catch (error) {
      try {
        request.response.statusCode = HttpStatus.internalServerError;
        request.response.write(
          jsonEncode(<String, Object?>{
            'error': 'fake_handler_error',
            'message': '$error',
          }),
        );
        await request.response.close();
      } on Object catch (_) {
        // Соединение уже закрыто клиентом или сервером — тест не должен падать здесь.
      }
    }
  });
  return fake;
}

class _CliRun {
  const _CliRun(this.exitCode, this.stdoutText, this.stderrText);

  final int exitCode;
  final String stdoutText;
  final String stderrText;

  Map<String, Object?> get jsonMap {
    final decoded = jsonDecode(stdoutText.trim());
    if (decoded is! Map) {
      fail('Ожидался JSON-объект в stdout, получено: $stdoutText');
    }
    return <String, Object?>{
      for (final entry in decoded.entries) '${entry.key}': entry.value,
    };
  }
}

Future<_CliRun> _run(
  List<String> args, {
  Map<String, String>? environment,
  Duration pollInterval = const Duration(milliseconds: 5),
}) async {
  final out = StringBuffer();
  final err = StringBuffer();
  final code = await runOmniforgeCli(
    args,
    stdout: out,
    stderr: err,
    pollInterval: pollInterval,
    environment: environment ?? const <String, String>{},
  );
  return _CliRun(code, out.toString(), err.toString());
}

void _expectErrorEnvelope(
  _CliRun run,
  int expectedCode, {
  String? containsText,
}) {
  final json = run.jsonMap;
  expect(json['ok'], false);
  final rawError = json['error'];
  expect(rawError, isA<Map>());
  final error = (rawError! as Map).cast<String, Object?>();
  expect(error['code'], expectedCode);
  final message = error['message'];
  expect(message, isA<String>());
  expect((message! as String).trim(), isNotEmpty);
  if (containsText != null) {
    expect(message as String, contains(containsText));
  }
  expect(run.stderrText.trim(), isNotEmpty);
  final lines = run.stdoutText.trim().split('\n');
  expect(lines, hasLength(1));
}

Future<String> _createFile(
  Directory dir,
  String name, [
  String content = 'data',
]) async {
  final file = File('${dir.path}${Platform.pathSeparator}$name');
  await file.writeAsString(content, flush: true);
  return file.path;
}

Future<_FakeApiServer> _api({_FakeResponder? responder}) async {
  final server = await _startFakeApi(responder: responder);
  addTearDown(server.close);
  return server;
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('omniforge_cli_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      try {
        await tempDir.delete(recursive: true);
      } on FileSystemException {
        // Каталог мог быть удалён или занят ОС — проверка безопасна.
        await tempDir.exists();
      }
    }
  });

  group('справка и версия', () {
    test('--help: общая справка, exit 0, без сети', () async {
      final run = await _run(<String>['--help']);
      expect(run.exitCode, 0);
      expect(run.stderrText, isEmpty);
      for (final command in <String>[
        'health',
        'search',
        'ocr',
        'convert',
        'compress',
        'merge',
        'pipeline',
        'transcribe',
        'diff',
        'redact',
        'mail-merge',
        'verify-signature',
      ]) {
        expect(run.stdoutText, contains(command), reason: command);
      }
      expect(run.stdoutText, contains('--json'));
      expect(run.stdoutText, contains('--api-url'));
      expect(run.stdoutText, contains('Коды возврата'));
    });

    test('-h и справка по команде', () async {
      final shortHelp = await _run(<String>['-h']);
      expect(shortHelp.exitCode, 0);
      expect(shortHelp.stdoutText, contains('Использование:'));

      final ocrHelp = await _run(<String>['ocr', '--help']);
      expect(ocrHelp.exitCode, 0);
      expect(ocrHelp.stderrText, isEmpty);
      expect(ocrHelp.stdoutText, contains('--input'));
      expect(ocrHelp.stdoutText, contains('--searchable-pdf'));
      expect(ocrHelp.stdoutText, contains('--extract-meta'));
      expect(ocrHelp.stdoutText, contains('--no-index'));

      final compressHelp = await _run(<String>['compress', '--help']);
      expect(compressHelp.exitCode, 0);
      expect(compressHelp.stdoutText, contains('--max-size'));
      expect(compressHelp.stdoutText, contains('--preset'));

      final aliasHelp = await _run(<String>['verify-sig', '--help']);
      expect(aliasHelp.exitCode, 0);
      expect(aliasHelp.stdoutText, contains('--apply-stamp'));
    });

    test('--version: текстовая и JSON-форма', () async {
      final plain = await _run(<String>['--version']);
      expect(plain.exitCode, 0);
      expect(plain.stderrText, isEmpty);
      expect(plain.stdoutText.trim(), 'omniforge-cli 0.1.0');

      final json = await _run(<String>['--version', '--json']);
      expect(json.exitCode, 0);
      expect(json.jsonMap['name'], 'omniforge-cli');
      expect(json.jsonMap['version'], '0.1.0');
    });
  });

  group('валидация аргументов', () {
    test('нет команды и неизвестная команда → exit 4', () async {
      final empty = await _run(<String>[]);
      expect(empty.exitCode, 4);
      expect(empty.stdoutText, isEmpty);
      expect(empty.stderrText, contains('Не указана команда'));

      final unknown = await _run(<String>['frobnicate']);
      expect(unknown.exitCode, 4);
      expect(unknown.stdoutText, isEmpty);
      expect(unknown.stderrText, contains('frobnicate'));

      final unknownJson = await _run(<String>['--json', 'frobnicate']);
      expect(unknownJson.exitCode, 4);
      _expectErrorEnvelope(unknownJson, 4, containsText: 'frobnicate');
    });

    test('неизвестные флаги и отсутствие значений → exit 4', () async {
      final beforeCommand = await _run(<String>['--bogus', 'health']);
      expect(beforeCommand.exitCode, 4);
      expect(beforeCommand.stderrText, contains('--bogus'));

      final afterCommand = await _run(<String>['health', '--bogus', '--json']);
      expect(afterCommand.exitCode, 4);
      _expectErrorEnvelope(afterCommand, 4, containsText: '--bogus');

      final missingValue = await _run(<String>['health', '--timeout']);
      expect(missingValue.exitCode, 4);
      expect(missingValue.stderrText, contains('--timeout'));

      final badTimeout = await _run(<String>['health', '--timeout', 'abc']);
      expect(badTimeout.exitCode, 4);

      final zeroTimeout = await _run(<String>['health', '--timeout', '0']);
      expect(zeroTimeout.exitCode, 4);

      final extraPositional = await _run(<String>['health', 'лишний']);
      expect(extraPositional.exitCode, 4);
      expect(extraPositional.stderrText, contains('лишний'));

      final boolWithValue = await _run(<String>['health', '--json=true']);
      expect(boolWithValue.exitCode, 4);
    });

    test('обязательные параметры команд → exit 4', () async {
      final noQuery = await _run(<String>['search', '--json']);
      expect(noQuery.exitCode, 4);
      _expectErrorEnvelope(noQuery, 4, containsText: '--query');

      final badLimit = await _run(<String>[
        'search',
        '--query',
        'акт',
        '--limit',
        'abc',
        '--json',
      ]);
      expect(badLimit.exitCode, 4);

      final noOcrInput = await _run(<String>['ocr', '--json']);
      expect(noOcrInput.exitCode, 4);
      expect(noOcrInput.stderrText, contains('--input'));

      final noTo = await _run(<String>[
        'convert',
        '--input',
        'doc.docx',
        '--json',
      ]);
      expect(noTo.exitCode, 4);
      expect(noTo.stderrText, contains('--to'));

      final duplicateInput = await _run(<String>[
        'ocr',
        '--input',
        'a.png',
        '--input',
        'b.png',
        '--json',
      ]);
      expect(duplicateInput.exitCode, 4);
      expect(duplicateInput.stderrText, contains('несколько раз'));
    });

    test('некорректный --api-url и LAN без токена → exit 4 до сети', () async {
      final badScheme = await _run(<String>[
        'health',
        '--api-url',
        'ftp://localhost:48920',
        '--json',
      ]);
      expect(badScheme.exitCode, 4);
      _expectErrorEnvelope(badScheme, 4, containsText: 'адрес API');

      final malformed = await _run(<String>[
        'health',
        '--api-url',
        'не-url',
        '--json',
      ]);
      expect(malformed.exitCode, 4);

      final lanWithoutToken = await _run(<String>[
        'health',
        '--api-url',
        'http://192.168.10.5:48920',
        '--json',
      ]);
      expect(lanWithoutToken.exitCode, 4);
      _expectErrorEnvelope(lanWithoutToken, 4, containsText: 'токен');
    });
  });

  group('health и search', () {
    test('health: GET /api/v1/health, JSON и человекочитаемо', () async {
      final fake = await _api();
      final jsonRun = await _run(<String>[
        'health',
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(jsonRun.exitCode, 0);
      expect(jsonRun.stderrText, isEmpty);
      final request = fake.requests.single;
      expect(request.method, 'GET');
      expect(request.path, '/api/v1/health');
      expect(request.headers.containsKey('authorization'), isFalse);
      final json = jsonRun.jsonMap;
      expect(json['status'], 'ready');
      expect(json['version'], '1.0.0-test');
      expect(json['host_platform'], 'windows-x64');
      expect(json['max_concurrent_jobs'], 4);

      final human = await _run(<String>['--api-url', fake.baseUrl, 'health']);
      expect(human.exitCode, 0);
      expect(human.stdoutText, contains('Статус: ready'));
      expect(human.stdoutText, contains('Версия: 1.0.0-test'));
      expect(human.stdoutText, contains('RapidOCR-json'));
      expect(human.stdoutText, contains('FFmpeg'));
      expect(human.stdoutText, contains('не установлен'));
    });

    test(
      'токен: --token и env, заголовок Authorization, без утечки в вывод',
      () async {
        final fake = await _api();
        const tokenValue = 'test_token_cli_secret_1';
        final byFlag = await _run(<String>[
          'search',
          '--query',
          'договор',
          '--token',
          tokenValue,
          '--json',
          '--api-url',
          fake.baseUrl,
        ]);
        expect(byFlag.exitCode, 0);
        expect(
          fake.requests.single.headers['authorization'],
          'Bearer $tokenValue',
        );
        expect(byFlag.stdoutText, isNot(contains(tokenValue)));
        expect(byFlag.stderrText, isNot(contains(tokenValue)));

        final byEnv = await _run(
          <String>['search', '--q', 'акт', '--json'],
          environment: <String, String>{
            'OMNIFORGE_API_URL': fake.baseUrl,
            'OMNIFORGE_API_TOKEN': tokenValue,
          },
        );
        expect(byEnv.exitCode, 0);
        expect(
          fake.requests.last.headers['authorization'],
          'Bearer $tokenValue',
        );
        expect(fake.requests.last.queryParameters['q'], 'акт');
        expect(fake.requests.last.headers['x-omniforge-client'], 'cli');

        final flagOverridesEnv = await _run(
          <String>['health', '--json', '--api-url', fake.baseUrl],
          environment: const <String, String>{
            'OMNIFORGE_API_URL': 'http://127.0.0.1:1',
          },
        );
        expect(flagOverridesEnv.exitCode, 0);
        expect(flagOverridesEnv.jsonMap['status'], 'ready');
      },
    );

    test('search: query/limit, алиас --q, человекочитаемый вывод', () async {
      final fake = await _api();
      final jsonRun = await _run(<String>[
        'search',
        '--query',
        'договор поставки',
        '--limit',
        '5',
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(jsonRun.exitCode, 0);
      final request = fake.requests.single;
      expect(request.method, 'GET');
      expect(request.path, '/api/v1/search');
      expect(request.queryParameters, <String, String>{
        'q': 'договор поставки',
        'limit': '5',
      });
      final json = jsonRun.jsonMap;
      expect(json['query'], 'договор поставки');
      expect(json['count'], 1);
      expect((json['hits']! as List).length, 1);

      final human = await _run(<String>[
        'search',
        '--q',
        'акт',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(human.exitCode, 0);
      expect(fake.requests.last.queryParameters['q'], 'акт');
      expect(fake.requests.last.queryParameters.containsKey('limit'), isFalse);
      expect(human.stdoutText, contains('Запрос: акт'));
      expect(human.stdoutText, contains('Найдено: 1'));
      expect(human.stdoutText, contains('Договор поставки'));
      expect(human.stdoutText, contains('C:\\Docs\\Договор.pdf'));
    });

    test('глобальные флаги до и после команды, форма --flag=value', () async {
      final fake = await _api();
      final before = await _run(<String>[
        '--json',
        '--api-url',
        fake.baseUrl,
        'health',
      ]);
      expect(before.exitCode, 0);
      expect(before.jsonMap['status'], 'ready');

      final after = await _run(<String>[
        'health',
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(after.exitCode, 0);
      expect(after.jsonMap['status'], 'ready');

      final equalsForm = await _run(<String>[
        'health',
        '--json',
        '--api-url=${fake.baseUrl}',
      ]);
      expect(equalsForm.exitCode, 0);
      expect(equalsForm.jsonMap['status'], 'ready');
    });
  });

  group('job-команды: тела запросов и финальный job JSON', () {
    test('ocr: --input/--lang/--searchable-pdf/--extract-meta/--out-dir/--no-index', () async {
      final fake = await _api();
      final input = await _createFile(tempDir, 'scan.pdf');
      final outDir = '${tempDir.path}${Platform.pathSeparator}out';
      final run = await _run(<String>[
        'ocr',
        '--input',
        input,
        '--lang',
        'ru,en',
        '--searchable-pdf',
        '--extract-meta',
        '--out-dir',
        outDir,
        '--no-index',
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(run.exitCode, 0);
      expect(run.stderrText, isEmpty);
      final post = fake.requestsTo('POST', '/api/v1/jobs/ocr').single;
      expect(post.jsonMap, <String, Object?>{
        'source_path': input,
        'languages': <String>['ru', 'en'],
        'output_format': 'searchable_pdf',
        'extract_entities': true,
        'output_dir': outDir,
        'options': <String, Object?>{'index': false},
      });
      expect(
        fake.requestsTo('GET', '/api/v1/jobs/job_default_1'),
        hasLength(1),
      );
      final job = run.jsonMap;
      expect(job['job_id'], 'job_default_1');
      expect(job['status'], 'done');
      expect(job['outputs'], <String>['C:\\Out\\result.bin']);
    });

    test(
      'ocr: значения по умолчанию, --lang auto, --format tables, ошибки',
      () async {
        final fake = await _api();
        final input = await _createFile(tempDir, 'doc.png');
        final defaults = await _run(<String>[
          'ocr',
          '--input',
          input,
          '--json',
          '--api-url',
          fake.baseUrl,
        ]);
        expect(defaults.exitCode, 0);
        expect(
          fake.requestsTo('POST', '/api/v1/jobs/ocr').last.jsonMap,
          <String, Object?>{
            'source_path': input,
            'languages': <String>['ru', 'en'],
            'output_format': 'text',
            'extract_entities': false,
          },
        );

        final auto = await _run(<String>[
          'ocr',
          '--input',
          input,
          '--lang',
          'auto',
          '--format',
          'tables',
          '--json',
          '--api-url',
          fake.baseUrl,
        ]);
        expect(auto.exitCode, 0);
        expect(
          fake.requestsTo('POST', '/api/v1/jobs/ocr').last.jsonMap,
          <String, Object?>{
            'source_path': input,
            'languages': <String>['ru', 'en'],
            'output_format': 'tables',
            'extract_entities': false,
          },
        );

        final ru = await _run(<String>[
          'ocr',
          '--input',
          input,
          '--lang',
          'ru',
          '--json',
          '--api-url',
          fake.baseUrl,
        ]);
        expect(ru.exitCode, 0);
        final ruBody = fake.requestsTo('POST', '/api/v1/jobs/ocr').last.jsonMap;
        expect(ruBody['languages'], <String>['ru']);
        expect(ruBody['output_format'], 'text');

        final countBefore = fake.requests.length;
        final badLang = await _run(<String>[
          'ocr',
          '--input',
          input,
          '--lang',
          'de',
          '--json',
          '--api-url',
          fake.baseUrl,
        ]);
        expect(badLang.exitCode, 4);
        _expectErrorEnvelope(badLang, 4, containsText: 'de');

        final badFormat = await _run(<String>[
          'ocr',
          '--input',
          input,
          '--format',
          'xml',
          '--json',
          '--api-url',
          fake.baseUrl,
        ]);
        expect(badFormat.exitCode, 4);

        final conflict = await _run(<String>[
          'ocr',
          '--input',
          input,
          '--searchable-pdf',
          '--format',
          'text',
          '--json',
          '--api-url',
          fake.baseUrl,
        ]);
        expect(conflict.exitCode, 4);

        final missing = await _run(<String>[
          'ocr',
          '--input',
          '${tempDir.path}${Platform.pathSeparator}missing.png',
          '--json',
          '--api-url',
          fake.baseUrl,
        ]);
        expect(missing.exitCode, 1);
        _expectErrorEnvelope(missing, 1, containsText: 'не найден');

        final directoryAsInput = await _run(<String>[
          'ocr',
          '--input',
          tempDir.path,
          '--json',
          '--api-url',
          fake.baseUrl,
        ]);
        expect(directoryAsInput.exitCode, 1);
        expect(fake.requests.length, countBefore);
      },
    );

    test('ocr: человекочитаемая сводка завершённого задания', () async {
      final fake = await _api();
      final input = await _createFile(tempDir, 'doc.pdf');
      final run = await _run(<String>[
        'ocr',
        '--input',
        input,
        '--api-url',
        fake.baseUrl,
      ]);
      expect(run.exitCode, 0);
      expect(run.stdoutText, contains('Задание: job_default_1'));
      expect(run.stdoutText, contains('Тип: job.test'));
      expect(run.stdoutText, contains('Статус: done'));
      expect(run.stdoutText, contains('C:\\Out\\result.bin'));
      expect(run.stdoutText, contains('10 / 20'));
    });

    test('convert: --to нормализуется, --sheet → sheet_name', () async {
      final fake = await _api();
      final input = await _createFile(tempDir, 'doc.docx');
      final outDir = '${tempDir.path}${Platform.pathSeparator}out';
      final run = await _run(<String>[
        'convert',
        '--input',
        input,
        '--to',
        '.PDF',
        '--out-dir',
        outDir,
        '--sheet',
        'Лист1',
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(run.exitCode, 0);
      expect(
        fake.requestsTo('POST', '/api/v1/jobs/convert').single.jsonMap,
        <String, Object?>{
          'source_path': input,
          'target_format': 'pdf',
          'output_dir': outDir,
          'sheet_name': 'Лист1',
        },
      );

      final badTo = await _run(<String>[
        'convert',
        '--input',
        input,
        '--to',
        '../bad',
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(badTo.exitCode, 4);

      final missingTo = await _run(<String>[
        'convert',
        '--input',
        input,
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(missingTo.exitCode, 4);
      _expectErrorEnvelope(missingTo, 4, containsText: '--to');
    });

    test('алиасы --out/--format/--pdfa-level/--stamp-out/--threads и нормализация путей', () async {
      final fake = await _api();
      final pdf = await _createFile(tempDir, 'contract.pdf', '%PDF-1.7');
      final docx = await _createFile(tempDir, 'draft.docx');
      final sig = await _createFile(tempDir, 'contract.pdf.sig');
      final sub = Directory('${tempDir.path}${Platform.pathSeparator}sub');
      await sub.create(recursive: true);
      final messyInput = p.join(sub.path, '..', p.basename(pdf));
      final outDir = '${tempDir.path}${Platform.pathSeparator}out';
      final expectedPdf = p.normalize(p.absolute(pdf));
      final expectedOut = p.normalize(p.absolute(outDir));

      // OCR: --out == --out-dir, --output-format == --format, путь нормализуется.
      final ocr = await _run(<String>[
        'ocr',
        '--input',
        messyInput,
        '--output-format',
        'tables',
        '--out',
        outDir,
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(ocr.exitCode, 0, reason: ocr.stderrText);
      final ocrBody = fake
          .requestsTo('POST', '/api/v1/jobs/ocr')
          .single
          .jsonMap;
      expect(ocrBody['source_path'], expectedPdf);
      expect(ocrBody['output_format'], 'tables');
      expect(ocrBody['output_dir'], expectedOut);

      // convert --to pdf/a --pdfa-level 2b --out (PDF-источник).
      final pdfa = await _run(<String>[
        'convert',
        '--input',
        messyInput,
        '--to',
        'pdf/a',
        '--pdfa-level',
        '2b',
        '--out',
        outDir,
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(pdfa.exitCode, 0, reason: pdfa.stderrText);
      expect(
        fake.requestsTo('POST', '/api/v1/jobs/convert').single.jsonMap,
        <String, Object?>{
          'source_path': expectedPdf,
          'target_format': 'pdfa',
          'output_dir': expectedOut,
          'pdfa_level': '2b',
        },
      );

      final badLevel = await _run(<String>[
        'convert',
        '--input',
        pdf,
        '--to',
        'pdfa',
        '--pdfa-level',
        '4z',
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(badLevel.exitCode, 4);

      final countBefore = fake.requests.length;
      final nonPdfPdfa = await _run(<String>[
        'convert',
        '--input',
        docx,
        '--format',
        'pdfa',
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(nonPdfPdfa.exitCode, 4);
      _expectErrorEnvelope(nonPdfPdfa, 4, containsText: 'PDF');
      expect(fake.requests.length, countBefore);

      // pipeline --threads.
      final pipeline = await _run(<String>[
        'pipeline',
        '--preset',
        'pipe-1',
        '--input',
        messyInput,
        '--threads',
        '4',
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(pipeline.exitCode, 0, reason: pipeline.stderrText);
      final pipelineBody = fake.requests
          .where((request) => request.method == 'POST')
          .last
          .jsonMap;
      expect(pipelineBody['inputs'], <String>[expectedPdf]);
      expect(pipelineBody['threads'], 4);

      // verify-sig --stamp-out: включает apply_stamp и задаёт каталог результата.
      final stampTarget = p.join(
        tempDir.path,
        'stamps',
        'contract_stamped.pdf',
      );
      final stamp = await _run(<String>[
        'verify-sig',
        '--input',
        pdf,
        '--sig',
        sig,
        '--stamp-out',
        stampTarget,
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(stamp.exitCode, 0, reason: stamp.stderrText);
      final stampBody = fake
          .requestsTo('POST', '/api/v1/jobs/verify-signature')
          .last
          .jsonMap;
      expect(stampBody['source_path'], expectedPdf);
      expect(
        stampBody['detached_signature_path'],
        p.normalize(p.absolute(sig)),
      );
      expect(stampBody['apply_stamp'], true);
      expect(
        stampBody['output_dir'],
        p.normalize(p.absolute(p.dirname(stampTarget))),
      );

      // search --date-from/--date-to.
      final search = await _run(<String>[
        'search',
        '--query',
        'договор',
        '--date-from',
        '2026-01-01',
        '--date-to',
        '2026-12-31',
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(search.exitCode, 0);
      expect(fake.requests.last.queryParameters, <String, String>{
        'q': 'договор',
        'date_from': '2026-01-01',
        'date_to': '2026-12-31',
      });
      expect(fake.requests.last.headers['x-omniforge-client'], 'cli');
    });

    test('compress: max-size, preset и валидация', () async {
      final fake = await _api();
      final input = await _createFile(tempDir, 'report.pdf');
      final outDir = '${tempDir.path}${Platform.pathSeparator}out';
      final run = await _run(<String>[
        'compress',
        '--input',
        input,
        '--max-size',
        '1.5MB',
        '--preset',
        'office',
        '--out-dir',
        outDir,
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(run.exitCode, 0);
      expect(
        fake.requestsTo('POST', '/api/v1/jobs/compress').single.jsonMap,
        <String, Object?>{
          'source_path': input,
          'max_size_bytes': 1572864,
          'preset': 'office',
          'output_dir': outDir,
        },
      );

      final kb = await _run(<String>[
        'compress',
        '--input',
        input,
        '--max-size',
        '500KB',
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(kb.exitCode, 0);
      expect(
        fake.requestsTo('POST', '/api/v1/jobs/compress').last.jsonMap,
        <String, Object?>{'source_path': input, 'max_size_bytes': 512000},
      );

      final minimal = await _run(<String>[
        'compress',
        '--input',
        input,
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(minimal.exitCode, 0);
      expect(
        fake.requestsTo('POST', '/api/v1/jobs/compress').last.jsonMap,
        <String, Object?>{'source_path': input},
      );

      final countBefore = fake.requests.length;
      final badSize = await _run(<String>[
        'compress',
        '--input',
        input,
        '--max-size',
        '10XB',
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(badSize.exitCode, 4);
      _expectErrorEnvelope(badSize, 4);

      final tooSmall = await _run(<String>[
        'compress',
        '--input',
        input,
        '--max-size',
        '500B',
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(tooSmall.exitCode, 4);

      final badPreset = await _run(<String>[
        'compress',
        '--input',
        input,
        '--preset',
        'ultra',
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(badPreset.exitCode, 4);

      final txt = await _createFile(tempDir, 'note.txt');
      final nonPdf = await _run(<String>[
        'compress',
        '--input',
        txt,
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(nonPdf.exitCode, 4);

      final missing = await _run(<String>[
        'compress',
        '--input',
        '${tempDir.path}${Platform.pathSeparator}missing.pdf',
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(missing.exitCode, 1);
      expect(fake.requests.length, countBefore);
    });

    test(
      'merge: --inputs/--input/позиционные пути, порядок и проверки',
      () async {
        final fake = await _api();
        final a = await _createFile(tempDir, 'a.pdf');
        final b = await _createFile(tempDir, 'b.pdf');
        final c = await _createFile(tempDir, 'c.pdf');
        final outDir = '${tempDir.path}${Platform.pathSeparator}out';
        final run = await _run(<String>[
          'merge',
          '--inputs',
          '$a,$b',
          '--inputs',
          c,
          '--out-dir',
          outDir,
          '--json',
          '--api-url',
          fake.baseUrl,
        ]);
        expect(run.exitCode, 0);
        expect(
          fake.requestsTo('POST', '/api/v1/jobs/merge').single.jsonMap,
          <String, Object?>{
            'source_paths': <String>[a, b, c],
            'output_dir': outDir,
          },
        );

        final mixed = await _run(<String>[
          'merge',
          a,
          '--input',
          b,
          '--json',
          '--api-url',
          fake.baseUrl,
        ]);
        expect(mixed.exitCode, 0);
        expect(
          fake.requestsTo('POST', '/api/v1/jobs/merge').last.jsonMap,
          <String, Object?>{
            'source_paths': <String>[a, b],
          },
        );

        final countBefore = fake.requests.length;
        final tooFew = await _run(<String>[
          'merge',
          a,
          '--json',
          '--api-url',
          fake.baseUrl,
        ]);
        expect(tooFew.exitCode, 4);
        _expectErrorEnvelope(tooFew, 4);

        final notPdf = await _run(<String>[
          'merge',
          a,
          await _createFile(tempDir, 'note.txt'),
          '--json',
          '--api-url',
          fake.baseUrl,
        ]);
        expect(notPdf.exitCode, 4);

        final missing = await _run(<String>[
          'merge',
          a,
          '${tempDir.path}${Platform.pathSeparator}missing.pdf',
          '--json',
          '--api-url',
          fake.baseUrl,
        ]);
        expect(missing.exitCode, 1);
        expect(fake.requests.length, countBefore);
      },
    );

    test('pipeline: URL-encoding пресета, inputs, --var, stop_on_error, каталог по умолчанию', () async {
      final fake = await _api();
      final a = await _createFile(tempDir, 'a.pdf');
      final b = await _createFile(tempDir, 'b.pdf');
      final outDir = '${tempDir.path}${Platform.pathSeparator}out';
      final run = await _run(<String>[
        'pipeline',
        '--preset',
        'Архивация документов',
        '--input',
        '$a,$b',
        '--out-dir',
        outDir,
        '--var',
        'level=3',
        '--var',
        'flag=true',
        '--no-stop-on-error',
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(run.exitCode, 0);
      final post = fake.requests
          .where((request) => request.method == 'POST')
          .single;
      expect(post.pathSegments, <String>[
        'api',
        'v1',
        'jobs',
        'pipeline',
        'Архивация документов',
      ]);
      expect(post.path, contains('%D0%90'));
      expect(post.path, contains('%20'));
      expect(post.jsonMap, <String, Object?>{
        'inputs': <String>[a, b],
        'output_dir': outDir,
        'variables': <String, Object?>{'level': '3', 'flag': 'true'},
        'stop_on_error': false,
      });
      expect(
        fake.requestsTo('GET', '/api/v1/jobs/job_default_1'),
        hasLength(1),
      );

      final defaults = await _run(<String>[
        'pipeline',
        '--preset',
        'pipe-1',
        '--input',
        a,
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(defaults.exitCode, 0);
      final defaultPost = fake.requests
          .where((request) => request.method == 'POST')
          .last;
      expect(defaultPost.pathSegments.last, 'pipe-1');
      expect(defaultPost.jsonMap, <String, Object?>{
        'inputs': <String>[a],
        'output_dir': Directory.current.path,
        'variables': <String, Object?>{},
        'stop_on_error': true,
      });

      final badVar = await _run(<String>[
        'pipeline',
        '--preset',
        'pipe-1',
        '--input',
        a,
        '--var',
        'bad',
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(badVar.exitCode, 4);

      final noPreset = await _run(<String>[
        'pipeline',
        '--input',
        a,
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(noPreset.exitCode, 4);

      final noInput = await _run(<String>[
        'pipeline',
        '--preset',
        'pipe-1',
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(noInput.exitCode, 4);

      final missingInput = await _run(<String>[
        'pipeline',
        '--preset',
        'pipe-1',
        '--input',
        '${tempDir.path}${Platform.pathSeparator}missing.pdf',
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(missingInput.exitCode, 1);
    });

    test('transcribe: language/format/model/threads и ошибки', () async {
      final fake = await _api();
      final input = await _createFile(tempDir, 'meeting.m4a');
      final model = await _createFile(tempDir, 'ggml-medium.bin');
      final outDir = '${tempDir.path}${Platform.pathSeparator}out';
      final run = await _run(<String>[
        'transcribe',
        '--input',
        input,
        '--lang',
        'RU',
        '--formats',
        'txt,srt,vtt',
        '--translate',
        '--threads',
        '2',
        '--out-dir',
        outDir,
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(run.exitCode, 0);
      expect(
        fake.requestsTo('POST', '/api/v1/jobs/transcribe').single.jsonMap,
        <String, Object?>{
          'source_path': input,
          'language': 'ru',
          'translate': true,
          'format': <String>['txt', 'srt', 'vtt'],
          'output_dir': outDir,
          'threads': 2,
        },
      );

      final defaults = await _run(<String>[
        'transcribe',
        '--input',
        input,
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(defaults.exitCode, 0);
      expect(
        fake.requestsTo('POST', '/api/v1/jobs/transcribe').last.jsonMap,
        <String, Object?>{
          'source_path': input,
          'language': 'auto',
          'translate': false,
          'format': <String>['txt', 'srt'],
        },
      );

      final md = await _run(<String>[
        'transcribe',
        '--input',
        input,
        '--formats',
        'txt,md',
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(md.exitCode, 0);
      expect(
        fake
            .requestsTo('POST', '/api/v1/jobs/transcribe')
            .last
            .jsonMap['format'],
        <String>['txt', 'md'],
      );

      final modelOnly = await _run(<String>[
        'transcribe',
        '--input',
        input,
        '--model',
        'medium',
        '--model-path',
        model,
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(modelOnly.exitCode, 4);
      _expectErrorEnvelope(modelOnly, 4, containsText: 'model');

      final modelRun = await _run(<String>[
        'transcribe',
        '--input',
        input,
        '--format',
        'md',
        '--model',
        'Medium',
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(modelRun.exitCode, 0);
      expect(
        fake.requestsTo('POST', '/api/v1/jobs/transcribe').last.jsonMap,
        <String, Object?>{
          'source_path': input,
          'language': 'auto',
          'translate': false,
          'format': <String>['md'],
          'model': 'medium',
        },
      );

      final modelPathRun = await _run(<String>[
        'transcribe',
        '--input',
        input,
        '--model-path',
        model,
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(modelPathRun.exitCode, 0);
      expect(
        fake
            .requestsTo('POST', '/api/v1/jobs/transcribe')
            .last
            .jsonMap['model_path'],
        model,
      );

      final countBefore = fake.requests.length;
      final badFormat = await _run(<String>[
        'transcribe',
        '--input',
        input,
        '--formats',
        'xml',
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(badFormat.exitCode, 4);

      final badModel = await _run(<String>[
        'transcribe',
        '--input',
        input,
        '--model',
        'large',
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(badModel.exitCode, 4);

      final badThreads = await _run(<String>[
        'transcribe',
        '--input',
        input,
        '--threads',
        '0',
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(badThreads.exitCode, 4);

      final badLang = await _run(<String>[
        'transcribe',
        '--input',
        input,
        '--lang',
        'russian',
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(badLang.exitCode, 4);

      final missing = await _run(<String>[
        'transcribe',
        '--input',
        '${tempDir.path}${Platform.pathSeparator}missing.mp3',
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(missing.exitCode, 1);
      expect(fake.requests.length, countBefore);
    });

    test('diff: пары PDF и XLSX, mode и ошибки', () async {
      final fake = await _api();
      final a = await _createFile(tempDir, 'v1.pdf');
      final b = await _createFile(tempDir, 'v2.pdf');
      final x1 = await _createFile(tempDir, 't1.xlsx');
      final x2 = await _createFile(tempDir, 't2.xlsx');
      final outDir = '${tempDir.path}${Platform.pathSeparator}out';
      final run = await _run(<String>[
        'diff',
        '--original',
        a,
        '--modified',
        b,
        '--mode',
        'visual',
        '--out-dir',
        outDir,
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(run.exitCode, 0);
      expect(
        fake.requestsTo('POST', '/api/v1/jobs/diff').single.jsonMap,
        <String, Object?>{
          'source_path_original': a,
          'source_path_modified': b,
          'output_dir': outDir,
          'mode': 'visual',
        },
      );

      final xlsx = await _run(<String>[
        'diff',
        '--original',
        x1,
        '--modified',
        x2,
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(xlsx.exitCode, 0);
      expect(
        fake.requestsTo('POST', '/api/v1/jobs/diff').last.jsonMap,
        <String, Object?>{
          'source_path_original': x1,
          'source_path_modified': x2,
        },
      );

      final countBefore = fake.requests.length;
      final badMode = await _run(<String>[
        'diff',
        '--original',
        a,
        '--modified',
        b,
        '--mode',
        'fast',
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(badMode.exitCode, 4);

      final mismatch = await _run(<String>[
        'diff',
        '--original',
        a,
        '--modified',
        x2,
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(mismatch.exitCode, 4);
      _expectErrorEnvelope(mismatch, 4);

      final missing = await _run(<String>[
        'diff',
        '--original',
        a,
        '--modified',
        '${tempDir.path}${Platform.pathSeparator}missing.pdf',
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(missing.exitCode, 1);
      expect(fake.requests.length, countBefore);
    });

    test(
      'redact: маппинг --rules в rules map, алиасы, значения по умолчанию',
      () async {
        final fake = await _api();
        final input = await _createFile(tempDir, 'passport.pdf');
        final outDir = '${tempDir.path}${Platform.pathSeparator}out';
        final all = await _run(<String>[
          'redact',
          '--input',
          input,
          '--rules',
          'redact_inn,snils,passport,email,phone,card,ogrn,account',
          '--out-dir',
          outDir,
          '--json',
          '--api-url',
          fake.baseUrl,
        ]);
        expect(all.exitCode, 0);
        expect(
          fake.requestsTo('POST', '/api/v1/jobs/redact').single.jsonMap,
          <String, Object?>{
            'source_path': input,
            'rules': <String, Object?>{
              'redact_inn': true,
              'redact_snils': true,
              'redact_passport': true,
              'redact_email': true,
              'redact_phone': true,
              'redact_card': true,
              'redact_ogrn': true,
              'redact_account': true,
            },
            'output_dir': outDir,
          },
        );

        final aliases = await _run(<String>[
          'redact',
          '--input',
          input,
          '--rules',
          'inn,email',
          '--json',
          '--api-url',
          fake.baseUrl,
        ]);
        expect(aliases.exitCode, 0);
        expect(
          fake.requestsTo('POST', '/api/v1/jobs/redact').last.jsonMap['rules'],
          <String, Object?>{'redact_inn': true, 'redact_email': true},
        );

        final defaults = await _run(<String>[
          'redact',
          '--input',
          input,
          '--json',
          '--api-url',
          fake.baseUrl,
        ]);
        expect(defaults.exitCode, 0);
        expect(
          fake.requestsTo('POST', '/api/v1/jobs/redact').last.jsonMap['rules'],
          <String, Object?>{
            'redact_inn': true,
            'redact_snils': true,
            'redact_passport': true,
            'redact_email': true,
            'redact_phone': true,
            'redact_card': true,
            'redact_ogrn': true,
            'redact_account': true,
          },
        );

        final countBefore = fake.requests.length;
        final badRule = await _run(<String>[
          'redact',
          '--input',
          input,
          '--rules',
          'custom_regex',
          '--json',
          '--api-url',
          fake.baseUrl,
        ]);
        expect(badRule.exitCode, 4);
        _expectErrorEnvelope(badRule, 4, containsText: 'custom_regex');

        final txt = await _createFile(tempDir, 'note.txt');
        final nonPdf = await _run(<String>[
          'redact',
          '--input',
          txt,
          '--json',
          '--api-url',
          fake.baseUrl,
        ]);
        expect(nonPdf.exitCode, 4);

        final missing = await _run(<String>[
          'redact',
          '--input',
          '${tempDir.path}${Platform.pathSeparator}missing.pdf',
          '--json',
          '--api-url',
          fake.baseUrl,
        ]);
        expect(missing.exitCode, 1);
        expect(fake.requests.length, countBefore);
      },
    );

    test('mail-merge: template/data/--name-template/--sheet', () async {
      final fake = await _api();
      final template = await _createFile(tempDir, 'template.docx');
      final data = await _createFile(tempDir, 'registry.xlsx');
      final outDir = '${tempDir.path}${Platform.pathSeparator}out';
      final run = await _run(<String>[
        'mail-merge',
        '--template',
        template,
        '--data',
        data,
        '--out-dir',
        outDir,
        '--name-template',
        'Акт_{{Номер}}',
        '--sheet',
        'Реестр',
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(run.exitCode, 0);
      expect(
        fake.requestsTo('POST', '/api/v1/jobs/mail-merge').single.jsonMap,
        <String, Object?>{
          'template_path': template,
          'data_path': data,
          'output_dir': outDir,
          'file_name_template': 'Акт_{{Номер}}',
          'sheet_name': 'Реестр',
        },
      );

      final minimal = await _run(<String>[
        'mail-merge',
        '--template',
        template,
        '--data',
        data,
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(minimal.exitCode, 0);
      expect(
        fake.requestsTo('POST', '/api/v1/jobs/mail-merge').last.jsonMap,
        <String, Object?>{'template_path': template, 'data_path': data},
      );

      final missingTemplate = await _run(<String>[
        'mail-merge',
        '--template',
        '${tempDir.path}${Platform.pathSeparator}missing.docx',
        '--data',
        data,
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(missingTemplate.exitCode, 1);

      final missingData = await _run(<String>[
        'mail-merge',
        '--template',
        template,
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(missingData.exitCode, 4);
      _expectErrorEnvelope(missingData, 4, containsText: '--data');
    });
  });

  group('verify-signature', () {
    test('синхронный 200: detached-подпись, JSON и человекочитаемо', () async {
      final fake = await _api();
      final signed = await _createFile(tempDir, 'signed.pdf');
      final sig = await _createFile(tempDir, 'signed.pdf.sig');
      final run = await _run(<String>[
        'verify-signature',
        '--input',
        signed,
        '--signature',
        sig,
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(run.exitCode, 0);
      expect(run.stderrText, isEmpty);
      expect(
        fake.requestsTo('POST', '/api/v1/jobs/verify-signature').single.jsonMap,
        <String, Object?>{
          'source_path': signed,
          'detached_signature_path': sig,
          'apply_stamp': false,
        },
      );
      expect(fake.requests.where((r) => r.method == 'GET'), isEmpty);
      final json = run.jsonMap;
      expect(json['valid'], true);
      expect(json['source'], signed);

      final human = await _run(<String>[
        'verify-signature',
        '--input',
        signed,
        '--api-url',
        fake.baseUrl,
      ]);
      expect(human.exitCode, 0);
      expect(human.stdoutText, contains('Подпись действительна'));
      expect(human.stdoutText, contains('pdf_embedded'));
      expect(human.stdoutText, contains('ООО Тест'));
    });

    test('синхронный 200 с недействительной подписью — это результат проверки, exit 0', () async {
      final fake = await _api(
        responder: (request, server) {
          return const _FakeReply(200, <String, Object?>{
            'valid': false,
            'source': 'C:\\Docs\\tampered.pdf',
            'signatures': <Object?>[
              <String, Object?>{
                'kind': 'pdf_embedded',
                'field_name': 'Signature1',
                'valid': false,
                'signers': <Object?>[
                  <String, Object?>{
                    'common_name': 'ООО Тест',
                    'status': 'invalid',
                    'error': 'Подпись не совпадает',
                  },
                ],
              },
            ],
          });
        },
      );
      final input = await _createFile(tempDir, 'tampered.pdf');
      final jsonRun = await _run(<String>[
        'verify-signature',
        '--input',
        input,
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(jsonRun.exitCode, 0);
      expect(jsonRun.jsonMap['valid'], false);

      final humanRun = await _run(<String>[
        'verify-signature',
        '--input',
        input,
        '--api-url',
        fake.baseUrl,
      ]);
      expect(humanRun.exitCode, 0);
      expect(humanRun.stdoutText, contains('Подпись недействительна'));
      expect(humanRun.stdoutText, contains('ООО Тест'));
    });

    test('алиас команды verify-sig и флага --sig', () async {
      final fake = await _api();
      final signed = await _createFile(tempDir, 'signed.pdf');
      final sig = await _createFile(tempDir, 'signed.p7s');
      final run = await _run(<String>[
        'verify-sig',
        '--input',
        signed,
        '--sig',
        sig,
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(run.exitCode, 0);
      final post = fake
          .requestsTo('POST', '/api/v1/jobs/verify-signature')
          .single;
      expect(post.jsonMap['detached_signature_path'], sig);
    });

    test('202 при --apply-stamp: ожидание задания и --async', () async {
      final fake = await _api();
      final signed = await _createFile(tempDir, 'signed.pdf');
      final outDir = '${tempDir.path}${Platform.pathSeparator}out';
      final run = await _run(<String>[
        'verify-signature',
        '--input',
        signed,
        '--apply-stamp',
        '--out-dir',
        outDir,
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(run.exitCode, 0);
      expect(
        fake.requestsTo('POST', '/api/v1/jobs/verify-signature').single.jsonMap,
        <String, Object?>{
          'source_path': signed,
          'apply_stamp': true,
          'output_dir': outDir,
        },
      );
      expect(
        fake.requestsTo('GET', '/api/v1/jobs/job_stamp_default'),
        hasLength(1),
      );
      final job = run.jsonMap;
      expect(job['job_id'], 'job_stamp_default');
      expect(job['status'], 'done');

      final asyncRun = await _run(<String>[
        'verify-signature',
        '--input',
        signed,
        '--apply-stamp',
        '--async',
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(asyncRun.exitCode, 0);
      final asyncJson = asyncRun.jsonMap;
      expect(asyncJson['job_id'], 'job_stamp_default');
      expect(asyncJson['status'], 'queued');
      expect(asyncJson['valid'], true);
      expect(
        fake.requestsTo('GET', '/api/v1/jobs/job_stamp_default'),
        hasLength(1),
      );
    });
  });

  group('опрос заданий, таймаут и ошибки', () {
    test('опрос: queued → running → paused → done', () async {
      final fake = await _api(
        responder: (request, server) {
          if (request.method == 'POST' && request.path == '/api/v1/jobs/ocr') {
            return const _FakeReply(202, <String, Object?>{
              'job_id': 'job_poll_1',
              'status': 'queued',
              'created_at': '2026-12-27T10:30:00.000Z',
            });
          }
          if (request.method == 'GET' &&
              request.path == '/api/v1/jobs/job_poll_1') {
            final polls = server
                .requestsTo('GET', '/api/v1/jobs/job_poll_1')
                .length;
            if (polls == 1) {
              return _FakeReply(200, _jobBody('job_poll_1', 'queued'));
            }
            if (polls == 2) {
              return _FakeReply(200, _jobBody('job_poll_1', 'running'));
            }
            if (polls == 3) {
              return _FakeReply(200, _jobBody('job_poll_1', 'paused'));
            }
            return _FakeReply(
              200,
              _jobBody(
                'job_poll_1',
                'done',
                outputs: <String>['C:\\Out\\final.pdf'],
              ),
            );
          }
          return _defaultResponder(request, server);
        },
      );
      final input = await _createFile(tempDir, 'scan.png');
      final run = await _run(<String>[
        'ocr',
        '--input',
        input,
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(run.exitCode, 0);
      expect(fake.requestsTo('GET', '/api/v1/jobs/job_poll_1'), hasLength(4));
      final job = run.jsonMap;
      expect(job['status'], 'done');
      expect(job['outputs'], <String>['C:\\Out\\final.pdf']);
    });

    test(
      'failed и cancelled → exit 2, JSON-конверт, без --json только stderr',
      () async {
        for (final scenario in <(String, String)>[
          ('failed', 'Движок OCR упал'),
          ('cancelled', 'Отменено пользователем'),
        ]) {
          final status = scenario.$1;
          final detail = scenario.$2;
          final jobId = 'job_term_$status';
          final fake = await _api(
            responder: (request, server) {
              if (request.method == 'POST' &&
                  request.path == '/api/v1/jobs/ocr') {
                return _FakeReply(202, <String, Object?>{
                  'job_id': jobId,
                  'status': 'queued',
                  'created_at': '2026-12-27T10:30:00.000Z',
                });
              }
              if (request.method == 'GET' &&
                  request.path == '/api/v1/jobs/$jobId') {
                return _FakeReply(200, _jobBody(jobId, status, error: detail));
              }
              return _defaultResponder(request, server);
            },
          );
          final input = await _createFile(tempDir, 'scan_$status.png');

          final jsonRun = await _run(<String>[
            'ocr',
            '--input',
            input,
            '--json',
            '--api-url',
            fake.baseUrl,
          ]);
          expect(jsonRun.exitCode, 2, reason: status);
          _expectErrorEnvelope(jsonRun, 2, containsText: detail);

          final humanRun = await _run(<String>[
            'ocr',
            '--input',
            input,
            '--api-url',
            fake.baseUrl,
          ]);
          expect(humanRun.exitCode, 2, reason: status);
          expect(humanRun.stdoutText, isEmpty);
          expect(humanRun.stderrText, contains(jobId));
          expect(humanRun.stderrText, contains(detail));
        }
      },
    );

    test('таймаут ожидания → exit 3 и JSON-конверт', () async {
      final fake = await _api(
        responder: (request, server) {
          if (request.method == 'POST' && request.path == '/api/v1/jobs/ocr') {
            return const _FakeReply(202, <String, Object?>{
              'job_id': 'job_slow',
              'status': 'queued',
              'created_at': '2026-12-27T10:30:00.000Z',
            });
          }
          if (request.method == 'GET' &&
              request.path == '/api/v1/jobs/job_slow') {
            return _FakeReply(200, _jobBody('job_slow', 'running'));
          }
          return _defaultResponder(request, server);
        },
      );
      final input = await _createFile(tempDir, 'slow.png');
      final stopwatch = Stopwatch()..start();
      final run = await _run(<String>[
        'ocr',
        '--input',
        input,
        '--timeout',
        '0.1',
        '--json',
        '--api-url',
        fake.baseUrl,
      ], pollInterval: const Duration(milliseconds: 10));
      stopwatch.stop();
      expect(run.exitCode, 3);
      _expectErrorEnvelope(run, 3, containsText: 'таймаут');
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 5)));
      expect(
        fake.requestsTo('GET', '/api/v1/jobs/job_slow').length,
        greaterThanOrEqualTo(1),
      );
    });

    test('--async: ответ 202 без опроса задания', () async {
      final fake = await _api();
      final input = await _createFile(tempDir, 'scan.pdf');
      final run = await _run(<String>[
        'ocr',
        '--input',
        input,
        '--async',
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(run.exitCode, 0);
      final json = run.jsonMap;
      expect(json['job_id'], 'job_default_1');
      expect(json['status'], 'queued');
      expect(json['created_at'], '2026-12-27T10:30:00.000Z');
      expect(fake.requests.where((r) => r.method == 'GET'), isEmpty);

      final human = await _run(<String>[
        'ocr',
        '--input',
        input,
        '--async',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(human.exitCode, 0);
      expect(human.stdoutText, contains('Задание запущено: job_default_1'));
    });

    test(
      'HTTP-ошибки: 400/401/403/404/422 → exit 4, 409/500 → exit 2',
      () async {
        const cases = <(int, int)>[
          (400, 4),
          (401, 4),
          (403, 4),
          (404, 4),
          (422, 4),
          (409, 2),
          (500, 2),
        ];
        for (final item in cases) {
          final status = item.$1;
          final expectedExit = item.$2;
          final fake = await _api(
            responder: (request, server) {
              return _FakeReply(status, <String, Object?>{
                'error': status == 401 ? 'unauthorized' : 'api_error',
                'message': 'Ошибка API $status',
              });
            },
          );
          final input = await _createFile(tempDir, 'err_$status.pdf');
          final jsonRun = await _run(<String>[
            'ocr',
            '--input',
            input,
            '--json',
            '--api-url',
            fake.baseUrl,
          ]);
          expect(jsonRun.exitCode, expectedExit, reason: 'HTTP $status');
          _expectErrorEnvelope(
            jsonRun,
            expectedExit,
            containsText: 'HTTP $status',
          );
          final error = (jsonRun.jsonMap['error']! as Map)
              .cast<String, Object?>();
          expect('${error['message']}', contains('Ошибка API $status'));

          final humanRun = await _run(<String>[
            'ocr',
            '--input',
            input,
            '--api-url',
            fake.baseUrl,
          ]);
          expect(humanRun.exitCode, expectedExit, reason: 'HTTP $status');
          expect(humanRun.stdoutText, isEmpty);
          expect(humanRun.stderrText, contains('HTTP $status'));
        }
      },
    );

    test('401: токен передаётся, но не попадает в вывод', () async {
      const tokenValue = 'test_token_hidden_401_value';
      final fake = await _api(
        responder: (request, server) {
          return const _FakeReply(401, <String, Object?>{
            'error': 'unauthorized',
            'message': 'Требуется авторизация.',
          });
        },
      );
      final input = await _createFile(tempDir, 'doc.pdf');
      final run = await _run(<String>[
        'ocr',
        '--input',
        input,
        '--token',
        tokenValue,
        '--json',
        '--api-url',
        fake.baseUrl,
      ]);
      expect(run.exitCode, 4);
      _expectErrorEnvelope(run, 4, containsText: 'unauthorized');
      expect(
        fake.requests.single.headers['authorization'],
        'Bearer $tokenValue',
      );
      expect(run.stdoutText, isNot(contains(tokenValue)));
      expect(run.stderrText, isNot(contains(tokenValue)));
    });

    test('сервер недоступен → exit 1 (сеть)', () async {
      final probe = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final port = probe.port;
      await probe.close(force: true);
      final url = 'http://127.0.0.1:$port';
      final input = await _createFile(tempDir, 'doc.pdf');

      final jsonRun = await _run(<String>[
        'ocr',
        '--input',
        input,
        '--json',
        '--api-url',
        url,
      ]);
      expect(jsonRun.exitCode, 1);
      _expectErrorEnvelope(jsonRun, 1, containsText: 'локальному API');

      final humanRun = await _run(<String>[
        'ocr',
        '--input',
        input,
        '--api-url',
        url,
      ]);
      expect(humanRun.exitCode, 1);
      expect(humanRun.stdoutText, isEmpty);
      expect(humanRun.stderrText, contains('Не удалось подключиться'));
    });
  });
}
