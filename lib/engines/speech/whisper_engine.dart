import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/error/app_exception.dart';
import '../../core/logging/app_logger.dart';
import '../../core/process/cancellation.dart';
import '../../core/process/process_runner.dart';
import '../base_engine.dart';
import '../sidecar/sidecar_paths.dart';
import 'whisper_audio_preparer.dart';

export 'whisper_audio_preparer.dart';

final RegExp _languagePattern = RegExp(r'^[a-z]{2,3}(-[a-z0-9]{2,8})?$');
final RegExp _progressPattern = RegExp(
  r'progress\s*=\s*(\d{1,3}(?:\.\d+)?)\s*%',
  caseSensitive: false,
);
final RegExp _detectedLanguagePattern = RegExp(
  r'auto-detected language:\s*([A-Za-z_-]+)',
  caseSensitive: false,
);
final RegExp _srtTimingPattern = RegExp(
  r'^(\d+):(\d{2}):(\d{2})[,.](\d{1,3})\s*-->\s*(\d+):(\d{2}):(\d{2})[,.](\d{1,3})(?:\s+.*)?$',
);

/// Параметры офлайн-расшифровки Whisper (`whisper.cpp`).
class WhisperOptions {
  const WhisperOptions({
    this.language = 'auto',
    this.threads,
    this.translate = false,
    this.outputTxt = false,
    this.outputSrt = false,
    this.outputVtt = false,
    this.outputMd = false,
    this.modelPath,
    this.timeout = const Duration(minutes: 30),
  });

  /// Язык аудио: `auto`, `ru`, `en`, ... (код ISO 639-1/2 или `auto`).
  final String language;

  /// Число потоков CPU (`-t`); `null` — значение whisper-cli по умолчанию.
  final int? threads;

  /// Переводить речь на английский (`-tr`).
  final bool translate;

  /// Сохранить результат в `.txt`.
  final bool outputTxt;

  /// Сохранить субтитры в `.srt`.
  final bool outputSrt;

  /// Сохранить субтитры в `.vtt`.
  final bool outputVtt;

  /// Сохранить расшифровку в Markdown (`.md` с заголовком и текстом).
  final bool outputMd;

  /// Переопределение пути к GGML-модели Whisper.
  final String? modelPath;

  /// Таймаут процесса распознавания.
  final Duration timeout;

  /// Нормализованный код языка (нижний регистр, `_` → `-`).
  String get normalizedLanguage =>
      language.trim().toLowerCase().replaceAll('_', '-');

  /// Проверяет параметры; при ошибке бросает [EngineException].
  void validate() {
    final normalized = normalizedLanguage;
    if (normalized != 'auto' && !_languagePattern.hasMatch(normalized)) {
      throw EngineException(
        'Некорректный код языка Whisper «$language». '
        'Используйте auto, ru, en или другой код языка.',
      );
    }
    final value = threads;
    if (value != null && (value < 1 || value > 256)) {
      throw const EngineException(
        'Число потоков Whisper должно быть от 1 до 256.',
      );
    }
    if (timeout <= Duration.zero) {
      throw const EngineException(
        'Таймаут распознавания Whisper должен быть положительным.',
      );
    }
  }
}

/// Сегмент расшифровки с таймкодами (SRT-блок).
class WhisperSegment {
  const WhisperSegment({
    required this.start,
    required this.end,
    required this.text,
  });

  final Duration start;
  final Duration end;
  final String text;

  Duration get duration => end - start;

  @override
  bool operator ==(Object other) =>
      other is WhisperSegment &&
      other.start == start &&
      other.end == end &&
      other.text == text;

  @override
  int get hashCode => Object.hash(start, end, text);

  @override
  String toString() =>
      'WhisperSegment(${start.inMilliseconds}..${end.inMilliseconds} мс: $text)';
}

