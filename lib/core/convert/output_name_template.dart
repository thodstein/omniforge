import 'dart:io';

import 'package:path/path.dart' as p;

import '../content/fileconverter_presets.dart';
import '../io/output_planner.dart';

/// Ошибка применения шаблона имени результата (`OutputFileNameTemplate`).
class OutputTemplateException implements Exception {
  const OutputTemplateException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Санитизирует сегмент имени файла/каталога из шаблона.
///
/// Управляющие символы (0x00–0x1F, 0x7F) удаляются, недопустимые в Windows
/// символы (`<`, `>`, `:`, `"`, `/`, `\`, `|`, `?`, `*`) заменяются на `_`,
/// хвостовые точки и пробелы обрезаются (Windows не допускает имена,
/// оканчивающиеся точкой или пробелом).
String sanitizeTemplateSegment(String raw) {
  final buffer = StringBuffer();
  for (final rune in raw.runes) {
    if (rune < 0x20 || rune == 0x7F) continue;
    final char = String.fromCharCode(rune);
    if (RegExp(r'[<>:"/\\|?*]').hasMatch(char)) {
      buffer.write('_');
    } else {
      buffer.write(char);
    }
  }
  var value = buffer.toString();
  while (value.isNotEmpty && (value.endsWith('.') || value.endsWith(' '))) {
    value = value.substring(0, value.length - 1);
  }
  return value;
}

/// Планирует путь результата по шаблону [template] (донор File Converter).
///
/// Шаблон рендерится [FileConverterPresetCatalog.renderOutputPath] с учётом
/// [inputPath], [outputExtension], номеров [numberIndex]/[numberMax] и
/// [now]. Результат проверяется на безопасность:
///
/// * сегменты `..` запрещены (переход вверх по дереву отклоняется);
/// * недопустимые символы имён заменяются, управляющие удаляются;
/// * при заданном [outputDir] используется только санитизированное имя файла
///   внутри [outputDir] — выйти за пределы каталога нельзя;
/// * без [outputDir] относительный путь привязывается к каталогу исходника;
/// * пустое имя файла — ошибка [OutputTemplateException];
/// * существующие файлы и [inputPath] не перезаписываются: добавляется
///   `_2`, `_3`, …
String planTemplateOutputPath({
  required String template,
  required String inputPath,
  required String outputExtension,
  String? outputDir,
  int numberIndex = 1,
  int numberMax = 1,
  DateTime? now,
}) {
  final trimmedTemplate = template.trim();
  if (trimmedTemplate.isEmpty) {
    throw const OutputTemplateException('Шаблон имени результата пуст.');
  }
  if (numberIndex < 1 || numberMax < 1) {
    throw const OutputTemplateException(
      'Номера результатов в шаблоне должны быть положительными.',
    );
  }
  _ensureNoTraversal(trimmedTemplate, source: 'шаблон');
  final rendered = FileConverterPresetCatalog.renderOutputPath(
    template: trimmedTemplate,
    inputPath: inputPath,
    outputExtension: outputExtension,
    numberIndex: numberIndex,
    numberMax: numberMax,
    now: now,
  );
  _ensureNoTraversal(rendered, source: 'результат шаблона');

  final dirOverride = outputDir?.trim();
  final hasDirOverride = dirOverride != null && dirOverride.isNotEmpty;
  String desiredPath;
  if (hasDirOverride) {
    final fileName = _sanitizedFileName(rendered);
    if (fileName.isEmpty) {
      throw const OutputTemplateException(
        'Шаблон имени результата не даёт корректного имени файла.',
      );
    }
    final dir = p.normalize(Directory(dirOverride).absolute.path);
    desiredPath = p.join(dir, fileName);
    if (!p.isWithin(dir, desiredPath)) {
      throw const OutputTemplateException(
        'Шаблон имени результата выходит за пределы каталога назначения.',
      );
    }
  } else {
    final sanitized = _sanitizeRenderedPath(rendered);
    if (p.isAbsolute(sanitized)) {
      desiredPath = sanitized;
    } else {
      desiredPath = p.join(p.dirname(p.absolute(inputPath)), sanitized);
    }
  }
  return makeUniqueOutputPath(desiredPath, sourcePath: inputPath);
}

void _ensureNoTraversal(String value, {required String source}) {
  for (final segment in value.split(RegExp(r'[\\/]+'))) {
    if (segment.trim() == '..') {
      throw OutputTemplateException(
        'Запрещён переход «..» ($source): имя результата не может выходить за '
        'пределы каталога.',
      );
    }
  }
  final normalized = p.normalize(
    value.replaceAll(RegExp(r'[\\/]'), p.separator),
  );
  for (final segment in p.split(normalized)) {
    if (segment == '..') {
      throw OutputTemplateException(
        'Запрещён переход «..» ($source): имя результата не может выходить за '
        'пределы каталога.',
      );
    }
  }
}

String _sanitizedFileName(String rendered) {
  final normalized = p.normalize(
    rendered.replaceAll(RegExp(r'[\\/]'), p.separator),
  );
  final rawName = p.basename(normalized);
  if (rawName == '.' || rawName == '..') return '';
  return sanitizeTemplateSegment(rawName);
}

String _sanitizeRenderedPath(String rendered) {
  final withSeparators = rendered.replaceAll(RegExp(r'[\\/]'), p.separator);
  final normalized = p.normalize(withSeparators);
  final root = p.rootPrefix(normalized);
  final parts = p.split(normalized);
  final sanitized = <String>[];
  for (var index = 0; index < parts.length; index++) {
    final part = parts[index];
    if (part == '..' || part == '.') {
      throw const OutputTemplateException(
        'Шаблон имени результата содержит запрещённый переход.',
      );
    }
    if (index == 0 && root.isNotEmpty && part == root) {
      sanitized.add(part);
      continue;
    }
    final cleaned = sanitizeTemplateSegment(part);
    if (cleaned.isEmpty) {
      throw const OutputTemplateException(
        'Шаблон имени результата содержит пустой сегмент пути.',
      );
    }
    sanitized.add(cleaned);
  }
  if (sanitized.isEmpty) {
    throw const OutputTemplateException(
      'Шаблон имени результата не даёт корректного пути.',
    );
  }
  final last = sanitized.last;
  if (last == '.' || last == '..') {
    throw const OutputTemplateException(
      'Шаблон имени результата не даёт корректного имени файла.',
    );
  }
  return p.joinAll(sanitized);
}
