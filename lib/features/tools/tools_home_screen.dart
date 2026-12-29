import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/logging/app_logger.dart';
import '../../core/providers.dart';
import '../shell/command_palette.dart';
import 'tool_catalog.dart';

/// Хаб локальных инструментов OmniForge: поиск, категории, избранное,
/// недавние и карточки всех модулей.
class ToolsHomeScreen extends ConsumerStatefulWidget {
  const ToolsHomeScreen({super.key});

  @override
  ConsumerState<ToolsHomeScreen> createState() => _ToolsHomeScreenState();
}

class _ToolsHomeScreenState extends ConsumerState<ToolsHomeScreen> {
  static const String _favoritesKey = 'ui.favoriteTools';
  static const String _recentKey = 'ui.recentTools';
  static const int _maxRecent = 4;

  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  ToolCategory? _category;
  Set<String> _favorites = <String>{};
  List<String> _recent = <String>[];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadPreferences();
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<String> _decodeIds(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const <String>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const <String>[];
      return decoded
          .whereType<String>()
          .map((value) => value.trim())
          .where((value) => value.isNotEmpty)
          .toList(growable: false);
    } on FormatException {
      return const <String>[];
    }
  }

  Future<void> _loadPreferences() async {
    try {
      final database = await ref.read(databaseProvider.future);
      final favoritesRaw = await database.getSetting(_favoritesKey);
      final recentRaw = await database.getSetting(_recentKey);
      if (!mounted) return;
      setState(() {
        _favorites = _decodeIds(favoritesRaw).toSet();
        _recent = _decodeIds(recentRaw).take(_maxRecent).toList();
      });
    } on Object catch (error) {
      AppLogger.debug('tools', 'Не удалось загрузить настройки хаба: $error');
    }
  }

  Future<void> _persistIds(String key, Iterable<String> ids) async {
    try {
      final database = await ref.read(databaseProvider.future);
      await database.setSetting(key, jsonEncode(ids.toList(growable: false)));
    } on Object catch (error) {
      AppLogger.debug('tools', 'Не удалось сохранить настройки хаба: $error');
    }
  }

  Future<void> _toggleFavorite(ToolEntry tool) async {
    final next = Set<String>.of(_favorites);
    if (next.contains(tool.id)) {
      next.remove(tool.id);
    } else {
      next.add(tool.id);
    }
    setState(() => _favorites = next);
    await _persistIds(_favoritesKey, next);
  }

  Future<void> _openTool(ToolEntry tool) async {
    final recent = <String>[
      tool.id,
      ..._recent.where((id) => id != tool.id),
    ].take(_maxRecent).toList(growable: false);
    setState(() => _recent = recent);
    unawaited(_persistIds(_recentKey, recent));
    await Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: tool.builder));
  }

  List<ToolEntry> _filtered() {
    final query = _query.trim().toLowerCase();
    return ToolCatalog.entries
        .where((tool) {
          if (_category != null && tool.category != _category) return false;
          if (query.isEmpty) return true;
          final title = context.tr(tool.titleKey).toLowerCase();
          final description = context.tr(tool.descriptionKey).toLowerCase();
          final haystack = <String>[
            title,
            description,
            ...tool.keywords,
          ].join(' ').toLowerCase();
          final tokens = query.split(RegExp(r'\s+')).where((t) => t.isNotEmpty);
          return tokens.every(haystack.contains);
        })
        .toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context;
    final filtered = _filtered();
    final showQuickSections = _query.trim().isEmpty && _category == null;
    final favoriteTools = <ToolEntry>[
      for (final id in _favorites)
        if (ToolCatalog.byId(id) != null) ToolCatalog.byId(id)!,
    ];
    final recentTools = <ToolEntry>[
      for (final id in _recent)
        if (!_favorites.contains(id) && ToolCatalog.byId(id) != null)
          ToolCatalog.byId(id)!,
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final usableWidth = math.min(width, 1280.0) - 40;
        final columns = usableWidth >= 1080
            ? 3
            : usableWidth >= 680
            ? 2
            : 1;
        const spacing = 12.0;
        final tileWidth = (usableWidth - spacing * (columns - 1)) / columns;
        return SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1280),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              l10n.tr('tools.title'),
                              style: theme.textTheme.headlineSmall,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              l10n.tr('tools.subtitle'),
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        key: const ValueKey<String>('tools-open-palette'),
                        tooltip: l10n.tr('shell.commandPalette'),
                        onPressed: () => showCommandPalette(context, ref),
                        icon: const Icon(Icons.search),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    key: const ValueKey<String>('tools-search-field'),
                    controller: _searchController,
                    decoration: InputDecoration(
                      labelText: l10n.tr('tools.searchHint'),
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: _query.isEmpty
                          ? null
                          : IconButton(
                              tooltip: l10n.tr('common.clear'),
                              onPressed: () {
                                _searchController.clear();
                                setState(() => _query = '');
                              },
                              icon: const Icon(Icons.close),
                            ),
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                    onChanged: (value) => setState(() => _query = value),
                  ),
                  const SizedBox(height: 12),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: <Widget>[
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: ChoiceChip(
                            key: const ValueKey<String>('tools-category-all'),
                            materialTapTargetSize: MaterialTapTargetSize.padded,
                            label: Text(l10n.tr('tools.category.all')),
                            selected: _category == null,
                            onSelected: (_) => setState(() => _category = null),
                          ),
                        ),
                        for (final category in ToolCategory.values)
                          Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: ChoiceChip(
                              key: ValueKey<String>(
                                'tools-category-${category.name}',
                              ),
                              materialTapTargetSize:
                                  MaterialTapTargetSize.padded,
                              label: Text(l10n.tr(category.titleKey)),
                              selected: _category == category,
                              onSelected: (_) =>
                                  setState(() => _category = category),
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (showQuickSections &&
                      favoriteTools.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 16),
                    Text(
                      l10n.tr('tools.favorites.title'),
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: <Widget>[
                        for (final tool in favoriteTools)
                          ActionChip(
                            key: ValueKey<String>(
                              'tools-favorite-chip-${tool.id}',
                            ),
                            materialTapTargetSize: MaterialTapTargetSize.padded,
                            avatar: Icon(tool.icon, size: 18),
                            label: Text(l10n.tr(tool.titleKey)),
                            onPressed: () => _openTool(tool),
                          ),
                      ],
                    ),
                  ],
                  if (showQuickSections && recentTools.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 16),
                    Text(
                      l10n.tr('tools.recent.title'),
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: <Widget>[
                        for (final tool in recentTools)
                          ActionChip(
                            key: ValueKey<String>(
                              'tools-recent-chip-${tool.id}',
                            ),
                            materialTapTargetSize: MaterialTapTargetSize.padded,
                            avatar: Icon(tool.icon, size: 18),
                            label: Text(l10n.tr(tool.titleKey)),
                            onPressed: () => _openTool(tool),
                          ),
                      ],
                    ),
                  ],
                  if (showQuickSections) ...<Widget>[
                    const SizedBox(height: 16),
                    Text(
                      l10n.tr('tools.all.title'),
                      style: theme.textTheme.titleMedium,
                    ),
                  ],
                  const SizedBox(height: 10),
                  if (filtered.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 32),
                      child: Center(
                        child: Column(
                          children: <Widget>[
                            Icon(
                              Icons.search_off,
                              size: 40,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              l10n.tr('tools.noResults'),
                              style: theme.textTheme.titleMedium,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              l10n.tr('tools.noResultsHint'),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      ),
                    )
                  else
                    Wrap(
                      spacing: spacing,
                      runSpacing: spacing,
                      children: <Widget>[
                        for (final tool in filtered)
                          SizedBox(
                            width: tileWidth,
                            child: _ToolCard(
                              tool: tool,
                              favorite: _favorites.contains(tool.id),
                              onTap: () => _openTool(tool),
                              onFavorite: () => _toggleFavorite(tool),
                            ),
                          ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _ToolCard extends StatelessWidget {
  const _ToolCard({
    required this.tool,
    required this.favorite,
    required this.onTap,
    required this.onFavorite,
  });

  final ToolEntry tool;
  final bool favorite;
  final VoidCallback onTap;
  final VoidCallback onFavorite;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context;
    final androidOnlyHint = tool.id == 'scanner' && !Platform.isAndroid
        ? l10n.tr('tools.androidOnly')
        : '';
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: ValueKey<String>('tool-card-${tool.id}'),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 8, 14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.primaryContainer,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(
                  tool.icon,
                  color: theme.colorScheme.onPrimaryContainer,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      l10n.tr(tool.titleKey),
                      style: theme.textTheme.titleMedium,
                    ),
                    if (androidOnlyHint.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 4),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.secondaryContainer,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          androidOnlyHint,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSecondaryContainer,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 4),
                    Text(
                      l10n.tr(tool.descriptionKey),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      l10n.tr('tools.open'),
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  ],
                ),
              ),
              Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  IconButton(
                    key: ValueKey<String>('tool-favorite-${tool.id}'),
                    tooltip: l10n.tr(
                      favorite ? 'tools.favorite.remove' : 'tools.favorite.add',
                    ),
                    onPressed: onFavorite,
                    icon: Icon(
                      favorite ? Icons.star : Icons.star_border,
                      color: favorite
                          ? theme.colorScheme.primary
                          : theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  Icon(
                    Icons.chevron_right,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
