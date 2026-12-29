import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/l10n/app_localizations.dart';
import '../dashboard/dashboard_screen.dart';
import '../jobs/jobs_screen.dart';
import '../settings/settings_screen.dart';
import '../tools/tools_home_screen.dart';
import 'command_palette.dart';
import 'shell_tab_provider.dart';

export 'shell_tab_provider.dart';

/// Адаптивный каркас приложения: `NavigationRail` на широких экранах
/// (≥ 760 px, расширенный ≥ 1080 px) и `NavigationBar` на узких.
class AppShell extends ConsumerWidget {
  const AppShell({super.key});

  static const double railBreakpoint = 760;
  static const double extendedRailBreakpoint = 1080;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context;
    final index = ref.watch(selectedTabProvider);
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
              return Scaffold(
                body: Row(
                  children: <Widget>[
                    NavigationRail(
                      extended: extended,
                      selectedIndex: index,
                      onDestinationSelected: selectTab,
                      labelType: extended
                          ? NavigationRailLabelType.none
                          : NavigationRailLabelType.all,
                      minExtendedWidth: 190,
                      leading: Padding(
                        padding: EdgeInsets.only(
                          top: 12,
                          bottom: extended ? 12 : 4,
                        ),
                        child: IconButton(
                          key: const ValueKey<String>('command-palette-button'),
                          tooltip: l10n.tr('shell.commandPalette'),
                          onPressed: openPalette,
                          icon: const Icon(Icons.search),
                        ),
                      ),
                      destinations: <NavigationRailDestination>[
                        for (final item in destinations)
                          NavigationRailDestination(
                            icon: Icon(item.icon),
                            selectedIcon: Icon(item.selectedIcon),
                            label: Text(item.label),
                          ),
                      ],
                    ),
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
}
