import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/jobs/job_queue.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/providers.dart';
import '../../engines/archive/archive_engine.dart';
import '../shell/shell_tab_provider.dart';

/// Режимы экрана «Архивы».
enum ArchiveToolMode { create, extract, list }

extension on ArchiveToolMode {
  String get titleKey => switch (this) {
    ArchiveToolMode.create => 'archiveTools.mode.create',
    ArchiveToolMode.extract => 'archiveTools.mode.extract',
    ArchiveToolMode.list => 'archiveTools.mode.list',
  };

  String get descKey => '$titleKey.desc';

  IconData get icon => switch (this) {
    ArchiveToolMode.create => Icons.folder_zip_outlined,
    ArchiveToolMode.extract => Icons.unarchive_outlined,
    ArchiveToolMode.list => Icons.list_alt_outlined,
  };

  String get filesHintKey => switch (this) {
    ArchiveToolMode.create => 'archiveTools.filesHint.create',
    ArchiveToolMode.extract => 'archiveTools.filesHint.extract',
    ArchiveToolMode.list => 'archiveTools.filesHint.list',
  };
}

class _ValidationError implements Exception {
  const _ValidationError(this.message);

  final String message;
}

const List<String> _archiveFormats = <String>[
  'zip',
  '7z',
  'tar',
  'gz',
  'bz2',
  'xz',
];

const int _listDisplayLimit = 200;

/// Экран «Архивы» (Этап 5): создание ZIP/7Z/TAR/GZ/BZ2/XZ с AES-256,
/// многотомной нарезкой, распаковка (включая RAR/ZSTD только на чтение) и
/// виртуальный просмотр содержимого через 7-Zip CLI (`7z.exe` + `7z.dll`).
class ArchiveToolsScreen extends ConsumerStatefulWidget {
  const ArchiveToolsScreen({super.key, this.initialFiles = const <String>[]});

  /// Предзаполненный список файлов и папок (используется тестами и переходами).
  final List<String> initialFiles;

  @override
  ConsumerState<ArchiveToolsScreen> createState() => _ArchiveToolsScreenState();
}

class _ArchiveToolsScreenState extends ConsumerState<ArchiveToolsScreen> {
  final TextEditingController _compressionController = TextEditingController(
    text: '5',
  );
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _volumeController = TextEditingController(
    text: '0',
  );

  final List<String> _files = <String>[];
  final Set<String> _fileKeys = <String>{};

  ArchiveToolMode _mode = ArchiveToolMode.create;
  String _format = 'zip';
  bool _encryptHeaders = false;
  bool _batchPerInput = false;
  bool _processing = false;
  String? _outputDir;

  bool _listing = false;
  ArchiveListResult? _listResult;
  String? _listError;
  int _listGeneration = 0;

  @override
  void initState() {
    super.initState();
    _appendPaths(widget.initialFiles);
  }

  @override
  void dispose() {
    _compressionController.dispose();
    _passwordController.dispose();
    _volumeController.dispose();
    super.dispose();
  }

  bool get _canPickDir =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  String _keyFor(String path) {
    final normalized = p.normalize(File(path.trim()).absolute.path);
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }

  int _appendPaths(Iterable<String> paths) {
    var added = 0;
    for (final raw in paths) {
      final path = raw.trim();
      if (path.isEmpty) continue;
      if (_fileKeys.add(_keyFor(path))) {
        _files.add(path);
        added++;
      }
    }
    return added;
  }

