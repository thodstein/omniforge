import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:image/image.dart' as image;

/// Горячая клавиша быстрого захвата (Win32 `MOD_*` + виртуальный код клавиши).
///
/// Битовая маска [modifiers] совпадает с Win32: Alt = 1, Ctrl = 2, Shift = 4,
/// Win = 8. Флаг `MOD_NOREPEAT` (0x4000) добавляется нативной стороной.
class QuickCaptureHotkey {
  QuickCaptureHotkey({required int modifiers, required int virtualKey})
    : modifiers = _validateModifiers(modifiers),
      virtualKey = _validateVirtualKey(virtualKey);

  static const int modAlt = 0x0001;
  static const int modControl = 0x0002;
  static const int modShift = 0x0004;
  static const int modWin = 0x0008;
  static const int modNoRepeat = 0x4000;
  static const int vkF12 = 0x7B;

  static const int _allowedModifiers =
      modAlt | modControl | modShift | modWin | modNoRepeat;

  static const Map<String, int> _modifierAliases = <String, int>{
    'ctrl': modControl,
    'control': modControl,
    'alt': modAlt,
    'shift': modShift,
    'win': modWin,
    'windows': modWin,
  };

  final int modifiers;
  final int virtualKey;

  static int _validateModifiers(int value) {
    if (value < 0 || (value & ~_allowedModifiers) != 0) {
      throw ArgumentError.value(
        value,
        'modifiers',
        'Недопустимая маска модификаторов (допустимы Alt=1, Ctrl=2, Shift=4, Win=8).',
      );
    }
    return value;
  }

  static int _validateVirtualKey(int value) {
    if (value < 1 || value > 255) {
      throw ArgumentError.value(
        value,
        'virtualKey',
        'Виртуальный код клавиши должен быть в диапазоне 1..255.',
      );
    }
    if (value == vkF12) {
      throw ArgumentError.value(
        value,
        'virtualKey',
        'Клавиша F12 зарезервирована Windows.',
      );
    }
    return value;
  }

  /// Разбирает комбинацию вида `Ctrl+Shift+O`, `Win+Shift+S`,
  /// `Alt+PrintScreen`, `Ctrl+F5`. Регистр не важен.
  ///
  /// Бросает [FormatException] с понятным сообщением при пустой комбинации,
  /// отсутствии модификатора/клавиши, неизвестной клавише или F12.
  static QuickCaptureHotkey parse(String description) {
    final raw = description.trim();
    if (raw.isEmpty) {
      throw const FormatException('Пустая комбинация горячей клавиши.');
    }
    final tokens = raw
        .split('+')
        .map((String token) => token.trim())
        .toList(growable: false);
    if (tokens.any((String token) => token.isEmpty)) {
      throw FormatException('Некорректная запись горячей клавиши: «$raw».');
    }
    int modifiers = 0;
    int? virtualKey;
    for (final token in tokens) {
      final lower = token.toLowerCase();
      final modifier = _modifierAliases[lower];
      if (modifier != null) {
        if ((modifiers & modifier) != 0) {
          throw FormatException('Модификатор «$token» указан несколько раз.');
        }
        modifiers |= modifier;
        continue;
      }
      final keyCode = _parseKey(lower);
      if (keyCode == null) {
        throw FormatException(
          'Неизвестная клавиша «$token». Допустимы A–Z, 0–9, F1–F12, PrintScreen, Insert.',
        );
      }
      if (keyCode == vkF12) {
        throw const FormatException(
          'Клавиша F12 зарезервирована Windows — выберите другую (F1–F11).',
        );
      }
      if (virtualKey != null) {
        throw FormatException('Указано несколько клавиш в комбинации «$raw».');
      }
      virtualKey = keyCode;
    }
    if (virtualKey == null) {
      throw FormatException('В комбинации «$raw» не указана клавиша.');
    }
    if (modifiers == 0) {
      throw FormatException(
        'Для «$raw» нужен хотя бы один модификатор (Ctrl, Alt, Shift или Win).',
      );
    }
    return QuickCaptureHotkey(modifiers: modifiers, virtualKey: virtualKey);
  }

