import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:path/path.dart' as p;

import '../../engines/task_pipeline.dart';
import '../logging/app_logger.dart';
import '../pipeline/pipeline_catalog.dart';
import '../pipeline/pipeline_validator.dart';
import '../storage/app_database.dart';

/// Ошибка чтения, проверки или записи файла профиля `.omniforge-config.json`.
class ProfileCodecException implements Exception {
  const ProfileCodecException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => message;
}

/// Итог импорта профиля.
class ProfileImportResult {
  const ProfileImportResult({
    required this.settingsImported,
    required this.pipelinesImported,
    required this.compressionProfilesImported,
    required this.watchFoldersImported,
    required this.warnings,
    this.profile,
  });

  final int settingsImported;
  final int pipelinesImported;
  final int compressionProfilesImported;
  final int watchFoldersImported;
  final List<String> warnings;

  /// Исходный JSON-объект импортированного профиля (для предпросмотра/UI).
  final Map<String, Object?>? profile;
}

/// Экспорт/импорт переносимого профиля OmniForge (`.omniforge-config.json`).
///
/// Формат (`format: omniforge-profile`, `version: 1`) переносит безопасные
/// настройки, пайплайны, профили сжатия и правила горячих папок между
/// Windows и Android. При импорте графы пайплайнов проверяются
/// [PipelineValidator], а `params_json` профилей сжатия должен быть
/// JSON-объектом; некорректные записи пропускаются с предупреждением.
/// Защищённые карточки (`secure_cards`), журналы и кэши
/// не экспортируются. Из настроек исключаются ключи, имя которых содержит
/// `secret`, `token`, `password`, `passwd`, `pin`, `key`, `biometric`,
/// `credential`, `salt` или `hash` (без учёта регистра), а также значения,
/// начинающиеся с `ENC:` (зашифрованные данные).
abstract final class ProfileCodec {
  static const String format = 'omniforge-profile';
  static const int version = 1;
  static const String fileExtension = '.omniforge-config.json';
  static const String schemaUrl =
      'https://omniforge.local/schemas/profile-v1.json';

  static const List<String> _sensitiveKeyFragments = <String>[
    'secret',
    'token',
    'password',
    'passwd',
    'pin',
    'key',
    'biometric',
    'credential',
    'salt',
    'hash',
  ];

  /// Префиксы настроек, влияющих на безопасность или сеть: при импорте
  /// профиля пропускаются с предупреждением.
  static const List<String> _blockedImportPrefixes = <String>[
    'api.',
    'integration.',
    'security.',
    'update.',
  ];

  static const Set<String> _topLevelFields = <String>{
    r'$schema',
    'format',
    'version',
    'exported_at',
    'exportedAt',
    'app_version',
    'appVersion',
    'settings',
    'pipelines',
    'compression_profiles',
    'compressionProfiles',
    'watch_folders',
    'watchFolders',
  };

  static const Set<String> _pipelineFields = <String>{
    'id',
    'name',
    'description',
    'version',
    'graph_json',
    'graphJson',
    'is_favorite',
    'isFavorite',
    'created_at',
    'createdAt',
    'updated_at',
    'updatedAt',
  };

  static const Set<String> _compressionProfileFields = <String>{
    'id',
    'name',
    'kind',
    'params_json',
    'paramsJson',
    'is_builtin',
    'isBuiltin',
    'created_at',
    'createdAt',
  };

  static const Set<String> _watchFolderFields = <String>{
    'id',
    'source_dir',
    'sourceDir',
    'extension_filter',
    'extensionFilter',
    'pipeline_id',
    'pipelineId',
    'dest_dir',
    'destDir',
    'settle_ms',
    'settleMs',
    'enabled',
    'last_event_at',
    'lastEventAt',
  };

  static final Random _random = Random.secure();

  /// Ключ настройки похож на секрет и не должен попадать в профиль/из файла.
  static bool isSensitiveSettingKey(String key) {
    final lower = key.toLowerCase();
    for (final fragment in _sensitiveKeyFragments) {
      if (lower.contains(fragment)) return true;
    }
    return false;
  }

