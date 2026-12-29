/// Каталог типов узлов, операций и параметров конструктора пайплайнов.
///
/// Каталог — единый источник истины для UI (динамическая форма параметров),
/// валидатора графа и исполнителя. Операции трансформации/интеллектуальные
/// соответствуют реальным обработчикам заданий (`JobQueueService`), а
/// параметры — ключам `input`, которые эти обработчики читают.
library;

import 'dart:convert';

/// Канонические типы узлов графа пайплайна.
abstract final class PipelineNodeTypes {
  static const String input = 'input';
  static const String transform = 'transform';
  static const String intelligent = 'intelligent';
  static const String condition = 'condition';
  static const String output = 'output';

  static const List<String> all = <String>[
    input,
    transform,
    intelligent,
    condition,
    output,
  ];
}

/// Тип значения параметра операции (для формы UI и валидации).
enum PipelineParamKind {
  string('string'),
  integer('int'),
  number('double'),
  boolean('bool'),
  enumeration('enum'),
  multiline('text');

  const PipelineParamKind(this.wireName);

  /// Строковое имя типа для сериализации/UI.
  final String wireName;

  /// Разбирает [wireName] (или имя значения enum) без учёта регистра.
  static PipelineParamKind? tryParse(String? raw) {
    final value = (raw ?? '').trim().toLowerCase();
    if (value.isEmpty) return null;
    for (final kind in PipelineParamKind.values) {
      if (kind.wireName == value || kind.name == value) return kind;
    }
    return null;
  }
}

/// Вариант значения перечислимого параметра: значение + русская подпись.
class PipelineParamOption {
  const PipelineParamOption(this.value, this.label);

  final String value;
  final String label;
}

/// Описание одного параметра операции.
class PipelineParamSpec {
  const PipelineParamSpec({
    required this.key,
    required this.label,
    required this.kind,
    this.description = '',
    this.defaultValue,
    this.options = const <PipelineParamOption>[],
    this.required = false,
    this.secret = false,
    this.min,
    this.max,
  });

  final String key;

  /// Русская подпись для формы.
  final String label;
  final PipelineParamKind kind;

  /// Русская подсказка (единица измерения, формат, ограничения).
  final String description;

  /// Значение по умолчанию (для UI; обработчики заданий применяют свои
  /// значения по умолчанию, если параметр не передан).
  final Object? defaultValue;

  /// Допустимые значения для [PipelineParamKind.enumeration].
  final List<PipelineParamOption> options;

  /// Параметр обязателен для запуска узла.
  final bool required;

  /// Секретный параметр (пароль): значение скрывается в UI, не попадает в
  /// `/api/v1/presets` и экспорт профиля.
  final bool secret;

  /// Минимум/максимум для числовых параметров (включительно).
  final num? min;
  final num? max;
}

/// Дополнительная проверка согласованности параметров операции.
typedef PipelineParamsValidator = String? Function(Map<String, Object?> params);

/// Описание операции узла пайплайна.
class PipelineOperationSpec {
  const PipelineOperationSpec({
    required this.id,
    required this.nodeType,
    required this.title,
    required this.description,
    this.params = const <PipelineParamSpec>[],
    this.jobKind,
    this.multiOutput = false,
    this.passInputsList = false,
    this.validator,
  });

  /// Идентификатор операции (`ocr.recognize`, `condition.fileSize`, ...).
  final String id;

  /// Допустимый тип узла ([PipelineNodeTypes]).
  final String nodeType;

  /// Русское название для палитры инструментов.
  final String title;

  /// Русское описание для UI.
  final String description;

  final List<PipelineParamSpec> params;

  /// Kind задания очереди для transform/intelligent-операций.
  final String? jobKind;

  /// Операция может вернуть несколько файлов результата.
  final bool multiOutput;

  /// Исполнитель дополнительно передаёт `inputs: [source]` (например,
  /// `archive.create` принимает список путей, а не `source`).
  final bool passInputsList;

  final PipelineParamsValidator? validator;

  PipelineParamSpec? paramByKey(String key) {
    for (final param in params) {
      if (param.key == key) return param;
    }
    return null;
  }
}

/// Описание типа узла для UI.
class PipelineNodeTypeSpec {
  const PipelineNodeTypeSpec({
    required this.type,
    required this.title,
    required this.description,
  });

  final String type;
  final String title;
  final String description;
}

/// Каталог операций пайплайна.
abstract final class PipelineCatalog {
  static const List<PipelineNodeTypeSpec> nodeTypes = <PipelineNodeTypeSpec>[
    PipelineNodeTypeSpec(
      type: PipelineNodeTypes.input,
      title: 'Вход',
      description:
          'Источник файлов: очередь, выбор пользователя или папка слежения.',
    ),
    PipelineNodeTypeSpec(
      type: PipelineNodeTypes.transform,
      title: 'Трансформация',
      description:
          'Конвертация, сжатие, очистка и другие детерминированные операции.',
    ),
    PipelineNodeTypeSpec(
      type: PipelineNodeTypes.intelligent,
      title: 'Интеллектуальный',
      description: 'OCR, извлечение реквизитов, транскрибация речи.',
    ),
    PipelineNodeTypeSpec(
      type: PipelineNodeTypes.condition,
      title: 'Условие',
      description: 'Ветвление по размеру, расширению, имени, переменной или текстовому слою.',
    ),
    PipelineNodeTypeSpec(
      type: PipelineNodeTypes.output,
      title: 'Выход',
      description:
          'Сохранение результатов и генерация манифеста .omniforge.json.',
    ),
  ];

