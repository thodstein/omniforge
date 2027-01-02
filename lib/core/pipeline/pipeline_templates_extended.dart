import '../../engines/task_pipeline.dart';
import 'pipeline_catalog.dart';
import 'pipeline_templates.dart';

/// Расширенная библиотека шаблонов пайплайнов (30 сценариев по мотивам
/// SnapOtter), адаптированных к реальным операциям [PipelineCatalog].
///
/// Если у шага донора нет прямого аналога в каталоге (удаление фона,
/// ИИ-реставрация, размытие лиц, генератор диаграмм), он заменён осмысленной
/// цепочкой доступных операций, а ограничение явно описано в описании
/// шаблона.
abstract final class PipelineTemplatesExtended {
  /// Все расширенные шаблоны (ровно 30, уникальные `id`).
  static final List<PipelineTemplate>
  all = List<PipelineTemplate>.unmodifiable(<PipelineTemplate>[
    _linear(
      id: 'web-optimize',
      name: 'Оптимизация для веба',
      description:
          'Уменьшает изображения до 1920 px по ширине без увеличения, '
          'переводит в WebP с качеством 80 и сохраняет результат.',
      inputExtensions: 'jpg,jpeg,png,webp,bmp,tif,tiff,gif',
      steps: <PipelineNode>[
        _transform('resize', 'image.resize', <String, Object?>{
          'width': 1920,
          'mode': 'fit',
          'allowEnlarge': false,
        }),
        _transform('convert', 'image.convert', <String, Object?>{
          'format': 'webp',
          'width': 1920,
          'quality': 80,
        }),
      ],
    ),
    _linear(
      id: 'email-friendly',
      name: 'Изображение для письма',
      description:
          'Готовит вложение для почты: ширина до 1024 px, JPEG и подбор '
          'качества до 500 КБ.',
      inputExtensions: 'jpg,jpeg,png,webp,bmp,tif,tiff,gif',
      steps: <PipelineNode>[
        _transform('resize', 'image.resize', <String, Object?>{
          'width': 1024,
          'mode': 'fit',
          'allowEnlarge': false,
        }),
        _transform('shrink', 'image.toSize', <String, Object?>{
          'maxBytes': 512000,
          'format': 'jpg',
          'minQuality': 35,
          'maxQuality': 80,
        }),
      ],
    ),
    _linear(
      id: 'privacy-scrub',
      name: 'Очистка метаданных фото',
      description:
          'Удаляет EXIF, IPTC, XMP и GPS-координаты, затем пересохраняет '
          'изображение в JPEG с качеством 85; лица и номера не скрываются — '
          'для документов используйте редакцию PDF.',
      inputExtensions: 'jpg,jpeg,png,webp,tif,tiff',
      steps: <PipelineNode>[
        _transform('strip', 'image.stripMetadata'),
        _transform('convert', 'image.convert', <String, Object?>{
          'format': 'jpg',
          'quality': 85,
          'strip': true,
        }),
      ],
    ),
    _linear(
      id: 'social-square',
      name: 'Квадрат для соцсетей 1080×1080',
      description:
          'Кадрирует изображение по центру в квадрат 1080×1080 с '
          'заполнением и сохраняет в JPEG с качеством 80.',
      inputExtensions: 'jpg,jpeg,png,webp,bmp,tif,tiff',
      steps: <PipelineNode>[
        _transform('resize', 'image.resize', <String, Object?>{
          'width': 1080,
          'height': 1080,
          'mode': 'fill',
          'allowEnlarge': false,
        }),
        _transform('convert', 'image.convert', <String, Object?>{
          'format': 'jpg',
          'quality': 80,
          'width': 1080,
          'height': 1080,
        }),
      ],
    ),
    _linear(
      id: 'watermark-batch',
      name: 'Пакетный водяной знак PDF',
      description:
          'Накладывает плиткой текстовый водяной знак на все страницы PDF и '
          'сжимает документ. Водяной знак на растровые изображения в каталоге '
          'пока не поддерживается — изображения можно сначала перевести в PDF.',
      inputExtensions: 'pdf',
      steps: <PipelineNode>[
        _transform('watermark', 'pdf.watermark', <String, Object?>{
          'text': 'ЧЕРНОВИК',
          'opacity': 0.18,
          'fontSize': 48,
          'angle': -35,
          'tile': true,
        }),
        _transform('compress', 'pdf.compress', <String, Object?>{
          'preset': 'office',
          'jpegQuality': 80,
          'linearize': true,
        }),
      ],
    ),
    _linear(
      id: 'shrink-pdf-email',
      name: 'Сжать PDF для почты',
      description:
          'Объединяет аннотации и поля формы, затем сжимает PDF в пресете '
          '«Электронная книга» с качеством JPEG 55 и линеаризацией для '
          'быстрой отправки.',
      inputExtensions: 'pdf',
      steps: <PipelineNode>[
        _transform('flatten', 'pdf.flatten', <String, Object?>{
          'annotations': true,
          'forms': true,
          'removeAnnotations': false,
        }),
        _transform('compress', 'pdf.compress', <String, Object?>{
          'preset': 'ebook',
          'jpegQuality': 55,
          'linearize': true,
        }),
      ],
    ),
    _linear(
      id: 'podcast-polish',
      name: 'Подкаст: громкость и MP3',
      description:
          'Нормализует громкость подкаста по EBU R128 (−16 LUFS, пик '
          '−1,5 dBTP) и сжимает аудио до 25 МБ в MP3; вырезание пауз и '
          'фейды выполняются вручную.',
      inputExtensions: 'wav,mp3,m4a,flac,ogg,opus,aac',
      steps: <PipelineNode>[
        _transform('normalize', 'media.normalize', <String, Object?>{
          'integratedLufs': -16,
          'truePeak': -1.5,
          'lra': 11,
          'bitrateKbps': 192,
          'copyVideo': false,
        }),
        _transform('compress', 'media.compress', <String, Object?>{
          'targetBytes': 26214400,
          'audioBitrateKbps': 128,
          'twoPass': true,
        }),
      ],
    ),
    _linear(
      id: 'cut-out-subject',
      name: 'Подготовка предмета к публикации',
      description:
          'Автоудаление фона в каталоге недоступно: шаблон удаляет метаданные, '
          'повышает контраст автокоррекцией и сохраняет WebP с качеством 90 '
          'для публикации предмета.',
      inputExtensions: 'jpg,jpeg,png,webp,bmp,tif,tiff',
      steps: <PipelineNode>[
        _transform('strip', 'image.stripMetadata'),
        _transform('adjust', 'image.adjust', <String, Object?>{
          'preset': 'auto',
          'contrast': 12,
          'brightness': 4,
          'format': 'webp',
          'quality': 90,
        }),
      ],
    ),
    _linear(
      id: 'restore-old-photo',
      name: 'Реставрация старого фото',
      description:
          'Выравнивает наклон скана, применяет автоконтраст с лёгкой '
          'коррекцией яркости и насыщенности, сохраняет JPEG качества 92; '
          'ИИ-реставрация и увеличение недоступны — используйте ручные фильтры.',
      inputExtensions: 'jpg,jpeg,png,tif,tiff,bmp,webp',
      steps: <PipelineNode>[
        _transform('deskew', 'image.deskew', <String, Object?>{
          'threshold': 40,
        }),
        _transform('adjust', 'image.adjust', <String, Object?>{
          'preset': 'auto',
          'contrast': 15,
          'brightness': 5,
          'saturation': 0.95,
          'format': 'jpg',
          'quality': 92,
        }),
      ],
    ),
    _linear(
      id: 'anonymize-photo',
      name: 'Анонимизация фото',
      description:
          'Пикселизирует изображение целиком (автовыделение и размытие лиц '
          'недоступно), удаляет EXIF/GPS и сохраняет JPEG качества 85; для '
          'PDF с персональными данными используйте редакцию PDF.',
      inputExtensions: 'jpg,jpeg,png,webp,bmp,tif,tiff',
      steps: <PipelineNode>[
        _transform('pixelate', 'image.adjust', <String, Object?>{
          'preset': 'pixelate',
          'format': 'jpg',
          'quality': 85,
        }),
        _transform('strip', 'image.stripMetadata'),
      ],
    ),
    _linear(
      id: 'product-photo-white',
      name: 'Товарное фото 1600×1600',
      description:
          'Удаление фона недоступно: шаблон выравнивает яркость и контраст, '
          'вписывает фото в квадрат 1600×1600 с полями и сохраняет WebP '
          'качества 85 (исходник лучше готовить на белом фоне).',
      inputExtensions: 'jpg,jpeg,png,webp,bmp,tif,tiff',
      steps: <PipelineNode>[
        _transform('adjust', 'image.adjust', <String, Object?>{
          'preset': 'auto',
          'brightness': 6,
        }),
        _transform('resize', 'image.resize', <String, Object?>{
          'width': 1600,
          'height': 1600,
          'mode': 'pad',
          'allowEnlarge': false,
          'format': 'webp',
          'quality': 85,
        }),
      ],
    ),
    _linear(
      id: 'profile-avatar',
      name: 'Аватар профиля 512×512',
      description:
          'Кадрирует изображение в квадрат 512×512 с заполнением и переводит '
          'в WebP с качеством 88; скругление углов и прозрачность выполняются '
          'на клиенте.',
      inputExtensions: 'jpg,jpeg,png,webp,bmp,tif,tiff',
      steps: <PipelineNode>[
        _transform('resize', 'image.resize', <String, Object?>{
          'width': 512,
          'height': 512,
          'mode': 'fill',
          'allowEnlarge': false,
        }),
        _transform('convert', 'image.convert', <String, Object?>{
          'format': 'webp',
          'quality': 88,
        }),
      ],
    ),
    _linear(
      id: 'scan-cleanup',
      name: 'Очистка скана документа',
      description:
          'Выравнивает наклон, бинаризует скан, ограничивает ширину 2000 px и '
          'сжимает JPEG до 2 МБ; автообрезка полей не выполняется — '
          'кадрируйте вручную.',
      inputExtensions: 'jpg,jpeg,png,tif,tiff,bmp,webp',
      steps: <PipelineNode>[
        _transform('preprocess', 'image.preprocess', <String, Object?>{
          'deskew': true,
          'binarize': true,
          'threshold': 40,
        }),
        _transform('resize', 'image.resize', <String, Object?>{
          'width': 2000,
          'mode': 'fit',
          'allowEnlarge': false,
        }),
        _transform('compress', 'image.toSize', <String, Object?>{
          'maxBytes': 2097152,
          'format': 'jpg',
          'minQuality': 40,
          'maxQuality': 85,
        }),
      ],
    ),
    _linear(
      id: 'gif-web-share',
      name: 'GIF и анимация для веба',
      description:
          'Переводит GIF или изображение в WebP с ограничением ширины 480 px '
          'и удалением метаданных, затем подбирает качество до 1,5 МБ; '
          'анимированный WebP зависит от движка платформы.',
      inputExtensions: 'gif,png,jpg,jpeg,webp',
      steps: <PipelineNode>[
        _transform('convert', 'convert.file', <String, Object?>{
          'targetFormat': 'webp',
          'quality': 80,
          'maxWidth': 480,
          'stripMetadata': true,
          'autoOrient': true,
        }),
        _transform('shrink', 'image.toSize', <String, Object?>{
          'maxBytes': 1572864,
          'format': 'webp',
          'minQuality': 30,
          'maxQuality': 85,
        }),
      ],
    ),
    _linear(
      id: 'web-ready-video',
      name: 'Видео для веба (H.264 MP4)',
      description:
          'Перекодирует видео в H.264/MP4 (CRF 23, пресет medium, AAC '
          '128 кбит/с, Fast Start), ограничивает 1920×1080 и сжимает '
          'двухпроходно до 50 МБ.',
      inputExtensions: 'mp4,mkv,mov,webm,avi,m4v,flv,wmv,ts,mts,mpg,mpeg,3gp',
      steps: <PipelineNode>[
        _transform('convert', 'convert.file', <String, Object?>{
          'targetFormat': 'mp4',
          'videoCodec': 'h264',
          'audioCodec': 'aac',
          'crf': 23,
          'preset': 'medium',
          'width': 1920,
          'height': 1080,
          'audioBitrateKbps': 128,
          'copyVideo': false,
          'copyAudio': false,
          'fastStart': true,
        }),
        _transform('compress', 'media.compress', <String, Object?>{
          'targetBytes': 52428800,
          'audioBitrateKbps': 128,
          'twoPass': true,
        }),
      ],
    ),
    _linear(
      id: 'vertical-social-video',
      name: 'Вертикальное видео 1080×1920',
      description:
          'Масштабирует видео под вертикальный формат 1080×1920, перекодирует '
          'в H.264 с CRF 22 и сжимает до 40 МБ; размытые поля и водяной знак '
          'не добавляются — подготовьте кадр в монтаже.',
      inputExtensions: 'mp4,mkv,mov,webm,avi,m4v,flv,wmv,ts,mts,mpg,mpeg,3gp',
      steps: <PipelineNode>[
        _transform('convert', 'convert.file', <String, Object?>{
          'targetFormat': 'mp4',
          'videoCodec': 'h264',
          'audioCodec': 'aac',
          'crf': 22,
          'preset': 'medium',
          'width': 1080,
          'height': 1920,
          'audioBitrateKbps': 128,
          'copyVideo': false,
          'copyAudio': false,
          'fastStart': true,
        }),
        _transform('compress', 'media.compress', <String, Object?>{
          'targetBytes': 41943040,
          'audioBitrateKbps': 128,
          'twoPass': true,
        }),
      ],
    ),
    _linear(
      id: 'short-gif-clip',
      name: 'Короткий клип: раскадровка',
      description:
          'Вырезает фрагмент видео (2–8 с) и извлекает 12 кадров PNG шириной '
          '480 px; сборка GIF-анимации в каталоге недоступна — кадры можно '
          'собрать вручную.',
      inputExtensions: 'mp4,mkv,mov,webm,avi,m4v,flv,wmv,ts,mts,mpg,mpeg,3gp',
      steps: <PipelineNode>[
        _transform('trim', 'media.trim', <String, Object?>{
          'startSeconds': 2,
          'endSeconds': 8,
          'streamCopy': false,
        }),
        _transform('frames', 'media.frames', <String, Object?>{
          'count': 12,
          'format': 'png',
          'width': 480,
          'startSeconds': 0,
          'endSeconds': 6,
        }),
      ],
    ),
    _linear(
      id: 'video-to-clean-mp3',
      name: 'Видео в чистый MP3',
      description:
          'Извлекает аудиодорожку в MP3 192 кбит/с и нормализует громкость '
          'EBU R128 (−16 LUFS) с битрейтом 128 кбит/с; шумоподавление и '
          'вырезание пауз недоступны.',
      inputExtensions: 'mp4,mkv,mov,webm,avi,m4v,flv,wmv,ts,mts,mpg,mpeg,3gp',
      steps: <PipelineNode>[
        _transform('extract', 'media.extractAudio', <String, Object?>{
          'targetFormat': 'mp3',
          'bitrateKbps': 192,
        }),
        _transform('normalize', 'media.normalize', <String, Object?>{
          'integratedLufs': -16,
          'truePeak': -1.5,
          'lra': 11,
          'bitrateKbps': 128,
          'copyVideo': false,
        }),
      ],
    ),
    _linear(
      id: 'muted-webm-loop',
      name: 'WebM-цикл 720p (VP9)',
      description:
          'Обрезает короткий фрагмент (8 с) и перекодирует в WebM/VP9 '
          '1280×720 с CRF 36 для фонового цикла; удаление звуковой дорожки в '
          'каталоге пока не задаётся — приглушите звук в монтаже.',
      inputExtensions: 'mp4,mkv,mov,webm,avi,m4v,flv,wmv,ts,mts,mpg,mpeg,3gp',
      steps: <PipelineNode>[
        _transform('trim', 'media.trim', <String, Object?>{
          'startSeconds': 0,
          'durationSeconds': 8,
          'streamCopy': false,
        }),
        _transform('convert', 'convert.file', <String, Object?>{
          'targetFormat': 'webm',
          'videoCodec': 'vp9',
          'audioCodec': 'opus',
          'crf': 36,
          'width': 1280,
          'height': 720,
          'audioBitrateKbps': 64,
          'copyVideo': false,
          'copyAudio': false,
        }),
      ],
    ),
    _linear(
      id: 'voice-memo-cleanup',
      name: 'Чистый голосовой мемо (MP3)',
      description:
          'Нормализует громкость голосовой записи по EBU R128 и экспортирует '
          'в MP3 128 кбит/с; шумоподавление и вырезание пауз выполняются вручную.',
      inputExtensions: 'wav,mp3,m4a,flac,ogg,opus,aac,wma,amr',
      steps: <PipelineNode>[
        _transform('normalize', 'media.normalize', <String, Object?>{
          'integratedLufs': -16,
          'truePeak': -1.5,
          'lra': 11,
          'bitrateKbps': 192,
          'copyVideo': false,
        }),
        _transform('extract', 'media.extractAudio', <String, Object?>{
          'targetFormat': 'mp3',
          'bitrateKbps': 128,
        }),
      ],
    ),
    _linear(
      id: 'transcription-prep',
      name: 'Подготовка к транскрибации',
      description:
          'Нормализует громкость, переводит аудио в WAV и расшифровывает '
          'офлайн в TXT, SRT и Markdown через Whisper — текст и субтитры '
          'сохраняются рядом с результатом.',
      inputExtensions: 'mp3,wav,m4a,flac,ogg,opus,aac,mp4,mkv,mov,webm,avi,m4v',
      steps: <PipelineNode>[
        _transform('normalize', 'media.normalize', <String, Object?>{
          'integratedLufs': -16,
          'truePeak': -1.5,
          'lra': 11,
          'bitrateKbps': 192,
          'copyVideo': false,
        }),
        _transform('wav', 'media.extractAudio', <String, Object?>{
          'targetFormat': 'wav',
        }),
        _intelligent('transcribe', 'speech.transcribe', <String, Object?>{
          'language': 'auto',
          'txt': true,
          'srt': true,
          'vtt': false,
          'md': true,
        }),
      ],
    ),
    _linear(
      id: 'web-ready-pdf',
      name: 'PDF для веба',
      description:
          'Сжимает PDF в пресете «Электронная книга» с качеством JPEG 60 и '
          'линеаризует для быстрого открытия в браузере (Fast Web View).',
      inputExtensions: 'pdf',
      steps: <PipelineNode>[
        _transform('compress', 'pdf.compress', <String, Object?>{
          'preset': 'ebook',
          'jpegQuality': 60,
          'linearize': true,
        }),
        _transform('linearize', 'pdf.linearize'),
      ],
    ),
    _linear(
      id: 'shrink-scanned-pdf',
      name: 'Сжатие сканированного PDF',
      description:
          'Включает битональную оптимизацию, сжимает сканы в пресете «Экран» '
          'с качеством JPEG 50 и линеаризует файл; перевод в градации серого '
          'в каталоге не предусмотрен.',
      inputExtensions: 'pdf',
      steps: <PipelineNode>[
        _transform('compress', 'pdf.compress', <String, Object?>{
          'preset': 'screen',
          'jpegQuality': 50,
          'bitonalOptimize': true,
          'linearize': true,
        }),
        _transform('linearize', 'pdf.linearize'),
      ],
    ),
    _linear(
      id: 'markdown-report-pdf',
      name: 'Markdown-отчёт в PDF',
      description:
          'Конвертирует Markdown в PDF, добавляет нумерацию страниц '
          '«Страница N из M» и сжимает файл в пресете «Электронная книга».',
      inputExtensions: 'md,markdown',
      steps: <PipelineNode>[
        _transform('convert', 'convert.file', <String, Object?>{
          'targetFormat': 'pdf',
        }),
        _transform('number', 'pdf.pageNumbers', <String, Object?>{
          'template': 'Страница {page} из {total}',
          'startNumber': 1,
          'align': 'center',
          'fontSize': 10,
          'margin': 24,
        }),
        _transform('compress', 'pdf.compress', <String, Object?>{
          'preset': 'ebook',
          'jpegQuality': 70,
          'linearize': true,
        }),
      ],
    ),
    _linear(
      id: 'print-booklet-pdf',
      name: 'Печатный буклет PDF',
      description:
          'Добавляет нумерацию страниц и раскладывает документ буклетом по две '
          'страницы на сторону для двусторонней печати.',
      inputExtensions: 'pdf',
      steps: <PipelineNode>[
        _transform('number', 'pdf.pageNumbers', <String, Object?>{
          'template': 'Страница {page} из {total}',
          'align': 'center',
          'fontSize': 10,
        }),
        _transform('booklet', 'pdf.print', <String, Object?>{
          'layout': 'booklet',
          'dpi': 200,
        }),
      ],
    ),
    _linear(
      id: 'pdf-to-epub',
      name: 'PDF в EPUB',
      description:
          'Извлекает текст PDF в Markdown и собирает из него EPUB для чтения '
          'на электронных книгах; сложная вёрстка и изображения могут не '
          'сохраниться.',
      inputExtensions: 'pdf',
      steps: <PipelineNode>[
        _transform('to-markdown', 'convert.file', <String, Object?>{
          'targetFormat': 'md',
        }),
        _transform('to-epub', 'convert.file', <String, Object?>{
          'targetFormat': 'epub',
        }),
      ],
    ),
    _linear(
      id: 'word-to-shareable-pdf',
      name: 'Word в PDF для отправки',
      description:
          'Конвертирует DOCX/DOC/ODT/RTF в PDF, сжимает с качеством JPEG 60 '
          'и линеаризует для быстрого просмотра и пересылки.',
      inputExtensions: 'docx,doc,odt,rtf',
      steps: <PipelineNode>[
        _transform('convert', 'convert.file', <String, Object?>{
          'targetFormat': 'pdf',
        }),
        _transform('compress', 'pdf.compress', <String, Object?>{
          'preset': 'ebook',
          'jpegQuality': 60,
          'linearize': true,
        }),
        _transform('linearize', 'pdf.linearize'),
      ],
    ),
    _linear(
      id: 'csv-to-pdf',
      name: 'CSV в PDF',
      description:
          'Преобразует CSV/TSV в книгу XLSX, экспортирует её в PDF и сжимает '
          'документ с качеством JPEG 65.',
      inputExtensions: 'csv,tsv',
      steps: <PipelineNode>[
        _transform('to-xlsx', 'convert.file', <String, Object?>{
          'targetFormat': 'xlsx',
        }),
        _transform('to-pdf', 'convert.file', <String, Object?>{
          'targetFormat': 'pdf',
        }),
        _transform('compress', 'pdf.compress', <String, Object?>{
          'preset': 'ebook',
          'jpegQuality': 65,
          'linearize': true,
        }),
      ],
    ),
    _linear(
      id: 'csv-to-xml',
      name: 'CSV в XML',
      description:
          'Переводит CSV/TSV в JSON, затем в XML через встроенный конвертер '
          'структурированных данных.',
      inputExtensions: 'csv,tsv',
      steps: <PipelineNode>[
        _transform('to-json', 'convert.file', <String, Object?>{
          'targetFormat': 'json',
        }),
        _transform('to-xml', 'convert.file', <String, Object?>{
          'targetFormat': 'xml',
        }),
      ],
    ),
    _linear(
      id: 'chart-share-image',
      name: 'График или диаграмма в WebP',
      description:
          'Генератор диаграмм в каталоге отсутствует: шаблон готовит готовое '
          'изображение графика — уменьшает до 1600 px по ширине и переводит в '
          'WebP качества 85 для публикации.',
      inputExtensions: 'png,jpg,jpeg,webp,bmp,tif,tiff',
      steps: <PipelineNode>[
        _transform('resize', 'image.resize', <String, Object?>{
          'width': 1600,
          'mode': 'fit',
          'allowEnlarge': false,
        }),
        _transform('convert', 'image.convert', <String, Object?>{
          'format': 'webp',
          'quality': 85,
        }),
      ],
    ),
  ]);