  static bool _isEncryptedSettingValue(String value) =>
      value.startsWith('ENC:');

  /// Ключ настройки влияет на безопасность/сеть и не импортируется из
  /// файла профиля.
  static bool isBlockedImportSettingKey(String key) {
    final lower = key.trim().toLowerCase();
    for (final prefix in _blockedImportPrefixes) {
      if (lower.startsWith(prefix)) return true;
    }
    return false;
  }

  /// Экспортирует текущее состояние БД в JSON-объект профиля.
  ///
  /// [extraSettingsWhitelist] позволяет явно включить в экспорт отдельные
  /// ключи настроек, отсеянные эвристикой секретов (значения `ENC:` всё равно
  /// не экспортируются). Настройки безопасности/сети (`api.*`, `integration.*`,
  /// `security.*`, `update.*`) не экспортируются и не импортируются, поэтому
  /// секреты webhooks и прочие сетевые параметры не попадают в файл профиля.
  static Future<Map<String, Object?>> exportProfile(
    AppDatabase database, {
    String? appVersion,
    Set<String>? extraSettingsWhitelist,
  }) async {
    final allSettings = await database.allSettings();
    final whitelist = extraSettingsWhitelist ?? const <String>{};
    final safeSettings = <String, String>{};
    final sortedKeys = allSettings.keys.toList(growable: false)..sort();
    for (final key in sortedKeys) {
      final value = allSettings[key] ?? '';
      if (_isEncryptedSettingValue(value)) continue;
      if (isBlockedImportSettingKey(key)) continue;
      if (!whitelist.contains(key) && isSensitiveSettingKey(key)) continue;
      safeSettings[key] = value;
    }

    final pipelines = await database.listPipelines();
    final compressionProfiles = await database.listCompressionProfiles();
    final watchFolders = await database.listWatchFolders();

    final exportedAt = DateTime.now().toUtc().toIso8601String();
    final versionText = appVersion?.trim();
    return <String, Object?>{
      r'$schema': schemaUrl,
      'format': format,
      'version': version,
      'exported_at': exportedAt,
      if (versionText != null && versionText.isNotEmpty)
        'app_version': versionText,
      'settings': safeSettings,
      'pipelines': <Map<String, Object?>>[
        for (final pipeline in pipelines)
          <String, Object?>{
            'id': pipeline.id,
            'name': pipeline.name,
            'description': pipeline.description,
            'version': pipeline.version,
            'graph_json': PipelineCatalog.redactSecretParamsInGraphJson(
              pipeline.graphJson,
            ),
            'is_favorite': pipeline.isFavorite,
            'created_at': pipeline.createdAt,
            'updated_at': pipeline.updatedAt,
          },
      ],
      'compression_profiles': <Map<String, Object?>>[
        for (final profile in compressionProfiles)
          <String, Object?>{
            'id': profile.id,
            'name': profile.name,
            'kind': profile.kind,
            'params_json': profile.paramsJson,
            'is_builtin': profile.isBuiltin,
            'created_at': profile.createdAt,
          },
      ],
      'watch_folders': <Map<String, Object?>>[
        for (final folder in watchFolders)
          <String, Object?>{
            'id': folder.id,
            'source_dir': folder.sourceDir,
            'extension_filter': folder.extensionFilter,
            'pipeline_id': folder.pipelineId,
            'dest_dir': folder.destDir,
            'settle_ms': folder.settleMs,
            'enabled': folder.enabled,
            'last_event_at': folder.lastEventAt,
          },
      ],
    };
  }

  /// Кодирует профиль в UTF-8 JSON (без BOM).
  static Future<Uint8List> encodeProfile(
    AppDatabase database, {
    String? appVersion,
    bool pretty = true,
    Set<String>? extraSettingsWhitelist,
  }) async {
    final map = await exportProfile(
      database,
      appVersion: appVersion,
      extraSettingsWhitelist: extraSettingsWhitelist,
    );
    final text = pretty
        ? '${const JsonEncoder.withIndent('  ').convert(map)}\n'
        : jsonEncode(map);
    return Uint8List.fromList(utf8.encode(text));
  }

