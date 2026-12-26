import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../../core/error/app_exception.dart';
import '../../core/logging/app_logger.dart';
import '../../core/ocr/ocr_models.dart';
import '../../core/ocr/script_normalizer.dart';
import '../../core/process/cancellation.dart';
import '../../core/process/process_runner.dart';
import '../base_engine.dart';
import '../sidecar/sidecar_paths.dart';
import 'ocr_engine.dart';
import 'rapidocr_protocol.dart';
import 'rapidocr_session.dart';

/// OCR-движок Windows на базе `RapidOCR-json.exe` v1.1.0 (ONNX Runtime).
///
/// Держит одну work-loop сессию процесса (переиспользует её для
/// последовательных запросов с одинаковыми параметрами CLI и пересоздаёт при
/// смене профиля/порогов). Текст блоков нормализуется [ScriptNormalizer] для
/// кириллицы и смешанных документов.
class WindowsOcrEngine implements OcrEngine {
  WindowsOcrEngine({
    required this.paths,
    this.runner = const ProcessRunner(),
    this.startupTimeout = const Duration(seconds: 60),
    bool? isWindows,
  }) : _isWindows = isWindows ?? Platform.isWindows;

  final SidecarPaths paths;
  final ProcessRunner runner;
  final Duration startupTimeout;
  final bool _isWindows;

  RapidOcrSession? _session;
  String? _sessionSignature;
  Future<void> _queue = Future<void>.value();
  bool _disposed = false;

  /// Поддерживаемые расширения входных изображений (без точки).
  static const List<String> supportedImageExtensions = <String>[
    'png',
    'jpg',
    'jpeg',
    'bmp',
    'tif',
    'tiff',
    'webp',
  ];

  @override
  String get id => 'rapidocr';

  @override
  String get displayName => 'RapidOCR-json (ONNX)';

  @override
  EngineKind get kind => EngineKind.ocr;

  String get executablePath => paths.executablePath('RapidOCR-json.exe');

  @override
  bool get isInstalled =>
      _isWindows &&
      File(executablePath).existsSync() &&
      _missingModels().isEmpty;

  /// PID активного work-loop процесса (для диагностики и тестов).
  int? get activeProcessId => _session?.pid;

  @override
  Future<EngineHealth> probe() async {
    if (!_isWindows) {
      return const EngineHealth.unavailable(
        'rapidocr',
        message:
            'RapidOCR-json доступен только на Windows (на Android используется '
            'нативный OCR).',
      );
    }
    final executable = File(executablePath);
    if (!executable.existsSync()) {
      return EngineHealth.unavailable(
        id,
        message:
            'Бинарник RapidOCR-json.exe не найден в ${paths.enginesDir.path} '
            '(scripts/fetch_engines.ps1).',
        path: executable.path,
      );
    }
    final missing = _missingModels();
    if (missing.isNotEmpty) {
      return EngineHealth.unavailable(
        id,
        message:
            'Не найдены модели OCR в ${paths.modelsDir.path}: '
            '${missing.join(', ')}.',
        path: executable.path,
      );
    }
    try {
      final result = await runner.run(
        ProcessRequest(
          executable: executable.path,
          arguments: const <String>['--help'],
          timeout: const Duration(seconds: 10),
        ),
      );
      if (!result.success) {
        return EngineHealth.unavailable(
          id,
          message:
              'RapidOCR-json завершился с кодом ${result.exitCode} при '
              'проверке доступности (--help).',
          path: executable.path,
        );
      }
      return EngineHealth(
        engineId: id,
        available: true,
        version: RapidOcrProtocol.engineVersion,
        path: executable.path,
        message: 'готов',
        details: <String, Object?>{
          'models_dir': paths.modelsDir.path,
          'det': RapidOcrProtocol.detModel,
          'cls': RapidOcrProtocol.clsModel,
          'cyrillic_rec': RapidOcrProtocol.cyrillicRecModel,
          'english_rec': RapidOcrProtocol.englishRecModel,
        },
      );
    } on AppException catch (error) {
      return EngineHealth.unavailable(
        id,
        message: error.message,
        path: executable.path,
      );
    }
  }

