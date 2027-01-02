import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/thumbs/thumbnail_service.dart';
import '../../engines/sidecar/sidecar_paths.dart';

/// Версия CLI миниатюр (совпадает с версией приложения).
const String twctlVersion = '0.1.0';

/// Коды возврата `twctl`.
abstract final class TwctlExitCode {
  /// Успешное выполнение.
  static const int ok = 0;

  /// Ошибка чтения/записи файла, отсутствие компонента или сбой утилиты.
  static const int failure = 1;

  /// Неверные аргументы командной строки.
  static const int usage = 2;
}

/// Разобранная команда `twctl`.
sealed class TwctlCommand {
  const TwctlCommand();
}

class TwctlHelpCommand extends TwctlCommand {
  const TwctlHelpCommand();
}

class TwctlVersionCommand extends TwctlCommand {
  const TwctlVersionCommand();
}

class TwctlThumbsCommand extends TwctlCommand {
  const TwctlThumbsCommand({
    required this.files,
    required this.outDir,
    required this.size,
    required this.format,
  });

  final List<String> files;
  final String outDir;
  final int size;
  final String format;
}

class TwctlInfoCommand extends TwctlCommand {
  const TwctlInfoCommand({required this.files});

  final List<String> files;
}

const String _twctlHelpText =
    '''
twctl — миниатюры и сведения о файлах OmniForge $twctlVersion

Использование:
  twctl thumbs <файлы...> --out <каталог> [--size 256] [--format png|webp]
  twctl info <файлы...>
  twctl --version
  twctl --help

Команды:
  thumbs   создать миниатюры: изображения (встроенно), PDF (mutool),
           видео (ffmpeg); офисные документы пропускаются с сообщением
  info     показать формат, размер и размеры (страницы PDF, кадр видео)

Опции thumbs:
  --out <dir>       каталог результатов (обязательно)
  --size <N>        максимальная сторона миниатюры, 16..1024 (по умолчанию 256)
  --format <fmt>    png или webp (по умолчанию png)

Коды выхода: 0 — успех; 1 — ошибка файла/утилиты; 2 — неверные аргументы.''';

/// Разбирает аргументы `twctl` без обращения к файловой системе.
///
/// Бросает [FormatException] при неверной команде, неизвестном флаге,
/// отсутствии значения или недопустимых параметрах.
TwctlCommand parseTwctlArgs(List<String> args) {
  if (args.isEmpty) {
    throw const FormatException(
      'Не указана команда (thumbs, info, --help, --version).',
    );
  }
  if (args.contains('--help') || args.contains('-h')) {
    return const TwctlHelpCommand();
  }
  if (args.length == 1 &&
      (args.first == '--version' || args.first == 'version')) {
    return const TwctlVersionCommand();
  }
  final command = args.first.trim().toLowerCase();
  final rest = args.sublist(1);
  switch (command) {
    case 'thumbs':
      return _parseThumbs(rest);
    case 'info':
      return _parseInfo(rest);
    default:
      throw FormatException(
        'Неизвестная команда «${args.first}». Используйте --help для справки.',
      );
  }
}

