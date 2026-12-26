import 'dart:io';

import 'update_manifest.dart';

/// Итог передачи скачанного обновления платформе.
class InstallResult {
  const InstallResult({
    required this.message,
    required this.installed,
    this.openedLink = false,
  });

  final String message;

  /// `true`, если установщик ОС запущен или файл сохранён и открыт.
  final bool installed;

  /// `true`, если пользователю открыта ссылка на скачивание.
  final bool openedLink;
}

/// Платформенная передача проверенного обновления (APK на Android, ZIP на Windows).
abstract interface class UpdateInstaller {
  Future<InstallResult> install(UpdateAsset asset, File downloadedFile);
}
