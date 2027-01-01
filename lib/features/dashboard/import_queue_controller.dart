import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../core/logging/app_logger.dart';
import '../../core/providers.dart';
import '../../core/storage/app_database.dart';
import 'recent_files_provider.dart';

/// Элемент рабочей области (файл или папка, добавленные пользователем).
class ImportItem {
  const ImportItem({
    required this.path,
    required this.name,
    required this.sizeBytes,
    required this.kindKey,
    this.isDirectory = false,
  });

  final String path;
  final String name;
  final int sizeBytes;

  /// Ключ локализации вида: `dashboard.kind.pdf`, `dashboard.kind.image`, ...
  final String kindKey;
  final bool isDirectory;
}

/// Классификация файла по расширению для отображения в рабочей области.
String kindKeyForPath(String path, {bool isDirectory = false}) {
  if (isDirectory) return 'dashboard.kind.folder';
  final ext = p.extension(path).toLowerCase();
  const image = <String>{
    '.jpg',
    '.jpeg',
    '.png',
    '.webp',
    '.bmp',
    '.gif',
    '.tif',
    '.tiff',
    '.avif',
    '.heic',
    '.heif',
    '.jxl',
    '.svg',
    '.ico',
    '.dng',
    '.cr2',
    '.nef',
    '.arw',
  };
  const pdf = <String>{'.pdf'};
  const document = <String>{
    '.doc',
    '.docx',
    '.odt',
    '.rtf',
    '.dotx',
    '.wps',
    '.xls',
    '.xlsx',
    '.ods',
    '.csv',
    '.tsv',
    '.ppt',
    '.pptx',
    '.odp',
    '.djvu',
    '.epub',
    '.fb2',
    '.mobi',
    '.azw3',
    '.cbz',
    '.cbr',
    '.eml',
    '.msg',
    '.vcf',
    '.ics',
  };
  const archive = <String>{
    '.zip',
    '.7z',
    '.rar',
    '.tar',
    '.gz',
    '.bz2',
    '.xz',
    '.zst',
  };
  const media = <String>{
    '.mp4',
    '.mkv',
    '.mov',
    '.webm',
    '.avi',
    '.mp3',
    '.wav',
    '.flac',
    '.m4a',
    '.aac',
    '.ogg',
    '.opus',
  };
  const text = <String>{
    '.txt',
    '.md',
    '.log',
    '.xml',
    '.json',
    '.yaml',
    '.yml',
    '.toml',
    '.ini',
    '.tex',
    '.srt',
    '.vtt',
    '.html',
    '.htm',
    '.mhtml',
  };
  if (pdf.contains(ext)) return 'dashboard.kind.pdf';
  if (image.contains(ext)) return 'dashboard.kind.image';
  if (document.contains(ext)) return 'dashboard.kind.document';
  if (archive.contains(ext)) return 'dashboard.kind.archive';
  if (media.contains(ext)) {
    const audio = <String>{
      '.mp3',
      '.wav',
      '.flac',
      '.m4a',
      '.aac',
      '.ogg',
      '.opus',
    };
    return audio.contains(ext)
        ? 'dashboard.kind.audio'
        : 'dashboard.kind.media';
  }
  if (text.contains(ext)) return 'dashboard.kind.text';
  return 'dashboard.kind.other';
}

class _RecentInput {
  const _RecentInput({
    required this.path,
    required this.name,
    required this.sizeBytes,
    required this.kind,
  });

  final String path;
  final String name;
  final int sizeBytes;
  final String kind;
}

/// Очередь импорта рабочей области (файлы/папки, добавленные drag-and-drop,
/// через диалог выбора или Share Intent).
///
/// Добавленные пользователем файлы и папки сохраняются в таблицу
/// `recent_files` (`AppDatabase.recordRecentFile`) для панели «Недавние
/// файлы». Явное удаление элемента из очереди убирает его и из недавних.
class ImportQueueController extends Notifier<List<ImportItem>> {
  static const int maxItems = 5000;
  static const int maxDirectoryDepth = 12;

  @override
  List<ImportItem> build() => const <ImportItem>[];

