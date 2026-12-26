import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Запись о файле для поиска визуальных дубликатов по dHash.
class DHashEntry {
  const DHashEntry({
    required this.path,
    required this.hash,
    this.aspectRatio = 0,
  });

  /// Путь к файлу (уникальный идентификатор записи).
  final String path;

  /// 64-битный dHash (знаковое представление 64 бит как в Dart VM).
  final int hash;

  /// Соотношение сторон `width / height`; `<= 0` — неизвестно.
  final double aspectRatio;
}

/// Разностный хэш изображения (dHash) 9×8 → 64 бита.
///
/// Алгоритм соответствует ImageToolbox (`DHash.kt`):
/// 1. Изображение приводится к сетке 9×8 пикселей (для крупных изображений —
///    усреднением, `Interpolation.average`).
/// 2. Яркость пикселя: `(r * 299 + g * 587 + b * 114) ~/ 1000`.
/// 3. Для каждой строки `y = 0..7` и пары соседей `x, x+1` (`x = 0..7`, всего
///    64 пары) бит равен `1`, если `gray(x, y) > gray(x + 1, y)`.
/// 4. Биты укладываются row-major: первая пара (`y = 0, x = 0`) становится
///    старшим битом (bit 63), последняя (`y = 7, x = 7`) — младшим (bit 0).
///    Хэши со старшим битом 1 в Dart VM представлены отрицательными `int`;
///    для hex-формата и SQLite используется беззнаковая запись [toHex]
///    (16 hex-символов, как в `file_hashes.phash`).
abstract final class DHash {
  /// Ширина уменьшенного изображения (9 пикселей → 8 сравнений в строке).
  static const int width = 9;

  /// Высота уменьшенного изображения (8 строк → 64 бита).
  static const int height = 8;

  /// Количество пикселей сетки 9×8.
  static const int pixelCount = width * height;

  /// Количество бит хэша.
  static const int bitCount = (width - 1) * height;

  /// Допуск расхождения соотношения сторон (8%, как в ImageToolbox).
  static const double aspectTolerance = 0.08;

  /// Минимальная чувствительность (только точное совпадение dHash).
  static const int minSensitivity = 0;

  /// Максимальная чувствительность.
  static const int maxSensitivity = 16;

  /// Чувствительность по умолчанию (максимальное расстояние Хэмминга).
  static const int defaultSensitivity = 6;

  /// Вычисляет dHash из 72 значений яркости (9×8, построчно).
  ///
  /// Бросает [ArgumentError], если передано не [pixelCount] значений.
  static int fromGrayscale(List<int> grayscale) {
    if (grayscale.length != pixelCount) {
      throw ArgumentError.value(
        grayscale.length,
        'grayscale',
        'Ожидается $pixelCount значений яркости (9×8)',
      );
    }
    var hash = 0;
    for (var y = 0; y < height; y++) {
      final rowOffset = y * width;
      for (var x = 0; x < width - 1; x++) {
        hash = hash << 1;
        if (grayscale[rowOffset + x] > grayscale[rowOffset + x + 1]) {
          hash |= 1;
        }
      }
    }
    return hash;
  }

