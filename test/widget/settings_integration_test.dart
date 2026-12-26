import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/features/settings/integration_section.dart';
import 'package:omniforge/platform/windows_shell.dart';

const MethodChannel _channel = MethodChannel(WindowsShell.channelName);

class _IntegrationHarness {
  _IntegrationHarness({required this.sandbox, required this.db});

  final Directory sandbox;
  final AppDatabase db;

  static Future<_IntegrationHarness> create() async {
    final sandbox = await Directory.systemTemp.createTemp(
      'omniforge_integration_ui_',
    );
    return _IntegrationHarness(sandbox: sandbox, db: AppDatabase.memory());
  }

  Widget app(Widget child, WindowsShell shell) {
    return ProviderScope(
      overrides: [
        databaseProvider.overrideWith((ref) async => db),
        windowsShellProvider.overrideWithValue(shell),
      ],
      child: MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: child,
          ),
        ),
      ),
    );
  }

  Future<void> dispose(WidgetTester tester) async {
    if (find.byType(ScaffoldMessenger).evaluate().isNotEmpty) {
      for (final state in tester.stateList<ScaffoldMessengerState>(
        find.byType(ScaffoldMessenger),
      )) {
        if (state.mounted) state.removeCurrentSnackBar();
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(seconds: 5));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(() async {
      await db.close();
      if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
    });
  }
}

void _setSurface(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _waitFor(
  WidgetTester tester,
  bool Function() predicate, {
  String reason = 'условие не выполнилось',
  int attempts = 250,
}) async {
  for (var i = 0; i < attempts; i++) {
    if (predicate()) return;
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    });
    await tester.pump(const Duration(milliseconds: 5));
  }
  fail(reason);
}

Future<void> _waitForText(
  WidgetTester tester,
  String text, {
  int attempts = 250,
}) async {
  await _waitFor(
    tester,
    () => find.textContaining(text).evaluate().isNotEmpty,
    reason: 'Текст «$text» не появился',
    attempts: attempts,
  );
}

Future<void> _tapAsync(
  WidgetTester tester,
  Finder finder, {
  int delayMs = 60,
}) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await tester.tap(finder);
    await Future<void>.delayed(Duration(milliseconds: delayMs));
  });
  await tester.pump();
}

Future<void> _dismissSnackBar(WidgetTester tester) async {
  if (find.byType(ScaffoldMessenger).evaluate().isNotEmpty) {
    for (final state in tester.stateList<ScaffoldMessengerState>(
      find.byType(ScaffoldMessenger),
    )) {
      if (state.mounted) state.removeCurrentSnackBar();
    }
  }
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(seconds: 5));
  await tester.pump(const Duration(milliseconds: 50));
}

