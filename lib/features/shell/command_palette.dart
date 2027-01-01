import 'dart:math' as math;
import 'dart:ui' show SemanticsRole;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/omni_components.dart';
import '../tools/tool_catalog.dart';
import 'shell_tab_provider.dart';

/// Команда, доступная в командной палитре (вкладка, инструмент, раздел
/// настроек или пользовательское действие).
///
/// Палитра не знает о фичах приложения: дополнительные команды и недавние
/// элементы передаёт вызывающая сторона (например, `AppShell`).
class PaletteAction {
  const PaletteAction({
    required this.id,
    required this.title,
    required this.icon,
    required this.onTap,
    this.subtitle = '',
    this.keywords = '',
    this.groupKey,
  });

  final String id;
  final String title;
  final IconData icon;
  final VoidCallback onTap;
  final String subtitle;
  final String keywords;

  /// Ключ l10n для заголовка группы в начальном представлении палитры
  /// (например, `settings.sections.title`).
  final String? groupKey;
}

/// Открывает командную палитру (Ctrl+K) в корневом навигаторе.
///
/// [actions] — дополнительные команды (разделы настроек, действия оболочки);
/// [recent] — недавние команды для секции «Недавние» в начальном
/// представлении. Возвращает выбранную команду или `null`, если палитра
/// закрыта без выбора, чтобы вызывающая сторона могла запомнить её.
Future<PaletteAction?> showCommandPalette(
  BuildContext context,
  WidgetRef ref, {
  List<PaletteAction> actions = const <PaletteAction>[],
  List<PaletteAction> recent = const <PaletteAction>[],
}) {
  return showDialog<PaletteAction?>(
    context: context,
    useRootNavigator: true,
    builder: (dialogContext) => _CommandPaletteDialog(
      shellContext: context,
      tabController: ref.read(selectedTabProvider.notifier),
      actions: actions,
      recent: recent,
    ),
  );
}

class _PaletteEntry {
  const _PaletteEntry({required this.key, required this.action});

  /// Уникальный ключ строки внутри палитры (`tab-home`, `tool-pdf`,
  /// `action-settings-updates`, `recent-tool-pdf`).
  final String key;
  final PaletteAction action;
}

class _PaletteRow {
  const _PaletteRow.header(this.title) : entry = null, isDivider = false;

  const _PaletteRow.divider() : entry = null, title = null, isDivider = true;

  const _PaletteRow.entry(this.entry) : title = null, isDivider = false;

  final _PaletteEntry? entry;
  final String? title;
  final bool isDivider;
}

class _PaletteView {
  const _PaletteView({required this.rows, required this.entries});

  final List<_PaletteRow> rows;
  final List<_PaletteEntry> entries;
}

class _CommandPaletteDialog extends StatefulWidget {
  const _CommandPaletteDialog({
    required this.shellContext,
    required this.tabController,
    required this.actions,
    required this.recent,
  });

  final BuildContext shellContext;
  final SelectedTabController tabController;
  final List<PaletteAction> actions;
  final List<PaletteAction> recent;

  @override
  State<_CommandPaletteDialog> createState() => _CommandPaletteDialogState();
}

class _CommandPaletteDialogState extends State<_CommandPaletteDialog> {
  final TextEditingController _queryController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final Map<String, GlobalKey> _rowKeys = <String, GlobalKey>{};
  String _query = '';
  int _selected = 0;
  bool _closing = false;
  List<_PaletteEntry> _visibleEntries = const <_PaletteEntry>[];

  @override
  void initState() {
    super.initState();
    // На пустом запросе выбор не должен по умолчанию указывать на «Главная»:
    // выбрана первая недавняя/дополнительная команда, а при их отсутствии —
    // ничего (Enter не срабатывает, пока пользователь не выберет строку).
    _selected = _hasInitialActions ? 0 : -1;
  }

  bool get _hasInitialActions =>
      widget.recent.isNotEmpty || widget.actions.isNotEmpty;