  /// Вычисляет dHash изображения [source] (RGBA, RGB, grayscale, палитра).
  ///
  /// Изображение меньше или равное 9×8 не масштабируется, если совпадает с
  /// сеткой; остальные приводятся к 9×8 усреднением. EXIF-ориентация
  /// учитывается `copyResize`. Пустое изображение отклоняется [ArgumentError].
  static int compute(img.Image source) {
    if (source.width <= 0 || source.height <= 0) {
      throw ArgumentError.value(
        '${source.width}x${source.height}',
        'source',
        'Пустое изображение: dHash не определён',
      );
    }
    final img.Image scaled;
    if (source.width == width && source.height == height) {
      scaled = source;
    } else {
      scaled = img.copyResize(
        source,
        width: width,
        height: height,
        interpolation: img.Interpolation.average,
      );
    }
    final gray = Int32List(pixelCount);
    final maxChannel = scaled.maxChannelValue;
    final useRgb = scaled.hasPalette || scaled.numChannels >= 3;
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final pixel = scaled.getPixel(x, y);
        final index = y * width + x;
        if (!useRgb) {
          gray[index] = _toByte(pixel.r, maxChannel);
        } else {
          final r = _toByte(pixel.r, maxChannel);
          final g = _toByte(pixel.g, maxChannel);
          final b = _toByte(pixel.b, maxChannel);
          gray[index] = (r * 299 + g * 587 + b * 114) ~/ 1000;
        }
      }
    }
    return fromGrayscale(gray);
  }

  /// Расстояние Хэмминга между двумя 64-битными хэшами (0..64).
  ///
  /// Знаковые `int` Dart VM обрабатываются как 64-битные слова: сравнение
  /// выполняется по двум 32-битным половинам без знакового расширения.
  static int hammingDistance(int a, int b) {
    final diff = a ^ b;
    return _popcount32(diff & 0xFFFFFFFF) +
        _popcount32((diff >> 32) & 0xFFFFFFFF);
  }

  /// Совместимы ли соотношения сторон по допуску [aspectTolerance] (8%).
  ///
  /// Неизвестное соотношение (`<= 0`) считается совместимым с любым другим.
  static bool areAspectCompatible(double first, double second) {
    if (first <= 0 || second <= 0) return true;
    final maxRatio = first > second ? first : second;
    return (first - second).abs() / maxRatio <= aspectTolerance;
  }

  /// Приводит чувствительность к диапазону [minSensitivity]..[maxSensitivity].
  static int normalizeSensitivity(int sensitivity) =>
      sensitivity.clamp(minSensitivity, maxSensitivity);

  /// Жадная кластеризация записей по dHash и соотношению сторон.
  ///
  /// Записи обходятся в порядке входного списка. Кандидат присоединяется к
  /// первому кластеру, в котором совместим по соотношению сторон и расстояние
  /// Хэмминга `<= sensitivity` до **каждого** уже добавленного участника
  /// (полная связность, как в ImageToolbox — транзитивное слияние исключено).
  /// Если подходящего кластера нет, создаётся новый. Возвращаются только
  /// кластеры из двух и более записей; порядок кластеров и участников —
  /// порядок первого появления во входном списке.
  static List<List<DHashEntry>> clusterEntries(
    List<DHashEntry> entries, {
    int sensitivity = defaultSensitivity,
  }) {
    final threshold = normalizeSensitivity(sensitivity);
    final clusters = <List<DHashEntry>>[];
    final firstHashes = <int>[];
    for (final candidate in entries) {
      List<DHashEntry>? target;
      for (var i = 0; i < clusters.length; i++) {
        if (hammingDistance(candidate.hash, firstHashes[i]) > threshold) {
          continue;
        }
        final cluster = clusters[i];
        var matchesAll = true;
        for (final existing in cluster) {
          if (hammingDistance(candidate.hash, existing.hash) > threshold ||
              !areAspectCompatible(
                candidate.aspectRatio,
                existing.aspectRatio,
              )) {
            matchesAll = false;
            break;
          }
        }
        if (matchesAll) {
          target = cluster;
          break;
        }
      }
      if (target == null) {
        firstHashes.add(candidate.hash);
        clusters.add(<DHashEntry>[candidate]);
      } else {
        target.add(candidate);
      }
    }
    return clusters
        .where((cluster) => cluster.length > 1)
        .toList(growable: false);
  }

  /// Преобразует 64-битный хэш в 16 hex-символов без знака (lowercase).
  static String toHex(int hash) =>
      BigInt.from(hash).toUnsigned(64).toRadixString(16).padLeft(16, '0');

  /// Разбирает 16 hex-символов (как в `file_hashes.phash`) в 64-битный хэш.
  ///
  /// Бросает [FormatException], если строка не является 16 hex-символами.
  static int fromHex(String hex) {
    final normalized = hex.trim().toLowerCase();
    if (!RegExp(r'^[0-9a-f]{16}$').hasMatch(normalized)) {
      throw FormatException('Ожидается 16 hex-символов dHash', hex);
    }
    return BigInt.parse(normalized, radix: 16).toSigned(64).toInt();
  }

  static int _toByte(num value, num maxChannel) {
    if (maxChannel <= 0) return 0;
    if (maxChannel == 255) {
      final rounded = value.round();
      if (rounded < 0) return 0;
      if (rounded > 255) return 255;
      return rounded;
    }
    final scaled = (value * 255 / maxChannel).round();
    if (scaled < 0) return 0;
    if (scaled > 255) return 255;
    return scaled;
  }

  static int _popcount32(int value) {
    var x = value & 0xFFFFFFFF;
    var count = 0;
    while (x != 0) {
      x &= x - 1;
      count++;
    }
    return count;
  }
}
