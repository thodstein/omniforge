import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/error/app_exception.dart';
import 'media_engine.dart';

/// Глобальные аргументы FFmpeg: тихий вывод, без интерактива, перезапись,
/// машиночитаемый прогресс в stdout (`out_time=...`, разбирается
/// `FfmpegProgressParser`).
const List<String> kFfmpegGlobalArgs = <String>[
  '-hide_banner',
  '-loglevel',
  'error',
  '-nostdin',
  '-y',
  '-progress',
  'pipe:1',
  '-nostats',
];

/// Видеоконтейнеры, поддерживаемые на уровне рецептов движка.
const Set<String> kMediaVideoContainers = <String>{
  'mp4',
  'm4v',
  'mov',
  'mkv',
  'webm',
  'avi',
  'flv',
  'ts',
  'mts',
  'm2ts',
  '3gp',
  '3g2',
  'mpg',
  'mpeg',
  'ogv',
  'wmv',
};

/// Аудиоконтейнеры (без составного пресета `3cx.wav`).
const Set<String> kMediaAudioContainers = <String>{
  'mp3',
  'm4a',
  'm4b',
  'aac',
  'wav',
  'flac',
  'ogg',
  'oga',
  'opus',
  'aiff',
  'aif',
  'wma',
  'amr',
};

/// Форматы изображений, в которые можно конвертировать медиапоток.
const Set<String> kMediaImageContainers = <String>{
  'jpg',
  'jpeg',
  'png',
  'webp',
  'bmp',
  'ico',
  'tiff',
  'tif',
};

/// Растровые форматы, поддерживаемые для кадров и обложек.
const Set<String> kMediaStillImageFormats = <String>{
  'jpg',
  'png',
  'webp',
  'bmp',
};

/// Аудиоформаты, в которые ConvertX переносит встроенную обложку (`attached_pic`).
const Set<String> kMediaAudioFormatsWithCover = <String>{
  'm4a',
  'm4b',
  'mp3',
  'flac',
  'ogg',
};

/// Фильтр FFmpeg для ICO: ограничение 256×256 с сохранением пропорций
/// (рецепт ConvertX; кавычки — синтаксис фильтров FFmpeg, не shell).
const String kFfmpegIcoFilter =
    "scale='min(256,iw)':min'(256,ih)':force_original_aspect_ratio=decrease";

/// Допустимые пресеты кодирования FFmpeg/libx264/libx265.
const List<String> kFfmpegVideoPresets = <String>[
  'ultrafast',
  'superfast',
  'veryfast',
  'faster',
  'fast',
  'medium',
  'slow',
  'slower',
  'veryslow',
  'placebo',
];

/// Допустимые именованные пресеты кодера H.266/VVC (`libvvenc`).
///
/// В FFmpeg значения AVOption `-preset` у libvvenc — целые 0..4, но FFmpeg
/// принимает и имена (0 — faster, 1 — fast, 2 — medium, 3 — slow,
/// 4 — slower).
const List<String> kLibvvencPresets = <String>[
  'faster',
  'fast',
  'medium',
  'slow',
  'slower',
];

/// Псевдо-кодек H.266/VVC, который кодируется доступным в сборке `libvvenc`.
const String kH266CodecName = 'libvvenc';

/// Разбирает вывод `ffmpeg -hide_banner -encoders` в множество имён энкодеров.
///
/// Строки таблицы имеют вид ` V....D libvvenc             libvvenc H.266 / VVC`;
/// заголовок `Encoders:` и пояснения (` V..... = Video`) игнорируются.
Set<String> parseFfmpegEncoderList(String output) {
  final result = <String>{};
  final lineRegExp = RegExp(r'^\s*[VASFXBD.]{6}\s+([A-Za-z0-9_.-]+)(?:\s|$)');
  for (final rawLine in output.split(RegExp(r'\r?\n'))) {
    final match = lineRegExp.firstMatch(rawLine.trimRight());
    if (match != null) {
      result.add(match.group(1)!);
    }
  }
  return result;
}

/// Целевой формат/пресет, определяемый по имени выходного файла.
class MediaTargetSpec {
  const MediaTargetSpec({
    required this.fileName,
    required this.extension,
    this.pseudoCodec,
    this.is3cx = false,
  });

  /// Разбирает имя выходного файла: расширение и псевдо-кодек
  /// (`movie.h265.mp4`, `movie.h266.mp4`, `movie.h266.mkv`, `movie.av1.mkv`,
  /// `voice.3cx.wav`).
  ///
  /// Псевдо-кодек `h266` кодируется через `libvvenc` (H.266/VVC).
  factory MediaTargetSpec.parse(File target) {
    final fileName = p.basename(target.path);
    final lower = fileName.toLowerCase();
    if (lower.endsWith('.3cx.wav')) {
      return MediaTargetSpec(fileName: fileName, extension: 'wav', is3cx: true);
    }
    final rawExt = p.extension(lower);
    final extension = rawExt.startsWith('.') ? rawExt.substring(1) : rawExt;
    if (extension.isEmpty) {
      throw EngineException(
        'Не удалось определить формат по имени файла «$fileName»: отсутствует расширение.',
      );
    }
    final stem = lower.substring(0, lower.length - extension.length - 1);
    String? pseudo;
    for (final codec in const <String>['h264', 'h265', 'h266', 'av1']) {
      if (stem == codec || stem.endsWith('.$codec')) {
        pseudo = codec;
        break;
      }
    }
    return MediaTargetSpec(
      fileName: fileName,
      extension: extension,
      pseudoCodec: pseudo,
    );
  }

  final String fileName;

  /// Расширение без точки в нижнем регистре (`mp4`, `mp3`, `jpg`, ...).
  final String extension;

  /// Псевдо-кодек из имени файла: `h264`, `h265`, `h266`, `av1` или `null`.
  final String? pseudoCodec;

  /// Составное расширение `3cx.wav` (телефонный пресет: mono 8 кГц PCM).
  final bool is3cx;

  bool get isVideoContainer =>
      !is3cx && kMediaVideoContainers.contains(extension);
  bool get isAudioContainer =>
      is3cx || kMediaAudioContainers.contains(extension);
  bool get isImage => kMediaImageContainers.contains(extension);
  bool get isKnown => isVideoContainer || isAudioContainer || isImage;

