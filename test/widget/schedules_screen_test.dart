import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/pipeline/pipeline_templates.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/core/schedule/pipeline_scheduler.dart';
import 'package:omniforge/core/schedule/schedule_providers.dart';
import 'package:omniforge/core/schedule/schedule_store.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/features/pipelines/pipelines_screen.dart';
import 'package:omniforge/features/pipelines/schedules_screen.dart';

class _FakeTimer implements Timer {
  _FakeTimer(this.duration, this.callback);

  final Duration duration;
  final void Function() callback;
  bool _active = true;

  @override
  void cancel() => _active = false;

  @override
  bool get isActive => _active;

  @override
  int get tick => 0;
}

class _Harness {
  _Harness({
    required this.db,
    required this.store,
    required this.scheduler,
    required this.clock,
  });

  final AppDatabase db;
  final PipelineScheduleStore store;
  final PipelineScheduler scheduler;
  DateTime clock;
  final List<PipelineSchedule> runs = <PipelineSchedule>[];
  bool failRuns = false;

  static Future<_Harness> create() async {
    final db = AppDatabase.memory();
    final store = PipelineScheduleStore(db);
    final clock = DateTime(2027, 1, 4, 10); // понедельник
    late _Harness harness;
    final scheduler = PipelineScheduler(
      store: store,
      now: () => harness.clock,
      timerFactory: (duration, callback) => _FakeTimer(duration, callback),
      onRun: (schedule) async {
        harness.runs.add(schedule);
        if (harness.failRuns) {
          throw StateError('сбой запуска');
        }
      },
    );
    harness = _Harness(
      db: db,
      store: store,
      scheduler: scheduler,
      clock: clock,
    );
    await scheduler.start();
    return harness;
  }

