import 'dart:io';

import 'package:path/path.dart' as p;

/// Ошибка шаблона/плана переименования.
class RenameTemplateException implements Exception {
  const RenameTemplateException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => message;
}

/// Один элемент плана переименования.
///
/// [originalPath] — исходный путь; [newName] — новое имя файла (без каталога,
/// уже санитизировано для Windows и без коллизий); [targetPath] — полный
/// целевой путь (исходный каталог + [newName]); [conflict] — `true`, если имя
/// было изменено из-за коллизии (добавлен суффикс `_2`, `_3`, …).
class RenamePlanItem {
  const RenamePlanItem({
    required this.originalPath,
    required this.newName,
    required this.targetPath,
    this.conflict = false,
  });

  final String originalPath;
  final String newName;
  final String targetPath;
  final bool conflict;

  /// Исходное имя файла (без каталога).
  String get originalName => p.basename(originalPath);

  /// Имя изменится при применении плана.
  bool get changed => newName != originalName;

  @override
  String toString() =>
      'RenamePlanItem($originalPath → $targetPath'
      '${conflict ? ', conflict' : ''})';
}

/// План пакетного переименования.
class RenamePlan {
  const RenamePlan({required this.items});

  final List<RenamePlanItem> items;

  bool get hasConflicts => items.any((item) => item.conflict);

  bool get hasChanges => items.any((item) => item.changed);
}

/// Шаблонизатор пакетного переименования.
///
/// Переменные:
/// - `{orig_name}` — исходное имя файла **без расширения**;
/// - `{orig_filename}` — полное исходное имя с расширением;
/// - `{ext}` и `{orig_ext}` — расширение без точки (пусто, если расширения нет);
/// - `{date}` — дата `YYYY-MM-DD` (локальная, можно передать `date`);
/// - `{year}` — год `YYYY`;
/// - `{doc_type}` — значение `metadata['doc_type']` (пусто, если не задано);
/// - `{counter}` / `{counter:03d}` — счётчик с printf-подобным форматом:
///   `NNd` — ширина NN, `0NNd` — дополнение нулями, `d` — без изменений;
///   старт задаётся `counter`/`start`;
/// - `{regex_match}` / `{regex_match:N}` — результат регулярного выражения по
///   полному исходному имени файла (группа 0 или N; нет совпадения → пусто);
/// - `{key}` — произвольное значение из `metadata` (строки);
/// - `{{` и `}}` — экранирование фигурных скобок.
///
/// Неизвестная переменная, незакрытая скобка, неверный формат счётчика или
/// группа regex → [RenameTemplateException].
///
/// Транслитерация (`transliterate: true`) выполняется по ГОСТ 7.79-2000,
/// система Б (упрощённая, без диакритики): `й→j`, `х→x`, `ц→c` перед
/// `и/е/ы/й` и `cz` в остальных случаях, `ч→ch`, `ш→sh`, `щ→shh`,
/// `ъ→```, `ы→y``, `ь→``, `э→e``, `ю→yu`, `я→ya`, `ё→yo`, `ж→zh` (регистр
/// сохраняется; остальные символы не меняются). Результат `render` проходит
/// санитизацию имён Windows (см. [sanitizeFileName]).
abstract final class RenameTemplate {
  static const String _defaultFallbackName = 'file';

  static const Set<int> _cyrillicAfterC = <int>{
    0x0438, // и
    0x0418, // И
    0x0435, // е
    0x0415, // Е
    0x044B, // ы
    0x042B, // Ы
    0x0439, // й
    0x0419, // Й
  };

