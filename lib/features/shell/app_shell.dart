import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_version.dart';
import '../../core/jobs/job_queue.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/logging/app_logger.dart';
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

/// Раздел настроек, доступный из командной палитры.
class _SettingsPaletteSection {
  const _SettingsPaletteSection(
    this.id,
    this.icon,
    this.titleKey,
    this.keywords,
  );

  final String id;
  final IconData icon;
  final String titleKey;
  final String keywords;
}

/// Соответствует списку разделов в `SettingsScreen` (порядок и id совпадают).
const List<_SettingsPaletteSection> _settingsPaletteSections =
    <_SettingsPaletteSection>[
      _SettingsPaletteSection(
        'appearance',
        Icons.palette_outlined,
        'settings.appearance.title',
        'оформление тема язык theme language appearance',
      ),
      _SettingsPaletteSection(
        'updates',
        Icons.system_update_alt,
        'updates.title',
        'обновления updates версия version',
      ),
      _SettingsPaletteSection(
        'engines',
        Icons.extension_outlined,
        'settings.deps.title',
        'компоненты движки зависимости engines deps components',
      ),
      _SettingsPaletteSection(
        'watch',
        Icons.folder_special_outlined,
        'settings.watch.title',
        'горячие папки watch folders',
      ),
      _SettingsPaletteSection(
        'integration',
        Icons.integration_instructions_outlined,
        'settings.integration.title',
        'интеграция система integration',
      ),
      _SettingsPaletteSection(
        'api',
        Icons.api,
        'settings.api.title',
        'api локальный сервер',
      ),
      _SettingsPaletteSection(
        'webhooks',
        Icons.webhook,
        'settings.webhooks.title',
        'webhooks вебхуки',
      ),
      _SettingsPaletteSection(
        'profile',
        Icons.import_export,
        'settings.profile.title',
        'профиль перенос profile import export',
      ),
      _SettingsPaletteSection(
        'security',
        Icons.shield_outlined,
        'security.title',
        'безопасность pin биометрия security',
      ),
      _SettingsPaletteSection(
        'data',
        Icons.storage_outlined,
        'settings.data.title',
        'данные обслуживание очистка data storage',
      ),
      _SettingsPaletteSection(
        'about',
        Icons.info_outline,
        'settings.data.about',
        'о программе about версия доноры источники version donors',
      ),
    ];

