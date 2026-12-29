import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'archive_engine.dart';

/// Аргумент пароля для 7-Zip CLI.
///
/// Пустой `-p` (без значения) отключает интерактивный запрос пароля: без него
/// `7z` зависает на архивах с зашифрованными заголовками, ожидая ввод из stdin.
String sevenZipPasswordArgument(String? password) {
  if (password == null || password.isEmpty) return '-p';
  return '-p$password';
}

/// Аргументы `7z l -slt` (полный вывод с заголовком и блоками записей).
List<String> buildSevenZipListArgs(File archive, {String? password}) {
  return <String>[
    'l',
    '-slt',
    '-sccUTF-8',
    sevenZipPasswordArgument(password),
    archive.path,
  ];
}

/// Аргументы `7z t` (проверка целостности).
List<String> buildSevenZipTestArgs(File archive, {String? password}) {
  return <String>[
    't',
    '-sccUTF-8',
    sevenZipPasswordArgument(password),
    archive.path,
  ];
}

/// Аргументы `7z x -y` (полная или выборочная распаковка).
List<String> buildSevenZipExtractArgs({
  required String archivePath,
  required String outputDirPath,
  List<String>? entries,
  String? password,
}) {
  if (archivePath.trim().isEmpty) {
    throw const ArchiveException('Не указан путь архива.');
  }
  if (outputDirPath.trim().isEmpty) {
    throw const ArchiveException('Не указан каталог распаковки.');
  }
  final args = <String>[
    'x',
    '-y',
    '-sccUTF-8',
    sevenZipPasswordArgument(password),
    '-o$outputDirPath',
    archivePath,
  ];
  if (entries != null) {
    if (entries.isEmpty) {
      throw const ArchiveException('Не указаны файлы для извлечения.');
    }
    for (final entry in entries) {
      validateArchiveEntryPath(entry);
      args.add(normalizeArchiveSelection(entry));
    }
  }
  return args;
}

/// Аргументы `7z a` для создания архива.
List<String> buildSevenZipCreateArgs({
  required String archivePath,
  required List<String> relativeInputs,
  required ArchiveCreateOptions options,
}) {
  if (archivePath.trim().isEmpty) {
    throw const ArchiveException('Не указан путь архива.');
  }
  if (relativeInputs.isEmpty) {
    throw const ArchiveException('Не указаны файлы для архивации.');
  }
  options.validate();
  if (options.format.supportsSingleFileOnly && relativeInputs.length != 1) {
    throw ArchiveException(
      'Формат ${options.format.displayName} поддерживает архивацию только '
      'одного файла (получено ${relativeInputs.length}).',
    );
  }
  final args = <String>[
    'a',
    '-t${options.format.cliType}',
    '-mx=${options.compressionLevel}',
    '-y',
    '-sccUTF-8',
  ];
  final password = options.password;
  if (password != null) {
    args.add('-p$password');
    if (options.format == ArchiveFormat.zip) {
      args.add('-mem=AES256');
    }
    if (options.format == ArchiveFormat.sevenZip && options.encryptHeaders) {
      args.add('-mhe=on');
    }
  }
  final volume = options.splitVolumeBytes;
  if (volume != null) {
    args.add('-v${volume}b');
  }
  args.add(archivePath);
  args.addAll(relativeInputs);
  return args;
}

/// Нормализует путь внутри архива к виду с прямыми слешами.
String normalizeArchiveEntryPath(String raw) {
  return raw.trim().replaceAll('\\', '/');
}

/// Нормализует путь записи для выборки из архива (без завершающих `/`).
String normalizeArchiveSelection(String raw) {
  var normalized = normalizeArchiveEntryPath(raw);
  while (normalized.length > 1 && normalized.endsWith('/')) {
    normalized = normalized.substring(0, normalized.length - 1);
  }
  return normalized;
}

