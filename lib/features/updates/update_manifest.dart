import '../../core/app_version.dart';

final RegExp _sha256Pattern = RegExp(r'^[0-9a-f]{64}$');
final RegExp _controlCharsPattern = RegExp(r'[\x00-\x1f\x7f]');

String _requireSha256(Object? raw, String label) {
  if (raw is! String) {
    throw FormatException('$label: отсутствует контрольная сумма SHA-256.');
  }
  final normalized = raw.trim().toLowerCase();
  if (!_sha256Pattern.hasMatch(normalized)) {
    throw FormatException('$label: некорректная контрольная сумма SHA-256.');
  }
  return normalized;
}

int _requirePositiveSize(Object? raw, String label) {
  final int? size;
  if (raw is int) {
    size = raw;
  } else if (raw is num && raw.isFinite && raw == raw.truncateToDouble()) {
    size = raw.toInt();
  } else {
    size = null;
  }
  if (size == null || size <= 0) {
    throw FormatException('$label: размер файла должен быть положительным.');
  }
  return size;
}

String _requireFileName(Object? raw, String label) {
  if (raw is! String) {
    throw FormatException('$label: отсутствует имя файла.');
  }
  final name = raw.trim();
  if (name.isEmpty ||
      name.length > 255 ||
      name.contains('/') ||
      name.contains('\\') ||
      name.contains('..') ||
      _controlCharsPattern.hasMatch(name)) {
    throw FormatException('$label: недопустимое имя файла «$raw».');
  }
  return name;
}

bool _isValidUrl(String value) {
  if (value.isEmpty ||
      value.contains(' ') ||
      _controlCharsPattern.hasMatch(value)) {
    return false;
  }
  final uri = Uri.tryParse(value);
  if (uri == null) return false;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'https' && scheme != 'http') return false;
  if (uri.host.isEmpty || uri.userInfo.isNotEmpty) return false;
  return true;
}

List<String> _parseUrlList(Object? raw, String label) {
  if (raw == null) return const <String>[];
  if (raw is! List) {
    throw FormatException('$label: список ссылок должен быть массивом.');
  }
  final result = <String>[];
  for (final item in raw) {
    if (item is! String) {
      throw FormatException('$label: ссылка должна быть строкой.');
    }
    final value = item.trim();
    if (!_isValidUrl(value)) {
      throw FormatException('$label: некорректная ссылка «$item».');
    }
    result.add(value);
  }
  return result;
}

/// Часть большого файла, опубликованная в CDN-ветке `dist` (файлы ≤ 19 МиБ
/// целиком помещаются в jsDelivr, большие APK режутся на части ≤ 18 МиБ).
class UpdateAssetPart {
  const UpdateAssetPart({
    required this.fileName,
    required this.size,
    required this.sha256,
    this.urls = const <String>[],
  });

  final String fileName;
  final int size;
  final String sha256;

  /// Готовые URL части из манифеста (jsDelivr → raw.githack → raw.githubusercontent).
  final List<String> urls;

  factory UpdateAssetPart.fromJson(Map<String, dynamic> json) {
    const label = 'Часть обновления';
    final fileName = _requireFileName(json['file_name'], label);
    return UpdateAssetPart(
      fileName: fileName,
      size: _requirePositiveSize(json['size'], '$label «$fileName»'),
      sha256: _requireSha256(json['sha256'], '$label «$fileName»'),
      urls: List<String>.unmodifiable(
        _parseUrlList(json['urls'], '$label «$fileName»'),
      ),
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'file_name': fileName,
    'size': size,
    'sha256': sha256,
    'urls': urls,
  };
}

/// Один загружаемый артефакт из [UpdateManifest].
class UpdateAsset {
  const UpdateAsset({
    required this.fileName,
    required this.size,
    required this.sha256,
    required this.url,
    this.mirrors = const <String>[],
    this.parts = const <UpdateAssetPart>[],
  });

  final String fileName;
  final int size;
  final String sha256;
  final String url;
  final List<String> mirrors;

  /// Если не пусто — файл скачивается по частям из CDN и собирается локально.
  final List<UpdateAssetPart> parts;

  bool get isChunked => parts.isNotEmpty;

