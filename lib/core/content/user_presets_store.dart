import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:xml/xml.dart';

import '../logging/app_logger.dart';
import '../providers.dart';
import '../storage/app_database.dart';
import 'fileconverter_presets.dart';

/// Ошибка валидации/хранения пользовательских пресетов конвертации.
class UserPresetException implements Exception {
  const UserPresetException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Допустимый идентификатор пресета: `[a-zA-Z0-9._-]`, 1–64 символа.
final RegExp userPresetIdPattern = RegExp(r'^[a-zA-Z0-9._-]{1,64}$');

/// Проверяет идентификатор пользовательского пресета.
bool isValidUserPresetId(String id) => userPresetIdPattern.hasMatch(id);

/// Хранилище пользовательских пресетов конвертации поверх [AppDatabase].
///
/// Настройка `convert.userPresets` содержит JSON-массив пресетов (формат
/// [`_presetToJson`]). Лимиты: не более [maxPresets] пресетов и не более
/// [maxBytes] байт JSON; идентификатор — [userPresetIdPattern]. При
/// повреждённых данных в хранилище [list] пропускает битые элементы с
/// предупреждением в журнал, а импорт отклоняет некорректный ввод ошибкой
/// [UserPresetException].
class UserPresetStore {
  UserPresetStore(this._database);

  /// Ключ настройки в таблице `settings_entries`.
  static const String settingsKey = 'convert.userPresets';

  /// Максимум пользовательских пресетов.
  static const int maxPresets = 200;

  /// Максимум размера JSON (2 МБ).
  static const int maxBytes = 2 * 1024 * 1024;

  static const String _defaultTemplate =
      FileConverterPresetCatalog.defaultOutputFileNameTemplate;

  static final RegExp _targetFormatPattern = RegExp(
    r'^[a-z0-9]+(?:\.[a-z0-9]+)*$',
  );
  static final RegExp _extensionPattern = RegExp(r'^[a-z0-9]+$');

  final AppDatabase _database;

  /// Возвращает сохранённые пользовательские пресеты (в порядке хранения).
  Future<List<FileConverterPreset>> list() async {
    final raw = await _database.getSetting(settingsKey);
    return _decodeStored(raw);
  }

  /// Добавляет пресет или заменяет существующий с тем же `id`.
  Future<void> upsert(FileConverterPreset preset) async {
    _validatePreset(preset);
    final current = await list();
    final next = <FileConverterPreset>[];
    var replaced = false;
    for (final existing in current) {
      if (existing.id == preset.id) {
        next.add(preset);
        replaced = true;
      } else {
        next.add(existing);
      }
    }
    if (!replaced) next.add(preset);
    if (next.length > maxPresets) {
      throw const UserPresetException(
        'Достигнут лимит пользовательских пресетов ($maxPresets).',
      );
    }
    await _write(next);
  }

  /// Удаляет пресет по [id] (если он есть).
  Future<void> remove(String id) async {
    if (!isValidUserPresetId(id)) {
      throw UserPresetException('Недопустимый идентификатор пресета «$id».');
    }
    final current = await list();
    final next = current.where((preset) => preset.id != id).toList();
    if (next.length == current.length) return;
    await _write(next);
  }

  /// Экспортирует пресеты в отформатированный JSON-массив.
  Future<String> exportJson() async {
    final presets = await list();
    return const JsonEncoder.withIndent(
      '  ',
    ).convert(<Object?>[for (final preset in presets) _presetToJson(preset)]);
  }

