import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/omni_components.dart';
import '../../core/widgets/status_views.dart';
import '../updates/update_section.dart';
import 'about_section.dart';
import 'api_section.dart';
import 'engines_section.dart';
import 'integration_section.dart';
import 'profile_section.dart';
import 'security_section.dart';
import 'settings_controller.dart';
import 'watch_folders_section.dart';
import 'webhooks_section.dart';

class _SettingsSectionSpec {
  const _SettingsSectionSpec({
    required this.id,
    required this.icon,
    required this.titleKey,
    required this.keywords,
  });

  final String id;
  final IconData icon;
  final String titleKey;

  /// Дополнительные ключевые слова для поиска разделов (ru/en).
  final String keywords;
}

/// Разделы настроек. Порядок и идентификаторы совпадают со списком разделов
/// командной палитры в `AppShell` (`settings-nav-<id>`).
const List<_SettingsSectionSpec> _sectionSpecs = <_SettingsSectionSpec>[
  _SettingsSectionSpec(
    id: 'appearance',
    icon: Icons.palette_outlined,
    titleKey: 'settings.appearance.title',
    keywords: 'оформление тема язык theme language appearance',
  ),
  _SettingsSectionSpec(
    id: 'updates',
    icon: Icons.system_update_alt,
    titleKey: 'updates.title',
    keywords: 'обновления updates версия version',
  ),
  _SettingsSectionSpec(
    id: 'engines',
    icon: Icons.extension_outlined,
    titleKey: 'settings.deps.title',
    keywords: 'компоненты движки зависимости engines deps components',
  ),
  _SettingsSectionSpec(
    id: 'watch',
    icon: Icons.folder_special_outlined,
    titleKey: 'settings.watch.title',
    keywords: 'горячие папки watch folders',
  ),
  _SettingsSectionSpec(
    id: 'integration',
    icon: Icons.integration_instructions_outlined,
    titleKey: 'settings.integration.title',
    keywords: 'интеграция система integration',
  ),
  _SettingsSectionSpec(
    id: 'api',
    icon: Icons.api,
    titleKey: 'settings.api.title',
    keywords: 'api локальный сервер',
  ),
  _SettingsSectionSpec(
    id: 'webhooks',
    icon: Icons.webhook,
    titleKey: 'settings.webhooks.title',
    keywords: 'webhooks вебхуки',
  ),
  _SettingsSectionSpec(
    id: 'profile',
    icon: Icons.import_export,
    titleKey: 'settings.profile.title',
    keywords: 'профиль перенос profile import export',
  ),
  _SettingsSectionSpec(
    id: 'security',
    icon: Icons.shield_outlined,
    titleKey: 'security.title',
    keywords: 'безопасность pin биометрия security',
  ),
  _SettingsSectionSpec(
    id: 'data',
    icon: Icons.storage_outlined,
    titleKey: 'settings.data.title',
    keywords: 'данные обслуживание очистка data storage',
  ),
  _SettingsSectionSpec(
    id: 'about',
    icon: Icons.info_outline,
    titleKey: 'settings.data.about',
    keywords: 'о программе about версия version сведения docs',
  ),
];

