import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';

/// Обработчик запросов Dart-стороны ContentProvider.
///
/// Получает разобранные аргументы нативного `ProviderBridge.query`:
/// `{path: 'health'|'jobs'|'job'|'presets'|'search', id?: String, q?: String}`
/// и возвращает JSON-строку-конверт `{"rows":[...]}` (см.
/// `ProviderCursorMapper.kt`). Исключение в обработчике (включая нарушение
/// возвращаемого типа) превращается в `PlatformException` (`HANDLER_ERROR`,
/// либо исходный код `PlatformException`); нативный слой в этом случае отдаёт
/// fallback (`health = not_ready`, остальные пути — пустой курсор).
typedef ContentProviderQueryHandler = FutureOr<String> Function(
  Map<String, Object?> query,
);

/// Ошибка моста ContentProvider (обёртка над `PlatformException` для `ping`
/// и служебных проверок).
class AndroidContentProviderException implements Exception {
  const AndroidContentProviderException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'AndroidContentProviderException($code): $message';
}

/// Dart-обёртка MethodChannel `com.thodstein.omniforge/provider` (Android).
///
/// Нативный `OmniForgeContentProvider` (`ProviderBridge.query`) вызывает
/// `query(args)` на главном потоке и ждёт JSON-строку до 2500 мс. Мост
/// регистрирует обработчик `query` через [start] и снимает его через [stop];
/// на не-Android оба метода — no-op без обращения к каналу.
///
/// Контракт ответа для `query`:
///  - `health` → `{"rows":[{"status":"ok","version":"1.2.3"}]}`;
///  - `jobs`/`job` → `{"rows":[{"_id":..., "kind":..., "status":...,
///    "progress":..., "stage":..., "error":..., "created_at":...,
///    "finished_at":..., "outputs_json":...}]}`;
///  - `presets` → `{"rows":[{"_id":...,"name":...,"description":...,
///    "is_favorite":...,"graph_json":...}]}`;
///  - `search` → `{"rows":[{"_id":...,"path":...,"title":...,"snippet":...,
///    "rank":...}]}`.
///
/// Неизвестный метод канала → `MissingPluginException` (пустой ответ);
/// не-объектные аргументы → `BAD_ARGS`; ошибка обработчика → `HANDLER_ERROR`
/// (или исходный `PlatformException`). До [start] и после [stop] обработчик
/// канала снят, поэтому нативный запрос не получает ответа и провайдер отдаёт
/// fallback (`health = not_ready`, остальные пути — пустой курсор). Защитная
/// проверка внутри обработчика при отсутствии [start] даёт `NOT_READY`.
class AndroidContentProviderBridge {
  AndroidContentProviderBridge({
    MethodChannel? channel,
    bool? isAndroidOverride,
  }) : _channel = channel ?? const MethodChannel(channelName),
       _isAndroid = isAndroidOverride ?? Platform.isAndroid;

  static const String channelName = 'com.thodstein.omniforge/provider';

  final MethodChannel _channel;
  final bool _isAndroid;

  ContentProviderQueryHandler? _handler;

  bool get isSupported => _isAndroid;

  /// `true`, если обработчик зарегистрирован ([start] вызван и не было [stop]).
  bool get isRunning => _handler != null;

  /// Регистрирует обработчик запросов `query` (идемпотентно заменяет прежний).
  ///
  /// На не-Android — no-op: канал не затрагивается, [isRunning] остаётся
  /// `false`.
  Future<void> start(ContentProviderQueryHandler handler) async {
    if (!_isAndroid) return;
    _handler = handler;
    _channel.setMethodCallHandler(_handlePlatformCall);
  }

  /// Снимает обработчик запросов; повторный вызов безопасен.
  Future<void> stop() async {
    if (!_isAndroid) return;
    _handler = null;
    _channel.setMethodCallHandler(null);
  }

  Future<Object?> _handlePlatformCall(MethodCall call) async {
    if (call.method != 'query') {
      throw MissingPluginException(
        'Метод ${call.method} не поддерживается мостом ContentProvider.',
      );
    }
    final handler = _handler;
    if (handler == null) {
      throw PlatformException(
        code: 'NOT_READY',
        message: 'Обработчик ContentProvider не запущен.',
      );
    }
    final args = _normalizeArguments(call.arguments);
    if (args == null) {
      throw PlatformException(
        code: 'BAD_ARGS',
        message: 'Аргументы запроса ContentProvider должны быть объектом.',
      );
    }
    try {
      return await handler(args);
    } on PlatformException {
      rethrow;
    } catch (error) {
      throw PlatformException(
        code: 'HANDLER_ERROR',
        message: 'Ошибка обработчика ContentProvider: $error',
      );
    }
  }

  static Map<String, Object?>? _normalizeArguments(Object? raw) {
    if (raw == null) return <String, Object?>{};
    if (raw is! Map) return null;
    final args = <String, Object?>{};
    for (final entry in raw.entries) {
      final key = entry.key;
      if (key is String && key.isNotEmpty) {
        args[key] = entry.value;
      }
    }
    return args;
  }
}
