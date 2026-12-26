import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/platform/android_content_provider.dart';

const MethodChannel _channel = MethodChannel(
  AndroidContentProviderBridge.channelName,
);

Future<Object?> _sendCall(String method, [Object? arguments]) async {
  final data = const StandardMethodCodec().encodeMethodCall(
    MethodCall(method, arguments),
  );
  final reply = await TestDefaultBinaryMessengerBinding
      .instance
      .defaultBinaryMessenger
      .handlePlatformMessage(
        AndroidContentProviderBridge.channelName,
        data,
        null,
      );
  if (reply == null) return null;
  return const StandardMethodCodec().decodeEnvelope(reply);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AndroidContentProviderBridge', () {
    test('start регистрирует обработчик и возвращает JSON-строку', () async {
      final bridge = AndroidContentProviderBridge(isAndroidOverride: true);
      addTearDown(bridge.stop);
      expect(bridge.isSupported, isTrue);
      expect(bridge.isRunning, isFalse);

      Map<String, Object?>? received;
      await bridge.start((Map<String, Object?> query) {
        received = query;
        return '{"rows":[{"status":"ok","version":"1.2.3"}]}';
      });
      expect(bridge.isRunning, isTrue);

      final result = await _sendCall('query', <String, Object?>{
        'path': 'health',
      });
      expect(result, '{"rows":[{"status":"ok","version":"1.2.3"}]}');
      expect(received, <String, Object?>{'path': 'health'});
    });

    test(
      'поддерживает асинхронный обработчик и отбрасывает нестроковые ключи',
      () async {
        final bridge = AndroidContentProviderBridge(isAndroidOverride: true);
        addTearDown(bridge.stop);
        Map<String, Object?>? received;
        await bridge.start((Map<String, Object?> query) async {
          received = query;
          return '{"rows":[]}';
        });

        final result = await _sendCall('query', <Object?, Object?>{
          'path': 'search',
          'q': 'договор',
          42: 'ignore',
          '': 'skip',
        });
        expect(result, '{"rows":[]}');
        expect(received, <String, Object?>{'path': 'search', 'q': 'договор'});
      },
    );

    test('null-аргументы передаются как пустой объект', () async {
      final bridge = AndroidContentProviderBridge(isAndroidOverride: true);
      addTearDown(bridge.stop);
      Map<String, Object?>? received;
      await bridge.start((Map<String, Object?> query) {
        received = query;
        return '{"rows":[]}';
      });

      expect(await _sendCall('query'), '{"rows":[]}');
      expect(received, isEmpty);
    });

    test('не-объектные аргументы дают BAD_ARGS', () async {
      final bridge = AndroidContentProviderBridge(isAndroidOverride: true);
      addTearDown(bridge.stop);
      var called = false;
      await bridge.start((Map<String, Object?> query) {
        called = true;
        return '{"rows":[]}';
      });

      await expectLater(
        _sendCall('query', 'not-a-map'),
        throwsA(
          isA<PlatformException>().having(
            (PlatformException e) => e.code,
            'code',
            'BAD_ARGS',
          ),
        ),
      );
      expect(called, isFalse);
    });

    test(
      'ошибка обработчика превращается в PlatformException HANDLER_ERROR',
      () async {
        final bridge = AndroidContentProviderBridge(isAndroidOverride: true);
        addTearDown(bridge.stop);
        await bridge.start((Map<String, Object?> query) {
          throw StateError('Сбой чтения БД');
        });

        await expectLater(
          _sendCall('query', <String, Object?>{'path': 'jobs'}),
          throwsA(
            isA<PlatformException>()
                .having(
                  (PlatformException e) => e.code,
                  'code',
                  'HANDLER_ERROR',
                )
                .having(
                  (PlatformException e) => e.message,
                  'message',
                  contains('Сбой чтения БД'),
                ),
          ),
        );
        expect(bridge.isRunning, isTrue);
      },
    );

    test(
      'PlatformException из обработчика сохраняет код и сообщение',
      () async {
        final bridge = AndroidContentProviderBridge(isAndroidOverride: true);
        addTearDown(bridge.stop);
        await bridge.start((Map<String, Object?> query) {
          throw PlatformException(
            code: 'DB_LOCKED',
            message: 'База данных занята.',
          );
        });

        await expectLater(
          _sendCall('query', <String, Object?>{'path': 'jobs'}),
          throwsA(
            isA<PlatformException>()
                .having((PlatformException e) => e.code, 'code', 'DB_LOCKED')
                .having(
                  (PlatformException e) => e.message,
                  'message',
                  'База данных занята.',
                ),
          ),
        );
      },
    );

    test(
      'нарушение типа результата обработчика изолируется как HANDLER_ERROR',
      () async {
        final bridge = AndroidContentProviderBridge(isAndroidOverride: true);
        addTearDown(bridge.stop);
        await bridge.start((Map<String, Object?> query) => 42 as dynamic);

        await expectLater(
          _sendCall('query', <String, Object?>{'path': 'health'}),
          throwsA(
            isA<PlatformException>().having(
              (PlatformException e) => e.code,
              'code',
              'HANDLER_ERROR',
            ),
          ),
        );
      },
    );

    test(
      'неизвестный метод не поддерживается и не ломает обработчик',
      () async {
        final bridge = AndroidContentProviderBridge(isAndroidOverride: true);
        addTearDown(bridge.stop);
        await bridge.start((Map<String, Object?> query) => '{"rows":[]}');

        // MissingPluginException кодируется пустым ответом (как отсутствие метода).
        expect(await _sendCall('unknown', null), isNull);
        expect(
          await _sendCall('query', <String, Object?>{'path': 'health'}),
          '{"rows":[]}',
        );
      },
    );

    test('stop снимает обработчик, повторный stop безопасен', () async {
      final bridge = AndroidContentProviderBridge(isAndroidOverride: true);
      var called = false;
      await bridge.start((Map<String, Object?> query) {
        called = true;
        return '{"rows":[]}';
      });
      expect(bridge.isRunning, isTrue);

      await bridge.stop();
      expect(bridge.isRunning, isFalse);
      await bridge.stop();

      expect(
        await _sendCall('query', <String, Object?>{'path': 'jobs'}),
        isNull,
      );
      expect(called, isFalse);
    });

    test('повторный start заменяет обработчик', () async {
      final bridge = AndroidContentProviderBridge(isAndroidOverride: true);
      addTearDown(bridge.stop);
      await bridge.start((Map<String, Object?> query) => '{"rows":["first"]}');
      await bridge.start((Map<String, Object?> query) => '{"rows":["second"]}');

      expect(
        await _sendCall('query', <String, Object?>{'path': 'presets'}),
        '{"rows":["second"]}',
      );
    });

    test('на не-Android start/stop — no-op без обращения к каналу', () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, (MethodCall call) async {
            calls.add(call);
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(_channel, null);
      });

      final bridge = AndroidContentProviderBridge(isAndroidOverride: false);
      expect(bridge.isSupported, isFalse);
      expect(bridge.isRunning, isFalse);

      await bridge.start((Map<String, Object?> query) => '{"rows":[]}');
      expect(bridge.isRunning, isFalse);
      expect(
        await _sendCall('query', <String, Object?>{'path': 'health'}),
        isNull,
      );
      await bridge.stop();
      expect(calls, isEmpty);
    });
  });
}
