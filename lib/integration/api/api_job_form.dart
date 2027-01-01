import 'dart:convert';

import 'api_models.dart';
import 'api_multipart.dart';

/// Преобразует текстовые поля и загруженные файлы `multipart/form-data`
/// в тело запроса конкретного эндпоинта локального API.
///
/// Явные поля (`source_path`, `source_paths`, `inputs` и т.п.) имеют приоритет
/// над загруженными файлами; файлы используются только для незаполненных
/// слотов. Значения полей приводятся к типам контракта эндпоинта
/// (`bool`, `int`, массивы, объекты, JSON-списки).
abstract final class ApiJobFormMapper {
  static const Set<String> _genericBoolKeys = <String>{
    'stopOnError',
    'batchPerInput',
    'encryptHeaders',
    'allSheets',
    'autoOrient',
    'copyAudio',
    'copyVideo',
    'fastStart',
    'grayscale',
    'strict',
    'strip',
    'stripMetadata',
    'copy',
    'md',
    'srt',
    'streamCopy',
    'translate',
    'twoPass',
    'txt',
    'vtt',
    'allowEnlarge',
    'binarize',
    'deskew',
    'horizontal',
    'removeGps',
    'doAngle',
    'docx',
    'index',
    'preprocess',
    'annotations',
    'autoPii',
    'bitonalOptimize',
    'borders',
    'flatten',
    'forms',
    'landscape',
    'linearize',
    'readOnly',
    'removeAnnotations',
    'removeAttachments',
    'stripAll',
    'tile',
  };

  static const Set<String> _genericIntKeys = <String>{
    'compressionLevel',
    'audioBitrateKbps',
    'bitrateKbps',
    'count',
    'targetBytes',
    'threads',
    'width',
    'columns',
    'degrees',
    'height',
    'maxBytes',
    'maxQuality',
    'minQuality',
    'percent',
    'quality',
    'threshold',
    'tileSize',
    'x',
    'y',
    'dpi',
    'maxSideLen',
    'numThread',
    'timeoutSeconds',
    'digits',
    'gap',
    'jpegQuality',
    'margin',
    'padding',
    'page',
    'perSheet',
    'startNumber',
    'step',
  };

  static const Map<String, String> _genericAliases = <String, String>{
    'source_path': 'source',
    'source_paths': 'sources',
    'output_dir': 'outputDir',
    'target_format': 'targetFormat',
    'sheet_name': 'sheetName',
    'model_path': 'modelPath',
    'file_name_template': 'fileNameTemplate',
    'stop_on_error': 'stopOnError',
    'input_paths': 'inputPaths',
    'base_dir': 'baseDir',
    'template_path': 'template',
    'data_path': 'data',
    'left_path': 'left',
    'right_path': 'right',
    'custom_model': 'customModel',
    'custom_keys': 'customKeys',
  };

  /// Собирает тело запроса для эндпоинта [endpoint] из полей формы и файлов.
  static Map<String, Object?> map({
    required String endpoint,
    required Map<String, Object?> fields,
    required List<ApiUploadedFile> files,
  }) {
    switch (endpoint) {
      case 'ocr':
        return _mapOcr(fields, files);
      case 'convert':
        return _mapConvert(fields, files);
      case 'compress':
        return _mapCompress(fields, files);
      case 'merge':
        return _mapMerge(fields, files);
      case 'diff':
        return _mapDiff(fields, files);
      case 'redact':
        return _mapRedact(fields, files);
      case 'transcribe':
        return _mapTranscribe(fields, files);
      case 'mail-merge':
        return _mapMailMerge(fields, files);
      case 'verify-signature':
        return _mapVerifySignature(fields, files);
      case 'pipeline':
        return _mapPipeline(fields, files);
      case 'jobs':
        return _mapGeneric(fields, files);
      default:
        throw const ApiHttpException(
          400,
          'invalid_request',
          'Неизвестный эндпоинт multipart-формы.',
        );
    }
  }

  /// Нормализует распространённые snake_case-алиасы в канонические ключи
  /// входных данных задания (`source`, `sources`, `outputDir`, ...).
  static Map<String, Object?> normalizeGenericInput(
    Map<String, Object?> input,
  ) {
    final result = <String, Object?>{};
    for (final entry in input.entries) {
      final canonical = _genericAliases[entry.key] ?? entry.key;
      if (canonical != entry.key && input.containsKey(canonical)) {
        // Каноническое поле уже задано явно — алиас игнорируем.
        continue;
      }
      result[canonical] = entry.value;
    }
    return result;
  }