  factory UpdateAsset.fromJson(Map<String, dynamic> json) {
    final fileName = _requireFileName(json['file_name'], 'Ассет обновления');
    final label = 'Ассет «$fileName»';
    final size = _requirePositiveSize(json['size'], label);
    final sha256 = _requireSha256(json['sha256'], label);
    final rawUrl = json['url'];
    if (rawUrl != null && rawUrl is! String) {
      throw FormatException('$label: ссылка на файл должна быть строкой.');
    }
    final url = rawUrl == null ? '' : (rawUrl as String).trim();
    if (url.isNotEmpty && !_isValidUrl(url)) {
      throw FormatException('$label: некорректная ссылка «$url».');
    }
    final mirrors = _parseUrlList(json['mirrors'], '$label: зеркала');
    final rawParts = json['parts'];
    final parts = <UpdateAssetPart>[];
    if (rawParts != null) {
      if (rawParts is! List) {
        throw FormatException('$label: поле parts должно быть массивом.');
      }
      for (final item in rawParts) {
        if (item is! Map) {
          throw FormatException(
            '$label: часть обновления должна быть объектом.',
          );
        }
        try {
          parts.add(
            UpdateAssetPart.fromJson(
              item.map((k, v) => MapEntry(k.toString(), v)),
            ),
          );
        } on FormatException catch (error) {
          throw FormatException('$label: ${error.message}');
        }
      }
    }
    if (url.isEmpty && mirrors.isEmpty && parts.isEmpty) {
      throw FormatException('$label: не указаны ссылки на файл обновления.');
    }
    return UpdateAsset(
      fileName: fileName,
      size: size,
      sha256: sha256,
      url: url,
      mirrors: List<String>.unmodifiable(mirrors),
      parts: List<UpdateAssetPart>.unmodifiable(parts),
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'file_name': fileName,
    'size': size,
    'sha256': sha256,
    'url': url,
    'mirrors': mirrors,
    if (parts.isNotEmpty)
      'parts': parts.map((part) => part.toJson()).toList(growable: false),
  };

  /// Кандидаты URL в порядке приоритета: основной GitHub URL → зеркала из
  /// манифеста → зеркала, построенные из [templates] (`{url}`).
  List<String> candidateUrls(List<String> templates) {
    final result = <String>[];
    void add(String value) {
      final trimmed = value.trim();
      if (trimmed.isNotEmpty && !result.contains(trimmed)) {
        result.add(trimmed);
      }
    }

    add(url);
    mirrors.forEach(add);
    if (url.isNotEmpty) {
      for (final template in templates) {
        final trimmed = template.trim();
        // Шаблон зеркала обязан содержать плейсхолдер {url}; иначе это не шаблон.
        if (trimmed.isEmpty || !trimmed.contains('{url}')) continue;
        add(trimmed.replaceAll('{url}', url));
      }
    }
    return result;
  }

  String get sizeLabel {
    if (size <= 0) return '';
    if (size < 1024) return '$size Б';
    if (size < 1024 * 1024) return '${(size / 1024).toStringAsFixed(1)} КБ';
    return '${(size / (1024 * 1024)).toStringAsFixed(1)} МБ';
  }
}

/// Разобранный `omniforge_update.json` (публикуется CI в Release и ветку `updates`).
class UpdateManifest {
  const UpdateManifest({
    required this.format,
    required this.version,
    required this.build,
    required this.releaseTag,
    required this.releasedAt,
    required this.notes,
    required this.assets,
  });

  final int format;
  final String version;
  final int build;
  final String releaseTag;
  final String releasedAt;
  final String notes;
  final Map<String, UpdateAsset> assets;

  factory UpdateManifest.fromJson(Map<String, dynamic> json) {
    final rawFormat = json['format'];
    final format = rawFormat is int
        ? rawFormat
        : (rawFormat is num &&
                  rawFormat.isFinite &&
                  rawFormat == rawFormat.truncateToDouble()
              ? rawFormat.toInt()
              : null);
    if (format != 2) {
      throw FormatException(
        'Манифест обновлений: неподдерживаемый формат «${json['format']}» '
        '(ожидается 2).',
      );
    }
    final rawAssets = json['assets'];
    final assets = <String, UpdateAsset>{};
    if (rawAssets != null) {
      if (rawAssets is! Map) {
        throw const FormatException(
          'Манифест обновлений: поле assets должно быть объектом.',
        );
      }
      for (final entry in rawAssets.entries) {
        final key = entry.key.toString().trim();
        if (key.isEmpty) {
          throw const FormatException(
            'Манифест обновлений: пустой ключ ассета.',
          );
        }
        final value = entry.value;
        if (value is! Map) {
          throw FormatException(
            'Манифест обновлений: описание ассета «$key» должно быть объектом.',
          );
        }
        try {
          assets[key] = UpdateAsset.fromJson(
            value.map((k, v) => MapEntry(k.toString(), v)),
          );
        } on FormatException catch (error) {
          throw FormatException(
            'Манифест обновлений: ассет «$key»: ${error.message}',
          );
        }
      }
    }
    return UpdateManifest(
      format: 2,
      version: (json['version'] ?? '').toString().trim(),
      build: (json['build'] as num?)?.toInt() ?? 0,
      releaseTag: (json['release_tag'] ?? '').toString(),
      releasedAt: (json['released_at'] ?? '').toString(),
      notes: (json['notes'] ?? '').toString(),
      assets: assets,
    );
  }

  UpdateAsset? assetFor(String platformKey) => assets[platformKey];

  /// Версия манифеста; `null`, если строка версии некорректна.
  AppVersion? get parsedVersion => AppVersion.tryParse(version, build: build);

  bool isNewerThan(AppVersion current) {
    final candidate = parsedVersion;
    if (candidate == null) return false;
    return candidate.compareNewer(current) > 0;
  }

  String get displayVersion => build > 0 ? '$version (сборка $build)' : version;
}

/// Итог проверки обновлений по всем источникам манифеста.
class UpdateCheckResult {
  const UpdateCheckResult({
    this.manifest,
    this.sourceUrl = '',
    this.updateAvailable = false,
    this.error,
  });

  final UpdateManifest? manifest;
  final String sourceUrl;
  final bool updateAvailable;
  final String? error;

  bool get ok => manifest != null;
}