  bool _isDirectoryPath(String path) {
    try {
      return FileSystemEntity.isDirectorySync(path);
    } on Object {
      return false;
    }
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

  void _resetListState() {
    _listGeneration++;
    _listing = false;
    _listResult = null;
    _listError = null;
  }

  void _selectMode(ArchiveToolMode mode) {
    if (_mode == mode) return;
    setState(() {
      _mode = mode;
      _resetListState();
    });
  }

  Future<void> _pickFiles() async {
    final l10n = AppLocalizations.of(context);
    try {
      final selected = await FilePicker.pickFiles(
        dialogTitle: l10n.tr('archiveTools.addFiles'),
        type: FileType.any,
      );
      final paths = selected
          .map((file) => file.path)
          .whereType<String>()
          .toList(growable: false);
      if (!mounted) return;
      final added = _appendPaths(paths);
      if (added > 0) {
        setState(_resetListState);
        _showSnack(
          l10n.tr(
            'archiveTools.addedCount',
            params: <String, String>{'count': '$added'},
          ),
        );
      }
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'archiveTools.pickError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _pickFolderInput() async {
    final l10n = AppLocalizations.of(context);
    try {
      final uri = await FilePicker.pickDirectory(
        dialogTitle: l10n.tr('archiveTools.addFolder'),
      );
      if (uri == null || !mounted) return;
      if (uri.scheme != 'file') {
        _showSnack(l10n.tr('archiveTools.folderUnsupported'));
        return;
      }
      final directory = Directory(uri.toFilePath());
      if (!await directory.exists()) {
        if (mounted) _showSnack(l10n.tr('archiveTools.folderUnsupported'));
        return;
      }
      if (!mounted) return;
      final added = _appendPaths(<String>[directory.path]);
      if (added > 0) {
        setState(_resetListState);
        _showSnack(
          l10n.tr(
            'archiveTools.addedCount',
            params: <String, String>{'count': '$added'},
          ),
        );
      }
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'archiveTools.pickFolderError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _chooseOutputDir() async {
    final l10n = AppLocalizations.of(context);
    try {
      final uri = await FilePicker.pickDirectory(
        dialogTitle: l10n.tr('imageTools.chooseDir'),
      );
      if (uri == null || !mounted) return;
      if (uri.scheme != 'file') {
        _showSnack(l10n.tr('imageTools.dirUnsupported'));
        return;
      }
      final directory = Directory(uri.toFilePath());
      if (!await directory.exists()) {
        if (mounted) _showSnack(l10n.tr('imageTools.dirUnsupported'));
        return;
      }
      if (!mounted) return;
      setState(() => _outputDir = directory.path);
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'archiveTools.pickFolderError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  void _clearFiles() {
    if (_files.isEmpty) return;
    setState(() {
      _files.clear();
      _fileKeys.clear();
      _resetListState();
    });
  }

  void _removeFile(String path) {
    setState(() {
      _files.remove(path);
      _fileKeys.remove(_keyFor(path));
      _resetListState();
    });
  }

  Map<String, Object?> _outputInput() {
    final dir = _outputDir;
    if (dir == null || dir.trim().isEmpty) return const <String, Object?>{};
    return <String, Object?>{'outputDir': dir.trim()};
  }

  /* ------------------------------------------------------------ запросы */

  JobRequest _buildCreateRequest(AppLocalizations l10n) {
    if (_files.isEmpty) {
      throw _ValidationError(l10n.tr('archiveTools.needInputs'));
    }
    final level = int.tryParse(_compressionController.text.trim());
    if (level == null || level < 1 || level > 9) {
      throw _ValidationError(l10n.tr('archiveTools.invalidCompression'));
    }
    final volume = int.tryParse(_volumeController.text.trim());
    if (volume == null || volume < 0 || volume > 102400) {
      throw _ValidationError(l10n.tr('archiveTools.invalidVolume'));
    }
    if (volume > 0 && _format != 'zip' && _format != '7z') {
      throw _ValidationError(l10n.tr('archiveTools.volumesOnlyZip7z'));
    }
    if (_format == 'gz' || _format == 'bz2' || _format == 'xz') {
      final singleFormatError = l10n.tr(
        'archiveTools.singleFileOnly',
        params: <String, String>{'format': _format.toUpperCase()},
      );
      if (_batchPerInput) {
        // В пакетном режиме каждый файл сжимается в отдельный архив,
        // поэтому папки по-прежнему недопустимы, а несколько файлов — можно.
        if (_files.any(_isDirectoryPath)) {
          throw _ValidationError(singleFormatError);
        }
      } else if (_files.length != 1 || _isDirectoryPath(_files.first)) {
        throw _ValidationError(singleFormatError);
      }
    }
    final password = _passwordController.text;
    final hasPassword = password.isNotEmpty;
    final encryptHeaders = _format == '7z' && _encryptHeaders;
    if (encryptHeaders && !hasPassword) {
      throw _ValidationError(
        l10n.tr('archiveTools.encryptHeadersNeedPassword'),
      );
    }
    return JobRequest(
      kind: 'archive.create',
      input: <String, Object?>{
        'inputs': List<String>.of(_files),
        'format': _format,
        'compressionLevel': level,
        if (hasPassword) 'password': password,
        'encryptHeaders': encryptHeaders,
        'batchPerInput': _batchPerInput,
        if (volume > 0) 'volumeMb': volume,
        ..._outputInput(),
      },
    );
  }

  JobRequest _buildExtractRequest(AppLocalizations l10n) {
    if (_files.length != 1 || _isDirectoryPath(_files.first)) {
      throw _ValidationError(l10n.tr('archiveTools.needOne'));
    }
    final password = _passwordController.text;
    return JobRequest(
      kind: 'archive.extract',
      input: <String, Object?>{
        'source': _files.first,
        if (password.isNotEmpty) 'password': password,
        ..._outputInput(),
      },
    );
  }

  Future<void> _submit() async {
    if (_processing) return;
    final l10n = AppLocalizations.of(context);
    if (!ref.read(archiveEngineProvider).isInstalled) {
      _showSnack(l10n.tr('archiveTools.engineUnavailable'));
      return;
    }
    final JobRequest request;
    try {
      request = _mode == ArchiveToolMode.create
          ? _buildCreateRequest(l10n)
          : _buildExtractRequest(l10n);
    } on _ValidationError catch (error) {
      _showSnack(error.message);
      return;
    }
    setState(() => _processing = true);
    try {
      final queue = await ref.read(jobQueueProvider.future);
      await queue.enqueue(request);
      if (!mounted) return;
      _showSnack(
        l10n.tr('archiveTools.queued', params: <String, String>{'count': '1'}),
        action: SnackBarAction(
          label: l10n.tr('archiveTools.openJobs'),
          onPressed: _openJobs,
        ),
      );
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'archiveTools.enqueueError',
          params: <String, String>{'error': '$error'},
        ),
      );
    } finally {
      if (mounted) setState(() => _processing = false);
    }
  }

  Future<void> _listArchive() async {
    final l10n = AppLocalizations.of(context);
    if (_files.length != 1 || _isDirectoryPath(_files.first)) {
      _showSnack(l10n.tr('archiveTools.needOne'));
      return;
    }
    final engine = ref.read(archiveEngineProvider);
    if (!engine.isInstalled) {
      _showSnack(l10n.tr('archiveTools.engineUnavailable'));
      return;
    }
    final password = _passwordController.text;
    final generation = ++_listGeneration;
    setState(() {
      _listing = true;
      _listResult = null;
      _listError = null;
    });
    try {
      final result = await engine.listArchive(
        File(_files.first),
        password: password.isEmpty ? null : password,
      );
      if (!mounted || generation != _listGeneration) return;
      setState(() {
        _listResult = result;
        _listing = false;
      });
    } on ArchiveException catch (error) {
      if (!mounted || generation != _listGeneration) return;
      setState(() {
        _listError = error.message;
        _listing = false;
      });
    } on Object catch (error) {
      if (!mounted || generation != _listGeneration) return;
      setState(() {
        _listError = '$error';
        _listing = false;
      });
    }
  }

  /* -------------------------------------------------------------- UI */

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final queueAsync = ref.watch(jobQueueProvider);
    final engine = ref.watch(archiveEngineProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('archiveTools.title')),
        actions: <Widget>[
          TextButton.icon(
            onPressed: _openJobs,
            icon: const Icon(Icons.queue_outlined),
            label: Text(l10n.tr('archiveTools.openJobs')),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 980),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
              children: <Widget>[
                Text(
                  l10n.tr('archiveTools.title'),
                  style: theme.textTheme.headlineSmall,
                ),
                const SizedBox(height: 4),
                Text(
                  l10n.tr('archiveTools.subtitle'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 16),
                _buildModeCard(l10n, theme),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    l10n.tr(_mode.descKey),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                _buildFilesCard(l10n, theme),
                const SizedBox(height: 12),
                _buildOptionsCard(l10n, theme, queueAsync, engine.isInstalled),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildModeCard(AppLocalizations l10n, ThemeData theme) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            for (final mode in ArchiveToolMode.values)
              ChoiceChip(
                avatar: Icon(mode.icon, size: 18),
                label: Text(l10n.tr(mode.titleKey)),
                selected: _mode == mode,
                showCheckmark: false,
                materialTapTargetSize: MaterialTapTargetSize.padded,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                onSelected: _processing ? null : (_) => _selectMode(mode),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilesCard(AppLocalizations l10n, ThemeData theme) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    l10n.tr('archiveTools.filesTitle'),
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                Text(
                  l10n.tr(
                    'archiveTools.filesSelected',
                    params: <String, String>{'count': '${_files.length}'},
                  ),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              l10n.tr(_mode.filesHintKey),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                FilledButton.tonalIcon(
                  onPressed: _processing ? null : _pickFiles,
                  icon: const Icon(Icons.add),
                  label: Text(l10n.tr('archiveTools.addFiles')),
                ),
                if (_mode == ArchiveToolMode.create)
                  OutlinedButton.icon(
                    onPressed: _processing ? null : _pickFolderInput,
                    icon: const Icon(Icons.create_new_folder_outlined),
                    label: Text(l10n.tr('archiveTools.addFolder')),
                  ),
                if (_files.isNotEmpty)
                  TextButton.icon(
                    onPressed: _processing ? null : _clearFiles,
                    icon: const Icon(Icons.clear_all),
                    label: Text(l10n.tr('archiveTools.clearFiles')),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            if (_files.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  l10n.tr('archiveTools.noFiles'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              )
            else
              for (final path in _files)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    _isDirectoryPath(path)
                        ? Icons.folder_outlined
                        : Icons.insert_drive_file_outlined,
                  ),
                  title: Text(
                    p.basename(path),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    path,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: IconButton(
                    tooltip: l10n.tr('imageTools.removeFile'),
                    onPressed: _processing ? null : () => _removeFile(path),
                    icon: const Icon(Icons.close),
                  ),
                ),
          ],
        ),
      ),
    );
  }

  Widget _buildOptionsCard(
    AppLocalizations l10n,
    ThemeData theme,
    AsyncValue<JobQueueService> queueAsync,
    bool engineInstalled,
  ) {
    final hintStyle = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final children = <Widget>[];

    switch (_mode) {
      case ArchiveToolMode.create:
        children.addAll(<Widget>[
          _dropdown<String>(
            label: l10n.tr('archiveTools.format'),
            value: _format,
            items: _archiveFormats,
            labelBuilder: (value) => l10n.tr('archiveTools.format.$value'),
            onChanged: (value) => setState(() => _format = value),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: <Widget>[
              SizedBox(
                width: 170,
                child: _textField(
                  controller: _compressionController,
                  label: l10n.tr('archiveTools.compression'),
                  enabled: !_processing,
                  keyboardType: TextInputType.number,
                ),
              ),
              SizedBox(
                width: 260,
                child: _textField(
                  controller: _volumeController,
                  label: l10n.tr('archiveTools.volumeMb'),
                  enabled: !_processing,
                  keyboardType: TextInputType.number,
                  helper: l10n.tr('archiveTools.volumeHint'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _passwordField(
            l10n,
            label: l10n.tr('archiveTools.password'),
            helper: l10n.tr('archiveTools.passwordHint'),
          ),
          if (_format == '7z') ...<Widget>[
            const SizedBox(height: 4),
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(l10n.tr('archiveTools.encryptHeaders')),
              value: _encryptHeaders,
              onChanged: _processing
                  ? null
                  : (value) => setState(() => _encryptHeaders = value),
            ),
          ],
          const SizedBox(height: 4),
          SwitchListTile(
            key: const ValueKey<String>('archive-batch-per-input'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(l10n.tr('archiveTools.batchPerInput')),
            subtitle: Text(l10n.tr('archiveTools.batchPerInputHint')),
            value: _batchPerInput,
            onChanged: _processing
                ? null
                : (value) => setState(() => _batchPerInput = value),
          ),
          const SizedBox(height: 12),
          Text(l10n.tr('archiveTools.hint.create'), style: hintStyle),
        ]);
      case ArchiveToolMode.extract:
        children.addAll(<Widget>[
          _passwordField(
            l10n,
            label: l10n.tr('archiveTools.passwordOptional'),
            helper: l10n.tr('archiveTools.hint.extract'),
          ),
        ]);
      case ArchiveToolMode.list:
        children.addAll(<Widget>[
          _passwordField(
            l10n,
            label: l10n.tr('archiveTools.passwordOptional'),
            helper: l10n.tr('archiveTools.hint.list'),
          ),
        ]);
    }

    if (!engineInstalled) {
      children.add(const SizedBox(height: 12));
      children.add(
        _NoticeBanner(
          icon: Icons.warning_amber_rounded,
          background: theme.colorScheme.errorContainer,
          foreground: theme.colorScheme.onErrorContainer,
          title: l10n.tr('archiveTools.engineUnavailable'),
          message: l10n.tr('archiveTools.engineUnavailableHint'),
        ),
      );
    }

    if (_mode == ArchiveToolMode.list) {
      children.add(const SizedBox(height: 16));
      children.addAll(_buildListActions(l10n, theme, engineInstalled));
    } else {
      children.add(const SizedBox(height: 16));
      children.add(
        _buildOutputDirSection(
          l10n,
          theme,
          label: _mode == ArchiveToolMode.extract
              ? l10n.tr('archiveTools.extractDir')
              : l10n.tr('imageTools.outputDir'),
          nearby: _mode == ArchiveToolMode.extract
              ? l10n.tr('archiveTools.extractNearby')
              : l10n.tr('common.outputNearby'),
        ),
      );
      if (queueAsync.hasError) {
        children.add(const SizedBox(height: 12));
        children.add(
          Text(
            l10n.tr(
              'archiveTools.enqueueError',
              params: <String, String>{'error': '${queueAsync.error}'},
            ),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.error,
            ),
          ),
        );
      }
      final canRun =
          !_processing &&
          queueAsync.hasValue &&
          engineInstalled &&
          _files.isNotEmpty;
      children.add(const SizedBox(height: 16));
      children.add(
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: canRun ? _submit : null,
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
            ),
            icon: Icon(
              _processing ? Icons.hourglass_top : Icons.play_arrow_rounded,
            ),
            label: Text(
              _processing
                  ? l10n.tr('archiveTools.processing')
                  : l10n.tr(
                      _mode == ArchiveToolMode.create
                          ? 'archiveTools.action.create'
                          : 'archiveTools.action.extract',
                    ),
            ),
          ),
        ),
      );
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: children,
        ),
      ),
    );
  }

  List<Widget> _buildListActions(
    AppLocalizations l10n,
    ThemeData theme,
    bool engineInstalled,
  ) {
    final canList =
        !_listing && engineInstalled && _files.isNotEmpty && !_processing;
    final hintStyle = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final widgets = <Widget>[
      SizedBox(
        width: double.infinity,
        child: FilledButton.icon(
          onPressed: canList ? _listArchive : null,
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
          icon: Icon(_listing ? Icons.hourglass_top : Icons.list_alt_outlined),
          label: Text(l10n.tr('archiveTools.list.action')),
        ),
      ),
      if (_listing) ...<Widget>[
        const SizedBox(height: 8),
        Row(
          children: <Widget>[
            const Icon(Icons.hourglass_top, size: 18),
            const SizedBox(width: 8),
            Text(l10n.tr('archiveTools.listing')),
          ],
        ),
      ],
      if (_listError != null) ...<Widget>[
        const SizedBox(height: 12),
        Text(
          l10n.tr(
            'archiveTools.listError',
            params: <String, String>{'error': _listError!},
          ),
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.error,
          ),
        ),
      ],
      if (_listResult != null) ...<Widget>[
        const SizedBox(height: 12),
        ..._buildListResult(l10n, theme, _listResult!),
      ],
    ];
    if (_mode == ArchiveToolMode.list && _files.isNotEmpty) {
      widgets.add(const SizedBox(height: 4));
      widgets.add(Text(l10n.tr('archiveTools.hint.list'), style: hintStyle));
    }
    return widgets;
  }

  List<Widget> _buildListResult(
    AppLocalizations l10n,
    ThemeData theme,
    ArchiveListResult result,
  ) {
    final entries = result.entries;
    final shown = entries.take(_listDisplayLimit).toList(growable: false);
    final summary = l10n.tr(
      'archiveTools.list.summary',
      params: <String, String>{
        'format':
            result.formatType ?? l10n.tr('archiveTools.list.unknownFormat'),
        'files': '${result.fileCount}',
        'dirs': '${result.directoryCount}',
        'size': _formatSize(result.totalSize, l10n),
      },
    );
    return <Widget>[
      Text(summary, style: theme.textTheme.bodyMedium),
      if (entries.isEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            l10n.tr('archiveTools.list.empty'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        )
      else ...<Widget>[
        if (entries.length > shown.length)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              l10n.tr(
                'archiveTools.list.limit',
                params: <String, String>{
                  'shown': '${shown.length}',
                  'total': '${entries.length}',
                },
              ),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        const SizedBox(height: 4),
        for (final entry in shown) _buildEntryTile(l10n, theme, entry),
      ],
    ];
  }

  Widget _buildEntryTile(
    AppLocalizations l10n,
    ThemeData theme,
    ArchiveEntryInfo entry,
  ) {
    final details = <String>[
      if (!entry.isDirectory) _formatSize(entry.size, l10n),
      if (entry.encrypted) l10n.tr('archiveTools.entry.encrypted'),
    ];
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        entry.isDirectory
            ? Icons.folder_outlined
            : Icons.insert_drive_file_outlined,
        size: 20,
      ),
      title: Text(entry.path, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: details.isEmpty
          ? null
          : Text(
              details.join(' · '),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
    );
  }

  String _formatSize(int bytes, AppLocalizations l10n) {
    if (bytes < 1024) {
      return '$bytes ${l10n.tr('common.unit.bytes')}';
    }
    const unitKeys = <String>[
      'common.unit.kb',
      'common.unit.mb',
      'common.unit.gb',
    ];
    var value = bytes / 1024;
    var index = 0;
    while (value >= 1024 && index < unitKeys.length - 1) {
      value /= 1024;
      index++;
    }
    final text = value == value.roundToDouble()
        ? '${value.round()}'
        : value.toStringAsFixed(1);
    return '$text ${l10n.tr(unitKeys[index])}';
  }

  Widget _passwordField(
    AppLocalizations l10n, {
    required String label,
    String? helper,
  }) {
    return TextField(
      controller: _passwordController,
      enabled: !_processing,
      obscureText: true,
      decoration: InputDecoration(
        labelText: label,
        helperText: helper,
        helperMaxLines: 2,
        isDense: true,
        border: const OutlineInputBorder(),
      ),
    );
  }

  Widget _buildOutputDirSection(
    AppLocalizations l10n,
    ThemeData theme, {
    required String label,
    required String nearby,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        const Divider(height: 24),
        Text(label, style: theme.textTheme.labelLarge),
        const SizedBox(height: 4),
        Text(
          _outputDir ?? nearby,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 8),
        if (_canPickDir)
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              OutlinedButton.icon(
                onPressed: _processing ? null : _chooseOutputDir,
                icon: const Icon(Icons.folder_open_outlined),
                label: Text(l10n.tr('imageTools.chooseDir')),
              ),
              if (_outputDir != null)
                TextButton(
                  onPressed: _processing
                      ? null
                      : () => setState(() => _outputDir = null),
                  child: Text(l10n.tr('imageTools.resetDir')),
                ),
            ],
          )
        else
          Text(
            l10n.tr('imageTools.dirUnsupported'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
      ],
    );
  }

  Widget _textField({
    required TextEditingController controller,
    required String label,
    bool enabled = true,
    TextInputType? keyboardType,
    String? helper,
  }) {
    return TextField(
      controller: controller,
      enabled: enabled,
      keyboardType: keyboardType,
      decoration: InputDecoration(
        labelText: label,
        helperText: helper,
        helperMaxLines: 2,
        isDense: true,
        border: const OutlineInputBorder(),
      ),
    );
  }

  Widget _dropdown<T>({
    required String label,
    required T value,
    required List<T> items,
    required String Function(T value) labelBuilder,
    required ValueChanged<T> onChanged,
  }) {
    return DropdownButtonFormField<T>(
      key: ValueKey<String>('$label-$value-${items.length}'),
      initialValue: value,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: label,
        isDense: true,
        border: const OutlineInputBorder(),
      ),
      items: <DropdownMenuItem<T>>[
        for (final item in items)
          DropdownMenuItem<T>(
            value: item,
            child: Text(
              labelBuilder(item),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
      onChanged: _processing || items.length <= 1
          ? null
          : (selected) {
              if (selected != null) onChanged(selected);
            },
    );
  }
}

class _NoticeBanner extends StatelessWidget {
  const _NoticeBanner({
    required this.icon,
    required this.background,
    required this.foreground,
    required this.title,
    this.message,
  });

  final IconData icon;
  final Color background;
  final Color foreground;
  final String title;
  final String? message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(icon, color: foreground),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  title,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: foreground,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (message != null) ...<Widget>[
                  const SizedBox(height: 2),
                  Text(
                    message!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: foreground,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
