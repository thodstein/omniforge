import 'dart:convert';
import 'dart:io';

import '../../core/error/app_exception.dart';
import '../../core/process/cancellation.dart';
import '../base_engine.dart';

/// Тип дорожки медиафайла (соответствует `codec_type` в выводе ffprobe).
enum MediaStreamKind { video, audio, subtitle, data, other }

/// Ошибка неподдерживаемого формата/кодека медиа (например, отсутствующего
/// в текущей сборке FFmpeg).
class MediaFormatException extends EngineException {
  const MediaFormatException(super.message, {super.cause, super.exitCode});
}

/// Ошибка разбора/получения метаданных ffprobe.
class MediaProbeException extends EngineException {
  const MediaProbeException(super.message, {super.cause});
}

/// Информация об одном потоке (дорожке) медиафайла.
class MediaStreamInfo {
  const MediaStreamInfo({
    required this.index,
    required this.kind,
    required this.codecName,
    this.codecLongName,
    this.width,
    this.height,
    this.fps,
    this.channels,
    this.sampleRate,
    this.bitRate,
    this.language,
    this.attachedPic = false,
    this.disposition = const <String, int>{},
    this.tags = const <String, String>{},
    this.duration,
  });

  final int index;
  final MediaStreamKind kind;
  final String codecName;
  final String? codecLongName;

  /// Ширина/высота видеоизображения (для `video`).
  final int? width;
  final int? height;

  /// Частота кадров (для `video`), вычисленная из `avg_frame_rate`/`r_frame_rate`.
  final double? fps;

  /// Число каналов и частота дискретизации (для `audio`).
  final int? channels;
  final int? sampleRate;

  /// Битрейт потока в бит/с.
  final int? bitRate;

  /// Язык дорожки из тегов (`rus`, `eng`, ...), если указан.
  final String? language;

  /// Кадр-обложка (встроенное изображение в аудиофайле, `disposition.attached_pic`).
  final bool attachedPic;

  /// Полная карта `disposition` из ffprobe.
  final Map<String, int> disposition;
  final Map<String, String> tags;
  final Duration? duration;

  bool get isVideo => kind == MediaStreamKind.video;
  bool get isAudio => kind == MediaStreamKind.audio;
  bool get isSubtitle => kind == MediaStreamKind.subtitle;

  Map<String, Object?> toJson() => <String, Object?>{
    'index': index,
    'kind': kind.name,
    'codec_name': codecName,
    if (codecLongName != null) 'codec_long_name': codecLongName,
    if (width != null) 'width': width,
    if (height != null) 'height': height,
    if (fps != null) 'fps': fps,
    if (channels != null) 'channels': channels,
    if (sampleRate != null) 'sample_rate': sampleRate,
    if (bitRate != null) 'bit_rate': bitRate,
    if (language != null) 'language': language,
    'attached_pic': attachedPic,
    'disposition': disposition,
    'tags': tags,
    if (duration != null) 'duration_ms': duration!.inMilliseconds,
  };
}

/// Глава медиафайла (`-show_chapters`).
class MediaChapterInfo {
  const MediaChapterInfo({
    required this.index,
    this.start,
    this.end,
    this.title,
    this.tags = const <String, String>{},
  });

  final int index;
  final Duration? start;
  final Duration? end;
  final String? title;
  final Map<String, String> tags;

  Map<String, Object?> toJson() => <String, Object?>{
    'index': index,
    if (start != null) 'start_ms': start!.inMilliseconds,
    if (end != null) 'end_ms': end!.inMilliseconds,
    if (title != null) 'title': title,
    'tags': tags,
  };
}

/// Результат анализа медиафайла через `ffprobe`.
class MediaProbe {
  const MediaProbe({
    required this.formatName,
    this.formatLongName,
    this.duration,
    this.sizeBytes,
    this.bitRate,
    this.startTime,
    this.streams = const <MediaStreamInfo>[],
    this.chapters = const <MediaChapterInfo>[],
    this.tags = const <String, String>{},
  });

  final String formatName;
  final String? formatLongName;
  final Duration? duration;
  final int? sizeBytes;
  final int? bitRate;
  final Duration? startTime;
  final List<MediaStreamInfo> streams;
  final List<MediaChapterInfo> chapters;
  final Map<String, String> tags;

  List<MediaStreamInfo> streamsOf(MediaStreamKind kind) =>
      streams.where((stream) => stream.kind == kind).toList(growable: false);

  List<MediaStreamInfo> get videoStreams => streamsOf(MediaStreamKind.video);
  List<MediaStreamInfo> get audioStreams => streamsOf(MediaStreamKind.audio);
  List<MediaStreamInfo> get subtitleStreams =>
      streamsOf(MediaStreamKind.subtitle);

