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

bool _samePath(String a, String b) {
  final left = p.normalize(File(a).absolute.path);
  final right = p.normalize(File(b).absolute.path);
  return Platform.isWindows
      ? left.toLowerCase() == right.toLowerCase()
      : left == right;
}
