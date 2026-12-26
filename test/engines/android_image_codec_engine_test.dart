import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/engines/base_engine.dart';
import 'package:omniforge/engines/image/android_image_codec_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/image_tools');
  late AndroidImageCodecEngine engine;
  late List<MethodCall> calls;
  late Future<Object?> Function(MethodCall call) handler;

  setUp(() {
    calls = <MethodCall>[];
    handler = (call) async => null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return handler(call);
        });
    engine = AndroidImageCodecEngine(channel: channel, isAndroidOverride: true);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('probe получает версию через ping', () async {
    handler = (call) async {
      if (call.method == 'ping') {
        return <String, Object?>{'version': 'Android Test'};
      }
      return null;
    };
    final health = await engine.probe();
    expect(health.available, isTrue);
    expect(health.version, 'Android Test');
    expect(engine.isInstalled, isTrue);
    expect(await engine.probe(), isA<EngineHealth>());
  });

  test('identify разбирает Map и метаданные EXIF', () async {
    handler = (call) async => <String, Object?>{
      'format': 'JPEG',
      'width': 4032,
      'height': 3024,
      'depth': 8,
      'colorspace': 'sRGB',
      'resolutionX': 72.0,
      'resolutionY': 72.0,
      'resolutionUnit': 'dpi',
      'metadata': <String, Object?>{
        'exif:Artist': 'Иван',
        'exif:GPSLatitude': '55/1,45/1,0/1',
      },
    };
    final info = await engine.identify(File('photo.jpg'));
    expect(info.format, 'JPEG');
    expect(info.width, 4032);
    expect(info.height, 3024);
    expect(info.depth, 8);
    expect(info.resolutionUnit, 'dpi');
    expect(info.metadata['exif:Artist'], 'Иван');
    expect(info.hasGps, isTrue);
    final args = calls.single.arguments as Map;
    expect(args['path'], 'photo.jpg');
  });

  test(
    'convert/resize/crop/rotate/strip передают параметры и возвращают target',
    () async {
      handler = (call) async => (call.arguments as Map)['target'];
      final source = File('in.png');
      final converted = await engine.convert(
        source,
        File('out.jpg'),
        maxWidth: 1024,
        quality: 88,
        stripMetadata: true,
        grayscale: true,
      );
      expect(converted.path, 'out.jpg');
      final resized = await engine.resize(
        source,
        File('r.png'),
        width: 800,
        height: 600,
        mode: 'pad',
        percent: 50,
        allowEnlarge: true,
      );
      expect(resized.path, 'r.png');
      final cropped = await engine.crop(
        source,
        File('c.png'),
        width: 10,
        height: 20,
        x: 1,
        y: 2,
      );
      expect(cropped.path, 'c.png');
      final rotated = await engine.rotate(
        source,
        File('rot.png'),
        degrees: 270,
      );
      expect(rotated.path, 'rot.png');
      final stripped = await engine.stripMetadata(source, File('clean.png'));
      expect(stripped.path, 'clean.png');

      final convertArgs = calls[0].arguments as Map;
      expect(calls[0].method, 'convert');
      expect(convertArgs['maxWidth'], 1024);
      expect(convertArgs['quality'], 88);
      expect(convertArgs['strip'], isTrue);
      expect(convertArgs['grayscale'], isTrue);
      expect(convertArgs['token'], isNotNull);

      final resizeArgs = calls[1].arguments as Map;
      expect(resizeArgs['mode'], 'pad');
      expect(resizeArgs['percent'], 50);
      expect(resizeArgs['allowEnlarge'], isTrue);

      final cropArgs = calls[2].arguments as Map;
      expect(cropArgs['width'], 10);
      expect(cropArgs['height'], 20);
      expect(cropArgs['x'], 1);
      expect(cropArgs['y'], 2);

      expect((calls[3].arguments as Map)['degrees'], 270);
      expect(calls[4].method, 'stripMetadata');
    },
  );

  test(
    'compressToSize возвращает CompressResult и сообщает прогресс',
    () async {
      handler = (call) async => <String, Object?>{
        'originalBytes': 900000,
        'outputBytes': 150000,
        'quality': 64,
        'width': 1200,
        'height': 900,
        'attempts': 3,
      };
      final progress = <double>[];
      final result = await engine.compressToSize(
        File('big.jpg'),
        File('small.jpg'),
        maxBytes: 150000,
        format: 'jpeg',
        onProgress: (fraction, stage) => progress.add(fraction),
      );
      expect(result.outputBytes, 150000);
      expect(result.originalBytes, 900000);
      expect(result.quality, 64);
      expect(result.width, 1200);
      expect(result.height, 900);
      expect(result.attempts, 3);
      expect(progress, isNotEmpty);
      final args = calls.single.arguments as Map;
      expect(calls.single.method, 'compressToSize');
      expect(args['format'], 'jpg');
      expect(args['maxBytes'], 150000);
    },
  );

  test('stitch и contactSheet передают списки входов', () async {
    handler = (call) async => (call.arguments as Map)['target'];
    await engine.stitch(
      <File>[File('a.png'), File('b.png')],
      File('out.png'),
      horizontal: true,
    );
    await engine.contactSheet(
      <File>[File('a.png'), File('b.png')],
      File('sheet.png'),
      columns: 3,
      tileSize: 180,
    );
    final stitchArgs = calls[0].arguments as Map;
    expect(stitchArgs['inputs'], <String>['a.png', 'b.png']);
    expect(stitchArgs['horizontal'], isTrue);
    final sheetArgs = calls[1].arguments as Map;
    expect(sheetArgs['columns'], 3);
    expect(sheetArgs['tileSize'], 180);
  });

  test(
    'ошибки платформы и отмена преобразуются в доменные исключения',
    () async {
      handler = (call) async {
        throw PlatformException(
          code: 'PROCESSING_ERROR',
          message: 'Нет памяти',
        );
      };
      await expectLater(
        engine.convert(File('in.jpg'), File('out.jpg')),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('Нет памяти'),
          ),
        ),
      );

      handler = (call) async {
        throw PlatformException(code: 'CANCELLED', message: 'стоп');
      };
      final token = CancellationToken();
      await expectLater(
        engine.convert(File('in.jpg'), File('out.jpg'), cancel: token),
        throwsA(isA<CancelledException>()),
      );
    },
  );

  test('отмена во время вызова отправляет cancel с токеном', () async {
    final completer = Completer<Object?>();
    final cancelledTokens = <String>[];
    handler = (call) {
      if (call.method == 'cancel') {
        cancelledTokens.add('${(call.arguments as Map)['token']}');
        return Future<Object?>.value(null);
      }
      if (call.method == 'convert') {
        return completer.future;
      }
      return Future<Object?>.value(null);
    };
    final token = CancellationToken();
    final future = engine.convert(
      File('in.jpg'),
      File('out.jpg'),
      cancel: token,
    );
    await Future<void>.delayed(Duration.zero);
    expect(calls.any((call) => call.method == 'convert'), isTrue);
    token.cancel('Отмена');
    await Future<void>.delayed(Duration.zero);
    expect(cancelledTokens, hasLength(1));
    completer.completeError(
      PlatformException(code: 'CANCELLED', message: 'Отмена'),
    );
    await expectLater(future, throwsA(isA<CancelledException>()));
  });

  test('вне Android движок недоступен и отклоняет вызовы', () async {
    final desktopEngine = AndroidImageCodecEngine(
      channel: channel,
      isAndroidOverride: false,
    );
    expect(desktopEngine.isInstalled, isFalse);
    final health = await desktopEngine.probe();
    expect(health.available, isFalse);
    await expectLater(
      desktopEngine.convert(File('in.jpg'), File('out.jpg')),
      throwsA(isA<EngineException>()),
    );
  });
}
