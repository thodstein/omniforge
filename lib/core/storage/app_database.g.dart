// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'app_database.dart';

// ignore_for_file: type=lint
class $SettingsEntriesTable extends SettingsEntries
    with TableInfo<$SettingsEntriesTable, SettingEntry> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $SettingsEntriesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _keyMeta = const VerificationMeta('key');
  @override
  late final GeneratedColumn<String> key = GeneratedColumn<String>(
    'key',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _valueMeta = const VerificationMeta('value');
  @override
  late final GeneratedColumn<String> value = GeneratedColumn<String>(
    'value',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _updatedAtMeta = const VerificationMeta(
    'updatedAt',
  );
  @override
  late final GeneratedColumn<int> updatedAt = GeneratedColumn<int>(
    'updated_at',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [key, value, updatedAt];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'settings_entries';
  @override
  VerificationContext validateIntegrity(
    Insertable<SettingEntry> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('key')) {
      context.handle(
        _keyMeta,
        key.isAcceptableOrUnknown(data['key']!, _keyMeta),
      );
    } else if (isInserting) {
      context.missing(_keyMeta);
    }
    if (data.containsKey('value')) {
      context.handle(
        _valueMeta,
        value.isAcceptableOrUnknown(data['value']!, _valueMeta),
      );
    } else if (isInserting) {
      context.missing(_valueMeta);
    }
    if (data.containsKey('updated_at')) {
      context.handle(
        _updatedAtMeta,
        updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_updatedAtMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {key};
  @override
  SettingEntry map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return SettingEntry(
      key: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}key'],
      )!,
      value: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}value'],
      )!,
      updatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}updated_at'],
      )!,
    );
  }

  @override
  $SettingsEntriesTable createAlias(String alias) {
    return $SettingsEntriesTable(attachedDatabase, alias);
  }
}