  @override
  void dispose() {
    _queryController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  int _defaultSelectionForQuery(String value) {
    if (value.trim().isEmpty) return _hasInitialActions ? 0 : -1;
    return 0;
  }

  void _handleQueryChanged(String value) {
    setState(() {
      _query = value;
      _selected = _defaultSelectionForQuery(value);
    });
    _scheduleRevealSelected(direction: -1);
  }

  _PaletteView _buildView(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final shellContext = widget.shellContext;

    void openTab(int index) {
      Navigator.of(
        shellContext,
        rootNavigator: true,
      ).popUntil((route) => route.isFirst);
      widget.tabController.select(index);
    }

    final tabEntries = <_PaletteEntry>[
      _PaletteEntry(
        key: 'tab-home',
        action: PaletteAction(
          id: 'tab-home',
          icon: Icons.dashboard_outlined,
          title: l10n.tr('nav.home'),
          subtitle: l10n.tr('commandPalette.nav.home'),
          keywords:
              'главная рабочая область импорт файлы home dashboard import',
          onTap: () => openTab(0),
        ),
      ),
      _PaletteEntry(
        key: 'tab-tools',
        action: PaletteAction(
          id: 'tab-tools',
          icon: Icons.handyman_outlined,
          title: l10n.tr('tools.title'),
          subtitle: l10n.tr('commandPalette.nav.tools'),
          keywords: 'инструменты tools каталог',
          onTap: () => openTab(1),
        ),
      ),
      _PaletteEntry(
        key: 'tab-jobs',
        action: PaletteAction(
          id: 'tab-jobs',
          icon: Icons.history_outlined,
          title: l10n.tr('nav.jobs'),
          subtitle: l10n.tr('commandPalette.nav.jobs'),
          keywords: 'задачи очередь история jobs queue history',
          onTap: () => openTab(2),
        ),
      ),
      _PaletteEntry(
        key: 'tab-settings',
        action: PaletteAction(
          id: 'tab-settings',
          icon: Icons.settings_outlined,
          title: l10n.tr('nav.settings'),
          subtitle: l10n.tr('commandPalette.nav.settings'),
          keywords: 'настройки settings движки api обновления',
          onTap: () => openTab(3),
        ),
      ),
    ];

    final toolEntries = <_PaletteEntry>[
      for (final tool in ToolCatalog.entries)
        _PaletteEntry(
          key: 'tool-${tool.id}',
          action: PaletteAction(
            id: 'tool-${tool.id}',
            icon: tool.icon,
            title: l10n.tr(tool.titleKey),
            subtitle: l10n.tr(tool.descriptionKey),
            keywords: <String>[
              l10n.tr(tool.titleKey),
              l10n.tr(tool.descriptionKey),
              ...tool.keywords,
            ].join(' '),
            onTap: () {
              Navigator.of(
                shellContext,
                rootNavigator: true,
              ).push(MaterialPageRoute<void>(builder: tool.builder));
            },
          ),
        ),
    ];

    final extraEntries = <_PaletteEntry>[
      for (final action in widget.actions)
        _PaletteEntry(key: 'action-${action.id}', action: action),
    ];

    final query = _query.trim().toLowerCase();
    if (query.isEmpty) {
      final rows = <_PaletteRow>[];
      final entries = <_PaletteEntry>[];
      if (widget.recent.isNotEmpty) {
        rows.add(_PaletteRow.header(l10n.tr('tools.recent.title')));
        for (final action in widget.recent) {
          final entry = _PaletteEntry(
            key: 'recent-${action.id}',
            action: action,
          );
          rows.add(_PaletteRow.entry(entry));
          entries.add(entry);
        }
      }
      if (extraEntries.isNotEmpty) {
        String? currentGroup;
        for (final entry in extraEntries) {
          final groupKey = entry.action.groupKey;
          if (groupKey != null && groupKey != currentGroup) {
            currentGroup = groupKey;
            rows.add(_PaletteRow.header(l10n.tr(groupKey)));
          }
          rows.add(_PaletteRow.entry(entry));
          entries.add(entry);
        }
      }
      if ((widget.recent.isNotEmpty || extraEntries.isNotEmpty) &&
          (tabEntries.isNotEmpty || toolEntries.isNotEmpty)) {
        rows.add(const _PaletteRow.divider());
      }
      for (final entry in tabEntries) {
        rows.add(_PaletteRow.entry(entry));
        entries.add(entry);
      }
      for (final entry in toolEntries) {
        rows.add(_PaletteRow.entry(entry));
        entries.add(entry);
      }
      return _PaletteView(rows: rows, entries: entries);
    }

    final searchable = <_PaletteEntry>[
      ...tabEntries,
      ...toolEntries,
      ...extraEntries,
    ];
    final tokens = query
        .split(RegExp(r'\s+'))
        .where((token) => token.isNotEmpty)
        .toList(growable: false);
    final scored = <({_PaletteEntry entry, int score, int order})>[];
    for (var i = 0; i < searchable.length; i++) {
      final entry = searchable[i];
      final action = entry.action;
      final title = action.title.toLowerCase();
      final haystack = <String>[
        title,
        action.subtitle.toLowerCase(),
        action.keywords.toLowerCase(),
      ].join(' ');
      var score = 0;
      var matchedAll = true;
      for (final token in tokens) {
        if (title.startsWith(token)) {
          score += 6;
        } else if (title.contains(token)) {
          score += 4;
        } else if (haystack.contains(token)) {
          score += 1;
        } else {
          matchedAll = false;
          break;
        }
      }
      if (matchedAll) {
        scored.add((entry: entry, score: score, order: i));
      }
    }
    scored.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      return a.order.compareTo(b.order);
    });
    final entries = <_PaletteEntry>[for (final item in scored) item.entry];
    return _PaletteView(
      rows: <_PaletteRow>[
        for (final entry in entries) _PaletteRow.entry(entry),
      ],
      entries: entries,
    );
  }

  void _moveSelection(int delta) {
    final entries = _visibleEntries;
    if (entries.isEmpty) return;
    final current = _selected < 0
        ? (delta > 0 ? -1 : 0)
        : _selected.clamp(0, entries.length - 1);
    var next = current + delta;
    if (next < 0) next = entries.length - 1;
    if (next >= entries.length) next = 0;
    setState(() => _selected = next);
    _scheduleRevealSelected(direction: delta >= 0 ? 1 : -1);
  }

  void _moveToEdge({required bool start}) {
    final entries = _visibleEntries;
    if (entries.isEmpty) return;
    setState(() => _selected = start ? 0 : entries.length - 1);
    _scheduleRevealSelected(direction: start ? -1 : 1);
  }

  void _page(int direction) {
    final entries = _visibleEntries;
    if (entries.isEmpty) return;
    final current = _selected < 0 ? 0 : _selected.clamp(0, entries.length - 1);
    final next = (current + direction * 5).clamp(0, entries.length - 1);
    setState(() => _selected = next);
    _scheduleRevealSelected(direction: direction);
  }

  void _scheduleRevealSelected({required int direction}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _revealSelected(direction: direction);
    });
  }

  void _revealSelected({required int direction}) {
    final entries = _visibleEntries;
    if (_selected < 0 || _selected >= entries.length) return;
    final targetContext = _rowKeys[entries[_selected].key]?.currentContext;
    if (targetContext == null) return;
    Scrollable.ensureVisible(
      targetContext,
      alignmentPolicy: direction < 0
          ? ScrollPositionAlignmentPolicy.keepVisibleAtStart
          : ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      duration: const Duration(milliseconds: 80),
      curve: Curves.easeOut,
    );
  }

  void _activateSelected() {
    if (_closing) return;
    final entries = _visibleEntries;
    if (entries.isEmpty) return;
    final index = _selected < 0 ? -1 : _selected.clamp(0, entries.length - 1);
    if (index < 0) return;
    _run(entries[index]);
  }

  void _run(_PaletteEntry entry) {
    if (_closing) return;
    _closing = true;
    final action = entry.action;
    Navigator.of(context).pop(action);
    action.onTap();
  }

  void _close() {
    if (_closing) return;
    _closing = true;
    Navigator.of(context).pop();
  }

  GlobalKey _rowKey(String entryKey) =>
      _rowKeys.putIfAbsent(entryKey, () => GlobalKey(debugLabel: entryKey));

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final view = _buildView(context);
    final entries = view.entries;
    _visibleEntries = entries;
    final selected = entries.isEmpty || _selected < 0
        ? -1
        : _selected.clamp(0, entries.length - 1);
    final screenHeight = MediaQuery.sizeOf(context).height;
    final maxHeight = math.min(560.0, math.max(240.0, screenHeight * 0.85));
    final shortcuts = <ShortcutActivator, VoidCallback>{
      const SingleActivator(LogicalKeyboardKey.escape): _close,
      const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
          _moveSelection(1),
      const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
          _moveSelection(-1),
      const SingleActivator(LogicalKeyboardKey.pageDown): () => _page(1),
      const SingleActivator(LogicalKeyboardKey.pageUp): () => _page(-1),
      const SingleActivator(LogicalKeyboardKey.home): () =>
          _moveToEdge(start: true),
      const SingleActivator(LogicalKeyboardKey.end): () =>
          _moveToEdge(start: false),
      const SingleActivator(LogicalKeyboardKey.enter): _activateSelected,
      const SingleActivator(LogicalKeyboardKey.numpadEnter): _activateSelected,
    };
    return CallbackShortcuts(
      bindings: shortcuts,
      child: Dialog(
        key: const ValueKey<String>('command-palette-dialog'),
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 48),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: 620, maxHeight: maxHeight),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: TextField(
                  key: const ValueKey<String>('command-palette-input'),
                  controller: _queryController,
                  autofocus: true,
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search),
                    hintText: l10n.tr('commandPalette.placeholder'),
                    isDense: true,
                  ),
                  onChanged: _handleQueryChanged,
                  onSubmitted: (_) => _activateSelected(),
                ),
              ),
              if (entries.isEmpty)
                Expanded(
                  child: Center(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        l10n.tr('commandPalette.empty'),
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                )
              else
                Flexible(
                  child: SingleChildScrollView(
                    controller: _scrollController,
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Semantics(
                      container: true,
                      explicitChildNodes: true,
                      role: SemanticsRole.list,
                      label: l10n.tr('shell.commandPaletteShort'),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          for (final row in view.rows)
                            _buildRow(context, row, selected),
                        ],
                      ),
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        l10n.tr('commandPalette.hint'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    const SizedBox(width: OmniSpace.sm),
                    TextButton(
                      onPressed: _close,
                      child: Text(l10n.tr('common.close')),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRow(BuildContext context, _PaletteRow row, int selected) {
    final theme = Theme.of(context);
    if (row.isDivider) {
      return const Padding(
        padding: EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Divider(height: 1),
      );
    }
    if (row.title != null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 4),
        child: Semantics(
          header: true,
          child: Text(
            row.title!,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.4,
            ),
          ),
        ),
      );
    }
    final entry = row.entry!;
    final index = _visibleEntries.indexWhere((item) => item.key == entry.key);
    final isSelected = index >= 0 && index == selected;
    final action = entry.action;
    final scheme = theme.colorScheme;
    final foreground = isSelected
        ? scheme.onPrimaryContainer
        : scheme.onSurface;
    final secondaryForeground = isSelected
        ? scheme.onPrimaryContainer
        : scheme.onSurfaceVariant;
    return Padding(
      key: _rowKey(entry.key),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      child: OmniSemantics(
        key: ValueKey<String>('command-palette-${entry.key}'),
        label: action.title,
        hint: action.subtitle.isEmpty ? null : action.subtitle,
        button: true,
        selected: isSelected,
        role: SemanticsRole.listItem,
        excludeSemantics: true,
        onTap: () => _run(entry),
        child: Material(
          color: isSelected ? scheme.primaryContainer : Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
            side: BorderSide(
              color: isSelected ? scheme.primary : Colors.transparent,
              width: 1.2,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            excludeFromSemantics: true,
            onTap: () => _run(entry),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Row(
                  children: <Widget>[
                    Icon(
                      action.icon,
                      size: 20,
                      color: isSelected
                          ? scheme.onPrimaryContainer
                          : scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: OmniSpace.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(
                            action.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(
                              color: foreground,
                            ),
                          ),
                          if (action.subtitle.isNotEmpty) ...<Widget>[
                            const SizedBox(height: 2),
                            Text(
                              action.subtitle,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: secondaryForeground,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (isSelected) ...<Widget>[
                      const SizedBox(width: OmniSpace.sm),
                      Icon(
                        Icons.keyboard_return,
                        size: 16,
                        color: scheme.onPrimaryContainer,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
