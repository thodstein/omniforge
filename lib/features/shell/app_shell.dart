import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/l10n/app_localizations.dart';
import '../dashboard/dashboard_screen.dart';
import '../jobs/jobs_screen.dart';
import '../settings/settings_screen.dart';

/// Выбранная вкладка корневой навигации (0 — Главная, 1 — Задачи, 2 — Настройки).
class SelectedTabController extends Notifier<int> {
  @override
  int build() => 0;

  void select(int index) {
    state = index.clamp(0, 2);
  }
}

final selectedTabProvider = NotifierProvider<SelectedTabController, int>(
  SelectedTabController.new,
);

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

    return LayoutBuilder(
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
                  onDestinationSelected: (value) =>
                      ref.read(selectedTabProvider.notifier).select(value),
                  labelType: extended
                      ? NavigationRailLabelType.none
                      : NavigationRailLabelType.all,
                  minExtendedWidth: 190,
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
            onDestinationSelected: (value) =>
                ref.read(selectedTabProvider.notifier).select(value),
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
    );
  }
}