  /// Транслитерация русского текста по ГОСТ 7.79-2000 (система Б).
  static String transliterate(String input) {
    final runes = input.runes.toList(growable: false);
    final buffer = StringBuffer();
    for (var i = 0; i < runes.length; i++) {
      final rune = runes[i];
      switch (rune) {
        case 0x0410:
          buffer.write('A');
        case 0x0430:
          buffer.write('a');
        case 0x0411:
          buffer.write('B');
        case 0x0431:
          buffer.write('b');
        case 0x0412:
          buffer.write('V');
        case 0x0432:
          buffer.write('v');
        case 0x0413:
          buffer.write('G');
        case 0x0433:
          buffer.write('g');
        case 0x0414:
          buffer.write('D');
        case 0x0434:
          buffer.write('d');
        case 0x0415:
          buffer.write('E');
        case 0x0435:
          buffer.write('e');
        case 0x0401:
          buffer.write('Yo');
        case 0x0451:
          buffer.write('yo');
        case 0x0416:
          buffer.write('Zh');
        case 0x0436:
          buffer.write('zh');
        case 0x0417:
          buffer.write('Z');
        case 0x0437:
          buffer.write('z');
        case 0x0418:
          buffer.write('I');
        case 0x0438:
          buffer.write('i');
        case 0x0419:
          buffer.write('J');
        case 0x0439:
          buffer.write('j');
        case 0x041A:
          buffer.write('K');
        case 0x043A:
          buffer.write('k');
        case 0x041B:
          buffer.write('L');
        case 0x043B:
          buffer.write('l');
        case 0x041C:
          buffer.write('M');
        case 0x043C:
          buffer.write('m');
        case 0x041D:
          buffer.write('N');
        case 0x043D:
          buffer.write('n');
        case 0x041E:
          buffer.write('O');
        case 0x043E:
          buffer.write('o');
        case 0x041F:
          buffer.write('P');
        case 0x043F:
          buffer.write('p');
        case 0x0420:
          buffer.write('R');
        case 0x0440:
          buffer.write('r');
        case 0x0421:
          buffer.write('S');
        case 0x0441:
          buffer.write('s');
        case 0x0422:
          buffer.write('T');
        case 0x0442:
          buffer.write('t');
        case 0x0423:
          buffer.write('U');
        case 0x0443:
          buffer.write('u');
        case 0x0424:
          buffer.write('F');
        case 0x0444:
          buffer.write('f');
        case 0x0425:
          buffer.write('X');
        case 0x0445:
          buffer.write('x');
        case 0x0426:
          // Ц: c перед и/е/ы/й, иначе cz (ГОСТ 7.79-2000, система Б).
          final next = i + 1 < runes.length ? runes[i + 1] : null;
          buffer.write(
            next != null && _cyrillicAfterC.contains(next) ? 'C' : 'Cz',
          );
        case 0x0446:
          final next = i + 1 < runes.length ? runes[i + 1] : null;
          buffer.write(
            next != null && _cyrillicAfterC.contains(next) ? 'c' : 'cz',
          );
        case 0x0427:
          buffer.write('Ch');
        case 0x0447:
          buffer.write('ch');
        case 0x0428:
          buffer.write('Sh');
        case 0x0448:
          buffer.write('sh');
        case 0x0429:
          buffer.write('Shh');
        case 0x0449:
          buffer.write('shh');
        case 0x042A:
        case 0x044A:
          buffer.write('``');
        case 0x042B:
          buffer.write('Y`');
        case 0x044B:
          buffer.write('y`');
        case 0x042C:
        case 0x044C:
          buffer.write('`');
        case 0x042D:
          buffer.write('E`');
        case 0x044D:
          buffer.write('e`');
        case 0x042E:
          buffer.write('Yu');
        case 0x044E:
          buffer.write('yu');
        case 0x042F:
          buffer.write('Ya');
        case 0x044F:
          buffer.write('ya');
        default:
          buffer.writeCharCode(rune);
      }
    }
    return buffer.toString();
  }

  /// Санитизация имени файла для Windows/Android:
  /// - запрещённые `<>:"/\|?*` и управляющие символы заменяются на `_`;
  /// - обрезаются конечные пробелы и точки (в т.ч. `.`/`..` → fallback);
  /// - зарезервированные имена `CON`, `PRN`, `AUX`, `NUL`, `CONIN$`, `CONOUT$`,
  ///   `COM1`…`COM9`, `LPT1`…`LPT9` (без учёта регистра, с расширением или
  ///   без) получают префикс `_`;
  /// - пустой результат заменяется на [fallback].
  static String sanitizeFileName(
    String raw, {
    String fallback = _defaultFallbackName,
  }) {
    final buffer = StringBuffer();
    for (final rune in raw.runes) {
      final forbidden =
          rune < 0x20 ||
          rune == 0x7F ||
          rune == 0x3C || // <
          rune == 0x3E || // >
          rune == 0x3A || // :
          rune == 0x22 || // "
          rune == 0x2F || // /
          rune == 0x5C || // \
          rune == 0x7C || // |
          rune == 0x3F || // ?
          rune == 0x2A; // *
      if (forbidden) {
        buffer.write('_');
      } else {
        buffer.writeCharCode(rune);
      }
    }
    var name = buffer.toString();
    while (name.isNotEmpty && (name.endsWith(' ') || name.endsWith('.'))) {
      name = name.substring(0, name.length - 1);
    }
    if (name.isEmpty) return fallback;
    if (name == '.' || name == '..') return fallback;
    final dotIndex = name.indexOf('.');
    final base = (dotIndex > 0 ? name.substring(0, dotIndex) : name).trim();
    final lowerBase = base.toLowerCase();
    final reserved =
        lowerBase == 'con' ||
        lowerBase == 'prn' ||
        lowerBase == 'aux' ||
        lowerBase == 'nul' ||
        lowerBase == 'conin\$' ||
        lowerBase == 'conout\$' ||
        _reservedNumbered.hasMatch(lowerBase);
    if (reserved) {
      name = '_$name';
    }
    return name;
  }

