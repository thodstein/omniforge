import 'package:material_ui/material_ui.dart';

import '../../core/content/donor_content.dart';
import '../archive_tools/archive_tools_screen.dart';
import '../convert/document_tools_screen.dart';
import '../image_tools/image_tools_screen.dart';
import '../library/library_screen.dart';
import '../media_tools/media_tools_screen.dart';
import '../ocr/ocr_tools_screen.dart';
import '../pdf_tools/pdf_tools_screen.dart';
import '../pipelines/pipelines_screen.dart';
import '../pipelines/schedules_screen.dart';
import '../preview/safe_preview_screen.dart';
import '../scanner/scanner_screen.dart';
import '../screenshot/screenshot_studio_screen.dart';
import '../utilities/checksum_tool_screen.dart';
import '../utilities/markdown_editor_screen.dart';
import '../utilities/qr_tool_screen.dart';
import '../utilities/text_tools_screen.dart';
import '../utilities/unit_converter_screen.dart';

/// Категория инструмента для хаба, поиска и командной палитры.
///
/// Порядок соответствует пользовательским задачам: работа с документами и
/// сканами, PDF, изображениями, медиа, архивами, автоматизацией,
/// безопасностью и быстрыми утилитами.
enum ToolCategory {
  documents,
  pdf,
  images,
  media,
  archives,
  automation,
  security,
  utilities;

  String get titleKey => 'tools.category.$name';
}

/// Описание инструмента OmniForge (единый реестр для хаба и Ctrl+K).
class ToolEntry {
  const ToolEntry({
    required this.id,
    required this.icon,
    required this.titleKey,
    required this.descriptionKey,
    required this.category,
    required this.builder,
    this.keywords = const <String>[],
  });

  final String id;
  final IconData icon;
  final String titleKey;
  final String descriptionKey;
  final ToolCategory category;
  final WidgetBuilder builder;

  /// Дополнительные ключевые слова для поиска (ru/en).
  final List<String> keywords;
}

