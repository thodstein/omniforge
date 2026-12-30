import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_version.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/omni_components.dart';
import '../../core/widgets/status_views.dart';
import '../updates/update_section.dart';
import 'api_section.dart';
import 'engines_section.dart';
import 'integration_section.dart';
import 'profile_section.dart';
import 'security_section.dart';
import 'settings_controller.dart';
import 'watch_folders_section.dart';
import 'webhooks_section.dart';

class _SettingsSectionSpec {
  const _SettingsSectionSpec({
    required this.id,
    required this.icon,
    required this.titleKey,
  });

  final String id;
  final IconData icon;
  final String titleKey;
}

const List<_SettingsSectionSpec> _sectionSpecs = <_SettingsSectionSpec>[
  _SettingsSectionSpec(
    id: 'appearance',
    icon: Icons.palette_outlined,
    titleKey: 'settings.appearance.title',
  ),
  _SettingsSectionSpec(
    id: 'updates',
    icon: Icons.system_update_alt,
    titleKey: 'updates.title',
  ),
  _SettingsSectionSpec(
    id: 'engines',
    icon: Icons.extension_outlined,
    titleKey: 'settings.deps.title',
  ),
  _SettingsSectionSpec(
    id: 'watch',
    icon: Icons.folder_special_outlined,
    titleKey: 'settings.watch.title',
  ),
  _SettingsSectionSpec(
    id: 'integration',
    icon: Icons.integration_instructions_outlined,
    titleKey: 'settings.integration.title',
  ),
  _SettingsSectionSpec(
    id: 'api',
    icon: Icons.api,
    titleKey: 'settings.api.title',
  ),
  _SettingsSectionSpec(
    id: 'webhooks',
    icon: Icons.webhook,
    titleKey: 'settings.webhooks.title',
  ),
  _SettingsSectionSpec(
    id: 'profile',
    icon: Icons.import_export,
    titleKey: 'settings.profile.title',
  ),
  _SettingsSectionSpec(
    id: 'security',
    icon: Icons.shield_outlined,
    titleKey: 'security.title',
  ),
  _SettingsSectionSpec(
    id: 'data',
    icon: Icons.storage_outlined,
    titleKey: 'settings.data.title',
  ),
];

