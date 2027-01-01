part of 'convert_jobs.dart';

/* ----------------------------------------------------------- media jobs */

void _ensureMediaEngine(MediaEngine engine) {
  if (!engine.isInstalled) {
    throw const EngineException(
      'Медиа-движок FFmpeg недоступен: не найдены ffmpeg и ffprobe '
      '(scripts/fetch_engines.ps1).',
    );
  }
}

Future<JobOutcome> _mediaExtractAudio(
  JobRunContext context,
  MediaEngine engine,
) async {
  context.cancel.throwIfCancelled();
  final source = await _requireSourceFile(context);
  final bytesIn = await source.length();
  _ensureMediaEngine(engine);
  final targetRaw = context.stringOption('targetFormat');
  if (targetRaw == null) {
    throw const EngineException(
      'Не указан целевой формат аудио (targetFormat).',
    );
  }
  final targetFormat = _normalizeExtension(targetRaw);
  const supported = <String>{
    'mp3',
    'm4a',
    'm4b',
    'aac',
    'wav',
    'flac',
    'ogg',
    'opus',
  };
  if (!supported.contains(targetFormat)) {
    throw EngineException(
      'Неизвестный формат аудио «$targetRaw» '
      '(допустимо: mp3, m4a, m4b, aac, wav, flac, ogg, opus).',
    );
  }
  final bitrateKbps = context.intOption('bitrateKbps');
  if (bitrateKbps != null && (bitrateKbps < 8 || bitrateKbps > 512)) {
    throw EngineException(
      'Битрейт аудио должен быть в диапазоне 8..512 кбит/с '
      '(получено $bitrateKbps).',
    );
  }
  final copy = context.boolOption('copy');
  final outputDir = context.stringOption('outputDir');
  final staged = File(
    context.workspace.resolveInside(
      context.workspace.outputDir,
      'staged.$targetFormat',
    ),
  );
  await staged.parent.create(recursive: true);
  context.log(
    'info',
    'Извлечение аудио: ${p.basename(source.path)} → .$targetFormat'
        '${copy ? ' (копирование потока)' : ''}',
  );
  context.progress(0.05, stage: 'Извлечение аудио');
  final produced = await engine.extractAudio(
    source,
    staged,
    bitrateKbps: bitrateKbps,
    copy: copy,
    cancel: context.cancel,
    onProgress: (fraction, stage) => _mapEngineProgress(
      context,
      fraction,
      stage,
      start: 0.1,
      end: 0.85,
      fallbackStage: 'Извлечение аудио',
    ),
  );
  context.cancel.throwIfCancelled();
  await _ensureFileExists(produced, 'извлечение аудио');
  final targetPath = planOutputPath(
    sourcePath: source.path,
    outputDir: outputDir,
    extension: '.$targetFormat',
    suffix: '',
  );
  context.progress(0.9, stage: 'Сохранение результата');
  final committed = await _commitResult(
    context,
    staged: produced,
    targetPath: targetPath,
  );
  context.progress(1.0, stage: 'Готово');
  final bytesOut = await File(committed).length();
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'format': targetFormat,
      'bitrate_kbps': bitrateKbps,
      'copy': copy,
    },
  );
}