  /* ------------------------------------------------------------ endpoints */

  static Map<String, Object?> _mapOcr(
    Map<String, Object?> fields,
    List<ApiUploadedFile> files,
  ) {
    final out = <String, Object?>{};
    _copyString(fields, out, 'source_path');
    _copyString(fields, out, 'output_format');
    _copyString(fields, out, 'output_dir');
    _copyAliasString(fields, out, 'source_path', const <String>['source']);
    _copyAliasString(fields, out, 'output_dir', const <String>['outputDir']);
    if (fields.containsKey('languages')) {
      out['languages'] = _languagesValue(fields['languages']);
    }
    if (fields.containsKey('extract_entities')) {
      out['extract_entities'] = _asBool(
        fields['extract_entities'],
        'extract_entities',
      );
    }
    if (fields.containsKey('options')) {
      out['options'] = _coerceOcrOptions(_asMap(fields['options'], 'options'));
    }
    _assignSingleUpload(
      out,
      'source_path',
      files,
      names: const <String>{
        'source_path',
        'source',
        'file',
        'document',
        'input',
        'file1',
        'image',
      },
    );
    return out;
  }

  static Map<String, Object?> _mapConvert(
    Map<String, Object?> fields,
    List<ApiUploadedFile> files,
  ) {
    final out = <String, Object?>{};
    for (final key in const <String>[
      'source_path',
      'target_format',
      'pdfa_level',
      'output_dir',
      'sheet_name',
    ]) {
      _copyString(fields, out, key);
    }
    _copyAliasString(fields, out, 'source_path', const <String>['source']);
    _copyAliasString(fields, out, 'output_dir', const <String>['outputDir']);
    for (final key in const <String>[
      'rasterize_fallback_dpi',
      'target_size_kb',
    ]) {
      if (fields.containsKey(key)) {
        out[key] = _asInt(fields[key], key);
      }
    }
    _assignSingleUpload(
      out,
      'source_path',
      files,
      names: const <String>{
        'source_path',
        'source',
        'file',
        'document',
        'input',
        'file1',
      },
    );
    return out;
  }

  static Map<String, Object?> _mapCompress(
    Map<String, Object?> fields,
    List<ApiUploadedFile> files,
  ) {
    final out = <String, Object?>{};
    for (final key in const <String>['source_path', 'output_dir', 'preset']) {
      _copyString(fields, out, key);
    }
    _copyAliasString(fields, out, 'source_path', const <String>['source']);
    _copyAliasString(fields, out, 'output_dir', const <String>['outputDir']);
    for (final key in const <String>[
      'max_size_bytes',
      'target_size_kb',
      'jpeg_quality',
      'dpi',
    ]) {
      if (fields.containsKey(key)) {
        out[key] = _asInt(fields[key], key);
      }
    }
    for (final key in const <String>['bitonal_optimize', 'linearize']) {
      if (fields.containsKey(key)) {
        out[key] = _asBool(fields[key], key);
      }
    }
    _assignSingleUpload(
      out,
      'source_path',
      files,
      names: const <String>{
        'source_path',
        'source',
        'file',
        'document',
        'input',
        'file1',
      },
    );
    return out;
  }

  static Map<String, Object?> _mapMerge(
    Map<String, Object?> fields,
    List<ApiUploadedFile> files,
  ) {
    final out = <String, Object?>{};
    _copyStringList(fields, out, 'source_paths');
    _copyStringList(fields, out, 'inputs');
    _copyString(fields, out, 'output_dir');
    _copyAliasString(fields, out, 'output_dir', const <String>['outputDir']);
    final explicit =
        _hasNonEmptyList(out['source_paths']) ||
        _hasNonEmptyList(out['inputs']);
    if (!explicit && files.isNotEmpty) {
      out['source_paths'] = files
          .map((file) => file.path)
          .toList(growable: false);
    }
    return out;
  }

