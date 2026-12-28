import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/platform/windows_shell.dart';

const MethodChannel _channel = MethodChannel(WindowsShell.channelName);

Future<void> _sendTrayEvent(Object? arguments) async {
  final call = MethodCall('onTrayEvent', arguments);
  final data = const StandardMethodCodec().encodeMethodCall(call);
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(WindowsShell.channelName, data, (ByteData? _) {});
}

Future<void> _sendStartupArgs(Object? arguments) async {
  final call = MethodCall('onStartupArgs', arguments);
  final data = const StandardMethodCodec().encodeMethodCall(call);
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(WindowsShell.channelName, data, (ByteData? _) {});
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PipelineMenuItem', () {
    test('принимает допустимые id и нормализует title', () {
      final item = PipelineMenuItem(
        id: 'compress_5mb-v1.2',
        title: '  Сжать до 5 МБ  ',
      );
      expect(item.id, 'compress_5mb-v1.2');
      expect(item.title, 'Сжать до 5 МБ');
      expect(item.toMap(), <String, Object?>{
        'id': 'compress_5mb-v1.2',
        'title': 'Сжать до 5 МБ',
      });
      expect(PipelineMenuItem(id: 'a' * 64, title: 'т' * 200).id.length, 64);
    });

    test('отклоняет недопустимые id', () {
      final invalidIds = <String>[
        '',
        ' ',
        'сжать',
        'a b',
        'a"b',
        "a'b",
        r'a\b',
        'a/b',
        'a:b',
        'a;b',
        'a&b',
        'a\nb',
        'a' * 65,
      ];
      for (final id in invalidIds) {
        expect(
          () => PipelineMenuItem(id: id, title: 'Пункт'),
          throwsArgumentError,
          reason: 'Ожидалась ошибка для id «$id»',
        );
      }
    });

    test('отклоняет пустой title, управляющие символы и длину > 200', () {
      final invalidTitles = <String>[
        '',
        '   ',
        'Строка\nс переносом',
        'Таб\tтаб',
        'Удаление\x7F',
        'Управляющий\x01символ',
        'т' * 201,
      ];
      for (final title in invalidTitles) {
        expect(
          () => PipelineMenuItem(id: 'ocr', title: title),
          throwsArgumentError,
          reason: 'Ожидалась ошибка для title «$title»',
        );
      }
    });

    test('равенство и hashCode учитывают id и title', () {
      final first = PipelineMenuItem(id: 'ocr', title: 'Быстрый OCR');
      final second = PipelineMenuItem(id: 'ocr', title: '  Быстрый OCR ');
      final otherTitle = PipelineMenuItem(id: 'ocr', title: 'Другой OCR');
      final otherId = PipelineMenuItem(id: 'pdf', title: 'Быстрый OCR');
      expect(first, second);
      expect(first.hashCode, second.hashCode);
      expect(first, isNot(otherTitle));
      expect(first, isNot(otherId));
      expect(first.toString(), contains('ocr'));
    });
  });

  group('WindowsShell', () {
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

    test(
      'startupArgsEvents транслирует onStartupArgs и фильтрует мусор',
      () async {
        final shell = WindowsShell(isWindowsOverride: true);
        final events = <List<String>>[];
        final sub = shell.startupArgsEvents.listen(events.add);
        addTearDown(() async {
          await sub.cancel();
          await shell.dispose();
        });

        await _sendStartupArgs(<Object?>[
          '--pipeline',
          'p1',
          '--out-dir',
          'out',
          'in.pdf',
        ]);
        await _sendStartupArgs(<Object?>[]);
        await _sendStartupArgs('bad');
        await _sendStartupArgs(<Object?>[1, '', '--pipeline']);
        await _sendStartupArgs(<Object?>[
          '--pipeline',
          'p2',
          ...List<String>.filled(80, 'x'),
        ]);
        await Future<void>.delayed(Duration.zero);

        expect(events, hasLength(3));
        expect(events[0], <String>[
          '--pipeline',
          'p1',
          '--out-dir',
          'out',
          'in.pdf',
        ]);
        expect(events[1], <String>['--pipeline']);
        expect(events[2], hasLength(64));
        expect(events[2].take(2), <String>['--pipeline', 'p2']);
      },
    );

    test('на не-Windows startupArgsEvents пустой', () async {
      final shell = WindowsShell(isWindowsOverride: false);
      addTearDown(shell.dispose);
      expect(await shell.startupArgsEvents.isEmpty, isTrue);
    });

    test('ping и pingAvailable возвращают состояние канала', () async {
      responder = (MethodCall call) async {
        expect(call.method, 'ping');
        return <String, Object?>{'available': true, 'platform': 'windows'};
      };
      final shell = WindowsShell(isWindowsOverride: true);
      addTearDown(shell.dispose);

      final result = await shell.ping();
      expect(result.available, isTrue);
      expect(result.platform, 'windows');
      expect(await shell.pingAvailable(), isTrue);
      expect(calls.map((MethodCall call) => call.method), <String>[
        'ping',
        'ping',
      ]);
    });

    test('ping без нативного обработчика возвращает available=false', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, null);
      final shell = WindowsShell(isWindowsOverride: true);
      addTearDown(shell.dispose);

      final result = await shell.ping();
      expect(result.available, isFalse);
      expect(await shell.pingAvailable(), isFalse);
    });

    test(
      'ping оборачивает PlatformException в WindowsShellException',
      () async {
        responder = (MethodCall call) async {
          throw PlatformException(
            code: 'PING_ERROR',
            message: 'Сбой проверки канала.',
          );
        };
        final shell = WindowsShell(isWindowsOverride: true);
        addTearDown(shell.dispose);

        await expectLater(
          shell.ping(),
          throwsA(
            isA<WindowsShellException>()
                .having(
                  (WindowsShellException e) => e.code,
                  'code',
                  'PING_ERROR',
                )
                .having(
                  (WindowsShellException e) => e.message,
                  'message',
                  'Сбой проверки канала.',
                ),
          ),
        );
        expect(await shell.pingAvailable(), isFalse);
      },
    );

    test('registerContextMenu передаёт пункты и возвращает true', () async {
      responder = (MethodCall call) async {
        expect(call.method, 'registerContextMenu');
        expect(call.arguments, <String, Object?>{
          'pipelines': <Object?>[
            <String, Object?>{'id': 'compress', 'title': 'Сжать до 5 МБ'},
            <String, Object?>{'id': 'ocr_pdf', 'title': 'Быстрый OCR в PDF'},
          ],
        });
        return <String, Object?>{'ok': true, 'count': 2};
      };
      final shell = WindowsShell(isWindowsOverride: true);
      addTearDown(shell.dispose);

      final ok = await shell.registerContextMenu(<PipelineMenuItem>[
        PipelineMenuItem(id: 'compress', title: 'Сжать до 5 МБ'),
        PipelineMenuItem(id: 'ocr_pdf', title: 'Быстрый OCR в PDF'),
      ]);
      expect(ok, isTrue);
      expect(calls, hasLength(1));
    });

    test('registerContextMenu допускает пустой список (снятие меню)', () async {
      responder = (MethodCall call) async {
        expect(call.method, 'registerContextMenu');
        expect(call.arguments, <String, Object?>{'pipelines': <Object?>[]});
        return <String, Object?>{'ok': true, 'count': 0};
      };
      final shell = WindowsShell(isWindowsOverride: true);
      addTearDown(shell.dispose);

      expect(
        await shell.registerContextMenu(const <PipelineMenuItem>[]),
        isTrue,
      );
    });

    test('registerContextMenu отклоняет >5 пунктов и дубликаты id', () async {
      final shell = WindowsShell(isWindowsOverride: true);
      addTearDown(shell.dispose);

      final tooMany = List<PipelineMenuItem>.generate(
        WindowsShell.maxContextMenuItems + 1,
        (int index) => PipelineMenuItem(id: 'p$index', title: 'Пункт $index'),
      );
      expect(
        () => shell.registerContextMenu(tooMany),
        throwsA(
          isA<ArgumentError>().having(
            (ArgumentError e) => e.message.toString(),
            'message',
            contains('не более 5'),
          ),
        ),
      );
      expect(
        () => shell.registerContextMenu(<PipelineMenuItem>[
          PipelineMenuItem(id: 'dup', title: 'Первый'),
          PipelineMenuItem(id: 'dup', title: 'Второй'),
        ]),
        throwsA(
          isA<ArgumentError>().having(
            (ArgumentError e) => e.message.toString(),
            'message',
            contains('повторяться'),
          ),
        ),
      );
      expect(calls, isEmpty);
    });

    test(
      'registerContextMenu бросает WindowsShellException при ok:false',
      () async {
        responder = (MethodCall call) async {
          return <String, Object?>{
            'ok': false,
            'error': 5,
            'message':
                'Не удалось записать контекстное меню в реестр пользователя.',
          };
        };
        final shell = WindowsShell(isWindowsOverride: true);
        addTearDown(shell.dispose);

        await expectLater(
          shell.registerContextMenu(<PipelineMenuItem>[
            PipelineMenuItem(id: 'ocr', title: 'OCR'),
          ]),
          throwsA(
            isA<WindowsShellException>()
                .having(
                  (WindowsShellException e) => e.code,
                  'code',
                  'REGISTRY_ERROR',
                )
                .having(
                  (WindowsShellException e) => e.message,
                  'message',
                  contains('реестр'),
                ),
          ),
        );
      },
    );

    test('registerContextMenu использует код ошибки без message', () async {
      responder = (MethodCall call) async {
        return <String, Object?>{'ok': false, 'error': 87};
      };
      final shell = WindowsShell(isWindowsOverride: true);
      addTearDown(shell.dispose);

      await expectLater(
        shell.registerContextMenu(<PipelineMenuItem>[
          PipelineMenuItem(id: 'ocr', title: 'OCR'),
        ]),
        throwsA(
          isA<WindowsShellException>().having(
            (WindowsShellException e) => e.message,
            'message',
            contains('87'),
          ),
        ),
      );
    });

    test(
      'registerContextMenu отклоняет некорректный ответ и PlatformException',
      () async {
        responder = (MethodCall call) async => 'не карта';
        final shell = WindowsShell(isWindowsOverride: true);
        addTearDown(shell.dispose);

        await expectLater(
          shell.registerContextMenu(<PipelineMenuItem>[
            PipelineMenuItem(id: 'ocr', title: 'OCR'),
          ]),
          throwsA(
            isA<WindowsShellException>().having(
              (WindowsShellException e) => e.code,
              'code',
              'INVALID_RESPONSE',
            ),
          ),
        );

        responder = (MethodCall call) async {
          throw PlatformException(
            code: 'INVALID_ARGUMENT',
            message: 'Некорректные аргументы.',
          );
        };
        await expectLater(
          shell.registerContextMenu(<PipelineMenuItem>[
            PipelineMenuItem(id: 'ocr', title: 'OCR'),
          ]),
          throwsA(
            isA<WindowsShellException>()
                .having(
                  (WindowsShellException e) => e.code,
                  'code',
                  'INVALID_ARGUMENT',
                )
                .having(
                  (WindowsShellException e) => e.message,
                  'message',
                  'Некорректные аргументы.',
                ),
          ),
        );
      },
    );

    test('clearContextMenu удаляет меню и читает ошибку', () async {
      responder = (MethodCall call) async {
        expect(call.method, 'clearContextMenu');
        return <String, Object?>{'ok': true};
      };
      final shell = WindowsShell(isWindowsOverride: true);
      addTearDown(shell.dispose);

      final result = await shell.clearContextMenu();
      expect(result.ok, isTrue);

      responder = (MethodCall call) async {
        return <String, Object?>{
          'ok': false,
          'error': 5,
          'message': 'Отказано.',
        };
      };
      await expectLater(
        shell.clearContextMenu(),
        throwsA(
          isA<WindowsShellException>()
              .having(
                (WindowsShellException e) => e.code,
                'code',
                'REGISTRY_ERROR',
              )
              .having(
                (WindowsShellException e) => e.message,
                'message',
                'Отказано.',
              ),
        ),
      );
    });

    test(
      'clearContextMenu обрабатывает MissingPlugin и PlatformException',
      () async {
        final shell = WindowsShell(isWindowsOverride: true);
        addTearDown(shell.dispose);

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(_channel, null);
        await expectLater(
          shell.clearContextMenu(),
          throwsA(
            isA<WindowsShellException>().having(
              (WindowsShellException e) => e.code,
              'code',
              'UNAVAILABLE',
            ),
          ),
        );

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(_channel, (MethodCall call) async {
              throw PlatformException(
                code: 'CLEAR_ERROR',
                message: 'Сбой очистки.',
              );
            });
        await expectLater(
          shell.clearContextMenu(),
          throwsA(
            isA<WindowsShellException>()
                .having(
                  (WindowsShellException e) => e.code,
                  'code',
                  'CLEAR_ERROR',
                )
                .having(
                  (WindowsShellException e) => e.message,
                  'message',
                  'Сбой очистки.',
                ),
          ),
        );
      },
    );

    test('setTrayEnabled включает, обновляет и выключает трей', () async {
      responder = (MethodCall call) async {
        expect(call.method, 'setTrayEnabled');
        final args = call.arguments as Map;
        if (args['enabled'] == true) {
          expect(args['tooltip'], 'OmniForge — задачи');
          return <String, Object?>{'ok': true, 'enabled': true};
        }
        expect(args['tooltip'], 'OmniForge');
        return <String, Object?>{'ok': true, 'enabled': false};
      };
      final shell = WindowsShell(isWindowsOverride: true);
      addTearDown(shell.dispose);

      final enabled = await shell.setTrayEnabled(
        enabled: true,
        tooltip: '  OmniForge — задачи ',
      );
      expect(enabled.ok, isTrue);
      expect(enabled.enabled, isTrue);
      expect(enabled.error, isNull);
      expect(enabled.message, isNull);

      final disabled = await shell.setTrayEnabled(
        enabled: false,
        tooltip: '  ',
      );
      expect(disabled.ok, isTrue);
      expect(disabled.enabled, isFalse);
      expect(calls, hasLength(2));
    });

    test(
      'setTrayEnabled возвращает ok:false без исключения при сбое трея',
      () async {
        responder = (MethodCall call) async {
          expect(call.arguments, <String, Object?>{
            'enabled': true,
            'tooltip': 'OmniForge',
          });
          return <String, Object?>{
            'ok': false,
            'error': 1460,
            'message': 'Не удалось добавить значок в системный трей.',
          };
        };
        final shell = WindowsShell(isWindowsOverride: true);
        addTearDown(shell.dispose);

        final result = await shell.setTrayEnabled(enabled: true);
        expect(result.ok, isFalse);
        expect(result.enabled, isFalse);
        expect(result.error, 1460);
        expect(result.message, contains('системный трей'));
      },
    );

    test('setTrayEnabled валидирует подсказку и ответ канала', () async {
      final shell = WindowsShell(isWindowsOverride: true);
      addTearDown(shell.dispose);

      expect(
        () => shell.setTrayEnabled(enabled: true, tooltip: 'Трей\nсбой'),
        throwsArgumentError,
      );
      expect(calls, isEmpty);

      responder = (MethodCall call) async => 'не карта';
      await expectLater(
        shell.setTrayEnabled(enabled: true),
        throwsA(
          isA<WindowsShellException>().having(
            (WindowsShellException e) => e.code,
            'code',
            'INVALID_RESPONSE',
          ),
        ),
      );

      responder = (MethodCall call) async {
        throw PlatformException(code: 'TRAY_ERROR', message: 'Сбой трея.');
      };
      await expectLater(
        shell.setTrayEnabled(enabled: true),
        throwsA(
          isA<WindowsShellException>()
              .having((WindowsShellException e) => e.code, 'code', 'TRAY_ERROR')
              .having(
                (WindowsShellException e) => e.message,
                'message',
                'Сбой трея.',
              ),
        ),
      );

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, null);
      await expectLater(
        shell.setTrayEnabled(enabled: true),
        throwsA(
          isA<WindowsShellException>().having(
            (WindowsShellException e) => e.code,
            'code',
            'UNAVAILABLE',
          ),
        ),
      );
    });

    test(
      'trayEvents транслирует onTrayEvent и закрывается в dispose',
      () async {
        final shell = WindowsShell(isWindowsOverride: true);
        final events = <Map<String, Object?>>[];
        final done = Completer<void>();
        final subscription = shell.trayEvents.listen(
          events.add,
          onDone: done.complete,
        );

        await _sendTrayEvent(<String, Object?>{'event': 'show'});
        await _sendTrayEvent(<String, Object?>{'event': 'exit'});
        await _sendTrayEvent(<String, Object?>{'event': 'unknown'});
        await _sendTrayEvent(<String, Object?>{'event': 42});
        await _sendTrayEvent('не map');
        await _sendTrayEvent(null);
        expect(events, <Map<String, Object?>>[
          <String, Object?>{'event': 'show'},
          <String, Object?>{'event': 'exit'},
        ]);

        await shell.dispose();
        await done.future;
        await subscription.cancel();

        await _sendTrayEvent(<String, Object?>{'event': 'show'});
        expect(events, hasLength(2));
      },
    );

    test('неизвестный метод платформы не попадает в поток трея', () async {
      final shell = WindowsShell(isWindowsOverride: true);
      addTearDown(shell.dispose);
      final events = <Map<String, Object?>>[];
      final subscription = shell.trayEvents.listen(events.add);

      final call = const MethodCall('onOtherEvent', <String, Object?>{
        'event': 'show',
      });
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            WindowsShell.channelName,
            const StandardMethodCodec().encodeMethodCall(call),
            (ByteData? _) {},
          );
      await Future<void>.delayed(Duration.zero);
      expect(events, isEmpty);
      await subscription.cancel();
    });

    test('на не-Windows методы не обращаются к каналу', () async {
      final shell = WindowsShell(isWindowsOverride: false);
      expect(shell.isSupported, isFalse);

      final ping = await shell.ping();
      expect(ping.available, isFalse);
      expect(await shell.pingAvailable(), isFalse);
      final cleared = await shell.clearContextMenu();
      expect(cleared.ok, isTrue);
      expect(await shell.trayEvents.toList(), isEmpty);

      await expectLater(
        shell.registerContextMenu(<PipelineMenuItem>[
          PipelineMenuItem(id: 'ocr', title: 'OCR'),
        ]),
        throwsA(
          isA<WindowsShellException>().having(
            (WindowsShellException e) => e.code,
            'code',
            'UNSUPPORTED',
          ),
        ),
      );
      await expectLater(
        shell.setTrayEnabled(enabled: true),
        throwsA(
          isA<WindowsShellException>()
              .having(
                (WindowsShellException e) => e.code,
                'code',
                'UNSUPPORTED',
              )
              .having(
                (WindowsShellException e) => e.message,
                'message',
                contains('Windows'),
              ),
        ),
      );

      expect(calls, isEmpty);
      await shell.dispose();
      expect(calls, isEmpty);
    });
  });
}