  /// Встроенная обложка (attached_pic), если есть.
  MediaStreamInfo? get coverStream {
    for (final stream in streams) {
      if (stream.isVideo && stream.attachedPic) return stream;
    }
    return null;
  }

  /// Основной видеопоток (не обложка).
  MediaStreamInfo? get videoStream {
    for (final stream in streams) {
      if (stream.isVideo && !stream.attachedPic) return stream;
    }
    return null;
  }

  MediaStreamInfo? get audioStream {
    for (final stream in streams) {
      if (stream.isAudio) return stream;
    }
    return null;
  }

  bool get hasCoverArt => coverStream != null;
  bool get hasVideo => videoStream != null;
  bool get hasAudio => audioStream != null;
  bool get hasSubtitles => subtitleStreams.isNotEmpty;

  double? get durationSeconds {
    final value = duration;
    if (value == null || value.inMilliseconds <= 0) return null;
    return value.inMilliseconds / 1000.0;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'format_name': formatName,
    if (formatLongName != null) 'format_long_name': formatLongName,
    if (duration != null) 'duration_ms': duration!.inMilliseconds,
    if (sizeBytes != null) 'size_bytes': sizeBytes,
    if (bitRate != null) 'bit_rate': bitRate,
    if (startTime != null) 'start_time_ms': startTime!.inMilliseconds,
    'streams': streams.map((stream) => stream.toJson()).toList(growable: false),
    'chapters': chapters
        .map((chapter) => chapter.toJson())
        .toList(growable: false),
    'tags': tags,
  };
}

/// Результат сжатия медиафайла до целевого размера.
class MediaCompressResult {
  const MediaCompressResult({
    required this.file,
    required this.targetBytes,
    required this.actualBytes,
    required this.attempts,
    this.videoBitrateKbps,
    this.audioBitrateKbps,
  });

  final File file;
  final int targetBytes;
  final int actualBytes;

  /// Итоговый битрейт видео (для видеофайлов); `null` при сжатии аудио.
  final int? videoBitrateKbps;

  /// Итоговый битрейт аудио, если он использовался.
  final int? audioBitrateKbps;

  /// Число выполненных попыток кодирования (полный проход/2-pass цикл).
  final int attempts;

  bool get withinTarget => actualBytes <= targetBytes;

  double get ratioToTarget => targetBytes > 0 ? actualBytes / targetBytes : 0;

  Map<String, Object?> toJson() => <String, Object?>{
    'file': file.path,
    'target_bytes': targetBytes,
    'actual_bytes': actualBytes,
    'video_bitrate_kbps': videoBitrateKbps,
    'audio_bitrate_kbps': audioBitrateKbps,
    'attempts': attempts,
  };
}

/// Дополнительные параметры конвертации сверх [MediaEngine.convert]:
/// частота кадров видео (`-r`) и частота дискретизации аудио (`-ar`).
///
/// Вынесены в отдельный интерфейс, чтобы не менять базовый контракт
/// [MediaEngine] и не ломать альтернативные реализации; `convert.file`
/// проверяет поддержку до запуска движка и сообщает понятную ошибку.
abstract interface class MediaConvertTuningSupport {
  Future<File> convertWithTuning(
    File source,
    File target, {
    String? videoCodec,
    String? audioCodec,
    int? crf,
    String? preset,
    int? audioBitrateKbps,
    int? width,
    int? height,
    bool copyVideo = false,
    bool copyAudio = false,
    Duration? start,
    Duration? duration,
    bool fastStart = true,
    double? frameRate,
    int? sampleRate,
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  });
}

/// Возможность движка сообщить о наличии конкретных энкодеров FFmpeg.
///
/// Вынесена в отдельный интерфейс, чтобы не менять контракт [MediaEngine]
/// и не ломать альтернативные реализации; [FfmpegMediaEngine] кэширует
/// разобранный список `ffmpeg -encoders`. Используется для ранней проверки
/// H.266/VVC (`libvvenc`) до запуска кодирования.
abstract interface class MediaEncoderCapabilitySupport {
  /// Доступен ли энкодер [encoderName] в установленной сборке FFmpeg
  /// (например, `libvvenc`).
  Future<bool> supportsEncoder(String encoderName, {CancellationToken? cancel});
}

/// Контракт медиа-движка (Windows — FFmpeg/FFprobe CLI).
///
/// Все операции пишут результат строго в [target]; исходный файл не изменяется.
/// Имя медиа-анализа — [probeMedia], поскольку [ProcessingEngineAdapter.probe]
/// уже занято health-check-методом адаптера без параметров.
abstract class MediaEngine implements ProcessingEngineAdapter {
  bool get isInstalled;

  /// Анализирует файл через `ffprobe` (формат, длительность, потоки, главы).
  Future<MediaProbe> probeMedia(File file, {CancellationToken? cancel});