  static Map<String, Object?> _mapDiff(
    Map<String, Object?> fields,
    List<ApiUploadedFile> files,
  ) {
    final out = <String, Object?>{};
    for (final key in const <String>[
      'source_path_original',
      'source_path_modified',
      'output_dir',
      'mode',
      'granularity',
      'text_mode',
      'textMode',
    ]) {
      _copyString(fields, out, key);
    }
    _copyAliasString(fields, out, 'source_path_original', const <String>[
      'original',
    ]);
    _copyAliasString(fields, out, 'source_path_modified', const <String>[
      'modified',
    ]);
    _copyAliasString(fields, out, 'output_dir', const <String>['outputDir']);
    if (fields.containsKey('render_visual_overlay')) {
      out['render_visual_overlay'] = _asBool(
        fields['render_visual_overlay'],
        'render_visual_overlay',
      );
    }
    if (fields.containsKey('dpi')) {
      out['dpi'] = _asInt(fields['dpi'], 'dpi');
    }
    _assignPairUploads(
      out,
      firstKey: 'source_path_original',
      secondKey: 'source_path_modified',
      files: files,
      firstNames: const <String>{
        'source_path_original',
        'original',
        'base',
        'left',
        'file1',
      },
      secondNames: const <String>{
        'source_path_modified',
        'modified',
        'target',
        'right',
        'file2',
      },
    );
    return out;
  }

  static Map<String, Object?> _mapRedact(
    Map<String, Object?> fields,
    List<ApiUploadedFile> files,
  ) {
    final out = <String, Object?>{};
    _copyString(fields, out, 'source_path');
    _copyString(fields, out, 'output_dir');
    _copyString(fields, out, 'fill_color');
    _copyAliasString(fields, out, 'source_path', const <String>['source']);
    _copyAliasString(fields, out, 'output_dir', const <String>['outputDir']);
    if (fields.containsKey('rules')) {
      out['rules'] = _coerceRules(_asMap(fields['rules'], 'rules'));
    }
    if (fields.containsKey('manual_regions')) {
      out['manual_regions'] = _jsonList(
        fields['manual_regions'],
        'manual_regions',
      );
    }
    _assignSingleUpload(
      out,
      'source_path',
      files,
      names: const <String>{
        'source_path',
        'source',
        'file',
        'document',
        'input',
        'file1',
      },
    );
    return out;
  }

  static Map<String, Object?> _mapTranscribe(
    Map<String, Object?> fields,
    List<ApiUploadedFile> files,
  ) {
    final out = <String, Object?>{};
    for (final key in const <String>[
      'source_path',
      'output_dir',
      'model',
      'model_path',
      'language',
    ]) {
      _copyString(fields, out, key);
    }
    _copyAliasString(fields, out, 'source_path', const <String>['source']);
    _copyAliasString(fields, out, 'output_dir', const <String>['outputDir']);
    if (fields.containsKey('translate')) {
      out['translate'] = _asBool(fields['translate'], 'translate');
    }
    if (fields.containsKey('threads')) {
      out['threads'] = _asInt(fields['threads'], 'threads');
    }
    for (final key in const <String>['format', 'formats']) {
      if (fields.containsKey(key)) {
        out[key] = _stringOrList(fields[key], key, splitComma: true);
      }
    }
    _assignSingleUpload(
      out,
      'source_path',
      files,
      names: const <String>{
        'source_path',
        'source',
        'file',
        'audio',
        'media',
        'input',
        'file1',
      },
    );
    return out;
  }

  static Map<String, Object?> _mapMailMerge(
    Map<String, Object?> fields,
    List<ApiUploadedFile> files,
  ) {
    final out = <String, Object?>{};
    for (final key in const <String>[
      'template_path',
      'data_path',
      'output_dir',
      'file_name_template',
      'sheet_name',
    ]) {
      _copyString(fields, out, key);
    }
    _copyAliasString(fields, out, 'template_path', const <String>['template']);
    _copyAliasString(fields, out, 'data_path', const <String>['data']);
    _copyAliasString(fields, out, 'output_dir', const <String>['outputDir']);
    _assignPairUploads(
      out,
      firstKey: 'template_path',
      secondKey: 'data_path',
      files: files,
      firstNames: const <String>{'template_path', 'template', 'file1'},
      secondNames: const <String>{'data_path', 'data', 'records', 'file2'},
    );
    return out;
  }

