import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/content/donor_content.dart';
import '../../core/content/format_catalog.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/omni_components.dart';

/// Открывает справочник форматов в модальном листе.
Future<void> showFormatCatalogSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheetContext) => const FormatCatalogSheet(),
  );
}

/// Справочник семейств форматов с поиском и фильтром по семейству.
class FormatCatalogSheet extends StatefulWidget {
  const FormatCatalogSheet({super.key});

  @override
  State<FormatCatalogSheet> createState() => _FormatCatalogSheetState();
}

class _FormatCatalogSheetState extends State<FormatCatalogSheet> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  String? _familyId;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<FormatFamily> _filtered() {
    final tokens = _query
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((token) => token.isNotEmpty)
        .toList(growable: false);
    return kFormatFamilies
        .where((family) {
          if (_familyId != null && family.id != _familyId) return false;
          if (tokens.isEmpty) return true;
          final haystack = <String>[
            family.title('ru'),
            family.title('en'),
            family.description('ru'),
            family.description('en'),
            family.source,
            ...family.inputs,
            ...family.outputs,
          ].join(' ').toLowerCase();
          return tokens.every(haystack.contains);
        })
        .toList(growable: false);
  }

  void _resetFilters() {
    _searchController.clear();
    setState(() {
      _query = '';
      _familyId = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context;
    final screen = MediaQuery.sizeOf(context);
    final locale = Localizations.maybeLocaleOf(context);
    final lang = donorLanguage(locale?.languageCode ?? 'ru');
    final families = _filtered();
    final hasFilters = _query.trim().isNotEmpty || _familyId != null;
    return SafeArea(
      top: false,
      child: Align(
        alignment: Alignment.topCenter,
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 860),
          child: SizedBox(
            height: math.min(screen.height * 0.84, 780),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                OmniSpace.lg,
                0,
                OmniSpace.lg,
                OmniSpace.md,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              l10n.tr('dashboard.formats.title'),
                              style: theme.textTheme.titleLarge,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              l10n.tr(
                                'dashboard.formats.summary',
                                params: <String, String>{
                                  'families': '${kFormatFamilies.length}',
                                  'extensions':
                                      '${allCatalogFormatExtensions().length}',
                                },
                              ),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        key: const ValueKey<String>('format-catalog-close'),
                        tooltip: l10n.tr('common.close'),
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  const SizedBox(height: OmniSpace.sm),
                  TextField(
                    key: const ValueKey<String>('format-catalog-search'),
                    controller: _searchController,
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search),
                      labelText: l10n.tr('dashboard.formats.search'),
                      isDense: true,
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
                    ),
                    onChanged: (value) => setState(() => _query = value),
                  ),
                  const SizedBox(height: OmniSpace.sm),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: <Widget>[
                        Padding(
                          padding: const EdgeInsets.only(right: OmniSpace.sm),
                          child: ChoiceChip(
                            key: const ValueKey<String>('format-catalog-all'),
                            materialTapTargetSize: MaterialTapTargetSize.padded,
                            label: Text(l10n.tr('tools.category.all')),
                            selected: _familyId == null,
                            onSelected: (_) => setState(() => _familyId = null),
                          ),
                        ),
                        for (final family in kFormatFamilies)
                          Padding(
                            padding: const EdgeInsets.only(right: OmniSpace.sm),
                            child: ChoiceChip(
                              key: ValueKey<String>(
                                'format-catalog-family-${family.id}',
                              ),
                              materialTapTargetSize:
                                  MaterialTapTargetSize.padded,
                              label: Text(family.title(lang)),
                              selected: _familyId == family.id,
                              onSelected: (_) =>
                                  setState(() => _familyId = family.id),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: OmniSpace.sm),
                  Expanded(
                    child: families.isEmpty
                        ? EmptyHint(
                            icon: Icons.search_off,
                            title: l10n.tr('dashboard.formats.empty'),
                            message: l10n.tr('dashboard.formats.emptyHint'),
                            action: hasFilters
                                ? OutlinedButton.icon(
                                    key: const ValueKey<String>(
                                      'format-catalog-reset',
                                    ),
                                    onPressed: _resetFilters,
                                    icon: const Icon(Icons.restart_alt),
                                    label: Text(
                                      l10n.tr('dashboard.formats.reset'),
                                    ),
                                  )
                                : null,
                          )
                        : ListView.separated(
                            padding: const EdgeInsets.only(
                              bottom: OmniSpace.sm,
                            ),
                            itemCount: families.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: OmniSpace.md),
                            itemBuilder: (context, index) {
                              final family = families[index];
                              return SurfacePanel(
                                key: ValueKey<String>(
                                  'format-family-${family.id}',
                                ),
                                tone: SurfaceTone.subtle,
                                padding: const EdgeInsets.all(OmniSpace.md),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    Text(
                                      family.title(lang),
                                      style: theme.textTheme.titleMedium,
                                    ),
                                    const SizedBox(height: OmniSpace.xs),
                                    Text(
                                      family.description(lang),
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
                                            color: theme
                                                .colorScheme
                                                .onSurfaceVariant,
                                          ),
                                    ),
                                    const SizedBox(height: OmniSpace.sm),
                                    _ExtensionGroup(
                                      label: l10n.tr(
                                        'dashboard.formats.inputs',
                                      ),
                                      extensions: family.inputs,
                                    ),
                                    const SizedBox(height: OmniSpace.sm),
                                    _ExtensionGroup(
                                      label: l10n.tr(
                                        'dashboard.formats.outputs',
                                      ),
                                      extensions: family.outputs,
                                    ),
                                    const SizedBox(height: OmniSpace.sm),
                                    Text(
                                      l10n.tr(
                                        'common.source',
                                        params: <String, String>{
                                          'source': family.source,
                                        },
                                      ),
                                      style: theme.textTheme.labelSmall
                                          ?.copyWith(
                                            color: theme
                                                .colorScheme
                                                .onSurfaceVariant,
                                          ),
                                    ),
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
        ),
      ),
    );
  }
}

class _ExtensionGroup extends StatelessWidget {
  const _ExtensionGroup({required this.label, required this.extensions});

  final String label;
  final List<String> extensions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: OmniSpace.xs),
        Wrap(
          spacing: OmniSpace.xs,
          runSpacing: OmniSpace.xs,
          children: <Widget>[
            for (final extension in extensions)
              StatusPill(label: '.$extension'),
          ],
        ),
      ],
    );
  }
}