  /// Аудиоформат, сохраняющий обложку при конвертации.
  bool get supportsAttachedCover =>
      !is3cx && kMediaAudioFormatsWithCover.contains(extension);

  /// Аудиоформат, в котором обложка недопустима (`wav`, `aac`, `3cx.wav`).
  bool get isNoCoverAudio => is3cx || extension == 'wav' || extension == 'aac';

  /// Контейнер поддерживает `-movflags +faststart`.
  bool get supportsFastStart => const <String>{
    'mp4',
    'mov',
    'm4v',
    'm4a',
    'm4b',
    '3gp',
    '3g2',
  }.contains(extension);
}

/// Нормализует имя видеокодека.
///
/// H.266/VVC (`h266`, `vvc`, `libx266`, `libvvenc`) кодируется через
/// `libvvenc` — доступный в сборке FFmpeg энкодер H.266/VVC.
String normalizeVideoCodec(String raw) {
  final value = raw.trim().toLowerCase();
  switch (value) {
    case 'h264':
    case 'avc':
    case 'x264':
    case 'libx264':
      return 'libx264';
    case 'h265':
    case 'hevc':
    case 'x265':
    case 'libx265':
      return 'libx265';
    case 'av1':
    case 'aom':
    case 'libaom-av1':
      return 'libaom-av1';
    case 'svtav1':
    case 'libsvtav1':
      return 'libsvtav1';
    case 'vp9':
    case 'libvpx-vp9':
      return 'libvpx-vp9';
    case 'vp8':
    case 'libvpx':
      return 'libvpx';
    case 'h266':
    case 'vvc':
    case 'libx266':
    case 'libvvenc':
      return kH266CodecName;
    case 'copy':
      throw const EngineException(
        'Для копирования видеопотока используйте copyVideo = true.',
      );
    default:
      return value;
  }
}

/// Нормализует имя аудиокодека (алиасы `mp3`, `vorbis`, `pcm`, ...).
String normalizeAudioCodec(String raw) {
  final value = raw.trim().toLowerCase();
  switch (value) {
    case 'mp3':
    case 'lame':
    case 'libmp3lame':
      return 'libmp3lame';
    case 'aac':
    case 'm4a':
      return 'aac';
    case 'vorbis':
    case 'libvorbis':
      return 'libvorbis';
    case 'opus':
    case 'libopus':
      return 'libopus';
    case 'flac':
      return 'flac';
    case 'wav':
    case 'pcm':
    case 'pcm_s16le':
      return 'pcm_s16le';
    case 'copy':
      throw const EngineException(
        'Для копирования аудиопотока используйте copyAudio = true (или copy = true).',
      );
    default:
      return value;
  }
}

/// Кодек без потерь (битрейт к нему не применяется).
bool isLosslessAudioCodec(String codec) => const <String>{
  'flac',
  'alac',
  'pcm_s16le',
  'pcm_s24le',
  'pcm_s32le',
  'pcm_s16be',
}.contains(codec);

/// Видеокодек по умолчанию для контейнера.
String defaultVideoCodecForExtension(String extension) {
  switch (extension) {
    case 'webm':
      return 'libvpx-vp9';
    case 'ogv':
      return 'libtheora';
    default:
      return 'libx264';
  }
}

/// Аудиокодек по умолчанию для контейнера/расширения.
String defaultAudioCodecForExtension(String extension) {
  switch (extension) {
    case 'mp3':
      return 'libmp3lame';
    case 'flac':
      return 'flac';
    case 'wav':
      return 'pcm_s16le';
    case 'aiff':
    case 'aif':
      return 'pcm_s16be';
    case 'wma':
      return 'wmav2';
    case 'amr':
      return 'libopencore_amrnb';
    case 'ogg':
    case 'oga':
    case 'ogv':
      return 'libvorbis';
    case 'opus':
    case 'webm':
      return 'libopus';
    case 'mpg':
    case 'mpeg':
      return 'libmp3lame';
    case 'm4a':
    case 'm4b':
    case 'aac':
    case 'mp4':
    case 'm4v':
    case 'mov':
    case 'mkv':
    case 'ts':
    case 'mts':
    case 'm2ts':
    case '3gp':
    case '3g2':
    case 'flv':
    case 'avi':
    case 'wmv':
    default:
      return 'aac';
  }
}

/// Нормализует формат растрового изображения для кадров/обложек.
String normalizeStillImageFormat(String raw) {
  final value = raw.trim().toLowerCase().replaceFirst(RegExp(r'^\.'), '');
  final normalized = switch (value) {
    'jpeg' || 'jpe' => 'jpg',
    _ => value,
  };
  if (!kMediaStillImageFormats.contains(normalized)) {
    throw EngineException(
      'Формат изображения «$raw» не поддерживается (доступны: jpg, png, webp, bmp).',
    );
  }
  return normalized;
}

/// Проверяет значение CRF (у libvvenc — QP) для конкретного кодека.
///
/// Для `libvvenc` допустим диапазон 0..63 (AVOption `-qp` 0..63); для
/// libx264/libx265 — 0..51, для AV1/VP9 — 0..63.
void validateCrfForCodec(String codec, int crf) {
  final maxCrf =
      (codec == 'libaom-av1' ||
          codec == 'libsvtav1' ||
          codec == 'libvpx-vp9' ||
          codec == kH266CodecName)
      ? 63
      : 51;
  if (crf < 0 || crf > maxCrf) {
    throw EngineException(
      'CRF должен быть в диапазоне 0..$maxCrf для кодека «$codec» (получено $crf).',
    );
  }
}

/// Проверяет имя пресета кодирования.
void validatePreset(String preset) {
  final value = preset.trim().toLowerCase();
  if (!kFfmpegVideoPresets.contains(value)) {
    throw EngineException(
      'Недопустимый пресет кодирования «$preset». '
      'Допустимы: ${kFfmpegVideoPresets.join(', ')}.',
    );
  }
}