  static const List<PipelineOperationSpec> operations = <PipelineOperationSpec>[
    /* -------------------------------------------------------------- input */
    PipelineOperationSpec(
      id: 'input.files',
      nodeType: PipelineNodeTypes.input,
      title: 'Файлы',
      description:
          'Принимает входные файлы пайплайна (по одному за проход). '
          'Можно ограничить список расширений.',
      params: <PipelineParamSpec>[_extensionsFilterParam],
    ),
    PipelineOperationSpec(
      id: 'input.directory',
      nodeType: PipelineNodeTypes.input,
      title: 'Каталог',
      description:
          'Вход из каталога: UI/очередь передаёт файлы списком, узел '
          'пропускает каждый файл дальше. Можно ограничить расширения.',
      params: <PipelineParamSpec>[_extensionsFilterParam],
    ),

    /* ---------------------------------------------------------------- OCR */
    PipelineOperationSpec(
      id: 'ocr.recognize',
      nodeType: PipelineNodeTypes.intelligent,
      title: 'OCR: распознать текст',
      description:
          'Распознаёт изображение или PDF в TXT и Markdown; по желанию '
          'извлекает реквизиты и индексирует текст в FTS5.',
      jobKind: 'ocr.recognize',
      multiOutput: true,
      params: <PipelineParamSpec>[
        _ocrLanguageParam,
        _ocrMaxSideLenParam,
        _ocrDoAngleParam,
        _ocrNumThreadParam,
        _ocrTimeoutParam,
        _ocrDpiParam,
        _ocrPreprocessParam,
        _ocrExtractRequisitesParam,
        _ocrIndexParam,
        _ocrLayoutParam,
        _ocrIgnoreTopParam,
        _ocrIgnoreBottomParam,
        _ocrIgnoreRegionsParam,
        _pdfSourcePasswordParam,
      ],
    ),
    PipelineOperationSpec(
      id: 'ocr.searchablePdf',
      nodeType: PipelineNodeTypes.intelligent,
      title: 'OCR: Searchable PDF',
      description:
          'Собирает PDF с невидимым текстовым слоем (оригинальный скан + '
          'распознанный текст); может добавить .omniforge.json.',
      jobKind: 'ocr.searchablePdf',
      multiOutput: true,
      params: <PipelineParamSpec>[
        _ocrLanguageParam,
        _ocrMaxSideLenParam,
        _ocrDoAngleParam,
        _ocrNumThreadParam,
        _ocrTimeoutParam,
        _ocrDpiParam,
        _ocrPreprocessParam,
        _ocrExtractRequisitesParam,
        _ocrIndexParam,
        _ocrLayoutParam,
        _ocrIgnoreTopParam,
        _ocrIgnoreBottomParam,
        _ocrIgnoreRegionsParam,
        _pdfSourcePasswordParam,
      ],
    ),
    PipelineOperationSpec(
      id: 'ocr.tables',
      nodeType: PipelineNodeTypes.intelligent,
      title: 'OCR: таблицы в XLSX/CSV',
      description: 'Находит таблицы на страницах и сохраняет их в XLSX и CSV.',
      jobKind: 'ocr.tables',
      multiOutput: true,
      params: <PipelineParamSpec>[
        _ocrLanguageParam,
        _ocrMaxSideLenParam,
        _ocrDoAngleParam,
        _ocrNumThreadParam,
        _ocrTimeoutParam,
        _ocrDpiParam,
        _ocrPreprocessParam,
        _ocrLayoutParam,
        _ocrIgnoreTopParam,
        _ocrIgnoreBottomParam,
        _ocrIgnoreRegionsParam,
        _pdfSourcePasswordParam,
      ],
    ),
    PipelineOperationSpec(
      id: 'ocr.requisites',
      nodeType: PipelineNodeTypes.intelligent,
      title: 'OCR: реквизиты',
      description:
          'Распознаёт документ и извлекает реквизиты в sidecar '
          '.omniforge.json (переменные doc_type, doc_date, inn и др.).',
      jobKind: 'ocr.requisites',
      params: <PipelineParamSpec>[
        _ocrLanguageParam,
        _ocrMaxSideLenParam,
        _ocrDoAngleParam,
        _ocrNumThreadParam,
        _ocrTimeoutParam,
        _ocrDpiParam,
        _ocrPreprocessParam,
        _ocrLayoutParam,
        _ocrIgnoreTopParam,
        _ocrIgnoreBottomParam,
        _ocrIgnoreRegionsParam,
        _pdfSourcePasswordParam,
      ],
    ),

    /* ------------------------------------------------------------ convert */
    PipelineOperationSpec(
      id: 'convert.file',
      nodeType: PipelineNodeTypes.transform,
      title: 'Конвертировать файл',
      description:
          'Конвертация по матрице ConversionRegistry: документы, книги, '
          'таблицы, изображения, медиа, письма, контакты. Для изображений '
          'доступны качество, размер и очистка метаданных; для медиа — '
          'кодеки, CRF, пресет, масштаб, копирование потоков и Fast Start.',
      jobKind: 'convert.file',
      multiOutput: true,
      params: <PipelineParamSpec>[
        _convertTargetFormatParam,
        PipelineParamSpec(
          key: 'sheetName',
          label: 'Лист XLSX',
          kind: PipelineParamKind.string,
          description:
              'Имя листа для конвертации таблиц (пусто — первый лист).',
        ),
        PipelineParamSpec(
          key: 'allSheets',
          label: 'Все листы XLSX',
          kind: PipelineParamKind.boolean,
          defaultValue: false,
        ),
        PipelineParamSpec(
          key: 'extractAttachments',
          label: 'Извлекать вложения писем',
          kind: PipelineParamKind.boolean,
          defaultValue: true,
        ),
        PipelineParamSpec(
          key: 'quality',
          label: 'Качество изображения (1–100)',
          kind: PipelineParamKind.integer,
          min: 1,
          max: 100,
          description: 'Для конвертации изображений в JPEG/WebP.',
        ),
        PipelineParamSpec(
          key: 'maxWidth',
          label: 'Максимальная ширина изображения, px',
          kind: PipelineParamKind.integer,
          min: 1,
          max: 100000,
        ),
        PipelineParamSpec(
          key: 'maxHeight',
          label: 'Максимальная высота изображения, px',
          kind: PipelineParamKind.integer,
          min: 1,
          max: 100000,
        ),
        PipelineParamSpec(
          key: 'stripMetadata',
          label: 'Удалить метаданные изображения',
          kind: PipelineParamKind.boolean,
          defaultValue: false,
        ),
        PipelineParamSpec(
          key: 'grayscale',
          label: 'Изображение в оттенки серого',
          kind: PipelineParamKind.boolean,
          defaultValue: false,
        ),
        PipelineParamSpec(
          key: 'autoOrient',
          label: 'Автоповорот изображения по EXIF',
          kind: PipelineParamKind.boolean,
          defaultValue: true,
        ),
        PipelineParamSpec(
          key: 'videoCodec',
          label: 'Видеокодек',
          kind: PipelineParamKind.string,
          description: 'h264, h265, av1, svtav1, vp9, vp8, h266 (libvvenc); пусто — по формату.',
        ),
        PipelineParamSpec(
          key: 'audioCodec',
          label: 'Аудиокодек',
          kind: PipelineParamKind.string,
          description: 'aac, mp3, vorbis, opus, flac, pcm_s16le, wav; пусто — по формату.',
        ),
        PipelineParamSpec(
          key: 'crf',
          label: 'Качество видео (CRF, 0–63)',
          kind: PipelineParamKind.integer,
          min: 0,
          max: 63,
          description: 'Меньше — лучше качество; 0..51 для H.264/H.265.',
        ),
        PipelineParamSpec(
          key: 'preset',
          label: 'Пресет кодирования',
          kind: PipelineParamKind.string,
          description:
              'ultrafast…placebo для H.264/H.265; faster…slower для H.266/VVC.',
        ),
        PipelineParamSpec(
          key: 'width',
          label: 'Ширина видео, px',
          kind: PipelineParamKind.integer,
          min: 1,
          max: 16384,
        ),
        PipelineParamSpec(
          key: 'height',
          label: 'Высота видео, px',
          kind: PipelineParamKind.integer,
          min: 1,
          max: 16384,
        ),
        PipelineParamSpec(
          key: 'audioBitrateKbps',
          label: 'Битрейт аудио, кбит/с',
          kind: PipelineParamKind.integer,
          min: 5,
          max: 512,
          description: '8–512; для AMR — 5–13.',
        ),
        PipelineParamSpec(
          key: 'copyVideo',
          label: 'Копировать видео без пережатия',
          kind: PipelineParamKind.boolean,
          defaultValue: false,
        ),
        PipelineParamSpec(
          key: 'copyAudio',
          label: 'Копировать аудио без пережатия',
          kind: PipelineParamKind.boolean,
          defaultValue: false,
        ),
        PipelineParamSpec(
          key: 'fastStart',
          label: 'Fast Start (индекс MP4 в начало)',
          kind: PipelineParamKind.boolean,
          defaultValue: true,
        ),
        PipelineParamSpec(
          key: 'startSeconds',
          label: 'Начало фрагмента, с',
          kind: PipelineParamKind.number,
          min: 0,
        ),
        PipelineParamSpec(
          key: 'durationSeconds',
          label: 'Длительность фрагмента, с',
          kind: PipelineParamKind.number,
          min: 0.001,
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'text.encoding',
      nodeType: PipelineNodeTypes.transform,
      title: 'Перекодировать текст',
      description:
          'Определяет кодировку текстового файла и перекодирует его '
          '(UTF-8/UTF-16/CP1251/CP866/KOI8-R/ISO-8859-5).',
      jobKind: 'text.encoding',
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'targetEncoding',
          label: 'Целевая кодировка',
          kind: PipelineParamKind.enumeration,
          required: true,
          options: _encodingOptions,
        ),
        PipelineParamSpec(
          key: 'sourceEncoding',
          label: 'Исходная кодировка',
          kind: PipelineParamKind.enumeration,
          defaultValue: 'auto',
          options: <PipelineParamOption>[
            PipelineParamOption('auto', 'Автоопределение'),
            ..._encodingOptions,
          ],
        ),
        PipelineParamSpec(
          key: 'lineEnding',
          label: 'Окончания строк',
          kind: PipelineParamKind.enumeration,
          defaultValue: 'keep',
          options: <PipelineParamOption>[
            PipelineParamOption('keep', 'Не менять'),
            PipelineParamOption('lf', 'LF'),
            PipelineParamOption('crlf', 'CRLF'),
          ],
        ),
        PipelineParamSpec(
          key: 'strict',
          label: 'Строгий режим',
          kind: PipelineParamKind.boolean,
          defaultValue: false,
          description: 'Ошибка вместо замены непредставимых символов.',
        ),
      ],
    ),

    /* -------------------------------------------------------------- image */
    PipelineOperationSpec(
      id: 'image.toSize',
      nodeType: PipelineNodeTypes.transform,
      title: 'Сжать изображение до размера',
      description:
          'Подбирает качество/размер так, чтобы файл не превышал maxBytes.',
      jobKind: 'image.toSize',
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'maxBytes',
          label: 'Максимальный размер, байт',
          kind: PipelineParamKind.integer,
          required: true,
          min: 1,
          description: 'Например, 500000 — около 500 КБ.',
        ),
        PipelineParamSpec(
          key: 'format',
          label: 'Формат',
          kind: PipelineParamKind.enumeration,
          defaultValue: 'jpg',
          options: _imageFormatOptions,
        ),
        PipelineParamSpec(
          key: 'minQuality',
          label: 'Минимальное качество',
          kind: PipelineParamKind.integer,
          defaultValue: 25,
          min: 1,
          max: 100,
        ),
        PipelineParamSpec(
          key: 'maxQuality',
          label: 'Максимальное качество',
          kind: PipelineParamKind.integer,
          defaultValue: 92,
          min: 1,
          max: 100,
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'image.resize',
      nodeType: PipelineNodeTypes.transform,
      title: 'Изменить размер изображения',
      description: 'Масштабирует по процентам или до габаритов (fit/fill/pad).',
      jobKind: 'image.resize',
      validator: _validateImageResize,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'width',
          label: 'Ширина, px',
          kind: PipelineParamKind.integer,
          min: 1,
          max: 100000,
        ),
        PipelineParamSpec(
          key: 'height',
          label: 'Высота, px',
          kind: PipelineParamKind.integer,
          min: 1,
          max: 100000,
        ),
        PipelineParamSpec(
          key: 'percent',
          label: 'Масштаб, %',
          kind: PipelineParamKind.integer,
          min: 1,
          max: 1000,
        ),
        PipelineParamSpec(
          key: 'mode',
          label: 'Режим вписывания',
          kind: PipelineParamKind.enumeration,
          defaultValue: 'fit',
          options: <PipelineParamOption>[
            PipelineParamOption('fit', 'Вписать (fit)'),
            PipelineParamOption('fill', 'Заполнить с обрезкой (fill)'),
            PipelineParamOption('pad', 'Вписать с полями (pad)'),
          ],
        ),
        PipelineParamSpec(
          key: 'quality',
          label: 'Качество',
          kind: PipelineParamKind.integer,
          min: 1,
          max: 100,
        ),
        PipelineParamSpec(
          key: 'allowEnlarge',
          label: 'Разрешить увеличение',
          kind: PipelineParamKind.boolean,
          defaultValue: false,
        ),
        PipelineParamSpec(
          key: 'format',
          label: 'Формат результата',
          kind: PipelineParamKind.enumeration,
          options: _imageFormatOptions,
          description: 'Пусто — сохранить исходный формат.',
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'image.convert',
      nodeType: PipelineNodeTypes.transform,
      title: 'Конвертировать изображение',
      description: 'Меняет формат/размер, удаляет метаданные, переводит в оттенки серого.',
      jobKind: 'image.convert',
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'format',
          label: 'Формат',
          kind: PipelineParamKind.enumeration,
          defaultValue: 'png',
          options: _imageFormatOptions,
        ),
        PipelineParamSpec(
          key: 'width',
          label: 'Максимальная ширина, px',
          kind: PipelineParamKind.integer,
          min: 1,
          max: 100000,
        ),
        PipelineParamSpec(
          key: 'height',
          label: 'Максимальная высота, px',
          kind: PipelineParamKind.integer,
          min: 1,
          max: 100000,
        ),
        PipelineParamSpec(
          key: 'quality',
          label: 'Качество',
          kind: PipelineParamKind.integer,
          min: 1,
          max: 100,
        ),
        PipelineParamSpec(
          key: 'strip',
          label: 'Удалить метаданные',
          kind: PipelineParamKind.boolean,
          defaultValue: false,
        ),
        PipelineParamSpec(
          key: 'grayscale',
          label: 'В оттенки серого',
          kind: PipelineParamKind.boolean,
          defaultValue: false,
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'image.preprocess',
      nodeType: PipelineNodeTypes.transform,
      title: 'Очистка скана',
      description:
          'Выравнивание наклона (deskew) и/или бинаризация изображения.',
      jobKind: 'image.preprocess',
      validator: _validateImagePreprocess,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'deskew',
          label: 'Выравнивание наклона',
          kind: PipelineParamKind.boolean,
          defaultValue: true,
        ),
        PipelineParamSpec(
          key: 'binarize',
          label: 'Бинаризация',
          kind: PipelineParamKind.boolean,
          defaultValue: true,
        ),
        PipelineParamSpec(
          key: 'threshold',
          label: 'Порог deskew, %',
          kind: PipelineParamKind.integer,
          defaultValue: 40,
          min: 1,
          max: 100,
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'image.stripMetadata',
      nodeType: PipelineNodeTypes.transform,
      title: 'Удалить метаданные изображения',
      description: 'Удаляет EXIF/IPTC/XMP (включая GPS-координаты).',
      jobKind: 'image.stripMetadata',
    ),
    PipelineOperationSpec(
      id: 'image.split',
      nodeType: PipelineNodeTypes.transform,
      title: 'Разрезать изображение на сетку',
      description:
          'Делит изображение на rows × columns фрагментов; доли строк и '
          'колонок можно задать через / или запятую.',
      jobKind: 'image.split',
      multiOutput: true,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'rows',
          label: 'Строк (1–20)',
          kind: PipelineParamKind.integer,
          required: true,
          min: 1,
          max: 20,
        ),
        PipelineParamSpec(
          key: 'columns',
          label: 'Колонок (1–20)',
          kind: PipelineParamKind.integer,
          required: true,
          min: 1,
          max: 20,
        ),
        PipelineParamSpec(
          key: 'rowPercentages',
          label: 'Доли строк, %',
          kind: PipelineParamKind.string,
          description:
              'Через /, ; или запятую (например: 30/70). Пусто — поровну.',
        ),
        PipelineParamSpec(
          key: 'columnPercentages',
          label: 'Доли колонок, %',
          kind: PipelineParamKind.string,
          description: 'Через /, ; или запятую; пусто — поровну.',
        ),
        PipelineParamSpec(
          key: 'format',
          label: 'Формат фрагментов',
          kind: PipelineParamKind.enumeration,
          defaultValue: 'keep',
          options: <PipelineParamOption>[
            PipelineParamOption('keep', 'Как в исходнике'),
            PipelineParamOption('jpg', 'JPEG'),
            PipelineParamOption('png', 'PNG'),
            PipelineParamOption('webp', 'WebP'),
          ],
        ),
        PipelineParamSpec(
          key: 'quality',
          label: 'Качество (1–100)',
          kind: PipelineParamKind.integer,
          min: 1,
          max: 100,
          description: 'Для JPEG/WebP; по умолчанию 90.',
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'image.adjust',
      nodeType: PipelineNodeTypes.transform,
      title: 'Коррекция и фильтры изображения',
      description:
          'Применяет фильтр (оттенки серого, сепия, размытие, пикселизация, '
          'контуры и др.) и/или ручные поправки яркости, контраста, '
          'насыщенности, гаммы, экспозиции и оттенка.',
      jobKind: 'image.adjust',
      validator: _validateImageAdjust,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'preset',
          label: 'Фильтр',
          kind: PipelineParamKind.enumeration,
          defaultValue: 'none',
          options: <PipelineParamOption>[
            PipelineParamOption('none', 'Без фильтра'),
            PipelineParamOption('grayscale', 'Оттенки серого'),
            PipelineParamOption('invert', 'Инверсия'),
            PipelineParamOption('sepia', 'Сепия'),
            PipelineParamOption('blur', 'Размытие'),
            PipelineParamOption('pixelate', 'Пикселизация'),
            PipelineParamOption('vignette', 'Виньетка'),
            PipelineParamOption('solarize', 'Соляризация'),
            PipelineParamOption('threshold', 'Порог (ч/б)'),
            PipelineParamOption('sketch', 'Набросок'),
            PipelineParamOption('sobel', 'Собель'),
            PipelineParamOption('emboss', 'Рельеф'),
            PipelineParamOption('auto', 'Автоконтраст'),
            PipelineParamOption('normalize', 'Нормализация'),
          ],
        ),
        PipelineParamSpec(
          key: 'brightness',
          label: 'Яркость (−100…100)',
          kind: PipelineParamKind.number,
          min: -100,
          max: 100,
        ),
        PipelineParamSpec(
          key: 'contrast',
          label: 'Контраст (−100…100)',
          kind: PipelineParamKind.number,
          min: -100,
          max: 100,
        ),
        PipelineParamSpec(
          key: 'saturation',
          label: 'Насыщенность (0…2)',
          kind: PipelineParamKind.number,
          min: 0,
          max: 2,
        ),
        PipelineParamSpec(
          key: 'gamma',
          label: 'Гамма (0.1…5)',
          kind: PipelineParamKind.number,
          min: 0.1,
          max: 5,
        ),
        PipelineParamSpec(
          key: 'exposure',
          label: 'Экспозиция (0…2)',
          kind: PipelineParamKind.number,
          min: 0,
          max: 2,
        ),
        PipelineParamSpec(
          key: 'hue',
          label: 'Оттенок (−180…180)',
          kind: PipelineParamKind.number,
          min: -180,
          max: 180,
        ),
        PipelineParamSpec(
          key: 'format',
          label: 'Формат результата',
          kind: PipelineParamKind.enumeration,
          defaultValue: 'keep',
          options: <PipelineParamOption>[
            PipelineParamOption('keep', 'Как в исходнике'),
            PipelineParamOption('jpg', 'JPEG'),
            PipelineParamOption('png', 'PNG'),
            PipelineParamOption('webp', 'WebP'),
          ],
        ),
        PipelineParamSpec(
          key: 'quality',
          label: 'Качество (1–100)',
          kind: PipelineParamKind.integer,
          min: 1,
          max: 100,
          description: 'Для JPEG/WebP; по умолчанию 90.',
        ),
      ],
    ),

    /* ---------------------------------------------------------------- PDF */
    PipelineOperationSpec(
      id: 'pdf.compress',
      nodeType: PipelineNodeTypes.transform,
      title: 'Сжать PDF',
      description:
          'Сжатие по пресету (screen/office/print) или до точного целевого '
          'размера targetBytes.',
      jobKind: 'pdf.compress',
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'preset',
          label: 'Пресет',
          kind: PipelineParamKind.enumeration,
          defaultValue: 'office',
          options: <PipelineParamOption>[
            PipelineParamOption('screen', 'Экран (screen)'),
            PipelineParamOption('office', 'Офис (office)'),
            PipelineParamOption('print', 'Печать (print)'),
          ],
        ),
        PipelineParamSpec(
          key: 'targetBytes',
          label: 'Целевой размер, байт',
          kind: PipelineParamKind.integer,
          min: 1,
          description: 'Например, 5242880 — 5 МБ.',
        ),
        PipelineParamSpec(
          key: 'jpegQuality',
          label: 'Качество JPEG',
          kind: PipelineParamKind.integer,
          min: 1,
          max: 100,
        ),
        PipelineParamSpec(
          key: 'dpi',
          label: 'DPI рендера',
          kind: PipelineParamKind.integer,
          min: 36,
          max: 600,
        ),
        PipelineParamSpec(
          key: 'bitonalOptimize',
          label: 'Битональная оптимизация',
          kind: PipelineParamKind.boolean,
          defaultValue: false,
        ),
        PipelineParamSpec(
          key: 'linearize',
          label: 'Линеаризация (Fast Web View)',
          kind: PipelineParamKind.boolean,
          defaultValue: true,
        ),
        _pdfSourcePasswordParam,
      ],
    ),
    PipelineOperationSpec(
      id: 'pdf.toPdfA',
      nodeType: PipelineNodeTypes.transform,
      title: 'Конвертировать в PDF/A',
      description:
          'Структурный экспорт PDF/A с XMP, OutputIntent и ICC-профилем.',
      jobKind: 'pdf.toPdfA',
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'conformance',
          label: 'Профиль PDF/A',
          kind: PipelineParamKind.enumeration,
          defaultValue: '2b',
          options: <PipelineParamOption>[
            PipelineParamOption('1b', 'PDF/A-1b'),
            PipelineParamOption('2b', 'PDF/A-2b'),
            PipelineParamOption('2u', 'PDF/A-2u'),
            PipelineParamOption('3b', 'PDF/A-3b'),
          ],
        ),
        _pdfSourcePasswordParam,
      ],
    ),
    PipelineOperationSpec(
      id: 'pdf.redact',
      nodeType: PipelineNodeTypes.transform,
      title: 'Редакция PDF (ПДн)',
      description:
          'Необратимо вырезает области с персональными данными, найденные '
          'автоматически (email, карты, ИНН, СНИЛС, счета, телефон).',
      jobKind: 'pdf.redact',
      validator: _validatePdfRedact,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'autoPii',
          label: 'Автопоиск персональных данных',
          kind: PipelineParamKind.boolean,
          defaultValue: true,
        ),
        _pdfSourcePasswordParam,
      ],
    ),
    PipelineOperationSpec(
      id: 'pdf.encrypt',
      nodeType: PipelineNodeTypes.transform,
      title: 'Зашифровать PDF (AES-256)',
      description:
          'Шифрует PDF паролем пользователя/владельца и правами доступа.',
      jobKind: 'pdf.encrypt',
      validator: _validatePdfEncrypt,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'userPassword',
          label: 'Пароль пользователя',
          kind: PipelineParamKind.string,
          secret: true,
          description: 'Пароль для открытия документа.',
        ),
        PipelineParamSpec(
          key: 'ownerPassword',
          label: 'Пароль владельца',
          kind: PipelineParamKind.string,
          secret: true,
        ),
        PipelineParamSpec(
          key: 'print',
          label: 'Разрешить печать',
          kind: PipelineParamKind.boolean,
          defaultValue: true,
        ),
        PipelineParamSpec(
          key: 'copy',
          label: 'Разрешить копирование',
          kind: PipelineParamKind.boolean,
          defaultValue: true,
        ),
        PipelineParamSpec(
          key: 'modify',
          label: 'Разрешить изменение',
          kind: PipelineParamKind.boolean,
          defaultValue: true,
        ),
        _pdfSourcePasswordParam,
      ],
    ),
    PipelineOperationSpec(
      id: 'pdf.sanitizeMetadata',
      nodeType: PipelineNodeTypes.transform,
      title: 'Очистить метаданные PDF',
      description: 'Удаляет Info/XMP-метаданные и вложения из PDF.',
      jobKind: 'pdf.sanitizeMetadata',
      params: <PipelineParamSpec>[_pdfSourcePasswordParam],
    ),
    PipelineOperationSpec(
      id: 'pdf.linearize',
      nodeType: PipelineNodeTypes.transform,
      title: 'Линеаризовать PDF',
      description: 'Готовит PDF к быстрому веб-просмотру (Fast Web View).',
      jobKind: 'pdf.linearize',
      params: <PipelineParamSpec>[_pdfSourcePasswordParam],
    ),
    PipelineOperationSpec(
      id: 'pdf.metadata',
      nodeType: PipelineNodeTypes.transform,
      title: 'Метаданные PDF',
      description:
          'Читает или изменяет свойства документа (Info + XMP): заголовок, '
          'автор, тема, ключевые слова, создатель, даты; умеет полностью '
          'очищать метаданные и удалять вложенные файлы.',
      jobKind: 'pdf.metadata',
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'title',
          label: 'Заголовок',
          kind: PipelineParamKind.string,
          description: 'Не указано — не менять; пустая строка — очистить.',
        ),
        PipelineParamSpec(
          key: 'author',
          label: 'Автор',
          kind: PipelineParamKind.string,
        ),
        PipelineParamSpec(
          key: 'subject',
          label: 'Тема',
          kind: PipelineParamKind.string,
        ),
        PipelineParamSpec(
          key: 'keywords',
          label: 'Ключевые слова',
          kind: PipelineParamKind.string,
          description: 'Через запятую или список в JSON-массиве.',
        ),
        PipelineParamSpec(
          key: 'creator',
          label: 'Создатель (программа)',
          kind: PipelineParamKind.string,
        ),
        PipelineParamSpec(
          key: 'producer',
          label: 'Производитель (PDF)',
          kind: PipelineParamKind.string,
        ),
        PipelineParamSpec(
          key: 'creationDate',
          label: 'Дата создания (PDF-строка)',
          kind: PipelineParamKind.string,
          description: 'Например: D:20261229120000+03\'00\'.',
        ),
        PipelineParamSpec(
          key: 'modDate',
          label: 'Дата изменения (PDF-строка)',
          kind: PipelineParamKind.string,
        ),
        PipelineParamSpec(
          key: 'stripAll',
          label: 'Очистить все метаданные (Info + XMP)',
          kind: PipelineParamKind.boolean,
          defaultValue: false,
        ),
        PipelineParamSpec(
          key: 'removeAttachments',
          label: 'Удалить вложенные файлы',
          kind: PipelineParamKind.boolean,
          defaultValue: false,
        ),
        PipelineParamSpec(
          key: 'readOnly',
          label: 'Только прочитать (без создания файла)',
          kind: PipelineParamKind.boolean,
          defaultValue: false,
          description:
              'Метаданные попадут в metrics задания (metadata, has_xmp, '
              'keyword_list), результат-файл не создаётся.',
        ),
        _pdfSourcePasswordParam,
      ],
    ),
    PipelineOperationSpec(
      id: 'pdf.toImages',
      nodeType: PipelineNodeTypes.transform,
      title: 'PDF → изображения (PNG/JPG)',
      description:
          'Рендерит выбранные страницы PDF в PNG или JPEG с настройкой DPI, '
          'качества и оттенков серого; исходные файлы не изменяются.',
      jobKind: 'pdf.toImages',
      multiOutput: true,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'pages',
          label: 'Страницы',
          kind: PipelineParamKind.string,
          defaultValue: 'all',
          description: 'Диапазоны через запятую: 1-3,5; all или пусто — все.',
        ),
        PipelineParamSpec(
          key: 'dpi',
          label: 'DPI',
          kind: PipelineParamKind.integer,
          defaultValue: 150,
          min: 72,
          max: 600,
        ),
        PipelineParamSpec(
          key: 'format',
          label: 'Формат изображений',
          kind: PipelineParamKind.enumeration,
          defaultValue: 'png',
          options: <PipelineParamOption>[
            PipelineParamOption('png', 'PNG'),
            PipelineParamOption('jpg', 'JPEG'),
          ],
        ),
        PipelineParamSpec(
          key: 'quality',
          label: 'Качество JPEG (1–100)',
          kind: PipelineParamKind.integer,
          defaultValue: 85,
          min: 1,
          max: 100,
        ),
        PipelineParamSpec(
          key: 'grayscale',
          label: 'В оттенки серого',
          kind: PipelineParamKind.boolean,
          defaultValue: false,
        ),
        _pdfSourcePasswordParam,
      ],
    ),
    PipelineOperationSpec(
      id: 'pdf.flatten',
      nodeType: PipelineNodeTypes.transform,
      title: 'Объединить аннотации и формы PDF',
      description:
          'Впечатывает аннотации и/или поля AcroForm в содержимое страниц '
          'или удаляет обычные аннотации; результат — PDF без редактируемых '
          'пометок (*_flattened.pdf).',
      jobKind: 'pdf.flatten',
      validator: _validatePdfFlatten,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'annotations',
          label: 'Объединить аннотации с содержимым',
          kind: PipelineParamKind.boolean,
          defaultValue: true,
        ),
        PipelineParamSpec(
          key: 'forms',
          label: 'Объединить поля форм (AcroForm)',
          kind: PipelineParamKind.boolean,
          defaultValue: true,
        ),
        PipelineParamSpec(
          key: 'removeAnnotations',
          label: 'Удалить обычные аннотации (не объединять)',
          kind: PipelineParamKind.boolean,
          defaultValue: false,
        ),
        _pdfSourcePasswordParam,
      ],
    ),

    /* ------------------------------------------------------------ archive */
    PipelineOperationSpec(
      id: 'archive.create',
      nodeType: PipelineNodeTypes.transform,
      title: 'Создать архив',
      description:
          'Упаковывает текущий файл в архив (ZIP/7Z/TAR/GZ/BZ2/XZ), '
          'опционально с паролем, шифрованием заголовков и томами.',
      jobKind: 'archive.create',
      passInputsList: true,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'format',
          label: 'Формат архива',
          kind: PipelineParamKind.enumeration,
          defaultValue: 'zip',
          options: <PipelineParamOption>[
            PipelineParamOption('zip', 'ZIP'),
            PipelineParamOption('7z', '7Z'),
            PipelineParamOption('tar', 'TAR'),
            PipelineParamOption('gz', 'GZ'),
            PipelineParamOption('bz2', 'BZ2'),
            PipelineParamOption('xz', 'XZ'),
          ],
        ),
        PipelineParamSpec(
          key: 'compressionLevel',
          label: 'Уровень сжатия',
          kind: PipelineParamKind.integer,
          defaultValue: 5,
          min: 1,
          max: 9,
        ),
        PipelineParamSpec(
          key: 'password',
          label: 'Пароль архива',
          kind: PipelineParamKind.string,
          secret: true,
          description: 'Для ZIP используется AES-256.',
        ),
        PipelineParamSpec(
          key: 'encryptHeaders',
          label: 'Шифровать заголовки (7Z)',
          kind: PipelineParamKind.boolean,
          defaultValue: false,
        ),
        PipelineParamSpec(
          key: 'volumeMb',
          label: 'Размер тома, МБ',
          kind: PipelineParamKind.number,
          min: 0,
          description: '0 или пусто — без разбиения на тома.',
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'archive.extract',
      nodeType: PipelineNodeTypes.transform,
      title: 'Распаковать архив',
      description: 'Извлекает файлы архива; каждый файл идёт дальше по графу.',
      jobKind: 'archive.extract',
      multiOutput: true,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'password',
          label: 'Пароль архива',
          kind: PipelineParamKind.string,
          secret: true,
        ),
      ],
    ),

    /* -------------------------------------------------------------- media */
    PipelineOperationSpec(
      id: 'media.compress',
      nodeType: PipelineNodeTypes.transform,
      title: 'Сжать медиа до размера',
      description:
          'Двухпроходное сжатие видео/аудио под фиксированный целевой вес.',
      jobKind: 'media.compress',
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'targetBytes',
          label: 'Целевой размер, байт',
          kind: PipelineParamKind.integer,
          required: true,
          min: 1024,
          description: 'Например, 52428800 — 50 МБ.',
        ),
        PipelineParamSpec(
          key: 'audioBitrateKbps',
          label: 'Битрейт аудио, кбит/с',
          kind: PipelineParamKind.integer,
          defaultValue: 96,
          min: 8,
          max: 512,
        ),
        PipelineParamSpec(
          key: 'twoPass',
          label: 'Двухпроходное сжатие',
          kind: PipelineParamKind.boolean,
          defaultValue: true,
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'media.extractAudio',
      nodeType: PipelineNodeTypes.transform,
      title: 'Извлечь аудиодорожку',
      description: 'Извлекает аудио из видео или конвертирует аудиоформат.',
      jobKind: 'media.extractAudio',
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'targetFormat',
          label: 'Формат аудио',
          kind: PipelineParamKind.enumeration,
          required: true,
          options: <PipelineParamOption>[
            PipelineParamOption('mp3', 'MP3'),
            PipelineParamOption('m4a', 'M4A'),
            PipelineParamOption('m4b', 'M4B'),
            PipelineParamOption('aac', 'AAC'),
            PipelineParamOption('wav', 'WAV'),
            PipelineParamOption('flac', 'FLAC'),
            PipelineParamOption('ogg', 'OGG'),
            PipelineParamOption('opus', 'Opus'),
          ],
        ),
        PipelineParamSpec(
          key: 'bitrateKbps',
          label: 'Битрейт, кбит/с',
          kind: PipelineParamKind.integer,
          min: 8,
          max: 512,
        ),
        PipelineParamSpec(
          key: 'copy',
          label: 'Копировать поток без пережатия',
          kind: PipelineParamKind.boolean,
          defaultValue: false,
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'media.normalize',
      nodeType: PipelineNodeTypes.transform,
      title: 'Нормализовать громкость (EBU R128)',
      description: 'Приводит громкость к целевому уровню LUFS.',
      jobKind: 'media.normalize',
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'integratedLufs',
          label: 'Громкость, LUFS',
          kind: PipelineParamKind.number,
          defaultValue: -16.0,
          min: -70,
          max: -5,
        ),
        PipelineParamSpec(
          key: 'truePeak',
          label: 'Истинный пик, dBTP',
          kind: PipelineParamKind.number,
          defaultValue: -1.5,
          min: -9,
          max: 0,
        ),
        PipelineParamSpec(
          key: 'lra',
          label: 'Диапазон громкости (LRA)',
          kind: PipelineParamKind.number,
          defaultValue: 11.0,
          min: 1,
          max: 50,
        ),
        PipelineParamSpec(
          key: 'bitrateKbps',
          label: 'Битрейт аудио, кбит/с',
          kind: PipelineParamKind.integer,
          min: 8,
          max: 512,
        ),
        PipelineParamSpec(
          key: 'copyVideo',
          label: 'Копировать видеопоток',
          kind: PipelineParamKind.boolean,
          defaultValue: true,
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'speech.transcribe',
      nodeType: PipelineNodeTypes.intelligent,
      title: 'Расшифровать речь (Whisper)',
      description: 'Офлайн-транскрибация аудио/видео в TXT и/или SRT/VTT.',
      jobKind: 'speech.transcribe',
      multiOutput: true,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'language',
          label: 'Язык',
          kind: PipelineParamKind.enumeration,
          defaultValue: 'auto',
          options: <PipelineParamOption>[
            PipelineParamOption('auto', 'Автоопределение'),
            PipelineParamOption('ru', 'Русский'),
            PipelineParamOption('en', 'Английский'),
            PipelineParamOption('de', 'Немецкий'),
            PipelineParamOption('fr', 'Французский'),
            PipelineParamOption('es', 'Испанский'),
          ],
        ),
        PipelineParamSpec(
          key: 'threads',
          label: 'Потоков CPU',
          kind: PipelineParamKind.integer,
          min: 1,
          max: 256,
        ),
        PipelineParamSpec(
          key: 'translate',
          label: 'Перевести на английский',
          kind: PipelineParamKind.boolean,
          defaultValue: false,
        ),
        PipelineParamSpec(
          key: 'txt',
          label: 'Сохранить TXT',
          kind: PipelineParamKind.boolean,
          defaultValue: true,
        ),
        PipelineParamSpec(
          key: 'srt',
          label: 'Сохранить SRT',
          kind: PipelineParamKind.boolean,
          defaultValue: true,
        ),
        PipelineParamSpec(
          key: 'vtt',
          label: 'Сохранить VTT',
          kind: PipelineParamKind.boolean,
          defaultValue: false,
        ),
      ],
    ),

    /* ---------------------------------------------------------- condition */
    PipelineOperationSpec(
      id: 'condition.fileSize',
      nodeType: PipelineNodeTypes.condition,
      title: 'Условие: размер файла',
      description:
          'Сравнивает размер текущего файла с порогом в байтах или МБ.',
      validator: _validateFileSize,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'operator',
          label: 'Оператор',
          kind: PipelineParamKind.enumeration,
          defaultValue: 'gt',
          options: <PipelineParamOption>[
            PipelineParamOption('gt', 'больше (>)'),
            PipelineParamOption('lt', 'меньше (<)'),
            PipelineParamOption('ge', 'больше или равно (≥)'),
            PipelineParamOption('le', 'меньше или равно (≤)'),
          ],
        ),
        PipelineParamSpec(
          key: 'bytes',
          label: 'Порог, байт',
          kind: PipelineParamKind.integer,
          min: 1,
        ),
        PipelineParamSpec(
          key: 'megabytes',
          label: 'Порог, МБ',
          kind: PipelineParamKind.number,
          min: 0.000001,
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'condition.extensionIn',
      nodeType: PipelineNodeTypes.condition,
      title: 'Условие: расширение файла',
      description: 'Истинно, если расширение файла входит в список.',
      validator: _validateExtensionIn,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'extensions',
          label: 'Расширения через запятую',
          kind: PipelineParamKind.string,
          required: true,
          description: 'Например: pdf, docx, png (без точки).',
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'condition.nameMatches',
      nodeType: PipelineNodeTypes.condition,
      title: 'Условие: имя файла по шаблону',
      description: 'Проверяет имя файла регулярным выражением (RegExp).',
      validator: _validateNameMatches,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'pattern',
          label: 'Регулярное выражение',
          kind: PipelineParamKind.string,
          required: true,
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'condition.variableEquals',
      nodeType: PipelineNodeTypes.condition,
      title: 'Условие: переменная равна значению',
      description:
          'Сравнивает переменную пайплайна (например, doc_type) со строкой.',
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'variable',
          label: 'Имя переменной',
          kind: PipelineParamKind.string,
          required: true,
          description: 'Например: doc_type, doc_date, inn.',
        ),
        PipelineParamSpec(
          key: 'value',
          label: 'Ожидаемое значение',
          kind: PipelineParamKind.string,
          required: true,
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'condition.hasTextLayer',
      nodeType: PipelineNodeTypes.condition,
      title: 'Условие: в PDF есть текстовый слой',
      description:
          'Истинно для PDF, из которого извлекается достаточно текста '
          '(не сканированный документ).',
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'minChars',
          label: 'Минимум символов текста',
          kind: PipelineParamKind.integer,
          defaultValue: 20,
          min: 1,
          max: 100000,
        ),
      ],
    ),

    /* ------------------------------------------------------------- output */
    PipelineOperationSpec(
      id: 'output.save',
      nodeType: PipelineNodeTypes.output,
      title: 'Сохранить файлы',
      description:
          'Переносит результаты в итоговый каталог (SHA-256 + атомарный '
          'перенос), переименовывает по шаблону и не перезаписывает файлы.',
      validator: _validateOutputSave,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'nameTemplate',
          label: 'Шаблон имени',
          kind: PipelineParamKind.string,
          defaultValue: '',
          description:
              'Пусто — исходное имя. Переменные: {orig_name}, {ext}, {date}, '
              '{year}, {counter:03d}, {doc_type}, {regex_match}, {inn} и др.',
        ),
        PipelineParamSpec(
          key: 'subdir',
          label: 'Подпапка результатов',
          kind: PipelineParamKind.string,
          defaultValue: '',
          description: 'Относительный путь внутри каталога результатов.',
        ),
        PipelineParamSpec(
          key: 'transliterate',
          label: 'Транслитерировать имя',
          kind: PipelineParamKind.boolean,
          defaultValue: false,
        ),
        PipelineParamSpec(
          key: 'regexPattern',
          label: 'Regex для {regex_match}',
          kind: PipelineParamKind.string,
          description: 'Регулярное выражение по имени исходного файла.',
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'output.manifest',
      nodeType: PipelineNodeTypes.output,
      title: 'Манифест .omniforge.json',
      description:
          'Формирует sidecar .omniforge.json в каталоге результатов: '
          'реквизиты из переменных/текста или из ранее созданного sidecar.',
      validator: _validateOutputManifest,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'extractRequisites',
          label: 'Извлекать реквизиты из текста',
          kind: PipelineParamKind.boolean,
          defaultValue: true,
        ),
        PipelineParamSpec(
          key: 'textVariable',
          label: 'Переменная с текстом',
          kind: PipelineParamKind.string,
          defaultValue: 'text',
          description: 'Если пусто — текст берётся из .txt/.md результата.',
        ),
        PipelineParamSpec(
          key: 'subdir',
          label: 'Подпапка результатов',
          kind: PipelineParamKind.string,
          defaultValue: '',
        ),
      ],
    ),
  ];

  static PipelineNodeTypeSpec? nodeTypeById(String type) {
    for (final spec in nodeTypes) {
      if (spec.type == type) return spec;
    }
    return null;
  }

  static PipelineOperationSpec? operationById(String id) {
    for (final spec in operations) {
      if (spec.id == id) return spec;
    }
    return null;
  }

  static List<PipelineOperationSpec> operationsForType(String nodeType) {
    return operations
        .where((spec) => spec.nodeType == nodeType)
        .toList(growable: false);
  }

  static const Set<String> _fallbackSecretParamKeys = <String>{
    'password',
    'userPassword',
    'ownerPassword',
    'passwd',
    'pin',
  };

  /// Возвращает копию графа, в которой значения секретных параметров
  /// (`secret: true`) заменены на пустую строку. Исходный граф не меняется.
  ///
  /// Используется для выдачи `/api/v1/presets` и экспорта профиля, чтобы
  /// пароли пайплайнов не попадали во внешние списки и файлы.
  static Map<String, Object?> redactSecretParamsInGraph(
    Map<String, Object?> graph,
  ) {
    return _redactSecretParamsGraph(graph).graph;
  }

  /// То же, что [redactSecretParamsInGraph], для JSON-строки `graph_json`.
  ///
  /// Если в графе нет секретных параметров (или JSON не является объектом),
  /// возвращается исходная строка без изменений.
  static String redactSecretParamsInGraphJson(String graphJson) {
    final Object? decoded;
    try {
      decoded = jsonDecode(graphJson);
    } on FormatException {
      return graphJson;
    }
    if (decoded is! Map) return graphJson;
    final graph = <String, Object?>{
      for (final entry in decoded.entries) '${entry.key}': entry.value,
    };
    final redacted = _redactSecretParamsGraph(graph);
    if (!redacted.changed) return graphJson;
    return jsonEncode(redacted.graph);
  }

  static ({Map<String, Object?> graph, bool changed}) _redactSecretParamsGraph(
    Map<String, Object?> graph,
  ) {
    final rawNodes = graph['nodes'];
    if (rawNodes is! List) {
      return (graph: Map<String, Object?>.of(graph), changed: false);
    }
    var changed = false;
    final nodes = <Object?>[];
    for (final rawNode in rawNodes) {
      if (rawNode is! Map) {
        nodes.add(rawNode);
        continue;
      }
      final node = <String, Object?>{
        for (final entry in rawNode.entries) '${entry.key}': entry.value,
      };
      final operationId = node['operation'];
      final operation = operationId is String
          ? PipelineCatalog.operationById(operationId)
          : null;
      final secretKeys = <String>{
        ..._fallbackSecretParamKeys,
        if (operation != null)
          for (final spec in operation.params)
            if (spec.secret) spec.key,
      };
      final rawParams = node['params'];
      if (rawParams is Map) {
        final params = <String, Object?>{};
        for (final entry in rawParams.entries) {
          final key = '${entry.key}';
          final value = entry.value;
          if (secretKeys.contains(key) && value != null) {
            final text = '$value';
            if (text.isNotEmpty) {
              params[key] = '';
              changed = true;
            } else {
              params[key] = value;
            }
          } else {
            params[key] = value;
          }
        }
        node['params'] = params;
      }
      nodes.add(node);
    }
    final result = Map<String, Object?>.of(graph);
    result['nodes'] = nodes;
    return (graph: result, changed: changed);
  }
}

