import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/power/auto_shutdown.dart';

void main() {
  group('AutoShutdownService', () {
    test(
      'schedule по умолчанию формирует shutdown /s /t 60 /c "..."',
      () async {
        final commands = <List<String>>[];
        final service = AutoShutdownService(
          executor: (command) async => commands.add(List<String>.of(command)),
          isSupportedOverride: true,
        );
        expect(service.isSupported, isTrue);
        expect(service.isScheduled, isFalse);
        expect(service.scheduledSeconds, isNull);

        await service.schedule();

        expect(commands, <List<String>>[
          <String>[
            'shutdown',
            '/s',
            '/t',
            '60',
            '/c',
            'OmniForge: распознавание завершено',
          ],
        ]);
        expect(service.isScheduled, isTrue);
        expect(service.scheduledSeconds, 60);
      },
    );

    test(
      'schedule с задержкой и комментарием; секунды округляются вниз',
      () async {
        final commands = <List<String>>[];
        final service = AutoShutdownService(
          executor: (command) async => commands.add(List<String>.of(command)),
          isSupportedOverride: true,
        );
        await service.schedule(
          delay: const Duration(minutes: 5, milliseconds: 900),
          comment: '  Готово  ',
        );
        expect(commands.single, <String>[
          'shutdown',
          '/s',
          '/t',
          '300',
          '/c',
          'Готово',
        ]);
        expect(service.scheduledSeconds, 300);
      },
    );

    test(
      'повторное планирование сначала отменяет предыдущее выключение',
      () async {
        final commands = <List<String>>[];
        final service = AutoShutdownService(
          executor: (command) async => commands.add(List<String>.of(command)),
          isSupportedOverride: true,
        );
        await service.schedule(delay: const Duration(seconds: 60));
        await service.schedule(delay: const Duration(seconds: 120));

        expect(commands, <List<String>>[
          <String>[
            'shutdown',
            '/s',
            '/t',
            '60',
            '/c',
            'OmniForge: распознавание завершено',
          ],
          <String>['shutdown', '/a'],
          <String>[
            'shutdown',
            '/s',
            '/t',
            '120',
            '/c',
            'OmniForge: распознавание завершено',
          ],
        ]);
        expect(service.scheduledSeconds, 120);
        expect(service.isScheduled, isTrue);
      },
    );

    test('cancel выполняет shutdown /a и сбрасывает состояние', () async {
      final commands = <List<String>>[];
      final service = AutoShutdownService(
        executor: (command) async => commands.add(List<String>.of(command)),
        isSupportedOverride: true,
      );
      await service.schedule(delay: const Duration(seconds: 30));
      await service.cancel();
      expect(commands.last, <String>['shutdown', '/a']);
      expect(service.isScheduled, isFalse);
      expect(service.scheduledSeconds, isNull);

      await service.cancel();
      expect(commands.last, <String>['shutdown', '/a']);
    });

    test(
      'некорректная задержка и пустой комментарий — AutoShutdownException',
      () async {
        var calls = 0;
        final service = AutoShutdownService(
          executor: (command) async => calls++,
          isSupportedOverride: true,
        );
        await expectLater(
          service.schedule(delay: Duration.zero),
          throwsA(
            isA<AutoShutdownException>().having(
              (error) => error.message,
              'message',
              contains('не меньше 1 секунды'),
            ),
          ),
        );
        await expectLater(
          service.schedule(delay: const Duration(milliseconds: 500)),
          throwsA(isA<AutoShutdownException>()),
        );
        await expectLater(
          service.schedule(delay: const Duration(days: 2)),
          throwsA(
            isA<AutoShutdownException>().having(
              (error) => error.message,
              'message',
              contains('24 часа'),
            ),
          ),
        );
        await expectLater(
          service.schedule(comment: '   '),
          throwsA(
            isA<AutoShutdownException>().having(
              (error) => error.message,
              'message',
              contains('Комментарий'),
            ),
          ),
        );
        expect(calls, 0);
        expect(service.isScheduled, isFalse);
      },
    );

    test(
      'неподдерживаемая платформа: schedule/cancel — понятная ошибка',
      () async {
        var calls = 0;
        final service = AutoShutdownService(
          executor: (command) async => calls++,
          isSupportedOverride: false,
        );
        expect(service.isSupported, isFalse);
        await expectLater(
          service.schedule(),
          throwsA(
            isA<AutoShutdownException>().having(
              (error) => error.message,
              'message',
              contains('только в Windows'),
            ),
          ),
        );
        await expectLater(
          service.cancel(),
          throwsA(isA<AutoShutdownException>()),
        );
        expect(calls, 0);
      },
    );

    test('ошибка исполнителя оборачивается в AutoShutdownException', () async {
      final service = AutoShutdownService(
        executor: (command) async => throw StateError('сбой запуска'),
        isSupportedOverride: true,
      );
      await expectLater(
        service.schedule(),
        throwsA(
          isA<AutoShutdownException>()
              .having(
                (error) => error.message,
                'message',
                contains('Не удалось запланировать выключение'),
              )
              .having((error) => error.cause, 'cause', isA<StateError>()),
        ),
      );
      expect(service.isScheduled, isFalse);
    });

    test('фабрики команд и поддержка платформы по умолчанию', () {
      expect(AutoShutdownService.scheduleCommand(15), <String>[
        'shutdown',
        '/s',
        '/t',
        '15',
        '/c',
        'OmniForge: распознавание завершено',
      ]);
      expect(AutoShutdownService.cancelCommand(), <String>['shutdown', '/a']);
      final service = AutoShutdownService(executor: (command) async {});
      expect(service.isSupported, Platform.isWindows);
    });
  });
}