/// Проверяет пресет с учётом ограничений конкретного кодека и возвращает
/// каноническое имя для передачи в `-preset`.
///
/// `libvvenc` (H.266/VVC) принимает только пресеты `faster`…`slower`
/// (числовые 0..4 приводятся к именам); остальные пресеты libx264/libx265
/// проверяются общим [validatePreset].
String normalizePresetForCodec(String codec, String preset) {
  final value = preset.trim().toLowerCase();
  if (codec == kH266CodecName) {
    switch (value) {
      case '0':
        return 'faster';
      case '1':
        return 'fast';
      case '2':
        return 'medium';
      case '3':
        return 'slow';
      case '4':
        return 'slower';
    }
    if (kLibvvencPresets.contains(value)) return value;
    throw EngineException(
      'Кодек H.266/VVC (libvvenc) поддерживает пресеты '
      '${kLibvvencPresets.join(', ')} (получено «$preset»).',
    );
  }
  validatePreset(value);
  return value;
}

/// Проверяет размер (ширину/высоту) в пикселях.
void validateDimension(int value, String label) {
  if (value < 1 || value > 16384) {
    throw EngineException(
      '$label должна быть в диапазоне 1..16384 пикселей (получено $value).',
    );
  }
}

/// Проверяет битрейт аудио (кбит/с).
void validateAudioBitrateKbps(int value, {int min = 8, int max = 512}) {
  if (value < min || value > max) {
    throw EngineException(
      'Битрейт аудио должен быть в диапазоне $min..$max кбит/с (получено $value).',
    );
  }
}

/// Проверяет частоту кадров видео (кадров/с, диапазон 1..240).
void validateFrameRate(double value) {
  if (!value.isFinite || value < 1 || value > 240) {
    final label = value.isFinite ? formatMediaNumber(value) : '$value';
    throw EngineException(
      'Частота кадров должна быть в диапазоне 1..240 кадров/с '
      '(получено $label).',
    );
  }
}

/// Проверяет частоту дискретизации аудио (Гц, диапазон 8000..192000).
void validateSampleRate(int value) {
  if (value < 8000 || value > 192000) {
    throw EngineException(
      'Частота дискретизации должна быть в диапазоне 8000..192000 Гц '
      '(получено $value).',
    );
  }
}

/// Форматирует длительность в секундах для аргументов FFmpeg (`0.500`).
String formatMediaSeconds(Duration value) {
  final milliseconds = value.inMilliseconds;
  if (milliseconds < 0) {
    throw const EngineException('Длительность не может быть отрицательной.');
  }
  return (milliseconds / 1000).toStringAsFixed(3);
}

/// Форматирует число для фильтра `loudnorm` без лишних нулей.
String formatMediaNumber(double value) {
  if (!value.isFinite) {
    throw const EngineException('Числовой параметр должен быть конечным.');
  }
  if (value == value.roundToDouble()) {
    return value.toStringAsFixed(0);
  }
  var text = value.toStringAsFixed(3);
  text = text.replaceFirst(RegExp(r'0+$'), '');
  if (text.endsWith('.')) {
    text = text.substring(0, text.length - 1);
  }
  return text;
}

/// Собирает фильтр масштабирования FFmpeg (`scale=W:H`).
String buildScaleFilter({int? width, int? height}) {
  if (width == null && height == null) {
    throw const EngineException(
      'Не заданы ширина и высота для масштабирования.',
    );
  }
  if (width != null && height != null) return 'scale=$width:$height';
  if (width != null) return 'scale=$width:-2';
  return 'scale=-2:$height';
}

/// Аргументы `ffprobe` для получения JSON-описания файла.
List<String> buildFfprobeArgs(File file) => <String>[
  '-v',
  'error',
  '-print_format',
  'json',
  '-show_format',
  '-show_streams',
  '-show_chapters',
  file.path,
];

/// Аргументы FFmpeg для подготовки речи к `whisper.cpp`: PCM WAV 16 кГц mono.
///
/// `-vn` отбрасывает видеодорожку, `-map 0:a:0` выбирает первую аудиодорожку,
/// `-ac 1`/`-ar 16000`/`-c:a pcm_s16le` приводят звук к формату, который
/// ожидает whisper-cli (16 кГц, mono, 16-битный PCM).
List<String> buildSpeechWavArgs({
  required File source,
  required String outputPath,
}) {
  if (outputPath.trim().isEmpty) {
    throw const EngineException('Не указан путь результата FFmpeg.');
  }
  return <String>[
    ..._baseArgs(),
    '-i',
    source.path,
    '-map',
    '0:a:0',
    '-vn',
    '-ac',
    '1',
    '-ar',
    '16000',
    '-c:a',
    'pcm_s16le',
    outputPath,
  ];
}

List<String> _baseArgs() => List<String>.of(kFfmpegGlobalArgs);

List<String> _audioCodecArgs({
  required bool copy,
  required String? explicitCodec,
  required String fallbackExtension,
  int? bitrateKbps,
}) {
  if (copy) return const <String>['-c:a', 'copy'];
  final codec =
      explicitCodec ?? defaultAudioCodecForExtension(fallbackExtension);
  final args = <String>['-c:a', codec];
  if (bitrateKbps != null && !isLosslessAudioCodec(codec)) {
    args.addAll(<String>['-b:a', '${bitrateKbps}k']);
  }
  return args;
}

void _validateSegment(Duration? start, Duration? duration) {
  if (start != null && start.isNegative) {
    throw const EngineException(
      'Начало фрагмента не может быть отрицательным.',
    );
  }
  if (duration != null && duration <= Duration.zero) {
    throw const EngineException(
      'Длительность фрагмента должна быть больше нуля.',
    );
  }
}

String? _resolveVideoCodec({
  required MediaTargetSpec target,
  String? videoCodec,
}) {
  final targetCodec = target.pseudoCodec != null
      ? normalizeVideoCodec(target.pseudoCodec!)
      : null;
  if (videoCodec != null) {
    final explicit = normalizeVideoCodec(videoCodec);
    if (targetCodec != null && targetCodec != explicit) {
      throw EngineException(
        'Кодек из имени файла «${target.pseudoCodec}» конфликтует с videoCodec «$videoCodec».',
      );
    }
    return explicit;
  }
  return targetCodec;
}

