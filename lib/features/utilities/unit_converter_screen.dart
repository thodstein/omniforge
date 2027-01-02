import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/text/unit_converter.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/omni_components.dart';
import 'utilities_common.dart';

IconData _categoryIcon(String categoryId) => switch (categoryId) {
  UnitConverter.lengthId => Icons.straighten,
  UnitConverter.massId => Icons.scale_outlined,
  UnitConverter.temperatureId => Icons.thermostat_outlined,
  UnitConverter.areaId => Icons.crop_square,
  UnitConverter.volumeId => Icons.local_drink_outlined,
  UnitConverter.speedId => Icons.speed,
  UnitConverter.timeId => Icons.schedule,
  UnitConverter.dataId => Icons.sd_storage_outlined,
  _ => Icons.calculate_outlined,
};

/// Экран «Конвертер единиц»: длина, масса, температура, площадь, объём,
/// скорость, время и данные. Полностью офлайн, пересчёт выполняется локально.
class UnitConverterScreen extends StatefulWidget {
  const UnitConverterScreen({
    super.key,
    this.initialCategory,
    this.initialFrom,
    this.initialTo,
    this.initialValue,
  });

  /// Начальная категория (id из [UnitConverter.categories]).
  final String? initialCategory;

  /// Начальная единица «из» (id внутри категории).
  final String? initialFrom;

  /// Начальная единица «в» (id внутри категории).
  final String? initialTo;

  /// Начальное значение (по умолчанию «1»).
  final String? initialValue;

  @override
  State<UnitConverterScreen> createState() => _UnitConverterScreenState();
}

class _UnitConverterScreenState extends State<UnitConverterScreen> {
  late String _categoryId;
  late String _fromId;
  late String _toId;
  late final TextEditingController _valueController;

  @override
  void initState() {
    super.initState();
    final category = _findCategory(widget.initialCategory);
    _categoryId = category.id;
    final defaults = _defaultUnits(category);
    _fromId = _findUnit(category, widget.initialFrom, defaults.from);
    _toId = _findUnit(category, widget.initialTo, defaults.to);
    _valueController = TextEditingController(text: widget.initialValue ?? '1');
  }

  @override
  void dispose() {
    _valueController.dispose();
    super.dispose();
  }

  static UnitCategory _findCategory(String? id) {
    final wanted = id?.trim();
    if (wanted != null && wanted.isNotEmpty) {
      for (final category in UnitConverter.categories) {
        if (category.id == wanted) return category;
      }
    }
    return UnitConverter.categoryById(UnitConverter.lengthId);
  }

  static String _findUnit(UnitCategory category, String? id, String fallback) {
    final wanted = id?.trim();
    if (wanted != null && wanted.isNotEmpty) {
      for (final unit in category.units) {
        if (unit.id == wanted) return unit.id;
      }
    }
    return fallback;
  }

  static ({String from, String to}) _defaultUnits(UnitCategory category) {
    String pick(String preferred, int fallbackIndex) {
      for (final unit in category.units) {
        if (unit.id == preferred) return unit.id;
      }
      final index = fallbackIndex.clamp(0, category.units.length - 1);
      return category.units[index].id;
    }

    switch (category.id) {
      case UnitConverter.lengthId:
        return (from: pick('m', 0), to: pick('km', 1));
      case UnitConverter.temperatureId:
        return (from: pick('c', 0), to: pick('f', 1));
      case UnitConverter.dataId:
        return (from: pick('gb', 0), to: pick('mb', 1));
      default:
        return (
          from: pick(category.units.first.id, 0),
          to: pick(category.units.length > 1 ? category.units[1].id : '', 1),
        );
    }
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _selectCategory(String categoryId) {
    if (categoryId == _categoryId) return;
    final category = UnitConverter.categoryById(categoryId);
    final defaults = _defaultUnits(category);
    setState(() {
      _categoryId = category.id;
      _fromId = defaults.from;
      _toId = defaults.to;
    });
  }

  void _swapUnits() {
    setState(() {
      final previousFrom = _fromId;
      _fromId = _toId;
      _toId = previousFrom;
    });
  }

  ({String? result, String? error}) _evaluate(AppLocalizations l10n) {
    final raw = _valueController.text
        .trim()
        .replaceAll(',', '.')
        .replaceAll(RegExp(r'\s+'), '');
    if (raw.isEmpty) return (result: null, error: null);
    final parsed = double.tryParse(raw);
    if (parsed == null || !parsed.isFinite) {
      return (
        result: null,
        error: l10n.tr('utilities.unitConverter.invalidNumber'),
      );
    }
    try {
      final value = UnitConverter.convert(_categoryId, _fromId, _toId, parsed);
      final unit = UnitConverter.unitById(_categoryId, _toId);
      return (
        result: '${UnitConverter.formatNumber(value)} ${unit.symbol}',
        error: null,
      );
    } on UnitConversionException catch (error) {
      return (result: null, error: error.message);
    }
  }

  Future<void> _copyResult() async {
    final l10n = AppLocalizations.of(context);
    final text = _evaluate(l10n).result;
    if (text == null) return;
    try {
      await Clipboard.setData(ClipboardData(text: text));
      _showSnack(l10n.tr('utilities.copied'));
    } on Object catch (error) {
      _showSnack(
        l10n.tr(
          'utilities.copyFailed',
          params: <String, String>{'error': describeObjectError(l10n, error)},
        ),
      );
    }
  }

  String _unitLabel(AppLocalizations l10n, UnitDefinition unit) {
    final name = l10n.tr(unit.labelKey);
    if (name == unit.labelKey || name.isEmpty) return unit.symbol;
    return '$name (${unit.symbol})';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return buildUtilitiesPage(
      context: context,
      title: l10n.tr('utilities.unitConverter.title'),
      subtitle: l10n.tr('utilities.unitConverter.subtitle'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _buildCategoriesCard(l10n),
          const SizedBox(height: OmniSpace.md),
          _buildConverterCard(l10n),
        ],
      ),
    );
  }

