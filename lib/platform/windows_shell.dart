import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';

/// Пункт каскадного меню «OmniForge» в контекстном меню Проводника Windows.
///
/// [id] попадает в путь реестра и командную строку Проводника, поэтому
/// допускаются только `A-Z`, `a-z`, `0-9`, `_`, `.`, `-` (1..64 символа).
/// [title] обрезается по краям, не должен быть пустым, содержать управляющие
/// символы и превышать 200 символов.
class PipelineMenuItem {
  PipelineMenuItem({required String id, required String title})
    : id = _validateId(id),
      title = _validateTitle(title);

  static final RegExp _idPattern = RegExp(r'^[A-Za-z0-9_.-]{1,64}$');
  static const int maxTitleLength = 200;

  final String id;
  final String title;

  static String _validateId(String value) {
    if (!_idPattern.hasMatch(value)) {
      throw ArgumentError.value(
        value,
        'id',
        'Идентификатор пайплайна допустим только из символов A-Z, a-z, 0-9, _, ., - (1..64).',
      );
    }
    return value;
  }

  static String _validateTitle(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(
        value,
        'title',
        'Название пункта меню не должно быть пустым.',
      );
    }
    for (final rune in trimmed.runes) {
      if (rune < 0x20 || rune == 0x7F) {
        throw ArgumentError.value(
          value,
          'title',
          'Название пункта меню не должно содержать управляющие символы.',
        );
      }
    }
    if (trimmed.length > maxTitleLength) {
      throw ArgumentError.value(
        value,
        'title',
        'Название пункта меню не должно превышать $maxTitleLength символов.',
      );
    }
    return trimmed;
  }

  Map<String, Object?> toMap() => <String, Object?>{'id': id, 'title': title};

  @override
  bool operator ==(Object other) {
    return other is PipelineMenuItem && other.id == id && other.title == title;
  }

  @override
  int get hashCode => Object.hash(id, title);

  @override
  String toString() => 'PipelineMenuItem($id: $title)';
}

/// Ответ `ping` нативного канала системной интеграции Windows.
class WindowsShellPing {
  const WindowsShellPing({required this.available, required this.platform});

  final bool available;
  final String platform;
}

/// Разобранный ответ нативных методов регистрации/удаления контекстного меню.
class WindowsShellResult {
  const WindowsShellResult({
    required this.ok,
    this.count,
    this.error,
    this.message,
  });

  final bool ok;

  /// Число записанных пунктов меню (для `registerContextMenu`).
  final int? count;

  /// Код ошибки Win32 (`GetLastError`/`LSTATUS`) при `ok == false`.
  final int? error;

  /// Понятное русское описание ошибки от нативного слоя.
  final String? message;

  /// Возвращает `null`, если ответ не является картой.
  static WindowsShellResult? tryParse(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    return WindowsShellResult(
      ok: raw['ok'] == true,
      count: _readInt(raw['count']),
      error: _readInt(raw['error']),
      message: _readMessage(raw['message']),
    );
  }

  @override
  String toString() =>
      'WindowsShellResult(ok: $ok, count: $count, error: $error, message: $message)';
}

/// Результат `setTrayEnabled`: конфликт/сбой значка не является исключением,
/// вызывающая сторона проверяет [ok] и [enabled].
class TrayResult {
  const TrayResult({
    required this.ok,
    required this.enabled,
    this.error,
    this.message,
  });

  final bool ok;
  final bool enabled;
  final int? error;
  final String? message;

  @override
  String toString() =>
      'TrayResult(ok: $ok, enabled: $enabled, error: $error, message: $message)';
}

/// Ошибка нативного слоя системной интеграции Windows (обёртка над
/// `PlatformException` и ответами `{ok: false}`).
class WindowsShellException implements Exception {
  const WindowsShellException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'WindowsShellException($code): $message';
}

/// Обёртка MethodChannel `com.thodstein.omniforge/windows_shell` (Windows).
///
/// Возможности:
///  - контекстное меню Проводника (`HKCU\Software\Classes\*\shell\OmniForge`) с
///    каскадным подменю до 5 пайплайнов;
///  - значок в системном трее с меню «Показать OmniForge» / «Выход» и
///    сворачиванием окна в трей при закрытии (пока трей включён);
///  - события трея `onTrayEvent` → [trayEvents] (`{event: 'show' | 'exit'}`).
///  - аргументы второго запуска `onStartupArgs` → [startupArgsEvents]
///    (single-instance mutex в Windows runner пересылает командную строку
///    уже запущенному экземпляру).
///
/// На других платформах методы не обращаются к каналу:
///  * [ping] возвращает `available: false`, [pingAvailable] — `false`;
///  * [registerContextMenu] и [setTrayEnabled] бросают
///    [WindowsShellException] с кодом `UNSUPPORTED`;
///  * [clearContextMenu] ничего не делает и возвращает `ok: true`;
///  * [trayEvents] — пустой поток;
///  * [startupArgsEvents] — пустой поток.
class WindowsShell {
  WindowsShell({MethodChannel? channel, this.isWindowsOverride})
    : _channel = channel ?? const MethodChannel(channelName) {
    if (isSupported) {
      _channel.setMethodCallHandler(_handlePlatformCall);
    }
  }