/// Результат расшифровки аудио.
class WhisperResult {
  const WhisperResult({
    required this.text,
    required this.segments,
    this.txtFile,
    this.srtFile,
    this.vttFile,
    this.mdFile,
    this.language,
    this.duration,
  });

  /// Полный распознанный текст.
  final String text;

  /// Сегменты с таймкодами (из SRT).
  final List<WhisperSegment> segments;

  /// Сохранённый `.txt` (если запрошен).
  final File? txtFile;

  /// Сохранённые субтитры `.srt` (если запрошены).
  final File? srtFile;

  /// Сохранённые субтитры `.vtt` (если запрошены).
  final File? vttFile;

  /// Сохранённый Markdown `.md` (если запрошен).
  final File? mdFile;

  /// Язык (определённый или заданный).
  final String? language;

  /// Время выполнения процесса whisper-cli.
  final Duration? duration;
}

/// Адаптер офлайн-расшифровки речи на базе `whisper-cli.exe` (whisper.cpp,
/// Windows sidecar + GGML-модель в `models/whisper/`).
///
/// Все процессы запускаются только через [ProcessRunner] с неблокирующим
/// чтением вывода, таймаутом и отменой. Временные файлы создаются в
/// изолированном подкаталоге и удаляются в `finally`; запрошенные `.txt`/
/// `.srt`/`.vtt`/`.md` копируются в [workDir] (если задан) или рядом с
/// аудиофайлом без перезаписи существующих файлов. Перед распознаванием может
/// выполняться подготовка аудио (16 кГц mono PCM WAV) через [audioPreparer].
class WhisperEngine implements ProcessingEngineAdapter {
  WhisperEngine({
    required this.paths,
    this.runner = const ProcessRunner(),
    this.audioPreparer,
  });

  static const String engineId = 'whisper';
  static const String executableName = 'whisper-cli.exe';
  static const String defaultModelRelativePath = 'whisper/ggml-small-q5_1.bin';
  static const String modelEnvVar = 'OMNIFORGE_WHISPER_MODEL';
  static const String fallbackVersion = 'b5907';

  final SidecarPaths paths;
  final ProcessRunner runner;

  /// Опциональная подготовка аудио (обычно FFmpeg → 16 кГц mono PCM WAV).
  ///
  /// В production передаётся из `whisperEngineProvider`
  /// ([buildWhisperAudioPreparer]); если `null`, исходный файл передаётся в
  /// `whisper-cli` как есть.
  final WhisperAudioPreparer? audioPreparer;

  @override
  String get id => engineId;

  @override
  String get displayName => 'Whisper (whisper.cpp)';

  @override
  EngineKind get kind => EngineKind.speech;

  /// Путь к `whisper-cli.exe`.
  String get executablePath => paths.executablePath(executableName);

  /// Путь к модели Whisper по умолчанию в `models/`.
  String get defaultModelPath =>
      p.join(paths.modelsDir.path, 'whisper', 'ggml-small-q5_1.bin');

  /// Путь к модели с учётом приоритета: [WhisperOptions.modelPath] →
  /// `OMNIFORGE_WHISPER_MODEL` → [defaultModelPath].
  String resolveModelPath([WhisperOptions options = const WhisperOptions()]) {
    final explicit = options.modelPath?.trim();
    if (explicit != null && explicit.isNotEmpty) return explicit;
    final env = Platform.environment[modelEnvVar]?.trim();
    if (env != null && env.isNotEmpty) return env;
    return defaultModelPath;
  }

