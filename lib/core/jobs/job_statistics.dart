/// Расширенная агрегированная статистика по заданиям очереди.
///
/// Используется экраном статистики (обработанные файлы, экономия дискового
/// пространства, средняя длительность и скорость). Счётчики статусов считаются
/// по всем строкам `jobs`; байты, длительность и скорость — только по успешным
/// заданиям (`done`), чтобы ошибки и отмены не искажали показатели.
class JobStatistics {
  const JobStatistics({
    this.total = 0,
    this.queued = 0,
    this.running = 0,
    this.paused = 0,
    this.done = 0,
    this.failed = 0,
    this.cancelled = 0,
    this.totalBytesIn = 0,
    this.totalBytesOut = 0,
    this.savedBytes = 0,
    this.totalDurationMs = 0,
    this.averageDurationMs = 0,
    this.averageBytesPerSecond = 0,
    this.lastCompletedAt,
  });

  /// Всего заданий в истории.
  final int total;

  /// Задания в ожидании, выполнении и на паузе.
  final int queued;
  final int running;
  final int paused;

  /// Завершённые задания по статусам.
  final int done;
  final int failed;
  final int cancelled;

  /// Суммарный входной и выходной объём успешных заданий (байты).
  final int totalBytesIn;
  final int totalBytesOut;

  /// Экономия дискового пространства: `max(0, totalBytesIn - totalBytesOut)`.
  final int savedBytes;

  /// Суммарная длительность успешных заданий (мс).
  final int totalDurationMs;

  /// Средняя длительность успешного задания (мс); `0`, если успешных нет.
  final double averageDurationMs;

  /// Средняя скорость записи результатов (байт/с) по успешным заданиям с
  /// положительной длительностью и ненулевым выходным объёмом.
  final double averageBytesPerSecond;

  /// Время последнего успешного завершения (мс с эпохи), если есть.
  final int? lastCompletedAt;

  bool get isEmpty => total == 0;

  /// Доля успешных заданий в процентах (0..100).
  double get successPercent => total > 0 ? done / total * 100.0 : 0.0;

  Map<String, Object?> toJson() => <String, Object?>{
    'total': total,
    'queued': queued,
    'running': running,
    'paused': paused,
    'done': done,
    'failed': failed,
    'cancelled': cancelled,
    'total_bytes_in': totalBytesIn,
    'total_bytes_out': totalBytesOut,
    'saved_bytes': savedBytes,
    'total_duration_ms': totalDurationMs,
    'average_duration_ms': averageDurationMs,
    'average_bytes_per_second': averageBytesPerSecond,
    'last_completed_at': lastCompletedAt,
  };

  factory JobStatistics.fromJson(Map<String, Object?> json) {
    int intOf(String key) {
      final raw = json[key];
      if (raw is int) return raw;
      if (raw is num) return raw.toInt();
      if (raw is String) return int.tryParse(raw.trim()) ?? 0;
      return 0;
    }

    double doubleOf(String key) {
      final raw = json[key];
      if (raw is num) return raw.toDouble();
      if (raw is String) return double.tryParse(raw.trim()) ?? 0;
      return 0;
    }

    final lastRaw = json['last_completed_at'];
    final lastCompletedAt = switch (lastRaw) {
      int value => value,
      num value => value.toInt(),
      String value => int.tryParse(value.trim()),
      _ => null,
    };
    return JobStatistics(
      total: intOf('total'),
      queued: intOf('queued'),
      running: intOf('running'),
      paused: intOf('paused'),
      done: intOf('done'),
      failed: intOf('failed'),
      cancelled: intOf('cancelled'),
      totalBytesIn: intOf('total_bytes_in'),
      totalBytesOut: intOf('total_bytes_out'),
      savedBytes: intOf('saved_bytes'),
      totalDurationMs: intOf('total_duration_ms'),
      averageDurationMs: doubleOf('average_duration_ms'),
      averageBytesPerSecond: doubleOf('average_bytes_per_second'),
      lastCompletedAt: lastCompletedAt,
    );
  }
}
