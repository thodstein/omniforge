import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;

import '../../core/error/app_exception.dart';
import '../../core/image/jpeg_exif_editor.dart';
import '../../core/process/cancellation.dart';
import '../base_engine.dart';
import 'image_engine.dart';

/// Адаптер нативных кодеков Android (BitmapFactory/Bitmap/ExifInterface)
/// через MethodChannel `com.thodstein.omniforge/image_tools`.
///
/// Реализует тот же контракт [ImageEngine], что и ImageMagick на Windows:
/// определение параметров, конвертация, ресайз, кроп, поворот, удаление
/// метаданных, выравнивание/бинаризация, сжатие до целевого веса, склейка
/// и контактный лист.
class AndroidImageCodecEngine implements ImageEngine {
  AndroidImageCodecEngine({MethodChannel? channel, bool? isAndroidOverride})
    : _channel =
          channel ?? const MethodChannel('com.thodstein.omniforge/image_tools'),
      _isAndroid = isAndroidOverride ?? Platform.isAndroid;

  static const String channelName = 'com.thodstein.omniforge/image_tools';

  final MethodChannel _channel;
  final bool _isAndroid;
  int _tokenCounter = 0;

  @override
  String get id => 'android_image_codecs';

  @override
  String get displayName => 'Нативные кодеки Android';

  @override
  EngineKind get kind => EngineKind.image;

  @override
  bool get isInstalled => _isAndroid;

  @override
  List<String> get supportedInputExtensions => const <String>[
    'jpg',
    'jpeg',
    'jpe',
    'jfif',
    'png',
    'webp',
    'gif',
    'bmp',
    'heic',
    'heif',
  ];

  @override
  List<String> get outputFormats => const <String>['jpg', 'png', 'webp'];

  @override
  List<String> get compressFormats => const <String>['jpg', 'webp', 'png'];

  @override
  bool canEncode(String normalizedFormat) =>
      outputFormats.contains(normalizeImageFormat(normalizedFormat));

  @override
  Future<EngineHealth> probe() async {
    if (!_isAndroid) {
      return EngineHealth.unavailable(
        id,
        message: 'Нативные кодеки Android доступны только на Android',
      );
    }
    try {
      final result = await _channel.invokeMapMethod<String, Object?>('ping');
      return EngineHealth(
        engineId: id,
        available: true,
        version: (result?['version'] ?? 'Android').toString(),
        path: 'android:Bitmap/ExifInterface',
        message: 'готов',
      );
    } on PlatformException catch (error) {
      return EngineHealth.unavailable(id, message: error.message ?? error.code);
    } on MissingPluginException catch (error) {
      return EngineHealth.unavailable(
        id,
        message: 'Нативный канал обработки изображений недоступен: $error',
      );
    }
  }

  Future<T> _call<T>(
    String method,
    Map<String, Object?> arguments, {
    CancellationToken? cancel,
  }) async {
    if (!_isAndroid) {
      throw const EngineException(
        'Нативная обработка изображений доступна только в сборке для Android.',
      );
    }
    cancel?.throwIfCancelled();
    final token =
        'img_${DateTime.now().microsecondsSinceEpoch}_${_tokenCounter++}';
    void onCancel() {
      unawaited(
        _channel
            .invokeMethod<void>('cancel', <String, Object?>{'token': token})
            .catchError((Object _) {}),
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
        throw EngineException('Нативный движок не вернул результат ($method).');
      }
      return result;
    } on PlatformException catch (error) {
      if (error.code == 'CANCELLED') {
        throw CancelledException(cancel?.reason ?? 'Операция отменена.');
      }
      throw EngineException(
        error.message ?? 'Ошибка нативной обработки изображения: ${error.code}',
        cause: error,
      );
    } on MissingPluginException catch (error) {
      throw EngineException(
        'Нативный канал обработки изображений недоступен: $error',
        cause: error,
      );
    } finally {
      cancel?.removeOnCancel(onCancel);
    }
  }