/// Аргументы FFmpeg для операции [MediaEngine.convert].
///
/// Чистая функция: не запускает процессы и не трогает файловую систему,
/// поэтому пригодна для юнит-тестов. Для H.266/VVC (`libvvenc`) добавляет
/// `-pix_fmt yuv420p10le`, проверяет пресеты `faster`…`slower` и передаёт
/// качество через `-qp` вместо `-crf`.
List<String> buildConvertArgs({
  required MediaProbe probe,
  required File source,
  required String outputPath,
  required MediaTargetSpec target,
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
}) {
  if (outputPath.trim().isEmpty) {
    throw const EngineException('Не указан путь результата FFmpeg.');
  }
  if (!target.isKnown) {
    throw EngineException(
      'Формат «${target.extension}» не поддерживается для конвертации FFmpeg.',
    );
  }
  _validateSegment(start, duration);
  if (audioBitrateKbps != null) {
    if (target.extension == 'amr') {
      validateAudioBitrateKbps(audioBitrateKbps, min: 5, max: 13);
    } else {
      validateAudioBitrateKbps(audioBitrateKbps);
    }
  }
  if (width != null) validateDimension(width, 'Ширина');
  if (height != null) validateDimension(height, 'Высота');
  if (frameRate != null) validateFrameRate(frameRate);
  if (sampleRate != null) validateSampleRate(sampleRate);

  final resolvedVideoCodec = _resolveVideoCodec(
    target: target,
    videoCodec: videoCodec,
  );
  if (copyVideo &&
      (resolvedVideoCodec != null || crf != null || preset != null)) {
    throw const EngineException(
      'Нельзя задавать видео-кодек, CRF или пресет одновременно с copyVideo = true.',
    );
  }
  if (copyAudio && audioCodec != null) {
    throw const EngineException(
      'Нельзя задавать audioCodec одновременно с copyAudio = true.',
    );
  }
  if (copyAudio && audioBitrateKbps != null) {
    throw const EngineException(
      'Нельзя задавать audioBitrateKbps одновременно с copyAudio = true.',
    );
  }
  if (copyVideo && frameRate != null) {
    throw const EngineException(
      'Нельзя задавать frameRate одновременно с copyVideo = true.',
    );
  }
  if (copyAudio && sampleRate != null) {
    throw const EngineException(
      'Нельзя задавать sampleRate одновременно с copyAudio = true.',
    );
  }
  final explicitAudioCodec = audioCodec != null
      ? normalizeAudioCodec(audioCodec)
      : null;

  final audioTarget = target.isAudioContainer;
  final imageTarget = target.isImage;
  if (audioTarget || imageTarget) {
    if (resolvedVideoCodec != null || crf != null || preset != null) {
      throw EngineException(
        audioTarget
            ? 'Параметры видео (videoCodec/crf/preset) не применимы к аудиоформату «${target.extension}».'
            : 'Параметры видео (videoCodec/crf/preset) не применимы к формату изображения «${target.extension}».',
      );
    }
  }
  if (audioTarget && frameRate != null) {
    throw EngineException(
      'Параметр frameRate не применим к аудиоформату «${target.extension}».',
    );
  }
  if (imageTarget && (frameRate != null || sampleRate != null)) {
    throw EngineException(
      'Параметры frameRate/sampleRate не применимы к формату изображения '
      '«${target.extension}».',
    );
  }

  final args = <String>[..._baseArgs()];
  if (start != null && start > Duration.zero) {
    args.addAll(<String>['-ss', formatMediaSeconds(start)]);
  }
  args.addAll(<String>['-i', source.path]);
  if (duration != null) {
    args.addAll(<String>['-t', formatMediaSeconds(duration)]);
  }

  if (audioTarget) {
    if (!probe.hasAudio) {
      throw const EngineException('В исходном файле нет аудиодорожки.');
    }
    if (target.extension == 'amr') {
      if (copyAudio) {
        throw const EngineException(
          'Формат AMR требует перекодирования; copyAudio недоступен.',
        );
      }
      if (explicitAudioCodec != null &&
          explicitAudioCodec != 'libopencore_amrnb') {
        throw EngineException(
          'Формат AMR использует кодек libopencore_amrnb, а не «$audioCodec».',
        );
      }
      if (sampleRate != null && sampleRate != 8000) {
        throw EngineException(
          'Формат AMR использует частоту дискретизации 8000 Гц, а не '
          '$sampleRate.',
        );
      }
      args.addAll(const <String>[
        '-vn',
        '-ac',
        '1',
        '-ar',
        '8000',
        '-c:a',
        'libopencore_amrnb',
      ]);
      if (audioBitrateKbps != null) {
        args.addAll(<String>['-b:a', '${audioBitrateKbps}k']);
      }
    } else if (target.is3cx) {
      if (copyAudio) {
        throw const EngineException(
          'Пресет 3cx.wav требует перекодирования; copyAudio недоступен.',
        );
      }
      if (explicitAudioCodec != null && explicitAudioCodec != 'pcm_s16le') {
        throw EngineException(
          'Формат 3cx.wav использует кодек pcm_s16le, а не «$audioCodec».',
        );
      }
      if (audioBitrateKbps != null) {
        throw const EngineException(
          'Битрейт аудио не применяется к пресету 3cx.wav.',
        );
      }
      if (sampleRate != null && sampleRate != 8000) {
        throw EngineException(
          'Пресет 3cx.wav использует частоту дискретизации 8000 Гц, а не '
          '$sampleRate.',
        );
      }
      args.addAll(const <String>[
        '-vn',
        '-ac',
        '1',
        '-ar',
        '8000',
        '-c:a',
        'pcm_s16le',
      ]);
    } else {
      if (target.supportsAttachedCover) {
        args.addAll(const <String>['-map', '0:a']);
        if (probe.hasCoverArt) {
          args.addAll(const <String>[
            '-map',
            '0:v:disp:attached_pic?',
            '-c:v',
            'copy',
            '-disposition:v',
            'attached_pic',
          ]);
        } else {
          args.add('-vn');
        }
      } else {
        args.add('-vn');
      }
      args.addAll(
        _audioCodecArgs(
          copy: copyAudio,
          explicitCodec: explicitAudioCodec,
          fallbackExtension: target.extension,
          bitrateKbps: audioBitrateKbps,
        ),
      );
      if (sampleRate != null) {
        args.addAll(<String>['-ar', '$sampleRate']);
      }
    }
    if (fastStart && target.supportsFastStart) {
      args.addAll(const <String>['-movflags', '+faststart']);
    }
    args.add(outputPath);
    return args;
  }

  if (imageTarget) {
    if (!probe.hasVideo && !probe.hasCoverArt) {
      throw const EngineException(
        'В исходном файле нет видео или обложки для извлечения изображения.',
      );
    }
    if (probe.hasCoverArt && !probe.hasVideo) {
      args.addAll(const <String>['-map', '0:v:disp:attached_pic?']);
    }
    if (target.extension == 'ico') {
      args.addAll(const <String>['-filter:v', kFfmpegIcoFilter]);
    } else if (width != null || height != null) {
      args.addAll(<String>[
        '-vf',
        buildScaleFilter(width: width, height: height),
      ]);
    }
    args.addAll(const <String>['-frames:v', '1', '-an']);
    args.add(outputPath);
    return args;
  }

  // Видеоконтейнер.
  if (!probe.hasVideo && !probe.hasAudio) {
    throw const EngineException(
      'В исходном файле нет аудио- или видеодорожек.',
    );
  }
  if (frameRate != null && !probe.hasVideo) {
    throw const EngineException(
      'В исходном файле нет видеодорожки для применения frameRate.',
    );
  }
  if (sampleRate != null && !probe.hasAudio) {
    throw const EngineException(
      'В исходном файле нет аудиодорожки для применения sampleRate.',
    );
  }
  final effectiveVideoCodec =
      resolvedVideoCodec ?? defaultVideoCodecForExtension(target.extension);
  final normalizedPreset = preset != null
      ? normalizePresetForCodec(effectiveVideoCodec, preset)
      : null;
  if (crf != null) validateCrfForCodec(effectiveVideoCodec, crf);

  if (probe.hasVideo) {
    if (copyVideo) {
      args.addAll(const <String>['-c:v', 'copy']);
    } else {
      args.addAll(<String>['-c:v', effectiveVideoCodec]);
      if (effectiveVideoCodec == kH266CodecName) {
        // libvvenc поддерживает только 10-битный yuv420p10le.
        args.addAll(const <String>['-pix_fmt', 'yuv420p10le']);
      }
      if (normalizedPreset != null) {
        args.addAll(<String>['-preset', normalizedPreset]);
      }
      if (crf != null) {
        // У libvvenc нет -crf: качество задаётся параметром -qp (0..63).
        args.addAll(<String>[
          effectiveVideoCodec == kH266CodecName ? '-qp' : '-crf',
          '$crf',
        ]);
      }
    }
    if (width != null || height != null) {
      args.addAll(<String>[
        '-vf',
        buildScaleFilter(width: width, height: height),
      ]);
    }
    if (frameRate != null) {
      args.addAll(<String>['-r', formatMediaNumber(frameRate)]);
    }
  }
  if (probe.hasAudio) {
    args.addAll(
      _audioCodecArgs(
        copy: copyAudio,
        explicitCodec: explicitAudioCodec,
        fallbackExtension: target.extension,
        bitrateKbps: audioBitrateKbps,
      ),
    );
    if (sampleRate != null) {
      args.addAll(<String>['-ar', '$sampleRate']);
    }
  }
  if (fastStart && target.supportsFastStart) {
    args.addAll(const <String>['-movflags', '+faststart']);
  }
  args.add(outputPath);
  return args;
}