  @override
  Future<OcrPageResult> recognizeImage(
    File image, {
    OcrOptions options = const OcrOptions(),
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  }) async {
    cancel?.throwIfCancelled();
    _ensureAvailable();
    options.validate();
    final bytes = await _validateImage(image, cancel);
    onProgress?.call(0.2, 'Запуск RapidOCR');
    cancel?.throwIfCancelled();
    final stopwatch = Stopwatch()..start();
    final config = RapidOcrConfig.fromOptions(
      modelsDir: paths.modelsDir.path,
      options: options,
    );
    final response = await _exclusive(() async {
      cancel?.throwIfCancelled();
      if (_disposed) {
        throw const EngineException('OCR-движок уже освобождён.');
      }
      final session = await _obtainSession(config, cancel: cancel);
      return session.recognize(image, timeout: options.timeout, cancel: cancel);
    });
    cancel?.throwIfCancelled();
    onProgress?.call(0.9, 'Нормализация результата');
    final blocks = _convertBlocks(response, options.language);
    final size = _resolveDimensions(bytes, blocks);
    stopwatch.stop();
    onProgress?.call(1.0, 'Готово');
    return OcrPageResult(
      width: size.width,
      height: size.height,
      blocks: blocks,
      pageIndex: 0,
      durationMs: stopwatch.elapsedMilliseconds,
    );
  }

  @override
  Future<EngineResult> execute(
    EngineRequest request, {
    required CancellationToken cancel,
    void Function(EngineProgress progress)? onProgress,
  }) async {
    if (request.operation != 'ocr') {
      throw EngineException(
        'Операция «${request.operation}» не поддерживается движком '
        '$displayName: доступна только операция «ocr».',
      );
    }
    cancel.throwIfCancelled();
    if (request.inputs.isEmpty) {
      throw const EngineException(
        'Для операции «ocr» не переданы входные изображения.',
      );
    }
    final options = _optionsFromRequest(request);
    final outputs = <String>[];
    final pages = <Map<String, Object?>>[];
    final stopwatch = Stopwatch()..start();
    var totalBlocks = 0;
    var totalCharacters = 0;
    final outputDirPath = request.outputDir;
    for (var index = 0; index < request.inputs.length; index++) {
      cancel.throwIfCancelled();
      final input = File(request.inputs[index]);
      final page = await recognizeImage(
        input,
        options: options,
        cancel: cancel,
        onProgress: (fraction, stage) {
          final overall = (index + fraction) / request.inputs.length;
          onProgress?.call(
            EngineProgress(percent: overall * 100, stage: stage),
          );
        },
      );
      pages.add(page.toJson());
      final pageText = _orderedPageText(page);
      totalBlocks += page.blocks.length;
      totalCharacters += pageText.length;
      if (outputDirPath != null && outputDirPath.isNotEmpty) {
        final dir = Directory(outputDirPath);
        if (!await dir.exists()) {
          await dir.create(recursive: true);
        }
        final baseName = p.basenameWithoutExtension(input.path);
        final target = File(p.join(dir.path, '$baseName.ocr.txt'));
        await target.writeAsString('$pageText\n', flush: true);
        outputs.add(target.path);
      }
    }
    stopwatch.stop();
    return EngineResult(
      exitCode: 0,
      outputs: outputs,
      metrics: <String, Object?>{
        'duration_ms': stopwatch.elapsedMilliseconds,
        'images': request.inputs.length,
        'blocks': totalBlocks,
        'characters': totalCharacters,
      },
      metadata: <String, Object?>{
        'engine': id,
        'operation': request.operation,
        'language': options.language.name,
        'pages': pages,
      },
    );
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    final session = _session;
    _session = null;
    _sessionSignature = null;
    if (session != null) {
      await session.dispose();
    }
  }

  // ------------------------------------------------------------- internals