Future<JobOutcome> _mediaTrim(JobRunContext context, MediaEngine engine) async {
  context.cancel.throwIfCancelled();
  final source = await _requireSourceFile(context);
  final bytesIn = await source.length();
  _ensureMediaEngine(engine);
  final startSeconds = _optionalDouble(
    context,
    'startSeconds',
    label: 'startSeconds',
  );
  if (startSeconds == null) {
    throw const EngineException('Не указано начало обрезки (startSeconds).');
  }
  if (startSeconds < 0) {
    throw const EngineException('Начало обрезки не может быть отрицательным.');
  }
  final endSeconds = _optionalDouble(
    context,
    'endSeconds',
    label: 'endSeconds',
  );
  final durationSeconds = _optionalDouble(
    context,
    'durationSeconds',
    label: 'durationSeconds',
  );
  if (durationSeconds != null && durationSeconds <= 0) {
    throw const EngineException(
      'Длительность (durationSeconds) должна быть больше нуля.',
    );
  }
  double? effectiveEndSeconds;
  if (endSeconds != null) {
    if (endSeconds <= startSeconds) {
      throw const EngineException('Конец обрезки должен быть позже начала.');
    }
    effectiveEndSeconds = endSeconds;
  } else if (durationSeconds != null) {
    // durationSeconds — длительность фрагмента от startSeconds, а не конец.
    effectiveEndSeconds = startSeconds + durationSeconds;
  }
  if (effectiveEndSeconds != null && !effectiveEndSeconds.isFinite) {
    throw const EngineException('Конец обрезки должен быть конечным числом.');
  }
  final streamCopy = context.boolOption('streamCopy', fallback: true);
  final sourceExt = _sourceExtension(source);
  final outputDir = context.stringOption('outputDir');
  final staged = File(
    context.workspace.resolveInside(
      context.workspace.outputDir,
      'staged.$sourceExt',
    ),
  );
  await staged.parent.create(recursive: true);
  final start = _secondsToDuration(startSeconds);
  final end = effectiveEndSeconds == null
      ? null
      : _secondsToDuration(effectiveEndSeconds);
  context.log(
    'info',
    'Обрезка ${p.basename(source.path)}: ${start.inMilliseconds}–'
        '${end?.inMilliseconds ?? 'конец'} мс'
        '${streamCopy ? ' (копирование потоков)' : ' (перекодирование)'}',
  );
  context.progress(0.05, stage: 'Обрезка медиа');
  final produced = await engine.trim(
    source,
    staged,
    start: start,
    end: end,
    streamCopy: streamCopy,
    cancel: context.cancel,
    onProgress: (fraction, stage) => _mapEngineProgress(
      context,
      fraction,
      stage,
      start: 0.1,
      end: 0.85,
      fallbackStage: 'Обрезка медиа',
    ),
  );
  context.cancel.throwIfCancelled();
  await _ensureFileExists(produced, 'обрезка медиа');
  final targetPath = planOutputPath(
    sourcePath: source.path,
    outputDir: outputDir,
    extension: '.$sourceExt',
    suffix: '_trim',
  );
  context.progress(0.9, stage: 'Сохранение результата');
  final committed = await _commitResult(
    context,
    staged: produced,
    targetPath: targetPath,
  );
  context.progress(1.0, stage: 'Готово');
  final bytesOut = await File(committed).length();
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'start_ms': start.inMilliseconds,
      'end_ms': end?.inMilliseconds,
      'stream_copy': streamCopy,
    },
  );
}

Future<JobOutcome> _mediaNormalize(
  JobRunContext context,
  MediaEngine engine,
) async {
  context.cancel.throwIfCancelled();
  final source = await _requireSourceFile(context);
  final bytesIn = await source.length();
  _ensureMediaEngine(engine);
  final integratedLufs = _doubleOption(context, 'integratedLufs', -16.0);
  if (integratedLufs < -70 || integratedLufs > -5) {
    throw EngineException(
      'Интегрированная громкость (integratedLufs) должна быть в диапазоне '
      '-70..-5 LUFS (получено $integratedLufs).',
    );
  }
  final truePeak = _doubleOption(context, 'truePeak', -1.5);
  if (truePeak < -9 || truePeak > 0) {
    throw EngineException(
      'Истинный пик (truePeak) должен быть в диапазоне -9..0 dBTP '
      '(получено $truePeak).',
    );
  }
  final lra = _doubleOption(context, 'lra', 11.0);
  if (lra < 1 || lra > 50) {
    throw EngineException(
      'Диапазон громкости (lra) должен быть в диапазоне 1..50 '
      '(получено $lra).',
    );
  }
  final bitrateKbps = context.intOption('bitrateKbps');
  if (bitrateKbps != null && (bitrateKbps < 8 || bitrateKbps > 512)) {
    throw EngineException(
      'Битрейт аудио должен быть в диапазоне 8..512 кбит/с '
      '(получено $bitrateKbps).',
    );
  }
  final copyVideo = context.boolOption('copyVideo', fallback: true);
  final sourceExt = _sourceExtension(source);
  final outputDir = context.stringOption('outputDir');
  final staged = File(
    context.workspace.resolveInside(
      context.workspace.outputDir,
      'staged.$sourceExt',
    ),
  );
  await staged.parent.create(recursive: true);
  context.log(
    'info',
    'Нормализация громкости ${p.basename(source.path)}: '
        'I=$integratedLufs LUFS, TP=$truePeak dBTP, LRA=$lra',
  );
  context.progress(0.05, stage: 'Нормализация громкости');
  final produced = await engine.normalizeLoudness(
    source,
    staged,
    integratedLufs: integratedLufs,
    truePeak: truePeak,
    lra: lra,
    bitrateKbps: bitrateKbps,
    copyVideo: copyVideo,
    cancel: context.cancel,
    onProgress: (fraction, stage) => _mapEngineProgress(
      context,
      fraction,
      stage,
      start: 0.1,
      end: 0.85,
      fallbackStage: 'Нормализация громкости',
    ),
  );
  context.cancel.throwIfCancelled();
  await _ensureFileExists(produced, 'нормализация громкости');
  final targetPath = planOutputPath(
    sourcePath: source.path,
    outputDir: outputDir,
    extension: '.$sourceExt',
    suffix: '_normalized',
  );
  context.progress(0.9, stage: 'Сохранение результата');
  final committed = await _commitResult(
    context,
    staged: produced,
    targetPath: targetPath,
  );
  context.progress(1.0, stage: 'Готово');
  final bytesOut = await File(committed).length();
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'integrated_lufs': integratedLufs,
      'true_peak': truePeak,
      'lra': lra,
    },
  );
}

