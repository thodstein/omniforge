/// Парсер прогресса FFmpeg по строкам вида `frame= ... time=00:00:12.34 ...`.
///
/// Используется как [ProgressParser] для [ProcessRequest]/[EngineRequest].
class FfmpegProgressParser {
  FfmpegProgressParser({required this.duration});

  /// Полная длительность обрабатываемого медиа.
  final Duration duration;

  static final RegExp _timePattern = RegExp(
    r'time=(\d+):(\d+):(\d+(?:\.\d+)?)',
  );
  static final RegExp _durationPattern = RegExp(
    r'Duration:\s*(\d+):(\d+):(\d+(?:\.\d+)?)',
  );

  /// Возвращает процент 0..100 или `null`, если в строке нет времени.
  double? parse(String line) {
    final match = _timePattern.firstMatch(line);
    if (match == null) return null;
    final hours = int.parse(match.group(1)!);
    final minutes = int.parse(match.group(2)!);
    final seconds = double.parse(match.group(3)!);
    final current = Duration(
      milliseconds: ((hours * 3600 + minutes * 60 + seconds) * 1000).round(),
    );
    final totalMs = duration.inMilliseconds;
    if (totalMs <= 0) return null;
    final percent = current.inMilliseconds / totalMs * 100.0;
    return percent.clamp(0, 100).toDouble();
  }

  /// Извлекает длительность из вывода `ffprobe`/`ffmpeg` (`Duration: 00:01:23.45`).
  static Duration? parseDuration(String output) {
    final match = _durationPattern.firstMatch(output);
    if (match == null) return null;
    final hours = int.parse(match.group(1)!);
    final minutes = int.parse(match.group(2)!);
    final seconds = double.parse(match.group(3)!);
    return Duration(
      milliseconds: ((hours * 3600 + minutes * 60 + seconds) * 1000).round(),
    );
  }
}
