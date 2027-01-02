import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../engines/sidecar/sidecar_paths.dart';
import '../error/app_exception.dart';
import '../logging/app_logger.dart';
import '../process/cancellation.dart';
import '../python/python_sidecar.dart';

/// Ошибка недоступности распознавания таблиц SLANet (нет интерпретатора,
/// onnxruntime/OpenCV или файла модели `models/slanet_plus.onnx`).
class SlanetTablesUnavailable implements Exception {
  const SlanetTablesUnavailable(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Ячейка таблицы, восстановленная SLANet-plus.
///
/// Координаты — в пикселях исходного изображения (левый верхний угол — 0,0);
/// [quad] — четыре точки четырёхугольника ячейки (`x1,y1,...,x4,y4`) в том же
/// пространстве координат.
class SlanetCell {
  const SlanetCell({
    required this.row,
    required this.col,
    required this.rowspan,
    required this.colspan,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
    required this.header,
    required this.confidence,
    this.quad = const <double>[],
  });

  final int row;
  final int col;
  final int rowspan;
  final int colspan;
  final double left;
  final double top;
  final double right;
  final double bottom;
  final bool header;
  final double confidence;
  final List<double> quad;

  double get width => right - left;
  double get height => bottom - top;

  factory SlanetCell.fromJson(Map<String, dynamic> json) {
    final bbox = _parseBbox(json['bbox']);
    final rawQuad = json['quad'];
    final quad = <double>[];
    if (rawQuad is List) {
      for (final value in rawQuad) {
        quad.add(_asDouble(value));
      }
    }
    return SlanetCell(
      row: _asInt(json['row']),
      col: _asInt(json['col']),
      rowspan: _asInt(json['rowspan']) < 1 ? 1 : _asInt(json['rowspan']),
      colspan: _asInt(json['colspan']) < 1 ? 1 : _asInt(json['colspan']),
      left: bbox[0],
      top: bbox[1],
      right: bbox[2],
      bottom: bbox[3],
      header: json['header'] == true,
      confidence: _asDouble(json['confidence']),
      quad: List<double>.unmodifiable(quad),
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'row': row,
    'col': col,
    'rowspan': rowspan,
    'colspan': colspan,
    'bbox': <double>[left, top, right, bottom],
    'quad': quad,
    'header': header,
    'confidence': confidence,
  };
}

/// Распознанная таблица (структура + координаты ячеек).
class SlanetTable {
  const SlanetTable({
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
    required this.rows,
    required this.cols,
    required this.cells,
    required this.html,
    required this.confidence,
  });

  final double left;
  final double top;
  final double right;
  final double bottom;
  final int rows;
  final int cols;
  final List<SlanetCell> cells;
  final String html;
  final double confidence;

  double get width => right - left;
  double get height => bottom - top;

  factory SlanetTable.fromJson(Map<String, dynamic> json) {
    final bbox = _parseBbox(json['bbox']);
    final cells = <SlanetCell>[];
    final rawCells = json['cells'];
    if (rawCells is List) {
      for (final item in rawCells) {
        if (item is Map) {
          cells.add(SlanetCell.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    final rawHtml = json['html'];
    return SlanetTable(
      left: bbox[0],
      top: bbox[1],
      right: bbox[2],
      bottom: bbox[3],
      rows: _asInt(json['rows']),
      cols: _asInt(json['cols']),
      cells: List<SlanetCell>.unmodifiable(cells),
      html: rawHtml is String ? rawHtml : '',
      confidence: _asDouble(json['confidence']),
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'bbox': <double>[left, top, right, bottom],
    'rows': rows,
    'cols': cols,
    'cells': cells.map((cell) => cell.toJson()).toList(growable: false),
    'html': html,
    'confidence': confidence,
  };
}

/// Распознавание структуры таблиц моделью `models/slanet_plus.onnx` через
/// `assets/python/slanet_tables.py` (ONNX Runtime + OpenCV + NumPy).
///
/// Модель не копируется в ресурсы: файл ищется в `OMNIFORGE_SLANET_MODEL`,
/// `OMNIFORGE_MODELS_DIR`, `models/slanet_plus.onnx` рядом с приложением и в
/// предках текущего каталога.
class SlanetTables {
  SlanetTables({PythonSidecar? sidecar, String? modelPath})
    : _sidecar = sidecar ?? PythonSidecar(),
      _modelPathOverride = modelPath;

  static const String scriptName = 'slanet_tables';
  static const String modelFileName = 'slanet_plus.onnx';

  final PythonSidecar _sidecar;
  final String? _modelPathOverride;
  bool? _available;
  bool _modelResolved = false;
  String? _resolvedModelPath;

  /// Находит файл модели SLANet ([modelFileName]); возвращает `null`, если он
  /// отсутствует. Результат кэшируется на экземпляр.
  Future<String?> resolveModelPath() async {
    if (_modelResolved) return _resolvedModelPath;
    _modelResolved = true;
    final override = _modelPathOverride?.trim();
    if (override != null && override.isNotEmpty) {
      final file = File(override);
      _resolvedModelPath = file.existsSync() ? file.absolute.path : null;
      return _resolvedModelPath;
    }
    final candidates = <String>[];
    final envModel = Platform.environment['OMNIFORGE_SLANET_MODEL']?.trim();
    if (envModel != null && envModel.isNotEmpty) candidates.add(envModel);
    final envModelsDir = Platform.environment['OMNIFORGE_MODELS_DIR']?.trim();
    if (envModelsDir != null && envModelsDir.isNotEmpty) {
      candidates.add(p.join(envModelsDir, modelFileName));
    }
    try {
      final paths = SidecarPaths.locate();
      candidates.add(p.join(paths.modelsDir.path, modelFileName));
    } on Object catch (error) {
      AppLogger.debug('ocr', 'Не удалось определить каталог моделей: $error');
    }
    var cwd = Directory.current.absolute;
    for (var depth = 0; depth < 7; depth++) {
      candidates.add(p.join(cwd.path, 'models', modelFileName));
      final parent = cwd.parent;
      if (parent.path == cwd.path) break;
      cwd = parent;
    }
    var exeDir = File(Platform.resolvedExecutable).parent;
    for (var depth = 0; depth < 5; depth++) {
      candidates.add(p.join(exeDir.path, 'models', modelFileName));
      candidates.add(
        p.join(exeDir.path, 'data', 'flutter_assets', 'models', modelFileName),
      );
      final parent = exeDir.parent;
      if (parent.path == exeDir.path) break;
      exeDir = parent;
    }
    for (final candidate in candidates) {
      if (File(candidate).existsSync()) {
        _resolvedModelPath = File(candidate).absolute.path;
        return _resolvedModelPath;
      }
    }
    _resolvedModelPath = null;
    return null;
  }

  /// Доступны ли интерпретатор, модули onnxruntime/OpenCV/NumPy и модель.
  /// Результат кэшируется на экземпляр.
  Future<bool> isAvailable({Directory? workDir}) async {
    final cached = _available;
    if (cached != null) return cached;
    final model = await resolveModelPath();
    if (model == null) {
      _available = false;
      return false;
    }
    final created = workDir == null
        ? await Directory.systemTemp.createTemp('omniforge_slanet_probe_')
        : null;
    final dir = workDir ?? created!;
    try {
      final response = await _sidecar.runJson(
        scriptName,
        <String, Object?>{'probe': true, 'model': model},
        timeout: const Duration(seconds: 60),
        workDir: dir,
      );
      final ok = response['ok'] == true && response['available'] == true;
      _available = ok;
      return ok;
    } on PythonSidecarUnavailable {
      _available = false;
      return false;
    } on Object catch (error) {
      AppLogger.debug('ocr', 'Проверка SLANet недоступна: $error');
      _available = false;
      return false;
    } finally {
      if (created != null) await _deleteDirQuietly(created);
    }
  }

  /// Распознаёт таблицу на изображении [imageBytes] (PNG/JPEG/WebP/BMP).
  ///
  /// Возвращает список таблиц (модель SLANet-plus описывает одну таблицу на
  /// изображение; список пуст, если структура не найдена). Бросает
  /// [SlanetTablesUnavailable], если движок недоступен, и [EngineException]
  /// при ошибке декодирования/инференса.
  Future<List<SlanetTable>> recognize(
    Uint8List imageBytes, {
    Directory? workDir,
    CancellationToken? cancel,
  }) async {
    if (imageBytes.isEmpty) {
      throw ArgumentError.value(
        imageBytes,
        'imageBytes',
        'Пустое изображение таблицы.',
      );
    }
    cancel?.throwIfCancelled();
    if (_available == false) {
      throw const SlanetTablesUnavailable(
        'Распознавание таблиц SLANet недоступно: не найден интерпретатор '
        'сайдкара или модель.',
      );
    }
    final model = await resolveModelPath();
    if (model == null) {
      _available = false;
      throw const SlanetTablesUnavailable(
        'Распознавание таблиц SLANet недоступно: не найден файл модели '
        'models/slanet_plus.onnx.',
      );
    }
    final created = workDir == null
        ? await Directory.systemTemp.createTemp('omniforge_slanet_')
        : null;
    final dir = workDir ?? created!;
    File? inputFile;
    try {
      await dir.create(recursive: true);
      inputFile = File(
        p.join(
          dir.path,
          'slanet_${DateTime.now().microsecondsSinceEpoch}_in.bin',
        ),
      );
      await inputFile.writeAsBytes(imageBytes, flush: true);
      final response = await _sidecar.runJson(
        scriptName,
        <String, Object?>{'model': model, 'image': inputFile.absolute.path},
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
          throw SlanetTablesUnavailable(
            'Распознавание таблиц SLANet недоступно: $message',
          );
        }
        throw EngineException('Не удалось распознать таблицу: $message');
      }
      _available = true;
      final rawTables = response['tables'];
      if (rawTables is! List) return const <SlanetTable>[];
      final tables = <SlanetTable>[];
      try {
        for (final item in rawTables) {
          if (item is! Map) continue;
          tables.add(SlanetTable.fromJson(Map<String, dynamic>.from(item)));
        }
      } on FormatException catch (error) {
        throw EngineException(
          'Некорректный ответ распознавания таблиц: ${error.message}.',
          cause: error,
        );
      }
      return List<SlanetTable>.unmodifiable(tables);
    } on PythonSidecarUnavailable catch (error) {
      _available = false;
      throw SlanetTablesUnavailable(
        'Распознавание таблиц SLANet недоступно: ${error.message}',
      );
    } finally {
      if (inputFile != null) await _deleteFileQuietly(inputFile);
      if (created != null) await _deleteDirQuietly(created);
    }
  }

  static Future<void> _deleteFileQuietly(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } on Object catch (error) {
      AppLogger.debug(
        'ocr',
        'Не удалось удалить временный файл ${file.path}: $error',
      );
    }
  }

  static Future<void> _deleteDirQuietly(Directory dir) async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on Object catch (error) {
      AppLogger.debug(
        'ocr',
        'Не удалось удалить временный каталог ${dir.path}: $error',
      );
    }
  }
}

List<double> _parseBbox(Object? raw) {
  if (raw is! List || raw.length != 4) {
    throw const FormatException('Ожидался bbox из 4 координат.');
  }
  final values = <double>[];
  for (final item in raw) {
    if (item is num) {
      values.add(item.toDouble());
    } else {
      final parsed = double.tryParse('${item ?? ''}');
      if (parsed == null) {
        throw const FormatException('Некорректная координата bbox.');
      }
      values.add(parsed);
    }
  }
  if (values[2] < values[0]) {
    final swap = values[0];
    values[0] = values[2];
    values[2] = swap;
  }
  if (values[3] < values[1]) {
    final swap = values[1];
    values[1] = values[3];
    values[3] = swap;
  }
  return values;
}

double _asDouble(Object? raw) {
  if (raw is num) return raw.toDouble();
  return double.tryParse('${raw ?? ''}') ?? 0;
}

int _asInt(Object? raw) {
  if (raw is num) return raw.toInt();
  return int.tryParse('${raw ?? ''}') ?? 0;
}