  /// Импортирует JSON-массив пресетов.
  ///
  /// При `replace = true` текущий список полностью заменяется импортируемым;
  /// иначе пресеты с совпадающими `id` заменяются, новые добавляются в конец.
  /// Возвращает количество импортированных пресетов.
  Future<int> importJson(String json, {bool replace = false}) async {
    final trimmed = json.trim();
    if (trimmed.isEmpty) {
      throw const UserPresetException('Пустой JSON пользовательских пресетов.');
    }
    if (utf8.encode(trimmed).length > maxBytes) {
      throw const UserPresetException(
        'JSON пользовательских пресетов превышает лимит 2 МБ.',
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } on FormatException catch (error) {
      throw UserPresetException('Некорректный JSON: ${error.message}');
    }
    if (decoded is! List) {
      throw const UserPresetException(
        'Ожидался JSON-массив пользовательских пресетов.',
      );
    }
    if (decoded.length > maxPresets) {
      throw const UserPresetException(
        'Слишком много пресетов в JSON (лимит $maxPresets).',
      );
    }
    final imported = <FileConverterPreset>[];
    final seenIds = <String>{};
    for (var index = 0; index < decoded.length; index++) {
      final preset = _presetFromJson(decoded[index], index);
      _validatePreset(preset);
      if (!seenIds.add(preset.id)) {
        throw UserPresetException(
          'Повторяющийся идентификатор пресета «${preset.id}» '
          '(элемент ${index + 1}).',
        );
      }
      imported.add(preset);
    }
    if (replace) {
      await _write(imported);
      return imported.length;
    }
    final byId = <String, FileConverterPreset>{
      for (final preset in await list()) preset.id: preset,
    };
    for (final preset in imported) {
      byId[preset.id] = preset;
    }
    if (byId.length > maxPresets) {
      throw const UserPresetException(
        'После импорта превышен лимит пользовательских пресетов ($maxPresets).',
      );
    }
    await _write(byId.values.toList(growable: false));
    return imported.length;
  }

  /// Импортирует пресеты из XML File Converter (формат `Settings.default.xml`).
  ///
  /// [namePrefix] добавляется к именам/заголовкам пресетов, а его ASCII-часть
  /// (`[A-Za-z0-9._-]`) — к идентификаторам, чтобы избежать конфликтов со
  /// встроенными пресетами. Возвращает количество импортированных пресетов.
  Future<int> importXml(String xml, {String? namePrefix}) async {
    final trimmed = xml.trim();
    if (trimmed.isEmpty) {
      throw const UserPresetException('Пустой XML пресетов.');
    }
    if (utf8.encode(trimmed).length > maxBytes) {
      throw const UserPresetException('XML пресетов превышает лимит 2 МБ.');
    }
    final List<FileConverterPreset> parsed;
    try {
      parsed = FileConverterPresetCatalog.parseXml(trimmed);
    } on XmlException catch (error) {
      throw UserPresetException('Некорректный XML: ${error.message}');
    } on Object catch (error) {
      throw UserPresetException('Некорректный XML: $error');
    }
    if (parsed.isEmpty) return 0;
    final rawPrefix = namePrefix ?? '';
    final labelPrefix = rawPrefix.trim().isEmpty
        ? ''
        : rawPrefix.replaceFirst(RegExp(r'^\s+'), '');
    final idPrefix = _sanitizeIdPrefix(rawPrefix);
    final imported = <FileConverterPreset>[];
    for (final source in parsed) {
      final id = '$idPrefix${source.id}';
      if (!isValidUserPresetId(id)) {
        throw UserPresetException(
          'Недопустимый идентификатор пресета «$id» '
          '(допустимо: [a-zA-Z0-9._-], до 64 символов).',
        );
      }
      final preset = FileConverterPreset(
        id: id,
        sourceName: '$labelPrefix${source.sourceName}',
        outputType: source.outputType,
        titleRu: '$labelPrefix${source.titleRu}',
        titleEn: '$labelPrefix${source.titleEn}',
        descriptionRu: source.descriptionRu,
        descriptionEn: source.descriptionEn,
        inputExtensions: source.inputExtensions,
        settings: source.settings,
        ffmpegCustomCommand: source.ffmpegCustomCommand,
        jobInput: source.jobInput,
        outputFileNameTemplate: source.outputFileNameTemplate,
        postAction: source.postAction,
      );
      _validatePreset(preset);
      imported.add(preset);
    }
    final byId = <String, FileConverterPreset>{
      for (final preset in await list()) preset.id: preset,
    };
    for (final preset in imported) {
      byId[preset.id] = preset;
    }
    if (byId.length > maxPresets) {
      throw const UserPresetException(
        'После импорта превышен лимит пользовательских пресетов ($maxPresets).',
      );
    }
    await _write(byId.values.toList(growable: false));
    return imported.length;
  }

  /// Сериализует пресет в XML File Converter (`<ConversionPreset>`).
  ///
  /// Переносятся имя, тип, входные расширения, пост-действие, шаблон имени и
  /// `Settings`; произвольные ключи `jobInput` вне маппинга донора в XML не
  /// сохраняются (формат донора их не содержит).
  String exportXml(FileConverterPreset preset) {
    _validatePreset(preset);
    final builder = XmlNodeBuilder();
    builder.processing('xml', 'version="1.0" encoding="UTF-8"');
    builder.element(
      'Settings',
      nest: () {
        builder.element(
          'ConversionPreset',
          attributes: <String, String>{
            'Name': preset.sourceName,
            'OutputType': preset.outputType,
            'IsDefaultSettings': 'false',
          },
          nest: () {
            for (final extension in preset.inputExtensions) {
              builder.element('InputTypes', nest: extension);
            }
            builder.element(
              'InputPostConversionAction',
              nest: preset.postActionKind.donorValue,
            );
            builder.element(
              'OutputFileNameTemplate',
              nest: preset.outputFileNameTemplate,
            );
            for (final entry in preset.settings.entries) {
              builder.element(
                'Settings',
                attributes: <String, String>{
                  'Key': entry.key,
                  'Value': entry.value,
                },
              );
            }
          },
        );
      },
    );
    return builder.buildDocument().toXmlString(pretty: true);
  }

  /* ------------------------------------------------------------ internal */

  List<FileConverterPreset> _decodeStored(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const <FileConverterPreset>[];
    if (utf8.encode(raw).length > maxBytes) {
      AppLogger.warn(
        'presets',
        'Сохранённые пользовательские пресеты превышают лимит 2 МБ — '
            'список проигнорирован.',
      );
      return const <FileConverterPreset>[];
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException catch (error) {
      AppLogger.warn(
        'presets',
        'Повреждённый JSON пользовательских пресетов: ${error.message}',
      );
      return const <FileConverterPreset>[];
    }
    if (decoded is! List) {
      AppLogger.warn(
        'presets',
        'Пользовательские пресеты в хранилище не являются массивом.',
      );
      return const <FileConverterPreset>[];
    }
    final presets = <FileConverterPreset>[];
    for (var index = 0; index < decoded.length; index++) {
      try {
        final preset = _presetFromJson(decoded[index], index);
        _validatePreset(preset);
        presets.add(preset);
      } on UserPresetException catch (error) {
        AppLogger.warn(
          'presets',
          'Пропущен повреждённый пресет #${index + 1}: ${error.message}',
        );
      }
    }
    return List<FileConverterPreset>.unmodifiable(presets);
  }

  Future<void> _write(List<FileConverterPreset> presets) async {
    if (presets.length > maxPresets) {
      throw const UserPresetException(
        'Достигнут лимит пользовательских пресетов ($maxPresets).',
      );
    }
    final encoded = jsonEncode(<Object?>[
      for (final preset in presets) _presetToJson(preset),
    ]);
    if (utf8.encode(encoded).length > maxBytes) {
      throw const UserPresetException(
        'Размер пользовательских пресетов превышает лимит 2 МБ.',
      );
    }
    await _database.setSetting(settingsKey, encoded);
  }

  static Map<String, Object?> _presetToJson(FileConverterPreset preset) =>
      <String, Object?>{
        'id': preset.id,
        'sourceName': preset.sourceName,
        'outputType': preset.outputType,
        'titleRu': preset.titleRu,
        'titleEn': preset.titleEn,
        'descriptionRu': preset.descriptionRu,
        'descriptionEn': preset.descriptionEn,
        'inputExtensions': preset.inputExtensions,
        'settings': preset.settings,
        'ffmpegCustomCommand': preset.ffmpegCustomCommand,
        'jobInput': preset.jobInput,
        'outputFileNameTemplate': preset.outputFileNameTemplate,
        'postAction': preset.postAction,
      };

  static FileConverterPreset _presetFromJson(Object? raw, int index) {
    final label = 'Элемент ${index + 1}';
    if (raw is! Map) {
      throw UserPresetException('$label: ожидался объект пресета.');
    }
    final map = <String, Object?>{
      for (final entry in raw.entries) '${entry.key}': entry.value,
    };
    final id = _requireString(map, 'id', label);
    if (!isValidUserPresetId(id)) {
      throw UserPresetException(
        '$label: недопустимый идентификатор «$id» '
        '(допустимо: [a-zA-Z0-9._-], 1–64 символа).',
      );
    }
    final outputType = _requireString(map, 'outputType', label).toLowerCase();
    if (!_targetFormatPattern.hasMatch(outputType)) {
      throw UserPresetException(
        '$label: некорректный тип результата «$outputType».',
      );
    }
    final sourceNameRaw = map['sourceName'];
    final sourceName =
        sourceNameRaw is String && sourceNameRaw.trim().isNotEmpty
        ? sourceNameRaw.trim()
        : id;
    String text(String key, {String? fallback}) {
      final value = map[key];
      if (value is String && value.trim().isNotEmpty) return value.trim();
      return fallback ?? '';
    }

    final extensionsRaw = map['inputExtensions'];
    if (extensionsRaw is! List || extensionsRaw.isEmpty) {
      throw UserPresetException(
        '$label: список входных расширений (inputExtensions) пуст.',
      );
    }
    final extensions = <String>[];
    for (final item in extensionsRaw) {
      if (item is! String) {
        throw UserPresetException(
          '$label: входное расширение должно быть строкой.',
        );
      }
      var extension = item.trim().toLowerCase();
      while (extension.startsWith('.')) {
        extension = extension.substring(1);
      }
      if (!_extensionPattern.hasMatch(extension)) {
        throw UserPresetException(
          '$label: некорректное входное расширение «$item».',
        );
      }
      if (!extensions.contains(extension)) extensions.add(extension);
    }

    final settings = <String, String>{};
    final settingsRaw = map['settings'];
    if (settingsRaw != null) {
      if (settingsRaw is! Map) {
        throw UserPresetException('$label: settings должен быть объектом.');
      }
      for (final entry in settingsRaw.entries) {
        final key = '${entry.key}'.trim();
        if (key.isEmpty) continue;
        final value = entry.value;
        settings[key] = value == null ? '' : '$value';
      }
    }

    final jobInputRaw = map['jobInput'];
    if (jobInputRaw is! Map) {
      throw UserPresetException('$label: jobInput должен быть объектом.');
    }
    final jobInput = <String, Object?>{};
    for (final entry in jobInputRaw.entries) {
      final key = '${entry.key}'.trim();
      if (!FileConverterPresetCatalog.jobInputKeys.contains(key)) {
        throw UserPresetException('$label: недопустимый ключ jobInput «$key».');
      }
      final value = entry.value;
      if (value != null &&
          value is! String &&
          value is! num &&
          value is! bool) {
        throw UserPresetException(
          '$label: значение jobInput «$key» должно быть строкой, числом, '
          'логическим значением или null.',
        );
      }
      jobInput[key] = value;
    }
    final targetRaw = jobInput['targetFormat'];
    final targetFormat = targetRaw is String
        ? targetRaw.trim().toLowerCase()
        : outputType;
    if (!_targetFormatPattern.hasMatch(targetFormat)) {
      throw UserPresetException(
        '$label: некорректный целевой формат «${targetRaw ?? outputType}».',
      );
    }
    jobInput['targetFormat'] = targetFormat;

    final commandRaw = map['ffmpegCustomCommand'];
    final command = commandRaw is String && commandRaw.trim().isNotEmpty
        ? commandRaw.trim()
        : null;
    final templateRaw = map['outputFileNameTemplate'];
    final template = templateRaw is String && templateRaw.trim().isNotEmpty
        ? templateRaw.trim()
        : _defaultTemplate;
    if (template.length > 512) {
      throw UserPresetException('$label: шаблон имени слишком длинный.');
    }
    final postAction = FileConverterPostAction.parse(
      map['postAction'] is String ? map['postAction'] as String : null,
    );
    return FileConverterPreset(
      id: id,
      sourceName: sourceName,
      outputType: outputType,
      titleRu: text('titleRu', fallback: sourceName),
      titleEn: text('titleEn', fallback: sourceName),
      descriptionRu: text('descriptionRu'),
      descriptionEn: text('descriptionEn'),
      inputExtensions: List<String>.unmodifiable(extensions),
      settings: Map<String, String>.unmodifiable(settings),
      ffmpegCustomCommand: command,
      jobInput: Map<String, Object?>.unmodifiable(jobInput),
      outputFileNameTemplate: template,
      postAction: postAction.donorValue,
    );
  }

  static String _requireString(
    Map<String, Object?> map,
    String key,
    String label,
  ) {
    final value = map[key];
    if (value is! String || value.trim().isEmpty) {
      throw UserPresetException('$label: не указано поле «$key».');
    }
    return value.trim();
  }

  static void _validatePreset(FileConverterPreset preset) {
    if (!isValidUserPresetId(preset.id)) {
      throw UserPresetException(
        'Недопустимый идентификатор пресета «${preset.id}» '
        '(допустимо: [a-zA-Z0-9._-], 1–64 символа).',
      );
    }
    if (preset.outputType.trim().isEmpty) {
      throw UserPresetException(
        'Пресет «${preset.id}»: не указан тип результата.',
      );
    }
    if (preset.inputExtensions.isEmpty) {
      throw UserPresetException(
        'Пресет «${preset.id}»: не указаны входные расширения.',
      );
    }
    for (final extension in preset.inputExtensions) {
      if (!_extensionPattern.hasMatch(extension.toLowerCase())) {
        throw UserPresetException(
          'Пресет «${preset.id}»: некорректное расширение «$extension».',
        );
      }
    }
    final target = preset.jobInput['targetFormat'];
    if (target is! String || !_targetFormatPattern.hasMatch(target)) {
      throw UserPresetException(
        'Пресет «${preset.id}»: некорректный целевой формат '
        '«${target ?? preset.outputType}».',
      );
    }
    for (final key in preset.jobInput.keys) {
      if (!FileConverterPresetCatalog.jobInputKeys.contains(key)) {
        throw UserPresetException(
          'Пресет «${preset.id}»: недопустимый ключ jobInput «$key».',
        );
      }
    }
    if (preset.outputFileNameTemplate.trim().length > 512) {
      throw UserPresetException(
        'Пресет «${preset.id}»: шаблон имени слишком длинный.',
      );
    }
  }

  static String _sanitizeIdPrefix(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final buffer = StringBuffer();
    for (final rune in trimmed.runes) {
      final char = String.fromCharCode(rune);
      if (RegExp(r'[A-Za-z0-9._-]').hasMatch(char)) {
        buffer.write(char);
      } else if (buffer.isNotEmpty && !buffer.toString().endsWith('-')) {
        buffer.write('-');
      }
    }
    final cleaned = buffer
        .toString()
        .replaceAll(RegExp(r'^[-._]+'), '')
        .replaceAll(RegExp(r'[-._]+$'), '');
    if (cleaned.isEmpty) return '';
    return cleaned.endsWith('-') ? cleaned : '$cleaned-';
  }
}

/// Объединяет встроенные и пользовательские пресеты.
///
/// Пользовательские пресеты с тем же `id` заменяют встроенные на их месте;
/// новые добавляются в конец в порядке пользовательского списка.
List<FileConverterPreset> mergePresets(
  List<FileConverterPreset> builtIn,
  List<FileConverterPreset> user,
) {
  final result = <FileConverterPreset>[...builtIn];
  final indexById = <String, int>{
    for (var index = 0; index < result.length; index++) result[index].id: index,
  };
  for (final preset in user) {
    final existing = indexById[preset.id];
    if (existing != null) {
      result[existing] = preset;
    } else {
      indexById[preset.id] = result.length;
      result.add(preset);
    }
  }
  return List<FileConverterPreset>.unmodifiable(result);
}

/// Пользовательские пресеты конвертации из SQLCipher-БД
/// (настройка `convert.userPresets`).
final userConversionPresetsProvider = FutureProvider<List<FileConverterPreset>>(
  (ref) async {
    final database = await ref.watch(databaseProvider.future);
    return UserPresetStore(database).list();
  },
);
