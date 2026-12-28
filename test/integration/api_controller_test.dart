import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/app_version.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/core/storage/key_store.dart';
import 'package:omniforge/engines/base_engine.dart';
import 'package:omniforge/engines/engine_registry.dart';
import 'package:omniforge/engines/sidecar/sidecar_paths.dart';
import 'package:omniforge/integration/api/api_providers.dart';
import 'package:omniforge/integration/api/api_tokens.dart';
import 'package:path/path.dart' as p;

class _CountingRegistry extends EngineRegistry {
  _CountingRegistry({
    required super.paths,
    this.health = const <EngineHealth>[],
    this.error,
  }) : super(adapters: const <ProcessingEngineAdapter>[]);

  final List<EngineHealth> health;
  final Object? error;
  Completer<void>? gate;
  int probeCount = 0;

  @override
  Future<List<EngineHealth>> probeAll() async {
    probeCount++;
    final pending = gate;
    if (pending != null) await pending.future;
    final failure = error;
    if (failure != null) throw failure;
    return health;
  }
}

class _Harness {
  _Harness({
    required this.sandbox,
    required this.db,
    required this.keyStore,
    required this.queue,
    required this.registry,
    required this.port,
  });

  final Directory sandbox;
  final AppDatabase db;
  final InMemoryKeyStore keyStore;
  final JobQueueService queue;
  final _CountingRegistry registry;
  final int port;

  String get token => 'controller-test-token';

  ProviderContainer createContainer() {
    return ProviderContainer(
      overrides: [
        databaseProvider.overrideWith((ref) async => db),
        keyStoreProvider.overrideWithValue(keyStore),
        jobQueueProvider.overrideWith((ref) async => queue),
        engineRegistryProvider.overrideWithValue(registry),
        currentVersionProvider.overrideWithValue(
          const AppVersion(0, 1, 0, build: 7),
        ),
      ],
    );
  }

  Future<void> dispose() async {
    await keyStore.write(ApiSettingKeys.token, token);
    queue.dispose();
    await db.close();
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  }
}

Future<int> _freePort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return port;
}

Future<bool> _canBind(int port) async {
  try {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
    await socket.close();
    return true;
  } on SocketException {
    return false;
  }
}

