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

  void _resetFilters() {
    _searchController.clear();
    setState(() {
      _query = '';
      _category = null;
      _collectionId = null;
    });
  }

  List<ToolEntry> _filtered(ToolCollection? collection) {
    final query = _query.trim().toLowerCase();
    final allowedIds = collection?.toolIds.toSet();
    return ToolCatalog.entries
        .where((tool) {
          if (allowedIds != null && !allowedIds.contains(tool.id)) return false;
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
    final locale = Localizations.maybeLocaleOf(context);
    final lang = donorLanguage(locale?.languageCode ?? 'ru');
    final activeCollection = _activeCollection();
    final filtered = _filtered(activeCollection);
    final showQuickSections =
        _query.trim().isEmpty && _category == null && _collectionId == null;
    final favoriteTools = <ToolEntry>[
      for (final id in _favorites)
        if (ToolCatalog.byId(id) != null) ToolCatalog.byId(id)!,
    ];
    final recentTools = <ToolEntry>[
      for (final id in _recent)
        if (!_favorites.contains(id) && ToolCatalog.byId(id) != null)
          ToolCatalog.byId(id)!,
    ];
    final hasFilters =
        _query.trim().isNotEmpty || _category != null || _collectionId != null;

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final usableWidth = math.min(width, OmniSpace.contentMaxWidth) - 40;
        final columns = usableWidth >= 1080
            ? 3
            : usableWidth >= 680
            ? 2
            : 1;
        const spacing = OmniSpace.md;
        final tileWidth = (usableWidth - spacing * (columns - 1)) / columns;
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: OmniSpace.contentMaxWidth,
              ),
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
                              tooltip: l10n.tr('common.clear'),
                              onPressed: () {
                                _searchController.clear();
                                setState(() => _query = '');
                              },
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
                  const SizedBox(height: OmniSpace.lg),
                  Text(
                    l10n.tr('dashboard.collections.title'),
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(height: OmniSpace.sm),
                  SizedBox(
                    height: 138,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: kToolCollections.length,
                      separatorBuilder: (_, _) =>
                          const SizedBox(width: OmniSpace.md),
                      itemBuilder: (context, index) {
                        final collection = kToolCollections[index];
                        return _CollectionFilterCard(
                          collection: collection,
                          lang: lang,
                          selected: _collectionId == collection.id,
                          onTap: () => _selectCollection(collection.id),
                        );
                      },
                    ),
                  ),
                  if (activeCollection != null) ...<Widget>[
                    const SizedBox(height: OmniSpace.md),
                    SurfacePanel(
                      tone: SurfaceTone.accent,
                      padding: const EdgeInsets.all(OmniSpace.md),
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final info = Row(
                            children: <Widget>[
                              const IconTile(
                                icon: Icons.filter_alt_outlined,
                                size: 38,
                              ),
                              const SizedBox(width: OmniSpace.md),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    Text(
                                      activeCollection.title(lang),
                                      style: theme.textTheme.titleSmall,
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      activeCollection.description(lang),
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
                                            color: theme
                                                .colorScheme
                                                .onSurfaceVariant,
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          );
                          final reset = OutlinedButton(
                            key: const ValueKey<String>(
                              'tools-collection-reset',
                            ),
                            onPressed: () =>
                                setState(() => _collectionId = null),
                            child: Text(l10n.tr('tools.collection.reset')),
                          );
                          if (constraints.maxWidth >= 560) {
                            return Row(
                              children: <Widget>[
                                Expanded(child: info),
                                const SizedBox(width: OmniSpace.sm),
                                reset,
                              ],
                            );
                          }
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              info,
                              const SizedBox(height: OmniSpace.sm),
                              reset,
                            ],
                          );
                        },
                      ),
                    ),
                  ],
                  if (showQuickSections &&
                      favoriteTools.isNotEmpty) ...<Widget>[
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
                  if (showQuickSections && recentTools.isNotEmpty) ...<Widget>[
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
                  if (showQuickSections) ...<Widget>[
                    const SizedBox(height: OmniSpace.lg),
                    Text(
                      l10n.tr('tools.all.title'),
                      style: theme.textTheme.titleMedium,
                    ),
                  ] else ...<Widget>[
                    const SizedBox(height: OmniSpace.lg),
                    Text(
                      l10n.tr('tools.foundTools.title'),
                      style: theme.textTheme.titleMedium,
                    ),
                  ],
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
                      spacing: spacing,
                      runSpacing: spacing,
                      children: <Widget>[
                        for (final tool in filtered)
                          SizedBox(
                            width: tileWidth > 0 ? tileWidth : usableWidth,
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
    final count = collection.toolIds
        .where((id) => ToolCatalog.byId(id) != null)
        .length;
    final background = selected
        ? scheme.primaryContainer
        : scheme.surfaceContainerLow;
    final foreground = selected ? scheme.onPrimaryContainer : scheme.onSurface;
    return SizedBox(
      width: 264,
      child: Material(
        color: background,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
          side: BorderSide(
            color: selected ? scheme.primary : scheme.outlineVariant,
            width: selected ? 1.6 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey<String>('tools-collection-${collection.id}'),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(OmniSpace.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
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
                Expanded(
                  child: Text(
                    collection.description(lang),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: selected
                          ? scheme.onPrimaryContainer
                          : scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                const SizedBox(height: OmniSpace.xs),
                StatusPill(
                  label: context.tr(
                    'tools.collection.count',
                    params: <String, String>{'count': '$count'},
                  ),
                  tone: selected ? PillTone.primary : PillTone.neutral,
                ),
              ],
            ),
          ),
        ),
      ),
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
    final scheme = theme.colorScheme;
    final l10n = context;
    final androidOnly = tool.id == 'scanner' && !Platform.isAndroid;
    return Material(
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(OmniSpace.radiusLg),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: ValueKey<String>('tool-card-${tool.id}'),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              IconTile(icon: tool.icon, size: 46),
              const SizedBox(width: OmniSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Text(
                              l10n.tr(tool.titleKey),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleMedium,
                            ),
                          ),
                        ),
                        IconButton(
                          key: ValueKey<String>('tool-favorite-${tool.id}'),
                          tooltip: l10n.tr(
                            favorite
                                ? 'tools.favorite.remove'
                                : 'tools.favorite.add',
                          ),
                          onPressed: onFavorite,
                          icon: Icon(
                            favorite ? Icons.star : Icons.star_border,
                            color: favorite
                                ? scheme.tertiary
                                : scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                    if (androidOnly) ...<Widget>[
                      const SizedBox(height: 2),
                      StatusPill(
                        label: l10n.tr('tools.androidOnly'),
                        icon: Icons.android_outlined,
                        tone: PillTone.signal,
                      ),
                    ],
                    const SizedBox(height: OmniSpace.xs),
                    Text(
                      l10n.tr(tool.descriptionKey),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: OmniSpace.sm),
                    Row(
                      children: <Widget>[
                        Text(
                          l10n.tr('tools.open'),
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: scheme.primary,
                          ),
                        ),
                        const SizedBox(width: 4),
                        Icon(
                          Icons.arrow_forward,
                          size: 16,
                          color: scheme.primary,
                        ),
                      ],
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