/// Проверяет путь записи архива на path traversal, абсолютные пути, ADS/`:` и
/// управляющие символы. Бросает [ArchivePathException].
void validateArchiveEntryPath(String rawPath) {
  final raw = rawPath.trim();
  if (raw.isEmpty) {
    throw const ArchivePathException('Пустой путь записи архива.');
  }
  if (raw.contains('\u0000')) {
    throw const ArchivePathException(
      'Путь записи архива содержит управляющий символ NUL.',
    );
  }
  final normalized = raw.replaceAll('\\', '/');
  if (normalized.startsWith('/')) {
    throw ArchivePathException('Абсолютный путь в архиве запрещён: $raw');
  }
  if (RegExp(r'^[A-Za-z]:').hasMatch(normalized)) {
    throw ArchivePathException('Путь с буквой диска в архиве запрещён: $raw');
  }
  if (normalized.contains(':')) {
    throw ArchivePathException(
      'Недопустимый символ «:» в пути записи архива: $raw',
    );
  }
  final segments = normalized.split('/');
  for (final segment in segments) {
    if (segment == '..') {
      throw ArchivePathException(
        'Выход за пределы каталога распаковки запрещён: $raw',
      );
    }
  }
}

/// Возвращает путь распаковки записи [entryPath] внутри [directoryPath] и
/// проверяет, что итоговый путь не выходит за пределы каталога.
String resolveInsideDirectory(String directoryPath, String entryPath) {
  validateArchiveEntryPath(entryPath);
  final normalized = normalizeArchiveEntryPath(entryPath);
  final segments = normalized
      .split('/')
      .where((segment) => segment.isNotEmpty && segment != '.')
      .toList(growable: false);
  if (segments.isEmpty) {
    throw ArchivePathException('Путь записи архива пуст: $entryPath');
  }
  final resolved = p.joinAll(<String>[directoryPath, ...segments]);
  final root = p.normalize(p.absolute(directoryPath));
  final candidate = p.normalize(p.absolute(resolved));
  final rootKey = Platform.isWindows ? root.toLowerCase() : root;
  final candidateKey = Platform.isWindows ? candidate.toLowerCase() : candidate;
  final prefix = rootKey.endsWith(p.separator)
      ? rootKey
      : '$rootKey${p.separator}';
  if (candidateKey != rootKey && !candidateKey.startsWith(prefix)) {
    throw ArchivePathException(
      'Путь выходит за пределы каталога распаковки: $entryPath',
    );
  }
  return resolved;
}

/// План архивации: рабочий каталог и относительные пути входов.
class ArchiveInputPlan {
  const ArchiveInputPlan({
    required this.workingDirectory,
    required this.relativePaths,
  });

  /// Каталог, относительно которого 7-Zip получает пути (чистые имена внутри архива).
  final String workingDirectory;
  final List<String> relativePaths;
}

String _comparablePath(String path) {
  final normalized = p.normalize(p.absolute(path));
  return Platform.isWindows ? normalized.toLowerCase() : normalized;
}

bool _isSameOrInside(String path, String ancestor) {
  final candidate = _comparablePath(path);
  final root = _comparablePath(ancestor);
  if (candidate == root) return true;
  final prefix = root.endsWith(p.separator) ? root : '$root${p.separator}';
  return candidate.startsWith(prefix);
}

String? _commonAncestor(List<String> directories) {
  if (directories.isEmpty) return null;
  var candidate = p.normalize(p.absolute(directories.first));
  while (true) {
    if (directories.every((dir) => _isSameOrInside(dir, candidate))) {
      return candidate;
    }
    final parent = p.dirname(candidate);
    if (parent == candidate) return null;
    candidate = parent;
  }
}

/// Вычисляет общий рабочий каталог и относительные пути для входов 7-Zip с
/// сохранением имён файлов/каталогов внутри архива.
ArchiveInputPlan planArchiveInputs(List<FileSystemEntity> inputs) {
  if (inputs.isEmpty) {
    throw const ArchiveException('Не указаны файлы для архивации.');
  }
  final roots = <String>[];
  final absolutePaths = <String>[];
  for (final entity in inputs) {
    final abs = p.normalize(p.absolute(entity.path));
    if (!FileSystemEntity.isFileSync(abs) &&
        !FileSystemEntity.isDirectorySync(abs)) {
      throw ArchiveException('Входной путь не найден: ${entity.path}');
    }
    absolutePaths.add(abs);
    roots.add(p.dirname(abs));
  }
  final common = _commonAncestor(roots);
  if (common == null) {
    throw const ArchiveException(
      'Входные файлы должны находиться на одном диске.',
    );
  }
  final relatives = <String>[];
  final seen = <String>{};
  for (final abs in absolutePaths) {
    final relative = p.relative(abs, from: common);
    if (relative.isEmpty || relative == '.') {
      throw ArchiveException('Некорректный входной путь: $abs');
    }
    if (relative.startsWith('..')) {
      throw ArchiveException(
        'Не удалось вычислить путь внутри архива для: $abs',
      );
    }
    final key = Platform.isWindows ? relative.toLowerCase() : relative;
    if (!seen.add(key)) {
      throw ArchiveException('Повторяющийся входной путь: $relative');
    }
    relatives.add(relative);
  }
  return ArchiveInputPlan(
    workingDirectory: common,
    relativePaths: List<String>.unmodifiable(relatives),
  );
}