  /// Разрешает значение `modelPath`/`model` из задания/API в файл модели.
  ///
  /// Поддерживаются:
  /// * путь к файлу модели (абсолютный или относительный с разделителями);
  /// * имя модели (`small`, `medium`, `small-q5_1`, ...) — ищется в
  ///   `paths.modelsDir/whisper/`: `ggml-<model>.bin`, затем
  ///   `ggml-<model>-q5_1.bin`;
  /// * имя файла без пути (`ggml-small-q5_1.bin`) — ищется там же.
  ///
  /// При отсутствии файла бросает [EngineException] с русским сообщением.
  File resolveModelSelection(String raw) {
    final value = raw.trim();
    if (value.isEmpty) {
      throw const EngineException(
        'Не указан путь или имя модели Whisper (modelPath/model).',
      );
    }
    final looksLikePath =
        p.isAbsolute(value) ||
        value.contains('/') ||
        value.contains(r'\') ||
        value.contains(':');
    if (looksLikePath) {
      final explicit = File(value);
      if (!explicit.existsSync()) {
        throw EngineException(
          'Файл модели Whisper не найден: ${explicit.path}. '
          'Укажите существующий файл модели или имя small/medium.',
        );
      }
      return explicit;
    }
    final whisperDir = Directory(p.join(paths.modelsDir.path, 'whisper'));
    final lower = value.toLowerCase();
    final candidates = <String>[];
    if (lower.endsWith('.bin')) {
      candidates.add(value);
    } else {
      final stem = lower.startsWith('ggml-') ? value : 'ggml-$value';
      candidates.add('$stem.bin');
      if (!RegExp(r'-(q\d_\d|f16|f32)$', caseSensitive: false).hasMatch(stem)) {
        candidates.add('$stem-q5_1.bin');
      }
    }
    for (final name in candidates) {
      final candidate = File(p.join(whisperDir.path, name));
      if (candidate.existsSync()) return candidate;
    }
    throw EngineException(
      'Модель Whisper «$value» не найдена в ${whisperDir.path} '
      '(ожидались ${candidates.join(' или ')}).',
    );
  }

  /// Формирует Markdown-расшифровку: заголовок с именем аудио и текст.
  static String buildMarkdownTranscript({
    required String title,
    required String text,
  }) {
    final normalizedTitle = title.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
    final heading = normalizedTitle.isEmpty
        ? 'Расшифровка аудио'
        : 'Расшифровка: $normalizedTitle';
    final body = text.replaceAll('\r\n', '\n').trim();
    final buffer = StringBuffer('# $heading\n');
    if (body.isNotEmpty) {
      buffer.write('\n$body\n');
    }
    return buffer.toString();
  }

  bool get isInstalled =>
      Platform.isWindows &&
      File(executablePath).existsSync() &&
      File(resolveModelPath()).existsSync();

  @override
  Future<EngineHealth> probe() async {
    final exe = File(executablePath);
    if (!Platform.isWindows) {
      return EngineHealth.unavailable(
        engineId,
        message:
            'Движок Whisper ($executableName) является Windows sidecar и недоступен на этой платформе.',
        path: exe.path,
      );
    }
    if (!exe.existsSync()) {
      return EngineHealth.unavailable(
        engineId,
        message:
            'Бинарник $executableName не найден в ${paths.enginesDir.path} '
            '(scripts/fetch_engines.ps1).',
        path: exe.path,
      );
    }
    final modelFile = File(resolveModelPath());
    if (!modelFile.existsSync()) {
      return EngineHealth.unavailable(
        engineId,
        message:
            'Модель Whisper не найдена: ${modelFile.path}. '
            'Укажите $modelEnvVar или установите модель (scripts/fetch_engines.ps1).',
        path: exe.path,
      );
    }
    try {
      final result = await runner.run(
        ProcessRequest(
          executable: exe.path,
          arguments: const <String>['--version'],
          timeout: const Duration(seconds: 15),
        ),
      );
      final output = '${result.stdout}\n${result.stderr}'.trim();
      final match = RegExp(
        r'whisper\.cpp\s+version:\s*([^\s\r\n]+)',
        caseSensitive: false,
      ).firstMatch(output);
      final version = match?.group(1)?.trim();
      if (result.exitCode != 0 && version == null) {
        return EngineHealth.unavailable(
          engineId,
          message:
              'Проверка версии whisper-cli завершилась с кодом ${result.exitCode}.',
          path: exe.path,
        );
      }
      final resolvedVersion = version == null || version.isEmpty
          ? fallbackVersion
          : version;
      return EngineHealth(
        engineId: engineId,
        available: true,
        version: resolvedVersion,
        path: exe.path,
        message: 'готов',
        details: <String, Object?>{
          'executable': executableName,
          'model': modelFile.path,
          'model_bytes': modelFile.lengthSync(),
          'platform': 'windows',
        },
      );
    } on AppException catch (error) {
      return EngineHealth.unavailable(
        engineId,
        message: error.message,
        path: exe.path,
      );
    }
  }

  /// Собирает аргументы `whisper-cli.exe`.
  ///
  /// Всегда запрашивает `.srt` (нужен для сегментов с таймкодами) и `-pp`
  /// (прогресс в stderr); `.txt`/`.vtt` — по флагам [WhisperOptions].
  static List<String> buildArguments({
    required File audio,
    required WhisperOptions options,
    required String modelPath,
    required String outputPrefix,
  }) {
    options.validate();
    final threads = options.threads;
    return <String>[
      '-m',
      modelPath,
      '-f',
      audio.path,
      '-l',
      options.normalizedLanguage,
      if (threads != null) ...<String>['-t', '$threads'],
      if (options.translate) '-tr',
      '-osrt',
      if (options.outputTxt) '-otxt',
      if (options.outputVtt) '-ovtt',
      '-of',
      outputPrefix,
      '-pp',
    ];
  }

  /// Извлекает долю прогресса 0..1 из строки
  /// `whisper_print_progress_callback: progress = 42%`.
  static double? parseProgressFraction(String line) {
    final match = _progressPattern.firstMatch(line);
    if (match == null) return null;
    final value = double.tryParse(match.group(1)!);
    if (value == null) return null;
    return (value / 100).clamp(0.0, 1.0).toDouble();
  }

  /// Разбирает SRT-файл whisper.cpp в сегменты.
  ///
  /// Поддерживает CRLF/LF, BOM, запятую или точку в миллисекундах, отсутствие
  /// строки индекса, многострочный текст сегмента (склеивается через `\n`,
  /// внешние пробелы обрезаются). Бросает [FormatException] при повреждённом
  /// блоке.
  static List<WhisperSegment> parseSrt(String content) {
    final normalized = content
        .replaceFirst('\uFEFF', '')
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n');
    if (normalized.trim().isEmpty) return <WhisperSegment>[];
    final lines = normalized.split('\n');
    final segments = <WhisperSegment>[];
    var index = 0;
    while (index < lines.length) {
      while (index < lines.length && lines[index].trim().isEmpty) {
        index++;
      }
      if (index >= lines.length) break;
      final block = <String>[];
      while (index < lines.length && lines[index].trim().isNotEmpty) {
        block.add(lines[index]);
        index++;
      }
      Match? timing;
      var timingIndex = -1;
      for (var i = 0; i < block.length && i < 2; i++) {
        final match = _srtTimingPattern.firstMatch(block[i].trim());
        if (match != null) {
          timing = match;
          timingIndex = i;
          break;
        }
      }
      if (timing == null) {
        throw FormatException(
          'Блок SRT без корректного таймкода: «${block.take(2).join(' / ')}»',
        );
      }
      if (timingIndex == 1 && int.tryParse(block[0].trim()) == null) {
        throw FormatException(
          'Некорректный номер субтитра SRT: «${block[0].trim()}»',
        );
      }
      final start = _parseSrtTime(
        timing.group(1)!,
        timing.group(2)!,
        timing.group(3)!,
        timing.group(4)!,
      );
      final end = _parseSrtTime(
        timing.group(5)!,
        timing.group(6)!,
        timing.group(7)!,
        timing.group(8)!,
      );
      final text = block.sublist(timingIndex + 1).join('\n').trim();
      segments.add(WhisperSegment(start: start, end: end, text: text));
    }
    return segments;
  }

  static Duration _parseSrtTime(
    String hoursText,
    String minutesText,
    String secondsText,
    String millisText,
  ) {
    final hours = int.parse(hoursText);
    final minutes = int.parse(minutesText);
    final seconds = int.parse(secondsText);
    if (minutes > 59 || seconds > 59) {
      throw FormatException(
        'Некорректный таймкод SRT: $hoursText:$minutesText:$secondsText',
      );
    }
    final millis = int.parse(millisText.padRight(3, '0'));
    return Duration(
      hours: hours,
      minutes: minutes,
      seconds: seconds,
      milliseconds: millis,
    );
  }

  /// Расшифровывает аудиофайл.
  ///
  /// [workDir] — каталог для рабочих файлов и запрошенных результатов
  /// (движок создаёт внутри временный подкаталог и удаляет его в `finally`);
  /// если [workDir] не задан, запрошенные `.txt`/`.srt`/`.vtt`/`.md`
  /// сохраняются рядом с [audio] с уникальными именами (без перезаписи).
  /// Перед запуском `whisper-cli` при наличии [audioPreparer] выполняется
  /// подготовка аудио (обычно 16 кГц mono PCM WAV через FFmpeg) во временном
  /// каталоге запуска. [onProgress] получает долю 0..1 и стадию; [onLine] —
  /// строки вывода процесса.
  Future<WhisperResult> transcribe(
    File audio, {
    WhisperOptions options = const WhisperOptions(),
    Directory? workDir,
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
    void Function(String stream, String line)? onLine,
  }) async {
    options.validate();
    cancel?.throwIfCancelled();
    if (!audio.existsSync()) {
      throw EngineException(
        'Аудиофайл для расшифровки не найден: ${audio.path}',
      );
    }
    if (!Platform.isWindows) {
      throw const EngineException(
        'Движок Whisper ($executableName) доступен только на Windows.',
      );
    }
    final exe = File(executablePath);
    if (!exe.existsSync()) {
      throw EngineNotFoundException(engineId, path: exe.path);
    }
    final modelPath = resolveModelPath(options);
    if (!File(modelPath).existsSync()) {
      throw EngineException(
        'Модель Whisper не найдена: $modelPath. '
        'Укажите options.modelPath или переменную $modelEnvVar.',
      );
    }
    cancel?.throwIfCancelled();

    final Directory tempDir;
    try {
      if (workDir != null) {
        await workDir.create(recursive: true);
        tempDir = await workDir.createTemp('.whisper_run_');
      } else {
        tempDir = await Directory.systemTemp.createTemp('omniforge_whisper_');
      }
    } on FileSystemException catch (error) {
      throw EngineException(
        'Не удалось создать временный каталог Whisper: ${error.message}',
        cause: error,
      );
    }

    final outputPrefix = p.join(tempDir.path, 'transcript');
    var stage = 'Подготовка';
    var lastFraction = 0.0;
    String? detectedLanguage;

    void report(double fraction, String? newStage) {
      final clamped = fraction.clamp(0.0, 1.0).toDouble();
      final nextStage = newStage ?? stage;
      if (clamped < lastFraction) return;
      if (clamped == lastFraction && nextStage == stage) return;
      lastFraction = clamped;
      stage = nextStage;
      onProgress?.call(clamped, stage);
    }

    try {
      var transcribeAudio = audio;
      final prepare = audioPreparer;
      if (prepare != null) {
        report(0.0, 'Подготовка аудио 16 кГц');
        final prepared = await prepare(audio, tempDir, cancel);
        cancel?.throwIfCancelled();
        if (!await prepared.exists()) {
          throw EngineException(
            'Подготовленный аудиофайл Whisper не найден: ${prepared.path}',
          );
        }
        final preparedLength = await prepared.length();
        if (preparedLength <= 44) {
          throw EngineException(
            'Подготовленный WAV для Whisper пуст или повреждён: '
            '${p.basename(prepared.path)} ($preparedLength Б).',
          );
        }
        transcribeAudio = prepared;
      }
      final arguments = buildArguments(
        audio: transcribeAudio,
        options: options,
        modelPath: modelPath,
        outputPrefix: outputPrefix,
      );
      final result = await runner.run(
        ProcessRequest(
          executable: exe.path,
          arguments: arguments,
          timeout: options.timeout,
          maxOutputBytes: 4 * 1024 * 1024,
          onLine: (stream, line) {
            onLine?.call(stream, line);
            _handleProcessLine(
              line,
              report: report,
              onDetectedLanguage: (language) {
                detectedLanguage ??= language;
              },
            );
          },
        ),
        cancel: cancel,
      );
      cancel?.throwIfCancelled();
      if (!result.success) {
        final tail = _tail(
          result.stderr.isNotEmpty ? result.stderr : result.stdout,
        );
        throw EngineException(
          'whisper-cli завершился с кодом ${result.exitCode}'
          '${tail.isEmpty ? '' : ': $tail'}',
          exitCode: result.exitCode,
        );
      }
      final srtSource = File('$outputPrefix.srt');
      if (!srtSource.existsSync()) {
        throw const EngineException(
          'whisper-cli не создал файл субтитров SRT.',
        );
      }
      final srtText = await _readText(srtSource);
      final List<WhisperSegment> segments;
      try {
        segments = parseSrt(srtText);
      } on FormatException catch (error) {
        throw EngineException(
          'Не удалось разобрать SRT от whisper-cli: ${error.message}',
          cause: error,
        );
      }
      final txtSource = File('$outputPrefix.txt');
      final String text;
      if (options.outputTxt) {
        if (!txtSource.existsSync()) {
          throw const EngineException('whisper-cli не создал TXT-файл.');
        }
        text = (await _readText(txtSource)).trim();
      } else {
        text = segments.map((segment) => segment.text).join('\n').trim();
      }

      final destDir = workDir ?? audio.parent;
      File? txtFile;
      File? srtFile;
      File? vttFile;
      File? mdFile;
      if (options.outputTxt) {
        txtFile = await _copyResult(txtSource, destDir, audio, 'txt');
      }
      if (options.outputSrt) {
        srtFile = await _copyResult(srtSource, destDir, audio, 'srt');
      }
      if (options.outputVtt) {
        final vttSource = File('$outputPrefix.vtt');
        if (!vttSource.existsSync()) {
          throw const EngineException('whisper-cli не создал VTT-файл.');
        }
        vttFile = await _copyResult(vttSource, destDir, audio, 'vtt');
      }
      if (options.outputMd) {
        final mdSource = File('$outputPrefix.md');
        await _writeText(
          mdSource,
          buildMarkdownTranscript(
            title: p.basenameWithoutExtension(audio.path),
            text: text,
          ),
        );
        mdFile = await _copyResult(mdSource, destDir, audio, 'md');
      }
      final language = options.normalizedLanguage == 'auto'
          ? (detectedLanguage ?? 'auto')
          : options.normalizedLanguage;
      report(1.0, 'Готово');
      return WhisperResult(
        text: text,
        segments: List<WhisperSegment>.unmodifiable(segments),
        txtFile: txtFile,
        srtFile: srtFile,
        vttFile: vttFile,
        mdFile: mdFile,
        language: language,
        duration: result.duration,
      );
    } finally {
      await _deleteDirectoryQuietly(tempDir);
    }
  }

  @override
  Future<EngineResult> execute(
    EngineRequest request, {
    required CancellationToken cancel,
    void Function(EngineProgress progress)? onProgress,
  }) async {
    if (request.operation != 'transcribe') {
      throw EngineException(
        'Движок Whisper не поддерживает операцию «${request.operation}». '
        'Доступная операция: transcribe.',
      );
    }
    if (request.inputs.isEmpty || request.inputs.first.trim().isEmpty) {
      throw const EngineException(
        'Для операции transcribe не указан входной аудиофайл.',
      );
    }
    final audio = File(request.inputs.first);
    final raw = request.options;
    final options = WhisperOptions(
      language: _optionString(raw['language']) ?? 'auto',
      threads: _optionInt(raw['threads']),
      translate: _optionBool(raw['translate']) ?? false,
      outputTxt:
          _optionBool(raw['txt']) ?? _optionBool(raw['outputTxt']) ?? true,
      outputSrt:
          _optionBool(raw['srt']) ?? _optionBool(raw['outputSrt']) ?? true,
      outputVtt:
          _optionBool(raw['vtt']) ?? _optionBool(raw['outputVtt']) ?? false,
      outputMd: _optionBool(raw['md']) ?? _optionBool(raw['outputMd']) ?? false,
      modelPath: _optionString(raw['modelPath']),
      timeout: _optionDuration(raw['timeout']) ?? request.timeout,
    );
    final outputDirPath =
        _optionString(raw['outputDir']) ??
        _optionString(raw['target']) ??
        request.outputDir;
    final workDir = outputDirPath != null && outputDirPath.trim().isNotEmpty
        ? Directory(outputDirPath)
        : null;
    final result = await transcribe(
      audio,
      options: options,
      workDir: workDir,
      cancel: cancel,
      onProgress: onProgress == null
          ? null
          : (fraction, stage) {
              onProgress(
                EngineProgress(
                  percent: (fraction * 100).clamp(0.0, 100.0).toDouble(),
                  stage: stage,
                ),
              );
            },
      onLine: request.onOutput,
    );
    final outputs = <String>[
      if (result.txtFile != null) result.txtFile!.path,
      if (result.srtFile != null) result.srtFile!.path,
      if (result.vttFile != null) result.vttFile!.path,
      if (result.mdFile != null) result.mdFile!.path,
    ];
    return EngineResult(
      exitCode: 0,
      outputs: outputs,
      metrics: <String, Object?>{
        'duration_ms': result.duration?.inMilliseconds ?? 0,
        'segments': result.segments.length,
        'characters': result.text.length,
      },
      metadata: <String, Object?>{
        'engine': engineId,
        'operation': request.operation,
        'language': result.language,
        'text': result.text,
      },
    );
  }

  @override
  Future<void> dispose() async {
    AppLogger.debug('engines', 'Адаптер Whisper освобождён');
  }
}

void _handleProcessLine(
  String line, {
  required void Function(double fraction, String? stage) report,
  required void Function(String language) onDetectedLanguage,
}) {
  final trimmed = line.trim();
  if (trimmed.isEmpty) return;
  final languageMatch = _detectedLanguagePattern.firstMatch(trimmed);
  if (languageMatch != null) {
    final language = languageMatch.group(1)?.trim();
    if (language != null && language.isNotEmpty) {
      onDetectedLanguage(language.toLowerCase());
    }
  }
  final progress = WhisperEngine.parseProgressFraction(trimmed);
  if (progress != null) {
    report(progress, 'Распознавание речи');
    return;
  }
  if (trimmed.contains('whisper_model_load') ||
      trimmed.contains('whisper_init') ||
      trimmed.contains('load_backend')) {
    report(0.0, 'Загрузка модели Whisper');
    return;
  }
  if (trimmed.contains('main: processing')) {
    report(0.0, 'Распознавание речи');
    return;
  }
  if (trimmed.startsWith('output_txt:') ||
      trimmed.startsWith('output_srt:') ||
      trimmed.startsWith('output_vtt:') ||
      trimmed.startsWith('output_json:')) {
    report(1.0, 'Сохранение результата');
  }
}

String _tail(String text) {
  final lines = text
      .split(RegExp(r'\r?\n'))
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList(growable: false);
  if (lines.isEmpty) return '';
  final start = lines.length > 3 ? lines.length - 3 : 0;
  return lines.sublist(start).join(' | ');
}

Future<String> _readText(File file) async {
  try {
    return await file.readAsString();
  } on FileSystemException catch (error) {
    throw EngineException(
      'Не удалось прочитать файл Whisper «${file.path}»: ${error.message}',
      cause: error,
    );
  } on FormatException catch (error) {
    throw EngineException(
      'Файл Whisper «${file.path}» не является корректным UTF-8: ${error.message}',
      cause: error,
    );
  }
}

Future<void> _writeText(File file, String content) async {
  try {
    await file.writeAsString(content, flush: true);
  } on FileSystemException catch (error) {
    throw EngineException(
      'Не удалось записать файл Whisper «${file.path}»: ${error.message}',
      cause: error,
    );
  }
}

Future<File> _copyResult(
  File source,
  Directory destDir,
  File audio,
  String extension,
) async {
  try {
    await destDir.create(recursive: true);
  } on FileSystemException catch (error) {
    throw EngineException(
      'Не удалось создать каталог результатов Whisper «${destDir.path}»: ${error.message}',
      cause: error,
    );
  }
  final base = _sanitizeBaseName(p.basenameWithoutExtension(audio.path));
  var attempt = 1;
  var name = '$base.$extension';
  while (await File(p.join(destDir.path, name)).exists()) {
    attempt++;
    name = '${base}_$attempt.$extension';
  }
  final target = File(p.join(destDir.path, name));
  try {
    await source.copy(target.path);
  } on FileSystemException catch (error) {
    throw EngineException(
      'Не удалось сохранить результат Whisper «${target.path}»: ${error.message}',
      cause: error,
    );
  }
  return target;
}

String _sanitizeBaseName(String raw) {
  final buffer = StringBuffer();
  for (final rune in raw.runes) {
    if (rune < 0x20 || rune == 0x7F) continue;
    if (rune == 0x3C ||
        rune == 0x3E ||
        rune == 0x3A ||
        rune == 0x22 ||
        rune == 0x2F ||
        rune == 0x5C ||
        rune == 0x7C ||
        rune == 0x3F ||
        rune == 0x2A) {
      buffer.write('_');
    } else {
      buffer.writeCharCode(rune);
    }
  }
  var name = buffer.toString().trim();
  if (name.runes.length > 80) {
    name = String.fromCharCodes(name.runes.take(80));
  }
  name = name.replaceAll(RegExp(r'[. ]+$'), '');
  if (name.isEmpty) return 'audio';
  return name;
}

Future<void> _deleteDirectoryQuietly(Directory dir) async {
  try {
    if (await dir.exists()) await dir.delete(recursive: true);
  } on Object catch (error) {
    AppLogger.warn(
      'speech',
      'Не удалось удалить временный каталог Whisper ${dir.path}: $error',
    );
  }
}

String? _optionString(Object? value) {
  if (value is String) return value;
  return null;
}

int? _optionInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim());
  return null;
}

bool? _optionBool(Object? value) {
  if (value is bool) return value;
  if (value is num) {
    if (value == 0) return false;
    if (value == 1) return true;
  }
  if (value is String) {
    final normalized = value.trim().toLowerCase();
    if (normalized == 'true' || normalized == '1') return true;
    if (normalized == 'false' || normalized == '0') return false;
  }
  return null;
}

Duration? _optionDuration(Object? value) {
  if (value is Duration) return value;
  if (value is int) return Duration(seconds: value);
  if (value is String) {
    final seconds = int.tryParse(value.trim());
    if (seconds != null) return Duration(seconds: seconds);
  }
  return null;
}