  static const String channelName = 'com.thodstein.omniforge/windows_shell';
  static const int maxContextMenuItems = 5;
  static const String defaultTrayTooltip = 'OmniForge';

  final MethodChannel _channel;

  /// Переопределение платформы для тестов (`null` — `Platform.isWindows`).
  final bool? isWindowsOverride;

  final StreamController<Map<String, Object?>> _trayEventController =
      StreamController<Map<String, Object?>>.broadcast();
  final StreamController<List<String>> _startupArgsController =
      StreamController<List<String>>.broadcast();

  bool get isSupported => isWindowsOverride ?? Platform.isWindows;

  /// События трея: `{event: 'show'}` или `{event: 'exit'}`.
  Stream<Map<String, Object?>> get trayEvents {
    if (!isSupported) {
      return const Stream<Map<String, Object?>>.empty();
    }
    return _trayEventController.stream;
  }

  /// Аргументы командной строки от повторного запуска приложения.
  Stream<List<String>> get startupArgsEvents {
    if (!isSupported) {
      return const Stream<List<String>>.empty();
    }
    return _startupArgsController.stream;
  }

  /// Освобождает обработчик канала и закрывает потоки событий.
  Future<void> dispose() async {
    if (isSupported) {
      _channel.setMethodCallHandler(null);
    }
    if (!_trayEventController.isClosed) {
      await _trayEventController.close();
    }
    if (!_startupArgsController.isClosed) {
      await _startupArgsController.close();
    }
  }

  Future<Object?> _handlePlatformCall(MethodCall call) async {
    if (call.method == 'onTrayEvent') {
      if (_trayEventController.isClosed) return null;
      final arguments = call.arguments;
      if (arguments is! Map) return null;
      final event = arguments['event'];
      if (event == 'show' || event == 'exit') {
        _trayEventController.add(<String, Object?>{'event': event});
      }
      return null;
    }
    if (call.method == 'onStartupArgs') {
      if (_startupArgsController.isClosed) return null;
      final arguments = call.arguments;
      if (arguments is! List) return null;
      final args = <String>[];
      for (final item in arguments) {
        if (item is String && item.trim().isNotEmpty) args.add(item);
        if (args.length >= 64) break;
      }
      if (args.isNotEmpty) {
        _startupArgsController.add(List<String>.unmodifiable(args));
      }
      return null;
    }
    return null;
  }

  /// Проверка регистрации нативного канала.
  Future<WindowsShellPing> ping() async {
    if (!isSupported) {
      return WindowsShellPing(
        available: false,
        platform: Platform.operatingSystem,
      );
    }
    try {
      final raw = await _channel.invokeMethod<Object?>('ping');
      if (raw is Map) {
        final platform = raw['platform'];
        return WindowsShellPing(
          available: raw['available'] == true,
          platform: platform is String && platform.isNotEmpty
              ? platform
              : 'windows',
        );
      }
      return const WindowsShellPing(available: false, platform: 'windows');
    } on MissingPluginException {
      return const WindowsShellPing(available: false, platform: 'windows');
    } on PlatformException catch (error) {
      throw _fromPlatformException(
        error,
        'Не удалось проверить нативный модуль системной интеграции Windows.',
      );
    }
  }

  /// `true`, только если канал зарегистрирован и ответил `available: true`.
  Future<bool> pingAvailable() async {
    if (!isSupported) {
      return false;
    }
    try {
      return (await ping()).available;
    } on WindowsShellException {
      return false;
    }
  }