  static int? _parseKey(String lower) {
    if (lower.length == 1) {
      final code = lower.codeUnitAt(0);
      if (code >= 0x61 && code <= 0x7A) {
        return code - 0x20;
      }
      if (code >= 0x30 && code <= 0x39) {
        return code;
      }
    }
    if (lower == 'printscreen' || lower == 'prtsc') {
      return 0x2C;
    }
    if (lower == 'insert' || lower == 'ins') {
      return 0x2D;
    }
    if (lower.startsWith('f')) {
      final number = int.tryParse(lower.substring(1));
      if (number != null && number >= 1 && number <= 12) {
        return 0x70 + number - 1;
      }
    }
    return null;
  }

  /// Каноническая запись для UI, например `Ctrl+Shift+O`.
  String get displayLabel {
    final parts = <String>[];
    if ((modifiers & modWin) != 0) {
      parts.add('Win');
    }
    if ((modifiers & modControl) != 0) {
      parts.add('Ctrl');
    }
    if ((modifiers & modAlt) != 0) {
      parts.add('Alt');
    }
    if ((modifiers & modShift) != 0) {
      parts.add('Shift');
    }
    parts.add(_virtualKeyLabel(virtualKey));
    return parts.join('+');
  }

  static String _virtualKeyLabel(int virtualKey) {
    if (virtualKey >= 0x41 && virtualKey <= 0x5A) {
      return String.fromCharCode(virtualKey);
    }
    if (virtualKey >= 0x30 && virtualKey <= 0x39) {
      return String.fromCharCode(virtualKey);
    }
    if (virtualKey >= 0x70 && virtualKey <= 0x7B) {
      return 'F${virtualKey - 0x70 + 1}';
    }
    if (virtualKey == 0x2C) {
      return 'PrintScreen';
    }
    if (virtualKey == 0x2D) {
      return 'Insert';
    }
    final hex = virtualKey.toRadixString(16).toUpperCase().padLeft(2, '0');
    return 'VK_0x$hex';
  }

  /// Аргументы для MethodChannel `configureHotkeys`.
  Map<String, int> toMap() {
    return <String, int>{'modifiers': modifiers, 'virtualKey': virtualKey};
  }

  @override
  String toString() => displayLabel;

  @override
  bool operator ==(Object other) {
    return other is QuickCaptureHotkey &&
        other.modifiers == modifiers &&
        other.virtualKey == virtualKey;
  }

  @override
  int get hashCode => Object.hash(modifiers, virtualKey);
}

/// Захваченное изображение (BMP-файл: 24-bit BGR, bottom-up, начинается с `BM`).
class QuickCapturedImage {
  const QuickCapturedImage({
    required this.width,
    required this.height,
    required this.bytes,
  });

  final int width;
  final int height;

  /// Содержимое BMP-файла (`BITMAPFILEHEADER` + `BITMAPINFOHEADER` + BGR).
  final Uint8List bytes;

  bool get isEmpty => width <= 0 || height <= 0 || bytes.isEmpty;
  bool get isNotEmpty => !isEmpty;

  /// Декодирует BMP в PNG (для предпросмотра/OCR через `package:image`).
  ///
  /// Бросает [FormatException], если BMP повреждён или не поддерживается.
  Uint8List toPng() {
    final decoded = image.decodeBmp(bytes);
    if (decoded == null) {
      throw const FormatException(
        'Не удалось декодировать BMP-изображение захвата.',
      );
    }
    return image.encodePng(decoded);
  }

  @override
  String toString() =>
      'QuickCapturedImage(${width}x$height, ${bytes.length} Б)';
}

/// Ответ `ping` нативного канала.
class QuickCapturePing {
  const QuickCapturePing({required this.available, required this.platform});

  final bool available;
  final String platform;
}

/// Результат `configureHotkeys` (ошибка регистрации не бросает исключение).
class HotkeyRegistration {
  const HotkeyRegistration({
    required this.ok,
    this.error,
    this.failed,
    this.registered = const <String>[],
  });

  final bool ok;

  /// Win32-код ошибки (`GetLastError`) или `ERROR_INVALID_PARAMETER`.
  final int? error;

  /// Имя не зарегистрированной клавиши: `screenOcr` или `clipboardOcr`.
  final String? failed;

  /// Реально зарегистрированные в этом вызове клавиши.
  final List<String> registered;
}

