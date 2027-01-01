/// Контент, адаптированный из локальных проектов-доноров (`donors/`).
///
/// Проект персональный: ограничения лицензий доноров не применяются
/// (`AGENTS.md` §1.7). Происхождение каждого блока указано в [source], а
/// скопированные файлы — в `assets/fonts/DONORS.md`.
library;

/// Происхождение фрагмента контента.
class DonorSource {
  const DonorSource({
    required this.project,
    required this.repository,
    required this.license,
    required this.what,
  });

  final String project;
  final String repository;
  final String license;

  /// Что именно заимствовано/адаптировано.
  final String what;
}

/// Кураторский список источников заимствованного контента.
const List<DonorSource> kDonorSources = <DonorSource>[
  DonorSource(
    project: 'File Converter',
    repository: 'Tichau/FileConverter',
    license: 'GPL-3.0',
    what: 'Пресеты конвертации (MP4 24 к/с, MP3 32 кбит/с, WAV 48 кГц) и их XML-настройки',
  ),
  DonorSource(
    project: 'Image Toolbox',
    repository: 'T8RIN/ImageToolbox',
    license: 'Apache-2.0',
    what: 'Шрифт Montserrat для акцентной типографики, идеи палитры и набора фильтров',
  ),
  DonorSource(
    project: 'ConvertX',
    repository: 'C4illin/ConvertX',
    license: 'AGPL-3.0',
    what: 'Каталог семейств форматов и направлений конвертации',
  ),
  DonorSource(
    project: 'SnapOtter',
    repository: 'snapotter-hq/SnapOtter',
    license: 'AGPL-3.0 (dual: AGPL-3.0 + commercial)',
    what: 'Подборки инструментов, подсказки по обработке файлов и структура каталога утилит',
  ),
  DonorSource(
    project: 'Stirling-PDF',
    repository: 'Stirling-Tools/Stirling-PDF',
    license: 'MIT (open-core: отдельные каталоги под своими лицензиями)',
    what:
        'Группировка PDF-инструментов, подсказки по безопасности и приватности',
  ),
  DonorSource(
    project: 'Umi-OCR',
    repository: 'hiroi-sora/Umi-OCR',
    license: 'MIT',
    what: 'Режимы раскладки текста, игнорируемые области, подсказки OCR-студии',
  ),
  DonorSource(
    project: 'OneBox',
    repository: 'wangzhishou/OneBox',
    license: 'Apache-2.0',
    what: 'Идеи утилит (контрольные суммы, текст/Base64, QR) и подсказки',
  ),
  DonorSource(
    project: 'VERT',
    repository: 'VERT-sh/VERT',
    license: 'AGPL-3.0',
    what: 'Принципы локальной конвертации и категоризация форматов',
  ),
  DonorSource(
    project: 'Thumbwright',
    repository: 'DailenG/Thumbwright',
    license: 'GPL-3.0-or-later',
    what: 'Идеи контекстного меню и миниатюр Проводника, RAW/HEIC, настроек Workbench и диагностики',
  ),
];

/// Подборка инструментов для хаба и командной палитры.
class ToolCollection {
  const ToolCollection({
    required this.id,
    required this.titleRu,
    required this.titleEn,
    required this.descriptionRu,
    required this.descriptionEn,
    required this.toolIds,
    required this.source,
  });

  final String id;
  final String titleRu;
  final String titleEn;
  final String descriptionRu;
  final String descriptionEn;

  /// Идентификаторы [ToolCatalog.entries] (и дополнительные утилиты).
  final List<String> toolIds;
  final String source;

  String title(String languageCode) => languageCode == 'en' ? titleEn : titleRu;
  String description(String languageCode) =>
      languageCode == 'en' ? descriptionEn : descriptionRu;
}

/// Подборки, собранные по мотивам каталогов доноров.
const List<ToolCollection> kToolCollections = <ToolCollection>[
  ToolCollection(
    id: 'pdf-suite',
    titleRu: 'PDF-пакет',
    titleEn: 'PDF suite',
    descriptionRu: 'Сборка, редакция, формы, подписи и архивные форматы в одном рабочем пространстве',
    descriptionEn: 'Assembly, redaction, forms, signatures and archival formats in one workspace',
    toolIds: <String>['pdf', 'documents', 'preview'],
    source: 'Stirling-PDF',
  ),
  ToolCollection(
    id: 'scan-ocr',
    titleRu: 'Сканы и распознавание',
    titleEn: 'Scans and OCR',
    descriptionRu: 'Камера, распознавание текста, раскладка колонок, реквизиты и поиск по документам',
    descriptionEn: 'Camera, text recognition, column layout, requisites and document search',
    toolIds: <String>['scanner', 'ocr', 'images', 'preview'],
    source: 'Umi-OCR / OneBox',
  ),
  ToolCollection(
    id: 'media-images',
    titleRu: 'Медиа и графика',
    titleEn: 'Media and graphics',
    descriptionRu: 'Пакетная обработка изображений, разрезание и коррекция, перекодирование медиа и субтитры',
    descriptionEn: 'Batch image processing, split and adjust, media transcoding and subtitles',
    toolIds: <String>['images', 'media'],
    source: 'ImageToolbox / Thumbwright',
  ),
  ToolCollection(
    id: 'convert-archive',
    titleRu: 'Конвертация и архивы',
    titleEn: 'Conversion and archives',
    descriptionRu: 'Документы, книги, таблицы, почта, медиа и безопасные архивы с проверкой целостности',
    descriptionEn: 'Documents, books, spreadsheets, mail, media and safe archives with integrity checks',
    toolIds: <String>['documents', 'archives', 'media'],
    source: 'ConvertX / VERT / FileConverter',
  ),
  ToolCollection(
    id: 'utilities',
    titleRu: 'Быстрые утилиты',
    titleEn: 'Quick utilities',
    descriptionRu: 'Контрольные суммы, QR-коды, текст и Base64 — офлайн, без отправки данных',
    descriptionEn:
        'Checksums, QR codes, text and Base64 — offline, without sending data',
    toolIds: <String>['checksum', 'qr', 'text', 'preview'],
    source: 'OneBox / SnapOtter',
  ),
];

