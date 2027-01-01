import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/content/donor_content.dart';
import '../../core/content/format_catalog.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/omni_components.dart';

/// Минимальная ширина экрана, при которой справочник форматов открывается
/// боковой диалоговой панелью, а не нижним листом.
const double kFormatCatalogWideBreakpoint = 840;

/// Открывает справочник форматов: на широких экранах — боковая диалоговая
/// панель с изменяемой шириной, на узких — модальный нижний лист.
Future<void> showFormatCatalogSheet(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  if (size.width >= kFormatCatalogWideBreakpoint) {
    return showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (dialogContext) => Dialog(
        key: const ValueKey<String>('format-catalog-dialog'),
        alignment: Alignment.centerRight,
        insetPadding: const EdgeInsets.all(OmniSpace.lg),
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        shadowColor: Colors.transparent,
        elevation: 0,
        child: _ResizableFormatPanel(
          initialWidth: math.min(860, size.width * 0.64),
          minWidth: math.min(520, math.max(320, size.width - 64)),
          child: const FormatCatalogSheet(),
        ),
      ),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheetContext) => SafeArea(
      top: false,
      child: SizedBox(
        height: math.min(size.height * 0.84, 780),
        child: const FormatCatalogSheet(
          padding: EdgeInsets.fromLTRB(
            OmniSpace.lg,
            OmniSpace.xs,
            OmniSpace.lg,
            OmniSpace.md,
          ),
        ),
      ),
    ),
  );
}

/// Боковая панель с изменяемой шириной (перетаскивание за левый край).
class _ResizableFormatPanel extends StatefulWidget {
  const _ResizableFormatPanel({
    required this.initialWidth,
    required this.minWidth,
    required this.child,
  });

  final double initialWidth;
  final double minWidth;
  final Widget child;

  @override
  State<_ResizableFormatPanel> createState() => _ResizableFormatPanelState();
}

class _ResizableFormatPanelState extends State<_ResizableFormatPanel> {
  late double _width;