/// Безопасная копия графа без значений секретных параметров
/// (см. [PipelineCatalog.redactSecretParamsInGraph]).
Map<String, Object?> redactSecretParamsInGraph(Map<String, Object?> graph) =>
    PipelineCatalog.redactSecretParamsInGraph(graph);

/// Безопасная `graph_json` без значений секретных параметров
/// (см. [PipelineCatalog.redactSecretParamsInGraphJson]).
String redactSecretParamsInGraphJson(String graphJson) =>
    PipelineCatalog.redactSecretParamsInGraphJson(graphJson);

/* ------------------------------------------------------------- параметры */

const PipelineParamSpec _extensionsFilterParam = PipelineParamSpec(
  key: 'extensions',
  label: 'Фильтр расширений',
  kind: PipelineParamKind.string,
  description:
      'Через запятую, например: pdf, png. Пусто — принимать все файлы.',
);

const PipelineParamSpec _ocrLanguageParam = PipelineParamSpec(
  key: 'language',
  label: 'Язык распознавания',
  kind: PipelineParamKind.enumeration,
  defaultValue: 'mixed',
  options: <PipelineParamOption>[
    PipelineParamOption('mixed', 'Смешанный (RU + EN)'),
    PipelineParamOption('cyrillic', 'Русский (кириллица)'),
    PipelineParamOption('english', 'Английский'),
  ],
);

