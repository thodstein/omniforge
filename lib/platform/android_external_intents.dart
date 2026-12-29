import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';

import '../core/logging/app_logger.dart';

/// Тип внешнего Intent OmniForge.
enum ExternalIntentType {
  pipeline('pipeline'),
  convert('convert'),
  ocr('ocr');

  const ExternalIntentType(this.wireName);

  /// Значение поля `type` в JSON-событии нативного слоя.
  final String wireName;

  static ExternalIntentType? fromWire(Object? value) {
    for (final type in ExternalIntentType.values) {
      if (type.wireName == value) return type;
    }
    return null;
  }
}

/// Разобранное внешнее намерение OmniForge (JSON канала
/// `com.thodstein.omniforge/external`).
///
/// Контракт JSON: `{type:'pipeline'|'convert'|'ocr', pipeline_id?,
/// pipeline_name?, paths:[...], target_format?, output_dir?, languages?,
/// output_format?, request_id?, return_text?}`. Нативный слой
/// (`ExternalIntentParser.kt`) уже нормализует строки и гарантирует непустой
/// `paths`; [ExternalIntent.fromJson] проверяет структуру и типы полей.
class ExternalIntent {
  const ExternalIntent({
    required this.type,
    this.pipelineId,
    this.pipelineName,
    this.paths = const <String>[],
    this.targetFormat,
    this.outputDir,
    this.languages = const <String>[],
    this.outputFormat,
    this.requestId,
    this.returnText = false,
  });

  final ExternalIntentType type;
  final String? pipelineId;
  final String? pipelineName;
  final List<String> paths;
  final String? targetFormat;
  final String? outputDir;
  final List<String> languages;
  final String? outputFormat;

  /// Идентификатор запроса ActivityResult (`omniforge_request_id`), если
  /// внешнее действие запущено через `startActivityForResult` из трамплина.
  final String? requestId;

  /// Запрошен ли возврат полного текста (`extra_return_text`).
  final bool returnText;

  /// Разбирает JSON-объект с валидацией типов.
  ///
  /// Бросает [FormatException] при неизвестном `type`, непустом/некорректном
  /// `paths`, нестроковых необязательных полях, не-массиве `languages`,
  /// некорректном `request_id` или нелогическом `return_text`.
  factory ExternalIntent.fromJson(Map<String, Object?> json) {
    final type = ExternalIntentType.fromWire(json['type']);
    if (type == null) {
      throw FormatException('Неизвестный тип внешнего Intent: ${json['type']}');
    }
    final paths = _readStringList(json['paths'], 'paths', required: true);
    final pipelineId = _readOptionalString(json['pipeline_id'], 'pipeline_id');
    final pipelineName = _readOptionalString(
      json['pipeline_name'],
      'pipeline_name',
    );
    final targetFormat = _readOptionalString(
      json['target_format'],
      'target_format',
    );
    final outputDir = _readOptionalString(json['output_dir'], 'output_dir');
    final outputFormat = _readOptionalString(
      json['output_format'],
      'output_format',
    );
    final languages = _readStringList(json['languages'], 'languages');
    final requestId = _readRequestId(json['request_id']);
    final returnText = _readReturnText(json['return_text']);
    return ExternalIntent(
      type: type,
      pipelineId: pipelineId,
      pipelineName: pipelineName,
      paths: paths,
      targetFormat: targetFormat,
      outputDir: outputDir,
      languages: languages,
      outputFormat: outputFormat,
      requestId: requestId,
      returnText: returnText,
    );
  }

