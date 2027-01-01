import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../../core/app_config.dart';
import '../../core/app_version.dart';
import '../../core/error/app_exception.dart';
import '../../core/logging/app_logger.dart';
import 'update_installer_base.dart';
import 'update_installer_io.dart';
import 'update_manifest.dart';

export '../../core/error/app_exception.dart' show UpdateException;

/// Колбэк прогресса загрузки: получено байт и общий размер (если известен).
typedef DownloadProgressCallback = void Function(int received, int? total);

/// Итог успешной загрузки и передачи обновления установщику.
class DownloadOutcome {
  const DownloadOutcome({
    required this.asset,
    required this.sourceUrl,
    required this.usedMirror,
    required this.install,
  });

  final UpdateAsset asset;
  final String sourceUrl;
  final bool usedMirror;
  final InstallResult install;
}

class _DigestCollector implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}

/// Обновление по явной кнопке: проверка манифеста по нескольким источникам,
/// загрузка файла с зеркал-фолбэков с потоковой проверкой размера и SHA-256.
///
/// Никаких фоновых проверок: методы вызываются только по действию пользователя.
class UpdateService {
  UpdateService({
    required this.client,
    required this.currentVersion,
    List<String>? manifestUrls,
    List<String>? mirrorTemplates,
    UpdateInstaller? installer,
    String? platformKey,
    this.downloadDir,
    this.timeout = const Duration(seconds: 15),
    this.manifestTimeout = const Duration(seconds: 8),
  }) : manifestUrls = manifestUrls ?? AppConfig.manifestUrls,
       mirrorTemplates = mirrorTemplates ?? AppConfig.mirrorTemplates,
       platformKey = platformKey ?? defaultPlatformKey(),
       installer = installer ?? createDefaultInstaller();

  final http.Client client;
  final AppVersion currentVersion;
  final List<String> manifestUrls;
  final List<String> mirrorTemplates;
  final String platformKey;
  final UpdateInstaller installer;
  final Directory? downloadDir;
  final Duration timeout;
  final Duration manifestTimeout;

  /// Ключ ассета манифеста для текущей платформы.
  static String defaultPlatformKey() {
    if (Platform.isAndroid) return 'android';
    if (Platform.isWindows) return 'windows';
    if (Platform.isLinux) return 'windows';
    return 'windows';
  }

  /// Опрашивает **все** источники манифеста параллельно и выбирает самый свежий
  /// валидный. Это защищает от устаревшего кэша CDN и блокировки отдельных
  /// зеркал: достаточно, чтобы ответил хотя бы один источник.
  Future<UpdateCheckResult> checkForUpdates() async {
    if (manifestUrls.isEmpty) {
      return const UpdateCheckResult(
        error: 'Не настроены источники манифеста обновлений.',
      );
    }
    final results = await Future.wait(manifestUrls.map(_fetchManifest));
    final errors = <String>[];
    ({UpdateManifest manifest, String source})? best;
    for (final result in results) {
      final manifest = result.manifest;
      if (manifest == null) {
        errors.add(result.error ?? 'неизвестная ошибка');
        continue;
      }
      final candidateVersion = manifest.parsedVersion;
      if (candidateVersion == null) {
        errors.add(
          '${result.source}: некорректная версия «${manifest.version}»',
        );
        continue;
      }
      if (best == null ||
          candidateVersion.compareNewer(best.manifest.parsedVersion!) > 0) {
        best = (manifest: manifest, source: result.source);
      }
    }
    if (best == null) {
      return UpdateCheckResult(
        sourceUrl: '',
        error:
            'Не удалось проверить обновления. Проверьте подключение к интернету или попробуйте позже.\n'
            '${errors.join('\n')}',
      );
    }
    return UpdateCheckResult(
      manifest: best.manifest,
      sourceUrl: best.source,
      updateAvailable: best.manifest.isNewerThan(currentVersion),
    );
  }