const PipelineParamSpec _ocrMaxSideLenParam = PipelineParamSpec(
  key: 'maxSideLen',
  label: 'Максимальная сторона, px',
  kind: PipelineParamKind.integer,
  defaultValue: 2048,
  min: 640,
  max: 4096,
);

const PipelineParamSpec _ocrDoAngleParam = PipelineParamSpec(
  key: 'doAngle',
  label: 'Определять поворот/наклон',
  kind: PipelineParamKind.boolean,
  defaultValue: false,
);

const PipelineParamSpec _ocrNumThreadParam = PipelineParamSpec(
  key: 'numThread',
  label: 'Потоков OCR',
  kind: PipelineParamKind.integer,
  min: 1,
  max: 16,
);

const PipelineParamSpec _ocrTimeoutParam = PipelineParamSpec(
  key: 'timeoutSeconds',
  label: 'Таймаут OCR, с',
  kind: PipelineParamKind.integer,
  defaultValue: 60,
  min: 1,
  max: 600,
);

const PipelineParamSpec _ocrDpiParam = PipelineParamSpec(
  key: 'dpi',
  label: 'DPI рендера PDF',
  kind: PipelineParamKind.integer,
  defaultValue: 200,
  min: 72,
  max: 600,
);

const PipelineParamSpec _ocrPreprocessParam = PipelineParamSpec(
  key: 'preprocess',
  label: 'Предобработка скана',
  kind: PipelineParamKind.boolean,
  defaultValue: false,
  description: 'Выравнивание наклона и бинаризация перед OCR.',
);

