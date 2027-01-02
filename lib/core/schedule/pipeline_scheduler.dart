import 'dart:async';

import '../logging/app_logger.dart';
import 'cron_schedule.dart';
import 'schedule_store.dart';

/// Фабрика таймеров (подменяется в тестах).
typedef SchedulerTimerFactory = Timer Function(
  Duration duration,
  void Function() callback,
);

/// Планировщик запусков сохранённых пайплайнов по cron-расписаниям.
///
/// Хранит `lastRunAt`/`nextRunAt` в [PipelineScheduleStore], по таймеру
/// вызывает [tick]. Ошибка запуска одного расписания не останавливает
/// планировщик: она журналируется, а `nextRunAt` пересчитывается вперёд,
/// чтобы не было повторных попыток на каждом тике.
class PipelineScheduler {
  PipelineScheduler({
    required this.store,
    required this.onRun,
    DateTime Function()? now,
    SchedulerTimerFactory? timerFactory,
  }) : _now = now ?? DateTime.now,
       _timerFactory = timerFactory ?? Timer.new;

  final PipelineScheduleStore store;

  /// Запуск расписания (в production — постановка `pipeline.run` в очередь).
  final Future<void> Function(PipelineSchedule schedule) onRun;

  final DateTime Function() _now;
  final SchedulerTimerFactory _timerFactory;

  Timer? _timer;
  bool _running = false;
  bool _ticking = false;
  bool _disposed = false;

  /// Текущее время планировщика (инъекция часов для тестов).
  DateTime get now => _now();

  /// Запущен ли планировщик.
  bool get isRunning => _running;

  /// Запускает планировщик: выполняет начальный [tick] и планирует таймер.
  Future<void> start() async {
    if (_disposed || _running) return;
    _running = true;
    try {
      await tick();
    } on Object catch (error) {
      AppLogger.warn(
        'schedule',
        'Ошибка начального тика планировщика: ${error.runtimeType}',
      );
    }
    if (!_running || _disposed) return;
    await _scheduleTimer();
  }

  /// Останавливает планировщик и отменяет таймер.
  void stop() {
    _running = false;
    _timer?.cancel();
    _timer = null;
  }

  /// Освобождает ресурсы планировщика.
  void dispose() {
    _disposed = true;
    stop();
  }

  /// Перечитывает расписания, выполняет [tick] и перепланирует таймер.
  Future<void> refresh() async {
    if (_disposed || !_running) return;
    await tick();
    if (!_running || _disposed) return;
    await _scheduleTimer();
  }

  /// Обрабатывает все расписания, у которых наступило время запуска.
  ///
  /// Для включённых расписаний без `nextRunAt` вычисляет ближайший запуск и
  /// сохраняет его (без немедленного выполнения). Для просроченных
  /// (`nextRunAt <= now`) вызывает [onRun], затем обновляет `lastRunAt` и
  /// `nextRunAt` даже при ошибке запуска.
  Future<void> tick() async {
    if (_disposed || _ticking) return;
    _ticking = true;
    try {
      final now = _now();
      final schedules = await store.list();
      for (final schedule in schedules) {
        if (_disposed) return;
        if (!schedule.enabled) continue;
        final cron = _parseScheduleCron(schedule);
        if (cron == null) {
          if (schedule.nextRunAt != null) {
            await _safeUpdate(schedule.id, clearNextRunAt: true);
          }
          continue;
        }

        final nextRunAt = schedule.nextRunAt;
        if (nextRunAt == null) {
          final next = cron.tryNextAfter(now);
          if (next == null) {
            AppLogger.warn(
              'schedule',
              'Расписание «${schedule.id}» не имеет ближайших срабатываний.',
            );
          }
          await _safeUpdate(
            schedule.id,
            nextRunAt: next,
            clearNextRunAt: next == null,
          );
          continue;
        }
        if (nextRunAt.isAfter(now)) continue;

        DateTime? next;
        try {
          next = cron.tryNextAfter(now);
        } on Object catch (error) {
          AppLogger.warn(
            'schedule',
            'Не удалось вычислить следующий запуск «${schedule.id}»: '
                '${error.runtimeType}',
          );
          next = null;
        }
        try {
          await onRun(schedule);
        } on Object catch (error) {
          AppLogger.warn(
            'schedule',
            'Не удалось запустить расписание «${schedule.id}»: '
                '${error.runtimeType}: $error',
          );
        }
        await _safeUpdate(
          schedule.id,
          lastRunAt: now,
          nextRunAt: next,
          clearNextRunAt: next == null,
        );
      }
    } finally {
      _ticking = false;
    }
  }