Future<JobOutcome> _mediaCompress(
  JobRunContext context,
  MediaEngine engine,
) async {
  context.cancel.throwIfCancelled();
  final source = await _requireSourceFile(context);
  final bytesIn = await source.length();
  _ensureMediaEngine(engine);
  final targetBytes = context.intOption('targetBytes');
  if (targetBytes == null) {
    throw const EngineException('Не указан целевой размер (targetBytes).');
  }
  if (targetBytes < 1024) {
    throw EngineException(
      'Целевой размер должен быть не меньше 1024 байт '
      '(получено $targetBytes).',
    );
  }
  final audioBitrateKbps = context.intOption('audioBitrateKbps') ?? 96;
  if (audioBitrateKbps < 8 || audioBitrateKbps > 512) {
    throw EngineException(
      'Битрейт аудио должен быть в диапазоне 8..512 кбит/с '
      '(получено $audioBitrateKbps).',
    );
  }
  final twoPass = context.boolOption('twoPass', fallback: true);
  final sourceExt = _sourceExtension(source);
  final outputDir = context.stringOption('outputDir');
  final staged = File(
    context.workspace.resolveInside(
      context.workspace.outputDir,
      'staged.$sourceExt',
    ),
  );
  await staged.parent.create(recursive: true);
  context.log(
    'info',
    'Сжатие ${p.basename(source.path)} до $targetBytes Б '
        '(аудио $audioBitrateKbps кбит/с, '
        '${twoPass ? '2-pass' : '1-pass'})',
  );
  context.progress(0.05, stage: 'Сжатие до целевого размера');
  final result = await engine.compressToSize(
    source,
    staged,
    targetBytes: targetBytes,
    audioBitrateKbps: audioBitrateKbps,
    twoPass: twoPass,
    cancel: context.cancel,
    onProgress: (fraction, stage) => _mapEngineProgress(
      context,
      fraction,
      stage,
      start: 0.1,
      end: 0.85,
      fallbackStage: 'Сжатие до целевого размера',
    ),
  );
  context.cancel.throwIfCancelled();
  if (!result.withinTarget) {
    throw EngineException(
      'Не удалось уложиться в целевой размер: получено '
      '${result.actualBytes} Б при цели $targetBytes Б '
      '(попыток: ${result.attempts}).',
    );
  }
  await _ensureFileExists(result.file, 'сжатие медиа');
  final targetPath = planOutputPath(
    sourcePath: source.path,
    outputDir: outputDir,
    extension: '.$sourceExt',
    suffix: '_compressed',
  );
  context.progress(0.9, stage: 'Сохранение результата');
  final committed = await _commitResult(
    context,
    staged: result.file,
    targetPath: targetPath,
  );
  context.progress(1.0, stage: 'Готово');
  final bytesOut = await File(committed).length();
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'target_bytes': result.targetBytes,
      'actual_bytes': result.actualBytes,
      'video_bitrate_kbps': result.videoBitrateKbps,
      'audio_bitrate_kbps': result.audioBitrateKbps,
      'attempts': result.attempts,
    },
  );
}