/// Экран настроек с мастер-детальной навигацией.
///
/// На широких экранах слева отображается прокручиваемый список разделов с
/// поиском, справа — только выбранный раздел (ленивая сборка). На узких
/// экранах показывается выбранный раздел и кнопка выбора раздела, открывающая
/// нижний лист со списком и поиском.
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  /// Идентификатор раздела по умолчанию — «Обновления», чтобы кнопка проверки
  /// обновлений была видна сразу после открытия настроек.
  static const String defaultSectionId = 'updates';

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  String _selectedId = SettingsScreen.defaultSectionId;
  bool _pickerOpen = false;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  String _normalize(String value) => value.toLowerCase().replaceAll('ё', 'е');

  _SettingsSectionSpec _specById(String id) {
    for (final spec in _sectionSpecs) {
      if (spec.id == id) return spec;
    }
    return _sectionSpecs.first;
  }

  List<_SettingsSectionSpec> _filteredSpecs(
    AppLocalizations l10n,
    String query,
  ) {
    final normalizedQuery = _normalize(query).trim();
    if (normalizedQuery.isEmpty) return _sectionSpecs;
    final tokens = normalizedQuery
        .split(RegExp(r'\s+'))
        .where((token) => token.isNotEmpty)
        .toList(growable: false);
    return <_SettingsSectionSpec>[
      for (final spec in _sectionSpecs)
        if (tokens.every(
          _normalize('${l10n.tr(spec.titleKey)} ${spec.keywords}').contains,
        ))
          spec,
    ];
  }

  void _selectSection(String id) {
    if (_selectedId == id) return;
    setState(() => _selectedId = id);
  }

  void _clearWideSearch() {
    _searchController.clear();
    setState(() => _query = '');
  }

  Future<void> _openPicker() async {
    if (_pickerOpen) return;
    setState(() => _pickerOpen = true);
    String? selected;
    try {
      selected = await showModalBottomSheet<String>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (sheetContext) => SafeArea(
          top: false,
          child: _SectionPickerSheet(
            specs: _sectionSpecs,
            selectedId: _selectedId,
          ),
        ),
      );
    } finally {
      if (mounted) {
        final picked = selected;
        setState(() {
          _pickerOpen = false;
          if (picked != null) _selectedId = picked;
        });
      }
    }
  }

  Future<void> _cleanTemp(BuildContext context, WidgetRef ref) async {
    final removed = await ref.read(tempFileManagerProvider).sweepStale();
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            context.tr(
              'settings.data.cleaned',
              params: <String, String>{'count': '$removed'},
            ),
          ),
        ),
      );
  }

  Widget _buildSection(
    BuildContext context,
    WidgetRef ref,
    String id, {
    required ThemeMode themeMode,
    required String languageCode,
    required String accentId,
    required bool amoledDark,
  }) {
    switch (id) {
      case 'appearance':
        return _AppearanceCard(
          themeMode: themeMode,
          languageCode: languageCode,
          accentId: accentId,
          amoledDark: amoledDark,
          onThemeModeChanged: (mode) =>
              ref.read(settingsProvider.notifier).setThemeMode(mode),
          onLanguageChanged: (code) =>
              ref.read(settingsProvider.notifier).setLanguage(code),
          onAccentChanged: (accent) =>
              ref.read(settingsProvider.notifier).setAccentId(accent),
          onAmoledChanged: (value) =>
              ref.read(settingsProvider.notifier).setAmoledDark(value),
        );
      case 'updates':
        return const UpdateSection();
      case 'engines':
        return const EnginesSection();
      case 'watch':
        return const WatchFoldersSection();
      case 'integration':
        return const IntegrationSection();
      case 'api':
        return const ApiSection();
      case 'webhooks':
        return const WebhooksSection();
      case 'profile':
        return const ProfileSection();
      case 'security':
        return const SecuritySection();
      case 'data':
        return _DataCard(onCleanTemp: () => _cleanTemp(context, ref));
      case 'about':
        return const AboutSection();
      default:
        return const SizedBox.shrink();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final settingsAsync = ref.watch(settingsProvider);
    final themeMode = settingsAsync.asData?.value.themeMode ?? ThemeMode.system;
    final languageCode = settingsAsync.asData?.value.languageCode ?? 'ru';
    final accentId = settingsAsync.asData?.value.accentId ?? kDefaultAccentId;
    final amoledDark = settingsAsync.asData?.value.amoledDark ?? false;
    final selectedSpec = _specById(_selectedId);

    Widget buildContent() {
      return KeyedSubtree(
        key: ValueKey<String>('settings-section-${selectedSpec.id}'),
        child: _buildSection(
          context,
          ref,
          selectedSpec.id,
          themeMode: themeMode,
          languageCode: languageCode,
          accentId: accentId,
          amoledDark: amoledDark,
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: OmniSpace.contentMaxWidth,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              WorkspaceHeader(
                title: l10n.tr('settings.title'),
                subtitle: l10n.tr('settings.subtitle'),
              ),
              const SizedBox(height: OmniSpace.lg),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final wide = constraints.maxWidth >= 980;
                    if (wide) {
                      final filtered = _filteredSpecs(l10n, _query);
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          SizedBox(
                            width: 256,
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.only(
                                bottom: OmniSpace.xl,
                              ),
                              child: SurfacePanel(
                                tone: SurfaceTone.subtle,
                                padding: const EdgeInsets.all(OmniSpace.sm),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: <Widget>[
                                    TextField(
                                      key: const ValueKey<String>(
                                        'settings-search-field',
                                      ),
                                      controller: _searchController,
                                      decoration: InputDecoration(
                                        hintText: l10n.tr(
                                          'settings.searchHint',
                                        ),
                                        prefixIcon: const Icon(
                                          Icons.search,
                                          size: 20,
                                        ),
                                        suffixIcon: _query.isEmpty
                                            ? null
                                            : IconButton(
                                                key: const ValueKey<String>(
                                                  'settings-search-clear',
                                                ),
                                                tooltip: l10n.tr(
                                                  'common.clear',
                                                ),
                                                onPressed: _clearWideSearch,
                                                icon: const Icon(
                                                  Icons.close,
                                                  size: 18,
                                                ),
                                              ),
                                        isDense: true,
                                      ),
                                      onChanged: (value) =>
                                          setState(() => _query = value),
                                    ),
                                    const SizedBox(height: OmniSpace.sm),
                                    if (filtered.isEmpty)
                                      EmptyHint(
                                        key: const ValueKey<String>(
                                          'settings-search-empty',
                                        ),
                                        icon: Icons.search_off,
                                        title: l10n.tr('settings.search.empty'),
                                        message: l10n.tr(
                                          'settings.search.emptyHint',
                                        ),
                                      )
                                    else
                                      _SettingsNavList(
                                        specs: filtered,
                                        selectedId: selectedSpec.id,
                                        onSelected: _selectSection,
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: OmniSpace.xl),
                          Expanded(
                            child: SingleChildScrollView(
                              key: ValueKey<String>(
                                'settings-scroll-${selectedSpec.id}',
                              ),
                              padding: const EdgeInsets.only(
                                bottom: OmniSpace.xl,
                              ),
                              child: buildContent(),
                            ),
                          ),
                        ],
                      );
                    }
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Tooltip(
                          message: l10n.tr('settings.sections.title'),
                          child: OutlinedButton(
                            key: const ValueKey<String>(
                              'settings-section-picker',
                            ),
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size.fromHeight(48),
                              alignment: Alignment.centerLeft,
                            ),
                            onPressed: _openPicker,
                            child: Row(
                              children: <Widget>[
                                Icon(selectedSpec.icon, size: 20),
                                const SizedBox(width: OmniSpace.sm),
                                Expanded(
                                  child: Text(
                                    l10n.tr(selectedSpec.titleKey),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                const SizedBox(width: OmniSpace.xs),
                                const Icon(Icons.expand_more),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: OmniSpace.md),
                        Expanded(
                          child: SingleChildScrollView(
                            key: ValueKey<String>(
                              'settings-scroll-${selectedSpec.id}',
                            ),
                            padding: const EdgeInsets.only(
                              bottom: OmniSpace.xl,
                            ),
                            child: buildContent(),
                          ),
                        ),
                        if (!_pickerOpen)
                          Offstage(
                            offstage: true,
                            child: ExcludeFocus(
                              child: _SettingsNavList(
                                specs: _sectionSpecs,
                                selectedId: selectedSpec.id,
                                onSelected: _selectSection,
                              ),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SettingsNavList extends StatelessWidget {
  const _SettingsNavList({
    required this.specs,
    required this.selectedId,
    required this.onSelected,
  });

  final List<_SettingsSectionSpec> specs;
  final String selectedId;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    final l10n = context;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (final spec in specs)
          _SettingsNavItem(
            id: spec.id,
            icon: spec.icon,
            label: l10n.tr(spec.titleKey),
            selected: selectedId == spec.id,
            onTap: () => onSelected(spec.id),
          ),
      ],
    );
  }
}

class _SettingsNavItem extends StatelessWidget {
  const _SettingsNavItem({
    required this.id,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String id;
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: OmniSpace.xs),
      child: InkWell(
        key: ValueKey<String>('settings-nav-$id'),
        onTap: onTap,
        excludeFromSemantics: true,
        splashFactory: NoSplash.splashFactory,
        overlayColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
        borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
        child: HoverSurface(
          onTap: onTap,
          selected: selected,
          minHeight: 48,
          padding: const EdgeInsets.symmetric(
            horizontal: OmniSpace.sm,
            vertical: OmniSpace.sm,
          ),
          borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
          backgroundColor: selected
              ? scheme.primaryContainer
              : scheme.surfaceContainerLow,
          borderColor: selected ? scheme.primary : scheme.outline,
          semanticLabel: label,
          child: Row(
            children: <Widget>[
              Icon(
                icon,
                size: 20,
                color: selected
                    ? scheme.onPrimaryContainer
                    : scheme.onSurfaceVariant,
              ),
              const SizedBox(width: OmniSpace.sm),
              Expanded(
                child: Text(
                  label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: selected
                        ? scheme.onPrimaryContainer
                        : scheme.onSurface,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SectionPickerSheet extends StatefulWidget {
  const _SectionPickerSheet({required this.specs, required this.selectedId});

  final List<_SettingsSectionSpec> specs;
  final String selectedId;

  @override
  State<_SectionPickerSheet> createState() => _SectionPickerSheetState();
}

class _SectionPickerSheetState extends State<_SectionPickerSheet> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  String _normalize(String value) => value.toLowerCase().replaceAll('ё', 'е');

  List<_SettingsSectionSpec> _filtered(AppLocalizations l10n) {
    final normalizedQuery = _normalize(_query).trim();
    if (normalizedQuery.isEmpty) return widget.specs;
    final tokens = normalizedQuery
        .split(RegExp(r'\s+'))
        .where((token) => token.isNotEmpty)
        .toList(growable: false);
    return <_SettingsSectionSpec>[
      for (final spec in widget.specs)
        if (tokens.every(
          _normalize('${l10n.tr(spec.titleKey)} ${spec.keywords}').contains,
        ))
          spec,
    ];
  }

  void _clearSearch() {
    _searchController.clear();
    setState(() => _query = '');
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final filtered = _filtered(l10n);
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.72,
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
            Padding(
              padding: const EdgeInsets.only(bottom: OmniSpace.sm),
              child: SectionTitle(
                icon: Icons.list_alt,
                title: l10n.tr('settings.sections.title'),
              ),
            ),
            TextField(
              key: const ValueKey<String>('settings-search-field'),
              controller: _searchController,
              decoration: InputDecoration(
                hintText: l10n.tr('settings.searchHint'),
                prefixIcon: const Icon(Icons.search, size: 20),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        key: const ValueKey<String>('settings-search-clear'),
                        tooltip: l10n.tr('common.clear'),
                        onPressed: _clearSearch,
                        icon: const Icon(Icons.close, size: 18),
                      ),
                isDense: true,
              ),
              onChanged: (value) => setState(() => _query = value),
            ),
            const SizedBox(height: OmniSpace.md),
            Expanded(
              child: filtered.isEmpty
                  ? EmptyHint(
                      key: const ValueKey<String>('settings-search-empty'),
                      icon: Icons.search_off,
                      title: l10n.tr('settings.search.empty'),
                      message: l10n.tr('settings.search.emptyHint'),
                    )
                  : SingleChildScrollView(
                      child: _SettingsNavList(
                        specs: filtered,
                        selectedId: widget.selectedId,
                        onSelected: (id) => Navigator.of(context).pop(id),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AppearanceCard extends StatelessWidget {
  const _AppearanceCard({
    required this.themeMode,
    required this.languageCode,
    required this.accentId,
    required this.amoledDark,
    required this.onThemeModeChanged,
    required this.onLanguageChanged,
    required this.onAccentChanged,
    required this.onAmoledChanged,
  });

  final ThemeMode themeMode;
  final String languageCode;
  final String accentId;
  final bool amoledDark;
  final ValueChanged<ThemeMode> onThemeModeChanged;
  final ValueChanged<String> onLanguageChanged;
  final ValueChanged<String> onAccentChanged;
  final ValueChanged<bool> onAmoledChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SectionHeader(
              icon: Icons.palette_outlined,
              title: l10n.tr('settings.appearance.title'),
            ),
            const SizedBox(height: 16),
            Text(
              l10n.tr('settings.appearance.theme'),
              style: theme.textTheme.labelLarge,
            ),
            const SizedBox(height: 8),
            SegmentedButton<ThemeMode>(
              showSelectedIcon: false,
              segments: <ButtonSegment<ThemeMode>>[
                ButtonSegment<ThemeMode>(
                  value: ThemeMode.system,
                  icon: const Icon(Icons.brightness_auto_outlined),
                  label: Text(l10n.tr('settings.theme.system')),
                ),
                ButtonSegment<ThemeMode>(
                  value: ThemeMode.light,
                  icon: const Icon(Icons.light_mode_outlined),
                  label: Text(l10n.tr('settings.theme.light')),
                ),
                ButtonSegment<ThemeMode>(
                  value: ThemeMode.dark,
                  icon: const Icon(Icons.dark_mode_outlined),
                  label: Text(l10n.tr('settings.theme.dark')),
                ),
              ],
              selected: <ThemeMode>{themeMode},
              onSelectionChanged: (selection) {
                if (selection.isEmpty) return;
                onThemeModeChanged(selection.first);
              },
            ),
            const SizedBox(height: 20),
            Text(
              l10n.tr('settings.appearance.accent'),
              style: theme.textTheme.labelLarge,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: OmniSpace.sm,
              runSpacing: OmniSpace.sm,
              children: <Widget>[
                for (final accent in kThemeAccents)
                  ChoiceChip(
                    key: ValueKey<String>('settings-accent-${accent.id}'),
                    avatar: CircleAvatar(
                      radius: 9,
                      backgroundColor: accent.seed,
                    ),
                    label: Text(l10n.tr(accent.labelKey)),
                    selected: accentId == accent.id,
                    onSelected: (_) => onAccentChanged(accent.id),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              key: const ValueKey<String>('settings-amoled-switch'),
              contentPadding: EdgeInsets.zero,
              title: Text(l10n.tr('settings.appearance.amoled')),
              subtitle: Text(l10n.tr('settings.appearance.amoledNote')),
              value: amoledDark,
              onChanged: onAmoledChanged,
            ),
            const SizedBox(height: 12),
            Text(
              l10n.tr('settings.appearance.language'),
              style: theme.textTheme.labelLarge,
            ),
            const SizedBox(height: 8),
            SegmentedButton<String>(
              key: const ValueKey<String>('settings-language'),
              showSelectedIcon: false,
              segments: <ButtonSegment<String>>[
                ButtonSegment<String>(
                  value: 'ru',
                  label: Text(l10n.tr('settings.language.ru')),
                ),
                ButtonSegment<String>(
                  value: 'en',
                  label: Text(l10n.tr('settings.language.en')),
                ),
              ],
              selected: <String>{languageCode},
              onSelectionChanged: (selection) {
                if (selection.isEmpty) return;
                onLanguageChanged(selection.first);
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _DataCard extends StatelessWidget {
  const _DataCard({required this.onCleanTemp});

  final VoidCallback onCleanTemp;

  @override
  Widget build(BuildContext context) {
    final l10n = context;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SectionHeader(
              icon: Icons.storage_outlined,
              title: l10n.tr('settings.data.title'),
            ),
            const SizedBox(height: 12),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.cleaning_services_outlined),
              title: Text(l10n.tr('settings.data.cleanTemp')),
              subtitle: Text(l10n.tr('settings.data.cleanTempSubtitle')),
              trailing: OutlinedButton(
                onPressed: onCleanTemp,
                child: Text(l10n.tr('common.clear')),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
