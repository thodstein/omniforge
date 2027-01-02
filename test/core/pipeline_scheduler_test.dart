import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/schedule/cron_schedule.dart';
import 'package:omniforge/core/schedule/pipeline_scheduler.dart';
import 'package:omniforge/core/schedule/schedule_store.dart';
import 'package:omniforge/core/storage/app_database.dart';

class _FakeTimer implements Timer {
  _FakeTimer(this.duration, this.callback);

  final Duration duration;
  final void Function() callback;
  bool _active = true;

  @override
  void cancel() {
    _active = false;
  }

  @override
  bool get isActive => _active;

  @override
  int get tick => 0;

  void fire() {
    if (!_active) return;
    _active = false;
    callback();
  }
}

class _FakeTimerFactory {
  final List<_FakeTimer> timers = <_FakeTimer>[];

  Timer call(Duration duration, void Function() callback) {
    final timer = _FakeTimer(duration, callback);
    timers.add(timer);
    return timer;
  }

  _FakeTimer? get latest {
    for (var i = timers.length - 1; i >= 0; i--) {
      if (timers[i].isActive) return timers[i];
    }
    return null;
  }

  List<_FakeTimer> get activeTimers =>
      timers.where((timer) => timer.isActive).toList(growable: false);
}

Future<void> _waitFor(
  bool Function() predicate, {
  int attempts = 100,
  String reason = 'условие не выполнилось',
}) async {
  for (var i = 0; i < attempts; i++) {
    if (predicate()) return;
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
  fail(reason);
}

void main() {
  group('PipelineScheduleStore', () {
    late AppDatabase db;
    late PipelineScheduleStore store;

    setUp(() {
      db = AppDatabase.memory();
      store = PipelineScheduleStore(db);
    });

    tearDown(() async {
      await db.close();
    });

    PipelineSchedule makeSchedule({
      String id = 'sched-1',
      String name = 'Ежедневный запуск',
      String pipelineId = 'p1',
      String cron = '0 6 * * 1-5',
      bool enabled = true,
      DateTime? createdAt,
      DateTime? lastRunAt,
      DateTime? nextRunAt,
      List<String> inputs = const <String>['/tmp/in.pdf'],
      String outputDir = '/tmp/out',
    }) {
      return PipelineSchedule(
        id: id,
        name: name,
        pipelineId: pipelineId,
        cron: cron,
        enabled: enabled,
        createdAt: createdAt ?? DateTime(2027, 1, 4, 10),
        lastRunAt: lastRunAt,
        nextRunAt: nextRunAt,
        inputs: inputs,
        outputDir: outputDir,
      );
    }

    test('пустое хранилище возвращает пустой список', () async {
      expect(await store.list(), isEmpty);
      expect(await store.byId('missing'), isNull);
    });

    test(
      'upsert создаёт, заменяет по id и сохраняет JSON в настройках',
      () async {
        final created = await store.upsert(makeSchedule());
        expect(created.id, 'sched-1');
        final all = await store.list();
        expect(all, hasLength(1));
        expect(all.single.name, 'Ежедневный запуск');
        expect(all.single.inputs, <String>['/tmp/in.pdf']);
        expect(all.single.outputDir, '/tmp/out');
        expect(all.single.nextRunAt, isNull);

        final raw = await db.getSetting(PipelineScheduleStore.settingsKey);
        expect(raw, isNotNull);
        expect(raw, contains('sched-1'));

        final updated = await store.upsert(
          makeSchedule(
            name: 'Обновлённое имя',
            cron: '*/15 * * * *',
            enabled: false,
            lastRunAt: DateTime(2027, 1, 5, 6),
            nextRunAt: DateTime(2027, 1, 5, 6, 15),
            inputs: const <String>['/a/b.bin'],
          ),
        );
        expect(updated.name, 'Обновлённое имя');
        final after = await store.list();
        expect(after, hasLength(1));
        expect(after.single.name, 'Обновлённое имя');
        expect(after.single.cron, '*/15 * * * *');
        expect(after.single.enabled, isFalse);
        expect(after.single.lastRunAt, DateTime(2027, 1, 5, 6));
        expect(after.single.nextRunAt, DateTime(2027, 1, 5, 6, 15));
        expect(after.single.inputs, <String>['/a/b.bin']);
        expect(await store.byId('sched-1'), isNotNull);
      },
    );

    test('валидирует id, название, пайплайн и cron', () async {
      await expectLater(
        store.upsert(makeSchedule(id: '   ')),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        store.upsert(makeSchedule(id: 'плохой id')),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        store.upsert(makeSchedule(name: '  ')),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        store.upsert(makeSchedule(name: 'x' * 121)),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        store.upsert(makeSchedule(pipelineId: ' ')),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        store.upsert(makeSchedule(cron: 'not a cron')),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        store.upsert(makeSchedule(cron: '60 * * * *')),
        throwsA(isA<FormatException>()),
      );
      expect(await store.list(), isEmpty);
    });

    test('лимит 100 расписаний и замена существующего на пределе', () async {
      for (var i = 0; i < PipelineScheduleStore.maxSchedules; i++) {
        await store.upsert(makeSchedule(id: 's-$i', name: 'Расписание $i'));
      }
      expect(await store.list(), hasLength(PipelineScheduleStore.maxSchedules));
      await expectLater(
        store.upsert(makeSchedule(id: 'extra', name: 'Лишнее')),
        throwsA(isA<StateError>()),
      );
      final replaced = await store.upsert(
        makeSchedule(id: 's-0', name: 'Заменено'),
      );
      expect(replaced.name, 'Заменено');
      expect(await store.list(), hasLength(PipelineScheduleStore.maxSchedules));
    });

    test('remove, setEnabled, updateRunState, due и replaceAll', () async {
      final now = DateTime(2027, 1, 4, 10);
      await store.upsert(
        makeSchedule(id: 'due', nextRunAt: DateTime(2027, 1, 4, 9)),
      );
      await store.upsert(
        makeSchedule(id: 'future', nextRunAt: DateTime(2027, 1, 4, 11)),
      );
      await store.upsert(
        makeSchedule(
          id: 'disabled',
          enabled: false,
          nextRunAt: DateTime(2027, 1, 4, 8),
        ),
      );
      final due = await store.due(now);
      expect(due.map((item) => item.id), <String>['due']);

      final disabled = await store.setEnabled('future', false);
      expect(disabled!.enabled, isFalse);
      expect((await store.byId('future'))!.enabled, isFalse);

      final updated = await store.updateRunState(
        'due',
        lastRunAt: now,
        nextRunAt: DateTime(2027, 1, 5, 9),
      );
      expect(updated!.lastRunAt, now);
      expect(updated.nextRunAt, DateTime(2027, 1, 5, 9));

      final cleared = await store.updateRunState('due', clearNextRunAt: true);
      expect(cleared!.nextRunAt, isNull);
      expect(cleared.lastRunAt, now);

      expect(await store.remove('future'), isTrue);
      expect(await store.remove('future'), isFalse);
      expect((await store.list()).map((item) => item.id), <String>[
        'due',
        'disabled',
      ]);

      await expectLater(
        store.replaceAll(<PipelineSchedule>[
          makeSchedule(id: 'same'),
          makeSchedule(id: 'same'),
        ]),
        throwsA(isA<ArgumentError>()),
      );
      await store.replaceAll(<PipelineSchedule>[makeSchedule(id: 'only')]);
      expect((await store.list()).map((item) => item.id), <String>['only']);
    });

    test('повреждённый JSON в настройке не роняет хранилище', () async {
      await db.setSetting(PipelineScheduleStore.settingsKey, '{broken');
      expect(await store.list(), isEmpty);
      await db.setSetting(PipelineScheduleStore.settingsKey, '{"a": 1}');
      expect(await store.list(), isEmpty);
      await db.setSetting(
        PipelineScheduleStore.settingsKey,
        '[{"id": "bad id", "name": "x", "pipelineId": "p", '
        '"cron": "0 0 * * *", "createdAt": "2027-01-01T00:00:00"}]',
      );
      expect(await store.list(), isEmpty);
    });
  });

  group('PipelineScheduler', () {
    late AppDatabase db;
    late PipelineScheduleStore store;
    late _FakeTimerFactory timers;
    late DateTime clock;
    late List<PipelineSchedule> runs;
    late Future<void> Function(PipelineSchedule) onRun;

    setUp(() {
      db = AppDatabase.memory();
      store = PipelineScheduleStore(db);
      timers = _FakeTimerFactory();
      clock = DateTime(2027, 1, 4, 10); // понедельник
      runs = <PipelineSchedule>[];
      onRun = (schedule) async {
        runs.add(schedule);
      };
    });

    tearDown(() async {
      await db.close();
    });

    PipelineScheduler makeScheduler() {
      return PipelineScheduler(
        store: store,
        onRun: (schedule) => onRun(schedule),
        now: () => clock,
        timerFactory: timers.call,
      );
    }

    PipelineSchedule schedule({
      String id = 's1',
      String cron = '*/15 * * * *',
      bool enabled = true,
      DateTime? lastRunAt,
      DateTime? nextRunAt,
      List<String> inputs = const <String>['/tmp/in.txt'],
      String outputDir = '/tmp/out',
    }) {
      return PipelineSchedule(
        id: id,
        name: 'Расписание $id',
        pipelineId: 'p1',
        cron: cron,
        enabled: enabled,
        createdAt: DateTime(2027, 1, 1),
        lastRunAt: lastRunAt,
        nextRunAt: nextRunAt,
        inputs: inputs,
        outputDir: outputDir,
      );
    }

    test('start вычисляет nextRunAt для включённого расписания', () async {
      await store.upsert(schedule());
      final scheduler = makeScheduler();
      await scheduler.start();
      expect(scheduler.isRunning, isTrue);
      final stored = await store.byId('s1');
      expect(stored!.nextRunAt, DateTime(2027, 1, 4, 10, 15));
      expect(stored.lastRunAt, isNull);
      expect(runs, isEmpty);
      expect(timers.activeTimers, hasLength(1));
      expect(timers.latest!.duration, const Duration(minutes: 15));
      expect(await scheduler.nextDue(), DateTime(2027, 1, 4, 10, 15));
      scheduler.dispose();
      expect(timers.activeTimers, isEmpty);
    });

    test(
      'tick запускает просроченное расписание и обновляет отметки',
      () async {
        clock = DateTime(2027, 1, 4, 10, 20);
        await store.upsert(
          schedule(
            id: 'due',
            cron: '*/15 * * * *',
            nextRunAt: DateTime(2027, 1, 4, 10, 15),
          ),
        );
        final scheduler = makeScheduler();
        await scheduler.tick();
        expect(runs.map((item) => item.id), <String>['due']);
        final stored = await store.byId('due');
        expect(stored!.lastRunAt, clock);
        expect(stored.nextRunAt, DateTime(2027, 1, 4, 10, 30));
        // Повторный tick до следующего срока не запускает повторно.
        await scheduler.tick();
        expect(runs, hasLength(1));
      },
    );

    test('выключенные и будущие расписания не запускаются', () async {
      await store.upsert(
        schedule(
          id: 'disabled',
          enabled: false,
          nextRunAt: DateTime(2027, 1, 4, 9),
        ),
      );
      await store.upsert(
        schedule(id: 'future', nextRunAt: DateTime(2027, 1, 4, 11)),
      );
      final scheduler = makeScheduler();
      await scheduler.tick();
      expect(runs, isEmpty);
      expect(await scheduler.nextDue(), DateTime(2027, 1, 4, 11));
    });

    test(
      'ошибка callback логируется и не приводит к повторному долблению',
      () async {
        clock = DateTime(2027, 1, 4, 10, 20);
        await store.upsert(
          schedule(id: 'broken', nextRunAt: DateTime(2027, 1, 4, 10, 15)),
        );
        onRun = (schedule) async {
          runs.add(schedule);
          throw StateError('сбой запуска');
        };
        final scheduler = makeScheduler();
        await scheduler.start();
        expect(runs, hasLength(1));
        final stored = await store.byId('broken');
        expect(stored!.lastRunAt, clock);
        expect(stored.nextRunAt, DateTime(2027, 1, 4, 10, 30));
        // Планировщик продолжает работать, повторного вызова нет.
        await scheduler.tick();
        expect(runs, hasLength(1));
        expect(scheduler.isRunning, isTrue);
        expect(timers.activeTimers, hasLength(1));
        scheduler.dispose();
      },
    );

    test('таймер: срабатывание запускает расписание и перепланирует', () async {
      await store.upsert(schedule(cron: '0 6 * * 1-5'));
      final scheduler = makeScheduler();
      await scheduler.start();
      final first = timers.latest!;
      expect(first.duration, const Duration(hours: 20));
      final stored = await store.byId('s1');
      expect(stored!.nextRunAt, DateTime(2027, 1, 5, 6));

      // Переводим часы на момент срабатывания и «срабатываем» таймером.
      clock = DateTime(2027, 1, 5, 6);
      first.fire();
      await _waitFor(
        () => runs.isNotEmpty && timers.activeTimers.isNotEmpty,
        reason: 'таймер не запустил расписание',
      );
      expect(runs.single.id, 's1');
      final updated = await store.byId('s1');
      expect(updated!.lastRunAt, clock);
      expect(updated.nextRunAt, DateTime(2027, 1, 6, 6));
      expect(timers.latest!.duration, const Duration(hours: 24));
      scheduler.dispose();
    });

    test('stop отменяет таймер и прекращает запуски', () async {
      clock = DateTime(2027, 1, 4, 10, 20);
      await store.upsert(
        schedule(id: 'due', nextRunAt: DateTime(2027, 1, 4, 10, 15)),
      );
      final scheduler = makeScheduler();
      await scheduler.start();
      expect(runs, hasLength(1));
      scheduler.stop();
      expect(scheduler.isRunning, isFalse);
      expect(timers.activeTimers, isEmpty);
      clock = DateTime(2027, 1, 4, 12);
      await scheduler.refresh();
      expect(runs, hasLength(1));
      expect(timers.timers.where((timer) => timer.isActive), isEmpty);
    });

    test(
      'runNow запускает вручную, обновляет lastRunAt и пробрасывает ошибку',
      () async {
        await store.upsert(
          schedule(id: 'manual', nextRunAt: DateTime(2027, 1, 5, 6)),
        );
        final scheduler = makeScheduler();
        await scheduler.runNow((await store.byId('manual'))!);
        expect(runs.map((item) => item.id), <String>['manual']);
        final stored = await store.byId('manual');
        expect(stored!.lastRunAt, clock);
        expect(stored.nextRunAt, DateTime(2027, 1, 5, 6));

        onRun = (schedule) async {
          throw StateError('нет движка');
        };
        await expectLater(scheduler.runNow(stored), throwsA(isA<StateError>()));
        expect((await store.byId('manual'))!.lastRunAt, clock);
      },
    );

    test('некорректный cron в хранилище не роняет tick', () async {
      await db.setSetting(
        PipelineScheduleStore.settingsKey,
        '[{"id":"bad","name":"Плохое","pipelineId":"p1","cron":"99 * * * *",'
        '"enabled":true,"createdAt":"2027-01-01T00:00:00",'
        '"nextRunAt":"2027-01-04T09:00:00"}]',
      );
      final scheduler = makeScheduler();
      await scheduler.tick();
      expect(runs, isEmpty);
      final stored = await store.byId('bad');
      expect(stored, isNotNull);
      expect(stored!.nextRunAt, isNull);
    });

    test('nextDue выбирает ближайшее включённое расписание', () async {
      await store.upsert(
        schedule(id: 'late', nextRunAt: DateTime(2027, 1, 4, 12)),
      );
      await store.upsert(
        schedule(id: 'early', nextRunAt: DateTime(2027, 1, 4, 11)),
      );
      await store.upsert(
        schedule(
          id: 'off',
          enabled: false,
          nextRunAt: DateTime(2027, 1, 4, 10, 30),
        ),
      );
      final scheduler = makeScheduler();
      expect(await scheduler.nextDue(), DateTime(2027, 1, 4, 11));
    });

    test('CronSchedule используется для расчёта после due', () async {
      clock = DateTime(2027, 1, 8, 7); // пятница
      await store.upsert(
        schedule(
          id: 'weekday',
          cron: '0 6 * * 1-5',
          nextRunAt: DateTime(2027, 1, 8, 6),
        ),
      );
      final scheduler = makeScheduler();
      await scheduler.tick();
      final stored = await store.byId('weekday');
      expect(
        stored!.nextRunAt,
        CronSchedule.parse('0 6 * * 1-5').nextAfter(clock),
      );
      expect(stored.nextRunAt, DateTime(2027, 1, 11, 6));
    });
  });
}
