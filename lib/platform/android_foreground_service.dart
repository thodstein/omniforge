import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';

import '../core/logging/app_logger.dart';

/// Ответ `ping` нативного канала фонового сервиса Android.
class AndroidForegroundPing {
  const AndroidForegroundPing({
    required this.available,
    required this.platform,
    this.openScannerPending = false,
  });

  final bool available;
  final String platform;

  /// На устройстве ожидает доставки событие открытия сканера из плитки.
  final bool openScannerPending;
}

/// Ошибка нативного фонового сервиса Android (обёртка над `PlatformException`).
class AndroidForegroundException implements Exception {
  const AndroidForegroundException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'AndroidForegroundException($code): $message';
}

/// Обёртка MethodChannel `com.thodstein.omniforge/foreground` (Android).
///
/// Управляет Foreground Service длительных задач (неотклоняемое уведомление с
/// прогрессом) и принимает события плитки быстрых настроек «Сканер OCR»:
///  - [isSupported] — `true` только на Android;
///  - [ping] — сведения о канале и ожидающем событии сканера;
///  - [start] / [update] / [stop] — запуск, обновление и остановка сервиса
///    (на других платформах — безопасный no-op без вызова канала);
///  - [events] — поток событий `'openScanner'`;
///  - [dispose] — снимает обработчик канала и закрывает поток.
///
/// Событие `onOpenScanner`, пришедшее до подписки на [events] (включая
/// холодный запуск из плитки), буферизуется и доставляется первому
/// слушателю; кроме того, при первой подписке запрашивается флаг ожидающего
/// события в нативном слое (`takeOpenScanner`).
class AndroidForegroundService {
  AndroidForegroundService({MethodChannel? channel, bool? isAndroidOverride})
    : _channel = channel ?? const MethodChannel(channelName),
      _isAndroid = isAndroidOverride ?? Platform.isAndroid {
    if (_isAndroid) {
      _channel.setMethodCallHandler(_handlePlatformCall);
    }
  }

  static const String channelName = 'com.thodstein.omniforge/foreground';

  final MethodChannel _channel;
  final bool _isAndroid;

  late final StreamController<String> _eventController =
      StreamController<String>.broadcast(onListen: _handleFirstListen);

  bool _pendingOpenScanner = false;
  bool _pendingFetched = false;
  bool _disposed = false;

  bool get isSupported => _isAndroid;

  /// События нативного слоя: `'openScanner'` при выборе плитки «Сканер OCR».
  Stream<String> get events {
    if (!_isAndroid || _disposed) {
      return const Stream<String>.empty();
    }
    return _eventController.stream;
  }