/// Наличие форматов в системном буфере обмена.
class QuickClipboardFormats {
  const QuickClipboardFormats({
    required this.image,
    required this.files,
    required this.text,
  });

  static const QuickClipboardFormats none = QuickClipboardFormats(
    image: false,
    files: false,
    text: false,
  );

  final bool image;
  final bool files;
  final bool text;

  bool get isEmpty => !image && !files && !text;
  bool get isNotEmpty => !isEmpty;
}

/// Ошибка нативного слоя быстрого захвата (обёртка над `PlatformException`).
class QuickCaptureException implements Exception {
  const QuickCaptureException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'QuickCaptureException($code): $message';
}

/// Обёртка MethodChannel `com.thodstein.omniforge/quick_capture` (Windows).
///
/// Регистрирует обработчик события `onHotkey` и транслирует его в broadcast
/// поток [hotkeys] со значениями `screenOcr` / `clipboardOcr`.
/// На других платформах методы не обращаются к каналу:
/// * [ping] возвращает `available: false`;
/// * [configureHotkeys] и [captureRegion] / [readClipboardImage] бросают
///   [QuickCaptureException] с кодом `UNSUPPORTED`;
/// * [clearHotkeys] ничего не делает, [readClipboardFiles] возвращает пустой
///   список, [readClipboardText] — `null`, [clipboardFormats] — `none`,
///   [hotkeys] — пустой поток.
class WindowsQuickCapture {
  WindowsQuickCapture({MethodChannel? channel, this.isWindowsOverride})
    : _channel = channel ?? const MethodChannel(channelName) {
    if (isSupported) {
      _channel.setMethodCallHandler(_handlePlatformCall);
    }
  }

  static const String channelName = 'com.thodstein.omniforge/quick_capture';

  final MethodChannel _channel;

  /// Переопределение платформы для тестов (`null` — `Platform.isWindows`).
  final bool? isWindowsOverride;
  final StreamController<String> _hotkeyController =
      StreamController<String>.broadcast();

  bool get isSupported => isWindowsOverride ?? Platform.isWindows;

  /// События глобальных хоткеев: `screenOcr` или `clipboardOcr`.
  Stream<String> get hotkeys {
    if (!isSupported) {
      return const Stream<String>.empty();
    }
    return _hotkeyController.stream;
  }

  /// Освобождает обработчик канала и закрывает поток [hotkeys].
  Future<void> dispose() async {
    if (isSupported) {
      _channel.setMethodCallHandler(null);
    }
    if (!_hotkeyController.isClosed) {
      await _hotkeyController.close();
    }
  }

  Future<Object?> _handlePlatformCall(MethodCall call) async {
    if (call.method != 'onHotkey' || _hotkeyController.isClosed) {
      return null;
    }
    final arguments = call.arguments;
    if (arguments is! Map) {
      return null;
    }
    final id = arguments['id'];
    if (id == 'screenOcr' || id == 'clipboardOcr') {
      _hotkeyController.add(id as String);
    }
    return null;
  }

