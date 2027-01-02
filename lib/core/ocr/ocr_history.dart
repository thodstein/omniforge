import 'dart:async';
import 'dart:convert';

import '../storage/app_database.dart';

/// Запись истории распознаваний OCR (последние задания).
class OcrHistoryEntry {
  const OcrHistoryEntry({
    required this.id,
    required this.createdAt,
    required this.sourceName,
    required this.jobKind,
    required this.language,
    required this.pages,
    required this.blocks,
    required this.chars,
    required this.outputPaths,
    required this.ok,
  });

  /// Идентификатор задания (уникален в пределах истории).
  final String id;

  /// Время создания в формате ISO-8601 (UTC).
  final String createdAt;

  /// Имя исходного файла без пути.
  final String sourceName;

  /// Вид задания (`ocr.recognize`, `ocr.searchablePdf`, `ocr.books`).
  final String jobKind;

  /// Код языка OCR (`mixed`, `cyrillic`, `english`, `custom`).
  final String language;

  /// Число обработанных страниц.
  final int pages;

  /// Число текстовых блоков.
  final int blocks;

  /// Число распознанных символов.
  final int chars;

  /// Пути сохранённых результатов.
  final List<String> outputPaths;

  /// Задание завершилось успешно.
  final bool ok;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'createdAt': createdAt,
    'sourceName': sourceName,
    'jobKind': jobKind,
    'language': language,
    'pages': pages,
    'blocks': blocks,
    'chars': chars,
    'outputPaths': outputPaths,
    'ok': ok,
  };

  /// Разбирает запись из JSON; некорректная структура — [FormatException].
  factory OcrHistoryEntry.fromJson(Map<String, Object?> json) {
    String readString(String key, {bool allowEmpty = false}) {
      final value = json[key];
      if (value is! String || (!allowEmpty && value.trim().isEmpty)) {
        throw FormatException('Поле «$key» записи истории OCR отсутствует.');
      }
      return value;
    }

    int readInt(String key) {
      final value = json[key];
      if (value is int) return value;
      if (value is num && value.isFinite && value == value.roundToDouble()) {
        return value.toInt();
      }
      throw FormatException('Поле «$key» записи истории OCR не число.');
    }

    final rawPaths = json['outputPaths'];
    final outputPaths = <String>[];
    if (rawPaths is List) {
      for (final item in rawPaths) {
        if (item is String) outputPaths.add(item);
      }
    } else if (rawPaths != null) {
      throw const FormatException(
        'Поле «outputPaths» записи истории OCR должно быть списком.',
      );
    }
    final okRaw = json['ok'];
    if (okRaw is! bool) {
      throw const FormatException(
        'Поле «ok» записи истории OCR не логическое.',
      );
    }
    final createdAt = readString('createdAt');
    if (DateTime.tryParse(createdAt) == null) {
      throw const FormatException(
        'Поле «createdAt» записи истории OCR не в формате ISO-8601.',
      );
    }
    return OcrHistoryEntry(
      id: readString('id'),
      createdAt: createdAt,
      sourceName: readString('sourceName'),
      jobKind: readString('jobKind'),
      language: readString('language', allowEmpty: true),
      pages: readInt('pages'),
      blocks: readInt('blocks'),
      chars: readInt('chars'),
      outputPaths: List<String>.unmodifiable(outputPaths),
      ok: okRaw,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is OcrHistoryEntry &&
      other.id == id &&
      other.createdAt == createdAt &&
      other.sourceName == sourceName &&
      other.jobKind == jobKind &&
      other.language == language &&
      other.pages == pages &&
      other.blocks == blocks &&
      other.chars == chars &&
      other.ok == ok &&
      _listEquals(other.outputPaths, outputPaths);

  @override
  int get hashCode => Object.hash(
    id,
    createdAt,
    sourceName,
    jobKind,
    language,
    pages,
    blocks,
    chars,
    ok,
    Object.hashAll(outputPaths),
  );

  @override
  String toString() => 'OcrHistoryEntry($id, $jobKind, $sourceName)';
}

bool _listEquals(List<String> a, List<String> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Хранилище истории распознаваний OCR в настройках приложения
/// (Drift-таблица `settings_entries`, ключ `ocr.history`, JSON-массив).
///
/// Новые записи добавляются в начало, размер ограничен [limit].
class OcrHistoryStore {
  OcrHistoryStore(this.database, {this.limit = 50}) {
    if (limit < 1) {
      throw ArgumentError.value(limit, 'limit', 'Лимит должен быть >= 1');
    }
  }

  /// Ключ настройки в Drift.
  static const String settingKey = 'ocr.history';

  /// Предельное число хранимых записей.
  static const int defaultLimit = 50;

  final AppDatabase database;
  final int limit;

  /// Очередь последовательных изменений: несколько заданий не должны терять
  /// записи при одновременном завершении.
  static Future<void> _writeQueue = Future<void>.value();

  /// Читает историю (новее — раньше). Повреждённое значение или отдельные
  /// битые записи пропускаются без исключения.
  Future<List<OcrHistoryEntry>> list() async {
    final raw = await database.getSetting(settingKey);
    if (raw == null || raw.trim().isEmpty) return const <OcrHistoryEntry>[];
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return const <OcrHistoryEntry>[];
    }
    if (decoded is! List) return const <OcrHistoryEntry>[];
    final entries = <OcrHistoryEntry>[];
    for (final item in decoded) {
      if (entries.length >= limit) break;
      if (item is! Map) continue;
      try {
        final map = <String, Object?>{
          for (final entry in item.entries) '${entry.key}': entry.value,
        };
        entries.add(OcrHistoryEntry.fromJson(map));
      } on FormatException {
        continue;
      }
    }
    return List<OcrHistoryEntry>.unmodifiable(entries);
  }

  /// Добавляет запись в начало истории, вытесняя старые сверх [limit].
  ///
  /// Запись с тем же [OcrHistoryEntry.id] заменяется (перемещается в начало).
  Future<List<OcrHistoryEntry>> add(OcrHistoryEntry entry) {
    final completer = Completer<List<OcrHistoryEntry>>();
    _writeQueue = _writeQueue.then((_) async {
      try {
        final current = await list();
        final next = <OcrHistoryEntry>[
          entry,
          ...current.where((item) => item.id != entry.id),
        ];
        final trimmed = next.length > limit ? next.sublist(0, limit) : next;
        await database.setSetting(
          settingKey,
          jsonEncode(
            trimmed.map((item) => item.toJson()).toList(growable: false),
          ),
        );
        if (!completer.isCompleted) {
          completer.complete(List<OcrHistoryEntry>.unmodifiable(trimmed));
        }
      } on Object catch (error, stackTrace) {
        if (!completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
      }
    });
    return completer.future;
  }

  /// Очищает историю.
  Future<void> clear() {
    final completer = Completer<void>();
    _writeQueue = _writeQueue.then((_) async {
      try {
        await database.setSetting(settingKey, '[]');
        if (!completer.isCompleted) completer.complete();
      } on Object catch (error, stackTrace) {
        if (!completer.isCompleted) completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }
}