  @override
  Future<ImageInfo> identify(File file, {CancellationToken? cancel}) async {
    final result = await _call<Map<Object?, Object?>>(
      'identify',
      <String, Object?>{'path': file.path},
      cancel: cancel,
    );
    final rawMetadata = result['metadata'];
    final metadata = <String, String>{};
    if (rawMetadata is Map) {
      for (final entry in rawMetadata.entries) {
        final key = entry.key?.toString() ?? '';
        final value = entry.value?.toString() ?? '';
        if (key.isNotEmpty && value.isNotEmpty) metadata[key] = value;
      }
    }
    return ImageInfo(
      format: (result['format'] ?? 'UNKNOWN').toString(),
      width: (result['width'] as num?)?.toInt() ?? 0,
      height: (result['height'] as num?)?.toInt() ?? 0,
      depth: (result['depth'] as num?)?.toInt(),
      colorspace: (result['colorspace'] ?? 'sRGB').toString(),
      resolutionX: (result['resolutionX'] as num?)?.toDouble(),
      resolutionY: (result['resolutionY'] as num?)?.toDouble(),
      resolutionUnit: result['resolutionUnit']?.toString(),
      metadata: metadata,
    );
  }

  @override
  Future<File> convert(
    File source,
    File target, {
    int? maxWidth,
    int? maxHeight,
    int? quality,
    bool stripMetadata = false,
    bool autoOrient = true,
    bool grayscale = false,
    CancellationToken? cancel,
  }) async {
    await _call<String>('convert', <String, Object?>{
      'source': source.path,
      'target': target.path,
      'maxWidth': maxWidth,
      'maxHeight': maxHeight,
      'quality': quality,
      'strip': stripMetadata,
      'autoOrient': autoOrient,
      'grayscale': grayscale,
    }, cancel: cancel);
    return target;
  }

  @override
  Future<File> resize(
    File source,
    File target, {
    int? width,
    int? height,
    bool allowEnlarge = false,
    int? quality,
    String mode = 'fit',
    int? percent,
    CancellationToken? cancel,
  }) async {
    if (isSideResizeMode(mode)) {
      return _resizeBySide(
        source,
        target,
        width: width,
        height: height,
        allowEnlarge: allowEnlarge,
        quality: quality,
        mode: normalizeImageResizeMode(mode),
        percent: percent,
        cancel: cancel,
      );
    }
    await _call<String>('resize', <String, Object?>{
      'source': source.path,
      'target': target.path,
      'width': width,
      'height': height,
      'allowEnlarge': allowEnlarge,
      'quality': quality,
      'mode': mode,
      'percent': percent,
    }, cancel: cancel);
    return target;
  }

  /// Режимы `longSide`/`shortSide`: точные целевые размеры вычисляются в Dart
  /// (заголовок изображения читается через `package:image`, ориентация — из
  /// EXIF/нативного `identify`), а нативный кодек масштабирует в кадр точного
  /// размера (`fill`) без искажения пропорций (расхождение округления ≤ 1 px).
  Future<File> _resizeBySide(
    File source,
    File target, {
    int? width,
    int? height,
    required bool allowEnlarge,
    int? quality,
    required String mode,
    int? percent,
    CancellationToken? cancel,
  }) async {
    if (!_isAndroid) {
      throw const EngineException(
        'Нативная обработка изображений доступна только в сборке для Android.',
      );
    }
    if (percent != null) {
      throw EngineException(
        'Для режима «$mode» процент масштабирования не используется: '
        'укажите ширину или высоту.',
      );
    }
    final hasWidth = width != null && width > 0;
    final hasHeight = height != null && height > 0;
    if (!hasWidth && !hasHeight) {
      throw EngineException('Для режима «$mode» укажите ширину или высоту.');
    }
    final requested = width != null && width > 0 ? width : (height ?? 0);
    cancel?.throwIfCancelled();
    final sourceSize = await _readOrientedSize(source, cancel: cancel);
    final computed = computeSideResizeTarget(
      sourceWidth: sourceSize.width,
      sourceHeight: sourceSize.height,
      target: requested,
      longSide: mode == 'longSide',
      allowEnlarge: allowEnlarge,
    );
    cancel?.throwIfCancelled();
    await _call<String>('resize', <String, Object?>{
      'source': source.path,
      'target': target.path,
      'width': computed.width,
      'height': computed.height,
      'allowEnlarge': true,
      'quality': quality,
      'mode': 'fill',
      'percent': null,
    }, cancel: cancel);
    return target;
  }

