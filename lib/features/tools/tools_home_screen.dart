import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/content/donor_content.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/logging/app_logger.dart';
import '../../core/providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/omni_components.dart';
import '../shell/command_palette.dart';
import 'format_catalog_sheet.dart';
import 'tool_catalog.dart';
import 'tool_readiness.dart';
import 'tool_search.dart';

/// Хаб локальных инструментов OmniForge: поиск, категории, подборки,
/// избранное, недавние и карточки всех модулей.
class ToolsHomeScreen extends ConsumerStatefulWidget {
  const ToolsHomeScreen({super.key, this.initialCollectionId});

  /// Подборка, выбранная при переходе с рабочей области.
  final String? initialCollectionId;

  @override
  ConsumerState<ToolsHomeScreen> createState() => _ToolsHomeScreenState();
}

class _ToolsHomeScreenState extends ConsumerState<ToolsHomeScreen> {
  static const String _favoritesKey = 'ui.favoriteTools';
  static const String _recentKey = 'ui.recentTools';
  static const int _maxRecent = 4;

  /// Максимальная ширина сетки хаба на больших мониторах.
  static const double _hubMaxWidth = 1520;
  static const double _horizontalPadding = 20;
  static const double _cardSpacing = OmniSpace.md;

  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  ToolCategory? _category;
  String? _collectionId;
  Set<String> _favorites = <String>{};
  List<String> _recent = <String>[];

