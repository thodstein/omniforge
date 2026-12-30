import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../app_config.dart';
import '../logging/app_logger.dart';
import '../process/cancellation.dart';
import 'dependency_catalog.dart';
import 'dependency_manifest.dart';

/// Этап установки компонента.
enum DependencyInstallStage { manifest, download, verify, extract, done }

/// Прогресс установки компонента.
class DependencyInstallProgress {
  const DependencyInstallProgress({
    required this.packageId,
    required this.stage,
    this.receivedBytes = 0,
    this.totalBytes = 0,
  });

  final String packageId;
  final DependencyInstallStage stage;
  final int receivedBytes;
  final int totalBytes;

  double get fraction {
    if (stage == DependencyInstallStage.done) return 1;
    if (totalBytes <= 0) return 0;
    return (receivedBytes / totalBytes).clamp(0, 1);
  }
}

/// Состояние установки пакета (маркер в `.omni-deps/`).
class DependencyInstallRecord {
  const DependencyInstallRecord({
    required this.packageId,
    required this.version,
    required this.sha256,
    required this.installedAt,
  });

  final String packageId;
  final String version;
  final String sha256;
  final DateTime installedAt;

  Map<String, Object?> toJson() => <String, Object?>{
    'package_id': packageId,
    'version': version,
    'sha256': sha256,
    'installed_at': installedAt.toUtc().toIso8601String(),
  };

  static DependencyInstallRecord? tryParse(String packageId, Object? raw) {
    if (raw is! Map) return null;
    final version = '${raw['version'] ?? ''}'.trim();
    final sha = '${raw['sha256'] ?? ''}'.trim();
    final installedAt = DateTime.tryParse('${raw['installed_at'] ?? ''}');
    if (version.isEmpty || sha.isEmpty || installedAt == null) return null;
    return DependencyInstallRecord(
      packageId: packageId,
      version: version,
      sha256: sha,
      installedAt: installedAt,
    );
  }
}

/// Итог пакетной установки «Установить все».
class DependencyBatchResult {
  const DependencyBatchResult({
    required this.installed,
    required this.failures,
  });

  final List<String> installed;
  final Map<String, Object> failures;
}

/// Установщик компонентов OmniForge из нашего репозитория.
///
/// Манифест и архивы загружаются только с доменов нашего репозитория
/// (`github.com`, `raw.githubusercontent.com`, `raw.githack.com`,
/// `cdn.jsdelivr.net`, `release-assets.githubusercontent.com`). Каждый архив
/// проверяется по размеру и SHA-256 и распаковывается безопасно (без выхода за
/// пределы каталогов `engines/` и `models/`).
class DependencyInstaller {
  DependencyInstaller({
    required this.enginesDir,
    required this.modelsDir,
    required this.client,
    this.tempDir,
    List<String>? manifestUrls,
  }) : _manifestUrls = manifestUrls ?? defaultManifestUrls;

  final Directory enginesDir;
  final Directory modelsDir;
  final http.Client client;
  final Directory? tempDir;
  final List<String> _manifestUrls;

  DependencyManifest? _manifest;

  static List<String> get defaultManifestUrls =>
      AppConfig.dependencyManifestUrls;

  static const Set<String> allowedHosts = <String>{
    'github.com',
    'raw.githubusercontent.com',
    'raw.githack.com',
    'cdn.jsdelivr.net',
    'release-assets.githubusercontent.com',
    'objects.githubusercontent.com',
  };

  /// Допустимые хосты URL (только наш репозиторий и его зеркала).
  static bool isAllowedUrl(String raw) {
    final uri = Uri.tryParse(raw);
    if (uri == null || uri.host.isEmpty) return false;
    if (uri.scheme == 'http') {
      return uri.host == '127.0.0.1' || uri.host == 'localhost';
    }
    if (uri.scheme != 'https') return false;
    return allowedHosts.contains(uri.host.toLowerCase());
  }