/// Экран настроек: оформление, обновления, компоненты, безопасность, данные.
///
/// На широких экранах слева отображается список разделов с якорной
/// прокруткой, на узких — вертикальный список разделов над секциями.
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final ScrollController _scrollController = ScrollController();
  final Map<String, GlobalKey> _sectionKeys = <String, GlobalKey>{
    for (final spec in _sectionSpecs)
      spec.id: GlobalKey(debugLabel: 'settings-section-${spec.id}'),
  };
  String _activeSection = _sectionSpecs.first.id;
  bool _programmaticScroll = false;
  bool _wideLayout = false;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_handleScroll);
  }

  @override
  void dispose() {
    _scrollController.removeListener(_handleScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _handleScroll() {
    if (!mounted || !_wideLayout || _programmaticScroll) return;
    String? active;
    for (final spec in _sectionSpecs) {
      final sectionContext = _sectionKeys[spec.id]?.currentContext;
      if (sectionContext == null) continue;
      final renderObject = sectionContext.findRenderObject();
      if (renderObject is! RenderBox || !renderObject.attached) continue;
      final top = renderObject.localToGlobal(Offset.zero).dy;
      if (top <= 200) active = spec.id;
    }
    if (active != null && active != _activeSection) {
      setState(() => _activeSection = active!);
    }
  }

  void _jumpTo(String id) {
    final target = _sectionKeys[id];
    if (target == null) return;
    setState(() => _activeSection = id);
    final targetContext = target.currentContext;
    if (targetContext == null) return;
    _programmaticScroll = true;
    unawaited(
      Scrollable.ensureVisible(
        targetContext,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
        alignment: 0.02,
      ).whenComplete(() {
        _programmaticScroll = false;
      }),
    );
  }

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

  Widget _buildSection(
    BuildContext context,
    WidgetRef ref,
    String id, {
    required ThemeMode themeMode,
    required String languageCode,
    required AppVersion version,
  }) {
    final Widget child;
    switch (id) {
      case 'appearance':
        child = _AppearanceCard(
          themeMode: themeMode,
          languageCode: languageCode,
          onThemeModeChanged: (mode) =>
              ref.read(settingsProvider.notifier).setThemeMode(mode),
          onLanguageChanged: (code) =>
              ref.read(settingsProvider.notifier).setLanguage(code),
        );
      case 'updates':
        child = const UpdateSection();
      case 'engines':
        child = const EnginesSection();
      case 'watch':
        child = const WatchFoldersSection();
      case 'integration':
        child = const IntegrationSection();
      case 'api':
        child = const ApiSection();
      case 'webhooks':
        child = const WebhooksSection();
      case 'profile':
        child = const ProfileSection();
      case 'security':
        child = const SecuritySection();
      case 'data':
        child = _DataCard(
          version: version,
          onCleanTemp: () => _cleanTemp(context, ref),
        );
      default:
        child = const SizedBox.shrink();
    }
    return Padding(
      key: _sectionKeys[id],
      padding: const EdgeInsets.only(bottom: OmniSpace.lg),
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context;
    final settingsAsync = ref.watch(settingsProvider);
    final themeMode = settingsAsync.asData?.value.themeMode ?? ThemeMode.system;
    final languageCode = settingsAsync.asData?.value.languageCode ?? 'ru';
    final version = ref.watch(currentVersionProvider);

    final sectionWidgets = <Widget>[
      for (final spec in _sectionSpecs)
        _buildSection(
          context,
          ref,
          spec.id,
          themeMode: themeMode,
          languageCode: languageCode,
          version: version,
        ),
    ];
    final navItems = <Widget>[
      for (var i = 0; i < _sectionSpecs.length; i++)
        _SettingsNavItem(
          id: _sectionSpecs[i].id,
          icon: _sectionSpecs[i].icon,
          label: '${i + 1}. ${l10n.tr(_sectionSpecs[i].titleKey)}',
          selected: _activeSection == _sectionSpecs[i].id,
          onTap: () => _jumpTo(_sectionSpecs[i].id),
        ),
    ];

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: OmniSpace.contentMaxWidth,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              WorkspaceHeader(
                title: l10n.tr('settings.title'),
                subtitle: l10n.tr('settings.subtitle'),
              ),
              const SizedBox(height: OmniSpace.lg),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final wide = constraints.maxWidth >= 980;
                    _wideLayout = wide;
                    if (wide) {
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          SizedBox(
                            width: 252,
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.only(
                                bottom: OmniSpace.xl,
                              ),
                              child: SurfacePanel(
                                tone: SurfaceTone.subtle,
                                padding: const EdgeInsets.all(OmniSpace.sm),
                                child: Column(children: navItems),
                              ),
                            ),
                          ),
                          const SizedBox(width: OmniSpace.xl),
                          Expanded(
                            child: SingleChildScrollView(
                              controller: _scrollController,
                              padding: const EdgeInsets.only(
                                bottom: OmniSpace.xl,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: sectionWidgets,
                              ),
                            ),
                          ),
                        ],
                      );
                    }
                    return SingleChildScrollView(
                      controller: _scrollController,
                      padding: const EdgeInsets.only(bottom: OmniSpace.xl),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          SurfacePanel(
                            tone: SurfaceTone.subtle,
                            padding: const EdgeInsets.all(OmniSpace.sm),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    OmniSpace.sm,
                                    OmniSpace.xs,
                                    OmniSpace.sm,
                                    OmniSpace.xs,
                                  ),
                                  child: SectionTitle(
                                    icon: Icons.list_alt,
                                    title: l10n.tr('settings.sections.title'),
                                  ),
                                ),
                                ...navItems,
                              ],
                            ),
                          ),
                          const SizedBox(height: OmniSpace.lg),
                          ...sectionWidgets,
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SettingsNavItem extends StatelessWidget {
  const _SettingsNavItem({
    required this.id,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String id;
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: OmniSpace.xs),
      child: Material(
        color: selected ? scheme.primaryContainer : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
          side: BorderSide(
            color: selected ? scheme.primary : Colors.transparent,
            width: 1.4,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey<String>('settings-nav-$id'),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: OmniSpace.sm,
                vertical: OmniSpace.sm,
              ),
              child: Row(
                children: <Widget>[
                  Icon(
                    icon,
                    size: 20,
                    color: selected
                        ? scheme.onPrimaryContainer
                        : scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: OmniSpace.sm),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: selected
                            ? scheme.onPrimaryContainer
                            : scheme.onSurface,
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AppearanceCard extends StatelessWidget {
  const _AppearanceCard({
    required this.themeMode,
    required this.languageCode,
    required this.onThemeModeChanged,
    required this.onLanguageChanged,
  });

  final ThemeMode themeMode;
  final String languageCode;
  final ValueChanged<ThemeMode> onThemeModeChanged;
  final ValueChanged<String> onLanguageChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context;
    return Card(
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
                onThemeModeChanged(selection.first);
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
                onLanguageChanged(selection.first);
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _DataCard extends StatelessWidget {
  const _DataCard({required this.version, required this.onCleanTemp});

  final AppVersion version;
  final VoidCallback onCleanTemp;

  @override
  Widget build(BuildContext context) {
    final l10n = context;
    return Card(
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
              subtitle: Text(l10n.tr('settings.data.cleanTempSubtitle')),
              trailing: OutlinedButton(
                onPressed: onCleanTemp,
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
    );
  }
}