  /// Проверка регистрации нативного канала.
  Future<QuickCapturePing> ping() async {
    if (!isSupported) {
      return QuickCapturePing(
        available: false,
        platform: Platform.operatingSystem,
      );
    }
    try {
      final raw = await _channel.invokeMethod<Object?>('ping');
      if (raw is Map) {
        final platform = raw['platform'];
        return QuickCapturePing(
          available: raw['available'] == true,
          platform: platform is String && platform.isNotEmpty
              ? platform
              : 'windows',
        );
      }
      return const QuickCapturePing(available: false, platform: 'windows');
    } on MissingPluginException {
      return const QuickCapturePing(available: false, platform: 'windows');
    } on PlatformException catch (error) {
      throw _fromPlatformException(
        error,
        'Не удалось проверить нативный модуль быстрого захвата.',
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
    } on QuickCaptureException {
      return false;
    }
  }

  /// Регистрирует (или перенастраивает) глобальные горячие клавиши.
  ///
  /// Переданные `null` клавиши не регистрируются; старые хоткеи снимаются
  /// перед регистрацией. При конфликте возвращает `ok: false` с Win32-кодом
  /// ошибки и именем проблемной клавиши (старые хоткеи не восстанавливаются).
  Future<HotkeyRegistration> configureHotkeys({
    QuickCaptureHotkey? screenOcr,
    QuickCaptureHotkey? clipboardOcr,
  }) async {
    if (!isSupported) {
      throw const QuickCaptureException(
        'UNSUPPORTED',
        'Глобальные горячие клавиши доступны только на Windows.',
      );
    }
    final arguments = <String, Object?>{};
    if (screenOcr != null) {
      arguments['screenOcr'] = screenOcr.toMap();
    }
    if (clipboardOcr != null) {
      arguments['clipboardOcr'] = clipboardOcr.toMap();
    }
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'configureHotkeys',
        arguments,
      );
      if (raw is! Map) {
        throw const QuickCaptureException(
          'INVALID_RESPONSE',
          'Нативный модуль вернул некорректный ответ настройки горячих клавиш.',
        );
      }
      final errorValue = raw['error'];
      final failedValue = raw['failed'];
      final registeredValue = raw['registered'];
      return HotkeyRegistration(
        ok: raw['ok'] == true,
        error: errorValue is int ? errorValue : null,
        failed: failedValue is String ? failedValue : null,
        registered: registeredValue is List
            ? registeredValue.whereType<String>().toList(growable: false)
            : const <String>[],
      );
    } on MissingPluginException {
      throw const QuickCaptureException(
        'UNAVAILABLE',
        'Нативный модуль быстрого захвата недоступен.',
      );
    } on PlatformException catch (error) {
      throw _fromPlatformException(
        error,
        'Не удалось настроить горячие клавиши.',
      );
    }
  }

  /// Снимает обе глобальные горячие клавиши.
  Future<void> clearHotkeys() async {
    if (!isSupported) {
      return;
    }
    try {
      await _channel.invokeMethod<Object?>('clearHotkeys');
    } on MissingPluginException {
      throw const QuickCaptureException(
        'UNAVAILABLE',
        'Нативный модуль быстрого захвата недоступен.',
      );
    } on PlatformException catch (error) {
      throw _fromPlatformException(error, 'Не удалось снять горячие клавиши.');
    }
  }

  /// Показывает оверлей выбора области экрана. Возвращает `null` при отмене.
  ///
  /// Исключения канала (включая `BUSY`) оборачиваются в
  /// [QuickCaptureException] с сохранением кода.
  Future<QuickCapturedImage?> captureRegion() async {
    if (!isSupported) {
      throw const QuickCaptureException(
        'UNSUPPORTED',
        'Захват области экрана доступен только на Windows.',
      );
    }
    try {
      final raw = await _channel.invokeMethod<Object?>('startRegionCapture');
      if (raw is! Map) {
        throw const QuickCaptureException(
          'CAPTURE_ERROR',
          'Нативный модуль не вернул результат захвата области.',
        );
      }
      if (raw['cancelled'] == true) {
        return null;
      }
      final width = _readInt(raw['width']);
      final height = _readInt(raw['height']);
      final bytes = _readBytes(raw['bytes']);
      if (width == null ||
          height == null ||
          width <= 0 ||
          height <= 0 ||
          bytes.isEmpty) {
        throw const QuickCaptureException(
          'CAPTURE_ERROR',
          'Нативный модуль вернул пустое изображение захвата.',
        );
      }
      return QuickCapturedImage(width: width, height: height, bytes: bytes);
    } on MissingPluginException {
      throw const QuickCaptureException(
        'UNAVAILABLE',
        'Нативный модуль быстрого захвата недоступен.',
      );
    } on PlatformException catch (error) {
      throw _fromPlatformException(
        error,
        'Не удалось захватить область экрана.',
      );
    }
  }

  /// Читает изображение из буфера обмена (`CF_DIBV5`/`CF_DIB`). `null` — нет
  /// изображения.
  Future<QuickCapturedImage?> readClipboardImage() async {
    if (!isSupported) {
      throw const QuickCaptureException(
        'UNSUPPORTED',
        'Чтение изображения из буфера обмена доступно только на Windows.',
      );
    }
    try {
      final raw = await _channel.invokeMethod<Object?>('readClipboardImage');
      if (raw is! Map) {
        throw const QuickCaptureException(
          'CLIPBOARD_ERROR',
          'Нативный модуль не вернул результат чтения буфера обмена.',
        );
      }
      final width = _readInt(raw['width']);
      final height = _readInt(raw['height']);
      final bytes = _readBytes(raw['bytes']);
      if (width == null || height == null) {
        throw const QuickCaptureException(
          'CLIPBOARD_ERROR',
          'Нативный модуль вернул некорректный размер изображения из буфера обмена.',
        );
      }
      if (width <= 0 || height <= 0) {
        return null;
      }
      if (bytes.isEmpty) {
        throw const QuickCaptureException(
          'CLIPBOARD_ERROR',
          'Нативный модуль вернул пустое изображение из буфера обмена.',
        );
      }
      return QuickCapturedImage(width: width, height: height, bytes: bytes);
    } on MissingPluginException {
      throw const QuickCaptureException(
        'UNAVAILABLE',
        'Нативный модуль быстрого захвата недоступен.',
      );
    } on PlatformException catch (error) {
      throw _fromPlatformException(
        error,
        'Не удалось прочитать изображение из буфера обмена.',
      );
    }
  }

  /// Список путей файлов из буфера обмена (`CF_HDROP`), UTF-8.
  Future<List<String>> readClipboardFiles() async {
    if (!isSupported) {
      return const <String>[];
    }
    try {
      final raw = await _channel.invokeMethod<Object?>('readClipboardFiles');
      if (raw is! List) {
        return const <String>[];
      }
      return raw
          .whereType<String>()
          .where((String path) => path.isNotEmpty)
          .toList(growable: false);
    } on MissingPluginException {
      throw const QuickCaptureException(
        'UNAVAILABLE',
        'Нативный модуль быстрого захвата недоступен.',
      );
    } on PlatformException catch (error) {
      throw _fromPlatformException(
        error,
        'Не удалось прочитать список файлов из буфера обмена.',
      );
    }
  }

  /// Текст из буфера обмена (`CF_UNICODETEXT`). `null` — текста нет.
  Future<String?> readClipboardText() async {
    if (!isSupported) {
      return null;
    }
    try {
      final raw = await _channel.invokeMethod<Object?>('readClipboardText');
      if (raw is! String || raw.isEmpty) {
        return null;
      }
      return raw;
    } on MissingPluginException {
      throw const QuickCaptureException(
        'UNAVAILABLE',
        'Нативный модуль быстрого захвата недоступен.',
      );
    } on PlatformException catch (error) {
      throw _fromPlatformException(
        error,
        'Не удалось прочитать текст из буфера обмена.',
      );
    }
  }

  /// Наличие в буфере обмена изображения, файлов и текста.
  Future<QuickClipboardFormats> clipboardFormats() async {
    if (!isSupported) {
      return QuickClipboardFormats.none;
    }
    try {
      final raw = await _channel.invokeMethod<Object?>('clipboardFormats');
      if (raw is! Map) {
        return QuickClipboardFormats.none;
      }
      return QuickClipboardFormats(
        image: raw['image'] == true,
        files: raw['files'] == true,
        text: raw['text'] == true,
      );
    } on MissingPluginException {
      throw const QuickCaptureException(
        'UNAVAILABLE',
        'Нативный модуль быстрого захвата недоступен.',
      );
    } on PlatformException catch (error) {
      throw _fromPlatformException(
        error,
        'Не удалось проверить форматы буфера обмена.',
      );
    }
  }

  static QuickCaptureException _fromPlatformException(
    PlatformException error,
    String fallbackMessage,
  ) {
    final message = (error.message ?? '').trim();
    return QuickCaptureException(
      error.code,
      message.isEmpty ? fallbackMessage : message,
    );
  }

  static int? _readInt(Object? value) {
    if (value is int) {
      return value;
    }
    if (value is num && value == value.roundToDouble()) {
      return value.toInt();
    }
    return null;
  }

  static Uint8List _readBytes(Object? value) {
    if (value is Uint8List) {
      return value;
    }
    if (value is List<int>) {
      return Uint8List.fromList(value);
    }
    if (value is List) {
      final bytes = <int>[];
      for (final item in value) {
        if (item is! int) {
          return Uint8List(0);
        }
        bytes.add(item);
      }
      return Uint8List.fromList(bytes);
    }
    return Uint8List(0);
  }
}