  /// Немедленный ручной запуск расписания (кнопка «Запустить сейчас»).
  ///
  /// Ошибка [onRun] пробрасывается вызывающему; при успехе обновляется
  /// `lastRunAt` и (при отсутствии) `nextRunAt`.
  Future<void> runNow(PipelineSchedule schedule) async {
    final now = _now();
    await onRun(schedule);
    DateTime? next = schedule.nextRunAt;
    if (next == null && schedule.enabled) {
      try {
        next = CronSchedule.parse(schedule.cron).tryNextAfter(now);
      } on FormatException catch (error) {
        AppLogger.warn(
          'schedule',
          'Расписание «${schedule.id}» содержит некорректный cron: '
              '${error.message}',
        );
      }
    }
    await _safeUpdate(
      schedule.id,
      lastRunAt: now,
      nextRunAt: next,
      clearNextRunAt: next == null && schedule.enabled,
    );
  }

  /// Ближайшее время запуска среди включённых расписаний или `null`.
  Future<DateTime?> nextDue() async {
    final schedules = await store.list();
    DateTime? earliest;
    for (final schedule in schedules) {
      if (!schedule.enabled) continue;
      final next = schedule.nextRunAt;
      if (next == null) continue;
      if (earliest == null || next.isBefore(earliest)) earliest = next;
    }
    return earliest;
  }

  CronSchedule? _parseScheduleCron(PipelineSchedule schedule) {
    try {
      return CronSchedule.parse(schedule.cron);
    } on FormatException catch (error) {
      AppLogger.warn(
        'schedule',
        'Расписание «${schedule.id}» пропущено: ${error.message}',
      );
      return null;
    }
  }

  Future<void> _safeUpdate(
    String id, {
    DateTime? lastRunAt,
    DateTime? nextRunAt,
    bool clearNextRunAt = false,
  }) async {
    try {
      await store.updateRunState(
        id,
        lastRunAt: lastRunAt,
        nextRunAt: nextRunAt,
        clearNextRunAt: clearNextRunAt,
      );
    } on Object catch (error) {
      AppLogger.warn(
        'schedule',
        'Не удалось сохранить состояние расписания «$id»: '
            '${error.runtimeType}',
      );
    }
  }

  Future<void> _scheduleTimer() async {
    _timer?.cancel();
    _timer = null;
    if (!_running || _disposed) return;
    final due = await _resolveNextDue();
    if (!_running || _disposed) return;
    if (due == null) return;
    var delay = due.difference(_now());
    if (delay < const Duration(seconds: 1)) {
      delay = const Duration(seconds: 1);
    }
    _timer = _timerFactory(delay, () {
      _timer = null;
      unawaited(_onTimer());
    });
  }

  Future<DateTime?> _resolveNextDue() async {
    try {
      return await nextDue();
    } on Object catch (error) {
      AppLogger.warn(
        'schedule',
        'Не удалось определить ближайший запуск: ${error.runtimeType}',
      );
      return null;
    }
  }

  Future<void> _onTimer() async {
    if (!_running || _disposed) return;
    try {
      await tick();
    } on Object catch (error) {
      AppLogger.warn(
        'schedule',
        'Ошибка тика планировщика: ${error.runtimeType}',
      );
    }
    if (!_running || _disposed) return;
    await _scheduleTimer();
  }
}
