import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'app.dart';
import 'core/app_config.dart';
import 'core/app_version.dart';
import 'core/logging/app_logger.dart';
import 'core/providers.dart';
import 'core/storage/app_paths.dart';
import 'core/process/temp_file_manager.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();

  final paths = await AppPaths.resolve();
  await paths.ensureDirectories();
  AppLogger.configureFileLogging(paths.logsDir);

  // Холодная зачистка следов прошлых запусков (режим «Чистый след»).
  final tempFileManager = TempFileManager(paths.tempRoot);
  await tempFileManager.sweepStale();

  final version = await resolveCurrentVersion();

  runApp(
    ProviderScope(
      overrides: [
        appPathsProvider.overrideWithValue(paths),
        currentVersionProvider.overrideWithValue(version),
      ],
      child: OmniForgeApp(startupArgs: args),
    ),
  );
}

/// Определяет версию приложения: из `--dart-define` (CI) или package_info_plus.
Future<AppVersion> resolveCurrentVersion() async {
  if (AppConfig.buildVersion.isNotEmpty) {
    final parsed = AppVersion.tryParse(
      AppConfig.buildVersion,
      build: AppConfig.buildNumber > 0 ? AppConfig.buildNumber : null,
    );
    if (parsed != null) return parsed;
  }
  try {
    final info = await PackageInfo.fromPlatform();
    return AppVersion.tryParse('${info.version}+${info.buildNumber}') ??
        AppVersion.zero;
  } on Object {
    return AppVersion.zero;
  }
}
