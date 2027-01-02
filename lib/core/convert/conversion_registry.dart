/// Декларативный реестр курируемых конвертаций OmniForge (Этап 5).
///
/// Идея заимствована из ConvertX: матрица «входное расширение → конвертер →
/// целевые форматы», но с курируемым списком проверенных/поддерживаемых пар
/// (без декларации сотен тысяч непроверенных комбинаций). UI и задания
/// используют реестр для подсказки доступных целевых форматов и выбора
/// конвертера по приоритету и фактической доступности движка.
library;

/// Категория конвертации (для группировки в UI и выбора экрана).
enum ConversionCategory {
  office,
  document,
  book,
  data,
  media,
  email,
  contacts,
  image;

  String get titleKey => switch (this) {
    ConversionCategory.office => 'convert.category.office',
    ConversionCategory.document => 'convert.category.document',
    ConversionCategory.book => 'convert.category.book',
    ConversionCategory.data => 'convert.category.data',
    ConversionCategory.media => 'convert.category.media',
    ConversionCategory.email => 'convert.category.email',
    ConversionCategory.contacts => 'convert.category.contacts',
    ConversionCategory.image => 'convert.category.image',
  };
}

/// Идентификаторы конвертеров (совпадают с id движков/сервисов).
abstract final class ConverterIds {
  static const String libreOffice = 'libreoffice';
  static const String pandoc = 'pandoc';
  static const String djvuLibre = 'djvulibre';
  static const String book = 'book';
  static const String ffmpeg = 'ffmpeg';
  static const String data = 'data';
  static const String email = 'email';
  static const String vcard = 'vcard';
  static const String ics = 'ics';
  static const String pdfText = 'pdf-text';
  static const String imagePdf = 'image-pdf';
  static const String image = 'image';
  static const String markdown = 'markdown';
  static const String libreOfficeMarkdown = 'libreoffice-md';
}

/// Маршрут конвертации: входное расширение → целевое расширение.
class ConversionRoute {
  const ConversionRoute({
    required this.inputExtension,
    required this.outputExtension,
    required this.converterId,
    required this.category,
    this.priority = 10,
  });

  /// Каноническое входное расширение без точки (`docx`, `md`, `wav`, ...).
  final String inputExtension;

  /// Каноническое целевое расширение без точки; для псевдо-целей может
  /// содержать точку (`3cx.wav`, `h264.mp4`).
  final String outputExtension;

  /// Идентификатор конвертера из [ConverterIds].
  final String converterId;

  final ConversionCategory category;

  /// Чем меньше значение — тем приоритетнее маршрут при равной доступности.
  final int priority;

  @override
  String toString() =>
      '$inputExtension→$outputExtension ($converterId, p$priority)';

  @override
  bool operator ==(Object other) =>
      other is ConversionRoute &&
      other.inputExtension == inputExtension &&
      other.outputExtension == outputExtension &&
      other.converterId == converterId;

  @override
  int get hashCode => Object.hash(inputExtension, outputExtension, converterId);
}

/// Курируемая матрица конвертаций и вспомогательные функции.
abstract final class ConversionRegistry {
  /// Синонимы расширений, приводимые к каноническому виду.
  static const Map<String, String> aliases = <String, String>{
    'jpeg': 'jpg',
    'jpe': 'jpg',
    'jfif': 'jpg',
    'tif': 'tiff',
    'htm': 'html',
    'xhtml': 'html',
    'yml': 'yaml',
    'markdown': 'md',
    'mdown': 'md',
    'mkd': 'md',
    'mkdn': 'md',
    'text': 'txt',
    'djv': 'djvu',
    'wave': 'wav',
    'aif': 'aiff',
  };

  /// Составные псевдо-цели (не разбиваются по последней точке).
  static const Set<String> _compositeTargets = <String>{
    '3cx.wav',
    'h264.mp4',
    'h265.mp4',
    'h265.mkv',
    'h266.mp4',
    'h266.mkv',
    'av1.mp4',
  };