  static Map<String, Object?> _mapVerifySignature(
    Map<String, Object?> fields,
    List<ApiUploadedFile> files,
  ) {
    final out = <String, Object?>{};
    for (final key in const <String>[
      'source_path',
      'detached_signature_path',
      'output_dir',
    ]) {
      _copyString(fields, out, key);
    }
    _copyAliasString(fields, out, 'source_path', const <String>['source']);
    _copyAliasString(fields, out, 'detached_signature_path', const <String>[
      'detached_signature',
      'signature',
    ]);
    _copyAliasString(fields, out, 'output_dir', const <String>['outputDir']);
    if (fields.containsKey('apply_stamp')) {
      out['apply_stamp'] = _asBool(fields['apply_stamp'], 'apply_stamp');
    }
    _assignPairUploads(
      out,
      firstKey: 'source_path',
      secondKey: 'detached_signature_path',
      files: files,
      firstNames: const <String>{
        'source_path',
        'source',
        'document',
        'file',
        'file1',
      },
      secondNames: const <String>{
        'detached_signature_path',
        'detached_signature',
        'detached',
        'signature',
        'sig',
        'file2',
      },
    );
    return out;
  }

  static Map<String, Object?> _mapPipeline(
    Map<String, Object?> fields,
    List<ApiUploadedFile> files,
  ) {
    final out = <String, Object?>{};
    _copyString(fields, out, 'source_path');
    _copyString(fields, out, 'output_dir');
    _copyStringList(fields, out, 'inputs');
    _copyAliasString(fields, out, 'source_path', const <String>['source']);
    _copyAliasString(fields, out, 'output_dir', const <String>['outputDir']);
    if (fields.containsKey('variables')) {
      out['variables'] = _asMap(fields['variables'], 'variables');
    }
    for (final key in const <String>['stop_on_error', 'stopOnError']) {
      if (fields.containsKey(key)) {
        out[key] = _asBool(fields[key], key);
      }
    }
    if (fields.containsKey('threads')) {
      out['threads'] = _asInt(fields['threads'], 'threads');
    }
    final hasExplicitInputs = _hasNonEmptyList(out['inputs']);
    final hasExplicitSource = _nonEmptyString(out['source_path']);
    if (!hasExplicitInputs && !hasExplicitSource && files.isNotEmpty) {
      out['inputs'] = files.map((file) => file.path).toList(growable: false);
    }
    return out;
  }

  static Map<String, Object?> _mapGeneric(
    Map<String, Object?> fields,
    List<ApiUploadedFile> files,
  ) {
    final out = <String, Object?>{};
    if (fields.containsKey('kind')) {
      final rawKind = fields['kind'];
      if (rawKind is! String) {
        throw const ApiHttpException(
          400,
          'invalid_request',
          'Поле «kind» должно быть строкой.',
        );
      }
      out['kind'] = rawKind.trim();
    }
    final input = <String, Object?>{};
    if (fields.containsKey('input') && fields['input'] != null) {
      input.addAll(_asMap(fields['input'], 'input'));
    }
    for (final entry in fields.entries) {
      if (entry.key == 'kind' || entry.key == 'input') continue;
      input[entry.key] = entry.value;
    }
    var normalized = normalizeGenericInput(input);
    normalized = _coerceGenericValues(normalized);
    final kindRaw = out['kind'];
    if (kindRaw is String && kindRaw.isNotEmpty) {
      _assignGenericFiles(kindRaw, normalized, files);
    }
    out['input'] = normalized;
    return out;
  }

  /* -------------------------------------------------------------- helpers */

  static void _copyString(
    Map<String, Object?> fields,
    Map<String, Object?> out,
    String key,
  ) {
    if (!fields.containsKey(key)) return;
    final raw = fields[key];
    if (raw == null) {
      out[key] = null;
      return;
    }
    if (raw is String) {
      out[key] = raw;
      return;
    }
    throw ApiHttpException(
      400,
      'invalid_request',
      'Поле «$key» должно быть строкой.',
    );
  }