Future<void> _waitPortFree(
  int port, {
  Duration timeout = const Duration(seconds: 8),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (await _canBind(port)) return;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  fail('порт $port не освободился');
}

Future<({int statusCode, Map<String, Object?> json})> _getJson(
  HttpClient client,
  String url, {
  String? token,
}) async {
  final request = await client.getUrl(Uri.parse(url));
  if (token != null) {
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
  }
  final response = await request.close();
  final text = await utf8.decodeStream(response);
  final decoded = text.trim().isEmpty ? <String, Object?>{} : jsonDecode(text);
  return (
    statusCode: response.statusCode,
    json: decoded is Map
        ? decoded.map((key, value) => MapEntry('$key', value))
        : <String, Object?>{},
  );
}

Future<_Harness> _createHarness({
  List<EngineHealth> health = const <EngineHealth>[],
  Object? registryError,
}) async {
  final sandbox = await Directory.systemTemp.createTemp('omniforge_api_ctrl_');
  final db = AppDatabase.memory();
  final keyStore = InMemoryKeyStore();
  final tempManager = TempFileManager(Directory(p.join(sandbox.path, 'temp')));
  final queue = JobQueueService(database: db, tempFileManager: tempManager);
  final registry = _CountingRegistry(
    paths: SidecarPaths(
      enginesDir: Directory(p.join(sandbox.path, 'engines')),
      modelsDir: Directory(p.join(sandbox.path, 'models')),
    ),
    health: health,
    error: registryError,
  );
  final port = await _freePort();
  await keyStore.write(ApiSettingKeys.token, 'controller-test-token');
  await db.setSetting(ApiSettingKeys.enabled, 'true');
  await db.setSetting(ApiSettingKeys.port, '$port');
  await db.setSetting(ApiSettingKeys.allowedRoots, sandbox.path);
  return _Harness(
    sandbox: sandbox,
    db: db,
    keyStore: keyStore,
    queue: queue,
    registry: registry,
    port: port,
  );
}

void main() {
  test('GET /health кэширует probeAll (single-flight) и не раскрывает message/path', () async {
    final h = await _createHarness(
      health: const <EngineHealth>[
        EngineHealth(
          engineId: 'ocr',
          available: true,
          version: '1.1.0',
          path: 'C:/Users/private/rapidocr.exe',
          message: 'ok: C:/Users/private',
          details: <String, Object?>{
            'name': 'C:/Users/private/name',
            'models_dir': 'C:/Users/private/models',
          },
        ),
      ],
    );
    final container = h.createContainer();
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
    try {
      h.registry.gate = Completer<void>();
      final state = await container.read(apiServerControllerProvider.future);
      expect(state.running, isTrue, reason: state.error);
      expect(state.port, h.port);

      final f1 = _getJson(client, 'http://127.0.0.1:${h.port}/api/v1/health');
      final f2 = _getJson(client, 'http://127.0.0.1:${h.port}/api/v1/health');
      await Future<void>.delayed(const Duration(milliseconds: 60));
      h.registry.gate!.complete();
      final results = await Future.wait([f1, f2]);
      for (final res in results) {
        expect(res.statusCode, 200);
        final engines = (res.json['engines'] as Map).cast<String, Object?>();
        expect(engines['ocr'], <String, Object?>{
          'name': 'ocr',
          'available': true,
          'version': '1.1.0',
        });
        final encoded = jsonEncode(res.json);
        expect(encoded, isNot(contains('C:/Users')));
        expect(encoded, isNot(contains('"message"')));
        expect(encoded, isNot(contains('details')));
      }
      expect(h.registry.probeCount, 1);

      // Повторный запрос в пределах TTL не запускает probe заново.
      final third = await _getJson(
        client,
        'http://127.0.0.1:${h.port}/api/v1/health',
      );
      expect(third.statusCode, 200);
      expect(h.registry.probeCount, 1);
    } finally {
      client.close(force: true);
      container.dispose();
      await _waitPortFree(h.port);
      await h.dispose();
    }
  });

  test('ошибка probeAll → /health 200 с пустыми движками', () async {
    final h = await _createHarness(registryError: StateError('probe failed'));
    final container = h.createContainer();
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
    try {
      final state = await container.read(apiServerControllerProvider.future);
      expect(state.running, isTrue, reason: state.error);
      final res = await _getJson(
        client,
        'http://127.0.0.1:${h.port}/api/v1/health',
      );
      expect(res.statusCode, 200);
      expect(res.json['engines'], isEmpty);
      expect(h.registry.probeCount, 1);
    } finally {
      client.close(force: true);
      container.dispose();
      await _waitPortFree(h.port);
      await h.dispose();
    }
  });

  test('перезапуск с активным WebSocket-клиентом и смена контроллера без EADDRINUSE', () async {
    final h = await _createHarness();
    final container1 = h.createContainer();
    Socket? rawSocket;
    WebSocket? ws;
    ProviderContainer? container2;
    try {
      final state1 = await container1.read(apiServerControllerProvider.future);
      expect(state1.running, isTrue, reason: state1.error);

      // Обычный WS-клиент: restart() должен перезапустить сервер на том же порту.
      ws = await WebSocket.connect(
        'ws://127.0.0.1:${h.port}/api/v1/events?token=${h.token}',
      );
      ws.listen((_) {});
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await container1
          .read(apiServerControllerProvider.notifier)
          .restart()
          .timeout(const Duration(seconds: 5));
      final restarted = container1
          .read(apiServerControllerProvider)
          .asData
          ?.value;
      expect(restarted?.running, isTrue, reason: restarted?.error);
      expect(restarted?.error, isNull);
      expect(restarted?.port, h.port);
      await ws.close();
      ws = null;

      // «Занятый» сырой WebSocket-клиент, не отвечающий на close-кадр:
      // старый сервер останавливается до 2 с, но новый контроллер обязан
      // дождаться остановки и успешно занять тот же порт.
      rawSocket = await Socket.connect(InternetAddress.loopbackIPv4, h.port);
      final wsKey = base64Encode(List<int>.generate(16, (i) => i + 1));
      rawSocket.write(
        'GET /api/v1/events?token=${h.token} HTTP/1.1\r\n'
        'Host: 127.0.0.1:${h.port}\r\n'
        'Upgrade: websocket\r\n'
        'Connection: Upgrade\r\n'
        'Sec-WebSocket-Key: $wsKey\r\n'
        'Sec-WebSocket-Version: 13\r\n\r\n',
      );
      await rawSocket.flush();
      rawSocket.listen((_) {});
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(
        container1.read(apiServerControllerProvider).asData?.value.running,
        isTrue,
      );

      // Инвалидация/уничтожение старого провайдера и создание нового.
      container1.dispose();
      container2 = h.createContainer();
      final state2 = await container2
          .read(apiServerControllerProvider.future)
          .timeout(const Duration(seconds: 8));
      expect(state2.running, isTrue, reason: state2.error);
      expect(state2.error, isNull);
      expect(state2.port, h.port);
      final healthClient = HttpClient()
        ..connectionTimeout = const Duration(seconds: 3);
      final health = await _getJson(
        healthClient,
        'http://127.0.0.1:${h.port}/api/v1/health',
      );
      healthClient.close(force: true);
      expect(health.statusCode, 200);
    } finally {
      try {
        await ws?.close();
      } on Object {
        // Сокет уже закрыт.
      }
      rawSocket?.destroy();
      container2?.dispose();
      container1.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await _waitPortFree(h.port);
      await h.dispose();
    }
  });

  test(
    'setAllowedRoots валидирует абсолютные существующие каталоги и применяет',
    () async {
      final h = await _createHarness();
      final container = h.createContainer();
      try {
        final state0 = await container.read(apiServerControllerProvider.future);
        expect(state0.running, isTrue, reason: state0.error);
        expect(state0.allowedRoots, <String>[p.normalize(h.sandbox.path)]);

        final controller = container.read(apiServerControllerProvider.notifier);
        await controller.setAllowedRoots(<String>[h.sandbox.path]);
        final state1 = container
            .read(apiServerControllerProvider)
            .asData
            ?.value;
        expect(state1?.allowedRoots, <String>[p.normalize(h.sandbox.path)]);
        expect(state1?.running, isTrue, reason: state1?.error);
        expect(
          await h.db.getSetting(ApiSettingKeys.allowedRoots),
          contains(h.sandbox.path),
        );

        await expectLater(
          controller.setAllowedRoots(<String>[
            p.join(h.sandbox.path, 'does-not-exist'),
          ]),
          throwsA(isA<ArgumentError>()),
        );
        await expectLater(
          controller.setAllowedRoots(<String>['relative/path']),
          throwsA(isA<ArgumentError>()),
        );
        final file = File(p.join(h.sandbox.path, 'not-a-dir.txt'));
        await file.writeAsString('x');
        await expectLater(
          controller.setAllowedRoots(<String>[file.path]),
          throwsA(isA<ArgumentError>()),
        );
        // Невалидные попытки не изменили сохранённое значение и сервер.
        expect(
          await h.db.getSetting(ApiSettingKeys.allowedRoots),
          contains(h.sandbox.path),
        );

        await controller.setAllowedRoots(const <String>[]);
        final emptyState = container
            .read(apiServerControllerProvider)
            .asData
            ?.value;
        expect(emptyState?.allowedRoots, isEmpty);
        expect(emptyState?.running, isTrue, reason: emptyState?.error);
        expect(await h.db.getSetting(ApiSettingKeys.allowedRoots), '');
        final client = HttpClient();
        try {
          final res = await _getJson(
            client,
            'http://127.0.0.1:${h.port}/api/v1/health',
          );
          expect(res.statusCode, 200);
        } finally {
          client.close(force: true);
        }
      } finally {
        container.dispose();
        await _waitPortFree(h.port);
        await h.dispose();
      }
    },
  );

  test(
    'createScopedToken / revokeScopedToken: KeyStore, перезапуск и scope',
    () async {
      final h = await _createHarness();
      final container = h.createContainer();
      var client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
      try {
        final state0 = await container.read(apiServerControllerProvider.future);
        expect(state0.running, isTrue, reason: state0.error);
        expect(state0.scopedTokens, isEmpty);

        final controller = container.read(apiServerControllerProvider.notifier);
        final created = await controller.createScopedToken(
          label: 'Телефон',
          scopes: <String>[ApiScopes.readPresets, ApiScopes.jobsOcr],
        );
        expect(created.label, 'Телефон');
        expect(created.scopes, <String>['read:presets', 'jobs:ocr']);
        expect(created.token.length, 64);
        final state1 = container
            .read(apiServerControllerProvider)
            .asData
            ?.value;
        expect(state1?.scopedTokens.map((token) => token.id), <String>[
          created.id,
        ]);
        expect(state1?.running, isTrue, reason: state1?.error);
        expect(
          parseApiScopedTokens(
            await h.keyStore.read(ApiSettingKeys.scopedTokens),
          ).single.token,
          created.token,
        );
        // Сервер перезапущен на том же порту — новое соединение клиента.
        client.close(force: true);
        client = HttpClient()..connectionTimeout = const Duration(seconds: 3);

        // Сервер после перезапуска принимает scoped-токен в пределах его прав.
        final presets = await _getJson(
          client,
          'http://127.0.0.1:${h.port}/api/v1/presets',
          token: created.token,
        );
        expect(presets.statusCode, 200);
        final search = await _getJson(
          client,
          'http://127.0.0.1:${h.port}/api/v1/search?q=x',
          token: created.token,
        );
        expect(search.statusCode, 403);
        expect(search.json['error'], 'insufficient_scope');
        // Основной токен по-прежнему имеет полный доступ.
        final mainSearch = await _getJson(
          client,
          'http://127.0.0.1:${h.port}/api/v1/search?q=x',
          token: h.token,
        );
        expect(mainSearch.statusCode, 200);

        await controller.revokeScopedToken(created.id);
        final state2 = container
            .read(apiServerControllerProvider)
            .asData
            ?.value;
        expect(state2?.scopedTokens, isEmpty);
        expect(state2?.running, isTrue, reason: state2?.error);
        expect(
          await h.keyStore.read(ApiSettingKeys.scopedTokens),
          isNot(contains(created.token)),
        );
        client.close(force: true);
        client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
        final revoked = await _getJson(
          client,
          'http://127.0.0.1:${h.port}/api/v1/presets',
          token: created.token,
        );
        expect(revoked.statusCode, 401);
      } finally {
        client.close(force: true);
        container.dispose();
        await _waitPortFree(h.port);
        await h.dispose();
      }
    },
  );

  test(
    'TLS локального API: включение, HTTPS, перегенерация и отключение',
    () async {
      final h = await _createHarness();
      final container = h.createContainer();
      HttpClient? client;
      try {
        final state0 = await container.read(apiServerControllerProvider.future);
        expect(state0.running, isTrue, reason: state0.error);
        expect(state0.tlsEnabled, isFalse);
        expect(state0.loopbackUrl, startsWith('http://'));

        final controller = container.read(apiServerControllerProvider.notifier);
        await controller.applyConfig(
          enabled: true,
          allowLan: false,
          port: h.port,
          tlsEnabled: true,
        );
        final tlsState = container
            .read(apiServerControllerProvider)
            .asData
            ?.value;
        expect(tlsState?.tlsEnabled, isTrue);
        expect(tlsState?.running, isTrue, reason: tlsState?.error);
        expect(tlsState?.error, isNull);
        expect(tlsState?.loopbackUrl, startsWith('https://127.0.0.1:'));
        expect(tlsState?.tlsFingerprint, hasLength(64));
        expect(tlsState?.tlsCertificatePem, contains('BEGIN CERTIFICATE'));
        expect(tlsState?.tlsSubjectAltNames, contains('IP:127.0.0.1'));
        expect(tlsState?.tlsNotAfter, isNotNull);
        final storedCert = await h.keyStore.read(ApiSettingKeys.tlsCertificate);
        expect(storedCert, contains('BEGIN CERTIFICATE'));
        expect(await h.db.getSetting(ApiSettingKeys.tlsEnabled), 'true');

        var trustContext = SecurityContext(withTrustedRoots: false)
          ..setTrustedCertificatesBytes(
            utf8.encode(tlsState!.tlsCertificatePem!),
          );
        client = HttpClient(context: trustContext)
          ..connectionTimeout = const Duration(seconds: 3);
        final httpsHealth = await _getJson(
          client,
          'https://127.0.0.1:${h.port}/api/v1/health',
        );
        expect(httpsHealth.statusCode, 200);
        expect(httpsHealth.json['status'], 'ready');
        final presets = await _getJson(
          client,
          'https://127.0.0.1:${h.port}/api/v1/presets',
          token: h.token,
        );
        expect(presets.statusCode, 200);

        final oldFingerprint = tlsState.tlsFingerprint;
        await controller.regenerateTlsCertificate();
        final rotated = container
            .read(apiServerControllerProvider)
            .asData
            ?.value;
        expect(rotated?.running, isTrue, reason: rotated?.error);
        expect(rotated?.tlsEnabled, isTrue);
        expect(rotated?.tlsFingerprint, isNot(oldFingerprint));
        expect(rotated?.tlsFingerprint, hasLength(64));
        client.close(force: true);
        client = null;

        trustContext = SecurityContext(withTrustedRoots: false)
          ..setTrustedCertificatesBytes(
            utf8.encode(rotated!.tlsCertificatePem!),
          );
        client = HttpClient(context: trustContext)
          ..connectionTimeout = const Duration(seconds: 3);
        final afterRotate = await _getJson(
          client,
          'https://127.0.0.1:${h.port}/api/v1/health',
        );
        expect(afterRotate.statusCode, 200);

        client.close(force: true);
        client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
        await controller.setTlsEnabled(false);
        final httpState = container
            .read(apiServerControllerProvider)
            .asData
            ?.value;
        expect(httpState?.tlsEnabled, isFalse);
        expect(httpState?.running, isTrue, reason: httpState?.error);
        expect(httpState?.loopbackUrl, startsWith('http://127.0.0.1:'));
        expect(await h.db.getSetting(ApiSettingKeys.tlsEnabled), 'false');
        final httpHealth = await _getJson(
          client,
          'http://127.0.0.1:${h.port}/api/v1/health',
        );
        expect(httpHealth.statusCode, 200);
      } finally {
        client?.close(force: true);
        container.dispose();
        await _waitPortFree(h.port);
        await h.dispose();
      }
    },
  );
}
