import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/providers.dart';
import '../../core/schedule/cron_schedule.dart';
import '../../core/schedule/schedule_providers.dart';
import '../../core/schedule/schedule_store.dart';
import '../../core/storage/app_database.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/status_views.dart';

String _schedTr(
  BuildContext context,
  String key,
  String fallback, {
  Map<String, String>? params,
}) {
  final value = context.tr(key, params: params);
  if (value != key) return value;
  if (params == null) return fallback;
  return fallback.replaceAllMapped(RegExp(r'\{(\w+)\}'), (match) {
    final name = match.group(1);
    return name == null ? match.group(0)! : (params[name] ?? match.group(0)!);
  });
}

String _formatScheduleDate(DateTime value) {
  final local = value.toLocal();
  String two(int number) => number.toString().padLeft(2, '0');
  return '${two(local.day)}.${two(local.month)}.${local.year} '
      '${two(local.hour)}:${two(local.minute)}';
}

/// Экран расписаний пайплайнов: список cron-заданий, переключатели,
/// ручной запуск, создание/редактирование и удаление.
class SchedulesScreen extends ConsumerStatefulWidget {
  const SchedulesScreen({super.key});

  @override
  ConsumerState<SchedulesScreen> createState() => _SchedulesScreenState();
}

class _SchedulesScreenState extends ConsumerState<SchedulesScreen> {
  List<PipelineSchedule> _schedules = const <PipelineSchedule>[];
  List<Pipeline> _pipelines = const <Pipeline>[];
  bool _loading = true;
  bool _busy = false;
  Object? _error;
  int _loadId = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _load();
    });
  }

  void _showSnack(String message, {SnackBarAction? action}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message), action: action));
  }

  Future<void> _load() async {
    final requestId = ++_loadId;
    try {
      final scheduler = await ref.read(pipelineSchedulerProvider.future);
      final database = await ref.read(databaseProvider.future);
      final schedules = await scheduler.store.list();
      final pipelines = await database.listPipelines();
      if (!mounted || requestId != _loadId) return;
      setState(() {
        _schedules = schedules;
        _pipelines = pipelines;
        _error = null;
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted || requestId != _loadId) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  Future<void> _openEditor({PipelineSchedule? schedule}) async {
    if (_busy) return;
    final scheduler = await ref.read(pipelineSchedulerProvider.future);
    if (!mounted) return;
    final result = await showDialog<PipelineSchedule>(
      context: context,
      builder: (_) => _ScheduleEditorDialog(
        pipelines: _pipelines,
        initial: schedule,
        now: scheduler.now,
      ),
    );
    if (!mounted || result == null) return;
    setState(() => _busy = true);
    try {
      await scheduler.store.upsert(result);
      await scheduler.refresh();
      if (!mounted) return;
      await _load();
      if (!mounted) return;
      setState(() => _busy = false);
      _showSnack(_schedTr(context, 'schedules.saved', 'Расписание сохранено'));
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      _showSnack(
        _schedTr(
          context,
          'schedules.saveError',
          'Не удалось сохранить расписание: {error}',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _toggleEnabled(PipelineSchedule schedule, bool enabled) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final scheduler = await ref.read(pipelineSchedulerProvider.future);
      final now = scheduler.now;
      DateTime? nextRunAt;
      if (enabled) {
        try {
          nextRunAt = CronSchedule.parse(schedule.cron).tryNextAfter(now);
        } on FormatException {
          nextRunAt = null;
        }
      }
      await scheduler.store.upsert(
        schedule.copyWith(
          enabled: enabled,
          nextRunAt: nextRunAt,
          clearNextRunAt: !enabled || nextRunAt == null,
        ),
      );
      await scheduler.refresh();
      if (!mounted) return;
      await _load();
      if (!mounted) return;
      setState(() => _busy = false);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      _showSnack(
        _schedTr(
          context,
          'schedules.toggleError',
          'Не удалось изменить расписание: {error}',
          params: <String, String>{'error': '$error'},
        ),
      );
      await _load();
    }
  }

  Future<void> _delete(PipelineSchedule schedule) async {
    if (_busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          _schedTr(
            dialogContext,
            'schedules.deleteTitle',
            'Удалить расписание?',
          ),
        ),
        content: Text(
          _schedTr(
            dialogContext,
            'schedules.deleteMessage',
            'Расписание «{name}» будет удалено.',
            params: <String, String>{'name': schedule.name},
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(context.tr('common.cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(context.tr('common.delete')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final scheduler = await ref.read(pipelineSchedulerProvider.future);
      await scheduler.store.remove(schedule.id);
      await scheduler.refresh();
      if (!mounted) return;
      await _load();
      if (!mounted) return;
      setState(() => _busy = false);
      _showSnack(_schedTr(context, 'schedules.deleted', 'Расписание удалено'));
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      _showSnack(
        _schedTr(
          context,
          'schedules.deleteError',
          'Не удалось удалить расписание: {error}',
          params: <String, String>{'error': '$error'},
        ),
      );
      await _load();
    }
  }

  Future<void> _runNow(PipelineSchedule schedule) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final scheduler = await ref.read(pipelineSchedulerProvider.future);
      await scheduler.runNow(schedule);
      if (!mounted) return;
      await scheduler.refresh();
      if (!mounted) return;
      await _load();
      if (!mounted) return;
      setState(() => _busy = false);
      _showSnack(
        _schedTr(
          context,
          'schedules.runNowQueued',
          'Запуск поставлен в очередь',
        ),
      );
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      _showSnack(
        _schedTr(
          context,
          'schedules.runNowError',
          'Не удалось запустить расписание: {error}',
          params: <String, String>{'error': '$error'},
        ),
      );
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(_schedTr(context, 'schedules.title', 'Расписания')),
        actions: <Widget>[
          IconButton(
            key: const ValueKey<String>('schedules-refresh'),
            tooltip: context.tr('common.retry'),
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1000),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
              children: <Widget>[
                Text(
                  _schedTr(context, 'schedules.title', 'Расписания'),
                  style: theme.textTheme.headlineSmall,
                ),
                const SizedBox(height: 4),
                Text(
                  _schedTr(
                    context,
                    'schedules.subtitle',
                    'Плановые запуски пайплайнов по cron',
                  ),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    FilledButton.icon(
                      key: const ValueKey<String>('schedules-create'),
                      onPressed: _busy || _loading ? null : () => _openEditor(),
                      icon: const Icon(Icons.add_alarm_outlined),
                      label: Text(
                        _schedTr(
                          context,
                          'schedules.create',
                          'Создать расписание',
                        ),
                      ),
                    ),
                    if (_pipelines.isEmpty)
                      Text(
                        _schedTr(
                          context,
                          'schedules.noPipelines',
                          'Сначала создайте пайплайн в разделе «Пайплайны».',
                        ),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.error,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                if (_loading)
                  Row(
                    children: <Widget>[
                      const Icon(Icons.hourglass_empty, size: 18),
                      const SizedBox(width: 8),
                      Text(context.tr('common.loading')),
                    ],
                  )
                else if (_error != null)
                  ErrorState(
                    message: _schedTr(
                      context,
                      'schedules.loadError',
                      'Не удалось загрузить расписания: {error}',
                      params: <String, String>{'error': '$_error'},
                    ),
                    onRetry: _load,
                  )
                else if (_schedules.isEmpty)
                  EmptyState(
                    icon: Icons.schedule_outlined,
                    title: _schedTr(
                      context,
                      'schedules.emptyTitle',
                      'Расписаний пока нет',
                    ),
                    message: _schedTr(
                      context,
                      'schedules.emptySubtitle',
                      'Создайте расписание, чтобы пайплайн запускался по cron.',
                    ),
                  )
                else
                  for (final schedule in _schedules)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: _ScheduleTile(
                        schedule: schedule,
                        pipelineName: _pipelineName(schedule.pipelineId),
                        busy: _busy,
                        onToggle: (value) => _toggleEnabled(schedule, value),
                        onRunNow: () => _runNow(schedule),
                        onEdit: () => _openEditor(schedule: schedule),
                        onDelete: () => _delete(schedule),
                      ),
                    ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _pipelineName(String pipelineId) {
    for (final pipeline in _pipelines) {
      if (pipeline.id == pipelineId) return pipeline.name;
    }
    return pipelineId;
  }
}

class _ScheduleTile extends StatelessWidget {
  const _ScheduleTile({
    required this.schedule,
    required this.pipelineName,
    required this.busy,
    required this.onToggle,
    required this.onRunNow,
    required this.onEdit,
    required this.onDelete,
  });

  final PipelineSchedule schedule;
  final String pipelineName;
  final bool busy;
  final ValueChanged<bool> onToggle;
  final VoidCallback onRunNow;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final nextRunAt = schedule.nextRunAt;
    final lastRunAt = schedule.lastRunAt;
    return Card(
      key: ValueKey<String>('schedule-card-${schedule.id}'),
      child: Padding(
        padding: const EdgeInsets.all(OmniSpace.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const Padding(
                  padding: EdgeInsets.only(top: 2),
                  child: Icon(Icons.schedule),
                ),
                const SizedBox(width: OmniSpace.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(schedule.name, style: theme.textTheme.titleMedium),
                      const SizedBox(height: 2),
                      Text(
                        _schedTr(
                          context,
                          'schedules.pipelineLabel',
                          'Пайплайн: {name}',
                          params: <String, String>{'name': pipelineName},
                        ),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      SelectableText(
                        schedule.cron,
                        style: theme.textTheme.labelLarge?.copyWith(
                          fontFamily: 'monospace',
                        ),
                      ),
                    ],
                  ),
                ),
                Switch(
                  key: ValueKey<String>('schedule-enabled-${schedule.id}'),
                  value: schedule.enabled,
                  onChanged: busy ? null : onToggle,
                ),
              ],
            ),
            const SizedBox(height: OmniSpace.xs),
            if (schedule.enabled && nextRunAt != null)
              Text(
                _schedTr(
                  context,
                  'schedules.nextRun',
                  'Следующий запуск: {date}',
                  params: <String, String>{
                    'date': _formatScheduleDate(nextRunAt),
                  },
                ),
                style: theme.textTheme.bodySmall,
              )
            else if (schedule.enabled)
              Text(
                _schedTr(
                  context,
                  'schedules.noNextRun',
                  'Ближайших запусков нет — проверьте cron',
                ),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              )
            else
              Text(
                _schedTr(context, 'schedules.disabled', 'Расписание выключено'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            if (lastRunAt != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  _schedTr(
                    context,
                    'schedules.lastRun',
                    'Последний запуск: {date}',
                    params: <String, String>{
                      'date': _formatScheduleDate(lastRunAt),
                    },
                  ),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            const SizedBox(height: OmniSpace.xs),
            Wrap(
              spacing: 4,
              runSpacing: 4,
              children: <Widget>[
                TextButton.icon(
                  key: ValueKey<String>('schedule-run-${schedule.id}'),
                  onPressed: busy ? null : onRunNow,
                  icon: const Icon(Icons.play_arrow_outlined),
                  label: Text(
                    _schedTr(context, 'schedules.runNow', 'Запустить сейчас'),
                  ),
                ),
                TextButton.icon(
                  key: ValueKey<String>('schedule-edit-${schedule.id}'),
                  onPressed: busy ? null : onEdit,
                  icon: const Icon(Icons.edit_outlined),
                  label: Text(context.tr('pipelines.edit')),
                ),
                TextButton.icon(
                  key: ValueKey<String>('schedule-delete-${schedule.id}'),
                  onPressed: busy ? null : onDelete,
                  icon: const Icon(Icons.delete_outline),
                  label: Text(context.tr('common.delete')),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ScheduleEditorDialog extends StatefulWidget {
  const _ScheduleEditorDialog({
    required this.pipelines,
    required this.now,
    this.initial,
  });

  final List<Pipeline> pipelines;
  final DateTime now;
  final PipelineSchedule? initial;

  @override
  State<_ScheduleEditorDialog> createState() => _ScheduleEditorDialogState();
}

class _ScheduleEditorDialogState extends State<_ScheduleEditorDialog> {
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _cronController = TextEditingController();
  final TextEditingController _inputsController = TextEditingController();
  final TextEditingController _outputDirController = TextEditingController();

  String? _pipelineId;
  bool _enabled = true;
  String? _cronError;
  String? _nameError;
  String? _inputsError;
  String? _outputDirError;
  String? _pipelineError;
  final bool _busy = false;

  @override
  void initState() {
    super.initState();
    final initial = widget.initial;
    if (initial != null) {
      _pipelineId = initial.pipelineId;
      _enabled = initial.enabled;
      _nameController.text = initial.name;
      _cronController.text = initial.cron;
      _inputsController.text = initial.inputs.join('\n');
      _outputDirController.text = initial.outputDir;
    } else if (widget.pipelines.isNotEmpty) {
      _pipelineId = widget.pipelines.first.id;
      _nameController.text = widget.pipelines.first.name;
    }
    if (initial != null) _validateCron();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _cronController.dispose();
    _inputsController.dispose();
    _outputDirController.dispose();
    super.dispose();
  }

  String? _cronErrorMessage() {
    final raw = _cronController.text.trim();
    try {
      CronSchedule.parse(raw);
      return null;
    } on FormatException catch (error) {
      return error.message;
    }
  }

  DateTime? _nextPreview() {
    try {
      return CronSchedule.parse(_cronController.text).tryNextAfter(widget.now);
    } on FormatException {
      return null;
    }
  }

  void _validateCron() {
    if (_cronController.text.trim().isEmpty) {
      _cronError = null;
      return;
    }
    _cronError = _cronErrorMessage();
  }

  Future<void> _pickFiles() async {
    try {
      final selected = await FilePicker.pickFiles();
      if (!mounted) return;
      final paths = selected
          .map((file) => file.path?.trim() ?? '')
          .where((path) => path.isNotEmpty)
          .toList(growable: false);
      if (paths.isEmpty) return;
      final existing = _inputsController.text
          .split(RegExp(r'\r?\n'))
          .map((line) => line.trim())
          .where((line) => line.isNotEmpty)
          .toList();
      for (final path in paths) {
        if (!existing.contains(path)) existing.add(path);
      }
      setState(() {
        _inputsController.text = existing.join('\n');
        _inputsError = null;
      });
    } on Object catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..removeCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              _schedTr(
                context,
                'pipelines.run.pickFilesError',
                'Не удалось выбрать файлы: {error}',
                params: <String, String>{'error': '$error'},
              ),
            ),
          ),
        );
    }
  }

  Future<void> _pickOutputDir() async {
    try {
      final uri = await FilePicker.pickDirectory();
      if (!mounted || uri == null) return;
      if (uri.scheme != 'file') {
        ScaffoldMessenger.of(context)
          ..removeCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(
                _schedTr(
                  context,
                  'pipelines.run.dirSchemeError',
                  'Выберите локальную папку (схема file:// не поддерживается).',
                ),
              ),
            ),
          );
        return;
      }
      setState(() {
        _outputDirController.text = uri.toFilePath();
        _outputDirError = null;
      });
    } on Object catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..removeCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              _schedTr(
                context,
                'pipelines.run.pickDirError',
                'Не удалось выбрать папку: {error}',
                params: <String, String>{'error': '$error'},
              ),
            ),
          ),
        );
    }
  }

  void _submit() {
    if (_busy) return;
    final name = _nameController.text.trim();
    final cronText = _cronController.text.trim();
    final inputs = _inputsController.text
        .split(RegExp(r'\r?\n'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList(growable: false);
    final outputDir = _outputDirController.text.trim();
    final pipelineId = _pipelineId;

    CronSchedule? parsedCron;
    String? cronError;
    try {
      parsedCron = CronSchedule.parse(cronText);
    } on FormatException catch (error) {
      cronError = error.message;
    }
    DateTime? nextRunAt;
    if (cronError == null && parsedCron != null && _enabled) {
      nextRunAt = parsedCron.tryNextAfter(widget.now);
      if (nextRunAt == null) {
        cronError = 'Ближайших запусков нет — проверьте день месяца и месяц.';
      }
    }

    setState(() {
      _nameError = name.isEmpty
          ? _schedTr(
              context,
              'schedules.editor.needName',
              'Укажите название расписания.',
            )
          : (name.length > PipelineScheduleStore.maxNameLength
                ? 'Название длиннее ${PipelineScheduleStore.maxNameLength} символов.'
                : null);
      _pipelineError = pipelineId == null || pipelineId.isEmpty
          ? _schedTr(
              context,
              'schedules.editor.needPipeline',
              'Выберите пайплайн.',
            )
          : null;
      _cronError = cronError;
      _inputsError = inputs.isEmpty
          ? _schedTr(
              context,
              'schedules.editor.needInputs',
              'Добавьте хотя бы один входной файл.',
            )
          : null;
      _outputDirError = outputDir.isEmpty
          ? _schedTr(
              context,
              'pipelines.run.needOutputDir',
              'Укажите папку результатов.',
            )
          : null;
    });
    if (_nameError != null ||
        _pipelineError != null ||
        _cronError != null ||
        _inputsError != null ||
        _outputDirError != null) {
      return;
    }

    final initial = widget.initial;
    final schedule = PipelineSchedule(
      id: initial?.id ?? const Uuid().v4(),
      name: name,
      pipelineId: pipelineId!,
      cron: cronText,
      enabled: _enabled,
      createdAt: initial?.createdAt ?? widget.now,
      lastRunAt: initial?.lastRunAt,
      nextRunAt: _enabled ? nextRunAt : null,
      inputs: List<String>.unmodifiable(inputs),
      outputDir: outputDir,
    );
    Navigator.of(context).pop<PipelineSchedule>(schedule);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isNew = widget.initial == null;
    final cronText = _cronController.text.trim();
    final preview = _nextPreview();
    final showPreview = _cronError == null && preview != null;
    final showNoRun = cronText.isNotEmpty && !showPreview;
    final hasPipelines = widget.pipelines.isNotEmpty;
    return AlertDialog(
      title: Text(
        isNew
            ? _schedTr(context, 'schedules.editor.titleNew', 'Новое расписание')
            : _schedTr(
                context,
                'schedules.editor.titleEdit',
                'Редактирование расписания',
              ),
      ),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              if (!hasPipelines)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(
                    _schedTr(
                      context,
                      'schedules.noPipelines',
                      'Сначала создайте пайплайн в разделе «Пайплайны».',
                    ),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                ),
              DropdownButtonFormField<String>(
                key: const ValueKey<String>('schedule-editor-pipeline'),
                initialValue: _pipelineId,
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: _schedTr(
                    context,
                    'schedules.editor.pipeline',
                    'Пайплайн',
                  ),
                  errorText: _pipelineError,
                  border: const OutlineInputBorder(),
                  isDense: true,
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
                onChanged: _busy || !hasPipelines
                    ? null
                    : (value) {
                        setState(() {
                          _pipelineId = value;
                          _pipelineError = null;
                          if (_nameController.text.trim().isEmpty) {
                            for (final pipeline in widget.pipelines) {
                              if (pipeline.id == value) {
                                _nameController.text = pipeline.name;
                                break;
                              }
                            }
                          }
                        });
                      },
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey<String>('schedule-editor-name'),
                controller: _nameController,
                enabled: !_busy,
                decoration: InputDecoration(
                  labelText: _schedTr(
                    context,
                    'schedules.editor.name',
                    'Название расписания',
                  ),
                  errorText: _nameError,
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
                onChanged: (_) {
                  if (_nameError != null) setState(() => _nameError = null);
                },
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey<String>('schedule-editor-cron'),
                controller: _cronController,
                enabled: !_busy,
                style: const TextStyle(fontFamily: 'monospace'),
                decoration: InputDecoration(
                  labelText: _schedTr(
                    context,
                    'schedules.editor.cron',
                    'Расписание cron',
                  ),
                  helperText: _schedTr(
                    context,
                    'schedules.editor.cronHint',
                    'минута час день_месяца месяц день_недели',
                  ),
                  errorText: _cronError,
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
                onChanged: (_) {
                  setState(_validateCron);
                },
              ),
              const SizedBox(height: 8),
              if (showPreview || showNoRun)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(
                    showPreview
                        ? _schedTr(
                            context,
                            'schedules.editor.cronPreview',
                            'Следующий запуск: {date}',
                            params: <String, String>{
                              'date': _formatScheduleDate(preview),
                            },
                          )
                        : _schedTr(
                            context,
                            'schedules.editor.cronNoRun',
                            'Ближайших запусков нет (проверьте cron)',
                          ),
                    key: const ValueKey<String>('schedule-editor-preview'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: showPreview
                          ? theme.colorScheme.onSurfaceVariant
                          : theme.colorScheme.error,
                    ),
                  ),
                ),
              TextField(
                key: const ValueKey<String>('schedule-editor-inputs'),
                controller: _inputsController,
                enabled: !_busy,
                minLines: 2,
                maxLines: 5,
                decoration: InputDecoration(
                  labelText: _schedTr(
                    context,
                    'schedules.editor.inputs',
                    'Входные файлы (по одному в строке)',
                  ),
                  errorText: _inputsError,
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
                onChanged: (_) {
                  if (_inputsError != null) setState(() => _inputsError = null);
                },
              ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  key: const ValueKey<String>('schedule-editor-add-files'),
                  onPressed: _busy ? null : _pickFiles,
                  icon: const Icon(Icons.add),
                  label: Text(
                    _schedTr(
                      context,
                      'pipelines.run.addFiles',
                      'Добавить файлы…',
                    ),
                  ),
                ),
              ),
              TextField(
                key: const ValueKey<String>('schedule-editor-output-dir'),
                controller: _outputDirController,
                enabled: !_busy,
                decoration: InputDecoration(
                  labelText: context.tr('pipelines.run.outputDir'),
                  errorText: _outputDirError,
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
                onChanged: (_) {
                  if (_outputDirError != null) {
                    setState(() => _outputDirError = null);
                  }
                },
              ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: _busy ? null : _pickOutputDir,
                  icon: const Icon(Icons.folder_open_outlined),
                  label: Text(context.tr('pipelines.run.chooseDir')),
                ),
              ),
              SwitchListTile(
                key: const ValueKey<String>('schedule-editor-enabled'),
                contentPadding: EdgeInsets.zero,
                title: Text(
                  _schedTr(context, 'schedules.editor.enabled', 'Включено'),
                ),
                value: _enabled,
                onChanged: _busy
                    ? null
                    : (value) => setState(() => _enabled = value),
              ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: _busy
              ? null
              : () => Navigator.of(context).pop<PipelineSchedule>(),
          child: Text(context.tr('common.cancel')),
        ),
        FilledButton(
          key: const ValueKey<String>('schedule-editor-save'),
          onPressed: _busy || !hasPipelines ? null : _submit,
          child: Text(context.tr('common.save')),
        ),
      ],
    );
  }
}