  @override
  void initState() {
    super.initState();
    _collectionId = _validCollectionId(widget.initialCollectionId);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadPreferences();
    });
  }

  @override
  void didUpdateWidget(covariant ToolsHomeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialCollectionId != widget.initialCollectionId) {
      _collectionId = _validCollectionId(widget.initialCollectionId);
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  String? _validCollectionId(String? id) {
    if (id == null) return null;
    for (final collection in kToolCollections) {
      if (collection.id == id) return id;
    }
    return null;
  }

  ToolCollection? _activeCollection() {
    final id = _collectionId;
    if (id == null) return null;
    for (final collection in kToolCollections) {
      if (collection.id == id) return collection;
    }
    return null;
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

  void _selectCollection(String? id) {
    setState(() {
      _collectionId = _collectionId == id ? null : id;
    });
  }

  void _clearQuery() {
    _searchController.clear();
    setState(() => _query = '');
  }

  void _resetFilters() {
    _searchController.clear();
    setState(() {
      _query = '';
      _category = null;
      _collectionId = null;
    });
  }

  List<ToolEntry> _filtered(ToolCollection? collection) {
    final allowedIds = collection == null
        ? null
        : ToolCatalog.entriesForCollection(collection)
              .map((tool) => tool.id)
              .toSet();
    return filterToolEntries(
      entries: ToolCatalog.entries,
      query: _query,
      category: _category,
      allowedIds: allowedIds,
      titleOf: (tool) => context.tr(tool.titleKey),
      descriptionOf: (tool) => context.tr(tool.descriptionKey),
    );
  }

  int _columnCount(double contentWidth) {
    if (contentWidth >= 1200) return 4;
    if (contentWidth >= 900) return 3;
    if (contentWidth >= 620) return 2;
    return 1;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context;
    final locale = Localizations.maybeLocaleOf(context);
    final lang = donorLanguage(locale?.languageCode ?? 'ru');
    final activeCollection = _activeCollection();
    final filtered = _filtered(activeCollection);
    final hasFilters =
        _query.trim().isNotEmpty || _category != null || _collectionId != null;
    final favoriteTools = <ToolEntry>[
      for (final id in _favorites)
        if (ToolCatalog.byId(id) != null) ToolCatalog.byId(id)!,
    ];
    final recentTools = <ToolEntry>[
      for (final id in _recent)
        if (!_favorites.contains(id) && ToolCatalog.byId(id) != null)
          ToolCatalog.byId(id)!,
    ];
    final healths = ref.watch(engineHealthProvider).asData?.value;
    final readinessByTool = healths == null
        ? const <String, ToolReadiness>{}
        : ToolReadinessResolver(
            healths: healths,
            isAndroid: Platform.isAndroid,
          ).readinessForAll(ToolCatalog.entries);

    return LayoutBuilder(
      builder: (context, constraints) {
        final screenWidth = constraints.maxWidth;
        final contentWidth = math.min(screenWidth, _hubMaxWidth);
        final usableWidth = math.max(
          0.0,
          contentWidth - _horizontalPadding * 2,
        );
        final columns = _columnCount(contentWidth);
        final tileWidth =
            (usableWidth - _cardSpacing * (columns - 1)) / columns;
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(
            _horizontalPadding,
            20,
            _horizontalPadding,
            32,
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: _hubMaxWidth),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  WorkspaceHeader(
                    title: l10n.tr('tools.title'),
                    subtitle: l10n.tr('tools.subtitle'),
                    actions: <Widget>[
                      OutlinedButton.icon(
                        key: const ValueKey<String>('tools-open-formats'),
                        onPressed: () => showFormatCatalogSheet(context),
                        icon: const Icon(Icons.menu_book_outlined),
                        label: Text(l10n.tr('dashboard.formats.title')),
                      ),
                      IconButton.outlined(
                        key: const ValueKey<String>('tools-open-palette'),
                        tooltip: l10n.tr('shell.commandPalette'),
                        onPressed: () => showCommandPalette(context, ref),
                        icon: const Icon(Icons.search),
                      ),
                    ],
                  ),
                  const SizedBox(height: OmniSpace.lg),
                  TextField(
                    key: const ValueKey<String>('tools-search-field'),
                    controller: _searchController,
                    decoration: InputDecoration(
                      labelText: l10n.tr('tools.searchHint'),
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: _query.isEmpty
                          ? null
                          : IconButton(
                              key: const ValueKey<String>('tools-search-clear'),
                              tooltip: l10n.tr('common.clear'),
                              onPressed: _clearQuery,
                              icon: const Icon(Icons.close),
                            ),
                      isDense: true,
                    ),
                    onChanged: (value) => setState(() => _query = value),
                  ),
                  const SizedBox(height: OmniSpace.md),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: <Widget>[
                        Padding(
                          padding: const EdgeInsets.only(right: OmniSpace.sm),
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
                            padding: const EdgeInsets.only(right: OmniSpace.sm),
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
                  if (hasFilters) ...<Widget>[
                    const SizedBox(height: OmniSpace.md),
                    _ActiveFiltersBar(
                      query: _query,
                      category: _category,
                      collection: activeCollection,
                      lang: lang,
                      onClearQuery: _clearQuery,
                      onClearCategory: () => setState(() => _category = null),
                      onClearCollection: () =>
                          setState(() => _collectionId = null),
                      onResetAll: _resetFilters,
                    ),
                  ] else ...<Widget>[
                    const SizedBox(height: OmniSpace.lg),
                    Text(
                      l10n.tr('dashboard.collections.title'),
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: OmniSpace.sm),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          for (final collection in kToolCollections)
                            Padding(
                              padding: const EdgeInsets.only(
                                right: OmniSpace.md,
                              ),
                              child: _CollectionFilterCard(
                                collection: collection,
                                lang: lang,
                                selected: _collectionId == collection.id,
                                onTap: () => _selectCollection(collection.id),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                  if (!hasFilters && favoriteTools.isNotEmpty) ...<Widget>[
                    const SizedBox(height: OmniSpace.lg),
                    Text(
                      l10n.tr('tools.favorites.title'),
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: OmniSpace.sm),
                    Wrap(
                      spacing: OmniSpace.sm,
                      runSpacing: OmniSpace.sm,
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
                  if (!hasFilters && recentTools.isNotEmpty) ...<Widget>[
                    const SizedBox(height: OmniSpace.lg),
                    Text(
                      l10n.tr('tools.recent.title'),
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: OmniSpace.sm),
                    Wrap(
                      spacing: OmniSpace.sm,
                      runSpacing: OmniSpace.sm,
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
                  const SizedBox(height: OmniSpace.lg),
                  Text(
                    hasFilters
                        ? l10n.tr('tools.foundTools.title')
                        : l10n.tr('tools.all.title'),
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(height: OmniSpace.md),
                  if (filtered.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 32),
                      child: Center(
                        child: EmptyHint(
                          icon: Icons.search_off,
                          title: l10n.tr('tools.noResults'),
                          message: l10n.tr('tools.noResultsHint'),
                          action: hasFilters
                              ? OutlinedButton.icon(
                                  key: const ValueKey<String>(
                                    'tools-reset-filters',
                                  ),
                                  onPressed: _resetFilters,
                                  icon: const Icon(Icons.restart_alt),
                                  label: Text(l10n.tr('tools.resetFilters')),
                                )
                              : null,
                        ),
                      ),
                    )
                  else
                    Wrap(
                      spacing: _cardSpacing,
                      runSpacing: _cardSpacing,
                      children: <Widget>[
                        for (final tool in filtered)
                          SizedBox(
                            width: tileWidth > 0 ? tileWidth : usableWidth,
                            child: _ToolCard(
                              tool: tool,
                              favorite: _favorites.contains(tool.id),
                              readiness: readinessByTool[tool.id],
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

class _ActiveFiltersBar extends StatelessWidget {
  const _ActiveFiltersBar({
    required this.query,
    required this.category,
    required this.collection,
    required this.lang,
    required this.onClearQuery,
    required this.onClearCategory,
    required this.onClearCollection,
    required this.onResetAll,
  });

  final String query;
  final ToolCategory? category;
  final ToolCollection? collection;
  final String lang;
  final VoidCallback onClearQuery;
  final VoidCallback onClearCategory;
  final VoidCallback onClearCollection;
  final VoidCallback onResetAll;

  @override
  Widget build(BuildContext context) {
    final l10n = context;
    final trimmedQuery = query.trim();
    final activeCollection = collection;
    return Wrap(
      key: const ValueKey<String>('tools-active-filters'),
      spacing: OmniSpace.sm,
      runSpacing: OmniSpace.sm,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        if (trimmedQuery.isNotEmpty)
          InputChip(
            key: const ValueKey<String>('tools-filter-query'),
            materialTapTargetSize: MaterialTapTargetSize.padded,
            label: Text(
              l10n.tr(
                'tools.filter.query',
                params: <String, String>{'query': trimmedQuery},
              ),
            ),
            deleteButtonTooltipMessage: l10n.tr('common.clear'),
            onDeleted: onClearQuery,
          ),
        if (category != null)
          InputChip(
            key: const ValueKey<String>('tools-filter-category'),
            materialTapTargetSize: MaterialTapTargetSize.padded,
            label: Text(l10n.tr(category!.titleKey)),
            deleteButtonTooltipMessage: l10n.tr('common.clear'),
            onDeleted: onClearCategory,
          ),
        if (activeCollection != null)
          InputChip(
            key: const ValueKey<String>('tools-filter-collection'),
            materialTapTargetSize: MaterialTapTargetSize.padded,
            label: Text(activeCollection.title(lang)),
            deleteButtonTooltipMessage: l10n.tr('common.clear'),
            onDeleted: onClearCollection,
          ),
        if (activeCollection != null)
          OutlinedButton.icon(
            key: const ValueKey<String>('tools-collection-reset'),
            onPressed: onClearCollection,
            icon: const Icon(Icons.filter_alt_off_outlined, size: 18),
            label: Text(l10n.tr('tools.collection.reset')),
          ),
        TextButton.icon(
          key: const ValueKey<String>('tools-clear-filters'),
          onPressed: onResetAll,
          icon: const Icon(Icons.restart_alt, size: 18),
          label: Text(l10n.tr('tools.resetFilters')),
        ),
      ],
    );
  }
}

class _CollectionFilterCard extends StatelessWidget {
  const _CollectionFilterCard({
    required this.collection,
    required this.lang,
    required this.selected,
    required this.onTap,
  });

  final ToolCollection collection;
  final String lang;
  final bool selected;
  final VoidCallback onTap;

  IconData get _icon {
    switch (collection.id) {
      case 'pdf-suite':
        return Icons.picture_as_pdf_outlined;
      case 'scan-ocr':
        return Icons.document_scanner_outlined;
      case 'media-images':
        return Icons.photo_library_outlined;
      case 'convert-archive':
        return Icons.folder_zip_outlined;
      case 'utilities':
        return Icons.build_circle_outlined;
      default:
        return Icons.collections_bookmark_outlined;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context;
    final count = ToolCatalog.entriesForCollection(collection).length;
    final foreground = selected ? scheme.onPrimaryContainer : scheme.onSurface;
    return SizedBox(
      width: 280,
      child: HoverSurface(
        key: ValueKey<String>('tools-collection-${collection.id}'),
        onTap: onTap,
        selected: selected,
        minHeight: 0,
        padding: const EdgeInsets.all(OmniSpace.md),
        borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
        backgroundColor: selected
            ? scheme.primaryContainer
            : scheme.surfaceContainerLow,
        borderColor: selected ? scheme.primary : scheme.outline,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(_icon, size: 18, color: foreground),
                const SizedBox(width: OmniSpace.sm),
                Expanded(
                  child: Text(
                    collection.title(lang),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: foreground,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: OmniSpace.xs),
            Text(
              collection.description(lang),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: selected
                    ? scheme.onPrimaryContainer
                    : scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: OmniSpace.sm),
            StatusPill(
              label: l10n.tr(
                'tools.collection.count',
                params: <String, String>{'count': '$count'},
              ),
              tone: selected ? PillTone.primary : PillTone.neutral,
            ),
          ],
        ),
      ),
    );
  }
}

class _ToolCard extends StatelessWidget {
  const _ToolCard({
    required this.tool,
    required this.favorite,
    required this.readiness,
    required this.onTap,
    required this.onFavorite,
  });

  final ToolEntry tool;
  final bool favorite;
  final ToolReadiness? readiness;
  final VoidCallback onTap;
  final VoidCallback onFavorite;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context;
    final androidOnly = tool.id == 'scanner' && !Platform.isAndroid;
    final showReadiness = readiness != null && !androidOnly;
    return HoverSurface(
      key: ValueKey<String>('tool-card-${tool.id}'),
      onTap: onTap,
      padding: const EdgeInsets.fromLTRB(
        OmniSpace.md,
        OmniSpace.sm,
        OmniSpace.xs,
        OmniSpace.md,
      ),
      borderRadius: BorderRadius.circular(OmniSpace.radiusLg),
      backgroundColor: scheme.surfaceContainerLow,
      borderColor: scheme.outline,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: IconTile(icon: tool.icon, size: 34),
              ),
              const SizedBox(width: OmniSpace.sm),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    l10n.tr(tool.titleKey),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall,
                  ),
                ),
              ),
              IconButton(
                key: ValueKey<String>('tool-favorite-${tool.id}'),
                tooltip: l10n.tr(
                  favorite ? 'tools.favorite.remove' : 'tools.favorite.add',
                ),
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                onPressed: onFavorite,
                icon: Icon(
                  favorite ? Icons.star : Icons.star_border,
                  color: favorite ? scheme.tertiary : scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(right: OmniSpace.sm),
            child: Text(
              l10n.tr(tool.descriptionKey),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          if (androidOnly || showReadiness) ...<Widget>[
            const SizedBox(height: OmniSpace.sm),
            Wrap(
              spacing: OmniSpace.xs,
              runSpacing: OmniSpace.xs,
              children: <Widget>[
                if (androidOnly)
                  StatusPill(
                    label: l10n.tr('tools.androidOnly'),
                    icon: Icons.android_outlined,
                    tone: PillTone.signal,
                  ),
                if (showReadiness)
                  _ReadinessPill(tool: tool, readiness: readiness!),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _ReadinessPill extends StatelessWidget {
  const _ReadinessPill({required this.tool, required this.readiness});

  final ToolEntry tool;
  final ToolReadiness readiness;

  @override
  Widget build(BuildContext context) {
    final l10n = context;
    final ready = readiness == ToolReadiness.ready;
    return StatusPill(
      key: ValueKey<String>('tool-readiness-${tool.id}'),
      label: l10n.tr(
        ready ? 'tools.readiness.ready' : 'tools.readiness.missing',
      ),
      icon: ready ? Icons.check_circle_outline : Icons.extension_outlined,
      tone: ready ? PillTone.confirmed : PillTone.warning,
    );
  }
}