  /// Загружает и проверяет манифест компонентов из нашего репозитория.
  Future<DependencyManifest> fetchManifest({
    CancellationToken? cancel,
    bool force = false,
  }) async {
    if (!force && _manifest != null) return _manifest!;
    DependencyException? lastError;
    for (final url in _manifestUrls) {
      cancel?.throwIfCancelled();
      if (!isAllowedUrl(url)) {
        lastError = DependencyException(
          'Недопустимый источник манифеста компонентов: $url',
        );
        continue;
      }
      try {
        final response = await client
            .get(
              Uri.parse(url),
              headers: const <String, String>{
                'Accept': 'application/json',
                'User-Agent': 'OmniForge-Dependencies/1.0',
              },
            )
            .timeout(const Duration(seconds: 30));
        if (response.statusCode != 200) {
          lastError = DependencyException(
            'Манифест компонентов недоступен ($url): HTTP ${response.statusCode}.',
          );
          continue;
        }
        final manifest = DependencyManifest.parse(
          utf8.decode(response.bodyBytes),
        );
        _manifest = manifest;
        return manifest;
      } on Object catch (error) {
        lastError = DependencyException(
          'Не удалось получить манифест компонентов из нашего репозитория: $error',
          cause: error,
        );
      }
    }
    throw lastError ??
        const DependencyException(
          'Не удалось получить манифест компонентов из нашего репозитория.',
        );
  }

  /// Читает маркеры установленных пакетов.
  Future<Map<String, DependencyInstallRecord?>> readRecords() async {
    final dir = Directory(p.join(enginesDir.path, '.omni-deps'));
    final result = <String, DependencyInstallRecord?>{};
    for (final package in kDependencyPackages) {
      final file = File(p.join(dir.path, '${package.id}.json'));
      DependencyInstallRecord? record;
      if (await file.exists()) {
        try {
          record = DependencyInstallRecord.tryParse(
            package.id,
            jsonDecode(await file.readAsString()),
          );
        } on Object catch (error) {
          AppLogger.debug(
            'deps',
            'Повреждён маркер установки ${package.id}: $error',
          );
        }
      }
      result[package.id] = record;
    }
    return result;
  }

  /// Все ли обязательные файлы пакета присутствуют на диске.
  bool hasRequiredFiles(DependencyPackage package) {
    for (final relative in package.requiredFiles) {
      final normalized = relative.replaceAll('\\', '/');
      final File file;
      if (normalized.startsWith('models/')) {
        file = File(
          p.join(modelsDir.path, normalized.substring('models/'.length)),
        );
      } else {
        file = File(p.join(enginesDir.path, normalized));
      }
      if (!file.existsSync() || file.lengthSync() <= 0) return false;
    }
    return true;
  }

  /// Установлен ли пакет (файлы на месте и/или есть маркер установки).
  bool isPackageInstalled(
    DependencyPackage package, {
    Map<String, DependencyInstallRecord?>? records,
  }) {
    if (!hasRequiredFiles(package)) return false;
    if (records == null) return true;
    return records.containsKey(package.id);
  }

  /// Устанавливает один компонент из нашего репозитория.
  Future<DependencyInstallRecord> installPackage(
    DependencyPackage package, {
    void Function(DependencyInstallProgress progress)? onProgress,
    CancellationToken? cancel,
  }) async {
    cancel?.throwIfCancelled();
    onProgress?.call(
      DependencyInstallProgress(
        packageId: package.id,
        stage: DependencyInstallStage.manifest,
      ),
    );
    final manifest = await fetchManifest(cancel: cancel);
    final entry = manifest.entryFor(package.id);
    if (entry == null) {
      throw DependencyException(
        'Компонент «${package.id}» отсутствует в манифесте нашего репозитория.',
      );
    }
    await enginesDir.create(recursive: true);
    await modelsDir.create(recursive: true);
    final tempRoot =
        tempDir ?? Directory.systemTemp.createTempSync('omniforge_deps_');
    if (tempDir != null) {
      await tempRoot.create(recursive: true);
    }
    final work = await tempRoot.createTemp('install_${package.id}_');
    final archiveFile = File(p.join(work.path, entry.fileName));
    DependencyException? lastError;
    try {
      for (final url in entry.urls) {
        cancel?.throwIfCancelled();
        if (!isAllowedUrl(url)) {
          lastError = DependencyException(
            'Недопустимый источник пакета «${package.id}»: $url',
          );
          continue;
        }
        try {
          await _downloadToFile(
            url: url,
            target: archiveFile,
            entry: entry,
            packageId: package.id,
            onProgress: onProgress,
            cancel: cancel,
          );
          lastError = null;
          break;
        } on Object catch (error) {
          lastError = error is DependencyException
              ? error
              : DependencyException(
                  'Не удалось скачать компонент «${package.id}»: $error',
                  cause: error,
                );
          AppLogger.warn('deps', 'Источник ${entry.id} недоступен: $error');
        }
      }
      if (lastError != null) throw lastError;
      cancel?.throwIfCancelled();
      onProgress?.call(
        DependencyInstallProgress(
          packageId: package.id,
          stage: DependencyInstallStage.extract,
        ),
      );
      await _extractReadOnlySources(archiveFile, package.id, cancel: cancel);
      final record = DependencyInstallRecord(
        packageId: package.id,
        version: entry.version,
        sha256: entry.sha256,
        installedAt: DateTime.now().toUtc(),
      );
      await _writeRecord(record);
      onProgress?.call(
        DependencyInstallProgress(
          packageId: package.id,
          stage: DependencyInstallStage.done,
          receivedBytes: entry.size,
          totalBytes: entry.size,
        ),
      );
      return record;
    } finally {
      if (await work.exists()) {
        try {
          await work.delete(recursive: true);
        } on FileSystemException catch (error) {
          AppLogger.debug('deps', 'Очистка временного каталога: $error');
        }
      }
      if (tempDir == null && await tempRoot.exists()) {
        try {
          await tempRoot.delete(recursive: true);
        } on FileSystemException catch (error) {
          AppLogger.debug('deps', 'Очистка временного каталога: $error');
        }
      }
    }
  }