  Widget app(Widget child) {
    return ProviderScope(
      overrides: [
        databaseProvider.overrideWith((ref) async => db),
        pipelineSchedulerProvider.overrideWith((ref) async => scheduler),
      ],
      child: MaterialApp(
        theme: ThemeData(
          useMaterial3: true,
          splashFactory: NoSplash.splashFactory,
        ),
        home: child,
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
    scheduler.dispose();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(() => db.close());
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
  int attempts = 300,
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

Future<void> _waitForText(WidgetTester tester, String text) async {
  await _waitFor(
    tester,
    () => find.textContaining(text).evaluate().isNotEmpty,
    reason: 'Текст «$text» не появился',
  );
}

Future<void> _tapAsync(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await tester.tap(finder);
    await Future<void>.delayed(const Duration(milliseconds: 80));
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

Finder _byKey(String key) => find.byKey(ValueKey<String>(key));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Расписания: пустое состояние, валидация cron и создание', (
    tester,
  ) async {
    _setSurface(tester, const Size(900, 1600));
    final h = (await tester.runAsync(_Harness.create))!;
    addTearDown(() async => h.dispose(tester));
    await tester.runAsync(() async {
      await h.db.savePipeline(
        id: 'p1',
        name: 'Архив ZIP',
        graphJson: PipelineTemplates.archiveZip.graph.encode(),
      );
    });

    await tester.pumpWidget(h.app(const SchedulesScreen()));
    await _waitForText(tester, 'Расписаний пока нет');
    expect(find.text('Расписания'), findsNWidgets(2));

    await _tapAsync(tester, _byKey('schedules-create'));
    await tester.pumpAndSettle();
    expect(find.text('Новое расписание'), findsOneWidget);

    // Неверный cron показывает русскую ошибку и блокирует сохранение.
    await tester.enterText(_byKey('schedule-editor-cron'), '61 * * * *');
    await tester.pump();
    expect(find.textContaining('вне диапазона'), findsOneWidget);
    expect(find.textContaining('Ближайших запусков нет'), findsWidgets);
    await tester.enterText(_byKey('schedule-editor-name'), 'Утренний запуск');
    await tester.enterText(_byKey('schedule-editor-inputs'), 'C:\\in\\doc.pdf');
    await tester.enterText(_byKey('schedule-editor-output-dir'), 'C:\\out');
    await _tapAsync(tester, _byKey('schedule-editor-save'));
    await tester.pump();
    expect(find.text('Новое расписание'), findsOneWidget);

    // Валидный cron с предпросмотром следующего запуска.
    await tester.enterText(_byKey('schedule-editor-cron'), '0 6 * * 1-5');
    await tester.pump();
    expect(find.text('Следующий запуск: 05.01.2027 06:00'), findsOneWidget);
    await _tapAsync(tester, _byKey('schedule-editor-save'));
    await _waitFor(
      tester,
      () => find.text('Новое расписание').evaluate().isEmpty,
      reason: 'Диалог создания не закрылся',
    );
    await _waitForText(tester, 'Расписание сохранено');
    await _waitForText(tester, 'Утренний запуск');
    expect(find.text('Следующий запуск: 05.01.2027 06:00'), findsOneWidget);
    final saved = await tester.runAsync(h.store.list);
    expect(saved, hasLength(1));
    final schedule = saved!.single;
    expect(schedule.name, 'Утренний запуск');
    expect(schedule.pipelineId, 'p1');
    expect(schedule.cron, '0 6 * * 1-5');
    expect(schedule.enabled, isTrue);
    expect(schedule.createdAt, h.clock);
    expect(schedule.nextRunAt, DateTime(2027, 1, 5, 6));
    expect(schedule.inputs, <String>['C:\\in\\doc.pdf']);
    expect(schedule.outputDir, 'C:\\out');
    expect(schedule.id, isNotEmpty);
    await _dismissSnackBar(tester);
  });

  testWidgets('Расписания: запуск сейчас, переключатель, правка и удаление', (
    tester,
  ) async {
    _setSurface(tester, const Size(900, 1600));
    final h = (await tester.runAsync(_Harness.create))!;
    addTearDown(() async => h.dispose(tester));
    await tester.runAsync(() async {
      await h.db.savePipeline(
        id: 'p1',
        name: 'Архив ZIP',
        graphJson: PipelineTemplates.archiveZip.graph.encode(),
      );
      await h.store.upsert(
        PipelineSchedule(
          id: 'seed-1',
          name: 'Вечерний запуск',
          pipelineId: 'p1',
          cron: '*/15 * * * *',
          createdAt: DateTime(2027, 1, 1),
          nextRunAt: DateTime(2027, 1, 4, 10, 15),
          inputs: const <String>['C:\\in\\a.txt'],
          outputDir: 'C:\\out',
        ),
      );
    });

    await tester.pumpWidget(h.app(const SchedulesScreen()));
    await _waitForText(tester, 'Вечерний запуск');
    expect(find.textContaining('Пайплайн: Архив ZIP'), findsOneWidget);
    expect(find.text('Следующий запуск: 04.01.2027 10:15'), findsOneWidget);

    // Ручной запуск.
    await _tapAsync(tester, _byKey('schedule-run-seed-1'));
    await _waitForText(tester, 'Запуск поставлен в очередь');
    expect(h.runs.map((item) => item.id), <String>['seed-1']);
    final afterRun = await tester.runAsync(() => h.store.byId('seed-1'));
    expect(afterRun!.lastRunAt, h.clock);
    await _dismissSnackBar(tester);

    // Ошибка ручного запуска: сообщение, планировщик жив.
    h.failRuns = true;
    await _tapAsync(tester, _byKey('schedule-run-seed-1'));
    await _waitForText(tester, 'Не удалось запустить расписание');
    expect(h.scheduler.isRunning, isTrue);
    h.failRuns = false;
    await _dismissSnackBar(tester);

    // Переключатель выключает и включает расписание.
    await _tapAsync(tester, _byKey('schedule-enabled-seed-1'));
    await _waitForText(tester, 'Расписание выключено');
    final disabled = await tester.runAsync(() => h.store.byId('seed-1'));
    expect(disabled!.enabled, isFalse);
    expect(disabled.nextRunAt, isNull);
    await _tapAsync(tester, _byKey('schedule-enabled-seed-1'));
    await _waitForText(tester, 'Следующий запуск: 04.01.2027 10:15');
    final enabled = await tester.runAsync(() => h.store.byId('seed-1'));
    expect(enabled!.enabled, isTrue);
    expect(enabled.nextRunAt, DateTime(2027, 1, 4, 10, 15));

    // Редактирование: имя, cron и предпросмотр.
    await _tapAsync(tester, _byKey('schedule-edit-seed-1'));
    await tester.pumpAndSettle();
    expect(find.text('Редактирование расписания'), findsOneWidget);
    await tester.enterText(_byKey('schedule-editor-name'), 'Утренний запуск 2');
    await tester.enterText(_byKey('schedule-editor-cron'), '*/5 * * * *');
    await tester.pump();
    expect(find.text('Следующий запуск: 04.01.2027 10:05'), findsOneWidget);
    await _tapAsync(tester, _byKey('schedule-editor-save'));
    await _waitFor(
      tester,
      () => find.text('Редактирование расписания').evaluate().isEmpty,
      reason: 'Диалог редактирования не закрылся',
    );
    await _waitForText(tester, 'Расписание сохранено');
    await _waitForText(tester, 'Утренний запуск 2');
    final edited = await tester.runAsync(() => h.store.byId('seed-1'));
    expect(edited!.name, 'Утренний запуск 2');
    expect(edited.cron, '*/5 * * * *');
    expect(edited.nextRunAt, DateTime(2027, 1, 4, 10, 5));
    expect(edited.lastRunAt, h.clock);
    expect(edited.createdAt, DateTime(2027, 1, 1));
    await _dismissSnackBar(tester);

    // Удаление с подтверждением.
    await _tapAsync(tester, _byKey('schedule-delete-seed-1'));
    await tester.pumpAndSettle();
    expect(find.text('Удалить расписание?'), findsOneWidget);
    await _tapAsync(
      tester,
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Удалить'),
      ),
    );
    await _waitForText(tester, 'Расписание удалено');
    await _waitForText(tester, 'Расписаний пока нет');
    final remaining = await tester.runAsync(h.store.list);
    expect(remaining, isEmpty);
    await _dismissSnackBar(tester);
  });

  testWidgets('PipelinesScreen открывает экран расписаний по кнопке', (
    tester,
  ) async {
    _setSurface(tester, const Size(900, 1600));
    final h = (await tester.runAsync(_Harness.create))!;
    addTearDown(() async => h.dispose(tester));

    await tester.pumpWidget(h.app(const PipelinesScreen()));
    await _waitForText(tester, 'Пайплайнов пока нет');
    await _tapAsync(
      tester,
      find.byKey(const ValueKey<String>('pipelines-open-schedules')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(SchedulesScreen), findsOneWidget);
    await _waitForText(tester, 'Расписаний пока нет');
  });
}