Future<JobOutcome> _mediaFrames(
  JobRunContext context,
  MediaEngine engine,
) async {
  context.cancel.throwIfCancelled();
  final source = await _requireSourceFile(context);
  final bytesIn = await source.length();
  _ensureMediaEngine(engine);
  final count = context.intOption('count') ?? 4;
  if (count < 1 || count > 100) {
    throw EngineException(
      'Количество кадров должно быть в диапазоне 1..100 '
      '(получено $count).',
    );
  }
  final format = _normalizeStillFormat(context.stringOption('format'));
  final startSeconds = _optionalDouble(
    context,
    'startSeconds',
    label: 'startSeconds',
  );
  if (startSeconds != null && startSeconds < 0) {
    throw const EngineException(
      'Начало диапазона не может быть отрицательным.',
    );
  }
  final endSeconds = _optionalDouble(
    context,
    'endSeconds',
    label: 'endSeconds',
  );
  if (endSeconds != null && endSeconds <= (startSeconds ?? 0.0)) {
    throw const EngineException('Конец диапазона должен быть позже начала.');
  }
  final width = context.intOption('width');
  if (width != null && (width < 1 || width > 16384)) {
    throw EngineException(
      'Ширина должна быть в диапазоне 1..16384 пикселей '
      '(получено $width).',
    );
  }
  final outputDir = context.stringOption('outputDir');
  final stagingDir = Directory(
    context.workspace.resolveInside(context.workspace.workDir, 'frames'),
  );
  await stagingDir.create(recursive: true);
  context.log(
    'info',
    'Извлечение кадров ${p.basename(source.path)}: $count шт., формат $format',
  );
  context.progress(0.05, stage: 'Извлечение кадров');
  final frames = await engine.extractFrames(
    source,
    stagingDir,
    count: count,
    start: startSeconds == null ? null : _secondsToDuration(startSeconds),
    end: endSeconds == null ? null : _secondsToDuration(endSeconds),
    width: width,
    format: format,
    cancel: context.cancel,
    onProgress: (fraction, stage) => _mapEngineProgress(
      context,
      fraction,
      stage,
      start: 0.1,
      end: 0.85,
      fallbackStage: 'Извлечение кадров',
    ),
  );
  context.cancel.throwIfCancelled();
  if (frames.isEmpty) {
    throw const EngineException('Движок не извлёк ни одного кадра.');
  }
  final targetDir = outputDir != null && outputDir.isNotEmpty
      ? Directory(outputDir).absolute.path
      : p.dirname(source.absolute.path);
  final sourceBase = p.basenameWithoutExtension(source.path);
  final outputs = <String>[];
  for (var i = 0; i < frames.length; i++) {
    context.cancel.throwIfCancelled();
    final frame = frames[i];
    if (!_isInsideDir(stagingDir.path, frame.path)) {
      throw EngineException(
        'Движок вернул кадр вне рабочего каталога: ${p.basename(frame.path)}',
      );
    }
    await _ensureFileExists(frame, 'извлечение кадров');
    final frameName = p.basename(frame.path);
    final targetPath = _uniquePath(
      targetDir,
      '${sourceBase}_${p.basenameWithoutExtension(frameName)}',
      p.extension(frameName),
    );
    context.progress(
      0.86 + 0.12 * ((i + 1) / frames.length),
      stage: 'Сохранение кадра ${i + 1}/${frames.length}',
    );
    outputs.add(
      await _commitResult(context, staged: frame, targetPath: targetPath),
    );
  }
  context.progress(1.0, stage: 'Готово');
  final bytesOut = await _totalBytes(outputs);
  return JobOutcome(
    outputs: outputs,
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'frames': outputs.length,
      'format': format,
      'width': width,
      'count': count,
    },
  );
}

