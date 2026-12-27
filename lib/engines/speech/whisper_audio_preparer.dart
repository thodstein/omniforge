import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/error/app_exception.dart';
import '../../core/logging/app_logger.dart';
import '../../core/process/cancellation.dart';
import '../media/ffmpeg_media_engine.dart';

/// Подготавливает входной аудиофайл для `whisper.cpp` (16 кГц mono PCM WAV).
///
/// [workDir] — временный каталог запуска распознавания, который вызывающий код
/// очищает в `finally`. Возвращённый файл располагается внутри [workDir]
/// (либо это исходный WAV, если FFmpeg недоступен).
typedef WhisperAudioPreparer = Future<File> Function(
  File input,
  Directory workDir,
  CancellationToken? cancel,
);

/// Имя подготовленного WAV-файла внутри рабочего каталога запуска Whisper.
const String kWhisperPreparedWavName = 'whisper_16k_mono.wav';

/// Размер заголовка WAV-файла (44 байта): результат должен быть больше.
const int _kWavHeaderBytes = 44;

/// Создаёт препроцессор для `WhisperEngine` на базе медиа-движка [mediaEngine].
///
/// Когда доступен FFmpeg ([FfmpegMediaEngine]), вход всегда приводится к
/// формату `whisper.cpp` (`-vn -ac 1 -ar 16000 -c:a pcm_s16le`), включая WAV с
/// другой частотой дискретизации или числом каналов. Если FFmpeg недоступен,
/// WAV передаётся как есть (с предупреждением в журнал), а не-WAV отклоняется
/// [EngineException] с понятным сообщением.
WhisperAudioPreparer buildWhisperAudioPreparer(MediaEngine mediaEngine) {
  return (File input, Directory workDir, CancellationToken? cancel) async {
    cancel?.throwIfCancelled();
    final ffmpeg = mediaEngine is FfmpegMediaEngine && mediaEngine.isInstalled
        ? mediaEngine
        : null;
    if (ffmpeg == null) {
      if (p.extension(input.path).toLowerCase() == '.wav') {
        AppLogger.warn(
          'speech',
          'FFmpeg недоступен: WAV «${p.basename(input.path)}» передаётся в '
              'whisper.cpp без перекодирования в 16 кГц mono.',
        );
        return input;
      }
      throw const EngineException(
        'Для не-WAV аудио нужен FFmpeg: установите ffmpeg и ffprobe '
        '(scripts/fetch_engines.ps1) или подготовьте WAV 16 кГц mono заранее.',
      );
    }
    try {
      await workDir.create(recursive: true);
    } on FileSystemException catch (error) {
      throw EngineException(
        'Не удалось создать каталог подготовки аудио Whisper: ${error.message}',
        cause: error,
      );
    }
    final target = File(p.join(workDir.path, kWhisperPreparedWavName));
    var keep = false;
    try {
      final prepared = await ffmpeg.prepareSpeechWav(
        input,
        target,
        cancel: cancel,
      );
      cancel?.throwIfCancelled();
      if (!await prepared.exists()) {
        throw EngineException(
          'FFmpeg не создал WAV для Whisper: ${p.basename(target.path)}.',
        );
      }
      final length = await prepared.length();
      if (length <= _kWavHeaderBytes) {
        throw EngineException(
          'FFmpeg создал пустой или повреждённый WAV для Whisper: '
          '${p.basename(target.path)} ($length Б).',
        );
      }
      keep = true;
      return prepared;
    } on FileSystemException catch (error) {
      throw EngineException(
        'Не удалось подготовить аудио для Whisper: ${error.message}',
        cause: error,
      );
    } finally {
      if (!keep) {
        try {
          if (await target.exists()) await target.delete();
        } on FileSystemException catch (error) {
          AppLogger.debug(
            'speech',
            'Не удалось удалить временный WAV Whisper: $error',
          );
        }
      }
    }
  };
}