List<bool> _switchValues(WidgetTester tester) {
  return tester
      .widgetList<Switch>(find.byType(Switch))
      .map((widget) => widget.value)
      .toList(growable: false);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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

  testWidgets(
    'Интеграция Windows: контекстное меню из топ-5 избранных, обновление и трей',
    (tester) async {
      _setSurface(tester, const Size(900, 1600));
      final h = (await tester.runAsync(_IntegrationHarness.create))!;
      addTearDown(() async {
        await h.dispose(tester);
      });
      await tester.runAsync(() async {
        for (var i = 1; i <= 5; i++) {
          await h.db.savePipeline(
            id: 'fav-$i',
            name: 'Избранный $i',
            graphJson: '{"nodes":[],"edges":[]}',
            isFavorite: true,
          );
        }
        await h.db.savePipeline(
          id: 'plain',
          name: 'Обычный пайплайн',
          graphJson: '{"nodes":[],"edges":[]}',
        );
      });
      responder = (MethodCall call) async {
        switch (call.method) {
          case 'registerContextMenu':
            final args = call.arguments as Map<Object?, Object?>;
            return <String, Object?>{
              'ok': true,
              'count': (args['pipelines'] as List<Object?>).length,
            };
          case 'clearContextMenu':
            return <String, Object?>{'ok': true, 'count': 0};
          case 'setTrayEnabled':
            final args = call.arguments as Map<Object?, Object?>;
            return <String, Object?>{
              'ok': true,
              'enabled': args['enabled'] == true,
            };
          case 'ping':
            return <String, Object?>{'available': true, 'platform': 'windows'};
          default:
            return null;
        }
      };
      final shell = WindowsShell(channel: _channel, isWindowsOverride: true);
      addTearDown(shell.dispose);

      await tester.pumpWidget(h.app(const IntegrationSection(), shell));
      await _waitForText(
        tester,
        'Контекстное меню Проводника (топ-5 избранных пайплайнов)',
      );
      expect(find.byType(Switch), findsNWidgets(2));
      expect(_switchValues(tester), <bool>[false, false]);
      expect(find.text('Обновить меню из избранного'), findsOneWidget);

      // Включение контекстного меню: регистрируются только 5 избранных.
      await _tapAsync(
        tester,
        find.text('Контекстное меню Проводника (топ-5 избранных пайплайнов)'),
      );
      await _waitFor(
        tester,
        () => calls.any((call) => call.method == 'registerContextMenu'),
        reason: 'registerContextMenu не вызван',
      );
      await _waitForText(tester, 'Контекстное меню обновлено: пунктов 5');
      final register = calls.firstWhere(
        (call) => call.method == 'registerContextMenu',
      );
      final pipelinesArg =
          (register.arguments as Map<Object?, Object?>)['pipelines']!
              as List<Object?>;
      expect(pipelinesArg, hasLength(5));
      final ids = pipelinesArg
          .map((item) => (item! as Map<Object?, Object?>)['id'])
          .toSet();
      expect(ids, <Object?>{'fav-1', 'fav-2', 'fav-3', 'fav-4', 'fav-5'});
      expect(ids.contains('plain'), isFalse);
      final titles = pipelinesArg
          .map((item) => (item! as Map<Object?, Object?>)['title'])
          .toList();
      expect(titles, contains('Избранный 1'));
      await _waitFor(
        tester,
        () => _switchValues(tester).first,
        reason: 'Переключатель контекстного меню не включился',
      );
      expect(
        await tester.runAsync(
          () => h.db.getSetting(IntegrationKeys.contextMenu),
        ),
        'true',
      );
      await _dismissSnackBar(tester);

      // Выключение: clearContextMenu и настройка false.
      await _tapAsync(
        tester,
        find.text('Контекстное меню Проводника (топ-5 избранных пайплайнов)'),
      );
      await _waitFor(
        tester,
        () => calls.any((call) => call.method == 'clearContextMenu'),
        reason: 'clearContextMenu не вызван',
      );
      await _waitForText(tester, 'Контекстное меню Проводника удалено');
      await _waitFor(
        tester,
        () => !_switchValues(tester).first,
        reason: 'Переключатель контекстного меню не выключился',
      );
      expect(
        await tester.runAsync(
          () => h.db.getSetting(IntegrationKeys.contextMenu),
        ),
        'false',
      );
      await _dismissSnackBar(tester);

      // Кнопка обновления меню из избранного.
      await _tapAsync(tester, find.text('Обновить меню из избранного'));
      await _waitFor(
        tester,
        () =>
            calls
                .where((call) => call.method == 'registerContextMenu')
                .length ==
            2,
        reason: 'Повторная регистрация меню не вызвана',
      );
      await _waitForText(tester, 'Контекстное меню обновлено: пунктов 5');
      await _waitFor(tester, () => _switchValues(tester).first);
      expect(
        await tester.runAsync(
          () => h.db.getSetting(IntegrationKeys.contextMenu),
        ),
        'true',
      );
      await _dismissSnackBar(tester);

      // Трей: включение.
      await _tapAsync(tester, find.text('Сворачивать в трей при закрытии'));
      await _waitFor(
        tester,
        () => calls.any((call) => call.method == 'setTrayEnabled'),
        reason: 'setTrayEnabled не вызван',
      );
      await _waitForText(tester, 'Значок в системном трее включён');
      final trayOn = calls.firstWhere(
        (call) => call.method == 'setTrayEnabled',
      );
      expect(trayOn.arguments, <String, Object?>{
        'enabled': true,
        'tooltip': 'OmniForge',
      });
      await _waitFor(
        tester,
        () => _switchValues(tester)[1],
        reason: 'Переключатель трея не включился',
      );
      expect(
        await tester.runAsync(() => h.db.getSetting(IntegrationKeys.tray)),
        'true',
      );
      await _dismissSnackBar(tester);

      // Трей: выключение.
      await _tapAsync(tester, find.text('Сворачивать в трей при закрытии'));
      await _waitFor(
        tester,
        () =>
            calls.where((call) => call.method == 'setTrayEnabled').length == 2,
        reason: 'Повторный setTrayEnabled не вызван',
      );
      await _waitForText(tester, 'Значок в системном трее выключен');
      final trayOff = calls.lastWhere(
        (call) => call.method == 'setTrayEnabled',
      );
      expect((trayOff.arguments as Map<Object?, Object?>)['enabled'], isFalse);
      await _waitFor(
        tester,
        () => !_switchValues(tester)[1],
        reason: 'Переключатель трея не выключился',
      );
      expect(
        await tester.runAsync(() => h.db.getSetting(IntegrationKeys.tray)),
        'false',
      );
      await _dismissSnackBar(tester);
    },
  );

  testWidgets(
    'Интеграция Windows: пустые избранные и ошибки канала показываются, состояние не ломается',
    (tester) async {
      _setSurface(tester, const Size(900, 1600));
      final h = (await tester.runAsync(_IntegrationHarness.create))!;
      addTearDown(() async {
        await h.dispose(tester);
      });
      await tester.runAsync(() async {
        await h.db.savePipeline(
          id: 'plain',
          name: 'Обычный пайплайн',
          graphJson: '{"nodes":[],"edges":[]}',
        );
      });
      responder = (MethodCall call) async {
        switch (call.method) {
          case 'registerContextMenu':
            return <String, Object?>{'ok': false, 'error': 5};
          case 'setTrayEnabled':
            return <String, Object?>{
              'ok': false,
              'error': 3,
              'message': 'Сбой Shell_NotifyIcon',
            };
          default:
            return <String, Object?>{'ok': true};
        }
      };
      final shell = WindowsShell(channel: _channel, isWindowsOverride: true);
      addTearDown(shell.dispose);

      await tester.pumpWidget(h.app(const IntegrationSection(), shell));
      await _waitForText(
        tester,
        'Контекстное меню Проводника (топ-5 избранных пайплайнов)',
      );

      // Нет избранных пайплайнов — предупреждение, регистрации нет.
      await _tapAsync(
        tester,
        find.text('Контекстное меню Проводника (топ-5 избранных пайплайнов)'),
      );
      await _waitForText(
        tester,
        'Добавьте пайплайны в избранное — меню будет создано из топ-5 избранных.',
      );
      expect(
        calls.any((call) => call.method == 'registerContextMenu'),
        isFalse,
      );
      expect(_switchValues(tester), <bool>[false, false]);
      expect(
        await tester.runAsync(
          () => h.db.getSetting(IntegrationKeys.contextMenu),
        ),
        isNot('true'),
      );
      await _dismissSnackBar(tester);

      // Кнопка обновления при пустом избранном — то же предупреждение.
      await _tapAsync(tester, find.text('Обновить меню из избранного'));
      await _waitForText(
        tester,
        'Добавьте пайплайны в избранное — меню будет создано из топ-5 избранных.',
      );
      expect(
        calls.any((call) => call.method == 'registerContextMenu'),
        isFalse,
      );
      await _dismissSnackBar(tester);

      // Появляется избранный пайплайн, но канал отвечает {ok:false,error:5}.
      await tester.runAsync(() async {
        await h.db.savePipeline(
          id: 'fav-new',
          name: 'Новый избранный',
          graphJson: '{"nodes":[],"edges":[]}',
          isFavorite: true,
        );
      });
      await _tapAsync(
        tester,
        find.text('Контекстное меню Проводника (топ-5 избранных пайплайнов)'),
      );
      await _waitFor(
        tester,
        () => calls.any((call) => call.method == 'registerContextMenu'),
        reason: 'registerContextMenu не вызван',
      );
      await _waitForText(tester, 'Не удалось обновить контекстное меню');
      expect(find.textContaining('Код ошибки: 5'), findsOneWidget);
      expect(_switchValues(tester), <bool>[false, false]);
      expect(
        await tester.runAsync(
          () => h.db.getSetting(IntegrationKeys.contextMenu),
        ),
        isNot('true'),
      );
      await _dismissSnackBar(tester);

      // Ошибка трея: сообщение нативного слоя.
      await _tapAsync(tester, find.text('Сворачивать в трей при закрытии'));
      await _waitFor(
        tester,
        () => calls.any((call) => call.method == 'setTrayEnabled'),
        reason: 'setTrayEnabled не вызван',
      );
      await _waitForText(tester, 'Не удалось настроить трей');
      expect(find.textContaining('Сбой Shell_NotifyIcon'), findsOneWidget);
      expect(_switchValues(tester), <bool>[false, false]);
      expect(
        await tester.runAsync(() => h.db.getSetting(IntegrationKeys.tray)),
        isNot('true'),
      );
      await _dismissSnackBar(tester);
    },
  );

  testWidgets('Интеграция: на не-Windows показывается пояснение', (
    tester,
  ) async {
    _setSurface(tester, const Size(800, 1200));
    final h = (await tester.runAsync(_IntegrationHarness.create))!;
    addTearDown(() async {
      await h.dispose(tester);
    });
    final shell = WindowsShell(isWindowsOverride: false);
    addTearDown(shell.dispose);

    await tester.pumpWidget(h.app(const IntegrationSection(), shell));
    await tester.pumpAndSettle();
    expect(find.byType(Switch), findsNothing);
    expect(
      find.text(
        'Системная интеграция Windows доступна только в версии для Windows.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('фоновое уведомление'), findsNothing);
    expect(calls, isEmpty);
  });
}
