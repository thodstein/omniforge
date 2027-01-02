import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

import '../storage/app_database.dart';

/// Тип файла в библиотеке.
enum LibraryKind {
  pdf('pdf'),
  image('image'),
  text('text'),
  office('office'),
  other('other');

  const LibraryKind(this.wireName);

  final String wireName;

  static LibraryKind? tryParse(String? raw) {
    final value = (raw ?? '').trim().toLowerCase();
    for (final kind in LibraryKind.values) {
      if (kind.wireName == value || kind.name == value) return kind;
    }
    return null;
  }
}

/// Источник записи библиотеки.
enum LibrarySource { recentJob, recentFile, ocrDoc }

/// Объединённая запись файловой библиотеки.
class LibraryItem {
  const LibraryItem({
    required this.path,
    required this.name,
    required this.kind,
    this.sizeBytes,
    required this.updatedAt,
    required this.source,
    this.pages,
    this.title,
  });

  final String path;
  final String name;
  final LibraryKind kind;
  final int? sizeBytes;
  final DateTime updatedAt;
  final LibrarySource source;
  final int? pages;
  final String? title;

  @override
  String toString() => 'LibraryItem($path, ${kind.wireName}, $source)';
}

/// Объединённая файловая библиотека: недавние файлы (`recent_files`),
/// OCR-документы (`ocr_documents`) и результаты заданий (`jobs.output_json`).
///
/// Записи дедуплицируются по нормализованному пути, сортируются по свежести
/// и фильтруются по имени/заголовку/пути и типу.
class LibraryRepository {
  LibraryRepository(this.database);

  final AppDatabase database;

  static const int _sourceLimit = 200;

  static const Set<String> _pdfExtensions = <String>{'.pdf'};

  static const Set<String> _imageExtensions = <String>{
    '.jpg',
    '.jpeg',
    '.png',
    '.gif',
    '.webp',
    '.bmp',
    '.tif',
    '.tiff',
    '.ico',
    '.avif',
    '.heic',
    '.heif',
    '.svg',
    '.psd',
    '.tga',
    '.jxl',
  };

  static const Set<String> _textExtensions = <String>{
    '.txt',
    '.md',
    '.markdown',
    '.csv',
    '.tsv',
    '.json',
    '.xml',
    '.yaml',
    '.yml',
    '.log',
    '.html',
    '.htm',
    '.ini',
    '.toml',
    '.tex',
    '.srt',
    '.vtt',
    '.rst',
  };

  static const Set<String> _officeExtensions = <String>{
    '.docx',
    '.doc',
    '.docm',
    '.odt',
    '.rtf',
    '.xlsx',
    '.xls',
    '.xlsm',
    '.ods',
    '.pptx',
    '.ppt',
    '.odp',
    '.epub',
    '.fb2',
    '.mobi',
    '.azw3',
    '.eml',
    '.msg',
    '.wps',
  };

  /// Определяет тип файла по расширению (и подсказке из `recent_files`).
  static LibraryKind kindForPath(String path, {String? hintKind}) {
    final extension = p.extension(path.trim()).toLowerCase();
    if (_pdfExtensions.contains(extension)) return LibraryKind.pdf;
    if (_imageExtensions.contains(extension)) return LibraryKind.image;
    if (_textExtensions.contains(extension)) return LibraryKind.text;
    if (_officeExtensions.contains(extension)) return LibraryKind.office;
    switch ((hintKind ?? '').trim().toLowerCase()) {
      case 'dashboard.kind.pdf':
        return LibraryKind.pdf;
      case 'dashboard.kind.image':
        return LibraryKind.image;
      case 'dashboard.kind.text':
        return LibraryKind.text;
      case 'dashboard.kind.document':
        return LibraryKind.office;
      default:
        return LibraryKind.other;
    }
  }

