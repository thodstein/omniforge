import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Пути приложения: данные, временный каталог `.omniforge/temp`, логи, экспорт.
class AppPaths {
  const AppPaths({
    required this.dataDir,
    required this.tempRoot,
    required this.logsDir,
    required this.databaseFile,
  });

  final Directory dataDir;

  /// Корень временных файлов: `<системный temp>/.omniforge/temp`.
  final Directory tempRoot;
  final Directory logsDir;
  final File databaseFile;

  static const String tempFolderName = '.omniforge';
  static const String tempSubFolder = 'temp';

  /// Определяет пути для реального запуска на устройстве.
  static Future<AppPaths> resolve() async {
    Directory base;
    try {
      base = await getApplicationSupportDirectory();
    } on Object {
      base = Directory(p.join(Directory.systemTemp.path, 'omniforge_data'));
    }
    final dataDir = Directory(p.join(base.path, 'omniforge'));
    return AppPaths.create(
      dataDir: dataDir,
      systemTempDir: Directory.systemTemp,
    );
  }

  /// Создаёт описание путей (используется также в тестах с временными каталогами).
  factory AppPaths.create({
    required Directory dataDir,
    required Directory systemTempDir,
  }) {
    final tempRoot = Directory(
      p.join(systemTempDir.path, tempFolderName, tempSubFolder),
    );
    return AppPaths(
      dataDir: dataDir,
      tempRoot: tempRoot,
      logsDir: Directory(p.join(dataDir.path, 'logs')),
      databaseFile: File(p.join(dataDir.path, 'omniforge.sqlite')),
    );
  }

  /// Создаёт каталоги данных и логов (временный каталог создаёт TempFileManager).
  Future<void> ensureDirectories() async {
    await dataDir.create(recursive: true);
    await logsDir.create(recursive: true);
  }
}
