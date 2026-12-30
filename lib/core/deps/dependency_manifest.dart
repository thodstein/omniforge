import 'dart:convert';

/// Ошибка чтения/проверки манифеста зависимостей.
class DependencyException implements Exception {
  const DependencyException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => message;
}

/// Запись о пакете в манифесте зависимостей нашего репозитория.
class DependencyManifestEntry {
  DependencyManifestEntry({
    required this.id,
    required this.version,
    required this.fileName,
    required this.size,
    required this.sha256,
    required this.urls,
    this.notes = '',
  });

  final String id;
  final String version;
  final String fileName;
  final int size;
  final String sha256;
  final List<String> urls;
  final String notes;

  factory DependencyManifestEntry.fromJson(Map<String, Object?> raw) {
    final id = '${raw['id'] ?? ''}'.trim();
    final version = '${raw['version'] ?? ''}'.trim();
    final fileName = '${raw['file_name'] ?? ''}'.trim();
    final sizeRaw = raw['size'];
    final size = sizeRaw is int ? sizeRaw : int.tryParse('$sizeRaw');
    final sha256 = '${raw['sha256'] ?? ''}'.trim().toLowerCase();
    final rawUrls = raw['urls'];
    final urls = <String>[
      if (rawUrls is List)
        for (final item in rawUrls)
          if ('$item'.trim().isNotEmpty) '$item'.trim(),
    ];
    if (raw['url'] is String && '${raw['url']}'.trim().isNotEmpty) {
      urls.insert(0, '${raw['url']}'.trim());
    }
    if (id.isEmpty || version.isEmpty || fileName.isEmpty) {
      throw const DependencyException(
        'Манифест зависимостей: запись без id/version/file_name.',
      );
    }
    if (size == null || size <= 0) {
      throw DependencyException(
        'Манифест зависимостей: некорректный размер пакета «$id».',
      );
    }
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(sha256)) {
      throw DependencyException(
        'Манифест зависимостей: некорректный SHA-256 пакета «$id».',
      );
    }
    if (urls.isEmpty) {
      throw DependencyException(
        'Манифест зависимостей: у пакета «$id» нет URL.',
      );
    }
    // Защита от выхода за пределы каталога при распаковке.
    if (fileName.contains('/') ||
        fileName.contains('\\') ||
        fileName.contains('..')) {
      throw DependencyException(
        'Манифест зависимостей: недопустимое имя файла «$fileName».',
      );
    }
    return DependencyManifestEntry(
      id: id,
      version: version,
      fileName: fileName,
      size: size,
      sha256: sha256,
      urls: List<String>.unmodifiable(urls),
      notes: '${raw['notes'] ?? ''}',
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'version': version,
    'file_name': fileName,
    'size': size,
    'sha256': sha256,
    'urls': urls,
    if (notes.isNotEmpty) 'notes': notes,
  };
}

/// Манифест зависимостей приложения, публикуемый в нашем репозитории.
class DependencyManifest {
  DependencyManifest({
    required this.format,
    required this.releaseTag,
    required this.packages,
    this.updatedAt = '',
  });

  final int format;
  final String releaseTag;
  final Map<String, DependencyManifestEntry> packages;
  final String updatedAt;

  factory DependencyManifest.fromJson(Map<String, Object?> raw) {
    final format = raw['format'];
    final formatValue = format is int ? format : int.tryParse('$format');
    if (formatValue != 1) {
      throw DependencyException(
        'Манифест зависимостей: неподдерживаемый формат «$format».',
      );
    }
    final releaseTag = '${raw['release_tag'] ?? 'deps-latest'}'.trim();
    final rawPackages = raw['packages'];
    final packages = <String, DependencyManifestEntry>{};
    if (rawPackages is List) {
      for (final item in rawPackages) {
        if (item is! Map) {
          throw const DependencyException(
            'Манифест зависимостей: элемент packages должен быть объектом.',
          );
        }
        final entry = DependencyManifestEntry.fromJson(
          item.map((key, value) => MapEntry('$key', value)),
        );
        if (packages.containsKey(entry.id)) {
          throw DependencyException(
            'Манифест зависимостей: дубликат пакета «${entry.id}».',
          );
        }
        packages[entry.id] = entry;
      }
    } else if (rawPackages is Map) {
      for (final entry in rawPackages.entries) {
        final value = entry.value;
        if (value is! Map) {
          throw const DependencyException(
            'Манифест зависимостей: описание пакета должно быть объектом.',
          );
        }
        final map = value.map((key, val) => MapEntry('$key', val))
          ..putIfAbsent('id', () => '${entry.key}');
        packages['${entry.key}'] = DependencyManifestEntry.fromJson(map);
      }
    } else {
      throw const DependencyException(
        'Манифест зависимостей: отсутствует список packages.',
      );
    }
    return DependencyManifest(
      format: formatValue ?? 1,
      releaseTag: releaseTag.isEmpty ? 'deps-latest' : releaseTag,
      packages: Map<String, DependencyManifestEntry>.unmodifiable(packages),
      updatedAt: '${raw['updated_at'] ?? ''}',
    );
  }

  factory DependencyManifest.parse(String jsonText) {
    final Object? decoded;
    try {
      decoded = jsonDecode(jsonText);
    } on FormatException catch (error) {
      throw DependencyException(
        'Манифест зависимостей: некорректный JSON (${error.message}).',
        cause: error,
      );
    }
    if (decoded is! Map) {
      throw const DependencyException(
        'Манифест зависимостей: ожидался JSON-объект.',
      );
    }
    return DependencyManifest.fromJson(
      decoded.map((key, value) => MapEntry('$key', value)),
    );
  }

  DependencyManifestEntry? entryFor(String packageId) => packages[packageId];
}