  /// Добавляет файлы и рекурсивно раскрывает каталоги. Возвращает число
  /// добавленных элементов.
  Future<int> addPaths(Iterable<String> paths) async {
    final next = List<ImportItem>.of(state);
    final known = next.map((item) => item.path).toSet();
    final recentInputs = <_RecentInput>[];
    var added = 0;
    for (final rawPath in paths) {
      if (next.length >= maxItems) break;
      final normalized = p.normalize(rawPath);
      final type = await FileSystemEntity.type(normalized, followLinks: false);
      if (type == FileSystemEntityType.notFound) continue;
      if (type == FileSystemEntityType.directory) {
        final dir = Directory(normalized);
        recentInputs.add(
          _RecentInput(
            path: normalized,
            name: p.basename(normalized),
            sizeBytes: 0,
            kind: kindKeyForPath(normalized, isDirectory: true),
          ),
        );
        if (!known.contains(normalized)) {
          next.add(
            ImportItem(
              path: normalized,
              name: p.basename(normalized),
              sizeBytes: 0,
              kindKey: kindKeyForPath(normalized, isDirectory: true),
              isDirectory: true,
            ),
          );
          known.add(normalized);
          added++;
        }
        final files = await _expandDirectory(dir);
        for (final file in files) {
          if (next.length >= maxItems) break;
          if (known.contains(file.path)) continue;
          final size = await file.length();
          next.add(
            ImportItem(
              path: file.path,
              name: p.basename(file.path),
              sizeBytes: size,
              kindKey: kindKeyForPath(file.path),
            ),
          );
          known.add(file.path);
          added++;
        }
      } else if (type == FileSystemEntityType.file) {
        final file = File(normalized);
        final size = await file.length();
        recentInputs.add(
          _RecentInput(
            path: normalized,
            name: p.basename(normalized),
            sizeBytes: size,
            kind: kindKeyForPath(normalized),
          ),
        );
        if (known.contains(normalized)) continue;
        next.add(
          ImportItem(
            path: normalized,
            name: p.basename(normalized),
            sizeBytes: size,
            kindKey: kindKeyForPath(normalized),
          ),
        );
        known.add(normalized);
        added++;
      }
    }
    if (added > 0) {
      state = List<ImportItem>.unmodifiable(next);
    }
    await _recordRecentInputs(recentInputs);
    return added;
  }

  /// Убирает элемент по индексу и исключает его из недавних файлов.
  void removeAt(int index) {
    if (index < 0 || index >= state.length) return;
    final removed = state[index];
    final next = List<ImportItem>.of(state)..removeAt(index);
    state = List<ImportItem>.unmodifiable(next);
    ref.read(hiddenRecentFilesProvider.notifier).hide(removed.path);
    unawaited(_forgetRecentInput(removed.path));
  }

  /// Убирает элементы с указанными путями (без изменения списка недавних).
  void removePaths(Iterable<String> paths) {
    final targets = paths.toSet();
    if (targets.isEmpty) return;
    final next = state
        .where((item) => !targets.contains(item.path))
        .toList(growable: false);
    if (next.length == state.length) return;
    state = List<ImportItem>.unmodifiable(next);
  }

  void clear() {
    state = const <ImportItem>[];
  }

  AppDatabase? _readyDatabase() {
    return ref.read(databaseProvider).asData?.value;
  }

  Future<void> _recordRecentInputs(List<_RecentInput> inputs) async {
    if (inputs.isEmpty) return;
    final hidden = ref.read(hiddenRecentFilesProvider.notifier);
    for (final input in inputs) {
      hidden.unhide(input.path);
    }
    final database = _readyDatabase();
    if (database == null) return;
    try {
      for (final input in inputs) {
        await database.recordRecentFile(
          path: input.path,
          name: input.name,
          sizeBytes: input.sizeBytes,
          kind: input.kind,
        );
      }
      ref.invalidate(recentFilesProvider);
    } on Object catch (error) {
      AppLogger.debug(
        'dashboard',
        'Не удалось сохранить недавние файлы: $error',
      );
    }
  }

  Future<void> _forgetRecentInput(String path) async {
    final database = _readyDatabase();
    if (database == null) return;
    try {
      await database.removeRecentFile(path);
      ref.invalidate(recentFilesProvider);
    } on Object catch (error) {
      AppLogger.debug(
        'dashboard',
        'Не удалось убрать файл из недавних: $error',
      );
    }
  }

  Future<List<File>> _expandDirectory(Directory root) async {
    final files = <File>[];
    final rootPath = root.path;
    try {
      await for (final entity in root.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is! File) continue;
        final relative = p.relative(entity.path, from: rootPath);
        final depth = p.split(relative).length;
        if (depth > maxDirectoryDepth) continue;
        final name = p.basename(entity.path);
        if (name.startsWith('.')) continue;
        files.add(entity);
        if (files.length >= maxItems) break;
      }
    } on FileSystemException {
      // Каталог может быть недоступен (права) — пропускаем его содержимое.
    }
    files.sort((a, b) => a.path.compareTo(b.path));
    return files;
  }
}

final importQueueProvider =
    NotifierProvider<ImportQueueController, List<ImportItem>>(
      ImportQueueController.new,
    );
