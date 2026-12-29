import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/pipeline/pipeline_catalog.dart';
import '../../core/pipeline/pipeline_templates.dart';
import '../../core/pipeline/pipeline_validator.dart';
import '../../core/providers.dart';
import '../../core/storage/app_database.dart';
import '../../engines/task_pipeline.dart';
import '../shell/shell_tab_provider.dart';
import 'pipeline_run_dialog.dart';

const double _nodeWidth = 210;
const double _nodeHeight = 100;
const double _canvasPad = 20;

/// Редактор графа пайплайна: свойства, визуальная схема узлов и рёбер,
/// динамическая форма параметров операции и валидация через
/// [PipelineValidator].
class PipelineEditorScreen extends ConsumerStatefulWidget {
  const PipelineEditorScreen({
    super.key,
    this.pipeline,
    this.template,
    this.initialRunFiles = const <String>[],
    this.initialRunOutputDir,
  });

  /// Сохранённый пайплайн для редактирования.
  final Pipeline? pipeline;

  /// Шаблон, из которого создаётся новый пайплайн.
  final PipelineTemplate? template;

  /// Предзаполненные файлы и каталог результатов для запуска из редактора.
  final List<String> initialRunFiles;
  final String? initialRunOutputDir;

  @override
  ConsumerState<PipelineEditorScreen> createState() =>
      _PipelineEditorScreenState();
}

class _PipelineEditorScreenState extends ConsumerState<PipelineEditorScreen> {
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _descriptionController = TextEditingController();
  final Uuid _uuid = const Uuid();

  late String _pipelineId;
  late PipelineGraph _graph;
  Map<String, Offset> _positions = <String, Offset>{};
  String? _selectedNodeId;
  List<String> _errors = const <String>[];
  bool _favorite = false;
  bool _dirty = false;
  bool _busy = false;
  int _version = 1;
  String? _decodeError;

  bool get _isNew => widget.pipeline == null;

  @override
  void initState() {
    super.initState();
    final existing = widget.pipeline;
    final template = widget.template;
    if (existing != null) {
      _pipelineId = existing.id;
      _version = existing.version;
      _favorite = existing.isFavorite;
      _nameController.text = existing.name;
      _descriptionController.text = existing.description;
      try {
        _graph = PipelineGraph.decode(existing.graphJson);
      } on Object catch (error) {
        _decodeError = error is FormatException ? error.message : '$error';
        _graph = const PipelineGraph(nodes: <PipelineNode>[]);
      }
      _dirty = false;
    } else if (template != null) {
      _pipelineId = _uuid.v4();
      _nameController.text = template.name;
      _descriptionController.text = template.description;
      _graph = template.graph;
      _dirty = true;
    } else {
      _pipelineId = _uuid.v4();
      _graph = const PipelineGraph(
        nodes: <PipelineNode>[
          PipelineNode(
            id: 'input',
            type: PipelineNodeTypes.input,
            operation: 'input.files',
          ),
          PipelineNode(
            id: 'save',
            type: PipelineNodeTypes.output,
            operation: 'output.save',
          ),
        ],
        edges: <PipelineEdge>[PipelineEdge(from: 'input', to: 'save')],
      );
      _dirty = true;
    }
    _positions = _computeLayout(_graph);
  }

  @override
  void dispose() {
    _nameController.dispose();
    _descriptionController.dispose();
    super.dispose();
  }

  PipelineNode? get _selectedNode {
    final id = _selectedNodeId;
    if (id == null) return null;
    for (final node in _graph.nodes) {
      if (node.id == id) return node;
    }
    return null;
  }

  Map<String, Offset> _computeLayout(PipelineGraph graph) {
    const double dx = 240;
    const double dy = 124;
    final nodesById = <String, PipelineNode>{
      for (final node in graph.nodes) node.id: node,
    };
    final layers = <String, int>{};
    int layerOf(String id, Set<String> stack) {
      final cached = layers[id];
      if (cached != null) return cached;
      if (!stack.add(id)) return 0;
      var value = 0;
      for (final edge in graph.edges) {
        if (edge.to != id || !nodesById.containsKey(edge.from)) continue;
        final candidate = layerOf(edge.from, stack) + 1;
        if (candidate > value) value = candidate;
      }
      stack.remove(id);
      layers[id] = value;
      return value;
    }

    for (final node in graph.nodes) {
      layerOf(node.id, <String>{});
    }
    final rows = <int, int>{};
    final result = <String, Offset>{};
    for (final node in graph.nodes) {
      final layer = layers[node.id] ?? 0;
      final row = rows[layer] ?? 0;
      rows[layer] = row + 1;
      result[node.id] = Offset(_canvasPad + layer * dx, _canvasPad + row * dy);
    }
    return result;
  }

