import 'dart:io';
import 'dart:math' as math;

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../error/app_exception.dart';
import 'image_pixel_utils.dart';

export 'image_pixel_utils.dart' show RgbColor;

/// Позиция водяного знака на изображении.
enum WatermarkPosition {
  topLeft,
  topCenter,
  topRight,
  middleLeft,
  center,
  middleRight,
  bottomLeft,
  bottomCenter,
  bottomRight,

  /// Плитка: водяной знак повторяется по всей площади с шагом
  /// `размер слоя + margin`.
  tile,
}

/// Каноническое имя позиции для метрик и каталога.
String watermarkPositionName(WatermarkPosition position) => position.name;

/// Разбирает позицию водяного знака (регистр и разделители не важны).
///
/// Пустое значение даёт [fallback] (`bottomRight` по умолчанию).
WatermarkPosition parseWatermarkPosition(
  Object? raw, {
  WatermarkPosition fallback = WatermarkPosition.bottomRight,
}) {
  if (raw == null) return fallback;
  final text = '$raw';
  final normalized = text.trim().toLowerCase().replaceAll(
    RegExp(r'[\s_\-]'),
    '',
  );
  if (normalized.isEmpty) return fallback;
  switch (normalized) {
    case 'topleft':
      return WatermarkPosition.topLeft;
    case 'topcenter':
      return WatermarkPosition.topCenter;
    case 'topright':
      return WatermarkPosition.topRight;
    case 'middleleft':
    case 'centerleft':
      return WatermarkPosition.middleLeft;
    case 'center':
    case 'middle':
      return WatermarkPosition.center;
    case 'middleright':
    case 'centerright':
      return WatermarkPosition.middleRight;
    case 'bottomleft':
      return WatermarkPosition.bottomLeft;
    case 'bottomcenter':
      return WatermarkPosition.bottomCenter;
    case 'bottomright':
      return WatermarkPosition.bottomRight;
    case 'tile':
    case 'tiled':
    case 'pattern':
      return WatermarkPosition.tile;
    default:
      throw EngineException(
        'Неизвестная позиция водяного знака «$text». Доступны: topLeft, '
        'topCenter, topRight, middleLeft, center, middleRight, bottomLeft, '
        'bottomCenter, bottomRight, tile.',
      );
  }
}

/// Проверенные параметры наложения водяного знака.
class WatermarkOptions {
  const WatermarkOptions({
    required this.position,
    required this.opacity,
    required this.scale,
    required this.rotation,
    required this.margin,
  });

  /// Позиция (одна из 9 точек или плитка).
  final WatermarkPosition position;

  /// Непрозрачность слоя, 0..100 %.
  final double opacity;

  /// Ширина слоя-изображения в процентах от ширины основы, 1..100 %.
  final double scale;

  /// Поворот слоя в градусах, −180..180 (положительный — по часовой стрелке).
  final double rotation;

  /// Отступ от краёв (px) для якорных позиций или шаг плитки.
  final int margin;

  static const String label = 'Прозрачность';
}

/// Чистое (без файлового ввода-вывода) ядро водяных знаков на `package:image`.
///
/// Слой водяного знака — RGBA-изображение (текстовая надпись или картинка).
/// Наложение выполняется по формуле источника-поверх:
/// `dst = layer * (alpha * opacity) + dst * (1 - alpha * opacity)`.
abstract final class ImageWatermark {
  static const int minFontSize = 8;
  static const int maxFontSize = 512;
  static const double minOpacity = 0;
  static const double maxOpacity = 100;
  static const double minScale = 1;
  static const double maxScale = 100;
  static const double minRotation = -180;
  static const double maxRotation = 180;
  static const int minMargin = 0;
  static const int maxMargin = 512;

  /// Проверяет параметры и подставляет значения по умолчанию.
  static WatermarkOptions validateOptions({
    Object? position,
    double? opacity,
    double? scale,
    double? rotation,
    int? margin,
  }) {
    return WatermarkOptions(
      position: parseWatermarkPosition(position),
      opacity: checkDoubleRange(
        opacity ?? 50,
        minOpacity,
        maxOpacity,
        'Прозрачность',
      ),
      scale: checkDoubleRange(scale ?? 25, minScale, maxScale, 'Масштаб'),
      rotation: checkDoubleRange(
        rotation ?? 0,
        minRotation,
        maxRotation,
        'Поворот',
      ),
      margin: checkIntRange(margin ?? 16, minMargin, maxMargin, 'Отступ'),
    );
  }