class SettingEntry extends DataClass implements Insertable<SettingEntry> {
  final String key;
  final String value;
  final int updatedAt;
  const SettingEntry({
    required this.key,
    required this.value,
    required this.updatedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['key'] = Variable<String>(key);
    map['value'] = Variable<String>(value);
    map['updated_at'] = Variable<int>(updatedAt);
    return map;
  }

  SettingsEntriesCompanion toCompanion(bool nullToAbsent) {
    return SettingsEntriesCompanion(
      key: Value(key),
      value: Value(value),
      updatedAt: Value(updatedAt),
    );
  }

  factory SettingEntry.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return SettingEntry(
      key: serializer.fromJson<String>(json['key']),
      value: serializer.fromJson<String>(json['value']),
      updatedAt: serializer.fromJson<int>(json['updatedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'key': serializer.toJson<String>(key),
      'value': serializer.toJson<String>(value),
      'updatedAt': serializer.toJson<int>(updatedAt),
    };
  }

  SettingEntry copyWith({String? key, String? value, int? updatedAt}) =>
      SettingEntry(
        key: key ?? this.key,
        value: value ?? this.value,
        updatedAt: updatedAt ?? this.updatedAt,
      );
  SettingEntry copyWithCompanion(SettingsEntriesCompanion data) {
    return SettingEntry(
      key: data.key.present ? data.key.value : this.key,
      value: data.value.present ? data.value.value : this.value,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('SettingEntry(')
          ..write('key: $key, ')
          ..write('value: $value, ')
          ..write('updatedAt: $updatedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(key, value, updatedAt);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is SettingEntry &&
          other.key == this.key &&
          other.value == this.value &&
          other.updatedAt == this.updatedAt);
}

class SettingsEntriesCompanion extends UpdateCompanion<SettingEntry> {
  final Value<String> key;
  final Value<String> value;
  final Value<int> updatedAt;
  final Value<int> rowid;
  const SettingsEntriesCompanion({
    this.key = const Value.absent(),
    this.value = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  SettingsEntriesCompanion.insert({
    required String key,
    required String value,
    required int updatedAt,
    this.rowid = const Value.absent(),
  }) : key = Value(key),
       value = Value(value),
       updatedAt = Value(updatedAt);
  static Insertable<SettingEntry> custom({
    Expression<String>? key,
    Expression<String>? value,
    Expression<int>? updatedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (key != null) 'key': key,
      if (value != null) 'value': value,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  SettingsEntriesCompanion copyWith({
    Value<String>? key,
    Value<String>? value,
    Value<int>? updatedAt,
    Value<int>? rowid,
  }) {
    return SettingsEntriesCompanion(
      key: key ?? this.key,
      value: value ?? this.value,
      updatedAt: updatedAt ?? this.updatedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (key.present) {
      map['key'] = Variable<String>(key.value);
    }
    if (value.present) {
      map['value'] = Variable<String>(value.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<int>(updatedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('SettingsEntriesCompanion(')
          ..write('key: $key, ')
          ..write('value: $value, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $PipelinesTable extends Pipelines
    with TableInfo<$PipelinesTable, Pipeline> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $PipelinesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _nameMeta = const VerificationMeta('name');
  @override
  late final GeneratedColumn<String> name = GeneratedColumn<String>(
    'name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _descriptionMeta = const VerificationMeta(
    'description',
  );
  @override
  late final GeneratedColumn<String> description = GeneratedColumn<String>(
    'description',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _versionMeta = const VerificationMeta(
    'version',
  );
  @override
  late final GeneratedColumn<int> version = GeneratedColumn<int>(
    'version',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(1),
  );
  static const VerificationMeta _graphJsonMeta = const VerificationMeta(
    'graphJson',
  );
  @override
  late final GeneratedColumn<String> graphJson = GeneratedColumn<String>(
    'graph_json',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _isFavoriteMeta = const VerificationMeta(
    'isFavorite',
  );
  @override
  late final GeneratedColumn<bool> isFavorite = GeneratedColumn<bool>(
    'is_favorite',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("is_favorite" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<int> createdAt = GeneratedColumn<int>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _updatedAtMeta = const VerificationMeta(
    'updatedAt',
  );
  @override
  late final GeneratedColumn<int> updatedAt = GeneratedColumn<int>(
    'updated_at',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    name,
    description,
    version,
    graphJson,
    isFavorite,
    createdAt,
    updatedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'pipelines';
  @override
  VerificationContext validateIntegrity(
    Insertable<Pipeline> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('name')) {
      context.handle(
        _nameMeta,
        name.isAcceptableOrUnknown(data['name']!, _nameMeta),
      );
    } else if (isInserting) {
      context.missing(_nameMeta);
    }
    if (data.containsKey('description')) {
      context.handle(
        _descriptionMeta,
        description.isAcceptableOrUnknown(
          data['description']!,
          _descriptionMeta,
        ),
      );
    }
    if (data.containsKey('version')) {
      context.handle(
        _versionMeta,
        version.isAcceptableOrUnknown(data['version']!, _versionMeta),
      );
    }
    if (data.containsKey('graph_json')) {
      context.handle(
        _graphJsonMeta,
        graphJson.isAcceptableOrUnknown(data['graph_json']!, _graphJsonMeta),
      );
    } else if (isInserting) {
      context.missing(_graphJsonMeta);
    }
    if (data.containsKey('is_favorite')) {
      context.handle(
        _isFavoriteMeta,
        isFavorite.isAcceptableOrUnknown(data['is_favorite']!, _isFavoriteMeta),
      );
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    if (data.containsKey('updated_at')) {
      context.handle(
        _updatedAtMeta,
        updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_updatedAtMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  Pipeline map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return Pipeline(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      name: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}name'],
      )!,
      description: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}description'],
      )!,
      version: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}version'],
      )!,
      graphJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}graph_json'],
      )!,
      isFavorite: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}is_favorite'],
      )!,
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}created_at'],
      )!,
      updatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}updated_at'],
      )!,
    );
  }

  @override
  $PipelinesTable createAlias(String alias) {
    return $PipelinesTable(attachedDatabase, alias);
  }
}

class Pipeline extends DataClass implements Insertable<Pipeline> {
  final String id;
  final String name;
  final String description;
  final int version;
  final String graphJson;
  final bool isFavorite;
  final int createdAt;
  final int updatedAt;
  const Pipeline({
    required this.id,
    required this.name,
    required this.description,
    required this.version,
    required this.graphJson,
    required this.isFavorite,
    required this.createdAt,
    required this.updatedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['name'] = Variable<String>(name);
    map['description'] = Variable<String>(description);
    map['version'] = Variable<int>(version);
    map['graph_json'] = Variable<String>(graphJson);
    map['is_favorite'] = Variable<bool>(isFavorite);
    map['created_at'] = Variable<int>(createdAt);
    map['updated_at'] = Variable<int>(updatedAt);
    return map;
  }

  PipelinesCompanion toCompanion(bool nullToAbsent) {
    return PipelinesCompanion(
      id: Value(id),
      name: Value(name),
      description: Value(description),
      version: Value(version),
      graphJson: Value(graphJson),
      isFavorite: Value(isFavorite),
      createdAt: Value(createdAt),
      updatedAt: Value(updatedAt),
    );
  }

  factory Pipeline.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return Pipeline(
      id: serializer.fromJson<String>(json['id']),
      name: serializer.fromJson<String>(json['name']),
      description: serializer.fromJson<String>(json['description']),
      version: serializer.fromJson<int>(json['version']),
      graphJson: serializer.fromJson<String>(json['graphJson']),
      isFavorite: serializer.fromJson<bool>(json['isFavorite']),
      createdAt: serializer.fromJson<int>(json['createdAt']),
      updatedAt: serializer.fromJson<int>(json['updatedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'name': serializer.toJson<String>(name),
      'description': serializer.toJson<String>(description),
      'version': serializer.toJson<int>(version),
      'graphJson': serializer.toJson<String>(graphJson),
      'isFavorite': serializer.toJson<bool>(isFavorite),
      'createdAt': serializer.toJson<int>(createdAt),
      'updatedAt': serializer.toJson<int>(updatedAt),
    };
  }

  Pipeline copyWith({
    String? id,
    String? name,
    String? description,
    int? version,
    String? graphJson,
    bool? isFavorite,
    int? createdAt,
    int? updatedAt,
  }) => Pipeline(
    id: id ?? this.id,
    name: name ?? this.name,
    description: description ?? this.description,
    version: version ?? this.version,
    graphJson: graphJson ?? this.graphJson,
    isFavorite: isFavorite ?? this.isFavorite,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
  );
  Pipeline copyWithCompanion(PipelinesCompanion data) {
    return Pipeline(
      id: data.id.present ? data.id.value : this.id,
      name: data.name.present ? data.name.value : this.name,
      description: data.description.present
          ? data.description.value
          : this.description,
      version: data.version.present ? data.version.value : this.version,
      graphJson: data.graphJson.present ? data.graphJson.value : this.graphJson,
      isFavorite: data.isFavorite.present
          ? data.isFavorite.value
          : this.isFavorite,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('Pipeline(')
          ..write('id: $id, ')
          ..write('name: $name, ')
          ..write('description: $description, ')
          ..write('version: $version, ')
          ..write('graphJson: $graphJson, ')
          ..write('isFavorite: $isFavorite, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    name,
    description,
    version,
    graphJson,
    isFavorite,
    createdAt,
    updatedAt,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is Pipeline &&
          other.id == this.id &&
          other.name == this.name &&
          other.description == this.description &&
          other.version == this.version &&
          other.graphJson == this.graphJson &&
          other.isFavorite == this.isFavorite &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt);
}

class PipelinesCompanion extends UpdateCompanion<Pipeline> {
  final Value<String> id;
  final Value<String> name;
  final Value<String> description;
  final Value<int> version;
  final Value<String> graphJson;
  final Value<bool> isFavorite;
  final Value<int> createdAt;
  final Value<int> updatedAt;
  final Value<int> rowid;
  const PipelinesCompanion({
    this.id = const Value.absent(),
    this.name = const Value.absent(),
    this.description = const Value.absent(),
    this.version = const Value.absent(),
    this.graphJson = const Value.absent(),
    this.isFavorite = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  PipelinesCompanion.insert({
    required String id,
    required String name,
    this.description = const Value.absent(),
    this.version = const Value.absent(),
    required String graphJson,
    this.isFavorite = const Value.absent(),
    required int createdAt,
    required int updatedAt,
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       name = Value(name),
       graphJson = Value(graphJson),
       createdAt = Value(createdAt),
       updatedAt = Value(updatedAt);
  static Insertable<Pipeline> custom({
    Expression<String>? id,
    Expression<String>? name,
    Expression<String>? description,
    Expression<int>? version,
    Expression<String>? graphJson,
    Expression<bool>? isFavorite,
    Expression<int>? createdAt,
    Expression<int>? updatedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (name != null) 'name': name,
      if (description != null) 'description': description,
      if (version != null) 'version': version,
      if (graphJson != null) 'graph_json': graphJson,
      if (isFavorite != null) 'is_favorite': isFavorite,
      if (createdAt != null) 'created_at': createdAt,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  PipelinesCompanion copyWith({
    Value<String>? id,
    Value<String>? name,
    Value<String>? description,
    Value<int>? version,
    Value<String>? graphJson,
    Value<bool>? isFavorite,
    Value<int>? createdAt,
    Value<int>? updatedAt,
    Value<int>? rowid,
  }) {
    return PipelinesCompanion(
      id: id ?? this.id,
      name: name ?? this.name,
      description: description ?? this.description,
      version: version ?? this.version,
      graphJson: graphJson ?? this.graphJson,
      isFavorite: isFavorite ?? this.isFavorite,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (name.present) {
      map['name'] = Variable<String>(name.value);
    }
    if (description.present) {
      map['description'] = Variable<String>(description.value);
    }
    if (version.present) {
      map['version'] = Variable<int>(version.value);
    }
    if (graphJson.present) {
      map['graph_json'] = Variable<String>(graphJson.value);
    }
    if (isFavorite.present) {
      map['is_favorite'] = Variable<bool>(isFavorite.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<int>(createdAt.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<int>(updatedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('PipelinesCompanion(')
          ..write('id: $id, ')
          ..write('name: $name, ')
          ..write('description: $description, ')
          ..write('version: $version, ')
          ..write('graphJson: $graphJson, ')
          ..write('isFavorite: $isFavorite, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $CompressionProfilesTable extends CompressionProfiles
    with TableInfo<$CompressionProfilesTable, CompressionProfile> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $CompressionProfilesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _nameMeta = const VerificationMeta('name');
  @override
  late final GeneratedColumn<String> name = GeneratedColumn<String>(
    'name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _kindMeta = const VerificationMeta('kind');
  @override
  late final GeneratedColumn<String> kind = GeneratedColumn<String>(
    'kind',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _paramsJsonMeta = const VerificationMeta(
    'paramsJson',
  );
  @override
  late final GeneratedColumn<String> paramsJson = GeneratedColumn<String>(
    'params_json',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _isBuiltinMeta = const VerificationMeta(
    'isBuiltin',
  );
  @override
  late final GeneratedColumn<bool> isBuiltin = GeneratedColumn<bool>(
    'is_builtin',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("is_builtin" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<int> createdAt = GeneratedColumn<int>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    name,
    kind,
    paramsJson,
    isBuiltin,
    createdAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'compression_profiles';
  @override
  VerificationContext validateIntegrity(
    Insertable<CompressionProfile> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('name')) {
      context.handle(
        _nameMeta,
        name.isAcceptableOrUnknown(data['name']!, _nameMeta),
      );
    } else if (isInserting) {
      context.missing(_nameMeta);
    }
    if (data.containsKey('kind')) {
      context.handle(
        _kindMeta,
        kind.isAcceptableOrUnknown(data['kind']!, _kindMeta),
      );
    } else if (isInserting) {
      context.missing(_kindMeta);
    }
    if (data.containsKey('params_json')) {
      context.handle(
        _paramsJsonMeta,
        paramsJson.isAcceptableOrUnknown(data['params_json']!, _paramsJsonMeta),
      );
    } else if (isInserting) {
      context.missing(_paramsJsonMeta);
    }
    if (data.containsKey('is_builtin')) {
      context.handle(
        _isBuiltinMeta,
        isBuiltin.isAcceptableOrUnknown(data['is_builtin']!, _isBuiltinMeta),
      );
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  CompressionProfile map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return CompressionProfile(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      name: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}name'],
      )!,
      kind: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}kind'],
      )!,
      paramsJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}params_json'],
      )!,
      isBuiltin: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}is_builtin'],
      )!,
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}created_at'],
      )!,
    );
  }

  @override
  $CompressionProfilesTable createAlias(String alias) {
    return $CompressionProfilesTable(attachedDatabase, alias);
  }
}

class CompressionProfile extends DataClass
    implements Insertable<CompressionProfile> {
  final String id;
  final String name;

  /// `pdf`, `image`, `video`, `audio`.
  final String kind;
  final String paramsJson;
  final bool isBuiltin;
  final int createdAt;
  const CompressionProfile({
    required this.id,
    required this.name,
    required this.kind,
    required this.paramsJson,
    required this.isBuiltin,
    required this.createdAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['name'] = Variable<String>(name);
    map['kind'] = Variable<String>(kind);
    map['params_json'] = Variable<String>(paramsJson);
    map['is_builtin'] = Variable<bool>(isBuiltin);
    map['created_at'] = Variable<int>(createdAt);
    return map;
  }

  CompressionProfilesCompanion toCompanion(bool nullToAbsent) {
    return CompressionProfilesCompanion(
      id: Value(id),
      name: Value(name),
      kind: Value(kind),
      paramsJson: Value(paramsJson),
      isBuiltin: Value(isBuiltin),
      createdAt: Value(createdAt),
    );
  }

  factory CompressionProfile.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return CompressionProfile(
      id: serializer.fromJson<String>(json['id']),
      name: serializer.fromJson<String>(json['name']),
      kind: serializer.fromJson<String>(json['kind']),
      paramsJson: serializer.fromJson<String>(json['paramsJson']),
      isBuiltin: serializer.fromJson<bool>(json['isBuiltin']),
      createdAt: serializer.fromJson<int>(json['createdAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'name': serializer.toJson<String>(name),
      'kind': serializer.toJson<String>(kind),
      'paramsJson': serializer.toJson<String>(paramsJson),
      'isBuiltin': serializer.toJson<bool>(isBuiltin),
      'createdAt': serializer.toJson<int>(createdAt),
    };
  }

  CompressionProfile copyWith({
    String? id,
    String? name,
    String? kind,
    String? paramsJson,
    bool? isBuiltin,
    int? createdAt,
  }) => CompressionProfile(
    id: id ?? this.id,
    name: name ?? this.name,
    kind: kind ?? this.kind,
    paramsJson: paramsJson ?? this.paramsJson,
    isBuiltin: isBuiltin ?? this.isBuiltin,
    createdAt: createdAt ?? this.createdAt,
  );
  CompressionProfile copyWithCompanion(CompressionProfilesCompanion data) {
    return CompressionProfile(
      id: data.id.present ? data.id.value : this.id,
      name: data.name.present ? data.name.value : this.name,
      kind: data.kind.present ? data.kind.value : this.kind,
      paramsJson: data.paramsJson.present
          ? data.paramsJson.value
          : this.paramsJson,
      isBuiltin: data.isBuiltin.present ? data.isBuiltin.value : this.isBuiltin,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('CompressionProfile(')
          ..write('id: $id, ')
          ..write('name: $name, ')
          ..write('kind: $kind, ')
          ..write('paramsJson: $paramsJson, ')
          ..write('isBuiltin: $isBuiltin, ')
          ..write('createdAt: $createdAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode =>
      Object.hash(id, name, kind, paramsJson, isBuiltin, createdAt);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is CompressionProfile &&
          other.id == this.id &&
          other.name == this.name &&
          other.kind == this.kind &&
          other.paramsJson == this.paramsJson &&
          other.isBuiltin == this.isBuiltin &&
          other.createdAt == this.createdAt);
}

class CompressionProfilesCompanion extends UpdateCompanion<CompressionProfile> {
  final Value<String> id;
  final Value<String> name;
  final Value<String> kind;
  final Value<String> paramsJson;
  final Value<bool> isBuiltin;
  final Value<int> createdAt;
  final Value<int> rowid;
  const CompressionProfilesCompanion({
    this.id = const Value.absent(),
    this.name = const Value.absent(),
    this.kind = const Value.absent(),
    this.paramsJson = const Value.absent(),
    this.isBuiltin = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  CompressionProfilesCompanion.insert({
    required String id,
    required String name,
    required String kind,
    required String paramsJson,
    this.isBuiltin = const Value.absent(),
    required int createdAt,
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       name = Value(name),
       kind = Value(kind),
       paramsJson = Value(paramsJson),
       createdAt = Value(createdAt);
  static Insertable<CompressionProfile> custom({
    Expression<String>? id,
    Expression<String>? name,
    Expression<String>? kind,
    Expression<String>? paramsJson,
    Expression<bool>? isBuiltin,
    Expression<int>? createdAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (name != null) 'name': name,
      if (kind != null) 'kind': kind,
      if (paramsJson != null) 'params_json': paramsJson,
      if (isBuiltin != null) 'is_builtin': isBuiltin,
      if (createdAt != null) 'created_at': createdAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  CompressionProfilesCompanion copyWith({
    Value<String>? id,
    Value<String>? name,
    Value<String>? kind,
    Value<String>? paramsJson,
    Value<bool>? isBuiltin,
    Value<int>? createdAt,
    Value<int>? rowid,
  }) {
    return CompressionProfilesCompanion(
      id: id ?? this.id,
      name: name ?? this.name,
      kind: kind ?? this.kind,
      paramsJson: paramsJson ?? this.paramsJson,
      isBuiltin: isBuiltin ?? this.isBuiltin,
      createdAt: createdAt ?? this.createdAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (name.present) {
      map['name'] = Variable<String>(name.value);
    }
    if (kind.present) {
      map['kind'] = Variable<String>(kind.value);
    }
    if (paramsJson.present) {
      map['params_json'] = Variable<String>(paramsJson.value);
    }
    if (isBuiltin.present) {
      map['is_builtin'] = Variable<bool>(isBuiltin.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<int>(createdAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('CompressionProfilesCompanion(')
          ..write('id: $id, ')
          ..write('name: $name, ')
          ..write('kind: $kind, ')
          ..write('paramsJson: $paramsJson, ')
          ..write('isBuiltin: $isBuiltin, ')
          ..write('createdAt: $createdAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $JobsTable extends Jobs with TableInfo<$JobsTable, Job> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $JobsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _kindMeta = const VerificationMeta('kind');
  @override
  late final GeneratedColumn<String> kind = GeneratedColumn<String>(
    'kind',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _pipelineIdMeta = const VerificationMeta(
    'pipelineId',
  );
  @override
  late final GeneratedColumn<String> pipelineId = GeneratedColumn<String>(
    'pipeline_id',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES pipelines (id) ON DELETE SET NULL',
    ),
  );
  static const VerificationMeta _statusMeta = const VerificationMeta('status');
  @override
  late final GeneratedColumn<String> status = GeneratedColumn<String>(
    'status',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(JobStatus.queued),
  );
  static const VerificationMeta _priorityMeta = const VerificationMeta(
    'priority',
  );
  @override
  late final GeneratedColumn<int> priority = GeneratedColumn<int>(
    'priority',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(JobPriority.normal),
  );
  static const VerificationMeta _progressMeta = const VerificationMeta(
    'progress',
  );
  @override
  late final GeneratedColumn<double> progress = GeneratedColumn<double>(
    'progress',
    aliasedName,
    false,
    type: DriftSqlType.double,
    requiredDuringInsert: false,
    defaultValue: const Constant(0.0),
  );
  static const VerificationMeta _stageMeta = const VerificationMeta('stage');
  @override
  late final GeneratedColumn<String> stage = GeneratedColumn<String>(
    'stage',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _inputJsonMeta = const VerificationMeta(
    'inputJson',
  );
  @override
  late final GeneratedColumn<String> inputJson = GeneratedColumn<String>(
    'input_json',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _outputJsonMeta = const VerificationMeta(
    'outputJson',
  );
  @override
  late final GeneratedColumn<String> outputJson = GeneratedColumn<String>(
    'output_json',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _errorMeta = const VerificationMeta('error');
  @override
  late final GeneratedColumn<String> error = GeneratedColumn<String>(
    'error',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<int> createdAt = GeneratedColumn<int>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _startedAtMeta = const VerificationMeta(
    'startedAt',
  );
  @override
  late final GeneratedColumn<int> startedAt = GeneratedColumn<int>(
    'started_at',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _finishedAtMeta = const VerificationMeta(
    'finishedAt',
  );
  @override
  late final GeneratedColumn<int> finishedAt = GeneratedColumn<int>(
    'finished_at',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _durationMsMeta = const VerificationMeta(
    'durationMs',
  );
  @override
  late final GeneratedColumn<int> durationMs = GeneratedColumn<int>(
    'duration_ms',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _bytesInMeta = const VerificationMeta(
    'bytesIn',
  );
  @override
  late final GeneratedColumn<int> bytesIn = GeneratedColumn<int>(
    'bytes_in',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _bytesOutMeta = const VerificationMeta(
    'bytesOut',
  );
  @override
  late final GeneratedColumn<int> bytesOut = GeneratedColumn<int>(
    'bytes_out',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    kind,
    pipelineId,
    status,
    priority,
    progress,
    stage,
    inputJson,
    outputJson,
    error,
    createdAt,
    startedAt,
    finishedAt,
    durationMs,
    bytesIn,
    bytesOut,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'jobs';
  @override
  VerificationContext validateIntegrity(
    Insertable<Job> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('kind')) {
      context.handle(
        _kindMeta,
        kind.isAcceptableOrUnknown(data['kind']!, _kindMeta),
      );
    } else if (isInserting) {
      context.missing(_kindMeta);
    }
    if (data.containsKey('pipeline_id')) {
      context.handle(
        _pipelineIdMeta,
        pipelineId.isAcceptableOrUnknown(data['pipeline_id']!, _pipelineIdMeta),
      );
    }
    if (data.containsKey('status')) {
      context.handle(
        _statusMeta,
        status.isAcceptableOrUnknown(data['status']!, _statusMeta),
      );
    }
    if (data.containsKey('priority')) {
      context.handle(
        _priorityMeta,
        priority.isAcceptableOrUnknown(data['priority']!, _priorityMeta),
      );
    }
    if (data.containsKey('progress')) {
      context.handle(
        _progressMeta,
        progress.isAcceptableOrUnknown(data['progress']!, _progressMeta),
      );
    }
    if (data.containsKey('stage')) {
      context.handle(
        _stageMeta,
        stage.isAcceptableOrUnknown(data['stage']!, _stageMeta),
      );
    }
    if (data.containsKey('input_json')) {
      context.handle(
        _inputJsonMeta,
        inputJson.isAcceptableOrUnknown(data['input_json']!, _inputJsonMeta),
      );
    } else if (isInserting) {
      context.missing(_inputJsonMeta);
    }
    if (data.containsKey('output_json')) {
      context.handle(
        _outputJsonMeta,
        outputJson.isAcceptableOrUnknown(data['output_json']!, _outputJsonMeta),
      );
    }
    if (data.containsKey('error')) {
      context.handle(
        _errorMeta,
        error.isAcceptableOrUnknown(data['error']!, _errorMeta),
      );
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    if (data.containsKey('started_at')) {
      context.handle(
        _startedAtMeta,
        startedAt.isAcceptableOrUnknown(data['started_at']!, _startedAtMeta),
      );
    }
    if (data.containsKey('finished_at')) {
      context.handle(
        _finishedAtMeta,
        finishedAt.isAcceptableOrUnknown(data['finished_at']!, _finishedAtMeta),
      );
    }
    if (data.containsKey('duration_ms')) {
      context.handle(
        _durationMsMeta,
        durationMs.isAcceptableOrUnknown(data['duration_ms']!, _durationMsMeta),
      );
    }
    if (data.containsKey('bytes_in')) {
      context.handle(
        _bytesInMeta,
        bytesIn.isAcceptableOrUnknown(data['bytes_in']!, _bytesInMeta),
      );
    }
    if (data.containsKey('bytes_out')) {
      context.handle(
        _bytesOutMeta,
        bytesOut.isAcceptableOrUnknown(data['bytes_out']!, _bytesOutMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  Job map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return Job(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      kind: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}kind'],
      )!,
      pipelineId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}pipeline_id'],
      ),
      status: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}status'],
      )!,
      priority: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}priority'],
      )!,
      progress: attachedDatabase.typeMapping.read(
        DriftSqlType.double,
        data['${effectivePrefix}progress'],
      )!,
      stage: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}stage'],
      ),
      inputJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}input_json'],
      )!,
      outputJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}output_json'],
      ),
      error: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}error'],
      ),
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}created_at'],
      )!,
      startedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}started_at'],
      ),
      finishedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}finished_at'],
      ),
      durationMs: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}duration_ms'],
      ),
      bytesIn: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}bytes_in'],
      ),
      bytesOut: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}bytes_out'],
      ),
    );
  }

  @override
  $JobsTable createAlias(String alias) {
    return $JobsTable(attachedDatabase, alias);
  }
}

class Job extends DataClass implements Insertable<Job> {
  final String id;

  /// `ocr`, `pdf.merge`, `pdf.compress`, `image.compress`, `convert`, `transcribe` и т.д.
  final String kind;
  final String? pipelineId;
  final String status;
  final int priority;
  final double progress;
  final String? stage;
  final String inputJson;
  final String? outputJson;
  final String? error;
  final int createdAt;
  final int? startedAt;
  final int? finishedAt;
  final int? durationMs;
  final int? bytesIn;
  final int? bytesOut;
  const Job({
    required this.id,
    required this.kind,
    this.pipelineId,
    required this.status,
    required this.priority,
    required this.progress,
    this.stage,
    required this.inputJson,
    this.outputJson,
    this.error,
    required this.createdAt,
    this.startedAt,
    this.finishedAt,
    this.durationMs,
    this.bytesIn,
    this.bytesOut,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['kind'] = Variable<String>(kind);
    if (!nullToAbsent || pipelineId != null) {
      map['pipeline_id'] = Variable<String>(pipelineId);
    }
    map['status'] = Variable<String>(status);
    map['priority'] = Variable<int>(priority);
    map['progress'] = Variable<double>(progress);
    if (!nullToAbsent || stage != null) {
      map['stage'] = Variable<String>(stage);
    }
    map['input_json'] = Variable<String>(inputJson);
    if (!nullToAbsent || outputJson != null) {
      map['output_json'] = Variable<String>(outputJson);
    }
    if (!nullToAbsent || error != null) {
      map['error'] = Variable<String>(error);
    }
    map['created_at'] = Variable<int>(createdAt);
    if (!nullToAbsent || startedAt != null) {
      map['started_at'] = Variable<int>(startedAt);
    }
    if (!nullToAbsent || finishedAt != null) {
      map['finished_at'] = Variable<int>(finishedAt);
    }
    if (!nullToAbsent || durationMs != null) {
      map['duration_ms'] = Variable<int>(durationMs);
    }
    if (!nullToAbsent || bytesIn != null) {
      map['bytes_in'] = Variable<int>(bytesIn);
    }
    if (!nullToAbsent || bytesOut != null) {
      map['bytes_out'] = Variable<int>(bytesOut);
    }
    return map;
  }

  JobsCompanion toCompanion(bool nullToAbsent) {
    return JobsCompanion(
      id: Value(id),
      kind: Value(kind),
      pipelineId: pipelineId == null && nullToAbsent
          ? const Value.absent()
          : Value(pipelineId),
      status: Value(status),
      priority: Value(priority),
      progress: Value(progress),
      stage: stage == null && nullToAbsent
          ? const Value.absent()
          : Value(stage),
      inputJson: Value(inputJson),
      outputJson: outputJson == null && nullToAbsent
          ? const Value.absent()
          : Value(outputJson),
      error: error == null && nullToAbsent
          ? const Value.absent()
          : Value(error),
      createdAt: Value(createdAt),
      startedAt: startedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(startedAt),
      finishedAt: finishedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(finishedAt),
      durationMs: durationMs == null && nullToAbsent
          ? const Value.absent()
          : Value(durationMs),
      bytesIn: bytesIn == null && nullToAbsent
          ? const Value.absent()
          : Value(bytesIn),
      bytesOut: bytesOut == null && nullToAbsent
          ? const Value.absent()
          : Value(bytesOut),
    );
  }

  factory Job.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return Job(
      id: serializer.fromJson<String>(json['id']),
      kind: serializer.fromJson<String>(json['kind']),
      pipelineId: serializer.fromJson<String?>(json['pipelineId']),
      status: serializer.fromJson<String>(json['status']),
      priority: serializer.fromJson<int>(json['priority']),
      progress: serializer.fromJson<double>(json['progress']),
      stage: serializer.fromJson<String?>(json['stage']),
      inputJson: serializer.fromJson<String>(json['inputJson']),
      outputJson: serializer.fromJson<String?>(json['outputJson']),
      error: serializer.fromJson<String?>(json['error']),
      createdAt: serializer.fromJson<int>(json['createdAt']),
      startedAt: serializer.fromJson<int?>(json['startedAt']),
      finishedAt: serializer.fromJson<int?>(json['finishedAt']),
      durationMs: serializer.fromJson<int?>(json['durationMs']),
      bytesIn: serializer.fromJson<int?>(json['bytesIn']),
      bytesOut: serializer.fromJson<int?>(json['bytesOut']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'kind': serializer.toJson<String>(kind),
      'pipelineId': serializer.toJson<String?>(pipelineId),
      'status': serializer.toJson<String>(status),
      'priority': serializer.toJson<int>(priority),
      'progress': serializer.toJson<double>(progress),
      'stage': serializer.toJson<String?>(stage),
      'inputJson': serializer.toJson<String>(inputJson),
      'outputJson': serializer.toJson<String?>(outputJson),
      'error': serializer.toJson<String?>(error),
      'createdAt': serializer.toJson<int>(createdAt),
      'startedAt': serializer.toJson<int?>(startedAt),
      'finishedAt': serializer.toJson<int?>(finishedAt),
      'durationMs': serializer.toJson<int?>(durationMs),
      'bytesIn': serializer.toJson<int?>(bytesIn),
      'bytesOut': serializer.toJson<int?>(bytesOut),
    };
  }

  Job copyWith({
    String? id,
    String? kind,
    Value<String?> pipelineId = const Value.absent(),
    String? status,
    int? priority,
    double? progress,
    Value<String?> stage = const Value.absent(),
    String? inputJson,
    Value<String?> outputJson = const Value.absent(),
    Value<String?> error = const Value.absent(),
    int? createdAt,
    Value<int?> startedAt = const Value.absent(),
    Value<int?> finishedAt = const Value.absent(),
    Value<int?> durationMs = const Value.absent(),
    Value<int?> bytesIn = const Value.absent(),
    Value<int?> bytesOut = const Value.absent(),
  }) => Job(
    id: id ?? this.id,
    kind: kind ?? this.kind,
    pipelineId: pipelineId.present ? pipelineId.value : this.pipelineId,
    status: status ?? this.status,
    priority: priority ?? this.priority,
    progress: progress ?? this.progress,
    stage: stage.present ? stage.value : this.stage,
    inputJson: inputJson ?? this.inputJson,
    outputJson: outputJson.present ? outputJson.value : this.outputJson,
    error: error.present ? error.value : this.error,
    createdAt: createdAt ?? this.createdAt,
    startedAt: startedAt.present ? startedAt.value : this.startedAt,
    finishedAt: finishedAt.present ? finishedAt.value : this.finishedAt,
    durationMs: durationMs.present ? durationMs.value : this.durationMs,
    bytesIn: bytesIn.present ? bytesIn.value : this.bytesIn,
    bytesOut: bytesOut.present ? bytesOut.value : this.bytesOut,
  );
  Job copyWithCompanion(JobsCompanion data) {
    return Job(
      id: data.id.present ? data.id.value : this.id,
      kind: data.kind.present ? data.kind.value : this.kind,
      pipelineId: data.pipelineId.present
          ? data.pipelineId.value
          : this.pipelineId,
      status: data.status.present ? data.status.value : this.status,
      priority: data.priority.present ? data.priority.value : this.priority,
      progress: data.progress.present ? data.progress.value : this.progress,
      stage: data.stage.present ? data.stage.value : this.stage,
      inputJson: data.inputJson.present ? data.inputJson.value : this.inputJson,
      outputJson: data.outputJson.present
          ? data.outputJson.value
          : this.outputJson,
      error: data.error.present ? data.error.value : this.error,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      startedAt: data.startedAt.present ? data.startedAt.value : this.startedAt,
      finishedAt: data.finishedAt.present
          ? data.finishedAt.value
          : this.finishedAt,
      durationMs: data.durationMs.present
          ? data.durationMs.value
          : this.durationMs,
      bytesIn: data.bytesIn.present ? data.bytesIn.value : this.bytesIn,
      bytesOut: data.bytesOut.present ? data.bytesOut.value : this.bytesOut,
    );
  }

  @override
  String toString() {
    return (StringBuffer('Job(')
          ..write('id: $id, ')
          ..write('kind: $kind, ')
          ..write('pipelineId: $pipelineId, ')
          ..write('status: $status, ')
          ..write('priority: $priority, ')
          ..write('progress: $progress, ')
          ..write('stage: $stage, ')
          ..write('inputJson: $inputJson, ')
          ..write('outputJson: $outputJson, ')
          ..write('error: $error, ')
          ..write('createdAt: $createdAt, ')
          ..write('startedAt: $startedAt, ')
          ..write('finishedAt: $finishedAt, ')
          ..write('durationMs: $durationMs, ')
          ..write('bytesIn: $bytesIn, ')
          ..write('bytesOut: $bytesOut')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    kind,
    pipelineId,
    status,
    priority,
    progress,
    stage,
    inputJson,
    outputJson,
    error,
    createdAt,
    startedAt,
    finishedAt,
    durationMs,
    bytesIn,
    bytesOut,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is Job &&
          other.id == this.id &&
          other.kind == this.kind &&
          other.pipelineId == this.pipelineId &&
          other.status == this.status &&
          other.priority == this.priority &&
          other.progress == this.progress &&
          other.stage == this.stage &&
          other.inputJson == this.inputJson &&
          other.outputJson == this.outputJson &&
          other.error == this.error &&
          other.createdAt == this.createdAt &&
          other.startedAt == this.startedAt &&
          other.finishedAt == this.finishedAt &&
          other.durationMs == this.durationMs &&
          other.bytesIn == this.bytesIn &&
          other.bytesOut == this.bytesOut);
}

class JobsCompanion extends UpdateCompanion<Job> {
  final Value<String> id;
  final Value<String> kind;
  final Value<String?> pipelineId;
  final Value<String> status;
  final Value<int> priority;
  final Value<double> progress;
  final Value<String?> stage;
  final Value<String> inputJson;
  final Value<String?> outputJson;
  final Value<String?> error;
  final Value<int> createdAt;
  final Value<int?> startedAt;
  final Value<int?> finishedAt;
  final Value<int?> durationMs;
  final Value<int?> bytesIn;
  final Value<int?> bytesOut;
  final Value<int> rowid;
  const JobsCompanion({
    this.id = const Value.absent(),
    this.kind = const Value.absent(),
    this.pipelineId = const Value.absent(),
    this.status = const Value.absent(),
    this.priority = const Value.absent(),
    this.progress = const Value.absent(),
    this.stage = const Value.absent(),
    this.inputJson = const Value.absent(),
    this.outputJson = const Value.absent(),
    this.error = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.startedAt = const Value.absent(),
    this.finishedAt = const Value.absent(),
    this.durationMs = const Value.absent(),
    this.bytesIn = const Value.absent(),
    this.bytesOut = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  JobsCompanion.insert({
    required String id,
    required String kind,
    this.pipelineId = const Value.absent(),
    this.status = const Value.absent(),
    this.priority = const Value.absent(),
    this.progress = const Value.absent(),
    this.stage = const Value.absent(),
    required String inputJson,
    this.outputJson = const Value.absent(),
    this.error = const Value.absent(),
    required int createdAt,
    this.startedAt = const Value.absent(),
    this.finishedAt = const Value.absent(),
    this.durationMs = const Value.absent(),
    this.bytesIn = const Value.absent(),
    this.bytesOut = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       kind = Value(kind),
       inputJson = Value(inputJson),
       createdAt = Value(createdAt);
  static Insertable<Job> custom({
    Expression<String>? id,
    Expression<String>? kind,
    Expression<String>? pipelineId,
    Expression<String>? status,
    Expression<int>? priority,
    Expression<double>? progress,
    Expression<String>? stage,
    Expression<String>? inputJson,
    Expression<String>? outputJson,
    Expression<String>? error,
    Expression<int>? createdAt,
    Expression<int>? startedAt,
    Expression<int>? finishedAt,
    Expression<int>? durationMs,
    Expression<int>? bytesIn,
    Expression<int>? bytesOut,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (kind != null) 'kind': kind,
      if (pipelineId != null) 'pipeline_id': pipelineId,
      if (status != null) 'status': status,
      if (priority != null) 'priority': priority,
      if (progress != null) 'progress': progress,
      if (stage != null) 'stage': stage,
      if (inputJson != null) 'input_json': inputJson,
      if (outputJson != null) 'output_json': outputJson,
      if (error != null) 'error': error,
      if (createdAt != null) 'created_at': createdAt,
      if (startedAt != null) 'started_at': startedAt,
      if (finishedAt != null) 'finished_at': finishedAt,
      if (durationMs != null) 'duration_ms': durationMs,
      if (bytesIn != null) 'bytes_in': bytesIn,
      if (bytesOut != null) 'bytes_out': bytesOut,
      if (rowid != null) 'rowid': rowid,
    });
  }

  JobsCompanion copyWith({
    Value<String>? id,
    Value<String>? kind,
    Value<String?>? pipelineId,
    Value<String>? status,
    Value<int>? priority,
    Value<double>? progress,
    Value<String?>? stage,
    Value<String>? inputJson,
    Value<String?>? outputJson,
    Value<String?>? error,
    Value<int>? createdAt,
    Value<int?>? startedAt,
    Value<int?>? finishedAt,
    Value<int?>? durationMs,
    Value<int?>? bytesIn,
    Value<int?>? bytesOut,
    Value<int>? rowid,
  }) {
    return JobsCompanion(
      id: id ?? this.id,
      kind: kind ?? this.kind,
      pipelineId: pipelineId ?? this.pipelineId,
      status: status ?? this.status,
      priority: priority ?? this.priority,
      progress: progress ?? this.progress,
      stage: stage ?? this.stage,
      inputJson: inputJson ?? this.inputJson,
      outputJson: outputJson ?? this.outputJson,
      error: error ?? this.error,
      createdAt: createdAt ?? this.createdAt,
      startedAt: startedAt ?? this.startedAt,
      finishedAt: finishedAt ?? this.finishedAt,
      durationMs: durationMs ?? this.durationMs,
      bytesIn: bytesIn ?? this.bytesIn,
      bytesOut: bytesOut ?? this.bytesOut,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (kind.present) {
      map['kind'] = Variable<String>(kind.value);
    }
    if (pipelineId.present) {
      map['pipeline_id'] = Variable<String>(pipelineId.value);
    }
    if (status.present) {
      map['status'] = Variable<String>(status.value);
    }
    if (priority.present) {
      map['priority'] = Variable<int>(priority.value);
    }
    if (progress.present) {
      map['progress'] = Variable<double>(progress.value);
    }
    if (stage.present) {
      map['stage'] = Variable<String>(stage.value);
    }
    if (inputJson.present) {
      map['input_json'] = Variable<String>(inputJson.value);
    }
    if (outputJson.present) {
      map['output_json'] = Variable<String>(outputJson.value);
    }
    if (error.present) {
      map['error'] = Variable<String>(error.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<int>(createdAt.value);
    }
    if (startedAt.present) {
      map['started_at'] = Variable<int>(startedAt.value);
    }
    if (finishedAt.present) {
      map['finished_at'] = Variable<int>(finishedAt.value);
    }
    if (durationMs.present) {
      map['duration_ms'] = Variable<int>(durationMs.value);
    }
    if (bytesIn.present) {
      map['bytes_in'] = Variable<int>(bytesIn.value);
    }
    if (bytesOut.present) {
      map['bytes_out'] = Variable<int>(bytesOut.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('JobsCompanion(')
          ..write('id: $id, ')
          ..write('kind: $kind, ')
          ..write('pipelineId: $pipelineId, ')
          ..write('status: $status, ')
          ..write('priority: $priority, ')
          ..write('progress: $progress, ')
          ..write('stage: $stage, ')
          ..write('inputJson: $inputJson, ')
          ..write('outputJson: $outputJson, ')
          ..write('error: $error, ')
          ..write('createdAt: $createdAt, ')
          ..write('startedAt: $startedAt, ')
          ..write('finishedAt: $finishedAt, ')
          ..write('durationMs: $durationMs, ')
          ..write('bytesIn: $bytesIn, ')
          ..write('bytesOut: $bytesOut, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $JobLogsTable extends JobLogs with TableInfo<$JobLogsTable, JobLog> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $JobLogsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _jobIdMeta = const VerificationMeta('jobId');
  @override
  late final GeneratedColumn<String> jobId = GeneratedColumn<String>(
    'job_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES jobs (id) ON DELETE CASCADE',
    ),
  );
  static const VerificationMeta _levelMeta = const VerificationMeta('level');
  @override
  late final GeneratedColumn<String> level = GeneratedColumn<String>(
    'level',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _messageMeta = const VerificationMeta(
    'message',
  );
  @override
  late final GeneratedColumn<String> message = GeneratedColumn<String>(
    'message',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<int> createdAt = GeneratedColumn<int>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [id, jobId, level, message, createdAt];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'job_logs';
  @override
  VerificationContext validateIntegrity(
    Insertable<JobLog> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('job_id')) {
      context.handle(
        _jobIdMeta,
        jobId.isAcceptableOrUnknown(data['job_id']!, _jobIdMeta),
      );
    } else if (isInserting) {
      context.missing(_jobIdMeta);
    }
    if (data.containsKey('level')) {
      context.handle(
        _levelMeta,
        level.isAcceptableOrUnknown(data['level']!, _levelMeta),
      );
    } else if (isInserting) {
      context.missing(_levelMeta);
    }
    if (data.containsKey('message')) {
      context.handle(
        _messageMeta,
        message.isAcceptableOrUnknown(data['message']!, _messageMeta),
      );
    } else if (isInserting) {
      context.missing(_messageMeta);
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  JobLog map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return JobLog(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      jobId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}job_id'],
      )!,
      level: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}level'],
      )!,
      message: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}message'],
      )!,
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}created_at'],
      )!,
    );
  }

  @override
  $JobLogsTable createAlias(String alias) {
    return $JobLogsTable(attachedDatabase, alias);
  }
}

class JobLog extends DataClass implements Insertable<JobLog> {
  final int id;
  final String jobId;
  final String level;
  final String message;
  final int createdAt;
  const JobLog({
    required this.id,
    required this.jobId,
    required this.level,
    required this.message,
    required this.createdAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['job_id'] = Variable<String>(jobId);
    map['level'] = Variable<String>(level);
    map['message'] = Variable<String>(message);
    map['created_at'] = Variable<int>(createdAt);
    return map;
  }

  JobLogsCompanion toCompanion(bool nullToAbsent) {
    return JobLogsCompanion(
      id: Value(id),
      jobId: Value(jobId),
      level: Value(level),
      message: Value(message),
      createdAt: Value(createdAt),
    );
  }

  factory JobLog.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return JobLog(
      id: serializer.fromJson<int>(json['id']),
      jobId: serializer.fromJson<String>(json['jobId']),
      level: serializer.fromJson<String>(json['level']),
      message: serializer.fromJson<String>(json['message']),
      createdAt: serializer.fromJson<int>(json['createdAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'jobId': serializer.toJson<String>(jobId),
      'level': serializer.toJson<String>(level),
      'message': serializer.toJson<String>(message),
      'createdAt': serializer.toJson<int>(createdAt),
    };
  }

  JobLog copyWith({
    int? id,
    String? jobId,
    String? level,
    String? message,
    int? createdAt,
  }) => JobLog(
    id: id ?? this.id,
    jobId: jobId ?? this.jobId,
    level: level ?? this.level,
    message: message ?? this.message,
    createdAt: createdAt ?? this.createdAt,
  );
  JobLog copyWithCompanion(JobLogsCompanion data) {
    return JobLog(
      id: data.id.present ? data.id.value : this.id,
      jobId: data.jobId.present ? data.jobId.value : this.jobId,
      level: data.level.present ? data.level.value : this.level,
      message: data.message.present ? data.message.value : this.message,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('JobLog(')
          ..write('id: $id, ')
          ..write('jobId: $jobId, ')
          ..write('level: $level, ')
          ..write('message: $message, ')
          ..write('createdAt: $createdAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(id, jobId, level, message, createdAt);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is JobLog &&
          other.id == this.id &&
          other.jobId == this.jobId &&
          other.level == this.level &&
          other.message == this.message &&
          other.createdAt == this.createdAt);
}

class JobLogsCompanion extends UpdateCompanion<JobLog> {
  final Value<int> id;
  final Value<String> jobId;
  final Value<String> level;
  final Value<String> message;
  final Value<int> createdAt;
  const JobLogsCompanion({
    this.id = const Value.absent(),
    this.jobId = const Value.absent(),
    this.level = const Value.absent(),
    this.message = const Value.absent(),
    this.createdAt = const Value.absent(),
  });
  JobLogsCompanion.insert({
    this.id = const Value.absent(),
    required String jobId,
    required String level,
    required String message,
    required int createdAt,
  }) : jobId = Value(jobId),
       level = Value(level),
       message = Value(message),
       createdAt = Value(createdAt);
  static Insertable<JobLog> custom({
    Expression<int>? id,
    Expression<String>? jobId,
    Expression<String>? level,
    Expression<String>? message,
    Expression<int>? createdAt,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (jobId != null) 'job_id': jobId,
      if (level != null) 'level': level,
      if (message != null) 'message': message,
      if (createdAt != null) 'created_at': createdAt,
    });
  }

  JobLogsCompanion copyWith({
    Value<int>? id,
    Value<String>? jobId,
    Value<String>? level,
    Value<String>? message,
    Value<int>? createdAt,
  }) {
    return JobLogsCompanion(
      id: id ?? this.id,
      jobId: jobId ?? this.jobId,
      level: level ?? this.level,
      message: message ?? this.message,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (jobId.present) {
      map['job_id'] = Variable<String>(jobId.value);
    }
    if (level.present) {
      map['level'] = Variable<String>(level.value);
    }
    if (message.present) {
      map['message'] = Variable<String>(message.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<int>(createdAt.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('JobLogsCompanion(')
          ..write('id: $id, ')
          ..write('jobId: $jobId, ')
          ..write('level: $level, ')
          ..write('message: $message, ')
          ..write('createdAt: $createdAt')
          ..write(')'))
        .toString();
  }
}

class $FileHashesTable extends FileHashes
    with TableInfo<$FileHashesTable, FileHash> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $FileHashesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _pathMeta = const VerificationMeta('path');
  @override
  late final GeneratedColumn<String> path = GeneratedColumn<String>(
    'path',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _sizeMeta = const VerificationMeta('size');
  @override
  late final GeneratedColumn<int> size = GeneratedColumn<int>(
    'size',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _mtimeMsMeta = const VerificationMeta(
    'mtimeMs',
  );
  @override
  late final GeneratedColumn<int> mtimeMs = GeneratedColumn<int>(
    'mtime_ms',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _sha256Meta = const VerificationMeta('sha256');
  @override
  late final GeneratedColumn<String> sha256 = GeneratedColumn<String>(
    'sha256',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _phashMeta = const VerificationMeta('phash');
  @override
  late final GeneratedColumn<String> phash = GeneratedColumn<String>(
    'phash',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _updatedAtMeta = const VerificationMeta(
    'updatedAt',
  );
  @override
  late final GeneratedColumn<int> updatedAt = GeneratedColumn<int>(
    'updated_at',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [
    path,
    size,
    mtimeMs,
    sha256,
    phash,
    updatedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'file_hashes';
  @override
  VerificationContext validateIntegrity(
    Insertable<FileHash> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('path')) {
      context.handle(
        _pathMeta,
        path.isAcceptableOrUnknown(data['path']!, _pathMeta),
      );
    } else if (isInserting) {
      context.missing(_pathMeta);
    }
    if (data.containsKey('size')) {
      context.handle(
        _sizeMeta,
        size.isAcceptableOrUnknown(data['size']!, _sizeMeta),
      );
    } else if (isInserting) {
      context.missing(_sizeMeta);
    }
    if (data.containsKey('mtime_ms')) {
      context.handle(
        _mtimeMsMeta,
        mtimeMs.isAcceptableOrUnknown(data['mtime_ms']!, _mtimeMsMeta),
      );
    } else if (isInserting) {
      context.missing(_mtimeMsMeta);
    }
    if (data.containsKey('sha256')) {
      context.handle(
        _sha256Meta,
        sha256.isAcceptableOrUnknown(data['sha256']!, _sha256Meta),
      );
    } else if (isInserting) {
      context.missing(_sha256Meta);
    }
    if (data.containsKey('phash')) {
      context.handle(
        _phashMeta,
        phash.isAcceptableOrUnknown(data['phash']!, _phashMeta),
      );
    }
    if (data.containsKey('updated_at')) {
      context.handle(
        _updatedAtMeta,
        updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_updatedAtMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {path};
  @override
  FileHash map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return FileHash(
      path: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}path'],
      )!,
      size: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}size'],
      )!,
      mtimeMs: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}mtime_ms'],
      )!,
      sha256: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}sha256'],
      )!,
      phash: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}phash'],
      ),
      updatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}updated_at'],
      )!,
    );
  }

  @override
  $FileHashesTable createAlias(String alias) {
    return $FileHashesTable(attachedDatabase, alias);
  }
}

class FileHash extends DataClass implements Insertable<FileHash> {
  final String path;
  final int size;
  final int mtimeMs;
  final String sha256;
  final String? phash;
  final int updatedAt;
  const FileHash({
    required this.path,
    required this.size,
    required this.mtimeMs,
    required this.sha256,
    this.phash,
    required this.updatedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['path'] = Variable<String>(path);
    map['size'] = Variable<int>(size);
    map['mtime_ms'] = Variable<int>(mtimeMs);
    map['sha256'] = Variable<String>(sha256);
    if (!nullToAbsent || phash != null) {
      map['phash'] = Variable<String>(phash);
    }
    map['updated_at'] = Variable<int>(updatedAt);
    return map;
  }

  FileHashesCompanion toCompanion(bool nullToAbsent) {
    return FileHashesCompanion(
      path: Value(path),
      size: Value(size),
      mtimeMs: Value(mtimeMs),
      sha256: Value(sha256),
      phash: phash == null && nullToAbsent
          ? const Value.absent()
          : Value(phash),
      updatedAt: Value(updatedAt),
    );
  }

  factory FileHash.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return FileHash(
      path: serializer.fromJson<String>(json['path']),
      size: serializer.fromJson<int>(json['size']),
      mtimeMs: serializer.fromJson<int>(json['mtimeMs']),
      sha256: serializer.fromJson<String>(json['sha256']),
      phash: serializer.fromJson<String?>(json['phash']),
      updatedAt: serializer.fromJson<int>(json['updatedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'path': serializer.toJson<String>(path),
      'size': serializer.toJson<int>(size),
      'mtimeMs': serializer.toJson<int>(mtimeMs),
      'sha256': serializer.toJson<String>(sha256),
      'phash': serializer.toJson<String?>(phash),
      'updatedAt': serializer.toJson<int>(updatedAt),
    };
  }

  FileHash copyWith({
    String? path,
    int? size,
    int? mtimeMs,
    String? sha256,
    Value<String?> phash = const Value.absent(),
    int? updatedAt,
  }) => FileHash(
    path: path ?? this.path,
    size: size ?? this.size,
    mtimeMs: mtimeMs ?? this.mtimeMs,
    sha256: sha256 ?? this.sha256,
    phash: phash.present ? phash.value : this.phash,
    updatedAt: updatedAt ?? this.updatedAt,
  );
  FileHash copyWithCompanion(FileHashesCompanion data) {
    return FileHash(
      path: data.path.present ? data.path.value : this.path,
      size: data.size.present ? data.size.value : this.size,
      mtimeMs: data.mtimeMs.present ? data.mtimeMs.value : this.mtimeMs,
      sha256: data.sha256.present ? data.sha256.value : this.sha256,
      phash: data.phash.present ? data.phash.value : this.phash,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('FileHash(')
          ..write('path: $path, ')
          ..write('size: $size, ')
          ..write('mtimeMs: $mtimeMs, ')
          ..write('sha256: $sha256, ')
          ..write('phash: $phash, ')
          ..write('updatedAt: $updatedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode =>
      Object.hash(path, size, mtimeMs, sha256, phash, updatedAt);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is FileHash &&
          other.path == this.path &&
          other.size == this.size &&
          other.mtimeMs == this.mtimeMs &&
          other.sha256 == this.sha256 &&
          other.phash == this.phash &&
          other.updatedAt == this.updatedAt);
}

class FileHashesCompanion extends UpdateCompanion<FileHash> {
  final Value<String> path;
  final Value<int> size;
  final Value<int> mtimeMs;
  final Value<String> sha256;
  final Value<String?> phash;
  final Value<int> updatedAt;
  final Value<int> rowid;
  const FileHashesCompanion({
    this.path = const Value.absent(),
    this.size = const Value.absent(),
    this.mtimeMs = const Value.absent(),
    this.sha256 = const Value.absent(),
    this.phash = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  FileHashesCompanion.insert({
    required String path,
    required int size,
    required int mtimeMs,
    required String sha256,
    this.phash = const Value.absent(),
    required int updatedAt,
    this.rowid = const Value.absent(),
  }) : path = Value(path),
       size = Value(size),
       mtimeMs = Value(mtimeMs),
       sha256 = Value(sha256),
       updatedAt = Value(updatedAt);
  static Insertable<FileHash> custom({
    Expression<String>? path,
    Expression<int>? size,
    Expression<int>? mtimeMs,
    Expression<String>? sha256,
    Expression<String>? phash,
    Expression<int>? updatedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (path != null) 'path': path,
      if (size != null) 'size': size,
      if (mtimeMs != null) 'mtime_ms': mtimeMs,
      if (sha256 != null) 'sha256': sha256,
      if (phash != null) 'phash': phash,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  FileHashesCompanion copyWith({
    Value<String>? path,
    Value<int>? size,
    Value<int>? mtimeMs,
    Value<String>? sha256,
    Value<String?>? phash,
    Value<int>? updatedAt,
    Value<int>? rowid,
  }) {
    return FileHashesCompanion(
      path: path ?? this.path,
      size: size ?? this.size,
      mtimeMs: mtimeMs ?? this.mtimeMs,
      sha256: sha256 ?? this.sha256,
      phash: phash ?? this.phash,
      updatedAt: updatedAt ?? this.updatedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (path.present) {
      map['path'] = Variable<String>(path.value);
    }
    if (size.present) {
      map['size'] = Variable<int>(size.value);
    }
    if (mtimeMs.present) {
      map['mtime_ms'] = Variable<int>(mtimeMs.value);
    }
    if (sha256.present) {
      map['sha256'] = Variable<String>(sha256.value);
    }
    if (phash.present) {
      map['phash'] = Variable<String>(phash.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<int>(updatedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('FileHashesCompanion(')
          ..write('path: $path, ')
          ..write('size: $size, ')
          ..write('mtimeMs: $mtimeMs, ')
          ..write('sha256: $sha256, ')
          ..write('phash: $phash, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $WatchFoldersTable extends WatchFolders
    with TableInfo<$WatchFoldersTable, WatchFolder> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $WatchFoldersTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _sourceDirMeta = const VerificationMeta(
    'sourceDir',
  );
  @override
  late final GeneratedColumn<String> sourceDir = GeneratedColumn<String>(
    'source_dir',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _extensionFilterMeta = const VerificationMeta(
    'extensionFilter',
  );
  @override
  late final GeneratedColumn<String> extensionFilter = GeneratedColumn<String>(
    'extension_filter',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('*'),
  );
  static const VerificationMeta _pipelineIdMeta = const VerificationMeta(
    'pipelineId',
  );
  @override
  late final GeneratedColumn<String> pipelineId = GeneratedColumn<String>(
    'pipeline_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES pipelines (id) ON DELETE CASCADE',
    ),
  );
  static const VerificationMeta _destDirMeta = const VerificationMeta(
    'destDir',
  );
  @override
  late final GeneratedColumn<String> destDir = GeneratedColumn<String>(
    'dest_dir',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _settleMsMeta = const VerificationMeta(
    'settleMs',
  );
  @override
  late final GeneratedColumn<int> settleMs = GeneratedColumn<int>(
    'settle_ms',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(1500),
  );
  static const VerificationMeta _enabledMeta = const VerificationMeta(
    'enabled',
  );
  @override
  late final GeneratedColumn<bool> enabled = GeneratedColumn<bool>(
    'enabled',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("enabled" IN (0, 1))',
    ),
    defaultValue: const Constant(true),
  );
  static const VerificationMeta _lastEventAtMeta = const VerificationMeta(
    'lastEventAt',
  );
  @override
  late final GeneratedColumn<int> lastEventAt = GeneratedColumn<int>(
    'last_event_at',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    sourceDir,
    extensionFilter,
    pipelineId,
    destDir,
    settleMs,
    enabled,
    lastEventAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'watch_folders';
  @override
  VerificationContext validateIntegrity(
    Insertable<WatchFolder> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('source_dir')) {
      context.handle(
        _sourceDirMeta,
        sourceDir.isAcceptableOrUnknown(data['source_dir']!, _sourceDirMeta),
      );
    } else if (isInserting) {
      context.missing(_sourceDirMeta);
    }
    if (data.containsKey('extension_filter')) {
      context.handle(
        _extensionFilterMeta,
        extensionFilter.isAcceptableOrUnknown(
          data['extension_filter']!,
          _extensionFilterMeta,
        ),
      );
    }
    if (data.containsKey('pipeline_id')) {
      context.handle(
        _pipelineIdMeta,
        pipelineId.isAcceptableOrUnknown(data['pipeline_id']!, _pipelineIdMeta),
      );
    } else if (isInserting) {
      context.missing(_pipelineIdMeta);
    }
    if (data.containsKey('dest_dir')) {
      context.handle(
        _destDirMeta,
        destDir.isAcceptableOrUnknown(data['dest_dir']!, _destDirMeta),
      );
    } else if (isInserting) {
      context.missing(_destDirMeta);
    }
    if (data.containsKey('settle_ms')) {
      context.handle(
        _settleMsMeta,
        settleMs.isAcceptableOrUnknown(data['settle_ms']!, _settleMsMeta),
      );
    }
    if (data.containsKey('enabled')) {
      context.handle(
        _enabledMeta,
        enabled.isAcceptableOrUnknown(data['enabled']!, _enabledMeta),
      );
    }
    if (data.containsKey('last_event_at')) {
      context.handle(
        _lastEventAtMeta,
        lastEventAt.isAcceptableOrUnknown(
          data['last_event_at']!,
          _lastEventAtMeta,
        ),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  WatchFolder map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return WatchFolder(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      sourceDir: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}source_dir'],
      )!,
      extensionFilter: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}extension_filter'],
      )!,
      pipelineId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}pipeline_id'],
      )!,
      destDir: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}dest_dir'],
      )!,
      settleMs: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}settle_ms'],
      )!,
      enabled: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}enabled'],
      )!,
      lastEventAt: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}last_event_at'],
      ),
    );
  }

  @override
  $WatchFoldersTable createAlias(String alias) {
    return $WatchFoldersTable(attachedDatabase, alias);
  }
}

class WatchFolder extends DataClass implements Insertable<WatchFolder> {
  final String id;
  final String sourceDir;
  final String extensionFilter;
  final String pipelineId;
  final String destDir;
  final int settleMs;
  final bool enabled;
  final int? lastEventAt;
  const WatchFolder({
    required this.id,
    required this.sourceDir,
    required this.extensionFilter,
    required this.pipelineId,
    required this.destDir,
    required this.settleMs,
    required this.enabled,
    this.lastEventAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['source_dir'] = Variable<String>(sourceDir);
    map['extension_filter'] = Variable<String>(extensionFilter);
    map['pipeline_id'] = Variable<String>(pipelineId);
    map['dest_dir'] = Variable<String>(destDir);
    map['settle_ms'] = Variable<int>(settleMs);
    map['enabled'] = Variable<bool>(enabled);
    if (!nullToAbsent || lastEventAt != null) {
      map['last_event_at'] = Variable<int>(lastEventAt);
    }
    return map;
  }

  WatchFoldersCompanion toCompanion(bool nullToAbsent) {
    return WatchFoldersCompanion(
      id: Value(id),
      sourceDir: Value(sourceDir),
      extensionFilter: Value(extensionFilter),
      pipelineId: Value(pipelineId),
      destDir: Value(destDir),
      settleMs: Value(settleMs),
      enabled: Value(enabled),
      lastEventAt: lastEventAt == null && nullToAbsent
          ? const Value.absent()
          : Value(lastEventAt),
    );
  }

  factory WatchFolder.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return WatchFolder(
      id: serializer.fromJson<String>(json['id']),
      sourceDir: serializer.fromJson<String>(json['sourceDir']),
      extensionFilter: serializer.fromJson<String>(json['extensionFilter']),
      pipelineId: serializer.fromJson<String>(json['pipelineId']),
      destDir: serializer.fromJson<String>(json['destDir']),
      settleMs: serializer.fromJson<int>(json['settleMs']),
      enabled: serializer.fromJson<bool>(json['enabled']),
      lastEventAt: serializer.fromJson<int?>(json['lastEventAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'sourceDir': serializer.toJson<String>(sourceDir),
      'extensionFilter': serializer.toJson<String>(extensionFilter),
      'pipelineId': serializer.toJson<String>(pipelineId),
      'destDir': serializer.toJson<String>(destDir),
      'settleMs': serializer.toJson<int>(settleMs),
      'enabled': serializer.toJson<bool>(enabled),
      'lastEventAt': serializer.toJson<int?>(lastEventAt),
    };
  }

  WatchFolder copyWith({
    String? id,
    String? sourceDir,
    String? extensionFilter,
    String? pipelineId,
    String? destDir,
    int? settleMs,
    bool? enabled,
    Value<int?> lastEventAt = const Value.absent(),
  }) => WatchFolder(
    id: id ?? this.id,
    sourceDir: sourceDir ?? this.sourceDir,
    extensionFilter: extensionFilter ?? this.extensionFilter,
    pipelineId: pipelineId ?? this.pipelineId,
    destDir: destDir ?? this.destDir,
    settleMs: settleMs ?? this.settleMs,
    enabled: enabled ?? this.enabled,
    lastEventAt: lastEventAt.present ? lastEventAt.value : this.lastEventAt,
  );
  WatchFolder copyWithCompanion(WatchFoldersCompanion data) {
    return WatchFolder(
      id: data.id.present ? data.id.value : this.id,
      sourceDir: data.sourceDir.present ? data.sourceDir.value : this.sourceDir,
      extensionFilter: data.extensionFilter.present
          ? data.extensionFilter.value
          : this.extensionFilter,
      pipelineId: data.pipelineId.present
          ? data.pipelineId.value
          : this.pipelineId,
      destDir: data.destDir.present ? data.destDir.value : this.destDir,
      settleMs: data.settleMs.present ? data.settleMs.value : this.settleMs,
      enabled: data.enabled.present ? data.enabled.value : this.enabled,
      lastEventAt: data.lastEventAt.present
          ? data.lastEventAt.value
          : this.lastEventAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('WatchFolder(')
          ..write('id: $id, ')
          ..write('sourceDir: $sourceDir, ')
          ..write('extensionFilter: $extensionFilter, ')
          ..write('pipelineId: $pipelineId, ')
          ..write('destDir: $destDir, ')
          ..write('settleMs: $settleMs, ')
          ..write('enabled: $enabled, ')
          ..write('lastEventAt: $lastEventAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    sourceDir,
    extensionFilter,
    pipelineId,
    destDir,
    settleMs,
    enabled,
    lastEventAt,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is WatchFolder &&
          other.id == this.id &&
          other.sourceDir == this.sourceDir &&
          other.extensionFilter == this.extensionFilter &&
          other.pipelineId == this.pipelineId &&
          other.destDir == this.destDir &&
          other.settleMs == this.settleMs &&
          other.enabled == this.enabled &&
          other.lastEventAt == this.lastEventAt);
}

class WatchFoldersCompanion extends UpdateCompanion<WatchFolder> {
  final Value<String> id;
  final Value<String> sourceDir;
  final Value<String> extensionFilter;
  final Value<String> pipelineId;
  final Value<String> destDir;
  final Value<int> settleMs;
  final Value<bool> enabled;
  final Value<int?> lastEventAt;
  final Value<int> rowid;
  const WatchFoldersCompanion({
    this.id = const Value.absent(),
    this.sourceDir = const Value.absent(),
    this.extensionFilter = const Value.absent(),
    this.pipelineId = const Value.absent(),
    this.destDir = const Value.absent(),
    this.settleMs = const Value.absent(),
    this.enabled = const Value.absent(),
    this.lastEventAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  WatchFoldersCompanion.insert({
    required String id,
    required String sourceDir,
    this.extensionFilter = const Value.absent(),
    required String pipelineId,
    required String destDir,
    this.settleMs = const Value.absent(),
    this.enabled = const Value.absent(),
    this.lastEventAt = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       sourceDir = Value(sourceDir),
       pipelineId = Value(pipelineId),
       destDir = Value(destDir);
  static Insertable<WatchFolder> custom({
    Expression<String>? id,
    Expression<String>? sourceDir,
    Expression<String>? extensionFilter,
    Expression<String>? pipelineId,
    Expression<String>? destDir,
    Expression<int>? settleMs,
    Expression<bool>? enabled,
    Expression<int>? lastEventAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (sourceDir != null) 'source_dir': sourceDir,
      if (extensionFilter != null) 'extension_filter': extensionFilter,
      if (pipelineId != null) 'pipeline_id': pipelineId,
      if (destDir != null) 'dest_dir': destDir,
      if (settleMs != null) 'settle_ms': settleMs,
      if (enabled != null) 'enabled': enabled,
      if (lastEventAt != null) 'last_event_at': lastEventAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  WatchFoldersCompanion copyWith({
    Value<String>? id,
    Value<String>? sourceDir,
    Value<String>? extensionFilter,
    Value<String>? pipelineId,
    Value<String>? destDir,
    Value<int>? settleMs,
    Value<bool>? enabled,
    Value<int?>? lastEventAt,
    Value<int>? rowid,
  }) {
    return WatchFoldersCompanion(
      id: id ?? this.id,
      sourceDir: sourceDir ?? this.sourceDir,
      extensionFilter: extensionFilter ?? this.extensionFilter,
      pipelineId: pipelineId ?? this.pipelineId,
      destDir: destDir ?? this.destDir,
      settleMs: settleMs ?? this.settleMs,
      enabled: enabled ?? this.enabled,
      lastEventAt: lastEventAt ?? this.lastEventAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (sourceDir.present) {
      map['source_dir'] = Variable<String>(sourceDir.value);
    }
    if (extensionFilter.present) {
      map['extension_filter'] = Variable<String>(extensionFilter.value);
    }
    if (pipelineId.present) {
      map['pipeline_id'] = Variable<String>(pipelineId.value);
    }
    if (destDir.present) {
      map['dest_dir'] = Variable<String>(destDir.value);
    }
    if (settleMs.present) {
      map['settle_ms'] = Variable<int>(settleMs.value);
    }
    if (enabled.present) {
      map['enabled'] = Variable<bool>(enabled.value);
    }
    if (lastEventAt.present) {
      map['last_event_at'] = Variable<int>(lastEventAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('WatchFoldersCompanion(')
          ..write('id: $id, ')
          ..write('sourceDir: $sourceDir, ')
          ..write('extensionFilter: $extensionFilter, ')
          ..write('pipelineId: $pipelineId, ')
          ..write('destDir: $destDir, ')
          ..write('settleMs: $settleMs, ')
          ..write('enabled: $enabled, ')
          ..write('lastEventAt: $lastEventAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $SecureCardsTable extends SecureCards
    with TableInfo<$SecureCardsTable, SecureCard> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $SecureCardsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _titleMeta = const VerificationMeta('title');
  @override
  late final GeneratedColumn<String> title = GeneratedColumn<String>(
    'title',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _kindMeta = const VerificationMeta('kind');
  @override
  late final GeneratedColumn<String> kind = GeneratedColumn<String>(
    'kind',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _fieldsEncMeta = const VerificationMeta(
    'fieldsEnc',
  );
  @override
  late final GeneratedColumn<Uint8List> fieldsEnc = GeneratedColumn<Uint8List>(
    'fields_enc',
    aliasedName,
    false,
    type: DriftSqlType.blob,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<int> createdAt = GeneratedColumn<int>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _updatedAtMeta = const VerificationMeta(
    'updatedAt',
  );
  @override
  late final GeneratedColumn<int> updatedAt = GeneratedColumn<int>(
    'updated_at',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    title,
    kind,
    fieldsEnc,
    createdAt,
    updatedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'secure_cards';
  @override
  VerificationContext validateIntegrity(
    Insertable<SecureCard> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('title')) {
      context.handle(
        _titleMeta,
        title.isAcceptableOrUnknown(data['title']!, _titleMeta),
      );
    } else if (isInserting) {
      context.missing(_titleMeta);
    }
    if (data.containsKey('kind')) {
      context.handle(
        _kindMeta,
        kind.isAcceptableOrUnknown(data['kind']!, _kindMeta),
      );
    } else if (isInserting) {
      context.missing(_kindMeta);
    }
    if (data.containsKey('fields_enc')) {
      context.handle(
        _fieldsEncMeta,
        fieldsEnc.isAcceptableOrUnknown(data['fields_enc']!, _fieldsEncMeta),
      );
    } else if (isInserting) {
      context.missing(_fieldsEncMeta);
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    if (data.containsKey('updated_at')) {
      context.handle(
        _updatedAtMeta,
        updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_updatedAtMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  SecureCard map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return SecureCard(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      title: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}title'],
      )!,
      kind: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}kind'],
      )!,
      fieldsEnc: attachedDatabase.typeMapping.read(
        DriftSqlType.blob,
        data['${effectivePrefix}fields_enc'],
      )!,
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}created_at'],
      )!,
      updatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}updated_at'],
      )!,
    );
  }

  @override
  $SecureCardsTable createAlias(String alias) {
    return $SecureCardsTable(attachedDatabase, alias);
  }
}

class SecureCard extends DataClass implements Insertable<SecureCard> {
  final String id;
  final String title;
  final String kind;

  /// Зашифрованные поля карточки (AES-GCM, ключ из защищённого хранилища).
  final Uint8List fieldsEnc;
  final int createdAt;
  final int updatedAt;
  const SecureCard({
    required this.id,
    required this.title,
    required this.kind,
    required this.fieldsEnc,
    required this.createdAt,
    required this.updatedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['title'] = Variable<String>(title);
    map['kind'] = Variable<String>(kind);
    map['fields_enc'] = Variable<Uint8List>(fieldsEnc);
    map['created_at'] = Variable<int>(createdAt);
    map['updated_at'] = Variable<int>(updatedAt);
    return map;
  }

  SecureCardsCompanion toCompanion(bool nullToAbsent) {
    return SecureCardsCompanion(
      id: Value(id),
      title: Value(title),
      kind: Value(kind),
      fieldsEnc: Value(fieldsEnc),
      createdAt: Value(createdAt),
      updatedAt: Value(updatedAt),
    );
  }

  factory SecureCard.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return SecureCard(
      id: serializer.fromJson<String>(json['id']),
      title: serializer.fromJson<String>(json['title']),
      kind: serializer.fromJson<String>(json['kind']),
      fieldsEnc: serializer.fromJson<Uint8List>(json['fieldsEnc']),
      createdAt: serializer.fromJson<int>(json['createdAt']),
      updatedAt: serializer.fromJson<int>(json['updatedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'title': serializer.toJson<String>(title),
      'kind': serializer.toJson<String>(kind),
      'fieldsEnc': serializer.toJson<Uint8List>(fieldsEnc),
      'createdAt': serializer.toJson<int>(createdAt),
      'updatedAt': serializer.toJson<int>(updatedAt),
    };
  }

  SecureCard copyWith({
    String? id,
    String? title,
    String? kind,
    Uint8List? fieldsEnc,
    int? createdAt,
    int? updatedAt,
  }) => SecureCard(
    id: id ?? this.id,
    title: title ?? this.title,
    kind: kind ?? this.kind,
    fieldsEnc: fieldsEnc ?? this.fieldsEnc,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
  );
  SecureCard copyWithCompanion(SecureCardsCompanion data) {
    return SecureCard(
      id: data.id.present ? data.id.value : this.id,
      title: data.title.present ? data.title.value : this.title,
      kind: data.kind.present ? data.kind.value : this.kind,
      fieldsEnc: data.fieldsEnc.present ? data.fieldsEnc.value : this.fieldsEnc,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('SecureCard(')
          ..write('id: $id, ')
          ..write('title: $title, ')
          ..write('kind: $kind, ')
          ..write('fieldsEnc: $fieldsEnc, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    title,
    kind,
    $driftBlobEquality.hash(fieldsEnc),
    createdAt,
    updatedAt,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is SecureCard &&
          other.id == this.id &&
          other.title == this.title &&
          other.kind == this.kind &&
          $driftBlobEquality.equals(other.fieldsEnc, this.fieldsEnc) &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt);
}

class SecureCardsCompanion extends UpdateCompanion<SecureCard> {
  final Value<String> id;
  final Value<String> title;
  final Value<String> kind;
  final Value<Uint8List> fieldsEnc;
  final Value<int> createdAt;
  final Value<int> updatedAt;
  final Value<int> rowid;
  const SecureCardsCompanion({
    this.id = const Value.absent(),
    this.title = const Value.absent(),
    this.kind = const Value.absent(),
    this.fieldsEnc = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  SecureCardsCompanion.insert({
    required String id,
    required String title,
    required String kind,
    required Uint8List fieldsEnc,
    required int createdAt,
    required int updatedAt,
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       title = Value(title),
       kind = Value(kind),
       fieldsEnc = Value(fieldsEnc),
       createdAt = Value(createdAt),
       updatedAt = Value(updatedAt);
  static Insertable<SecureCard> custom({
    Expression<String>? id,
    Expression<String>? title,
    Expression<String>? kind,
    Expression<Uint8List>? fieldsEnc,
    Expression<int>? createdAt,
    Expression<int>? updatedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (title != null) 'title': title,
      if (kind != null) 'kind': kind,
      if (fieldsEnc != null) 'fields_enc': fieldsEnc,
      if (createdAt != null) 'created_at': createdAt,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  SecureCardsCompanion copyWith({
    Value<String>? id,
    Value<String>? title,
    Value<String>? kind,
    Value<Uint8List>? fieldsEnc,
    Value<int>? createdAt,
    Value<int>? updatedAt,
    Value<int>? rowid,
  }) {
    return SecureCardsCompanion(
      id: id ?? this.id,
      title: title ?? this.title,
      kind: kind ?? this.kind,
      fieldsEnc: fieldsEnc ?? this.fieldsEnc,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (title.present) {
      map['title'] = Variable<String>(title.value);
    }
    if (kind.present) {
      map['kind'] = Variable<String>(kind.value);
    }
    if (fieldsEnc.present) {
      map['fields_enc'] = Variable<Uint8List>(fieldsEnc.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<int>(createdAt.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<int>(updatedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('SecureCardsCompanion(')
          ..write('id: $id, ')
          ..write('title: $title, ')
          ..write('kind: $kind, ')
          ..write('fieldsEnc: $fieldsEnc, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $AuditLogsTable extends AuditLogs
    with TableInfo<$AuditLogsTable, AuditLog> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $AuditLogsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _interfaceNameMeta = const VerificationMeta(
    'interfaceName',
  );
  @override
  late final GeneratedColumn<String> interfaceName = GeneratedColumn<String>(
    'interface',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _clientMeta = const VerificationMeta('client');
  @override
  late final GeneratedColumn<String> client = GeneratedColumn<String>(
    'client',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _operationMeta = const VerificationMeta(
    'operation',
  );
  @override
  late final GeneratedColumn<String> operation = GeneratedColumn<String>(
    'operation',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _pathsMeta = const VerificationMeta('paths');
  @override
  late final GeneratedColumn<String> paths = GeneratedColumn<String>(
    'paths',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _statusMeta = const VerificationMeta('status');
  @override
  late final GeneratedColumn<String> status = GeneratedColumn<String>(
    'status',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _tsMeta = const VerificationMeta('ts');
  @override
  late final GeneratedColumn<int> ts = GeneratedColumn<int>(
    'ts',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    interfaceName,
    client,
    operation,
    paths,
    status,
    ts,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'audit_logs';
  @override
  VerificationContext validateIntegrity(
    Insertable<AuditLog> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('interface')) {
      context.handle(
        _interfaceNameMeta,
        interfaceName.isAcceptableOrUnknown(
          data['interface']!,
          _interfaceNameMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_interfaceNameMeta);
    }
    if (data.containsKey('client')) {
      context.handle(
        _clientMeta,
        client.isAcceptableOrUnknown(data['client']!, _clientMeta),
      );
    }
    if (data.containsKey('operation')) {
      context.handle(
        _operationMeta,
        operation.isAcceptableOrUnknown(data['operation']!, _operationMeta),
      );
    } else if (isInserting) {
      context.missing(_operationMeta);
    }
    if (data.containsKey('paths')) {
      context.handle(
        _pathsMeta,
        paths.isAcceptableOrUnknown(data['paths']!, _pathsMeta),
      );
    }
    if (data.containsKey('status')) {
      context.handle(
        _statusMeta,
        status.isAcceptableOrUnknown(data['status']!, _statusMeta),
      );
    } else if (isInserting) {
      context.missing(_statusMeta);
    }
    if (data.containsKey('ts')) {
      context.handle(_tsMeta, ts.isAcceptableOrUnknown(data['ts']!, _tsMeta));
    } else if (isInserting) {
      context.missing(_tsMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  AuditLog map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return AuditLog(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      interfaceName: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}interface'],
      )!,
      client: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}client'],
      )!,
      operation: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}operation'],
      )!,
      paths: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}paths'],
      )!,
      status: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}status'],
      )!,
      ts: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}ts'],
      )!,
    );
  }

  @override
  $AuditLogsTable createAlias(String alias) {
    return $AuditLogsTable(attachedDatabase, alias);
  }
}

class AuditLog extends DataClass implements Insertable<AuditLog> {
  final int id;

  /// Интерфейс вызова: `REST`, `CLI`, `INTENT`, `UI`.
  final String interfaceName;
  final String client;
  final String operation;
  final String paths;
  final String status;
  final int ts;
  const AuditLog({
    required this.id,
    required this.interfaceName,
    required this.client,
    required this.operation,
    required this.paths,
    required this.status,
    required this.ts,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['interface'] = Variable<String>(interfaceName);
    map['client'] = Variable<String>(client);
    map['operation'] = Variable<String>(operation);
    map['paths'] = Variable<String>(paths);
    map['status'] = Variable<String>(status);
    map['ts'] = Variable<int>(ts);
    return map;
  }

  AuditLogsCompanion toCompanion(bool nullToAbsent) {
    return AuditLogsCompanion(
      id: Value(id),
      interfaceName: Value(interfaceName),
      client: Value(client),
      operation: Value(operation),
      paths: Value(paths),
      status: Value(status),
      ts: Value(ts),
    );
  }

  factory AuditLog.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return AuditLog(
      id: serializer.fromJson<int>(json['id']),
      interfaceName: serializer.fromJson<String>(json['interfaceName']),
      client: serializer.fromJson<String>(json['client']),
      operation: serializer.fromJson<String>(json['operation']),
      paths: serializer.fromJson<String>(json['paths']),
      status: serializer.fromJson<String>(json['status']),
      ts: serializer.fromJson<int>(json['ts']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'interfaceName': serializer.toJson<String>(interfaceName),
      'client': serializer.toJson<String>(client),
      'operation': serializer.toJson<String>(operation),
      'paths': serializer.toJson<String>(paths),
      'status': serializer.toJson<String>(status),
      'ts': serializer.toJson<int>(ts),
    };
  }

  AuditLog copyWith({
    int? id,
    String? interfaceName,
    String? client,
    String? operation,
    String? paths,
    String? status,
    int? ts,
  }) => AuditLog(
    id: id ?? this.id,
    interfaceName: interfaceName ?? this.interfaceName,
    client: client ?? this.client,
    operation: operation ?? this.operation,
    paths: paths ?? this.paths,
    status: status ?? this.status,
    ts: ts ?? this.ts,
  );
  AuditLog copyWithCompanion(AuditLogsCompanion data) {
    return AuditLog(
      id: data.id.present ? data.id.value : this.id,
      interfaceName: data.interfaceName.present
          ? data.interfaceName.value
          : this.interfaceName,
      client: data.client.present ? data.client.value : this.client,
      operation: data.operation.present ? data.operation.value : this.operation,
      paths: data.paths.present ? data.paths.value : this.paths,
      status: data.status.present ? data.status.value : this.status,
      ts: data.ts.present ? data.ts.value : this.ts,
    );
  }

  @override
  String toString() {
    return (StringBuffer('AuditLog(')
          ..write('id: $id, ')
          ..write('interfaceName: $interfaceName, ')
          ..write('client: $client, ')
          ..write('operation: $operation, ')
          ..write('paths: $paths, ')
          ..write('status: $status, ')
          ..write('ts: $ts')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode =>
      Object.hash(id, interfaceName, client, operation, paths, status, ts);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is AuditLog &&
          other.id == this.id &&
          other.interfaceName == this.interfaceName &&
          other.client == this.client &&
          other.operation == this.operation &&
          other.paths == this.paths &&
          other.status == this.status &&
          other.ts == this.ts);
}

class AuditLogsCompanion extends UpdateCompanion<AuditLog> {
  final Value<int> id;
  final Value<String> interfaceName;
  final Value<String> client;
  final Value<String> operation;
  final Value<String> paths;
  final Value<String> status;
  final Value<int> ts;
  const AuditLogsCompanion({
    this.id = const Value.absent(),
    this.interfaceName = const Value.absent(),
    this.client = const Value.absent(),
    this.operation = const Value.absent(),
    this.paths = const Value.absent(),
    this.status = const Value.absent(),
    this.ts = const Value.absent(),
  });
  AuditLogsCompanion.insert({
    this.id = const Value.absent(),
    required String interfaceName,
    this.client = const Value.absent(),
    required String operation,
    this.paths = const Value.absent(),
    required String status,
    required int ts,
  }) : interfaceName = Value(interfaceName),
       operation = Value(operation),
       status = Value(status),
       ts = Value(ts);
  static Insertable<AuditLog> custom({
    Expression<int>? id,
    Expression<String>? interfaceName,
    Expression<String>? client,
    Expression<String>? operation,
    Expression<String>? paths,
    Expression<String>? status,
    Expression<int>? ts,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (interfaceName != null) 'interface': interfaceName,
      if (client != null) 'client': client,
      if (operation != null) 'operation': operation,
      if (paths != null) 'paths': paths,
      if (status != null) 'status': status,
      if (ts != null) 'ts': ts,
    });
  }

  AuditLogsCompanion copyWith({
    Value<int>? id,
    Value<String>? interfaceName,
    Value<String>? client,
    Value<String>? operation,
    Value<String>? paths,
    Value<String>? status,
    Value<int>? ts,
  }) {
    return AuditLogsCompanion(
      id: id ?? this.id,
      interfaceName: interfaceName ?? this.interfaceName,
      client: client ?? this.client,
      operation: operation ?? this.operation,
      paths: paths ?? this.paths,
      status: status ?? this.status,
      ts: ts ?? this.ts,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (interfaceName.present) {
      map['interface'] = Variable<String>(interfaceName.value);
    }
    if (client.present) {
      map['client'] = Variable<String>(client.value);
    }
    if (operation.present) {
      map['operation'] = Variable<String>(operation.value);
    }
    if (paths.present) {
      map['paths'] = Variable<String>(paths.value);
    }
    if (status.present) {
      map['status'] = Variable<String>(status.value);
    }
    if (ts.present) {
      map['ts'] = Variable<int>(ts.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('AuditLogsCompanion(')
          ..write('id: $id, ')
          ..write('interfaceName: $interfaceName, ')
          ..write('client: $client, ')
          ..write('operation: $operation, ')
          ..write('paths: $paths, ')
          ..write('status: $status, ')
          ..write('ts: $ts')
          ..write(')'))
        .toString();
  }
}

class $OcrDocumentsTable extends OcrDocuments
    with TableInfo<$OcrDocumentsTable, OcrDocumentRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $OcrDocumentsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _pathMeta = const VerificationMeta('path');
  @override
  late final GeneratedColumn<String> path = GeneratedColumn<String>(
    'path',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
    defaultConstraints: GeneratedColumn.constraintIsAlways('UNIQUE'),
  );
  static const VerificationMeta _sha256Meta = const VerificationMeta('sha256');
  @override
  late final GeneratedColumn<String> sha256 = GeneratedColumn<String>(
    'sha256',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _titleMeta = const VerificationMeta('title');
  @override
  late final GeneratedColumn<String> title = GeneratedColumn<String>(
    'title',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _mimeMeta = const VerificationMeta('mime');
  @override
  late final GeneratedColumn<String> mime = GeneratedColumn<String>(
    'mime',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _engineMeta = const VerificationMeta('engine');
  @override
  late final GeneratedColumn<String> engine = GeneratedColumn<String>(
    'engine',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _languageMeta = const VerificationMeta(
    'language',
  );
  @override
  late final GeneratedColumn<String> language = GeneratedColumn<String>(
    'language',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _pageCountMeta = const VerificationMeta(
    'pageCount',
  );
  @override
  late final GeneratedColumn<int> pageCount = GeneratedColumn<int>(
    'page_count',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _contentMeta = const VerificationMeta(
    'content',
  );
  @override
  late final GeneratedColumn<String> content = GeneratedColumn<String>(
    'text',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _textNormMeta = const VerificationMeta(
    'textNorm',
  );
  @override
  late final GeneratedColumn<String> textNorm = GeneratedColumn<String>(
    'text_norm',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _confidenceMeta = const VerificationMeta(
    'confidence',
  );
  @override
  late final GeneratedColumn<double> confidence = GeneratedColumn<double>(
    'confidence',
    aliasedName,
    true,
    type: DriftSqlType.double,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<int> createdAt = GeneratedColumn<int>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _updatedAtMeta = const VerificationMeta(
    'updatedAt',
  );
  @override
  late final GeneratedColumn<int> updatedAt = GeneratedColumn<int>(
    'updated_at',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    path,
    sha256,
    title,
    mime,
    engine,
    language,
    pageCount,
    content,
    textNorm,
    confidence,
    createdAt,
    updatedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'ocr_documents';
  @override
  VerificationContext validateIntegrity(
    Insertable<OcrDocumentRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('path')) {
      context.handle(
        _pathMeta,
        path.isAcceptableOrUnknown(data['path']!, _pathMeta),
      );
    } else if (isInserting) {
      context.missing(_pathMeta);
    }
    if (data.containsKey('sha256')) {
      context.handle(
        _sha256Meta,
        sha256.isAcceptableOrUnknown(data['sha256']!, _sha256Meta),
      );
    }
    if (data.containsKey('title')) {
      context.handle(
        _titleMeta,
        title.isAcceptableOrUnknown(data['title']!, _titleMeta),
      );
    }
    if (data.containsKey('mime')) {
      context.handle(
        _mimeMeta,
        mime.isAcceptableOrUnknown(data['mime']!, _mimeMeta),
      );
    }
    if (data.containsKey('engine')) {
      context.handle(
        _engineMeta,
        engine.isAcceptableOrUnknown(data['engine']!, _engineMeta),
      );
    }
    if (data.containsKey('language')) {
      context.handle(
        _languageMeta,
        language.isAcceptableOrUnknown(data['language']!, _languageMeta),
      );
    }
    if (data.containsKey('page_count')) {
      context.handle(
        _pageCountMeta,
        pageCount.isAcceptableOrUnknown(data['page_count']!, _pageCountMeta),
      );
    }
    if (data.containsKey('text')) {
      context.handle(
        _contentMeta,
        content.isAcceptableOrUnknown(data['text']!, _contentMeta),
      );
    } else if (isInserting) {
      context.missing(_contentMeta);
    }
    if (data.containsKey('text_norm')) {
      context.handle(
        _textNormMeta,
        textNorm.isAcceptableOrUnknown(data['text_norm']!, _textNormMeta),
      );
    } else if (isInserting) {
      context.missing(_textNormMeta);
    }
    if (data.containsKey('confidence')) {
      context.handle(
        _confidenceMeta,
        confidence.isAcceptableOrUnknown(data['confidence']!, _confidenceMeta),
      );
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    if (data.containsKey('updated_at')) {
      context.handle(
        _updatedAtMeta,
        updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_updatedAtMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  OcrDocumentRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return OcrDocumentRow(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      path: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}path'],
      )!,
      sha256: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}sha256'],
      ),
      title: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}title'],
      ),
      mime: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}mime'],
      ),
      engine: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}engine'],
      ),
      language: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}language'],
      ),
      pageCount: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}page_count'],
      )!,
      content: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}text'],
      )!,
      textNorm: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}text_norm'],
      )!,
      confidence: attachedDatabase.typeMapping.read(
        DriftSqlType.double,
        data['${effectivePrefix}confidence'],
      ),
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}created_at'],
      )!,
      updatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}updated_at'],
      )!,
    );
  }

  @override
  $OcrDocumentsTable createAlias(String alias) {
    return $OcrDocumentsTable(attachedDatabase, alias);
  }
}

class OcrDocumentRow extends DataClass implements Insertable<OcrDocumentRow> {
  final int id;
  final String path;
  final String? sha256;
  final String? title;
  final String? mime;
  final String? engine;
  final String? language;
  final int pageCount;

  /// Полный распознанный текст (SQL-колонка `text`; имя `content` выбрано,
  /// чтобы не конфликтовать с методом `Table.text()` Drift).
  final String content;

  /// Нормализованный текст ([RuTextNormalizer.normalizeIndex]) — колонка FTS5.
  final String textNorm;

  /// Средняя уверенность OCR (0..1), если известна.
  final double? confidence;
  final int createdAt;
  final int updatedAt;
  const OcrDocumentRow({
    required this.id,
    required this.path,
    this.sha256,
    this.title,
    this.mime,
    this.engine,
    this.language,
    required this.pageCount,
    required this.content,
    required this.textNorm,
    this.confidence,
    required this.createdAt,
    required this.updatedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['path'] = Variable<String>(path);
    if (!nullToAbsent || sha256 != null) {
      map['sha256'] = Variable<String>(sha256);
    }
    if (!nullToAbsent || title != null) {
      map['title'] = Variable<String>(title);
    }
    if (!nullToAbsent || mime != null) {
      map['mime'] = Variable<String>(mime);
    }
    if (!nullToAbsent || engine != null) {
      map['engine'] = Variable<String>(engine);
    }
    if (!nullToAbsent || language != null) {
      map['language'] = Variable<String>(language);
    }
    map['page_count'] = Variable<int>(pageCount);
    map['text'] = Variable<String>(content);
    map['text_norm'] = Variable<String>(textNorm);
    if (!nullToAbsent || confidence != null) {
      map['confidence'] = Variable<double>(confidence);
    }
    map['created_at'] = Variable<int>(createdAt);
    map['updated_at'] = Variable<int>(updatedAt);
    return map;
  }

  OcrDocumentsCompanion toCompanion(bool nullToAbsent) {
    return OcrDocumentsCompanion(
      id: Value(id),
      path: Value(path),
      sha256: sha256 == null && nullToAbsent
          ? const Value.absent()
          : Value(sha256),
      title: title == null && nullToAbsent
          ? const Value.absent()
          : Value(title),
      mime: mime == null && nullToAbsent ? const Value.absent() : Value(mime),
      engine: engine == null && nullToAbsent
          ? const Value.absent()
          : Value(engine),
      language: language == null && nullToAbsent
          ? const Value.absent()
          : Value(language),
      pageCount: Value(pageCount),
      content: Value(content),
      textNorm: Value(textNorm),
      confidence: confidence == null && nullToAbsent
          ? const Value.absent()
          : Value(confidence),
      createdAt: Value(createdAt),
      updatedAt: Value(updatedAt),
    );
  }

  factory OcrDocumentRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return OcrDocumentRow(
      id: serializer.fromJson<int>(json['id']),
      path: serializer.fromJson<String>(json['path']),
      sha256: serializer.fromJson<String?>(json['sha256']),
      title: serializer.fromJson<String?>(json['title']),
      mime: serializer.fromJson<String?>(json['mime']),
      engine: serializer.fromJson<String?>(json['engine']),
      language: serializer.fromJson<String?>(json['language']),
      pageCount: serializer.fromJson<int>(json['pageCount']),
      content: serializer.fromJson<String>(json['content']),
      textNorm: serializer.fromJson<String>(json['textNorm']),
      confidence: serializer.fromJson<double?>(json['confidence']),
      createdAt: serializer.fromJson<int>(json['createdAt']),
      updatedAt: serializer.fromJson<int>(json['updatedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'path': serializer.toJson<String>(path),
      'sha256': serializer.toJson<String?>(sha256),
      'title': serializer.toJson<String?>(title),
      'mime': serializer.toJson<String?>(mime),
      'engine': serializer.toJson<String?>(engine),
      'language': serializer.toJson<String?>(language),
      'pageCount': serializer.toJson<int>(pageCount),
      'content': serializer.toJson<String>(content),
      'textNorm': serializer.toJson<String>(textNorm),
      'confidence': serializer.toJson<double?>(confidence),
      'createdAt': serializer.toJson<int>(createdAt),
      'updatedAt': serializer.toJson<int>(updatedAt),
    };
  }

  OcrDocumentRow copyWith({
    int? id,
    String? path,
    Value<String?> sha256 = const Value.absent(),
    Value<String?> title = const Value.absent(),
    Value<String?> mime = const Value.absent(),
    Value<String?> engine = const Value.absent(),
    Value<String?> language = const Value.absent(),
    int? pageCount,
    String? content,
    String? textNorm,
    Value<double?> confidence = const Value.absent(),
    int? createdAt,
    int? updatedAt,
  }) => OcrDocumentRow(
    id: id ?? this.id,
    path: path ?? this.path,
    sha256: sha256.present ? sha256.value : this.sha256,
    title: title.present ? title.value : this.title,
    mime: mime.present ? mime.value : this.mime,
    engine: engine.present ? engine.value : this.engine,
    language: language.present ? language.value : this.language,
    pageCount: pageCount ?? this.pageCount,
    content: content ?? this.content,
    textNorm: textNorm ?? this.textNorm,
    confidence: confidence.present ? confidence.value : this.confidence,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
  );
  OcrDocumentRow copyWithCompanion(OcrDocumentsCompanion data) {
    return OcrDocumentRow(
      id: data.id.present ? data.id.value : this.id,
      path: data.path.present ? data.path.value : this.path,
      sha256: data.sha256.present ? data.sha256.value : this.sha256,
      title: data.title.present ? data.title.value : this.title,
      mime: data.mime.present ? data.mime.value : this.mime,
      engine: data.engine.present ? data.engine.value : this.engine,
      language: data.language.present ? data.language.value : this.language,
      pageCount: data.pageCount.present ? data.pageCount.value : this.pageCount,
      content: data.content.present ? data.content.value : this.content,
      textNorm: data.textNorm.present ? data.textNorm.value : this.textNorm,
      confidence: data.confidence.present
          ? data.confidence.value
          : this.confidence,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('OcrDocumentRow(')
          ..write('id: $id, ')
          ..write('path: $path, ')
          ..write('sha256: $sha256, ')
          ..write('title: $title, ')
          ..write('mime: $mime, ')
          ..write('engine: $engine, ')
          ..write('language: $language, ')
          ..write('pageCount: $pageCount, ')
          ..write('content: $content, ')
          ..write('textNorm: $textNorm, ')
          ..write('confidence: $confidence, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    path,
    sha256,
    title,
    mime,
    engine,
    language,
    pageCount,
    content,
    textNorm,
    confidence,
    createdAt,
    updatedAt,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is OcrDocumentRow &&
          other.id == this.id &&
          other.path == this.path &&
          other.sha256 == this.sha256 &&
          other.title == this.title &&
          other.mime == this.mime &&
          other.engine == this.engine &&
          other.language == this.language &&
          other.pageCount == this.pageCount &&
          other.content == this.content &&
          other.textNorm == this.textNorm &&
          other.confidence == this.confidence &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt);
}

class OcrDocumentsCompanion extends UpdateCompanion<OcrDocumentRow> {
  final Value<int> id;
  final Value<String> path;
  final Value<String?> sha256;
  final Value<String?> title;
  final Value<String?> mime;
  final Value<String?> engine;
  final Value<String?> language;
  final Value<int> pageCount;
  final Value<String> content;
  final Value<String> textNorm;
  final Value<double?> confidence;
  final Value<int> createdAt;
  final Value<int> updatedAt;
  const OcrDocumentsCompanion({
    this.id = const Value.absent(),
    this.path = const Value.absent(),
    this.sha256 = const Value.absent(),
    this.title = const Value.absent(),
    this.mime = const Value.absent(),
    this.engine = const Value.absent(),
    this.language = const Value.absent(),
    this.pageCount = const Value.absent(),
    this.content = const Value.absent(),
    this.textNorm = const Value.absent(),
    this.confidence = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
  });
  OcrDocumentsCompanion.insert({
    this.id = const Value.absent(),
    required String path,
    this.sha256 = const Value.absent(),
    this.title = const Value.absent(),
    this.mime = const Value.absent(),
    this.engine = const Value.absent(),
    this.language = const Value.absent(),
    this.pageCount = const Value.absent(),
    required String content,
    required String textNorm,
    this.confidence = const Value.absent(),
    required int createdAt,
    required int updatedAt,
  }) : path = Value(path),
       content = Value(content),
       textNorm = Value(textNorm),
       createdAt = Value(createdAt),
       updatedAt = Value(updatedAt);
  static Insertable<OcrDocumentRow> custom({
    Expression<int>? id,
    Expression<String>? path,
    Expression<String>? sha256,
    Expression<String>? title,
    Expression<String>? mime,
    Expression<String>? engine,
    Expression<String>? language,
    Expression<int>? pageCount,
    Expression<String>? content,
    Expression<String>? textNorm,
    Expression<double>? confidence,
    Expression<int>? createdAt,
    Expression<int>? updatedAt,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (path != null) 'path': path,
      if (sha256 != null) 'sha256': sha256,
      if (title != null) 'title': title,
      if (mime != null) 'mime': mime,
      if (engine != null) 'engine': engine,
      if (language != null) 'language': language,
      if (pageCount != null) 'page_count': pageCount,
      if (content != null) 'text': content,
      if (textNorm != null) 'text_norm': textNorm,
      if (confidence != null) 'confidence': confidence,
      if (createdAt != null) 'created_at': createdAt,
      if (updatedAt != null) 'updated_at': updatedAt,
    });
  }

  OcrDocumentsCompanion copyWith({
    Value<int>? id,
    Value<String>? path,
    Value<String?>? sha256,
    Value<String?>? title,
    Value<String?>? mime,
    Value<String?>? engine,
    Value<String?>? language,
    Value<int>? pageCount,
    Value<String>? content,
    Value<String>? textNorm,
    Value<double?>? confidence,
    Value<int>? createdAt,
    Value<int>? updatedAt,
  }) {
    return OcrDocumentsCompanion(
      id: id ?? this.id,
      path: path ?? this.path,
      sha256: sha256 ?? this.sha256,
      title: title ?? this.title,
      mime: mime ?? this.mime,
      engine: engine ?? this.engine,
      language: language ?? this.language,
      pageCount: pageCount ?? this.pageCount,
      content: content ?? this.content,
      textNorm: textNorm ?? this.textNorm,
      confidence: confidence ?? this.confidence,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (path.present) {
      map['path'] = Variable<String>(path.value);
    }
    if (sha256.present) {
      map['sha256'] = Variable<String>(sha256.value);
    }
    if (title.present) {
      map['title'] = Variable<String>(title.value);
    }
    if (mime.present) {
      map['mime'] = Variable<String>(mime.value);
    }
    if (engine.present) {
      map['engine'] = Variable<String>(engine.value);
    }
    if (language.present) {
      map['language'] = Variable<String>(language.value);
    }
    if (pageCount.present) {
      map['page_count'] = Variable<int>(pageCount.value);
    }
    if (content.present) {
      map['text'] = Variable<String>(content.value);
    }
    if (textNorm.present) {
      map['text_norm'] = Variable<String>(textNorm.value);
    }
    if (confidence.present) {
      map['confidence'] = Variable<double>(confidence.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<int>(createdAt.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<int>(updatedAt.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('OcrDocumentsCompanion(')
          ..write('id: $id, ')
          ..write('path: $path, ')
          ..write('sha256: $sha256, ')
          ..write('title: $title, ')
          ..write('mime: $mime, ')
          ..write('engine: $engine, ')
          ..write('language: $language, ')
          ..write('pageCount: $pageCount, ')
          ..write('content: $content, ')
          ..write('textNorm: $textNorm, ')
          ..write('confidence: $confidence, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt')
          ..write(')'))
        .toString();
  }
}

class $OcrPagesTable extends OcrPages
    with TableInfo<$OcrPagesTable, OcrPageRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $OcrPagesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _docIdMeta = const VerificationMeta('docId');
  @override
  late final GeneratedColumn<int> docId = GeneratedColumn<int>(
    'doc_id',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES ocr_documents (id) ON DELETE CASCADE',
    ),
  );
  static const VerificationMeta _pageNoMeta = const VerificationMeta('pageNo');
  @override
  late final GeneratedColumn<int> pageNo = GeneratedColumn<int>(
    'page_no',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _widthMeta = const VerificationMeta('width');
  @override
  late final GeneratedColumn<int> width = GeneratedColumn<int>(
    'width',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _heightMeta = const VerificationMeta('height');
  @override
  late final GeneratedColumn<int> height = GeneratedColumn<int>(
    'height',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _contentMeta = const VerificationMeta(
    'content',
  );
  @override
  late final GeneratedColumn<String> content = GeneratedColumn<String>(
    'text',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _textNormMeta = const VerificationMeta(
    'textNorm',
  );
  @override
  late final GeneratedColumn<String> textNorm = GeneratedColumn<String>(
    'text_norm',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _confidenceMeta = const VerificationMeta(
    'confidence',
  );
  @override
  late final GeneratedColumn<double> confidence = GeneratedColumn<double>(
    'confidence',
    aliasedName,
    true,
    type: DriftSqlType.double,
    requiredDuringInsert: false,
  );
  @override
  List<GeneratedColumn> get $columns => [
    docId,
    pageNo,
    width,
    height,
    content,
    textNorm,
    confidence,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'ocr_pages';
  @override
  VerificationContext validateIntegrity(
    Insertable<OcrPageRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('doc_id')) {
      context.handle(
        _docIdMeta,
        docId.isAcceptableOrUnknown(data['doc_id']!, _docIdMeta),
      );
    } else if (isInserting) {
      context.missing(_docIdMeta);
    }
    if (data.containsKey('page_no')) {
      context.handle(
        _pageNoMeta,
        pageNo.isAcceptableOrUnknown(data['page_no']!, _pageNoMeta),
      );
    } else if (isInserting) {
      context.missing(_pageNoMeta);
    }
    if (data.containsKey('width')) {
      context.handle(
        _widthMeta,
        width.isAcceptableOrUnknown(data['width']!, _widthMeta),
      );
    } else if (isInserting) {
      context.missing(_widthMeta);
    }
    if (data.containsKey('height')) {
      context.handle(
        _heightMeta,
        height.isAcceptableOrUnknown(data['height']!, _heightMeta),
      );
    } else if (isInserting) {
      context.missing(_heightMeta);
    }
    if (data.containsKey('text')) {
      context.handle(
        _contentMeta,
        content.isAcceptableOrUnknown(data['text']!, _contentMeta),
      );
    } else if (isInserting) {
      context.missing(_contentMeta);
    }
    if (data.containsKey('text_norm')) {
      context.handle(
        _textNormMeta,
        textNorm.isAcceptableOrUnknown(data['text_norm']!, _textNormMeta),
      );
    } else if (isInserting) {
      context.missing(_textNormMeta);
    }
    if (data.containsKey('confidence')) {
      context.handle(
        _confidenceMeta,
        confidence.isAcceptableOrUnknown(data['confidence']!, _confidenceMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {docId, pageNo};
  @override
  OcrPageRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return OcrPageRow(
      docId: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}doc_id'],
      )!,
      pageNo: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}page_no'],
      )!,
      width: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}width'],
      )!,
      height: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}height'],
      )!,
      content: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}text'],
      )!,
      textNorm: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}text_norm'],
      )!,
      confidence: attachedDatabase.typeMapping.read(
        DriftSqlType.double,
        data['${effectivePrefix}confidence'],
      ),
    );
  }

  @override
  $OcrPagesTable createAlias(String alias) {
    return $OcrPagesTable(attachedDatabase, alias);
  }
}

class OcrPageRow extends DataClass implements Insertable<OcrPageRow> {
  final int docId;
  final int pageNo;
  final int width;
  final int height;

  /// Распознанный текст страницы (SQL-колонка `text`).
  final String content;

  /// Нормализованный текст страницы (тот же нормализатор, что и у документа).
  final String textNorm;
  final double? confidence;
  const OcrPageRow({
    required this.docId,
    required this.pageNo,
    required this.width,
    required this.height,
    required this.content,
    required this.textNorm,
    this.confidence,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['doc_id'] = Variable<int>(docId);
    map['page_no'] = Variable<int>(pageNo);
    map['width'] = Variable<int>(width);
    map['height'] = Variable<int>(height);
    map['text'] = Variable<String>(content);
    map['text_norm'] = Variable<String>(textNorm);
    if (!nullToAbsent || confidence != null) {
      map['confidence'] = Variable<double>(confidence);
    }
    return map;
  }

  OcrPagesCompanion toCompanion(bool nullToAbsent) {
    return OcrPagesCompanion(
      docId: Value(docId),
      pageNo: Value(pageNo),
      width: Value(width),
      height: Value(height),
      content: Value(content),
      textNorm: Value(textNorm),
      confidence: confidence == null && nullToAbsent
          ? const Value.absent()
          : Value(confidence),
    );
  }

  factory OcrPageRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return OcrPageRow(
      docId: serializer.fromJson<int>(json['docId']),
      pageNo: serializer.fromJson<int>(json['pageNo']),
      width: serializer.fromJson<int>(json['width']),
      height: serializer.fromJson<int>(json['height']),
      content: serializer.fromJson<String>(json['content']),
      textNorm: serializer.fromJson<String>(json['textNorm']),
      confidence: serializer.fromJson<double?>(json['confidence']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'docId': serializer.toJson<int>(docId),
      'pageNo': serializer.toJson<int>(pageNo),
      'width': serializer.toJson<int>(width),
      'height': serializer.toJson<int>(height),
      'content': serializer.toJson<String>(content),
      'textNorm': serializer.toJson<String>(textNorm),
      'confidence': serializer.toJson<double?>(confidence),
    };
  }

  OcrPageRow copyWith({
    int? docId,
    int? pageNo,
    int? width,
    int? height,
    String? content,
    String? textNorm,
    Value<double?> confidence = const Value.absent(),
  }) => OcrPageRow(
    docId: docId ?? this.docId,
    pageNo: pageNo ?? this.pageNo,
    width: width ?? this.width,
    height: height ?? this.height,
    content: content ?? this.content,
    textNorm: textNorm ?? this.textNorm,
    confidence: confidence.present ? confidence.value : this.confidence,
  );
  OcrPageRow copyWithCompanion(OcrPagesCompanion data) {
    return OcrPageRow(
      docId: data.docId.present ? data.docId.value : this.docId,
      pageNo: data.pageNo.present ? data.pageNo.value : this.pageNo,
      width: data.width.present ? data.width.value : this.width,
      height: data.height.present ? data.height.value : this.height,
      content: data.content.present ? data.content.value : this.content,
      textNorm: data.textNorm.present ? data.textNorm.value : this.textNorm,
      confidence: data.confidence.present
          ? data.confidence.value
          : this.confidence,
    );
  }

  @override
  String toString() {
    return (StringBuffer('OcrPageRow(')
          ..write('docId: $docId, ')
          ..write('pageNo: $pageNo, ')
          ..write('width: $width, ')
          ..write('height: $height, ')
          ..write('content: $content, ')
          ..write('textNorm: $textNorm, ')
          ..write('confidence: $confidence')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode =>
      Object.hash(docId, pageNo, width, height, content, textNorm, confidence);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is OcrPageRow &&
          other.docId == this.docId &&
          other.pageNo == this.pageNo &&
          other.width == this.width &&
          other.height == this.height &&
          other.content == this.content &&
          other.textNorm == this.textNorm &&
          other.confidence == this.confidence);
}

class OcrPagesCompanion extends UpdateCompanion<OcrPageRow> {
  final Value<int> docId;
  final Value<int> pageNo;
  final Value<int> width;
  final Value<int> height;
  final Value<String> content;
  final Value<String> textNorm;
  final Value<double?> confidence;
  final Value<int> rowid;
  const OcrPagesCompanion({
    this.docId = const Value.absent(),
    this.pageNo = const Value.absent(),
    this.width = const Value.absent(),
    this.height = const Value.absent(),
    this.content = const Value.absent(),
    this.textNorm = const Value.absent(),
    this.confidence = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  OcrPagesCompanion.insert({
    required int docId,
    required int pageNo,
    required int width,
    required int height,
    required String content,
    required String textNorm,
    this.confidence = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : docId = Value(docId),
       pageNo = Value(pageNo),
       width = Value(width),
       height = Value(height),
       content = Value(content),
       textNorm = Value(textNorm);
  static Insertable<OcrPageRow> custom({
    Expression<int>? docId,
    Expression<int>? pageNo,
    Expression<int>? width,
    Expression<int>? height,
    Expression<String>? content,
    Expression<String>? textNorm,
    Expression<double>? confidence,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (docId != null) 'doc_id': docId,
      if (pageNo != null) 'page_no': pageNo,
      if (width != null) 'width': width,
      if (height != null) 'height': height,
      if (content != null) 'text': content,
      if (textNorm != null) 'text_norm': textNorm,
      if (confidence != null) 'confidence': confidence,
      if (rowid != null) 'rowid': rowid,
    });
  }

  OcrPagesCompanion copyWith({
    Value<int>? docId,
    Value<int>? pageNo,
    Value<int>? width,
    Value<int>? height,
    Value<String>? content,
    Value<String>? textNorm,
    Value<double?>? confidence,
    Value<int>? rowid,
  }) {
    return OcrPagesCompanion(
      docId: docId ?? this.docId,
      pageNo: pageNo ?? this.pageNo,
      width: width ?? this.width,
      height: height ?? this.height,
      content: content ?? this.content,
      textNorm: textNorm ?? this.textNorm,
      confidence: confidence ?? this.confidence,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (docId.present) {
      map['doc_id'] = Variable<int>(docId.value);
    }
    if (pageNo.present) {
      map['page_no'] = Variable<int>(pageNo.value);
    }
    if (width.present) {
      map['width'] = Variable<int>(width.value);
    }
    if (height.present) {
      map['height'] = Variable<int>(height.value);
    }
    if (content.present) {
      map['text'] = Variable<String>(content.value);
    }
    if (textNorm.present) {
      map['text_norm'] = Variable<String>(textNorm.value);
    }
    if (confidence.present) {
      map['confidence'] = Variable<double>(confidence.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('OcrPagesCompanion(')
          ..write('docId: $docId, ')
          ..write('pageNo: $pageNo, ')
          ..write('width: $width, ')
          ..write('height: $height, ')
          ..write('content: $content, ')
          ..write('textNorm: $textNorm, ')
          ..write('confidence: $confidence, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $OcrBlocksTable extends OcrBlocks
    with TableInfo<$OcrBlocksTable, OcrBlockRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $OcrBlocksTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _docIdMeta = const VerificationMeta('docId');
  @override
  late final GeneratedColumn<int> docId = GeneratedColumn<int>(
    'doc_id',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES ocr_documents (id) ON DELETE CASCADE',
    ),
  );
  static const VerificationMeta _pageNoMeta = const VerificationMeta('pageNo');
  @override
  late final GeneratedColumn<int> pageNo = GeneratedColumn<int>(
    'page_no',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _lineNoMeta = const VerificationMeta('lineNo');
  @override
  late final GeneratedColumn<int> lineNo = GeneratedColumn<int>(
    'line_no',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _x0Meta = const VerificationMeta('x0');
  @override
  late final GeneratedColumn<double> x0 = GeneratedColumn<double>(
    'x0',
    aliasedName,
    false,
    type: DriftSqlType.double,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _y0Meta = const VerificationMeta('y0');
  @override
  late final GeneratedColumn<double> y0 = GeneratedColumn<double>(
    'y0',
    aliasedName,
    false,
    type: DriftSqlType.double,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _x1Meta = const VerificationMeta('x1');
  @override
  late final GeneratedColumn<double> x1 = GeneratedColumn<double>(
    'x1',
    aliasedName,
    false,
    type: DriftSqlType.double,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _y1Meta = const VerificationMeta('y1');
  @override
  late final GeneratedColumn<double> y1 = GeneratedColumn<double>(
    'y1',
    aliasedName,
    false,
    type: DriftSqlType.double,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _contentMeta = const VerificationMeta(
    'content',
  );
  @override
  late final GeneratedColumn<String> content = GeneratedColumn<String>(
    'text',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _scoreMeta = const VerificationMeta('score');
  @override
  late final GeneratedColumn<double> score = GeneratedColumn<double>(
    'score',
    aliasedName,
    false,
    type: DriftSqlType.double,
    requiredDuringInsert: false,
    defaultValue: const Constant(0.0),
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    docId,
    pageNo,
    lineNo,
    x0,
    y0,
    x1,
    y1,
    content,
    score,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'ocr_blocks';
  @override
  VerificationContext validateIntegrity(
    Insertable<OcrBlockRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('doc_id')) {
      context.handle(
        _docIdMeta,
        docId.isAcceptableOrUnknown(data['doc_id']!, _docIdMeta),
      );
    } else if (isInserting) {
      context.missing(_docIdMeta);
    }
    if (data.containsKey('page_no')) {
      context.handle(
        _pageNoMeta,
        pageNo.isAcceptableOrUnknown(data['page_no']!, _pageNoMeta),
      );
    } else if (isInserting) {
      context.missing(_pageNoMeta);
    }
    if (data.containsKey('line_no')) {
      context.handle(
        _lineNoMeta,
        lineNo.isAcceptableOrUnknown(data['line_no']!, _lineNoMeta),
      );
    } else if (isInserting) {
      context.missing(_lineNoMeta);
    }
    if (data.containsKey('x0')) {
      context.handle(_x0Meta, x0.isAcceptableOrUnknown(data['x0']!, _x0Meta));
    } else if (isInserting) {
      context.missing(_x0Meta);
    }
    if (data.containsKey('y0')) {
      context.handle(_y0Meta, y0.isAcceptableOrUnknown(data['y0']!, _y0Meta));
    } else if (isInserting) {
      context.missing(_y0Meta);
    }
    if (data.containsKey('x1')) {
      context.handle(_x1Meta, x1.isAcceptableOrUnknown(data['x1']!, _x1Meta));
    } else if (isInserting) {
      context.missing(_x1Meta);
    }
    if (data.containsKey('y1')) {
      context.handle(_y1Meta, y1.isAcceptableOrUnknown(data['y1']!, _y1Meta));
    } else if (isInserting) {
      context.missing(_y1Meta);
    }
    if (data.containsKey('text')) {
      context.handle(
        _contentMeta,
        content.isAcceptableOrUnknown(data['text']!, _contentMeta),
      );
    } else if (isInserting) {
      context.missing(_contentMeta);
    }
    if (data.containsKey('score')) {
      context.handle(
        _scoreMeta,
        score.isAcceptableOrUnknown(data['score']!, _scoreMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  OcrBlockRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return OcrBlockRow(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      docId: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}doc_id'],
      )!,
      pageNo: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}page_no'],
      )!,
      lineNo: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}line_no'],
      )!,
      x0: attachedDatabase.typeMapping.read(
        DriftSqlType.double,
        data['${effectivePrefix}x0'],
      )!,
      y0: attachedDatabase.typeMapping.read(
        DriftSqlType.double,
        data['${effectivePrefix}y0'],
      )!,
      x1: attachedDatabase.typeMapping.read(
        DriftSqlType.double,
        data['${effectivePrefix}x1'],
      )!,
      y1: attachedDatabase.typeMapping.read(
        DriftSqlType.double,
        data['${effectivePrefix}y1'],
      )!,
      content: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}text'],
      )!,
      score: attachedDatabase.typeMapping.read(
        DriftSqlType.double,
        data['${effectivePrefix}score'],
      )!,
    );
  }

  @override
  $OcrBlocksTable createAlias(String alias) {
    return $OcrBlocksTable(attachedDatabase, alias);
  }
}

class OcrBlockRow extends DataClass implements Insertable<OcrBlockRow> {
  final int id;
  final int docId;
  final int pageNo;
  final int lineNo;
  final double x0;
  final double y0;
  final double x1;
  final double y1;

  /// Распознанный текст блока (SQL-колонка `text`).
  final String content;
  final double score;
  const OcrBlockRow({
    required this.id,
    required this.docId,
    required this.pageNo,
    required this.lineNo,
    required this.x0,
    required this.y0,
    required this.x1,
    required this.y1,
    required this.content,
    required this.score,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['doc_id'] = Variable<int>(docId);
    map['page_no'] = Variable<int>(pageNo);
    map['line_no'] = Variable<int>(lineNo);
    map['x0'] = Variable<double>(x0);
    map['y0'] = Variable<double>(y0);
    map['x1'] = Variable<double>(x1);
    map['y1'] = Variable<double>(y1);
    map['text'] = Variable<String>(content);
    map['score'] = Variable<double>(score);
    return map;
  }

  OcrBlocksCompanion toCompanion(bool nullToAbsent) {
    return OcrBlocksCompanion(
      id: Value(id),
      docId: Value(docId),
      pageNo: Value(pageNo),
      lineNo: Value(lineNo),
      x0: Value(x0),
      y0: Value(y0),
      x1: Value(x1),
      y1: Value(y1),
      content: Value(content),
      score: Value(score),
    );
  }

  factory OcrBlockRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return OcrBlockRow(
      id: serializer.fromJson<int>(json['id']),
      docId: serializer.fromJson<int>(json['docId']),
      pageNo: serializer.fromJson<int>(json['pageNo']),
      lineNo: serializer.fromJson<int>(json['lineNo']),
      x0: serializer.fromJson<double>(json['x0']),
      y0: serializer.fromJson<double>(json['y0']),
      x1: serializer.fromJson<double>(json['x1']),
      y1: serializer.fromJson<double>(json['y1']),
      content: serializer.fromJson<String>(json['content']),
      score: serializer.fromJson<double>(json['score']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'docId': serializer.toJson<int>(docId),
      'pageNo': serializer.toJson<int>(pageNo),
      'lineNo': serializer.toJson<int>(lineNo),
      'x0': serializer.toJson<double>(x0),
      'y0': serializer.toJson<double>(y0),
      'x1': serializer.toJson<double>(x1),
      'y1': serializer.toJson<double>(y1),
      'content': serializer.toJson<String>(content),
      'score': serializer.toJson<double>(score),
    };
  }

  OcrBlockRow copyWith({
    int? id,
    int? docId,
    int? pageNo,
    int? lineNo,
    double? x0,
    double? y0,
    double? x1,
    double? y1,
    String? content,
    double? score,
  }) => OcrBlockRow(
    id: id ?? this.id,
    docId: docId ?? this.docId,
    pageNo: pageNo ?? this.pageNo,
    lineNo: lineNo ?? this.lineNo,
    x0: x0 ?? this.x0,
    y0: y0 ?? this.y0,
    x1: x1 ?? this.x1,
    y1: y1 ?? this.y1,
    content: content ?? this.content,
    score: score ?? this.score,
  );
  OcrBlockRow copyWithCompanion(OcrBlocksCompanion data) {
    return OcrBlockRow(
      id: data.id.present ? data.id.value : this.id,
      docId: data.docId.present ? data.docId.value : this.docId,
      pageNo: data.pageNo.present ? data.pageNo.value : this.pageNo,
      lineNo: data.lineNo.present ? data.lineNo.value : this.lineNo,
      x0: data.x0.present ? data.x0.value : this.x0,
      y0: data.y0.present ? data.y0.value : this.y0,
      x1: data.x1.present ? data.x1.value : this.x1,
      y1: data.y1.present ? data.y1.value : this.y1,
      content: data.content.present ? data.content.value : this.content,
      score: data.score.present ? data.score.value : this.score,
    );
  }

  @override
  String toString() {
    return (StringBuffer('OcrBlockRow(')
          ..write('id: $id, ')
          ..write('docId: $docId, ')
          ..write('pageNo: $pageNo, ')
          ..write('lineNo: $lineNo, ')
          ..write('x0: $x0, ')
          ..write('y0: $y0, ')
          ..write('x1: $x1, ')
          ..write('y1: $y1, ')
          ..write('content: $content, ')
          ..write('score: $score')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode =>
      Object.hash(id, docId, pageNo, lineNo, x0, y0, x1, y1, content, score);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is OcrBlockRow &&
          other.id == this.id &&
          other.docId == this.docId &&
          other.pageNo == this.pageNo &&
          other.lineNo == this.lineNo &&
          other.x0 == this.x0 &&
          other.y0 == this.y0 &&
          other.x1 == this.x1 &&
          other.y1 == this.y1 &&
          other.content == this.content &&
          other.score == this.score);
}

class OcrBlocksCompanion extends UpdateCompanion<OcrBlockRow> {
  final Value<int> id;
  final Value<int> docId;
  final Value<int> pageNo;
  final Value<int> lineNo;
  final Value<double> x0;
  final Value<double> y0;
  final Value<double> x1;
  final Value<double> y1;
  final Value<String> content;
  final Value<double> score;
  const OcrBlocksCompanion({
    this.id = const Value.absent(),
    this.docId = const Value.absent(),
    this.pageNo = const Value.absent(),
    this.lineNo = const Value.absent(),
    this.x0 = const Value.absent(),
    this.y0 = const Value.absent(),
    this.x1 = const Value.absent(),
    this.y1 = const Value.absent(),
    this.content = const Value.absent(),
    this.score = const Value.absent(),
  });
  OcrBlocksCompanion.insert({
    this.id = const Value.absent(),
    required int docId,
    required int pageNo,
    required int lineNo,
    required double x0,
    required double y0,
    required double x1,
    required double y1,
    required String content,
    this.score = const Value.absent(),
  }) : docId = Value(docId),
       pageNo = Value(pageNo),
       lineNo = Value(lineNo),
       x0 = Value(x0),
       y0 = Value(y0),
       x1 = Value(x1),
       y1 = Value(y1),
       content = Value(content);
  static Insertable<OcrBlockRow> custom({
    Expression<int>? id,
    Expression<int>? docId,
    Expression<int>? pageNo,
    Expression<int>? lineNo,
    Expression<double>? x0,
    Expression<double>? y0,
    Expression<double>? x1,
    Expression<double>? y1,
    Expression<String>? content,
    Expression<double>? score,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (docId != null) 'doc_id': docId,
      if (pageNo != null) 'page_no': pageNo,
      if (lineNo != null) 'line_no': lineNo,
      if (x0 != null) 'x0': x0,
      if (y0 != null) 'y0': y0,
      if (x1 != null) 'x1': x1,
      if (y1 != null) 'y1': y1,
      if (content != null) 'text': content,
      if (score != null) 'score': score,
    });
  }

  OcrBlocksCompanion copyWith({
    Value<int>? id,
    Value<int>? docId,
    Value<int>? pageNo,
    Value<int>? lineNo,
    Value<double>? x0,
    Value<double>? y0,
    Value<double>? x1,
    Value<double>? y1,
    Value<String>? content,
    Value<double>? score,
  }) {
    return OcrBlocksCompanion(
      id: id ?? this.id,
      docId: docId ?? this.docId,
      pageNo: pageNo ?? this.pageNo,
      lineNo: lineNo ?? this.lineNo,
      x0: x0 ?? this.x0,
      y0: y0 ?? this.y0,
      x1: x1 ?? this.x1,
      y1: y1 ?? this.y1,
      content: content ?? this.content,
      score: score ?? this.score,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (docId.present) {
      map['doc_id'] = Variable<int>(docId.value);
    }
    if (pageNo.present) {
      map['page_no'] = Variable<int>(pageNo.value);
    }
    if (lineNo.present) {
      map['line_no'] = Variable<int>(lineNo.value);
    }
    if (x0.present) {
      map['x0'] = Variable<double>(x0.value);
    }
    if (y0.present) {
      map['y0'] = Variable<double>(y0.value);
    }
    if (x1.present) {
      map['x1'] = Variable<double>(x1.value);
    }
    if (y1.present) {
      map['y1'] = Variable<double>(y1.value);
    }
    if (content.present) {
      map['text'] = Variable<String>(content.value);
    }
    if (score.present) {
      map['score'] = Variable<double>(score.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('OcrBlocksCompanion(')
          ..write('id: $id, ')
          ..write('docId: $docId, ')
          ..write('pageNo: $pageNo, ')
          ..write('lineNo: $lineNo, ')
          ..write('x0: $x0, ')
          ..write('y0: $y0, ')
          ..write('x1: $x1, ')
          ..write('y1: $y1, ')
          ..write('content: $content, ')
          ..write('score: $score')
          ..write(')'))
        .toString();
  }
}

class $OcrEntitiesTable extends OcrEntities
    with TableInfo<$OcrEntitiesTable, OcrEntityRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $OcrEntitiesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _docIdMeta = const VerificationMeta('docId');
  @override
  late final GeneratedColumn<int> docId = GeneratedColumn<int>(
    'doc_id',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES ocr_documents (id) ON DELETE CASCADE',
    ),
  );
  static const VerificationMeta _pageNoMeta = const VerificationMeta('pageNo');
  @override
  late final GeneratedColumn<int> pageNo = GeneratedColumn<int>(
    'page_no',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _kindMeta = const VerificationMeta('kind');
  @override
  late final GeneratedColumn<String> kind = GeneratedColumn<String>(
    'kind',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _valueMeta = const VerificationMeta('value');
  @override
  late final GeneratedColumn<String> value = GeneratedColumn<String>(
    'value',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _normalizedMeta = const VerificationMeta(
    'normalized',
  );
  @override
  late final GeneratedColumn<String> normalized = GeneratedColumn<String>(
    'normalized',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _contextMeta = const VerificationMeta(
    'context',
  );
  @override
  late final GeneratedColumn<String> context = GeneratedColumn<String>(
    'context',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _confidenceMeta = const VerificationMeta(
    'confidence',
  );
  @override
  late final GeneratedColumn<double> confidence = GeneratedColumn<double>(
    'confidence',
    aliasedName,
    true,
    type: DriftSqlType.double,
    requiredDuringInsert: false,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    docId,
    pageNo,
    kind,
    value,
    normalized,
    context,
    confidence,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'ocr_entities';
  @override
  VerificationContext validateIntegrity(
    Insertable<OcrEntityRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('doc_id')) {
      context.handle(
        _docIdMeta,
        docId.isAcceptableOrUnknown(data['doc_id']!, _docIdMeta),
      );
    } else if (isInserting) {
      context.missing(_docIdMeta);
    }
    if (data.containsKey('page_no')) {
      context.handle(
        _pageNoMeta,
        pageNo.isAcceptableOrUnknown(data['page_no']!, _pageNoMeta),
      );
    }
    if (data.containsKey('kind')) {
      context.handle(
        _kindMeta,
        kind.isAcceptableOrUnknown(data['kind']!, _kindMeta),
      );
    } else if (isInserting) {
      context.missing(_kindMeta);
    }
    if (data.containsKey('value')) {
      context.handle(
        _valueMeta,
        value.isAcceptableOrUnknown(data['value']!, _valueMeta),
      );
    } else if (isInserting) {
      context.missing(_valueMeta);
    }
    if (data.containsKey('normalized')) {
      context.handle(
        _normalizedMeta,
        normalized.isAcceptableOrUnknown(data['normalized']!, _normalizedMeta),
      );
    }
    if (data.containsKey('context')) {
      context.handle(
        _contextMeta,
        this.context.isAcceptableOrUnknown(data['context']!, _contextMeta),
      );
    }
    if (data.containsKey('confidence')) {
      context.handle(
        _confidenceMeta,
        confidence.isAcceptableOrUnknown(data['confidence']!, _confidenceMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  OcrEntityRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return OcrEntityRow(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      docId: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}doc_id'],
      )!,
      pageNo: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}page_no'],
      ),
      kind: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}kind'],
      )!,
      value: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}value'],
      )!,
      normalized: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}normalized'],
      ),
      context: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}context'],
      ),
      confidence: attachedDatabase.typeMapping.read(
        DriftSqlType.double,
        data['${effectivePrefix}confidence'],
      ),
    );
  }

  @override
  $OcrEntitiesTable createAlias(String alias) {
    return $OcrEntitiesTable(attachedDatabase, alias);
  }
}

class OcrEntityRow extends DataClass implements Insertable<OcrEntityRow> {
  final int id;
  final int docId;
  final int? pageNo;

  /// Тип реквизита: `inn`, `ogrn`, `snils`, `kpp`, `bik`, `account`, `date`,
  /// `amount`, `contract`, `org`, `fio` и т.п.
  final String kind;
  final String value;
  final String? normalized;
  final String? context;
  final double? confidence;
  const OcrEntityRow({
    required this.id,
    required this.docId,
    this.pageNo,
    required this.kind,
    required this.value,
    this.normalized,
    this.context,
    this.confidence,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['doc_id'] = Variable<int>(docId);
    if (!nullToAbsent || pageNo != null) {
      map['page_no'] = Variable<int>(pageNo);
    }
    map['kind'] = Variable<String>(kind);
    map['value'] = Variable<String>(value);
    if (!nullToAbsent || normalized != null) {
      map['normalized'] = Variable<String>(normalized);
    }
    if (!nullToAbsent || context != null) {
      map['context'] = Variable<String>(context);
    }
    if (!nullToAbsent || confidence != null) {
      map['confidence'] = Variable<double>(confidence);
    }
    return map;
  }

  OcrEntitiesCompanion toCompanion(bool nullToAbsent) {
    return OcrEntitiesCompanion(
      id: Value(id),
      docId: Value(docId),
      pageNo: pageNo == null && nullToAbsent
          ? const Value.absent()
          : Value(pageNo),
      kind: Value(kind),
      value: Value(value),
      normalized: normalized == null && nullToAbsent
          ? const Value.absent()
          : Value(normalized),
      context: context == null && nullToAbsent
          ? const Value.absent()
          : Value(context),
      confidence: confidence == null && nullToAbsent
          ? const Value.absent()
          : Value(confidence),
    );
  }

  factory OcrEntityRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return OcrEntityRow(
      id: serializer.fromJson<int>(json['id']),
      docId: serializer.fromJson<int>(json['docId']),
      pageNo: serializer.fromJson<int?>(json['pageNo']),
      kind: serializer.fromJson<String>(json['kind']),
      value: serializer.fromJson<String>(json['value']),
      normalized: serializer.fromJson<String?>(json['normalized']),
      context: serializer.fromJson<String?>(json['context']),
      confidence: serializer.fromJson<double?>(json['confidence']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'docId': serializer.toJson<int>(docId),
      'pageNo': serializer.toJson<int?>(pageNo),
      'kind': serializer.toJson<String>(kind),
      'value': serializer.toJson<String>(value),
      'normalized': serializer.toJson<String?>(normalized),
      'context': serializer.toJson<String?>(context),
      'confidence': serializer.toJson<double?>(confidence),
    };
  }

  OcrEntityRow copyWith({
    int? id,
    int? docId,
    Value<int?> pageNo = const Value.absent(),
    String? kind,
    String? value,
    Value<String?> normalized = const Value.absent(),
    Value<String?> context = const Value.absent(),
    Value<double?> confidence = const Value.absent(),
  }) => OcrEntityRow(
    id: id ?? this.id,
    docId: docId ?? this.docId,
    pageNo: pageNo.present ? pageNo.value : this.pageNo,
    kind: kind ?? this.kind,
    value: value ?? this.value,
    normalized: normalized.present ? normalized.value : this.normalized,
    context: context.present ? context.value : this.context,
    confidence: confidence.present ? confidence.value : this.confidence,
  );
  OcrEntityRow copyWithCompanion(OcrEntitiesCompanion data) {
    return OcrEntityRow(
      id: data.id.present ? data.id.value : this.id,
      docId: data.docId.present ? data.docId.value : this.docId,
      pageNo: data.pageNo.present ? data.pageNo.value : this.pageNo,
      kind: data.kind.present ? data.kind.value : this.kind,
      value: data.value.present ? data.value.value : this.value,
      normalized: data.normalized.present
          ? data.normalized.value
          : this.normalized,
      context: data.context.present ? data.context.value : this.context,
      confidence: data.confidence.present
          ? data.confidence.value
          : this.confidence,
    );
  }

  @override
  String toString() {
    return (StringBuffer('OcrEntityRow(')
          ..write('id: $id, ')
          ..write('docId: $docId, ')
          ..write('pageNo: $pageNo, ')
          ..write('kind: $kind, ')
          ..write('value: $value, ')
          ..write('normalized: $normalized, ')
          ..write('context: $context, ')
          ..write('confidence: $confidence')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    docId,
    pageNo,
    kind,
    value,
    normalized,
    context,
    confidence,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is OcrEntityRow &&
          other.id == this.id &&
          other.docId == this.docId &&
          other.pageNo == this.pageNo &&
          other.kind == this.kind &&
          other.value == this.value &&
          other.normalized == this.normalized &&
          other.context == this.context &&
          other.confidence == this.confidence);
}

class OcrEntitiesCompanion extends UpdateCompanion<OcrEntityRow> {
  final Value<int> id;
  final Value<int> docId;
  final Value<int?> pageNo;
  final Value<String> kind;
  final Value<String> value;
  final Value<String?> normalized;
  final Value<String?> context;
  final Value<double?> confidence;
  const OcrEntitiesCompanion({
    this.id = const Value.absent(),
    this.docId = const Value.absent(),
    this.pageNo = const Value.absent(),
    this.kind = const Value.absent(),
    this.value = const Value.absent(),
    this.normalized = const Value.absent(),
    this.context = const Value.absent(),
    this.confidence = const Value.absent(),
  });
  OcrEntitiesCompanion.insert({
    this.id = const Value.absent(),
    required int docId,
    this.pageNo = const Value.absent(),
    required String kind,
    required String value,
    this.normalized = const Value.absent(),
    this.context = const Value.absent(),
    this.confidence = const Value.absent(),
  }) : docId = Value(docId),
       kind = Value(kind),
       value = Value(value);
  static Insertable<OcrEntityRow> custom({
    Expression<int>? id,
    Expression<int>? docId,
    Expression<int>? pageNo,
    Expression<String>? kind,
    Expression<String>? value,
    Expression<String>? normalized,
    Expression<String>? context,
    Expression<double>? confidence,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (docId != null) 'doc_id': docId,
      if (pageNo != null) 'page_no': pageNo,
      if (kind != null) 'kind': kind,
      if (value != null) 'value': value,
      if (normalized != null) 'normalized': normalized,
      if (context != null) 'context': context,
      if (confidence != null) 'confidence': confidence,
    });
  }

  OcrEntitiesCompanion copyWith({
    Value<int>? id,
    Value<int>? docId,
    Value<int?>? pageNo,
    Value<String>? kind,
    Value<String>? value,
    Value<String?>? normalized,
    Value<String?>? context,
    Value<double?>? confidence,
  }) {
    return OcrEntitiesCompanion(
      id: id ?? this.id,
      docId: docId ?? this.docId,
      pageNo: pageNo ?? this.pageNo,
      kind: kind ?? this.kind,
      value: value ?? this.value,
      normalized: normalized ?? this.normalized,
      context: context ?? this.context,
      confidence: confidence ?? this.confidence,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (docId.present) {
      map['doc_id'] = Variable<int>(docId.value);
    }
    if (pageNo.present) {
      map['page_no'] = Variable<int>(pageNo.value);
    }
    if (kind.present) {
      map['kind'] = Variable<String>(kind.value);
    }
    if (value.present) {
      map['value'] = Variable<String>(value.value);
    }
    if (normalized.present) {
      map['normalized'] = Variable<String>(normalized.value);
    }
    if (context.present) {
      map['context'] = Variable<String>(context.value);
    }
    if (confidence.present) {
      map['confidence'] = Variable<double>(confidence.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('OcrEntitiesCompanion(')
          ..write('id: $id, ')
          ..write('docId: $docId, ')
          ..write('pageNo: $pageNo, ')
          ..write('kind: $kind, ')
          ..write('value: $value, ')
          ..write('normalized: $normalized, ')
          ..write('context: $context, ')
          ..write('confidence: $confidence')
          ..write(')'))
        .toString();
  }
}

class $RecentFileEntriesTable extends RecentFileEntries
    with TableInfo<$RecentFileEntriesTable, RecentFile> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $RecentFileEntriesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
    'id',
    aliasedName,
    false,
    hasAutoIncrement: true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'PRIMARY KEY AUTOINCREMENT',
    ),
  );
  static const VerificationMeta _pathMeta = const VerificationMeta('path');
  @override
  late final GeneratedColumn<String> path = GeneratedColumn<String>(
    'path',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
    defaultConstraints: GeneratedColumn.constraintIsAlways('UNIQUE'),
  );
  static const VerificationMeta _nameMeta = const VerificationMeta('name');
  @override
  late final GeneratedColumn<String> name = GeneratedColumn<String>(
    'name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _sizeBytesMeta = const VerificationMeta(
    'sizeBytes',
  );
  @override
  late final GeneratedColumn<int> sizeBytes = GeneratedColumn<int>(
    'size_bytes',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _kindMeta = const VerificationMeta('kind');
  @override
  late final GeneratedColumn<String> kind = GeneratedColumn<String>(
    'kind',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _addedAtMeta = const VerificationMeta(
    'addedAt',
  );
  @override
  late final GeneratedColumn<int> addedAt = GeneratedColumn<int>(
    'added_at',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    path,
    name,
    sizeBytes,
    kind,
    addedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'recent_files';
  @override
  VerificationContext validateIntegrity(
    Insertable<RecentFile> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('path')) {
      context.handle(
        _pathMeta,
        path.isAcceptableOrUnknown(data['path']!, _pathMeta),
      );
    } else if (isInserting) {
      context.missing(_pathMeta);
    }
    if (data.containsKey('name')) {
      context.handle(
        _nameMeta,
        name.isAcceptableOrUnknown(data['name']!, _nameMeta),
      );
    } else if (isInserting) {
      context.missing(_nameMeta);
    }
    if (data.containsKey('size_bytes')) {
      context.handle(
        _sizeBytesMeta,
        sizeBytes.isAcceptableOrUnknown(data['size_bytes']!, _sizeBytesMeta),
      );
    }
    if (data.containsKey('kind')) {
      context.handle(
        _kindMeta,
        kind.isAcceptableOrUnknown(data['kind']!, _kindMeta),
      );
    } else if (isInserting) {
      context.missing(_kindMeta);
    }
    if (data.containsKey('added_at')) {
      context.handle(
        _addedAtMeta,
        addedAt.isAcceptableOrUnknown(data['added_at']!, _addedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_addedAtMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  RecentFile map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return RecentFile(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}id'],
      )!,
      path: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}path'],
      )!,
      name: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}name'],
      )!,
      sizeBytes: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}size_bytes'],
      )!,
      kind: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}kind'],
      )!,
      addedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}added_at'],
      )!,
    );
  }

  @override
  $RecentFileEntriesTable createAlias(String alias) {
    return $RecentFileEntriesTable(attachedDatabase, alias);
  }
}

class RecentFile extends DataClass implements Insertable<RecentFile> {
  final int id;
  final String path;
  final String name;
  final int sizeBytes;

  /// Ключ вида файла (`dashboard.kind.pdf`, `dashboard.kind.image`, ...).
  final String kind;
  final int addedAt;
  const RecentFile({
    required this.id,
    required this.path,
    required this.name,
    required this.sizeBytes,
    required this.kind,
    required this.addedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['path'] = Variable<String>(path);
    map['name'] = Variable<String>(name);
    map['size_bytes'] = Variable<int>(sizeBytes);
    map['kind'] = Variable<String>(kind);
    map['added_at'] = Variable<int>(addedAt);
    return map;
  }

  RecentFileEntriesCompanion toCompanion(bool nullToAbsent) {
    return RecentFileEntriesCompanion(
      id: Value(id),
      path: Value(path),
      name: Value(name),
      sizeBytes: Value(sizeBytes),
      kind: Value(kind),
      addedAt: Value(addedAt),
    );
  }

  factory RecentFile.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return RecentFile(
      id: serializer.fromJson<int>(json['id']),
      path: serializer.fromJson<String>(json['path']),
      name: serializer.fromJson<String>(json['name']),
      sizeBytes: serializer.fromJson<int>(json['sizeBytes']),
      kind: serializer.fromJson<String>(json['kind']),
      addedAt: serializer.fromJson<int>(json['addedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'path': serializer.toJson<String>(path),
      'name': serializer.toJson<String>(name),
      'sizeBytes': serializer.toJson<int>(sizeBytes),
      'kind': serializer.toJson<String>(kind),
      'addedAt': serializer.toJson<int>(addedAt),
    };
  }

  RecentFile copyWith({
    int? id,
    String? path,
    String? name,
    int? sizeBytes,
    String? kind,
    int? addedAt,
  }) => RecentFile(
    id: id ?? this.id,
    path: path ?? this.path,
    name: name ?? this.name,
    sizeBytes: sizeBytes ?? this.sizeBytes,
    kind: kind ?? this.kind,
    addedAt: addedAt ?? this.addedAt,
  );
  RecentFile copyWithCompanion(RecentFileEntriesCompanion data) {
    return RecentFile(
      id: data.id.present ? data.id.value : this.id,
      path: data.path.present ? data.path.value : this.path,
      name: data.name.present ? data.name.value : this.name,
      sizeBytes: data.sizeBytes.present ? data.sizeBytes.value : this.sizeBytes,
      kind: data.kind.present ? data.kind.value : this.kind,
      addedAt: data.addedAt.present ? data.addedAt.value : this.addedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('RecentFile(')
          ..write('id: $id, ')
          ..write('path: $path, ')
          ..write('name: $name, ')
          ..write('sizeBytes: $sizeBytes, ')
          ..write('kind: $kind, ')
          ..write('addedAt: $addedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(id, path, name, sizeBytes, kind, addedAt);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is RecentFile &&
          other.id == this.id &&
          other.path == this.path &&
          other.name == this.name &&
          other.sizeBytes == this.sizeBytes &&
          other.kind == this.kind &&
          other.addedAt == this.addedAt);
}

class RecentFileEntriesCompanion extends UpdateCompanion<RecentFile> {
  final Value<int> id;
  final Value<String> path;
  final Value<String> name;
  final Value<int> sizeBytes;
  final Value<String> kind;
  final Value<int> addedAt;
  const RecentFileEntriesCompanion({
    this.id = const Value.absent(),
    this.path = const Value.absent(),
    this.name = const Value.absent(),
    this.sizeBytes = const Value.absent(),
    this.kind = const Value.absent(),
    this.addedAt = const Value.absent(),
  });
  RecentFileEntriesCompanion.insert({
    this.id = const Value.absent(),
    required String path,
    required String name,
    this.sizeBytes = const Value.absent(),
    required String kind,
    required int addedAt,
  }) : path = Value(path),
       name = Value(name),
       kind = Value(kind),
       addedAt = Value(addedAt);
  static Insertable<RecentFile> custom({
    Expression<int>? id,
    Expression<String>? path,
    Expression<String>? name,
    Expression<int>? sizeBytes,
    Expression<String>? kind,
    Expression<int>? addedAt,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (path != null) 'path': path,
      if (name != null) 'name': name,
      if (sizeBytes != null) 'size_bytes': sizeBytes,
      if (kind != null) 'kind': kind,
      if (addedAt != null) 'added_at': addedAt,
    });
  }

  RecentFileEntriesCompanion copyWith({
    Value<int>? id,
    Value<String>? path,
    Value<String>? name,
    Value<int>? sizeBytes,
    Value<String>? kind,
    Value<int>? addedAt,
  }) {
    return RecentFileEntriesCompanion(
      id: id ?? this.id,
      path: path ?? this.path,
      name: name ?? this.name,
      sizeBytes: sizeBytes ?? this.sizeBytes,
      kind: kind ?? this.kind,
      addedAt: addedAt ?? this.addedAt,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (path.present) {
      map['path'] = Variable<String>(path.value);
    }
    if (name.present) {
      map['name'] = Variable<String>(name.value);
    }
    if (sizeBytes.present) {
      map['size_bytes'] = Variable<int>(sizeBytes.value);
    }
    if (kind.present) {
      map['kind'] = Variable<String>(kind.value);
    }
    if (addedAt.present) {
      map['added_at'] = Variable<int>(addedAt.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('RecentFileEntriesCompanion(')
          ..write('id: $id, ')
          ..write('path: $path, ')
          ..write('name: $name, ')
          ..write('sizeBytes: $sizeBytes, ')
          ..write('kind: $kind, ')
          ..write('addedAt: $addedAt')
          ..write(')'))
        .toString();
  }
}

abstract class _$AppDatabase extends GeneratedDatabase {
  _$AppDatabase(QueryExecutor e) : super(e);
  $AppDatabaseManager get managers => $AppDatabaseManager(this);
  late final $SettingsEntriesTable settingsEntries = $SettingsEntriesTable(
    this,
  );
  late final $PipelinesTable pipelines = $PipelinesTable(this);
  late final $CompressionProfilesTable compressionProfiles =
      $CompressionProfilesTable(this);
  late final $JobsTable jobs = $JobsTable(this);
  late final $JobLogsTable jobLogs = $JobLogsTable(this);
  late final $FileHashesTable fileHashes = $FileHashesTable(this);
  late final $WatchFoldersTable watchFolders = $WatchFoldersTable(this);
  late final $SecureCardsTable secureCards = $SecureCardsTable(this);
  late final $AuditLogsTable auditLogs = $AuditLogsTable(this);
  late final $OcrDocumentsTable ocrDocuments = $OcrDocumentsTable(this);
  late final $OcrPagesTable ocrPages = $OcrPagesTable(this);
  late final $OcrBlocksTable ocrBlocks = $OcrBlocksTable(this);
  late final $OcrEntitiesTable ocrEntities = $OcrEntitiesTable(this);
  late final $RecentFileEntriesTable recentFileEntries =
      $RecentFileEntriesTable(this);
  @override
  Iterable<TableInfo<Table, Object?>> get allTables =>
      allSchemaEntities.whereType<TableInfo<Table, Object?>>();
  @override
  List<DatabaseSchemaEntity> get allSchemaEntities => [
    settingsEntries,
    pipelines,
    compressionProfiles,
    jobs,
    jobLogs,
    fileHashes,
    watchFolders,
    secureCards,
    auditLogs,
    ocrDocuments,
    ocrPages,
    ocrBlocks,
    ocrEntities,
    recentFileEntries,
  ];
  @override
  StreamQueryUpdateRules get streamUpdateRules => const StreamQueryUpdateRules([
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'pipelines',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('jobs', kind: UpdateKind.update)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'jobs',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('job_logs', kind: UpdateKind.delete)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'pipelines',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('watch_folders', kind: UpdateKind.delete)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'ocr_documents',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('ocr_pages', kind: UpdateKind.delete)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'ocr_documents',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('ocr_blocks', kind: UpdateKind.delete)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'ocr_documents',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('ocr_entities', kind: UpdateKind.delete)],
    ),
  ]);
}

typedef $$SettingsEntriesTableCreateCompanionBuilder =
    SettingsEntriesCompanion Function({
      required String key,
      required String value,
      required int updatedAt,
      Value<int> rowid,
    });
typedef $$SettingsEntriesTableUpdateCompanionBuilder =
    SettingsEntriesCompanion Function({
      Value<String> key,
      Value<String> value,
      Value<int> updatedAt,
      Value<int> rowid,
    });

class $$SettingsEntriesTableFilterComposer
    extends Composer<_$AppDatabase, $SettingsEntriesTable> {
  $$SettingsEntriesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get key => $composableBuilder(
    column: $table.key,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get value => $composableBuilder(
    column: $table.value,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnFilters(column),
  );
}

class $$SettingsEntriesTableOrderingComposer
    extends Composer<_$AppDatabase, $SettingsEntriesTable> {
  $$SettingsEntriesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get key => $composableBuilder(
    column: $table.key,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get value => $composableBuilder(
    column: $table.value,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$SettingsEntriesTableAnnotationComposer
    extends Composer<_$AppDatabase, $SettingsEntriesTable> {
  $$SettingsEntriesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get key =>
      $composableBuilder(column: $table.key, builder: (column) => column);

  GeneratedColumn<String> get value =>
      $composableBuilder(column: $table.value, builder: (column) => column);

  GeneratedColumn<int> get updatedAt =>
      $composableBuilder(column: $table.updatedAt, builder: (column) => column);
}

class $$SettingsEntriesTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $SettingsEntriesTable,
          SettingEntry,
          $$SettingsEntriesTableFilterComposer,
          $$SettingsEntriesTableOrderingComposer,
          $$SettingsEntriesTableAnnotationComposer,
          $$SettingsEntriesTableCreateCompanionBuilder,
          $$SettingsEntriesTableUpdateCompanionBuilder,
          (
            SettingEntry,
            BaseReferences<_$AppDatabase, $SettingsEntriesTable, SettingEntry>,
          ),
          SettingEntry,
          PrefetchHooks Function()
        > {
  $$SettingsEntriesTableTableManager(
    _$AppDatabase db,
    $SettingsEntriesTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$SettingsEntriesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$SettingsEntriesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$SettingsEntriesTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<String> key = const Value.absent(),
                Value<String> value = const Value.absent(),
                Value<int> updatedAt = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => SettingsEntriesCompanion(
                key: key,
                value: value,
                updatedAt: updatedAt,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String key,
                required String value,
                required int updatedAt,
                Value<int> rowid = const Value.absent(),
              }) => SettingsEntriesCompanion.insert(
                key: key,
                value: value,
                updatedAt: updatedAt,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$SettingsEntriesTable, SettingEntry>(table),
                  BaseReferences<
                    _$AppDatabase,
                    $SettingsEntriesTable,
                    SettingEntry
                  >(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$SettingsEntriesTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $SettingsEntriesTable,
      SettingEntry,
      $$SettingsEntriesTableFilterComposer,
      $$SettingsEntriesTableOrderingComposer,
      $$SettingsEntriesTableAnnotationComposer,
      $$SettingsEntriesTableCreateCompanionBuilder,
      $$SettingsEntriesTableUpdateCompanionBuilder,
      (
        SettingEntry,
        BaseReferences<_$AppDatabase, $SettingsEntriesTable, SettingEntry>,
      ),
      SettingEntry,
      PrefetchHooks Function()
    >;
typedef $$PipelinesTableCreateCompanionBuilder = PipelinesCompanion Function({
  required String id,
  required String name,
  Value<String> description,
  Value<int> version,
  required String graphJson,
  Value<bool> isFavorite,
  required int createdAt,
  required int updatedAt,
  Value<int> rowid,
});
typedef $$PipelinesTableUpdateCompanionBuilder = PipelinesCompanion Function({
  Value<String> id,
  Value<String> name,
  Value<String> description,
  Value<int> version,
  Value<String> graphJson,
  Value<bool> isFavorite,
  Value<int> createdAt,
  Value<int> updatedAt,
  Value<int> rowid,
});

final class $$PipelinesTableReferences
    extends BaseReferences<_$AppDatabase, $PipelinesTable, Pipeline> {
  $$PipelinesTableReferences(super.$_db, super.$_table, super.$_typedResult);

  static MultiTypedResultKey<$JobsTable, List<Job>> _jobsRefsTable(
    _$AppDatabase db,
  ) => MultiTypedResultKey.fromTable(
    db.jobs,
    aliasName: 'pipelines__id__jobs__pipeline_id',
  );

  $$JobsTableProcessedTableManager get jobsRefs {
    final manager = $$JobsTableTableManager(
      $_db,
      $_db.jobs,
    ).filter((f) => f.pipelineId.id.sqlEquals($_itemColumn<String>('id')!));

    final cache = $_typedResult.readTableOrNull(_jobsRefsTable($_db));
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: cache),
    );
  }

  static MultiTypedResultKey<$WatchFoldersTable, List<WatchFolder>>
  _watchFoldersRefsTable(_$AppDatabase db) => MultiTypedResultKey.fromTable(
    db.watchFolders,
    aliasName: 'pipelines__id__watch_folders__pipeline_id',
  );

  $$WatchFoldersTableProcessedTableManager get watchFoldersRefs {
    final manager = $$WatchFoldersTableTableManager(
      $_db,
      $_db.watchFolders,
    ).filter((f) => f.pipelineId.id.sqlEquals($_itemColumn<String>('id')!));

    final cache = $_typedResult.readTableOrNull(_watchFoldersRefsTable($_db));
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: cache),
    );
  }
}

class $$PipelinesTableFilterComposer
    extends Composer<_$AppDatabase, $PipelinesTable> {
  $$PipelinesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get description => $composableBuilder(
    column: $table.description,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get version => $composableBuilder(
    column: $table.version,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get graphJson => $composableBuilder(
    column: $table.graphJson,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get isFavorite => $composableBuilder(
    column: $table.isFavorite,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnFilters(column),
  );

  Expression<bool> jobsRefs(
    Expression<bool> Function($$JobsTableFilterComposer f) f,
  ) {
    final $$JobsTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.jobs,
      getReferencedColumn: (t) => t.pipelineId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$JobsTableFilterComposer(
            $db: $db,
            $table: $db.jobs,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }

  Expression<bool> watchFoldersRefs(
    Expression<bool> Function($$WatchFoldersTableFilterComposer f) f,
  ) {
    final $$WatchFoldersTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.watchFolders,
      getReferencedColumn: (t) => t.pipelineId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$WatchFoldersTableFilterComposer(
            $db: $db,
            $table: $db.watchFolders,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }
}

class $$PipelinesTableOrderingComposer
    extends Composer<_$AppDatabase, $PipelinesTable> {
  $$PipelinesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get description => $composableBuilder(
    column: $table.description,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get version => $composableBuilder(
    column: $table.version,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get graphJson => $composableBuilder(
    column: $table.graphJson,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get isFavorite => $composableBuilder(
    column: $table.isFavorite,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$PipelinesTableAnnotationComposer
    extends Composer<_$AppDatabase, $PipelinesTable> {
  $$PipelinesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get name =>
      $composableBuilder(column: $table.name, builder: (column) => column);

  GeneratedColumn<String> get description => $composableBuilder(
    column: $table.description,
    builder: (column) => column,
  );

  GeneratedColumn<int> get version =>
      $composableBuilder(column: $table.version, builder: (column) => column);

  GeneratedColumn<String> get graphJson =>
      $composableBuilder(column: $table.graphJson, builder: (column) => column);

  GeneratedColumn<bool> get isFavorite => $composableBuilder(
    column: $table.isFavorite,
    builder: (column) => column,
  );

  GeneratedColumn<int> get createdAt =>
      $composableBuilder(column: $table.createdAt, builder: (column) => column);

  GeneratedColumn<int> get updatedAt =>
      $composableBuilder(column: $table.updatedAt, builder: (column) => column);

  Expression<T> jobsRefs<T extends Object>(
    Expression<T> Function($$JobsTableAnnotationComposer a) f,
  ) {
    final $$JobsTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.jobs,
      getReferencedColumn: (t) => t.pipelineId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$JobsTableAnnotationComposer(
            $db: $db,
            $table: $db.jobs,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }

  Expression<T> watchFoldersRefs<T extends Object>(
    Expression<T> Function($$WatchFoldersTableAnnotationComposer a) f,
  ) {
    final $$WatchFoldersTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.watchFolders,
      getReferencedColumn: (t) => t.pipelineId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$WatchFoldersTableAnnotationComposer(
            $db: $db,
            $table: $db.watchFolders,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }
}

class $$PipelinesTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $PipelinesTable,
          Pipeline,
          $$PipelinesTableFilterComposer,
          $$PipelinesTableOrderingComposer,
          $$PipelinesTableAnnotationComposer,
          $$PipelinesTableCreateCompanionBuilder,
          $$PipelinesTableUpdateCompanionBuilder,
          (Pipeline, $$PipelinesTableReferences),
          Pipeline,
          PrefetchHooks Function({bool jobsRefs, bool watchFoldersRefs})
        > {
  $$PipelinesTableTableManager(_$AppDatabase db, $PipelinesTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$PipelinesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$PipelinesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$PipelinesTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<String> id = const Value.absent(),
                Value<String> name = const Value.absent(),
                Value<String> description = const Value.absent(),
                Value<int> version = const Value.absent(),
                Value<String> graphJson = const Value.absent(),
                Value<bool> isFavorite = const Value.absent(),
                Value<int> createdAt = const Value.absent(),
                Value<int> updatedAt = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => PipelinesCompanion(
                id: id,
                name: name,
                description: description,
                version: version,
                graphJson: graphJson,
                isFavorite: isFavorite,
                createdAt: createdAt,
                updatedAt: updatedAt,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String id,
                required String name,
                Value<String> description = const Value.absent(),
                Value<int> version = const Value.absent(),
                required String graphJson,
                Value<bool> isFavorite = const Value.absent(),
                required int createdAt,
                required int updatedAt,
                Value<int> rowid = const Value.absent(),
              }) => PipelinesCompanion.insert(
                id: id,
                name: name,
                description: description,
                version: version,
                graphJson: graphJson,
                isFavorite: isFavorite,
                createdAt: createdAt,
                updatedAt: updatedAt,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$PipelinesTable, Pipeline>(table),
                  $$PipelinesTableReferences(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback:
              ({jobsRefs = false, watchFoldersRefs = false}) {
                return PrefetchHooks(
                  db: db,
                  explicitlyWatchedTables: [
                    if (jobsRefs) db.jobs,
                    if (watchFoldersRefs) db.watchFolders,
                  ],
                  addJoins: null,
                  getPrefetchedDataCallback: (items) async {
                    return [
                      if (jobsRefs)
                        await $_getPrefetchedDataByColumns<
                          Pipeline,
                          $PipelinesTable,
                          Job,
                          $JobsTable
                        >(
                          currentTable: table,
                          referencedTable: $$PipelinesTableReferences
                              ._jobsRefsTable(db),
                          managerFromTypedResult: (p0) =>
                              $$PipelinesTableReferences(
                                db,
                                table,
                                p0,
                              ).jobsRefs,
                          currentColumn: 'id',
                          referencedColumn: 'pipeline_id',
                          typedResults: items,
                        ),
                      if (watchFoldersRefs)
                        await $_getPrefetchedDataByColumns<
                          Pipeline,
                          $PipelinesTable,
                          WatchFolder,
                          $WatchFoldersTable
                        >(
                          currentTable: table,
                          referencedTable: $$PipelinesTableReferences
                              ._watchFoldersRefsTable(db),
                          managerFromTypedResult: (p0) =>
                              $$PipelinesTableReferences(
                                db,
                                table,
                                p0,
                              ).watchFoldersRefs,
                          currentColumn: 'id',
                          referencedColumn: 'pipeline_id',
                          typedResults: items,
                        ),
                    ];
                  },
                );
              },
        ),
      );
}

typedef $$PipelinesTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $PipelinesTable,
      Pipeline,
      $$PipelinesTableFilterComposer,
      $$PipelinesTableOrderingComposer,
      $$PipelinesTableAnnotationComposer,
      $$PipelinesTableCreateCompanionBuilder,
      $$PipelinesTableUpdateCompanionBuilder,
      (Pipeline, $$PipelinesTableReferences),
      Pipeline,
      PrefetchHooks Function({bool jobsRefs, bool watchFoldersRefs})
    >;
typedef $$CompressionProfilesTableCreateCompanionBuilder =
    CompressionProfilesCompanion Function({
      required String id,
      required String name,
      required String kind,
      required String paramsJson,
      Value<bool> isBuiltin,
      required int createdAt,
      Value<int> rowid,
    });
typedef $$CompressionProfilesTableUpdateCompanionBuilder =
    CompressionProfilesCompanion Function({
      Value<String> id,
      Value<String> name,
      Value<String> kind,
      Value<String> paramsJson,
      Value<bool> isBuiltin,
      Value<int> createdAt,
      Value<int> rowid,
    });

class $$CompressionProfilesTableFilterComposer
    extends Composer<_$AppDatabase, $CompressionProfilesTable> {
  $$CompressionProfilesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get kind => $composableBuilder(
    column: $table.kind,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get paramsJson => $composableBuilder(
    column: $table.paramsJson,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get isBuiltin => $composableBuilder(
    column: $table.isBuiltin,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnFilters(column),
  );
}

class $$CompressionProfilesTableOrderingComposer
    extends Composer<_$AppDatabase, $CompressionProfilesTable> {
  $$CompressionProfilesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get kind => $composableBuilder(
    column: $table.kind,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get paramsJson => $composableBuilder(
    column: $table.paramsJson,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get isBuiltin => $composableBuilder(
    column: $table.isBuiltin,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$CompressionProfilesTableAnnotationComposer
    extends Composer<_$AppDatabase, $CompressionProfilesTable> {
  $$CompressionProfilesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get name =>
      $composableBuilder(column: $table.name, builder: (column) => column);

  GeneratedColumn<String> get kind =>
      $composableBuilder(column: $table.kind, builder: (column) => column);

  GeneratedColumn<String> get paramsJson => $composableBuilder(
    column: $table.paramsJson,
    builder: (column) => column,
  );

  GeneratedColumn<bool> get isBuiltin =>
      $composableBuilder(column: $table.isBuiltin, builder: (column) => column);

  GeneratedColumn<int> get createdAt =>
      $composableBuilder(column: $table.createdAt, builder: (column) => column);
}

class $$CompressionProfilesTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $CompressionProfilesTable,
          CompressionProfile,
          $$CompressionProfilesTableFilterComposer,
          $$CompressionProfilesTableOrderingComposer,
          $$CompressionProfilesTableAnnotationComposer,
          $$CompressionProfilesTableCreateCompanionBuilder,
          $$CompressionProfilesTableUpdateCompanionBuilder,
          (
            CompressionProfile,
            BaseReferences<
              _$AppDatabase,
              $CompressionProfilesTable,
              CompressionProfile
            >,
          ),
          CompressionProfile,
          PrefetchHooks Function()
        > {
  $$CompressionProfilesTableTableManager(
    _$AppDatabase db,
    $CompressionProfilesTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$CompressionProfilesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$CompressionProfilesTableOrderingComposer(
                $db: db,
                $table: table,
              ),
          createComputedFieldComposer: () =>
              $$CompressionProfilesTableAnnotationComposer(
                $db: db,
                $table: table,
              ),
          updateCompanionCallback:
              ({
                Value<String> id = const Value.absent(),
                Value<String> name = const Value.absent(),
                Value<String> kind = const Value.absent(),
                Value<String> paramsJson = const Value.absent(),
                Value<bool> isBuiltin = const Value.absent(),
                Value<int> createdAt = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => CompressionProfilesCompanion(
                id: id,
                name: name,
                kind: kind,
                paramsJson: paramsJson,
                isBuiltin: isBuiltin,
                createdAt: createdAt,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String id,
                required String name,
                required String kind,
                required String paramsJson,
                Value<bool> isBuiltin = const Value.absent(),
                required int createdAt,
                Value<int> rowid = const Value.absent(),
              }) => CompressionProfilesCompanion.insert(
                id: id,
                name: name,
                kind: kind,
                paramsJson: paramsJson,
                isBuiltin: isBuiltin,
                createdAt: createdAt,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$CompressionProfilesTable, CompressionProfile>(
                    table,
                  ),
                  BaseReferences<
                    _$AppDatabase,
                    $CompressionProfilesTable,
                    CompressionProfile
                  >(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$CompressionProfilesTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $CompressionProfilesTable,
      CompressionProfile,
      $$CompressionProfilesTableFilterComposer,
      $$CompressionProfilesTableOrderingComposer,
      $$CompressionProfilesTableAnnotationComposer,
      $$CompressionProfilesTableCreateCompanionBuilder,
      $$CompressionProfilesTableUpdateCompanionBuilder,
      (
        CompressionProfile,
        BaseReferences<
          _$AppDatabase,
          $CompressionProfilesTable,
          CompressionProfile
        >,
      ),
      CompressionProfile,
      PrefetchHooks Function()
    >;
typedef $$JobsTableCreateCompanionBuilder = JobsCompanion Function({
  required String id,
  required String kind,
  Value<String?> pipelineId,
  Value<String> status,
  Value<int> priority,
  Value<double> progress,
  Value<String?> stage,
  required String inputJson,
  Value<String?> outputJson,
  Value<String?> error,
  required int createdAt,
  Value<int?> startedAt,
  Value<int?> finishedAt,
  Value<int?> durationMs,
  Value<int?> bytesIn,
  Value<int?> bytesOut,
  Value<int> rowid,
});
typedef $$JobsTableUpdateCompanionBuilder = JobsCompanion Function({
  Value<String> id,
  Value<String> kind,
  Value<String?> pipelineId,
  Value<String> status,
  Value<int> priority,
  Value<double> progress,
  Value<String?> stage,
  Value<String> inputJson,
  Value<String?> outputJson,
  Value<String?> error,
  Value<int> createdAt,
  Value<int?> startedAt,
  Value<int?> finishedAt,
  Value<int?> durationMs,
  Value<int?> bytesIn,
  Value<int?> bytesOut,
  Value<int> rowid,
});

final class $$JobsTableReferences
    extends BaseReferences<_$AppDatabase, $JobsTable, Job> {
  $$JobsTableReferences(super.$_db, super.$_table, super.$_typedResult);

  static $PipelinesTable _pipelineIdTable(_$AppDatabase db) =>
      db.pipelines.createAlias('jobs__pipeline_id__pipelines__id');

  $$PipelinesTableProcessedTableManager? get pipelineId {
    final $_column = $_itemColumn<String>('pipeline_id');
    if ($_column == null) return null;
    final manager = $$PipelinesTableTableManager(
      $_db,
      $_db.pipelines,
    ).filter((f) => f.id.sqlEquals($_column));
    final item = $_typedResult.readTableOrNull(_pipelineIdTable($_db));
    if (item == null) return manager;
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: [item]),
    );
  }

  static MultiTypedResultKey<$JobLogsTable, List<JobLog>> _jobLogsRefsTable(
    _$AppDatabase db,
  ) => MultiTypedResultKey.fromTable(
    db.jobLogs,
    aliasName: 'jobs__id__job_logs__job_id',
  );

  $$JobLogsTableProcessedTableManager get jobLogsRefs {
    final manager = $$JobLogsTableTableManager(
      $_db,
      $_db.jobLogs,
    ).filter((f) => f.jobId.id.sqlEquals($_itemColumn<String>('id')!));

    final cache = $_typedResult.readTableOrNull(_jobLogsRefsTable($_db));
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: cache),
    );
  }
}

class $$JobsTableFilterComposer extends Composer<_$AppDatabase, $JobsTable> {
  $$JobsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get kind => $composableBuilder(
    column: $table.kind,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get status => $composableBuilder(
    column: $table.status,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get priority => $composableBuilder(
    column: $table.priority,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<double> get progress => $composableBuilder(
    column: $table.progress,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get stage => $composableBuilder(
    column: $table.stage,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get inputJson => $composableBuilder(
    column: $table.inputJson,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get outputJson => $composableBuilder(
    column: $table.outputJson,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get error => $composableBuilder(
    column: $table.error,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get startedAt => $composableBuilder(
    column: $table.startedAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get finishedAt => $composableBuilder(
    column: $table.finishedAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get durationMs => $composableBuilder(
    column: $table.durationMs,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get bytesIn => $composableBuilder(
    column: $table.bytesIn,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get bytesOut => $composableBuilder(
    column: $table.bytesOut,
    builder: (column) => ColumnFilters(column),
  );

  $$PipelinesTableFilterComposer get pipelineId {
    final $$PipelinesTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.pipelineId,
      referencedTable: $db.pipelines,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$PipelinesTableFilterComposer(
            $db: $db,
            $table: $db.pipelines,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }

  Expression<bool> jobLogsRefs(
    Expression<bool> Function($$JobLogsTableFilterComposer f) f,
  ) {
    final $$JobLogsTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.jobLogs,
      getReferencedColumn: (t) => t.jobId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$JobLogsTableFilterComposer(
            $db: $db,
            $table: $db.jobLogs,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }
}

class $$JobsTableOrderingComposer extends Composer<_$AppDatabase, $JobsTable> {
  $$JobsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get kind => $composableBuilder(
    column: $table.kind,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get status => $composableBuilder(
    column: $table.status,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get priority => $composableBuilder(
    column: $table.priority,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<double> get progress => $composableBuilder(
    column: $table.progress,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get stage => $composableBuilder(
    column: $table.stage,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get inputJson => $composableBuilder(
    column: $table.inputJson,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get outputJson => $composableBuilder(
    column: $table.outputJson,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get error => $composableBuilder(
    column: $table.error,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get startedAt => $composableBuilder(
    column: $table.startedAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get finishedAt => $composableBuilder(
    column: $table.finishedAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get durationMs => $composableBuilder(
    column: $table.durationMs,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get bytesIn => $composableBuilder(
    column: $table.bytesIn,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get bytesOut => $composableBuilder(
    column: $table.bytesOut,
    builder: (column) => ColumnOrderings(column),
  );

  $$PipelinesTableOrderingComposer get pipelineId {
    final $$PipelinesTableOrderingComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.pipelineId,
      referencedTable: $db.pipelines,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$PipelinesTableOrderingComposer(
            $db: $db,
            $table: $db.pipelines,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$JobsTableAnnotationComposer
    extends Composer<_$AppDatabase, $JobsTable> {
  $$JobsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get kind =>
      $composableBuilder(column: $table.kind, builder: (column) => column);

  GeneratedColumn<String> get status =>
      $composableBuilder(column: $table.status, builder: (column) => column);

  GeneratedColumn<int> get priority =>
      $composableBuilder(column: $table.priority, builder: (column) => column);

  GeneratedColumn<double> get progress =>
      $composableBuilder(column: $table.progress, builder: (column) => column);

  GeneratedColumn<String> get stage =>
      $composableBuilder(column: $table.stage, builder: (column) => column);

  GeneratedColumn<String> get inputJson =>
      $composableBuilder(column: $table.inputJson, builder: (column) => column);

  GeneratedColumn<String> get outputJson => $composableBuilder(
    column: $table.outputJson,
    builder: (column) => column,
  );

  GeneratedColumn<String> get error =>
      $composableBuilder(column: $table.error, builder: (column) => column);

  GeneratedColumn<int> get createdAt =>
      $composableBuilder(column: $table.createdAt, builder: (column) => column);

  GeneratedColumn<int> get startedAt =>
      $composableBuilder(column: $table.startedAt, builder: (column) => column);

  GeneratedColumn<int> get finishedAt => $composableBuilder(
    column: $table.finishedAt,
    builder: (column) => column,
  );

  GeneratedColumn<int> get durationMs => $composableBuilder(
    column: $table.durationMs,
    builder: (column) => column,
  );

  GeneratedColumn<int> get bytesIn =>
      $composableBuilder(column: $table.bytesIn, builder: (column) => column);

  GeneratedColumn<int> get bytesOut =>
      $composableBuilder(column: $table.bytesOut, builder: (column) => column);

  $$PipelinesTableAnnotationComposer get pipelineId {
    final $$PipelinesTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.pipelineId,
      referencedTable: $db.pipelines,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$PipelinesTableAnnotationComposer(
            $db: $db,
            $table: $db.pipelines,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }

  Expression<T> jobLogsRefs<T extends Object>(
    Expression<T> Function($$JobLogsTableAnnotationComposer a) f,
  ) {
    final $$JobLogsTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.jobLogs,
      getReferencedColumn: (t) => t.jobId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$JobLogsTableAnnotationComposer(
            $db: $db,
            $table: $db.jobLogs,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }
}

class $$JobsTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $JobsTable,
          Job,
          $$JobsTableFilterComposer,
          $$JobsTableOrderingComposer,
          $$JobsTableAnnotationComposer,
          $$JobsTableCreateCompanionBuilder,
          $$JobsTableUpdateCompanionBuilder,
          (Job, $$JobsTableReferences),
          Job,
          PrefetchHooks Function({bool pipelineId, bool jobLogsRefs})
        > {
  $$JobsTableTableManager(_$AppDatabase db, $JobsTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$JobsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$JobsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$JobsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<String> id = const Value.absent(),
                Value<String> kind = const Value.absent(),
                Value<String?> pipelineId = const Value.absent(),
                Value<String> status = const Value.absent(),
                Value<int> priority = const Value.absent(),
                Value<double> progress = const Value.absent(),
                Value<String?> stage = const Value.absent(),
                Value<String> inputJson = const Value.absent(),
                Value<String?> outputJson = const Value.absent(),
                Value<String?> error = const Value.absent(),
                Value<int> createdAt = const Value.absent(),
                Value<int?> startedAt = const Value.absent(),
                Value<int?> finishedAt = const Value.absent(),
                Value<int?> durationMs = const Value.absent(),
                Value<int?> bytesIn = const Value.absent(),
                Value<int?> bytesOut = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => JobsCompanion(
                id: id,
                kind: kind,
                pipelineId: pipelineId,
                status: status,
                priority: priority,
                progress: progress,
                stage: stage,
                inputJson: inputJson,
                outputJson: outputJson,
                error: error,
                createdAt: createdAt,
                startedAt: startedAt,
                finishedAt: finishedAt,
                durationMs: durationMs,
                bytesIn: bytesIn,
                bytesOut: bytesOut,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String id,
                required String kind,
                Value<String?> pipelineId = const Value.absent(),
                Value<String> status = const Value.absent(),
                Value<int> priority = const Value.absent(),
                Value<double> progress = const Value.absent(),
                Value<String?> stage = const Value.absent(),
                required String inputJson,
                Value<String?> outputJson = const Value.absent(),
                Value<String?> error = const Value.absent(),
                required int createdAt,
                Value<int?> startedAt = const Value.absent(),
                Value<int?> finishedAt = const Value.absent(),
                Value<int?> durationMs = const Value.absent(),
                Value<int?> bytesIn = const Value.absent(),
                Value<int?> bytesOut = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => JobsCompanion.insert(
                id: id,
                kind: kind,
                pipelineId: pipelineId,
                status: status,
                priority: priority,
                progress: progress,
                stage: stage,
                inputJson: inputJson,
                outputJson: outputJson,
                error: error,
                createdAt: createdAt,
                startedAt: startedAt,
                finishedAt: finishedAt,
                durationMs: durationMs,
                bytesIn: bytesIn,
                bytesOut: bytesOut,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$JobsTable, Job>(table),
                  $$JobsTableReferences(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: ({pipelineId = false, jobLogsRefs = false}) {
            return PrefetchHooks(
              db: db,
              explicitlyWatchedTables: [if (jobLogsRefs) db.jobLogs],
              addJoins:
                  <
                    T extends TableManagerState<
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic
                    >
                  >(state) {
                    if (pipelineId) {
                      state = state.withJoin(
                        currentTable: table,
                        currentColumn: table.pipelineId,
                        referencedTable: $$JobsTableReferences._pipelineIdTable(
                          db,
                        ),
                        referencedColumn: $$JobsTableReferences
                            ._pipelineIdTable(db)
                            .id,
                      ) as T;
                    }

                    return state;
                  },
              getPrefetchedDataCallback: (items) async {
                return [
                  if (jobLogsRefs)
                    await $_getPrefetchedDataByColumns<
                      Job,
                      $JobsTable,
                      JobLog,
                      $JobLogsTable
                    >(
                      currentTable: table,
                      referencedTable: $$JobsTableReferences._jobLogsRefsTable(
                        db,
                      ),
                      managerFromTypedResult: (p0) =>
                          $$JobsTableReferences(db, table, p0).jobLogsRefs,
                      currentColumn: 'id',
                      referencedColumn: 'job_id',
                      typedResults: items,
                    ),
                ];
              },
            );
          },
        ),
      );
}

typedef $$JobsTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $JobsTable,
      Job,
      $$JobsTableFilterComposer,
      $$JobsTableOrderingComposer,
      $$JobsTableAnnotationComposer,
      $$JobsTableCreateCompanionBuilder,
      $$JobsTableUpdateCompanionBuilder,
      (Job, $$JobsTableReferences),
      Job,
      PrefetchHooks Function({bool pipelineId, bool jobLogsRefs})
    >;
typedef $$JobLogsTableCreateCompanionBuilder = JobLogsCompanion Function({
  Value<int> id,
  required String jobId,
  required String level,
  required String message,
  required int createdAt,
});
typedef $$JobLogsTableUpdateCompanionBuilder = JobLogsCompanion Function({
  Value<int> id,
  Value<String> jobId,
  Value<String> level,
  Value<String> message,
  Value<int> createdAt,
});

final class $$JobLogsTableReferences
    extends BaseReferences<_$AppDatabase, $JobLogsTable, JobLog> {
  $$JobLogsTableReferences(super.$_db, super.$_table, super.$_typedResult);

  static $JobsTable _jobIdTable(_$AppDatabase db) =>
      db.jobs.createAlias('job_logs__job_id__jobs__id');

  $$JobsTableProcessedTableManager get jobId {
    final $_column = $_itemColumn<String>('job_id')!;

    final manager = $$JobsTableTableManager(
      $_db,
      $_db.jobs,
    ).filter((f) => f.id.sqlEquals($_column));
    final item = $_typedResult.readTableOrNull(_jobIdTable($_db));
    if (item == null) return manager;
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: [item]),
    );
  }
}

class $$JobLogsTableFilterComposer
    extends Composer<_$AppDatabase, $JobLogsTable> {
  $$JobLogsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get level => $composableBuilder(
    column: $table.level,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get message => $composableBuilder(
    column: $table.message,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnFilters(column),
  );

  $$JobsTableFilterComposer get jobId {
    final $$JobsTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.jobId,
      referencedTable: $db.jobs,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$JobsTableFilterComposer(
            $db: $db,
            $table: $db.jobs,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$JobLogsTableOrderingComposer
    extends Composer<_$AppDatabase, $JobLogsTable> {
  $$JobLogsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get level => $composableBuilder(
    column: $table.level,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get message => $composableBuilder(
    column: $table.message,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnOrderings(column),
  );

  $$JobsTableOrderingComposer get jobId {
    final $$JobsTableOrderingComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.jobId,
      referencedTable: $db.jobs,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$JobsTableOrderingComposer(
            $db: $db,
            $table: $db.jobs,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$JobLogsTableAnnotationComposer
    extends Composer<_$AppDatabase, $JobLogsTable> {
  $$JobLogsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get level =>
      $composableBuilder(column: $table.level, builder: (column) => column);

  GeneratedColumn<String> get message =>
      $composableBuilder(column: $table.message, builder: (column) => column);

  GeneratedColumn<int> get createdAt =>
      $composableBuilder(column: $table.createdAt, builder: (column) => column);

  $$JobsTableAnnotationComposer get jobId {
    final $$JobsTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.jobId,
      referencedTable: $db.jobs,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$JobsTableAnnotationComposer(
            $db: $db,
            $table: $db.jobs,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$JobLogsTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $JobLogsTable,
          JobLog,
          $$JobLogsTableFilterComposer,
          $$JobLogsTableOrderingComposer,
          $$JobLogsTableAnnotationComposer,
          $$JobLogsTableCreateCompanionBuilder,
          $$JobLogsTableUpdateCompanionBuilder,
          (JobLog, $$JobLogsTableReferences),
          JobLog,
          PrefetchHooks Function({bool jobId})
        > {
  $$JobLogsTableTableManager(_$AppDatabase db, $JobLogsTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$JobLogsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$JobLogsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$JobLogsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<String> jobId = const Value.absent(),
                Value<String> level = const Value.absent(),
                Value<String> message = const Value.absent(),
                Value<int> createdAt = const Value.absent(),
              }) => JobLogsCompanion(
                id: id,
                jobId: jobId,
                level: level,
                message: message,
                createdAt: createdAt,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required String jobId,
                required String level,
                required String message,
                required int createdAt,
              }) => JobLogsCompanion.insert(
                id: id,
                jobId: jobId,
                level: level,
                message: message,
                createdAt: createdAt,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$JobLogsTable, JobLog>(table),
                  $$JobLogsTableReferences(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: ({jobId = false}) {
            return PrefetchHooks(
              db: db,
              explicitlyWatchedTables: [],
              addJoins:
                  <
                    T extends TableManagerState<
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic
                    >
                  >(state) {
                    if (jobId) {
                      state = state.withJoin(
                        currentTable: table,
                        currentColumn: table.jobId,
                        referencedTable: $$JobLogsTableReferences._jobIdTable(
                          db,
                        ),
                        referencedColumn: $$JobLogsTableReferences
                            ._jobIdTable(db)
                            .id,
                      ) as T;
                    }

                    return state;
                  },
              getPrefetchedDataCallback: (items) async {
                return [];
              },
            );
          },
        ),
      );
}

typedef $$JobLogsTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $JobLogsTable,
      JobLog,
      $$JobLogsTableFilterComposer,
      $$JobLogsTableOrderingComposer,
      $$JobLogsTableAnnotationComposer,
      $$JobLogsTableCreateCompanionBuilder,
      $$JobLogsTableUpdateCompanionBuilder,
      (JobLog, $$JobLogsTableReferences),
      JobLog,
      PrefetchHooks Function({bool jobId})
    >;
typedef $$FileHashesTableCreateCompanionBuilder = FileHashesCompanion Function({
  required String path,
  required int size,
  required int mtimeMs,
  required String sha256,
  Value<String?> phash,
  required int updatedAt,
  Value<int> rowid,
});
typedef $$FileHashesTableUpdateCompanionBuilder = FileHashesCompanion Function({
  Value<String> path,
  Value<int> size,
  Value<int> mtimeMs,
  Value<String> sha256,
  Value<String?> phash,
  Value<int> updatedAt,
  Value<int> rowid,
});

class $$FileHashesTableFilterComposer
    extends Composer<_$AppDatabase, $FileHashesTable> {
  $$FileHashesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get path => $composableBuilder(
    column: $table.path,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get size => $composableBuilder(
    column: $table.size,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get mtimeMs => $composableBuilder(
    column: $table.mtimeMs,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get sha256 => $composableBuilder(
    column: $table.sha256,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get phash => $composableBuilder(
    column: $table.phash,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnFilters(column),
  );
}

class $$FileHashesTableOrderingComposer
    extends Composer<_$AppDatabase, $FileHashesTable> {
  $$FileHashesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get path => $composableBuilder(
    column: $table.path,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get size => $composableBuilder(
    column: $table.size,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get mtimeMs => $composableBuilder(
    column: $table.mtimeMs,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get sha256 => $composableBuilder(
    column: $table.sha256,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get phash => $composableBuilder(
    column: $table.phash,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$FileHashesTableAnnotationComposer
    extends Composer<_$AppDatabase, $FileHashesTable> {
  $$FileHashesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get path =>
      $composableBuilder(column: $table.path, builder: (column) => column);

  GeneratedColumn<int> get size =>
      $composableBuilder(column: $table.size, builder: (column) => column);

  GeneratedColumn<int> get mtimeMs =>
      $composableBuilder(column: $table.mtimeMs, builder: (column) => column);

  GeneratedColumn<String> get sha256 =>
      $composableBuilder(column: $table.sha256, builder: (column) => column);

  GeneratedColumn<String> get phash =>
      $composableBuilder(column: $table.phash, builder: (column) => column);

  GeneratedColumn<int> get updatedAt =>
      $composableBuilder(column: $table.updatedAt, builder: (column) => column);
}

class $$FileHashesTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $FileHashesTable,
          FileHash,
          $$FileHashesTableFilterComposer,
          $$FileHashesTableOrderingComposer,
          $$FileHashesTableAnnotationComposer,
          $$FileHashesTableCreateCompanionBuilder,
          $$FileHashesTableUpdateCompanionBuilder,
          (FileHash, BaseReferences<_$AppDatabase, $FileHashesTable, FileHash>),
          FileHash,
          PrefetchHooks Function()
        > {
  $$FileHashesTableTableManager(_$AppDatabase db, $FileHashesTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$FileHashesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$FileHashesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$FileHashesTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<String> path = const Value.absent(),
                Value<int> size = const Value.absent(),
                Value<int> mtimeMs = const Value.absent(),
                Value<String> sha256 = const Value.absent(),
                Value<String?> phash = const Value.absent(),
                Value<int> updatedAt = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => FileHashesCompanion(
                path: path,
                size: size,
                mtimeMs: mtimeMs,
                sha256: sha256,
                phash: phash,
                updatedAt: updatedAt,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String path,
                required int size,
                required int mtimeMs,
                required String sha256,
                Value<String?> phash = const Value.absent(),
                required int updatedAt,
                Value<int> rowid = const Value.absent(),
              }) => FileHashesCompanion.insert(
                path: path,
                size: size,
                mtimeMs: mtimeMs,
                sha256: sha256,
                phash: phash,
                updatedAt: updatedAt,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$FileHashesTable, FileHash>(table),
                  BaseReferences<_$AppDatabase, $FileHashesTable, FileHash>(
                    db,
                    table,
                    e,
                  ),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$FileHashesTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $FileHashesTable,
      FileHash,
      $$FileHashesTableFilterComposer,
      $$FileHashesTableOrderingComposer,
      $$FileHashesTableAnnotationComposer,
      $$FileHashesTableCreateCompanionBuilder,
      $$FileHashesTableUpdateCompanionBuilder,
      (FileHash, BaseReferences<_$AppDatabase, $FileHashesTable, FileHash>),
      FileHash,
      PrefetchHooks Function()
    >;
typedef $$WatchFoldersTableCreateCompanionBuilder =
    WatchFoldersCompanion Function({
      required String id,
      required String sourceDir,
      Value<String> extensionFilter,
      required String pipelineId,
      required String destDir,
      Value<int> settleMs,
      Value<bool> enabled,
      Value<int?> lastEventAt,
      Value<int> rowid,
    });
typedef $$WatchFoldersTableUpdateCompanionBuilder =
    WatchFoldersCompanion Function({
      Value<String> id,
      Value<String> sourceDir,
      Value<String> extensionFilter,
      Value<String> pipelineId,
      Value<String> destDir,
      Value<int> settleMs,
      Value<bool> enabled,
      Value<int?> lastEventAt,
      Value<int> rowid,
    });

final class $$WatchFoldersTableReferences
    extends BaseReferences<_$AppDatabase, $WatchFoldersTable, WatchFolder> {
  $$WatchFoldersTableReferences(super.$_db, super.$_table, super.$_typedResult);

  static $PipelinesTable _pipelineIdTable(_$AppDatabase db) =>
      db.pipelines.createAlias('watch_folders__pipeline_id__pipelines__id');

  $$PipelinesTableProcessedTableManager get pipelineId {
    final $_column = $_itemColumn<String>('pipeline_id')!;

    final manager = $$PipelinesTableTableManager(
      $_db,
      $_db.pipelines,
    ).filter((f) => f.id.sqlEquals($_column));
    final item = $_typedResult.readTableOrNull(_pipelineIdTable($_db));
    if (item == null) return manager;
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: [item]),
    );
  }
}

class $$WatchFoldersTableFilterComposer
    extends Composer<_$AppDatabase, $WatchFoldersTable> {
  $$WatchFoldersTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get sourceDir => $composableBuilder(
    column: $table.sourceDir,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get extensionFilter => $composableBuilder(
    column: $table.extensionFilter,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get destDir => $composableBuilder(
    column: $table.destDir,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get settleMs => $composableBuilder(
    column: $table.settleMs,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get enabled => $composableBuilder(
    column: $table.enabled,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get lastEventAt => $composableBuilder(
    column: $table.lastEventAt,
    builder: (column) => ColumnFilters(column),
  );

  $$PipelinesTableFilterComposer get pipelineId {
    final $$PipelinesTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.pipelineId,
      referencedTable: $db.pipelines,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$PipelinesTableFilterComposer(
            $db: $db,
            $table: $db.pipelines,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$WatchFoldersTableOrderingComposer
    extends Composer<_$AppDatabase, $WatchFoldersTable> {
  $$WatchFoldersTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get sourceDir => $composableBuilder(
    column: $table.sourceDir,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get extensionFilter => $composableBuilder(
    column: $table.extensionFilter,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get destDir => $composableBuilder(
    column: $table.destDir,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get settleMs => $composableBuilder(
    column: $table.settleMs,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get enabled => $composableBuilder(
    column: $table.enabled,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get lastEventAt => $composableBuilder(
    column: $table.lastEventAt,
    builder: (column) => ColumnOrderings(column),
  );

  $$PipelinesTableOrderingComposer get pipelineId {
    final $$PipelinesTableOrderingComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.pipelineId,
      referencedTable: $db.pipelines,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$PipelinesTableOrderingComposer(
            $db: $db,
            $table: $db.pipelines,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$WatchFoldersTableAnnotationComposer
    extends Composer<_$AppDatabase, $WatchFoldersTable> {
  $$WatchFoldersTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get sourceDir =>
      $composableBuilder(column: $table.sourceDir, builder: (column) => column);

  GeneratedColumn<String> get extensionFilter => $composableBuilder(
    column: $table.extensionFilter,
    builder: (column) => column,
  );

  GeneratedColumn<String> get destDir =>
      $composableBuilder(column: $table.destDir, builder: (column) => column);

  GeneratedColumn<int> get settleMs =>
      $composableBuilder(column: $table.settleMs, builder: (column) => column);

  GeneratedColumn<bool> get enabled =>
      $composableBuilder(column: $table.enabled, builder: (column) => column);

  GeneratedColumn<int> get lastEventAt => $composableBuilder(
    column: $table.lastEventAt,
    builder: (column) => column,
  );

  $$PipelinesTableAnnotationComposer get pipelineId {
    final $$PipelinesTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.pipelineId,
      referencedTable: $db.pipelines,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$PipelinesTableAnnotationComposer(
            $db: $db,
            $table: $db.pipelines,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$WatchFoldersTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $WatchFoldersTable,
          WatchFolder,
          $$WatchFoldersTableFilterComposer,
          $$WatchFoldersTableOrderingComposer,
          $$WatchFoldersTableAnnotationComposer,
          $$WatchFoldersTableCreateCompanionBuilder,
          $$WatchFoldersTableUpdateCompanionBuilder,
          (WatchFolder, $$WatchFoldersTableReferences),
          WatchFolder,
          PrefetchHooks Function({bool pipelineId})
        > {
  $$WatchFoldersTableTableManager(_$AppDatabase db, $WatchFoldersTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$WatchFoldersTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$WatchFoldersTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$WatchFoldersTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<String> id = const Value.absent(),
                Value<String> sourceDir = const Value.absent(),
                Value<String> extensionFilter = const Value.absent(),
                Value<String> pipelineId = const Value.absent(),
                Value<String> destDir = const Value.absent(),
                Value<int> settleMs = const Value.absent(),
                Value<bool> enabled = const Value.absent(),
                Value<int?> lastEventAt = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => WatchFoldersCompanion(
                id: id,
                sourceDir: sourceDir,
                extensionFilter: extensionFilter,
                pipelineId: pipelineId,
                destDir: destDir,
                settleMs: settleMs,
                enabled: enabled,
                lastEventAt: lastEventAt,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String id,
                required String sourceDir,
                Value<String> extensionFilter = const Value.absent(),
                required String pipelineId,
                required String destDir,
                Value<int> settleMs = const Value.absent(),
                Value<bool> enabled = const Value.absent(),
                Value<int?> lastEventAt = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => WatchFoldersCompanion.insert(
                id: id,
                sourceDir: sourceDir,
                extensionFilter: extensionFilter,
                pipelineId: pipelineId,
                destDir: destDir,
                settleMs: settleMs,
                enabled: enabled,
                lastEventAt: lastEventAt,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$WatchFoldersTable, WatchFolder>(table),
                  $$WatchFoldersTableReferences(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: ({pipelineId = false}) {
            return PrefetchHooks(
              db: db,
              explicitlyWatchedTables: [],
              addJoins:
                  <
                    T extends TableManagerState<
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic
                    >
                  >(state) {
                    if (pipelineId) {
                      state = state.withJoin(
                        currentTable: table,
                        currentColumn: table.pipelineId,
                        referencedTable: $$WatchFoldersTableReferences
                            ._pipelineIdTable(db),
                        referencedColumn: $$WatchFoldersTableReferences
                            ._pipelineIdTable(db)
                            .id,
                      ) as T;
                    }

                    return state;
                  },
              getPrefetchedDataCallback: (items) async {
                return [];
              },
            );
          },
        ),
      );
}

typedef $$WatchFoldersTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $WatchFoldersTable,
      WatchFolder,
      $$WatchFoldersTableFilterComposer,
      $$WatchFoldersTableOrderingComposer,
      $$WatchFoldersTableAnnotationComposer,
      $$WatchFoldersTableCreateCompanionBuilder,
      $$WatchFoldersTableUpdateCompanionBuilder,
      (WatchFolder, $$WatchFoldersTableReferences),
      WatchFolder,
      PrefetchHooks Function({bool pipelineId})
    >;
typedef $$SecureCardsTableCreateCompanionBuilder =
    SecureCardsCompanion Function({
      required String id,
      required String title,
      required String kind,
      required Uint8List fieldsEnc,
      required int createdAt,
      required int updatedAt,
      Value<int> rowid,
    });
typedef $$SecureCardsTableUpdateCompanionBuilder =
    SecureCardsCompanion Function({
      Value<String> id,
      Value<String> title,
      Value<String> kind,
      Value<Uint8List> fieldsEnc,
      Value<int> createdAt,
      Value<int> updatedAt,
      Value<int> rowid,
    });

class $$SecureCardsTableFilterComposer
    extends Composer<_$AppDatabase, $SecureCardsTable> {
  $$SecureCardsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get title => $composableBuilder(
    column: $table.title,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get kind => $composableBuilder(
    column: $table.kind,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<Uint8List> get fieldsEnc => $composableBuilder(
    column: $table.fieldsEnc,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnFilters(column),
  );
}

class $$SecureCardsTableOrderingComposer
    extends Composer<_$AppDatabase, $SecureCardsTable> {
  $$SecureCardsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get title => $composableBuilder(
    column: $table.title,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get kind => $composableBuilder(
    column: $table.kind,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<Uint8List> get fieldsEnc => $composableBuilder(
    column: $table.fieldsEnc,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$SecureCardsTableAnnotationComposer
    extends Composer<_$AppDatabase, $SecureCardsTable> {
  $$SecureCardsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get title =>
      $composableBuilder(column: $table.title, builder: (column) => column);

  GeneratedColumn<String> get kind =>
      $composableBuilder(column: $table.kind, builder: (column) => column);

  GeneratedColumn<Uint8List> get fieldsEnc =>
      $composableBuilder(column: $table.fieldsEnc, builder: (column) => column);

  GeneratedColumn<int> get createdAt =>
      $composableBuilder(column: $table.createdAt, builder: (column) => column);

  GeneratedColumn<int> get updatedAt =>
      $composableBuilder(column: $table.updatedAt, builder: (column) => column);
}

class $$SecureCardsTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $SecureCardsTable,
          SecureCard,
          $$SecureCardsTableFilterComposer,
          $$SecureCardsTableOrderingComposer,
          $$SecureCardsTableAnnotationComposer,
          $$SecureCardsTableCreateCompanionBuilder,
          $$SecureCardsTableUpdateCompanionBuilder,
          (
            SecureCard,
            BaseReferences<_$AppDatabase, $SecureCardsTable, SecureCard>,
          ),
          SecureCard,
          PrefetchHooks Function()
        > {
  $$SecureCardsTableTableManager(_$AppDatabase db, $SecureCardsTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$SecureCardsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$SecureCardsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$SecureCardsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<String> id = const Value.absent(),
                Value<String> title = const Value.absent(),
                Value<String> kind = const Value.absent(),
                Value<Uint8List> fieldsEnc = const Value.absent(),
                Value<int> createdAt = const Value.absent(),
                Value<int> updatedAt = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => SecureCardsCompanion(
                id: id,
                title: title,
                kind: kind,
                fieldsEnc: fieldsEnc,
                createdAt: createdAt,
                updatedAt: updatedAt,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String id,
                required String title,
                required String kind,
                required Uint8List fieldsEnc,
                required int createdAt,
                required int updatedAt,
                Value<int> rowid = const Value.absent(),
              }) => SecureCardsCompanion.insert(
                id: id,
                title: title,
                kind: kind,
                fieldsEnc: fieldsEnc,
                createdAt: createdAt,
                updatedAt: updatedAt,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$SecureCardsTable, SecureCard>(table),
                  BaseReferences<_$AppDatabase, $SecureCardsTable, SecureCard>(
                    db,
                    table,
                    e,
                  ),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$SecureCardsTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $SecureCardsTable,
      SecureCard,
      $$SecureCardsTableFilterComposer,
      $$SecureCardsTableOrderingComposer,
      $$SecureCardsTableAnnotationComposer,
      $$SecureCardsTableCreateCompanionBuilder,
      $$SecureCardsTableUpdateCompanionBuilder,
      (
        SecureCard,
        BaseReferences<_$AppDatabase, $SecureCardsTable, SecureCard>,
      ),
      SecureCard,
      PrefetchHooks Function()
    >;
typedef $$AuditLogsTableCreateCompanionBuilder = AuditLogsCompanion Function({
  Value<int> id,
  required String interfaceName,
  Value<String> client,
  required String operation,
  Value<String> paths,
  required String status,
  required int ts,
});
typedef $$AuditLogsTableUpdateCompanionBuilder = AuditLogsCompanion Function({
  Value<int> id,
  Value<String> interfaceName,
  Value<String> client,
  Value<String> operation,
  Value<String> paths,
  Value<String> status,
  Value<int> ts,
});

class $$AuditLogsTableFilterComposer
    extends Composer<_$AppDatabase, $AuditLogsTable> {
  $$AuditLogsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get interfaceName => $composableBuilder(
    column: $table.interfaceName,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get client => $composableBuilder(
    column: $table.client,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get operation => $composableBuilder(
    column: $table.operation,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get paths => $composableBuilder(
    column: $table.paths,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get status => $composableBuilder(
    column: $table.status,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get ts => $composableBuilder(
    column: $table.ts,
    builder: (column) => ColumnFilters(column),
  );
}

class $$AuditLogsTableOrderingComposer
    extends Composer<_$AppDatabase, $AuditLogsTable> {
  $$AuditLogsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get interfaceName => $composableBuilder(
    column: $table.interfaceName,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get client => $composableBuilder(
    column: $table.client,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get operation => $composableBuilder(
    column: $table.operation,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get paths => $composableBuilder(
    column: $table.paths,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get status => $composableBuilder(
    column: $table.status,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get ts => $composableBuilder(
    column: $table.ts,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$AuditLogsTableAnnotationComposer
    extends Composer<_$AppDatabase, $AuditLogsTable> {
  $$AuditLogsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get interfaceName => $composableBuilder(
    column: $table.interfaceName,
    builder: (column) => column,
  );

  GeneratedColumn<String> get client =>
      $composableBuilder(column: $table.client, builder: (column) => column);

  GeneratedColumn<String> get operation =>
      $composableBuilder(column: $table.operation, builder: (column) => column);

  GeneratedColumn<String> get paths =>
      $composableBuilder(column: $table.paths, builder: (column) => column);

  GeneratedColumn<String> get status =>
      $composableBuilder(column: $table.status, builder: (column) => column);

  GeneratedColumn<int> get ts =>
      $composableBuilder(column: $table.ts, builder: (column) => column);
}

class $$AuditLogsTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $AuditLogsTable,
          AuditLog,
          $$AuditLogsTableFilterComposer,
          $$AuditLogsTableOrderingComposer,
          $$AuditLogsTableAnnotationComposer,
          $$AuditLogsTableCreateCompanionBuilder,
          $$AuditLogsTableUpdateCompanionBuilder,
          (AuditLog, BaseReferences<_$AppDatabase, $AuditLogsTable, AuditLog>),
          AuditLog,
          PrefetchHooks Function()
        > {
  $$AuditLogsTableTableManager(_$AppDatabase db, $AuditLogsTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$AuditLogsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$AuditLogsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$AuditLogsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<String> interfaceName = const Value.absent(),
                Value<String> client = const Value.absent(),
                Value<String> operation = const Value.absent(),
                Value<String> paths = const Value.absent(),
                Value<String> status = const Value.absent(),
                Value<int> ts = const Value.absent(),
              }) => AuditLogsCompanion(
                id: id,
                interfaceName: interfaceName,
                client: client,
                operation: operation,
                paths: paths,
                status: status,
                ts: ts,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required String interfaceName,
                Value<String> client = const Value.absent(),
                required String operation,
                Value<String> paths = const Value.absent(),
                required String status,
                required int ts,
              }) => AuditLogsCompanion.insert(
                id: id,
                interfaceName: interfaceName,
                client: client,
                operation: operation,
                paths: paths,
                status: status,
                ts: ts,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$AuditLogsTable, AuditLog>(table),
                  BaseReferences<_$AppDatabase, $AuditLogsTable, AuditLog>(
                    db,
                    table,
                    e,
                  ),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$AuditLogsTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $AuditLogsTable,
      AuditLog,
      $$AuditLogsTableFilterComposer,
      $$AuditLogsTableOrderingComposer,
      $$AuditLogsTableAnnotationComposer,
      $$AuditLogsTableCreateCompanionBuilder,
      $$AuditLogsTableUpdateCompanionBuilder,
      (AuditLog, BaseReferences<_$AppDatabase, $AuditLogsTable, AuditLog>),
      AuditLog,
      PrefetchHooks Function()
    >;
typedef $$OcrDocumentsTableCreateCompanionBuilder =
    OcrDocumentsCompanion Function({
      Value<int> id,
      required String path,
      Value<String?> sha256,
      Value<String?> title,
      Value<String?> mime,
      Value<String?> engine,
      Value<String?> language,
      Value<int> pageCount,
      required String content,
      required String textNorm,
      Value<double?> confidence,
      required int createdAt,
      required int updatedAt,
    });
typedef $$OcrDocumentsTableUpdateCompanionBuilder =
    OcrDocumentsCompanion Function({
      Value<int> id,
      Value<String> path,
      Value<String?> sha256,
      Value<String?> title,
      Value<String?> mime,
      Value<String?> engine,
      Value<String?> language,
      Value<int> pageCount,
      Value<String> content,
      Value<String> textNorm,
      Value<double?> confidence,
      Value<int> createdAt,
      Value<int> updatedAt,
    });

final class $$OcrDocumentsTableReferences
    extends BaseReferences<_$AppDatabase, $OcrDocumentsTable, OcrDocumentRow> {
  $$OcrDocumentsTableReferences(super.$_db, super.$_table, super.$_typedResult);

  static MultiTypedResultKey<$OcrPagesTable, List<OcrPageRow>>
  _ocrPagesRefsTable(_$AppDatabase db) => MultiTypedResultKey.fromTable(
    db.ocrPages,
    aliasName: 'ocr_documents__id__ocr_pages__doc_id',
  );

  $$OcrPagesTableProcessedTableManager get ocrPagesRefs {
    final manager = $$OcrPagesTableTableManager(
      $_db,
      $_db.ocrPages,
    ).filter((f) => f.docId.id.sqlEquals($_itemColumn<int>('id')!));

    final cache = $_typedResult.readTableOrNull(_ocrPagesRefsTable($_db));
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: cache),
    );
  }

  static MultiTypedResultKey<$OcrBlocksTable, List<OcrBlockRow>>
  _ocrBlocksRefsTable(_$AppDatabase db) => MultiTypedResultKey.fromTable(
    db.ocrBlocks,
    aliasName: 'ocr_documents__id__ocr_blocks__doc_id',
  );

  $$OcrBlocksTableProcessedTableManager get ocrBlocksRefs {
    final manager = $$OcrBlocksTableTableManager(
      $_db,
      $_db.ocrBlocks,
    ).filter((f) => f.docId.id.sqlEquals($_itemColumn<int>('id')!));

    final cache = $_typedResult.readTableOrNull(_ocrBlocksRefsTable($_db));
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: cache),
    );
  }

  static MultiTypedResultKey<$OcrEntitiesTable, List<OcrEntityRow>>
  _ocrEntitiesRefsTable(_$AppDatabase db) => MultiTypedResultKey.fromTable(
    db.ocrEntities,
    aliasName: 'ocr_documents__id__ocr_entities__doc_id',
  );

  $$OcrEntitiesTableProcessedTableManager get ocrEntitiesRefs {
    final manager = $$OcrEntitiesTableTableManager(
      $_db,
      $_db.ocrEntities,
    ).filter((f) => f.docId.id.sqlEquals($_itemColumn<int>('id')!));

    final cache = $_typedResult.readTableOrNull(_ocrEntitiesRefsTable($_db));
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: cache),
    );
  }
}

class $$OcrDocumentsTableFilterComposer
    extends Composer<_$AppDatabase, $OcrDocumentsTable> {
  $$OcrDocumentsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get path => $composableBuilder(
    column: $table.path,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get sha256 => $composableBuilder(
    column: $table.sha256,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get title => $composableBuilder(
    column: $table.title,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get mime => $composableBuilder(
    column: $table.mime,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get engine => $composableBuilder(
    column: $table.engine,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get language => $composableBuilder(
    column: $table.language,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get pageCount => $composableBuilder(
    column: $table.pageCount,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get content => $composableBuilder(
    column: $table.content,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get textNorm => $composableBuilder(
    column: $table.textNorm,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<double> get confidence => $composableBuilder(
    column: $table.confidence,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnFilters(column),
  );

  Expression<bool> ocrPagesRefs(
    Expression<bool> Function($$OcrPagesTableFilterComposer f) f,
  ) {
    final $$OcrPagesTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.ocrPages,
      getReferencedColumn: (t) => t.docId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$OcrPagesTableFilterComposer(
            $db: $db,
            $table: $db.ocrPages,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }

  Expression<bool> ocrBlocksRefs(
    Expression<bool> Function($$OcrBlocksTableFilterComposer f) f,
  ) {
    final $$OcrBlocksTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.ocrBlocks,
      getReferencedColumn: (t) => t.docId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$OcrBlocksTableFilterComposer(
            $db: $db,
            $table: $db.ocrBlocks,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }

  Expression<bool> ocrEntitiesRefs(
    Expression<bool> Function($$OcrEntitiesTableFilterComposer f) f,
  ) {
    final $$OcrEntitiesTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.ocrEntities,
      getReferencedColumn: (t) => t.docId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$OcrEntitiesTableFilterComposer(
            $db: $db,
            $table: $db.ocrEntities,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }
}

class $$OcrDocumentsTableOrderingComposer
    extends Composer<_$AppDatabase, $OcrDocumentsTable> {
  $$OcrDocumentsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get path => $composableBuilder(
    column: $table.path,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get sha256 => $composableBuilder(
    column: $table.sha256,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get title => $composableBuilder(
    column: $table.title,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get mime => $composableBuilder(
    column: $table.mime,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get engine => $composableBuilder(
    column: $table.engine,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get language => $composableBuilder(
    column: $table.language,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get pageCount => $composableBuilder(
    column: $table.pageCount,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get content => $composableBuilder(
    column: $table.content,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get textNorm => $composableBuilder(
    column: $table.textNorm,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<double> get confidence => $composableBuilder(
    column: $table.confidence,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$OcrDocumentsTableAnnotationComposer
    extends Composer<_$AppDatabase, $OcrDocumentsTable> {
  $$OcrDocumentsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get path =>
      $composableBuilder(column: $table.path, builder: (column) => column);

  GeneratedColumn<String> get sha256 =>
      $composableBuilder(column: $table.sha256, builder: (column) => column);

  GeneratedColumn<String> get title =>
      $composableBuilder(column: $table.title, builder: (column) => column);

  GeneratedColumn<String> get mime =>
      $composableBuilder(column: $table.mime, builder: (column) => column);

  GeneratedColumn<String> get engine =>
      $composableBuilder(column: $table.engine, builder: (column) => column);

  GeneratedColumn<String> get language =>
      $composableBuilder(column: $table.language, builder: (column) => column);

  GeneratedColumn<int> get pageCount =>
      $composableBuilder(column: $table.pageCount, builder: (column) => column);

  GeneratedColumn<String> get content =>
      $composableBuilder(column: $table.content, builder: (column) => column);

  GeneratedColumn<String> get textNorm =>
      $composableBuilder(column: $table.textNorm, builder: (column) => column);

  GeneratedColumn<double> get confidence => $composableBuilder(
    column: $table.confidence,
    builder: (column) => column,
  );

  GeneratedColumn<int> get createdAt =>
      $composableBuilder(column: $table.createdAt, builder: (column) => column);

  GeneratedColumn<int> get updatedAt =>
      $composableBuilder(column: $table.updatedAt, builder: (column) => column);

  Expression<T> ocrPagesRefs<T extends Object>(
    Expression<T> Function($$OcrPagesTableAnnotationComposer a) f,
  ) {
    final $$OcrPagesTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.ocrPages,
      getReferencedColumn: (t) => t.docId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$OcrPagesTableAnnotationComposer(
            $db: $db,
            $table: $db.ocrPages,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }

  Expression<T> ocrBlocksRefs<T extends Object>(
    Expression<T> Function($$OcrBlocksTableAnnotationComposer a) f,
  ) {
    final $$OcrBlocksTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.ocrBlocks,
      getReferencedColumn: (t) => t.docId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$OcrBlocksTableAnnotationComposer(
            $db: $db,
            $table: $db.ocrBlocks,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }

  Expression<T> ocrEntitiesRefs<T extends Object>(
    Expression<T> Function($$OcrEntitiesTableAnnotationComposer a) f,
  ) {
    final $$OcrEntitiesTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.id,
      referencedTable: $db.ocrEntities,
      getReferencedColumn: (t) => t.docId,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$OcrEntitiesTableAnnotationComposer(
            $db: $db,
            $table: $db.ocrEntities,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return f(composer);
  }
}

class $$OcrDocumentsTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $OcrDocumentsTable,
          OcrDocumentRow,
          $$OcrDocumentsTableFilterComposer,
          $$OcrDocumentsTableOrderingComposer,
          $$OcrDocumentsTableAnnotationComposer,
          $$OcrDocumentsTableCreateCompanionBuilder,
          $$OcrDocumentsTableUpdateCompanionBuilder,
          (OcrDocumentRow, $$OcrDocumentsTableReferences),
          OcrDocumentRow,
          PrefetchHooks Function({
            bool ocrPagesRefs,
            bool ocrBlocksRefs,
            bool ocrEntitiesRefs,
          })
        > {
  $$OcrDocumentsTableTableManager(_$AppDatabase db, $OcrDocumentsTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$OcrDocumentsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$OcrDocumentsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$OcrDocumentsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<String> path = const Value.absent(),
                Value<String?> sha256 = const Value.absent(),
                Value<String?> title = const Value.absent(),
                Value<String?> mime = const Value.absent(),
                Value<String?> engine = const Value.absent(),
                Value<String?> language = const Value.absent(),
                Value<int> pageCount = const Value.absent(),
                Value<String> content = const Value.absent(),
                Value<String> textNorm = const Value.absent(),
                Value<double?> confidence = const Value.absent(),
                Value<int> createdAt = const Value.absent(),
                Value<int> updatedAt = const Value.absent(),
              }) => OcrDocumentsCompanion(
                id: id,
                path: path,
                sha256: sha256,
                title: title,
                mime: mime,
                engine: engine,
                language: language,
                pageCount: pageCount,
                content: content,
                textNorm: textNorm,
                confidence: confidence,
                createdAt: createdAt,
                updatedAt: updatedAt,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required String path,
                Value<String?> sha256 = const Value.absent(),
                Value<String?> title = const Value.absent(),
                Value<String?> mime = const Value.absent(),
                Value<String?> engine = const Value.absent(),
                Value<String?> language = const Value.absent(),
                Value<int> pageCount = const Value.absent(),
                required String content,
                required String textNorm,
                Value<double?> confidence = const Value.absent(),
                required int createdAt,
                required int updatedAt,
              }) => OcrDocumentsCompanion.insert(
                id: id,
                path: path,
                sha256: sha256,
                title: title,
                mime: mime,
                engine: engine,
                language: language,
                pageCount: pageCount,
                content: content,
                textNorm: textNorm,
                confidence: confidence,
                createdAt: createdAt,
                updatedAt: updatedAt,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$OcrDocumentsTable, OcrDocumentRow>(table),
                  $$OcrDocumentsTableReferences(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback:
              ({
                ocrPagesRefs = false,
                ocrBlocksRefs = false,
                ocrEntitiesRefs = false,
              }) {
                return PrefetchHooks(
                  db: db,
                  explicitlyWatchedTables: [
                    if (ocrPagesRefs) db.ocrPages,
                    if (ocrBlocksRefs) db.ocrBlocks,
                    if (ocrEntitiesRefs) db.ocrEntities,
                  ],
                  addJoins: null,
                  getPrefetchedDataCallback: (items) async {
                    return [
                      if (ocrPagesRefs)
                        await $_getPrefetchedDataByColumns<
                          OcrDocumentRow,
                          $OcrDocumentsTable,
                          OcrPageRow,
                          $OcrPagesTable
                        >(
                          currentTable: table,
                          referencedTable: $$OcrDocumentsTableReferences
                              ._ocrPagesRefsTable(db),
                          managerFromTypedResult: (p0) =>
                              $$OcrDocumentsTableReferences(
                                db,
                                table,
                                p0,
                              ).ocrPagesRefs,
                          currentColumn: 'id',
                          referencedColumn: 'doc_id',
                          typedResults: items,
                        ),
                      if (ocrBlocksRefs)
                        await $_getPrefetchedDataByColumns<
                          OcrDocumentRow,
                          $OcrDocumentsTable,
                          OcrBlockRow,
                          $OcrBlocksTable
                        >(
                          currentTable: table,
                          referencedTable: $$OcrDocumentsTableReferences
                              ._ocrBlocksRefsTable(db),
                          managerFromTypedResult: (p0) =>
                              $$OcrDocumentsTableReferences(
                                db,
                                table,
                                p0,
                              ).ocrBlocksRefs,
                          currentColumn: 'id',
                          referencedColumn: 'doc_id',
                          typedResults: items,
                        ),
                      if (ocrEntitiesRefs)
                        await $_getPrefetchedDataByColumns<
                          OcrDocumentRow,
                          $OcrDocumentsTable,
                          OcrEntityRow,
                          $OcrEntitiesTable
                        >(
                          currentTable: table,
                          referencedTable: $$OcrDocumentsTableReferences
                              ._ocrEntitiesRefsTable(db),
                          managerFromTypedResult: (p0) =>
                              $$OcrDocumentsTableReferences(
                                db,
                                table,
                                p0,
                              ).ocrEntitiesRefs,
                          currentColumn: 'id',
                          referencedColumn: 'doc_id',
                          typedResults: items,
                        ),
                    ];
                  },
                );
              },
        ),
      );
}

typedef $$OcrDocumentsTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $OcrDocumentsTable,
      OcrDocumentRow,
      $$OcrDocumentsTableFilterComposer,
      $$OcrDocumentsTableOrderingComposer,
      $$OcrDocumentsTableAnnotationComposer,
      $$OcrDocumentsTableCreateCompanionBuilder,
      $$OcrDocumentsTableUpdateCompanionBuilder,
      (OcrDocumentRow, $$OcrDocumentsTableReferences),
      OcrDocumentRow,
      PrefetchHooks Function({
        bool ocrPagesRefs,
        bool ocrBlocksRefs,
        bool ocrEntitiesRefs,
      })
    >;
typedef $$OcrPagesTableCreateCompanionBuilder = OcrPagesCompanion Function({
  required int docId,
  required int pageNo,
  required int width,
  required int height,
  required String content,
  required String textNorm,
  Value<double?> confidence,
  Value<int> rowid,
});
typedef $$OcrPagesTableUpdateCompanionBuilder = OcrPagesCompanion Function({
  Value<int> docId,
  Value<int> pageNo,
  Value<int> width,
  Value<int> height,
  Value<String> content,
  Value<String> textNorm,
  Value<double?> confidence,
  Value<int> rowid,
});

final class $$OcrPagesTableReferences
    extends BaseReferences<_$AppDatabase, $OcrPagesTable, OcrPageRow> {
  $$OcrPagesTableReferences(super.$_db, super.$_table, super.$_typedResult);

  static $OcrDocumentsTable _docIdTable(_$AppDatabase db) =>
      db.ocrDocuments.createAlias('ocr_pages__doc_id__ocr_documents__id');

  $$OcrDocumentsTableProcessedTableManager get docId {
    final $_column = $_itemColumn<int>('doc_id')!;

    final manager = $$OcrDocumentsTableTableManager(
      $_db,
      $_db.ocrDocuments,
    ).filter((f) => f.id.sqlEquals($_column));
    final item = $_typedResult.readTableOrNull(_docIdTable($_db));
    if (item == null) return manager;
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: [item]),
    );
  }
}

class $$OcrPagesTableFilterComposer
    extends Composer<_$AppDatabase, $OcrPagesTable> {
  $$OcrPagesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get pageNo => $composableBuilder(
    column: $table.pageNo,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get width => $composableBuilder(
    column: $table.width,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get height => $composableBuilder(
    column: $table.height,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get content => $composableBuilder(
    column: $table.content,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get textNorm => $composableBuilder(
    column: $table.textNorm,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<double> get confidence => $composableBuilder(
    column: $table.confidence,
    builder: (column) => ColumnFilters(column),
  );

  $$OcrDocumentsTableFilterComposer get docId {
    final $$OcrDocumentsTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.docId,
      referencedTable: $db.ocrDocuments,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$OcrDocumentsTableFilterComposer(
            $db: $db,
            $table: $db.ocrDocuments,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$OcrPagesTableOrderingComposer
    extends Composer<_$AppDatabase, $OcrPagesTable> {
  $$OcrPagesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get pageNo => $composableBuilder(
    column: $table.pageNo,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get width => $composableBuilder(
    column: $table.width,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get height => $composableBuilder(
    column: $table.height,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get content => $composableBuilder(
    column: $table.content,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get textNorm => $composableBuilder(
    column: $table.textNorm,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<double> get confidence => $composableBuilder(
    column: $table.confidence,
    builder: (column) => ColumnOrderings(column),
  );

  $$OcrDocumentsTableOrderingComposer get docId {
    final $$OcrDocumentsTableOrderingComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.docId,
      referencedTable: $db.ocrDocuments,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$OcrDocumentsTableOrderingComposer(
            $db: $db,
            $table: $db.ocrDocuments,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$OcrPagesTableAnnotationComposer
    extends Composer<_$AppDatabase, $OcrPagesTable> {
  $$OcrPagesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get pageNo =>
      $composableBuilder(column: $table.pageNo, builder: (column) => column);

  GeneratedColumn<int> get width =>
      $composableBuilder(column: $table.width, builder: (column) => column);

  GeneratedColumn<int> get height =>
      $composableBuilder(column: $table.height, builder: (column) => column);

  GeneratedColumn<String> get content =>
      $composableBuilder(column: $table.content, builder: (column) => column);

  GeneratedColumn<String> get textNorm =>
      $composableBuilder(column: $table.textNorm, builder: (column) => column);

  GeneratedColumn<double> get confidence => $composableBuilder(
    column: $table.confidence,
    builder: (column) => column,
  );

  $$OcrDocumentsTableAnnotationComposer get docId {
    final $$OcrDocumentsTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.docId,
      referencedTable: $db.ocrDocuments,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$OcrDocumentsTableAnnotationComposer(
            $db: $db,
            $table: $db.ocrDocuments,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$OcrPagesTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $OcrPagesTable,
          OcrPageRow,
          $$OcrPagesTableFilterComposer,
          $$OcrPagesTableOrderingComposer,
          $$OcrPagesTableAnnotationComposer,
          $$OcrPagesTableCreateCompanionBuilder,
          $$OcrPagesTableUpdateCompanionBuilder,
          (OcrPageRow, $$OcrPagesTableReferences),
          OcrPageRow,
          PrefetchHooks Function({bool docId})
        > {
  $$OcrPagesTableTableManager(_$AppDatabase db, $OcrPagesTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$OcrPagesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$OcrPagesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$OcrPagesTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> docId = const Value.absent(),
                Value<int> pageNo = const Value.absent(),
                Value<int> width = const Value.absent(),
                Value<int> height = const Value.absent(),
                Value<String> content = const Value.absent(),
                Value<String> textNorm = const Value.absent(),
                Value<double?> confidence = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => OcrPagesCompanion(
                docId: docId,
                pageNo: pageNo,
                width: width,
                height: height,
                content: content,
                textNorm: textNorm,
                confidence: confidence,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required int docId,
                required int pageNo,
                required int width,
                required int height,
                required String content,
                required String textNorm,
                Value<double?> confidence = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => OcrPagesCompanion.insert(
                docId: docId,
                pageNo: pageNo,
                width: width,
                height: height,
                content: content,
                textNorm: textNorm,
                confidence: confidence,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$OcrPagesTable, OcrPageRow>(table),
                  $$OcrPagesTableReferences(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: ({docId = false}) {
            return PrefetchHooks(
              db: db,
              explicitlyWatchedTables: [],
              addJoins:
                  <
                    T extends TableManagerState<
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic
                    >
                  >(state) {
                    if (docId) {
                      state = state.withJoin(
                        currentTable: table,
                        currentColumn: table.docId,
                        referencedTable: $$OcrPagesTableReferences._docIdTable(
                          db,
                        ),
                        referencedColumn: $$OcrPagesTableReferences
                            ._docIdTable(db)
                            .id,
                      ) as T;
                    }

                    return state;
                  },
              getPrefetchedDataCallback: (items) async {
                return [];
              },
            );
          },
        ),
      );
}

typedef $$OcrPagesTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $OcrPagesTable,
      OcrPageRow,
      $$OcrPagesTableFilterComposer,
      $$OcrPagesTableOrderingComposer,
      $$OcrPagesTableAnnotationComposer,
      $$OcrPagesTableCreateCompanionBuilder,
      $$OcrPagesTableUpdateCompanionBuilder,
      (OcrPageRow, $$OcrPagesTableReferences),
      OcrPageRow,
      PrefetchHooks Function({bool docId})
    >;
typedef $$OcrBlocksTableCreateCompanionBuilder = OcrBlocksCompanion Function({
  Value<int> id,
  required int docId,
  required int pageNo,
  required int lineNo,
  required double x0,
  required double y0,
  required double x1,
  required double y1,
  required String content,
  Value<double> score,
});
typedef $$OcrBlocksTableUpdateCompanionBuilder = OcrBlocksCompanion Function({
  Value<int> id,
  Value<int> docId,
  Value<int> pageNo,
  Value<int> lineNo,
  Value<double> x0,
  Value<double> y0,
  Value<double> x1,
  Value<double> y1,
  Value<String> content,
  Value<double> score,
});

final class $$OcrBlocksTableReferences
    extends BaseReferences<_$AppDatabase, $OcrBlocksTable, OcrBlockRow> {
  $$OcrBlocksTableReferences(super.$_db, super.$_table, super.$_typedResult);

  static $OcrDocumentsTable _docIdTable(_$AppDatabase db) =>
      db.ocrDocuments.createAlias('ocr_blocks__doc_id__ocr_documents__id');

  $$OcrDocumentsTableProcessedTableManager get docId {
    final $_column = $_itemColumn<int>('doc_id')!;

    final manager = $$OcrDocumentsTableTableManager(
      $_db,
      $_db.ocrDocuments,
    ).filter((f) => f.id.sqlEquals($_column));
    final item = $_typedResult.readTableOrNull(_docIdTable($_db));
    if (item == null) return manager;
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: [item]),
    );
  }
}

class $$OcrBlocksTableFilterComposer
    extends Composer<_$AppDatabase, $OcrBlocksTable> {
  $$OcrBlocksTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get pageNo => $composableBuilder(
    column: $table.pageNo,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get lineNo => $composableBuilder(
    column: $table.lineNo,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<double> get x0 => $composableBuilder(
    column: $table.x0,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<double> get y0 => $composableBuilder(
    column: $table.y0,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<double> get x1 => $composableBuilder(
    column: $table.x1,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<double> get y1 => $composableBuilder(
    column: $table.y1,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get content => $composableBuilder(
    column: $table.content,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<double> get score => $composableBuilder(
    column: $table.score,
    builder: (column) => ColumnFilters(column),
  );

  $$OcrDocumentsTableFilterComposer get docId {
    final $$OcrDocumentsTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.docId,
      referencedTable: $db.ocrDocuments,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$OcrDocumentsTableFilterComposer(
            $db: $db,
            $table: $db.ocrDocuments,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$OcrBlocksTableOrderingComposer
    extends Composer<_$AppDatabase, $OcrBlocksTable> {
  $$OcrBlocksTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get pageNo => $composableBuilder(
    column: $table.pageNo,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get lineNo => $composableBuilder(
    column: $table.lineNo,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<double> get x0 => $composableBuilder(
    column: $table.x0,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<double> get y0 => $composableBuilder(
    column: $table.y0,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<double> get x1 => $composableBuilder(
    column: $table.x1,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<double> get y1 => $composableBuilder(
    column: $table.y1,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get content => $composableBuilder(
    column: $table.content,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<double> get score => $composableBuilder(
    column: $table.score,
    builder: (column) => ColumnOrderings(column),
  );

  $$OcrDocumentsTableOrderingComposer get docId {
    final $$OcrDocumentsTableOrderingComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.docId,
      referencedTable: $db.ocrDocuments,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$OcrDocumentsTableOrderingComposer(
            $db: $db,
            $table: $db.ocrDocuments,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$OcrBlocksTableAnnotationComposer
    extends Composer<_$AppDatabase, $OcrBlocksTable> {
  $$OcrBlocksTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<int> get pageNo =>
      $composableBuilder(column: $table.pageNo, builder: (column) => column);

  GeneratedColumn<int> get lineNo =>
      $composableBuilder(column: $table.lineNo, builder: (column) => column);

  GeneratedColumn<double> get x0 =>
      $composableBuilder(column: $table.x0, builder: (column) => column);

  GeneratedColumn<double> get y0 =>
      $composableBuilder(column: $table.y0, builder: (column) => column);

  GeneratedColumn<double> get x1 =>
      $composableBuilder(column: $table.x1, builder: (column) => column);

  GeneratedColumn<double> get y1 =>
      $composableBuilder(column: $table.y1, builder: (column) => column);

  GeneratedColumn<String> get content =>
      $composableBuilder(column: $table.content, builder: (column) => column);

  GeneratedColumn<double> get score =>
      $composableBuilder(column: $table.score, builder: (column) => column);

  $$OcrDocumentsTableAnnotationComposer get docId {
    final $$OcrDocumentsTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.docId,
      referencedTable: $db.ocrDocuments,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$OcrDocumentsTableAnnotationComposer(
            $db: $db,
            $table: $db.ocrDocuments,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$OcrBlocksTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $OcrBlocksTable,
          OcrBlockRow,
          $$OcrBlocksTableFilterComposer,
          $$OcrBlocksTableOrderingComposer,
          $$OcrBlocksTableAnnotationComposer,
          $$OcrBlocksTableCreateCompanionBuilder,
          $$OcrBlocksTableUpdateCompanionBuilder,
          (OcrBlockRow, $$OcrBlocksTableReferences),
          OcrBlockRow,
          PrefetchHooks Function({bool docId})
        > {
  $$OcrBlocksTableTableManager(_$AppDatabase db, $OcrBlocksTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$OcrBlocksTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$OcrBlocksTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$OcrBlocksTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<int> docId = const Value.absent(),
                Value<int> pageNo = const Value.absent(),
                Value<int> lineNo = const Value.absent(),
                Value<double> x0 = const Value.absent(),
                Value<double> y0 = const Value.absent(),
                Value<double> x1 = const Value.absent(),
                Value<double> y1 = const Value.absent(),
                Value<String> content = const Value.absent(),
                Value<double> score = const Value.absent(),
              }) => OcrBlocksCompanion(
                id: id,
                docId: docId,
                pageNo: pageNo,
                lineNo: lineNo,
                x0: x0,
                y0: y0,
                x1: x1,
                y1: y1,
                content: content,
                score: score,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required int docId,
                required int pageNo,
                required int lineNo,
                required double x0,
                required double y0,
                required double x1,
                required double y1,
                required String content,
                Value<double> score = const Value.absent(),
              }) => OcrBlocksCompanion.insert(
                id: id,
                docId: docId,
                pageNo: pageNo,
                lineNo: lineNo,
                x0: x0,
                y0: y0,
                x1: x1,
                y1: y1,
                content: content,
                score: score,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$OcrBlocksTable, OcrBlockRow>(table),
                  $$OcrBlocksTableReferences(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: ({docId = false}) {
            return PrefetchHooks(
              db: db,
              explicitlyWatchedTables: [],
              addJoins:
                  <
                    T extends TableManagerState<
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic
                    >
                  >(state) {
                    if (docId) {
                      state = state.withJoin(
                        currentTable: table,
                        currentColumn: table.docId,
                        referencedTable: $$OcrBlocksTableReferences._docIdTable(
                          db,
                        ),
                        referencedColumn: $$OcrBlocksTableReferences
                            ._docIdTable(db)
                            .id,
                      ) as T;
                    }

                    return state;
                  },
              getPrefetchedDataCallback: (items) async {
                return [];
              },
            );
          },
        ),
      );
}

typedef $$OcrBlocksTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $OcrBlocksTable,
      OcrBlockRow,
      $$OcrBlocksTableFilterComposer,
      $$OcrBlocksTableOrderingComposer,
      $$OcrBlocksTableAnnotationComposer,
      $$OcrBlocksTableCreateCompanionBuilder,
      $$OcrBlocksTableUpdateCompanionBuilder,
      (OcrBlockRow, $$OcrBlocksTableReferences),
      OcrBlockRow,
      PrefetchHooks Function({bool docId})
    >;
typedef $$OcrEntitiesTableCreateCompanionBuilder =
    OcrEntitiesCompanion Function({
      Value<int> id,
      required int docId,
      Value<int?> pageNo,
      required String kind,
      required String value,
      Value<String?> normalized,
      Value<String?> context,
      Value<double?> confidence,
    });
typedef $$OcrEntitiesTableUpdateCompanionBuilder =
    OcrEntitiesCompanion Function({
      Value<int> id,
      Value<int> docId,
      Value<int?> pageNo,
      Value<String> kind,
      Value<String> value,
      Value<String?> normalized,
      Value<String?> context,
      Value<double?> confidence,
    });

final class $$OcrEntitiesTableReferences
    extends BaseReferences<_$AppDatabase, $OcrEntitiesTable, OcrEntityRow> {
  $$OcrEntitiesTableReferences(super.$_db, super.$_table, super.$_typedResult);

  static $OcrDocumentsTable _docIdTable(_$AppDatabase db) =>
      db.ocrDocuments.createAlias('ocr_entities__doc_id__ocr_documents__id');

  $$OcrDocumentsTableProcessedTableManager get docId {
    final $_column = $_itemColumn<int>('doc_id')!;

    final manager = $$OcrDocumentsTableTableManager(
      $_db,
      $_db.ocrDocuments,
    ).filter((f) => f.id.sqlEquals($_column));
    final item = $_typedResult.readTableOrNull(_docIdTable($_db));
    if (item == null) return manager;
    return ProcessedTableManager(
      manager.$state.copyWith(prefetchedData: [item]),
    );
  }
}

class $$OcrEntitiesTableFilterComposer
    extends Composer<_$AppDatabase, $OcrEntitiesTable> {
  $$OcrEntitiesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get pageNo => $composableBuilder(
    column: $table.pageNo,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get kind => $composableBuilder(
    column: $table.kind,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get value => $composableBuilder(
    column: $table.value,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get normalized => $composableBuilder(
    column: $table.normalized,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get context => $composableBuilder(
    column: $table.context,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<double> get confidence => $composableBuilder(
    column: $table.confidence,
    builder: (column) => ColumnFilters(column),
  );

  $$OcrDocumentsTableFilterComposer get docId {
    final $$OcrDocumentsTableFilterComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.docId,
      referencedTable: $db.ocrDocuments,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$OcrDocumentsTableFilterComposer(
            $db: $db,
            $table: $db.ocrDocuments,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$OcrEntitiesTableOrderingComposer
    extends Composer<_$AppDatabase, $OcrEntitiesTable> {
  $$OcrEntitiesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get pageNo => $composableBuilder(
    column: $table.pageNo,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get kind => $composableBuilder(
    column: $table.kind,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get value => $composableBuilder(
    column: $table.value,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get normalized => $composableBuilder(
    column: $table.normalized,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get context => $composableBuilder(
    column: $table.context,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<double> get confidence => $composableBuilder(
    column: $table.confidence,
    builder: (column) => ColumnOrderings(column),
  );

  $$OcrDocumentsTableOrderingComposer get docId {
    final $$OcrDocumentsTableOrderingComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.docId,
      referencedTable: $db.ocrDocuments,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$OcrDocumentsTableOrderingComposer(
            $db: $db,
            $table: $db.ocrDocuments,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$OcrEntitiesTableAnnotationComposer
    extends Composer<_$AppDatabase, $OcrEntitiesTable> {
  $$OcrEntitiesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<int> get pageNo =>
      $composableBuilder(column: $table.pageNo, builder: (column) => column);

  GeneratedColumn<String> get kind =>
      $composableBuilder(column: $table.kind, builder: (column) => column);

  GeneratedColumn<String> get value =>
      $composableBuilder(column: $table.value, builder: (column) => column);

  GeneratedColumn<String> get normalized => $composableBuilder(
    column: $table.normalized,
    builder: (column) => column,
  );

  GeneratedColumn<String> get context =>
      $composableBuilder(column: $table.context, builder: (column) => column);

  GeneratedColumn<double> get confidence => $composableBuilder(
    column: $table.confidence,
    builder: (column) => column,
  );

  $$OcrDocumentsTableAnnotationComposer get docId {
    final $$OcrDocumentsTableAnnotationComposer composer = $composerBuilder(
      composer: this,
      getCurrentColumn: (t) => t.docId,
      referencedTable: $db.ocrDocuments,
      getReferencedColumn: (t) => t.id,
      builder:
          (
            joinBuilder, {
            $addJoinBuilderToRootComposer,
            $removeJoinBuilderFromRootComposer,
          }) => $$OcrDocumentsTableAnnotationComposer(
            $db: $db,
            $table: $db.ocrDocuments,
            $addJoinBuilderToRootComposer: $addJoinBuilderToRootComposer,
            joinBuilder: joinBuilder,
            $removeJoinBuilderFromRootComposer:
                $removeJoinBuilderFromRootComposer,
          ),
    );
    return composer;
  }
}

class $$OcrEntitiesTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $OcrEntitiesTable,
          OcrEntityRow,
          $$OcrEntitiesTableFilterComposer,
          $$OcrEntitiesTableOrderingComposer,
          $$OcrEntitiesTableAnnotationComposer,
          $$OcrEntitiesTableCreateCompanionBuilder,
          $$OcrEntitiesTableUpdateCompanionBuilder,
          (OcrEntityRow, $$OcrEntitiesTableReferences),
          OcrEntityRow,
          PrefetchHooks Function({bool docId})
        > {
  $$OcrEntitiesTableTableManager(_$AppDatabase db, $OcrEntitiesTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$OcrEntitiesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$OcrEntitiesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$OcrEntitiesTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<int> docId = const Value.absent(),
                Value<int?> pageNo = const Value.absent(),
                Value<String> kind = const Value.absent(),
                Value<String> value = const Value.absent(),
                Value<String?> normalized = const Value.absent(),
                Value<String?> context = const Value.absent(),
                Value<double?> confidence = const Value.absent(),
              }) => OcrEntitiesCompanion(
                id: id,
                docId: docId,
                pageNo: pageNo,
                kind: kind,
                value: value,
                normalized: normalized,
                context: context,
                confidence: confidence,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required int docId,
                Value<int?> pageNo = const Value.absent(),
                required String kind,
                required String value,
                Value<String?> normalized = const Value.absent(),
                Value<String?> context = const Value.absent(),
                Value<double?> confidence = const Value.absent(),
              }) => OcrEntitiesCompanion.insert(
                id: id,
                docId: docId,
                pageNo: pageNo,
                kind: kind,
                value: value,
                normalized: normalized,
                context: context,
                confidence: confidence,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$OcrEntitiesTable, OcrEntityRow>(table),
                  $$OcrEntitiesTableReferences(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: ({docId = false}) {
            return PrefetchHooks(
              db: db,
              explicitlyWatchedTables: [],
              addJoins:
                  <
                    T extends TableManagerState<
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic,
                      dynamic
                    >
                  >(state) {
                    if (docId) {
                      state = state.withJoin(
                        currentTable: table,
                        currentColumn: table.docId,
                        referencedTable: $$OcrEntitiesTableReferences
                            ._docIdTable(db),
                        referencedColumn: $$OcrEntitiesTableReferences
                            ._docIdTable(db)
                            .id,
                      ) as T;
                    }

                    return state;
                  },
              getPrefetchedDataCallback: (items) async {
                return [];
              },
            );
          },
        ),
      );
}

typedef $$OcrEntitiesTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $OcrEntitiesTable,
      OcrEntityRow,
      $$OcrEntitiesTableFilterComposer,
      $$OcrEntitiesTableOrderingComposer,
      $$OcrEntitiesTableAnnotationComposer,
      $$OcrEntitiesTableCreateCompanionBuilder,
      $$OcrEntitiesTableUpdateCompanionBuilder,
      (OcrEntityRow, $$OcrEntitiesTableReferences),
      OcrEntityRow,
      PrefetchHooks Function({bool docId})
    >;
typedef $$RecentFileEntriesTableCreateCompanionBuilder =
    RecentFileEntriesCompanion Function({
      Value<int> id,
      required String path,
      required String name,
      Value<int> sizeBytes,
      required String kind,
      required int addedAt,
    });
typedef $$RecentFileEntriesTableUpdateCompanionBuilder =
    RecentFileEntriesCompanion Function({
      Value<int> id,
      Value<String> path,
      Value<String> name,
      Value<int> sizeBytes,
      Value<String> kind,
      Value<int> addedAt,
    });

class $$RecentFileEntriesTableFilterComposer
    extends Composer<_$AppDatabase, $RecentFileEntriesTable> {
  $$RecentFileEntriesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get path => $composableBuilder(
    column: $table.path,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get sizeBytes => $composableBuilder(
    column: $table.sizeBytes,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get kind => $composableBuilder(
    column: $table.kind,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get addedAt => $composableBuilder(
    column: $table.addedAt,
    builder: (column) => ColumnFilters(column),
  );
}

class $$RecentFileEntriesTableOrderingComposer
    extends Composer<_$AppDatabase, $RecentFileEntriesTable> {
  $$RecentFileEntriesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get path => $composableBuilder(
    column: $table.path,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get sizeBytes => $composableBuilder(
    column: $table.sizeBytes,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get kind => $composableBuilder(
    column: $table.kind,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get addedAt => $composableBuilder(
    column: $table.addedAt,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$RecentFileEntriesTableAnnotationComposer
    extends Composer<_$AppDatabase, $RecentFileEntriesTable> {
  $$RecentFileEntriesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get path =>
      $composableBuilder(column: $table.path, builder: (column) => column);

  GeneratedColumn<String> get name =>
      $composableBuilder(column: $table.name, builder: (column) => column);

  GeneratedColumn<int> get sizeBytes =>
      $composableBuilder(column: $table.sizeBytes, builder: (column) => column);

  GeneratedColumn<String> get kind =>
      $composableBuilder(column: $table.kind, builder: (column) => column);

  GeneratedColumn<int> get addedAt =>
      $composableBuilder(column: $table.addedAt, builder: (column) => column);
}

class $$RecentFileEntriesTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $RecentFileEntriesTable,
          RecentFile,
          $$RecentFileEntriesTableFilterComposer,
          $$RecentFileEntriesTableOrderingComposer,
          $$RecentFileEntriesTableAnnotationComposer,
          $$RecentFileEntriesTableCreateCompanionBuilder,
          $$RecentFileEntriesTableUpdateCompanionBuilder,
          (
            RecentFile,
            BaseReferences<_$AppDatabase, $RecentFileEntriesTable, RecentFile>,
          ),
          RecentFile,
          PrefetchHooks Function()
        > {
  $$RecentFileEntriesTableTableManager(
    _$AppDatabase db,
    $RecentFileEntriesTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$RecentFileEntriesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$RecentFileEntriesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$RecentFileEntriesTableAnnotationComposer(
                $db: db,
                $table: table,
              ),
          updateCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                Value<String> path = const Value.absent(),
                Value<String> name = const Value.absent(),
                Value<int> sizeBytes = const Value.absent(),
                Value<String> kind = const Value.absent(),
                Value<int> addedAt = const Value.absent(),
              }) => RecentFileEntriesCompanion(
                id: id,
                path: path,
                name: name,
                sizeBytes: sizeBytes,
                kind: kind,
                addedAt: addedAt,
              ),
          createCompanionCallback:
              ({
                Value<int> id = const Value.absent(),
                required String path,
                required String name,
                Value<int> sizeBytes = const Value.absent(),
                required String kind,
                required int addedAt,
              }) => RecentFileEntriesCompanion.insert(
                id: id,
                path: path,
                name: name,
                sizeBytes: sizeBytes,
                kind: kind,
                addedAt: addedAt,
              ),
          withReferenceMapper: (p0) => p0
              .map(
                (e) => (
                  e.readTable<$RecentFileEntriesTable, RecentFile>(table),
                  BaseReferences<
                    _$AppDatabase,
                    $RecentFileEntriesTable,
                    RecentFile
                  >(db, table, e),
                ),
              )
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$RecentFileEntriesTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $RecentFileEntriesTable,
      RecentFile,
      $$RecentFileEntriesTableFilterComposer,
      $$RecentFileEntriesTableOrderingComposer,
      $$RecentFileEntriesTableAnnotationComposer,
      $$RecentFileEntriesTableCreateCompanionBuilder,
      $$RecentFileEntriesTableUpdateCompanionBuilder,
      (
        RecentFile,
        BaseReferences<_$AppDatabase, $RecentFileEntriesTable, RecentFile>,
      ),
      RecentFile,
      PrefetchHooks Function()
    >;

class $AppDatabaseManager {
  final _$AppDatabase _db;
  $AppDatabaseManager(this._db);
  $$SettingsEntriesTableTableManager get settingsEntries =>
      $$SettingsEntriesTableTableManager(_db, _db.settingsEntries);
  $$PipelinesTableTableManager get pipelines =>
      $$PipelinesTableTableManager(_db, _db.pipelines);
  $$CompressionProfilesTableTableManager get compressionProfiles =>
      $$CompressionProfilesTableTableManager(_db, _db.compressionProfiles);
  $$JobsTableTableManager get jobs => $$JobsTableTableManager(_db, _db.jobs);
  $$JobLogsTableTableManager get jobLogs =>
      $$JobLogsTableTableManager(_db, _db.jobLogs);
  $$FileHashesTableTableManager get fileHashes =>
      $$FileHashesTableTableManager(_db, _db.fileHashes);
  $$WatchFoldersTableTableManager get watchFolders =>
      $$WatchFoldersTableTableManager(_db, _db.watchFolders);
  $$SecureCardsTableTableManager get secureCards =>
      $$SecureCardsTableTableManager(_db, _db.secureCards);
  $$AuditLogsTableTableManager get auditLogs =>
      $$AuditLogsTableTableManager(_db, _db.auditLogs);
  $$OcrDocumentsTableTableManager get ocrDocuments =>
      $$OcrDocumentsTableTableManager(_db, _db.ocrDocuments);
  $$OcrPagesTableTableManager get ocrPages =>
      $$OcrPagesTableTableManager(_db, _db.ocrPages);
  $$OcrBlocksTableTableManager get ocrBlocks =>
      $$OcrBlocksTableTableManager(_db, _db.ocrBlocks);
  $$OcrEntitiesTableTableManager get ocrEntities =>
      $$OcrEntitiesTableTableManager(_db, _db.ocrEntities);
  $$RecentFileEntriesTableTableManager get recentFileEntries =>
      $$RecentFileEntriesTableTableManager(_db, _db.recentFileEntries);
}