  static final RegExp _reservedNumbered = RegExp(r'^(com|lpt)[1-9]$');

  /// Рендерит шаблон для одного файла. [originalName] может быть именем или
  /// путём (используется basename). Возвращает санитизированное имя файла.
  static String render(
    String template, {
    required String originalName,
    Map<String, String> metadata = const <String, String>{},
    int counter = 1,
    DateTime? date,
    String? regexPattern,
    bool transliterate = false,
  }) {
    final baseName = p.basename(originalName);
    final split = _splitExtension(baseName);
    final effectiveDate = date ?? DateTime.now();
    RegExp? regex;
    if (regexPattern != null) {
      try {
        regex = RegExp(regexPattern);
      } catch (error) {
        throw RenameTemplateException(
          'Некорректное регулярное выражение «$regexPattern»: $error',
          cause: error,
        );
      }
    }
    RegExpMatch? match;
    var matchComputed = false;
    RegExpMatch? ensureMatch() {
      final pattern = regex;
      if (pattern == null) {
        throw const RenameTemplateException(
          'Для переменной {regex_match} необходимо задать regexPattern.',
        );
      }
      if (!matchComputed) {
        match = pattern.firstMatch(baseName);
        matchComputed = true;
      }
      return match;
    }

    String resolveToken(String token) {
      if (token.isEmpty) {
        throw const RenameTemplateException('Пустая переменная шаблона `{}`.');
      }
      if (token.contains('{')) {
        throw RenameTemplateException(
          'Недопустимая вложенная скобка в переменной «{$token}».',
        );
      }
      final colon = token.indexOf(':');
      final name = colon < 0 ? token : token.substring(0, colon);
      final arg = colon < 0 ? null : token.substring(colon + 1);
      switch (name) {
        case 'orig_name':
          _rejectArgument(name, arg);
          return split.stem;
        case 'orig_filename':
          _rejectArgument(name, arg);
          return baseName;
        case 'ext':
        case 'orig_ext':
          _rejectArgument(name, arg);
          return split.extension;
        case 'date':
          _rejectArgument(name, arg);
          return _formatDate(effectiveDate);
        case 'year':
          _rejectArgument(name, arg);
          return effectiveDate.year.toString().padLeft(4, '0');
        case 'doc_type':
          _rejectArgument(name, arg);
          return metadata['doc_type'] ?? '';
        case 'counter':
          return _formatCounter(counter, arg);
        case 'regex_match':
          final group = _parseRegexGroup(arg);
          final found = ensureMatch();
          if (found == null) return '';
          if (group > found.groupCount) {
            throw RenameTemplateException(
              'Группа $group отсутствует в регулярном выражении '
              '«${regexPattern ?? ''}» (доступно групп: ${found.groupCount}).',
            );
          }
          return found.group(group) ?? '';
        default:
          if (arg != null) {
            throw RenameTemplateException(
              'Переменная «{$name}» не принимает аргумент «:$arg».',
            );
          }
          final value = metadata[name];
          if (value == null) {
            throw RenameTemplateException(
              'Неизвестная переменная шаблона «{$name}».',
            );
          }
          return value;
      }
    }

    final rendered = StringBuffer();
    var i = 0;
    while (i < template.length) {
      final code = template.codeUnitAt(i);
      if (code == 0x7B) {
        if (i + 1 < template.length && template.codeUnitAt(i + 1) == 0x7B) {
          rendered.write('{');
          i += 2;
          continue;
        }
        final close = template.indexOf('}', i + 1);
        if (close < 0) {
          throw RenameTemplateException(
            'Незакрытая переменная шаблона: «${template.substring(i)}».',
          );
        }
        rendered.write(resolveToken(template.substring(i + 1, close)));
        i = close + 1;
        continue;
      }
      if (code == 0x7D) {
        if (i + 1 < template.length && template.codeUnitAt(i + 1) == 0x7D) {
          rendered.write('}');
          i += 2;
          continue;
        }
        throw const RenameTemplateException(
          'Неожиданная закрывающая скобка «}» в шаблоне '
          '(для литерала используйте }}).',
        );
      }
      rendered.writeCharCode(code);
      i++;
    }
    var result = rendered.toString();
    if (transliterate) {
      result = RenameTemplate.transliterate(result);
    }
    return sanitizeFileName(result);
  }