const PipelineParamSpec _ocrExtractRequisitesParam = PipelineParamSpec(
  key: 'extractRequisites',
  label: 'Извлекать реквизиты (.omniforge.json)',
  kind: PipelineParamKind.boolean,
  defaultValue: true,
);

const PipelineParamSpec _ocrIndexParam = PipelineParamSpec(
  key: 'index',
  label: 'Индексировать в полнотекстовый поиск',
  kind: PipelineParamKind.boolean,
  defaultValue: true,
);

const PipelineParamSpec _ocrLayoutParam = PipelineParamSpec(
  key: 'layout',
  label: 'Раскладка текста',
  kind: PipelineParamKind.enumeration,
  defaultValue: 'auto',
  description: 'Порядок склейки строк и колонок (как в Umi-OCR: single/multi).',
  options: <PipelineParamOption>[
    PipelineParamOption('auto', 'Авто (как раньше)'),
    PipelineParamOption('none', 'Без обработки'),
    PipelineParamOption('multi_para', 'Несколько колонок: абзацы'),
    PipelineParamOption('multi_line', 'Несколько колонок: строки'),
    PipelineParamOption('multi_none', 'Несколько колонок: без переносов'),
    PipelineParamOption('single_para', 'Одна колонка: абзацы'),
    PipelineParamOption('single_line', 'Одна колонка: строки'),
    PipelineParamOption('single_none', 'Одна колонка: без переносов'),
    PipelineParamOption('single_code', 'Код (сохранять отступы)'),
  ],
);

