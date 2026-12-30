import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_version.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/omni_components.dart';
import '../dashboard/dashboard_screen.dart';
import '../jobs/jobs_screen.dart';
import '../settings/settings_screen.dart';
import '../tools/tools_home_screen.dart';
import 'command_palette.dart';
import 'shell_tab_provider.dart';

export 'shell_tab_provider.dart';

/// Адаптивный каркас приложения: фирменный `NavigationRail` шириной 232 px на
/// широких экранах (расширенный от 1080 px, компактный от 760 px) и
/// `NavigationBar` на узких.
class AppShell extends ConsumerWidget {
  const AppShell({super.key});

  static const double railBreakpoint = 760;
  static const double extendedRailBreakpoint = 1080;
  static const double extendedRailWidth = 232;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context;
    final index = ref.watch(selectedTabProvider);
    final version = ref.watch(currentVersionProvider);
    final pages = const <Widget>[
      DashboardScreen(),
      ToolsHomeScreen(),
      JobsScreen(),
      SettingsScreen(),
    ];
    final destinations =
        <({IconData icon, IconData selectedIcon, String label})>[
          (
            icon: Icons.dashboard_outlined,
            selectedIcon: Icons.dashboard,
            label: l10n.tr('nav.home'),
          ),
          (
            icon: Icons.handyman_outlined,
            selectedIcon: Icons.handyman,
            label: l10n.tr('tools.title'),
          ),
          (
            icon: Icons.history_outlined,
            selectedIcon: Icons.history,
            label: l10n.tr('nav.jobs'),
          ),
          (
            icon: Icons.settings_outlined,
            selectedIcon: Icons.settings,
            label: l10n.tr('nav.settings'),
          ),
        ];

    void openPalette() {
      final route = ModalRoute.of(context);
      if (route != null && !route.isCurrent) return;
      showCommandPalette(context, ref);
    }

    void selectTab(int value) {
      final route = ModalRoute.of(context);
      if (route != null && !route.isCurrent) return;
      ref.read(selectedTabProvider.notifier).select(value);
    }

    final shortcuts = <ShortcutActivator, VoidCallback>{
      const SingleActivator(LogicalKeyboardKey.keyK, control: true):
          openPalette,
      const SingleActivator(LogicalKeyboardKey.digit1, control: true): () =>
          selectTab(0),
      const SingleActivator(LogicalKeyboardKey.digit2, control: true): () =>
          selectTab(1),
      const SingleActivator(LogicalKeyboardKey.digit3, control: true): () =>
          selectTab(2),
      const SingleActivator(LogicalKeyboardKey.digit4, control: true): () =>
          selectTab(3),
    };

