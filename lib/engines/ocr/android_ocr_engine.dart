import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../../core/error/app_exception.dart';
import '../../core/ocr/ocr_models.dart';
import '../../core/ocr/script_normalizer.dart';
import '../../core/process/cancellation.dart';
import '../base_engine.dart';
import 'ocr_engine.dart';

/// OCR-движок Android: ONNX Runtime (`onnxruntime-android` 1.32.0) и модели
/// PP-OCRv4 det/cyrillic/en в нативном `OcrController` через MethodChannel
/// `com.thodstein.omniforge/ocr`.
///
/// Реализует общий контракт [OcrEngine], что и Windows-движок RapidOCR-json:
/// возвращает блоки с координатами в пикселях исходного изображения и
/// нормализует омоглифы тем же [ScriptNormalizer].
class AndroidOcrEngine implements OcrEngine {
  AndroidOcrEngine({MethodChannel? channel, bool? isAndroidOverride})
    : _channel = channel ?? const MethodChannel('com.thodstein.omniforge/ocr'),
      _isAndroid = isAndroidOverride ?? Platform.isAndroid;

  static const String channelName = 'com.thodstein.omniforge/ocr';

  static const List<String> supportedImageExtensions = <String>[
    'png',
    'jpg',
    'jpeg',
    'webp',
    'bmp',
    'gif',
  ];

  final MethodChannel _channel;
  final bool _isAndroid;
  int _tokenCounter = 0;

  @override
  String get id => 'onnxruntime_android';

  @override
  String get displayName => 'ONNX Runtime Android (PP-OCR)';

  @override
  EngineKind get kind => EngineKind.ocr;

  @override
  bool get isInstalled => _isAndroid;

  Future<T> _call<T>(
    String method,
    Map<String, Object?> arguments, {
    CancellationToken? cancel,
  }) async {
    if (!_isAndroid) {
      throw const EngineException(
        'OCR-движок Android доступен только в сборке для Android.',
      );
    }
    cancel?.throwIfCancelled();
    final token =
        'ocr_${DateTime.now().microsecondsSinceEpoch}_${_tokenCounter++}';
    void onCancel() {
      unawaited(
        _channel
            .invokeMethod<void>('cancel', <String, Object?>{'token': token})
            .catchError((Object error) {
              // Канал может быть уже недоступен при завершении Activity.
              return;
            }),
      );
    }

    cancel?.onCancel(onCancel);
    try {
      final result = await _channel.invokeMethod<T>(method, <String, Object?>{
        'token': token,
        ...arguments,
      });
      cancel?.throwIfCancelled();
      if (result == null) {
        throw EngineException(
          'Нативный OCR-движок не вернул результат ($method).',
        );
      }
      return result;
    } on PlatformException catch (error) {
      if (error.code == 'CANCELLED') {
        throw CancelledException(cancel?.reason ?? 'Операция отменена.');
      }
      throw EngineException(
        error.message ?? 'Ошибка OCR-движка Android: ${error.code}',
        cause: error,
      );
    } on MissingPluginException catch (error) {
      throw EngineException(
        'Нативный OCR-канал Android недоступен: $error',
        cause: error,
      );
    } finally {
      cancel?.removeOnCancel(onCancel);
    }
  }

  @override
  Future<EngineHealth> probe() async {
    if (!_isAndroid) {
      return EngineHealth.unavailable(
        id,
        message: 'OCR-движок Android доступен только на Android',
      );
    }
    try {
      final result = await _channel.invokeMapMethod<String, Object?>('ping');
      final available = result?['modelsAvailable'] == true;
      final version = (result?['version'] ?? '1.32.0').toString();
      if (!available) {
        return EngineHealth.unavailable(
          id,
          message:
              'OCR-модели не установлены в APK (assets/models) — '
              'запустите scripts/fetch_android_models.sh перед сборкой.',
        );
      }
      return EngineHealth(
        engineId: id,
        available: true,
        version: version,
        path: 'android:onnxruntime-android',
        message: 'готов',
      );
    } on PlatformException catch (error) {
      return EngineHealth.unavailable(id, message: error.message ?? error.code);
    } on MissingPluginException catch (error) {
      return EngineHealth.unavailable(
        id,
        message: 'Нативный OCR-канал Android недоступен: $error',
      );
    }
  }

  OcrScriptMode _scriptMode(OcrLanguage language) => switch (language) {
    OcrLanguage.english => OcrScriptMode.latin,
    OcrLanguage.cyrillic || OcrLanguage.mixed => OcrScriptMode.cyrillic,
    OcrLanguage.custom => OcrScriptMode.auto,
  };

