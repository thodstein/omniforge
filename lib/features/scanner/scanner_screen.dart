import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/widgets/status_views.dart';
import 'scanner_bridge.dart';

/// Экран мобильного сканера документов (Android): предпросмотр CameraX,
/// детекция границ, перспективная коррекция, фильтры, разворот книги,
/// автоспуск и сборка отсканированных страниц в PDF.
class ScannerScreen extends StatefulWidget {
  const ScannerScreen({super.key, this.bridge});

  /// Мост к нативному слою (подменяется в тестах).
  final ScannerBridge? bridge;

  @override
  State<ScannerScreen> createState() => _ScannerScreenState();
}

class _ScannerScreenState extends State<ScannerScreen>
    with WidgetsBindingObserver {
  late final ScannerBridge _bridge = widget.bridge ?? ScannerBridge();
  StreamSubscription<Map<String, Object?>>? _subscription;

  final List<String> _pages = <String>[];
  bool _checking = true;
  bool _hasPermission = false;
  bool _denied = false;
  bool _busy = false;
  bool _exporting = false;
  bool _viewStarted = false;
  bool _detectionFound = false;
  String? _error;

  ScanFilter _filter = ScanFilter.original;
  bool _bookMode = false;
  bool _autoCapture = true;

  ScanSettings get _settings => ScanSettings(
    filter: _filter,
    bookMode: _bookMode,
    autoCapture: _autoCapture,
  );

  @override
  void initState() {
    super.initState();
    if (Platform.isAndroid) {
      WidgetsBinding.instance.addObserver(this);
      _subscription = _bridge.events.listen(
        _onEvent,
        onError: (Object error) {
          if (!mounted) return;
          _showSnack(
            context.tr(
              'scanner.error',
              params: <String, String>{'error': '$error'},
            ),
          );
        },
      );
      unawaited(_init());
    } else {
      _checking = false;
    }
  }

  @override
  void dispose() {
    if (Platform.isAndroid) {
      WidgetsBinding.instance.removeObserver(this);
      unawaited(_subscription?.cancel());
      unawaited(_bridge.stop());
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && Platform.isAndroid) {
      unawaited(_refreshPermission());
    }
  }

  Future<void> _init() async {
    try {
      final granted = await _bridge.hasPermission();
      if (!mounted) return;
      setState(() {
        _hasPermission = granted;
        _checking = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _checking = false;
        _error = '$error';
      });
    }
  }

  Future<void> _refreshPermission() async {
    if (_denied && !_hasPermission) {
      final granted = await _bridge.hasPermission();
      if (!mounted) return;
      if (granted) {
        setState(() => _hasPermission = true);
      }
    }
  }

  Future<void> _requestPermission() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final granted = await _bridge.requestPermission();
      if (!mounted) return;
      setState(() {
        _hasPermission = granted;
        _denied = !granted;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _denied = true;
        _error = '$error';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openSettings() async {
    try {
      await _bridge.openAppSettings();
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        context.tr(
          'scanner.error',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  void _showSnack(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _onEvent(Map<String, Object?> event) {
    if (!mounted) return;
    switch (event['type']) {
      case 'pageCaptured':
        final raw = event['paths'];
        final paths = raw is List
            ? raw
                  .map((item) => '$item')
                  .where((item) => item.isNotEmpty)
                  .toList()
            : const <String>[];
        if (paths.isNotEmpty) {
          setState(() => _pages.addAll(paths));
        }
      case 'detection':
        final found = event['found'] == true;
        if (found != _detectionFound) {
          setState(() => _detectionFound = found);
        }
      case 'error':
        final message = event['message']?.toString() ?? '';
        if (message.isNotEmpty) {
          _showSnack(
            context.tr(
              'scanner.error',
              params: <String, String>{'error': message},
            ),
          );
        }
    }
  }

  Future<void> _startView() async {
    if (_viewStarted) return;
    _viewStarted = true;
    try {
      await _bridge.start(_settings);
    } on Object catch (error) {
      _viewStarted = false;
      if (!mounted) return;
      _showSnack(
        context.tr(
          'scanner.error',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _pushSettings() async {
    try {
      await _bridge.updateSettings(_settings);
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        context.tr(
          'scanner.error',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  void _setFilter(ScanFilter filter) {
    if (_filter == filter) return;
    setState(() => _filter = filter);
    unawaited(_pushSettings());
  }

  void _setBookMode(bool value) {
    setState(() => _bookMode = value);
    unawaited(_pushSettings());
  }

  void _setAutoCapture(bool value) {
    setState(() => _autoCapture = value);
    unawaited(_pushSettings());
  }

  Future<void> _capture() async {
    if (_busy || _exporting) return;
    setState(() => _busy = true);
    try {
      final paths = await _bridge.capture();
      if (!mounted) return;
      if (paths.isNotEmpty) {
        setState(() => _pages.addAll(paths));
      }
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        context.tr(
          'scanner.captureError',
          params: <String, String>{'error': '$error'},
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteQuietly(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } on FileSystemException catch (error) {
      debugPrint('Не удалось удалить страницу скана $path: $error');
    }
  }

  Future<void> _removePage(String path) async {
    setState(() => _pages.remove(path));
    await _deleteQuietly(path);
  }

  Future<void> _clearPages() async {
    final snapshot = List<String>.of(_pages);
    setState(_pages.clear);
    for (final path in snapshot) {
      await _deleteQuietly(path);
    }
  }

  Future<void> _exportPdf() async {
    if (_pages.isEmpty || _exporting) return;
    setState(() => _exporting = true);
    try {
      final path = await _bridge.exportPdf(_pages);
      if (!mounted) return;
      _showSnack(
        context.tr('scanner.exported', params: <String, String>{'path': path}),
      );
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        context.tr(
          'scanner.error',
          params: <String, String>{'error': '$error'},
        ),
      );
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    Widget body;
    if (!Platform.isAndroid) {
      body = _buildUnsupported(l10n);
    } else if (_checking) {
      body = LoadingState(label: l10n.tr('common.loading'));
    } else if (!_hasPermission) {
      body = _buildPermissionView(context, l10n, theme);
    } else {
      body = _buildCameraView(context, l10n, theme);
    }
    return Scaffold(
      appBar: AppBar(title: Text(l10n.tr('scanner.title'))),
      body: body,
    );
  }

  Widget _buildUnsupported(AppLocalizations l10n) {
    return Center(
      child: SingleChildScrollView(
        child: EmptyState(
          icon: Icons.document_scanner_outlined,
          title: l10n.tr('scanner.androidOnly'),
          message: l10n.tr('scanner.androidOnlyHint'),
        ),
      ),
    );
  }

  Widget _buildPermissionView(
    BuildContext context,
    AppLocalizations l10n,
    ThemeData theme,
  ) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: theme.colorScheme.secondaryContainer,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.camera_alt_outlined,
                  size: 36,
                  color: theme.colorScheme.onSecondaryContainer,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                l10n.tr('scanner.permissionTitle'),
                style: theme.textTheme.titleLarge,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                l10n.tr('scanner.permissionHint'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: _busy ? null : _requestPermission,
                style: FilledButton.styleFrom(minimumSize: const Size(220, 48)),
                icon: const Icon(Icons.lock_open_outlined),
                label: Text(l10n.tr('scanner.grant')),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _openSettings,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(220, 48),
                ),
                icon: const Icon(Icons.settings_outlined),
                label: Text(l10n.tr('scanner.openSettings')),
              ),
              if (_denied) ...<Widget>[
                const SizedBox(height: 12),
                Text(
                  l10n.tr('scanner.cameraDenied'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                  textAlign: TextAlign.center,
                ),
              ],
              if (_error != null) ...<Widget>[
                const SizedBox(height: 8),
                Text(
                  l10n.tr(
                    'scanner.error',
                    params: <String, String>{'error': _error!},
                  ),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                  textAlign: TextAlign.center,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCameraView(
    BuildContext context,
    AppLocalizations l10n,
    ThemeData theme,
  ) {
    final controlsDisabled = _busy || _exporting;
    return Column(
      children: <Widget>[
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  AndroidView(
                    viewType: ScannerBridge.viewType,
                    creationParams: _settings.toMap(),
                    creationParamsCodec: const StandardMessageCodec(),
                    onPlatformViewCreated: (_) => _startView(),
                  ),
                  if (!_detectionFound)
                    Positioned(
                      left: 12,
                      right: 12,
                      bottom: 12,
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              const Icon(
                                Icons.search,
                                size: 16,
                                color: Colors.white,
                              ),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  l10n.tr('scanner.waiting'),
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: Colors.white,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        Material(
          elevation: 3,
          color: theme.colorScheme.surface,
          child: SafeArea(
            top: false,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 330),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: <Widget>[
                        for (final filter in ScanFilter.values)
                          ChoiceChip(
                            label: Text(l10n.tr(filter.labelKey)),
                            selected: _filter == filter,
                            onSelected: controlsDisabled
                                ? null
                                : (_) => _setFilter(filter),
                          ),
                        FilterChip(
                          label: Text(l10n.tr('scanner.bookMode')),
                          selected: _bookMode,
                          onSelected: controlsDisabled
                              ? null
                              : (value) => _setBookMode(value),
                        ),
                        FilterChip(
                          label: Text(l10n.tr('scanner.autoCapture')),
                          selected: _autoCapture,
                          onSelected: controlsDisabled
                              ? null
                              : (value) => _setAutoCapture(value),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      _bookMode
                          ? l10n.tr('scanner.bookHint')
                          : l10n.tr('scanner.hint'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: controlsDisabled ? null : _capture,
                            style: FilledButton.styleFrom(
                              minimumSize: const Size.fromHeight(48),
                            ),
                            icon: _busy
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.camera_alt_outlined),
                            label: Text(l10n.tr('scanner.capture')),
                          ),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton.icon(
                          onPressed: _pages.isEmpty || controlsDisabled
                              ? null
                              : _exportPdf,
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size.fromHeight(48),
                          ),
                          icon: _exporting
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.picture_as_pdf_outlined),
                          label: Text(l10n.tr('scanner.exportPdf')),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: <Widget>[
                        Text(
                          l10n.tr(
                            'scanner.pageCount',
                            params: <String, String>{
                              'count': '${_pages.length}',
                            },
                          ),
                          style: theme.textTheme.labelLarge,
                        ),
                        const Spacer(),
                        if (_pages.isNotEmpty)
                          TextButton.icon(
                            onPressed: controlsDisabled ? null : _clearPages,
                            icon: const Icon(Icons.delete_sweep_outlined),
                            label: Text(l10n.tr('scanner.clear')),
                          ),
                      ],
                    ),
                    if (_pages.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Text(
                          l10n.tr('scanner.noPages'),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                          textAlign: TextAlign.center,
                        ),
                      )
                    else
                      SizedBox(
                        height: 116,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          itemCount: _pages.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 8),
                          itemBuilder: (context, index) {
                            final path = _pages[index];
                            return _PageThumb(
                              path: path,
                              tooltip: l10n.tr('scanner.deletePage'),
                              onDelete: controlsDisabled
                                  ? null
                                  : () => _removePage(path),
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
      ],
    );
  }
}

class _PageThumb extends StatelessWidget {
  const _PageThumb({
    required this.path,
    required this.tooltip,
    required this.onDelete,
  });

  final String path;
  final String tooltip;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SizedBox(
      width: 92,
      height: 116,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Image.file(
              File(path),
              fit: BoxFit.cover,
              errorBuilder: (context, error, stackTrace) => Container(
                color: theme.colorScheme.surfaceContainerHighest,
                child: Icon(
                  Icons.broken_image_outlined,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          Positioned(
            top: 0,
            right: 0,
            child: Material(
              color: Colors.black54,
              shape: const CircleBorder(),
              clipBehavior: Clip.antiAlias,
              child: IconButton(
                tooltip: tooltip,
                onPressed: onDelete,
                constraints: const BoxConstraints.tightFor(
                  width: 48,
                  height: 48,
                ),
                padding: EdgeInsets.zero,
                icon: const Icon(Icons.close, size: 18, color: Colors.white),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
