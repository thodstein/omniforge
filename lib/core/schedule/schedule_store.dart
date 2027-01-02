import 'dart:convert';

import '../logging/app_logger.dart';
import '../storage/app_database.dart';
import 'cron_schedule.dart';

/// Расписание запуска сохранённого пайплайна.
///
/// Хранится в настройках Drift (`schedules.pipelines`) JSON-массивом.
class PipelineSchedule {
  const PipelineSchedule({
    required this.id,
    required this.name,
    required this.pipelineId,
    required this.cron,
    this.enabled = true,
    required this.createdAt,
    this.lastRunAt,
    this.nextRunAt,
    this.inputs = const <String>[],
    this.outputDir = '',
  });

  /// Уникальный идентификатор расписания (uuid или `pipelineId` + случайная
  /// часть).
  final String id;

  /// Понятное пользователю название.
  final String name;

  /// Идентификатор сохранённого пайплайна (`pipelines.id`).
  final String pipelineId;

  /// 5-полевое cron-выражение.
  final String cron;

  final bool enabled;
  final DateTime createdAt;
  final DateTime? lastRunAt;
  final DateTime? nextRunAt;

  /// Входные файлы для задания `pipeline.run`.
  final List<String> inputs;

  /// Каталог результатов для задания `pipeline.run`.
  final String outputDir;

  PipelineSchedule copyWith({
    String? id,
    String? name,
    String? pipelineId,
    String? cron,
    bool? enabled,
    DateTime? createdAt,
    DateTime? lastRunAt,
    DateTime? nextRunAt,
    bool clearLastRunAt = false,
    bool clearNextRunAt = false,
    List<String>? inputs,
    String? outputDir,
  }) {
    return PipelineSchedule(
      id: id ?? this.id,
      name: name ?? this.name,
      pipelineId: pipelineId ?? this.pipelineId,
      cron: cron ?? this.cron,
      enabled: enabled ?? this.enabled,
      createdAt: createdAt ?? this.createdAt,
      lastRunAt: clearLastRunAt ? null : (lastRunAt ?? this.lastRunAt),
      nextRunAt: clearNextRunAt ? null : (nextRunAt ?? this.nextRunAt),
      inputs: inputs ?? this.inputs,
      outputDir: outputDir ?? this.outputDir,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'id': id,
      'name': name,
      'pipelineId': pipelineId,
      'cron': cron,
      'enabled': enabled,
      'createdAt': createdAt.toIso8601String(),
      if (lastRunAt != null) 'lastRunAt': lastRunAt!.toIso8601String(),
      if (nextRunAt != null) 'nextRunAt': nextRunAt!.toIso8601String(),
      if (inputs.isNotEmpty) 'inputs': List<String>.of(inputs),
      if (outputDir.isNotEmpty) 'outputDir': outputDir,
    };
  }

  static PipelineSchedule fromJson(Map<String, Object?> json) {
    final id = _requiredString(json['id'], 'id');
    final name = _requiredString(json['name'], 'name');
    final pipelineId = _requiredString(json['pipelineId'], 'pipelineId');
    final cron = _requiredString(json['cron'], 'cron');
    final createdAt = _parseDate(json['createdAt']);
    if (createdAt == null) {
      throw const FormatException('Не указана дата создания расписания.');
    }
    final rawInputs = json['inputs'];
    final inputs = <String>[];
    if (rawInputs is List) {
      for (final item in rawInputs) {
        if (item == null) continue;
        final value = '$item'.trim();
        if (value.isNotEmpty) inputs.add(value);
      }
    }
    return PipelineSchedule(
      id: id,
      name: name,
      pipelineId: pipelineId,
      cron: cron,
      enabled: json['enabled'] is bool ? json['enabled']! as bool : true,
      createdAt: createdAt,
      lastRunAt: _parseDate(json['lastRunAt']),
      nextRunAt: _parseDate(json['nextRunAt']),
      inputs: List<String>.unmodifiable(inputs),
      outputDir: json['outputDir'] is String
          ? (json['outputDir']! as String).trim()
          : '',
    );
  }

  static String _requiredString(Object? raw, String field) {
    final value = raw is String ? raw.trim() : '';
    if (value.isEmpty) {
      throw FormatException('В расписании отсутствует поле «$field».');
    }
    return value;
  }