  /// Разбирает JSON-строку события `onIntent`/`takePending`.
  factory ExternalIntent.fromJsonString(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw const FormatException('Ожидался JSON-объект внешнего Intent.');
    }
    final map = <String, Object?>{};
    for (final entry in decoded.entries) {
      final key = entry.key;
      if (key is! String) {
        throw const FormatException(
          'Ключи JSON внешнего Intent должны быть строками.',
        );
      }
      map[key] = entry.value;
    }
    return ExternalIntent.fromJson(map);
  }

  /// JSON-объект для канала (опускает `null`-поля, пустой `languages` и
  /// `return_text: false`).
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'type': type.wireName,
      if (pipelineId != null) 'pipeline_id': pipelineId,
      if (pipelineName != null) 'pipeline_name': pipelineName,
      'paths': List<String>.unmodifiable(paths),
      if (targetFormat != null) 'target_format': targetFormat,
      if (outputDir != null) 'output_dir': outputDir,
      if (languages.isNotEmpty)
        'languages': List<String>.unmodifiable(languages),
      if (outputFormat != null) 'output_format': outputFormat,
      if (requestId != null) 'request_id': requestId,
      if (returnText) 'return_text': true,
    };
  }

  /// Сериализация в JSON-строку (формат события MethodChannel).
  String toJsonString() => jsonEncode(toJson());

  static String? _readOptionalString(Object? value, String field) {
    if (value == null) return null;
    if (value is! String) {
      throw FormatException('Поле $field должно быть строкой.');
    }
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static final RegExp _requestIdPattern = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

  static String? _readRequestId(Object? value) {
    if (value == null) return null;
    if (value is! String) {
      throw const FormatException('Поле request_id должно быть строкой.');
    }
    final trimmed = value.trim();
    if (trimmed.isEmpty) return null;
    if (!_requestIdPattern.hasMatch(trimmed)) {
      throw const FormatException('Некорректный идентификатор запроса.');
    }
    return trimmed;
  }

  static bool _readReturnText(Object? value) {
    if (value == null) return false;
    if (value is! bool) {
      throw const FormatException(
        'Поле return_text должно быть логическим значением.',
      );
    }
    return value;
  }

  static List<String> _readStringList(
    Object? value,
    String field, {
    bool required = false,
  }) {
    if (value == null) {
      if (required) {
        throw FormatException(
          'Поле $field обязательно и должно быть непустым массивом строк.',
        );
      }
      return const <String>[];
    }
    if (value is! List) {
      throw FormatException('Поле $field должно быть массивом строк.');
    }
    final result = <String>[];
    for (final item in value) {
      if (item is! String) {
        throw FormatException('Поле $field должно содержать только строки.');
      }
      final trimmed = item.trim();
      if (trimmed.isNotEmpty) result.add(trimmed);
    }
    if (required && result.isEmpty) {
      throw FormatException(
        'Поле $field должно содержать хотя бы один непустой путь.',
      );
    }
    return List<String>.unmodifiable(result);
  }
}

/// Ответ `ping` нативного канала внешних Intent Android.
class ExternalIntentPing {
  const ExternalIntentPing({
    required this.available,
    required this.platform,
    this.pendingCount = 0,
  });

  final bool available;
  final String platform;

  /// Количество Intent, ожидающих в нативной очереди до `takePending`.
  final int pendingCount;
}

/// Ошибка нативного канала внешних Intent Android.
class AndroidExternalIntentsException implements Exception {
  const AndroidExternalIntentsException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'AndroidExternalIntentsException($code): $message';
}

/// Обёртка MethodChannel `com.thodstein.omniforge/external` (Android).
///
/// Принимает разобранные внешние Intent Actions (`RUN_PIPELINE`, `CONVERT`,
/// `OCR`) из `MainActivity`:
///  - нативный слой шлёт `onIntent` (JSON-строка), когда Dart готов
///    (`takePending`/`ping` уже вызывались), иначе копит события в очереди;
///  - [events] — широковещательный поток [ExternalIntent]; события, пришедшие
///    до подписки, буферизуются и доставляются первому слушателю; при первой
///    подписке запрашивается нативная очередь (`takePending`);
///  - [takePending] — явно забирает локальный буфер и нативную очередь;
///  - [ping] — проверка канала и числа ожидающих событий;
///  - [completeExternalAction] — возвращает результат внешнего действия,
///    запущенного через `startActivityForResult` (трамплин
///    `ExternalActionActivity` собирает result Intent);
///  - [dispose] — снимает обработчик канала и закрывает поток.
///
/// На не-Android все методы безопасны: [events] — пустой поток,
/// [takePending] — пустой список, канал не вызывается.
class AndroidExternalIntents {
  AndroidExternalIntents({MethodChannel? channel, bool? isAndroidOverride})
    : _channel = channel ?? const MethodChannel(channelName),
      _isAndroid = isAndroidOverride ?? Platform.isAndroid {
    if (_isAndroid) {
      _channel.setMethodCallHandler(_handlePlatformCall);
    }
  }