  /// Освобождает обработчик канала и закрывает поток [events] (идемпотентно).
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    if (_isAndroid) {
      _channel.setMethodCallHandler(null);
    }
    if (!_eventController.isClosed) {
      await _eventController.close();
    }
  }

  Future<Object?> _handlePlatformCall(MethodCall call) async {
    if (call.method != 'onOpenScanner' ||
        _disposed ||
        _eventController.isClosed) {
      return null;
    }
    _emitOpenScanner();
    return null;
  }

  void _handleFirstListen() {
    if (_disposed) return;
    scheduleMicrotask(_flushPendingOpenScanner);
    if (!_pendingFetched) {
      _pendingFetched = true;
      unawaited(_takePendingOpenScanner());
    }
  }

  void _emitOpenScanner() {
    if (_disposed || _eventController.isClosed) {
      return;
    }
    if (_eventController.hasListener) {
      _eventController.add('openScanner');
    } else {
      _pendingOpenScanner = true;
    }
  }

  void _flushPendingOpenScanner() {
    if (_disposed || !_pendingOpenScanner || _eventController.isClosed) {
      return;
    }
    _pendingOpenScanner = false;
    _eventController.add('openScanner');
  }

  Future<void> _takePendingOpenScanner() async {
    try {
      final hadPending = await _channel.invokeMethod<bool>('takeOpenScanner');
      if (!_disposed && hadPending == true) {
        _emitOpenScanner();
      }
    } on MissingPluginException {
      AppLogger.warn(
        'foreground',
        'Нативный канал фонового сервиса Android недоступен.',
      );
    } on PlatformException catch (error) {
      AppLogger.warn(
        'foreground',
        'Не удалось получить ожидающее событие сканера: ${error.code}',
      );
    } on Object catch (error) {
      AppLogger.warn(
        'foreground',
        'Не удалось получить ожидающее событие сканера: ${error.runtimeType}',
      );
    }
  }

  /// Проверка регистрации нативного канала.
  Future<AndroidForegroundPing> ping() async {
    if (!_isAndroid) {
      return AndroidForegroundPing(
        available: false,
        platform: Platform.operatingSystem,
      );
    }
    try {
      final raw = await _channel.invokeMethod<Object?>('ping');
      if (raw is Map) {
        final platform = raw['platform'];
        return AndroidForegroundPing(
          available: raw['available'] == true,
          platform: platform is String && platform.isNotEmpty
              ? platform
              : 'android',
          openScannerPending: raw['openScannerPending'] == true,
        );
      }
      return const AndroidForegroundPing(available: false, platform: 'android');
    } on MissingPluginException {
      return const AndroidForegroundPing(available: false, platform: 'android');
    } on PlatformException catch (error) {
      throw _fromPlatformException(
        error,
        'Не удалось проверить нативный фоновый сервис Android.',
      );
    }
  }

  /// `true`, только если канал зарегистрирован и ответил `available: true`.
  Future<bool> pingAvailable() async {
    if (!_isAndroid) {
      return false;
    }
    try {
      return (await ping()).available;
    } on AndroidForegroundException {
      return false;
    }
  }

  /// Запускает Foreground Service с уведомлением о задаче.
  ///
  /// [progress] — 0..100 (зажимается и нативной стороной); вне диапазона
  /// бросает [ArgumentError]. На других платформах — no-op.
  Future<void> start({String? title, String? text, int? progress}) {
    return _invokeLifecycle(
      'start',
      title: title,
      text: text,
      progress: progress,
    );
  }

  /// Обновляет уведомление уже выполняющейся задачи (или запускает сервис).
  Future<void> update({String? title, String? text, int? progress}) {
    return _invokeLifecycle(
      'update',
      title: title,
      text: text,
      progress: progress,
    );
  }

  /// Останавливает сервис и убирает уведомление. На других платформах — no-op.
  Future<void> stop() async {
    if (!_isAndroid) {
      return;
    }
    await _invokeLifecycle('stop');
  }

  Future<void> _invokeLifecycle(
    String method, {
    String? title,
    String? text,
    int? progress,
  }) async {
    if (!_isAndroid) {
      return;
    }
    if (progress != null && (progress < 0 || progress > 100)) {
      throw ArgumentError.value(
        progress,
        'progress',
        'Прогресс должен быть в диапазоне 0..100.',
      );
    }
    final arguments = <String, Object?>{};
    if (title != null) {
      arguments['title'] = title;
    }
    if (text != null) {
      arguments['text'] = text;
    }
    if (progress != null) {
      arguments['progress'] = progress;
    }
    try {
      final raw = method == 'stop'
          ? await _channel.invokeMethod<Object?>(method)
          : await _channel.invokeMethod<Object?>(method, arguments);
      if (raw == false) {
        throw const AndroidForegroundException(
          'ENGINE_ERROR',
          'Фоновый сервис Android отклонил запрос.',
        );
      }
    } on MissingPluginException {
      throw const AndroidForegroundException(
        'UNAVAILABLE',
        'Нативный модуль фонового сервиса Android недоступен.',
      );
    } on PlatformException catch (error) {
      throw _fromPlatformException(
        error,
        'Не удалось выполнить операцию фонового сервиса Android.',
      );
    }
  }

  static AndroidForegroundException _fromPlatformException(
    PlatformException error,
    String fallbackMessage,
  ) {
    final message = (error.message ?? '').trim();
    return AndroidForegroundException(
      error.code,
      message.isEmpty ? fallbackMessage : message,
    );
  }
}
