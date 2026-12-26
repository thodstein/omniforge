import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:omniforge/platform/windows_quick_capture.dart';

const MethodChannel _channel = MethodChannel(WindowsQuickCapture.channelName);

/// Собирает 24-битный BMP (bottom-up, BGR, строки выровнены до 4 байт) из
/// top-down пикселей BGR — тот же формат, что отдаёт нативный слой.
Uint8List _buildBmp24(int width, int height, List<int> pixelsBgrTopDown) {
  const pixelOffset = 54;
  final rowStride = ((width * 3 + 3) ~/ 4) * 4;
  final pixelBytes = rowStride * height;
  final fileSize = pixelOffset + pixelBytes;
  final bytes = Uint8List(fileSize);

  void writeLe16(int offset, int value) {
    bytes[offset] = value & 0xFF;
    bytes[offset + 1] = (value >> 8) & 0xFF;
  }

  void writeLe32(int offset, int value) {
    bytes[offset] = value & 0xFF;
    bytes[offset + 1] = (value >> 8) & 0xFF;
    bytes[offset + 2] = (value >> 16) & 0xFF;
    bytes[offset + 3] = (value >> 24) & 0xFF;
  }

  bytes[0] = 0x42; // 'B'
  bytes[1] = 0x4D; // 'M'
  writeLe32(2, fileSize);
  writeLe16(6, 0);
  writeLe16(8, 0);
  writeLe32(10, pixelOffset);
  writeLe32(14, 40);
  writeLe32(18, width);
  writeLe32(22, height);
  writeLe16(26, 1);
  writeLe16(28, 24);
  writeLe32(30, 0); // BI_RGB
  writeLe32(34, pixelBytes);
  writeLe32(38, 0);
  writeLe32(42, 0);
  writeLe32(46, 0);
  writeLe32(50, 0);

  for (var row = 0; row < height; row++) {
    final sourceRow = height - 1 - row;
    final destinationOffset = pixelOffset + row * rowStride;
    for (var x = 0; x < width; x++) {
      final source = (sourceRow * width + x) * 3;
      final destination = destinationOffset + x * 3;
      bytes[destination] = pixelsBgrTopDown[source];
      bytes[destination + 1] = pixelsBgrTopDown[source + 1];
      bytes[destination + 2] = pixelsBgrTopDown[source + 2];
    }
  }
  return bytes;
}

/// 2x2 BMP: верхний ряд — красный/зелёный, нижний — синий/белый.
Uint8List _sampleBmp() {
  return _buildBmp24(2, 2, <int>[
    0, 0, 255, // красный (BGR)
    0, 255, 0, // зелёный
    255, 0, 0, // синий
    255, 255, 255, // белый
  ]);
}