const PipelineParamSpec _ocrIgnoreTopParam = PipelineParamSpec(
  key: 'ignoreTopPercent',
  label: 'Игнорировать верхнюю полосу, %',
  kind: PipelineParamKind.integer,
  defaultValue: 0,
  min: 0,
  max: 40,
);

const PipelineParamSpec _ocrIgnoreBottomParam = PipelineParamSpec(
  key: 'ignoreBottomPercent',
  label: 'Игнорировать нижнюю полосу, %',
  kind: PipelineParamKind.integer,
  defaultValue: 0,
  min: 0,
  max: 40,
);

const PipelineParamSpec _ocrIgnoreRegionsParam = PipelineParamSpec(
  key: 'ignoreRegions',
  label: 'Игнорируемые области (JSON)',
  kind: PipelineParamKind.multiline,
  description:
      'Список прямоугольников [[x0, y0, x1, y1], ...] в долях 0…1 от '
      'размера страницы, например: [[0, 0, 1, 0.12]].',
);

const PipelineParamSpec _pdfSourcePasswordParam = PipelineParamSpec(
  key: 'password',
  label: 'Пароль PDF',
  kind: PipelineParamKind.string,
  secret: true,
  description: 'Пароль исходного PDF, если он зашифрован.',
);

const PipelineParamSpec _convertTargetFormatParam = PipelineParamSpec(
  key: 'targetFormat',
  label: 'Целевой формат',
  kind: PipelineParamKind.string,
  required: true,
  description:
      'Например: pdf, docx, md, yaml, csv, png, mp4. Доступные пары — '
      'в матрице конвертаций (ConversionRegistry).',
);

