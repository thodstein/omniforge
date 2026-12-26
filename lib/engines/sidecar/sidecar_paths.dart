import 'dart:io';

import 'package:path/path.dart' as p;

/// Расположение каталогов движков (`engines/`) и моделей (`models/`).
///
/// Поиск идёт в следующем порядке:
/// 1. переменные окружения `OMNIFORGE_ENGINES_DIR` / `OMNIFORGE_MODELS_DIR`;
/// 2. каталог рядом с исполняемым файлом приложения (`<exe_dir>/engines`);
/// 3. каталог проекта (поиск вверх от текущего каталога и от каталога exe до 5 уровней).
class SidecarPaths {
  const SidecarPaths({required this.enginesDir, required this.modelsDir});

  final Directory enginesDir;
  final Directory modelsDir;

  factory SidecarPaths.locate({
    Directory? enginesDirOverride,
    Directory? modelsDirOverride,
    String? executablePath,
    Directory? workingDirectory,
  }) {
    final engines =
        enginesDirOverride ??
        _findDir(
          'engines',
          'OMNIFORGE_ENGINES_DIR',
          executablePath,
          workingDirectory,
        );
    final models =
        modelsDirOverride ??
        _findDir(
          'models',
          'OMNIFORGE_MODELS_DIR',
          executablePath,
          workingDirectory,
        );
    return SidecarPaths(
      enginesDir:
          engines ?? Directory(p.join(Directory.current.path, 'engines')),
      modelsDir: models ?? Directory(p.join(Directory.current.path, 'models')),
    );
  }

  /// Путь к бинарнику движка в каталоге `engines/`.
  String executablePath(String name) => p.join(enginesDir.path, name);

  bool hasExecutable(String name) => File(executablePath(name)).existsSync();

  static Directory? _findDir(
    String name,
    String envVar,
    String? executablePath,
    Directory? workingDirectory,
  ) {
    final fromEnv = Platform.environment[envVar];
    if (fromEnv != null && fromEnv.trim().isNotEmpty) {
      final dir = Directory(fromEnv.trim());
      if (dir.existsSync()) return dir;
    }

    final candidates = <Directory>[];
    final exe = executablePath ?? Platform.resolvedExecutable;
    var current = File(exe).parent;
    for (var i = 0; i < 5; i++) {
      candidates.add(Directory(p.join(current.path, name)));
      final parent = current.parent;
      if (parent.path == current.path) break;
      current = parent;
    }
    var working = workingDirectory ?? Directory.current;
    for (var i = 0; i < 5; i++) {
      candidates.add(Directory(p.join(working.path, name)));
      final parent = working.parent;
      if (parent.path == working.path) break;
      working = parent;
    }

    for (final dir in candidates) {
      if (dir.existsSync()) return dir;
    }
    return null;
  }
}