  static DateTime? _parseDate(Object? raw) {
    if (raw == null) return null;
    if (raw is int) {
      return DateTime.fromMillisecondsSinceEpoch(raw);
    }
    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return null;
      return DateTime.tryParse(trimmed);
    }
    return null;
  }

  @override
  String toString() => 'PipelineSchedule($id, $pipelineId, $cron)';
}

/// Хранилище расписаний в настройках Drift (ключ `schedules.pipelines`).
///
/// Лимит — [maxSchedules] записей. Cron-выражение проверяется через
/// [CronSchedule.parse] до сохранения.
class PipelineScheduleStore {
  PipelineScheduleStore(this.database);

  final AppDatabase database;

  static const String settingsKey = 'schedules.pipelines';
  static const int maxSchedules = 100;
  static const int maxNameLength = 120;

  static final RegExp _idPattern = RegExp(r'^[A-Za-z0-9._-]{1,64}$');

  /// Все сохранённые расписания в порядке хранения.
  Future<List<PipelineSchedule>> list() async {
    final raw = await database.getSetting(settingsKey);
    if (raw == null || raw.trim().isEmpty) {
      return const <PipelineSchedule>[];
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException catch (error) {
      AppLogger.warn(
        'schedule',
        'Настройка $settingsKey повреждена (${error.message}) — '
            'список расписаний проигнорирован.',
      );
      return const <PipelineSchedule>[];
    }
    if (decoded is! List) {
      AppLogger.warn(
        'schedule',
        'Настройка $settingsKey не является JSON-массивом — '
            'список расписаний проигнорирован.',
      );
      return const <PipelineSchedule>[];
    }
    final result = <PipelineSchedule>[];
    for (final item in decoded) {
      if (item is! Map) continue;
      try {
        final schedule = PipelineSchedule.fromJson(
          item.map((key, value) => MapEntry('$key', value)),
        );
        if (!_idPattern.hasMatch(schedule.id)) continue;
        if (result.any((existing) => existing.id == schedule.id)) continue;
        result.add(schedule);
      } on Object catch (error) {
        AppLogger.warn(
          'schedule',
          'Пропущена повреждённая запись расписания: '
              '${error is FormatException ? error.message : error.runtimeType}',
        );
      }
    }
    return List<PipelineSchedule>.unmodifiable(result);
  }

  /// Расписание по [id] или `null`.
  Future<PipelineSchedule?> byId(String id) async {
    final trimmed = id.trim();
    if (trimmed.isEmpty) return null;
    for (final schedule in await list()) {
      if (schedule.id == trimmed) return schedule;
    }
    return null;
  }

  /// Создаёт или обновляет расписание (замена по `id`).
  ///
  /// Проверяет идентификатор, название, cron-выражение и лимит записей.
  Future<PipelineSchedule> upsert(PipelineSchedule schedule) async {
    final normalized = _validate(schedule);
    final existing = (await list()).toList();
    final index = existing.indexWhere((item) => item.id == normalized.id);
    if (index >= 0) {
      existing[index] = normalized;
    } else {
      if (existing.length >= maxSchedules) {
        throw StateError(
          'Достигнут лимит расписаний ($maxSchedules). Удалите лишние '
          'расписания перед созданием нового.',
        );
      }
      existing.add(normalized);
    }
    await _writeAll(existing);
    return normalized;
  }

  /// Удаляет расписание по [id]; возвращает `true`, если запись была.
  Future<bool> remove(String id) async {
    final trimmed = id.trim();
    final existing = (await list()).toList();
    final before = existing.length;
    existing.removeWhere((item) => item.id == trimmed);
    if (existing.length == before) return false;
    await _writeAll(existing);
    return true;
  }

  /// Включает или выключает расписание; возвращает обновлённую запись.
  Future<PipelineSchedule?> setEnabled(String id, bool enabled) async {
    final existing = (await list()).toList();
    final index = existing.indexWhere((item) => item.id == id.trim());
    if (index < 0) return null;
    final updated = existing[index].copyWith(enabled: enabled);
    existing[index] = updated;
    await _writeAll(existing);
    return updated;
  }

  /// Обновляет отметки последнего/следующего запуска.
  Future<PipelineSchedule?> updateRunState(
    String id, {
    DateTime? lastRunAt,
    DateTime? nextRunAt,
    bool clearNextRunAt = false,
  }) async {
    final existing = (await list()).toList();
    final index = existing.indexWhere((item) => item.id == id.trim());
    if (index < 0) return null;
    final current = existing[index];
    final updated = PipelineSchedule(
      id: current.id,
      name: current.name,
      pipelineId: current.pipelineId,
      cron: current.cron,
      enabled: current.enabled,
      createdAt: current.createdAt,
      lastRunAt: lastRunAt ?? current.lastRunAt,
      nextRunAt: clearNextRunAt ? null : (nextRunAt ?? current.nextRunAt),
      inputs: current.inputs,
      outputDir: current.outputDir,
    );
    existing[index] = updated;
    await _writeAll(existing);
    return updated;
  }

  /// Сохраняет полный список (используется планировщиком при пересчёте
  /// `nextRunAt`). Проверяет лимит и уникальность идентификаторов.
  Future<void> replaceAll(List<PipelineSchedule> schedules) async {
    if (schedules.length > maxSchedules) {
      throw StateError('Достигнут лимит расписаний ($maxSchedules).');
    }
    final ids = <String>{};
    final normalized = <PipelineSchedule>[];
    for (final schedule in schedules) {
      final item = _validate(schedule);
      if (!ids.add(item.id)) {
        throw ArgumentError(
          'Расписание с идентификатором «${item.id}» повторяется.',
        );
      }
      normalized.add(item);
    }
    await _writeAll(normalized);
  }

  /// Включённые расписания, у которых `nextRunAt <= now`.
  Future<List<PipelineSchedule>> due(DateTime now) async {
    final all = await list();
    return all
        .where(
          (schedule) =>
              schedule.enabled &&
              schedule.nextRunAt != null &&
              !schedule.nextRunAt!.isAfter(now),
        )
        .toList(growable: false);
  }

  Future<void> _writeAll(List<PipelineSchedule> schedules) async {
    final payload = jsonEncode(
      schedules.map((schedule) => schedule.toJson()).toList(growable: false),
    );
    await database.setSetting(settingsKey, payload);
  }

  PipelineSchedule _validate(PipelineSchedule schedule) {
    final id = schedule.id.trim();
    if (id.isEmpty) {
      throw ArgumentError.value(
        schedule.id,
        'id',
        'Идентификатор расписания не может быть пустым',
      );
    }
    if (!_idPattern.hasMatch(id)) {
      throw ArgumentError.value(
        schedule.id,
        'id',
        'Идентификатор расписания должен содержать 1–64 символа '
            'из латинских букв, цифр, точки, дефиса или подчёркивания',
      );
    }
    final name = schedule.name.trim();
    if (name.isEmpty) {
      throw ArgumentError.value(
        schedule.name,
        'name',
        'Название расписания не может быть пустым',
      );
    }
    if (name.length > maxNameLength) {
      throw ArgumentError.value(
        schedule.name,
        'name',
        'Название расписания длиннее $maxNameLength символов',
      );
    }
    final pipelineId = schedule.pipelineId.trim();
    if (pipelineId.isEmpty) {
      throw ArgumentError.value(
        schedule.pipelineId,
        'pipelineId',
        'Не выбран пайплайн для расписания',
      );
    }
    final cron = schedule.cron.trim();
    if (cron.isEmpty) {
      throw const FormatException('Расписание cron не может быть пустым.');
    }
    // Валидация cron-выражения (FormatException с русским текстом).
    CronSchedule.parse(cron);
    final rawInputs = schedule.inputs;
    final inputs = <String>[];
    for (final raw in rawInputs) {
      final value = raw.trim();
      if (value.isNotEmpty) inputs.add(value);
    }
    if (inputs.length > 1000) {
      throw ArgumentError.value(
        rawInputs.length,
        'inputs',
        'Слишком много входных файлов для расписания (максимум 1000)',
      );
    }
    return PipelineSchedule(
      id: id,
      name: name,
      pipelineId: pipelineId,
      cron: cron,
      enabled: schedule.enabled,
      createdAt: schedule.createdAt,
      lastRunAt: schedule.lastRunAt,
      nextRunAt: schedule.nextRunAt,
      inputs: List<String>.unmodifiable(inputs),
      outputDir: schedule.outputDir.trim(),
    );
  }
}
