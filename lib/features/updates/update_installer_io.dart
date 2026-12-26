import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/app_config.dart';
import '../../core/logging/app_logger.dart';
import 'update_installer_base.dart';
import 'update_manifest.dart';

/// Создаёт платформенный установщик обновлений для текущей ОС.
UpdateInstaller createDefaultInstaller() {
  return IoUpdateInstaller();
}

/// Установщик для Windows/Android:
/// - **Android:** копирует APK в кэш приложения (`updates/omniforge-update.apk`) и
///   вызывает MethodChannel `com.thodstein.omniforge/updater` (`installApk`),
///   который открывает системный установщик через `FileProvider`. Если канал
///   недоступен — открывает ссылку на скачивание в браузере.
/// - **Windows/прочие desktop:** сохраняет проверенный ZIP в «Загрузки» и
///   открывает его в Проводнике (portable-обновление поверх файлов приложения).
class IoUpdateInstaller implements UpdateInstaller {
  IoUpdateInstaller({MethodChannel? updaterChannel})
    : _updaterChannel =
          updaterChannel ?? const MethodChannel(AppConfig.updaterChannel);

  final MethodChannel _updaterChannel;

  @override
  Future<InstallResult> install(UpdateAsset asset, File downloadedFile) async {
    if (Platform.isAndroid) {
      return _installAndroid(asset, downloadedFile);
    }
    return _installDesktop(asset, downloadedFile);
  }

  Future<InstallResult> _installAndroid(
    UpdateAsset asset,
    File downloadedFile,
  ) async {
    Directory cacheDir;
    try {
      cacheDir = await getTemporaryDirectory();
    } on Object {
      cacheDir = Directory.systemTemp;
    }
    final updatesDir = Directory(p.join(cacheDir.path, 'updates'));
    await updatesDir.create(recursive: true);
    final apkFile = File(p.join(updatesDir.path, 'omniforge-update.apk'));
    await downloadedFile.copy(apkFile.path);
    try {
      await _updaterChannel.invokeMethod<String>(
        'installApk',
        <String, Object?>{'path': apkFile.path},
      );
      return const InstallResult(
        installed: true,
        message: 'Открыто системное окно установки APK. Подтвердите обновление — данные и настройки сохранятся.',
      );
    } on MissingPluginException {
      AppLogger.warn('updates', 'MethodChannel установщика APK недоступен');
    } on PlatformException catch (error) {
      final message = error.message;
      if (message != null && message.isNotEmpty) {
        return _openDownloadLink(
          asset,
          reason: message,
          savedPath: apkFile.path,
        );
      }
    }
    return _openDownloadLink(
      asset,
      reason: 'установщик APK недоступен в этой сборке',
      savedPath: apkFile.path,
    );
  }

  Future<InstallResult> _installDesktop(
    UpdateAsset asset,
    File downloadedFile,
  ) async {
    Directory? downloadsDir;
    try {
      downloadsDir = await getDownloadsDirectory();
    } on Object {
      downloadsDir = null;
    }
    downloadsDir ??= Directory.systemTemp;
    final fileName = asset.fileName.isNotEmpty
        ? p.basename(asset.fileName)
        : 'omniforge-update.zip';
    final target = File(p.join(downloadsDir.path, fileName));
    await target.parent.create(recursive: true);
    try {
      await downloadedFile.copy(target.path);
    } on FileSystemException catch (error) {
      return InstallResult(
        installed: false,
        message:
            'Не удалось сохранить обновление в «Загрузки»: ${error.message}',
      );
    }
    var opened = false;
    try {
      opened = await launchUrl(
        Uri.file(target.path),
        mode: LaunchMode.externalApplication,
      );
    } on Object catch (error) {
      AppLogger.warn('updates', 'Не удалось открыть файл обновления: $error');
      opened = false;
    }
    return InstallResult(
      installed: true,
      message: opened
          ? 'Обновление сохранено в ${target.path} и открыто в Проводнике. '
                'Закройте OmniForge, распакуйте архив и замените файлы приложения (данные и настройки сохранятся).'
          : 'Обновление сохранено: ${target.path}. Закройте OmniForge, распакуйте архив и замените файлы приложения.',
    );
  }

  Future<InstallResult> _openDownloadLink(
    UpdateAsset asset, {
    required String reason,
    String? savedPath,
  }) async {
    for (final candidate in asset.candidateUrls(const <String>[])) {
      final uri = Uri.tryParse(candidate);
      if (uri == null) continue;
      try {
        final opened = await launchUrl(
          uri,
          mode: LaunchMode.externalApplication,
        );
        if (opened) {
          return InstallResult(
            installed: false,
            openedLink: true,
            message:
                'Открыта ссылка на скачивание ($reason). Установите обновление вручную'
                '${savedPath == null ? '' : ' (APK также сохранён: $savedPath)'}.',
          );
        }
      } on Object catch (error) {
        AppLogger.warn('updates', 'launchUrl не сработал: $error');
      }
    }
    return InstallResult(
      installed: false,
      openedLink: false,
      message:
          'Скачивание завершено, но не удалось запустить установщик ($reason). '
          '${savedPath == null ? 'Откройте раздел «Releases» репозитория вручную.' : 'APK сохранён: $savedPath'}',
    );
  }
}
