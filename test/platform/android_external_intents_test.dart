import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/platform/android_external_intents.dart';

const MethodChannel _channel = MethodChannel(
  AndroidExternalIntents.channelName,
);

Future<void> _sendOnIntent(Object? arguments) async {
  final call = MethodCall('onIntent', arguments);
  final data = const StandardMethodCodec().encodeMethodCall(call);
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
        AndroidExternalIntents.channelName,
        data,
        (ByteData? _) {},
      );
}

String _pipelineJson({String id = 'p1'}) => jsonEncode(<String, Object?>{
  'type': 'pipeline',
  'pipeline_id': id,
  'paths': <String>['/cache/external_inbox/1/a.pdf'],
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ExternalIntent (модель)', () {
    test('toJson/fromJson сохраняют поля для pipeline', () {
      final original = ExternalIntent(
        type: ExternalIntentType.pipeline,
        pipelineId: 'compress_and_sign',
        pipelineName: 'Сжать и подписать',
        paths: const <String>['/cache/a.pdf', '/cache/b.pdf'],
        outputDir: '/out',
      );
      final json = original.toJson();
      expect(json['type'], 'pipeline');
      expect(json['pipeline_id'], 'compress_and_sign');
      expect(json['pipeline_name'], 'Сжать и подписать');
      expect(json['paths'], <String>['/cache/a.pdf', '/cache/b.pdf']);
      expect(json['output_dir'], '/out');
      expect(json.containsKey('target_format'), isFalse);
      expect(json.containsKey('languages'), isFalse);
      expect(json.containsKey('output_format'), isFalse);

      final restored = ExternalIntent.fromJsonString(original.toJsonString());
      expect(restored.type, ExternalIntentType.pipeline);
      expect(restored.pipelineId, 'compress_and_sign');
      expect(restored.pipelineName, 'Сжать и подписать');
      expect(restored.paths, <String>['/cache/a.pdf', '/cache/b.pdf']);
      expect(restored.outputDir, '/out');
      expect(restored.targetFormat, isNull);
      expect(restored.languages, isEmpty);
      expect(restored.outputFormat, isNull);
      expect(restored.toJsonString(), original.toJsonString());
    });

    test('convert и ocr сериализуют профильные поля', () {
      final convert = ExternalIntent.fromJson(<String, Object?>{
        'type': 'convert',
        'paths': <String>[' /in/a.docx '],
        'target_format': 'pdf',
        'output_dir': '/out',
      });
      expect(convert.type, ExternalIntentType.convert);
      expect(convert.paths, <String>['/in/a.docx']);
      expect(convert.targetFormat, 'pdf');
      expect(convert.outputFormat, isNull);
      expect(convert.toJson()['target_format'], 'pdf');

      final ocr = ExternalIntent.fromJson(<String, Object?>{
        'type': 'ocr',
        'paths': <String>['/in/a.png'],
        'languages': <String>['ru', 'en'],
        'output_format': 'searchable_pdf',
      });
      expect(ocr.type, ExternalIntentType.ocr);
      expect(ocr.languages, <String>['ru', 'en']);
      expect(ocr.outputFormat, 'searchable_pdf');
      expect(ocr.toJson()['languages'], <String>['ru', 'en']);
      expect(ocr.toJson()['output_format'], 'searchable_pdf');
    });

    test('request_id и return_text: нормализация и сериализация', () {
      final ocr = ExternalIntent.fromJson(<String, Object?>{
        'type': 'ocr',
        'paths': <String>['/in/a.png'],
        'request_id': ' 550e8400-e29b-41d4-a716-446655440000 ',
        'return_text': true,
      });
      expect(ocr.requestId, '550e8400-e29b-41d4-a716-446655440000');
      expect(ocr.returnText, isTrue);
      final json = ocr.toJson();
      expect(json['request_id'], '550e8400-e29b-41d4-a716-446655440000');
      expect(json['return_text'], isTrue);
      final restored = ExternalIntent.fromJsonString(ocr.toJsonString());
      expect(restored.requestId, '550e8400-e29b-41d4-a716-446655440000');
      expect(restored.returnText, isTrue);

      final plain = ExternalIntent.fromJson(<String, Object?>{
        'type': 'ocr',
        'paths': <String>['/in/a.png'],
        'request_id': '   ',
        'return_text': false,
      });
      expect(plain.requestId, isNull);
      expect(plain.returnText, isFalse);
      expect(plain.toJson().containsKey('request_id'), isFalse);
      expect(plain.toJson().containsKey('return_text'), isFalse);

      final pipeline = const ExternalIntent(
        type: ExternalIntentType.pipeline,
        pipelineId: 'p1',
        paths: <String>['/a.pdf'],
        requestId: 'req-1',
      );
      expect(pipeline.toJson()['request_id'], 'req-1');
      expect(pipeline.toJson().containsKey('return_text'), isFalse);
      expect(
        ExternalIntent.fromJsonString(pipeline.toJsonString()).requestId,
        'req-1',
      );
    });

    test('fromJson отклоняет некорректные request_id и return_text', () {
      final invalid = <Map<String, Object?>>[
        <String, Object?>{
          'type': 'ocr',
          'paths': <String>['/a'],
          'request_id': 5,
        },
        <String, Object?>{
          'type': 'ocr',
          'paths': <String>['/a'],
          'request_id': 'bad id',
        },
        <String, Object?>{
          'type': 'ocr',
          'paths': <String>['/a'],
          'request_id': List<String>.filled(65, 'a').join(),
        },
        <String, Object?>{
          'type': 'ocr',
          'paths': <String>['/a'],
          'return_text': 'true',
        },
        <String, Object?>{
          'type': 'ocr',
          'paths': <String>['/a'],
          'return_text': 1,
        },
      ];
      for (final json in invalid) {
        expect(
          () => ExternalIntent.fromJson(json),
          throwsFormatException,
          reason: 'Ожидалась ошибка для $json',
        );
      }
    });

    test('fromJson отклоняет некорректную структуру', () {
      final invalid = <Object?>[
        <String, Object?>{
          'paths': <String>['/a'],
        },
        <String, Object?>{
          'type': 'unknown',
          'paths': <String>['/a'],
        },
        <String, Object?>{'type': 'ocr'},
        <String, Object?>{'type': 'ocr', 'paths': <String>[]},
        <String, Object?>{
          'type': 'ocr',
          'paths': <String>['  '],
        },
        <String, Object?>{'type': 'ocr', 'paths': '/a'},
        <String, Object?>{
          'type': 'ocr',
          'paths': <Object?>['/a', 5],
        },
        <String, Object?>{
          'type': 'ocr',
          'paths': <String>['/a'],
          'pipeline_id': 5,
        },
        <String, Object?>{
          'type': 'ocr',
          'paths': <String>['/a'],
          'languages': 'ru',
        },
        <String, Object?>{
          'type': 'ocr',
          'paths': <String>['/a'],
          'languages': <Object?>[1],
        },
      ];
      for (final json in invalid) {
        expect(
          () => ExternalIntent.fromJson(json! as Map<String, Object?>),
          throwsFormatException,
          reason: 'Ожидалась ошибка для $json',
        );
      }
      expect(
        () => ExternalIntent.fromJsonString('not json'),
        throwsFormatException,
      );
      expect(() => ExternalIntent.fromJsonString('[]'), throwsFormatException);
      expect(
        () => ExternalIntent.fromJsonString('{"type":"ocr","paths":[]}'),
        throwsFormatException,
      );
    });
  });

  group('AndroidExternalIntents', () {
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

    test('ping возвращает состояние канала и pendingCount', () async {
      responder = (MethodCall call) async {
        expect(call.method, 'ping');
        return <String, Object?>{
          'available': true,
          'platform': 'android',
          'pendingCount': 3,
        };
      };
      final intents = AndroidExternalIntents(isAndroidOverride: true);
      addTearDown(intents.dispose);

      final result = await intents.ping();
      expect(result.available, isTrue);
      expect(result.platform, 'android');
      expect(result.pendingCount, 3);
    });

    test('ping без нативного обработчика возвращает available=false', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, null);
      final intents = AndroidExternalIntents(isAndroidOverride: true);
      addTearDown(intents.dispose);

      final result = await intents.ping();
      expect(result.available, isFalse);
      expect(result.platform, 'android');
      expect(result.pendingCount, 0);
    });

    test('ping оборачивает PlatformException', () async {
      responder = (MethodCall call) async {
        throw PlatformException(
          code: 'PING_ERROR',
          message: 'Сбой канала внешних Intent.',
        );
      };
      final intents = AndroidExternalIntents(isAndroidOverride: true);
      addTearDown(intents.dispose);

      await expectLater(
        intents.ping(),
        throwsA(
          isA<AndroidExternalIntentsException>()
              .having(
                (AndroidExternalIntentsException e) => e.code,
                'code',
                'PING_ERROR',
              )
              .having(
                (AndroidExternalIntentsException e) => e.message,
                'message',
                'Сбой канала внешних Intent.',
              ),
        ),
      );
    });

    test(
      'onIntent доставляется живым слушателям, невалидные игнорируются',
      () async {
        responder = (MethodCall call) async {
          if (call.method == 'takePending') return <String>[];
          throw StateError('Неожиданный метод ${call.method}');
        };
        final intents = AndroidExternalIntents(isAndroidOverride: true);
        final events = <ExternalIntent>[];
        final subscription = intents.events.listen(events.add);
        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);

        await _sendOnIntent(_pipelineJson(id: 'p-one'));
        await Future<void>.delayed(Duration.zero);
        expect(events, hasLength(1));
        expect(events.single.type, ExternalIntentType.pipeline);
        expect(events.single.pipelineId, 'p-one');
        expect(events.single.paths, <String>['/cache/external_inbox/1/a.pdf']);

        // Невалидные аргументы (не строка, битый JSON, чужой тип) не попадают в поток.
        await _sendOnIntent(42);
        await _sendOnIntent('{broken');
        await _sendOnIntent('{"type":"other","paths":["/a"]}');
        await _sendOnIntent(null);
        await Future<void>.delayed(Duration.zero);
        expect(events, hasLength(1));

        // Неизвестный метод платформы игнорируется.
        final call = const MethodCall('onOtherEvent', 'x');
        await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .handlePlatformMessage(
              AndroidExternalIntents.channelName,
              const StandardMethodCodec().encodeMethodCall(call),
              (ByteData? _) {},
            );
        await Future<void>.delayed(Duration.zero);
        expect(events, hasLength(1));

        await subscription.cancel();
        await intents.dispose();
      },
    );

    test('событие, пришедшее до подписки, буферизуется', () async {
      responder = (MethodCall call) async {
        if (call.method == 'takePending') return <String>[];
        throw StateError('Неожиданный метод ${call.method}');
      };
      final intents = AndroidExternalIntents(isAndroidOverride: true);
      addTearDown(intents.dispose);

      await _sendOnIntent(_pipelineJson(id: 'early'));
      final events = <ExternalIntent>[];
      final subscription = intents.events.listen(events.add);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(events, hasLength(1));
      expect(events.single.pipelineId, 'early');

      await subscription.cancel();
    });

    test('первая подписка забирает нативную очередь takePending', () async {
      responder = (MethodCall call) async {
        expect(call.method, 'takePending');
        return <Object?>[
          _pipelineJson(id: 'from-native'),
          'bad json',
          42,
          jsonEncode(<String, Object?>{
            'type': 'ocr',
            'paths': <String>['/cache/scan.png'],
            'languages': <String>['ru'],
            'output_format': 'text',
          }),
        ];
      };
      final intents = AndroidExternalIntents(isAndroidOverride: true);
      addTearDown(intents.dispose);

      final events = <ExternalIntent>[];
      final subscription = intents.events.listen(events.add);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(events.map((ExternalIntent e) => e.type), <ExternalIntentType>[
        ExternalIntentType.pipeline,
        ExternalIntentType.ocr,
      ]);
      expect(events[0].pipelineId, 'from-native');
      expect(events[1].languages, <String>['ru']);
      await subscription.cancel();

      // Повторная подписка не запрашивает takePending заново.
      final second = <ExternalIntent>[];
      final secondSubscription = intents.events.listen(second.add);
      await Future<void>.delayed(Duration.zero);
      expect(second, isEmpty);
      expect(
        calls.where((MethodCall call) => call.method == 'takePending'),
        hasLength(1),
      );
      await secondSubscription.cancel();
    });

    test(
      'takePending объединяет локальный буфер и нативные элементы',
      () async {
        responder = (MethodCall call) async {
          expect(call.method, 'takePending');
          return <String>[
            jsonEncode(<String, Object?>{
              'type': 'convert',
              'paths': <String>['/cache/a.docx'],
              'target_format': 'pdf',
            }),
          ];
        };
        final intents = AndroidExternalIntents(isAndroidOverride: true);
        addTearDown(intents.dispose);

        await _sendOnIntent(_pipelineJson(id: 'local'));
        final pending = await intents.takePending();
        expect(pending, hasLength(2));
        expect(pending[0].type, ExternalIntentType.pipeline);
        expect(pending[0].pipelineId, 'local');
        expect(pending[1].type, ExternalIntentType.convert);
        expect(pending[1].targetFormat, 'pdf');

        expect(await intents.takePending(), hasLength(1));
      },
    );

    test(
      'takePending обрабатывает отсутствие канала и PlatformException',
      () async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(_channel, null);
        final intents = AndroidExternalIntents(isAndroidOverride: true);
        addTearDown(intents.dispose);
        expect(await intents.takePending(), isEmpty);

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(_channel, (MethodCall call) async {
              throw PlatformException(
                code: 'QUEUE_ERROR',
                message: 'Очередь недоступна.',
              );
            });
        await expectLater(
          intents.takePending(),
          throwsA(
            isA<AndroidExternalIntentsException>().having(
              (AndroidExternalIntentsException e) => e.code,
              'code',
              'QUEUE_ERROR',
            ),
          ),
        );
      },
    );

    test('takePending не теряет локальный буфер при ошибке канала', () async {
      var fail = true;
      responder = (MethodCall call) async {
        expect(call.method, 'takePending');
        if (fail) {
          throw PlatformException(
            code: 'QUEUE_ERROR',
            message: 'Очередь недоступна.',
          );
        }
        return <String>[];
      };
      final intents = AndroidExternalIntents(isAndroidOverride: true);
      addTearDown(intents.dispose);

      await _sendOnIntent(_pipelineJson(id: 'kept'));
      await Future<void>.delayed(Duration.zero);
      await expectLater(
        intents.takePending(),
        throwsA(isA<AndroidExternalIntentsException>()),
      );
      fail = false;
      final pending = await intents.takePending();
      expect(pending.map((ExternalIntent e) => e.pipelineId), <String>['kept']);
      expect(await intents.takePending(), isEmpty);
    });

    test(
      'takePending забирает события во время ожидания и не дублирует их',
      () async {
        final gate = Completer<List<String>>();
        var callsCount = 0;
        responder = (MethodCall call) async {
          expect(call.method, 'takePending');
          callsCount++;
          if (callsCount == 1) return gate.future;
          return <String>[];
        };
        final intents = AndroidExternalIntents(isAndroidOverride: true);
        addTearDown(intents.dispose);

        await _sendOnIntent(_pipelineJson(id: 'early'));
        await Future<void>.delayed(Duration.zero);
        final future = intents.takePending();
        await Future<void>.delayed(Duration.zero);
        await _sendOnIntent(_pipelineJson(id: 'during'));
        await Future<void>.delayed(Duration.zero);
        gate.complete(<String>[
          jsonEncode(<String, Object?>{
            'type': 'convert',
            'paths': <String>['/cache/a.docx'],
            'target_format': 'pdf',
          }),
        ]);
        final pending = await future;
        expect(pending.map((ExternalIntent e) => e.type), <ExternalIntentType>[
          ExternalIntentType.pipeline,
          ExternalIntentType.pipeline,
          ExternalIntentType.convert,
        ]);
        expect(pending[0].pipelineId, 'early');
        expect(pending[1].pipelineId, 'during');
        expect(pending[2].targetFormat, 'pdf');
        expect(await intents.takePending(), isEmpty);

        // Подписка после takePending не должна повторно доставить уже забранные события.
        final events = <ExternalIntent>[];
        final subscription = intents.events.listen(events.add);
        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);
        expect(events, isEmpty);
        await subscription.cancel();
      },
    );

    test('takePending после dispose возвращает пустой список', () async {
      responder = (MethodCall call) async => <String>[];
      final intents = AndroidExternalIntents(isAndroidOverride: true);
      await _sendOnIntent(_pipelineJson(id: 'dropped'));
      await Future<void>.delayed(Duration.zero);
      await intents.dispose();
      expect(await intents.takePending(), isEmpty);
    });

    test('dispose закрывает поток и игнорирует последующие onIntent', () async {
      responder = (MethodCall call) async {
        if (call.method == 'takePending') return <String>[];
        throw StateError('Неожиданный метод ${call.method}');
      };
      final intents = AndroidExternalIntents(isAndroidOverride: true);
      final events = <ExternalIntent>[];
      final done = Completer<void>();
      final subscription = intents.events.listen(
        events.add,
        onDone: done.complete,
      );
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      await _sendOnIntent(_pipelineJson(id: 'one'));
      await Future<void>.delayed(Duration.zero);
      expect(events, hasLength(1));

      await intents.dispose();
      await done.future;
      await subscription.cancel();

      await _sendOnIntent(_pipelineJson(id: 'two'));
      expect(events, hasLength(1));
      expect(await intents.events.toList(), isEmpty);
      await intents.dispose();
    });

    test('completeExternalAction передаёт результат в канал', () async {
      responder = (MethodCall call) async {
        expect(call.method, 'completeExternalAction');
        return true;
      };
      final intents = AndroidExternalIntents(isAndroidOverride: true);
      addTearDown(intents.dispose);

      final delivered = await intents.completeExternalAction(
        requestId: ' req-1 ',
        ok: true,
        text: 'Полный текст',
        metaJson: '{"schema_version":"1.0"}',
        outputPath: '/out/result.txt',
      );
      expect(delivered, isTrue);
      final call = calls.single;
      expect(call.arguments, <String, Object?>{
        'requestId': 'req-1',
        'ok': true,
        'text': 'Полный текст',
        'metaJson': '{"schema_version":"1.0"}',
        'outputPath': '/out/result.txt',
      });

      calls.clear();
      await intents.completeExternalAction(
        requestId: 'req-2',
        ok: false,
        error: 'Задание завершилось с ошибкой.',
      );
      expect(calls.single.arguments, <String, Object?>{
        'requestId': 'req-2',
        'ok': false,
        'error': 'Задание завершилось с ошибкой.',
      });
    });

    test(
      'completeExternalAction: пустой requestId, не-Android, ошибки',
      () async {
        final intents = AndroidExternalIntents(isAndroidOverride: true);
        addTearDown(intents.dispose);
        await expectLater(
          intents.completeExternalAction(requestId: '  ', ok: true),
          throwsArgumentError,
        );
        expect(calls, isEmpty);

        responder = (MethodCall call) async => false;
        expect(
          await intents.completeExternalAction(requestId: 'req-x', ok: true),
          isFalse,
        );

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(_channel, null);
        expect(
          await intents.completeExternalAction(requestId: 'req-x', ok: true),
          isFalse,
        );

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(_channel, (MethodCall call) async {
              calls.add(call);
              throw PlatformException(
                code: 'BAD_ARGS',
                message: 'Некорректные параметры результата.',
              );
            });
        await expectLater(
          intents.completeExternalAction(requestId: 'req-x', ok: true),
          throwsA(
            isA<AndroidExternalIntentsException>()
                .having((e) => e.code, 'code', 'BAD_ARGS')
                .having(
                  (e) => e.message,
                  'message',
                  'Некорректные параметры результата.',
                ),
          ),
        );

        final desktop = AndroidExternalIntents(isAndroidOverride: false);
        addTearDown(desktop.dispose);
        final before = calls.length;
        expect(
          await desktop.completeExternalAction(requestId: 'req-y', ok: true),
          isFalse,
        );
        expect(calls.length, before);
      },
    );

    test('на не-Android методы не обращаются к каналу', () async {
      final intents = AndroidExternalIntents(isAndroidOverride: false);
      expect(intents.isSupported, isFalse);

      final ping = await intents.ping();
      expect(ping.available, isFalse);
      expect(ping.pendingCount, 0);
      expect(await intents.takePending(), isEmpty);
      expect(await intents.events.toList(), isEmpty);
      await _sendOnIntent(_pipelineJson());

      expect(calls, isEmpty);
      await intents.dispose();
      expect(calls, isEmpty);
    });
  });
}
