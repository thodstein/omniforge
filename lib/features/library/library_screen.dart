import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/library/library_repository.dart';
import '../../core/providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/omni_components.dart';
import '../../core/widgets/status_views.dart';
import '../dashboard/file_preview_dialog.dart';
import '../jobs/job_output_actions.dart';

typedef LibraryPreviewCallback = Future<void> Function(
  BuildContext context,
  String path, {
  String? title,
});
typedef LibraryRevealCallback = Future<void> Function(String path);

String _libraryTr(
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

String _formatLibraryDate(DateTime value) {
  final local = value.toLocal();
  String two(int number) => number.toString().padLeft(2, '0');
  return '${two(local.day)}.${two(local.month)}.${local.year} '
      '${two(local.hour)}:${two(local.minute)}';
}

String _formatLibraryBytes(int bytes) {
  if (bytes < 1024) return '$bytes Б';
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} КБ';
  }
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} МБ';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} ГБ';
}

/// Файловая библиотека: объединённый поиск по недавним файлам, OCR-документам
/// и результатам заданий с фильтрами по типу и действиями над файлами.
class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({
    super.key,
    this.previewFile = showFilePreviewDialog,
    this.revealFile = revealJobOutput,
  });

  /// Открывает предпросмотр файла (подменяется в тестах).
  final LibraryPreviewCallback previewFile;

  /// Показывает файл в системном файловом менеджере (подменяется в тестах).
  final LibraryRevealCallback revealFile;

  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen> {
  final TextEditingController _searchController = TextEditingController();
  LibraryRepository? _repository;
  List<LibraryItem> _items = const <LibraryItem>[];
  LibraryKind? _kind;
  bool _loading = true;
  Object? _error;
  int _requestId = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _search();
    });
  }

  @override
  void dispose() {
    _requestId++;
    _searchController.dispose();
    super.dispose();
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _search() async {
    final requestId = ++_requestId;
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final repository =
          _repository ??
          LibraryRepository(await ref.read(databaseProvider.future));
      _repository = repository;
      final items = await repository.search(
        query: _searchController.text.trim(),
        kind: _kind,
        limit: 200,
      );
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _items = items;
        _loading = false;
        _error = null;
      });
    } on Object catch (error) {
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _loading = false;
        _error = error;
      });
    }
  }

  void _selectKind(LibraryKind? kind) {
    if (_kind == kind) return;
    setState(() => _kind = kind);
    _search();
  }

  Future<void> _openPreview(LibraryItem item) async {
    try {
      await widget.previewFile(
        context,
        item.path,
        title: item.title ?? item.name,
      );
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        _libraryTr(
          context,
          'library.previewError',
          'Не удалось открыть предпросмотр: {error}',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _reveal(LibraryItem item) async {
    try {
      await widget.revealFile(item.path);
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        _libraryTr(
          context,
          'library.revealError',
          'Не удалось показать файл в папке: {error}',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _copyPath(LibraryItem item) async {
    try {
      await Clipboard.setData(ClipboardData(text: item.path));
      if (!mounted) return;
      _showSnack(_libraryTr(context, 'library.pathCopied', 'Путь скопирован'));
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        _libraryTr(
          context,
          'library.copyError',
          'Не удалось скопировать путь: {error}',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(_libraryTr(context, 'library.title', 'Библиотека')),
        actions: <Widget>[
          IconButton(
            key: const ValueKey<String>('library-refresh'),
            tooltip: context.tr('common.retry'),
            onPressed: _loading ? null : _search,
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
                  _libraryTr(context, 'library.title', 'Библиотека'),
                  style: theme.textTheme.headlineSmall,
                ),
                const SizedBox(height: 4),
                Text(
                  _libraryTr(
                    context,
                    'library.subtitle',
                    'Недавние файлы, результаты заданий и OCR-документы '
                        'в одном месте',
                  ),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  key: const ValueKey<String>('library-search'),
                  controller: _searchController,
                  decoration: InputDecoration(
                    labelText: _libraryTr(
                      context,
                      'library.search',
                      'Поиск по имени, заголовку или пути',
                    ),
                    prefixIcon: const Icon(Icons.search),
                    isDense: true,
                    border: const OutlineInputBorder(),
                  ),
                  onChanged: (_) => _search(),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    _filterChip(context, null),
                    for (final kind in LibraryKind.values)
                      _filterChip(context, kind),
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
                    message: _libraryTr(
                      context,
                      'library.loadError',
                      'Не удалось загрузить библиотеку: {error}',
                      params: <String, String>{'error': '$_error'},
                    ),
                    onRetry: _search,
                  )
                else if (_items.isEmpty)
                  _buildEmptyState(context, theme)
                else
                  for (var i = 0; i < _items.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: _LibraryTile(
                        index: i,
                        item: _items[i],
                        onPreview: () => _openPreview(_items[i]),
                        onReveal: () => _reveal(_items[i]),
                        onCopyPath: () => _copyPath(_items[i]),
                      ),
                    ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _filterChip(BuildContext context, LibraryKind? kind) {
    final key = kind?.wireName ?? 'all';
    final label = kind == null
        ? _libraryTr(context, 'library.filter.all', 'Все')
        : _kindLabel(context, kind);
    return ChoiceChip(
      key: ValueKey<String>('library-filter-$key'),
      label: Text(label),
      selected: _kind == kind,
      onSelected: (_) => _selectKind(kind),
    );
  }

  Widget _buildEmptyState(BuildContext context, ThemeData theme) {
    final hasFilter = _kind != null || _searchController.text.trim().isNotEmpty;
    if (hasFilter) {
      return EmptyState(
        icon: Icons.search_off_outlined,
        title: _libraryTr(context, 'library.noMatchTitle', 'Ничего не найдено'),
        message: _libraryTr(
          context,
          'library.noMatchMessage',
          'Попробуйте изменить запрос или фильтр типа.',
        ),
      );
    }
    return EmptyState(
      icon: Icons.perm_media_outlined,
      title: _libraryTr(context, 'library.emptyTitle', 'Файлов пока нет'),
      message: _libraryTr(
        context,
        'library.emptyMessage',
        'Обработанные файлы и результаты заданий появятся здесь.',
      ),
    );
  }
}

String _kindLabel(BuildContext context, LibraryKind kind) {
  switch (kind) {
    case LibraryKind.pdf:
      return _libraryTr(context, 'library.filter.pdf', 'PDF');
    case LibraryKind.image:
      return _libraryTr(context, 'library.filter.image', 'Изображения');
    case LibraryKind.text:
      return _libraryTr(context, 'library.filter.text', 'Текст');
    case LibraryKind.office:
      return _libraryTr(context, 'library.filter.office', 'Офисные');
    case LibraryKind.other:
      return _libraryTr(context, 'library.filter.other', 'Прочие');
  }
}

IconData _kindIcon(LibraryKind kind) {
  switch (kind) {
    case LibraryKind.pdf:
      return Icons.picture_as_pdf_outlined;
    case LibraryKind.image:
      return Icons.image_outlined;
    case LibraryKind.text:
      return Icons.text_snippet_outlined;
    case LibraryKind.office:
      return Icons.description_outlined;
    case LibraryKind.other:
      return Icons.insert_drive_file_outlined;
  }
}

String _sourceLabel(BuildContext context, LibrarySource source) {
  switch (source) {
    case LibrarySource.recentJob:
      return _libraryTr(
        context,
        'library.source.recentJob',
        'Результат задания',
      );
    case LibrarySource.recentFile:
      return _libraryTr(context, 'library.source.recentFile', 'Недавний файл');
    case LibrarySource.ocrDoc:
      return _libraryTr(context, 'library.source.ocrDoc', 'OCR-документ');
  }
}

class _LibraryTile extends StatelessWidget {
  const _LibraryTile({
    required this.index,
    required this.item,
    required this.onPreview,
    required this.onReveal,
    required this.onCopyPath,
  });

  final int index;
  final LibraryItem item;
  final VoidCallback onPreview;
  final VoidCallback onReveal;
  final VoidCallback onCopyPath;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final displayName = item.title ?? item.name;
    final meta = <String>[
      _sourceLabel(context, item.source),
      if (item.sizeBytes != null && item.sizeBytes! > 0)
        _formatLibraryBytes(item.sizeBytes!),
      if (item.pages != null)
        _libraryTr(
          context,
          'library.pages',
          'Страниц: {count}',
          params: <String, String>{'count': '${item.pages}'},
        ),
      _formatLibraryDate(item.updatedAt),
    ];
    return Card(
      key: ValueKey<String>('library-item-$index'),
      child: Padding(
        padding: const EdgeInsets.all(OmniSpace.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: IconTile(
                    icon: _kindIcon(item.kind),
                    size: 38,
                    tone: IconTileTone.neutral,
                    semanticLabel: _kindLabel(context, item.kind),
                  ),
                ),
                const SizedBox(width: OmniSpace.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        displayName,
                        style: theme.textTheme.titleSmall,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (item.title != null && item.title != item.name)
                        Text(
                          item.name,
                          style: theme.textTheme.bodySmall,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      const SizedBox(height: 2),
                      Tooltip(
                        message: item.path,
                        child: Text(
                          item.path,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        meta.join(' · '),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: OmniSpace.xs),
            Wrap(
              spacing: 4,
              runSpacing: 4,
              children: <Widget>[
                TextButton.icon(
                  key: ValueKey<String>('library-open-$index'),
                  onPressed: onPreview,
                  icon: const Icon(Icons.visibility_outlined),
                  label: Text(_libraryTr(context, 'library.open', 'Открыть')),
                ),
                TextButton.icon(
                  key: ValueKey<String>('library-reveal-$index'),
                  onPressed: onReveal,
                  icon: const Icon(Icons.folder_open_outlined),
                  label: Text(
                    _libraryTr(context, 'library.reveal', 'Показать в папке'),
                  ),
                ),
                TextButton.icon(
                  key: ValueKey<String>('library-copy-$index'),
                  onPressed: onCopyPath,
                  icon: const Icon(Icons.copy_outlined),
                  label: Text(
                    _libraryTr(context, 'library.copyPath', 'Копировать путь'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