  /// Устанавливает несколько компонентов последовательно.
  Future<DependencyBatchResult> installAll(
    Iterable<DependencyPackage> packages, {
    void Function(DependencyInstallProgress progress)? onProgress,
    CancellationToken? cancel,
  }) async {
    final installed = <String>[];
    final failures = <String, Object>{};
    for (final package in packages) {
      cancel?.throwIfCancelled();
      try {
        await installPackage(package, onProgress: onProgress, cancel: cancel);
        installed.add(package.id);
      } on Object catch (error) {
        failures[package.id] = error;
        AppLogger.warn('deps', 'Ошибка установки ${package.id}: $error');
      }
    }
    return DependencyBatchResult(installed: installed, failures: failures);
  }

  Future<void> _downloadToFile({
    required String url,
    required File target,
    required DependencyManifestEntry entry,
    required String packageId,
    void Function(DependencyInstallProgress progress)? onProgress,
    CancellationToken? cancel,
  }) async {
    final request = http.Request('GET', Uri.parse(url))
      ..headers.addAll(const <String, String>{
        'Accept': 'application/octet-stream',
        'User-Agent': 'OmniForge-Dependencies/1.0',
      });
    final response = await client
        .send(request)
        .timeout(const Duration(seconds: 60));
    if (response.statusCode != 200) {
      await response.stream.drain<void>();
      throw DependencyException(
        'HTTP ${response.statusCode} при загрузке пакета «$packageId».',
      );
    }
    if (response.contentLength != null &&
        response.contentLength! > 0 &&
        response.contentLength != entry.size) {
      await response.stream.drain<void>();
      throw DependencyException(
        'Размер пакета «$packageId» не совпадает с манифестом '
        '(${response.contentLength} вместо ${entry.size}).',
      );
    }
    final digestSink = _DigestSink();
    final shaSink = sha256.startChunkedConversion(digestSink);
    final sink = target.openWrite();
    var received = 0;
    try {
      await for (final chunk in response.stream.timeout(
        const Duration(seconds: 60),
      )) {
        cancel?.throwIfCancelled();
        received += chunk.length;
        if (received > entry.size) {
          throw DependencyException(
            'Пакет «$packageId» превысил заявленный размер ${entry.size} байт.',
          );
        }
        shaSink.add(chunk);
        sink.add(chunk);
        onProgress?.call(
          DependencyInstallProgress(
            packageId: packageId,
            stage: DependencyInstallStage.download,
            receivedBytes: received,
            totalBytes: entry.size,
          ),
        );
      }
      await sink.flush();
    } finally {
      await sink.close();
      shaSink.close();
    }
    if (received != entry.size) {
      throw DependencyException(
        'Загрузка пакета «$packageId» неполная: $received из ${entry.size} байт.',
      );
    }
    final actualSha = digestSink.value?.toString() ?? '';
    if (actualSha != entry.sha256) {
      throw DependencyException(
        'SHA-256 пакета «$packageId» не совпадает с манифестом.',
      );
    }
    onProgress?.call(
      DependencyInstallProgress(
        packageId: packageId,
        stage: DependencyInstallStage.verify,
        receivedBytes: received,
        totalBytes: entry.size,
      ),
    );
  }

