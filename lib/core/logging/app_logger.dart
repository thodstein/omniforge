import 'dart:collection';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

/// Уровень записи журнала.
enum LogLevel { debug, info, warn, error }

/// Запись журнала приложения.
class LogEntry {
  const LogEntry({
    required this.timestamp,
    required this.level,
    required this.tag,
    required this.message,
  });

  final DateTime timestamp;
  final LogLevel level;
  final String tag;
  final String message;

  @override
  String toString() {
    final t = timestamp.toIso8601String();
    return '[$t] ${level.name.toUpperCase()} [$tag] $message';
  }
}

/// Простой структурированный логгер без `print()`.
///
/// Держит ограниченный кольцевой буфер последних записей (для экрана
/// диагностики/тестов), дублирует их в `dart:developer` в debug-режиме и,
/// после [configureFileLogging], пишет файлы в каталог логов с циклической
/// ротацией: не более [maxFileBytes] на файл и [maxFileCount] файлов всего
/// (`app.log` + `app.1.log` … `app.4.log`). Секреты и содержимое документов
/// логировать запрещено.
class AppLogger {
  AppLogger._();

  static const int maxEntries = 500;
  static const int defaultMaxFileBytes = 10 * 1024 * 1024;
  static const int defaultMaxFileCount = 5;
  static const String _baseFileName = 'app.log';
  static final ListQueue<LogEntry> _entries = ListQueue<LogEntry>();

  static Directory? _fileDir;
  static int _maxFileBytes = defaultMaxFileBytes;
  static int _maxFileCount = defaultMaxFileCount;
  static File? _activeFile;
  static int _activeSize = 0;

  /// Последние записи (от старых к новым) — только для чтения.
  static List<LogEntry> get recent => List.unmodifiable(_entries);

  /// Включает файловый журнал с ротацией в [directory].
  ///
  /// Повторный вызов перенастраивает каталог/лимиты (используется в тестах).
  static void configureFileLogging(
    Directory directory, {
    int maxFileBytes = defaultMaxFileBytes,
    int maxFileCount = defaultMaxFileCount,
  }) {
    if (maxFileBytes < 256 || maxFileCount < 1) {
      throw ArgumentError('Некорректные лимиты ротации журнала.');
    }
    _fileDir = directory;
    _maxFileBytes = maxFileBytes;
    _maxFileCount = maxFileCount;
    _activeFile = null;
    _activeSize = 0;
    try {
      directory.createSync(recursive: true);
      _openActiveFile();
    } on Object {
      _fileDir = null;
      _activeFile = null;
    }
  }

  /// Отключает файловый журнал (тесты/окружение без ФС).
  @visibleForTesting
  static void disableFileLogging() {
    _fileDir = null;
    _activeFile = null;
    _activeSize = 0;
  }

  @visibleForTesting
  static void resetFileLoggingForTests() {
    disableFileLogging();
    _maxFileBytes = defaultMaxFileBytes;
    _maxFileCount = defaultMaxFileCount;
  }

  static void debug(String tag, String message) =>
      _log(LogLevel.debug, tag, message);

  static void info(String tag, String message) =>
      _log(LogLevel.info, tag, message);

  static void warn(String tag, String message) =>
      _log(LogLevel.warn, tag, message);

  static void error(String tag, String message, {Object? error}) {
    final suffix = error == null ? '' : ' ($error)';
    _log(LogLevel.error, tag, '$message$suffix');
  }

  static void _log(LogLevel level, String tag, String message) {
    final entry = LogEntry(
      timestamp: DateTime.now().toUtc(),
      level: level,
      tag: tag,
      message: message,
    );
    _entries.addLast(entry);
    while (_entries.length > maxEntries) {
      _entries.removeFirst();
    }
    _appendToFile(entry);
    if (kDebugMode) {
      developer.log(
        message,
        name: 'OmniForge.$tag',
        level: switch (level) {
          LogLevel.debug => 500,
          LogLevel.info => 800,
          LogLevel.warn => 900,
          LogLevel.error => 1000,
        },
      );
    }
  }

  static void _openActiveFile() {
    final dir = _fileDir;
    if (dir == null) return;
    final file = File(p.join(dir.path, _baseFileName));
    if (!file.existsSync()) {
      file.createSync(recursive: true);
    }
    _activeFile = file;
    _activeSize = file.lengthSync();
  }

  static void _appendToFile(LogEntry entry) {
    final dir = _fileDir;
    if (dir == null) return;
    try {
      final bytes = utf8.encode('${entry.toString()}\n');
      var file = _activeFile;
      if (file == null) {
        _openActiveFile();
        file = _activeFile;
        if (file == null) return;
      }
      if (_activeSize + bytes.length > _maxFileBytes) {
        _rotateFiles(dir);
        file = _activeFile;
        if (file == null) return;
      }
      file.writeAsBytesSync(bytes, mode: FileMode.append, flush: false);
      _activeSize += bytes.length;
    } on Object {
      // Сбой записи журнала не должен ломать основную операцию.
    }
  }

  static void _rotateFiles(Directory dir) {
    // Всего файлов не больше _maxFileCount: app.log + app.1.log … app.N.log.
    final oldest = _rotatedFile(dir, _maxFileCount - 1);
    if (oldest.existsSync()) oldest.deleteSync();
    for (var index = _maxFileCount - 2; index >= 1; index--) {
      final source = _rotatedFile(dir, index);
      if (source.existsSync()) {
        source.renameSync(_rotatedFile(dir, index + 1).path);
      }
    }
    final active = File(p.join(dir.path, _baseFileName));
    if (_maxFileCount > 1 && active.existsSync()) {
      if (_rotatedFile(dir, 1).existsSync()) {
        _rotatedFile(dir, 1).deleteSync();
      }
      active.renameSync(_rotatedFile(dir, 1).path);
    } else if (active.existsSync()) {
      active.deleteSync();
    }
    final fresh = File(p.join(dir.path, _baseFileName));
    fresh.createSync(recursive: true);
    _activeFile = fresh;
    _activeSize = 0;
  }

  static File _rotatedFile(Directory dir, int index) =>
      File(p.join(dir.path, 'app.$index.log'));

  @visibleForTesting
  static void clear() => _entries.clear();
}
