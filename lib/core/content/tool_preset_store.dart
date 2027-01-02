import 'dart:convert';

import '../logging/app_logger.dart';
import '../storage/app_database.dart';

/// Именованный пресет параметров инструмента (например, набор настроек
/// «Сжать PDF» или «OCR»).
class ToolPreset {
  const ToolPreset({
    required this.id,
    required this.name,
    required this.params,
    required this.createdAt,
  });

  final String id;
  final String name;

  /// Параметры инструмента: ключ → строковое значение.
  final Map<String, String> params;
  final DateTime createdAt;

  ToolPreset copyWith({
    String? id,
    String? name,
    Map<String, String>? params,
    DateTime? createdAt,
  }) {
    return ToolPreset(
      id: id ?? this.id,
      name: name ?? this.name,
      params: params ?? this.params,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  Map<String, Object?> toJson() {
    final sortedParams = Map<String, String>.fromEntries(
      params.entries.toList()..sort((a, b) => a.key.compareTo(b.key)),
    );
    return <String, Object?>{
      'id': id,
      'name': name,
      'params': sortedParams,
      'createdAt': createdAt.toIso8601String(),
    };
  }

  static ToolPreset fromJson(Map<String, Object?> json) {
    final id = json['id'];
    if (id is! String || id.trim().isEmpty) {
      throw const FormatException('В пресете отсутствует идентификатор (id).');
    }
    final name = json['name'];
    if (name is! String || name.trim().isEmpty) {
      throw const FormatException('В пресете отсутствует название (name).');
    }
    final rawParams = json['params'];
    if (rawParams is! Map) {
      throw const FormatException('Параметры пресета должны быть объектом.');
    }
    final params = <String, String>{};
    for (final entry in rawParams.entries) {
      final key = '${entry.key}'.trim();
      final value = entry.value;
      if (key.isEmpty || value is! String) {
        throw const FormatException(
          'Параметры пресета должны быть строками «ключ → значение».',
        );
      }
      params[key] = value;
    }
    final rawDate = json['createdAt'];
    DateTime? createdAt;
    if (rawDate is String && rawDate.trim().isNotEmpty) {
      createdAt = DateTime.tryParse(rawDate.trim());
    } else if (rawDate is int) {
      createdAt = DateTime.fromMillisecondsSinceEpoch(rawDate);
    }
    if (createdAt == null) {
      throw const FormatException('В пресете некорректная дата создания.');
    }
    return ToolPreset(
      id: id.trim(),
      name: name.trim(),
      params: Map<String, String>.unmodifiable(params),
      createdAt: createdAt,
    );
  }

  @override
  String toString() => 'ToolPreset($id, $name)';
}

/// Хранилище именованных пресетов параметров инструментов в настройках Drift
/// (`tool.presets`).
///
/// Формат хранения: JSON-объект `toolId → [пресеты]`. Лимит импорта/экспорта —
/// 1 МБ, `toolId` — `[a-z0-9._-]{1,64}`, имя пресета — не длиннее 80 символов.
class ToolPresetStore {
  ToolPresetStore(this.database);

  final AppDatabase database;

  static const String settingsKey = 'tool.presets';
  static const int maxNameLength = 80;
  static const int maxImportBytes = 1024 * 1024;
  static const int maxPresetsPerTool = 100;
  static const int maxParams = 128;
  static const int maxParamKeyLength = 64;
  static const int maxParamValueLength = 4096;

  static final RegExp toolIdPattern = RegExp(r'^[a-z0-9._-]{1,64}$');
  static final RegExp presetIdPattern = RegExp(r'^[A-Za-z0-9._-]{1,64}$');

  /// Проверяет идентификатор инструмента.
  static bool isValidToolId(String toolId) => toolIdPattern.hasMatch(toolId);

  /// Все пресеты инструмента [toolId] (в порядке хранения).
  Future<List<ToolPreset>> list(String toolId) async {
    _checkToolId(toolId);
    final all = await _readAll();
    return List<ToolPreset>.unmodifiable(all[toolId] ?? const <ToolPreset>[]);
  }

  /// Сохраняет пресет [preset] для инструмента [toolId] (замена по `id`).
  Future<ToolPreset> save(String toolId, ToolPreset preset) async {
    _checkToolId(toolId);
    final normalized = _validatePreset(preset);
    final all = await _readAll();
    final list = List<ToolPreset>.of(all[toolId] ?? const <ToolPreset>[]);
    final index = list.indexWhere((item) => item.id == normalized.id);
    if (index >= 0) {
      list[index] = normalized;
    } else {
      if (list.length >= maxPresetsPerTool) {
        throw StateError(
          'Достигнут лимит пресетов для инструмента «$toolId» '
          '($maxPresetsPerTool).',
        );
      }
      list.add(normalized);
    }
    all[toolId] = list;
    await _writeAll(all);
    return normalized;
  }

  /// Удаляет пресет [presetId] инструмента [toolId].
  Future<bool> remove(String toolId, String presetId) async {
    _checkToolId(toolId);
    final all = await _readAll();
    final list = all[toolId];
    if (list == null) return false;
    final next = list.where((item) => item.id != presetId).toList();
    if (next.length == list.length) return false;
    if (next.isEmpty) {
      all.remove(toolId);
    } else {
      all[toolId] = next;
    }
    await _writeAll(all);
    return true;
  }

  /// Переименовывает пресет; возвращает обновлённую запись или `null`.
  Future<ToolPreset?> rename(
    String toolId,
    String presetId,
    String newName,
  ) async {
    _checkToolId(toolId);
    final name = _validateName(newName);
    final all = await _readAll();
    final list = all[toolId];
    if (list == null) return null;
    final index = list.indexWhere((item) => item.id == presetId);
    if (index < 0) return null;
    final updated = list[index].copyWith(name: name);
    final next = List<ToolPreset>.of(list);
    next[index] = updated;
    all[toolId] = next;
    await _writeAll(all);
    return updated;
  }

  /// Экспортирует пресеты в JSON (все инструменты или только [toolId]).
  Future<String> exportJson({String? toolId}) async {
    if (toolId != null) _checkToolId(toolId);
    final all = await _readAll();
    final selected = <String, List<ToolPreset>>{};
    if (toolId != null) {
      final list = all[toolId];
      if (list != null && list.isNotEmpty) selected[toolId] = list;
    } else {
      for (final entry in all.entries) {
        if (entry.value.isNotEmpty) selected[entry.key] = entry.value;
      }
    }
    final keys = selected.keys.toList()..sort();
    final payload = <String, Object?>{
      for (final key in keys)
        key:
            (List<ToolPreset>.of(selected[key]!)..sort((a, b) {
                  final byId = a.id.compareTo(b.id);
                  if (byId != 0) return byId;
                  return a.createdAt.compareTo(b.createdAt);
                }))
                .map((preset) => preset.toJson())
                .toList(growable: false),
    };
    return const JsonEncoder.withIndent('  ').convert(payload);
  }

  /// Импортирует пресеты из JSON, созданного [exportJson].
  ///
  /// При [merge] = `true` (по умолчанию) существующие пресеты сохраняются, а
  /// совпадающие по `(toolId, id)` заменяются; при `false` хранилище полностью
  /// заменяется импортированными данными. Возвращает число импортированных
  /// пресетов. При ошибке валидации бросает [FormatException] и ничего не
  /// записывает.
  Future<int> importJson(String raw, {bool merge = true}) async {
    final bytes = utf8.encode(raw).length;
    if (bytes > maxImportBytes) {
      throw FormatException(
        'Файл пресетов превышает лимит ${maxImportBytes ~/ (1024 * 1024)} МБ '
        '($bytes байт).',
      );
    }
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Файл пресетов пуст.');
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } on FormatException catch (error) {
      throw FormatException('Некорректный JSON пресетов: ${error.message}');
    }
    if (decoded is! Map) {
      throw const FormatException(
        'Ожидается JSON-объект вида {"инструмент": [пресеты]}.',
      );
    }
    final incoming = <String, List<ToolPreset>>{};
    var importedCount = 0;
    for (final entry in decoded.entries) {
      final key = '${entry.key}';
      if (!isValidToolId(key)) {
        throw FormatException(
          'Недопустимый идентификатор инструмента «$key» '
          '(ожидается [a-z0-9._-]{1,64}).',
        );
      }
      final rawList = entry.value;
      if (rawList is! List) {
        throw FormatException(
          'Пресеты инструмента «$key» должны быть JSON-массивом.',
        );
      }
      final list = <ToolPreset>[];
      for (final item in rawList) {
        if (item is! Map) {
          throw FormatException(
            'Элемент пресетов инструмента «$key» должен быть объектом.',
          );
        }
        final preset = _validatePreset(
          ToolPreset.fromJson(
            item.map((paramKey, value) => MapEntry('$paramKey', value)),
          ),
        );
        if (list.any((existing) => existing.id == preset.id)) {
          throw FormatException(
            'Пресет «${preset.id}» инструмента «$key» повторяется.',
          );
        }
        list.add(preset);
      }
      if (list.length > maxPresetsPerTool) {
        throw FormatException(
          'Для инструмента «$key» указано ${list.length} пресетов '
          '(максимум $maxPresetsPerTool).',
        );
      }
      incoming[key] = list;
      importedCount += list.length;
    }

    final result = <String, List<ToolPreset>>{};
    if (merge) {
      final existing = await _readAll();
      for (final entry in existing.entries) {
        result[entry.key] = List<ToolPreset>.of(entry.value);
      }
    }
    for (final entry in incoming.entries) {
      final target = result.putIfAbsent(entry.key, () => <ToolPreset>[]);
      for (final preset in entry.value) {
        final index = target.indexWhere((item) => item.id == preset.id);
        if (index >= 0) {
          target[index] = preset;
        } else {
          target.add(preset);
        }
      }
      if (target.length > maxPresetsPerTool) {
        throw FormatException(
          'После импорта для инструмента «${entry.key}» получается '
          '${target.length} пресетов (максимум $maxPresetsPerTool).',
        );
      }
    }
    await _writeAll(result);
    return importedCount;
  }

  Future<Map<String, List<ToolPreset>>> _readAll() async {
    final raw = await database.getSetting(settingsKey);
    if (raw == null || raw.trim().isEmpty) {
      return <String, List<ToolPreset>>{};
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException catch (error) {
      AppLogger.warn(
        'presets',
        'Настройка $settingsKey повреждена (${error.message}) — '
            'пресеты проигнорированы.',
      );
      return <String, List<ToolPreset>>{};
    }
    if (decoded is! Map) {
      AppLogger.warn(
        'presets',
        'Настройка $settingsKey не является JSON-объектом — '
            'пресеты проигнорированы.',
      );
      return <String, List<ToolPreset>>{};
    }
    final result = <String, List<ToolPreset>>{};
    for (final entry in decoded.entries) {
      final toolId = '${entry.key}';
      if (!isValidToolId(toolId)) continue;
      final rawList = entry.value;
      if (rawList is! List) continue;
      final list = <ToolPreset>[];
      for (final item in rawList) {
        if (item is! Map) continue;
        try {
          final preset = _validatePreset(
            ToolPreset.fromJson(
              item.map((key, value) => MapEntry('$key', value)),
            ),
          );
          if (list.any((existing) => existing.id == preset.id)) continue;
          list.add(preset);
        } on Object catch (error) {
          AppLogger.warn(
            'presets',
            'Пропущен повреждённый пресет инструмента «$toolId»: '
                '${error is FormatException ? error.message : error.runtimeType}',
          );
        }
      }
      if (list.isNotEmpty) result[toolId] = list;
    }
    return result;
  }

  Future<void> _writeAll(Map<String, List<ToolPreset>> presets) async {
    final sortedTools = presets.keys.toList()..sort();
    final payload = <String, Object?>{
      for (final toolId in sortedTools)
        toolId: presets[toolId]!.map((preset) => preset.toJson()).toList(),
    };
    final encoded = jsonEncode(payload);
    final bytes = utf8.encode(encoded).length;
    if (bytes > maxImportBytes) {
      throw StateError(
        'Хранилище пресетов превышает лимит '
        '${maxImportBytes ~/ (1024 * 1024)} МБ ($bytes байт).',
      );
    }
    await database.setSetting(settingsKey, encoded);
  }

  void _checkToolId(String toolId) {
    if (!isValidToolId(toolId)) {
      throw ArgumentError.value(
        toolId,
        'toolId',
        'Идентификатор инструмента должен соответствовать '
            '[a-z0-9._-]{1,64}',
      );
    }
  }

  String _validateName(String raw) {
    final name = raw.trim();
    if (name.isEmpty) {
      throw const FormatException('Название пресета не может быть пустым.');
    }
    if (name.length > maxNameLength) {
      throw FormatException(
        'Название пресета длиннее $maxNameLength символов.',
      );
    }
    return name;
  }

  ToolPreset _validatePreset(ToolPreset preset) {
    final id = preset.id.trim();
    if (!presetIdPattern.hasMatch(id)) {
      throw FormatException(
        'Идентификатор пресета «${preset.id}» должен соответствовать '
        '[A-Za-z0-9._-]{1,64}.',
      );
    }
    final name = _validateName(preset.name);
    if (preset.params.length > maxParams) {
      throw FormatException(
        'Слишком много параметров пресета (максимум $maxParams).',
      );
    }
    final params = <String, String>{};
    for (final entry in preset.params.entries) {
      final key = entry.key.trim();
      if (key.isEmpty || key.length > maxParamKeyLength) {
        throw FormatException(
          'Некорректный ключ параметра пресета (1–$maxParamKeyLength символов).',
        );
      }
      if (entry.value.length > maxParamValueLength) {
        throw FormatException(
          'Значение параметра «$key» длиннее $maxParamValueLength символов.',
        );
      }
      params[key] = entry.value;
    }
    return ToolPreset(
      id: id,
      name: name,
      params: Map<String, String>.unmodifiable(params),
      createdAt: preset.createdAt,
    );
  }
}
