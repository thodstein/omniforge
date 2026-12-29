import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/l10n/app_localizations.dart';
import '../tools/tool_catalog.dart';
import 'shell_tab_provider.dart';

/// Открывает командную палитру (Ctrl+K): переход к вкладкам и инструментам.
Future<void> showCommandPalette(BuildContext context, WidgetRef ref) {
  return showDialog<void>(
    context: context,
    builder: (dialogContext) => _CommandPaletteDialog(
      shellContext: context,
      tabController: ref.read(selectedTabProvider.notifier),
    ),
  );
}

class _PaletteEntry {
  const _PaletteEntry({
    required this.id,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.keywords,
    required this.onSelected,
  });

  final String id;
  final IconData icon;
  final String title;
  final String subtitle;
  final String keywords;
  final VoidCallback onSelected;
}

class _CommandPaletteDialog extends StatefulWidget {
  const _CommandPaletteDialog({
    required this.shellContext,
    required this.tabController,
  });

  final BuildContext shellContext;
  final SelectedTabController tabController;

  @override
  State<_CommandPaletteDialog> createState() => _CommandPaletteDialogState();
}

class _CommandPaletteDialogState extends State<_CommandPaletteDialog> {
  final TextEditingController _queryController = TextEditingController();
  String _query = '';
  int _selected = 0;

  @override
  void dispose() {
    _queryController.dispose();
    super.dispose();
  }

  List<_PaletteEntry> _buildEntries(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final shellContext = widget.shellContext;
    void openTab(int index) {
      Navigator.of(shellContext).popUntil((route) => route.isFirst);
      widget.tabController.select(index);
    }

    final entries = <_PaletteEntry>[
      _PaletteEntry(
        id: 'tab-home',
        icon: Icons.dashboard_outlined,
        title: l10n.tr('nav.home'),
        subtitle: l10n.tr('commandPalette.nav.home'),
        keywords: 'главная рабочая область импорт файлы home dashboard import',
        onSelected: () => openTab(0),
      ),
      _PaletteEntry(
        id: 'tab-tools',
        icon: Icons.handyman_outlined,
        title: l10n.tr('tools.title'),
        subtitle: l10n.tr('commandPalette.nav.tools'),
        keywords: 'инструменты tools каталог',
        onSelected: () => openTab(1),
      ),
      _PaletteEntry(
        id: 'tab-jobs',
        icon: Icons.history_outlined,
        title: l10n.tr('nav.jobs'),
        subtitle: l10n.tr('commandPalette.nav.jobs'),
        keywords: 'задачи очередь история jobs queue history',
        onSelected: () => openTab(2),
      ),
      _PaletteEntry(
        id: 'tab-settings',
        icon: Icons.settings_outlined,
        title: l10n.tr('nav.settings'),
        subtitle: l10n.tr('commandPalette.nav.settings'),
        keywords: 'настройки settings движки api обновления',
        onSelected: () => openTab(3),
      ),
    ];
    for (final tool in ToolCatalog.entries) {
      final title = l10n.tr(tool.titleKey);
      final subtitle = l10n.tr(tool.descriptionKey);
      entries.add(
        _PaletteEntry(
          id: 'tool-${tool.id}',
          icon: tool.icon,
          title: title,
          subtitle: subtitle,
          keywords: <String>[
            title,
            subtitle,
            ...tool.keywords,
          ].join(' ').toLowerCase(),
          onSelected: () {
            Navigator.of(shellContext)
                .push(MaterialPageRoute<void>(builder: tool.builder));
          },
        ),
      );
    }
    return entries;
  }

  List<_PaletteEntry> _filtered(List<_PaletteEntry> entries) {
    final query = _query.trim().toLowerCase();
    if (query.isEmpty) return entries;
    final tokens = query
        .split(RegExp(r'\s+'))
        .where((token) => token.isNotEmpty)
        .toList(growable: false);
    final scored = <({_PaletteEntry entry, int score})>[];
    for (final entry in entries) {
      final haystack = '${entry.title} ${entry.keywords}'.toLowerCase();
      var score = 0;
      var matchedAll = true;
      for (final token in tokens) {
        if (entry.title.toLowerCase().startsWith(token)) {
          score += 6;
        } else if (entry.title.toLowerCase().contains(token)) {
          score += 4;
        } else if (entry.keywords.contains(token)) {
          score += 1;
        } else {
          matchedAll = false;
          break;
        }
      }
      if (matchedAll && haystack.isNotEmpty) {
        scored.add((entry: entry, score: score));
      }
    }
    scored.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      return entries.indexOf(a.entry).compareTo(entries.indexOf(b.entry));
    });
    return <_PaletteEntry>[for (final item in scored) item.entry];
  }

  void _run(_PaletteEntry entry) {
    Navigator.of(context).pop();
    entry.onSelected();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final entries = _filtered(_buildEntries(context));
    final selected = entries.isEmpty
        ? -1
        : _selected.clamp(0, entries.length - 1);
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).pop(),
      },
      child: Dialog(
        key: const ValueKey<String>('command-palette-dialog'),
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 48),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620, maxHeight: 560),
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
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                  onChanged: (value) => setState(() {
                    _query = value;
                    _selected = 0;
                  }),
                  onSubmitted: (_) {
                    if (selected >= 0) _run(entries[selected]);
                  },
                ),
              ),
              if (entries.isEmpty)
                Expanded(
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        l10n.tr('commandPalette.empty'),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                )
              else
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: entries.length,
                    itemBuilder: (context, index) {
                      final entry = entries[index];
                      final isSelected = index == selected;
                      return ListTile(
                        key: ValueKey<String>('command-palette-${entry.id}'),
                        selected: isSelected,
                        leading: Icon(entry.icon),
                        title: Text(entry.title),
                        subtitle: Text(
                          entry.subtitle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onTap: () => _run(entry),
                      );
                    },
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
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(),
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
}