  Future<({int width, int height})> _readOrientedSize(
    File source, {
    CancellationToken? cancel,
  }) async {
    if (!await source.exists()) {
      throw EngineException('Исходный файл не найден: ${source.path}');
    }
    final List<int> bytes;
    try {
      bytes = await source.readAsBytes();
    } on FileSystemException catch (error) {
      throw EngineException(
        'Не удалось прочитать изображение: ${error.message}',
        cause: error,
      );
    }
    cancel?.throwIfCancelled();
    final header = _readHeaderInfo(bytes);
    if (header != null) {
      return _applyOrientation(header.width, header.height, header.orientation);
    }
    final identified = await _call<Map<Object?, Object?>>(
      'identify',
      <String, Object?>{'path': source.path},
      cancel: cancel,
    );
    final width = (identified['width'] as num?)?.toInt() ?? 0;
    final height = (identified['height'] as num?)?.toInt() ?? 0;
    if (width <= 0 || height <= 0) {
      throw const EngineException('Не удалось определить размеры изображения.');
    }
    var orientation = 1;
    final metadata = identified['metadata'];
    if (metadata is Map) {
      for (final entry in metadata.entries) {
        if ('${entry.key}'.toLowerCase().endsWith('orientation')) {
          orientation = _parseExifOrientation(entry.value);
          break;
        }
      }
    }
    return _applyOrientation(width, height, orientation);
  }

  ({int width, int height, int orientation})? _readHeaderInfo(List<int> bytes) {
    if (bytes.isEmpty) return null;
    final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    try {
      final decoder = img.findDecoderForData(data);
      if (decoder == null) return null;
      final info = decoder.startDecode(data);
      if (info == null || info.width <= 0 || info.height <= 0) return null;
      var orientation = 1;
      if (decoder is img.JpegDecoder) {
        try {
          final jpeg = img.JpegData()..readInfo(data);
          orientation = jpeg.exif.imageIfd.orientation ?? 1;
        } on Object {
          orientation = 1;
        }
      }
      return (width: info.width, height: info.height, orientation: orientation);
    } on Object {
      return null;
    }
  }

  int _parseExifOrientation(Object? raw) {
    if (raw is int) return raw;
    final text = '${raw ?? ''}'.trim();
    final parsed = int.tryParse(text);
    if (parsed != null) {
      if (parsed == 90) return 6;
      if (parsed == 180) return 3;
      if (parsed == 270) return 8;
      return parsed;
    }
    return 1;
  }

  ({int width, int height}) _applyOrientation(
    int width,
    int height,
    int orientation,
  ) {
    if (orientation == 5 ||
        orientation == 6 ||
        orientation == 7 ||
        orientation == 8) {
      return (width: height, height: width);
    }
    return (width: width, height: height);
  }

  @override
  Future<File> crop(
    File source,
    File target, {
    required int width,
    required int height,
    int x = 0,
    int y = 0,
    CancellationToken? cancel,
  }) async {
    await _call<String>('crop', <String, Object?>{
      'source': source.path,
      'target': target.path,
      'width': width,
      'height': height,
      'x': x,
      'y': y,
    }, cancel: cancel);
    return target;
  }

  @override
  Future<File> rotate(
    File source,
    File target, {
    required int degrees,
    CancellationToken? cancel,
  }) async {
    await _call<String>('rotate', <String, Object?>{
      'source': source.path,
      'target': target.path,
      'degrees': degrees,
    }, cancel: cancel);
    return target;
  }

  @override
  Future<File> stripMetadata(
    File source,
    File target, {
    CancellationToken? cancel,
  }) async {
    await _call<String>('stripMetadata', <String, Object?>{
      'source': source.path,
      'target': target.path,
    }, cancel: cancel);
    return target;
  }

  @override
  Future<File> updateMetadata(
    File source,
    File target, {
    required ExifEditRequest request,
    CancellationToken? cancel,
  }) {
    return JpegExifEditor.updateMetadata(
      source,
      target,
      request: request,
      cancel: cancel,
    );
  }

  @override
  Future<File> deskew(
    File source,
    File target, {
    double thresholdPercent = 40,
    CancellationToken? cancel,
  }) async {
    await _call<String>('deskew', <String, Object?>{
      'source': source.path,
      'target': target.path,
      'thresholdPercent': thresholdPercent,
    }, cancel: cancel);
    return target;
  }

  @override
  Future<File> binarize(
    File source,
    File target, {
    CancellationToken? cancel,
  }) async {
    await _call<String>('binarize', <String, Object?>{
      'source': source.path,
      'target': target.path,
    }, cancel: cancel);
    return target;
  }

