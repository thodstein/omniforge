import 'dart:collection';
import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';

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
/// диагностики/тестов) и дублирует их в `dart:developer` в debug-режиме.
/// Секреты и содержимое документов логировать запрещено.
class AppLogger {
  AppLogger._();

  static const int maxEntries = 500;
  static final ListQueue<LogEntry> _entries = ListQueue<LogEntry>();

  /// Последние записи (от старых к новым) — только для чтения.
  static List<LogEntry> get recent => List.unmodifiable(_entries);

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

  @visibleForTesting
  static void clear() => _entries.clear();
}