  /// Конвертирует медиафайл в [target].
  ///
  /// Кодеки можно задать явно ([videoCodec]/[audioCodec]) либо псевдо-целью
  /// в имени файла (`video.h265.mp4`, `video.h266.mp4`, `video.h266.mkv`,
  /// `video.av1.mp4`, `audio.3cx.wav`). H.266/VVC кодируется через
  /// `libvvenc` (`-pix_fmt yuv420p10le`, пресеты `faster`…`slower`,
  /// качество через `-qp`).
  Future<File> convert(
    File source,
    File target, {
    String? videoCodec,
    String? audioCodec,
    int? crf,
    String? preset,
    int? audioBitrateKbps,
    int? width,
    int? height,
    bool copyVideo = false,
    bool copyAudio = false,
    Duration? start,
    Duration? duration,
    bool fastStart = true,
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  });

  /// Извлекает аудиодорожку в аудиофайл [target].
  Future<File> extractAudio(
    File source,
    File target, {
    String? codec,
    int? bitrateKbps,
    bool copy = false,
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  });

  /// Обрезает файл с [start] до [end] (по умолчанию — до конца файла).
  ///
  /// При [streamCopy] выполняется быстрое копирование потоков без пересчёта;
  /// если контейнер несовместим и [reencodeIfNeeded] истинно — выполняется
  /// точная перекодировка.
  Future<File> trim(
    File source,
    File target, {
    required Duration start,
    Duration? end,
    bool streamCopy = true,
    bool reencodeIfNeeded = true,
    String? videoCodec,
    String? audioCodec,
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  });

  /// Нормализует громкость по EBU R128 (`loudnorm=I=...:TP=...:LRA=...`).
  Future<File> normalizeLoudness(
    File source,
    File target, {
    double integratedLufs = -16.0,
    double truePeak = -1.5,
    double lra = 11.0,
    String? audioCodec,
    int? bitrateKbps,
    bool copyVideo = true,
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  });

  /// Сжимает видео (2-pass libx264) или аудио (CBR) до размера ≤ [targetBytes].
  Future<MediaCompressResult> compressToSize(
    File source,
    File target, {
    required int targetBytes,
    int? audioBitrateKbps = 96,
    bool twoPass = true,
    bool allowSinglePassFallback = true,
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  });

  /// Извлекает [count] кадров равномерно по длительности в [outputDir].
  ///
  /// Имена файлов — `frame_001.<format>`, `frame_002.<format>`, ...
  Future<List<File>> extractFrames(
    File source,
    Directory outputDir, {
    int count = 4,
    Duration? start,
    Duration? end,
    int? width,
    String format = 'jpg',
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  });

  /// Извлекает обложку (attached_pic аудио) либо первый кадр видео.
  Future<File> extractCover(
    File source,
    File target, {
    CancellationToken? cancel,
  });
}

/* ------------------------------------------------------------------ parsing */

int? _asInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim());
  return null;
}

double? _asDouble(Object? value) {
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value.trim());
  return null;
}

Duration? _asDuration(Object? value) {
  final seconds = _asDouble(value);
  if (seconds == null || !seconds.isFinite || seconds < 0) return null;
  return Duration(microseconds: (seconds * 1000000).round());
}

Map<String, String> _asTags(Object? raw) {
  if (raw is! Map) return const <String, String>{};
  final result = <String, String>{};
  raw.forEach((Object? key, Object? value) {
    if (key == null || value == null) return;
    final text = value is String ? value : value.toString();
    result['$key'] = text;
  });
  return result;
}

Map<String, int> _asDisposition(Object? raw) {
  if (raw is! Map) return const <String, int>{};
  final result = <String, int>{};
  raw.forEach((Object? key, Object? value) {
    if (key == null || value == null) return;
    final parsed = _asInt(value);
    if (parsed != null) result['$key'] = parsed;
  });
  return result;
}

double? _asFrameRate(Object? raw) {
  if (raw is! String) return null;
  final text = raw.trim();
  if (text.isEmpty || text == '0/0') return null;
  final slash = text.indexOf('/');
  if (slash < 0) {
    final value = double.tryParse(text);
    return (value == null || value <= 0) ? null : value;
  }
  final numerator = double.tryParse(text.substring(0, slash).trim());
  final denominator = double.tryParse(text.substring(slash + 1).trim());
  if (numerator == null ||
      denominator == null ||
      numerator <= 0 ||
      denominator <= 0) {
    return null;
  }
  return numerator / denominator;
}

MediaStreamKind _parseStreamKind(Object? raw) {
  switch ('${raw ?? ''}'.trim().toLowerCase()) {
    case 'video':
      return MediaStreamKind.video;
    case 'audio':
      return MediaStreamKind.audio;
    case 'subtitle':
      return MediaStreamKind.subtitle;
    case 'data':
      return MediaStreamKind.data;
    default:
      return MediaStreamKind.other;
  }
}

