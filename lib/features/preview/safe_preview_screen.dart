import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/error/app_exception.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/preview/safe_preview_service.dart';
import '../../core/process/cancellation.dart';
import '../../core/providers.dart';
import '../../core/widgets/status_views.dart';

/// Экран «Безопасный просмотр»: изолированный просмотр входящих PDF, DOCX,
/// XLSX, PPTX, ODF, RTF, EPUB, EML и MSG без выполнения макросов, скриптов и
/// загрузки внешних ссылок.
class SafePreviewScreen extends ConsumerStatefulWidget {
  const SafePreviewScreen({super.key, this.initialFile});

  /// Путь к файлу для автозагрузки при открытии экрана.
  final String? initialFile;

  @override
  ConsumerState<SafePreviewScreen> createState() => _SafePreviewScreenState();
}

class _SafePreviewScreenState extends ConsumerState<SafePreviewScreen> {
  SafePreviewDocument? _document;
  String? _currentPath;
  String? _error;
  bool _loading = false;
  int _requestId = 0;
  CancellationToken? _cancel;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialFile?.trim();
    if (initial != null && initial.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _open(initial);
      });
    }
  }

  @override
  void dispose() {
    _requestId++;
    _cancel?.cancel('Закрыто');
    super.dispose();
  }

  Future<void> _pickFile() async {
    final l10n = AppLocalizations.of(context);
    try {
      final selected = await FilePicker.pickFiles(
        dialogTitle: l10n.tr('preview.pickTitle'),
        type: FileType.custom,
        allowedExtensions: const <String>[
          'pdf',
          'docx',
          'xlsx',
          'pptx',
          'odt',
          'ods',
          'odp',
          'rtf',
          'epub',
          'eml',
          'msg',
        ],
      );
      if (selected.isEmpty) return;
      final path = selected.first.path;
      if (path == null || path.trim().isEmpty) return;
      if (!mounted) return;
      await _open(path);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = l10n.tr(
          'preview.pickError',
          params: <String, String>{'error': '$error'},
        );
      });
    }
  }

  Future<void> _open(String path) async {
    final requestId = ++_requestId;
    _cancel?.cancel('Открыт новый файл');
    final cancel = CancellationToken();
    _cancel = cancel;
    final l10n = AppLocalizations.of(context);
    setState(() {
      _loading = true;
      _error = null;
      _document = null;
      _currentPath = path;
    });
    try {
      final doc = await SafePreviewService.open(
        File(path),
        pdfEngine: ref.read(pdfEngineProvider),
        cancel: cancel,
        workDir: ref.read(appPathsProvider).tempRoot,
      );
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _loading = false;
        _document = doc;
        _error = null;
      });
    } on CancelledException {
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _loading = false;
        _document = null;
        _error = l10n.tr('preview.errorTitle');
      });
    } on SafePreviewException catch (error) {
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _loading = false;
        _document = null;
        _error = error.message;
      });
    } on Object catch (error) {
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _loading = false;
        _document = null;
        _error = '$error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('preview.title')),
        actions: <Widget>[
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton.icon(
              key: const Key('preview-pick-button'),
              onPressed: _loading ? null : _pickFile,
              icon: const Icon(Icons.folder_open_outlined),
              label: Text(l10n.tr('preview.chooseFile')),
              style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
            ),
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 900),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                _Banner(text: l10n.tr('preview.banner')),
                const SizedBox(height: 12),
                if (_currentPath != null) ...<Widget>[
                  Text(
                    l10n.tr(
                      'preview.source',
                      params: <String, String>{
                        'name': _baseName(_currentPath!),
                      },
                    ),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 8),
                ],
                if (_loading)
                  Row(
                    children: <Widget>[
                      const Icon(Icons.hourglass_empty, size: 20),
                      const SizedBox(width: 8),
                      Expanded(child: Text(l10n.tr('preview.loading'))),
                    ],
                  )
                else if (_error != null)
                  _ErrorCard(
                    title: l10n.tr('preview.errorTitle'),
                    message: _error!,
                    onRetry: _currentPath == null
                        ? null
                        : () => _open(_currentPath!),
                  )
                else if (_document != null)
                  _DocumentView(document: _document!)
                else
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 24),
                    child: EmptyState(
                      icon: Icons.verified_user_outlined,
                      title: l10n.tr('preview.emptyTitle'),
                      message: l10n.tr('preview.emptySubtitle'),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.tertiaryContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(
            Icons.verified_user_outlined,
            color: theme.colorScheme.onTertiaryContainer,
            size: 20,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onTertiaryContainer,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ErrorCard extends StatelessWidget {
  const _ErrorCard({required this.title, required this.message, this.onRetry});

  final String title;
  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: theme.colorScheme.errorContainer,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                Icons.error_outline,
                color: theme.colorScheme.onErrorContainer,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: theme.colorScheme.onErrorContainer,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            message,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onErrorContainer,
            ),
          ),
          if (onRetry != null) ...<Widget>[
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh),
              label: Text(l10n.tr('common.retry')),
              style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
            ),
          ],
        ],
      ),
    );
  }
}

class _DocumentView extends StatelessWidget {
  const _DocumentView({required this.document});

  final SafePreviewDocument document;

