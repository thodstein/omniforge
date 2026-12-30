import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/integration/api/api_config.dart';
import 'package:omniforge/integration/api/api_tokens.dart';
import 'package:omniforge/integration/api/local_api_server.dart';
import 'package:path/path.dart' as p;

final String _mainToken = <String>[
  'main-token',
  '0123456789abcdef0123456789abcdef',
].join('-');

ApiScopedToken _token(String id, String secret, List<String> scopes) {
  return ApiScopedToken(
    id: id,
    label: 'Тест $id',
    token: secret,
    scopes: normalizeScopes(scopes),
    createdAt: DateTime.utc(2026, 12, 28),
  );
}

Future<({int status, Map<String, Object?> json})> _request(
  HttpClient client,
  String method,
  Uri uri, {
  String? token,
  Object? body,
}) async {
  final request = await client.openUrl(method, uri);
  request.headers.set(HttpHeaders.acceptHeader, 'application/json');
  if (token != null) {
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
  }
  if (body != null) {
    request.headers.contentType = ContentType.json;
    final bytes = utf8.encode(jsonEncode(body));
    request.contentLength = bytes.length;
    request.add(bytes);
  }
  final response = await request.close();
  final text = await utf8.decodeStream(response);
  Object? decoded;
  if (text.trim().isNotEmpty) {
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      decoded = null;
    }
  }
  return (
    status: response.statusCode,
    json: decoded is Map
        ? decoded.cast<String, Object?>()
        : <String, Object?>{},
  );
}

Future<({int status, Map<String, Object?> json})> _requestMultipart(
  HttpClient client,
  Uri uri, {
  required String token,
  required String boundary,
  required List<int> body,
}) async {
  final request = await client.openUrl('POST', uri);
  request.headers.set(HttpHeaders.acceptHeader, 'application/json');
  request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
  request.headers.set(
    HttpHeaders.contentTypeHeader,
    'multipart/form-data; boundary=$boundary',
  );
  request.contentLength = body.length;
  request.add(body);
  final response = await request.close();
  final text = await utf8.decodeStream(response);
  Object? decoded;
  if (text.trim().isNotEmpty) {
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      decoded = null;
    }
  }
  return (
    status: response.statusCode,
    json: decoded is Map
        ? decoded.cast<String, Object?>()
        : <String, Object?>{},
  );
}

List<int> _multipartOcrBody(String boundary) {
  final builder = BytesBuilder(copy: false);
  builder.add(
    utf8.encode(
      '--$boundary\r\n'
      'Content-Disposition: form-data; name="languages"\r\n\r\n'
      'ru\r\n'
      '--$boundary\r\n'
      'Content-Disposition: form-data; name="file"; filename="scan.png"\r\n'
      'Content-Type: image/png\r\n\r\n',
    ),
  );
  builder.add(<int>[1, 2, 3, 4]);
  builder.add(utf8.encode('\r\n--$boundary--\r\n'));
  return builder.takeBytes();
}