/// Аргументы FFmpeg для операции [MediaEngine.extractAudio].
List<String> buildExtractAudioArgs({
  required MediaProbe probe,
  required File source,
  required String outputPath,
  required MediaTargetSpec target,
  String? codec,
  int? bitrateKbps,
  bool copy = false,
}) {
  if (outputPath.trim().isEmpty) {
    throw const EngineException('Не указан путь результата FFmpeg.');
  }
  if (!target.isAudioContainer) {
    throw EngineException(
      'Извлечение аудио поддерживается только в аудиоформаты '
      '(mp3, m4a, m4b, aac, wav, flac, ogg, opus, 3cx.wav), а не «.${target.extension}».',
    );
  }
  if (!probe.hasAudio) {
    throw const EngineException('В исходном файле нет аудиодорожки.');
  }
  if (copy && codec != null) {
    throw const EngineException(
      'Нельзя задавать codec одновременно с copy = true.',
    );
  }
  if (copy && target.is3cx) {
    throw const EngineException(
      'Пресет 3cx.wav требует перекодирования; copy недоступен.',
    );
  }
  if (copy && target.extension == 'amr') {
    throw const EngineException(
      'Формат AMR требует перекодирования; copy недоступен.',
    );
  }
  if (bitrateKbps != null) {
    if (target.extension == 'amr') {
      validateAudioBitrateKbps(bitrateKbps, min: 5, max: 13);
    } else {
      validateAudioBitrateKbps(bitrateKbps);
    }
  }
  final explicitCodec = codec != null ? normalizeAudioCodec(codec) : null;
  if (target.is3cx) {
    if (explicitCodec != null && explicitCodec != 'pcm_s16le') {
      throw EngineException(
        'Формат 3cx.wav использует кодек pcm_s16le, а не «$codec».',
      );
    }
    if (bitrateKbps != null) {
      throw const EngineException(
        'Битрейт аудио не применяется к пресету 3cx.wav.',
      );
    }
  }
  if (target.extension == 'amr' &&
      explicitCodec != null &&
      explicitCodec != 'libopencore_amrnb') {
    throw EngineException(
      'Формат AMR использует кодек libopencore_amrnb, а не «$codec».',
    );
  }

  final args = <String>[..._baseArgs(), '-i', source.path];
  if (copy) {
    args.addAll(const <String>['-vn', '-map', '0:a:0', '-c:a', 'copy']);
  } else if (target.is3cx) {
    args.addAll(const <String>[
      '-vn',
      '-ac',
      '1',
      '-ar',
      '8000',
      '-c:a',
      'pcm_s16le',
    ]);
  } else if (target.extension == 'amr') {
    args.addAll(const <String>[
      '-vn',
      '-ac',
      '1',
      '-ar',
      '8000',
      '-c:a',
      'libopencore_amrnb',
    ]);
    if (bitrateKbps != null) {
      args.addAll(<String>['-b:a', '${bitrateKbps}k']);
    }
  } else {
    final keepCover = target.supportsAttachedCover && probe.hasCoverArt;
    args.addAll(const <String>['-map', '0:a:0']);
    if (keepCover) {
      args.addAll(const <String>[
        '-map',
        '0:v:disp:attached_pic?',
        '-c:v',
        'copy',
        '-disposition:v',
        'attached_pic',
      ]);
    } else {
      args.add('-vn');
    }
    args.addAll(
      _audioCodecArgs(
        copy: false,
        explicitCodec: explicitCodec,
        fallbackExtension: target.extension,
        bitrateKbps: bitrateKbps,
      ),
    );
  }
  if (target.supportsFastStart) {
    args.addAll(const <String>['-movflags', '+faststart']);
  }
  args.add(outputPath);
  return args;
}

