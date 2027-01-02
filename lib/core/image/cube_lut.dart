import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../error/app_exception.dart';
import 'image_pixel_utils.dart';

/// 3D-таблица цветокоррекции из файла Adobe `.cube`.
///
/// Поддерживаются `TITLE`, `LUT_3D_SIZE` (2..65), `DOMAIN_MIN`/`DOMAIN_MAX`,
/// `LUT_3D_INPUT_RANGE` и строки данных `R G B` в диапазоне 0..1. Порядок
/// данных стандартный для `.cube`: красный индекс меняется быстрее всего
/// (индекс = `r + g*size + b*size²`). Интерполяция — трилинейная.
class CubeLut {
  CubeLut({
    required this.size,
    required this.title,
    required List<double> domainMin,
    required List<double> domainMax,
    required this.table,
  }) : domainMin = List<double>.unmodifiable(domainMin),
       domainMax = List<double>.unmodifiable(domainMax);

  static const int minSize = 2;
  static const int maxSize = 65;
  static const int maxFileBytes = 16 * 1024 * 1024;
  static const int maxTitleLength = 256;

  /// Размер куба по каждой оси (2..65).
  final int size;

  /// Заголовок `TITLE` (без кавычек), если задан.
  final String? title;

  /// Нижняя граница входного домена (по каналам R, G, B).
  final List<double> domainMin;

  /// Верхняя граница входного домена (по каналам R, G, B).
  final List<double> domainMax;

  /// `size³ × 3` значений 0..1 (R, G, B для каждой точки).
  final Float64List table;

  /// Разбирает файл `.cube` с проверкой лимита размера (16 МБ).
  static CubeLut parseBytes(List<int> bytes) {
    if (bytes.length > maxFileBytes) {
      throw EngineException(
        'Файл LUT слишком большой: ${bytes.length} Б (лимит 16 МБ).',
      );
    }
    String text;
    try {
      text = utf8.decode(bytes);
    } on FormatException catch (error) {
      throw EngineException(
        'Файл LUT повреждён: ожидается текст UTF-8 в формате .cube.',
        cause: error,
      );
    }
    return parseText(text);
  }

  /// Разбирает текст `.cube`.
  static CubeLut parseText(String text) {
    int? size;
    String? title;
    var domainMin = <double>[0, 0, 0];
    var domainMax = <double>[1, 1, 1];
    var sawDomainMin = false;
    var sawDomainMax = false;
    var sawTitle = false;
    final values = <double>[];
    final lines = text.split(RegExp(r'\r?\n'));
    for (var lineIndex = 0; lineIndex < lines.length; lineIndex++) {
      final lineNumber = lineIndex + 1;
      final raw = lines[lineIndex].trim();
      if (raw.isEmpty || raw.startsWith('#')) continue;
      final startsWithLetter = RegExp(r'^[A-Za-z]').hasMatch(raw);
      if (startsWithLetter) {
        _parseDirective(
          raw,
          lineNumber,
          onSize: (parsed) {
            if (size != null) {
              throw EngineException(
                'Повторная директива LUT_3D_SIZE (строка $lineNumber).',
              );
            }
            size = parsed;
          },
          onTitle: (parsed) {
            if (sawTitle) {
              throw EngineException(
                'Повторная директива TITLE (строка $lineNumber).',
              );
            }
            sawTitle = true;
            title = parsed;
          },
          onDomain: (min, max) {
            if (min != null) {
              if (sawDomainMin) {
                throw EngineException(
                  'Повторная директива DOMAIN_MIN (строка $lineNumber).',
                );
              }
              sawDomainMin = true;
              domainMin = min;
            }
            if (max != null) {
              if (sawDomainMax) {
                throw EngineException(
                  'Повторная директива DOMAIN_MAX (строка $lineNumber).',
                );
              }
              sawDomainMax = true;
              domainMax = max;
            }
          },
        );
        continue;
      }
      final currentSize = size;
      if (currentSize == null) {
        throw EngineException(
          'Данные LUT встречаются до директивы LUT_3D_SIZE '
          '(строка $lineNumber).',
        );
      }
      final parts = raw.split(RegExp(r'\s+'));
      if (parts.length != 3) {
        throw EngineException(
          'Строка данных LUT должна содержать 3 числа R G B '
          '(строка $lineNumber).',
        );
      }
      for (final part in parts) {
        final value = double.tryParse(part);
        if (value == null || !value.isFinite) {
          throw EngineException(
            'Некорректное число «$part» в строке $lineNumber.',
          );
        }
        if (value < 0 || value > 1) {
          throw EngineException(
            'Значение LUT вне диапазона 0…1: «$part» (строка $lineNumber).',
          );
        }
        values.add(value);
      }
    }
    final finalSize = size;
    if (finalSize == null) {
      throw const EngineException(
        'В файле LUT отсутствует директива LUT_3D_SIZE.',
      );
    }
    for (var channel = 0; channel < 3; channel++) {
      if (!(domainMin[channel] < domainMax[channel])) {
        throw const EngineException(
          'Некорректный домен DOMAIN_MIN/DOMAIN_MAX: минимум должен быть '
          'меньше максимума по каждому каналу.',
        );
      }
    }
    final expectedLines = finalSize * finalSize * finalSize;
    final actualLines = values.length ~/ 3;
    if (actualLines != expectedLines) {
      throw EngineException(
        'Ожидалось $expectedLines строк данных для LUT_3D_SIZE $finalSize, '
        'получено $actualLines.',
      );
    }
    return CubeLut(
      size: finalSize,
      title: title,
      domainMin: domainMin,
      domainMax: domainMax,
      table: Float64List.fromList(values),
    );
  }

