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

  static final RegExp _controlChars = RegExp(r'[\x00-\x1f\x7f]');

  factory DependencyManifestEntry.fromJson(Map<String, Object?> raw) {
    final id = '${raw['id'] ?? ''}'.trim();
    final version = '${raw['version'] ?? ''}'.trim();
    final fileName = '${raw['file_name'] ?? ''}'.trim();
    final sizeRaw = raw['size'];
    final size = sizeRaw is int ? sizeRaw : int.tryParse('$sizeRaw');
    final sha256 = '${raw['sha256'] ?? ''}'.trim().toLowerCase();
    final rawUrls = raw['urls'];
    if (rawUrls != null && rawUrls is! List) {
      throw const DependencyException(
        'Манифест зависимостей: поле urls должно быть массивом.',
      );
    }
    final urls = <String>[
      if (rawUrls is List)
        for (final item in rawUrls)
          if ('$item'.trim().isNotEmpty) '$item'.trim(),
    ];
    final rawUrl = raw['url'];
    if (rawUrl != null && rawUrl is! String) {
      throw const DependencyException(
        'Манифест зависимостей: поле url должно быть строкой.',
      );
    }
    if (rawUrl is String && rawUrl.trim().isNotEmpty) {
      urls.insert(0, rawUrl.trim());
    }
    if (id.isEmpty || version.isEmpty || fileName.isEmpty) {
      throw const DependencyException(
        'Манифест зависимостей: запись без id/version/file_name.',
      );
    }
    if (id.length > DependencyManifest.maxIdLength ||
        _controlChars.hasMatch(id) ||
        RegExp(r'\s').hasMatch(id)) {
      throw DependencyException(
        'Манифест зависимостей: недопустимый идентификатор пакета «$id».',
      );
    }
    if (version.length > DependencyManifest.maxVersionLength ||
        _controlChars.hasMatch(version)) {
      throw DependencyException(
        'Манифест зависимостей: недопустимая версия пакета «$id».',
      );
    }
    if (size == null || size <= 0) {
      throw DependencyException(
        'Манифест зависимостей: некорректный размер пакета «$id».',
      );
    }
    if (size > DependencyManifest.maxPackageBytes) {
      throw DependencyException(
        'Манифест зависимостей: размер пакета «$id» превышает допустимый '
        'предел (${DependencyManifest.maxPackageBytes} байт).',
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
    if (urls.length > DependencyManifest.maxUrlsPerPackage) {
      throw DependencyException(
        'Манифест зависимостей: у пакета «$id» слишком много URL '
        '(максимум ${DependencyManifest.maxUrlsPerPackage}).',
      );
    }
    for (final url in urls) {
      if (!_isValidManifestUrl(url)) {
        throw DependencyException(
          'Манифест зависимостей: недопустимый URL пакета «$id»: $url',
        );
      }
    }
    // Защита от выхода за пределы каталога при распаковке.
    if (fileName.length > DependencyManifest.maxFileNameLength ||
        fileName.contains('/') ||
        fileName.contains('\\') ||
        fileName.contains('..') ||
        fileName.contains(':') ||
        _controlChars.hasMatch(fileName) ||
        fileName.startsWith('.') ||
        fileName.endsWith('.') ||
        fileName.endsWith(' ')) {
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

bool _isValidManifestUrl(String value) {
  if (value.isEmpty ||
      value.length > DependencyManifest.maxUrlLength ||
      value.contains(' ') ||
      RegExp(r'[\x00-\x1f\x7f]').hasMatch(value)) {
    return false;
  }
  final uri = Uri.tryParse(value);
  if (uri == null) return false;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'https' && scheme != 'http') return false;
  return uri.host.isNotEmpty && uri.userInfo.isEmpty;
}

/// Манифест зависимостей приложения, публикуемый в нашем репозитории.
class DependencyManifest {
  DependencyManifest({
    required this.format,
    required this.releaseTag,
    required this.packages,
    this.updatedAt = '',
  });

  static const int supportedFormat = 1;
  static const int maxPackages = 64;
  static const int maxUrlsPerPackage = 16;
  static const int maxUrlLength = 2048;
  static const int maxIdLength = 64;
  static const int maxVersionLength = 64;
  static const int maxFileNameLength = 255;
  static const int maxPackageBytes = 2 * 1024 * 1024 * 1024;
  static const int maxTotalPackagesBytes = 8 * 1024 * 1024 * 1024;

  final int format;
  final String releaseTag;
  final Map<String, DependencyManifestEntry> packages;
  final String updatedAt;

  factory DependencyManifest.fromJson(Map<String, Object?> raw) {
    final format = raw['format'];
    final formatValue = format is int ? format : int.tryParse('$format');
    if (formatValue != supportedFormat) {
      throw DependencyException(
        'Манифест зависимостей: неподдерживаемый формат «$format».',
      );
    }
    final releaseTag = '${raw['release_tag'] ?? 'deps-latest'}'.trim();
    final rawPackages = raw['packages'];
    final packages = <String, DependencyManifestEntry>{};
    var totalPackageBytes = 0;
    void addPackage(String key, DependencyManifestEntry entry) {
      if (packages.containsKey(key)) {
        throw DependencyException(
          'Манифест зависимостей: дубликат пакета «$key».',
        );
      }
      if (packages.length >= maxPackages) {
        throw DependencyException(
          'Манифест зависимостей: слишком много пакетов '
          '(максимум $maxPackages).',
        );
      }
      totalPackageBytes += entry.size;
      if (totalPackageBytes > maxTotalPackagesBytes) {
        throw DependencyException(
          'Манифест зависимостей: суммарный размер пакетов превышает '
          'допустимый предел ($maxTotalPackagesBytes байт).',
        );
      }
      packages[key] = entry;
    }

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
        addPackage(entry.id, entry);
      }
    } else if (rawPackages is Map) {
      for (final entry in rawPackages.entries) {
        final value = entry.value;
        if (value is! Map) {
          throw const DependencyException(
            'Манифест зависимостей: описание пакета должно быть объектом.',
          );
        }
        final key = '${entry.key}'.trim();
        if (key.isEmpty) {
          throw const DependencyException(
            'Манифест зависимостей: пустой идентификатор пакета.',
          );
        }
        final map = value.map((key, val) => MapEntry('$key', val))
          ..putIfAbsent('id', () => key);
        addPackage(key, DependencyManifestEntry.fromJson(map));
      }
    } else {
      throw const DependencyException(
        'Манифест зависимостей: отсутствует список packages.',
      );
    }
    return DependencyManifest(
      format: supportedFormat,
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