  static void _copyAliasString(
    Map<String, Object?> fields,
    Map<String, Object?> out,
    String target,
    List<String> aliases,
  ) {
    if (_nonEmptyString(out[target])) return;
    for (final alias in aliases) {
      if (!fields.containsKey(alias)) continue;
      final raw = fields[alias];
      if (raw == null) continue;
      if (raw is! String) {
        throw ApiHttpException(
          400,
          'invalid_request',
          'Поле «$alias» должно быть строкой.',
        );
      }
      if (raw.trim().isEmpty) continue;
      out[target] = raw;
      return;
    }
  }

  static void _copyStringList(
    Map<String, Object?> fields,
    Map<String, Object?> out,
    String key,
  ) {
    if (!fields.containsKey(key)) return;
    final raw = fields[key];
    if (raw == null) {
      out[key] = null;
      return;
    }
    out[key] = _stringList(raw, key);
  }

  static bool _nonEmptyString(Object? value) =>
      value is String && value.trim().isNotEmpty;

  static bool _hasNonEmptyList(Object? value) =>
      value is List && value.any((item) => '$item'.trim().isNotEmpty);

  static bool _asBool(Object? raw, String field) {
    if (raw is bool) return raw;
    if (raw is String) {
      final value = raw.trim().toLowerCase();
      if (value == 'true' || value == '1') return true;
      if (value == 'false' || value == '0') return false;
    }
    throw ApiHttpException(
      400,
      'invalid_request',
      'Поле «$field» должно быть логическим (true/false).',
    );
  }

  static int _asInt(Object? raw, String field) {
    if (raw is int) return raw;
    if (raw is num && raw.isFinite && raw == raw.roundToDouble()) {
      return raw.toInt();
    }
    if (raw is String) {
      final parsed = int.tryParse(raw.trim());
      if (parsed != null) return parsed;
    }
    throw ApiHttpException(
      400,
      'invalid_request',
      'Поле «$field» должно быть целым числом.',
    );
  }

