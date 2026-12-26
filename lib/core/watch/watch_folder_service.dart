import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:path/path.dart' as p;

import '../jobs/job_queue.dart';
import '../logging/app_logger.dart';
import '../storage/app_database.dart';

/// Состояние правила «горячей папки» в [WatchFolderService].
class WatchFolderStatus {
  const WatchFolderStatus({
    required this.id,
    required this.sourceDir,
    required this.destDir,
    required this.pipelineId,
    required this.active,
    this.error,
  });

  final String id;
  final String sourceDir;
  final String destDir;
  final String pipelineId;

  /// Наблюдение за папкой запущено (правило включено и папка доступна).
  final bool active;

  /// Последняя ошибка правила (папка недоступна, ошибка watcher/очереди).
  final String? error;

  WatchFolderStatus copyWith({
    bool? active,
    String? error,
    bool clearError = false,
  }) {
    return WatchFolderStatus(
      id: id,
      sourceDir: sourceDir,
      destDir: destDir,
      pipelineId: pipelineId,
      active: active ?? this.active,
      error: clearError ? null : (error ?? this.error),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is WatchFolderStatus &&
      other.id == id &&
      other.sourceDir == sourceDir &&
      other.destDir == destDir &&
      other.pipelineId == pipelineId &&
      other.active == active &&
      other.error == error;

  @override
  int get hashCode =>
      Object.hash(id, sourceDir, destDir, pipelineId, active, error);

  @override
  String toString() =>
      'WatchFolderStatus(id: $id, active: $active, error: $error)';
}

/// Фоновый мониторинг локальных «горячих папок» (`watch_folders`).
///
/// Для каждого включённого правила сервис следит за [WatchFolder.sourceDir]
/// рекурсивно. Новые/изменённые файлы (с учётом фильтра расширений) проходят
/// debounce [WatchFolder.settleMs] и ставятся в [JobQueueService] задачей
/// `pipeline.run` с входом `inputs: [path]`, `outputDir: destDir`.
///
/// Исходные файлы не изменяются; результаты создаёт пайплайн. Файлы внутри
/// [WatchFolder.destDir] и каталога `.omniforge` игнорируются, чтобы исключить
/// рекурсивную обработку собственных результатов и временных файлов.
class WatchFolderService {
  WatchFolderService({
    required this.database,
    required this.queue,
    this.settleOverride,
  });

  static const String jobKind = 'pipeline.run';

  final AppDatabase database;
  final JobQueueService queue;

  /// Принудительная задержка стабилизации для всех правил (тесты/настройка).
  final Duration? settleOverride;

  final Map<String, _FolderWatch> _watchers = <String, _FolderWatch>{};
  final Map<String, WatchFolderStatus> _statuses =
      <String, WatchFolderStatus>{};

  Future<void> _serial = Future<void>.value();
  Future<void>? _disposeFuture;

  bool _running = false;
  bool _loaded = false;
  bool _disposed = false;
  String? _lastError;

  /// Текущие статусы правил (в порядке загрузки из БД).
  List<WatchFolderStatus> get statuses =>
      List<WatchFolderStatus>.unmodifiable(_statuses.values);

  WatchFolderStatus? statusFor(String id) => _statuses[id];

  /// Сервис запущен и не освобождён.
  bool get isRunning => _running;

  /// Последняя ошибка уровня сервиса (например, чтения БД).
  String? get lastError => _lastError;

  /// Загружает включённые правила и поднимает наблюдатели. Идемпотентен.
  Future<void> start() => _runSerial(() async {
    if (_disposed) return;
    if (_running && _loaded) return;
    _running = true;
    await _loadFolders();
  });

  /// Перечитывает правила из БД и пересоздаёт наблюдатели (после CRUD в UI).
  Future<void> reload() => _runSerial(() async {
    if (_disposed) return;
    _running = true;
    await _loadFolders();
  });

  /// Останавливает наблюдение, отменяет таймеры и подписки. Безопасен повторно.
  Future<void> dispose() {
    final existing = _disposeFuture;
    if (existing != null) return existing;
    final future = _performDispose();
    _disposeFuture = future;
    return future;
  }

  Future<void> _performDispose() async {
    _disposed = true;
    _running = false;
    _loaded = false;
    final active = _watchers.values.toList(growable: false);
    _watchers.clear();
    _statuses.clear();
    await Future.wait(active.map((watch) => watch.close()));
  }

  Future<void> _runSerial(Future<void> Function() action) {
    final result = _serial.then((_) => action());
    _serial = result.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {
        _lastError = 'Сбой операции наблюдения: $error';
        AppLogger.error('watch', 'Сбой операции наблюдения', error: error);
      },
    );
    return result;
  }

  Future<void> _loadFolders() async {
    final List<WatchFolder> folders;
    try {
      folders = await database.listWatchFolders();
    } on Object catch (error) {
      _lastError = 'Не удалось загрузить правила горячих папок: $error';
      AppLogger.error(
        'watch',
        'Не удалось загрузить правила горячих папок',
        error: error,
      );
      return;
    }
    if (_disposed) return;

    final oldWatchers = _watchers.values.toList(growable: false);
    _watchers.clear();
    _statuses.clear();
    await Future.wait(oldWatchers.map((watch) => watch.close()));
    if (_disposed) return;

    for (final folder in folders) {
      if (_disposed) return;
      if (!folder.enabled) {
        _statuses[folder.id] = WatchFolderStatus(
          id: folder.id,
          sourceDir: folder.sourceDir,
          destDir: folder.destDir,
          pipelineId: folder.pipelineId,
          active: false,
        );
        continue;
      }
      final sourceDir = folder.sourceDir.trim();
      if (sourceDir.isEmpty) {
        _statuses[folder.id] = _inactiveStatus(
          folder,
          'Не указана исходная папка.',
        );
        continue;
      }
      bool exists;
      try {
        exists = await Directory(sourceDir).exists();
      } on Object catch (error) {
        _statuses[folder.id] = _inactiveStatus(
          folder,
          'Нет доступа к папке: $error',
        );
        AppLogger.warn(
          'watch',
          'Нет доступа к папке правила ${folder.id}: $error',
        );
        continue;
      }
      if (_disposed) return;
      if (!exists) {
        _statuses[folder.id] = _inactiveStatus(
          folder,
          'Папка не найдена: $sourceDir',
        );
        AppLogger.warn('watch', 'Папка правила ${folder.id} не найдена');
        continue;
      }

      final watch = _FolderWatch(folder: folder);
      try {
        final stream = Directory(sourceDir).watch(recursive: true);
        watch.subscription = stream.listen(
          (event) => _onFileSystemEvent(watch, event),
          onError: (Object error) => _onWatcherError(watch, error),
          onDone: () => _onWatcherDone(watch),
          cancelOnError: false,
        );
      } on Object catch (error) {
        watch.closed = true;
        watch.cancelTimers();
        final subscription = watch.subscription;
        watch.subscription = null;
        if (subscription != null) {
          unawaited(
            subscription.cancel().catchError((Object cancelError) {
              AppLogger.debug(
                'watch',
                'Не удалось закрыть наблюдатель правила ${folder.id}: '
                    '$cancelError',
              );
            }),
          );
        }
        _statuses[folder.id] = _inactiveStatus(
          folder,
          'Не удалось запустить наблюдение: $error',
        );
        AppLogger.error(
          'watch',
          'Не удалось запустить наблюдение за папкой правила ${folder.id}',
          error: error,
        );
        continue;
      }

      _watchers[folder.id] = watch;
      _statuses[folder.id] = WatchFolderStatus(
        id: folder.id,
        sourceDir: folder.sourceDir,
        destDir: folder.destDir,
        pipelineId: folder.pipelineId,
        active: true,
      );
    }

    if (_disposed) return;
    _loaded = true;
    _lastError = null;
  }

  WatchFolderStatus _inactiveStatus(WatchFolder folder, String error) {
    return WatchFolderStatus(
      id: folder.id,
      sourceDir: folder.sourceDir,
      destDir: folder.destDir,
      pipelineId: folder.pipelineId,
      active: false,
      error: error,
    );
  }

  void _updateStatus(
    String folderId, {
    bool? active,
    String? error,
    bool clearError = false,
  }) {
    final current = _statuses[folderId];
    if (current == null) return;
    _statuses[folderId] = current.copyWith(
      active: active,
      error: error,
      clearError: clearError,
    );
  }

  void _onWatcherError(_FolderWatch watch, Object error) {
    if (_disposed || watch.closed) return;
    watch.closed = true;
    watch.cancelTimers();
    if (identical(_watchers[watch.folder.id], watch)) {
      _watchers.remove(watch.folder.id);
    }
    _updateStatus(
      watch.folder.id,
      active: false,
      error: 'Ошибка наблюдения: $error',
    );
    AppLogger.error(
      'watch',
      'Ошибка наблюдения за папкой правила ${watch.folder.id}',
      error: error,
    );
    final subscription = watch.subscription;
    watch.subscription = null;
    if (subscription != null) {
      unawaited(
        subscription.cancel().catchError((Object cancelError) {
          AppLogger.debug(
            'watch',
            'Не удалось закрыть наблюдатель правила ${watch.folder.id}: '
                '$cancelError',
          );
        }),
      );
    }
  }

  void _onWatcherDone(_FolderWatch watch) {
    if (_disposed || watch.closed) return;
    watch.closed = true;
    watch.cancelTimers();
    if (identical(_watchers[watch.folder.id], watch)) {
      _watchers.remove(watch.folder.id);
    }
    watch.subscription = null;
    _updateStatus(
      watch.folder.id,
      active: false,
      error: 'Наблюдение за папкой остановлено.',
    );
  }

  void _onFileSystemEvent(_FolderWatch watch, FileSystemEvent event) {
    if (_disposed || watch.closed) return;
    final String rawPath;
    if (event is FileSystemCreateEvent || event is FileSystemModifyEvent) {
      rawPath = event.path;
    } else if (event is FileSystemMoveEvent) {
      final destination = event.destination;
      rawPath = destination != null && destination.trim().isNotEmpty
          ? destination
          : event.path;
    } else {
      return;
    }
    if (rawPath.trim().isEmpty) return;

    final pathKey = _pathKey(rawPath);
    if (_isIgnoredPath(watch.folder, pathKey)) return;
    if (!_matchesExtensionFilter(watch.folder.extensionFilter, rawPath)) {
      return;
    }

    final pending = watch.pending[pathKey] ?? _PendingWatch(path: rawPath);
    pending.generation += 1;
    pending.path = rawPath;
    pending.plannedSize = _tryFileLength(rawPath);
    pending.timer?.cancel();
    pending.timer = Timer(_effectiveSettle(watch.folder), () {
      pending.timer = null;
      unawaited(_onSettle(watch, pathKey, pending.generation));
    });
    watch.pending[pathKey] = pending;
  }

  int? _tryFileLength(String path) {
    try {
      final file = File(path);
      if (!file.existsSync()) return null;
      return file.lengthSync();
    } on FileSystemException {
      return null;
    }
  }

  Future<void> _onSettle(
    _FolderWatch watch,
    String pathKey,
    int generation,
  ) async {
    if (_disposed || watch.closed) return;
    final pending = watch.pending[pathKey];
    if (pending == null || pending.generation != generation) return;
    final path = pending.path;

    FileSystemEntityType type;
    try {
      type = await FileSystemEntity.type(path, followLinks: true);
    } on FileSystemException catch (error) {
      AppLogger.debug(
        'watch',
        'Не удалось определить тип файла правила ${watch.folder.id}: $error',
      );
      if (identical(watch.pending[pathKey], pending)) {
        watch.pending.remove(pathKey);
      }
      return;
    }
    if (_disposed || watch.closed) return;
    if (type != FileSystemEntityType.file) {
      if (identical(watch.pending[pathKey], pending)) {
        watch.pending.remove(pathKey);
      }
      return;
    }

    int size;
    try {
      size = await File(path).length();
    } on FileSystemException catch (error) {
      AppLogger.debug(
        'watch',
        'Не удалось прочитать размер файла правила ${watch.folder.id}: $error',
      );
      if (identical(watch.pending[pathKey], pending)) {
        watch.pending.remove(pathKey);
      }
      return;
    }
    if (_disposed || watch.closed) return;
    final current = watch.pending[pathKey];
    if (!identical(current, pending) || pending.generation != generation) {
      return;
    }
    if (size <= 0) {
      watch.pending.remove(pathKey);
      return;
    }
    if (pending.plannedSize != null && pending.plannedSize != size) {
      // Файл ещё дописывается — стабилизируем ещё на один интервал.
      pending.plannedSize = size;
      pending.timer?.cancel();
      pending.timer = Timer(_effectiveSettle(watch.folder), () {
        pending.timer = null;
        unawaited(_onSettle(watch, pathKey, pending.generation));
      });
      return;
    }

    watch.pending.remove(pathKey);
    pending.timer?.cancel();
    await _enqueueWatchJob(watch, path);
  }

  Future<void> _enqueueWatchJob(_FolderWatch watch, String path) async {
    if (_disposed || watch.closed) return;
    final folder = watch.folder;
    final request = JobRequest(
      kind: jobKind,
      pipelineId: folder.pipelineId,
      input: <String, Object?>{
        'pipelineId': folder.pipelineId,
        'inputs': <String>[path],
        'source': path,
        'outputDir': folder.destDir,
        'watchFolderId': folder.id,
      },
    );
    try {
      await queue.enqueue(request);
    } on Object catch (error) {
      if (!_disposed) {
        _updateStatus(folder.id, error: 'Не удалось поставить задание: $error');
        AppLogger.error(
          'watch',
          'Не удалось поставить задание для правила ${folder.id}',
          error: error,
        );
      }
      return;
    }
    if (_disposed || watch.closed) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    try {
      await (database.update(database.watchFolders)
            ..where((table) => table.id.equals(folder.id)))
          .write(WatchFoldersCompanion(lastEventAt: Value<int?>(now)));
      if (!_disposed && !watch.closed) {
        watch.folder = folder.copyWith(lastEventAt: Value<int?>(now));
        _updateStatus(folder.id, clearError: true);
      }
    } on Object catch (error) {
      if (!_disposed) {
        _updateStatus(
          folder.id,
          error: 'Не удалось обновить правило после события: $error',
        );
      }
      AppLogger.error(
        'watch',
        'Не удалось обновить last_event_at правила ${folder.id}',
        error: error,
      );
    }
  }

  Duration _effectiveSettle(WatchFolder folder) {
    final override = settleOverride;
    if (override != null) {
      return override.isNegative ? Duration.zero : override;
    }
    final ms = folder.settleMs;
    return Duration(milliseconds: ms < 0 ? 0 : ms);
  }

  String _pathKey(String path) {
    var normalized = p.canonicalize(p.absolute(path));
    if (Platform.isWindows) normalized = normalized.toLowerCase();
    return normalized;
  }

  bool _isIgnoredPath(WatchFolder folder, String pathKey) {
    final sourceKey = _pathKey(folder.sourceDir);
    final relative = p.isWithin(sourceKey, pathKey)
        ? p.relative(pathKey, from: sourceKey)
        : pathKey;
    for (final segment in relative.split(RegExp(r'[\\/]+'))) {
      if (segment.toLowerCase() == '.omniforge') return true;
    }
    final dest = folder.destDir.trim();
    if (dest.isEmpty) return false;
    final destKey = _pathKey(dest);
    return pathKey == destKey || p.isWithin(destKey, pathKey);
  }

  bool _matchesExtensionFilter(String filter, String path) {
    final normalized = filter.trim();
    if (normalized.isEmpty || normalized == '*') return true;
    final tokens = normalized.split(RegExp(r'[,;\s]+'));
    final name = p.basename(path).toLowerCase();
    var hasToken = false;
    for (final raw in tokens) {
      var token = raw.trim().toLowerCase();
      if (token.isEmpty) continue;
      if (token == '*') return true;
      if (token.startsWith('*.')) {
        token = token.substring(2);
      } else if (token.startsWith('*')) {
        token = token.substring(1);
      }
      while (token.startsWith('.')) {
        token = token.substring(1);
      }
      if (token.isEmpty || token == '*') return true;
      hasToken = true;
      if (name.endsWith('.$token')) return true;
    }
    return !hasToken;
  }
}

class _PendingWatch {
  _PendingWatch({required this.path});

  String path;
  int? plannedSize;
  int generation = 0;
  Timer? timer;
}

class _FolderWatch {
  _FolderWatch({required this.folder});

  WatchFolder folder;
  final Map<String, _PendingWatch> pending = <String, _PendingWatch>{};

  // Закрывается в close()/обработчиках ошибок и завершения потока.
  // ignore: cancel_subscriptions
  StreamSubscription<FileSystemEvent>? subscription;
  bool closed = false;

  void cancelTimers() {
    for (final entry in pending.values) {
      entry.timer?.cancel();
    }
    pending.clear();
  }

  Future<void> close() async {
    if (closed) return;
    closed = true;
    cancelTimers();
    final sub = subscription;
    subscription = null;
    if (sub == null) return;
    try {
      await sub.cancel();
    } on Object catch (error) {
      AppLogger.debug('watch', 'Ошибка закрытия наблюдателя: $error');
    }
  }
}