Map<String, String> _parseBlock(Iterable<String> lines) {
  final result = <String, String>{};
  for (final raw in lines) {
    final line = raw.endsWith('\r') ? raw.substring(0, raw.length - 1) : raw;
    if (line.isEmpty) continue;
    // Строки с отступом — продолжение многострочного Comment/описания.
    if (line.startsWith(' ') || line.startsWith('\t')) continue;
    final separator = line.indexOf(' = ');
    if (separator > 0) {
      final key = line.substring(0, separator).trim();
      final value = line.substring(separator + 3).trim();
      if (key.isNotEmpty) result[key] = value;
      continue;
    }
    if (line.endsWith(' =')) {
      final key = line.substring(0, line.length - 2).trim();
      if (key.isNotEmpty) result[key] = '';
      continue;
    }
  }
  return result;
}

DateTime? _parseSevenZipDateTime(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2}) (\d{2}):(\d{2}):(\d{2})')
      .firstMatch(raw.trim());
  if (match == null) return null;
  try {
    return DateTime(
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
      int.parse(match.group(3)!),
      int.parse(match.group(4)!),
      int.parse(match.group(5)!),
      int.parse(match.group(6)!),
    );
  } on FormatException {
    return null;
  }
}

String? _singleStreamName(String? archivePath, String? type) {
  if (archivePath == null || archivePath.isEmpty) return null;
  final base = p.basename(archivePath);
  final lower = base.toLowerCase();
  switch (type) {
    case 'xz':
      if (lower.endsWith('.txz')) {
        return '${base.substring(0, base.length - 4)}.tar';
      }
      if (lower.endsWith('.xz')) return base.substring(0, base.length - 3);
      return base;
    case 'bzip2':
      if (lower.endsWith('.tbz2')) {
        return '${base.substring(0, base.length - 5)}.tar';
      }
      if (lower.endsWith('.tbz')) {
        return '${base.substring(0, base.length - 4)}.tar';
      }
      if (lower.endsWith('.bz2')) return base.substring(0, base.length - 4);
      return base;
    case 'gzip':
      if (lower.endsWith('.tgz')) {
        return '${base.substring(0, base.length - 4)}.tar';
      }
      if (lower.endsWith('.gz')) return base.substring(0, base.length - 3);
      return base;
    case 'zstd':
      if (lower.endsWith('.tar.zst')) {
        return '${base.substring(0, base.length - 8)}.tar';
      }
      if (lower.endsWith('.tar.zstd')) {
        return '${base.substring(0, base.length - 9)}.tar';
      }
      if (lower.endsWith('.tzst')) {
        return '${base.substring(0, base.length - 5)}.tar';
      }
      if (lower.endsWith('.zstd')) return base.substring(0, base.length - 5);
      if (lower.endsWith('.zst')) return base.substring(0, base.length - 4);
      return base;
    default:
      return null;
  }
}