  /// Распаковывает архив во временный каталог и переносит файлы в `engines/`
  /// и `models/` только после успешной проверки всех путей.
  Future<void> _extractReadOnlySources(
    File archiveFile,
    String packageId, {
    CancellationToken? cancel,
  }) async {
    final staging = await Directory.systemTemp.createTemp(
      'omniforge_deps_extract_',
    );
    InputFileStream? input;
    try {
      final Archive archive;
      try {
        input = await InputFileStream.openAsync(archiveFile.path);
        archive = ZipDecoder().decodeStream(input, verify: true);
      } on Object catch (error) {
        throw DependencyException(
          'Пакет «$packageId» повреждён: не удалось открыть ZIP ($error).',
          cause: error,
        );
      }
      final stagedFiles = <({File source, File destination})>[];
      for (final entry in archive.files) {
        cancel?.throwIfCancelled();
        if (entry.isDirectory) continue;
        if (!entry.isFile) {
          throw DependencyException(
            'Пакет «$packageId» содержит недопустимую запись «${entry.name}».',
          );
        }
        final normalized = entry.name.replaceAll('\\', '/');
        final destination = _resolveTargetPath(normalized, packageId);
        final staged = File(
          p.join(
            staging.path,
            'files',
            normalized.replaceAll('/', p.separator),
          ),
        );
        await staged.parent.create(recursive: true);
        final bytes = entry.readBytes();
        if (bytes == null) {
          throw DependencyException(
            'Не удалось прочитать «${entry.name}» из пакета «$packageId».',
          );
        }
        await staged.writeAsBytes(bytes, flush: true);
        stagedFiles.add((source: staged, destination: destination));
      }
      if (stagedFiles.isEmpty) {
        throw DependencyException('Пакет «$packageId» не содержит файлов.');
      }
      for (final item in stagedFiles) {
        cancel?.throwIfCancelled();
        await item.destination.parent.create(recursive: true);
        if (await item.destination.exists()) {
          await item.destination.delete();
        }
        try {
          await item.source.rename(item.destination.path);
        } on FileSystemException {
          await item.source.copy(item.destination.path);
          await item.source.delete();
        }
      }
    } finally {
      await input?.close();
      if (await staging.exists()) {
        try {
          await staging.delete(recursive: true);
        } on FileSystemException catch (error) {
          AppLogger.debug('deps', 'Очистка распаковки: $error');
        }
      }
    }
  }

  File _resolveTargetPath(String normalized, String packageId) {
    if (normalized.isEmpty ||
        normalized.startsWith('/') ||
        normalized.contains(':') ||
        RegExp(r'(^|/)\.\.(/|$)').hasMatch(normalized)) {
      throw DependencyException(
        'Пакет «$packageId» содержит небезопасный путь «$normalized».',
      );
    }
    final parts = normalized.split('/');
    final root = parts.first;
    final rest = parts.skip(1).toList(growable: false);
    if (rest.isEmpty) {
      throw DependencyException(
        'Пакет «$packageId» содержит файл вне engines/ или models/: «$normalized».',
      );
    }
    switch (root) {
      case 'engines':
        return File(p.joinAll(<String>[enginesDir.path, ...rest]));
      case 'models':
        return File(p.joinAll(<String>[modelsDir.path, ...rest]));
      default:
        throw DependencyException(
          'Пакет «$packageId» содержит путь вне engines/ или models/: «$normalized».',
        );
    }
  }

  Future<void> _writeRecord(DependencyInstallRecord record) async {
    final dir = Directory(p.join(enginesDir.path, '.omni-deps'));
    await dir.create(recursive: true);
    final file = File(p.join(dir.path, '${record.packageId}.json'));
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(
      const JsonEncoder.withIndent('  ').convert(record.toJson()),
      flush: true,
    );
    if (await file.exists()) await file.delete();
    await temp.rename(file.path);
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}