/// Единый каталог локальных инструментов.
abstract final class ToolCatalog {
  static const List<ToolEntry> entries = <ToolEntry>[
    ToolEntry(
      id: 'images',
      icon: Icons.image_outlined,
      titleKey: 'tools.images.title',
      descriptionKey: 'tools.images.desc',
      category: ToolCategory.images,
      keywords: <String>[
        'изображения',
        'фото',
        'сжатие',
        'ресайз',
        'exif',
        'gps',
        'разрезать',
        'сетка',
        'фильтры',
        'коррекция',
        'images',
        'photo',
        'resize',
        'compress',
        'split',
        'adjust',
      ],
      builder: _buildImageTools,
    ),
    ToolEntry(
      id: 'pdf',
      icon: Icons.picture_as_pdf_outlined,
      titleKey: 'tools.pdf.title',
      descriptionKey: 'tools.pdf.desc',
      category: ToolCategory.pdf,
      keywords: <String>[
        'pdf',
        'страницы',
        'сжатие',
        'подпись',
        'redact',
        'водяной знак',
        'формы',
        'pdfa',
        'merge',
        'split',
        'метаданные',
        'свойства',
        'аннотации',
        'flatten',
        'в изображения',
        'metadata',
        'to images',
      ],
      builder: _buildPdfTools,
    ),
    ToolEntry(
      id: 'ocr',
      icon: Icons.text_snippet_outlined,
      titleKey: 'tools.ocr.title',
      descriptionKey: 'tools.ocr.desc',
      category: ToolCategory.documents,
      keywords: <String>[
        'ocr',
        'текст',
        'распознавание',
        'реквизиты',
        'таблицы',
        'поиск',
        'searchable',
        'recognize',
        'раскладка',
        'колонки',
        'игнорируемые области',
        'layout',
        'columns',
      ],
      builder: _buildOcrTools,
    ),
    ToolEntry(
      id: 'documents',
      icon: Icons.description_outlined,
      titleKey: 'tools.documents.title',
      descriptionKey: 'tools.documents.desc',
      category: ToolCategory.documents,
      keywords: <String>[
        'документы',
        'конвертация',
        'markdown',
        'docx',
        'xlsx',
        'переименование',
        'mail merge',
        'кодировки',
        'eml',
        'msg',
        'convert',
      ],
      builder: _buildDocumentTools,
    ),
    ToolEntry(
      id: 'media',
      icon: Icons.perm_media_outlined,
      titleKey: 'tools.media.title',
      descriptionKey: 'tools.media.desc',
      category: ToolCategory.media,
      keywords: <String>[
        'медиа',
        'видео',
        'аудио',
        'ffmpeg',
        'whisper',
        'субтитры',
        'транскрибация',
        'mp4',
        'mp3',
        'video',
        'audio',
        'кодек',
        'crf',
        'faststart',
        'codec',
      ],
      builder: _buildMediaTools,
    ),
    ToolEntry(
      id: 'archives',
      icon: Icons.folder_zip_outlined,
      titleKey: 'tools.archives.title',
      descriptionKey: 'tools.archives.desc',
      category: ToolCategory.archives,
      keywords: <String>[
        'архивы',
        'zip',
        '7z',
        'rar',
        'tar',
        'распаковка',
        'упаковка',
        'archive',
        'extract',
      ],
      builder: _buildArchiveTools,
    ),
    ToolEntry(
      id: 'pipelines',
      icon: Icons.account_tree_outlined,
      titleKey: 'tools.pipelines.title',
      descriptionKey: 'tools.pipelines.desc',
      category: ToolCategory.automation,
      keywords: <String>[
        'пайплайны',
        'автоматизация',
        'шаблоны',
        'горячие папки',
        'pipeline',
        'automation',
        'template',
      ],
      builder: _buildPipelines,
    ),
    ToolEntry(
      id: 'schedules',
      icon: Icons.schedule_outlined,
      titleKey: 'schedules.openSchedules',
      descriptionKey: 'schedules.subtitle',
      category: ToolCategory.automation,
      keywords: <String>[
        'расписания',
        'cron',
        'планировщик',
        'автозапуск',
        'schedules',
        'scheduler',
      ],
      builder: _buildSchedules,
    ),
    ToolEntry(
      id: 'library',
      icon: Icons.local_library_outlined,
      titleKey: 'library.title',
      descriptionKey: 'library.subtitle',
      category: ToolCategory.documents,
      keywords: <String>[
        'библиотека',
        'файлы',
        'документы',
        'поиск',
        'library',
        'files',
        'documents',
      ],
      builder: _buildLibrary,
    ),
    ToolEntry(
      id: 'screenshot',
      icon: Icons.screenshot_outlined,
      titleKey: 'screenshot.title',
      descriptionKey: 'screenshot.emptyHint',
      category: ToolCategory.images,
      keywords: <String>[
        'скриншот',
        'снимок экрана',
        'аннотации',
        'разметка',
        'стрелка',
        'текст',
        'размытие',
        'screenshot',
        'annotate',
        'markup',
      ],
      builder: _buildScreenshotStudio,
    ),
    ToolEntry(
      id: 'preview',
      icon: Icons.verified_user_outlined,
      titleKey: 'tools.preview.title',
      descriptionKey: 'tools.preview.desc',
      category: ToolCategory.security,
      keywords: <String>[
        'просмотр',
        'безопасный',
        'preview',
        'safe',
        'эмл',
        'msg',
        'docx',
      ],
      builder: _buildPreview,
    ),
    ToolEntry(
      id: 'scanner',
      icon: Icons.document_scanner_outlined,
      titleKey: 'tools.scanner.title',
      descriptionKey: 'tools.scanner.desc',
      category: ToolCategory.documents,
      keywords: <String>[
        'сканер',
        'камера',
        'сканирование',
        'скан',
        'scanner',
        'camera',
      ],
      builder: _buildScanner,
    ),
    ToolEntry(
      id: 'checksum',
      icon: Icons.fingerprint,
      titleKey: 'utilities.checksum.title',
      descriptionKey: 'utilities.checksum.subtitle',
      category: ToolCategory.utilities,
      keywords: <String>[
        'контрольная сумма',
        'хеш',
        'хэш',
        'sha256',
        'sha-256',
        'sha512',
        'sha1',
        'md5',
        'checksum',
        'hash',
      ],
      builder: _buildChecksum,
    ),
    ToolEntry(
      id: 'qr',
      icon: Icons.qr_code_2,
      titleKey: 'utilities.qr.title',
      descriptionKey: 'utilities.qr.subtitle',
      category: ToolCategory.utilities,
      keywords: <String>[
        'qr',
        'qr-код',
        'штрихкод',
        'генерация qr',
        'распознавание qr',
        'barcode',
      ],
      builder: _buildQr,
    ),
    ToolEntry(
      id: 'text',
      icon: Icons.text_fields,
      titleKey: 'utilities.textTools.title',
      descriptionKey: 'utilities.textTools.subtitle',
      category: ToolCategory.utilities,
      keywords: <String>[
        'текст',
        'base64',
        'url',
        'регистр',
        'подсчёт символов',
        'text',
        'encode',
        'decode',
      ],
      builder: _buildTextTools,
    ),
    ToolEntry(
      id: 'unit-converter',
      icon: Icons.straighten_outlined,
      titleKey: 'utilities.unitConverter.title',
      descriptionKey: 'utilities.unitConverter.subtitle',
      category: ToolCategory.utilities,
      keywords: <String>[
        'единицы',
        'конвертер',
        'длина',
        'масса',
        'температура',
        'площадь',
        'объём',
        'скорость',
        'units',
        'converter',
      ],
      builder: _buildUnitConverter,
    ),
    ToolEntry(
      id: 'markdown-editor',
      icon: Icons.edit_note_outlined,
      titleKey: 'utilities.markdownEditor.title',
      descriptionKey: 'utilities.markdownEditor.subtitle',
      category: ToolCategory.utilities,
      keywords: <String>[
        'markdown',
        'редактор',
        'предпросмотр',
        'заметки',
        'md',
        'editor',
        'preview',
      ],
      builder: _buildMarkdownEditor,
    ),
  ];

