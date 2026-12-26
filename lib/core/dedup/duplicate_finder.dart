import 'package:image/image.dart' as img;

import 'dhash.dart';

/// Поиск визуальных дубликатов изображений по dHash.
///
/// Обёртка над [DHash.clusterEntries] для использования в заданиях и UI:
/// строит записи из изображений и группирует визуально похожие файлы.
class DuplicateFinder {
  const DuplicateFinder({this.sensitivity = DHash.defaultSensitivity});

  /// Чувствительность 0..16 (максимальное расстояние Хэмминга).
  final int sensitivity;

  /// Соотношение сторон `width / height`; `0`, если размеры некорректны.
  static double aspectRatioOf(int width, int height) =>
      width > 0 && height > 0 ? width / height : 0.0;

  /// Строит запись [DHashEntry] для декодированного изображения [image].
  static DHashEntry entryFromImage({
    required String path,
    required img.Image image,
  }) => DHashEntry(
    path: path,
    hash: DHash.compute(image),
    aspectRatio: aspectRatioOf(image.width, image.height),
  );

  /// Группирует записи в кластеры визуальных дубликатов (группы ≥ 2).
  ///
  /// Одиночные файлы в результат не попадают.
  List<List<DHashEntry>> findSimilarGroups(List<DHashEntry> entries) =>
      DHash.clusterEntries(entries, sensitivity: sensitivity);
}