/// Разбирает вывод `7z l -slt -sccUTF-8` (заголовок и блоки записей).
ArchiveListResult parseSevenZipListOutput(
  String output, {
  String? archivePath,
}) {
  final lines = const LineSplitter().convert(output);
  var entryStart = 0;
  Map<String, String>? header;
  final separatorIndex = lines.indexWhere(
    (line) => line.trim().startsWith('----------'),
  );
  if (separatorIndex >= 0) {
    entryStart = separatorIndex + 1;
    header = _parseBlock(
      lines.sublist(0, separatorIndex).where((line) => line.trim().isNotEmpty),
    );
  } else {
    // Возможный вывод с -ba или без заголовка: ищем блок с "Type =" в начале.
    final typeIndex = lines.indexWhere(
      (line) => line.trim().startsWith('Type = '),
    );
    if (typeIndex >= 0) {
      header = _parseBlock(
        lines.sublist(0, typeIndex + 1).where((line) => line.trim().isNotEmpty),
      );
    }
  }
  final headerType = header?['Type']?.trim().toLowerCase();
  final effectiveArchivePath = archivePath ?? header?['Path']?.trim();

  final entries = <ArchiveEntryInfo>[];
  var block = <String>[];

  void flushBlock() {
    if (block.isEmpty) return;
    final map = _parseBlock(block);
    block = <String>[];
    var rawPath = map['Path'];
    if (rawPath == null || rawPath.trim().isEmpty) {
      // XZ/BZIP2 не хранят имя файла (а GZIP может быть без него): 7-Zip
      // выводит только размеры/метод, а имя результата образует от имени архива.
      final hasPayloadInfo =
          map.containsKey('Size') ||
          map.containsKey('Packed Size') ||
          map.containsKey('Method');
      final synthesized = hasPayloadInfo
          ? _singleStreamName(effectiveArchivePath, headerType)
          : null;
      if (synthesized == null) return;
      rawPath = synthesized;
    }
    final path = normalizeArchiveEntryPath(rawPath);
    final attributes = map['Attributes']?.trim();
    final folder = map['Folder']?.trim() == '+';
    final mode = map['Mode']?.trim();
    final isDirectory =
        folder ||
        (attributes != null &&
            attributes.isNotEmpty &&
            attributes[0].toUpperCase() == 'D') ||
        (mode != null &&
            mode.isNotEmpty &&
            (mode[0].toLowerCase() == 'd' || mode[0] == 'D'));
    // 7-Zip 26.06 выводит ссылки в полях «Symbolic Link»/«Hard Link»,
    // 7-Zip 9.20 — в «Link», 26.06 — «Symbolic Link»/«Hard Link»;
    // учитываем все варианты и режимы Unix.
    final legacyLink = map['Link']?.trim() ?? '';
    final symbolicLink = map['Symbolic Link']?.trim() ?? '';
    final hardLink = map['Hard Link']?.trim() ?? '';
    final link = symbolicLink.isNotEmpty
        ? symbolicLink
        : (hardLink.isNotEmpty ? hardLink : legacyLink);
    final isSymlink =
        !isDirectory &&
        ((attributes != null &&
                attributes.isNotEmpty &&
                attributes[0].toLowerCase() == 'l') ||
            (mode != null && mode.isNotEmpty && mode[0].toLowerCase() == 'l') ||
            link.isNotEmpty);
    final encrypted = map['Encrypted']?.trim() == '+';
    final sizeRaw = map['Size']?.trim() ?? '';
    final parsedSize = int.tryParse(sizeRaw) ?? 0;
    final packedRaw = map['Packed Size']?.trim() ?? '';
    final packedSize = packedRaw.isEmpty ? null : int.tryParse(packedRaw);
    final crcRaw = map['CRC']?.trim() ?? '';
    final methodRaw = map['Method']?.trim() ?? '';
    entries.add(
      ArchiveEntryInfo(
        path: path,
        isDirectory: isDirectory,
        size: isDirectory ? 0 : parsedSize,
        packedSize: packedSize,
        encrypted: encrypted,
        isSymlink: isSymlink,
        attributes: (attributes == null || attributes.isEmpty)
            ? null
            : attributes,
        method: methodRaw.isEmpty ? null : methodRaw,
        modified: _parseSevenZipDateTime(map['Modified']),
        crc: crcRaw.isEmpty ? null : crcRaw,
      ),
    );
  }

  for (var i = entryStart; i < lines.length; i++) {
    final line = lines[i];
    if (line.trim().isEmpty) {
      flushBlock();
      continue;
    }
    block.add(line);
  }
  flushBlock();

  final physicalRaw = header?['Physical Size']?.trim() ?? '';
  final headerMethod = header?['Method']?.trim() ?? '';
  return ArchiveListResult(
    entries: List<ArchiveEntryInfo>.unmodifiable(entries),
    formatType: (header?['Type']?.trim().isEmpty ?? true)
        ? null
        : header?['Type']?.trim(),
    physicalSize: int.tryParse(physicalRaw),
    method: headerMethod.isEmpty ? null : headerMethod,
    solid: header?['Solid']?.trim() == '+',
    archivePath: archivePath ?? header?['Path']?.trim(),
  );
}
