import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../error/app_exception.dart';
import '../logging/app_logger.dart';

/// Изолированное рабочее пространство одного задания внутри `.omniforge/temp/`.
class JobWorkspace {
  JobWorkspace._(this.jobId, this.rootDir);

  final String jobId;
  final Directory rootDir;

  Directory get inputDir => Directory(p.join(rootDir.path, 'input'));
  Directory get workDir => Directory(p.join(rootDir.path, 'work'));
  Directory get outputDir => Directory(p.join(rootDir.path, 'output'));

  /// Возвращает путь внутри [base], отклоняя `..` и абсолютные пути.
  String resolveInside(Directory base, String relative) {
    if (relative.startsWith('/') ||
        relative.startsWith(r'\') ||
        RegExp(r'^[A-Za-z]:').hasMatch(relative)) {
      throw TempFileException('Абсолютный путь запрещён: $relative');
    }
    final parts = p.split(relative);
    if (parts.any((part) => part == '..')) {
      throw TempFileException('Выход за пределы рабочего каталога: $relative');
    }
    return p.joinAll(<String>[base.path, ...parts]);
  }
}

/// Менеджер временных файлов с принципом «Чистый след».
///
/// Все промежуточные результаты создаются в `<temp>/.omniforge/temp/<jobId>/`,
/// переносятся в целевой каталог атомарно только после проверки SHA-256,
/// а затем каталог задания затирается и удаляется.
class TempFileManager {
  TempFileManager(
    this.rootDir, {
    this.uuid = const Uuid(),
    Iterable<String> protectedNames = const <String>[],
  }) : protectedNames = Set<String>.unmodifiable(<String>{
         ...defaultProtectedNames,
         ...protectedNames
             .map((name) => name.trim())
             .where((name) => name.isNotEmpty),
       });

  /// Имена подкаталогов [rootDir], которые всегда защищены от [sweepStale]:
  /// загрузки локального API и скачанные обновления.
  static const Set<String> defaultProtectedNames = <String>{
    'api_uploads',
    'updates',
  };

  /// Корневой каталог временных файлов (`.omniforge/temp` в системном temp).
  final Directory rootDir;
  final Uuid uuid;

  /// Защищённые подкаталоги [rootDir] (включая [defaultProtectedNames]).
  final Set<String> protectedNames;

  final Set<String> _activeJobIds = <String>{};

  /// Идентификаторы заданий, созданных через [createJob] и ещё не снятых с
  /// учёта [wipeJob] или [releaseActiveJob].
  Set<String> get activeJobIds => Set<String>.unmodifiable(_activeJobIds);

  /// Явно помечает каталог задания как активный (защищён от [sweepStale]).
  void markActiveJob(String jobId) {
    if (jobId.trim().isEmpty) return;
    _activeJobIds.add(_sanitizeId(jobId));
  }

  /// Снимает защиту активного задания.
  void releaseActiveJob(String jobId) {
    if (jobId.trim().isEmpty) return;
    _activeJobIds.remove(_sanitizeId(jobId));
  }

  Future<JobWorkspace> createJob(String jobId, {bool reuse = false}) async {
    final safeId = _sanitizeId(jobId);
    final dir = Directory(p.join(rootDir.path, safeId));
    if (await dir.exists()) {
      if (!reuse) {
        await _deleteQuietly(dir);
      }
    }
    final workspace = JobWorkspace._(safeId, dir);
    await workspace.inputDir.create(recursive: true);
    await workspace.workDir.create(recursive: true);
    await workspace.outputDir.create(recursive: true);
    _activeJobIds.add(safeId);
    return workspace;
  }

  /// Удаляет все следы прошлых запусков (вызывается при холодном старте).
  ///
  /// Активные каталоги заданий (созданные через [createJob] и переданные в
  /// [activeJobs]) и защищённые подкаталоги ([protectedNames],
  /// [defaultProtectedNames] — `api_uploads`, `updates`) не затрагиваются
  /// вместе со всем содержимым.
  Future<int> sweepStale({
    Iterable<String> activeJobs = const <String>[],
    Iterable<String> protectedNames = const <String>[],
  }) async {
    if (!await rootDir.exists()) {
      await rootDir.create(recursive: true);
      return 0;
    }
    final protectedKeys = <String>{
      for (final name in <String>[...this.protectedNames, ...protectedNames])
        if (name.trim().isNotEmpty) _nameKey(name.trim()),
    };
    final activeKeys = <String>{
      for (final id in <String>[..._activeJobIds, ...activeJobs])
        if (id.trim().isNotEmpty) _nameKey(_sanitizeId(id.trim())),
    };
    var removed = 0;
    await for (final entity in rootDir.list(followLinks: false)) {
      final name = p.basename(entity.path);
      final key = _nameKey(name);
      if (entity is Directory) {
        if (protectedKeys.contains(key) || activeKeys.contains(key)) continue;
      }
      try {
        if (entity is Directory) {
          await _shredAndDelete(entity);
        } else if (entity is File) {
          await shredFile(entity);
        } else if (entity is Link) {
          await entity.delete();
        }
        removed++;
      } on Object catch (error) {
        AppLogger.warn('temp', 'Не удалось очистить $name: $error');
      }
    }
    return removed;
  }