  /// Проверяет размер шрифта (8..512).
  static int validateFontSize(int? value) =>
      checkIntRange(value ?? 32, minFontSize, maxFontSize, 'Размер шрифта');

  /// `true`, если строка состоит только из ASCII-символов (и переводов строк).
  static bool isAsciiText(String text) => text.runes.every(
    (rune) =>
        rune == 0x0A ||
        rune == 0x0D ||
        rune == 0x09 ||
        (rune >= 0x20 && rune <= 0x7E),
  );

  /// Рендерит ASCII-текст в RGBA-слой встроенным растровым шрифтом.
  ///
  /// Высота одной строки равна [fontSize] px. Для не-ASCII текста (кириллица)
  /// встроенный шрифт не подходит — бросается [EngineException] с подсказкой
  /// использовать ImageMagick/TTF или изображение водяного знака.
  static img.Image renderAsciiTextLayer(
    String text, {
    required int fontSize,
    required RgbColor color,
  }) {
    validateFontSize(fontSize);
    if (text.trim().isEmpty) {
      throw const EngineException('Текст водяного знака не может быть пустым.');
    }
    if (!isAsciiText(text)) {
      throw const EngineException(
        'Встроенный растровый шрифт поддерживает только латиницу/ASCII. '
        'Для кириллицы нужен ImageMagick (engines/magick.exe) и TTF-шрифт '
        'или изображение водяного знака.',
      );
    }
    final font = img.arial48;
    final lineHeight = font.lineHeight > 0
        ? font.lineHeight
        : (font.size > 0 ? font.size : 48);
    final lines = text
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .split('\n')
        .map((line) => line.replaceAll('\t', '    '))
        .toList(growable: false);
    var maxWidth = 0;
    for (final line in lines) {
      final width = _lineWidth(font, line);
      if (width > maxWidth) maxWidth = width;
    }
    if (maxWidth <= 0) {
      throw const EngineException(
        'Текст водяного знака не содержит видимых символов ASCII.',
      );
    }
    final canvasHeight = lineHeight * lines.length;
    final canvas = img.Image(
      width: maxWidth,
      height: canvasHeight,
      numChannels: 4,
    );
    final paint = img.ColorRgba8(color.r, color.g, color.b, 255);
    var y = 0;
    for (final line in lines) {
      if (line.isNotEmpty) {
        img.drawString(canvas, line, font: font, x: 0, y: y, color: paint);
      }
      y += lineHeight;
    }
    final targetHeight = fontSize * lines.length;
    if (targetHeight == canvasHeight) return canvas;
    final targetWidth = math.max(
      1,
      (maxWidth * targetHeight / canvasHeight).round(),
    );
    return img.copyResize(
      canvas,
      width: targetWidth,
      height: targetHeight,
      interpolation: img.Interpolation.linear,
    );
  }

  static int _lineWidth(img.BitmapFont font, String line) {
    var width = 0;
    for (final code in line.codeUnits) {
      width += font.characterXAdvance(String.fromCharCode(code));
    }
    return width;
  }

  /// Поворачивает слой на [degrees] (положительный угол — по часовой
  /// стрелке), расширяя холст до габаритов повёрнутого слоя.
  static img.Image rotateLayer(img.Image layer, double degrees) {
    if (degrees % 360 == 0) return layer;
    return img.copyRotate(
      layer,
      angle: degrees,
      interpolation: img.Interpolation.linear,
    );
  }

