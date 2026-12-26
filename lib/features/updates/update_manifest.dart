import '../../core/app_version.dart';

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
    final rawUrls = json['urls'];
    return UpdateAssetPart(
      fileName: (json['file_name'] ?? '').toString(),
      size: (json['size'] as num?)?.toInt() ?? 0,
      sha256: (json['sha256'] ?? '').toString().toLowerCase(),
      urls: rawUrls is List
          ? rawUrls
                .map((item) => item.toString().trim())
                .where((item) => item.isNotEmpty)
                .toList(growable: false)
          : const <String>[],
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
    final rawMirrors = json['mirrors'];
    final rawParts = json['parts'];
    return UpdateAsset(
      fileName: (json['file_name'] ?? '').toString(),
      size: (json['size'] as num?)?.toInt() ?? 0,
      sha256: (json['sha256'] ?? '').toString().toLowerCase(),
      url: (json['url'] ?? '').toString(),
      mirrors: rawMirrors is List
          ? rawMirrors
                .map((item) => item.toString().trim())
                .where((item) => item.isNotEmpty)
                .toList(growable: false)
          : const <String>[],
      parts: rawParts is List
          ? rawParts
                .whereType<Map>()
                .map(
                  (item) => UpdateAssetPart.fromJson(
                    item.map((k, v) => MapEntry(k.toString(), v)),
                  ),
                )
                .toList(growable: false)
          : const <UpdateAssetPart>[],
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
    final rawAssets = json['assets'];
    final assets = <String, UpdateAsset>{};
    if (rawAssets is Map) {
      for (final entry in rawAssets.entries) {
        final value = entry.value;
        if (value is Map) {
          assets[entry.key.toString()] = UpdateAsset.fromJson(
            value.map((k, v) => MapEntry(k.toString(), v)),
          );
        }
      }
    }
    return UpdateManifest(
      format: (json['format'] as num?)?.toInt() ?? 1,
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