  /// Атомарно пишет профиль в [file] (временный файл рядом + rename).
  static Future<void> writeProfileFile(
    File file,
    AppDatabase database, {
    String? appVersion,
    bool pretty = true,
  }) async {
    final bytes = await encodeProfile(
      database,
      appVersion: appVersion,
      pretty: pretty,
    );
    final parent = file.parent;
    final tempName =
        '.${p.basename(file.path)}.tmp-'
        '${DateTime.now().microsecondsSinceEpoch}-'
        '${_random.nextInt(1 << 31)}';
    final temp = File(p.join(parent.path, tempName));
    try {
      await parent.create(recursive: true);
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename(file.path);
    } on Object catch (error) {
      try {
        if (await temp.exists()) await temp.delete();
      } on Object catch (cleanupError) {
        AppLogger.warn(
          'config',
          'Не удалось удалить временный файл профиля: $cleanupError',
        );
      }
      if (error is ProfileCodecException) rethrow;
      throw ProfileCodecException(
        'Не удалось записать файл профиля «${file.path}»: $error',
        cause: error,
      );
    }
  }

  /// Импортирует уже декодированный JSON-объект профиля.
  static Future<ProfileImportResult> importProfileMap(
    AppDatabase database,
    Map<String, Object?> profile, {
    bool overwriteExisting = true,
  }) async {
    final formatValue = profile['format'];
    if (formatValue is! String || formatValue.trim().isEmpty) {
      throw const ProfileCodecException(
        'В профиле отсутствует обязательное поле format.',
      );
    }
    if (formatValue != format) {
      throw ProfileCodecException(
        'Неподдерживаемый формат профиля: «$formatValue». '
        'Ожидается «$format».',
      );
    }
    final versionValue = _intOrNull(profile['version']);
    if (versionValue == null) {
      throw const ProfileCodecException(
        'В профиле отсутствует корректная версия формата.',
      );
    }
    if (versionValue > version) {
      throw ProfileCodecException(
        'Версия профиля $versionValue не поддерживается: '
        'поддерживается версия до $version.',
      );
    }
    if (versionValue < version) {
      throw ProfileCodecException(
        'Некорректная версия профиля: $versionValue.',
      );
    }

    // Все записи импорта выполняются одной транзакцией: ошибка в любой
    // секции (например, watch_folders не массив) откатывает изменения целиком.
    return database.transaction(() async {
      final warnings = <String>[];
      for (final key in profile.keys) {
        if (!_topLevelFields.contains(key)) {
          warnings.add('Неизвестное поле профиля «$key» проигнорировано.');
        }
      }

      var settingsImported = 0;
      if (_hasField(profile, const <String>['settings'])) {
        settingsImported = await _importSettings(
          database,
          _field(profile, const <String>['settings']),
          warnings,
          overwriteExisting: overwriteExisting,
        );
      }

      var pipelinesImported = 0;
      if (_hasField(profile, const <String>['pipelines'])) {
        final rawPipelines = _field(profile, const <String>['pipelines']);
        if (rawPipelines is! List) {
          throw const ProfileCodecException(
            'Поле pipelines должно быть списком.',
          );
        }
        pipelinesImported = await _importPipelines(
          database,
          rawPipelines,
          warnings,
          overwriteExisting: overwriteExisting,
        );
      }

      var compressionProfilesImported = 0;
      if (_hasField(profile, const <String>[
        'compression_profiles',
        'compressionProfiles',
      ])) {
        final rawProfiles = _field(profile, const <String>[
          'compression_profiles',
          'compressionProfiles',
        ]);
        if (rawProfiles is! List) {
          throw const ProfileCodecException(
            'Поле compression_profiles должно быть списком.',
          );
        }
        compressionProfilesImported = await _importCompressionProfiles(
          database,
          rawProfiles,
          warnings,
          overwriteExisting: overwriteExisting,
        );
      }

      var watchFoldersImported = 0;
      if (_hasField(profile, const <String>['watch_folders', 'watchFolders'])) {
        final rawWatchFolders = _field(profile, const <String>[
          'watch_folders',
          'watchFolders',
        ]);
        if (rawWatchFolders is! List) {
          throw const ProfileCodecException(
            'Поле watch_folders должно быть списком.',
          );
        }
        watchFoldersImported = await _importWatchFolders(
          database,
          rawWatchFolders,
          warnings,
          overwriteExisting: overwriteExisting,
        );
      }

      return ProfileImportResult(
        settingsImported: settingsImported,
        pipelinesImported: pipelinesImported,
        compressionProfilesImported: compressionProfilesImported,
        watchFoldersImported: watchFoldersImported,
        warnings: List<String>.unmodifiable(warnings),
        profile: profile,
      );
    });
  }

