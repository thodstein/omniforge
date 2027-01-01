/// Каталог семейств форматов, адаптированный из доноров ConvertX и VERT.
///
/// Используется в справочнике форматов и подсказках экрана конвертации;
/// фактическая доступность конкретной пары определяется
/// `ConversionRegistry` и установленными компонентами.
library;

/// Семейство форматов с направлениями входа и выхода.
class FormatFamily {
  const FormatFamily({
    required this.id,
    required this.titleRu,
    required this.titleEn,
    required this.descriptionRu,
    required this.descriptionEn,
    required this.inputs,
    required this.outputs,
    required this.source,
  });

  final String id;
  final String titleRu;
  final String titleEn;
  final String descriptionRu;
  final String descriptionEn;
  final List<String> inputs;
  final List<String> outputs;
  final String source;

  String title(String languageCode) => languageCode == 'en' ? titleEn : titleRu;
  String description(String languageCode) =>
      languageCode == 'en' ? descriptionEn : descriptionRu;
}

/// Кураторский каталог форматов OmniForge (по мотивам доноров).
const List<FormatFamily> kFormatFamilies = <FormatFamily>[
  FormatFamily(
    id: 'documents',
    titleRu: 'Документы и разметка',
    titleEn: 'Documents and markup',
    descriptionRu:
        'Офисные документы, Markdown, HTML, книги и текст. На Windows офисные форматы '
        'конвертируются установленным офисным пакетом, Markdown и книги работают на обеих платформах.',
    descriptionEn:
        'Office documents, Markdown, HTML, books and text. On Windows office formats are '
        'converted by the installed office suite; Markdown and books work on both platforms.',
    inputs: <String>[
      'pdf',
      'docx',
      'doc',
      'odt',
      'rtf',
      'txt',
      'md',
      'html',
      'htm',
      'epub',
      'fb2',
      'mobi',
      'azw3',
      'djvu',
    ],
    outputs: <String>[
      'pdf',
      'md',
      'html',
      'txt',
      'docx',
      'pptx',
      'epub',
      'fb2',
      'rtf',
      'odt',
    ],
    source: 'ConvertX / Stirling-PDF',
  ),
  FormatFamily(
    id: 'images',
    titleRu: 'Изображения',
    titleEn: 'Images',
    descriptionRu:
        'Растровая и векторная графика: JPG, PNG, WebP, AVIF, HEIC/HEIF, TIFF, BMP, GIF, ICO, JXL, SVG, PSD, '
        'XCF, RAW (CR2/CR3/NEF/ARW/DNG/ORF/RW2), TGA, PPM/PGM/PBM. На Windows доступны AVIF/JXL/TIFF/ICO/SVG/PSD/RAW, '
        'на Android — JPG/PNG/WebP на запись (декодирование зависит от устройства).',
    descriptionEn:
        'Raster and vector graphics: JPG, PNG, WebP, AVIF, HEIC/HEIF, TIFF, BMP, GIF, ICO, JXL, SVG, PSD, '
        'XCF, RAW (CR2/CR3/NEF/ARW/DNG/ORF/RW2), TGA, PPM/PGM/PBM. On Windows AVIF/JXL/TIFF/ICO/SVG/PSD/RAW are '
        'available; on Android JPG/PNG/WebP can be encoded (decoding depends on the device).',
    inputs: <String>[
      'jpg',
      'jpeg',
      'png',
      'webp',
      'avif',
      'heic',
      'heif',
      'tif',
      'tiff',
      'bmp',
      'gif',
      'ico',
      'jxl',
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
      'tga',
      'ppm',
      'pgm',
      'pbm',
    ],
    outputs: <String>[
      'jpg',
      'png',
      'webp',
      'avif',
      'tiff',
      'bmp',
      'gif',
      'ico',
      'jxl',
      'pdf',
    ],
    source: 'ImageToolbox / ConvertX / Thumbwright',
  ),
  FormatFamily(
    id: 'media',
    titleRu: 'Аудио и видео',
    titleEn: 'Audio and video',
    descriptionRu: 'Контейнеры MP4, MKV, WebM, MOV, AVI, WMV, FLV, TS/MTS/M2TS, MPG, OGV, 3GP и аудио MP3, WAV, FLAC, AAC, M4A, OGG, Opus, WMA, AIFF, AMR.',
    descriptionEn: 'Containers MP4, MKV, WebM, MOV, AVI, WMV, FLV, TS/MTS/M2TS, MPG, OGV, 3GP and audio MP3, WAV, FLAC, AAC, M4A, OGG, Opus, WMA, AIFF, AMR.',
    inputs: <String>[
      'mp4',
      'mkv',
      'webm',
      'mov',
      'avi',
      'wmv',
      'flv',
      'ts',
      'mts',
      'm2ts',
      'mpg',
      'mpeg',
      'ogv',
      '3gp',
      '3g2',
      'm4v',
      'mp3',
      'wav',
      'flac',
      'aac',
      'm4a',
      'm4b',
      'ogg',
      'oga',
      'opus',
      'wma',
      'aiff',
      'amr',
    ],
    outputs: <String>[
      'mp4',
      'mkv',
      'webm',
      'mov',
      'avi',
      'wmv',
      'flv',
      'ts',
      'mpg',
      '3gp',
      'mp3',
      'wav',
      'flac',
      'aac',
      'm4a',
      'ogg',
      'opus',
      'wma',
      'aiff',
      'amr',
    ],
    source: 'ConvertX / FileConverter',
  ),
  FormatFamily(
    id: 'archives',
    titleRu: 'Архивы',
    titleEn: 'Archives',
    descriptionRu: 'Создание ZIP, 7Z, TAR, GZ, BZ2, XZ с паролем и томами; чтение RAR/RAR5 и ZSTD-контейнеров.',
    descriptionEn: 'Create ZIP, 7Z, TAR, GZ, BZ2, XZ with passwords and volumes; read RAR/RAR5 and ZSTD containers.',
    inputs: <String>[
      'zip',
      '7z',
      'rar',
      'tar',
      'gz',
      'tgz',
      'bz2',
      'xz',
      'zst',
      'zstd',
    ],
    outputs: <String>['zip', '7z', 'tar', 'gz', 'bz2', 'xz'],
    source: 'ConvertX / OneBox',
  ),
  FormatFamily(
    id: 'data',
    titleRu: 'Данные и таблицы',
    titleEn: 'Data and spreadsheets',
    descriptionRu: 'JSON, YAML, XML, CSV, TSV и XLSX: конвертация, сравнение, объединение и Mail Merge.',
    descriptionEn: 'JSON, YAML, XML, CSV, TSV and XLSX: conversion, diff, merge and mail merge.',
    inputs: <String>['json', 'yaml', 'yml', 'xml', 'csv', 'tsv', 'xlsx'],
    outputs: <String>['json', 'yaml', 'xml', 'csv', 'tsv', 'xlsx'],
    source: 'ConvertX / OneBox',
  ),
  FormatFamily(
    id: 'mail',
    titleRu: 'Почта, контакты и календари',
    titleEn: 'Mail, contacts and calendars',
    descriptionRu:
        'EML и MSG в PDF/HTML/TXT/Markdown с вложениями, VCF и ICS в CSV/XLSX.',
    descriptionEn: 'EML and MSG to PDF/HTML/TXT/Markdown with attachments, VCF and ICS to CSV/XLSX.',
    inputs: <String>['eml', 'msg', 'vcf', 'ics'],
    outputs: <String>['pdf', 'html', 'txt', 'md', 'csv', 'xlsx'],
    source: 'ConvertX / OneBox',
  ),
];

/// Все уникальные расширения из каталога (без точки, нижний регистр).
List<String> allCatalogFormatExtensions() {
  final values = <String>{};
  for (final family in kFormatFamilies) {
    values.addAll(family.inputs);
    values.addAll(family.outputs);
  }
  final list = values.toList(growable: false)..sort();
  return list;
}