  List<OcrPoint> _parseBox(dynamic raw) {
    final points = <OcrPoint>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is List && item.length >= 2) {
          final x = item[0] is num ? (item[0] as num).toDouble() : null;
          final y = item[1] is num ? (item[1] as num).toDouble() : null;
          if (x != null && y != null && x.isFinite && y.isFinite) {
            points.add(OcrPoint(x, y));
          }
        }
      }
    }
    return points;
  }

  @override
  Future<OcrPageResult> recognizeImage(
    File image, {
    OcrOptions options = const OcrOptions(),
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  }) async {
    if (!_isAndroid) {
      throw const EngineException(
        'OCR-движок Android доступен только в сборке для Android.',
      );
    }
    if (!await image.exists()) {
      throw EngineException('Изображение для OCR не найдено: ${image.path}');
    }
    final size = await image.length();
    if (size == 0) {
      throw const EngineException('Файл изображения пуст.');
    }
    final ext = image.path.split('.').last.toLowerCase();
    if (!supportedImageExtensions.contains(ext)) {
      throw EngineException(
        'Формат «.$ext» не поддерживается OCR-движком Android '
        '(допустимо: ${supportedImageExtensions.join(', ')}).',
      );
    }
    options.validate();
    if (options.maxSideLen < 640 || options.maxSideLen > 4096) {
      throw const EngineException(
        'Для Android maxSideLen должен быть в диапазоне 640…4096.',
      );
    }
    final threads = options.numThread;
    if (threads != null && (threads < 1 || threads > 16)) {
      throw const EngineException(
        'Для Android numThread должен быть в диапазоне 1…16.',
      );
    }
    cancel?.throwIfCancelled();
    onProgress?.call(0.1, 'Подготовка OCR');
    final languageArg = switch (options.language) {
      OcrLanguage.english => 'english',
      OcrLanguage.custom => 'custom',
      OcrLanguage.cyrillic || OcrLanguage.mixed => 'cyrillic',
    };
    final rawJson = await _call<String>('recognize', <String, Object?>{
      'path': image.path,
      'language': languageArg,
      if (options.language == OcrLanguage.custom) ...<String, Object?>{
        'customModel': options.customModelPath,
        'customKeys': options.customKeysPath,
      },
      'maxSideLen': options.maxSideLen,
      'numThread': ?threads,
      'doAngle': options.doAngle,
      'boxThresh': options.boxThresh,
      'boxScoreThresh': options.boxScoreThresh,
      'unclipRatio': options.unClipRatio,
    }, cancel: cancel);
    cancel?.throwIfCancelled();
    final Object? decoded;
    try {
      decoded = jsonDecode(rawJson);
    } on FormatException catch (error) {
      throw EngineException(
        'Некорректный JSON от OCR-движка Android: ${error.message}',
        cause: error,
      );
    }
    if (decoded is! Map) {
      throw const EngineException('Некорректный JSON от OCR-движка Android.');
    }
    final code = (decoded['code'] as num?)?.toInt();
    final width = (decoded['width'] as num?)?.toInt() ?? 0;
    final height = (decoded['height'] as num?)?.toInt() ?? 0;
    final durationMs = (decoded['durationMs'] as num?)?.toInt() ?? 0;
    if (code == 101) {
      onProgress?.call(1.0, 'Текст не найден');
      return OcrPageResult(
        width: width,
        height: height,
        blocks: const <OcrTextBlock>[],
        durationMs: durationMs,
      );
    }
    if (code != 100) {
      throw EngineException('OCR-движок Android вернул код ошибки $code.');
    }
    final mode = _scriptMode(options.language);
    final rawBlocks = decoded['blocks'];
    final blocks = <OcrTextBlock>[];
    if (rawBlocks is List) {
      for (final raw in rawBlocks) {
        if (raw is! Map) continue;
        final points = _parseBox(raw['box']);
        if (points.isEmpty) continue;
        var left = points.first.x;
        var right = points.first.x;
        var top = points.first.y;
        var bottom = points.first.y;
        for (final point in points.skip(1)) {
          if (point.x < left) left = point.x;
          if (point.x > right) right = point.x;
          if (point.y < top) top = point.y;
          if (point.y > bottom) bottom = point.y;
        }
        final text = ScriptNormalizer.normalizeText(
          (raw['text'] ?? '').toString(),
          mode: mode,
        );
        if (text.trim().isEmpty) continue;
        blocks.add(
          OcrTextBlock(
            text: text,
            left: left,
            top: top,
            right: right,
            bottom: bottom,
            score: (raw['score'] as num?)?.toDouble() ?? 0,
            polygon: points,
          ),
        );
      }
    }
    onProgress?.call(1.0, 'Готово');
    return OcrPageResult(
      width: width,
      height: height,
      blocks: blocks,
      durationMs: durationMs,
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
        'Операция «${request.operation}» не поддерживается OCR-движком.',
      );
    }
    if (request.inputs.isEmpty) {
      throw const EngineException('Не передан файл изображения для OCR.');
    }
    final source = File(request.inputs.first);
    final result = await recognizeImage(
      source,
      cancel: cancel,
      onProgress: (fraction, stage) => onProgress?.call(
        EngineProgress(percent: (fraction * 100).clamp(0, 100), stage: stage),
      ),
    );
    final outputDir = request.outputDir;
    final outputs = <String>[];
    if (outputDir != null && outputDir.trim().isNotEmpty) {
      final base = source.path.replaceAll('\\', '/').split('/').last;
      final dot = base.lastIndexOf('.');
      final stem = dot > 0 ? base.substring(0, dot) : base;
      final target = File('$outputDir${Platform.pathSeparator}$stem.ocr.txt');
      await target.parent.create(recursive: true);
      await target.writeAsString(result.text, flush: true);
      outputs.add(target.path);
    }
    return EngineResult(
      exitCode: 0,
      outputs: outputs,
      metrics: <String, Object?>{
        'blocks': result.blocks.length,
        'duration_ms': result.durationMs,
        'width': result.width,
        'height': result.height,
      },
    );
  }

  @override
  Future<void> dispose() async {}
}