  /// SHA-256 файла (потоково, без загрузки в память).
  Future<String> sha256OfFile(File file) async {
    if (!await file.exists()) {
      throw TempFileException(
        'Файл не найден для вычисления SHA-256: ${file.path}',
      );
    }
    final digest = await sha256.bind(file.openRead()).first;
    return digest.toString();
  }

  /// Проверяет целостность файла и атомарно переносит его в [targetPath].
  ///
  /// Если [expectedSha256] задан и не совпадает с фактическим — перенос не
  /// выполняется, выбрасывается [TempFileException]. При [overwrite] = false
  /// существующий целевой файл не перезаписывается.
  Future<String> commitFile({
    required File stagedFile,
    required String targetPath,
    String? expectedSha256,
    bool overwrite = false,
    void Function(String stage)? onStage,
  }) async {
    if (!await stagedFile.exists()) {
      throw TempFileException(
        'Промежуточный файл не найден: ${stagedFile.path}',
      );
    }
    onStage?.call('Проверка SHA-256');
    final actualSha = await sha256OfFile(stagedFile);
    if (expectedSha256 != null &&
        expectedSha256.toLowerCase() != actualSha.toLowerCase()) {
      throw TempFileException(
        'Контрольная сумма результата не совпала: ожидалось $expectedSha256, получено $actualSha',
      );
    }

    final target = File(targetPath);
    await target.parent.create(recursive: true);
    if (await target.exists() && !overwrite) {
      throw TempFileException('Целевой файл уже существует: $targetPath');
    }

    onStage?.call('Атомарный перенос результата');
    try {
      await stagedFile.rename(targetPath);
    } on FileSystemException {
      // Другой том: копируем во временный файл рядом с целью и переименовываем.
      final tempTarget = File('$targetPath.tmp_${uuid.v4()}');
      try {
        await stagedFile.copy(tempTarget.path);
        await tempTarget.rename(targetPath);
      } finally {
        if (await tempTarget.exists()) {
          await _deleteQuietly(tempTarget);
        }
        if (await stagedFile.exists()) {
          await shredFile(stagedFile);
        }
      }
    }
    return targetPath;
  }

  /// Атомарно записывает текстовый файл (например, sidecar `.omniforge.json`).
  Future<String> writeTextAtomically({
    required String targetPath,
    required String contents,
    bool overwrite = true,
  }) async {
    final target = File(targetPath);
    await target.parent.create(recursive: true);
    if (!overwrite && await target.exists()) {
      throw TempFileException('Целевой файл уже существует: $targetPath');
    }
    final temp = File('$targetPath.tmp_${uuid.v4()}');
    try {
      await temp.writeAsString(contents, flush: true);
      await temp.rename(targetPath);
    } finally {
      if (await temp.exists()) {
        await _deleteQuietly(temp);
      }
    }
    return targetPath;
  }

  /// Затирает и удаляет каталог задания (вызывать в `finally`).
  Future<void> wipeJob(JobWorkspace workspace) async {
    try {
      if (await workspace.rootDir.exists()) {
        await _shredAndDelete(workspace.rootDir);
      }
    } finally {
      _activeJobIds.remove(workspace.jobId);
    }
  }

  /// Затирает файл нулями (best-effort, без гарантии на журналируемых ФС) и удаляет его.
  Future<void> shredFile(File file) async {
    if (!await file.exists()) return;
    try {
      final length = await file.length();
      if (length > 0) {
        final raf = await file.open(mode: FileMode.append);
        try {
          final zeros = Uint8List(1024 * 1024);
          var remaining = length;
          while (remaining > 0) {
            final chunk = remaining > zeros.length ? zeros.length : remaining;
            await raf.writeFrom(zeros, 0, chunk);
            remaining -= chunk;
          }
          await raf.flush();
        } finally {
          await raf.close();
        }
      }
    } on Object catch (error) {
      AppLogger.debug(
        'temp',
        'Затирание ${p.basename(file.path)} не удалось: $error',
      );
    }
    await _deleteQuietly(file);
  }

  Future<void> _shredAndDelete(Directory dir) async {
    if (!await dir.exists()) return;
    final entities = await dir.list(followLinks: false).toList();
    for (final entity in entities) {
      if (entity is Directory) {
        await _shredAndDelete(entity);
      } else if (entity is File) {
        await shredFile(entity);
      } else if (entity is Link) {
        await entity.delete();
      }
    }
    await _deleteQuietly(dir);
  }

  Future<void> _deleteQuietly(FileSystemEntity entity) async {
    try {
      if (await entity.exists()) {
        await entity.delete(recursive: entity is Directory);
      }
    } on Object catch (error) {
      AppLogger.debug('temp', 'Удаление ${entity.path}: $error');
    }
  }

  String _nameKey(String name) =>
      Platform.isWindows ? name.toLowerCase() : name;

  String _sanitizeId(String jobId) {
    final sanitized = jobId.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    if (sanitized.isEmpty || sanitized == '.' || sanitized == '..') {
      return 'job_${uuid.v4()}';
    }
    return sanitized;
  }
}