  /// Записывает каскадное меню «OmniForge» с пунктами [pipelines] (0..5).
  ///
  /// Пустой список снимает регистрацию. Бросает [ArgumentError] при
  /// превышении лимита/дубликатах id, [WindowsShellException] при `{ok:false}`,
  /// `PlatformException` или отсутствии нативного модуля.
  Future<bool> registerContextMenu(List<PipelineMenuItem> pipelines) async {
    if (!isSupported) {
      throw const WindowsShellException(
        'UNSUPPORTED',
        'Контекстное меню Проводника доступно только на Windows.',
      );
    }
    if (pipelines.length > maxContextMenuItems) {
      throw ArgumentError.value(
        pipelines.length,
        'pipelines',
        'В контекстное меню можно добавить не более $maxContextMenuItems пунктов.',
      );
    }
    final ids = <String>{};
    for (final item in pipelines) {
      if (!ids.add(item.id)) {
        throw ArgumentError.value(
          item.id,
          'pipelines',
          'Идентификаторы пайплайнов не должны повторяться.',
        );
      }
    }
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'registerContextMenu',
        <String, Object?>{
          'pipelines': pipelines
              .map((PipelineMenuItem item) => item.toMap())
              .toList(growable: false),
        },
      );
      final result = WindowsShellResult.tryParse(raw);
      if (result == null) {
        throw const WindowsShellException(
          'INVALID_RESPONSE',
          'Нативный модуль вернул некорректный ответ регистрации контекстного меню.',
        );
      }
      if (!result.ok) {
        throw _registryException(
          result,
          'Не удалось зарегистрировать контекстное меню Проводника.',
        );
      }
      return true;
    } on MissingPluginException {
      throw const WindowsShellException(
        'UNAVAILABLE',
        'Нативный модуль системной интеграции Windows недоступен.',
      );
    } on PlatformException catch (error) {
      throw _fromPlatformException(
        error,
        'Не удалось зарегистрировать контекстное меню Проводника.',
      );
    }
  }

  /// Удаляет меню `HKCU\Software\Classes\*\shell\OmniForge` и уведомляет
  /// Проводник. Бросает [WindowsShellException] при `{ok:false}`.
  Future<WindowsShellResult> clearContextMenu() async {
    if (!isSupported) {
      return const WindowsShellResult(ok: true, count: 0);
    }
    try {
      final raw = await _channel.invokeMethod<Object?>('clearContextMenu');
      final result = WindowsShellResult.tryParse(raw);
      if (result == null) {
        throw const WindowsShellException(
          'INVALID_RESPONSE',
          'Нативный модуль вернул некорректный ответ удаления контекстного меню.',
        );
      }
      if (!result.ok) {
        throw _registryException(
          result,
          'Не удалось удалить контекстное меню Проводника.',
        );
      }
      return result;
    } on MissingPluginException {
      throw const WindowsShellException(
        'UNAVAILABLE',
        'Нативный модуль системной интеграции Windows недоступен.',
      );
    } on PlatformException catch (error) {
      throw _fromPlatformException(
        error,
        'Не удалось удалить контекстное меню Проводника.',
      );
    }
  }

  /// Включает или выключает значок в системном трее.
  ///
  /// Пока трей включён, закрытие окна скрывает его в трей (приложение
  /// продолжает работу); выход выполняется через меню трея «Выход». Пустая
  /// подсказка заменяется на «OmniForge», слишком длинная обрезается нативной
  /// стороной до 127 символов. Сбой `Shell_NotifyIcon` возвращается как
  /// `TrayResult(ok: false)` без исключения.
  Future<TrayResult> setTrayEnabled({
    required bool enabled,
    String tooltip = defaultTrayTooltip,
  }) async {
    if (!isSupported) {
      throw const WindowsShellException(
        'UNSUPPORTED',
        'Системный трей доступен только на Windows.',
      );
    }
    final trimmed = tooltip.trim();
    final effectiveTooltip = trimmed.isEmpty ? defaultTrayTooltip : trimmed;
    _validateTooltip(effectiveTooltip, tooltip);
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'setTrayEnabled',
        <String, Object?>{'enabled': enabled, 'tooltip': effectiveTooltip},
      );
      if (raw is! Map) {
        throw const WindowsShellException(
          'INVALID_RESPONSE',
          'Нативный модуль вернул некорректный ответ настройки трея.',
        );
      }
      final ok = raw['ok'] == true;
      final error = _readInt(raw['error']);
      final message = _readMessage(raw['message']);
      return TrayResult(
        ok: ok,
        enabled: ok && raw['enabled'] == true,
        error: error,
        message:
            message ??
            (ok ? null : 'Не удалось настроить значок в системном трее.'),
      );
    } on MissingPluginException {
      throw const WindowsShellException(
        'UNAVAILABLE',
        'Нативный модуль системной интеграции Windows недоступен.',
      );
    } on PlatformException catch (error) {
      throw _fromPlatformException(
        error,
        'Не удалось настроить значок в системном трее.',
      );
    }
  }

  static void _validateTooltip(String trimmed, String original) {
    for (final rune in trimmed.runes) {
      if (rune < 0x20 || rune == 0x7F) {
        throw ArgumentError.value(
          original,
          'tooltip',
          'Подсказка трея не должна содержать управляющие символы.',
        );
      }
    }
  }

  static WindowsShellException _registryException(
    WindowsShellResult result,
    String fallback,
  ) {
    final error = result.error;
    final nativeMessage = result.message;
    final message =
        nativeMessage ??
        (error == null ? fallback : '$fallback Код ошибки: $error.');
    return WindowsShellException('REGISTRY_ERROR', message);
  }

  static WindowsShellException _fromPlatformException(
    PlatformException error,
    String fallbackMessage,
  ) {
    final message = (error.message ?? '').trim();
    return WindowsShellException(
      error.code,
      message.isEmpty ? fallbackMessage : message,
    );
  }
}

int? _readInt(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num && value == value.roundToDouble()) {
    return value.toInt();
  }
  return null;
}

String? _readMessage(Object? value) {
  if (value is String && value.trim().isNotEmpty) {
    return value;
  }
  return null;
}