  static void _parseDirective(
    String line,
    int lineNumber, {
    required void Function(int size) onSize,
    required void Function(String? title) onTitle,
    required void Function(List<double>? min, List<double>? max) onDomain,
  }) {
    final trimmed = line.trim();
    final upper = trimmed.toUpperCase();
    if (upper == 'TITLE' ||
        (upper.startsWith('TITLE') &&
            trimmed.length > 5 &&
            RegExp(r'\s').hasMatch(trimmed[5]))) {
      var rest = trimmed.substring(5).trim();
      if (rest.length >= 2 &&
          ((rest.startsWith('"') && rest.endsWith('"')) ||
              (rest.startsWith("'") && rest.endsWith("'")))) {
        rest = rest.substring(1, rest.length - 1);
      }
      if (rest.length > maxTitleLength) {
        rest = rest.substring(0, maxTitleLength);
      }
      onTitle(rest.isEmpty ? null : rest);
      return;
    }
    final parts = trimmed.split(RegExp(r'\s+'));
    final keyword = parts.first.toUpperCase();
    switch (keyword) {
      case 'LUT_3D_SIZE':
        if (parts.length != 2) {
          throw EngineException(
            'Директива LUT_3D_SIZE должна содержать одно число '
            '(строка $lineNumber).',
          );
        }
        final parsed = int.tryParse(parts[1]);
        if (parsed == null) {
          throw EngineException(
            'Некорректный размер LUT_3D_SIZE (строка $lineNumber).',
          );
        }
        if (parsed < minSize || parsed > maxSize) {
          throw EngineException(
            'Размер LUT_3D_SIZE должен быть в диапазоне $minSize–$maxSize '
            '(получено $parsed).',
          );
        }
        onSize(parsed);
        return;
      case 'LUT_1D_SIZE':
        throw EngineException(
          'Поддерживаются только 3D-LUT (LUT_3D_SIZE); 1D-LUT '
          '(LUT_1D_SIZE) не поддерживается (строка $lineNumber).',
        );
      case 'DOMAIN_MIN':
        onDomain(_parseTriple(parts, lineNumber, keyword), null);
        return;
      case 'DOMAIN_MAX':
        onDomain(null, _parseTriple(parts, lineNumber, keyword));
        return;
      case 'LUT_3D_INPUT_RANGE':
        if (parts.length != 3) {
          throw EngineException(
            'Директива LUT_3D_INPUT_RANGE должна содержать два числа '
            '(строка $lineNumber).',
          );
        }
        final min = _parseNumber(parts[1], lineNumber);
        final max = _parseNumber(parts[2], lineNumber);
        if (!(min < max)) {
          throw EngineException(
            'Некорректный диапазон LUT_3D_INPUT_RANGE: минимум должен быть '
            'меньше максимума (строка $lineNumber).',
          );
        }
        onDomain(<double>[min, min, min], <double>[max, max, max]);
        return;
      default:
        throw EngineException(
          'Неподдерживаемая директива .cube «${parts.first}» '
          '(строка $lineNumber).',
        );
    }
  }

