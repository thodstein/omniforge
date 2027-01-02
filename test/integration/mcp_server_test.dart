import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/integration/api/api_config.dart';
import 'package:omniforge/integration/api/local_api_server.dart';
import 'package:omniforge/integration/api/mcp_protocol.dart';
import 'package:path/path.dart' as p;

const String _mainToken =
    'mcp-main-'
    'token-0123456789abcdef0123456789abcdef';

Future<({int status, Map<String, Object?> json})> _request(
  HttpClient client,
  Uri uri, {
  String? token,
  Object? body,
}) async {
  final request = await client.openUrl('POST', uri);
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

Map<String, Object?> _toolPayload(Map<String, Object?> rpcResponse) {
  final result = rpcResponse['result'];
  expect(result, isA<Map>(), reason: '$rpcResponse');
  final content = (result! as Map)['content'];
  expect(content, isA<List>(), reason: '$rpcResponse');
  final first = (content as List).first as Map;
  expect(first['type'], 'text');
  final decoded = jsonDecode('${first['text']}');
  expect(decoded, isA<Map>(), reason: '${first['text']}');
  return (decoded as Map).cast<String, Object?>();
}

void main() {
  test(
    'MCP: initialize, tools/list, tools/call, уведомления и ошибки',
    () async {
      final sandbox = await Directory.systemTemp.createTemp(
        'omniforge_mcp_test_',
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
      final server = LocalApiServer(
        database: db,
        queue: queue,
        config: ApiConfig(port: 0, token: _mainToken),
        allowedRoots: <String>[sandbox.path],
      );
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 3);
      try {
        await server.start();
        final base = Uri.parse('http://127.0.0.1:${server.port}');
        final endpoint = base.resolve('/api/v1/mcp');

        // Без токена MCP недоступен (как и остальной API).
        final noAuth = await _request(
          client,
          endpoint,
          body: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'initialize',
            'params': <String, Object?>{},
          },
        );
        expect(noAuth.status, 401);

        // initialize: согласование версии и возможности.
        final init = await _request(
          client,
          endpoint,
          token: _mainToken,
          body: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'initialize',
            'params': <String, Object?>{
              'protocolVersion': '2025-03-26',
              'capabilities': <String, Object?>{},
              'clientInfo': <String, Object?>{'name': 'test'},
            },
          },
        );
        expect(init.status, 200, reason: '${init.json}');
        expect(init.json['jsonrpc'], '2.0');
        expect(init.json['id'], 1);
        final initResult = init.json['result']! as Map;
        expect(initResult['protocolVersion'], '2025-03-26');
        final capabilities = initResult['capabilities']! as Map;
        expect(capabilities['tools'], isA<Map>());
        final serverInfo = initResult['serverInfo']! as Map;
        expect(serverInfo['name'], kMcpServerName);
        expect(serverInfo['version'], isA<String>());

        // Неизвестная версия согласуется на последнюю поддерживаемую.
        final initOld = await _request(
          client,
          endpoint,
          token: _mainToken,
          body: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 'v',
            'method': 'initialize',
            'params': <String, Object?>{'protocolVersion': '1999-01-01'},
          },
        );
        expect(
          ((initOld.json['result']! as Map)['protocolVersion']),
          kMcpLatestProtocolVersion,
        );

        // Уведомление: 202 без JSON-RPC-ответа.
        final notified = await _request(
          client,
          endpoint,
          token: _mainToken,
          body: const <String, Object?>{
            'jsonrpc': '2.0',
            'method': 'notifications/initialized',
          },
        );
        expect(notified.status, 202);

        final ping = await _request(
          client,
          endpoint,
          token: _mainToken,
          body: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 2,
            'method': 'ping',
          },
        );
        expect(ping.status, 200);
        expect(ping.json['result'], <String, Object?>{});

        // tools/list: не менее 10 инструментов, у каждого схема входа.
        final list = await _request(
          client,
          endpoint,
          token: _mainToken,
          body: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 3,
            'method': 'tools/list',
          },
        );
        expect(list.status, 200);
        final tools = (list.json['result']! as Map)['tools']! as List;
        expect(tools.length, greaterThanOrEqualTo(10));
        final names = <String>{};
        for (final raw in tools) {
          final tool = raw as Map;
          names.add('${tool['name']}');
          expect(tool['description'], isA<String>());
          final schema = tool['inputSchema']! as Map;
          expect(schema['type'], 'object');
          expect(schema['properties'], isA<Map>());
        }
        expect(
          names,
          containsAll(<String>[
            'omniforge_health',
            'omniforge_list_presets',
            'omniforge_search',
            'omniforge_get_job',
            'omniforge_run_job',
            'omniforge_ocr',
            'omniforge_convert',
            'omniforge_compress',
            'omniforge_merge',
            'omniforge_redact',
          ]),
        );

        Future<Map<String, Object?>> callTool(
          Object id,
          String name, [
          Map<String, Object?> args = const <String, Object?>{},
        ]) async {
          final response = await _request(
            client,
            endpoint,
            token: _mainToken,
            body: <String, Object?>{
              'jsonrpc': '2.0',
              'id': id,
              'method': 'tools/call',
              'params': <String, Object?>{'name': name, 'arguments': args},
            },
          );
          expect(response.status, 200, reason: '${response.json}');
          return response.json;
        }

        // health.
        final health = await callTool(10, 'omniforge_health');
        final healthPayload = _toolPayload(health);
        expect(healthPayload['status'], 200);
        final healthData = healthPayload['data']! as Map;
        expect(healthData['status'], 'ready');

        // list_presets.
        final presets = await callTool(11, 'omniforge_list_presets');
        final presetsPayload = _toolPayload(presets);
        expect(presetsPayload['status'], 200);
        expect(presetsPayload['data'], isNotNull);

        // search без q → isError с понятной ошибкой валидации.
        final badSearch = await callTool(12, 'omniforge_search');
        final badSearchResult = badSearch['result']! as Map;
        expect(badSearchResult['isError'], isTrue);
        final badSearchPayload = _toolPayload(badSearch);
        expect(badSearchPayload['error'], 'invalid_request');

        // OCR через MCP создаёт настоящее задание; затем get_job его видит.
        final ocr = await callTool(13, 'omniforge_ocr', <String, Object?>{
          'source_path': scan.path,
          'output_format': 'txt',
          'languages': 'ru',
        });
        final ocrPayload = _toolPayload(ocr);
        expect(ocrPayload['status'], 202, reason: '$ocrPayload');
        final ocrData = ocrPayload['data']! as Map;
        final jobId = ocrData['job_id'];
        expect(jobId, isA<String>());

        final status = await callTool(
          14,
          'omniforge_get_job',
          <String, Object?>{'id': jobId},
        );
        final statusPayload = _toolPayload(status);
        expect(statusPayload['status'], 200, reason: '$statusPayload');
        final statusData = statusPayload['data']! as Map;
        expect(statusData['job_id'], jobId);

        // Универсальное задание с недопустимым kind → isError, не падение.
        final badKind = await callTool(
          15,
          'omniforge_run_job',
          <String, Object?>{'kind': 'not.a.kind'},
        );
        expect((badKind['result']! as Map)['isError'], isTrue);

        // Неизвестный инструмент — JSON-RPC-ошибка -32602.
        final unknownTool = await callTool(16, 'omniforge_unknown');
        final unknownError = unknownTool['error']! as Map;
        expect(unknownError['code'], -32602);

        // Неизвестный метод — JSON-RPC-ошибка -32601.
        final unknownMethod = await _request(
          client,
          endpoint,
          token: _mainToken,
          body: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 17,
            'method': 'resources/list',
          },
        );
        expect((unknownMethod.json['error']! as Map)['code'], -32601);

        // Некорректный JSON-RPC (без jsonrpc="2.0") → -32600.
        final badRpc = await _request(
          client,
          endpoint,
          token: _mainToken,
          body: const <String, Object?>{'id': 18, 'method': 'ping'},
        );
        expect((badRpc.json['error']! as Map)['code'], -32600);

        // GET /api/v1/mcp запрещён.
        final getReq = await client.getUrl(endpoint);
        getReq.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer $_mainToken',
        );
        final getResp = await getReq.close();
        await getResp.drain<void>();
        expect(getResp.statusCode, 405);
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

  test('MCP: согласование версии протокола', () {
    expect(negotiateMcpProtocolVersion(null), kMcpLatestProtocolVersion);
    expect(negotiateMcpProtocolVersion('2024-11-05'), '2024-11-05');
  });
}
