import 'dart:ui' show AppExitResponse;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'core/l10n/app_localizations.dart';
import 'core/logging/app_logger.dart';
import 'core/providers.dart';
import 'core/theme/app_theme.dart';
import 'core/widgets/status_views.dart';
import 'features/dashboard/import_queue_controller.dart';
import 'features/integration/app_bootstrap.dart';
import 'features/security/app_lock_controller.dart';
import 'features/security/lock_screen.dart';
import 'features/settings/app_settings.dart';
import 'features/settings/settings_controller.dart';
import 'features/shell/app_shell.dart';
import 'platform/shared_inbox.dart';

/// Корневой виджет приложения.
class OmniForgeApp extends ConsumerStatefulWidget {
  const OmniForgeApp({super.key, this.startupArgs = const <String>[]});

  /// Аргументы командной строки запуска (передаются в [IntegrationBootstrap]).
  final List<String> startupArgs;

  @override
  ConsumerState<OmniForgeApp> createState() => _OmniForgeAppState();
}

class _OmniForgeAppState extends ConsumerState<OmniForgeApp> {
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  AppLifecycleListener? _lifecycleListener;

  @override
  void initState() {
    super.initState();
    _lifecycleListener = AppLifecycleListener(
      onExitRequested: _onExitRequested,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _consumeSharedFiles();
    });
  }

  /// Плановая зачистка следов при штатном выходе («Чистый след»).
  Future<AppExitResponse> _onExitRequested() async {
    try {
      await ref.read(tempFileManagerProvider).sweepStale();
    } on Object catch (error) {
      AppLogger.warn('app', 'Очистка temp при выходе не удалась: $error');
    }
    return AppExitResponse.exit;
  }

  @override
  void dispose() {
    _lifecycleListener?.dispose();
    super.dispose();
  }

  /// Забирает файлы из Android Share Intent и добавляет их в рабочую область.
  Future<void> _consumeSharedFiles() async {
    final paths = await SharedInbox.takeSharedFiles();
    if (paths.isEmpty) return;
    await ref.read(importQueueProvider.notifier).addPaths(paths);
  }

  @override
  Widget build(BuildContext context) {
    final settings =
        ref.watch(settingsProvider).asData?.value ?? AppSettings.defaults;
    final lockAsync = ref.watch(appLockProvider);

    return MaterialApp(
      navigatorKey: _navigatorKey,
      title: 'OmniForge',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(accentId: settings.accentId),
      darkTheme: AppTheme.dark(
        accentId: settings.accentId,
        amoled: settings.amoledDark,
      ),
      themeMode: settings.themeMode,
      locale: Locale(settings.languageCode),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: <LocalizationsDelegate<dynamic>>[
        ...GlobalMaterialLocalizations.delegates,
        AppLocalizations.delegate,
      ],
      home: lockAsync.when(
        loading: () => const _StartupScreen(),
        error: (error, _) => _StartupError(error: error),
        data: (unlocked) => unlocked
            ? IntegrationBootstrap(
                navigatorKey: _navigatorKey,
                startupArgs: widget.startupArgs,
                child: const AppShell(),
              )
            : const LockScreen(),
      ),
    );
  }
}

class _StartupScreen extends StatelessWidget {
  const _StartupScreen();

  @override
  Widget build(BuildContext context) {
    return const Scaffold(body: Center(child: CircularProgressIndicator()));
  }
}

class _StartupError extends ConsumerWidget {
  const _StartupError({required this.error});

  final Object error;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      body: ErrorState(
        message: context.tr(
          'app.startupError',
          params: <String, String>{'error': '$error'},
        ),
        onRetry: () => ref.invalidate(appLockProvider),
      ),
    );
  }
}