  /// Строит план переименования списка путей. Имена не меняются на диске —
  /// только вычисляются; `counter` начинается с [start] и увеличивается на 1
  /// для каждого входного файла (в порядке [paths]).
  ///
  /// Коллизии (одинаковые новые имена в одном каталоге, имя совпадает с
  /// исходным путём другого файла пакета или с существующим файлом на диске
  /// при `checkExistingFiles: true`) разрешаются суффиксом `_2`, `_3`, …
  /// перед расширением; сравнение имён без учёта регистра (Windows).
  static RenamePlan plan(
    Iterable<String> paths,
    String template, {
    Map<String, String> metadata = const <String, String>{},
    int start = 1,
    bool transliterate = false,
    DateTime? date,
    String? regexPattern,
    bool checkExistingFiles = true,
  }) {
    final pathList = paths.toList(growable: false);
    final effectiveDate = date ?? DateTime.now();
    final originalKeys = <String>{for (final path in pathList) _pathKey(path)};
    final usedTargetKeys = <String>{};
    final items = <RenamePlanItem>[];
    for (var index = 0; index < pathList.length; index++) {
      final originalPath = pathList[index];
      final originalName = p.basename(originalPath);
      if (originalName.isEmpty) {
        throw RenameTemplateException(
          'Путь не указывает на файл: «$originalPath».',
        );
      }
      final directory = p.dirname(originalPath);
      final rawName = render(
        template,
        originalName: originalName,
        metadata: metadata,
        counter: start + index,
        date: effectiveDate,
        regexPattern: regexPattern,
        transliterate: transliterate,
      );
      final baseName = sanitizeFileName(rawName);
      var candidate = baseName;
      var suffix = 2;
      var conflict = false;
      while (true) {
        final targetPath = _joinTarget(directory, candidate);
        final targetKey = _pathKey(targetPath);
        final ownKey = _pathKey(originalPath);
        var collides = usedTargetKeys.contains(targetKey);
        if (!collides && targetKey != ownKey) {
          if (originalKeys.contains(targetKey)) {
            collides = true;
          } else if (checkExistingFiles && _pathExists(targetPath)) {
            collides = true;
          }
        }
        if (!collides) {
          usedTargetKeys.add(targetKey);
          items.add(
            RenamePlanItem(
              originalPath: originalPath,
              newName: candidate,
              targetPath: targetPath,
              conflict: conflict,
            ),
          );
          break;
        }
        conflict = true;
        candidate = _withNumericSuffix(baseName, suffix);
        suffix++;
      }
    }
    return RenamePlan(items: items);
  }

  /// Применяет план к файловой системе. При `dryRun: true` (по умолчанию)
  /// ничего не меняет и возвращает элементы, которые были бы переименованы.
  /// При ошибке выполняет откат уже выполненных переименований и выбрасывает
  /// [RenameTemplateException].
  static List<RenamePlanItem> apply(RenamePlan plan, {bool dryRun = true}) {
    final pending = plan.items
        .where((item) => item.originalPath != item.targetPath)
        .toList(growable: false);
    if (dryRun) return pending;
    final done = <RenamePlanItem>[];
    try {
      for (final item in pending) {
        final sourceType = FileSystemEntity.typeSync(
          item.originalPath,
          followLinks: false,
        );
        if (sourceType == FileSystemEntityType.notFound) {
          throw RenameTemplateException(
            'Исходный файл не найден: «${item.originalPath}».',
          );
        }
        final targetType = FileSystemEntity.typeSync(
          item.targetPath,
          followLinks: false,
        );
        if (targetType != FileSystemEntityType.notFound) {
          throw RenameTemplateException(
            'Целевой путь уже существует: «${item.targetPath}».',
          );
        }
        if (sourceType == FileSystemEntityType.directory) {
          Directory(item.originalPath).renameSync(item.targetPath);
        } else if (sourceType == FileSystemEntityType.link) {
          Link(item.originalPath).renameSync(item.targetPath);
        } else {
          File(item.originalPath).renameSync(item.targetPath);
        }
        done.add(item);
      }
    } catch (error) {
      final rollbackErrors = _rollback(done);
      final rollbackNote = rollbackErrors.isEmpty
          ? ''
          : ' Откат неполон: ${rollbackErrors.join('; ')}.';
      final reason = error is RenameTemplateException
          ? error.message
          : error.toString();
      throw RenameTemplateException(
        'Не удалось выполнить переименование: $reason.$rollbackNote',
        cause: error,
      );
    }
    return done;
  }

