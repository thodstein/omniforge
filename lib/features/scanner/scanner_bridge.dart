import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

/// Цветовые профили сканера (Модуль 3 ТЗ).
enum ScanFilter { original, magic, bw }

extension ScanFilterInfo on ScanFilter {
  String get wireName => name;

  String get labelKey {
    switch (this) {
      case ScanFilter.original:
        return 'scanner.filter.original';
      case ScanFilter.magic:
        return 'scanner.filter.magic';
      case ScanFilter.bw:
        return 'scanner.filter.bw';
    }
  }
}

/// Настройки сканера, передаваемые в нативный слой Android.
class ScanSettings {
  const ScanSettings({
    this.filter = ScanFilter.original,
    this.bookMode = false,
    this.autoCapture = true,
  });

  final ScanFilter filter;
  final bool bookMode;
  final bool autoCapture;

  ScanSettings copyWith({
    ScanFilter? filter,
    bool? bookMode,
    bool? autoCapture,
  }) {
    return ScanSettings(
      filter: filter ?? this.filter,
      bookMode: bookMode ?? this.bookMode,
      autoCapture: autoCapture ?? this.autoCapture,
    );
  }

  Map<String, Object?> toMap() => <String, Object?>{
    'filter': filter.wireName,
    'bookMode': bookMode,
    'autoCapture': autoCapture,
  };
}

/// Ошибка нативного модуля сканера с понятным русским сообщением.
class ScannerException implements Exception {
  const ScannerException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Мост к нативному сканеру документов Android (CameraX + коррекция перспективы).
///
/// Каналы:
///  - `com.thodstein.omniforge/scanner` — команды;
///  - `com.thodstein.omniforge/scanner_events` — события (границы, автоснимки, ошибки).
class ScannerBridge {
  ScannerBridge({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
    bool? isAndroidOverride,
  }) : _methodChannel =
           methodChannel ??
           const MethodChannel('com.thodstein.omniforge/scanner'),
       _eventChannel =
           eventChannel ??
           const EventChannel('com.thodstein.omniforge/scanner_events'),
       _isAndroid = isAndroidOverride ?? Platform.isAndroid;

  static const String methodChannelName = 'com.thodstein.omniforge/scanner';
  static const String eventChannelName =
      'com.thodstein.omniforge/scanner_events';
  static const String viewType = 'omniforge/scanner_view';

  final MethodChannel _methodChannel;
  final EventChannel _eventChannel;
  final bool _isAndroid;

  /// Поток событий нативного слоя.
  Stream<Map<String, Object?>> get events =>
      _eventChannel.receiveBroadcastStream().map(_normalizeEvent);

  static Map<String, Object?> _normalizeEvent(Object? event) {
    if (event is Map) {
      return event.map((key, value) => MapEntry('$key', value));
    }
    return const <String, Object?>{};
  }

  Future<T> _call<T>(String method, [Map<String, Object?>? arguments]) async {
    try {
      final result = await _methodChannel.invokeMethod<T>(method, arguments);
      if (result == null) {
        throw ScannerException('Нативный модуль сканера вернул пустой ответ.');
      }
      return result;
    } on PlatformException catch (error) {
      throw ScannerException(error.message ?? 'Ошибка сканера (${error.code})');
    } on MissingPluginException {
      throw const ScannerException(
        'Нативный модуль сканера доступен только в сборке для Android.',
      );
    }
  }

  Future<void> _callVoid(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    try {
      await _methodChannel.invokeMethod<void>(method, arguments);
    } on PlatformException catch (error) {
      throw ScannerException(error.message ?? 'Ошибка сканера (${error.code})');
    } on MissingPluginException {
      throw const ScannerException(
        'Нативный модуль сканера доступен только в сборке для Android.',
      );
    }
  }

  Future<bool> isSupported() async {
    if (!_isAndroid) return false;
    try {
      return await _call<bool>('isSupported');
    } on ScannerException {
      return false;
    }
  }

  Future<bool> hasPermission() async {
    if (!_isAndroid) return false;
    try {
      return await _call<bool>('hasPermission');
    } on ScannerException {
      return false;
    }
  }

  Future<bool> requestPermission() => _call<bool>('requestPermission');

  Future<void> start(ScanSettings settings) =>
      _callVoid('start', settings.toMap());

  Future<void> updateSettings(ScanSettings settings) =>
      _callVoid('updateSettings', settings.toMap());

  Future<void> stop() async {
    if (!_isAndroid) return;
    try {
      await _methodChannel.invokeMethod<bool>('stop');
    } on PlatformException {
      // Остановка камеры при закрытии экрана не должна выбрасывать ошибку в UI.
    } on MissingPluginException {
      // Нативный канал отсутствует (тестовое окружение) — останавливать нечего.
    }
  }

  Future<List<String>> capture() async {
    final raw = await _call<List<Object?>>('capture');
    return raw.map((item) => '$item').where((item) => item.isNotEmpty).toList();
  }

  Future<String> exportPdf(List<String> paths) async {
    if (paths.isEmpty) {
      throw const ScannerException('Нет отсканированных страниц для PDF.');
    }
    return _call<String>('exportPdf', <String, Object?>{
      'paths': List<String>.of(paths),
    });
  }

  Future<void> openAppSettings() => _callVoid('openAppSettings');
}