  /// Идентификаторы всех расширенных шаблонов (для тестов и интеграции).
  static final Set<String> ids = Set<String>.unmodifiable(
    all.map((template) => template.id),
  );

  static PipelineTemplate? byId(String id) {
    for (final template in all) {
      if (template.id == id) return template;
    }
    return null;
  }
}

PipelineTemplate _linear({
  required String id,
  required String name,
  required String description,
  String? inputExtensions,
  required List<PipelineNode> steps,
}) {
  final nodes = <PipelineNode>[
    PipelineNode(
      id: 'input',
      type: PipelineNodeTypes.input,
      operation: 'input.files',
      params: inputExtensions == null
          ? const <String, Object?>{}
          : <String, Object?>{'extensions': inputExtensions},
    ),
    ...steps,
    const PipelineNode(
      id: 'save',
      type: PipelineNodeTypes.output,
      operation: 'output.save',
    ),
  ];
  final edges = <PipelineEdge>[
    for (var i = 0; i + 1 < nodes.length; i++)
      PipelineEdge(from: nodes[i].id, to: nodes[i + 1].id),
  ];
  return PipelineTemplate(
    id: id,
    name: name,
    description: description,
    graph: PipelineGraph(nodes: nodes, edges: edges),
  );
}

PipelineNode _transform(
  String id,
  String operation, [
  Map<String, Object?> params = const <String, Object?>{},
]) {
  return PipelineNode(
    id: id,
    type: PipelineNodeTypes.transform,
    operation: operation,
    params: params,
  );
}

PipelineNode _intelligent(
  String id,
  String operation, [
  Map<String, Object?> params = const <String, Object?>{},
]) {
  return PipelineNode(
    id: id,
    type: PipelineNodeTypes.intelligent,
    operation: operation,
    params: params,
  );
}