  /// Готовит слой-изображение: RGBA, ширина [WatermarkOptions.scale] % от
  /// ширины основы, поворот, вписывание в кадр основы.
  static img.Image prepareImageLayer(
    img.Image base,
    img.Image watermark,
    WatermarkOptions options,
  ) {
    if (base.width <= 0 || base.height <= 0) {
      throw const EngineException('Пустое основное изображение.');
    }
    if (watermark.width <= 0 || watermark.height <= 0) {
      throw const EngineException('Изображение водяного знака пустое.');
    }
    var layer = watermark.convert(numChannels: 4);
    final targetWidth = math.max(1, (base.width * options.scale / 100).round());
    if (layer.width != targetWidth) {
      final targetHeight = math.max(
        1,
        (layer.height * targetWidth / layer.width).round(),
      );
      layer = img.copyResize(
        layer,
        width: targetWidth,
        height: targetHeight,
        interpolation: img.Interpolation.linear,
      );
    }
    if (layer.height > base.height) {
      final height = base.height;
      final width = math.max(1, (layer.width * height / layer.height).round());
      layer = img.copyResize(
        layer,
        width: width,
        height: height,
        interpolation: img.Interpolation.linear,
      );
    }
    if (options.rotation != 0) {
      layer = rotateLayer(layer, options.rotation);
    }
    return _fitLayerToBase(base, layer);
  }

  /// Готовит текстовый слой: RGBA, поворот, вписывание в кадр основы.
  ///
  /// Размер текста задаётся шрифтом/`fontSize`; [WatermarkOptions.scale] к
  /// тексту не применяется.
  static img.Image prepareTextLayer(
    img.Image base,
    img.Image label,
    WatermarkOptions options,
  ) {
    if (label.width <= 0 || label.height <= 0) {
      throw const EngineException('Пустая надпись водяного знака.');
    }
    var layer = label.convert(numChannels: 4);
    if (options.rotation != 0) {
      layer = rotateLayer(layer, options.rotation);
    }
    return _fitLayerToBase(base, layer);
  }

  static img.Image _fitLayerToBase(img.Image base, img.Image layer) {
    if (layer.width <= base.width && layer.height <= base.height) {
      return layer;
    }
    final scale = math.min(
      base.width / layer.width,
      base.height / layer.height,
    );
    final width = math.max(1, (layer.width * scale).floor());
    final height = math.max(1, (layer.height * scale).floor());
    return img.copyResize(
      layer,
      width: width,
      height: height,
      interpolation: img.Interpolation.linear,
    );
  }

  /// Накладывает подготовленный слой [layer] на копию [base].
  ///
  /// Исходное изображение не мутируется; альфа-канал основы сохраняется,
  /// если он был. Позиция и отступы берутся из [options], прозрачность —
  /// из [options] (0..100).
  static img.Image apply(
    img.Image base,
    img.Image layer,
    WatermarkOptions options,
  ) {
    if (base.width <= 0 || base.height <= 0) {
      throw const EngineException('Пустое основное изображение.');
    }
    final output = base.convert(numChannels: base.hasAlpha ? 4 : 3);
    final opacity = options.opacity / 100;
    if (opacity <= 0) return output;
    final prepared = layer.convert(numChannels: 4);
    if (prepared.width <= 0 || prepared.height <= 0) return output;
    if (options.position == WatermarkPosition.tile) {
      final stepX = math.max(1, prepared.width + options.margin);
      final stepY = math.max(1, prepared.height + options.margin);
      for (var y = 0; y < output.height; y += stepY) {
        for (var x = 0; x < output.width; x += stepX) {
          _blend(output, prepared, x, y, opacity);
        }
      }
      return output;
    }
    final (x, y) = _anchor(output, prepared, options);
    _blend(output, prepared, x, y, opacity);
    return output;
  }

  static (int, int) _anchor(
    img.Image base,
    img.Image layer,
    WatermarkOptions options,
  ) {
    final margin = options.margin;
    final left = margin;
    final centerX = (base.width - layer.width) ~/ 2;
    final right = base.width - layer.width - margin;
    final top = margin;
    final centerY = (base.height - layer.height) ~/ 2;
    final bottom = base.height - layer.height - margin;
    switch (options.position) {
      case WatermarkPosition.topLeft:
        return (left, top);
      case WatermarkPosition.topCenter:
        return (centerX, top);
      case WatermarkPosition.topRight:
        return (right, top);
      case WatermarkPosition.middleLeft:
        return (left, centerY);
      case WatermarkPosition.center:
        return (centerX, centerY);
      case WatermarkPosition.middleRight:
        return (right, centerY);
      case WatermarkPosition.bottomLeft:
        return (left, bottom);
      case WatermarkPosition.bottomCenter:
        return (centerX, bottom);
      case WatermarkPosition.bottomRight:
        return (right, bottom);
      case WatermarkPosition.tile:
        return (0, 0);
    }
  }