void _validateTrimTarget(MediaTargetSpec target) {
  if (target.isImage) {
    throw EngineException(
      'Обрезка поддерживается только для видео и аудио, а не для «.${target.extension}».',
    );
  }
  if (!target.isAudioContainer && !target.isVideoContainer) {
    throw EngineException(
      'Формат «.${target.extension}» не поддерживается для обрезки.',
    );
  }
}

void _validateTrimRange(Duration start, Duration duration) {
  if (start.isNegative) {
    throw const EngineException('Начало обрезки не может быть отрицательным.');
  }
  if (duration <= Duration.zero) {
    throw const EngineException(
      'Длительность обрезки должна быть больше нуля.',
    );
  }
}

/// Аргументы FFmpeg для быстрой обрезки без пересчёта (`-c copy`).
List<String> buildTrimArgs({
  required File source,
  required String outputPath,
  required MediaTargetSpec target,
  required Duration start,
  required Duration duration,
}) {
  if (outputPath.trim().isEmpty) {
    throw const EngineException('Не указан путь результата FFmpeg.');
  }
  _validateTrimTarget(target);
  _validateTrimRange(start, duration);
  final args = <String>[
    ..._baseArgs(),
    '-ss',
    formatMediaSeconds(start),
    '-i',
    source.path,
    '-t',
    formatMediaSeconds(duration),
  ];
  if (target.isAudioContainer) {
    args.add('-vn');
  }
  args.addAll(const <String>['-c', 'copy', '-avoid_negative_ts', 'make_zero']);
  if (target.supportsFastStart) {
    args.addAll(const <String>['-movflags', '+faststart']);
  }
  args.add(outputPath);
  return args;
}

/// Аргументы FFmpeg для точной обрезки с перекодированием.
List<String> buildTrimReencodeArgs({
  required MediaProbe probe,
  required File source,
  required String outputPath,
  required MediaTargetSpec target,
  required Duration start,
  required Duration duration,
  String? videoCodec,
  String? audioCodec,
}) {
  if (outputPath.trim().isEmpty) {
    throw const EngineException('Не указан путь результата FFmpeg.');
  }
  _validateTrimTarget(target);
  _validateTrimRange(start, duration);
  final resolvedVideoCodec = _resolveVideoCodec(
    target: target,
    videoCodec: videoCodec,
  );
  final explicitAudioCodec = audioCodec != null
      ? normalizeAudioCodec(audioCodec)
      : null;
  if (target.isAudioContainer) {
    if (resolvedVideoCodec != null) {
      throw const EngineException(
        'Видеокодек не применим при обрезке в аудиоформат.',
      );
    }
    if (!probe.hasAudio) {
      throw const EngineException('В исходном файле нет аудиодорожки.');
    }
  } else if (!probe.hasVideo && !probe.hasAudio) {
    throw const EngineException(
      'В исходном файле нет аудио- или видеодорожек.',
    );
  }

  final args = <String>[
    ..._baseArgs(),
    '-ss',
    formatMediaSeconds(start),
    '-i',
    source.path,
    '-t',
    formatMediaSeconds(duration),
  ];

  if (target.isAudioContainer) {
    args.add('-vn');
    if (target.is3cx) {
      if (explicitAudioCodec != null && explicitAudioCodec != 'pcm_s16le') {
        throw EngineException(
          'Формат 3cx.wav использует кодек pcm_s16le, а не «$audioCodec».',
        );
      }
      args.addAll(const <String>[
        '-ac',
        '1',
        '-ar',
        '8000',
        '-c:a',
        'pcm_s16le',
      ]);
    } else {
      final codec =
          explicitAudioCodec ?? defaultAudioCodecForExtension(target.extension);
      args.addAll(<String>['-map', '0:a:0', '-c:a', codec]);
      if (!isLosslessAudioCodec(codec)) {
        args.addAll(const <String>['-b:a', '192k']);
      }
    }
  } else {
    if (probe.hasVideo) {
      final codec =
          resolvedVideoCodec ?? defaultVideoCodecForExtension(target.extension);
      final isVvenc = codec == kH266CodecName;
      final preset = normalizePresetForCodec(
        codec,
        isVvenc ? 'fast' : 'veryfast',
      );
      args.addAll(<String>['-c:v', codec]);
      if (isVvenc) {
        args.addAll(const <String>['-pix_fmt', 'yuv420p10le']);
      }
      args.addAll(<String>['-preset', preset]);
      args.addAll(<String>[isVvenc ? '-qp' : '-crf', '23']);
    }
    if (probe.hasAudio) {
      final codec =
          explicitAudioCodec ?? defaultAudioCodecForExtension(target.extension);
      args.addAll(<String>['-c:a', codec]);
      if (!isLosslessAudioCodec(codec)) {
        args.addAll(const <String>['-b:a', '192k']);
      }
    }
  }
  if (target.supportsFastStart) {
    args.addAll(const <String>['-movflags', '+faststart']);
  }
  args.add(outputPath);
  return args;
}

void _validateLoudnessParams(
  double integratedLufs,
  double truePeak,
  double lra,
) {
  if (!integratedLufs.isFinite || integratedLufs < -70 || integratedLufs > -5) {
    throw EngineException(
      'Интегральная громкость (LUFS) должна быть в диапазоне -70..-5 '
      '(получено $integratedLufs).',
    );
  }
  if (!truePeak.isFinite || truePeak < -9 || truePeak > 0) {
    throw EngineException(
      'Истинный пик (dBTP) должен быть в диапазоне -9..0 (получено $truePeak).',
    );
  }
  if (!lra.isFinite || lra < 1 || lra > 50) {
    throw EngineException(
      'Диапазон громкости (LRA) должен быть в диапазоне 1..50 (получено $lra).',
    );
  }
}