  IconData get _kindIcon => switch (document.kind) {
    SafePreviewKind.pdf => Icons.picture_as_pdf_outlined,
    SafePreviewKind.docx => Icons.description_outlined,
    SafePreviewKind.xlsx => Icons.table_chart_outlined,
    SafePreviewKind.pptx => Icons.slideshow_outlined,
    SafePreviewKind.odf => Icons.article_outlined,
    SafePreviewKind.rtf => Icons.text_snippet_outlined,
    SafePreviewKind.epub => Icons.menu_book_outlined,
    SafePreviewKind.eml => Icons.mail_outline,
    SafePreviewKind.msg => Icons.mail_outline,
  };

  String _kindKey(SafePreviewKind kind) => switch (kind) {
    SafePreviewKind.pdf => 'preview.kind.pdf',
    SafePreviewKind.docx => 'preview.kind.docx',
    SafePreviewKind.xlsx => 'preview.kind.xlsx',
    SafePreviewKind.pptx => 'preview.kind.pptx',
    SafePreviewKind.odf => 'preview.kind.odf',
    SafePreviewKind.rtf => 'preview.kind.rtf',
    SafePreviewKind.epub => 'preview.kind.epub',
    SafePreviewKind.eml => 'preview.kind.eml',
    SafePreviewKind.msg => 'preview.kind.msg',
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final doc = document;
    final title = (doc.title ?? '').trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(_kindIcon, color: theme.colorScheme.primary),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      l10n.tr(_kindKey(doc.kind)),
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: 2),
                    SelectableText(
                      doc.sourceName,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    if (title.isNotEmpty &&
                        title != doc.sourceName) ...<Widget>[
                      const SizedBox(height: 4),
                      SelectableText(
                        l10n.tr(
                          'preview.titleLine',
                          params: <String, String>{'title': title},
                        ),
                        style: theme.textTheme.bodyMedium,
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
        if (doc.warnings.isNotEmpty) ...<Widget>[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: theme.colorScheme.tertiaryContainer,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Icon(
                      Icons.warning_amber_rounded,
                      size: 20,
                      color: theme.colorScheme.onTertiaryContainer,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      l10n.tr('preview.warnings'),
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: theme.colorScheme.onTertiaryContainer,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                for (final warning in doc.warnings)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: Text(
                      '• $warning',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onTertiaryContainer,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 16),
        if (doc.kind == SafePreviewKind.pdf)
          _buildPdf(context, theme, l10n, doc)
        else
          _buildText(theme, l10n, doc),
        if (doc.attachments.isNotEmpty) ...<Widget>[
          const SizedBox(height: 16),
          Text(
            l10n.tr(
              'preview.attachments',
              params: <String, String>{'count': '${doc.attachments.length}'},
            ),
            style: theme.textTheme.titleSmall,
          ),
          const SizedBox(height: 6),
          for (var i = 0; i < doc.attachments.length; i++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                children: <Widget>[
                  Icon(
                    Icons.attach_file,
                    size: 18,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      doc.attachments[i],
                      style: theme.textTheme.bodyMedium,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (i < doc.attachmentSizes.length) ...<Widget>[
                    const SizedBox(width: 8),
                    Text(
                      _formatBytes(doc.attachmentSizes[i]),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          const SizedBox(height: 4),
          Text(
            l10n.tr('preview.attachmentsNote'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildPdf(
    BuildContext context,
    ThemeData theme,
    AppLocalizations l10n,
    SafePreviewDocument doc,
  ) {
    if (doc.pageImages.isEmpty) {
      return Text(
        l10n.tr('preview.pagesEmpty'),
        style: theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      );
    }
    final rendered = doc.renderedPages ?? doc.pageImages.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (doc.pageCount != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              l10n.tr(
                'preview.pdfSummary',
                params: <String, String>{
                  'shown': '$rendered',
                  'total': '${doc.pageCount}',
                },
              ),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        for (var i = 0; i < doc.pageImages.length; i++) ...<Widget>[
          Text(
            l10n.tr('preview.page', params: <String, String>{'n': '${i + 1}'}),
            style: theme.textTheme.labelLarge,
          ),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerLowest,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: theme.colorScheme.outlineVariant),
            ),
            child: Align(
              alignment: Alignment.centerLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 820),
                child: Image.memory(
                  doc.pageImages[i],
                  fit: BoxFit.contain,
                  semanticLabel: l10n.tr(
                    'preview.page',
                    params: <String, String>{'n': '${i + 1}'},
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
        ],
      ],
    );
  }

  Widget _buildText(
    ThemeData theme,
    AppLocalizations l10n,
    SafePreviewDocument doc,
  ) {
    final text = (doc.text ?? '').trim();
    if (text.isEmpty) {
      return Text(
        l10n.tr('preview.noText'),
        style: theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(l10n.tr('preview.textTitle'), style: theme.textTheme.titleSmall),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(12),
          ),
          child: SelectableText(text, style: theme.textTheme.bodyMedium),
        ),
      ],
    );
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes Б';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} КБ';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} МБ';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} ГБ';
  }
}

String _baseName(String path) {
  final normalized = path.replaceAll('\\', '/');
  final index = normalized.lastIndexOf('/');
  if (index < 0) return normalized;
  final name = normalized.substring(index + 1);
  return name.isEmpty ? normalized : name;
}
