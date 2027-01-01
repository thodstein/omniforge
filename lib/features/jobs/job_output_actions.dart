import 'dart:io';

import 'package:url_launcher/url_launcher.dart';

import '../../core/logging/app_logger.dart';

/// Открывает результат задания в системном файловом менеджере.
///
/// На Windows выделяет файл в Проводнике (`explorer.exe /select,`), если файл
/// существует, иначе открывает его папку. На остальных платформах открывает
/// родительскую папку через `url_launcher`.
Future<void> revealJobOutput(String outputPath) async {
  final file = File(outputPath);
  final directory = file.parent;
  final fileExists = await file.exists();
  if (!await directory.exists()) {
    throw FileSystemException('Папка результата не найдена', directory.path);
  }
  if (Platform.isWindows) {
    final args = fileExists
        ? <String>['/select,', outputPath]
        : <String>[directory.path];
    final result = await Process.run('explorer.exe', args);
    if (result.exitCode != 0) {
      AppLogger.debug(
        'jobs',
        'explorer.exe завершился с кодом ${result.exitCode}',
      );
    }
    return;
  }
  final opened = await launchUrl(Uri.directory(directory.path));
  if (!opened) {
    throw FileSystemException('Не удалось открыть папку', directory.path);
  }
}

/// Открывает файл результата приложением по умолчанию.
///
/// Отсутствующий файл отклоняется [FileSystemException] до запуска
/// платформенного обработчика. На Windows используется `explorer.exe`
/// (передача пути отдельным аргументом, без командной оболочки).
Future<void> openJobOutputFile(String outputPath) async {
  final file = File(outputPath);
  if (!await file.exists()) {
    throw FileSystemException('Файл результата не найден', outputPath);
  }
  if (Platform.isWindows) {
    final result = await Process.run('explorer.exe', <String>[outputPath]);
    if (result.exitCode != 0) {
      AppLogger.debug(
        'jobs',
        'explorer.exe не открыл файл (код ${result.exitCode})',
      );
    }
    return;
  }
  final opened = await launchUrl(Uri.file(outputPath));
  if (!opened) {
    throw FileSystemException('Не удалось открыть файл', outputPath);
  }
}

/// Процент изменения размера файла: отрицательный — размер уменьшился
/// (`−50%`), положительный — вырос (`+25%`).
String formatJobSizeChange(int bytesIn, int bytesOut) {
  if (bytesIn <= 0) return '0%';
  final change = (bytesOut - bytesIn) / bytesIn * 100.0;
  final rounded = change.round();
  if (rounded == 0) return '0%';
  if (rounded > 0) return '+$rounded%';
  return '−${-rounded}%';
}