  List<String> _missingModels() {
    final modelsDir = paths.modelsDir;
    return RapidOcrProtocol.requiredModelFiles
        .where((name) => !File(p.join(modelsDir.path, name)).existsSync())
        .toList(growable: false);
  }

  void _ensureAvailable() {
    if (!_isWindows) {
      throw const EngineException('RapidOCR-json доступен только на Windows.');
    }
    final executable = File(executablePath);
    if (!executable.existsSync()) {
      throw EngineNotFoundException(id, path: executable.path);
    }
    final missing = _missingModels();
    if (missing.isNotEmpty) {
      throw EngineException(
        'Не найдены модели OCR в ${paths.modelsDir.path}: '
        '${missing.join(', ')}. Запустите scripts/fetch_engines.ps1.',
      );
    }
  }

  Future<Uint8List> _validateImage(
    File image,
    CancellationToken? cancel,
  ) async {
    if (!await image.exists()) {
      throw EngineException('Файл изображения не найден: ${image.path}.');
    }
    final stat = await image.stat();
    if (stat.type != FileSystemEntityType.file) {
      throw EngineException(
        'Указанный путь не является файлом изображения: ${image.path}.',
      );
    }
    if (stat.size <= 0) {
      throw EngineException('Файл изображения пуст: ${image.path}.');
    }
    final rawExtension = p.extension(image.path);
    final extension = rawExtension.startsWith('.')
        ? rawExtension.substring(1).toLowerCase()
        : rawExtension.toLowerCase();
    if (!supportedImageExtensions.contains(extension)) {
      throw EngineException(
        'Неподдерживаемый формат изображения '
        '«${extension.isEmpty ? 'без расширения' : extension}»: ожидается '
        '${supportedImageExtensions.join(', ')}.',
      );
    }
    cancel?.throwIfCancelled();
    final bytes = await image.readAsBytes();
    if (bytes.isEmpty) {
      throw EngineException('Файл изображения пуст: ${image.path}.');
    }
    return bytes;
  }