/// Адаптивный каркас приложения: фирменный `NavigationRail` шириной 232 px на
/// широких экранах (расширенный от 1080 px, компактный от 760 px) и
/// `NavigationBar` на узких.
///
/// Горячие клавиши Ctrl+K и Ctrl+1..4 зарегистрированы как ранние обработчики
/// `FocusManager`, поэтому работают в любом маршруте (включая вложенные
/// страницы инструментов); командная палитра открывается в корневом
/// навигаторе.
class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key, this.pages});

  /// Страницы вкладок. По умолчанию — экраны приложения; переопределяется в
  /// тестах адаптивного каркаса, чтобы проверять оболочку изолированно.
  final List<Widget>? pages;

  static const double railBreakpoint = 760;
  static const double extendedRailBreakpoint = 1080;
  static const double extendedRailWidth = 232;

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  static const int _maxRecentPaletteActions = 5;

  final List<PaletteAction> _recentPaletteActions = <PaletteAction>[];
  JobQueueService? _queue;
  bool _queueAttaching = false;
  bool _paletteOpen = false;
  String? _pendingSettingsSection;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addEarlyKeyEventHandler(_handleEarlyKeyEvent);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _attachQueueIfReady();
    });
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_handleEarlyKeyEvent);
    _queue?.removeListener(_onQueueChanged);
    _queue = null;
    super.dispose();
  }

  KeyEventResult _handleEarlyKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    if (!keyboard.isControlPressed) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final tabIndex = _tabShortcutIndex(key);
    if (_paletteOpen) {
      if (key == LogicalKeyboardKey.keyK) {
        Navigator.of(context, rootNavigator: true).pop();
        return KeyEventResult.handled;
      }
      if (tabIndex != null) {
        Navigator.of(context, rootNavigator: true).pop();
        _selectTabFromShortcut(tabIndex);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.keyK) {
      unawaited(_openPalette());
      return KeyEventResult.handled;
    }
    if (tabIndex != null) {
      _selectTabFromShortcut(tabIndex);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  int? _tabShortcutIndex(LogicalKeyboardKey key) {
    if (key == LogicalKeyboardKey.digit1 || key == LogicalKeyboardKey.numpad1) {
      return 0;
    }
    if (key == LogicalKeyboardKey.digit2 || key == LogicalKeyboardKey.numpad2) {
      return 1;
    }
    if (key == LogicalKeyboardKey.digit3 || key == LogicalKeyboardKey.numpad3) {
      return 2;
    }
    if (key == LogicalKeyboardKey.digit4 || key == LogicalKeyboardKey.numpad4) {
      return 3;
    }
    return null;
  }

  void _selectTab(int value) {
    ref.read(selectedTabProvider.notifier).select(value);
    if (value == 2) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _attachQueueIfReady();
      });
    }
  }

  /// Переключение вкладки горячей клавишей из любого маршрута: сначала
  /// закрываются вложенные страницы, затем выбирается вкладка.
  void _selectTabFromShortcut(int index) {
    Navigator.of(
      context,
      rootNavigator: true,
    ).popUntil((route) => route.isFirst);
    _selectTab(index);
  }

  Future<void> _openPalette() async {
    if (_paletteOpen || !mounted) return;
    _paletteOpen = true;
    _attachQueueIfReady();
    try {
      final selected = await showCommandPalette(
        context,
        ref,
        actions: _buildPaletteActions(),
        recent: List<PaletteAction>.unmodifiable(_recentPaletteActions),
      );
      if (selected != null && mounted) {
        _rememberRecentAction(selected);
      }
    } finally {
      _paletteOpen = false;
    }
  }

  List<PaletteAction> _buildPaletteActions() {
    final l10n = AppLocalizations.of(context);
    final settingsSubtitle = l10n.tr('nav.settings');
    final settingsKeywords = l10n.tr('commandPalette.nav.settings');
    final actions = <PaletteAction>[
      for (final section in _settingsPaletteSections)
        PaletteAction(
          id: 'settings-${section.id}',
          title: l10n.tr(section.titleKey),
          subtitle: settingsSubtitle,
          icon: section.icon,
          groupKey: 'settings.sections.title',
          keywords: <String>[
            l10n.tr(section.titleKey),
            settingsSubtitle,
            settingsKeywords,
            section.keywords,
          ].join(' '),
          onTap: () => _openSettingsSection(section.id),
        ),
    ];
    final queue = _queue;
    if (queue != null) {
      final paused = queue.isPaused;
      actions.add(
        PaletteAction(
          id: 'queue-toggle-pause',
          title: l10n.tr(paused ? 'jobs.resumeQueue' : 'jobs.pauseQueue'),
          subtitle: l10n.tr('nav.jobs'),
          icon: paused ? Icons.play_arrow : Icons.pause,
          keywords: <String>[
            l10n.tr('jobs.pauseQueue'),
            l10n.tr('jobs.resumeQueue'),
            l10n.tr('nav.jobs'),
            'пауза очередь pause resume queue',
          ].join(' '),
          onTap: () => queue.togglePause(),
        ),
      );
    }
    return actions;
  }

  void _rememberRecentAction(PaletteAction action) {
    if (!mounted) return;
    final updated = <PaletteAction>[
      action,
      for (final item in _recentPaletteActions)
        if (item.id != action.id) item,
    ];
    if (updated.length > _maxRecentPaletteActions) {
      updated.removeRange(_maxRecentPaletteActions, updated.length);
    }
    setState(() {
      _recentPaletteActions
        ..clear()
        ..addAll(updated);
    });
  }

  /// Открывает раздел настроек из палитры: переходит на вкладку «Настройки»
  /// и активирует навигационный элемент раздела (ключ `settings-nav-<id>`).
  void _openSettingsSection(String sectionId) {
    Navigator.of(
      context,
      rootNavigator: true,
    ).popUntil((route) => route.isFirst);
    ref.read(selectedTabProvider.notifier).select(3);
    _pendingSettingsSection = sectionId;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _applyPendingSettingsSection();
    });
  }

  void _applyPendingSettingsSection() {
    final sectionId = _pendingSettingsSection;
    if (sectionId == null || !mounted) return;
    _pendingSettingsSection = null;
    final element = _findElementByKey(
      context as Element,
      ValueKey<String>('settings-nav-$sectionId'),
    );
    final widget = element?.widget;
    if (widget is InkWell) {
      widget.onTap?.call();
    }
  }

  Element? _findElementByKey(Element root, Key key) {
    if (root.widget.key == key) return root;
    Element? match;
    root.visitChildElements((child) {
      if (match != null) return;
      match = _findElementByKey(child, key);
    });
    return match;
  }

  void _attachQueueIfReady() {
    if (!mounted || _queue != null || _queueAttaching) return;
    final container = ProviderScope.containerOf(context, listen: false);
    // Не создаём очередь из оболочки: подключаемся только если она уже
    // инициализирована (после запуска заданий или открытия вкладки «Задачи»).
    // ignore: deprecated_member_use
    if (!container.exists(jobQueueProvider)) return;
    _queueAttaching = true;
    unawaited(
      ref
          .read(jobQueueProvider.future)
          .then(
            (queue) {
              _queueAttaching = false;
              if (!mounted) return;
              setState(() => _queue = queue);
              queue.addListener(_onQueueChanged);
            },
            onError: (Object error, StackTrace stackTrace) {
              _queueAttaching = false;
              AppLogger.debug(
                'shell',
                'Очередь недоступна для индикатора: $error',
              );
            },
          ),
    );
  }

  void _onQueueChanged() {
    if (!mounted) return;
    setState(() {});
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

  Widget _destinationIcon(
    IconData icon, {
    required bool showJobsBadge,
    required int activeJobs,
  }) {
    final child = Icon(icon);
    if (!showJobsBadge || activeJobs <= 0) return child;
    return Badge(label: Text('$activeJobs'), child: child);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context;
    final index = ref.watch(selectedTabProvider);
    final version = ref.watch(currentVersionProvider);
    final activeJobs = _queue == null
        ? 0
        : _queue!.pendingCount + _queue!.runningCount;
    final pages =
        widget.pages ??
        const <Widget>[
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

    Widget buildBody() {
      return LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final useRail = width >= AppShell.railBreakpoint;
          final extended = width >= AppShell.extendedRailBreakpoint;
          final body = IndexedStack(index: index, children: pages);
          if (useRail) {
            final rail = NavigationRail(
              extended: extended,
              selectedIndex: index,
              onDestinationSelected: _selectTab,
              labelType: extended
                  ? NavigationRailLabelType.none
                  : NavigationRailLabelType.all,
              minExtendedWidth: AppShell.extendedRailWidth,
              leading: extended
                  ? _ExtendedRailLeading(
                      onPalette: _openPalette,
                      paletteKey: const ValueKey<String>(
                        'command-palette-button',
                      ),
                    )
                  : _CompactRailLeading(
                      onPalette: _openPalette,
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
                for (var i = 0; i < destinations.length; i++)
                  NavigationRailDestination(
                    icon: _destinationIcon(
                      destinations[i].icon,
                      showJobsBadge: i == 2,
                      activeJobs: activeJobs,
                    ),
                    selectedIcon: _destinationIcon(
                      destinations[i].selectedIcon,
                      showJobsBadge: i == 2,
                      activeJobs: activeJobs,
                    ),
                    label: Text(destinations[i].label),
                  ),
              ],
            );
            return Scaffold(
              body: Row(
                children: <Widget>[
                  SafeArea(
                    right: false,
                    child: extended
                        ? SizedBox(
                            width: AppShell.extendedRailWidth,
                            child: rail,
                          )
                        : rail,
                  ),
                  const VerticalDivider(width: 1),
                  Expanded(child: SafeArea(left: false, child: body)),
                ],
              ),
            );
          }
          return Scaffold(
            body: SafeArea(bottom: false, child: body),
            bottomNavigationBar: NavigationBar(
              selectedIndex: index,
              onDestinationSelected: _selectTab,
              destinations: <NavigationDestination>[
                for (var i = 0; i < destinations.length; i++)
                  NavigationDestination(
                    icon: _destinationIcon(
                      destinations[i].icon,
                      showJobsBadge: i == 2,
                      activeJobs: activeJobs,
                    ),
                    selectedIcon: _destinationIcon(
                      destinations[i].selectedIcon,
                      showJobsBadge: i == 2,
                      activeJobs: activeJobs,
                    ),
                    label: destinations[i].label,
                  ),
              ],
            ),
          );
        },
      );
    }

    return Focus(autofocus: true, child: buildBody());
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
                  side: BorderSide(color: scheme.outline),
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
                                fontWeight: FontWeight.w600,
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
