import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/platform/android_foreground_service.dart';

const MethodChannel _channel = MethodChannel(
  AndroidForegroundService.channelName,
);

Future<void> _sendOpenScanner([Object? arguments]) async {
  final call = MethodCall('onOpenScanner', arguments);
  final data = const StandardMethodCodec().encodeMethodCall(call);
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
        AndroidForegroundService.channelName,
        data,
        (ByteData? _) {},
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AndroidForegroundService', () {
    late List<MethodCall> calls;
    late Future<Object?> Function(MethodCall call)? responder;

    setUp(() {
      calls = <MethodCall>[];
      responder = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, (MethodCall call) async {
            calls.add(call);
            final current = responder;
            return current == null ? null : current(call);
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, null);
    });

    test('ping и pingAvailable возвращают состояние канала', () async {
      responder = (MethodCall call) async {
        expect(call.method, 'ping');
        return <String, Object?>{
          'available': true,
          'platform': 'android',
          'openScannerPending': true,
        };
      };
      final service = AndroidForegroundService(isAndroidOverride: true);
      addTearDown(service.dispose);

      final result = await service.ping();
      expect(result.available, isTrue);
      expect(result.platform, 'android');
      expect(result.openScannerPending, isTrue);
      expect(await service.pingAvailable(), isTrue);
      expect(calls.map((MethodCall call) => call.method), <String>[
        'ping',
        'ping',
      ]);
    });

    test('ping без нативного обработчика возвращает available=false', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, null);
      final service = AndroidForegroundService(isAndroidOverride: true);
      addTearDown(service.dispose);

      final result = await service.ping();
      expect(result.available, isFalse);
      expect(await service.pingAvailable(), isFalse);
    });

    test('ping оборачивает PlatformException', () async {
      responder = (MethodCall call) async {
        throw PlatformException(
          code: 'PING_ERROR',
          message: 'Сбой проверки сервиса.',
        );
      };
      final service = AndroidForegroundService(isAndroidOverride: true);
      addTearDown(service.dispose);

      await expectLater(
        service.ping(),
        throwsA(
          isA<AndroidForegroundException>()
              .having(
                (AndroidForegroundException e) => e.code,
                'code',
                'PING_ERROR',
              )
              .having(
                (AndroidForegroundException e) => e.message,
                'message',
                'Сбой проверки сервиса.',
              ),
        ),
      );
      expect(await service.pingAvailable(), isFalse);
    });

    test('start передаёт title/text/progress и завершается', () async {
      responder = (MethodCall call) async {
        expect(call.method, 'start');
        expect(call.arguments, <String, Object?>{
          'title': 'Сжатие PDF',
          'text': 'Страница 2 из 10',
          'progress': 20,
        });
        return true;
      };
      final service = AndroidForegroundService(isAndroidOverride: true);
      addTearDown(service.dispose);

      await service.start(
        title: 'Сжатие PDF',
        text: 'Страница 2 из 10',
        progress: 20,
      );
      expect(calls.single.method, 'start');
    });

    test('start/update опускают null-поля и допускают пустой вызов', () async {
      responder = (MethodCall call) async {
        expect(call.arguments, isA<Map>());
        return true;
      };
      final service = AndroidForegroundService(isAndroidOverride: true);
      addTearDown(service.dispose);

      await service.start();
      expect(calls.last.arguments, <String, Object?>{});
      await service.start(progress: 0);
      expect(calls.last.arguments, <String, Object?>{'progress': 0});
      await service.update(title: 'OCR');
      expect(calls.last.method, 'update');
      expect(calls.last.arguments, <String, Object?>{'title': 'OCR'});
      await service.update(progress: 100);
      expect(calls.last.arguments, <String, Object?>{'progress': 100});
    });

    test('stop вызывает метод без аргументов', () async {
      responder = (MethodCall call) async {
        expect(call.method, 'stop');
        expect(call.arguments, isNull);
        return true;
      };
      final service = AndroidForegroundService(isAndroidOverride: true);
      addTearDown(service.dispose);

      await service.stop();
      expect(calls.single.method, 'stop');
    });

    test('start отклоняет прогресс вне 0..100 без вызова канала', () async {
      final service = AndroidForegroundService(isAndroidOverride: true);
      addTearDown(service.dispose);

      expect(() => service.start(progress: -1), throwsArgumentError);
      expect(() => service.update(progress: 101), throwsArgumentError);
      expect(calls, isEmpty);
    });

    test('жизненный цикл возвращает ENGINE_ERROR при false', () async {
      responder = (MethodCall call) async => false;
      final service = AndroidForegroundService(isAndroidOverride: true);
      addTearDown(service.dispose);

      for (final action in <Future<void> Function()>[
        () => service.start(title: 'Задача'),
        () => service.update(progress: 5),
        service.stop,
      ]) {
        await expectLater(
          action(),
          throwsA(
            isA<AndroidForegroundException>().having(
              (AndroidForegroundException e) => e.code,
              'code',
              'ENGINE_ERROR',
            ),
          ),
        );
      }
    });

    test(
      'жизненный цикл оборачивает PlatformException и MissingPlugin',
      () async {
        responder = (MethodCall call) async {
          throw PlatformException(
            code: 'BAD_ARGS',
            message: 'Ожидается объект с полями задачи.',
          );
        };
        final service = AndroidForegroundService(isAndroidOverride: true);
        addTearDown(service.dispose);

        await expectLater(
          service.start(title: 'Задача'),
          throwsA(
            isA<AndroidForegroundException>()
                .having(
                  (AndroidForegroundException e) => e.code,
                  'code',
                  'BAD_ARGS',
                )
                .having(
                  (AndroidForegroundException e) => e.message,
                  'message',
                  'Ожидается объект с полями задачи.',
                ),
          ),
        );

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(_channel, null);
        await expectLater(
          service.update(progress: 10),
          throwsA(
            isA<AndroidForegroundException>().having(
              (AndroidForegroundException e) => e.code,
              'code',
              'UNAVAILABLE',
            ),
          ),
        );
        await expectLater(
          service.stop(),
          throwsA(
            isA<AndroidForegroundException>().having(
              (AndroidForegroundException e) => e.code,
              'code',
              'UNAVAILABLE',
            ),
          ),
        );
      },
    );

    test('events доставляет onOpenScanner живым слушателям', () async {
      responder = (MethodCall call) async {
        if (call.method == 'takeOpenScanner') return false;
        throw StateError('Неожиданный метод ${call.method}');
      };
      final service = AndroidForegroundService(isAndroidOverride: true);
      final events = <String>[];
      final subscription = service.events.listen(events.add);
      await Future<void>.delayed(Duration.zero);

      await _sendOpenScanner(null);
      await Future<void>.delayed(Duration.zero);
      expect(events, <String>['openScanner']);

      // Неизвестный метод платформы не попадает в поток.
      final call = const MethodCall('onOtherEvent');
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            AndroidForegroundService.channelName,
            const StandardMethodCodec().encodeMethodCall(call),
            (ByteData? _) {},
          );
      await Future<void>.delayed(Duration.zero);
      expect(events, <String>['openScanner']);

      await subscription.cancel();
      await service.dispose();
    });

    test('событие, пришедшее до подписки, буферизуется', () async {
      final service = AndroidForegroundService(isAndroidOverride: true);
      addTearDown(service.dispose);

      await _sendOpenScanner();
      final events = <String>[];
      final subscription = service.events.listen(events.add);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(events, <String>['openScanner']);

      await subscription.cancel();
    });

    test('takeOpenScanner доставляет ожидающее событие при подписке', () async {
      responder = (MethodCall call) async {
        expect(call.method, 'takeOpenScanner');
        return true;
      };
      final service = AndroidForegroundService(isAndroidOverride: true);
      addTearDown(service.dispose);

      final events = <String>[];
      final subscription = service.events.listen(events.add);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(events, <String>['openScanner']);

      await subscription.cancel();
      // Повторная подписка не запрашивает takeOpenScanner заново.
      final second = <String>[];
      final secondSubscription = service.events.listen(second.add);
      await Future<void>.delayed(Duration.zero);
      expect(second, isEmpty);
      expect(
        calls.where((MethodCall c) => c.method == 'takeOpenScanner'),
        hasLength(1),
      );
      await secondSubscription.cancel();
    });

    test('dispose закрывает поток и игнорирует последующие события', () async {
      final service = AndroidForegroundService(isAndroidOverride: true);
      final events = <String>[];
      final done = Completer<void>();
      final subscription = service.events.listen(
        events.add,
        onDone: done.complete,
      );
      await Future<void>.delayed(Duration.zero);
      calls.clear();

      await _sendOpenScanner();
      await Future<void>.delayed(Duration.zero);
      expect(events, <String>['openScanner']);

      await service.dispose();
      await done.future;
      await subscription.cancel();

      await _sendOpenScanner();
      expect(events, <String>['openScanner']);
    });

    test('на не-Android методы не обращаются к каналу', () async {
      final service = AndroidForegroundService(isAndroidOverride: false);
      expect(service.isSupported, isFalse);

      final ping = await service.ping();
      expect(ping.available, isFalse);
      expect(await service.pingAvailable(), isFalse);

      await service.start(title: 'Задача', progress: 42);
      await service.start(progress: 1000);
      await service.update(text: 'Текст');
      await service.stop();
      expect(await service.events.toList(), isEmpty);

      expect(calls, isEmpty);
      await service.dispose();
      expect(calls, isEmpty);
    });
  });
}