  /// Все курируемые маршруты (отсортированы по категории/входу/выходу).
  static final List<ConversionRoute> routes =
      List<ConversionRoute>.unmodifiable(_buildRoutes());

  /// Нормализует расширение (без точки, нижний регистр) с учётом [aliases].
  static String normalizeExtension(String extensionOrTarget) {
    var value = extensionOrTarget.trim().toLowerCase();
    while (value.startsWith('.')) {
      value = value.substring(1);
    }
    if (value.isEmpty) return value;
    if (_compositeTargets.contains(value)) return value;
    return aliases[value] ?? value;
  }

  /// Расширение файла (последний сегмент после точки, нижний регистр).
  ///
  /// Для составных имён входных файлов (например, `call.3cx.wav`) возвращается
  /// последнее расширение (`wav`), т.к. это обычный WAV-контейнер.
  static String extensionOfPath(String path) {
    final normalized = path.replaceAll('\\', '/');
    final slash = normalized.lastIndexOf('/');
    final name = slash >= 0 ? normalized.substring(slash + 1) : normalized;
    final dot = name.lastIndexOf('.');
    if (dot <= 0 || dot == name.length - 1) return '';
    return normalizeExtension(name.substring(dot + 1));
  }

  /// Имя файла без расширения (для составных входов отрезается последнее).
  static String baseNameWithoutExtension(String path) {
    final normalized = path.replaceAll('\\', '/');
    final slash = normalized.lastIndexOf('/');
    final name = slash >= 0 ? normalized.substring(slash + 1) : normalized;
    final dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }

  /// Является ли строка составной псевдо-целью (`3cx.wav`, `h264.mp4`).
  static bool isCompositeTarget(String target) =>
      _compositeTargets.contains(target.trim().toLowerCase());

  /// Доступные целевые расширения для входного [inputExtension].
  ///
  /// Возвращаются уникальные значения в порядке приоритета первого маршрута и
  /// затем по алфавиту внутри категории; один и тот же вход не предлагается как
  /// цель без необходимости (исключение — псевдо-цели вроде `h264.mp4` для mp4).
  static List<String> targetsFor(
    String inputExtension, {
    ConversionCategory? category,
  }) {
    final input = normalizeExtension(inputExtension);
    if (input.isEmpty) return const <String>[];
    final best = <String, ConversionRoute>{};
    for (final route in routes) {
      if (route.inputExtension != input) continue;
      if (category != null && route.category != category) continue;
      final existing = best[route.outputExtension];
      if (existing == null || route.priority < existing.priority) {
        best[route.outputExtension] = route;
      }
    }
    final entries = best.entries.toList(growable: false)
      ..sort((a, b) {
        final byPriority = a.value.priority.compareTo(b.value.priority);
        if (byPriority != 0) return byPriority;
        final byCategory = a.value.category.index.compareTo(
          b.value.category.index,
        );
        if (byCategory != 0) return byCategory;
        return a.key.compareTo(b.key);
      });
    return entries.map((entry) => entry.key).toList(growable: false);
  }

  /// Маршруты для конкретной пары, отсортированные по приоритету.
  static List<ConversionRoute> routesFor(
    String inputExtension,
    String targetExtension,
  ) {
    final input = normalizeExtension(inputExtension);
    final target = normalizeExtension(targetExtension);
    if (input.isEmpty || target.isEmpty) return const <ConversionRoute>[];
    final result =
        routes
            .where(
              (route) =>
                  route.inputExtension == input &&
                  route.outputExtension == target,
            )
            .toList(growable: false)
          ..sort((a, b) => a.priority.compareTo(b.priority));
    return result;
  }

  /// Категория пары (по первому маршруту) или `null`, если пара не поддержана.
  static ConversionCategory? categoryFor(
    String inputExtension,
    String targetExtension,
  ) {
    final list = routesFor(inputExtension, targetExtension);
    return list.isEmpty ? null : list.first.category;
  }

  /// Все входные расширения, для которых есть хотя бы один маршрут.
  static List<String> get inputExtensions {
    final set = <String>{for (final route in routes) route.inputExtension};
    final list = set.toList()..sort();
    return list;
  }

