import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../error/app_exception.dart';
import '../logging/app_logger.dart';
import '../process/cancellation.dart';
import '../python/python_sidecar.dart';

/// Ошибка недоступности векторизации SVG (нет интерпретатора сайдкара или
/// модулей OpenCV/NumPy).
class SvgVectorizerUnavailable implements Exception {
  const SvgVectorizerUnavailable(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Результат векторизации растра в SVG.
class SvgVectorizeResult {
  const SvgVectorizeResult({
    required this.svg,
    required this.width,
    required this.height,
    required this.requestedColors,
    required this.usedColors,
    required this.paths,
    required this.tolerance,
    required this.transparentBackground,
    required this.bytes,
  });

  final Uint8List svg;
  final int width;
  final int height;
  final int requestedColors;
  final int usedColors;
  final int paths;
  final double tolerance;
  final bool transparentBackground;
  final int bytes;
}

/// Векторизация растрового изображения в SVG через
/// `assets/python/vectorize_svg.py` (квантование цветов, контуры OpenCV с
/// дырками через `fill-rule="evenodd"`).
///
/// Если сайдкар или OpenCV недоступны, бросается [SvgVectorizerUnavailable]
/// (без тихой подмены результата).
class SvgVectorizer {
  SvgVectorizer({PythonSidecar? sidecar})
    : _sidecar = sidecar ?? PythonSidecar();

  static const String scriptName = 'vectorize_svg';
  static const String engineId = 'cv2-contours';
  static const int minColors = 2;
  static const int maxColors = 32;
  static const double minTolerance = 0.0;
  static const double maxTolerance = 10.0;
  static const int maxFileBytes = 20 * 1024 * 1024;

  final PythonSidecar _sidecar;
  bool? _available;
  static int _sequence = 0;

  /// Доступен ли движок векторизации (интерпретатор + OpenCV/NumPy).
  /// Результат кэшируется на экземпляр.
  Future<bool> isAvailable({Directory? workDir}) async {
    final cached = _available;
    if (cached != null) return cached;
    final value = await _probe(workDir);
    _available = value;
    return value;
  }

  Future<bool> _probe(Directory? workDir) async {
    final created = workDir == null
        ? await Directory.systemTemp.createTemp('omniforge_svg_probe_')
        : null;
    final dir = workDir ?? created!;
    try {
      final response = await _sidecar.runJson(
        scriptName,
        const <String, Object?>{'probe': true},
        timeout: const Duration(seconds: 30),
        workDir: dir,
      );
      return response['ok'] == true && response['available'] == true;
    } on PythonSidecarUnavailable {
      return false;
    } on Object catch (error) {
      AppLogger.debug('image', 'Проверка векторизации SVG недоступна: $error');
      return false;
    } finally {
      if (created != null) await _deleteDirQuietly(created);
    }
  }

  /// Векторизует [imageBytes] в SVG.
  ///
  /// [colors] — число цветов палитры (2–32), [tolerance] — допуск упрощения
  /// контуров `approxPolyDP` в пикселях (0–10). При
  /// [transparentBackground] фон не рисуется (доминирующий цвет становится
  /// прозрачным).
  Future<SvgVectorizeResult> vectorize(
    Uint8List imageBytes, {
    int colors = 8,
    double tolerance = 1.0,
    bool transparentBackground = false,
    Directory? workDir,
    CancellationToken? cancel,
  }) async {
    if (imageBytes.isEmpty) {
      throw ArgumentError.value(
        imageBytes,
        'imageBytes',
        'Пустое изображение.',
      );
    }
    if (imageBytes.length > maxFileBytes) {
      throw ArgumentError.value(
        imageBytes.length,
        'imageBytes',
        'Размер изображения превышает 20 МБ.',
      );
    }
    if (colors < minColors || colors > maxColors) {
      throw ArgumentError.value(
        colors,
        'colors',
        'Число цветов должно быть от 2 до 32.',
      );
    }
    if (!tolerance.isFinite ||
        tolerance < minTolerance ||
        tolerance > maxTolerance) {
      throw ArgumentError.value(
        tolerance,
        'tolerance',
        'Допуск упрощения должен быть от 0 до 10 px.',
      );
    }
    cancel?.throwIfCancelled();
    if (!await isAvailable(workDir: workDir)) {
      throw const SvgVectorizerUnavailable(
        'Векторизация SVG недоступна: не найден интерпретатор сайдкара '
        'или модули OpenCV/NumPy.',
      );
    }
    final created = workDir == null
        ? await Directory.systemTemp.createTemp('omniforge_svg_')
        : null;
    final dir = workDir ?? created!;
    final stamp = '${DateTime.now().microsecondsSinceEpoch}_${_sequence++}';
    final inputFile = File(p.join(dir.path, 'vectorize_${stamp}_in.bin'));
    final outputFile = File(p.join(dir.path, 'vectorize_$stamp.svg'));
    try {
      await dir.create(recursive: true);
      await inputFile.writeAsBytes(imageBytes, flush: true);
      final response = await _sidecar.runJson(
        scriptName,
        <String, Object?>{
          'image': inputFile.absolute.path,
          'target': outputFile.absolute.path,
          'colors': colors,
          'tolerance': tolerance,
          'transparentBackground': transparentBackground,
        },
        timeout: const Duration(seconds: 180),
        cancel: cancel,
        workDir: dir,
      );
      cancel?.throwIfCancelled();
      if (response['ok'] != true) {
        final rawError = response['error'];
        final message = rawError == null || '$rawError'.trim().isEmpty
            ? 'неизвестная ошибка'
            : '$rawError';
        if (response['unavailable'] == true) {
          _available = false;
          throw SvgVectorizerUnavailable(
            'Векторизация SVG недоступна: $message',
          );
        }
        throw EngineException('Не удалось векторизовать изображение: $message');
      }
      _available = true;
      if (!await outputFile.exists() || await outputFile.length() == 0) {
        throw const EngineException('Скрипт векторизации не создал SVG-файл.');
      }
      final bytes = await outputFile.readAsBytes();
      return SvgVectorizeResult(
        svg: bytes,
        width: _asInt(response['width']),
        height: _asInt(response['height']),
        requestedColors: colors,
        usedColors: _asInt(response['used_colors']),
        paths: _asInt(response['paths']),
        tolerance: tolerance,
        transparentBackground: transparentBackground,
        bytes: bytes.length,
      );
    } on PythonSidecarUnavailable catch (error) {
      _available = false;
      throw SvgVectorizerUnavailable(
        'Векторизация SVG недоступна: ${error.message}',
      );
    } finally {
      await _deleteFileQuietly(inputFile);
      await _deleteFileQuietly(outputFile);
      if (created != null) await _deleteDirQuietly(created);
    }
  }

  /// Векторизует [imageBytes] и возвращает только содержимое SVG (UTF-8).
  Future<Uint8List> vectorizeBytes(
    Uint8List imageBytes, {
    int colors = 8,
    double tolerance = 1.0,
    bool transparentBackground = false,
    Directory? workDir,
    CancellationToken? cancel,
  }) async {
    final result = await vectorize(
      imageBytes,
      colors: colors,
      tolerance: tolerance,
      transparentBackground: transparentBackground,
      workDir: workDir,
      cancel: cancel,
    );
    return result.svg;
  }

  static int _asInt(Object? value) {
    if (value is num) return value.toInt();
    return int.tryParse('${value ?? ''}') ?? 0;
  }

  static Future<void> _deleteFileQuietly(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } on Object catch (error) {
      AppLogger.debug(
        'image',
        'Не удалось удалить временный файл ${file.path}: $error',
      );
    }
  }

  static Future<void> _deleteDirQuietly(Directory dir) async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on Object catch (error) {
      AppLogger.debug(
        'image',
        'Не удалось удалить временный каталог ${dir.path}: $error',
      );
    }
  }
}