  static ToolEntry? byId(String id) {
    for (final entry in entries) {
      if (entry.id == id) return entry;
    }
    return null;
  }

  /// Уникальные инструменты подборки в порядке списка `toolIds`.
  ///
  /// Дубликаты и отсутствующие в каталоге идентификаторы отбрасываются, чтобы
  /// счётчики подборок всегда совпадали с числом реально доступных карточек.
  static List<ToolEntry> entriesForCollection(ToolCollection collection) {
    final seen = <String>{};
    return <ToolEntry>[
      for (final id in collection.toolIds)
        if (seen.add(id)) ...<ToolEntry>[
          if (byId(id) case final ToolEntry entry) entry,
        ],
    ];
  }

  static Widget _buildImageTools(BuildContext context) =>
      const ImageToolsScreen();
  static Widget _buildPdfTools(BuildContext context) => const PdfToolsScreen();
  static Widget _buildOcrTools(BuildContext context) => const OcrToolsScreen();
  static Widget _buildDocumentTools(BuildContext context) =>
      const DocumentToolsScreen();
  static Widget _buildMediaTools(BuildContext context) =>
      const MediaToolsScreen();
  static Widget _buildArchiveTools(BuildContext context) =>
      const ArchiveToolsScreen();
  static Widget _buildPipelines(BuildContext context) =>
      const PipelinesScreen();
  static Widget _buildSchedules(BuildContext context) =>
      const SchedulesScreen();
  static Widget _buildLibrary(BuildContext context) => const LibraryScreen();
  static Widget _buildScreenshotStudio(BuildContext context) =>
      const ScreenshotStudioScreen();
  static Widget _buildPreview(BuildContext context) =>
      const SafePreviewScreen();
  static Widget _buildScanner(BuildContext context) => const ScannerScreen();
  static Widget _buildChecksum(BuildContext context) =>
      const ChecksumToolScreen();
  static Widget _buildQr(BuildContext context) => const QrToolScreen();
  static Widget _buildTextTools(BuildContext context) =>
      const TextToolsScreen();
  static Widget _buildUnitConverter(BuildContext context) =>
      const UnitConverterScreen();
  static Widget _buildMarkdownEditor(BuildContext context) =>
      const MarkdownEditorScreen();
}