  static List<double> _parseTriple(
    List<String> parts,
    int lineNumber,
    String keyword,
  ) {
    if (parts.length != 4) {
      throw EngineException(
        'Директива $keyword должна содержать 3 числа R G B '
        '(строка $lineNumber).',
      );
    }
    return <double>[
      _parseNumber(parts[1], lineNumber),
      _parseNumber(parts[2], lineNumber),
      _parseNumber(parts[3], lineNumber),
    ];
  }

  static double _parseNumber(String token, int lineNumber) {
    final value = double.tryParse(token);
    if (value == null || !value.isFinite) {
      throw EngineException(
        'Некорректное число «$token» в строке $lineNumber.',
      );
    }
    return value;
  }

  /// Трилинейная выборка цвета LUT для входа `(r, g, b)` в диапазоне 0..1.
  List<double> lookup(double r, double g, double b) {
    final out = Float64List(3);
    sampleInto(r, g, b, out);
    return <double>[out[0], out[1], out[2]];
  }

  /// Записывает результат трилинейной интерполяции в [out] (3 значения).
  void sampleInto(double r, double g, double b, Float64List out) {
    final nr = _normalizeDomain(r, domainMin[0], domainMax[0]);
    final ng = _normalizeDomain(g, domainMin[1], domainMax[1]);
    final nb = _normalizeDomain(b, domainMin[2], domainMax[2]);
    final last = size - 1;
    final fr = nr * last;
    final fg = ng * last;
    final fb = nb * last;
    final r0 = fr.floor();
    final g0 = fg.floor();
    final b0 = fb.floor();
    final r1 = math.min(r0 + 1, last);
    final g1 = math.min(g0 + 1, last);
    final b1 = math.min(b0 + 1, last);
    final tr = fr - r0;
    final tg = fg - g0;
    final tb = fb - b0;
    final i000 = _index(r0, g0, b0);
    final i100 = _index(r1, g0, b0);
    final i010 = _index(r0, g1, b0);
    final i110 = _index(r1, g1, b0);
    final i001 = _index(r0, g0, b1);
    final i101 = _index(r1, g0, b1);
    final i011 = _index(r0, g1, b1);
    final i111 = _index(r1, g1, b1);
    for (var channel = 0; channel < 3; channel++) {
      final c00 = table[i000 + channel] * (1 - tr) + table[i100 + channel] * tr;
      final c10 = table[i010 + channel] * (1 - tr) + table[i110 + channel] * tr;
      final c01 = table[i001 + channel] * (1 - tr) + table[i101 + channel] * tr;
      final c11 = table[i011 + channel] * (1 - tr) + table[i111 + channel] * tr;
      final c0 = c00 * (1 - tg) + c10 * tg;
      final c1 = c01 * (1 - tg) + c11 * tg;
      out[channel] = c0 * (1 - tb) + c1 * tb;
    }
  }

  static double _normalizeDomain(double value, double min, double max) {
    if (!value.isFinite) return 0;
    return ((value - min) / (max - min)).clamp(0.0, 1.0).toDouble();
  }

  int _index(int r, int g, int b) => ((b * size + g) * size + r) * 3;

  /// Применяет LUT к копии [source].
  ///
  /// [intensity] — доля смешивания с оригиналом 0..1 (1 — полностью LUT,
  /// 0 — без изменений).
  img.Image apply(img.Image source, {double intensity = 1}) {
    checkDoubleRange(intensity, 0, 1, 'Интенсивность LUT');
    final output = toRgbOrRgbaCopy(source);
    if (intensity == 0) return output;
    final maxValue = output.maxChannelValue.toDouble();
    final sample = Float64List(3);
    for (final pixel in output) {
      final r = pixel.r / maxValue;
      final g = pixel.g / maxValue;
      final b = pixel.b / maxValue;
      sampleInto(r, g, b, sample);
      final targetR =
          (r * (1 - intensity) + sample[0].clamp(0.0, 1.0) * intensity).clamp(
            0.0,
            1.0,
          );
      final targetG =
          (g * (1 - intensity) + sample[1].clamp(0.0, 1.0) * intensity).clamp(
            0.0,
            1.0,
          );
      final targetB =
          (b * (1 - intensity) + sample[2].clamp(0.0, 1.0) * intensity).clamp(
            0.0,
            1.0,
          );
      pixel.r = targetR * maxValue;
      pixel.g = targetG * maxValue;
      pixel.b = targetB * maxValue;
    }
    return output;
  }
}