  Future<({UpdateManifest? manifest, String source, String? error})>
  _fetchManifest(String source) async {
    try {
      final uri = Uri.tryParse(source);
      if (uri == null) {
        return (
          manifest: null,
          source: source,
          error: 'некорректный URL манифеста: $source',
        );
      }
      final request = http.Request('GET', uri)
        ..headers['Cache-Control'] = 'no-cache';
      final streamed = await client.send(request).timeout(manifestTimeout);
      if (streamed.statusCode != 200) {
        await streamed.stream.drain<void>();
        return (
          manifest: null,
          source: source,
          error: '$source: HTTP ${streamed.statusCode}',
        );
      }
      final body = await streamed.stream.bytesToString().timeout(
        manifestTimeout,
      );
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        return (
          manifest: null,
          source: source,
          error: '$source: неожиданный формат манифеста',
        );
      }
      final manifest = UpdateManifest.fromJson(decoded);
      if (manifest.version.isEmpty || manifest.parsedVersion == null) {
        return (
          manifest: null,
          source: source,
          error: '$source: в манифесте нет корректной версии',
        );
      }
      return (manifest: manifest, source: source, error: null);
    } on TimeoutException {
      return (manifest: null, source: source, error: '$source: таймаут');
    } on Object catch (error) {
      return (manifest: null, source: source, error: '$source: $error');
    }
  }

  /// Скачивает и проверяет ассет для текущей платформы, перебирая основной URL
  /// и все зеркала, пока одно из них не отдаст корректный файл.
  Future<DownloadOutcome> downloadAndInstall(
    UpdateManifest manifest, {
    DownloadProgressCallback? onProgress,
  }) async {
    final asset = manifest.assetFor(platformKey);
    if (asset == null) {
      throw UpdateException(
        'В обновлении ${manifest.version} нет сборки для «$platformKey».',
      );
    }
    final hasSources =
        asset.url.isNotEmpty ||
        asset.mirrors.isNotEmpty ||
        asset.parts.isNotEmpty;
    if (!hasSources) {
      throw const UpdateException(
        'В манифесте не указаны ссылки на файл обновления.',
      );
    }
    _validateAssetIntegrity(asset);
    final createdTempDir = downloadDir == null;
    final tempDir =
        downloadDir ??
        await Directory.systemTemp.createTemp('omniforge_update_');
    try {
      if (!await tempDir.exists()) {
        await tempDir.create(recursive: true);
      }
      if (asset.parts.isNotEmpty) {
        return await _downloadChunked(asset, tempDir, onProgress: onProgress);
      }
      final candidates = asset.candidateUrls(mirrorTemplates);
      final errors = <String>[];
      for (var index = 0; index < candidates.length; index++) {
        final candidate = candidates[index];
        final safeName = p.basename(
          asset.fileName.isEmpty ? 'update.bin' : asset.fileName,
        );
        final target = File(p.join(tempDir.path, 'omni_${index}_$safeName'));
        try {
          final outcome = await _downloadFrom(
            candidate,
            asset,
            target,
            onProgress: onProgress,
          );
          // Установщик уже скопировал/сохранил файл — промежуточную загрузку удаляем.
          await _deleteQuietly(target);
          return outcome;
        } on TimeoutException {
          await _deleteQuietly(target);
          errors.add('$candidate: таймаут');
        } on Object catch (error) {
          await _deleteQuietly(target);
          final message = error is UpdateException ? error.message : '$error';
          errors.add('$candidate: $message');
          AppLogger.warn(
            'updates',
            'Зеркало недоступно ($candidate): $message',
          );
        }
      }
      throw UpdateException(
        'Не удалось скачать обновление ни с одного источника.\n${errors.join('\n')}',
      );
    } finally {
      if (createdTempDir) {
        try {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        } on Object catch (error) {
          AppLogger.debug(
            'updates',
            'Не удалось удалить временный каталог обновления: $error',
          );
        }
      }
    }
  }

  static final RegExp _sha256Pattern = RegExp(r'^[0-9a-f]{64}$');

  String _requireSha256(String raw, String label) {
    final normalized = raw.trim().toLowerCase();
    if (!_sha256Pattern.hasMatch(normalized)) {
      throw UpdateException('$label: некорректная контрольная сумма SHA-256.');
    }
    return normalized;
  }

  int _requirePositiveSize(int size, String label) {
    if (size <= 0) {
      throw UpdateException('$label: некорректный размер файла.');
    }
    return size;
  }

  void _validateAssetIntegrity(UpdateAsset asset) {
    final label = 'Ассет «${asset.fileName}»';
    _requirePositiveSize(asset.size, label);
    _requireSha256(asset.sha256, label);
    for (final part in asset.parts) {
      final partLabel = 'Часть «${part.fileName}»';
      if (part.fileName.trim().isEmpty) {
        throw UpdateException('$partLabel: не указано имя файла.');
      }
      _requirePositiveSize(part.size, partLabel);
      _requireSha256(part.sha256, partLabel);
    }
  }

  /// Загрузка большого файла по частям из CDN-ветки `dist` с проверкой каждой
  /// части и итогового SHA-256 после локальной сборки.
  Future<DownloadOutcome> _downloadChunked(
    UpdateAsset asset,
    Directory tempDir, {
    DownloadProgressCallback? onProgress,
  }) async {
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final safeName = p.basename(
      asset.fileName.isEmpty ? 'update.bin' : asset.fileName,
    );
    final expectedAssetSha = _requireSha256(
      asset.sha256,
      'Ассет «${asset.fileName}»',
    );
    final expectedAssetSize = _requirePositiveSize(
      asset.size,
      'Ассет «${asset.fileName}»',
    );
    final assembled = File(p.join(tempDir.path, 'omni_${stamp}_$safeName'));
    final partFiles = <File>[];
    final usedUrls = <String>[];
    final errors = <String>[];
    var doneBytes = 0;
    try {
      for (var i = 0; i < asset.parts.length; i++) {
        final part = asset.parts[i];
        final candidates = <String>[];
        void addCandidate(String value) {
          final trimmed = value.trim();
          if (trimmed.isNotEmpty && !candidates.contains(trimmed)) {
            candidates.add(trimmed);
          }
        }

        part.urls.forEach(addCandidate);
        if (part.fileName.isNotEmpty) {
          AppConfig.cdnUrlsFor(part.fileName).forEach(addCandidate);
        }
        final partFile = File(
          p.join(
            tempDir.path,
            'omni_${stamp}_part_${i.toString().padLeft(2, '0')}',
          ),
        );
        var ok = false;
        for (final candidate in candidates) {
          try {
            await _fetchToFile(
              candidate,
              partFile,
              expectedSize: part.size,
              expectedSha256: part.sha256,
              totalHint: asset.size,
              baseBytes: doneBytes,
              onProgress: onProgress,
            );
            usedUrls.add(candidate);
            ok = true;
            break;
          } on TimeoutException {
            await _deleteQuietly(partFile);
            errors.add('${part.fileName} @ $candidate: таймаут');
          } on Object catch (error) {
            await _deleteQuietly(partFile);
            final message = error is UpdateException ? error.message : '$error';
            errors.add('${part.fileName} @ $candidate: $message');
            AppLogger.warn(
              'updates',
              'Часть ${part.fileName} недоступна ($candidate): $message',
            );
          }
        }
        if (!ok) {
          throw UpdateException(
            'Не удалось скачать часть ${part.fileName} (${i + 1} из ${asset.parts.length}).\n'
            '${errors.join('\n')}',
          );
        }
        partFiles.add(partFile);
        doneBytes += await partFile.length();
      }

      final sink = assembled.openWrite();
      try {
        for (final partFile in partFiles) {
          await sink.addStream(partFile.openRead());
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      final size = await assembled.length();
      if (size != expectedAssetSize) {
        throw UpdateException(
          'размер собранного файла $size не совпадает с ожидаемым $expectedAssetSize',
        );
      }
      final actualSha = await _sha256OfFile(assembled);
      if (actualSha != expectedAssetSha) {
        throw const UpdateException(
          'контрольная сумма SHA-256 собранного файла не совпала',
        );
      }
      final install = await installer.install(asset, assembled);
      final usedMirror =
          usedUrls.isEmpty ||
          usedUrls.any((url) => asset.url.isEmpty || url != asset.url);
      return DownloadOutcome(
        asset: asset,
        sourceUrl: 'cdn:${asset.parts.length} part(s)',
        usedMirror: usedMirror,
        install: install,
      );
    } finally {
      for (final file in partFiles) {
        await _deleteQuietly(file);
      }
      await _deleteQuietly(assembled);
    }
  }

  Future<DownloadOutcome> _downloadFrom(
    String url,
    UpdateAsset asset,
    File target, {
    DownloadProgressCallback? onProgress,
  }) async {
    final expectedSha = _requireSha256(
      asset.sha256,
      'Ассет «${asset.fileName}»',
    );
    final expectedSize = _requirePositiveSize(
      asset.size,
      'Ассет «${asset.fileName}»',
    );
    await _fetchToFile(
      url,
      target,
      expectedSize: expectedSize,
      expectedSha256: expectedSha,
      totalHint: expectedSize,
      baseBytes: 0,
      onProgress: onProgress,
    );
    final install = await installer.install(asset, target);
    return DownloadOutcome(
      asset: asset,
      sourceUrl: url,
      usedMirror: asset.url.isEmpty || url != asset.url,
      install: install,
    );
  }

  /// Потоково скачивает [url] в [target], проверяя размер и SHA-256.
  Future<void> _fetchToFile(
    String url,
    File target, {
    required int expectedSize,
    required String expectedSha256,
    required int totalHint,
    required int baseBytes,
    DownloadProgressCallback? onProgress,
  }) async {
    final expectedSha = _requireSha256(expectedSha256, 'Загрузка обновления');
    final expectedLength = _requirePositiveSize(
      expectedSize,
      'Загрузка обновления',
    );
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme) {
      throw const UpdateException('некорректный URL');
    }
    final request = http.Request('GET', uri);
    final streamed = await client.send(request).timeout(timeout);
    if (streamed.statusCode != 200) {
      await streamed.stream.drain<void>();
      throw UpdateException('HTTP ${streamed.statusCode}');
    }
    final int expectedTotal;
    if (totalHint > 0) {
      expectedTotal = totalHint;
    } else {
      expectedTotal = baseBytes + expectedLength;
    }
    final collector = _DigestCollector();
    final hasher = sha256.startChunkedConversion(collector);
    final sink = target.openWrite();
    var received = 0;
    try {
      await for (final chunk in streamed.stream.timeout(timeout)) {
        received += chunk.length;
        if (received > expectedLength) {
          throw UpdateException(
            'размер загрузки превышает ожидаемый $expectedLength байт',
          );
        }
        sink.add(chunk);
        hasher.add(chunk);
        onProgress?.call(
          baseBytes + received,
          expectedTotal > 0 ? expectedTotal : null,
        );
      }
      await sink.flush();
      await sink.close();
    } on Object {
      await sink.close();
      rethrow;
    }
    hasher.close();
    if (received == 0) {
      throw const UpdateException('пустой ответ');
    }
    if (received != expectedLength) {
      throw UpdateException(
        'размер $received не совпадает с ожидаемым $expectedLength',
      );
    }
    final actualSha = collector.value?.toString() ?? '';
    if (actualSha != expectedSha) {
      throw const UpdateException('контрольная сумма SHA-256 не совпала');
    }
  }

  Future<String> _sha256OfFile(File file) async {
    final digest = await sha256.bind(file.openRead()).first;
    return digest.toString();
  }

  Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } on Object catch (error) {
      AppLogger.debug('updates', 'Не удалось удалить временный файл: $error');
    }
  }
}