/// Подсказка/совет для главной, онбординга и пустых состояний.
class DonorTip {
  const DonorTip({
    required this.id,
    required this.category,
    required this.titleRu,
    required this.titleEn,
    required this.bodyRu,
    required this.bodyEn,
    required this.source,
  });

  final String id;
  final String category;
  final String titleRu;
  final String titleEn;
  final String bodyRu;
  final String bodyEn;
  final String source;

  String title(String languageCode) => languageCode == 'en' ? titleEn : titleRu;
  String body(String languageCode) => languageCode == 'en' ? bodyEn : bodyRu;
}

/// Кураторские подсказки из документации и интерфейсов доноров.
const List<DonorTip> kDonorTips = <DonorTip>[
  DonorTip(
    id: 'offline',
    category: 'privacy',
    titleRu: 'Файлы остаются на устройстве',
    titleEn: 'Files stay on your device',
    bodyRu: 'Обработка, OCR, конвертация и поиск выполняются локально. Сеть используется только для явной проверки обновлений и установки компонентов из нашего репозитория.',
    bodyEn: 'Processing, OCR, conversion and search run locally. The network is used only for explicit update checks and installing components from our repository.',
    source: 'SnapOtter / VERT',
  ),
  DonorTip(
    id: 'redact',
    category: 'pdf',
    titleRu: 'Редакция PDF необратима',
    titleEn: 'PDF redaction is irreversible',
    bodyRu: 'После True Redaction текст и пиксели под областью физически удаляются из файла — проверьте копию перед публикацией.',
    bodyEn: 'After True Redaction, text and pixels under the area are physically removed from the file — review the copy before publishing.',
    source: 'Stirling-PDF',
  ),
  DonorTip(
    id: 'ocr-layout',
    category: 'ocr',
    titleRu: 'Колонки и служебные поля',
    titleEn: 'Columns and service fields',
    bodyRu: 'Для многоколоночных страниц выберите раскладку «Несколько колонок», а колонтитулы и штампы исключите игнорируемыми областями.',
    bodyEn: 'For multi-column pages choose a multi-column layout, and exclude page headers and stamps with ignored regions.',
    source: 'Umi-OCR',
  ),
  DonorTip(
    id: 'image-size',
    category: 'image',
    titleRu: 'Жёсткий лимит размера',
    titleEn: 'Strict size limit',
    bodyRu: 'Инструмент «Сжать до размера» подбирает качество и масштаб итеративно, а исходный файл не изменяется — результат сохраняется рядом.',
    bodyEn: 'Compress to size tunes quality and dimensions iteratively, and the source file is never changed — the result is saved next to it.',
    source: 'ImageToolbox / OneBox',
  ),
  DonorTip(
    id: 'archive-check',
    category: 'archive',
    titleRu: 'Проверяйте архивы до распаковки',
    titleEn: 'Check archives before extraction',
    bodyRu: 'Просмотр содержимого и проверка целостности помогают заметить повреждённые или подозрительные пути до записи файлов на диск.',
    bodyEn: 'Listing contents and testing integrity help catch damaged or suspicious paths before writing files to disk.',
    source: 'ConvertX / OneBox',
  ),
  DonorTip(
    id: 'checksum',
    category: 'utility',
    titleRu: 'Сверяйте контрольные суммы',
    titleEn: 'Verify checksums',
    bodyRu: 'SHA-256 из манифеста или письма можно сравнить с локальным файлом во встроенной утилите — без копирования файла наружу.',
    bodyEn: 'Compare a SHA-256 from a manifest or email against a local file with the built-in tool — without sending the file anywhere.',
    source: 'OneBox',
  ),
  DonorTip(
    id: 'preview',
    category: 'security',
    titleRu: 'Безопасный просмотр входящих',
    titleEn: 'Safe preview of incoming files',
    bodyRu: 'PDF, DOCX, EML и MSG открываются в изолированном режиме: макросы, скрипты и внешние ссылки не выполняются.',
    bodyEn: 'PDF, DOCX, EML and MSG open in isolated mode: macros, scripts and external links are not executed.',
    source: 'SnapOtter / Stirling-PDF',
  ),
  DonorTip(
    id: 'batch-rename',
    category: 'documents',
    titleRu: 'Шаблоны для тысяч файлов',
    titleEn: 'Templates for thousands of files',
    bodyRu: 'Используйте {date}, {counter:03d}, {orig_name} и regex-группы, чтобы привести имена к единому виду; предпросмотр покажет результат до переименования.',
    bodyEn: 'Use {date}, {counter:03d}, {orig_name} and regex groups to normalize names; the preview shows the result before renaming.',
    source: 'OneBox / FileConverter',
  ),
];

/// Язык контента по коду локали приложения.
String donorLanguage(String languageCode) => languageCode == 'en' ? 'en' : 'ru';