Future<void> _sendHotkey(Object? arguments) async {
  final call = MethodCall('onHotkey', arguments);
  final data = const StandardMethodCodec().encodeMethodCall(call);
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
        WindowsQuickCapture.channelName,
        data,
        (ByteData? _) {},
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('QuickCaptureHotkey', () {
    test('parse разбирает комбинации без учёта регистра', () {
      final ctrlShiftO = QuickCaptureHotkey.parse('Ctrl+Shift+O');
      expect(
        ctrlShiftO.modifiers,
        QuickCaptureHotkey.modControl | QuickCaptureHotkey.modShift,
      );
      expect(ctrlShiftO.virtualKey, 0x4F);
      expect(ctrlShiftO.displayLabel, 'Ctrl+Shift+O');
      expect(ctrlShiftO.toString(), 'Ctrl+Shift+O');
      expect(ctrlShiftO.toMap(), <String, int>{
        'modifiers': 6,
        'virtualKey': 79,
      });

      final winShiftS = QuickCaptureHotkey.parse('win+shift+s');
      expect(
        winShiftS.modifiers,
        QuickCaptureHotkey.modWin | QuickCaptureHotkey.modShift,
      );
      expect(winShiftS.virtualKey, 0x53);
      expect(winShiftS.displayLabel, 'Win+Shift+S');

      final altPrintScreen = QuickCaptureHotkey.parse('ALT+printscreen');
      expect(altPrintScreen.modifiers, QuickCaptureHotkey.modAlt);
      expect(altPrintScreen.virtualKey, 0x2C);
      expect(altPrintScreen.displayLabel, 'Alt+PrintScreen');

      final controlInsert = QuickCaptureHotkey.parse('control+Insert');
      expect(controlInsert.modifiers, QuickCaptureHotkey.modControl);
      expect(controlInsert.virtualKey, 0x2D);
      expect(controlInsert.displayLabel, 'Ctrl+Insert');

      final ctrlF11 = QuickCaptureHotkey.parse(' Ctrl + f11 ');
      expect(ctrlF11.modifiers, QuickCaptureHotkey.modControl);
      expect(ctrlF11.virtualKey, 0x7A);
      expect(ctrlF11.displayLabel, 'Ctrl+F11');

      final shiftDigit = QuickCaptureHotkey.parse('shift+0');
      expect(shiftDigit.virtualKey, 0x30);
      expect(shiftDigit.displayLabel, 'Shift+0');

      final allModifiers = QuickCaptureHotkey.parse('Ctrl+Alt+Shift+Win+A');
      expect(
        allModifiers.modifiers,
        QuickCaptureHotkey.modControl |
            QuickCaptureHotkey.modAlt |
            QuickCaptureHotkey.modShift |
            QuickCaptureHotkey.modWin,
      );
      expect(allModifiers.displayLabel, 'Win+Ctrl+Alt+Shift+A');
    });

    test('parse отклоняет некорректные комбинации', () {
      final invalid = <String>[
        '',
        '   ',
        'Ctrl+',
        '+A',
        'Ctrl+Shift',
        'Ctrl+F12',
        'F12',
        'Ctrl+Unknown',
        'Ctrl+A+B',
        'A',
        'Ctrl+Ctrl+A',
        'Ctrl+PrintScreen+Insert',
        'Win+J+1',
        'Ctrl+1+2',
      ];
      for (final description in invalid) {
        expect(
          () => QuickCaptureHotkey.parse(description),
          throwsFormatException,
          reason: 'Ожидалась ошибка для «$description»',
        );
      }
      expect(
        () => QuickCaptureHotkey.parse('Ctrl+F12'),
        throwsA(
          isA<FormatException>().having(
            (FormatException error) => error.message,
            'message',
            contains('F12'),
          ),
        ),
      );
      expect(
        () => QuickCaptureHotkey.parse('A'),
        throwsA(
          isA<FormatException>().having(
            (FormatException error) => error.message,
            'message',
            contains('модификатор'),
          ),
        ),
      );
    });

    test('конструктор валидирует модификаторы и виртуальный код', () {
      expect(
        () => QuickCaptureHotkey(modifiers: 0, virtualKey: 0),
        throwsArgumentError,
      );
      expect(
        () => QuickCaptureHotkey(modifiers: 0, virtualKey: 256),
        throwsArgumentError,
      );
      expect(
        () => QuickCaptureHotkey(modifiers: 0, virtualKey: 0x7B),
        throwsArgumentError,
      );
      expect(
        () => QuickCaptureHotkey(modifiers: -1, virtualKey: 0x41),
        throwsArgumentError,
      );
      expect(
        () => QuickCaptureHotkey(modifiers: 0x10, virtualKey: 0x41),
        throwsArgumentError,
      );
      expect(
        () => QuickCaptureHotkey(modifiers: 0x100, virtualKey: 0x41),
        throwsArgumentError,
      );

      final withNoRepeat = QuickCaptureHotkey(
        modifiers: QuickCaptureHotkey.modAlt | QuickCaptureHotkey.modNoRepeat,
        virtualKey: 0x2D,
      );
      expect(withNoRepeat.displayLabel, 'Alt+Insert');

      final unknownKey = QuickCaptureHotkey(
        modifiers: QuickCaptureHotkey.modControl,
        virtualKey: 0x1B,
      );
      expect(unknownKey.displayLabel, 'Ctrl+VK_0x1B');
    });

    test('равенство и hashCode учитывают модификаторы и клавишу', () {
      final first = QuickCaptureHotkey.parse('Ctrl+Shift+O');
      final second = QuickCaptureHotkey(
        modifiers: QuickCaptureHotkey.modControl | QuickCaptureHotkey.modShift,
        virtualKey: 0x4F,
      );
      final other = QuickCaptureHotkey.parse('Ctrl+Shift+P');
      expect(first, second);
      expect(first.hashCode, second.hashCode);
      expect(first, isNot(other));
    });
  });

  group('QuickCapturedImage', () {
    test('isEmpty и toPng декодируют 24-битный BMP', () {
      final bmp = _sampleBmp();
      final captured = QuickCapturedImage(width: 2, height: 2, bytes: bmp);
      expect(captured.isNotEmpty, isTrue);
      expect(captured.isEmpty, isFalse);

      final png = captured.toPng();
      expect(png.sublist(0, 4), <int>[0x89, 0x50, 0x4E, 0x47]);
      final decoded = image.decodePng(png);
      expect(decoded, isNotNull);
      expect(decoded!.width, 2);
      expect(decoded.height, 2);
      expect(decoded.getPixel(0, 0).r, 255);
      expect(decoded.getPixel(0, 0).g, 0);
      expect(decoded.getPixel(1, 0).g, 255);
      expect(decoded.getPixel(0, 1).b, 255);
      expect(decoded.getPixel(1, 1).r, 255);
      expect(decoded.getPixel(1, 1).g, 255);
      expect(decoded.getPixel(1, 1).b, 255);

      expect(
        QuickCapturedImage(width: 0, height: 0, bytes: Uint8List(0)).isEmpty,
        isTrue,
      );
      expect(
        QuickCapturedImage(width: 2, height: 2, bytes: Uint8List(0)).isEmpty,
        isTrue,
      );
    });

    test('toPng бросает FormatException на повреждённом BMP', () {
      final broken = QuickCapturedImage(
        width: 2,
        height: 2,
        bytes: Uint8List.fromList(<int>[1, 2, 3, 4]),
      );
      expect(broken.toPng, throwsFormatException);
    });
  });

  group('WindowsQuickCapture', () {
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
        return <String, Object?>{'available': true, 'platform': 'windows'};
      };
      final capture = WindowsQuickCapture(isWindowsOverride: true);
      addTearDown(capture.dispose);

      final result = await capture.ping();
      expect(result.available, isTrue);
      expect(result.platform, 'windows');
      expect(await capture.pingAvailable(), isTrue);
      expect(calls.map((MethodCall call) => call.method), <String>[
        'ping',
        'ping',
      ]);
    });

    test('ping без нативного обработчика возвращает available=false', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, null);
      final capture = WindowsQuickCapture(isWindowsOverride: true);
      addTearDown(capture.dispose);

      final result = await capture.ping();
      expect(result.available, isFalse);
      expect(await capture.pingAvailable(), isFalse);
    });

    test(
      'ping оборачивает PlatformException в QuickCaptureException',
      () async {
        responder = (MethodCall call) async {
          throw PlatformException(
            code: 'PING_ERROR',
            message: 'Сбой проверки канала.',
          );
        };
        final capture = WindowsQuickCapture(isWindowsOverride: true);
        addTearDown(capture.dispose);

        await expectLater(
          capture.ping(),
          throwsA(
            isA<QuickCaptureException>()
                .having(
                  (QuickCaptureException e) => e.code,
                  'code',
                  'PING_ERROR',
                )
                .having(
                  (QuickCaptureException e) => e.message,
                  'message',
                  'Сбой проверки канала.',
                ),
          ),
        );
        expect(await capture.pingAvailable(), isFalse);
      },
    );

    test('configureHotkeys передаёт обе клавиши и читает результат', () async {
      responder = (MethodCall call) async {
        expect(call.method, 'configureHotkeys');
        expect(call.arguments, <String, Object?>{
          'screenOcr': <String, int>{'modifiers': 6, 'virtualKey': 0x4F},
          'clipboardOcr': <String, int>{'modifiers': 12, 'virtualKey': 0x53},
        });
        return <String, Object?>{
          'ok': true,
          'registered': <String>['screenOcr', 'clipboardOcr'],
        };
      };
      final capture = WindowsQuickCapture(isWindowsOverride: true);
      addTearDown(capture.dispose);

      final result = await capture.configureHotkeys(
        screenOcr: QuickCaptureHotkey.parse('Ctrl+Shift+O'),
        clipboardOcr: QuickCaptureHotkey.parse('Win+Shift+S'),
      );
      expect(result.ok, isTrue);
      expect(result.error, isNull);
      expect(result.failed, isNull);
      expect(result.registered, <String>['screenOcr', 'clipboardOcr']);
    });

    test('configureHotkeys передаёт только заданную клавишу', () async {
      responder = (MethodCall call) async {
        expect(call.arguments, <String, Object?>{
          'screenOcr': <String, int>{'modifiers': 2, 'virtualKey': 0x41},
        });
        return <String, Object?>{
          'ok': true,
          'registered': <String>['screenOcr'],
        };
      };
      final capture = WindowsQuickCapture(isWindowsOverride: true);
      addTearDown(capture.dispose);

      final result = await capture.configureHotkeys(
        screenOcr: QuickCaptureHotkey.parse('Ctrl+A'),
      );
      expect(result.ok, isTrue);
      expect(result.registered, <String>['screenOcr']);

      responder = (MethodCall call) async {
        expect(call.arguments, <String, Object?>{});
        return <String, Object?>{'ok': true, 'registered': <String>[]};
      };
      final cleared = await capture.configureHotkeys();
      expect(cleared.ok, isTrue);
      expect(cleared.registered, isEmpty);
    });

    test('configureHotkeys возвращает конфликт без исключения', () async {
      responder = (MethodCall call) async {
        return <String, Object?>{
          'ok': false,
          'error': 1409,
          'failed': 'clipboardOcr',
        };
      };
      final capture = WindowsQuickCapture(isWindowsOverride: true);
      addTearDown(capture.dispose);

      final result = await capture.configureHotkeys(
        screenOcr: QuickCaptureHotkey.parse('Ctrl+Shift+O'),
        clipboardOcr: QuickCaptureHotkey.parse('Win+Shift+S'),
      );
      expect(result.ok, isFalse);
      expect(result.error, 1409);
      expect(result.failed, 'clipboardOcr');
      expect(result.registered, isEmpty);
    });

    test('configureHotkeys оборачивает PlatformException', () async {
      responder = (MethodCall call) async {
        throw PlatformException(
          code: 'INVALID_ARGUMENT',
          message: 'Ожидается объект с настройками горячих клавиш.',
        );
      };
      final capture = WindowsQuickCapture(isWindowsOverride: true);
      addTearDown(capture.dispose);

      await expectLater(
        capture.configureHotkeys(
          screenOcr: QuickCaptureHotkey.parse('Ctrl+Shift+O'),
        ),
        throwsA(
          isA<QuickCaptureException>()
              .having(
                (QuickCaptureException e) => e.code,
                'code',
                'INVALID_ARGUMENT',
              )
              .having(
                (QuickCaptureException e) => e.message,
                'message',
                'Ожидается объект с настройками горячих клавиш.',
              ),
        ),
      );
    });

    test('clearHotkeys вызывает метод канала', () async {
      responder = (MethodCall call) async {
        expect(call.method, 'clearHotkeys');
        return true;
      };
      final capture = WindowsQuickCapture(isWindowsOverride: true);
      addTearDown(capture.dispose);

      await capture.clearHotkeys();
      expect(calls.single.method, 'clearHotkeys');
    });

    test('captureRegion возвращает изображение и декодирует BMP', () async {
      final bmp = _sampleBmp();
      responder = (MethodCall call) async {
        expect(call.method, 'startRegionCapture');
        return <String, Object?>{
          'cancelled': false,
          'width': 2,
          'height': 2,
          'bytes': bmp,
        };
      };
      final capture = WindowsQuickCapture(isWindowsOverride: true);
      addTearDown(capture.dispose);

      final result = await capture.captureRegion();
      expect(result, isNotNull);
      expect(result!.width, 2);
      expect(result.height, 2);
      expect(result.bytes, bmp);
      final decoded = image.decodeBmp(result.bytes);
      expect(decoded, isNotNull);
      expect(decoded!.width, 2);
      expect(decoded.getPixel(0, 0).r, 255);
      expect(result.toPng().sublist(0, 4), <int>[0x89, 0x50, 0x4E, 0x47]);
    });

    test('captureRegion принимает bytes как List<int>', () async {
      final bmp = _sampleBmp();
      responder = (MethodCall call) async {
        return <String, Object?>{
          'cancelled': false,
          'width': 2,
          'height': 2,
          'bytes': bmp.toList(),
        };
      };
      final capture = WindowsQuickCapture(isWindowsOverride: true);
      addTearDown(capture.dispose);

      final result = await capture.captureRegion();
      expect(result, isNotNull);
      expect(result!.bytes, bmp);
    });

    test('captureRegion возвращает null при отмене', () async {
      responder = (MethodCall call) async {
        return <String, Object?>{
          'cancelled': true,
          'width': 0,
          'height': 0,
          'bytes': Uint8List(0),
        };
      };
      final capture = WindowsQuickCapture(isWindowsOverride: true);
      addTearDown(capture.dispose);

      expect(await capture.captureRegion(), isNull);
    });

    test('captureRegion сохраняет код BUSY и русское сообщение', () async {
      responder = (MethodCall call) async {
        throw PlatformException(
          code: 'BUSY',
          message: 'Захват области уже выполняется.',
        );
      };
      final capture = WindowsQuickCapture(isWindowsOverride: true);
      addTearDown(capture.dispose);

      await expectLater(
        capture.captureRegion(),
        throwsA(
          isA<QuickCaptureException>()
              .having((QuickCaptureException e) => e.code, 'code', 'BUSY')
              .having(
                (QuickCaptureException e) => e.message,
                'message',
                'Захват области уже выполняется.',
              ),
        ),
      );
    });

    test('captureRegion оборачивает CAPTURE_ERROR', () async {
      responder = (MethodCall call) async {
        throw PlatformException(
          code: 'CAPTURE_ERROR',
          message: 'Не удалось захватить экран: BitBlt завершился с ошибкой.',
        );
      };
      final capture = WindowsQuickCapture(isWindowsOverride: true);
      addTearDown(capture.dispose);

      await expectLater(
        capture.captureRegion(),
        throwsA(
          isA<QuickCaptureException>()
              .having(
                (QuickCaptureException e) => e.code,
                'code',
                'CAPTURE_ERROR',
              )
              .having(
                (QuickCaptureException e) => e.message,
                'message',
                'Не удалось захватить экран: BitBlt завершился с ошибкой.',
              ),
        ),
      );
    });

    test('captureRegion отклоняет пустой успешный ответ', () async {
      responder = (MethodCall call) async {
        return <String, Object?>{
          'cancelled': false,
          'width': 0,
          'height': 0,
          'bytes': Uint8List(0),
        };
      };
      final capture = WindowsQuickCapture(isWindowsOverride: true);
      addTearDown(capture.dispose);

      await expectLater(
        capture.captureRegion(),
        throwsA(
          isA<QuickCaptureException>().having(
            (QuickCaptureException e) => e.code,
            'code',
            'CAPTURE_ERROR',
          ),
        ),
      );
    });

    test('readClipboardImage читает изображение и пустой буфер', () async {
      final bmp = _sampleBmp();
      var hasImage = true;
      responder = (MethodCall call) async {
        expect(call.method, 'readClipboardImage');
        if (hasImage) {
          return <String, Object?>{'width': 2, 'height': 2, 'bytes': bmp};
        }
        return <String, Object?>{
          'width': 0,
          'height': 0,
          'bytes': Uint8List(0),
        };
      };
      final capture = WindowsQuickCapture(isWindowsOverride: true);
      addTearDown(capture.dispose);

      final imageResult = await capture.readClipboardImage();
      expect(imageResult, isNotNull);
      expect(imageResult!.width, 2);
      expect(imageResult.height, 2);
      expect(imageResult.bytes, bmp);
      expect(image.decodeBmp(imageResult.bytes), isNotNull);

      hasImage = false;
      expect(await capture.readClipboardImage(), isNull);
    });

    test(
      'readClipboardImage оборачивает ошибки формата и повреждения',
      () async {
        final capture = WindowsQuickCapture(isWindowsOverride: true);
        addTearDown(capture.dispose);

        responder = (MethodCall call) async {
          throw PlatformException(
            code: 'UNSUPPORTED_CLIPBOARD_IMAGE',
            message: 'Формат изображения в буфере обмена не поддерживается: сжатие DIB 4.',
          );
        };
        await expectLater(
          capture.readClipboardImage(),
          throwsA(
            isA<QuickCaptureException>()
                .having(
                  (QuickCaptureException e) => e.code,
                  'code',
                  'UNSUPPORTED_CLIPBOARD_IMAGE',
                )
                .having(
                  (QuickCaptureException e) => e.message,
                  'message',
                  contains('не поддерживается'),
                ),
          ),
        );

        responder = (MethodCall call) async {
          return <String, Object?>{
            'width': 2,
            'height': 2,
            'bytes': Uint8List(0),
          };
        };
        await expectLater(
          capture.readClipboardImage(),
          throwsA(
            isA<QuickCaptureException>().having(
              (QuickCaptureException e) => e.code,
              'code',
              'CLIPBOARD_ERROR',
            ),
          ),
        );
      },
    );

    test(
      'readClipboardFiles возвращает UTF-8 пути и фильтрует пустые',
      () async {
        responder = (MethodCall call) async {
          expect(call.method, 'readClipboardFiles');
          return <Object?>['C:\\Users\\тест\\доклад.pdf', '', 42, 'D:\\b.txt'];
        };
        final capture = WindowsQuickCapture(isWindowsOverride: true);
        addTearDown(capture.dispose);

        expect(await capture.readClipboardFiles(), <String>[
          'C:\\Users\\тест\\доклад.pdf',
          'D:\\b.txt',
        ]);

        responder = (MethodCall call) async => <Object?>[];
        expect(await capture.readClipboardFiles(), isEmpty);
      },
    );

    test('readClipboardText возвращает текст или null', () async {
      responder = (MethodCall call) async {
        expect(call.method, 'readClipboardText');
        return 'Привет, мир!';
      };
      final capture = WindowsQuickCapture(isWindowsOverride: true);
      addTearDown(capture.dispose);

      expect(await capture.readClipboardText(), 'Привет, мир!');

      responder = (MethodCall call) async => '';
      expect(await capture.readClipboardText(), isNull);

      responder = (MethodCall call) async => null;
      expect(await capture.readClipboardText(), isNull);
    });

    test('clipboardFormats читает флаги наличия форматов', () async {
      responder = (MethodCall call) async {
        expect(call.method, 'clipboardFormats');
        return <String, Object?>{'image': true, 'files': false, 'text': true};
      };
      final capture = WindowsQuickCapture(isWindowsOverride: true);
      addTearDown(capture.dispose);

      final formats = await capture.clipboardFormats();
      expect(formats.image, isTrue);
      expect(formats.files, isFalse);
      expect(formats.text, isTrue);
      expect(formats.isNotEmpty, isTrue);

      responder = (MethodCall call) async => <String, Object?>{
        'image': false,
        'files': false,
        'text': false,
      };
      final none = await capture.clipboardFormats();
      expect(none.isEmpty, isTrue);
    });

    test('hotkeys транслирует onHotkey и закрывается в dispose', () async {
      final capture = WindowsQuickCapture(isWindowsOverride: true);
      final events = <String>[];
      final done = Completer<void>();
      final subscription = capture.hotkeys.listen(
        events.add,
        onDone: done.complete,
      );

      await _sendHotkey(<String, Object?>{'id': 'screenOcr'});
      await _sendHotkey(<String, Object?>{'id': 'clipboardOcr'});
      await _sendHotkey(<String, Object?>{'id': 'unknown'});
      await _sendHotkey(<String, Object?>{'id': 42});
      await _sendHotkey('не map');
      await _sendHotkey(null);
      expect(events, <String>['screenOcr', 'clipboardOcr']);

      await capture.dispose();
      await done.future;
      await subscription.cancel();

      // После dispose события платформы игнорируются.
      await _sendHotkey(<String, Object?>{'id': 'screenOcr'});
      expect(events, <String>['screenOcr', 'clipboardOcr']);
    });

    test('неизвестный метод платформы не попадает в поток', () async {
      final capture = WindowsQuickCapture(isWindowsOverride: true);
      addTearDown(capture.dispose);
      final events = <String>[];
      final subscription = capture.hotkeys.listen(events.add);

      final call = const MethodCall('onHotkeyOther', <String, Object?>{
        'id': 'screenOcr',
      });
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            WindowsQuickCapture.channelName,
            const StandardMethodCodec().encodeMethodCall(call),
            (ByteData? _) {},
          );
      await Future<void>.delayed(Duration.zero);
      expect(events, isEmpty);
      await subscription.cancel();
    });

    test('на не-Windows методы не обращаются к каналу', () async {
      final capture = WindowsQuickCapture(isWindowsOverride: false);
      expect(capture.isSupported, isFalse);

      final ping = await capture.ping();
      expect(ping.available, isFalse);
      expect(await capture.pingAvailable(), isFalse);
      await capture.clearHotkeys();
      expect(await capture.readClipboardFiles(), isEmpty);
      expect(await capture.readClipboardText(), isNull);
      final formats = await capture.clipboardFormats();
      expect(formats.isEmpty, isTrue);
      expect(await capture.hotkeys.toList(), isEmpty);

      await expectLater(
        capture.configureHotkeys(
          screenOcr: QuickCaptureHotkey.parse('Ctrl+Shift+O'),
        ),
        throwsA(
          isA<QuickCaptureException>().having(
            (QuickCaptureException e) => e.code,
            'code',
            'UNSUPPORTED',
          ),
        ),
      );
      await expectLater(
        capture.captureRegion(),
        throwsA(
          isA<QuickCaptureException>()
              .having(
                (QuickCaptureException e) => e.code,
                'code',
                'UNSUPPORTED',
              )
              .having(
                (QuickCaptureException e) => e.message,
                'message',
                contains('Windows'),
              ),
        ),
      );
      await expectLater(
        capture.readClipboardImage(),
        throwsA(
          isA<QuickCaptureException>().having(
            (QuickCaptureException e) => e.code,
            'code',
            'UNSUPPORTED',
          ),
        ),
      );

      expect(calls, isEmpty);
      await capture.dispose();
      expect(calls, isEmpty);
    });
  });
}
