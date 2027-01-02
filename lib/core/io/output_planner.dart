import 'dart:io';

import 'package:path/path.dart' as p;

/// Планирует путь результата, не затрагивая исходный файл.
///
/// Если [outputDir] не задан — результат кладётся рядом с исходником с суффиксом
/// [suffix] (например, `_processed`, `_compressed`, `_clean`). Существующие файлы
/// не перезаписываются (добавляется `_2`, `_3`, …), если [overwrite] не `true`.
/// Итоговый путь никогда не совпадает с исходным.
String planOutputPath({
  required String sourcePath,
  String? outputDir,
  required String extension,
  required String suffix,
  bool overwrite = false,
}) {
  final source = File(sourcePath).absolute.path;
  final sourceDir = p.dirname(source);
  final dir = outputDir != null && outputDir.trim().isNotEmpty
      ? Directory(outputDir.trim()).absolute.path
      : sourceDir;
  final ext = extension.startsWith('.') ? extension : '.$extension';
  final base = p.basenameWithoutExtension(source);
  var effectiveSuffix = suffix;
  var candidate = p.join(dir, '$base$effectiveSuffix$ext');
  if (_samePath(candidate, source)) {
    effectiveSuffix = '${effectiveSuffix}_out';
    candidate = p.join(dir, '$base$effectiveSuffix$ext');
  }
  if (overwrite) return candidate;
  var counter = 2;
  while (File(candidate).existsSync() || _samePath(candidate, source)) {
    candidate = p.join(dir, '$base${effectiveSuffix}_$counter$ext');
    counter++;
    if (counter > 9999) break;
  }
  return candidate;
}

/// Делает путь [desiredPath] свободным от конфликтов.
///
/// Если файл уже существует или совпадает с исходным [sourcePath], перед
/// расширением добавляется `_2`, `_3`, … (до 9999). Каталоги не создаются —
/// это задача вызывающего кода.
String makeUniqueOutputPath(String desiredPath, {String? sourcePath}) {
  final normalized = p.normalize(desiredPath);
  bool occupied(String candidate) =>
      File(candidate).existsSync() ||
      (sourcePath != null && _samePath(candidate, sourcePath));
  if (!occupied(normalized)) return normalized;
  final dir = p.dirname(normalized);
  final ext = p.extension(normalized);
  final base = p.basenameWithoutExtension(normalized);
  for (var counter = 2; counter <= 9999; counter++) {
    final candidate = p.join(dir, '${base}_$counter$ext');
    if (!occupied(candidate)) return candidate;
  }
  throw FileSystemException(
    'Не удалось подобрать свободное имя файла',
    normalized,
  );
}

bool _samePath(String a, String b) {
  final left = p.normalize(File(a).absolute.path);
  final right = p.normalize(File(b).absolute.path);
  return Platform.isWindows
      ? left.toLowerCase() == right.toLowerCase()
      : left == right;
}