Future<JobOutcome> _mediaCover(
  JobRunContext context,
  MediaEngine engine,
) async {
  context.cancel.throwIfCancelled();
  final source = await _requireSourceFile(context);
  final bytesIn = await source.length();
  _ensureMediaEngine(engine);
  final format = _normalizeStillFormat(context.stringOption('format'));
  final outputDir = context.stringOption('outputDir');
  final staged = File(
    context.workspace.resolveInside(
      context.workspace.outputDir,
      'staged.$format',
    ),
  );
  await staged.parent.create(recursive: true);
  context.log(
    'info',
    'Извлечение обложки ${p.basename(source.path)} (формат $format)',
  );
  context.progress(0.05, stage: 'Извлечение обложки');
  final produced = await engine.extractCover(
    source,
    staged,
    cancel: context.cancel,
  );
  context.cancel.throwIfCancelled();
  await _ensureFileExists(produced, 'извлечение обложки');
  final targetPath = planOutputPath(
    sourcePath: source.path,
    outputDir: outputDir,
    extension: '.$format',
    suffix: '_cover',
  );
  context.progress(0.85, stage: 'Сохранение результата');
  final committed = await _commitResult(
    context,
    staged: produced,
    targetPath: targetPath,
  );
  context.progress(1.0, stage: 'Готово');
  final bytesOut = await File(committed).length();
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{'format': format},
  );
}

/* -------------------------------------------------------- speech.transcribe */

const Set<String> _whisperTranscriptFormats = <String>{
  'txt',
  'srt',
  'vtt',
  'md',
};

/// Разбирает опциональные `formats`/`format` задания `speech.transcribe`.
///
/// Возвращает `null`, если поля не заданы (тогда используются булевы флаги
/// `txt`/`srt`/`vtt`/`md`). Поддерживает строку (в том числе через запятую) и
/// список строк; `markdown` — алиас `md`.
Set<String>? _whisperRequestedFormats(JobRunContext context) {
  final raw = context.input['formats'] ?? context.input['format'];
  if (raw == null) return null;
  final tokens = <String>[];
  void addToken(Object? item) {
    if (item is! String) {
      throw const EngineException(
        'Форматы расшифровки (formats/format) должны быть строкой или '
        'списком строк.',
      );
    }
    for (final part in item.split(',')) {
      var normalized = part.trim().toLowerCase();
      while (normalized.startsWith('.')) {
        normalized = normalized.substring(1);
      }
      if (normalized.isEmpty) continue;
      tokens.add(normalized == 'markdown' ? 'md' : normalized);
    }
  }

  if (raw is String) {
    addToken(raw);
  } else if (raw is List) {
    for (final item in raw) {
      addToken(item);
    }
  } else {
    throw const EngineException(
      'Форматы расшифровки (formats/format) должны быть строкой или списком '
      'строк.',
    );
  }
  if (tokens.isEmpty) {
    throw const EngineException(
      'Не выбран ни один формат расшифровки '
      '(допустимо: txt, srt, vtt, md).',
    );
  }
  final result = <String>{};
  for (final token in tokens) {
    if (!_whisperTranscriptFormats.contains(token)) {
      throw EngineException(
        'Неизвестный формат расшифровки «$token» '
        '(допустимо: txt, srt, vtt, md).',
      );
    }
    result.add(token);
  }
  return result;
}