  static void _blend(
    img.Image output,
    img.Image layer,
    int dx,
    int dy,
    double opacity,
  ) {
    final startX = math.max(0, -dx);
    final startY = math.max(0, -dy);
    final endX = math.min(layer.width, output.width - dx);
    final endY = math.min(layer.height, output.height - dy);
    if (endX <= startX || endY <= startY) return;
    for (var ly = startY; ly < endY; ly++) {
      final oy = dy + ly;
      for (var lx = startX; lx < endX; lx++) {
        final source = layer.getPixel(lx, ly);
        final alpha = source.aNormalized.toDouble() * opacity;
        if (alpha <= 0) continue;
        final target = output.getPixel(lx + dx, oy);
        final inv = 1 - alpha;
        target.rNormalized =
            source.rNormalized * alpha + target.rNormalized * inv;
        target.gNormalized =
            source.gNormalized * alpha + target.gNormalized * inv;
        target.bNormalized =
            source.bNormalized * alpha + target.bNormalized * inv;
      }
    }
  }
}

/// Ищет TTF-шрифт с поддержкой кириллицы для текстового водяного знака.
///
/// Порядок: переменная окружения `OMNIFORGE_WATERMARK_FONT`, затем
/// `assets/fonts/Roboto-Regular.ttf` вверх от исполняемого файла и рабочего
/// каталога (включая `data/flutter_assets/...`), затем системные шрифты
/// Windows/Linux. Возвращает `null`, если ничего не найдено.
String? resolveWatermarkFontPath({
  String? executablePath,
  String? workingDirectory,
  Map<String, String>? environment,
}) {
  final env = environment ?? Platform.environment;
  final overrideRaw = env['OMNIFORGE_WATERMARK_FONT'];
  if (overrideRaw != null && overrideRaw.trim().isNotEmpty) {
    final file = File(overrideRaw.trim());
    if (file.existsSync()) return file.path;
  }
  final roots = <Directory>[];
  void addChain(String start) {
    if (start.trim().isEmpty) return;
    var current = Directory(start);
    for (var i = 0; i < 8; i++) {
      roots.add(current);
      final parent = current.parent;
      if (parent.path == current.path) break;
      current = parent;
    }
  }

  addChain(File(executablePath ?? Platform.resolvedExecutable).parent.path);
  addChain(workingDirectory ?? Directory.current.path);
  final relativeCandidates = <String>[
    p.join('assets', 'fonts', 'Roboto-Regular.ttf'),
    p.join('data', 'flutter_assets', 'assets', 'fonts', 'Roboto-Regular.ttf'),
    p.join('flutter_assets', 'assets', 'fonts', 'Roboto-Regular.ttf'),
  ];
  final seen = <String>{};
  for (final root in roots) {
    final normalizedRoot = root.path.toLowerCase();
    if (!seen.add(normalizedRoot)) continue;
    for (final relative in relativeCandidates) {
      final candidate = File(p.join(root.path, relative));
      if (candidate.existsSync()) return candidate.path;
    }
  }
  final systemCandidates = <String>[];
  if (Platform.isWindows) {
    final windir = env['WINDIR'] ?? r'C:\Windows';
    for (final name in <String>['arial.ttf', 'segoeui.ttf', 'calibri.ttf']) {
      systemCandidates.add(p.join(windir, 'Fonts', name));
    }
  } else if (Platform.isLinux) {
    systemCandidates.addAll(<String>[
      '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
      '/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf',
      '/usr/share/fonts/truetype/noto/NotoSans-Regular.ttf',
    ]);
  } else if (Platform.isMacOS) {
    systemCandidates.addAll(<String>[
      '/Library/Fonts/Arial.ttf',
      '/System/Library/Fonts/Supplemental/Arial.ttf',
    ]);
  }
  for (final candidate in systemCandidates) {
    final file = File(candidate);
    if (file.existsSync()) return file.path;
  }
  return null;
}