  /// Ищет записи по всем источникам с дедупликацией, фильтрацией и лимитом.
  Future<List<LibraryItem>> search({
    String query = '',
    LibraryKind? kind,
    int limit = 100,
  }) async {
    if (limit <= 0) return const <LibraryItem>[];
    final merged = <String, LibraryItem>{};

    void addItem(LibraryItem item) {
      final trimmed = item.path.trim();
      if (trimmed.isEmpty) return;
      final key = _normalizeKey(trimmed);
      final existing = merged[key];
      if (existing == null) {
        merged[key] = item;
        return;
      }
      final existingSize = existing.sizeBytes;
      final newSize = item.sizeBytes;
      final sizeBytes = (existingSize != null && existingSize > 0)
          ? existingSize
          : (newSize != null && newSize > 0
                ? newSize
                : existingSize ?? newSize);
      final newer = item.updatedAt.isAfter(existing.updatedAt);
      final updatedAt = newer ? item.updatedAt : existing.updatedAt;
      final title = existing.title ?? item.title;
      final pages = existing.pages ?? item.pages;
      merged[key] = LibraryItem(
        path: existing.path.trim().isNotEmpty ? existing.path : item.path,
        name: existing.name.trim().isNotEmpty ? existing.name : item.name,
        kind:
            existing.kind == LibraryKind.other && item.kind != LibraryKind.other
            ? item.kind
            : existing.kind,
        sizeBytes: sizeBytes,
        updatedAt: updatedAt,
        source: newer ? item.source : existing.source,
        pages: pages,
        title: title,
      );
    }

    // 1. Недавние файлы рабочей области.
    final recentFiles = await database.recentFiles(limit: _sourceLimit);
    for (final row in recentFiles) {
      final path = row.path.trim();
      if (path.isEmpty) continue;
      if (row.kind.trim().toLowerCase() == 'dashboard.kind.folder') continue;
      final name = row.name.trim().isEmpty ? p.basename(path) : row.name.trim();
      addItem(
        LibraryItem(
          path: path,
          name: name,
          kind: kindForPath(path, hintKind: row.kind),
          sizeBytes: row.sizeBytes > 0 ? row.sizeBytes : null,
          updatedAt: DateTime.fromMillisecondsSinceEpoch(row.addedAt),
          source: LibrarySource.recentFile,
        ),
      );
    }

    // 2. OCR-документы (индексированные сканы/документы).
    final ocrRows = await database
        .customSelect(
          'SELECT path, title, page_count, updated_at FROM ocr_documents '
          'ORDER BY updated_at DESC LIMIT ?',
          variables: <Variable<Object>>[Variable<int>(_sourceLimit)],
        )
        .get();
    for (final row in ocrRows) {
      final path = (row.data['path'] as String? ?? '').trim();
      if (path.isEmpty) continue;
      final rawTitle = row.data['title'];
      final title = rawTitle is String && rawTitle.trim().isNotEmpty
          ? rawTitle.trim()
          : null;
      final rawPages = row.data['page_count'];
      final pages = rawPages is int && rawPages > 0 ? rawPages : null;
      final updatedAtMs = row.data['updated_at'];
      final updatedAt = updatedAtMs is int
          ? DateTime.fromMillisecondsSinceEpoch(updatedAtMs)
          : DateTime.fromMillisecondsSinceEpoch(0);
      addItem(
        LibraryItem(
          path: path,
          name: p.basename(path),
          kind: kindForPath(path),
          updatedAt: updatedAt,
          source: LibrarySource.ocrDoc,
          pages: pages,
          title: title,
        ),
      );
    }

    // 3. Результаты заданий очереди.
    final jobs = await database.recentJobs(limit: _sourceLimit);
    for (final job in jobs) {
      final outputs = _jobOutputs(job.outputJson);
      if (outputs.isEmpty) continue;
      final timestamp = job.finishedAt ?? job.startedAt ?? job.createdAt;
      final updatedAt = DateTime.fromMillisecondsSinceEpoch(timestamp);
      for (final output in outputs) {
        final path = output.trim();
        if (path.isEmpty) continue;
        addItem(
          LibraryItem(
            path: path,
            name: p.basename(path),
            kind: kindForPath(path),
            updatedAt: updatedAt,
            source: LibrarySource.recentJob,
          ),
        );
      }
    }

    final needle = query.trim().toLowerCase();
    final items = merged.values.where((item) {
      if (kind != null && item.kind != kind) return false;
      if (needle.isEmpty) return true;
      if (item.name.toLowerCase().contains(needle)) return true;
      if (item.path.toLowerCase().contains(needle)) return true;
      final title = item.title;
      if (title != null && title.toLowerCase().contains(needle)) return true;
      return false;
    }).toList();
    items.sort((a, b) {
      final byTime = b.updatedAt.compareTo(a.updatedAt);
      if (byTime != 0) return byTime;
      final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      if (byName != 0) return byName;
      return a.path.compareTo(b.path);
    });
    final limited = items.length > limit ? items.sublist(0, limit) : items;
    return List<LibraryItem>.unmodifiable(limited);
  }

  static String _normalizeKey(String path) {
    final normalized = p.normalize(path.trim());
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }

  static List<String> _jobOutputs(String? outputJson) {
    if (outputJson == null || outputJson.trim().isEmpty) {
      return const <String>[];
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(outputJson);
    } on FormatException {
      return const <String>[];
    }
    if (decoded is! Map) return const <String>[];
    final rawOutputs = decoded['outputs'];
    if (rawOutputs is! List) return const <String>[];
    final outputs = <String>[];
    for (final item in rawOutputs) {
      if (item == null) continue;
      final value = '$item'.trim();
      if (value.isNotEmpty) outputs.add(value);
    }
    return outputs;
  }
}