Future<JobOutcome> _speechTranscribe(
  JobRunContext context,
  WhisperEngine engine,
) async {
  context.cancel.throwIfCancelled();
  final source = await _requireSourceFile(context);
  final bytesIn = await source.length();
  final requestedFormats = _whisperRequestedFormats(context);
  final language = context.stringOption('language') ?? 'auto';
  final threadsRaw = context.intOption('threads');
  final int? threads = threadsRaw == null || threadsRaw <= 0
      ? null
      : threadsRaw;
  final translate = context.boolOption('translate');
  bool txt;
  bool srt;
  bool vtt;
  bool md;
  if (requestedFormats != null) {
    txt = requestedFormats.contains('txt');
    srt = requestedFormats.contains('srt');
    vtt = requestedFormats.contains('vtt');
    md = requestedFormats.contains('md');
  } else {
    txt = context.boolOption('txt', fallback: true);
    srt = context.boolOption('srt', fallback: true);
    vtt = context.boolOption('vtt', fallback: false);
    md = context.boolOption('md', fallback: false);
    if (!txt && !srt && !vtt && !md) {
      txt = true;
      srt = true;
    }
  }
  final modelRaw =
      context.stringOption('modelPath') ?? context.stringOption('model');
  File? selectedModel;
  if (modelRaw != null) {
    selectedModel = engine.resolveModelSelection(modelRaw);
  }
  if (!engine.isInstalled && selectedModel == null) {
    throw const EngineException(
      'Движок Whisper недоступен: не найдены whisper-cli.exe или модель '
      'Whisper (scripts/fetch_engines.ps1).',
    );
  }
  final options = WhisperOptions(
    language: language,
    threads: threads,
    translate: translate,
    outputTxt: txt,
    outputSrt: srt,
    outputVtt: vtt,
    outputMd: md,
    modelPath: selectedModel?.path,
  );
  options.validate();
  context.log(
    'info',
    'Расшифровка речи: ${p.basename(source.path)} '
        '(язык $language${translate ? ', перевод на английский' : ''}'
        '${selectedModel == null ? '' : ', модель ${p.basename(selectedModel.path)}'})',
  );
  context.progress(0.05, stage: 'Подготовка Whisper');
  final result = await engine.transcribe(
    source,
    options: options,
    workDir: context.workspace.workDir,
    cancel: context.cancel,
    onProgress: (fraction, stage) => _mapEngineProgress(
      context,
      fraction,
      stage,
      start: 0.1,
      end: 0.8,
      fallbackStage: 'Распознавание речи',
    ),
  );
  context.cancel.throwIfCancelled();
  final outputDir = context.stringOption('outputDir');
  final entries =
      <({String extension, String label, File? file, List<int>? bytes})>[
            if (txt)
              (
                extension: '.txt',
                label: 'TXT',
                file: result.txtFile,
                bytes: null,
              ),
            if (srt)
              (
                extension: '.srt',
                label: 'SRT',
                file: result.srtFile,
                bytes: null,
              ),
            if (vtt)
              (
                extension: '.vtt',
                label: 'VTT',
                file: result.vttFile,
                bytes: null,
              ),
            if (md)
              (
                extension: '.md',
                label: 'Markdown',
                file: result.mdFile,
                bytes: result.mdFile == null
                    ? utf8.encode(
                        WhisperEngine.buildMarkdownTranscript(
                          title: p.basenameWithoutExtension(source.path),
                          text: result.text,
                        ),
                      )
                    : null,
              ),
          ]
          .where((entry) => entry.file != null || entry.bytes != null)
          .toList(growable: false);
  final outputs = <String>[];
  for (var i = 0; i < entries.length; i++) {
    context.cancel.throwIfCancelled();
    final entry = entries[i];
    final List<int> bytes;
    final file = entry.file;
    if (file != null) {
      await _ensureFileExists(file, 'расшифровка ${entry.label}');
      bytes = await _readBytes(file, 'результат расшифровки');
    } else {
      bytes = entry.bytes!;
    }
    final staged = await _stageBytes(
      context,
      'transcript${entry.extension}',
      bytes,
    );
    final targetPath = planOutputPath(
      sourcePath: source.path,
      outputDir: outputDir,
      extension: entry.extension,
      suffix: '_transcript',
    );
    context.progress(
      0.8 + 0.15 * ((i + 1) / entries.length),
      stage: 'Сохранение ${entry.label}',
    );
    outputs.add(
      await _commitResult(context, staged: staged, targetPath: targetPath),
    );
  }
  if (outputs.isEmpty) {
    throw const EngineException('Движок Whisper не вернул файлов результата.');
  }
  context.progress(1.0, stage: 'Готово');
  final bytesOut = await _totalBytes(outputs);
  return JobOutcome(
    outputs: outputs,
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'segments': result.segments.length,
      'characters': result.text.length,
      'duration_ms': result.duration?.inMilliseconds ?? 0,
      'language': result.language ?? options.normalizedLanguage,
    },
  );
}