/// Аргументы FFmpeg для нормализации громкости EBU R128 (`loudnorm`).
List<String> buildNormalizeLoudnessArgs({
  required MediaProbe probe,
  required File source,
  required String outputPath,
  required MediaTargetSpec target,
  double integratedLufs = -16.0,
  double truePeak = -1.5,
  double lra = 11.0,
  String? audioCodec,
  int? bitrateKbps,
  bool copyVideo = true,
}) {
  if (outputPath.trim().isEmpty) {
    throw const EngineException('Не указан путь результата FFmpeg.');
  }
  if (!target.isKnown) {
    throw EngineException(
      'Формат «.${target.extension}» не поддерживается для нормализации громкости.',
    );
  }
  if (target.isImage) {
    throw EngineException(
      'Нормализация громкости не поддерживается для изображений («.${target.extension}»).',
    );
  }
  _validateLoudnessParams(integratedLufs, truePeak, lra);
  if (bitrateKbps != null) validateAudioBitrateKbps(bitrateKbps);
  if (!probe.hasAudio) {
    throw const EngineException(
      'В исходном файле нет аудиодорожки для нормализации громкости.',
    );
  }
  final explicitAudioCodec = audioCodec != null
      ? normalizeAudioCodec(audioCodec)
      : null;
  final filter =
      'loudnorm=I=${formatMediaNumber(integratedLufs)}'
      ':TP=${formatMediaNumber(truePeak)}'
      ':LRA=${formatMediaNumber(lra)}';

  final args = <String>[..._baseArgs(), '-i', source.path];

  if (target.isVideoContainer) {
    if (probe.hasVideo) {
      if (copyVideo) {
        args.addAll(const <String>['-c:v', 'copy']);
      } else {
        args.addAll(const <String>[
          '-c:v',
          'libx264',
          '-preset',
          'medium',
          '-crf',
          '23',
        ]);
      }
    }
    final codec =
        explicitAudioCodec ?? defaultAudioCodecForExtension(target.extension);
    args.addAll(<String>['-af', filter, '-c:a', codec]);
    if (!isLosslessAudioCodec(codec)) {
      args.addAll(<String>['-b:a', '${bitrateKbps ?? 192}k']);
    }
    if (target.supportsFastStart) {
      args.addAll(const <String>['-movflags', '+faststart']);
    }
    args.add(outputPath);
    return args;
  }

  // Аудиоформат.
  if (target.is3cx) {
    if (explicitAudioCodec != null && explicitAudioCodec != 'pcm_s16le') {
      throw EngineException(
        'Формат 3cx.wav использует кодек pcm_s16le, а не «$audioCodec».',
      );
    }
    if (bitrateKbps != null) {
      throw const EngineException(
        'Битрейт аудио не применяется к пресету 3cx.wav.',
      );
    }
    args.addAll(<String>['-vn', '-af', filter]);
    args.addAll(const <String>['-ac', '1', '-ar', '8000', '-c:a', 'pcm_s16le']);
  } else {
    if (target.supportsAttachedCover) {
      args.addAll(const <String>['-map', '0:a']);
      if (probe.hasCoverArt) {
        args.addAll(const <String>[
          '-map',
          '0:v:disp:attached_pic?',
          '-c:v',
          'copy',
          '-disposition:v',
          'attached_pic',
        ]);
      } else {
        args.add('-vn');
      }
    } else {
      args.add('-vn');
    }
    final codec =
        explicitAudioCodec ?? defaultAudioCodecForExtension(target.extension);
    args.addAll(<String>['-af', filter, '-c:a', codec]);
    if (!isLosslessAudioCodec(codec)) {
      args.addAll(<String>['-b:a', '${bitrateKbps ?? 192}k']);
    }
    if (target.supportsFastStart) {
      args.addAll(const <String>['-movflags', '+faststart']);
    }
  }
  args.add(outputPath);
  return args;
}

void _validateVideoCompressTarget(MediaTargetSpec target) {
  if (!target.isVideoContainer ||
      !const <String>{'mp4', 'mov', 'mkv', 'm4v'}.contains(target.extension)) {
    throw EngineException(
      'Сжатие видео до размера поддерживается только для MP4/MOV/MKV/M4V '
      '(получено «.${target.extension}»).',
    );
  }
}

void _validateCompressBitrate(int videoBitrateKbps) {
  if (videoBitrateKbps < 16) {
    throw const EngineException(
      'Битрейт видео должен быть не меньше 16 кбит/с.',
    );
  }
  if (videoBitrateKbps > 1000000) {
    throw const EngineException('Битрейт видео слишком велик.');
  }
}

List<String> _compressVideoCodecArgs(int videoBitrateKbps, String preset) {
  return <String>[
    '-c:v',
    'libx264',
    '-preset',
    preset,
    '-b:v',
    '${videoBitrateKbps}k',
    '-pix_fmt',
    'yuv420p',
  ];
}

List<String> _compressAudioArgs(bool hasAudio, int? audioBitrateKbps) {
  if (!hasAudio || audioBitrateKbps == null || audioBitrateKbps <= 0) {
    return const <String>['-an'];
  }
  validateAudioBitrateKbps(audioBitrateKbps);
  return <String>['-c:a', 'aac', '-b:a', '${audioBitrateKbps}k'];
}

/// Первый проход 2-pass сжатия видео (`-pass 1`, без аудио, вывод в null).
List<String> buildCompressPass1Args({
  required File source,
  required int videoBitrateKbps,
  required String passlogPrefix,
  required String nullSink,
  String preset = 'medium',
}) {
  _validateCompressBitrate(videoBitrateKbps);
  validatePreset(preset);
  if (passlogPrefix.trim().isEmpty) {
    throw const EngineException('Не указан префикс passlog-файлов.');
  }
  if (nullSink.trim().isEmpty) {
    throw const EngineException(
      'Не указано устройство-приёмник для null-вывода.',
    );
  }
  return <String>[
    ..._baseArgs(),
    '-i',
    source.path,
    '-an',
    ..._compressVideoCodecArgs(videoBitrateKbps, preset.trim().toLowerCase()),
    '-pass:v',
    '1',
    '-passlogfile',
    passlogPrefix,
    '-f',
    'null',
    nullSink,
  ];
}