void main() {
  group('ApiScopedToken', () {
    test('normalizeScopes: фильтрация, порядок и сворачивание jobs:all', () {
      expect(
        normalizeScopes(<String>[
          'jobs:ocr',
          'read:presets',
          'unknown:scope',
          'jobs:ocr',
        ]),
        <String>['read:presets', 'jobs:ocr'],
      );
      expect(normalizeScopes(<String>['jobs:ocr', 'jobs:all']), <String>[
        'jobs:all',
      ]);
      expect(normalizeScopes(<String>['bogus']), isEmpty);
    });

    test('generate и encode/parse: валидация и устойчивость к мусору', () {
      final created = ApiScopedToken.generate(
        label: 'Телефон',
        scopes: <String>[ApiScopes.readPresets, ApiScopes.jobsOcr],
      );
      expect(created.token.length, 64);
      expect(created.scopes, <String>['read:presets', 'jobs:ocr']);
      expect(created.allows(ApiScopes.readPresets), isTrue);
      expect(created.allows(ApiScopes.jobsRedact), isFalse);
      expect(created.allows(ApiScopes.jobsAll), isFalse);

      final admin = ApiScopedToken.generate(
        label: 'Админ',
        scopes: <String>[ApiScopes.jobsAll],
      );
      expect(admin.scopes, <String>['jobs:all']);
      expect(admin.allows(ApiScopes.readPresets), isTrue);
      expect(admin.allows(ApiScopes.jobsRedact), isTrue);

      expect(
        () => ApiScopedToken.generate(
          label: ' ',
          scopes: <String>[ApiScopes.jobsAll],
        ),
        throwsArgumentError,
      );
      expect(
        () =>
            ApiScopedToken.generate(label: 'Пустой', scopes: const <String>[]),
        throwsArgumentError,
      );

      final encoded = encodeApiScopedTokens(<ApiScopedToken>[created, admin]);
      final parsed = parseApiScopedTokens(encoded);
      expect(parsed.map((item) => item.id), <String>[created.id, admin.id]);
      expect(parsed.first.scopes, created.scopes);
      expect(parseApiScopedTokens('not json'), isEmpty);
      expect(parseApiScopedTokens('[{"id":"x"}]'), isEmpty);
      // Дубликаты id/секрета и неизвестные scope отбрасываются.
      final messy = jsonEncode(<Object?>[
        created.toJson(),
        created.toJson(),
        <String, Object?>{
          'id': 'short',
          'label': 'Short',
          'token': '123',
          'scopes': <String>['jobs:ocr'],
        },
        <String, Object?>{
          'id': 'bad-scope',
          'label': 'Bad',
          'token': '0123456789abcdef0123456789abcdef',
          'scopes': <String>['nope'],
        },
      ]);
      expect(parseApiScopedTokens(messy), hasLength(1));
    });

    test('ApiConfig.resolveScopes и валидация дополнительных токенов', () {
      final ocr = _token(
        'ocr',
        'ocr-token-0123456789abcdef0123456789abcdef',
        <String>[ApiScopes.jobsOcr],
      );
      final admin = _token(
        'admin',
        'all-token-0123456789abcdef0123456789abcdef',
        <String>[ApiScopes.jobsAll],
      );
      final config = ApiConfig(
        token: _mainToken,
        scopedTokens: <ApiScopedToken>[ocr, admin],
      );
      expect(config.resolveScopes(_mainToken), ApiScopes.all.toSet());
      expect(config.resolveScopes(ocr.token), <String>{ApiScopes.jobsOcr});
      expect(config.resolveScopes(admin.token), <String>{ApiScopes.jobsAll});
      expect(config.resolveScopes('wrong-token'), isNull);
      expect(config.resolveScopes(''), isNull);
      expect(config.hasAnyToken, isTrue);
      expect(config.authRequired, isTrue);

      expect(
        () => ApiConfig(
          token: _mainToken,
          scopedTokens: <ApiScopedToken>[ocr, ocr],
        ),
        throwsA(isA<ApiConfigException>()),
      );
      expect(
        () => ApiConfig(
          token: _mainToken,
          scopedTokens: <ApiScopedToken>[
            _token('dup', _mainToken, <String>[ApiScopes.jobsOcr]),
          ],
        ),
        throwsA(isA<ApiConfigException>()),
      );
      expect(
        () => ApiConfig(
          scopedTokens: <ApiScopedToken>[
            _token('short', 'short', <String>[ApiScopes.jobsOcr]),
          ],
        ),
        throwsA(isA<ApiConfigException>()),
      );
    });
  });

  test(
    'LocalApiServer: scope-проверка, 403 insufficient_scope и аудит',
    () async {
      final sandbox = await Directory.systemTemp.createTemp(
        'omniforge_api_scopes_',
      );
      final db = AppDatabase.memory();
      final tempManager = TempFileManager(
        Directory(p.join(sandbox.path, 'temp')),
      );
      final queue = JobQueueService(
        database: db,
        tempFileManager: tempManager,
        maxConcurrent: 1,
      );
      queue.registerHandler('ocr.recognize', (context) async {
        return const JobOutcome(
          outputs: <String>[],
          metrics: <String, Object?>{'fake': true},
        );
      });
      final scan = File(p.join(sandbox.path, 'scan.png'));
      await scan.writeAsBytes(<int>[1, 2, 3, 4]);
      final presetsToken = _token(
        'presets',
        'presets-token-0123456789abcdef0123456789abcdef',
        <String>[ApiScopes.readPresets],
      );
      final ocrToken = _token(
        'ocr',
        'ocr-token-0123456789abcdef0123456789abcdef',
        <String>[ApiScopes.jobsOcr],
      );
      final adminToken = _token(
        'admin',
        'admin-token-0123456789abcdef0123456789abcdef',
        <String>[ApiScopes.jobsAll],
      );
      final server = LocalApiServer(
        database: db,
        queue: queue,
        config: ApiConfig(
          port: 0,
          token: _mainToken,
          scopedTokens: <ApiScopedToken>[presetsToken, ocrToken, adminToken],
        ),
        allowedRoots: <String>[sandbox.path],
      );
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 3);
      try {
        await server.start();
        final base = Uri.parse('http://127.0.0.1:${server.port}');

        // Без токена — 401; основной токен — полный доступ.
        final noAuth = await _request(
          client,
          'GET',
          base.resolve('/api/v1/presets'),
        );
        expect(noAuth.status, 401);
        final mainPresets = await _request(
          client,
          'GET',
          base.resolve('/api/v1/presets'),
          token: _mainToken,
        );
        expect(mainPresets.status, 200);

        // read:presets допускает только список пайплайнов.
        final presetsOk = await _request(
          client,
          'GET',
          base.resolve('/api/v1/presets'),
          token: presetsToken.token,
        );
        expect(presetsOk.status, 200);
        final presetsSearch = await _request(
          client,
          'GET',
          base.resolve('/api/v1/search?q=test'),
          token: presetsToken.token,
        );
        expect(presetsSearch.status, 403);
        expect(presetsSearch.json['error'], 'insufficient_scope');
        expect('${presetsSearch.json['message']}', contains(ApiScopes.jobsAll));

        // jobs:ocr допускает запуск OCR, но не presets и не redact.
        final ocrPresets = await _request(
          client,
          'GET',
          base.resolve('/api/v1/presets'),
          token: ocrToken.token,
        );
        expect(ocrPresets.status, 403);
        expect(ocrPresets.json['error'], 'insufficient_scope');
        // Проверка scope происходит до валидации тела: 403, а не 400.
        final ocrRedact = await _request(
          client,
          'POST',
          base.resolve('/api/v1/jobs/redact'),
          token: ocrToken.token,
          body: const <String, Object?>{},
        );
        expect(ocrRedact.status, 403);
        expect(ocrRedact.json['error'], 'insufficient_scope');
        final ocrStart = await _request(
          client,
          'POST',
          base.resolve('/api/v1/jobs/ocr'),
          token: ocrToken.token,
          body: <String, Object?>{
            'source_path': scan.path,
            'output_format': 'txt',
            'languages': <String>['ru'],
          },
        );
        expect(ocrStart.status, 202, reason: '${ocrStart.json}');
        expect(ocrStart.json['job_id'], isA<String>());
        final estimate = ocrStart.json['estimated_duration_sec'];
        expect(estimate, isA<num>());
        expect((estimate! as num).toDouble(), greaterThan(0));

        // Опрос статуса задания допускается с любым валидным токеном.
        final jobId = ocrStart.json['job_id']! as String;
        final status = await _request(
          client,
          'GET',
          base.resolve('/api/v1/jobs/$jobId'),
          token: ocrToken.token,
        );
        expect(status.status, 200);
        expect(status.json['job_id'], jobId);

        // jobs:all покрывает все эндпоинты (включая GET /search).
        final adminSearch = await _request(
          client,
          'GET',
          base.resolve('/api/v1/search?q=test'),
          token: adminToken.token,
        );
        expect(adminSearch.status, 200);

        // 403 от нехватки прав записан в аудит.
        final audit = await db
            .customSelect(
              "SELECT COUNT(*) AS c FROM audit_logs WHERE status = '403'",
            )
            .getSingle();
        expect(audit.data['c'] as int? ?? 0, greaterThanOrEqualTo(3));
      } finally {
        client.close(force: true);
        await server.stop();
        queue.dispose();
        await db.close();
        for (var i = 0; i < 20; i++) {
          try {
            if (await sandbox.exists()) {
              await sandbox.delete(recursive: true);
            }
            break;
          } on FileSystemException {
            await Future<void>.delayed(const Duration(milliseconds: 25));
          }
        }
      }
    },
  );

  test('LocalApiServer: multipart на jobs/ocr требует jobs:ocr, '
      'универсальный jobs — jobs:all', () async {
    final sandbox = await Directory.systemTemp.createTemp(
      'omniforge_api_scope_mp_',
    );
    final db = AppDatabase.memory();
    final tempManager = TempFileManager(
      Directory(p.join(sandbox.path, 'temp')),
    );
    final queue = JobQueueService(
      database: db,
      tempFileManager: tempManager,
      maxConcurrent: 1,
    );
    queue.registerHandler('ocr.recognize', (context) async {
      return const JobOutcome(
        outputs: <String>[],
        metrics: <String, Object?>{'fake': true},
      );
    });
    final scan = File(p.join(sandbox.path, 'scan.png'));
    await scan.writeAsBytes(<int>[1, 2, 3, 4]);
    final ocrToken = _token(
      'ocr',
      'ocr-token-0123456789abcdef0123456789abcdef',
      <String>[ApiScopes.jobsOcr],
    );
    final adminToken = _token(
      'admin',
      'admin-token-0123456789abcdef0123456789abcdef',
      <String>[ApiScopes.jobsAll],
    );
    final server = LocalApiServer(
      database: db,
      queue: queue,
      config: ApiConfig(
        port: 0,
        token: _mainToken,
        scopedTokens: <ApiScopedToken>[ocrToken, adminToken],
      ),
      eventPollInterval: const Duration(milliseconds: 30),
      allowedRoots: <String>[sandbox.path],
    );
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
    try {
      await server.start();
      final base = Uri.parse('http://127.0.0.1:${server.port}');
      const boundary = '----ScopeBoundary';
      final multipartBody = _multipartOcrBody(boundary);

      final ocrMultipart = await _requestMultipart(
        client,
        base.resolve('/api/v1/jobs/ocr'),
        token: ocrToken.token,
        boundary: boundary,
        body: multipartBody,
      );
      expect(ocrMultipart.status, 202, reason: '${ocrMultipart.json}');
      expect(ocrMultipart.json['job_id'], isA<String>());

      final genericWithOcrToken = await _request(
        client,
        'POST',
        base.resolve('/api/v1/jobs'),
        token: ocrToken.token,
        body: <String, Object?>{
          'kind': 'ocr.recognize',
          'input': <String, Object?>{'source': scan.path},
        },
      );
      expect(genericWithOcrToken.status, 403);
      expect(genericWithOcrToken.json['error'], 'insufficient_scope');
      expect(
        '${genericWithOcrToken.json['message']}',
        contains(ApiScopes.jobsAll),
      );

      final genericWithAdminToken = await _request(
        client,
        'POST',
        base.resolve('/api/v1/jobs'),
        token: adminToken.token,
        body: <String, Object?>{
          'kind': 'ocr.recognize',
          'input': <String, Object?>{'source': scan.path},
        },
      );
      expect(genericWithAdminToken.status, 202);
      expect(genericWithAdminToken.json['job_id'], isA<String>());
    } finally {
      client.close(force: true);
      await server.stop();
      queue.dispose();
      await db.close();
      for (var i = 0; i < 20; i++) {
        try {
          if (await sandbox.exists()) {
            await sandbox.delete(recursive: true);
          }
          break;
        } on FileSystemException {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
      }
    }
  });
}
