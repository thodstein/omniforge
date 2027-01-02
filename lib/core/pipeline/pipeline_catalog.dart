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
    this.allowNoOutputs = false,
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

  /// Операция принимает список входов: исполнитель передаёт в `inputs` все
  /// входящие файлы узла (fan-in), а не только текущий (например,
  /// `image.stitch`, `image.contactSheet`, `spreadsheet.merge`,
  /// `archive.create`). Явно заданный параметр `inputs` имеет приоритет.
  final bool passInputsList;

  /// Операция может завершиться без файлов результата: пустой список
  /// `outputs` не считается ошибкой (например, `pdf.metadata` в режиме
  /// `readOnly: true` возвращает только метрики).
  final bool allowNoOutputs;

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
        _ocrDocxParam,
        _ocrJsonlParam,
        _ocrTxtPerFileParam,
        _ocrForceParam,
        _ocrSkipTextPagesParam,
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
        _ocrForceParam,
        _ocrSkipTextPagesParam,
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
        _ocrForceParam,
        _ocrSkipTextPagesParam,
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
        _ocrForceParam,
        _ocrSkipTextPagesParam,
        _ocrLayoutParam,
        _ocrIgnoreTopParam,
        _ocrIgnoreBottomParam,
        _ocrIgnoreRegionsParam,
        _pdfSourcePasswordParam,
      ],
    ),
    PipelineOperationSpec(
      id: 'ocr.barcodes',
      nodeType: PipelineNodeTypes.intelligent,
      title: 'OCR: штрихкоды',
      description:
          'Сканирует штрихкоды (QR, Code 128, EAN-13 и др.) на изображениях и '
          'PDF офлайн (zxing-cpp); результат — JSON и TXT.',
      jobKind: 'ocr.barcodes',
      multiOutput: true,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'formats',
          label: 'Форматы штрихкодов',
          kind: PipelineParamKind.string,
          description:
              'Через запятую (qrCode, code128, ean13…). Пусто — все форматы.',
        ),
        _ocrDpiParam,
        _pdfSourcePasswordParam,
      ],
    ),
    PipelineOperationSpec(
      id: 'ocr.books',
      nodeType: PipelineNodeTypes.intelligent,
      title: 'OCR книг и комиксов',
      description:
          'Распознаёт изображения-страницы книг (CBZ/ZIP, EPUB, FB2, MOBI, XPS) '
          'в TXT и Markdown.',
      jobKind: 'ocr.books',
      multiOutput: true,
      params: <PipelineParamSpec>[
        _ocrLanguageParam,
        _ocrMaxSideLenParam,
        _ocrDoAngleParam,
        _ocrNumThreadParam,
        _ocrTimeoutParam,
        _ocrLayoutParam,
        _ocrIgnoreTopParam,
        _ocrIgnoreBottomParam,
        _ocrIgnoreRegionsParam,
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
      id: 'convert.zip',
      nodeType: PipelineNodeTypes.transform,
      title: 'Конвертировать содержимое ZIP',
      description:
          'Конвертирует файлы внутри ZIP-архива в целевой формат и упаковывает '
          'результат в новый ZIP-архив.',
      jobKind: 'convert.zip',
      params: <PipelineParamSpec>[_convertTargetFormatParam],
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
    PipelineOperationSpec(
      id: 'spreadsheet.diff',
      nodeType: PipelineNodeTypes.transform,
      title: 'Сравнить таблицы XLSX',
      description:
          'Сравнивает две книги XLSX (или CSV/TSV) по листам и сохраняет '
          'отчёты в XLSX и CSV (*_diff.xlsx, *_diff.csv). Если пути left/right '
          'не заданы, берутся входящие файлы узла.',
      jobKind: 'spreadsheet.diff',
      multiOutput: true,
      validator: _validateSpreadsheetDiff,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'left',
          label: 'Левый файл таблицы',
          kind: PipelineParamKind.string,
          description:
              'Путь к XLSX, CSV или TSV; пусто — первый входящий файл.',
        ),
        PipelineParamSpec(
          key: 'right',
          label: 'Правый файл таблицы',
          kind: PipelineParamKind.string,
          description:
              'Путь к XLSX, CSV или TSV; пусто — следующий входящий файл.',
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'spreadsheet.merge',
      nodeType: PipelineNodeTypes.transform,
      title: 'Объединить таблицы XLSX',
      description:
          'Объединяет несколько книг XLSX (или CSV/TSV) в одну книгу по '
          'стратегии appendRows, separateSheets или replace.',
      jobKind: 'spreadsheet.merge',
      passInputsList: true,
      validator: _validateSpreadsheetMerge,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'inputs',
          label: 'Файлы таблиц',
          kind: PipelineParamKind.multiline,
          description:
              'Пути к файлам (по одному в строке, не менее двух). '
              'Пусто — исполнитель передаёт все входящие файлы узла.',
        ),
        PipelineParamSpec(
          key: 'base',
          label: 'Базовая таблица',
          kind: PipelineParamKind.string,
          description: 'Путь к XLSX-основе (необязательно).',
        ),
        PipelineParamSpec(
          key: 'strategy',
          label: 'Стратегия объединения',
          kind: PipelineParamKind.enumeration,
          defaultValue: 'appendRows',
          options: <PipelineParamOption>[
            PipelineParamOption('appendRows', 'Добавить строки (appendRows)'),
            PipelineParamOption(
              'separateSheets',
              'Отдельные листы (separateSheets)',
            ),
            PipelineParamOption('replace', 'Заменить (replace)'),
          ],
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'spreadsheet.mailMerge',
      nodeType: PipelineNodeTypes.transform,
      title: 'Mail Merge: DOCX по таблице',
      description:
          'Подставляет строки таблицы XLSX в шаблон DOCX и сохраняет '
          'документы в каталог результатов.',
      jobKind: 'spreadsheet.mailMerge',
      multiOutput: true,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'template',
          label: 'Шаблон DOCX',
          kind: PipelineParamKind.string,
          required: true,
          description: 'Путь к файлу шаблона .docx.',
        ),
        PipelineParamSpec(
          key: 'data',
          label: 'Таблица данных XLSX',
          kind: PipelineParamKind.string,
          required: true,
          description: 'Путь к файлу данных .xlsx.',
        ),
        PipelineParamSpec(
          key: 'fileNameTemplate',
          label: 'Шаблон имени результата',
          kind: PipelineParamKind.string,
          description: 'Например: Договор_{Номер}.docx.',
        ),
        PipelineParamSpec(
          key: 'sheetName',
          label: 'Лист XLSX',
          kind: PipelineParamKind.string,
          description: 'Пусто — первый лист.',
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
    PipelineOperationSpec(
      id: 'image.crop',
      nodeType: PipelineNodeTypes.transform,
      title: 'Обрезать изображение',
      description:
          'Вырезает прямоугольную область заданной ширины и высоты со '
          'смещением (x, y) от левого верхнего угла.',
      jobKind: 'image.crop',
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'width',
          label: 'Ширина обрезки, px',
          kind: PipelineParamKind.integer,
          required: true,
          min: 1,
          max: 100000,
        ),
        PipelineParamSpec(
          key: 'height',
          label: 'Высота обрезки, px',
          kind: PipelineParamKind.integer,
          required: true,
          min: 1,
          max: 100000,
        ),
        PipelineParamSpec(
          key: 'x',
          label: 'Отступ слева, px',
          kind: PipelineParamKind.integer,
          defaultValue: 0,
          min: 0,
          max: 100000,
        ),
        PipelineParamSpec(
          key: 'y',
          label: 'Отступ сверху, px',
          kind: PipelineParamKind.integer,
          defaultValue: 0,
          min: 0,
          max: 100000,
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'image.rotate',
      nodeType: PipelineNodeTypes.transform,
      title: 'Повернуть изображение',
      description:
          'Поворачивает изображение на заданный угол (нормализуется по '
          'модулю 360°).',
      jobKind: 'image.rotate',
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'degrees',
          label: 'Угол поворота, °',
          kind: PipelineParamKind.integer,
          required: true,
          description:
              'Положительное значение — по часовой стрелке; 90, 180 или 270.',
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'image.identify',
      nodeType: PipelineNodeTypes.transform,
      title: 'Информация об изображении',
      description:
          'Определяет формат, размеры, глубину цвета и метаданные '
          '(EXIF/GPS) в metrics задания; файл передаётся дальше без изменений.',
      jobKind: 'image.identify',
    ),
    PipelineOperationSpec(
      id: 'image.deskew',
      nodeType: PipelineNodeTypes.transform,
      title: 'Выровнять наклон (deskew)',
      description: 'Автоматически выпрямляет наклон скана; результат — PNG.',
      jobKind: 'image.deskew',
      params: <PipelineParamSpec>[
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
      id: 'image.binarize',
      nodeType: PipelineNodeTypes.transform,
      title: 'Бинаризовать изображение',
      description: 'Переводит изображение в чёрно-белый вид (PNG).',
      jobKind: 'image.binarize',
    ),
    PipelineOperationSpec(
      id: 'image.updateMetadata',
      nodeType: PipelineNodeTypes.transform,
      title: 'Изменить метаданные изображения (EXIF)',
      description:
          'Записывает описание, автора, копирайт, программу, дату и '
          'GPS-координаты или удаляет GPS из EXIF; результат *_meta.*.',
      jobKind: 'image.updateMetadata',
      validator: _validateImageUpdateMetadata,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'description',
          label: 'Описание (ImageDescription)',
          kind: PipelineParamKind.string,
        ),
        PipelineParamSpec(
          key: 'artist',
          label: 'Автор (Artist)',
          kind: PipelineParamKind.string,
        ),
        PipelineParamSpec(
          key: 'copyright',
          label: 'Копирайт (Copyright)',
          kind: PipelineParamKind.string,
        ),
        PipelineParamSpec(
          key: 'software',
          label: 'Программа (Software)',
          kind: PipelineParamKind.string,
        ),
        PipelineParamSpec(
          key: 'dateTime',
          label: 'Дата и время (DateTime)',
          kind: PipelineParamKind.string,
          description: 'Строка EXIF, например 2026:12:31 12:00:00.',
        ),
        PipelineParamSpec(
          key: 'latitude',
          label: 'Широта, °',
          kind: PipelineParamKind.number,
          min: -90,
          max: 90,
          description: 'Указывается вместе с долготой.',
        ),
        PipelineParamSpec(
          key: 'longitude',
          label: 'Долгота, °',
          kind: PipelineParamKind.number,
          min: -180,
          max: 180,
          description: 'Указывается вместе с широтой.',
        ),
        PipelineParamSpec(
          key: 'removeGps',
          label: 'Удалить GPS-координаты',
          kind: PipelineParamKind.boolean,
          defaultValue: false,
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'image.stitch',
      nodeType: PipelineNodeTypes.transform,
      title: 'Склеить изображения',
      description:
          'Склеивает несколько изображений в одно вертикально или '
          'горизонтально (PNG).',
      jobKind: 'image.stitch',
      passInputsList: true,
      validator: _validateImageStitch,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'inputs',
          label: 'Изображения',
          kind: PipelineParamKind.multiline,
          description:
              'Пути к изображениям (не менее двух, по одному в строке); '
              'пусто — список передаётся исполнителем из входящих файлов.',
        ),
        PipelineParamSpec(
          key: 'horizontal',
          label: 'Горизонтально',
          kind: PipelineParamKind.boolean,
          defaultValue: false,
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'image.contactSheet',
      nodeType: PipelineNodeTypes.transform,
      title: 'Контактный лист изображений',
      description:
          'Собирает миниатюры нескольких изображений в сетку (PNG, '
          '<base>_sheet.png).',
      jobKind: 'image.contactSheet',
      passInputsList: true,
      validator: _validateImageContactSheet,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'inputs',
          label: 'Изображения',
          kind: PipelineParamKind.multiline,
          description:
              'Пути к изображениям (не менее двух, по одному в строке); '
              'пусто — список передаётся исполнителем из входящих файлов.',
        ),
        PipelineParamSpec(
          key: 'columns',
          label: 'Колонок (1–20)',
          kind: PipelineParamKind.integer,
          defaultValue: 4,
          min: 1,
          max: 20,
        ),
        PipelineParamSpec(
          key: 'tileSize',
          label: 'Размер плитки, px',
          kind: PipelineParamKind.integer,
          defaultValue: 240,
          min: 48,
          max: 1024,
        ),
      ],
    ),

    PipelineOperationSpec(
      id: 'image.watermark',
      nodeType: PipelineNodeTypes.transform,
      title: 'Водяной знак на изображении',
      description:
          'Накладывает текстовый и/или графический водяной знак (позиция, '
          'прозрачность, поворот, масштаб, плитка).',
      jobKind: 'image.watermark',
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'text',
          label: 'Текст знака',
          kind: PipelineParamKind.string,
          description: 'Кириллица доступна при установленном ImageMagick.',
        ),
        PipelineParamSpec(
          key: 'watermarkImage',
          label: 'Изображение-знак (путь)',
          kind: PipelineParamKind.string,
        ),
        PipelineParamSpec(
          key: 'position',
          label: 'Позиция',
          kind: PipelineParamKind.enumeration,
          defaultValue: 'bottomRight',
          options: <PipelineParamOption>[
            PipelineParamOption('topLeft', 'Сверху слева'),
            PipelineParamOption('topCenter', 'Сверху по центру'),
            PipelineParamOption('topRight', 'Сверху справа'),
            PipelineParamOption('middleLeft', 'Слева'),
            PipelineParamOption('center', 'По центру'),
            PipelineParamOption('middleRight', 'Справа'),
            PipelineParamOption('bottomLeft', 'Снизу слева'),
            PipelineParamOption('bottomCenter', 'Снизу по центру'),
            PipelineParamOption('bottomRight', 'Снизу справа'),
            PipelineParamOption('tile', 'Плитка'),
          ],
        ),
        PipelineParamSpec(
          key: 'opacity',
          label: 'Прозрачность, %',
          kind: PipelineParamKind.number,
          defaultValue: 50,
          min: 0,
          max: 100,
        ),
        PipelineParamSpec(
          key: 'scale',
          label: 'Масштаб знака, %',
          kind: PipelineParamKind.integer,
          defaultValue: 25,
          min: 1,
          max: 100,
        ),
        PipelineParamSpec(
          key: 'rotation',
          label: 'Поворот, °',
          kind: PipelineParamKind.number,
          defaultValue: 0,
          min: -180,
          max: 180,
        ),
        PipelineParamSpec(
          key: 'fontSize',
          label: 'Размер шрифта, px',
          kind: PipelineParamKind.integer,
          defaultValue: 32,
          min: 8,
          max: 512,
        ),
        PipelineParamSpec(
          key: 'color',
          label: 'Цвет (#RRGGBB)',
          kind: PipelineParamKind.string,
          defaultValue: '#FFFFFF',
        ),
        PipelineParamSpec(
          key: 'margin',
          label: 'Отступ, px',
          kind: PipelineParamKind.integer,
          defaultValue: 16,
          min: 0,
          max: 512,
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
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'image.collage',
      nodeType: PipelineNodeTypes.transform,
      title: 'Коллаж из изображений',
      description:
          'Собирает несколько изображений в равномерную сетку с фоном, '
          'отступами и вписыванием cover/contain.',
      jobKind: 'image.collage',
      passInputsList: true,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'inputs',
          label: 'Изображения',
          kind: PipelineParamKind.multiline,
          description: 'Пути к изображениям (по одному в строке); пусто — входящие файлы.',
        ),
        PipelineParamSpec(
          key: 'columns',
          label: 'Колонок (1–12)',
          kind: PipelineParamKind.integer,
          defaultValue: 2,
          min: 1,
          max: 12,
        ),
        PipelineParamSpec(
          key: 'spacing',
          label: 'Отступы, px',
          kind: PipelineParamKind.integer,
          defaultValue: 8,
          min: 0,
          max: 256,
        ),
        PipelineParamSpec(
          key: 'background',
          label: 'Фон (#RRGGBB)',
          kind: PipelineParamKind.string,
          defaultValue: '#FFFFFF',
        ),
        PipelineParamSpec(
          key: 'cellSize',
          label: 'Размер ячейки, px',
          kind: PipelineParamKind.integer,
          defaultValue: 256,
          min: 64,
          max: 4096,
        ),
        PipelineParamSpec(
          key: 'fit',
          label: 'Вписывание',
          kind: PipelineParamKind.enumeration,
          defaultValue: 'cover',
          options: <PipelineParamOption>[
            PipelineParamOption('cover', 'Заполнить (cover)'),
            PipelineParamOption('contain', 'Вместить (contain)'),
          ],
        ),
        PipelineParamSpec(
          key: 'format',
          label: 'Формат результата',
          kind: PipelineParamKind.enumeration,
          defaultValue: 'jpg',
          options: _imageFormatOptions,
        ),
        PipelineParamSpec(
          key: 'quality',
          label: 'Качество (1–100)',
          kind: PipelineParamKind.integer,
          defaultValue: 90,
          min: 1,
          max: 100,
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'image.compare',
      nodeType: PipelineNodeTypes.transform,
      title: 'Сравнить изображения',
      description:
          'Сравнивает два изображения: рядом, разница (усиленная) или '
          'смешивание 50/50; метрики различий.',
      jobKind: 'image.compare',
      passInputsList: true,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'inputs',
          label: 'Изображения (2)',
          kind: PipelineParamKind.multiline,
          description: 'Два пути (по одному в строке); пусто — входящие файлы.',
        ),
        PipelineParamSpec(
          key: 'mode',
          label: 'Режим',
          kind: PipelineParamKind.enumeration,
          defaultValue: 'sideBySide',
          options: <PipelineParamOption>[
            PipelineParamOption('sideBySide', 'Рядом'),
            PipelineParamOption('difference', 'Разница'),
            PipelineParamOption('blend', 'Смешивание 50/50'),
          ],
        ),
        PipelineParamSpec(
          key: 'tolerance',
          label: 'Допуск (0–255)',
          kind: PipelineParamKind.integer,
          defaultValue: 0,
          min: 0,
          max: 255,
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'image.curves',
      nodeType: PipelineNodeTypes.transform,
      title: 'Кривые и уровни изображения',
      description:
          'Тон-коррекция по точкам кривой (канал rgb/r/g/b) и уровням '
          'black/white/gamma.',
      jobKind: 'image.curves',
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'channel',
          label: 'Канал',
          kind: PipelineParamKind.enumeration,
          defaultValue: 'rgb',
          options: <PipelineParamOption>[
            PipelineParamOption('rgb', 'RGB'),
            PipelineParamOption('r', 'Красный'),
            PipelineParamOption('g', 'Зелёный'),
            PipelineParamOption('b', 'Синий'),
          ],
        ),
        PipelineParamSpec(
          key: 'points',
          label: 'Точки кривой',
          kind: PipelineParamKind.string,
          description: 'Например: 0:0,0.5:0.6,1:1 (2–17 точек, x возрастает).',
        ),
        PipelineParamSpec(
          key: 'black',
          label: 'Чёрная точка (0–1)',
          kind: PipelineParamKind.number,
          defaultValue: 0,
          min: 0,
          max: 1,
        ),
        PipelineParamSpec(
          key: 'white',
          label: 'Белая точка (0–1)',
          kind: PipelineParamKind.number,
          defaultValue: 1,
          min: 0,
          max: 1,
        ),
        PipelineParamSpec(
          key: 'gamma',
          label: 'Гамма (0.1–5)',
          kind: PipelineParamKind.number,
          defaultValue: 1,
          min: 0.1,
          max: 5,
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
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'image.lut',
      nodeType: PipelineNodeTypes.transform,
      title: 'Цветокоррекция LUT (.cube)',
      description: 'Применяет 3D-LUT из файла .cube с заданной интенсивностью.',
      jobKind: 'image.lut',
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'lutPath',
          label: 'Файл .cube',
          kind: PipelineParamKind.string,
          required: true,
        ),
        PipelineParamSpec(
          key: 'intensity',
          label: 'Интенсивность, %',
          kind: PipelineParamKind.number,
          defaultValue: 100,
          min: 0,
          max: 100,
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
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'image.filter',
      nodeType: PipelineNodeTypes.transform,
      title: 'Стилевой фильтр изображения',
      description: '14 именованных стилевых пресетов с регулируемой силой.',
      jobKind: 'image.filter',
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'preset',
          label: 'Пресет',
          kind: PipelineParamKind.enumeration,
          required: true,
          options: <PipelineParamOption>[
            PipelineParamOption('warm', 'Тёплый'),
            PipelineParamOption('cool', 'Холодный'),
            PipelineParamOption('vintage', 'Винтаж'),
            PipelineParamOption('noir', 'Нуар (ч/б)'),
            PipelineParamOption('fade', 'Выцветший'),
            PipelineParamOption('vivid', 'Сочный'),
            PipelineParamOption('cinematic', 'Кинематографичный'),
            PipelineParamOption('matte', 'Матовый'),
            PipelineParamOption('golden', 'Золотистый'),
            PipelineParamOption('arctic', 'Арктический'),
            PipelineParamOption('sunset', 'Закат'),
            PipelineParamOption('film', 'Плёночный'),
            PipelineParamOption('dramatic', 'Драматичный'),
            PipelineParamOption('soft', 'Мягкий'),
          ],
        ),
        PipelineParamSpec(
          key: 'strength',
          label: 'Сила, %',
          kind: PipelineParamKind.integer,
          defaultValue: 100,
          min: 0,
          max: 100,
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
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'image.privacyRedact',
      nodeType: PipelineNodeTypes.transform,
      title: 'Редакция приватности изображения',
      description:
          'Размывает, пикселизирует или заливает области (x,y,w,h в долях, '
          'режим blur/pixelate/solid) и очищает EXIF.',
      jobKind: 'image.privacyRedact',
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'regions',
          label: 'Области',
          kind: PipelineParamKind.multiline,
          required: true,
          description:
              'Строки x,y,w,h[,blur|pixelate|solid[,strength]] в долях 0…1; '
              'несколько — через ; или с новой строки.',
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
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'image.idPhoto',
      nodeType: PipelineNodeTypes.transform,
      title: 'Фото на документ',
      description:
          'Кадрирует и масштабирует изображение под биометрический формат '
          'в миллиметрах при заданном DPI.',
      jobKind: 'image.idPhoto',
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'preset',
          label: 'Формат',
          kind: PipelineParamKind.enumeration,
          defaultValue: '3x4',
          options: <PipelineParamOption>[
            PipelineParamOption('3x4', '3×4 (30×40 мм)'),
            PipelineParamOption('35x45', '35×45 мм'),
            PipelineParamOption('35x45-eu', '35×45 мм (ЕС)'),
            PipelineParamOption('2x2in', '2×2 дюйма (50.8×50.8 мм)'),
            PipelineParamOption('4x6', '4×6 (40×60 мм)'),
          ],
        ),
        PipelineParamSpec(
          key: 'dpi',
          label: 'DPI (150–600)',
          kind: PipelineParamKind.integer,
          defaultValue: 300,
          min: 150,
          max: 600,
        ),
        PipelineParamSpec(
          key: 'offsetX',
          label: 'Сдвиг по X, %',
          kind: PipelineParamKind.number,
          defaultValue: 0,
          min: -100,
          max: 100,
        ),
        PipelineParamSpec(
          key: 'offsetY',
          label: 'Сдвиг по Y, %',
          kind: PipelineParamKind.number,
          defaultValue: 0,
          min: -100,
          max: 100,
        ),
        PipelineParamSpec(
          key: 'format',
          label: 'Формат результата',
          kind: PipelineParamKind.enumeration,
          defaultValue: 'jpg',
          options: _imageFormatOptions,
        ),
        PipelineParamSpec(
          key: 'quality',
          label: 'Качество (70–100)',
          kind: PipelineParamKind.integer,
          defaultValue: 92,
          min: 70,
          max: 100,
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'image.vectorize',
      nodeType: PipelineNodeTypes.transform,
      title: 'Векторизовать изображение в SVG',
      description:
          'Растеризация → SVG: квантование цветов и контуры (OpenCV, локальный '
          'Python-сайдкар); результат — <base>.svg.',
      jobKind: 'image.vectorize',
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'colors',
          label: 'Число цветов (2–32)',
          kind: PipelineParamKind.integer,
          defaultValue: 8,
          min: 2,
          max: 32,
        ),
        PipelineParamSpec(
          key: 'tolerance',
          label: 'Упрощение контуров, px (0–10)',
          kind: PipelineParamKind.number,
          defaultValue: 1,
          min: 0,
          max: 10,
        ),
        PipelineParamSpec(
          key: 'transparentBackground',
          label: 'Прозрачный фон',
          kind: PipelineParamKind.boolean,
          defaultValue: false,
        ),
      ],
    ),

    /* ---------------------------------------------------------------- PDF */
    PipelineOperationSpec(
      id: 'pdf.compress',
      nodeType: PipelineNodeTypes.transform,
      title: 'Сжать PDF',
      description:
          'Сжатие по пресету (screen/office/ebook/print/prepress) или до '
          'точного целевого размера targetBytes.',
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
            PipelineParamOption('ebook', 'Электронная книга (ebook)'),
            PipelineParamOption('print', 'Печать (print)'),
            PipelineParamOption('prepress', 'Допечатная подготовка (prepress)'),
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
      allowNoOutputs: true,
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
    PipelineOperationSpec(
      id: 'pdf.merge',
      nodeType: PipelineNodeTypes.transform,
      title: 'Объединить PDF и документы',
      description:
          'Склеивает несколько PDF в один файл *_merged.pdf; офисные '
          'документы, книги, DjVu и изображения предварительно '
          'конвертируются в PDF. Если sources не заданы, берутся входящие '
          'файлы узла.',
      jobKind: 'pdf.merge',
      validator: _validatePdfMerge,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'sources',
          label: 'Исходные файлы',
          kind: PipelineParamKind.multiline,
          description:
              'Не менее двух путей (по одному в строке) или пусто — '
              'используются входящие файлы узла: PDF, офисные документы, '
              'книги, DjVu или изображения.',
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'pdf.split',
      nodeType: PipelineNodeTypes.transform,
      title: 'Разделить PDF',
      description:
          'Делит PDF на части: по диапазонам страниц, по шагу, по '
          'закладкам, по пустым листам или по максимальному размеру части.',
      jobKind: 'pdf.split',
      multiOutput: true,
      validator: _validatePdfSplit,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'mode',
          label: 'Режим разбиения',
          kind: PipelineParamKind.enumeration,
          defaultValue: 'ranges',
          options: <PipelineParamOption>[
            PipelineParamOption('ranges', 'По диапазонам страниц'),
            PipelineParamOption('steps', 'Каждые N страниц'),
            PipelineParamOption('bookmarks', 'По закладкам'),
            PipelineParamOption('blank', 'По пустым листам'),
            PipelineParamOption('maxsize', 'По размеру части'),
          ],
        ),
        PipelineParamSpec(
          key: 'ranges',
          label: 'Диапазоны страниц',
          kind: PipelineParamKind.string,
          description: 'Например: 1-3, 5, 7-End или 8- (для режима ranges).',
        ),
        PipelineParamSpec(
          key: 'step',
          label: 'Шаг, страниц',
          kind: PipelineParamKind.integer,
          min: 1,
          max: 100000,
          description: 'Количество страниц в каждой части (для режима steps).',
        ),
        PipelineParamSpec(
          key: 'bookmarkDepth',
          label: 'Глубина закладок',
          kind: PipelineParamKind.integer,
          defaultValue: 0,
          min: 0,
          max: 6,
          description: 'Для режима bookmarks: 0 — все уровни, 1–6 — до H1–H6 включительно.',
        ),
        PipelineParamSpec(
          key: 'maxBytes',
          label: 'Максимальный размер части, байт',
          kind: PipelineParamKind.integer,
          min: 1000,
          description: 'Для режима maxsize; не менее 1000.',
        ),
        _pdfSourcePasswordParam,
      ],
    ),
    PipelineOperationSpec(
      id: 'pdf.decrypt',
      nodeType: PipelineNodeTypes.transform,
      title: 'Снять защиту PDF',
      description:
          'Расшифровывает PDF с известным паролем и сохраняет копию '
          '*_decrypted.pdf.',
      jobKind: 'pdf.decrypt',
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'password',
          label: 'Пароль PDF',
          kind: PipelineParamKind.string,
          required: true,
          secret: true,
          description: 'Пароль защищённого PDF для снятия шифрования.',
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'pdf.validatePdfA',
      nodeType: PipelineNodeTypes.transform,
      title: 'Проверить PDF/A (структурно)',
      description:
          'Анализирует XMP pdfaid, OutputIntent и ICC-профиль, сохраняет '
          'отчёт *_check.txt; это структурная проверка, не сертификация '
          'veraPDF.',
      jobKind: 'pdf.validatePdfA',
      params: <PipelineParamSpec>[_pdfSourcePasswordParam],
    ),
    PipelineOperationSpec(
      id: 'pdf.pagePlan',
      nodeType: PipelineNodeTypes.transform,
      title: 'Редактор страниц PDF (план)',
      description:
          'Применяет план страниц (порядок, поворот, обрезка, пустые '
          'страницы); результат — *_edited.pdf.',
      jobKind: 'pdf.pagePlan',
      validator: _validatePdfPagePlan,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'plan',
          label: 'План страниц (JSON)',
          kind: PipelineParamKind.multiline,
          required: true,
          description:
              'JSON-массив объектов плана (источник, поворот, обрезка, '
              'пустая страница).',
        ),
        _pdfSourcePasswordParam,
      ],
    ),
    PipelineOperationSpec(
      id: 'pdf.watermark',
      nodeType: PipelineNodeTypes.transform,
      title: 'Водяной знак PDF',
      description:
          'Накладывает текстовый водяной знак по центру или плиткой на все '
          'страницы; результат — *_watermark.pdf.',
      jobKind: 'pdf.watermark',
      validator: _validatePdfWatermark,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'text',
          label: 'Текст водяного знака',
          kind: PipelineParamKind.string,
          required: true,
        ),
        PipelineParamSpec(
          key: 'opacity',
          label: 'Прозрачность (0.01–1)',
          kind: PipelineParamKind.number,
          defaultValue: 0.18,
          min: 0.01,
          max: 1,
        ),
        PipelineParamSpec(
          key: 'fontSize',
          label: 'Размер шрифта, pt (6–400)',
          kind: PipelineParamKind.number,
          defaultValue: 42,
          min: 6,
          max: 400,
        ),
        PipelineParamSpec(
          key: 'angle',
          label: 'Угол наклона, °',
          kind: PipelineParamKind.number,
          defaultValue: -35,
          min: -180,
          max: 180,
        ),
        PipelineParamSpec(
          key: 'tile',
          label: 'Плиткой по всей странице',
          kind: PipelineParamKind.boolean,
          defaultValue: false,
        ),
        _pdfWatermarkColorParam,
        _pdfSourcePasswordParam,
      ],
    ),
    PipelineOperationSpec(
      id: 'pdf.pageNumbers',
      nodeType: PipelineNodeTypes.transform,
      title: 'Нумерация страниц PDF',
      description:
          'Добавляет номера страниц по шаблону с {page} и {total}; '
          'результат — *_numbered.pdf.',
      jobKind: 'pdf.pageNumbers',
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'template',
          label: 'Шаблон нумерации',
          kind: PipelineParamKind.string,
          defaultValue: 'Страница {page} из {total}',
          description: 'Переменные: {page} и {total}.',
        ),
        PipelineParamSpec(
          key: 'startNumber',
          label: 'Начальный номер',
          kind: PipelineParamKind.integer,
          defaultValue: 1,
          min: 0,
          max: 999999,
        ),
        _pdfAlignCenterParam,
        PipelineParamSpec(
          key: 'fontSize',
          label: 'Размер шрифта, pt (4–72)',
          kind: PipelineParamKind.number,
          defaultValue: 10,
          min: 4,
          max: 72,
        ),
        PipelineParamSpec(
          key: 'margin',
          label: 'Отступ, pt (0–200)',
          kind: PipelineParamKind.number,
          defaultValue: 24,
          min: 0,
          max: 200,
        ),
        _pdfPageNumbersColorParam,
        _pdfSourcePasswordParam,
      ],
    ),
    PipelineOperationSpec(
      id: 'pdf.bates',
      nodeType: PipelineNodeTypes.transform,
      title: 'Нумерация Бейтса PDF',
      description:
          'Добавляет номера Бейтса (prefix + номер + suffix) на страницы; '
          'результат — *_bates.pdf.',
      jobKind: 'pdf.bates',
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'prefix',
          label: 'Префикс',
          kind: PipelineParamKind.string,
          defaultValue: '',
        ),
        PipelineParamSpec(
          key: 'suffix',
          label: 'Суффикс',
          kind: PipelineParamKind.string,
          defaultValue: '',
        ),
        PipelineParamSpec(
          key: 'startNumber',
          label: 'Начальный номер',
          kind: PipelineParamKind.integer,
          defaultValue: 1,
          min: 0,
          max: 999999999,
        ),
        PipelineParamSpec(
          key: 'digits',
          label: 'Разрядность номера (1–12)',
          kind: PipelineParamKind.integer,
          defaultValue: 6,
          min: 1,
          max: 12,
        ),
        _pdfAlignRightParam,
        PipelineParamSpec(
          key: 'fontSize',
          label: 'Размер шрифта, pt (4–72)',
          kind: PipelineParamKind.number,
          defaultValue: 9,
          min: 4,
          max: 72,
        ),
        PipelineParamSpec(
          key: 'margin',
          label: 'Отступ, pt (0–200)',
          kind: PipelineParamKind.number,
          defaultValue: 20,
          min: 0,
          max: 200,
        ),
        _pdfBatesColorParam,
        _pdfSourcePasswordParam,
      ],
    ),
    PipelineOperationSpec(
      id: 'pdf.signatureStamp',
      nodeType: PipelineNodeTypes.transform,
      title: 'Штамп электронной подписи PDF',
      description:
          'Накладывает штамп ЭП (изображение-факсимиле или текст реквизитов) '
          'на все страницы или выбранную страницу; результат — *_stamp.pdf.',
      jobKind: 'pdf.signatureStamp',
      validator: _validatePdfSignatureStamp,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'imagePath',
          label: 'Путь к изображению штампа',
          kind: PipelineParamKind.string,
          description:
              'PNG/JPG с подписью или печатью; пусто — текстовый штамп.',
        ),
        PipelineParamSpec(
          key: 'lines',
          label: 'Реквизиты штампа',
          kind: PipelineParamKind.multiline,
          description: 'Строки текста штампа (по одной в строке).',
        ),
        PipelineParamSpec(
          key: 'title',
          label: 'Заголовок штампа',
          kind: PipelineParamKind.string,
          defaultValue: 'Документ подписан электронной подписью',
        ),
        PipelineParamSpec(
          key: 'x',
          label: 'Координата X, pt',
          kind: PipelineParamKind.number,
          defaultValue: 48,
          min: 0,
        ),
        PipelineParamSpec(
          key: 'y',
          label: 'Координата Y, pt',
          kind: PipelineParamKind.number,
          defaultValue: 48,
          min: 0,
        ),
        PipelineParamSpec(
          key: 'width',
          label: 'Ширина штампа, pt (8–2000)',
          kind: PipelineParamKind.number,
          defaultValue: 280,
          min: 8,
          max: 2000,
        ),
        PipelineParamSpec(
          key: 'height',
          label: 'Высота штампа, pt (8–2000)',
          kind: PipelineParamKind.number,
          defaultValue: 112,
          min: 8,
          max: 2000,
        ),
        PipelineParamSpec(
          key: 'page',
          label: 'Номер страницы',
          kind: PipelineParamKind.integer,
          min: 1,
          max: 100000,
          description: 'Пусто — штамп на всех страницах.',
        ),
        PipelineParamSpec(
          key: 'threshold',
          label: 'Порог удаления фона (0–255)',
          kind: PipelineParamKind.integer,
          defaultValue: 235,
          min: 0,
          max: 255,
        ),
        PipelineParamSpec(
          key: 'padding',
          label: 'Отступ обрезки фона, px',
          kind: PipelineParamKind.integer,
          defaultValue: 2,
          min: 0,
          max: 64,
        ),
        _pdfSourcePasswordParam,
      ],
    ),
    PipelineOperationSpec(
      id: 'pdf.fillForm',
      nodeType: PipelineNodeTypes.transform,
      title: 'Заполнить форму PDF (AcroForm)',
      description:
          'Заполняет поля AcroForm из JSON-объекта values и/или сохранённой '
          'карточки реквизитов; результат — *_filled.pdf.',
      jobKind: 'pdf.fillForm',
      validator: _validatePdfFillForm,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'values',
          label: 'Значения полей (JSON)',
          kind: PipelineParamKind.multiline,
          description:
              'JSON-объект вида {"Имя поля": "Значение"}; можно оставить '
              'пустым, если указана карточка.',
        ),
        PipelineParamSpec(
          key: 'cardId',
          label: 'Карточка реквизитов',
          kind: PipelineParamKind.string,
          description: 'ID сохранённой карточки безопасных реквизитов.',
        ),
        PipelineParamSpec(
          key: 'flatten',
          label: 'Объединить поля с содержимым (flatten)',
          kind: PipelineParamKind.boolean,
          defaultValue: true,
        ),
        _pdfSourcePasswordParam,
      ],
    ),
    PipelineOperationSpec(
      id: 'pdf.diff',
      nodeType: PipelineNodeTypes.transform,
      title: 'Сравнить два PDF',
      description:
          'Сравнивает текст (отчёт *_diff_report.txt) и/или страницы визуально '
          '(PNG различий по страницам). Если sources не заданы, берутся '
          'входящие файлы узла.',
      jobKind: 'pdf.diff',
      multiOutput: true,
      validator: _validatePdfDiff,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'sources',
          label: 'Два PDF-файла',
          kind: PipelineParamKind.multiline,
          description:
              'Ровно два пути (по одному в строке) или пусто — используются '
              'входящие файлы узла.',
        ),
        PipelineParamSpec(
          key: 'mode',
          label: 'Режим сравнения',
          kind: PipelineParamKind.enumeration,
          defaultValue: 'both',
          options: <PipelineParamOption>[
            PipelineParamOption('text', 'Только текст'),
            PipelineParamOption('visual', 'Только визуально'),
            PipelineParamOption('both', 'Текст и визуально'),
          ],
        ),
        PipelineParamSpec(
          key: 'textMode',
          label: 'Единица сравнения текста',
          kind: PipelineParamKind.enumeration,
          defaultValue: 'words',
          options: <PipelineParamOption>[
            PipelineParamOption('words', 'По словам'),
            PipelineParamOption('chars', 'По символам'),
          ],
        ),
        PipelineParamSpec(
          key: 'dpi',
          label: 'DPI визуального сравнения (24–300)',
          kind: PipelineParamKind.integer,
          defaultValue: 96,
          min: 24,
          max: 300,
        ),
        PipelineParamSpec(
          key: 'passwordA',
          label: 'Пароль первого PDF',
          kind: PipelineParamKind.string,
          secret: true,
        ),
        PipelineParamSpec(
          key: 'passwordB',
          label: 'Пароль второго PDF',
          kind: PipelineParamKind.string,
          secret: true,
        ),
        _pdfSourcePasswordParam,
      ],
    ),
    PipelineOperationSpec(
      id: 'pdf.print',
      nodeType: PipelineNodeTypes.transform,
      title: 'Печатная раскладка PDF',
      description:
          'Готовит файл для печати: N-up (несколько страниц на лист), '
          'буклет (2 стр./сторона) или разрезка разворотов.',
      jobKind: 'pdf.print',
      validator: _validatePdfPrint,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'layout',
          label: 'Раскладка',
          kind: PipelineParamKind.enumeration,
          defaultValue: 'nUp',
          options: <PipelineParamOption>[
            PipelineParamOption('nUp', 'N-up (несколько страниц на лист)'),
            PipelineParamOption('booklet', 'Буклет (2 стр./сторона)'),
            PipelineParamOption('spread', 'Разрезка разворотов'),
          ],
        ),
        PipelineParamSpec(
          key: 'dpi',
          label: 'DPI рендера (72–600)',
          kind: PipelineParamKind.integer,
          defaultValue: 200,
          min: 72,
          max: 600,
        ),
        PipelineParamSpec(
          key: 'perSheet',
          label: 'Страниц на листе (N-up)',
          kind: PipelineParamKind.integer,
          defaultValue: 4,
          min: 2,
          max: 16,
          description: 'Поддерживается 2, 4, 6, 9 или 16.',
        ),
        PipelineParamSpec(
          key: 'landscape',
          label: 'Альбомная ориентация',
          kind: PipelineParamKind.boolean,
          defaultValue: false,
        ),
        PipelineParamSpec(
          key: 'gap',
          label: 'Промежуток между ячейками, px',
          kind: PipelineParamKind.integer,
          defaultValue: 8,
          min: 0,
          max: 200,
        ),
        PipelineParamSpec(
          key: 'margin',
          label: 'Поля листа, px',
          kind: PipelineParamKind.integer,
          defaultValue: 14,
          min: 0,
          max: 200,
        ),
        PipelineParamSpec(
          key: 'borders',
          label: 'Рамки ячеек',
          kind: PipelineParamKind.boolean,
          defaultValue: true,
        ),
        _pdfSourcePasswordParam,
      ],
    ),
    PipelineOperationSpec(
      id: 'pdf.qrSplit',
      nodeType: PipelineNodeTypes.transform,
      title: 'PDF: разбить по QR-листам',
      description:
          'Находит страницы с QR-кодами и делит документ на пачки; тексты '
          'QR-кодов используются в именах файлов.',
      jobKind: 'pdf.qrSplit',
      multiOutput: true,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'dpi',
          label: 'DPI распознавания QR (72–300)',
          kind: PipelineParamKind.integer,
          defaultValue: 120,
          min: 72,
          max: 300,
        ),
        _pdfSourcePasswordParam,
      ],
    ),
    PipelineOperationSpec(
      id: 'pdf.qrSheets',
      nodeType: PipelineNodeTypes.transform,
      title: 'Сгенерировать QR-листы-разделители',
      description:
          'Создаёт PDF с QR-листами-разделителями для печати (по одному на '
          'метку).',
      jobKind: 'pdf.qrSheets',
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'payloads',
          label: 'Метки QR-листов',
          kind: PipelineParamKind.multiline,
          required: true,
          description: 'По одной метке в строке.',
        ),
        PipelineParamSpec(
          key: 'title',
          label: 'Заголовок листа',
          kind: PipelineParamKind.string,
          defaultValue: 'QR-разделитель',
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'pdf.repair',
      nodeType: PipelineNodeTypes.transform,
      title: 'Восстановить PDF',
      description:
          'Пересобирает структуру/XRef повреждённого PDF; результат — '
          '*_repaired.pdf.',
      jobKind: 'pdf.repair',
    ),
    PipelineOperationSpec(
      id: 'pdf.extract',
      nodeType: PipelineNodeTypes.transform,
      title: 'Извлечь содержимое PDF',
      description:
          'Извлекает текстовый слой (TXT/MD), таблицы (CSV), внедрённые '
          'изображения и вложения в каталог результатов задания.',
      jobKind: 'pdf.extract',
      multiOutput: true,
      validator: _validatePdfExtract,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'parts',
          label: 'Части извлечения',
          kind: PipelineParamKind.multiline,
          description:
              'Через запятую или с новой строки: text, tables, images, '
              'attachments; пусто — все части.',
        ),
        _pdfSourcePasswordParam,
      ],
    ),

    PipelineOperationSpec(
      id: 'pdf.sign',
      nodeType: PipelineNodeTypes.transform,
      title: 'Подписать PDF (PAdES)',
      description:
          'Электронная подпись detached CMS (SHA-256, RSA) инкрементальным '
          'обновлением; опционально метка времени RFC 3161. Результат — '
          '<base>_signed.pdf.',
      jobKind: 'pdf.sign',
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'certPath',
          label: 'Сертификат (PEM/DER/P12)',
          kind: PipelineParamKind.string,
          required: true,
        ),
        PipelineParamSpec(
          key: 'certPassword',
          label: 'Пароль сертификата',
          kind: PipelineParamKind.string,
          secret: true,
        ),
        PipelineParamSpec(
          key: 'keyPath',
          label: 'Ключ (PEM, если отдельно)',
          kind: PipelineParamKind.string,
        ),
        PipelineParamSpec(
          key: 'keyPassword',
          label: 'Пароль ключа',
          kind: PipelineParamKind.string,
          secret: true,
        ),
        PipelineParamSpec(
          key: 'fieldName',
          label: 'Имя поля подписи',
          kind: PipelineParamKind.string,
          description: 'Пусто — авто (Signature1, Signature2…).',
        ),
        PipelineParamSpec(
          key: 'reason',
          label: 'Причина подписания',
          kind: PipelineParamKind.string,
        ),
        PipelineParamSpec(
          key: 'location',
          label: 'Место подписания',
          kind: PipelineParamKind.string,
        ),
        PipelineParamSpec(
          key: 'contactInfo',
          label: 'Контактная информация',
          kind: PipelineParamKind.string,
        ),
        PipelineParamSpec(
          key: 'timestampUrl',
          label: 'URL службы меток времени (RFC 3161)',
          kind: PipelineParamKind.string,
          description:
              'Пусто — без сети; запрос выполняется только при явном URL.',
        ),
        _pdfSourcePasswordParam,
      ],
    ),
    PipelineOperationSpec(
      id: 'pdf.accessibility',
      nodeType: PipelineNodeTypes.transform,
      title: 'Отчёт доступности PDF',
      description:
          'Структурная оценка доступности (теги, язык, Alt, закладки, '
          'текстовый слой); <base>_accessibility.json. Не сертификация.',
      jobKind: 'pdf.accessibility',
      params: <PipelineParamSpec>[_pdfSourcePasswordParam],
    ),
    PipelineOperationSpec(
      id: 'pdf.removeBlank',
      nodeType: PipelineNodeTypes.transform,
      title: 'Удалить пустые страницы PDF',
      description: 'Удаляет страницы без текста и «чернил»; результат <base>_noblank.pdf.',
      jobKind: 'pdf.removeBlank',
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'threshold',
          label: 'Порог «чернильных» пикселей',
          kind: PipelineParamKind.integer,
          min: 0,
          max: 1000000,
          description: 'Пусто — адаптивный порог по площади страницы.',
        ),
        _pdfSourcePasswordParam,
      ],
    ),
    PipelineOperationSpec(
      id: 'pdf.autoRotate',
      nodeType: PipelineNodeTypes.transform,
      title: 'Автоповорот страниц PDF',
      description:
          'Эвристически поворачивает страницы 90°/270° по вертикальным '
          'текстовым строкам; результат <base>_autorotated.pdf.',
      jobKind: 'pdf.autoRotate',
      params: <PipelineParamSpec>[_pdfSourcePasswordParam],
    ),

    /* ------------------------------------------------------------ archive */
    PipelineOperationSpec(
      id: 'archive.create',
      nodeType: PipelineNodeTypes.transform,
      title: 'Создать архив',
      description:
          'Упаковывает текущий файл в архив (ZIP/7Z/TAR/GZ/BZ2/XZ), '
          'опционально с паролем, шифрованием заголовков и томами; при '
          'batchPerInput создаёт отдельный архив для каждого элемента inputs.',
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
        PipelineParamSpec(
          key: 'batchPerInput',
          label: 'Каждый элемент в отдельный архив',
          kind: PipelineParamKind.boolean,
          defaultValue: false,
          description:
              'Создаёт отдельный архив для каждого элемента inputs; имя — '
              'по базовому имени файла или папки.',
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
      id: 'media.trim',
      nodeType: PipelineNodeTypes.transform,
      title: 'Обрезать медиа',
      description:
          'Вырезает фрагмент видео или аудио от startSeconds до endSeconds '
          'или длительностью durationSeconds; результат — *_trim.<ext>.',
      jobKind: 'media.trim',
      validator: _validateMediaTrim,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'startSeconds',
          label: 'Начало фрагмента, с',
          kind: PipelineParamKind.number,
          required: true,
          min: 0,
        ),
        PipelineParamSpec(
          key: 'endSeconds',
          label: 'Конец фрагмента, с',
          kind: PipelineParamKind.number,
          min: 0,
          description: 'Должен быть позже начала; пусто — до конца файла.',
        ),
        PipelineParamSpec(
          key: 'durationSeconds',
          label: 'Длительность фрагмента (альтернатива endSeconds), с',
          kind: PipelineParamKind.number,
          min: 0.001,
          description: 'Длительность фрагмента (альтернатива endSeconds)',
        ),
        PipelineParamSpec(
          key: 'streamCopy',
          label: 'Копировать потоки без пережатия',
          kind: PipelineParamKind.boolean,
          defaultValue: true,
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'media.frames',
      nodeType: PipelineNodeTypes.transform,
      title: 'Извлечь кадры видео',
      description:
          'Извлекает заданное число кадров из видео равномерно по '
          'длительности в JPG или PNG.',
      jobKind: 'media.frames',
      multiOutput: true,
      validator: _validateMediaFrames,
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'count',
          label: 'Количество кадров (1–100)',
          kind: PipelineParamKind.integer,
          defaultValue: 4,
          min: 1,
          max: 100,
        ),
        PipelineParamSpec(
          key: 'format',
          label: 'Формат кадров',
          kind: PipelineParamKind.enumeration,
          defaultValue: 'jpg',
          options: _stillImageFormatOptions,
        ),
        PipelineParamSpec(
          key: 'width',
          label: 'Ширина кадра, px',
          kind: PipelineParamKind.integer,
          min: 1,
          max: 16384,
        ),
        PipelineParamSpec(
          key: 'startSeconds',
          label: 'Начало диапазона, с',
          kind: PipelineParamKind.number,
          min: 0,
        ),
        PipelineParamSpec(
          key: 'endSeconds',
          label: 'Конец диапазона, с',
          kind: PipelineParamKind.number,
          min: 0,
        ),
      ],
    ),
    PipelineOperationSpec(
      id: 'media.cover',
      nodeType: PipelineNodeTypes.transform,
      title: 'Извлечь обложку медиа',
      description:
          'Извлекает встроенную обложку аудио (attached_pic) или первый кадр '
          'видео в JPG или PNG.',
      jobKind: 'media.cover',
      params: <PipelineParamSpec>[
        PipelineParamSpec(
          key: 'format',
          label: 'Формат обложки',
          kind: PipelineParamKind.enumeration,
          defaultValue: 'jpg',
          options: _stillImageFormatOptions,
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
        PipelineParamSpec(
          key: 'md',
          label: 'Сохранить Markdown',
          kind: PipelineParamKind.boolean,
          defaultValue: false,
        ),
        PipelineParamSpec(
          key: 'modelPath',
          label: 'Модель Whisper',
          kind: PipelineParamKind.string,
          description:
              'Имя файла модели или путь к .bin; пусто — модель по умолчанию.',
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

const PipelineParamSpec _ocrDocxParam = PipelineParamSpec(
  key: 'docx',
  label: 'Экспортировать в DOCX',
  kind: PipelineParamKind.boolean,
  defaultValue: false,
  description: 'Дополнительно сохранить распознанный текст в *_ocr.docx.',
);

const PipelineParamSpec _ocrForceParam = PipelineParamSpec(
  key: 'forceOcr',
  label: 'Распознавать все страницы',
  kind: PipelineParamKind.boolean,
  defaultValue: false,
  description:
      'Игнорировать текстовый слой PDF и выполнять OCR на всех страницах.',
);

const PipelineParamSpec _ocrSkipTextPagesParam = PipelineParamSpec(
  key: 'skipPagesWithText',
  label: 'Пропускать страницы с текстом',
  kind: PipelineParamKind.boolean,
  defaultValue: true,
  description: 'Страницы с настоящим текстовым слоем не отправляются в OCR.',
);

const PipelineParamSpec _ocrJsonlParam = PipelineParamSpec(
  key: 'jsonl',
  label: 'Экспортировать JSONL',
  kind: PipelineParamKind.boolean,
  defaultValue: false,
  description: 'Дополнительно сохранить блоки OCR в *_ocr.jsonl.',
);

const PipelineParamSpec _ocrTxtPerFileParam = PipelineParamSpec(
  key: 'txtPerFile',
  label: 'TXT по страницам',
  kind: PipelineParamKind.boolean,
  defaultValue: false,
  description: 'Сохранить отдельный TXT для каждой страницы или изображения.',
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

const List<PipelineParamOption> _stillImageFormatOptions =
    <PipelineParamOption>[
      PipelineParamOption('jpg', 'JPEG'),
      PipelineParamOption('png', 'PNG'),
    ];

const PipelineParamSpec _pdfAlignCenterParam = PipelineParamSpec(
  key: 'align',
  label: 'Выравнивание',
  kind: PipelineParamKind.enumeration,
  defaultValue: 'center',
  options: <PipelineParamOption>[
    PipelineParamOption('left', 'Слева'),
    PipelineParamOption('center', 'По центру'),
    PipelineParamOption('right', 'Справа'),
  ],
);

const PipelineParamSpec _pdfAlignRightParam = PipelineParamSpec(
  key: 'align',
  label: 'Выравнивание',
  kind: PipelineParamKind.enumeration,
  defaultValue: 'right',
  options: <PipelineParamOption>[
    PipelineParamOption('left', 'Слева'),
    PipelineParamOption('center', 'По центру'),
    PipelineParamOption('right', 'Справа'),
  ],
);

const PipelineParamSpec _pdfWatermarkColorParam = PipelineParamSpec(
  key: 'colorArgb',
  label: 'Цвет (ARGB, число)',
  kind: PipelineParamKind.integer,
  defaultValue: 0xFF1565C0,
  min: 0,
  max: 0xFFFFFFFF,
  description: 'Десятичное ARGB-число в диапазоне 0…4294967295.',
);

const PipelineParamSpec _pdfPageNumbersColorParam = PipelineParamSpec(
  key: 'colorArgb',
  label: 'Цвет (ARGB, число)',
  kind: PipelineParamKind.integer,
  defaultValue: 0xFF424242,
  min: 0,
  max: 0xFFFFFFFF,
  description: 'Десятичное ARGB-число в диапазоне 0…4294967295.',
);

const PipelineParamSpec _pdfBatesColorParam = PipelineParamSpec(
  key: 'colorArgb',
  label: 'Цвет (ARGB, число)',
  kind: PipelineParamKind.integer,
  defaultValue: 0xFF212121,
  min: 0,
  max: 0xFFFFFFFF,
  description: 'Десятичное ARGB-число в диапазоне 0…4294967295.',
);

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

List<String> _parseTextLines(Object? raw) {
  if (raw == null) return const <String>[];
  if (raw is List) {
    return raw
        .map((item) => item == null ? '' : '$item'.trim())
        .where((item) => item.isNotEmpty)
        .toList(growable: false);
  }
  return '$raw'
      .split(RegExp(r'\r?\n'))
      .map((item) => item.trim())
      .where((item) => item.isNotEmpty)
      .toList(growable: false);
}

bool _hasNonEmptyText(Object? raw) {
  if (raw == null) return false;
  if (raw is List) {
    return raw.any((item) => item != null && '$item'.trim().isNotEmpty);
  }
  return '$raw'.trim().isNotEmpty;
}

String? _validatePdfMerge(Map<String, Object?> params) {
  final sources = _parseTextLines(params['sources']);
  if (sources.isEmpty) return null;
  if (sources.length < 2) {
    return 'Укажите не менее двух исходных файлов (sources) — по одному пути '
        'в строке, или оставьте поле пустым для использования входящих файлов.';
  }
  return null;
}

String? _validatePdfSplit(Map<String, Object?> params) {
  final mode = (_stringOf(params['mode']) ?? 'ranges').toLowerCase();
  switch (mode) {
    case 'ranges':
      if (_stringOf(params['ranges']) == null) {
        return 'Укажите диапазоны страниц (ranges), например: 1-3,5.';
      }
      return null;
    case 'steps':
      final step = _intOf(params['step']);
      if (step == null || step < 1) {
        return 'Укажите шаг разбиения (step) — целое число не меньше 1.';
      }
      return null;
    case 'maxsize':
      final maxBytes = _intOf(params['maxBytes']);
      if (maxBytes == null || maxBytes < 1000) {
        return 'Укажите максимальный размер части (maxBytes) не меньше 1000 байт.';
      }
      return null;
    case 'bookmarks':
    case 'blank':
      return null;
    default:
      return 'Неизвестный режим разбиения «$mode» '
          '(допустимо: ranges, steps, bookmarks, blank, maxsize).';
  }
}

String? _validatePdfPagePlan(Map<String, Object?> params) {
  final raw = params['plan'];
  if (raw is List) {
    return raw.isEmpty ? 'План страниц PDF пуст.' : null;
  }
  final text = _stringOf(raw);
  if (text == null) {
    return 'Укажите план страниц PDF (plan) в виде JSON-массива.';
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(text);
  } on FormatException catch (error) {
    return 'Некорректный JSON плана страниц: ${error.message}';
  }
  if (decoded is! List || decoded.isEmpty) {
    return 'План страниц PDF должен быть непустым JSON-массивом.';
  }
  return null;
}

String? _validatePdfWatermark(Map<String, Object?> params) {
  final opacity = _doubleOf(params['opacity']) ?? 0.18;
  if (opacity <= 0 || opacity > 1) {
    return 'Прозрачность водяного знака должна быть в диапазоне 0.01…1.';
  }
  final fontSize = _doubleOf(params['fontSize']) ?? 42;
  if (fontSize < 6 || fontSize > 400) {
    return 'Размер шрифта водяного знака: 6…400 pt.';
  }
  final angle = _doubleOf(params['angle']) ?? -35;
  if (angle < -180 || angle > 180) {
    return 'Угол наклона водяного знака: −180…180°.';
  }
  return null;
}

String? _validatePdfSignatureStamp(Map<String, Object?> params) {
  final image = _stringOf(params['imagePath']);
  if (image == null && !_hasNonEmptyText(params['lines'])) {
    return 'Укажите изображение штампа (imagePath) или реквизиты (lines).';
  }
  return null;
}

String? _validatePdfFillForm(Map<String, Object?> params) {
  final cardId = _stringOf(params['cardId']);
  final rawValues = params['values'];
  var hasValues = false;
  if (rawValues != null) {
    if (rawValues is Map) {
      hasValues = rawValues.keys.any((key) => '$key'.trim().isNotEmpty);
      if (!hasValues) {
        return 'Поля формы (values) должны содержать хотя бы одно имя поля.';
      }
    } else {
      final text = _stringOf(rawValues);
      if (text != null) {
        final Object? decoded;
        try {
          decoded = jsonDecode(text);
        } on FormatException catch (error) {
          return 'Некорректный JSON полей формы (values): ${error.message}';
        }
        if (decoded is! Map ||
            decoded.keys.every((key) => '$key'.trim().isEmpty)) {
          return 'Поля формы (values) должны быть JSON-объектом вида '
              '{"Имя поля": "Значение"}.';
        }
        hasValues = true;
      }
    }
  }
  if (!hasValues && cardId == null) {
    return 'Укажите значения полей формы (values) или карточку реквизитов '
        '(cardId).';
  }
  return null;
}

String? _validatePdfDiff(Map<String, Object?> params) {
  final sources = _parseTextLines(params['sources']);
  if (sources.isEmpty) return null;
  if (sources.length != 2) {
    return 'Для сравнения укажите ровно два PDF-файла (sources) или оставьте '
        'поле пустым для использования входящих файлов.';
  }
  return null;
}

String? _validateExplicitInputsMinTwo(
  Map<String, Object?> params,
  String what,
) {
  final raw = params['inputs'];
  if (raw == null) return null;
  final items = _parseTextLines(raw);
  if (items.isEmpty) return null;
  if (items.length < 2) {
    return 'Укажите не менее двух $what (inputs) или оставьте поле пустым — '
        'файлы будут взяты из входящих.';
  }
  return null;
}

String? _validateImageStitch(Map<String, Object?> params) =>
    _validateExplicitInputsMinTwo(params, 'изображений');

String? _validateImageContactSheet(Map<String, Object?> params) =>
    _validateExplicitInputsMinTwo(params, 'изображений');

String? _validateSpreadsheetMerge(Map<String, Object?> params) =>
    _validateExplicitInputsMinTwo(params, 'файлов таблиц');

String? _validateSpreadsheetDiff(Map<String, Object?> params) {
  final left = _stringOf(params['left']);
  final right = _stringOf(params['right']);
  if (left != null && right != null && left == right) {
    return 'Левый и правый файлы сравнения не должны совпадать.';
  }
  return null;
}

String? _validatePdfPrint(Map<String, Object?> params) {
  final layout = (_stringOf(params['layout']) ?? 'nup').toLowerCase();
  if (layout == 'nup') {
    final perSheet = _intOf(params['perSheet']) ?? 4;
    if (!const <int>{2, 4, 6, 9, 16}.contains(perSheet)) {
      return 'Для N-up поддерживается 2, 4, 6, 9 или 16 страниц на листе '
          '(perSheet).';
    }
  }
  return null;
}

const Set<String> _pdfExtractPartValues = <String>{
  'text',
  'tables',
  'images',
  'attachments',
};

String? _validatePdfExtract(Map<String, Object?> params) {
  final raw = params['parts'];
  if (raw == null) return null;
  final Iterable<String> tokens;
  if (raw is List) {
    tokens = raw
        .map((item) => item == null ? '' : '$item'.trim().toLowerCase())
        .where((item) => item.isNotEmpty);
  } else {
    tokens = '$raw'
        .split(RegExp(r'[/;,\s]+'))
        .map((item) => item.trim().toLowerCase())
        .where((item) => item.isNotEmpty);
  }
  final parts = tokens.toList(growable: false);
  if (parts.isEmpty) {
    return 'Укажите части извлечения PDF (parts) или оставьте поле пустым.';
  }
  for (final part in parts) {
    if (!_pdfExtractPartValues.contains(part)) {
      return 'Неизвестная часть извлечения «$part» '
          '(допустимо: text, tables, images, attachments).';
    }
  }
  return null;
}

String? _validateImageUpdateMetadata(Map<String, Object?> params) {
  final textChanged = const <String>[
    'description',
    'artist',
    'copyright',
    'software',
    'dateTime',
  ].any((key) => params.containsKey(key) && params[key] != null);
  final removeGps = _boolOf(params['removeGps']) ?? false;
  final latitudeSet = _isPresent(params['latitude']);
  final longitudeSet = _isPresent(params['longitude']);
  if (latitudeSet != longitudeSet) {
    return 'Широта и долгота должны быть заданы парой.';
  }
  if (latitudeSet) {
    final latitude = _doubleOf(params['latitude']);
    if (latitude == null || latitude < -90 || latitude > 90) {
      return 'Широта должна быть числом от −90 до 90.';
    }
  }
  if (longitudeSet) {
    final longitude = _doubleOf(params['longitude']);
    if (longitude == null || longitude < -180 || longitude > 180) {
      return 'Долгота должна быть числом от −180 до 180.';
    }
  }
  if (!textChanged && !latitudeSet && !longitudeSet && !removeGps) {
    return 'Не заданы изменения метаданных: укажите поле EXIF, координаты '
        'или removeGps.';
  }
  return null;
}

String? _validateMediaTrim(Map<String, Object?> params) {
  final rawStart = params['startSeconds'];
  if (!_isPresent(rawStart)) {
    return 'Укажите начало обрезки (startSeconds).';
  }
  final start = _doubleOf(rawStart);
  if (start == null) {
    return 'Начало обрезки должно быть числом.';
  }
  if (start < 0) {
    return 'Начало обрезки не может быть отрицательным.';
  }
  final rawEnd = params['endSeconds'];
  double? end;
  if (_isPresent(rawEnd)) {
    end = _doubleOf(rawEnd);
    if (end == null) return 'Конец обрезки должен быть числом.';
  }
  final rawDuration = params['durationSeconds'];
  double? duration;
  if (_isPresent(rawDuration)) {
    duration = _doubleOf(rawDuration);
    if (duration == null) return 'Длительность должна быть числом.';
    if (duration <= 0) return 'Длительность должна быть больше нуля.';
  }
  if (end != null && end <= start) {
    return 'Конец обрезки должен быть позже начала.';
  }
  if (end != null && duration != null && start + duration > end) {
    return 'Длительность выходит за конец фрагмента (endSeconds).';
  }
  return null;
}

String? _validateMediaFrames(Map<String, Object?> params) {
  final rawStart = params['startSeconds'];
  var start = 0.0;
  if (_isPresent(rawStart)) {
    final parsed = _doubleOf(rawStart);
    if (parsed == null) return 'Начало диапазона должно быть числом.';
    if (parsed < 0) return 'Начало диапазона не может быть отрицательным.';
    start = parsed;
  }
  final rawEnd = params['endSeconds'];
  if (_isPresent(rawEnd)) {
    final end = _doubleOf(rawEnd);
    if (end == null) return 'Конец диапазона должен быть числом.';
    if (end <= start) return 'Конец диапазона должен быть позже начала.';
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
