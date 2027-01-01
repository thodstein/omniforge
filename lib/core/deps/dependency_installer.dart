import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../app_config.dart';
import '../error/app_exception.dart';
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

  /// Защита от ZIP-бомб: максимум файлов в архиве.
  static const int maxExtractedFiles = 5000;

  /// Допустимый коэффициент распаковки относительно размера архива.
  static const int extractionExpansionFactor = 50;

  /// Абсолютный предел распаковки — 2 ГиБ.
  static const int maxExtractedBytesCap = 2 * 1024 * 1024 * 1024;

  /// Максимум перенаправлений при скачивании.
  static const int maxRedirects = 5;

  /// Максимальный размер манифеста компонентов (1 МиБ).
  static const int maxManifestBytes = 1024 * 1024;

  /// Предел суммарного размера распакованных файлов для архива [archiveSize].
  static int extractionByteLimit(int archiveSize) {
    if (archiveSize <= 0) return 0;
    final expanded = archiveSize * extractionExpansionFactor;
    return expanded > maxExtractedBytesCap ? maxExtractedBytesCap : expanded;
  }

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
        final response = await _sendGetWithRedirects(
          url: url,
          headers: const <String, String>{
            'Accept': 'application/json',
            'User-Agent': 'OmniForge-Dependencies/1.0',
          },
          timeout: const Duration(seconds: 30),
          cancel: cancel,
          contextLabel: 'манифеста компонентов',
        );
        if (response.statusCode != 200) {
          await response.stream.drain<void>();
          lastError = DependencyException(
            'Манифест компонентов недоступен ($url): HTTP ${response.statusCode}.',
          );
          continue;
        }
        final declaredLength = response.contentLength;
        if (declaredLength != null && declaredLength > maxManifestBytes) {
          await response.stream.drain<void>();
          lastError = DependencyException(
            'Манифест компонентов слишком большой: $declaredLength байт '
            '(максимум $maxManifestBytes).',
          );
          continue;
        }
        final bodyBytes = await response.stream.toBytes().timeout(
          const Duration(seconds: 30),
        );
        if (bodyBytes.length > maxManifestBytes) {
          lastError = DependencyException(
            'Манифест компонентов слишком большой: ${bodyBytes.length} байт '
            '(максимум $maxManifestBytes).',
          );
          continue;
        }
        final manifest = DependencyManifest.parse(utf8.decode(bodyBytes));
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

  /// Выполняет GET с ручным следованием перенаправлениям (до [maxRedirects]).
  ///
  /// Каждый новый адрес проверяется через [isAllowedUrl], поэтому
  /// перенаправление на чужой хост или небезопасную схему отклоняется.
  Future<http.StreamedResponse> _sendGetWithRedirects({
    required String url,
    required Map<String, String> headers,
    required Duration timeout,
    required String contextLabel,
    CancellationToken? cancel,
  }) async {
    var current = url;
    var redirects = 0;
    while (true) {
      cancel?.throwIfCancelled();
      if (!isAllowedUrl(current)) {
        throw DependencyException('Недопустимый адрес $contextLabel: $current');
      }
      final request = http.Request('GET', Uri.parse(current))
        ..followRedirects = false
        ..headers.addAll(headers);
      final response = await client.send(request).timeout(timeout);
      final status = response.statusCode;
      final isRedirect =
          status == 301 ||
          status == 302 ||
          status == 303 ||
          status == 307 ||
          status == 308;
      if (!isRedirect) return response;
      final location =
          (response.headers['location'] ?? response.headers['Location'] ?? '')
              .trim();
      await response.stream.drain<void>();
      if (location.isEmpty) {
        throw DependencyException(
          'Перенаправление $contextLabel (HTTP $status) без заголовка Location.',
        );
      }
      if (redirects >= maxRedirects) {
        throw DependencyException(
          'Превышено максимальное число перенаправлений ($maxRedirects) '
          'для $contextLabel.',
        );
      }
      final base = Uri.tryParse(current);
      final resolved = base?.resolve(location);
      if (base == null || resolved == null) {
        throw DependencyException(
          'Некорректное перенаправление $contextLabel: $location',
        );
      }
      final next = resolved.toString();
      if (!isAllowedUrl(next)) {
        throw DependencyException(
          'Перенаправление $contextLabel на недопустимый адрес: $next',
        );
      }
      redirects++;
      current = next;
    }
  }

  /// Читает маркеры установленных пакетов (только присутствующие записи).
  Future<Map<String, DependencyInstallRecord>> readRecords() async {
    final dir = Directory(p.join(enginesDir.path, '.omni-deps'));
    final result = <String, DependencyInstallRecord>{};
    for (final package in kDependencyPackages) {
      final file = File(p.join(dir.path, '${package.id}.json'));
      if (!await file.exists()) continue;
      try {
        final record = DependencyInstallRecord.tryParse(
          package.id,
          jsonDecode(await file.readAsString()),
        );
        if (record != null) {
          result[package.id] = record;
        } else {
          AppLogger.debug(
            'deps',
            'Повреждён маркер установки ${package.id}: пустые поля',
          );
        }
      } on Object catch (error) {
        AppLogger.debug(
          'deps',
          'Повреждён маркер установки ${package.id}: $error',
        );
      }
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
  ///
  /// Если передан [records], требуется непустая запись установки; при
  /// указанном [expectedSha256] дополнительно сверяется SHA-256 маркера.
  bool isPackageInstalled(
    DependencyPackage package, {
    Map<String, DependencyInstallRecord?>? records,
    String? expectedSha256,
  }) {
    if (!hasRequiredFiles(package)) return false;
    if (records == null) return true;
    final record = records[package.id];
    if (record == null) return false;
    final expected = expectedSha256?.trim().toLowerCase();
    if (expected != null &&
        expected.isNotEmpty &&
        record.sha256.trim().toLowerCase() != expected) {
      return false;
    }
    return true;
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
    final Directory tempRoot;
    if (tempDir != null) {
      tempRoot = tempDir!;
      await tempRoot.create(recursive: true);
    } else {
      tempRoot = await Directory.systemTemp.createTemp('omniforge_deps_');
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
      await _extractReadOnlySources(
        archiveFile,
        package.id,
        stagingParent: work,
        archiveSize: entry.size,
        cancel: cancel,
      );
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
    final response = await _sendGetWithRedirects(
      url: url,
      headers: const <String, String>{
        'Accept': 'application/octet-stream',
        'User-Agent': 'OmniForge-Dependencies/1.0',
      },
      timeout: const Duration(seconds: 60),
      cancel: cancel,
      contextLabel: 'пакета «$packageId»',
    );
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

  /// Распаковывает архив в staging внутри [stagingParent] и переносит файлы в
  /// `engines/` и `models/` только после проверки всех путей и лимитов.
  ///
  /// При ошибке перемещения уже перемещённые файлы удаляются, а перезаписанные
  /// восстанавливаются из резервных копий (best-effort).
  Future<void> _extractReadOnlySources(
    File archiveFile,
    String packageId, {
    required Directory stagingParent,
    required int archiveSize,
    CancellationToken? cancel,
  }) async {
    final staging = await stagingParent.createTemp('extract_');
    final filesRoot = Directory(p.join(staging.path, 'files'));
    final backupRoot = Directory(p.join(staging.path, 'backup'));
    InputFileStream? input;
    try {
      final Archive archive;
      try {
        input = await InputFileStream.openAsync(archiveFile.path);
        archive = ZipDecoder().decodeStream(
          input,
          verify: true,
          throwOnError: true,
        );
      } on Object catch (error) {
        throw DependencyException(
          'Пакет «$packageId» повреждён: не удалось открыть ZIP ($error).',
          cause: error,
        );
      }
      final maxTotalBytes = extractionByteLimit(archiveSize);
      final planned = <_PlannedEntry>[];
      final seenTargets = <String>{};
      var declaredTotal = 0;
      // Первый проход: проверяем все записи и лимиты до записи файлов.
      for (final entry in archive.files) {
        cancel?.throwIfCancelled();
        if (entry.isDirectory) continue;
        if (!entry.isFile || entry.isSymbolicLink) {
          throw DependencyException(
            'Пакет «$packageId» содержит недопустимую запись «${entry.name}».',
          );
        }
        if (planned.length >= maxExtractedFiles) {
          throw DependencyException(
            'Пакет «$packageId» содержит слишком много файлов '
            '(максимум $maxExtractedFiles).',
          );
        }
        final destination = _resolveTargetPath(entry.name, packageId);
        final targetKey = destination.path.replaceAll('\\', '/').toLowerCase();
        if (!seenTargets.add(targetKey)) {
          throw DependencyException(
            'Пакет «$packageId» содержит дублирующийся файл «${entry.name}».',
          );
        }
        if (entry.size < 0) {
          throw DependencyException(
            'Пакет «$packageId» содержит файл «${entry.name}» '
            'с некорректным размером.',
          );
        }
        if (declaredTotal + entry.size > maxTotalBytes) {
          throw DependencyException(
            'Пакет «$packageId» превышает допустимый объём распаковки '
            '($maxTotalBytes байт).',
          );
        }
        declaredTotal += entry.size;
        planned.add(_PlannedEntry(entry: entry, destination: destination));
      }
      if (planned.isEmpty) {
        throw DependencyException('Пакет «$packageId» не содержит файлов.');
      }
      // Второй проход: потоково распаковываем во временный staging.
      final stagedFiles = <_StagedEntry>[];
      var writtenTotal = 0;
      for (final item in planned) {
        cancel?.throwIfCancelled();
        final staged = File(
          p.joinAll(<String>[filesRoot.path, ...item.entry.name.split('/')]),
        );
        await staged.parent.create(recursive: true);
        final actualBytes = await _writeEntryToFile(
          entry: item.entry,
          staged: staged,
          packageId: packageId,
          maxBytes: item.entry.size,
        );
        writtenTotal += actualBytes;
        if (writtenTotal > maxTotalBytes) {
          throw DependencyException(
            'Пакет «$packageId» превышает допустимый объём распаковки '
            '($maxTotalBytes байт).',
          );
        }
        stagedFiles.add(
          _StagedEntry(source: staged, destination: item.destination),
        );
      }
      await _commitStagedFiles(
        stagedFiles,
        packageId,
        backupRoot: backupRoot,
        cancel: cancel,
      );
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

  /// Распаковывает одну запись архива в [staged] потоково и проверяет
  /// фактическое число записанных байт.
  Future<int> _writeEntryToFile({
    required ArchiveFile entry,
    required File staged,
    required String packageId,
    required int maxBytes,
  }) async {
    final output = OutputFileStream(staged.path);
    final bounded = _BoundedOutputStream(
      output,
      maxBytes,
      packageId: packageId,
      entryName: entry.name,
    );
    Object? failure;
    StackTrace? failureStack;
    var actualBytes = 0;
    try {
      entry.writeContent(bounded, freeMemory: true);
      actualBytes = bounded.length;
      if (actualBytes != entry.size) {
        throw DependencyException(
          'Размер файла «${entry.name}» в пакете «$packageId» не совпадает '
          'с заявленным ($actualBytes вместо ${entry.size}).',
        );
      }
    } on Object catch (error, stackTrace) {
      failure = error;
      failureStack = stackTrace;
    }
    try {
      await output.close();
    } on Object catch (error) {
      AppLogger.debug('deps', 'Закрытие временного файла распаковки: $error');
    }
    if (failure != null) {
      if (failure is DependencyException) {
        Error.throwWithStackTrace(failure, failureStack!);
      }
      throw DependencyException(
        'Не удалось распаковать «${entry.name}» из пакета «$packageId»: '
        '$failure',
        cause: failure,
      );
    }
    return actualBytes;
  }

  /// Переносит подготовленные файлы в целевые каталоги с резервными копиями
  /// и откатом при ошибке.
  Future<void> _commitStagedFiles(
    List<_StagedEntry> stagedFiles,
    String packageId, {
    required Directory backupRoot,
    CancellationToken? cancel,
  }) async {
    final applied = <_AppliedEntry>[];
    final createdDirs = <Directory>[];
    try {
      for (var index = 0; index < stagedFiles.length; index++) {
        cancel?.throwIfCancelled();
        final item = stagedFiles[index];
        await _ensureDirectory(item.destination.parent, createdDirs);
        File? backup;
        if (await item.destination.exists()) {
          await backupRoot.create(recursive: true);
          final backupFile = File(
            p.join(
              backupRoot.path,
              '${index}_${p.basename(item.destination.path)}',
            ),
          );
          try {
            await item.destination.rename(backupFile.path);
          } on FileSystemException {
            await item.destination.copy(backupFile.path);
            await item.destination.delete();
          }
          backup = backupFile;
        }
        try {
          await _moveOrCopy(item.source, item.destination);
        } on Object {
          if (backup != null && await backup.exists()) {
            await _restoreBackup(
              backup: backup,
              destination: item.destination,
              packageId: packageId,
            );
          }
          rethrow;
        }
        applied.add(
          _AppliedEntry(destination: item.destination, backup: backup),
        );
      }
    } on Object catch (error) {
      await _rollbackApplied(applied, packageId);
      await _removeCreatedDirectories(createdDirs);
      if (error is DependencyException || error is CancelledException) {
        rethrow;
      }
      throw DependencyException(
        'Не удалось установить пакет «$packageId»: ошибка перемещения '
        'файлов ($error).',
        cause: error,
      );
    }
  }

  Future<void> _moveOrCopy(File source, File destination) async {
    try {
      await source.rename(destination.path);
    } on FileSystemException {
      await source.copy(destination.path);
      await source.delete();
    }
  }

  Future<void> _restoreBackup({
    required File backup,
    required File destination,
    required String packageId,
  }) async {
    try {
      if (await destination.exists()) {
        await destination.delete();
      }
      await destination.parent.create(recursive: true);
      await _moveOrCopy(backup, destination);
    } on Object catch (error) {
      AppLogger.warn(
        'deps',
        'Откат установки «$packageId»: не удалось восстановить '
            '${destination.path}: $error',
      );
    }
  }

  Future<void> _rollbackApplied(
    List<_AppliedEntry> applied,
    String packageId,
  ) async {
    for (final item in applied.reversed) {
      try {
        if (await item.destination.exists()) {
          await item.destination.delete();
        }
      } on Object catch (error) {
        AppLogger.warn(
          'deps',
          'Откат установки «$packageId»: не удалось удалить '
              '${item.destination.path}: $error',
        );
      }
      final backup = item.backup;
      if (backup != null && await backup.exists()) {
        await _restoreBackup(
          backup: backup,
          destination: item.destination,
          packageId: packageId,
        );
      }
    }
  }

  Future<void> _ensureDirectory(
    Directory directory,
    List<Directory> createdDirs,
  ) async {
    final missing = <Directory>[];
    var current = directory;
    while (!await current.exists()) {
      missing.add(current);
      final parentPath = p.dirname(current.path);
      if (parentPath == current.path) break;
      current = Directory(parentPath);
    }
    for (final item in missing.reversed) {
      await item.create();
      createdDirs.add(item);
    }
  }

  Future<void> _removeCreatedDirectories(List<Directory> createdDirs) async {
    for (final directory in createdDirs.reversed) {
      try {
        if (await directory.exists()) await directory.delete();
      } on Object catch (error) {
        AppLogger.debug(
          'deps',
          'Откат установки: не удалось удалить каталог '
              '${directory.path}: $error',
        );
      }
    }
  }

  File _resolveTargetPath(String rawName, String packageId) {
    if (rawName.isEmpty ||
        rawName.contains('\\') ||
        rawName.startsWith('/') ||
        rawName.contains(':') ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(rawName)) {
      throw DependencyException(
        'Пакет «$packageId» содержит небезопасный путь «$rawName».',
      );
    }
    final parts = rawName.split('/');
    for (final part in parts) {
      if (part.isEmpty || part == '.' || part == '..') {
        throw DependencyException(
          'Пакет «$packageId» содержит небезопасный путь «$rawName».',
        );
      }
      if (part.toLowerCase() == '.omni-deps') {
        throw DependencyException(
          'Пакет «$packageId» содержит запрещённый сегмент «.omni-deps» '
          'в пути «$rawName».',
        );
      }
      if (part.startsWith('.')) {
        throw DependencyException(
          'Пакет «$packageId» содержит скрытый сегмент пути «$rawName».',
        );
      }
      if (part.endsWith(' ') || part.endsWith('.')) {
        throw DependencyException(
          'Пакет «$packageId» содержит небезопасный путь «$rawName».',
        );
      }
    }
    final root = parts.first;
    final rest = parts.skip(1).toList(growable: false);
    if (rest.isEmpty) {
      throw DependencyException(
        'Пакет «$packageId» содержит файл вне engines/ или models/: «$rawName».',
      );
    }
    switch (root) {
      case 'engines':
        return File(p.joinAll(<String>[enginesDir.path, ...rest]));
      case 'models':
        return File(p.joinAll(<String>[modelsDir.path, ...rest]));
      default:
        throw DependencyException(
          'Пакет «$packageId» содержит путь вне engines/ или models/: «$rawName».',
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

class _PlannedEntry {
  const _PlannedEntry({required this.entry, required this.destination});

  final ArchiveFile entry;
  final File destination;
}

class _StagedEntry {
  const _StagedEntry({required this.source, required this.destination});

  final File source;
  final File destination;
}

class _AppliedEntry {
  const _AppliedEntry({required this.destination, required this.backup});

  final File destination;
  final File? backup;
}

/// Поток-ограничитель для распаковки: считает фактически записанные байты и
/// обрывает запись при превышении лимита.
class _BoundedOutputStream extends OutputStream {
  _BoundedOutputStream(
    this._delegate,
    this._maxBytes, {
    required this.packageId,
    required this.entryName,
  }) : super(byteOrder: _delegate.byteOrder);

  final OutputStream _delegate;
  final int _maxBytes;
  final String packageId;
  final String entryName;
  int _written = 0;

  @override
  int get length => _written;

  @override
  bool get isOpen => _delegate.isOpen;

  @override
  void open() => _delegate.open();

  @override
  Future<void> close() => _delegate.close();

  @override
  void closeSync() => _delegate.closeSync();

  @override
  void clear() {
    _delegate.clear();
  }

  @override
  void flush() => _delegate.flush();

  @override
  void writeByte(int value) {
    _count(1);
    _delegate.writeByte(value);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    final count = length ?? bytes.length;
    _count(count);
    _delegate.writeBytes(bytes, length: length);
  }

  @override
  void writeRange(Uint8List bytes, int start, int end) {
    final count = end - start;
    _count(count);
    _delegate.writeRange(bytes, start, end);
  }

  @override
  void writeStream(InputStream stream) {
    final held = stream.position;
    try {
      final chunk = Uint8List(64 * 1024);
      while (!stream.isEOS) {
        final got = stream.readInto(chunk, 0, chunk.length);
        if (got <= 0) break;
        writeBytes(Uint8List.sublistView(chunk, 0, got));
      }
    } finally {
      stream.setPosition(held);
    }
  }

  @override
  void writeBackReference(int distance, int count) {
    _count(count);
    _delegate.writeBackReference(distance, count);
  }

  @override
  Uint8List subset(int start, [int? end]) => _delegate.subset(start, end);

  void _count(int count) {
    if (count < 0) {
      throw DependencyException(
        'Некорректный размер данных при распаковке «$entryName».',
      );
    }
    final next = _written + count;
    if (next > _maxBytes) {
      throw DependencyException(
        'Файл «$entryName» в пакете «$packageId» превышает допустимый '
        'размер распаковки ($_maxBytes байт).',
      );
    }
    _written = next;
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
