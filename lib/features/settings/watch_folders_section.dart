import 'package:drift/drift.dart' show Value;
import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/providers.dart';
import '../../core/storage/app_database.dart';
import '../../core/watch/watch_folder_providers.dart';
import '../../core/widgets/status_views.dart';

/// Секция настроек «Горячие папки»: CRUD правил `watch_folders`, переключатель
/// активности и перезагрузка фонового наблюдателя [WatchFolderService].
class WatchFoldersSection extends ConsumerStatefulWidget {
  const WatchFoldersSection({super.key});

  @override
  ConsumerState<WatchFoldersSection> createState() =>
      _WatchFoldersSectionState();
}

class _WatchFoldersSectionState extends ConsumerState<WatchFoldersSection> {
  List<WatchFolder> _rules = const <WatchFolder>[];
  List<Pipeline> _pipelines = const <Pipeline>[];
  WatchFolderService? _service;
  bool _loading = true;
  bool _busy = false;
  Object? _error;
  String? _serviceError;
  String? _serviceLastError;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _load();
    });
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  String _describeError(Object error) {
    final text = '$error'.trim();
    return text.isEmpty ? 'неизвестная ошибка' : text;
  }

  Future<void> _load() async {
    try {
      final database = await ref.read(databaseProvider.future);
      final rules = await database.listWatchFolders();
      final pipelines = await database.listPipelines();
      if (!mounted) return;
      WatchFolderService? service;
      String? serviceError;
      if (rules.isNotEmpty) {
        try {
          service = await ref.read(watchFolderServiceProvider.future);
        } on Object catch (error) {
          serviceError = _describeError(error);
        }
      }
      if (!mounted) return;
      setState(() {
        _rules = rules;
        _pipelines = pipelines;
        _service = service;
        _serviceError = serviceError;
        _serviceLastError = service?.lastError;
        _error = null;
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  Future<void> _syncAfterMutation({String? successMessage}) async {
    final databaseFuture = ref.read(databaseProvider.future);
    final serviceFuture = ref.read(watchFolderServiceProvider.future);
    WatchFolderService? service;
    String? serviceError;
    try {
      service = await serviceFuture;
      await service.reload();
    } on Object catch (error) {
      serviceError = _describeError(error);
    }
    try {
      final database = await databaseFuture;
      final rules = await database.listWatchFolders();
      final pipelines = await database.listPipelines();
      if (!mounted) return;
      setState(() {
        _rules = rules;
        _pipelines = pipelines;
        _service = service;
        _serviceError = serviceError;
        _serviceLastError = service?.lastError;
        _error = null;
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
    if (!mounted) return;
    if (serviceError != null) {
      _showSnack(
        context.tr(
          'settings.watch.reloadError',
          params: <String, String>{'error': serviceError},
        ),
      );
    } else if (successMessage != null) {
      _showSnack(successMessage);
    }
  }

  WatchFoldersCompanion _companionFor(WatchFolder rule, {bool? enabled}) {
    return WatchFoldersCompanion(
      id: Value<String>(rule.id),
      sourceDir: Value<String>(rule.sourceDir),
      extensionFilter: Value<String>(rule.extensionFilter),
      pipelineId: Value<String>(rule.pipelineId),
      destDir: Value<String>(rule.destDir),
      settleMs: Value<int>(rule.settleMs),
      enabled: Value<bool>(enabled ?? rule.enabled),
      lastEventAt: Value<int?>(rule.lastEventAt),
    );
  }

  Future<void> _openDialog({WatchFolder? existing}) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) =>
          WatchFolderDialog(existing: existing, pipelines: _pipelines),
    );
    if (!mounted || saved != true) return;
    await _syncAfterMutation(
      successMessage: context.tr('settings.watch.saved'),
    );
  }

  Future<void> _toggle(WatchFolder rule, bool value) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final database = await ref.read(databaseProvider.future);
      await database.upsertWatchFolder(_companionFor(rule, enabled: value));
      if (!mounted) return;
      setState(() => _busy = false);
      await _syncAfterMutation();
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      _showSnack(
        context.tr(
          'settings.watch.toggleError',
          params: <String, String>{'error': _describeError(error)},
        ),
      );
    }
  }

  Future<void> _deleteRule(WatchFolder rule) async {
    if (_busy) return;
    final l10n = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.tr('settings.watch.deleteTitle')),
        content: Text(
          l10n.tr(
            'settings.watch.deleteMessage',
            params: <String, String>{'dir': rule.sourceDir},
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.tr('common.cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.tr('common.delete')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final database = await ref.read(databaseProvider.future);
      await database.deleteWatchFolder(rule.id);
      if (!mounted) return;
      setState(() => _busy = false);
      await _syncAfterMutation(
        successMessage: l10n.tr('settings.watch.deleted'),
      );
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      _showSnack(
        l10n.tr(
          'settings.watch.deleteError',
          params: <String, String>{'error': _describeError(error)},
        ),
      );
    }
  }

  String _pipelineName(String id) {
    for (final pipeline in _pipelines) {
      if (pipeline.id == id) return pipeline.name;
    }
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SectionHeader(
              icon: Icons.folder_copy_outlined,
              title: l10n.tr('settings.watch.title'),
              subtitle: l10n.tr('settings.watch.subtitle'),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _loading || _busy ? null : () => _openDialog(),
              icon: const Icon(Icons.add),
              label: Text(l10n.tr('settings.watch.add')),
            ),
            const SizedBox(height: 8),
            Text(
              l10n.tr(
                'settings.watch.hint',
                params: <String, String>{
                  'settleMs':
                      '${_rules.isNotEmpty ? _rules.first.settleMs : 1500}',
                },
              ),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (_serviceError != null) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                l10n.tr(
                  'settings.watch.serviceError',
                  params: <String, String>{'error': _serviceError!},
                ),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ],
            if (_serviceLastError != null) ...<Widget>[
              const SizedBox(height: 4),
              Text(
                l10n.tr(
                  'settings.watch.serviceLastError',
                  params: <String, String>{'error': _serviceLastError!},
                ),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ],
            const SizedBox(height: 12),
            if (_loading)
              Row(
                children: <Widget>[
                  const Icon(Icons.hourglass_empty, size: 18),
                  const SizedBox(width: 8),
                  Text(l10n.tr('common.loading')),
                ],
              )
            else if (_error != null)
              ErrorState(
                message: l10n.tr(
                  'settings.watch.loadError',
                  params: <String, String>{'error': _describeError(_error!)},
                ),
                onRetry: _load,
              )
            else if (_rules.isEmpty)
              EmptyState(
                icon: Icons.folder_off_outlined,
                title: l10n.tr('settings.watch.emptyTitle'),
                message: l10n.tr('settings.watch.emptySubtitle'),
                action: FilledButton.icon(
                  onPressed: _busy ? null : () => _openDialog(),
                  icon: const Icon(Icons.add),
                  label: Text(l10n.tr('settings.watch.add')),
                ),
              )
            else
              for (final rule in _rules)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _buildRuleTile(rule, l10n, theme),
                ),
          ],
        ),
      ),
    );
  }

  Widget _buildRuleTile(
    WatchFolder rule,
    AppLocalizations l10n,
    ThemeData theme,
  ) {
    final pipelineName = _pipelineName(rule.pipelineId);
    final status = _service?.statusFor(rule.id);
    final statusError = status?.error?.trim();
    Widget statusWidget;
    if (!rule.enabled) {
      statusWidget = Text(
        l10n.tr('settings.watch.status.disabled'),
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      );
    } else if (statusError != null && statusError.isNotEmpty) {
      statusWidget = Text(
        l10n.tr(
          'settings.watch.status.error',
          params: <String, String>{'error': statusError},
        ),
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.error,
        ),
      );
    } else if (status != null) {
      statusWidget = Text(
        l10n.tr(
          status.active
              ? 'settings.watch.status.active'
              : 'settings.watch.status.disabled',
        ),
        style: theme.textTheme.bodySmall?.copyWith(
          color: status.active
              ? theme.colorScheme.primary
              : theme.colorScheme.onSurfaceVariant,
        ),
      );
    } else {
      statusWidget = const SizedBox.shrink();
    }

    return Card(
      elevation: 0,
      color: theme.colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Tooltip(
                    message: '${rule.sourceDir} → ${rule.destDir}',
                    child: Text(
                      '${rule.sourceDir} → ${rule.destDir}',
                      style: theme.textTheme.titleSmall,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    pipelineName.isNotEmpty
                        ? l10n.tr(
                            'settings.watch.pipelineLabel',
                            params: <String, String>{'name': pipelineName},
                          )
                        : l10n.tr(
                            'settings.watch.pipelineMissing',
                            params: <String, String>{'id': rule.pipelineId},
                          ),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: pipelineName.isNotEmpty
                          ? theme.colorScheme.onSurfaceVariant
                          : theme.colorScheme.error,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${l10n.tr('settings.watch.filterShort', params: <String, String>{'filter': rule.extensionFilter})}'
                    ' · '
                    '${l10n.tr('settings.watch.debounce', params: <String, String>{'ms': '${rule.settleMs}'})}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 4),
                  statusWidget,
                ],
              ),
            ),
            const SizedBox(width: 4),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Tooltip(
                  message: l10n.tr('settings.watch.toggleTooltip'),
                  child: Switch(
                    value: rule.enabled,
                    onChanged: _busy ? null : (value) => _toggle(rule, value),
                  ),
                ),
                IconButton(
                  tooltip: l10n.tr('settings.watch.editTooltip'),
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: _busy ? null : () => _openDialog(existing: rule),
                ),
                IconButton(
                  tooltip: l10n.tr('settings.watch.deleteTooltip'),
                  icon: const Icon(Icons.delete_outline),
                  onPressed: _busy ? null : () => _deleteRule(rule),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Диалог добавления/редактирования правила горячей папки.
class WatchFolderDialog extends ConsumerStatefulWidget {
  const WatchFolderDialog({super.key, this.existing, required this.pipelines});

  final WatchFolder? existing;
  final List<Pipeline> pipelines;

  @override
  ConsumerState<WatchFolderDialog> createState() => _WatchFolderDialogState();
}

class _WatchFolderDialogState extends ConsumerState<WatchFolderDialog> {
  final TextEditingController _sourceController = TextEditingController();
  final TextEditingController _destController = TextEditingController();
  final TextEditingController _extensionsController = TextEditingController();
  final TextEditingController _settleController = TextEditingController();
  final Uuid _uuid = const Uuid();

  String? _pipelineId;
  bool _enabled = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    if (existing != null) {
      _sourceController.text = existing.sourceDir;
      _destController.text = existing.destDir;
      _extensionsController.text = existing.extensionFilter;
      _settleController.text = '${existing.settleMs}';
      _enabled = existing.enabled;
      if (widget.pipelines.any((p) => p.id == existing.pipelineId)) {
        _pipelineId = existing.pipelineId;
      }
    } else {
      _extensionsController.text = '*';
      _settleController.text = '1500';
    }
  }

  @override
  void dispose() {
    _sourceController.dispose();
    _destController.dispose();
    _extensionsController.dispose();
    _settleController.dispose();
    super.dispose();
  }

  bool _hasUnsupportedScheme(String value) {
    final lower = value.trim().toLowerCase();
    if (lower.startsWith('file:')) return true;
    return RegExp(r'^[a-z][a-z0-9+.-]*://').hasMatch(lower);
  }

  Future<void> _pickDir(
    TextEditingController controller,
    String labelKey,
  ) async {
    final l10n = AppLocalizations.of(context);
    try {
      final uri = await FilePicker.pickDirectory(
        dialogTitle: l10n.tr(labelKey),
      );
      if (!mounted || uri == null) return;
      if (uri.scheme != 'file') {
        setState(() => _error = l10n.tr('settings.watch.validation.scheme'));
        return;
      }
      final path = uri.toFilePath();
      setState(() {
        controller.text = path;
        _error = null;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(
        () => _error = l10n.tr(
          'settings.watch.pickDirError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _submit() async {
    if (_saving) return;
    final l10n = AppLocalizations.of(context);
    final source = _sourceController.text.trim();
    final dest = _destController.text.trim();
    if (source.isEmpty) {
      setState(
        () => _error = l10n.tr('settings.watch.validation.sourceRequired'),
      );
      return;
    }
    if (dest.isEmpty) {
      setState(
        () => _error = l10n.tr('settings.watch.validation.destRequired'),
      );
      return;
    }
    if (_hasUnsupportedScheme(source) || _hasUnsupportedScheme(dest)) {
      setState(() => _error = l10n.tr('settings.watch.validation.scheme'));
      return;
    }
    final pipelineId = _pipelineId;
    if (pipelineId == null ||
        pipelineId.isEmpty ||
        !widget.pipelines.any((p) => p.id == pipelineId)) {
      setState(
        () => _error = l10n.tr('settings.watch.validation.pipelineRequired'),
      );
      return;
    }
    final settleMs = int.tryParse(_settleController.text.trim());
    if (settleMs == null || settleMs < 100 || settleMs > 60000) {
      setState(() => _error = l10n.tr('settings.watch.validation.settleRange'));
      return;
    }
    final rawFilter = _extensionsController.text.trim();
    final existing = widget.existing;
    final companion = WatchFoldersCompanion(
      id: Value<String>(existing?.id ?? _uuid.v4()),
      sourceDir: Value<String>(source),
      destDir: Value<String>(dest),
      pipelineId: Value<String>(pipelineId),
      extensionFilter: Value<String>(rawFilter.isEmpty ? '*' : rawFilter),
      settleMs: Value<int>(settleMs),
      enabled: Value<bool>(_enabled),
      lastEventAt: existing != null
          ? Value<int?>(existing.lastEventAt)
          : const Value.absent(),
    );
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final database = await ref.read(databaseProvider.future);
      await database.upsertWatchFolder(companion);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = l10n.tr(
          'settings.watch.saveError',
          params: <String, String>{'error': '$error'},
        );
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final noPipelines = widget.pipelines.isEmpty;
    return AlertDialog(
      title: Text(
        l10n.tr(
          widget.existing == null
              ? 'settings.watch.add'
              : 'settings.watch.edit',
        ),
      ),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              _buildDirField(
                controller: _sourceController,
                label: l10n.tr('settings.watch.sourceDir'),
                labelKey: 'settings.watch.sourceDir',
                l10n: l10n,
              ),
              const SizedBox(height: 12),
              _buildDirField(
                controller: _destController,
                label: l10n.tr('settings.watch.destDir'),
                labelKey: 'settings.watch.destDir',
                l10n: l10n,
              ),
              const SizedBox(height: 12),
              if (noPipelines)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    l10n.tr('settings.watch.noPipelines'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                ),
              DropdownButtonFormField<String>(
                key: ValueKey<String>(
                  'watch-pipeline-${_pipelineId ?? ''}-${widget.pipelines.length}',
                ),
                initialValue: _pipelineId,
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: l10n.tr('settings.watch.pipeline'),
                  isDense: true,
                  border: const OutlineInputBorder(),
                ),
                items: <DropdownMenuItem<String>>[
                  for (final pipeline in widget.pipelines)
                    DropdownMenuItem<String>(
                      value: pipeline.id,
                      child: Text(
                        pipeline.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: _saving || noPipelines
                    ? null
                    : (value) => setState(() {
                        _pipelineId = value;
                        _error = null;
                      }),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _extensionsController,
                enabled: !_saving,
                decoration: InputDecoration(
                  labelText: l10n.tr('settings.watch.extensionFilter'),
                  isDense: true,
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _settleController,
                enabled: !_saving,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: l10n.tr('settings.watch.settleMs'),
                  isDense: true,
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.tr('settings.watch.enabled')),
                value: _enabled,
                onChanged: _saving
                    ? null
                    : (value) => setState(() => _enabled = value),
              ),
              if (_saving)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(l10n.tr('settings.watch.busy')),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _error!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: Text(l10n.tr('common.cancel')),
        ),
        FilledButton(
          onPressed: _saving || noPipelines ? null : _submit,
          child: Text(l10n.tr('common.save')),
        ),
      ],
    );
  }

  Widget _buildDirField({
    required TextEditingController controller,
    required String label,
    required String labelKey,
    required AppLocalizations l10n,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Expanded(
          child: TextField(
            controller: controller,
            enabled: !_saving,
            decoration: InputDecoration(
              labelText: label,
              isDense: true,
              border: const OutlineInputBorder(),
            ),
          ),
        ),
        const SizedBox(width: 4),
        IconButton(
          tooltip: l10n.tr('settings.watch.pickDir'),
          icon: const Icon(Icons.folder_open_outlined),
          onPressed: _saving ? null : () => _pickDir(controller, labelKey),
        ),
      ],
    );
  }
}
