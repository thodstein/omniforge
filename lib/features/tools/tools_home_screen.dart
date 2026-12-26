import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/l10n/app_localizations.dart';
import '../archive_tools/archive_tools_screen.dart';
import '../convert/document_tools_screen.dart';
import '../image_tools/image_tools_screen.dart';
import '../media_tools/media_tools_screen.dart';
import '../ocr/ocr_tools_screen.dart';
import '../pdf_tools/pdf_tools_screen.dart';
import '../pipelines/pipelines_screen.dart';
import '../preview/safe_preview_screen.dart';
import '../scanner/scanner_screen.dart';

class _ToolEntry {
  const _ToolEntry({
    required this.id,
    required this.icon,
    required this.titleKey,
    required this.descriptionKey,
    required this.builder,
  });

  final String id;
  final IconData icon;
  final String titleKey;
  final String descriptionKey;
  final WidgetBuilder builder;
}

/// Хаб локальных инструментов OmniForge. Карточки появляются по мере реализации
/// модулей ТЗ (изображения, сканер, PDF-студия, OCR, медиа, архивы, документы, пайплайны).
class ToolsHomeScreen extends ConsumerWidget {
  const ToolsHomeScreen({super.key});

  static final List<_ToolEntry> _tools = <_ToolEntry>[
    _ToolEntry(
      id: 'images',
      icon: Icons.image_outlined,
      titleKey: 'tools.images.title',
      descriptionKey: 'tools.images.desc',
      builder: (_) => const ImageToolsScreen(),
    ),
    _ToolEntry(
      id: 'pdf',
      icon: Icons.picture_as_pdf_outlined,
      titleKey: 'tools.pdf.title',
      descriptionKey: 'tools.pdf.desc',
      builder: (_) => const PdfToolsScreen(),
    ),
    _ToolEntry(
      id: 'scanner',
      icon: Icons.document_scanner_outlined,
      titleKey: 'tools.scanner.title',
      descriptionKey: 'tools.scanner.desc',
      builder: (_) => const ScannerScreen(),
    ),
    _ToolEntry(
      id: 'ocr',
      icon: Icons.text_snippet_outlined,
      titleKey: 'tools.ocr.title',
      descriptionKey: 'tools.ocr.desc',
      builder: (_) => const OcrToolsScreen(),
    ),
    _ToolEntry(
      id: 'media',
      icon: Icons.perm_media_outlined,
      titleKey: 'tools.media.title',
      descriptionKey: 'tools.media.desc',
      builder: (_) => const MediaToolsScreen(),
    ),
    _ToolEntry(
      id: 'archives',
      icon: Icons.folder_zip_outlined,
      titleKey: 'tools.archives.title',
      descriptionKey: 'tools.archives.desc',
      builder: (_) => const ArchiveToolsScreen(),
    ),
    _ToolEntry(
      id: 'documents',
      icon: Icons.description_outlined,
      titleKey: 'tools.documents.title',
      descriptionKey: 'tools.documents.desc',
      builder: (_) => const DocumentToolsScreen(),
    ),
    _ToolEntry(
      id: 'pipelines',
      icon: Icons.account_tree_outlined,
      titleKey: 'tools.pipelines.title',
      descriptionKey: 'tools.pipelines.desc',
      builder: (_) => const PipelinesScreen(),
    ),
    _ToolEntry(
      id: 'preview',
      icon: Icons.verified_user_outlined,
      titleKey: 'tools.preview.title',
      descriptionKey: 'tools.preview.desc',
      builder: (_) => const SafePreviewScreen(),
    ),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final l10n = context;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final columns = width >= 1180
            ? 3
            : width >= 760
            ? 2
            : 1;
        const spacing = 12.0;
        final innerWidth = width - 40;
        final tileWidth = (innerWidth - spacing * (columns - 1)) / columns;
        return SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                l10n.tr('tools.title'),
                style: theme.textTheme.headlineSmall,
              ),
              const SizedBox(height: 2),
              Text(
                l10n.tr('tools.subtitle'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: spacing,
                runSpacing: spacing,
                children: <Widget>[
                  for (final tool in _tools)
                    SizedBox(
                      width: tileWidth > 420 ? 420 : tileWidth,
                      child: _ToolCard(tool: tool),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

class _ToolCard extends StatelessWidget {
  const _ToolCard({required this.tool});

  final _ToolEntry tool;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () =>
            Navigator.of(context)
                .push(MaterialPageRoute<void>(builder: tool.builder)),
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.primaryContainer,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(
                  tool.icon,
                  color: theme.colorScheme.onPrimaryContainer,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      l10n.tr(tool.titleKey),
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      l10n.tr(tool.descriptionKey),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      l10n.tr('tools.open'),
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