  @override
  Future<CompressResult> compressToSize(
    File source,
    File target, {
    required int maxBytes,
    String format = 'jpg',
    int minQuality = 25,
    int maxQuality = 92,
    CancellationToken? cancel,
    void Function(double fraction, String stage)? onProgress,
  }) async {
    onProgress?.call(0.05, 'Подготовка');
    final result = await _call<Map<Object?, Object?>>(
      'compressToSize',
      <String, Object?>{
        'source': source.path,
        'target': target.path,
        'maxBytes': maxBytes,
        'format': normalizeImageFormat(format),
        'minQuality': minQuality,
        'maxQuality': maxQuality,
      },
      cancel: cancel,
    );
    onProgress?.call(1.0, 'Готово');
    return CompressResult(
      file: target,
      originalBytes:
          (result['originalBytes'] as num?)?.toInt() ?? await source.length(),
      outputBytes:
          (result['outputBytes'] as num?)?.toInt() ?? await target.length(),
      quality: (result['quality'] as num?)?.toInt() ?? minQuality,
      width: (result['width'] as num?)?.toInt() ?? 0,
      height: (result['height'] as num?)?.toInt() ?? 0,
      attempts: (result['attempts'] as num?)?.toInt() ?? 1,
    );
  }

  @override
  Future<File> stitch(
    List<File> inputs,
    File target, {
    bool horizontal = false,
    CancellationToken? cancel,
  }) async {
    await _call<String>('stitch', <String, Object?>{
      'inputs': inputs.map((file) => file.path).toList(growable: false),
      'target': target.path,
      'horizontal': horizontal,
    }, cancel: cancel);
    return target;
  }

  @override
  Future<File> contactSheet(
    List<File> inputs,
    File target, {
    int columns = 4,
    int tileSize = 240,
    CancellationToken? cancel,
  }) async {
    await _call<String>('contactSheet', <String, Object?>{
      'inputs': inputs.map((file) => file.path).toList(growable: false),
      'target': target.path,
      'columns': columns,
      'tileSize': tileSize,
    }, cancel: cancel);
    return target;
  }

  @override
  Future<EngineResult> execute(
    EngineRequest request, {
    required CancellationToken cancel,
    void Function(EngineProgress progress)? onProgress,
  }) async {
    void report(double fraction, [String? stage]) {
      onProgress?.call(
        EngineProgress(percent: (fraction * 100).clamp(0, 100), stage: stage),
      );
    }

    List<File> files() => request.inputs.map(File.new).toList(growable: false);
    final outputDir = request.outputDir;
    File outFile(String name) {
      if (outputDir == null || outputDir.trim().isEmpty) {
        throw const EngineException(
          'Для операции обработки изображений не указан каталог результатов.',
        );
      }
      return File('$outputDir${Platform.pathSeparator}$name');
    }

    switch (request.operation) {
      case 'identify':
        final target = files().first;
        final info = await identify(target, cancel: cancel);
        return EngineResult(
          exitCode: 0,
          outputs: <String>[target.path],
          metadata: <String, Object?>{
            'format': info.format,
            'width': info.width,
            'height': info.height,
            'depth': info.depth,
            'colorspace': info.colorspace,
            'has_gps': info.hasGps,
            'metadata': info.metadata,
          },
        );
      case 'toSize':
        final target = files().first;
        final maxBytes = (request.options['max_bytes'] as num?)?.toInt();
        if (maxBytes == null || maxBytes <= 0) {
          throw const EngineException(
            'Для сжатия до размера не задан max_bytes.',
          );
        }
        final format = normalizeImageFormat(
          (request.options['format'] ?? 'jpg').toString(),
        );
        final result = await compressToSize(
          target,
          outFile('${_baseName(target.path)}_compressed.$format'),
          maxBytes: maxBytes,
          format: format,
          cancel: cancel,
          onProgress: (fraction, stage) => report(fraction, stage),
        );
        return EngineResult(
          exitCode: 0,
          outputs: <String>[result.file.path],
          metrics: <String, Object?>{
            'original_bytes': result.originalBytes,
            'output_bytes': result.outputBytes,
            'quality': result.quality,
            'width': result.width,
            'height': result.height,
          },
        );
      default:
        throw EngineException(
          'Операция «${request.operation}» не поддерживается Android-движком.',
        );
    }
  }

  String _baseName(String path) {
    final normalized = path.replaceAll('\\', '/');
    final name = normalized.substring(normalized.lastIndexOf('/') + 1);
    final dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }

  @override
  Future<void> dispose() async {}
}