  static List<String> _rollback(List<RenamePlanItem> done) {
    final failures = <String>[];
    for (final item in done.reversed) {
      try {
        final type = FileSystemEntity.typeSync(
          item.targetPath,
          followLinks: false,
        );
        if (type == FileSystemEntityType.directory) {
          Directory(item.targetPath).renameSync(item.originalPath);
        } else if (type == FileSystemEntityType.link) {
          Link(item.targetPath).renameSync(item.originalPath);
        } else if (type == FileSystemEntityType.file) {
          File(item.targetPath).renameSync(item.originalPath);
        } else {
          failures.add('${item.targetPath}: не найден для отката');
        }
      } catch (error) {
        failures.add('${item.targetPath}: $error');
      }
    }
    return failures;
  }

  static bool _pathExists(String path) {
    return FileSystemEntity.typeSync(path, followLinks: false) !=
        FileSystemEntityType.notFound;
  }

  static String _pathKey(String path) {
    return p.canonicalize(path).toLowerCase();
  }

  static String _joinTarget(String directory, String name) {
    if (directory.isEmpty || directory == '.') return name;
    return p.join(directory, name);
  }

  static String _withNumericSuffix(String name, int number) {
    final dot = name.lastIndexOf('.');
    if (dot > 0 && dot < name.length - 1) {
      final stem = name.substring(0, dot);
      final ext = name.substring(dot);
      return '${stem}_$number$ext';
    }
    return '${name}_$number';
  }

  static ({String stem, String extension}) _splitExtension(String fileName) {
    final dot = fileName.lastIndexOf('.');
    if (dot <= 0 || dot == fileName.length - 1) {
      return (stem: fileName, extension: '');
    }
    return (
      stem: fileName.substring(0, dot),
      extension: fileName.substring(dot + 1),
    );
  }

  static String _formatDate(DateTime date) {
    final year = date.year.toString().padLeft(4, '0');
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    return '$year-$month-$day';
  }

  static String _formatCounter(int value, String? format) {
    if (format == null || format.isEmpty) {
      return value.toString();
    }
    final match = RegExp(r'^(0?)(\d*)(d?)$').firstMatch(format);
    if (match == null) {
      throw RenameTemplateException(
        'Некорректный формат счётчика «:$format» (примеры: {counter}, '
        '{counter:03d}, {counter:5d}).',
      );
    }
    final zeroPad = match.group(1) == '0';
    final widthText = match.group(2)!;
    final hasD = match.group(3) == 'd';
    final onlyFlags = zeroPad && widthText.isEmpty && !hasD;
    if (widthText.isEmpty && !hasD && !zeroPad) {
      throw RenameTemplateException('Некорректный формат счётчика «:$format».');
    }
    final width = widthText.isEmpty ? 0 : int.parse(widthText);
    if (width > 1000) {
      throw RenameTemplateException(
        'Слишком большая ширина счётчика в формате «:$format» (максимум 1000).',
      );
    }
    if (onlyFlags && width == 0) {
      throw RenameTemplateException('Некорректный формат счётчика «:$format».');
    }
    final text = value.toString();
    if (width == 0) return text;
    if (!zeroPad) {
      return text.padLeft(width, ' ');
    }
    if (text.startsWith('-')) {
      final digits = text.substring(1);
      final padWidth = width > 1 ? width - 1 : 0;
      return '-${digits.padLeft(padWidth, '0')}';
    }
    return text.padLeft(width, '0');
  }

  static int _parseRegexGroup(String? arg) {
    if (arg == null || arg.isEmpty) return 0;
    final parsed = int.tryParse(arg);
    if (parsed == null || parsed < 0) {
      throw RenameTemplateException(
        'Некорректный номер группы regex_match «:$arg» '
        '(ожидается целое число ≥ 0).',
      );
    }
    return parsed;
  }

  static void _rejectArgument(String name, String? arg) {
    if (arg != null) {
      throw RenameTemplateException(
        'Переменная «{$name}» не принимает аргумент «:$arg».',
      );
    }
  }
}