const List<PipelineParamOption> _encodingOptions = <PipelineParamOption>[
  PipelineParamOption('utf-8', 'UTF-8'),
  PipelineParamOption('utf-8-bom', 'UTF-8 с BOM'),
  PipelineParamOption('utf-16le', 'UTF-16LE'),
  PipelineParamOption('utf-16be', 'UTF-16BE'),
  PipelineParamOption('windows-1251', 'Windows-1251 (CP1251)'),
  PipelineParamOption('cp866', 'CP866'),
  PipelineParamOption('koi8-r', 'KOI8-R'),
  PipelineParamOption('iso-8859-5', 'ISO-8859-5'),
];

const List<PipelineParamOption> _imageFormatOptions = <PipelineParamOption>[
  PipelineParamOption('jpg', 'JPEG'),
  PipelineParamOption('png', 'PNG'),
  PipelineParamOption('webp', 'WebP'),
];

/* ---------------------------------------------------------- валидаторы */

String? _validatePdfFlatten(Map<String, Object?> params) {
  final annotations = _boolOf(params['annotations']) ?? true;
  final forms = _boolOf(params['forms']) ?? true;
  final removeAnnotations = _boolOf(params['removeAnnotations']) ?? false;
  final flattenAnnotations = annotations && !removeAnnotations;
  if (!flattenAnnotations && !forms && !removeAnnotations) {
    return 'Выберите хотя бы одно действие: объединение аннотаций/форм '
        'или удаление аннотаций.';
  }
  return null;
}