TwctlThumbsCommand _parseThumbs(List<String> args) {
  final files = <String>[];
  String? outDir;
  var size = twctlDefaultThumbnailSize;
  var format = 'png';
  var positionalOnly = false;
  var index = 0;
  while (index < args.length) {
    final token = args[index];
    if (!positionalOnly && token == '--') {
      positionalOnly = true;
      index++;
      continue;
    }
    if (!positionalOnly &&
        (token == '--out' ||
            token == '--size' ||
            token == '--format' ||
            token.startsWith('--out=') ||
            token.startsWith('--size=') ||
            token.startsWith('--format='))) {
      final eq = token.indexOf('=');
      final name = eq > 0 ? token.substring(0, eq) : token;
      final String value;
      if (eq > 0) {
        value = token.substring(eq + 1);
        index++;
      } else {
        if (index + 1 >= args.length) {
          throw FormatException('Флаг $name требует значение.');
        }
        value = args[index + 1];
        index += 2;
      }
      final trimmed = value.trim();
      if (trimmed.isEmpty) {
        throw FormatException('Флаг $name требует значение.');
      }
      switch (name) {
        case '--out':
          outDir = trimmed;
        case '--size':
          final parsed = int.tryParse(trimmed);
          if (parsed == null) {
            throw FormatException(
              'Размер миниатюры должен быть целым числом: «$trimmed».',
            );
          }
          try {
            size = validateThumbnailSize(parsed);
          } on ThumbnailException catch (error) {
            throw FormatException(error.message);
          }
        case '--format':
          try {
            format = normalizeThumbnailFormat(trimmed);
          } on ThumbnailException catch (error) {
            throw FormatException(error.message);
          }
      }
      continue;
    }
    if (!positionalOnly && token.startsWith('-') && token != '-') {
      throw FormatException(
        'Неизвестный флаг «$token». Используйте --help для справки.',
      );
    }
    final trimmed = token.trim();
    if (trimmed.isNotEmpty) files.add(trimmed);
    index++;
  }
  if (outDir == null) {
    throw const FormatException('Не указан каталог результатов (--out <dir>).');
  }
  if (files.isEmpty) {
    throw const FormatException('Не указаны входные файлы для thumbs.');
  }
  return TwctlThumbsCommand(
    files: List<String>.unmodifiable(files),
    outDir: outDir,
    size: size,
    format: format,
  );
}

TwctlInfoCommand _parseInfo(List<String> args) {
  final files = <String>[];
  var positionalOnly = false;
  var index = 0;
  while (index < args.length) {
    final token = args[index];
    if (!positionalOnly && token == '--') {
      positionalOnly = true;
      index++;
      continue;
    }
    if (!positionalOnly && token.startsWith('-') && token != '-') {
      throw FormatException(
        'Неизвестный флаг «$token». Используйте --help для справки.',
      );
    }
    final trimmed = token.trim();
    if (trimmed.isNotEmpty) files.add(trimmed);
    index++;
  }
  if (files.isEmpty) {
    throw const FormatException('Не указаны файлы для info.');
  }
  return TwctlInfoCommand(files: List<String>.unmodifiable(files));
}

/// Запускает CLI `twctl`.
///
/// [args] — аргументы без имени исполняемого файла. [stdout] и [stderr] —
/// потоки вывода; [sidecarPaths] инъектируется для тестов (поиск `mutool`,
/// `ffmpeg`, `ffprobe`). Возвращает код возврата [TwctlExitCode].
Future<int> runTwctl(
  List<String> args, {
  required StringSink stdout,
  required StringSink stderr,
  SidecarPaths? sidecarPaths,
}) async {
  final TwctlCommand command;
  try {
    command = parseTwctlArgs(args);
  } on FormatException catch (error) {
    stderr.writeln('Ошибка: ${error.message}');
    stderr.writeln('Используйте --help для справки.');
    return TwctlExitCode.usage;
  }
  switch (command) {
    case TwctlHelpCommand():
      stdout.writeln(_twctlHelpText);
      return TwctlExitCode.ok;
    case TwctlVersionCommand():
      stdout.writeln('twctl $twctlVersion');
      return TwctlExitCode.ok;
    case TwctlThumbsCommand():
      return _runThumbs(command, stdout, stderr, sidecarPaths);
    case TwctlInfoCommand():
      return _runInfo(command, stdout, stderr, sidecarPaths);
  }
}

Future<int> _runInfo(
  TwctlInfoCommand command,
  StringSink stdout,
  StringSink stderr,
  SidecarPaths? sidecarPaths,
) async {
  var failures = 0;
  for (final path in command.files) {
    try {
      final info = await inspectThumbnailSource(
        path,
        sidecarPaths: sidecarPaths,
      );
      stdout.write(_formatInspection(info));
    } on ThumbnailException catch (error) {
      stderr.writeln('Ошибка: ${p.basename(path)}: ${error.message}');
      failures++;
    } on Object catch (error) {
      stderr.writeln('Ошибка: ${p.basename(path)}: ${error.runtimeType}');
      failures++;
    }
  }
  return failures == 0 ? TwctlExitCode.ok : TwctlExitCode.failure;
}

