import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/engines/base_engine.dart';
import 'package:omniforge/engines/ocr/android_ocr_engine.dart';
import 'package:omniforge/engines/ocr/ocr_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel(AndroidOcrEngine.channelName);

  late Directory sandbox;
  late List<MethodCall> calls;
  late AndroidOcrEngine engine;
  late Map<String, Future<Object?> Function(MethodCall)> handlers;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('of_android_ocr_test_');
    calls = <MethodCall>[];
    handlers = <String, Future<Object?> Function(MethodCall)>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          final handler = handlers[call.method];
          if (handler == null) {
            throw PlatformException(code: 'UNSUPPORTED');
          }
          return handler(call);
        });
    engine = AndroidOcrEngine(isAndroidOverride: true);
  });

  tearDown(() async {
    await engine.dispose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
  });

  Future<File> sampleImage(String name, {String content = 'png'}) async {
    final file = File('${sandbox.path}${Platform.pathSeparator}$name');
    await file.writeAsBytes(utf8.encode(content));
    return file;
  }

  test('probe: модели доступны и недоступны', () async {
    handlers['ping'] = (_) async => <String, Object?>{
      'version': '1.32.0',
      'engine': 'onnxruntime-android',
      'modelsAvailable': true,
    };
    final health = await engine.probe();
    expect(health.available, isTrue);
    expect(health.version, '1.32.0');
    expect(health.path, 'android:onnxruntime-android');

    handlers['ping'] = (_) async => <String, Object?>{
      'version': '1.32.0',
      'engine': 'onnxruntime-android',
      'modelsAvailable': false,
    };
    final missing = await engine.probe();
    expect(missing.available, isFalse);
    expect(missing.message, contains('assets/models'));
  });

  test('probe: ошибка канала и платформа не Android', () async {
    handlers['ping'] = (_) async => throw PlatformException(
      code: 'ENGINE_ERROR',
      message: 'нет библиотеки',
    );
    final failed = await engine.probe();
    expect(failed.available, isFalse);
    expect(failed.message, 'нет библиотеки');

    final ios = AndroidOcrEngine(isAndroidOverride: false);
    final health = await ios.probe();
    expect(health.available, isFalse);
    expect(health.message, contains('только на Android'));
    await expectLater(
      ios.recognizeImage(File('x.png')),
      throwsA(isA<EngineException>()),
    );
  });

  test('recognize: аргументы, JSON, боксы и нормализация омоглифов', () async {
    final image = await sampleImage('scan.PNG');
    handlers['recognize'] = (call) async {
      final args = (call.arguments as Map).cast<String, Object?>();
      expect(args['path'], image.path);
      expect(args['language'], 'cyrillic');
      expect(args['maxSideLen'], 2048);
      expect(args['numThread'], 4);
      expect(args['doAngle'], isTrue);
      expect(args['boxThresh'], 0.3);
      expect(args['boxScoreThresh'], 0.5);
      expect(args['unclipRatio'], 1.6);
      expect(args['token'], isA<String>());
      return jsonEncode(<String, Object?>{
        'code': 100,
        'width': 1200,
        'height': 800,
        'durationMs': 420,
        'blocks': <Map<String, Object?>>[
          <String, Object?>{
            'text': 'ИHH 7707083893',
            'score': 0.93,
            'box': <List<double>>[
              <double>[10, 20],
              <double>[210, 20],
              <double>[210, 50],
              <double>[10, 50],
            ],
          },
          <String, Object?>{
            'text': '   ',
            'score': 0.1,
            'box': <List<double>>[
              <double>[1, 1],
              <double>[2, 1],
              <double>[2, 2],
              <double>[1, 2],
            ],
          },
        ],
      });
    };
    final events = <double>[];
    final result = await engine.recognizeImage(
      image,
      options: const OcrOptions(
        language: OcrLanguage.cyrillic,
        doAngle: true,
        numThread: 4,
      ),
      onProgress: (fraction, stage) => events.add(fraction),
    );
    expect(result.width, 1200);
    expect(result.height, 800);
    expect(result.durationMs, 420);
    expect(result.blocks, hasLength(1));
    expect(result.blocks.single.text, 'ИНН 7707083893');
    expect(result.blocks.single.left, 10);
    expect(result.blocks.single.top, 20);
    expect(result.blocks.single.right, 210);
    expect(result.blocks.single.bottom, 50);
    expect(result.blocks.single.score, closeTo(0.93, 1e-9));
    expect(result.blocks.single.polygon, hasLength(4));
    expect(events, isNotEmpty);
    expect(calls.map((c) => c.method), containsAll(<String>['recognize']));
  });

  test(
    'recognize: пользовательская модель передаёт customModel/customKeys',
    () async {
      final image = await sampleImage('custom.png');
      handlers['recognize'] = (call) async {
        final args = (call.arguments as Map).cast<String, Object?>();
        expect(args['language'], 'custom');
        expect(args['customModel'], '/data/custom_rec.onnx');
        expect(args['customKeys'], '/data/custom_keys.txt');
        return jsonEncode(<String, Object?>{
          'code': 100,
          'width': 100,
          'height': 50,
          'durationMs': 10,
          'blocks': <Map<String, Object?>>[
            <String, Object?>{
              'text': 'Custom 123',
              'score': 0.9,
              'box': <List<double>>[
                <double>[1, 1],
                <double>[20, 1],
                <double>[20, 10],
                <double>[1, 10],
              ],
            },
          ],
        });
      };
      final result = await engine.recognizeImage(
        image,
        options: const OcrOptions(
          language: OcrLanguage.custom,
          customModelPath: '/data/custom_rec.onnx',
          customKeysPath: '/data/custom_keys.txt',
        ),
      );
      expect(result.blocks.single.text, 'Custom 123');

      await expectLater(
        engine.recognizeImage(
          image,
          options: const OcrOptions(language: OcrLanguage.custom),
        ),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('пользовательской OCR-модели'),
          ),
        ),
      );
    },
  );

  test(
    'recognize: english-профиль, пустой результат (101) и min maxSideLen',
    () async {
      final image = await sampleImage('scan.jpg');
      handlers['recognize'] = (call) async {
        final args = (call.arguments as Map).cast<String, Object?>();
        expect(args['language'], 'english');
        expect(args.containsKey('numThread'), isFalse);
        expect(args['doAngle'], isFalse);
        return jsonEncode(<String, Object?>{
          'code': 101,
          'width': 640,
          'height': 640,
          'durationMs': 5,
          'blocks': <Object?>[],
        });
      };
      final empty = await engine.recognizeImage(
        image,
        options: const OcrOptions(language: OcrLanguage.english),
      );
      expect(empty.blocks, isEmpty);
      expect(empty.width, 640);

      await expectLater(
        engine.recognizeImage(
          image,
          options: const OcrOptions(maxSideLen: 100),
        ),
        throwsA(isA<EngineException>()),
      );
      await expectLater(
        engine.recognizeImage(image, options: const OcrOptions(numThread: 20)),
        throwsA(isA<EngineException>()),
      );
    },
  );

  test('recognize: валидация файла, формата и ошибок движка', () async {
    await expectLater(
      engine.recognizeImage(File('${sandbox.path}/missing.png')),
      throwsA(isA<EngineException>()),
    );
    final empty = await sampleImage('empty.png', content: '');
    await expectLater(
      engine.recognizeImage(empty),
      throwsA(isA<EngineException>()),
    );
    final txt = await sampleImage('note.txt');
    await expectLater(
      engine.recognizeImage(txt),
      throwsA(isA<EngineException>()),
    );
    final image = await sampleImage('err.png', content: 'x');

    handlers['recognize'] = (_) async => 'not json';
    await expectLater(
      engine.recognizeImage(image),
      throwsA(isA<EngineException>()),
    );

    handlers['recognize'] = (_) async => jsonEncode(<String, Object?>{
      'code': 200,
      'width': 0,
      'height': 0,
      'durationMs': 0,
      'blocks': <Object?>[],
    });
    await expectLater(
      engine.recognizeImage(image),
      throwsA(isA<EngineException>()),
    );

    handlers['recognize'] = (_) async => throw PlatformException(
      code: 'MODELS_MISSING',
      message: 'Модели не найдены',
    );
    await expectLater(
      engine.recognizeImage(image),
      throwsA(
        isA<EngineException>().having(
          (error) => error.message,
          'message',
          'Модели не найдены',
        ),
      ),
    );
  });

  test(
    'recognize: отмена отправляет cancel и превращается в CancelledException',
    () async {
      final image = await sampleImage('cancel.png');
      final completer = Completer<Object?>();
      final started = Completer<void>();
      final token = CancellationToken();
      handlers['recognize'] = (call) {
        final args = (call.arguments as Map).cast<String, Object?>();
        handlers['cancel'] = (cancelCall) async {
          final cancelArgs = (cancelCall.arguments as Map)
              .cast<String, Object?>();
          expect(cancelArgs['token'], args['token']);
          completer.completeError(
            PlatformException(code: 'CANCELLED', message: 'Отменено'),
          );
          return null;
        };
        if (!started.isCompleted) started.complete();
        return completer.future;
      };
      final future = engine.recognizeImage(image, cancel: token);
      await started.future;
      token.cancel('Тестовая отмена');
      await expectLater(future, throwsA(isA<CancelledException>()));
      expect(calls.map((call) => call.method), contains('cancel'));
    },
  );

  test('recognize: PlatformException CANCELLED без токена', () async {
    final image = await sampleImage('cancelled.png');
    handlers['recognize'] = (_) async =>
        throw PlatformException(code: 'CANCELLED', message: 'Отменено нативно');
    await expectLater(
      engine.recognizeImage(image),
      throwsA(isA<CancelledException>()),
    );
  });

  test('execute: пишет .ocr.txt в outputDir и валидирует операцию', () async {
    final image = await sampleImage('doc.png');
    handlers['recognize'] = (_) async => jsonEncode(<String, Object?>{
      'code': 100,
      'width': 100,
      'height': 50,
      'durationMs': 7,
      'blocks': <Map<String, Object?>>[
        <String, Object?>{
          'text': 'Hello',
          'score': 0.9,
          'box': <List<double>>[
            <double>[0, 0],
            <double>[10, 0],
            <double>[10, 10],
            <double>[0, 10],
          ],
        },
      ],
    });
    final outDir = Directory('${sandbox.path}${Platform.pathSeparator}out');
    final result = await engine.execute(
      EngineRequest(
        operation: 'ocr',
        inputs: <String>[image.path],
        outputDir: outDir.path,
      ),
      cancel: CancellationToken(),
    );
    expect(result.exitCode, 0);
    expect(result.outputs, hasLength(1));
    expect(result.outputs.single, endsWith('doc.ocr.txt'));
    expect(File(result.outputs.single).readAsStringSync(), 'Hello');
    expect(result.metrics['blocks'], 1);

    await expectLater(
      engine.execute(
        const EngineRequest(operation: 'convert'),
        cancel: CancellationToken(),
      ),
      throwsA(isA<EngineException>()),
    );
    await expectLater(
      engine.execute(
        const EngineRequest(operation: 'ocr'),
        cancel: CancellationToken(),
      ),
      throwsA(isA<EngineException>()),
    );
  });
}