  Widget _buildCategoriesCard(AppLocalizations l10n) {
    final theme = Theme.of(context);
    return SurfacePanel(
      padding: const EdgeInsets.all(OmniSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            l10n.tr('utilities.unitConverter.categoryLabel'),
            style: theme.textTheme.labelLarge,
          ),
          const SizedBox(height: OmniSpace.sm),
          Wrap(
            spacing: OmniSpace.sm,
            runSpacing: OmniSpace.sm,
            children: <Widget>[
              for (final category in UnitConverter.categories)
                ChoiceChip(
                  key: ValueKey<String>(
                    'unit-converter-category-${category.id}',
                  ),
                  avatar: Icon(_categoryIcon(category.id), size: 18),
                  label: Text(l10n.tr(category.labelKey)),
                  selected: _categoryId == category.id,
                  showCheckmark: false,
                  materialTapTargetSize: MaterialTapTargetSize.padded,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 8,
                  ),
                  onSelected: (_) => _selectCategory(category.id),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildConverterCard(AppLocalizations l10n) {
    final theme = Theme.of(context);
    final category = UnitConverter.categoryById(_categoryId);
    final outcome = _evaluate(l10n);
    final fromField = _unitDropdown(
      key: const ValueKey<String>('unit-converter-from'),
      label: l10n.tr('utilities.unitConverter.fromLabel'),
      value: _fromId,
      units: category.units,
      l10n: l10n,
      onChanged: (value) => setState(() => _fromId = value),
    );
    final toField = _unitDropdown(
      key: const ValueKey<String>('unit-converter-to'),
      label: l10n.tr('utilities.unitConverter.toLabel'),
      value: _toId,
      units: category.units,
      l10n: l10n,
      onChanged: (value) => setState(() => _toId = value),
    );
    final swapButton = UtilitiesActionButton(
      key: const ValueKey<String>('unit-converter-swap'),
      icon: Icons.swap_vert,
      label: l10n.tr('utilities.unitConverter.swap'),
      onPressed: _swapUnits,
    );
    return SurfacePanel(
      padding: const EdgeInsets.all(OmniSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          TextField(
            key: const ValueKey<String>('unit-converter-input'),
            controller: _valueController,
            keyboardType: const TextInputType.numberWithOptions(
              decimal: true,
              signed: true,
            ),
            decoration: InputDecoration(
              labelText: l10n.tr('utilities.unitConverter.valueLabel'),
              hintText: l10n.tr('utilities.unitConverter.valueHint'),
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: OmniSpace.md),
          LayoutBuilder(
            builder: (context, constraints) {
              if (constraints.maxWidth >= 620) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: <Widget>[
                    Expanded(child: fromField),
                    const SizedBox(width: OmniSpace.sm),
                    swapButton,
                    const SizedBox(width: OmniSpace.sm),
                    Expanded(child: toField),
                  ],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  fromField,
                  const SizedBox(height: OmniSpace.sm),
                  Align(alignment: Alignment.centerLeft, child: swapButton),
                  const SizedBox(height: OmniSpace.sm),
                  toField,
                ],
              );
            },
          ),
          const SizedBox(height: OmniSpace.lg),
          Text(
            l10n.tr('utilities.unitConverter.resultTitle'),
            style: theme.textTheme.titleSmall,
          ),
          const SizedBox(height: OmniSpace.sm),
          if (outcome.error != null)
            UtilitiesErrorBox(
              key: const ValueKey<String>('unit-converter-error'),
              message: outcome.error!,
            )
          else if (outcome.result == null)
            EmptyHint(
              key: const ValueKey<String>('unit-converter-empty'),
              icon: Icons.calculate_outlined,
              title: l10n.tr('utilities.unitConverter.emptyHint'),
            )
          else ...<Widget>[
            SurfacePanel(
              tone: SurfaceTone.subtle,
              padding: const EdgeInsets.all(OmniSpace.md),
              child: SizedBox(
                width: double.infinity,
                child: SelectableText(
                  outcome.result!,
                  key: const ValueKey<String>('unit-converter-result'),
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontFamily: AppTheme.monoFont,
                  ),
                ),
              ),
            ),
            const SizedBox(height: OmniSpace.md),
            Wrap(
              spacing: OmniSpace.sm,
              runSpacing: OmniSpace.sm,
              children: <Widget>[
                UtilitiesActionButton(
                  key: const ValueKey<String>('unit-converter-copy'),
                  tone: UtilitiesActionTone.filledTonal,
                  icon: Icons.copy_outlined,
                  label: l10n.tr('utilities.copy'),
                  onPressed: _copyResult,
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _unitDropdown({
    required Key key,
    required String label,
    required String value,
    required List<UnitDefinition> units,
    required AppLocalizations l10n,
    required ValueChanged<String> onChanged,
  }) {
    return DropdownButtonFormField<String>(
      key: key,
      initialValue: value,
      isExpanded: true,
      decoration: InputDecoration(labelText: label),
      items: <DropdownMenuItem<String>>[
        for (final unit in units)
          DropdownMenuItem<String>(
            value: unit.id,
            child: Text(
              _unitLabel(l10n, unit),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
      onChanged: (selected) {
        if (selected != null) onChanged(selected);
      },
    );
  }
}