MediaStreamInfo _parseStream(Map<Object?, Object?> raw, int fallbackIndex) {
  final kind = _parseStreamKind(raw['codec_type']);
  final tags = _asTags(raw['tags']);
  final disposition = _asDisposition(raw['disposition']);
  final language = tags['language']?.trim();
  final fps = kind == MediaStreamKind.video
      ? (_asFrameRate(raw['avg_frame_rate']) ??
            _asFrameRate(raw['r_frame_rate']))
      : null;
  final codec = raw['codec_name']?.toString().trim();
  final tag = raw['codec_tag_string']?.toString().trim();
  return MediaStreamInfo(
    index: _asInt(raw['index']) ?? fallbackIndex,
    kind: kind,
    codecName: (codec == null || codec.isEmpty)
        ? ((tag == null || tag.isEmpty) ? 'unknown' : tag)
        : codec,
    codecLongName: raw['codec_long_name']?.toString(),
    width: _asInt(raw['width']),
    height: _asInt(raw['height']),
    fps: fps,
    channels: _asInt(raw['channels']),
    sampleRate: _asInt(raw['sample_rate']),
    bitRate: _asInt(raw['bit_rate']),
    language: (language == null || language.isEmpty) ? null : language,
    attachedPic: (disposition['attached_pic'] ?? 0) != 0,
    disposition: disposition,
    tags: tags,
    duration: _asDuration(raw['duration']),
  );
}

MediaChapterInfo _parseChapter(Map<Object?, Object?> raw, int fallbackIndex) {
  final tags = _asTags(raw['tags']);
  final title = tags['title'];
  return MediaChapterInfo(
    index: _asInt(raw['id']) ?? _asInt(raw['index']) ?? fallbackIndex,
    start: _asDuration(raw['start_time']),
    end: _asDuration(raw['end_time']),
    title: (title == null || title.isEmpty) ? null : title,
    tags: tags,
  );
}

/// Разбирает JSON-вывод `ffprobe -print_format json -show_format -show_streams
/// -show_chapters`. Устойчив к отсутствующим и необязательным полям.
MediaProbe parseFfprobeJson(String jsonText, {int? fallbackSizeBytes}) {
  final Object? decoded;
  try {
    decoded = jsonDecode(jsonText);
  } on FormatException catch (error) {
    throw MediaProbeException(
      'Не удалось разобрать JSON ffprobe: ${error.message}',
      cause: error,
    );
  }
  if (decoded is! Map) {
    throw const MediaProbeException(
      'Некорректный ответ ffprobe: ожидался JSON-объект.',
    );
  }
  final root = decoded.cast<Object?, Object?>();
  final formatRaw = root['format'];
  final streamsRaw = root['streams'];
  final chaptersRaw = root['chapters'];
  if (formatRaw is! Map && streamsRaw is! List) {
    throw const MediaProbeException(
      'Ответ ffprobe не содержит ни format, ни streams.',
    );
  }
  final format = formatRaw is Map
      ? formatRaw.cast<Object?, Object?>()
      : const <Object?, Object?>{};

  final streams = <MediaStreamInfo>[];
  if (streamsRaw is List) {
    for (var i = 0; i < streamsRaw.length; i++) {
      final item = streamsRaw[i];
      if (item is Map) {
        streams.add(_parseStream(item.cast<Object?, Object?>(), i));
      }
    }
  }
  final chapters = <MediaChapterInfo>[];
  if (chaptersRaw is List) {
    for (var i = 0; i < chaptersRaw.length; i++) {
      final item = chaptersRaw[i];
      if (item is Map) {
        chapters.add(_parseChapter(item.cast<Object?, Object?>(), i));
      }
    }
  }

  var duration = _asDuration(format['duration']);
  if (duration == null) {
    for (final stream in streams) {
      final candidate = stream.duration;
      if (candidate != null && (duration == null || candidate > duration)) {
        duration = candidate;
      }
    }
  }

  final formatName = format['format_name']?.toString().trim() ?? '';
  final formatLong = format['format_long_name']?.toString().trim();
  return MediaProbe(
    formatName: formatName,
    formatLongName: (formatLong == null || formatLong.isEmpty)
        ? null
        : formatLong,
    duration: duration,
    sizeBytes: _asInt(format['size']) ?? fallbackSizeBytes,
    bitRate: _asInt(format['bit_rate']),
    startTime: _asDuration(format['start_time']),
    streams: List<MediaStreamInfo>.unmodifiable(streams),
    chapters: List<MediaChapterInfo>.unmodifiable(chapters),
    tags: Map<String, String>.unmodifiable(_asTags(format['tags'])),
  );
}