  @override
  void initState() {
    super.initState();
    _width = widget.initialWidth;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : math.max(widget.initialWidth, widget.minWidth);
        final minWidth = math.min(widget.minWidth, maxWidth);
        final width = _width.clamp(minWidth, maxWidth).toDouble();
        final maxHeight = constraints.maxHeight.isFinite
            ? constraints.maxHeight
            : MediaQuery.sizeOf(context).height - OmniSpace.lg * 2;
        return SizedBox(
          key: const ValueKey<String>('format-catalog-panel'),
          width: width,
          height: maxHeight,
          child: Material(
            color: scheme.surfaceContainerLow,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(OmniSpace.radiusLg),
              side: BorderSide(color: scheme.outline),
            ),
            clipBehavior: Clip.antiAlias,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                MouseRegion(
                  cursor: SystemMouseCursors.resizeColumn,
                  child: GestureDetector(
                    key: const ValueKey<String>('format-catalog-resize-handle'),
                    excludeFromSemantics: true,
                    behavior: HitTestBehavior.opaque,
                    onHorizontalDragUpdate: (details) {
                      final next = (_width - details.delta.dx)
                          .clamp(minWidth, maxWidth)
                          .toDouble();
                      if (next != _width) {
                        setState(() => _width = next);
                      }
                    },
                    child: SizedBox(
                      width: 14,
                      child: Center(
                        child: Container(
                          width: 3,
                          height: 44,
                          decoration: BoxDecoration(
                            color: scheme.outline,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Expanded(child: widget.child),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Справочник семейств форматов с поиском и фильтром по семейству.
class FormatCatalogSheet extends StatefulWidget {
  const FormatCatalogSheet({
    super.key,
    this.padding = const EdgeInsets.fromLTRB(
      OmniSpace.lg,
      OmniSpace.lg,
      OmniSpace.lg,
      OmniSpace.md,
    ),
  });

  /// Внутренние отступы содержимого (у нижнего листа верхний меньше из-за
  /// системного «язычка» перетаскивания).
  final EdgeInsetsGeometry padding;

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

  String _normalize(String value) => value.toLowerCase().replaceAll('ё', 'е');

  List<FormatFamily> _filtered() {
    final tokens = _normalize(_query)
        .trim()
        .split(RegExp(r'\s+'))
        .where((token) => token.isNotEmpty)
        .toList(growable: false);
    return kFormatFamilies
        .where((family) {
          if (_familyId != null && family.id != _familyId) return false;
          if (tokens.isEmpty) return true;
          final haystack = _normalize(
            <String>[
              family.title('ru'),
              family.title('en'),
              family.description('ru'),
              family.description('en'),
              ...family.inputs,
              ...family.outputs,
            ].join(' '),
          );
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

  void _clearQuery() {
    _searchController.clear();
    setState(() => _query = '');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context;
    final locale = Localizations.maybeLocaleOf(context);
    final lang = donorLanguage(locale?.languageCode ?? 'ru');
    final families = _filtered();
    final hasFilters = _query.trim().isNotEmpty || _familyId != null;
    return Padding(
      padding: widget.padding,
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
                    Semantics(
                      header: true,
                      child: Text(
                        l10n.tr('dashboard.formats.title'),
                        style: theme.textTheme.titleLarge,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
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
                onPressed: () => Navigator.of(context).maybePop(),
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
                      key: const ValueKey<String>('format-catalog-clear'),
                      tooltip: l10n.tr('common.clear'),
                      onPressed: _clearQuery,
                      icon: const Icon(Icons.close),
                    ),
            ),
            onChanged: (value) => setState(() => _query = value),
          ),
          const SizedBox(height: OmniSpace.sm),
          _FamilyFilterBar(
            lang: lang,
            selectedId: _familyId,
            onSelected: (id) => setState(() => _familyId = id),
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
                            key: const ValueKey<String>('format-catalog-reset'),
                            onPressed: _resetFilters,
                            icon: const Icon(Icons.restart_alt),
                            label: Text(l10n.tr('dashboard.formats.reset')),
                          )
                        : null,
                  )
                : ListView.separated(
                    padding: const EdgeInsets.only(bottom: OmniSpace.sm),
                    itemCount: families.length,
                    separatorBuilder: (_, _) =>
                        const SizedBox(height: OmniSpace.sm),
                    itemBuilder: (context, index) =>
                        _FamilyPanel(family: families[index], lang: lang),
                  ),
          ),
        ],
      ),
    );
  }
}

class _FamilyFilterBar extends StatelessWidget {
  const _FamilyFilterBar({
    required this.lang,
    required this.selectedId,
    required this.onSelected,
  });

  final String lang;
  final String? selectedId;
  final ValueChanged<String?> onSelected;

  List<Widget> _chips(BuildContext context) {
    final l10n = context;
    return <Widget>[
      ChoiceChip(
        key: const ValueKey<String>('format-catalog-all'),
        materialTapTargetSize: MaterialTapTargetSize.padded,
        label: Text(l10n.tr('tools.category.all')),
        selected: selectedId == null,
        onSelected: (_) => onSelected(null),
      ),
      for (final family in kFormatFamilies)
        ChoiceChip(
          key: ValueKey<String>('format-catalog-family-${family.id}'),
          materialTapTargetSize: MaterialTapTargetSize.padded,
          label: Text(family.title(lang)),
          selected: selectedId == family.id,
          onSelected: (_) => onSelected(family.id),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final chips = _chips(context);
        if (constraints.maxWidth >= 620) {
          return Wrap(
            spacing: OmniSpace.sm,
            runSpacing: OmniSpace.xs,
            children: chips,
          );
        }
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: <Widget>[
              for (final chip in chips)
                Padding(
                  padding: const EdgeInsets.only(right: OmniSpace.sm),
                  child: chip,
                ),
            ],
          ),
        );
      },
    );
  }
}

class _FamilyPanel extends StatelessWidget {
  const _FamilyPanel({required this.family, required this.lang});

  final FormatFamily family;
  final String lang;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context;
    final titleBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(family.title(lang), style: theme.textTheme.titleSmall),
        const SizedBox(height: OmniSpace.xs),
        Text(
          family.description(lang),
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
    );
    final extensionsBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _ExtensionGroup(
          label: l10n.tr('dashboard.formats.inputs'),
          extensions: family.inputs,
        ),
        const SizedBox(height: OmniSpace.sm),
        _ExtensionGroup(
          label: l10n.tr('dashboard.formats.outputs'),
          extensions: family.outputs,
        ),
      ],
    );
    return SurfacePanel(
      key: ValueKey<String>('format-family-${family.id}'),
      tone: SurfaceTone.subtle,
      padding: const EdgeInsets.all(OmniSpace.md),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth >= 720) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                SizedBox(width: 232, child: titleBlock),
                const SizedBox(width: OmniSpace.lg),
                Expanded(child: extensionsBlock),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              titleBlock,
              const SizedBox(height: OmniSpace.sm),
              extensionsBlock,
            ],
          );
        },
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
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            color: scheme.onSurfaceVariant,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          extensions.map((extension) => '.$extension').join(' · '),
          style: theme.textTheme.bodySmall?.copyWith(
            fontFamily: AppTheme.monoFont,
            color: scheme.onSurfaceVariant,
            height: 1.5,
          ),
        ),
      ],
    );
  }
}