  Size _canvasSize() {
    var maxX = 0.0;
    var maxY = 0.0;
    for (final node in _graph.nodes) {
      final pos = _positions[node.id] ?? Offset.zero;
      if (pos.dx > maxX) maxX = pos.dx;
      if (pos.dy > maxY) maxY = pos.dy;
    }
    return Size(
      math.max(320, maxX + _nodeWidth + _canvasPad * 2),
      math.max(160, maxY + _nodeHeight + _canvasPad * 2),
    );
  }

  void _showSnack(String message, {SnackBarAction? action}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message), action: action));
  }

  void _openJobs() {
    final tabController = ref.read(selectedTabProvider.notifier);
    Navigator.of(context).popUntil((route) => route.isFirst);
    tabController.select(2);
  }

  List<String> _validateGraph() {
    final errors = PipelineValidator.validate(_graph);
    if (mounted) {
      setState(() {
        _errors = errors;
        if (_decodeError != null) _decodeError = null;
      });
    }
    return errors;
  }

  void _check() {
    final errors = _validateGraph();
    if (errors.isEmpty) {
      _showSnack(context.tr('pipelines.editor.graphValid'));
    } else {
      _showSnack(context.tr('pipelines.editor.graphErrors'));
    }
  }

  Future<void> _save() async {
    if (_busy) return;
    final l10n = AppLocalizations.of(context);
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      _showSnack(l10n.tr('pipelines.editor.nameRequired'));
      return;
    }
    final errors = PipelineValidator.validate(_graph);
    setState(() => _errors = errors);
    if (errors.isNotEmpty) {
      _showSnack(l10n.tr('pipelines.editor.saveInvalid'));
      return;
    }
    setState(() => _busy = true);
    try {
      final db = await ref.read(databaseProvider.future);
      final nextVersion = _isNew ? _version : _version + 1;
      await db.savePipeline(
        id: _pipelineId,
        name: name,
        description: _descriptionController.text.trim(),
        graphJson: _graph.encode(),
        isFavorite: _favorite,
        version: nextVersion,
      );
      final original = widget.pipeline;
      if (original != null && original.isFavorite != _favorite) {
        await db.setPipelineFavorite(_pipelineId, _favorite);
      }
      if (!mounted) return;
      _dirty = false;
      Navigator.of(context).pop(true);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      _showSnack(
        l10n.tr(
          'pipelines.saveError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _run() async {
    if (_busy) return;
    final l10n = AppLocalizations.of(context);
    final errors = _validateGraph();
    if (errors.isNotEmpty) {
      _showSnack(l10n.tr('pipelines.editor.saveInvalid'));
      return;
    }
    if (_isNew || _dirty) {
      _showSnack(l10n.tr('pipelines.editor.needSave'));
      return;
    }
    final jobId = await showPipelineRunDialog(
      context,
      pipelineId: _pipelineId,
      pipelineName: _nameController.text.trim(),
      initialFiles: widget.initialRunFiles,
      initialOutputDir: widget.initialRunOutputDir,
    );
    if (!mounted || jobId == null) return;
    _showSnack(
      l10n.tr('pipelines.run.queued', params: <String, String>{'id': jobId}),
      action: SnackBarAction(
        label: l10n.tr('pipelines.openJobs'),
        onPressed: _openJobs,
      ),
    );
  }

  Future<void> _addNode() async {
    final node = await showDialog<PipelineNode>(
      context: context,
      builder: (_) => _AddNodeDialog(
        existingIds: <String>{for (final n in _graph.nodes) n.id},
      ),
    );
    if (node == null || !mounted) return;
    setState(() {
      _graph = PipelineGraph(
        nodes: <PipelineNode>[..._graph.nodes, node],
        edges: _graph.edges,
      );
      _positions = _computeLayout(_graph);
      _selectedNodeId = node.id;
      _errors = const <String>[];
      _dirty = true;
    });
    _showSnack(context.tr('pipelines.editor.nodeAdded'));
  }

  Future<void> _addEdge() async {
    if (_graph.nodes.length < 2) {
      _showSnack(context.tr('pipelines.editor.edgeNeedTwoNodes'));
      return;
    }
    final edge = await showDialog<PipelineEdge>(
      context: context,
      builder: (_) => _AddEdgeDialog(nodes: _graph.nodes, edges: _graph.edges),
    );
    if (edge == null || !mounted) return;
    setState(() {
      _graph = PipelineGraph(
        nodes: _graph.nodes,
        edges: <PipelineEdge>[..._graph.edges, edge],
      );
      _errors = const <String>[];
      _dirty = true;
    });
    _showSnack(context.tr('pipelines.editor.edgeAdded'));
  }

  bool _sameEdge(PipelineEdge a, PipelineEdge b) {
    final left = (a.condition ?? '').trim().toLowerCase();
    final right = (b.condition ?? '').trim().toLowerCase();
    return a.from == b.from && a.to == b.to && left == right;
  }

  void _removeEdge(PipelineEdge edge) {
    setState(() {
      _graph = PipelineGraph(
        nodes: _graph.nodes,
        edges: _graph.edges
            .where((item) => !_sameEdge(item, edge))
            .toList(growable: false),
      );
      _errors = const <String>[];
      _dirty = true;
    });
  }

  Future<void> _deleteSelectedNode() async {
    final id = _selectedNodeId;
    if (id == null) return;
    final l10n = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.tr('pipelines.editor.deleteNodeTitle')),
        content: Text(
          l10n.tr(
            'pipelines.editor.deleteNodeMessage',
            params: <String, String>{'id': id},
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
    setState(() {
      _graph = PipelineGraph(
        nodes: _graph.nodes
            .where((node) => node.id != id)
            .toList(growable: false),
        edges: _graph.edges
            .where((edge) => edge.from != id && edge.to != id)
            .toList(growable: false),
      );
      _positions = _computeLayout(_graph);
      _selectedNodeId = null;
      _errors = const <String>[];
      _dirty = true;
    });
    _showSnack(context.tr('pipelines.editor.nodeDeleted'));
  }

  void _setParam(String nodeId, String key, Object? value) {
    final updated = <PipelineNode>[];
    for (final node in _graph.nodes) {
      if (node.id != nodeId) {
        updated.add(node);
        continue;
      }
      final params = Map<String, Object?>.of(node.params);
      if (value == null) {
        params.remove(key);
      } else {
        params[key] = value;
      }
      updated.add(
        PipelineNode(
          id: node.id,
          type: node.type,
          operation: node.operation,
          params: params,
        ),
      );
    }
    setState(() {
      _graph = PipelineGraph(nodes: updated, edges: _graph.edges);
      _errors = const <String>[];
      _dirty = true;
    });
  }

  void _applyParams() {
    final errors = PipelineValidator.validate(_graph);
    setState(() => _errors = errors);
    _showSnack(
      context.tr(
        errors.isEmpty
            ? 'pipelines.editor.applied'
            : 'pipelines.editor.graphErrors',
      ),
    );
  }

  Future<void> _onWillPop(Object? result) async {
    if (!mounted || _busy) return;
    if (!_dirty) {
      Navigator.of(context).pop(result);
      return;
    }
    final l10n = AppLocalizations.of(context);
    final choice = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.tr('pipelines.editor.unsavedTitle')),
        content: Text(l10n.tr('pipelines.editor.unsavedBody')),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(l10n.tr('common.cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop('discard'),
            child: Text(l10n.tr('pipelines.editor.discard')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop('save'),
            child: Text(l10n.tr('pipelines.editor.save')),
          ),
        ],
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'discard') {
      _dirty = false;
      Navigator.of(context).pop();
    } else if (choice == 'save') {
      await _save();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final canvas = _canvasSize();
    final selectedNode = _selectedNode;

    return PopScope<Object?>(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        _onWillPop(result);
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            l10n.tr(
              _isNew
                  ? 'pipelines.editor.newTitle'
                  : 'pipelines.editor.editTitle',
            ),
          ),
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1100),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
                children: <Widget>[
                  if (_decodeError != null) ...<Widget>[
                    Card(
                      color: theme.colorScheme.errorContainer,
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(
                          l10n.tr(
                            'pipelines.editor.graphDecodeError',
                            params: <String, String>{
                              'error': _decodeError ?? '',
                            },
                          ),
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onErrorContainer,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          TextField(
                            controller: _nameController,
                            enabled: !_busy,
                            decoration: InputDecoration(
                              labelText: l10n.tr('pipelines.editor.name'),
                              isDense: true,
                              border: const OutlineInputBorder(),
                            ),
                            onChanged: (_) => _dirty = true,
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _descriptionController,
                            enabled: !_busy,
                            maxLines: 2,
                            decoration: InputDecoration(
                              labelText: l10n.tr(
                                'pipelines.editor.description',
                              ),
                              isDense: true,
                              border: const OutlineInputBorder(),
                            ),
                            onChanged: (_) => _dirty = true,
                          ),
                          const SizedBox(height: 8),
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(l10n.tr('pipelines.editor.favorite')),
                            value: _favorite,
                            onChanged: _busy
                                ? null
                                : (value) => setState(() {
                                    _favorite = value;
                                    _dirty = true;
                                  }),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: <Widget>[
                              FilledButton.icon(
                                onPressed: _busy ? null : _save,
                                icon: const Icon(Icons.save_outlined),
                                label: Text(l10n.tr('pipelines.editor.save')),
                              ),
                              OutlinedButton.icon(
                                onPressed: _busy ? null : _check,
                                icon: const Icon(Icons.fact_check_outlined),
                                label: Text(l10n.tr('pipelines.editor.check')),
                              ),
                              OutlinedButton.icon(
                                onPressed: _busy ? null : _run,
                                icon: const Icon(Icons.play_arrow_outlined),
                                label: Text(l10n.tr('pipelines.editor.run')),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: <Widget>[
                              Text(
                                l10n.tr(
                                  'pipelines.editor.nodes',
                                  params: <String, String>{
                                    'count': '${_graph.nodes.length}',
                                  },
                                ),
                                style: theme.textTheme.titleMedium,
                              ),
                              OutlinedButton.icon(
                                onPressed: _busy ? null : _addNode,
                                icon: const Icon(Icons.add_box_outlined),
                                label: Text(
                                  l10n.tr('pipelines.editor.addNode'),
                                ),
                              ),
                              OutlinedButton.icon(
                                onPressed: _busy ? null : _addEdge,
                                icon: const Icon(Icons.timeline),
                                label: Text(
                                  l10n.tr('pipelines.editor.addEdge'),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(
                            l10n.tr('pipelines.editor.canvasHint'),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 8),
                          SizedBox(
                            height: canvas.height,
                            child: SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: SizedBox(
                                width: canvas.width,
                                height: canvas.height,
                                child: Stack(
                                  children: <Widget>[
                                    Positioned.fill(
                                      child: CustomPaint(
                                        painter: _PipelineEdgesPainter(
                                          edges: _graph.edges,
                                          positions: _positions,
                                          color: theme.colorScheme.outline,
                                          labelStyle:
                                              theme.textTheme.labelSmall ??
                                              const TextStyle(fontSize: 11),
                                        ),
                                      ),
                                    ),
                                    for (final node in _graph.nodes)
                                      _buildNodeCard(node, l10n, theme),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (_errors.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 12),
                    Card(
                      color: theme.colorScheme.errorContainer,
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              l10n.tr('pipelines.editor.graphErrors'),
                              style: theme.textTheme.titleSmall?.copyWith(
                                color: theme.colorScheme.onErrorContainer,
                              ),
                            ),
                            const SizedBox(height: 6),
                            for (final error in _errors)
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 2,
                                ),
                                child: Text(
                                  error,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: theme.colorScheme.onErrorContainer,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  _buildInspector(l10n, theme, selectedNode),
                  const SizedBox(height: 12),
                  _buildEdgesCard(l10n, theme),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildNodeCard(
    PipelineNode node,
    AppLocalizations l10n,
    ThemeData theme,
  ) {
    final position =
        _positions[node.id] ?? const Offset(_canvasPad, _canvasPad);
    final selected = node.id == _selectedNodeId;
    final operation = PipelineCatalog.operationById(node.operation);
    return Positioned(
      left: position.dx,
      top: position.dy,
      width: _nodeWidth,
      height: _nodeHeight,
      child: GestureDetector(
        key: ValueKey<String>('pipeline-node-${node.id}'),
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() => _selectedNodeId = node.id),
        onPanUpdate: _busy
            ? null
            : (details) => setState(() {
                final current =
                    _positions[node.id] ?? const Offset(_canvasPad, _canvasPad);
                _positions[node.id] = Offset(
                  (current.dx + details.delta.dx).clamp(0.0, 4000.0),
                  (current.dy + details.delta.dy).clamp(0.0, 4000.0),
                );
              }),
        child: Material(
          color: selected
              ? theme.colorScheme.primaryContainer
              : theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
          elevation: selected ? 3 : 1,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Icon(
                      _iconForType(node.type),
                      size: 18,
                      color: selected
                          ? theme.colorScheme.onPrimaryContainer
                          : theme.colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        node.id,
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: selected
                              ? theme.colorScheme.onPrimaryContainer
                              : null,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  operation?.title ?? node.operation,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: selected
                        ? theme.colorScheme.onPrimaryContainer
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  l10n.tr(
                    'pipelines.editor.nodeParamsCount',
                    params: <String, String>{'count': '${node.params.length}'},
                  ),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: selected
                        ? theme.colorScheme.onPrimaryContainer
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildInspector(
    AppLocalizations l10n,
    ThemeData theme,
    PipelineNode? node,
  ) {
    if (node == null) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                l10n.tr('pipelines.editor.inspector'),
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              Text(
                l10n.tr('pipelines.editor.noSelection'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }
    final operation = PipelineCatalog.operationById(node.operation);
    final typeSpec = PipelineCatalog.nodeTypeById(node.type);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              l10n.tr('pipelines.editor.inspector'),
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            Text(
              '${node.id} · ${operation?.title ?? node.operation}',
              style: theme.textTheme.titleSmall,
            ),
            if (typeSpec != null || operation != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  <String>[
                    if (typeSpec != null) typeSpec.title,
                    if (operation != null) operation.description,
                  ].join(' — '),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            const SizedBox(height: 12),
            if (operation == null || operation.params.isEmpty)
              Text(
                l10n.tr('pipelines.editor.noParams'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              )
            else
              for (final spec in operation.params)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: _buildParamField(node, spec, l10n, theme),
                ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                FilledButton.icon(
                  onPressed: _busy ? null : _applyParams,
                  icon: const Icon(Icons.check),
                  label: Text(l10n.tr('pipelines.editor.apply')),
                ),
                OutlinedButton.icon(
                  onPressed: _busy ? null : _deleteSelectedNode,
                  icon: const Icon(Icons.delete_outline),
                  label: Text(l10n.tr('pipelines.editor.deleteNode')),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _helperText(PipelineParamSpec spec, AppLocalizations l10n) {
    final parts = <String>[];
    if (spec.description.trim().isNotEmpty) parts.add(spec.description.trim());
    if (spec.min != null || spec.max != null) {
      parts.add(
        l10n.tr(
          'pipelines.editor.paramRange',
          params: <String, String>{
            'min': spec.min != null ? '${spec.min}' : '—',
            'max': spec.max != null ? '${spec.max}' : '—',
          },
        ),
      );
    }
    if (spec.required) parts.add(l10n.tr('pipelines.editor.paramRequired'));
    if (spec.secret) parts.add(l10n.tr('pipelines.editor.paramSecret'));
    return parts.join(' · ');
  }

  Widget _buildParamField(
    PipelineNode node,
    PipelineParamSpec spec,
    AppLocalizations l10n,
    ThemeData theme,
  ) {
    final raw = node.params[spec.key];
    final label = spec.label;
    final helper = _helperText(spec, l10n);
    final fieldKey = ValueKey<String>('param-${node.id}-${spec.key}');

    switch (spec.kind) {
      case PipelineParamKind.string:
      case PipelineParamKind.multiline:
        return TextFormField(
          key: fieldKey,
          initialValue: raw == null ? '' : '$raw',
          enabled: !_busy,
          obscureText: spec.secret,
          enableSuggestions: !spec.secret,
          autocorrect: !spec.secret,
          maxLines: spec.kind == PipelineParamKind.multiline && !spec.secret
              ? 3
              : 1,
          decoration: InputDecoration(
            labelText: label,
            helperText: helper.isEmpty ? null : helper,
            helperMaxLines: 3,
            isDense: true,
            border: const OutlineInputBorder(),
          ),
          onChanged: (value) =>
              _setParam(node.id, spec.key, value.trim().isEmpty ? null : value),
        );
      case PipelineParamKind.integer:
        final initial = raw is num && raw.isFinite
            ? (raw == raw.roundToDouble() ? '${raw.toInt()}' : '$raw')
            : (raw == null ? '' : '$raw');
        return TextFormField(
          key: fieldKey,
          initialValue: initial,
          enabled: !_busy,
          keyboardType: const TextInputType.numberWithOptions(signed: true),
          decoration: InputDecoration(
            labelText: label,
            helperText: helper.isEmpty ? null : helper,
            helperMaxLines: 3,
            isDense: true,
            border: const OutlineInputBorder(),
          ),
          onChanged: (value) {
            final trimmed = value.trim();
            if (trimmed.isEmpty) {
              _setParam(node.id, spec.key, null);
              return;
            }
            final parsed = int.tryParse(trimmed);
            _setParam(node.id, spec.key, parsed ?? trimmed);
          },
        );
      case PipelineParamKind.number:
        final initial = raw is num && raw.isFinite
            ? '$raw'
            : (raw == null ? '' : '$raw');
        return TextFormField(
          key: fieldKey,
          initialValue: initial,
          enabled: !_busy,
          keyboardType: const TextInputType.numberWithOptions(
            signed: true,
            decimal: true,
          ),
          decoration: InputDecoration(
            labelText: label,
            helperText: helper.isEmpty ? null : helper,
            helperMaxLines: 3,
            isDense: true,
            border: const OutlineInputBorder(),
          ),
          onChanged: (value) {
            final trimmed = value.trim();
            if (trimmed.isEmpty) {
              _setParam(node.id, spec.key, null);
              return;
            }
            final parsed = double.tryParse(trimmed.replaceAll(',', '.'));
            _setParam(node.id, spec.key, parsed ?? trimmed);
          },
        );
      case PipelineParamKind.boolean:
        final value = raw is bool
            ? raw
            : (spec.defaultValue is bool ? spec.defaultValue! as bool : false);
        return SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(label),
          subtitle: helper.isEmpty ? null : Text(helper),
          value: value,
          onChanged: _busy
              ? null
              : (next) => _setParam(node.id, spec.key, next),
        );
      case PipelineParamKind.enumeration:
        final options = spec.options;
        final current =
            raw is String && options.any((option) => option.value == raw)
            ? raw
            : null;
        return DropdownButtonFormField<String>(
          key: ValueKey<String>('$fieldKey-${current ?? ''}-${options.length}'),
          initialValue: current,
          isExpanded: true,
          hint: Text(l10n.tr('pipelines.editor.paramUnset')),
          decoration: InputDecoration(
            labelText: label,
            helperText: helper.isEmpty ? null : helper,
            helperMaxLines: 3,
            isDense: true,
            border: const OutlineInputBorder(),
          ),
          items: <DropdownMenuItem<String>>[
            if (!spec.required)
              DropdownMenuItem<String>(
                value: '',
                child: Text(
                  l10n.tr('pipelines.editor.paramDefault'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            for (final option in options)
              DropdownMenuItem<String>(
                value: option.value,
                child: Text(
                  option.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: _busy
              ? null
              : (value) => _setParam(
                  node.id,
                  spec.key,
                  (value == null || value.isEmpty) ? null : value,
                ),
        );
    }
  }

  Widget _buildEdgesCard(AppLocalizations l10n, ThemeData theme) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              l10n.tr(
                'pipelines.editor.edges',
                params: <String, String>{'count': '${_graph.edges.length}'},
              ),
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            if (_graph.edges.isEmpty)
              Text(
                l10n.tr('pipelines.editor.noEdges'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              )
            else
              for (final edge in _graph.edges)
                Row(
                  children: <Widget>[
                    Icon(
                      Icons.arrow_forward,
                      size: 16,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _edgeText(edge, l10n),
                        style: theme.textTheme.bodyMedium,
                      ),
                    ),
                    IconButton(
                      tooltip: l10n.tr('pipelines.editor.edgeRemove'),
                      icon: const Icon(Icons.link_off),
                      onPressed: _busy ? null : () => _removeEdge(edge),
                    ),
                  ],
                ),
          ],
        ),
      ),
    );
  }

  String _edgeText(PipelineEdge edge, AppLocalizations l10n) {
    final condition = edge.condition?.trim() ?? '';
    final label = condition.isEmpty
        ? l10n.tr('pipelines.editor.edgeLabelNone')
        : condition;
    return '${edge.from} → ${edge.to} ($label)';
  }

  static IconData _iconForType(String type) {
    switch (type) {
      case PipelineNodeTypes.input:
        return Icons.login;
      case PipelineNodeTypes.transform:
        return Icons.build_outlined;
      case PipelineNodeTypes.intelligent:
        return Icons.auto_awesome_outlined;
      case PipelineNodeTypes.condition:
        return Icons.call_split;
      case PipelineNodeTypes.output:
        return Icons.save_outlined;
      default:
        return Icons.circle_outlined;
    }
  }
}

class _PipelineEdgesPainter extends CustomPainter {
  const _PipelineEdgesPainter({
    required this.edges,
    required this.positions,
    required this.color,
    required this.labelStyle,
  });

  final List<PipelineEdge> edges;
  final Map<String, Offset> positions;
  final Color color;
  final TextStyle labelStyle;

  @override
  void paint(Canvas canvas, Size size) {
    final linePaint = Paint()
      ..color = color
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;
    final arrowPaint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    for (final edge in edges) {
      final from = positions[edge.from];
      final to = positions[edge.to];
      if (from == null || to == null) continue;
      final start = Offset(from.dx + _nodeWidth, from.dy + _nodeHeight / 2);
      final end = Offset(to.dx, to.dy + _nodeHeight / 2);
      canvas.drawLine(start, end, linePaint);
      final angle = math.atan2(end.dy - start.dy, end.dx - start.dx);
      const arrowLength = 10.0;
      const arrowAngle = math.pi / 7;
      final left =
          end -
          Offset(math.cos(angle - arrowAngle), math.sin(angle - arrowAngle)) *
              arrowLength;
      final right =
          end -
          Offset(math.cos(angle + arrowAngle), math.sin(angle + arrowAngle)) *
              arrowLength;
      final arrow = Path()
        ..moveTo(end.dx, end.dy)
        ..lineTo(left.dx, left.dy)
        ..lineTo(right.dx, right.dy)
        ..close();
      canvas.drawPath(arrow, arrowPaint);
      final label = edge.condition?.trim() ?? '';
      if (label.isEmpty) continue;
      final textPainter = TextPainter(
        text: TextSpan(text: label, style: labelStyle),
        textDirection: ui.TextDirection.ltr,
      )..layout();
      final middle = Offset((start.dx + end.dx) / 2, (start.dy + end.dy) / 2);
      final background = Rect.fromCenter(
        center: middle,
        width: textPainter.width + 8,
        height: textPainter.height + 4,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(background, const Radius.circular(4)),
        Paint()..color = color.withAlpha(31),
      );
      textPainter.paint(
        canvas,
        middle - Offset(textPainter.width / 2, textPainter.height / 2),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _PipelineEdgesPainter oldDelegate) => true;
}

class _AddNodeDialog extends StatefulWidget {
  const _AddNodeDialog({required this.existingIds});

  final Set<String> existingIds;

  @override
  State<_AddNodeDialog> createState() => _AddNodeDialogState();
}

class _AddNodeDialogState extends State<_AddNodeDialog> {
  final TextEditingController _idController = TextEditingController();
  String _type = PipelineNodeTypes.transform;
  String? _operationId;
  String? _error;
  bool _idEdited = false;

  @override
  void initState() {
    super.initState();
    final operations = PipelineCatalog.operationsForType(_type);
    _operationId = operations.isEmpty ? null : operations.first.id;
    _idController.text = _suggestId(_type, _operationId);
  }

  @override
  void dispose() {
    _idController.dispose();
    super.dispose();
  }

  List<PipelineOperationSpec> get _operations =>
      PipelineCatalog.operationsForType(_type);

  String _suggestId(String type, String? operationId) {
    final raw = (operationId ?? type).split('.').last;
    var base = raw
        .replaceAll(RegExp(r'[^A-Za-z0-9_]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '')
        .toLowerCase();
    if (base.isEmpty) base = 'node';
    var candidate = base;
    var suffix = 2;
    while (widget.existingIds.contains(candidate)) {
      candidate = '${base}_$suffix';
      suffix++;
    }
    return candidate;
  }

  void _refreshSuggestedId() {
    if (_idEdited) return;
    _idController.text = _suggestId(_type, _operationId);
  }

  void _submit() {
    final l10n = AppLocalizations.of(context);
    final id = _idController.text.trim();
    if (id.isEmpty) {
      setState(() => _error = l10n.tr('pipelines.editor.nodeIdRequired'));
      return;
    }
    if (widget.existingIds.contains(id)) {
      setState(
        () => _error = l10n.tr(
          'pipelines.editor.nodeIdDuplicate',
          params: <String, String>{'id': id},
        ),
      );
      return;
    }
    final operationId = _operationId;
    final operation = operationId == null
        ? null
        : PipelineCatalog.operationById(operationId);
    if (operation == null) {
      setState(() => _error = l10n.tr('pipelines.editor.operationRequired'));
      return;
    }
    final params = <String, Object?>{};
    for (final spec in operation.params) {
      if (spec.defaultValue != null) params[spec.key] = spec.defaultValue;
    }
    Navigator.of(context).pop(
      PipelineNode(
        id: id,
        type: _type,
        operation: operation.id,
        params: params,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final operations = _operations;
    final operation = _operationId == null
        ? null
        : PipelineCatalog.operationById(_operationId!);
    return AlertDialog(
      title: Text(l10n.tr('pipelines.editor.addNodeTitle')),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              TextFormField(
                key: const ValueKey<String>('pipeline-add-node-id'),
                controller: _idController,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: l10n.tr('pipelines.editor.nodeId'),
                  isDense: true,
                  border: const OutlineInputBorder(),
                ),
                onChanged: (_) => _idEdited = true,
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                key: ValueKey<String>('pipeline-node-type-$_type'),
                initialValue: _type,
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: l10n.tr('pipelines.editor.nodeType'),
                  isDense: true,
                  border: const OutlineInputBorder(),
                ),
                items: <DropdownMenuItem<String>>[
                  for (final spec in PipelineCatalog.nodeTypes)
                    DropdownMenuItem<String>(
                      value: spec.type,
                      child: Text(spec.title),
                    ),
                ],
                onChanged: (value) {
                  if (value == null) return;
                  setState(() {
                    _type = value;
                    final next = PipelineCatalog.operationsForType(value);
                    _operationId = next.isEmpty ? null : next.first.id;
                    _error = null;
                    _refreshSuggestedId();
                  });
                },
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                key: ValueKey<String>(
                  'pipeline-operation-$_type-$_operationId',
                ),
                initialValue: _operationId,
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: l10n.tr('pipelines.editor.operation'),
                  isDense: true,
                  border: const OutlineInputBorder(),
                ),
                items: <DropdownMenuItem<String>>[
                  for (final spec in operations)
                    DropdownMenuItem<String>(
                      value: spec.id,
                      child: Text(
                        spec.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (value) => setState(() {
                  _operationId = value;
                  _error = null;
                  _refreshSuggestedId();
                }),
              ),
              if (operation != null) ...<Widget>[
                const SizedBox(height: 8),
                Text(
                  operation.description,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
              if (_error != null) ...<Widget>[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.tr('common.cancel')),
        ),
        FilledButton(
          onPressed: _submit,
          child: Text(l10n.tr('pipelines.editor.addNode')),
        ),
      ],
    );
  }
}

class _AddEdgeDialog extends StatefulWidget {
  const _AddEdgeDialog({required this.nodes, required this.edges});

  final List<PipelineNode> nodes;
  final List<PipelineEdge> edges;

  @override
  State<_AddEdgeDialog> createState() => _AddEdgeDialogState();
}

class _AddEdgeDialogState extends State<_AddEdgeDialog> {
  String? _from;
  String? _to;
  String _condition = '';
  String? _error;

  bool get _fromIsCondition => widget.nodes.any(
    (node) => node.id == _from && node.type == PipelineNodeTypes.condition,
  );

  void _submit() {
    final l10n = AppLocalizations.of(context);
    if (_from == null || _to == null) {
      setState(() => _error = l10n.tr('pipelines.editor.edgeNeedTwoNodes'));
      return;
    }
    if (_from == _to) {
      setState(() => _error = l10n.tr('pipelines.editor.edgeSelf'));
      return;
    }
    final condition = _fromIsCondition && _condition.isNotEmpty
        ? _condition
        : null;
    final duplicate = widget.edges.any(
      (edge) =>
          edge.from == _from &&
          edge.to == _to &&
          (edge.condition ?? '').trim().toLowerCase() ==
              (condition ?? '').toLowerCase(),
    );
    if (duplicate) {
      setState(() => _error = l10n.tr('pipelines.editor.edgeExists'));
      return;
    }
    if (condition != null) {
      final labelUsed = widget.edges.any(
        (edge) =>
            edge.from == _from &&
            (edge.condition ?? '').trim().toLowerCase() == condition,
      );
      if (labelUsed) {
        setState(
          () => _error = l10n.tr(
            'pipelines.editor.edgeLabelExists',
            params: <String, String>{'label': condition},
          ),
        );
        return;
      }
    }
    Navigator.of(context)
        .pop(PipelineEdge(from: _from!, to: _to!, condition: condition));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final isCondition = _fromIsCondition;
    return AlertDialog(
      title: Text(l10n.tr('pipelines.editor.addEdgeTitle')),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              DropdownButtonFormField<String>(
                key: ValueKey<String>('pipeline-edge-from-${_from ?? ''}'),
                initialValue: _from,
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: l10n.tr('pipelines.editor.edgeFrom'),
                  isDense: true,
                  border: const OutlineInputBorder(),
                ),
                items: <DropdownMenuItem<String>>[
                  for (final node in widget.nodes)
                    DropdownMenuItem<String>(
                      value: node.id,
                      child: Text(
                        node.id,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (value) => setState(() {
                  _from = value;
                  _condition = '';
                  _error = null;
                }),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                key: ValueKey<String>('pipeline-edge-to-${_to ?? ''}'),
                initialValue: _to,
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: l10n.tr('pipelines.editor.edgeTo'),
                  isDense: true,
                  border: const OutlineInputBorder(),
                ),
                items: <DropdownMenuItem<String>>[
                  for (final node in widget.nodes)
                    DropdownMenuItem<String>(
                      value: node.id,
                      child: Text(
                        node.id,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (value) => setState(() {
                  _to = value;
                  _error = null;
                }),
              ),
              if (isCondition) ...<Widget>[
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  key: ValueKey<String>('pipeline-edge-condition-$_from'),
                  initialValue: _condition,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: l10n.tr('pipelines.editor.edgeCondition'),
                    isDense: true,
                    border: const OutlineInputBorder(),
                  ),
                  items: <DropdownMenuItem<String>>[
                    DropdownMenuItem<String>(
                      value: '',
                      child: Text(
                        l10n.tr('pipelines.editor.edgeConditionAuto'),
                      ),
                    ),
                    DropdownMenuItem<String>(
                      value: 'true',
                      child: Text(
                        l10n.tr('pipelines.editor.edgeConditionTrue'),
                      ),
                    ),
                    DropdownMenuItem<String>(
                      value: 'false',
                      child: Text(
                        l10n.tr('pipelines.editor.edgeConditionFalse'),
                      ),
                    ),
                  ],
                  onChanged: (value) => setState(() {
                    _condition = value ?? '';
                    _error = null;
                  }),
                ),
              ],
              if (_error != null) ...<Widget>[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.tr('common.cancel')),
        ),
        FilledButton(
          onPressed: _submit,
          child: Text(l10n.tr('pipelines.editor.addEdge')),
        ),
      ],
    );
  }
}
