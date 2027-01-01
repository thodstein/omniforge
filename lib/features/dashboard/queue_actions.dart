import 'package:material_ui/material_ui.dart';

import '../archive_tools/archive_tools_screen.dart';
import '../convert/document_tools_screen.dart';
import '../image_tools/image_tools_screen.dart';
import '../media_tools/media_tools_screen.dart';
import '../ocr/ocr_tools_screen.dart';
import '../pdf_tools/pdf_tools_screen.dart';
import '../pipelines/pipelines_screen.dart';
import 'import_queue_controller.dart';

/// Контекстное действие над элементом очереди импорта.
///
/// [builder] открывает экран инструмента; если он `null`, действие открывает
/// встроенный диалог предпросмотра файла (`preview`).
class QueueAction {
  const QueueAction({
    required this.id,
    required this.icon,
    required this.chipKey,
    required this.titleKey,
    this.builder,
  });

  final String id;
  final IconData icon;

  /// Короткая подпись чипа (`dashboard.chip.*`).
  final String chipKey;

  /// Полное название инструмента для меню и подсказки (`tools.*.title`).
  final String titleKey;
  final WidgetBuilder? builder;

  bool get isPreview => builder == null;
}

/// Подходящие операции для файла/папки очереди по расширению и виду.
///
/// Для файлов всегда добавляется предпросмотр; для папок — архивы и запуск
/// конвейера. Набор действий соответствует каталогу инструментов OmniForge.
List<QueueAction> queueActionsForItem(ImportItem item) {
  final path = item.path;
  final actions = <QueueAction>[];

  void add(
    String id,
    IconData icon,
    String chipKey,
    String titleKey,
    WidgetBuilder builder,
  ) {
    actions.add(
      QueueAction(
        id: id,
        icon: icon,
        chipKey: chipKey,
        titleKey: titleKey,
        builder: builder,
      ),
    );
  }

  if (item.isDirectory) {
    add(
      'archives',
      Icons.folder_zip_outlined,
      'dashboard.chip.archives',
      'tools.archives.title',
      (_) => ArchiveToolsScreen(initialFiles: <String>[path]),
    );
    add(
      'pipelines',
      Icons.account_tree_outlined,
      'dashboard.chip.pipeline',
      'tools.pipelines.title',
      (_) => PipelinesScreen(initialRunFiles: <String>[path]),
    );
    return actions;
  }

  switch (item.kindKey) {
    case 'dashboard.kind.image':
      add(
        'images',
        Icons.image_outlined,
        'dashboard.chip.images',
        'tools.images.title',
        (_) => ImageToolsScreen(initialFiles: <String>[path]),
      );
      add(
        'ocr',
        Icons.text_snippet_outlined,
        'dashboard.chip.ocr',
        'tools.ocr.title',
        (_) => OcrToolsScreen(initialFiles: <String>[path]),
      );
      add(
        'pdf',
        Icons.picture_as_pdf_outlined,
        'dashboard.chip.pdf',
        'tools.pdf.title',
        (_) => PdfToolsScreen(initialFiles: <String>[path]),
      );
      add(
        'pipelines',
        Icons.account_tree_outlined,
        'dashboard.chip.pipeline',
        'tools.pipelines.title',
        (_) => PipelinesScreen(initialRunFiles: <String>[path]),
      );
    case 'dashboard.kind.pdf':
      add(
        'pdf',
        Icons.picture_as_pdf_outlined,
        'dashboard.chip.pdf',
        'tools.pdf.title',
        (_) => PdfToolsScreen(initialFiles: <String>[path]),
      );
      add(
        'ocr',
        Icons.text_snippet_outlined,
        'dashboard.chip.ocr',
        'tools.ocr.title',
        (_) => OcrToolsScreen(initialFiles: <String>[path]),
      );
      add(
        'pipelines',
        Icons.account_tree_outlined,
        'dashboard.chip.pipeline',
        'tools.pipelines.title',
        (_) => PipelinesScreen(initialRunFiles: <String>[path]),
      );
    case 'dashboard.kind.media':
    case 'dashboard.kind.audio':
      add(
        'media',
        Icons.perm_media_outlined,
        'dashboard.chip.media',
        'tools.media.title',
        (_) => MediaToolsScreen(initialFiles: <String>[path]),
      );
      add(
        'pipelines',
        Icons.account_tree_outlined,
        'dashboard.chip.pipeline',
        'tools.pipelines.title',
        (_) => PipelinesScreen(initialRunFiles: <String>[path]),
      );
    case 'dashboard.kind.archive':
      add(
        'archives',
        Icons.folder_zip_outlined,
        'dashboard.chip.archives',
        'tools.archives.title',
        (_) => ArchiveToolsScreen(initialFiles: <String>[path]),
      );
    default:
      add(
        'documents',
        Icons.description_outlined,
        'dashboard.chip.documents',
        'tools.documents.title',
        (_) => DocumentToolsScreen(initialFiles: <String>[path]),
      );
      add(
        'ocr',
        Icons.text_snippet_outlined,
        'dashboard.chip.ocr',
        'tools.ocr.title',
        (_) => OcrToolsScreen(initialFiles: <String>[path]),
      );
      add(
        'pipelines',
        Icons.account_tree_outlined,
        'dashboard.chip.pipeline',
        'tools.pipelines.title',
        (_) => PipelinesScreen(initialRunFiles: <String>[path]),
      );
  }
  actions.add(
    const QueueAction(
      id: 'preview',
      icon: Icons.visibility_outlined,
      chipKey: 'dashboard.chip.preview',
      titleKey: 'tools.preview.title',
    ),
  );
  return actions;
}
