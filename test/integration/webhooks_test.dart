import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/integration/api/webhooks.dart';
import 'package:path/path.dart' as p;

void main() {
  group('WebhookSubscription / URL', () {
    test('validateWebhookUrl допускает только loopback с явным портом', () {
      expect(
        validateWebhookUrl('http://127.0.0.1:8080/hook?x=1').toString(),
        'http://127.0.0.1:8080/hook?x=1',
      );
      expect(
        validateWebhookUrl('http://localhost:9000/api/hook').host,
        'localhost',
      );
      expect(
        validateWebhookUrl('http://[::1]:7000/hook').host,
        contains('::1'),
      );
      for (final bad in <String>[
        '',
        'ftp://127.0.0.1:21/hook',
        'http://example.com:8080/hook',
        'http://192.168.1.10:8080/hook',
        'http://127.0.0.1/hook',
        'http://user:pass@127.0.0.1:8080/hook',
        'http://127.0.0.1:8080/hook#frag',
        'not a url',
      ]) {
        expect(
          () => validateWebhookUrl(bad),
          throwsA(isA<WebhookConfigException>()),
          reason: bad,
        );
      }
    });

    test('create/fromJson/encode/parse: проверка секрета и дублей', () {
      final created = WebhookSubscription.create(
        url: 'http://127.0.0.1:8080/hook',
        secret: 'secret-1234',
        id: 'wh_test',
      );
      expect(created.enabled, isTrue);
      expect(created.hasSecret, isTrue);
      expect(
        () => WebhookSubscription.create(url: 'http://127.0.0.1:8080/h'),
        returnsNormally,
      );
      expect(
        () => WebhookSubscription.create(
          url: 'http://127.0.0.1:8080/hook',
          secret: 'short',
        ),
        throwsA(isA<WebhookConfigException>()),
      );
      expect(
        () => WebhookSubscription.create(url: 'http://192.168.0.2:8080/hook'),
        throwsA(isA<WebhookConfigException>()),
      );
      final decoded = parseWebhookSubscriptions(
        encodeWebhookSubscriptions(<WebhookSubscription>[created]),
      );
      expect(decoded, hasLength(1));
      expect(decoded.single.url, created.url);
      expect(decoded.single.secret, created.secret);
      expect(parseWebhookSubscriptions('not-json'), isEmpty);
      // Повреждённые записи и дубли id отфильтровываются.
      final mixed = jsonEncode(<Object?>[
        created.toJson(),
        created.toJson(),
        <String, Object?>{'id': 'bad', 'url': 'http://8.8.8.8:80/x'},
      ]);
      expect(parseWebhookSubscriptions(mixed), hasLength(1));
    });

    test('подпись HMAC-SHA256 стабильна и зависит от секрета', () {
      final body = utf8.encode('{"job_id":"job_1"}');
      final first = webhookSignature('secret-1234', body);
      expect(first, startsWith('sha256='));
      expect(first, hasLength('sha256='.length + 64));
      expect(webhookSignature('secret-1234', body), first);
      expect(webhookSignature('secret-5678', body), isNot(first));
    });
  });

  test(
    'WebhookDispatcher доставляет POST с HMAC при завершении задания',
    () async {
      final sandbox = await Directory.systemTemp.createTemp('omniforge_wh_');
      final db = AppDatabase.memory();
      final tempManager = TempFileManager(
        Directory(p.join(sandbox.path, 'temp')),
      );
      final queue = JobQueueService(
        database: db,
        tempFileManager: tempManager,
        maxConcurrent: 1,
      );
      queue.registerHandler('test.echo', (context) async {
        final output = File(p.join(sandbox.path, 'echo_result.txt'));
        await output.writeAsString('ok', flush: true);
        return JobOutcome(
          outputs: <String>[output.path],
          bytesIn: 10,
          bytesOut: 2,
          metrics: const <String, Object?>{'echo': true},
        );
      });

      final received = Completer<({HttpHeaders headers, List<int> body})>();
      final httpServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final serverSub = httpServer.listen((request) async {
        final chunks = <int>[];
        await for (final chunk in request) {
          chunks.addAll(chunk);
        }
        if (!received.isCompleted) {
          received.complete((headers: request.headers, body: chunks));
        }
        request.response.statusCode = 204;
        await request.response.close();
      });

      final subscription = WebhookSubscription.create(
        url: 'http://127.0.0.1:${httpServer.port}/hook',
        secret: 'webhook-secret',
        id: 'wh_live',
      );
      await db.setSetting(
        WebhookSettingKeys.subscriptions,
        encodeWebhookSubscriptions(<WebhookSubscription>[subscription]),
      );
      final dispatcher = WebhookDispatcher(
        database: db,
        queue: queue,
        timeout: const Duration(seconds: 5),
      )..start();
      try {
        final sourceFile = File(p.join(sandbox.path, 'input.txt'));
        await sourceFile.writeAsString('hello');
        final jobId = await queue.enqueue(
          JobRequest(
            kind: 'test.echo',
            input: <String, Object?>{
              'source': sourceFile.path,
              'password': 'must-not-leak',
            },
          ),
        );
        final delivery = await received.future.timeout(
          const Duration(seconds: 10),
        );
        expect(
          delivery.headers.value(HttpHeaders.contentTypeHeader),
          contains('application/json'),
        );
        expect(delivery.headers.value('x-omniforge-event'), 'job.done');
        expect(
          delivery.headers.value('x-omniforge-signature'),
          webhookSignature(subscription.secret, delivery.body),
        );
        final raw = utf8.decode(delivery.body);
        expect(raw, isNot(contains('must-not-leak')));
        final payload = (jsonDecode(raw) as Map).cast<String, Object?>();
        expect(payload['schema_version'], '1.0');
        expect(payload['job_id'], jobId);
        expect(payload['status'], JobStatus.done);
        expect(payload['kind'], 'test.echo');
        expect(payload['pipeline_used'], 'standard');
        expect(payload['outputs'], hasLength(1));
        expect((payload['output']! as Map)['filename'], 'echo_result.txt');
        expect((payload['source']! as Map)['original_filename'], 'input.txt');
        expect((payload['metrics']! as Map)['echo'], isTrue);
        expect(payload['bytes_in'], 10);
        expect(payload['bytes_out'], 2);
      } finally {
        await dispatcher.dispose();
        await serverSub.cancel();
        await httpServer.close(force: true);
        queue.dispose();
        await db.close();
        await sandbox.delete(recursive: true);
      }
    },
  );

  test(
    'dispatcher пропускает недоступный webhook и не ломает очередь',
    () async {
      final sandbox = await Directory.systemTemp.createTemp('omniforge_wh2_');
      final db = AppDatabase.memory();
      final tempManager = TempFileManager(
        Directory(p.join(sandbox.path, 'temp')),
      );
      final queue = JobQueueService(
        database: db,
        tempFileManager: tempManager,
        maxConcurrent: 1,
      );
      queue.registerHandler('test.echo', (context) async {
        return const JobOutcome(outputs: <String>[]);
      });
      // Заведомо закрытый локальный порт.
      final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final closedPort = socket.port;
      await socket.close();
      await db.setSetting(
        WebhookSettingKeys.subscriptions,
        encodeWebhookSubscriptions(<WebhookSubscription>[
          WebhookSubscription.create(
            url: 'http://127.0.0.1:$closedPort/hook',
            id: 'wh_down',
          ),
        ]),
      );
      final dispatcher = WebhookDispatcher(
        database: db,
        queue: queue,
        timeout: const Duration(milliseconds: 400),
      )..start();
      try {
        final terminal = queue.terminalJobs.firstWhere(
          (job) => job.kind == 'test.echo',
        );
        await queue.enqueue(
          const JobRequest(kind: 'test.echo', input: <String, Object?>{}),
        );
        final job = await terminal.timeout(const Duration(seconds: 5));
        expect(job.status, JobStatus.done);
        final delivered = await dispatcher.deliverWebhook(
          WebhookSubscription.create(
            url: 'http://127.0.0.1:$closedPort/hook',
            id: 'wh_down2',
          ),
          const <String, Object?>{'status': 'done'},
        );
        expect(delivered, isFalse);
        // Заведомо внешний URL отклоняется повторной валидацией.
        expect(
          await dispatcher.deliverWebhook(
            const WebhookSubscription(
              id: 'wh_external',
              url: 'http://example.com:80/hook',
              secret: 'webhook-secret',
            ),
            const <String, Object?>{'status': 'done'},
          ),
          isFalse,
        );
      } finally {
        await dispatcher.dispose();
        queue.dispose();
        await db.close();
        await sandbox.delete(recursive: true);
      }
    },
  );
}
