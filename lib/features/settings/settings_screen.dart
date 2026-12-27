import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/providers.dart';
import '../../core/widgets/status_views.dart';
import '../updates/update_section.dart';
import 'api_section.dart';
import 'webhooks_section.dart';
import 'engines_section.dart';
import 'integration_section.dart';
import 'profile_section.dart';
import 'security_section.dart';
import 'settings_controller.dart';
import 'watch_folders_section.dart';

/// Экран настроек: оформление, обновления, движки, безопасность, данные.
class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  Future<void> _cleanTemp(BuildContext context, WidgetRef ref) async {
    final removed = await ref.read(tempFileManagerProvider).sweepStale();
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            context.tr(
              'settings.data.cleaned',
              params: <String, String>{'count': '$removed'},
            ),
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final l10n = context;
    final settingsAsync = ref.watch(settingsProvider);
    final themeMode = settingsAsync.asData?.value.themeMode ?? ThemeMode.system;
    final languageCode = settingsAsync.asData?.value.languageCode ?? 'ru';
    final version = ref.watch(currentVersionProvider);

    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 920),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                l10n.tr('settings.title'),
                style: theme.textTheme.headlineSmall,
              ),
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      SectionHeader(
                        icon: Icons.palette_outlined,
                        title: l10n.tr('settings.appearance.title'),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        l10n.tr('settings.appearance.theme'),
                        style: theme.textTheme.labelLarge,
                      ),
                      const SizedBox(height: 8),
                      SegmentedButton<ThemeMode>(
                        showSelectedIcon: false,
                        segments: <ButtonSegment<ThemeMode>>[
                          ButtonSegment<ThemeMode>(
                            value: ThemeMode.system,
                            icon: const Icon(Icons.brightness_auto_outlined),
                            label: Text(l10n.tr('settings.theme.system')),
                          ),
                          ButtonSegment<ThemeMode>(
                            value: ThemeMode.light,
                            icon: const Icon(Icons.light_mode_outlined),
                            label: Text(l10n.tr('settings.theme.light')),
                          ),
                          ButtonSegment<ThemeMode>(
                            value: ThemeMode.dark,
                            icon: const Icon(Icons.dark_mode_outlined),
                            label: Text(l10n.tr('settings.theme.dark')),
                          ),
                        ],
                        selected: <ThemeMode>{themeMode},
                        onSelectionChanged: (selection) {
                          if (selection.isEmpty) return;
                          ref
                              .read(settingsProvider.notifier)
                              .setThemeMode(selection.first);
                        },
                      ),
                      const SizedBox(height: 20),
                      Text(
                        l10n.tr('settings.appearance.language'),
                        style: theme.textTheme.labelLarge,
                      ),
                      const SizedBox(height: 8),
                      SegmentedButton<String>(
                        key: const ValueKey<String>('settings-language'),
                        showSelectedIcon: false,
                        segments: <ButtonSegment<String>>[
                          ButtonSegment<String>(
                            value: 'ru',
                            label: Text(l10n.tr('settings.language.ru')),
                          ),
                          ButtonSegment<String>(
                            value: 'en',
                            label: Text(l10n.tr('settings.language.en')),
                          ),
                        ],
                        selected: <String>{languageCode},
                        onSelectionChanged: (selection) {
                          if (selection.isEmpty) return;
                          ref
                              .read(settingsProvider.notifier)
                              .setLanguage(selection.first);
                        },
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              const UpdateSection(),
              const SizedBox(height: 16),
              const EnginesSection(),
              const SizedBox(height: 16),
              const WatchFoldersSection(),
              const SizedBox(height: 16),
              const IntegrationSection(),
              const SizedBox(height: 16),
              const ApiSection(),
              const SizedBox(height: 16),
              const WebhooksSection(),
              const SizedBox(height: 16),
              const ProfileSection(),
              const SizedBox(height: 16),
              const SecuritySection(),
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      SectionHeader(
                        icon: Icons.storage_outlined,
                        title: l10n.tr('settings.data.title'),
                      ),
                      const SizedBox(height: 12),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.cleaning_services_outlined),
                        title: Text(l10n.tr('settings.data.cleanTemp')),
                        subtitle: Text(
                          l10n.tr('settings.data.cleanTempSubtitle'),
                        ),
                        trailing: OutlinedButton(
                          onPressed: () => _cleanTemp(context, ref),
                          child: Text(l10n.tr('common.clear')),
                        ),
                      ),
                      const Divider(),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.info_outline),
                        title: Text(l10n.tr('settings.data.about')),
                        subtitle: Text(
                          l10n.tr(
                            'settings.data.aboutText',
                            params: <String, String>{
                              'version': version.build > 0
                                  ? '${version.semver} (сборка ${version.build})'
                                  : version.semver,
                            },
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 24),
            ],
          ),
        ),
      ),
    );
  }
}