  Future<T> _exclusive<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    final previous = _queue;
    final gate = Completer<void>();
    _queue = gate.future;
    unawaited(() async {
      try {
        await previous;
        final result = await action();
        completer.complete(result);
      } on Object catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      } finally {
        gate.complete();
      }
    }());
    return completer.future;
  }

  Future<RapidOcrSession> _obtainSession(
    RapidOcrConfig config, {
    CancellationToken? cancel,
  }) async {
    final signature = config.signature;
    final existing = _session;
    if (existing != null &&
        _sessionSignature == signature &&
        !existing.isDisposed) {
      return existing;
    }
    _session = null;
    _sessionSignature = null;
    if (existing != null) {
      await existing.dispose();
    }
    if (_disposed) {
      throw const EngineException('OCR-движок уже освобождён.');
    }
    cancel?.throwIfCancelled();
    final session = RapidOcrSession(
      executablePath: executablePath,
      config: config,
      runner: runner,
      startupTimeout: startupTimeout,
    );
    _session = session;
    _sessionSignature = signature;
    return session;
  }

  /// Текст страницы сверху вниз (допуск 2 px), затем слева направо.
  ///
  /// Не использует [OcrPageResult.text] из-за сравнения `compareTo` (−1/0/1)
  /// в общей модели: там допуск `byTop.abs() > 2` недостижим.
  String _orderedPageText(OcrPageResult page) {
    final sorted = List<OcrTextBlock>.of(page.blocks)
      ..sort((a, b) {
        final delta = a.top - b.top;
        if (delta.abs() > 2) return delta < 0 ? -1 : 1;
        return a.left.compareTo(b.left);
      });
    return sorted.map((block) => block.text).join('\n');
  }

  List<OcrTextBlock> _convertBlocks(
    RapidOcrResponse response,
    OcrLanguage language,
  ) {
    final mode = switch (language) {
      OcrLanguage.english => OcrScriptMode.latin,
      OcrLanguage.cyrillic || OcrLanguage.mixed => OcrScriptMode.cyrillic,
    };
    final blocks = <OcrTextBlock>[];
    for (final raw in response.blocks) {
      var minX = double.infinity;
      var minY = double.infinity;
      var maxX = double.negativeInfinity;
      var maxY = double.negativeInfinity;
      for (final point in raw.box) {
        if (point.x < minX) minX = point.x;
        if (point.y < minY) minY = point.y;
        if (point.x > maxX) maxX = point.x;
        if (point.y > maxY) maxY = point.y;
      }
      final text = ScriptNormalizer.normalizeText(raw.text, mode: mode);
      blocks.add(
        OcrTextBlock(
          text: text,
          left: minX,
          top: minY,
          right: maxX,
          bottom: maxY,
          score: raw.score,
          pageIndex: 0,
          polygon: raw.box,
        ),
      );
    }
    return List<OcrTextBlock>.unmodifiable(blocks);
  }

  ({int width, int height}) _resolveDimensions(
    Uint8List bytes,
    List<OcrTextBlock> blocks,
  ) {
    try {
      final decoded = img.decodeImage(bytes);
      if (decoded != null) {
        return (width: decoded.width, height: decoded.height);
      }
    } on Object catch (error) {
      AppLogger.debug('ocr', 'Не удалось декодировать изображение: $error');
    }
    var maxRight = 0.0;
    var maxBottom = 0.0;
    for (final block in blocks) {
      if (block.right > maxRight) maxRight = block.right;
      if (block.bottom > maxBottom) maxBottom = block.bottom;
    }
    return (width: maxRight.ceil(), height: maxBottom.ceil());
  }

  OcrOptions _optionsFromRequest(EngineRequest request) {
    final raw = request.options;
    const defaults = OcrOptions();

    int readInt(String key, int fallback) {
      final value = raw[key];
      if (value == null) return fallback;
      if (value is int) return value;
      if (value is num) return value.round();
      throw EngineException(
        'Параметр «$key» должен быть числом, получено: $value.',
      );
    }

    double readDouble(String key, double fallback) {
      final value = raw[key];
      if (value == null) return fallback;
      if (value is num) return value.toDouble();
      throw EngineException(
        'Параметр «$key» должен быть числом, получено: $value.',
      );
    }

    bool readBool(String key, bool fallback) {
      final value = raw[key];
      if (value == null) return fallback;
      if (value is bool) return value;
      throw EngineException(
        'Параметр «$key» должен быть логическим значением (bool), получено: '
        '$value.',
      );
    }

    Duration readTimeout(Duration fallback) {
      final value = raw['timeout'];
      if (value == null) return fallback;
      if (value is Duration) return value;
      if (value is int) return Duration(seconds: value);
      throw EngineException(
        'Параметр «timeout» должен быть Duration или числом секунд, получено: '
        '$value.',
      );
    }

    return OcrOptions(
      language: _parseLanguage(raw['language']),
      maxSideLen: readInt('maxSideLen', defaults.maxSideLen),
      numThread: raw['numThread'] == null
          ? defaults.numThread
          : readInt('numThread', defaults.effectiveNumThread),
      doAngle: readBool('doAngle', defaults.doAngle),
      padding: readInt('padding', defaults.padding),
      boxScoreThresh: readDouble('boxScoreThresh', defaults.boxScoreThresh),
      boxThresh: readDouble('boxThresh', defaults.boxThresh),
      unClipRatio: readDouble('unClipRatio', defaults.unClipRatio),
      timeout: readTimeout(defaults.timeout),
    );
  }

  OcrLanguage _parseLanguage(Object? raw) {
    if (raw == null) return OcrLanguage.mixed;
    if (raw is OcrLanguage) return raw;
    if (raw is String) {
      switch (raw.trim().toLowerCase()) {
        case 'cyrillic':
        case 'ru':
        case 'russian':
          return OcrLanguage.cyrillic;
        case 'english':
        case 'en':
          return OcrLanguage.english;
        case 'mixed':
        case 'auto':
          return OcrLanguage.mixed;
      }
    }
    throw EngineException(
      'Неизвестный язык OCR «$raw»: допустимы cyrillic, english, mixed.',
    );
  }
}