/// Второй проход 2-pass сжатия видео (`-pass 2`, с аудио и faststart).
List<String> buildCompressPass2Args({
  required File source,
  required String outputPath,
  required MediaTargetSpec target,
  required int videoBitrateKbps,
  required String passlogPrefix,
  String preset = 'medium',
  bool hasAudio = true,
  int? audioBitrateKbps = 96,
  bool fastStart = true,
}) {
  if (outputPath.trim().isEmpty) {
    throw const EngineException('Не указан путь результата FFmpeg.');
  }
  _validateVideoCompressTarget(target);
  _validateCompressBitrate(videoBitrateKbps);
  validatePreset(preset);
  if (passlogPrefix.trim().isEmpty) {
    throw const EngineException('Не указан префикс passlog-файлов.');
  }
  final args = <String>[
    ..._baseArgs(),
    '-i',
    source.path,
    ..._compressVideoCodecArgs(videoBitrateKbps, preset.trim().toLowerCase()),
    '-pass:v',
    '2',
    '-passlogfile',
    passlogPrefix,
    ..._compressAudioArgs(hasAudio, audioBitrateKbps),
  ];
  if (fastStart && target.supportsFastStart) {
    args.addAll(const <String>['-movflags', '+faststart']);
  }
  args.add(outputPath);
  return args;
}

/// Одиночный проход сжатия видео (фолбэк, если 2-pass недоступен).
List<String> buildCompressSinglePassArgs({
  required File source,
  required String outputPath,
  required MediaTargetSpec target,
  required int videoBitrateKbps,
  String preset = 'medium',
  bool hasAudio = true,
  int? audioBitrateKbps = 96,
  bool fastStart = true,
}) {
  if (outputPath.trim().isEmpty) {
    throw const EngineException('Не указан путь результата FFmpeg.');
  }
  _validateVideoCompressTarget(target);
  _validateCompressBitrate(videoBitrateKbps);
  validatePreset(preset);
  final args = <String>[
    ..._baseArgs(),
    '-i',
    source.path,
    ..._compressVideoCodecArgs(videoBitrateKbps, preset.trim().toLowerCase()),
    ..._compressAudioArgs(hasAudio, audioBitrateKbps),
  ];
  if (fastStart && target.supportsFastStart) {
    args.addAll(const <String>['-movflags', '+faststart']);
  }
  args.add(outputPath);
  return args;
}

/// Аргументы FFmpeg для сжатия аудио до размера (CBR-битрейт).
List<String> buildAudioCompressArgs({
  required File source,
  required String outputPath,
  required MediaTargetSpec target,
  required int bitrateKbps,
}) {
  if (outputPath.trim().isEmpty) {
    throw const EngineException('Не указан путь результата FFmpeg.');
  }
  if (!target.isAudioContainer || target.is3cx) {
    throw EngineException(
      'Сжатие аудио до размера поддерживается только для MP3/M4A/AAC/OGG/OPUS '
      '(получено «.${target.extension}»).',
    );
  }
  if (!const <String>{
    'mp3',
    'm4a',
    'm4b',
    'aac',
    'ogg',
    'oga',
    'opus',
  }.contains(target.extension)) {
    throw EngineException(
      'Сжатие аудио до размера не поддерживается для «.${target.extension}» '
      '(используйте MP3/M4A/AAC/OGG/OPUS).',
    );
  }
  validateAudioBitrateKbps(bitrateKbps, min: 8, max: 512);
  final codec = defaultAudioCodecForExtension(target.extension);
  final args = <String>[
    ..._baseArgs(),
    '-i',
    source.path,
    '-vn',
    '-map',
    '0:a:0',
    '-c:a',
    codec,
    '-b:a',
    '${bitrateKbps}k',
  ];
  if (target.supportsFastStart) {
    args.addAll(const <String>['-movflags', '+faststart']);
  }
  args.add(outputPath);
  return args;
}

/// Аргументы FFmpeg для извлечения одного кадра в заданную позицию.
List<String> buildExtractFrameArgs({
  required File source,
  required String outputPath,
  required Duration position,
  String format = 'jpg',
  int? width,
}) {
  if (outputPath.trim().isEmpty) {
    throw const EngineException('Не указан путь результата FFmpeg.');
  }
  if (position.isNegative) {
    throw const EngineException('Позиция кадра не может быть отрицательной.');
  }
  if (width != null) validateDimension(width, 'Ширина');
  final normalized = normalizeStillImageFormat(format);
  final args = <String>[
    ..._baseArgs(),
    '-ss',
    formatMediaSeconds(position),
    '-i',
    source.path,
    '-frames:v',
    '1',
  ];
  if (width != null) {
    args.addAll(<String>['-vf', 'scale=$width:-2']);
  }
  if (normalized == 'jpg') {
    args.addAll(const <String>['-q:v', '2']);
  }
  args.addAll(<String>['-an', outputPath]);
  return args;
}

/// Аргументы FFmpeg для извлечения обложки (attached_pic) или первого кадра.
List<String> buildExtractCoverArgs({
  required MediaProbe probe,
  required File source,
  required String outputPath,
  required MediaTargetSpec target,
}) {
  if (outputPath.trim().isEmpty) {
    throw const EngineException('Не указан путь результата FFmpeg.');
  }
  final normalized = normalizeStillImageFormat(target.extension);
  if (!probe.hasCoverArt && !probe.hasVideo) {
    throw const EngineException(
      'В исходном файле нет обложки или видеодорожки для извлечения.',
    );
  }
  final args = <String>[..._baseArgs()];
  if (probe.hasCoverArt) {
    args.addAll(<String>['-i', source.path]);
    args.addAll(const <String>['-map', '0:v:disp:attached_pic?']);
  } else {
    args.addAll(<String>['-ss', '0.000', '-i', source.path]);
  }
  args.addAll(const <String>['-frames:v', '1']);
  if (normalized == 'jpg') {
    args.addAll(const <String>['-q:v', '2']);
  }
  args.addAll(<String>['-an', outputPath]);
  return args;
}
