import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/error/app_exception.dart';
import '../../core/logging/app_logger.dart';
import '../../core/process/cancellation.dart';
import '../../core/process/process_runner.dart';
import '../base_engine.dart';
import '../sidecar/ffmpeg_progress.dart';
import '../sidecar/sidecar_paths.dart';
import 'ffmpeg_arguments.dart';
import 'media_engine.dart';

export 'ffmpeg_arguments.dart';
export 'media_engine.dart';

/// Медиа-движок на FFmpeg/FFprobe (sidecar-бинарники `ffmpeg.exe`,
/// `ffprobe.exe` из каталога `engines/`).
///
/// Все подпроцессы запускаются только через [ProcessRunner] (неблокирующее
/// чтение вывода, отмена деревом процессов, таймауты). Результаты пишутся
/// через временный файл рядом с целью и атомарно подменяют её; passlog-файлы
/// 2-pass удаляются в `finally`.
class FfmpegMediaEngine
    implements
        MediaEngine,
        MediaConvertTuningSupport,
        MediaEncoderCapabilitySupport {
  FfmpegMediaEngine({
    required this.paths,
    this.runner = const ProcessRunner(),
    this.timeout = const Duration(minutes: 10),
  });

  final SidecarPaths paths;
  final ProcessRunner runner;
  final Duration timeout;

  static int _tempCounter = 0;

  Future<Set<String>>? _encoderListFuture;

  String get ffmpegExecutable => paths.executablePath('ffmpeg.exe');
  String get ffprobeExecutable => paths.executablePath('ffprobe.exe');

  String get _nullSink => Platform.isWindows ? 'NUL' : '/dev/null';

  @override
  String get id => 'ffmpeg';

  @override
  String get displayName => 'FFmpeg';

  @override
  EngineKind get kind => EngineKind.media;

  @override
  bool get isInstalled =>
      File(ffmpegExecutable).existsSync() &&
      File(ffprobeExecutable).existsSync();

  @override
  Future<void> dispose() async {
    AppLogger.debug('media', 'Адаптер ffmpeg освобождён');
  }

  void _ensureInstalled() {
    if (!File(ffmpegExecutable).existsSync()) {
      throw EngineNotFoundException(id, path: ffmpegExecutable);
    }
    if (!File(ffprobeExecutable).existsSync()) {
      throw EngineNotFoundException(id, path: ffprobeExecutable);
    }
  }

  Future<void> _ensureSource(File file) async {
    if (!await file.exists()) {
      throw EngineException('Исходный файл не найден: ${file.path}');
    }
  }

  bool _samePath(File a, File b) {
    final left = p.normalize(p.absolute(a.path));
    final right = p.normalize(p.absolute(b.path));
    if (Platform.isWindows) {
      return left.toLowerCase() == right.toLowerCase();
    }
    return left == right;
  }

  void _ensureDistinct(File source, File target) {
    if (_samePath(source, target)) {
      throw EngineException(
        'Исходный и целевой файл совпадают: ${p.basename(source.path)}.',
      );
    }
  }

  String _tail(String text, {int lines = 4}) {
    final all = text
        .split(RegExp(r'\r?\n'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList(growable: false);
    if (all.isEmpty) return '';
    final start = all.length > lines ? all.length - lines : 0;
    return all.sublist(start).join(' | ');
  }

  /* ----------------------------------------------------------- capabilities */

  /// Проверяет наличие энкодера в установленной сборке FFmpeg.
  ///
  /// Список `ffmpeg -encoders` запрашивается один раз и кэшируется; при
  /// ошибке/отмене кэш сбрасывается, чтобы следующий вызов повторил запрос.
  @override
  Future<bool> supportsEncoder(
    String encoderName, {
    CancellationToken? cancel,
  }) async {
    _ensureInstalled();
    cancel?.throwIfCancelled();
    final name = encoderName.trim();
    if (name.isEmpty) return false;
    final encoders = await _loadEncoders(cancel: cancel);
    cancel?.throwIfCancelled();
    return encoders.contains(name);
  }

  Future<Set<String>> _loadEncoders({CancellationToken? cancel}) async {
    final cached = _encoderListFuture;
    if (cached != null) return cached;
    final future = _fetchEncoders(cancel: cancel);
    _encoderListFuture = future;
    try {
      return await future;
    } on Object {
      if (identical(_encoderListFuture, future)) {
        _encoderListFuture = null;
      }
      rethrow;
    }
  }

  Future<Set<String>> _fetchEncoders({CancellationToken? cancel}) async {
    cancel?.throwIfCancelled();
    final result = await runner.run(
      ProcessRequest(
        executable: ffmpegExecutable,
        arguments: const <String>[
          '-hide_banner',
          '-loglevel',
          'error',
          '-encoders',
        ],
        timeout: const Duration(seconds: 30),
        maxOutputBytes: 2 * 1024 * 1024,
      ),
      cancel: cancel,
    );
    if (!result.success) {
      final tail = _tail(
        result.stderr.isNotEmpty ? result.stderr : result.stdout,
      );
      throw MediaFormatException(
        'Не удалось получить список энкодеров FFmpeg '
        '(код ${result.exitCode})${tail.isEmpty ? '' : ': $tail'}.',
      );
    }
    return parseFfmpegEncoderList('${result.stdout}\n${result.stderr}');
  }

  Future<void> _ensureEncoderAvailable(
    String encoderName, {
    CancellationToken? cancel,
  }) async {
    final available = await supportsEncoder(encoderName, cancel: cancel);
    if (available) return;
    if (encoderName == kH266CodecName) {
      throw const MediaFormatException(
        'Кодирование H.266/VVC (libvvenc) недоступно: в установленной сборке '
        'FFmpeg отсутствует энкодер libvvenc. Обновите FFmpeg '
        '(scripts/fetch_engines.ps1) или выберите другой кодек/формат.',
      );
    }
    throw MediaFormatException(
      'Энкодер «$encoderName» недоступен в установленной сборке FFmpeg.',
    );
  }

  /// До запуска кодирования проверяет наличие `libvvenc`, если цель или
  /// явный видео-кодек требуют H.266/VVC. Ошибки параметров (конфликт кодека,
  /// `copyVideo`) остаются за `buildConvertArgs`/`buildTrimReencodeArgs`.
  Future<void> _ensureH266EncoderIfNeeded({
    required MediaTargetSpec target,
    String? videoCodec,
    bool copyVideo = false,
    CancellationToken? cancel,
  }) async {
    if (copyVideo || !target.isVideoContainer) return;
    String? pseudoCodec;
    if (target.pseudoCodec != null) {
      pseudoCodec = normalizeVideoCodec(target.pseudoCodec!);
    }
    String? explicitCodec;
    if (videoCodec != null) {
      final raw = videoCodec.trim().toLowerCase();
      if (raw == 'copy') return;
      explicitCodec = normalizeVideoCodec(videoCodec);
    }
    if (pseudoCodec != null &&
        explicitCodec != null &&
        pseudoCodec != explicitCodec) {
      return;
    }
    final effective = explicitCodec ?? pseudoCodec;
    if (effective != kH266CodecName) return;
    await _ensureEncoderAvailable(kH266CodecName, cancel: cancel);
  }

  /* --------------------------------------------------------------- health */

  @override
  Future<EngineHealth> probe() async {
    final missing = <String>[
      if (!File(ffmpegExecutable).existsSync()) 'ffmpeg.exe',
      if (!File(ffprobeExecutable).existsSync()) 'ffprobe.exe',
    ];
    if (missing.isNotEmpty) {
      return EngineHealth.unavailable(
        id,
        message:
            'Не найдены бинарники: ${missing.join(', ')} (scripts/fetch_engines.ps1)',
        path: ffmpegExecutable,
      );
    }
    try {
      final ffmpeg = await runner.run(
        ProcessRequest(
          executable: ffmpegExecutable,
          arguments: const <String>['-version'],
          timeout: const Duration(seconds: 20),
        ),
      );
      final ffprobe = await runner.run(
        ProcessRequest(
          executable: ffprobeExecutable,
          arguments: const <String>['-version'],
          timeout: const Duration(seconds: 20),
        ),
      );
      if (!ffmpeg.success || !ffprobe.success) {
        return EngineHealth.unavailable(
          id,
          message:
              'Проверка версии завершилась с кодами ${ffmpeg.exitCode}/${ffprobe.exitCode}',
          path: ffmpegExecutable,
        );
      }
      final ffmpegVersion =
          RegExp(r'ffmpeg\s+version\s+(\S+)')
              .firstMatch('${ffmpeg.stdout}\n${ffmpeg.stderr}')
              ?.group(1) ??
          'unknown';
      final ffprobeVersion =
          RegExp(r'ffprobe\s+version\s+(\S+)')
              .firstMatch('${ffprobe.stdout}\n${ffprobe.stderr}')
              ?.group(1) ??
          'unknown';
      bool? hasVvenc;
      try {
        hasVvenc = await supportsEncoder(kH266CodecName);
      } on Object catch (error) {
        AppLogger.debug('media', 'Список энкодеров FFmpeg недоступен: $error');
      }
      return EngineHealth(
        engineId: id,
        available: true,
        version: 'FFmpeg $ffmpegVersion / FFprobe $ffprobeVersion',
        path: ffmpegExecutable,
        message: 'готов',
        details: <String, Object?>{
          'ffmpeg': ffmpegVersion,
          'ffprobe': ffprobeVersion,
          'ffmpeg_path': ffmpegExecutable,
          'ffprobe_path': ffprobeExecutable,
          'libvvenc': ?hasVvenc,
        },
      );
    } on AppException catch (error) {
      return EngineHealth.unavailable(
        id,
        message: error.message,
        path: ffmpegExecutable,
      );
    }
  }

  /* -------------------------------------------------------------- process */

  Future<ProcessResult> _runFfmpeg(
    List<String> arguments, {
    CancellationToken? cancel,
    Duration? duration,
    void Function(double fraction, String? stage)? onProgress,
    String? stage,
    Duration? timeoutOverride,
  }) async {
    cancel?.throwIfCancelled();
    final parser = (duration != null && duration.inMilliseconds > 0)
        ? FfmpegProgressParser(duration: duration)
        : null;
    // Если длительность неизвестна — сообщаем только этап без процентов.
    onProgress?.call(0, stage);
    final execution = await runner.start(
      ProcessRequest(
        executable: ffmpegExecutable,
        arguments: arguments,
        timeout: timeoutOverride ?? timeout,
        maxOutputBytes: 4 * 1024 * 1024,
        progressParser: parser?.parse,
      ),
      cancel: cancel,
    );
    final subscription = (onProgress != null && parser != null)
        ? execution.progress.listen((percent) {
            onProgress((percent / 100).clamp(0.0, 0.99), stage);
          })
        : null;
    try {
      final result = await execution.result;
      if (!result.success) {
        final tail = _tail(
          result.stderr.isNotEmpty ? result.stderr : result.stdout,
        );
        throw EngineException(
          'FFmpeg завершился с кодом ${result.exitCode}'
          '${tail.isEmpty ? '' : ': $tail'}',
          exitCode: result.exitCode,
        );
      }
      return result;
    } finally {
      await subscription?.cancel();
    }
  }

  File _stagingFile(File target) {
    final extension = p.extension(target.path);
    final base = p.basenameWithoutExtension(target.path);
    final stamp = DateTime.now().microsecondsSinceEpoch;
    _tempCounter++;
    final name = '.$base.of_part_${stamp}_$_tempCounter$extension';
    return File(p.join(target.parent.path, name));
  }

  Future<void> _replaceFile(File staged, File target) async {
    if (await target.exists()) {
      await target.delete();
    }
    await staged.rename(target.path);
  }

  Future<void> _runToStaged({
    required File target,
    required List<String> Function(String stagedPath) argsBuilder,
    required String stage,
    CancellationToken? cancel,
    Duration? duration,
    void Function(double fraction, String? stage)? onProgress,
    bool reportDone = true,
  }) async {
    final staged = _stagingFile(target);
    try {
      // Сначала валидация/сборка аргументов (чистые функции), затем диск и процесс.
      final arguments = argsBuilder(staged.path);
      await target.parent.create(recursive: true);
      await _runFfmpeg(
        arguments,
        cancel: cancel,
        duration: duration,
        onProgress: onProgress,
        stage: stage,
      );
      if (!await staged.exists()) {
        throw EngineException(
          'FFmpeg не создал файл ${p.basename(target.path)}.',
        );
      }
      final length = await staged.length();
      if (length <= 0) {
        throw EngineException(
          'Результат FFmpeg пуст: ${p.basename(target.path)}.',
        );
      }
      await _replaceFile(staged, target);
      if (reportDone) onProgress?.call(1.0, 'Готово');
    } finally {
      if (await staged.exists()) {
        try {
          await staged.delete();
        } on FileSystemException catch (error) {
          AppLogger.debug('media', 'Не удалось удалить временный файл: $error');
        }
      }
    }
  }

  /* ---------------------------------------------------------------- probe */

  @override
  Future<MediaProbe> probeMedia(File file, {CancellationToken? cancel}) async {
    _ensureInstalled();
    cancel?.throwIfCancelled();
    await _ensureSource(file);
    final size = await file.length();
    final result = await runner.run(
      ProcessRequest(
        executable: ffprobeExecutable,
        arguments: buildFfprobeArgs(file),
        timeout: const Duration(seconds: 60),
        maxOutputBytes: 8 * 1024 * 1024,
      ),
      cancel: cancel,
    );
    if (!result.success) {
      final tail = _tail(
        result.stderr.isNotEmpty ? result.stderr : result.stdout,
      );
      throw MediaProbeException(
        'ffprobe завершился с кодом ${result.exitCode}'
        '${tail.isEmpty ? '' : ': $tail'}',
      );
    }
    return parseFfprobeJson(result.stdout, fallbackSizeBytes: size);
  }

  /* --------------------------------------------------------------- convert */

  @override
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
  }) {
    return convertWithTuning(
      source,
      target,
      videoCodec: videoCodec,
      audioCodec: audioCodec,
      crf: crf,
      preset: preset,
      audioBitrateKbps: audioBitrateKbps,
      width: width,
      height: height,
      copyVideo: copyVideo,
      copyAudio: copyAudio,
      start: start,
      duration: duration,
      fastStart: fastStart,
      cancel: cancel,
      onProgress: onProgress,
    );
  }

  @override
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
  }) async {
    _ensureInstalled();
    cancel?.throwIfCancelled();
    if (frameRate != null) validateFrameRate(frameRate);
    if (sampleRate != null) validateSampleRate(sampleRate);
    await _ensureSource(source);
    _ensureDistinct(source, target);
    final spec = MediaTargetSpec.parse(target);
    await _ensureH266EncoderIfNeeded(
      target: spec,
      videoCodec: videoCodec,
      copyVideo: copyVideo,
      cancel: cancel,
    );
    final probe = await probeMedia(source, cancel: cancel);
    await _runToStaged(
      target: target,
      stage: 'Конвертация',
      cancel: cancel,
      duration: probe.duration,
      onProgress: onProgress,
      argsBuilder: (stagedPath) => buildConvertArgs(
        probe: probe,
        source: source,
        outputPath: stagedPath,
        target: spec,
        videoCodec: videoCodec,
        audioCodec: audioCodec,
        crf: crf,
        preset: preset,
        audioBitrateKbps: audioBitrateKbps,
        width: width,
        height: height,
        copyVideo: copyVideo,
        copyAudio: copyAudio,
        start: start,
        duration: duration,
        fastStart: fastStart,
        frameRate: frameRate,
        sampleRate: sampleRate,
      ),
    );
    return target;
  }

  /* ---------------------------------------------------------- extractAudio */

  @override
  Future<File> extractAudio(
    File source,
    File target, {
    String? codec,
    int? bitrateKbps,
    bool copy = false,
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  }) async {
    _ensureInstalled();
    cancel?.throwIfCancelled();
    await _ensureSource(source);
    _ensureDistinct(source, target);
    final spec = MediaTargetSpec.parse(target);
    final probe = await probeMedia(source, cancel: cancel);
    await _runToStaged(
      target: target,
      stage: 'Извлечение аудио',
      cancel: cancel,
      duration: probe.duration,
      onProgress: onProgress,
      argsBuilder: (stagedPath) => buildExtractAudioArgs(
        probe: probe,
        source: source,
        outputPath: stagedPath,
        target: spec,
        codec: codec,
        bitrateKbps: bitrateKbps,
        copy: copy,
      ),
    );
    return target;
  }

  /* ----------------------------------------------------------------- trim */

  @override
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
  }) async {
    _ensureInstalled();
    cancel?.throwIfCancelled();
    await _ensureSource(source);
    _ensureDistinct(source, target);
    if (start.isNegative) {
      throw const EngineException(
        'Начало обрезки не может быть отрицательным.',
      );
    }
    if (end != null && end <= start) {
      throw const EngineException('Конец обрезки должен быть позже начала.');
    }
    final spec = MediaTargetSpec.parse(target);
    await _ensureH266EncoderIfNeeded(
      target: spec,
      videoCodec: videoCodec,
      cancel: cancel,
    );
    final probe = await probeMedia(source, cancel: cancel);
    final total = probe.duration;
    if (total != null && start >= total) {
      throw EngineException(
        'Начало обрезки (${formatMediaSeconds(start)} с) за пределами '
        'длительности файла (${formatMediaSeconds(total)} с).',
      );
    }
    Duration effectiveEnd;
    if (end != null) {
      effectiveEnd = (total != null && end > total) ? total : end;
    } else if (total != null) {
      effectiveEnd = total;
    } else {
      throw const EngineException(
        'Не задан конец обрезки, а длительность исходного файла неизвестна.',
      );
    }
    // [end] — абсолютный конец фрагмента; FFmpeg получает длительность
    // фрагмента `-t (end - start)`.
    final outDuration = effectiveEnd - start;
    if (outDuration <= Duration.zero) {
      throw const EngineException(
        'Итоговая длительность обрезки должна быть больше нуля.',
      );
    }

    if (streamCopy) {
      try {
        await _runToStaged(
          target: target,
          stage: 'Обрезка (копирование)',
          cancel: cancel,
          duration: outDuration,
          onProgress: onProgress,
          argsBuilder: (stagedPath) => buildTrimArgs(
            source: source,
            outputPath: stagedPath,
            target: spec,
            start: start,
            duration: outDuration,
          ),
        );
        return target;
      } on EngineException catch (error) {
        if (!reencodeIfNeeded) rethrow;
        AppLogger.warn(
          'media',
          'Копирование потоков при обрезке не удалось, выполняется перекодирование: ${error.message}',
        );
      }
    }
    await _runToStaged(
      target: target,
      stage: 'Обрезка (перекодирование)',
      cancel: cancel,
      duration: outDuration,
      onProgress: onProgress,
      argsBuilder: (stagedPath) => buildTrimReencodeArgs(
        probe: probe,
        source: source,
        outputPath: stagedPath,
        target: spec,
        start: start,
        duration: outDuration,
        videoCodec: videoCodec,
        audioCodec: audioCodec,
      ),
    );
    return target;
  }

  /* ------------------------------------------------------ normalizeLoudness */

  @override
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
  }) async {
    _ensureInstalled();
    cancel?.throwIfCancelled();
    await _ensureSource(source);
    _ensureDistinct(source, target);
    final spec = MediaTargetSpec.parse(target);
    final probe = await probeMedia(source, cancel: cancel);
    await _runToStaged(
      target: target,
      stage: 'Нормализация громкости',
      cancel: cancel,
      duration: probe.duration,
      onProgress: onProgress,
      argsBuilder: (stagedPath) => buildNormalizeLoudnessArgs(
        probe: probe,
        source: source,
        outputPath: stagedPath,
        target: spec,
        integratedLufs: integratedLufs,
        truePeak: truePeak,
        lra: lra,
        audioCodec: audioCodec,
        bitrateKbps: bitrateKbps,
        copyVideo: copyVideo,
      ),
    );
    return target;
  }

  /* -------------------------------------------------------- compressToSize */

  Future<void> _cleanupPasslog(String passlogPrefix) async {
    final dirName = p.dirname(passlogPrefix);
    final prefixName = p.basename(passlogPrefix);
    const suffixes = <String>[
      '.log',
      '.log.mbtree',
      '-0.log',
      '-0.log.mbtree',
      '-1.log',
      '-1.log.mbtree',
    ];
    for (final suffix in suffixes) {
      final file = File('$passlogPrefix$suffix');
      if (await file.exists()) {
        try {
          await file.delete();
        } on FileSystemException catch (error) {
          AppLogger.debug('media', 'Не удалось удалить passlog-файл: $error');
        }
      }
    }
    final dir = Directory(dirName);
    if (!await dir.exists()) return;
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is File && p.basename(entity.path).startsWith(prefixName)) {
        try {
          await entity.delete();
        } on FileSystemException catch (error) {
          AppLogger.debug('media', 'Не удалось удалить passlog-файл: $error');
        }
      }
    }
  }

  @override
  Future<MediaCompressResult> compressToSize(
    File source,
    File target, {
    required int targetBytes,
    int? audioBitrateKbps = 96,
    bool twoPass = true,
    bool allowSinglePassFallback = true,
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  }) async {
    _ensureInstalled();
    cancel?.throwIfCancelled();
    await _ensureSource(source);
    _ensureDistinct(source, target);
    if (targetBytes < 1024) {
      throw const EngineException('Целевой размер должен быть не меньше 1 КБ.');
    }
    if (audioBitrateKbps != null) validateAudioBitrateKbps(audioBitrateKbps);
    final spec = MediaTargetSpec.parse(target);
    final probe = await probeMedia(source, cancel: cancel);
    if (!probe.hasVideo && !probe.hasAudio) {
      throw const EngineException(
        'В исходном файле нет аудио- или видеодорожек.',
      );
    }
    final duration = probe.duration;
    if (duration == null || duration.inMilliseconds <= 0) {
      throw const EngineException(
        'Не удалось определить длительность файла для расчёта битрейта.',
      );
    }
    if (probe.hasVideo) {
      return _compressVideoToSize(
        source: source,
        target: target,
        spec: spec,
        probe: probe,
        duration: duration,
        targetBytes: targetBytes,
        audioBitrateKbps: audioBitrateKbps,
        twoPass: twoPass,
        allowSinglePassFallback: allowSinglePassFallback,
        cancel: cancel,
        onProgress: onProgress,
      );
    }
    return _compressAudioToSize(
      source: source,
      target: target,
      spec: spec,
      probe: probe,
      duration: duration,
      targetBytes: targetBytes,
      cancel: cancel,
      onProgress: onProgress,
    );
  }

  Future<MediaCompressResult> _compressVideoToSize({
    required File source,
    required File target,
    required MediaTargetSpec spec,
    required MediaProbe probe,
    required Duration duration,
    required int targetBytes,
    required int? audioBitrateKbps,
    required bool twoPass,
    required bool allowSinglePassFallback,
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  }) async {
    if (!const <String>{'mp4', 'mov', 'mkv', 'm4v'}.contains(spec.extension)) {
      throw EngineException(
        'Сжатие видео до размера поддерживается только для MP4/MOV/MKV/M4V '
        '(получено «.${spec.extension}»).',
      );
    }
    final seconds = duration.inMilliseconds / 1000.0;
    final totalKbps = (targetBytes * 8) / seconds / 1000.0;
    final hasAudio = probe.hasAudio;
    final audioKbps =
        (hasAudio && audioBitrateKbps != null && audioBitrateKbps > 0)
        ? audioBitrateKbps
        : 0;
    final reserveFactor = 0.98;
    final initialVideoKbps = ((totalKbps - audioKbps) * reserveFactor).floor();
    if (initialVideoKbps < 16) {
      throw EngineException(
        'Целевой размер $targetBytes Б слишком мал для видео длительностью '
        '${formatMediaSeconds(duration)} с (доступно $initialVideoKbps кбит/с).',
      );
    }
    const maxAttempts = 3;
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final passlogPrefix = p.join(
      target.parent.path,
      '.of_pass_${stamp}_${_tempCounter++}',
    );
    var videoKbps = initialVideoKbps;
    var attempt = 0;
    int? lastActual;
    await target.parent.create(recursive: true);
    try {
      while (attempt < maxAttempts) {
        attempt++;
        cancel?.throwIfCancelled();
        final staged = _stagingFile(target);
        try {
          if (twoPass) {
            var pass2Done = false;
            try {
              await _runFfmpeg(
                buildCompressPass1Args(
                  source: source,
                  videoBitrateKbps: videoKbps,
                  passlogPrefix: passlogPrefix,
                  nullSink: _nullSink,
                ),
                cancel: cancel,
                duration: duration,
                onProgress: onProgress,
                stage: 'Проход 1/2 (попытка $attempt, $videoKbps кбит/с)',
              );
              await _runFfmpeg(
                buildCompressPass2Args(
                  source: source,
                  outputPath: staged.path,
                  target: spec,
                  videoBitrateKbps: videoKbps,
                  passlogPrefix: passlogPrefix,
                  hasAudio: hasAudio,
                  audioBitrateKbps: audioBitrateKbps,
                ),
                cancel: cancel,
                duration: duration,
                onProgress: onProgress,
                stage: 'Проход 2/2 (попытка $attempt, $videoKbps кбит/с)',
              );
              pass2Done = true;
            } on EngineException catch (error) {
              if (!allowSinglePassFallback) rethrow;
              AppLogger.warn(
                'media',
                '2-pass сжатие не удалось, выполняется одиночный проход: ${error.message}',
              );
              if (await staged.exists()) {
                await staged.delete();
              }
            }
            if (!pass2Done) {
              await _runFfmpeg(
                buildCompressSinglePassArgs(
                  source: source,
                  outputPath: staged.path,
                  target: spec,
                  videoBitrateKbps: videoKbps,
                  hasAudio: hasAudio,
                  audioBitrateKbps: audioBitrateKbps,
                ),
                cancel: cancel,
                duration: duration,
                onProgress: onProgress,
                stage: 'Кодирование (попытка $attempt, $videoKbps кбит/с)',
              );
            }
          } else {
            await _runFfmpeg(
              buildCompressSinglePassArgs(
                source: source,
                outputPath: staged.path,
                target: spec,
                videoBitrateKbps: videoKbps,
                hasAudio: hasAudio,
                audioBitrateKbps: audioBitrateKbps,
              ),
              cancel: cancel,
              duration: duration,
              onProgress: onProgress,
              stage: 'Кодирование (попытка $attempt, $videoKbps кбит/с)',
            );
          }
          if (!await staged.exists()) {
            throw const EngineException(
              'FFmpeg не создал файл результата сжатия.',
            );
          }
          final actual = await staged.length();
          if (actual <= 0) {
            throw const EngineException('Результат сжатия пуст.');
          }
          lastActual = actual;
          if (actual <= targetBytes) {
            await _replaceFile(staged, target);
            onProgress?.call(1.0, 'Готово');
            return MediaCompressResult(
              file: target,
              targetBytes: targetBytes,
              actualBytes: actual,
              videoBitrateKbps: videoKbps,
              audioBitrateKbps: audioKbps > 0 ? audioKbps : null,
              attempts: attempt,
            );
          }
          final scaled = (videoKbps * targetBytes / actual * 0.94).floor();
          final next = scaled >= videoKbps ? videoKbps - 1 : scaled;
          if (next < 16) break;
          videoKbps = next;
        } finally {
          if (await staged.exists()) {
            try {
              await staged.delete();
            } on FileSystemException catch (error) {
              AppLogger.debug(
                'media',
                'Не удалось удалить временный файл: $error',
              );
            }
          }
        }
      }
      throw EngineException(
        'Не удалось сжать видео до $targetBytes Б за $maxAttempts попытки '
        '(последний размер: ${lastActual ?? 0} Б, битрейт: $videoKbps кбит/с).',
      );
    } finally {
      await _cleanupPasslog(passlogPrefix);
    }
  }

  Future<MediaCompressResult> _compressAudioToSize({
    required File source,
    required File target,
    required MediaTargetSpec spec,
    required MediaProbe probe,
    required Duration duration,
    required int targetBytes,
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  }) async {
    if (spec.is3cx ||
        !const <String>{
          'mp3',
          'm4a',
          'm4b',
          'aac',
          'ogg',
          'oga',
          'opus',
        }.contains(spec.extension)) {
      throw EngineException(
        'Сжатие до размера поддерживается для видео или аудиоформатов '
        'MP3/M4A/AAC/OGG/OPUS (получено «.${spec.extension}»).',
      );
    }
    final seconds = duration.inMilliseconds / 1000.0;
    final maxKbps = spec.extension == 'mp3' ? 320 : 256;
    var kbps = ((targetBytes * 8) / seconds / 1000.0).floor();
    if (kbps > maxKbps) kbps = maxKbps;
    if (kbps < 16) {
      throw EngineException(
        'Целевой размер $targetBytes Б слишком мал для аудио длительностью '
        '${formatMediaSeconds(duration)} с (доступно $kbps кбит/с).',
      );
    }
    const maxAttempts = 3;
    var attempt = 0;
    int? lastActual;
    await target.parent.create(recursive: true);
    while (attempt < maxAttempts) {
      attempt++;
      cancel?.throwIfCancelled();
      final staged = _stagingFile(target);
      try {
        await _runFfmpeg(
          buildAudioCompressArgs(
            source: source,
            outputPath: staged.path,
            target: spec,
            bitrateKbps: kbps,
          ),
          cancel: cancel,
          duration: duration,
          onProgress: onProgress,
          stage: 'Сжатие аудио (попытка $attempt, $kbps кбит/с)',
        );
        if (!await staged.exists()) {
          throw const EngineException(
            'FFmpeg не создал файл результата сжатия.',
          );
        }
        final actual = await staged.length();
        if (actual <= 0) {
          throw const EngineException('Результат сжатия пуст.');
        }
        lastActual = actual;
        if (actual <= targetBytes) {
          await _replaceFile(staged, target);
          onProgress?.call(1.0, 'Готово');
          return MediaCompressResult(
            file: target,
            targetBytes: targetBytes,
            actualBytes: actual,
            videoBitrateKbps: null,
            audioBitrateKbps: kbps,
            attempts: attempt,
          );
        }
        final scaled = (kbps * targetBytes / actual * 0.9).floor();
        final next = scaled >= kbps ? kbps - 1 : scaled;
        if (next < 16) break;
        kbps = next;
      } finally {
        if (await staged.exists()) {
          try {
            await staged.delete();
          } on FileSystemException catch (error) {
            AppLogger.debug(
              'media',
              'Не удалось удалить временный файл: $error',
            );
          }
        }
      }
    }
    throw EngineException(
      'Не удалось сжать аудио до $targetBytes Б за $maxAttempts попытки '
      '(последний размер: ${lastActual ?? 0} Б, битрейт: $kbps кбит/с).',
    );
  }

  /* --------------------------------------------------------- extractFrames */

  @override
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
  }) async {
    _ensureInstalled();
    cancel?.throwIfCancelled();
    await _ensureSource(source);
    if (count < 1 || count > 100) {
      throw EngineException(
        'Количество кадров должно быть в диапазоне 1..100 (получено $count).',
      );
    }
    final normalized = normalizeStillImageFormat(format);
    if (width != null) validateDimension(width, 'Ширина');
    final begin = start ?? Duration.zero;
    if (begin.isNegative) {
      throw const EngineException(
        'Начало диапазона не может быть отрицательным.',
      );
    }
    if (end != null && end <= begin) {
      throw const EngineException('Конец диапазона должен быть позже начала.');
    }
    final probe = await probeMedia(source, cancel: cancel);
    if (!probe.hasVideo) {
      throw const EngineException(
        'В исходном файле нет видеодорожки для извлечения кадров.',
      );
    }
    final finish = end ?? probe.duration;
    if (finish == null || finish <= begin) {
      throw const EngineException(
        'Не удалось определить диапазон для извлечения кадров.',
      );
    }
    final spanMs = finish.inMilliseconds - begin.inMilliseconds;
    await outputDir.create(recursive: true);
    final created = <File>[];
    final frames = <File>[];
    try {
      for (var i = 0; i < count; i++) {
        cancel?.throwIfCancelled();
        final positionMs =
            begin.inMilliseconds + ((i + 0.5) * spanMs / count).floor();
        final position = Duration(milliseconds: positionMs);
        final name = 'frame_${(i + 1).toString().padLeft(3, '0')}.$normalized';
        final frame = File(p.join(outputDir.path, name));
        _ensureDistinct(source, frame);
        await _runToStaged(
          target: frame,
          stage: 'Кадр ${i + 1} из $count',
          cancel: cancel,
          onProgress: onProgress,
          reportDone: false,
          argsBuilder: (stagedPath) => buildExtractFrameArgs(
            source: source,
            outputPath: stagedPath,
            position: position,
            format: normalized,
            width: width,
          ),
        );
        created.add(frame);
        frames.add(frame);
        onProgress?.call((i + 1) / count, 'Кадр ${i + 1} из $count');
      }
      onProgress?.call(1.0, 'Готово');
      return frames;
    } on Object {
      for (final file in created) {
        try {
          if (await file.exists()) await file.delete();
        } on FileSystemException catch (error) {
          AppLogger.debug('media', 'Не удалось удалить кадр: $error');
        }
      }
      rethrow;
    }
  }

  /* ---------------------------------------------------------- extractCover */

  @override
  Future<File> extractCover(
    File source,
    File target, {
    CancellationToken? cancel,
  }) async {
    _ensureInstalled();
    cancel?.throwIfCancelled();
    await _ensureSource(source);
    _ensureDistinct(source, target);
    final spec = MediaTargetSpec.parse(target);
    final probe = await probeMedia(source, cancel: cancel);
    await _runToStaged(
      target: target,
      stage: 'Извлечение обложки',
      cancel: cancel,
      argsBuilder: (stagedPath) => buildExtractCoverArgs(
        probe: probe,
        source: source,
        outputPath: stagedPath,
        target: spec,
      ),
    );
    return target;
  }

  /* ------------------------------------------------------- prepareSpeechWav */

  /// Готовит аудио для `whisper.cpp`: перекодирует в PCM WAV 16 кГц mono
  /// (`-vn -ac 1 -ar 16000 -c:a pcm_s16le`) во временный файл рядом с [target]
  /// и атомарно переносит результат.
  ///
  /// Требует аудиодорожку во входном файле. Результат проверяется на
  /// существование и размер больше заголовка WAV (44 байта); при ошибке
  /// временные файлы удаляются.
  Future<File> prepareSpeechWav(
    File source,
    File target, {
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  }) async {
    _ensureInstalled();
    cancel?.throwIfCancelled();
    await _ensureSource(source);
    _ensureDistinct(source, target);
    final probe = await probeMedia(source, cancel: cancel);
    if (!probe.hasAudio) {
      throw const EngineException(
        'В исходном файле нет аудиодорожки для подготовки речи.',
      );
    }
    await _runToStaged(
      target: target,
      stage: 'Подготовка аудио 16 кГц',
      cancel: cancel,
      duration: probe.duration,
      onProgress: onProgress,
      argsBuilder: (stagedPath) =>
          buildSpeechWavArgs(source: source, outputPath: stagedPath),
    );
    if (!await target.exists()) {
      throw EngineException(
        'FFmpeg не создал WAV для Whisper: ${p.basename(target.path)}.',
      );
    }
    final length = await target.length();
    if (length <= 44) {
      try {
        await target.delete();
      } on FileSystemException catch (error) {
        AppLogger.debug('media', 'Не удалось удалить пустой WAV: $error');
      }
      throw EngineException(
        'FFmpeg создал пустой или повреждённый WAV для Whisper: '
        '${p.basename(target.path)} ($length Б).',
      );
    }
    return target;
  }

  /* -------------------------------------------------------------- execute */

  File _requireInput(List<File> inputs, String operation) {
    if (inputs.isEmpty) {
      throw EngineException('Операция «$operation» требует входной файл.');
    }
    return inputs.first;
  }

  File _resolveTarget(
    EngineRequest request, {
    required String operation,
    String? Function()? defaultName,
  }) {
    final raw = request.options['target'];
    if (raw is String && raw.trim().isNotEmpty) {
      return File(raw.trim());
    }
    final outputDir = request.outputDir;
    if (outputDir == null || outputDir.trim().isEmpty) {
      throw EngineException(
        'Для операции «$operation» не указан целевой файл '
        '(options["target"] или outputDir + output_name).',
      );
    }
    final rawName = request.options['output_name'];
    String? name;
    if (rawName is String && rawName.trim().isNotEmpty) {
      name = rawName.trim();
    } else {
      name = defaultName?.call();
    }
    if (name == null || name.trim().isEmpty) {
      throw EngineException(
        'Для операции «$operation» не указано имя результирующего файла '
        '(options["output_name"] или format).',
      );
    }
    return File(p.join(outputDir, name.trim()));
  }

  Duration? _durationOption(
    Map<String, Object?> options,
    String millisKey,
    String secondsKey,
  ) {
    final rawMs = options[millisKey];
    if (rawMs is Duration) return rawMs;
    if (rawMs is num) return Duration(milliseconds: rawMs.round());
    final rawSeconds = options[secondsKey];
    if (rawSeconds is num) {
      return Duration(milliseconds: (rawSeconds * 1000).round());
    }
    return null;
  }

  int? _intOption(Map<String, Object?> options, String key) {
    final value = options[key];
    if (value is int) return value;
    if (value is num) return value.round();
    if (value is String) return int.tryParse(value.trim());
    return null;
  }

  double? _doubleOption(Map<String, Object?> options, String key) {
    final value = options[key];
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value.trim());
    return null;
  }

  bool _boolOption(
    Map<String, Object?> options,
    String key,
    bool defaultValue,
  ) {
    final value = options[key];
    return value is bool ? value : defaultValue;
  }

  String _defaultOutputName(File source, Map<String, Object?> options) {
    final rawFormat = options['format'];
    var extension = p.extension(source.path).replaceFirst('.', '');
    if (rawFormat is String && rawFormat.trim().isNotEmpty) {
      extension = rawFormat.trim().toLowerCase().replaceFirst(
        RegExp(r'^\.'),
        '',
      );
    }
    final stem = p.basenameWithoutExtension(source.path);
    if (extension.isEmpty) {
      throw const EngineException(
        'Не удалось определить расширение результата (укажите options["format"]).',
      );
    }
    return '$stem.$extension';
  }

  @override
  Future<EngineResult> execute(
    EngineRequest request, {
    required CancellationToken cancel,
    void Function(EngineProgress progress)? onProgress,
  }) async {
    cancel.throwIfCancelled();
    _ensureInstalled();
    final options = request.options;
    final inputs = request.inputs.map(File.new).toList(growable: false);

    void report(double fraction, String? stage) {
      onProgress?.call(
        EngineProgress(
          percent: (fraction * 100).clamp(0, 100).toDouble(),
          stage: stage,
        ),
      );
    }

    switch (request.operation) {
      case 'probe':
        final source = _requireInput(inputs, request.operation);
        final probe = await probeMedia(source, cancel: cancel);
        final json = probe.toJson();
        return EngineResult(
          exitCode: 0,
          metadata: <String, Object?>{
            'engine': id,
            'operation': 'probe',
            'probe': json,
            'json': jsonEncode(json),
          },
        );
      case 'convert':
        final source = _requireInput(inputs, request.operation);
        final target = _resolveTarget(
          request,
          operation: 'convert',
          defaultName: () => _defaultOutputName(source, options),
        );
        await convertWithTuning(
          source,
          target,
          videoCodec: options['video_codec'] as String?,
          audioCodec: options['audio_codec'] as String?,
          crf: _intOption(options, 'crf'),
          preset: options['preset'] as String?,
          audioBitrateKbps: _intOption(options, 'audio_bitrate_kbps'),
          width: _intOption(options, 'width'),
          height: _intOption(options, 'height'),
          copyVideo: _boolOption(options, 'copy_video', false),
          copyAudio: _boolOption(options, 'copy_audio', false),
          start: _durationOption(options, 'start_ms', 'start'),
          duration: _durationOption(options, 'duration_ms', 'duration'),
          fastStart: _boolOption(options, 'fast_start', true),
          frameRate: _doubleOption(options, 'frame_rate'),
          sampleRate: _intOption(options, 'sample_rate'),
          cancel: cancel,
          onProgress: report,
        );
        return EngineResult(
          exitCode: 0,
          outputs: <String>[target.path],
          metadata: <String, Object?>{'engine': id, 'operation': 'convert'},
        );
      case 'extractAudio':
        final source = _requireInput(inputs, request.operation);
        final target = _resolveTarget(
          request,
          operation: 'extractAudio',
          defaultName: () => _defaultOutputName(source, options),
        );
        await extractAudio(
          source,
          target,
          codec: options['codec'] as String?,
          bitrateKbps: _intOption(options, 'bitrate_kbps'),
          copy: _boolOption(options, 'copy', false),
          cancel: cancel,
          onProgress: report,
        );
        return EngineResult(
          exitCode: 0,
          outputs: <String>[target.path],
          metadata: <String, Object?>{
            'engine': id,
            'operation': 'extractAudio',
          },
        );
      case 'trim':
        final source = _requireInput(inputs, request.operation);
        final target = _resolveTarget(
          request,
          operation: 'trim',
          defaultName: () => _defaultOutputName(source, options),
        );
        final start = _durationOption(options, 'start_ms', 'start');
        if (start == null) {
          throw const EngineException(
            'Для операции «trim» не указано начало обрезки (options["start_ms"]).',
          );
        }
        await trim(
          source,
          target,
          start: start,
          end: _durationOption(options, 'end_ms', 'end'),
          streamCopy: _boolOption(options, 'stream_copy', true),
          reencodeIfNeeded: _boolOption(options, 'reencode_if_needed', true),
          videoCodec: options['video_codec'] as String?,
          audioCodec: options['audio_codec'] as String?,
          cancel: cancel,
          onProgress: report,
        );
        return EngineResult(
          exitCode: 0,
          outputs: <String>[target.path],
          metadata: <String, Object?>{'engine': id, 'operation': 'trim'},
        );
      case 'normalizeLoudness':
        final source = _requireInput(inputs, request.operation);
        final target = _resolveTarget(
          request,
          operation: 'normalizeLoudness',
          defaultName: () => _defaultOutputName(source, options),
        );
        await normalizeLoudness(
          source,
          target,
          integratedLufs: _doubleOption(options, 'integrated_lufs') ?? -16.0,
          truePeak: _doubleOption(options, 'true_peak') ?? -1.5,
          lra: _doubleOption(options, 'lra') ?? 11.0,
          audioCodec: options['audio_codec'] as String?,
          bitrateKbps: _intOption(options, 'bitrate_kbps'),
          copyVideo: _boolOption(options, 'copy_video', true),
          cancel: cancel,
          onProgress: report,
        );
        return EngineResult(
          exitCode: 0,
          outputs: <String>[target.path],
          metadata: <String, Object?>{
            'engine': id,
            'operation': 'normalizeLoudness',
          },
        );
      case 'compressToSize':
        final source = _requireInput(inputs, request.operation);
        final target = _resolveTarget(
          request,
          operation: 'compressToSize',
          defaultName: () => _defaultOutputName(source, options),
        );
        final targetBytes = _intOption(options, 'target_bytes');
        if (targetBytes == null) {
          throw const EngineException(
            'Для операции «compressToSize» не указан целевой размер '
            '(options["target_bytes"]).',
          );
        }
        final result = await compressToSize(
          source,
          target,
          targetBytes: targetBytes,
          audioBitrateKbps: _intOption(options, 'audio_bitrate_kbps') ?? 96,
          twoPass: _boolOption(options, 'two_pass', true),
          allowSinglePassFallback: _boolOption(
            options,
            'single_pass_fallback',
            true,
          ),
          cancel: cancel,
          onProgress: report,
        );
        return EngineResult(
          exitCode: 0,
          outputs: <String>[result.file.path],
          metrics: <String, Object?>{
            'target_bytes': result.targetBytes,
            'actual_bytes': result.actualBytes,
            'video_bitrate_kbps': result.videoBitrateKbps,
            'audio_bitrate_kbps': result.audioBitrateKbps,
            'attempts': result.attempts,
          },
          metadata: <String, Object?>{
            'engine': id,
            'operation': 'compressToSize',
          },
        );
      case 'extractFrames':
        final source = _requireInput(inputs, request.operation);
        final outputDir = request.outputDir;
        if (outputDir == null || outputDir.trim().isEmpty) {
          throw const EngineException(
            'Для операции «extractFrames» не указан каталог результатов.',
          );
        }
        final frames = await extractFrames(
          source,
          Directory(outputDir),
          count: _intOption(options, 'count') ?? 4,
          start: _durationOption(options, 'start_ms', 'start'),
          end: _durationOption(options, 'end_ms', 'end'),
          width: _intOption(options, 'width'),
          format: options['format'] as String? ?? 'jpg',
          cancel: cancel,
          onProgress: report,
        );
        return EngineResult(
          exitCode: 0,
          outputs: frames.map((file) => file.path).toList(growable: false),
          metadata: <String, Object?>{
            'engine': id,
            'operation': 'extractFrames',
            'count': frames.length,
          },
        );
      case 'extractCover':
        final source = _requireInput(inputs, request.operation);
        final target = _resolveTarget(
          request,
          operation: 'extractCover',
          defaultName: () => 'cover.${options['format'] as String? ?? 'jpg'}',
        );
        await extractCover(source, target, cancel: cancel);
        return EngineResult(
          exitCode: 0,
          outputs: <String>[target.path],
          metadata: <String, Object?>{
            'engine': id,
            'operation': 'extractCover',
          },
        );
      default:
        throw EngineException(
          'Операция «${request.operation}» не поддерживается движком FFmpeg.',
        );
    }
  }
}