String? _validateImageAdjust(Map<String, Object?> params) {
  final preset = _stringOf(params['preset']);
  if (preset != null && preset != 'none') return null;
  for (final key in const <String>[
    'brightness',
    'contrast',
    'saturation',
    'gamma',
    'exposure',
    'hue',
  ]) {
    if (_isPresent(params[key])) return null;
  }
  return 'Выберите фильтр или задайте хотя бы один параметр коррекции.';
}

int? _intOf(Object? raw) {
  if (raw is int) return raw;
  if (raw is num) {
    return raw.isFinite && raw == raw.roundToDouble() ? raw.toInt() : null;
  }
  if (raw is String) return int.tryParse(raw.trim());
  return null;
}

double? _doubleOf(Object? raw) {
  if (raw is num) return raw.isFinite ? raw.toDouble() : null;
  if (raw is String) {
    return double.tryParse(raw.trim().replaceAll(',', '.'));
  }
  return null;
}

bool? _boolOf(Object? raw) {
  if (raw is bool) return raw;
  if (raw is num) {
    if (raw == 0) return false;
    if (raw == 1) return true;
    return null;
  }
  if (raw is String) {
    final text = raw.trim().toLowerCase();
    if (text == 'true' || text == '1') return true;
    if (text == 'false' || text == '0') return false;
  }
  return null;
}

String? _stringOf(Object? raw) {
  if (raw == null) return null;
  final value = '$raw'.trim();
  return value.isEmpty ? null : value;
}

bool _isPresent(Object? raw) {
  if (raw == null) return false;
  if (raw is String) return raw.trim().isNotEmpty;
  return true;
}

String? _validateFileSize(Map<String, Object?> params) {
  final hasBytes = _isPresent(params['bytes']);
  final hasMb = _isPresent(params['megabytes']);
  if (hasBytes == hasMb) {
    return hasBytes
        ? 'Укажите что-то одно: bytes или megabytes.'
        : 'Укажите порог размера: bytes или megabytes.';
  }
  final bytes = _intOf(params['bytes']);
  if (hasBytes && (bytes == null || bytes <= 0)) {
    return 'Порог bytes должен быть положительным целым числом.';
  }
  final mb = _doubleOf(params['megabytes']);
  if (hasMb && (mb == null || mb <= 0)) {
    return 'Порог megabytes должен быть положительным числом.';
  }
  return null;
}

String? _validateExtensionIn(Map<String, Object?> params) {
  final raw = _stringOf(params['extensions']);
  if (raw == null) return 'Укажите хотя бы одно расширение.';
  final items = raw
      .split(RegExp(r'[,;\s]+'))
      .map((item) => item.trim())
      .where((item) => item.isNotEmpty)
      .toList(growable: false);
  if (items.isEmpty) return 'Укажите хотя бы одно расширение.';
  return null;
}

String? _validateNameMatches(Map<String, Object?> params) {
  final pattern = _stringOf(params['pattern']);
  if (pattern == null) return 'Укажите регулярное выражение (pattern).';
  try {
    RegExp(pattern);
  } on FormatException catch (error) {
    return 'Некорректное регулярное выражение «$pattern»: ${error.message}';
  }
  return null;
}

String? _validateImageResize(Map<String, Object?> params) {
  final percent = _intOf(params['percent']);
  final width = _intOf(params['width']);
  final height = _intOf(params['height']);
  final mode = (_stringOf(params['mode']) ?? 'fit').toLowerCase();
  if (percent == null && width == null && height == null) {
    return 'Укажите percent или width/height.';
  }
  if (percent != null && (width != null || height != null)) {
    return 'Нельзя одновременно задавать percent и width/height.';
  }
  if (mode != 'fit' && mode != 'fill' && mode != 'pad') {
    return 'Неизвестный режим вписывания «$mode» (fit, fill, pad).';
  }
  if (mode != 'fit' && (width == null || height == null)) {
    return 'Для режимов fill и pad нужно указать и width, и height.';
  }
  return null;
}

String? _validateImagePreprocess(Map<String, Object?> params) {
  final deskew = _boolOf(params['deskew']) ?? true;
  final binarize = _boolOf(params['binarize']) ?? true;
  if (!deskew && !binarize) {
    return 'Выберите хотя бы одно действие: deskew или binarize.';
  }
  return null;
}

String? _validatePdfRedact(Map<String, Object?> params) {
  final autoPii = _boolOf(params['autoPii']) ?? true;
  if (!autoPii) {
    return 'В пайплайне ручные области недоступны — включите autoPii '
        '(автопоиск персональных данных).';
  }
  return null;
}

String? _validatePdfEncrypt(Map<String, Object?> params) {
  final user = _stringOf(params['userPassword']);
  final owner = _stringOf(params['ownerPassword']);
  if (user == null && owner == null) {
    return 'Укажите userPassword или ownerPassword.';
  }
  return null;
}

String? _validateSubdir(Object? raw) {
  final value = _stringOf(raw);
  if (value == null) return null;
  final normalized = value.replaceAll('\\', '/');
  if (normalized.startsWith('/') ||
      RegExp(r'^[A-Za-z]:').hasMatch(normalized)) {
    return 'Подкаталог результатов не может быть абсолютным путём.';
  }
  final segments = normalized
      .split('/')
      .where((segment) => segment.isNotEmpty)
      .toList(growable: false);
  if (segments.any((segment) => segment == '..' || segment == '.')) {
    return 'Подкаталог результатов не может содержать «..» или «.».';
  }
  return null;
}

String? _validateOutputSave(Map<String, Object?> params) {
  final subdirError = _validateSubdir(params['subdir']);
  if (subdirError != null) return subdirError;
  final pattern = _stringOf(params['regexPattern']);
  if (pattern != null) {
    try {
      RegExp(pattern);
    } on FormatException catch (error) {
      return 'Некорректное регулярное выражение «$pattern»: ${error.message}';
    }
  }
  return null;
}

String? _validateOutputManifest(Map<String, Object?> params) {
  return _validateSubdir(params['subdir']);
}