  /// Все целевые расширения.
  static List<String> get outputExtensions {
    final set = <String>{for (final route in routes) route.outputExtension};
    final list = set.toList()..sort();
    return list;
  }

  static List<ConversionRoute> _buildRoutes() {
    final result = <ConversionRoute>[];
    final seen = <String>{};

    void add(
      Iterable<String> inputs,
      Iterable<String> outputs,
      String converterId,
      ConversionCategory category,
      int priority, {
      bool skipSame = true,
    }) {
      final outList = outputs.toList(growable: false);
      for (final rawInput in inputs) {
        final input = normalizeExtension(rawInput);
        for (final rawOutput in outList) {
          final output = normalizeExtension(rawOutput);
          if (input.isEmpty || output.isEmpty) continue;
          if (skipSame && input == output) continue;
          final key = '$input→$output|$converterId';
          if (!seen.add(key)) continue;
          result.add(
            ConversionRoute(
              inputExtension: input,
              outputExtension: output,
              converterId: converterId,
              category: category,
              priority: priority,
            ),
          );
        }
      }
    }

    // LibreOffice: Writer / Calc / Impress (фильтры — в самом адаптере).
    add(
      const <String>[
        'docx',
        'doc',
        'docm',
        'dot',
        'dotx',
        'dotm',
        'odt',
        'ott',
        'rtf',
        'txt',
        'wps',
        'wpt',
        'fodt',
        'html',
        'xml',
      ],
      const <String>[
        'pdf',
        'docx',
        'doc',
        'odt',
        'ott',
        'rtf',
        'txt',
        'html',
        'fodt',
        'epub',
      ],
      ConverterIds.libreOffice,
      ConversionCategory.office,
      10,
    );
    add(
      const <String>['xlsx', 'xlsm', 'xls', 'ods', 'ots', 'csv', 'tsv'],
      const <String>['pdf', 'xlsx', 'xls', 'ods', 'ots', 'csv', 'tsv', 'html'],
      ConverterIds.libreOffice,
      ConversionCategory.office,
      10,
    );
    add(
      const <String>['pptx', 'pptm', 'ppt', 'pps', 'ppsx', 'odp', 'otp'],
      const <String>['pdf', 'pptx', 'ppt', 'odp', 'otp'],
      ConverterIds.libreOffice,
      ConversionCategory.office,
      10,
    );

    // Pandoc: разметка/офисные тексты/книги (без PDF — нет XeLaTeX).
    const pandocInputs = <String>[
      'md',
      'html',
      'txt',
      'docx',
      'odt',
      'rtf',
      'epub',
      'fb2',
      'tex',
      'rst',
      'org',
      'mediawiki',
      'opml',
      'docbook',
      'json',
      'csv',
      'tsv',
      'pptx',
      'xlsx',
    ];
    const pandocOutputs = <String>[
      'md',
      'html',
      'docx',
      'odt',
      'rtf',
      'epub',
      'fb2',
      'tex',
      'rst',
      'org',
      'mediawiki',
      'opml',
      'docbook',
      'json',
      'txt',
      'pptx',
    ];
    add(
      pandocInputs,
      pandocOutputs,
      ConverterIds.pandoc,
      ConversionCategory.document,
      20,
    );
    // Офисные входы через Pandoc: гарантированно работают без LibreOffice
    // (docx/odt/rtf → md/html/txt и т.п.), но ниже приоритетом, чем LO.
    add(
      const <String>['docx', 'odt', 'rtf'],
      const <String>['md', 'html', 'txt', 'json'],
      ConverterIds.pandoc,
      ConversionCategory.office,
      20,
    );

    // Markdown (чистый Dart): в Markdown из HTML, DOCX, PPTX, таблиц и
    // структурированных данных; из Markdown — HTML/TXT/PDF/DOCX/EPUB/FB2 и
    // таблицы (XLSX/CSV/TSV). Всегда доступен на Windows и Android.
    add(
      const <String>['html', 'docx', 'pptx', 'txt'],
      const <String>['md'],
      ConverterIds.markdown,
      ConversionCategory.document,
      25,
    );
    add(
      const <String>['xlsx', 'csv', 'tsv', 'json', 'yaml', 'xml'],
      const <String>['md'],
      ConverterIds.markdown,
      ConversionCategory.data,
      15,
    );
    add(
      const <String>['md'],
      const <String>[
        'html',
        'txt',
        'pdf',
        'docx',
        'pptx',
        'epub',
        'fb2',
        'xlsx',
        'csv',
        'tsv',
      ],
      ConverterIds.markdown,
      ConversionCategory.document,
      30,
    );

    // LibreOffice → Markdown для устаревших/бинарных офисных форматов:
    // промежуточный HTML (текст), XLSX (таблицы) или PPTX (презентации),
    // затем чистый Dart-конвертер в Markdown.
    add(
      const <String>[
        'docx',
        'doc',
        'docm',
        'dot',
        'dotx',
        'dotm',
        'odt',
        'ott',
        'rtf',
        'txt',
        'wps',
        'wpt',
        'fodt',
        'html',
        'xml',
      ],
      const <String>['md'],
      ConverterIds.libreOfficeMarkdown,
      ConversionCategory.office,
      40,
    );
    add(
      const <String>['xlsx', 'xlsm', 'xls', 'ods', 'ots', 'csv', 'tsv'],
      const <String>['md'],
      ConverterIds.libreOfficeMarkdown,
      ConversionCategory.office,
      40,
    );
    add(
      const <String>['pptx', 'pptm', 'ppt', 'pps', 'ppsx', 'odp', 'otp'],
      const <String>['md'],
      ConverterIds.libreOfficeMarkdown,
      ConversionCategory.office,
      40,
    );

    // Книги (чистый Dart): EPUB/FB2/MOBI/AZW3/KF8 → Markdown/TXT/HTML/PDF.
    add(
      const <String>['epub', 'fb2', 'mobi', 'azw3', 'azw', 'prc'],
      const <String>['md', 'txt', 'html'],
      ConverterIds.book,
      ConversionCategory.book,
      5,
    );
    add(
      const <String>['epub', 'fb2', 'mobi', 'azw3', 'azw', 'prc'],
      const <String>['pdf'],
      ConverterIds.book,
      ConversionCategory.book,
      30,
    );

    // DjVuLibre: DjVu → PDF/TIFF.
    add(
      const <String>['djvu'],
      const <String>['pdf', 'tiff'],
      ConverterIds.djvuLibre,
      ConversionCategory.book,
      10,
    );

    // PDF-движок (MuPDF/PDFBox): текстовый слой PDF → TXT / Markdown / HTML
    // и документы (DOCX/EPUB — главы по страницам, XLSX — лист на страницу).
    add(
      const <String>['pdf'],
      const <String>['txt', 'md', 'html', 'docx', 'xlsx', 'epub'],
      ConverterIds.pdfText,
      ConversionCategory.document,
      5,
    );

    // Изображения → одностраничный PDF (чистый Dart).
    add(
      const <String>['jpg', 'png', 'webp', 'bmp', 'tiff', 'gif'],
      const <String>['pdf'],
      ConverterIds.imagePdf,
      ConversionCategory.document,
      5,
    );

    // Изображения: конвертация форматов через ImageEngine (ImageMagick на
    // Windows, нативные кодеки на Android). Фактическая доступность маршрута
    // проверяется по движку: isInstalled, supportedInputExtensions и canEncode
    // (например, Android умеет только jpg/png/webp).
    const imageInputs = <String>[
      'jpg',
      'png',
      'webp',
      'bmp',
      'tiff',
      'gif',
      'avif',
      'heic',
      'heif',
      'jxl',
      'ico',
      'tga',
      'ppm',
      'pgm',
      'pbm',
      // Векторные и многослойные исходники ImageMagick, а также RAW-фото
      // (на Windows читаются ImageMagick; на Android отсекаются проверкой
      // supportedInputExtensions в convert.file).
      'svg',
      'psd',
      'xcf',
      'raw',
      'cr2',
      'cr3',
      'nef',
      'arw',
      'dng',
      'orf',
      'rw2',
    ];
    const imageTargets = <String>[
      'jpg',
      'png',
      'webp',
      'avif',
      'tiff',
      'bmp',
      'gif',
      'ico',
      'jxl',
    ];
    add(
      imageInputs,
      imageTargets,
      ConverterIds.image,
      ConversionCategory.image,
      10,
    );

    // FFmpeg: аудио/видео и извлечение аудио.
    const audioInputs = <String>[
      'mp3',
      'wav',
      'flac',
      'm4a',
      'm4b',
      'aac',
      'ogg',
      'oga',
      'opus',
      'wma',
      'aiff',
      'amr',
    ];
    const videoInputs = <String>[
      'mp4',
      'mkv',
      'mov',
      'webm',
      'avi',
      'flv',
      'wmv',
      'm4v',
      'ts',
      'mts',
      'm2ts',
      'mpg',
      'mpeg',
      '3gp',
      '3g2',
      'ogv',
    ];
    const audioTargets = <String>[
      'mp3',
      'wav',
      'flac',
      'm4a',
      'm4b',
      'aac',
      'ogg',
      'oga',
      'opus',
      'aiff',
      'wma',
      'amr',
      '3cx.wav',
    ];
    const videoTargets = <String>[
      'mp4',
      'mkv',
      'mov',
      'webm',
      'avi',
      'm4v',
      'flv',
      'wmv',
      'ts',
      'mts',
      'm2ts',
      'mpg',
      'mpeg',
      '3gp',
      '3g2',
      'ogv',
      'h264.mp4',
      'h265.mp4',
      'h265.mkv',
      'h266.mp4',
      'h266.mkv',
      'av1.mp4',
    ];
    add(
      audioInputs,
      audioTargets,
      ConverterIds.ffmpeg,
      ConversionCategory.media,
      10,
    );
    add(
      videoInputs,
      <String>[...videoTargets, ...audioTargets],
      ConverterIds.ffmpeg,
      ConversionCategory.media,
      10,
    );
    add(
      audioInputs,
      const <String>['mp4', 'mkv', 'mov', 'webm'],
      ConverterIds.ffmpeg,
      ConversionCategory.media,
      15,
      skipSame: true,
    );

    // Структурированные данные: JSON ↔ YAML ↔ XML ↔ CSV ↔ TSV ↔ XLSX.
    const dataFormats = <String>['json', 'yaml', 'xml', 'csv', 'tsv', 'xlsx'];
    add(
      dataFormats,
      dataFormats,
      ConverterIds.data,
      ConversionCategory.data,
      5,
    );

    // Почта: EML/MSG → PDF/HTML/TXT/Markdown.
    add(
      const <String>['eml', 'msg'],
      const <String>['pdf', 'html', 'txt', 'md'],
      ConverterIds.email,
      ConversionCategory.email,
      10,
    );

    // Контакты и календари.
    add(
      const <String>['vcf'],
      const <String>['csv', 'xlsx'],
      ConverterIds.vcard,
      ConversionCategory.contacts,
      5,
    );
    add(
      const <String>['ics'],
      const <String>['csv', 'xlsx'],
      ConverterIds.ics,
      ConversionCategory.contacts,
      5,
    );

    result.sort((a, b) {
      final byInput = a.inputExtension.compareTo(b.inputExtension);
      if (byInput != 0) return byInput;
      final byCategory = a.category.index.compareTo(b.category.index);
      if (byCategory != 0) return byCategory;
      final byPriority = a.priority.compareTo(b.priority);
      if (byPriority != 0) return byPriority;
      final byOutput = a.outputExtension.compareTo(b.outputExtension);
      if (byOutput != 0) return byOutput;
      return a.converterId.compareTo(b.converterId);
    });
    return result;
  }
}
