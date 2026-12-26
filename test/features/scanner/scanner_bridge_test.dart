import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/features/scanner/scanner_bridge.dart';

class _FakeEventChannel extends EventChannel {
  _FakeEventChannel(this.controller) : super('test/scanner_events');

  final StreamController<dynamic> controller;

  @override
  Stream<dynamic> receiveBroadcastStream([dynamic arguments]) =>
      controller.stream;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const methodChannel = MethodChannel('test/scanner');
  late List<MethodCall> calls;
  late Future<Object?> Function(MethodCall call) handler;
  late StreamController<dynamic> eventsController;
  late ScannerBridge bridge;

  setUp(() {
    calls = <MethodCall>[];
    handler = (call) async => null;
    eventsController = StreamController<dynamic>.broadcast();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methodChannel, (call) async {
          calls.add(call);
          return handler(call);
        });
    bridge = ScannerBridge(
      methodChannel: methodChannel,
      eventChannel: _FakeEventChannel(eventsController),
      isAndroidOverride: true,
    );
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methodChannel, null);
    await eventsController.close();
  });

  test(
    'методы управления сканером передают настройки и возвращают результат',
    () async {
      handler = (call) async {
        switch (call.method) {
          case 'isSupported':
          case 'hasPermission':
          case 'requestPermission':
            return true;
          case 'capture':
            return <Object?>['/cache/page_1.jpg', '/cache/page_2.jpg'];
          case 'exportPdf':
            return '/storage/scans/scan_1.pdf';
          default:
            return null;
        }
      };

      expect(await bridge.isSupported(), isTrue);
      expect(await bridge.hasPermission(), isTrue);
      expect(await bridge.requestPermission(), isTrue);

      const settings = ScanSettings(
        filter: ScanFilter.magic,
        bookMode: true,
        autoCapture: false,
      );
      await bridge.start(settings);
      await bridge.updateSettings(
        settings.copyWith(filter: ScanFilter.bw, autoCapture: true),
      );
      expect(await bridge.capture(), <String>[
        '/cache/page_1.jpg',
        '/cache/page_2.jpg',
      ]);
      expect(
        await bridge.exportPdf(<String>[
          '/cache/page_1.jpg',
          '/cache/page_2.jpg',
        ]),
        '/storage/scans/scan_1.pdf',
      );
      await bridge.stop();
      await bridge.openAppSettings();
      await bridge.stop();

      expect(calls.map((call) => call.method).toList(), <String>[
        'isSupported',
        'hasPermission',
        'requestPermission',
        'start',
        'updateSettings',
        'capture',
        'exportPdf',
        'stop',
        'openAppSettings',
        'stop',
      ]);
      final startArgs =
          calls.firstWhere((c) => c.method == 'start').arguments as Map;
      expect(startArgs['filter'], 'magic');
      expect(startArgs['bookMode'], isTrue);
      expect(startArgs['autoCapture'], isFalse);
      final updateArgs =
          calls.firstWhere((c) => c.method == 'updateSettings').arguments
              as Map;
      expect(updateArgs['filter'], 'bw');
      expect(updateArgs['autoCapture'], isTrue);
      final exportArgs =
          calls.firstWhere((c) => c.method == 'exportPdf').arguments as Map;
      expect(exportArgs['paths'], <String>[
        '/cache/page_1.jpg',
        '/cache/page_2.jpg',
      ]);
    },
  );

  test('события нормализуют ключи Map и передают вложения', () async {
    final received = <Map<String, Object?>>[];
    final subscription = bridge.events.listen(received.add);
    addTearDown(subscription.cancel);

    eventsController.add(<Object?, Object?>{
      'type': 'pageCaptured',
      'paths': <Object?>['/a.jpg', '/b.jpg'],
      'auto': true,
    });
    eventsController.add('invalid');
    eventsController.add(<String, Object?>{
      'type': 'detection',
      'found': false,
    });
    await Future<void>.delayed(Duration.zero);

    expect(received, hasLength(3));
    expect(received[0]['type'], 'pageCaptured');
    expect(received[0]['paths'], <Object?>['/a.jpg', '/b.jpg']);
    expect(received[0]['auto'], isTrue);
    expect(received[1], isEmpty);
    expect(received[2]['type'], 'detection');
    expect(received[2]['found'], isFalse);
  });

  test(
    'ошибки платформы и пустой список экспорта дают ScannerException',
    () async {
      handler = (call) async {
        throw PlatformException(code: 'NO_VIEW', message: 'Камера не готова');
      };
      await expectLater(
        bridge.capture(),
        throwsA(
          isA<ScannerException>().having(
            (error) => error.message,
            'message',
            'Камера не готова',
          ),
        ),
      );
      expect(await bridge.hasPermission(), isFalse);
      expect(await bridge.isSupported(), isFalse);
      await expectLater(
        bridge.exportPdf(const <String>[]),
        throwsA(isA<ScannerException>()),
      );
      // stop не должен пробрасывать ошибку платформы.
      await bridge.stop();
    },
  );

  test(
    'на не-Android платформе запросы разрешений и запуск не вызывают канал',
    () async {
      final desktop = ScannerBridge(
        methodChannel: methodChannel,
        eventChannel: _FakeEventChannel(eventsController),
        isAndroidOverride: false,
      );
      calls.clear();
      expect(await desktop.isSupported(), isFalse);
      expect(await desktop.hasPermission(), isFalse);
      await desktop.stop();
      expect(calls, isEmpty);
    },
  );
}