  static const String channelName = 'com.thodstein.omniforge/external';

  final MethodChannel _channel;
  final bool _isAndroid;

  late final StreamController<ExternalIntent> _eventController =
      StreamController<ExternalIntent>.broadcast(onListen: _handleFirstListen);
  final List<ExternalIntent> _pendingLocal = <ExternalIntent>[];
  bool _pendingFetched = false;
  bool _disposed = false;

  bool get isSupported => _isAndroid;

  /// Поток разобранных внешних Intent.
  Stream<ExternalIntent> get events {
    if (!_isAndroid || _disposed) {
      return const Stream<ExternalIntent>.empty();
    }
    return _eventController.stream;
  }

  /// Освобождает обработчик канала и закрывает поток [events].
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    if (_isAndroid) {
      _channel.setMethodCallHandler(null);
    }
    _pendingLocal.clear();
    if (!_eventController.isClosed) {
      await _eventController.close();
    }
  }

  /// Проверяет нативный канал; на не-Android возвращает `available: false`.
  Future<ExternalIntentPing> ping() async {
    if (!_isAndroid) {
      return ExternalIntentPing(
        available: false,
        platform: Platform.operatingSystem,
      );
    }
    try {
      final raw = await _channel.invokeMethod<Object?>('ping');
      if (raw is Map) {
        final platform = raw['platform'];
        final pendingCount = raw['pendingCount'];
        return ExternalIntentPing(
          available: raw['available'] == true,
          platform: platform is String && platform.isNotEmpty
              ? platform
              : 'android',
          pendingCount: pendingCount is int && pendingCount > 0
              ? pendingCount
              : 0,
        );
      }
      return const ExternalIntentPing(available: false, platform: 'android');
    } on MissingPluginException {
      return const ExternalIntentPing(available: false, platform: 'android');
    } on PlatformException catch (error) {
      throw _wrapPlatformException(
        error,
        'Не удалось проверить канал внешних Intent Android.',
      );
    }
  }

  /// Забирает локально буферизованные и нативные ожидающие Intent.
  ///
  /// Сначала запрашивается нативная очередь; локальный буфер очищается только
  /// после успешного ответа, поэтому при ошибке канала (`PlatformException`)
  /// ранее полученные события не теряются. События, пришедшие во время ожидания
  /// без активного слушателя, попадают в локальный буфер и возвращаются один раз.
  ///
  /// Невалидные элементы ответа `takePending` игнорируются с предупреждением
  /// в лог. При ошибке канала (`PlatformException`) бросает
  /// [AndroidExternalIntentsException]; отсутствие канала
  /// (`MissingPluginException`) даёт пустой список.
  Future<List<ExternalIntent>> takePending() async {
    if (!_isAndroid) return const <ExternalIntent>[];
    if (_disposed) return const <ExternalIntent>[];
    final native = await _fetchNativePending();
    if (_disposed) {
      _pendingLocal.clear();
      return const <ExternalIntent>[];
    }
    final local = List<ExternalIntent>.of(_pendingLocal);
    _pendingLocal.clear();
    return <ExternalIntent>[...local, ...native];
  }

  /// Возвращает результат внешнего действия, запущенного за ActivityResult.
  ///
  /// [requestId] должен быть непустым; [text] — полный текст результата,
  /// [metaJson] — содержимое sidecar `.omniforge.json`, [outputPath] — путь
  /// к основному выходному файлу (нативный слой копирует его в
  /// `cache/result_inbox/<requestId>/` и выдаёт через FileProvider), [error]
  /// — текст ошибки при `ok: false`. Возвращает `true`, если нативный слой
  /// нашёл ожидающий запрос и принял результат; на не-Android, после
  /// [dispose] или без плагина — `false` без обращения к каналу. Ошибки
  /// канала (`PlatformException`) оборачиваются в
  /// [AndroidExternalIntentsException].
  Future<bool> completeExternalAction({
    required String requestId,
    required bool ok,
    String? text,
    String? metaJson,
    String? outputPath,
    String? error,
  }) async {
    final id = requestId.trim();
    if (id.isEmpty) {
      throw ArgumentError.value(
        requestId,
        'requestId',
        'Идентификатор внешнего запроса не может быть пустым.',
      );
    }
    if (!_isAndroid || _disposed) return false;
    final arguments = <String, Object?>{'requestId': id, 'ok': ok};
    if (text != null) arguments['text'] = text;
    if (metaJson != null) arguments['metaJson'] = metaJson;
    if (outputPath != null) arguments['outputPath'] = outputPath;
    if (error != null) arguments['error'] = error;
    try {
      final delivered = await _channel.invokeMethod<Object?>(
        'completeExternalAction',
        arguments,
      );
      return delivered == true;
    } on MissingPluginException {
      AppLogger.warn(
        'external',
        'Нативный канал внешних Intent Android недоступен для возврата результата.',
      );
      return false;
    } on PlatformException catch (error) {
      throw _wrapPlatformException(
        error,
        'Не удалось вернуть результат внешнего действия Android.',
      );
    }
  }

  Future<Object?> _handlePlatformCall(MethodCall call) async {
    if (call.method != 'onIntent' || _disposed) {
      return null;
    }
    final intent = _parseIntent(call.arguments);
    if (intent != null) {
      _emit(intent);
    }
    return null;
  }

  void _handleFirstListen() {
    scheduleMicrotask(_flushPendingLocal);
    if (!_pendingFetched) {
      _pendingFetched = true;
      unawaited(_fetchPendingFromNative());
    }
  }

  void _flushPendingLocal() {
    if (_disposed || _eventController.isClosed || _pendingLocal.isEmpty) {
      return;
    }
    final pending = List<ExternalIntent>.of(_pendingLocal);
    _pendingLocal.clear();
    for (final intent in pending) {
      _eventController.add(intent);
    }
  }

  Future<void> _fetchPendingFromNative() async {
    try {
      final pending = await _fetchNativePending();
      for (final intent in pending) {
        _emit(intent);
      }
    } on AndroidExternalIntentsException catch (error) {
      AppLogger.warn(
        'external',
        'Не удалось забрать ожидающие внешние Intent: ${error.message}',
      );
    } on Object catch (error) {
      AppLogger.warn(
        'external',
        'Не удалось забрать ожидающие внешние Intent: ${error.runtimeType}',
      );
    }
  }

  Future<List<ExternalIntent>> _fetchNativePending() async {
    if (!_isAndroid || _disposed) return const <ExternalIntent>[];
    try {
      final raw = await _channel.invokeMethod<Object?>('takePending');
      if (raw is! List) return const <ExternalIntent>[];
      final result = <ExternalIntent>[];
      for (final item in raw) {
        final intent = _parseIntent(item);
        if (intent != null) result.add(intent);
      }
      return result;
    } on MissingPluginException {
      AppLogger.warn(
        'external',
        'Нативный канал внешних Intent Android недоступен.',
      );
      return const <ExternalIntent>[];
    } on PlatformException catch (error) {
      throw _wrapPlatformException(
        error,
        'Не удалось получить очередь внешних Intent Android.',
      );
    }
  }

  void _emit(ExternalIntent intent) {
    if (_disposed) return;
    if (!_eventController.isClosed && _eventController.hasListener) {
      _eventController.add(intent);
    } else {
      _pendingLocal.add(intent);
    }
  }

  ExternalIntent? _parseIntent(Object? raw) {
    if (raw is! String || raw.trim().isEmpty) {
      AppLogger.warn(
        'external',
        'Внешний Intent без JSON-строки проигнорирован.',
      );
      return null;
    }
    try {
      return ExternalIntent.fromJsonString(raw);
    } on FormatException catch (error) {
      AppLogger.warn(
        'external',
        'Некорректный внешний Intent проигнорирован: ${error.message}',
      );
      return null;
    } on TypeError catch (error) {
      AppLogger.warn(
        'external',
        'Некорректный внешний Intent проигнорирован: $error',
      );
      return null;
    }
  }

  static AndroidExternalIntentsException _wrapPlatformException(
    PlatformException error,
    String fallbackMessage,
  ) {
    final message = (error.message ?? '').trim();
    return AndroidExternalIntentsException(
      error.code,
      message.isEmpty ? fallbackMessage : message,
    );
  }
}