    return CallbackShortcuts(
      bindings: shortcuts,
      child: Focus(
        autofocus: true,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final useRail = width >= railBreakpoint;
            final extended = width >= extendedRailBreakpoint;
            final body = IndexedStack(index: index, children: pages);
            if (useRail) {
              final rail = NavigationRail(
                extended: extended,
                selectedIndex: index,
                onDestinationSelected: selectTab,
                labelType: extended
                    ? NavigationRailLabelType.none
                    : NavigationRailLabelType.all,
                minExtendedWidth: extendedRailWidth,
                leading: extended
                    ? _ExtendedRailLeading(
                        onPalette: openPalette,
                        paletteKey: const ValueKey<String>(
                          'command-palette-button',
                        ),
                      )
                    : _CompactRailLeading(
                        onPalette: openPalette,
                        paletteKey: const ValueKey<String>(
                          'command-palette-button',
                        ),
                      ),
                trailing: extended
                    ? _RailFooter(versionText: _versionLabel(context, version))
                    : _CompactRailFooter(
                        versionText: _versionLabel(context, version),
                      ),
                destinations: <NavigationRailDestination>[
                  for (final item in destinations)
                    NavigationRailDestination(
                      icon: Icon(item.icon),
                      selectedIcon: Icon(item.selectedIcon),
                      label: Text(item.label),
                    ),
                ],
              );
              return Scaffold(
                body: Row(
                  children: <Widget>[
                    if (extended)
                      SizedBox(width: extendedRailWidth, child: rail)
                    else
                      rail,
                    const VerticalDivider(width: 1),
                    Expanded(child: body),
                  ],
                ),
              );
            }
            return Scaffold(
              body: body,
              bottomNavigationBar: NavigationBar(
                selectedIndex: index,
                onDestinationSelected: selectTab,
                destinations: <NavigationDestination>[
                  for (final item in destinations)
                    NavigationDestination(
                      icon: Icon(item.icon),
                      selectedIcon: Icon(item.selectedIcon),
                      label: item.label,
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  String _versionLabel(BuildContext context, AppVersion version) {
    final semver = version.semver;
    final build = version.build;
    if (build > 0) {
      return context.tr(
        'shell.versionBuild',
        params: <String, String>{'version': semver, 'build': '$build'},
      );
    }
    return '${context.tr('common.version')} $semver';
  }
}

/// Логотип и название в расширенном rail.
class _ExtendedRailLeading extends StatelessWidget {
  const _ExtendedRailLeading({
    required this.onPalette,
    required this.paletteKey,
  });

  final VoidCallback onPalette;
  final Key paletteKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
          child: Row(
            children: <Widget>[
              const OmniBrandMark(size: 40),
              const SizedBox(width: OmniSpace.md),
              Expanded(
                child: Text(
                  'OmniForge',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleLarge,
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: Tooltip(
            message: l10n.tr('shell.commandPalette'),
            child: Semantics(
              button: true,
              label: l10n.tr('shell.commandPalette'),
              child: Material(
                color: scheme.surfaceContainer,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
                  side: BorderSide(color: scheme.outlineVariant),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: paletteKey,
                  onTap: onPalette,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      child: Row(
                        children: <Widget>[
                          Icon(
                            Icons.search,
                            size: 20,
                            color: scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              l10n.tr('shell.commandPaletteShort'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: scheme.onSurface,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          const KeyboardHint(label: 'Ctrl+K'),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Логотип-марка и кнопка палитры в компактном rail.
class _CompactRailLeading extends StatelessWidget {
  const _CompactRailLeading({
    required this.onPalette,
    required this.paletteKey,
  });

  final VoidCallback onPalette;
  final Key paletteKey;

  @override
  Widget build(BuildContext context) {
    final l10n = context;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        const Padding(
          padding: EdgeInsets.only(top: 12, bottom: 6),
          child: OmniBrandMark(size: 38),
        ),
        IconButton(
          key: paletteKey,
          tooltip: l10n.tr('shell.commandPalette'),
          onPressed: onPalette,
          icon: const Icon(Icons.search),
        ),
      ],
    );
  }
}

/// Нижний блок расширенного rail: локальный режим и версия приложения.
class _RailFooter extends StatelessWidget {
  const _RailFooter({required this.versionText});

  final String versionText;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tokens = context.omniTokens;
    final l10n = context;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Divider(height: 1, color: scheme.outlineVariant),
          const SizedBox(height: OmniSpace.md),
          Row(
            children: <Widget>[
              Icon(
                Icons.verified_user_outlined,
                size: 16,
                color: tokens.confirmed,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  l10n.tr('shell.localMode'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            versionText,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// Минимальный индикатор режима в компактном rail.
class _CompactRailFooter extends StatelessWidget {
  const _CompactRailFooter({required this.versionText});

  final String versionText;

  @override
  Widget build(BuildContext context) {
    final tokens = context.omniTokens;
    final l10n = context;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Tooltip(
        message: '${l10n.tr('shell.localMode')} · $versionText',
        child: Icon(
          Icons.verified_user_outlined,
          size: 20,
          color: tokens.confirmed,
        ),
      ),
    );
  }
}