  static Map<String, Object?> _asMap(Object? raw, String field) {
    if (raw is Map) {
      return <String, Object?>{
        for (final entry in raw.entries) '${entry.key}': entry.value,
      };
    }
    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return <String, Object?>{};
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map) {
          return <String, Object?>{
            for (final entry in decoded.entries) '${entry.key}': entry.value,
          };
        }
      } on FormatException {
        // Ниже вернём типизированную ошибку поля.
      }
    }
    throw ApiHttpException(
      400,
      'invalid_request',
      'Поле «$field» должно быть объектом (JSON-объект или поля '
          '$field[ключ]=значение).',
    );
  }

  static List<Object?> _jsonList(Object? raw, String field) {
    if (raw is List) return List<Object?>.from(raw);
    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return const <Object?>[];
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is List) return List<Object?>.from(decoded);
      } on FormatException {
        // Ниже вернём типизированную ошибку поля.
      }
    }
    throw ApiHttpException(
      400,
      'invalid_request',
      'Поле «$field» должно быть JSON-массивом.',
    );
  }

  static List<String> _stringList(
    Object? raw,
    String field, {
    bool splitComma = false,
  }) {
    if (raw is List) {
      final result = <String>[];
      for (var i = 0; i < raw.length; i++) {
        final item = raw[i];
        if (item is! String) {
          throw ApiHttpException(
            400,
            'invalid_request',
            'Элемент $field[$i] должен быть строкой.',
          );
        }
        if (splitComma) {
          for (final part in item.split(',')) {
            final value = part.trim();
            if (value.isNotEmpty) result.add(value);
          }
        } else {
          result.add(item);
        }
      }
      return result;
    }
    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return <String>[];
      if (trimmed.startsWith('[')) {
        try {
          final decoded = jsonDecode(trimmed);
          if (decoded is List) {
            return _stringList(decoded, field, splitComma: splitComma);
          }
        } on FormatException {
          // Ниже вернём типизированную ошибку поля.
        }
        throw ApiHttpException(
          400,
          'invalid_request',
          'Поле «$field» должно быть массивом строк.',
        );
      }
      if (splitComma) {
        return <String>[
          for (final part in trimmed.split(','))
            if (part.trim().isNotEmpty) part.trim(),
        ];
      }
      return <String>[trimmed];
    }
    throw ApiHttpException(
      400,
      'invalid_request',
      'Поле «$field» должно быть строкой или массивом строк.',
    );
  }

  static Object? _languagesValue(Object? raw) {
    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.startsWith('[')) {
        return _stringList(raw, 'languages');
      }
      return raw;
    }
    if (raw is List) return _stringList(raw, 'languages');
    throw const ApiHttpException(
      400,
      'invalid_request',
      'Поле «languages» должно быть массивом строк или строкой.',
    );
  }

  static Object? _stringOrList(
    Object? raw,
    String field, {
    required bool splitComma,
  }) {
    if (raw is List) {
      return _stringList(raw, field, splitComma: splitComma);
    }
    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.startsWith('[')) {
        return _stringList(raw, field, splitComma: splitComma);
      }
      return raw;
    }
    throw ApiHttpException(
      400,
      'invalid_request',
      'Поле «$field» должно быть строкой или массивом строк.',
    );
  }

  static Map<String, Object?> _coerceOcrOptions(Map<String, Object?> raw) {
    const boolKeys = <String>{
      'do_angle',
      'doAngle',
      'preprocess',
      'deskew',
      'enhance_contrast',
      'enhanceContrast',
      'detect_tables',
      'detectTables',
      'index',
    };
    const intKeys = <String>{'max_side_len', 'maxSideLen', 'dpi'};
    final result = <String, Object?>{};
    for (final entry in raw.entries) {
      final key = entry.key;
      if (boolKeys.contains(key)) {
        result[key] = _asBool(entry.value, 'options.$key');
      } else if (intKeys.contains(key)) {
        result[key] = _asInt(entry.value, 'options.$key');
      } else {
        // Неизвестные ключи валидирует обработчик эндпоинта.
        result[key] = entry.value;
      }
    }
    return result;
  }

  static Map<String, Object?> _coerceRules(Map<String, Object?> raw) {
    const boolKeys = <String>{
      'redact_inn',
      'redact_snils',
      'redact_passport',
      'redact_email',
      'redact_phone',
      'redact_card',
      'redact_bank_card',
      'redact_ogrn',
      'redact_account',
      'redact_bank_account',
    };
    final result = <String, Object?>{};
    for (final entry in raw.entries) {
      final key = entry.key;
      if (boolKeys.contains(key)) {
        result[key] = _asBool(entry.value, 'rules.$key');
      } else if (key == 'pii_types') {
        result[key] = _stringList(
          entry.value,
          'rules.pii_types',
          splitComma: true,
        );
      } else if (key == 'custom_regex') {
        result[key] = _stringList(entry.value, 'rules.custom_regex');
      } else {
        result[key] = entry.value;
      }
    }
    return result;
  }

  static void _assignSingleUpload(
    Map<String, Object?> out,
    String key,
    List<ApiUploadedFile> files, {
    required Set<String> names,
  }) {
    if (_nonEmptyString(out[key])) return;
    if (files.isEmpty) return;
    if (files.length > 1) {
      throw ApiHttpException(
        400,
        'invalid_request',
        'Эндпоинт принимает один файл в multipart-запросе '
            '(получено ${files.length}).',
      );
    }
    final named = _pickNamedFile(files, names);
    out[key] = (named ?? files.first).path;
  }

  static void _assignPairUploads(
    Map<String, Object?> out, {
    required String firstKey,
    required String secondKey,
    required List<ApiUploadedFile> files,
    required Set<String> firstNames,
    required Set<String> secondNames,
  }) {
    if (files.isEmpty) return;
    final firstExplicit = _nonEmptyString(out[firstKey]);
    final secondExplicit = _nonEmptyString(out[secondKey]);
    if (firstExplicit && secondExplicit) return;
    final used = <ApiUploadedFile>{};
    // Файлы, чьё имя поля явно указывает на уже заполненный слот, не
    // используем для другого слота.
    for (final file in files) {
      final field = file.field.toLowerCase();
      if ((firstExplicit && firstNames.contains(field)) ||
          (secondExplicit && secondNames.contains(field))) {
        used.add(file);
      }
    }
    if (!firstExplicit) {
      final named = _pickNamedFile(files, firstNames, used: used);
      if (named != null) {
        out[firstKey] = named.path;
        used.add(named);
      }
    }
    if (!secondExplicit) {
      final named = _pickNamedFile(files, secondNames, used: used);
      if (named != null) {
        out[secondKey] = named.path;
        used.add(named);
      }
    }
    for (final file in files) {
      if (used.contains(file)) continue;
      if (!firstExplicit && !_nonEmptyString(out[firstKey])) {
        out[firstKey] = file.path;
        used.add(file);
        continue;
      }
      if (!secondExplicit && !_nonEmptyString(out[secondKey])) {
        out[secondKey] = file.path;
        used.add(file);
        continue;
      }
    }
  }

  static ApiUploadedFile? _pickNamedFile(
    List<ApiUploadedFile> files,
    Set<String> names, {
    Set<ApiUploadedFile>? used,
  }) {
    for (final file in files) {
      if (used != null && used.contains(file)) continue;
      if (names.contains(file.field.toLowerCase())) return file;
    }
    return null;
  }

  static Map<String, Object?> _coerceGenericValues(Map<String, Object?> input) {
    final result = <String, Object?>{};
    for (final entry in input.entries) {
      var value = entry.value;
      if (value is String) {
        final trimmed = value.trim();
        if ((trimmed.startsWith('{') && trimmed.endsWith('}')) ||
            (trimmed.startsWith('[') && trimmed.endsWith(']'))) {
          try {
            final decoded = jsonDecode(trimmed);
            if (decoded is Map) {
              value = <String, Object?>{
                for (final item in decoded.entries) '${item.key}': item.value,
              };
            } else if (decoded is List) {
              value = List<Object?>.from(decoded);
            }
          } on FormatException {
            // Значение не JSON — оставляем исходную строку.
          }
        }
      }
      if (entry.key == 'sources' ||
          entry.key == 'inputs' ||
          entry.key == 'inputPaths') {
        if (value is String) {
          value = <String>[value.trim()];
        } else if (value is List) {
          value = List<Object?>.from(value);
        }
      }
      if (value is String) {
        if (_genericBoolKeys.contains(entry.key)) {
          final lower = value.trim().toLowerCase();
          if (lower == 'true' || lower == '1') {
            value = true;
          } else if (lower == 'false' || lower == '0') {
            value = false;
          }
        } else if (_genericIntKeys.contains(entry.key)) {
          final parsed = int.tryParse(value.trim());
          if (parsed != null) value = parsed;
        }
      }
      result[entry.key] = value;
    }
    return result;
  }

  static void _assignGenericFiles(
    String kind,
    Map<String, Object?> input,
    List<ApiUploadedFile> files,
  ) {
    if (files.isEmpty) return;
    if (kind == 'pdf.merge' || kind == 'pdf.diff') {
      if (_hasNonEmptyList(input['sources'])) return;
      input['sources'] = files.map((file) => file.path).toList(growable: false);
      return;
    }
    if (kind == 'spreadsheet.mailMerge') {
      _assignPairUploads(
        input,
        firstKey: 'template',
        secondKey: 'data',
        files: files,
        firstNames: const <String>{'template', 'template_path', 'file1'},
        secondNames: const <String>{'data', 'data_path', 'records', 'file2'},
      );
      return;
    }
    if (kind == 'spreadsheet.diff') {
      _assignPairUploads(
        input,
        firstKey: 'left',
        secondKey: 'right',
        files: files,
        firstNames: const <String>{'left', 'left_path', 'original', 'file1'},
        secondNames: const <String>{'right', 'right_path', 'modified', 'file2'},
      );
      return;
    }
    if (kind == 'image.stitch' ||
        kind == 'image.contactSheet' ||
        kind == 'spreadsheet.merge' ||
        kind == 'archive.create' ||
        kind == 'pipeline.run') {
      final explicit =
          _hasNonEmptyList(input['inputs']) ||
          _hasNonEmptyList(input['inputPaths']) ||
          _nonEmptyString(input['source']);
      if (explicit) return;
      input['inputs'] = files.map((file) => file.path).toList(growable: false);
      return;
    }
    if (_nonEmptyString(input['source'])) return;
    if (files.length > 1) {
      throw ApiHttpException(
        400,
        'invalid_request',
        'Задание «$kind» принимает один файл в multipart-запросе '
            '(получено ${files.length}).',
      );
    }
    final named = _pickNamedFile(files, const <String>{
      'source',
      'source_path',
      'file',
      'document',
      'input',
      'file1',
    });
    input['source'] = (named ?? files.first).path;
  }
}