String _formatInspection(ThumbnailInspection info) {
  final buffer = StringBuffer()
    ..writeln('Файл: ${info.path}')
    ..writeln('  Тип: ${_kindLabel(info.kind)} (${info.format})')
    ..writeln('  Размер: ${_formatBytes(info.sizeBytes)}');
  if (info.width != null && info.height != null) {
    buffer.writeln('  Размеры: ${info.width}×${info.height}');
  }
  if (info.pageCount != null) {
    buffer.writeln('  Страниц: ${info.pageCount}');
  }
  if (info.durationSeconds != null) {
    buffer.writeln(
      '  Длительность: ${info.durationSeconds!.toStringAsFixed(2)} с',
    );
  }
  final note = info.note;
  if (note != null && note.isNotEmpty) {
    buffer.writeln('  Примечание: $note');
  }
  return buffer.toString();
}

String _kindLabel(ThumbnailKind kind) {
  switch (kind) {
    case ThumbnailKind.image:
      return 'изображение';
    case ThumbnailKind.pdf:
      return 'PDF';
    case ThumbnailKind.video:
      return 'видео';
    case ThumbnailKind.office:
      return 'документ';
    case ThumbnailKind.unknown:
      return 'файл';
  }
}

Future<int> _runThumbs(
  TwctlThumbsCommand command,
  StringSink stdout,
  StringSink stderr,
  SidecarPaths? sidecarPaths,
) async {
  final outDir = Directory(p.normalize(p.absolute(command.outDir)));
  try {
    await outDir.create(recursive: true);
  } on FileSystemException catch (error) {
    stderr.writeln(
      'Ошибка: не удалось создать каталог «${command.outDir}»: '
      '${error.message}',
    );
    return TwctlExitCode.failure;
  }
  final usedNames = <String>{};
  var created = 0;
  var skipped = 0;
  var failed = 0;
  for (final path in command.files) {
    var candidate = p.basenameWithoutExtension(path).trim().isEmpty
        ? 'thumbnail'
        : p.basenameWithoutExtension(path).trim();
    final baseCandidate = candidate;
    var suffix = 1;
    while (!usedNames.add(candidate.toLowerCase())) {
      suffix++;
      candidate = '$baseCandidate-$suffix';
    }
    try {
      final outcome = await generateThumbnail(
        path,
        outputDirectory: outDir.path,
        size: command.size,
        format: command.format,
        sidecarPaths: sidecarPaths,
        outputName: candidate,
      );
      if (outcome.skipped) {
        skipped++;
        stdout.writeln(
          'ПРОПУСК ${p.basename(path)}: ${outcome.message ?? 'не поддерживается'}',
        );
      } else {
        created++;
        stdout.writeln(
          'OK ${p.basename(path)} -> ${outcome.outputPath} '
          '(${outcome.width}×${outcome.height})',
        );
      }
    } on ThumbnailException catch (error) {
      failed++;
      stderr.writeln('Ошибка: ${p.basename(path)}: ${error.message}');
    } on Object catch (error) {
      failed++;
      stderr.writeln('Ошибка: ${p.basename(path)}: ${error.runtimeType}');
    }
  }
  stdout.writeln(
    'Готово: создано $created, пропущено $skipped, ошибок $failed.',
  );
  if (failed > 0) {
    return TwctlExitCode.failure;
  }
  if (created == 0) {
    stderr.writeln('Не удалось создать ни одной миниатюры.');
    return TwctlExitCode.failure;
  }
  return TwctlExitCode.ok;
}

String _formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes Б';
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} КБ';
  }
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} МБ';
}