  /// Импортирует профиль из байтов UTF-8 (допустим BOM).
  static Future<ProfileImportResult> importProfileBytes(
    AppDatabase database,
    List<int> bytes, {
    bool overwriteExisting = true,
  }) async {
    var data = bytes;
    if (data.length >= 3 &&
        data[0] == 0xEF &&
        data[1] == 0xBB &&
        data[2] == 0xBF) {
      data = data.sublist(3);
    }
    final String text;
    try {
      text = utf8.decode(data);
    } on FormatException catch (error) {
      throw ProfileCodecException(
        'Файл профиля не является корректным UTF-8.',
        cause: error,
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException catch (error) {
      throw ProfileCodecException(
        'Файл профиля содержит некорректный JSON.',
        cause: error,
      );
    }
    final map = _asStringKeyMap(decoded);
    if (map == null) {
      throw const ProfileCodecException(
        'Корень файла профиля должен быть JSON-объектом.',
      );
    }
    return importProfileMap(
      database,
      map,
      overwriteExisting: overwriteExisting,
    );
  }

  /// Читает и импортирует файл профиля.
  static Future<ProfileImportResult> importProfileFile(
    AppDatabase database,
    File file, {
    bool overwriteExisting = true,
  }) async {
    final List<int> bytes;
    try {
      bytes = await file.readAsBytes();
    } on Object catch (error) {
      throw ProfileCodecException(
        'Не удалось прочитать файл профиля «${file.path}»: $error',
        cause: error,
      );
    }
    return importProfileBytes(
      database,
      bytes,
      overwriteExisting: overwriteExisting,
    );
  }

  static Future<int> _importSettings(
    AppDatabase database,
    Object? raw,
    List<String> warnings, {
    required bool overwriteExisting,
  }) async {
    final map = _asStringKeyMap(raw);
    if (map == null) {
      throw const ProfileCodecException(
        'Поле settings должно быть JSON-объектом.',
      );
    }
    final existing = overwriteExisting
        ? const <String, String>{}
        : await database.allSettings();
    var count = 0;
    for (final entry in map.entries) {
      final key = entry.key;
      final value = entry.value;
      if (key.trim().isEmpty) {
        warnings.add('Настройка с пустым ключом пропущена.');
        continue;
      }
      if (value is! String) {
        warnings.add(
          'Настройка «$key» пропущена: значение должно быть строкой.',
        );
        continue;
      }
      if (isSensitiveSettingKey(key)) {
        warnings.add('Настройка «$key» пропущена: ключ относится к секретам.');
        continue;
      }
      if (isBlockedImportSettingKey(key)) {
        warnings.add(
          'Настройка «$key» пропущена: влияет на безопасность или сеть.',
        );
        continue;
      }
      if (_isEncryptedSettingValue(value)) {
        warnings.add(
          'Настройка «$key» пропущена: значение зашифровано (ENC:).',
        );
        continue;
      }
      if (!overwriteExisting && existing.containsKey(key)) {
        warnings.add('Настройка «$key» уже существует и пропущена.');
        continue;
      }
      await database.setSetting(key, value);
      count++;
    }
    return count;
  }

  static Future<int> _importPipelines(
    AppDatabase database,
    List<Object?> items,
    List<String> warnings, {
    required bool overwriteExisting,
  }) async {
    final existingIds = overwriteExisting
        ? <String>{}
        : <String>{
            for (final pipeline in await database.listPipelines()) pipeline.id,
          };
    var count = 0;
    for (var index = 0; index < items.length; index++) {
      final fallbackLabel = 'Пайплайн #${index + 1}';
      final map = _asStringKeyMap(items[index]);
      if (map == null) {
        warnings.add('$fallbackLabel пропущен: элемент не является объектом.');
        continue;
      }
      final id = _nonEmptyString(map['id']);
      final label = id == null ? fallbackLabel : 'Пайплайн «$id»';
      _warnUnknownFields(map, _pipelineFields, label, warnings);
      if (id == null) {
        warnings.add('$fallbackLabel пропущен: отсутствует id.');
        continue;
      }
      final name = _nonEmptyString(map['name']);
      if (name == null) {
        warnings.add('$label пропущен: отсутствует name.');
        continue;
      }
      final graphValue = _field(map, const <String>['graph_json', 'graphJson']);
      if (graphValue is! String || graphValue.trim().isEmpty) {
        warnings.add('$label пропущен: отсутствует graph_json.');
        continue;
      }
      final graphError = _pipelineGraphError(graphValue);
      if (graphError != null) {
        warnings.add(
          '$label пропущен: некорректный граф пайплайна: $graphError',
        );
        continue;
      }
      if (!overwriteExisting && existingIds.contains(id)) {
        warnings.add('$label уже существует и пропущен.');
        continue;
      }
      final now = DateTime.now().millisecondsSinceEpoch;
      final description = _optionalString(
        map,
        const <String>['description'],
        '',
        warnings,
        label,
      );
      final pipelineVersion = _optionalInt(
        map,
        const <String>['version'],
        1,
        warnings,
        label,
      );
      final isFavorite = _optionalBool(
        map,
        const <String>['is_favorite', 'isFavorite'],
        false,
        warnings,
        label,
      );
      final createdAt = _optionalInt(
        map,
        const <String>['created_at', 'createdAt'],
        now,
        warnings,
        label,
      );
      final updatedAt = _optionalInt(
        map,
        const <String>['updated_at', 'updatedAt'],
        now,
        warnings,
        label,
      );
      await database.upsertPipeline(
        PipelinesCompanion(
          id: Value<String>(id),
          name: Value<String>(name),
          description: Value<String>(description),
          version: Value<int>(pipelineVersion),
          graphJson: Value<String>(graphValue),
          isFavorite: Value<bool>(isFavorite),
          createdAt: Value<int>(createdAt),
          updatedAt: Value<int>(updatedAt),
        ),
      );
      existingIds.add(id);
      count++;
    }
    return count;
  }

  static Future<int> _importCompressionProfiles(
    AppDatabase database,
    List<Object?> items,
    List<String> warnings, {
    required bool overwriteExisting,
  }) async {
    final existingIds = overwriteExisting
        ? <String>{}
        : <String>{
            for (final profile in await database.listCompressionProfiles())
              profile.id,
          };
    var count = 0;
    for (var index = 0; index < items.length; index++) {
      final fallbackLabel = 'Профиль сжатия #${index + 1}';
      final map = _asStringKeyMap(items[index]);
      if (map == null) {
        warnings.add('$fallbackLabel пропущен: элемент не является объектом.');
        continue;
      }
      final id = _nonEmptyString(map['id']);
      final label = id == null ? fallbackLabel : 'Профиль сжатия «$id»';
      _warnUnknownFields(map, _compressionProfileFields, label, warnings);
      if (id == null) {
        warnings.add('$fallbackLabel пропущен: отсутствует id.');
        continue;
      }
      final name = _nonEmptyString(map['name']);
      if (name == null) {
        warnings.add('$label пропущен: отсутствует name.');
        continue;
      }
      final kind = _nonEmptyString(map['kind']);
      if (kind == null) {
        warnings.add('$label пропущен: отсутствует kind.');
        continue;
      }
      final paramsValue = _field(map, const <String>[
        'params_json',
        'paramsJson',
      ]);
      if (paramsValue is! String || paramsValue.trim().isEmpty) {
        warnings.add('$label пропущен: отсутствует params_json.');
        continue;
      }
      if (!_isJsonObjectString(paramsValue)) {
        warnings.add('$label пропущен: params_json должен быть JSON-объектом.');
        continue;
      }
      if (!overwriteExisting && existingIds.contains(id)) {
        warnings.add('$label уже существует и пропущен.');
        continue;
      }
      final now = DateTime.now().millisecondsSinceEpoch;
      final isBuiltin = _optionalBool(
        map,
        const <String>['is_builtin', 'isBuiltin'],
        false,
        warnings,
        label,
      );
      final createdAt = _optionalInt(
        map,
        const <String>['created_at', 'createdAt'],
        now,
        warnings,
        label,
      );
      await database.upsertCompressionProfile(
        CompressionProfilesCompanion(
          id: Value<String>(id),
          name: Value<String>(name),
          kind: Value<String>(kind),
          paramsJson: Value<String>(paramsValue),
          isBuiltin: Value<bool>(isBuiltin),
          createdAt: Value<int>(createdAt),
        ),
      );
      existingIds.add(id);
      count++;
    }
    return count;
  }

  static Future<int> _importWatchFolders(
    AppDatabase database,
    List<Object?> items,
    List<String> warnings, {
    required bool overwriteExisting,
  }) async {
    final knownPipelineIds = <String>{
      for (final pipeline in await database.listPipelines()) pipeline.id,
    };
    final existingIds = overwriteExisting
        ? <String>{}
        : <String>{
            for (final folder in await database.listWatchFolders()) folder.id,
          };
    var count = 0;
    for (var index = 0; index < items.length; index++) {
      final fallbackLabel = 'Правило горячей папки #${index + 1}';
      final map = _asStringKeyMap(items[index]);
      if (map == null) {
        warnings.add('$fallbackLabel пропущено: элемент не является объектом.');
        continue;
      }
      final id = _nonEmptyString(map['id']);
      final label = id == null ? fallbackLabel : 'Правило горячей папки «$id»';
      _warnUnknownFields(map, _watchFolderFields, label, warnings);
      if (id == null) {
        warnings.add('$fallbackLabel пропущено: отсутствует id.');
        continue;
      }
      final sourceDir = _nonEmptyString(
        _field(map, const <String>['source_dir', 'sourceDir']),
      );
      if (sourceDir == null) {
        warnings.add('$label пропущено: отсутствует source_dir.');
        continue;
      }
      final destDir = _nonEmptyString(
        _field(map, const <String>['dest_dir', 'destDir']),
      );
      if (destDir == null) {
        warnings.add('$label пропущено: отсутствует dest_dir.');
        continue;
      }
      final pipelineId = _nonEmptyString(
        _field(map, const <String>['pipeline_id', 'pipelineId']),
      );
      if (pipelineId == null) {
        warnings.add('$label пропущено: отсутствует pipeline_id.');
        continue;
      }
      if (!overwriteExisting && existingIds.contains(id)) {
        warnings.add('$label уже существует и пропущено.');
        continue;
      }
      if (!knownPipelineIds.contains(pipelineId)) {
        warnings.add('$label пропущено: пайплайн «$pipelineId» не найден.');
        continue;
      }
      final extensionFilter = _optionalString(
        map,
        const <String>['extension_filter', 'extensionFilter'],
        '*',
        warnings,
        label,
      );
      final rawSettle = _optionalInt(
        map,
        const <String>['settle_ms', 'settleMs'],
        1500,
        warnings,
        label,
      );
      var settleMs = rawSettle;
      if (settleMs < 0) {
        warnings.add('$label: отрицательное settle_ms заменено на 0.');
        settleMs = 0;
      }
      final enabled = _optionalBool(
        map,
        const <String>['enabled'],
        true,
        warnings,
        label,
      );
      final lastEventAt = _nullableInt(
        _field(map, const <String>['last_event_at', 'lastEventAt']),
        warnings,
        label,
      );
      await database.upsertWatchFolder(
        WatchFoldersCompanion(
          id: Value<String>(id),
          sourceDir: Value<String>(sourceDir),
          extensionFilter: Value<String>(extensionFilter),
          pipelineId: Value<String>(pipelineId),
          destDir: Value<String>(destDir),
          settleMs: Value<int>(settleMs),
          enabled: Value<bool>(enabled),
          lastEventAt: Value<int?>(lastEventAt),
        ),
      );
      existingIds.add(id);
      count++;
    }
    return count;
  }

  static bool _hasField(Map<String, Object?> map, List<String> names) {
    for (final name in names) {
      if (map.containsKey(name)) return true;
    }
    return false;
  }

  static Object? _field(Map<String, Object?> map, List<String> names) {
    for (final name in names) {
      if (map.containsKey(name)) return map[name];
    }
    return null;
  }

  static Map<String, Object?>? _asStringKeyMap(Object? value) {
    if (value is! Map) return null;
    final map = <String, Object?>{};
    for (final entry in value.entries) {
      final key = entry.key;
      if (key is! String) return null;
      map[key] = entry.value;
    }
    return map;
  }

  static String? _nonEmptyString(Object? value) {
    if (value is! String) return null;
    if (value.trim().isEmpty) return null;
    return value;
  }

  static int? _intOrNull(Object? value) {
    if (value is int) return value;
    if (value is num && value.isFinite && value == value.roundToDouble()) {
      return value.toInt();
    }
    return null;
  }

  static String _optionalString(
    Map<String, Object?> map,
    List<String> names,
    String fallback,
    List<String> warnings,
    String label,
  ) {
    final value = _field(map, names);
    if (value == null) return fallback;
    if (value is String) return value;
    warnings.add(
      '$label: поле «${names.first}» должно быть строкой — '
      'использовано значение по умолчанию.',
    );
    return fallback;
  }

  static int _optionalInt(
    Map<String, Object?> map,
    List<String> names,
    int fallback,
    List<String> warnings,
    String label,
  ) {
    final value = _field(map, names);
    if (value == null) return fallback;
    final parsed = _intOrNull(value);
    if (parsed != null) return parsed;
    warnings.add(
      '$label: поле «${names.first}» должно быть целым числом — '
      'использовано значение по умолчанию.',
    );
    return fallback;
  }

  static bool _optionalBool(
    Map<String, Object?> map,
    List<String> names,
    bool fallback,
    List<String> warnings,
    String label,
  ) {
    final value = _field(map, names);
    if (value == null) return fallback;
    if (value is bool) return value;
    warnings.add(
      '$label: поле «${names.first}» должно быть логическим — '
      'использовано значение по умолчанию.',
    );
    return fallback;
  }

  static int? _nullableInt(Object? value, List<String> warnings, String label) {
    if (value == null) return null;
    final parsed = _intOrNull(value);
    if (parsed != null) return parsed;
    warnings.add(
      '$label: поле «last_event_at» должно быть целым числом или null — '
      'значение сброшено.',
    );
    return null;
  }

  static void _warnUnknownFields(
    Map<String, Object?> map,
    Set<String> known,
    String label,
    List<String> warnings,
  ) {
    for (final key in map.keys) {
      if (!known.contains(key)) {
        warnings.add('$label: неизвестное поле «$key» проигнорировано.');
      }
    }
  }

  /// Возвращает текст ошибки валидации графа пайплайна или `null`.
  static String? _pipelineGraphError(String source) {
    final PipelineGraph graph;
    try {
      graph = PipelineGraph.decode(source);
    } on FormatException catch (error) {
      return 'некорректный JSON: ${error.message}';
    }
    final errors = PipelineValidator.validate(graph);
    if (errors.isEmpty) return null;
    return errors.join(' ');
  }

  static bool _isJsonObjectString(String source) {
    try {
      return jsonDecode(source) is Map;
    } on FormatException {
      return false;
    }
  }
}
