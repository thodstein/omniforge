import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../core/books/books.dart';
import '../../core/comm/vcf_ics.dart';
import '../../core/content/fileconverter_presets.dart';
import '../../core/convert/conversion_registry.dart';
import '../../core/convert/output_name_template.dart';
import '../../core/convert/pdf_document_export.dart';
import '../../core/convert/zip_convert.dart';
import '../../core/data/structured_data.dart';
import '../../core/data/text_encoding.dart';
import '../../core/error/app_exception.dart';
import '../../core/io/output_planner.dart';
import '../../core/image/image_pdf.dart';
import '../../core/jobs/job_queue.dart';
import '../../core/mail/email_html.dart';
import '../../core/mail/email_pdf_builder.dart';
import '../../core/markdown/markdown.dart';
import '../../core/mail/eml_parser.dart';
import '../../core/mail/msg_parser.dart';
import '../../core/ocr/csv_writer.dart';
import '../../core/pdf/pdf_extraction.dart';
import '../../core/spreadsheet/mail_merge.dart';
import '../../core/spreadsheet/xlsx_diff.dart';
import '../../core/spreadsheet/xlsx_table.dart';
import '../../engines/archive/archive_engine.dart';
import '../../engines/image/image_engine.dart';
import '../../engines/media/ffmpeg_arguments.dart';
import '../../engines/media/media_engine.dart';
import '../../engines/office/office_models.dart';
import '../../engines/pdf/pdf_engine.dart';
import '../../engines/speech/whisper_engine.dart';

part 'convert_archive_jobs.dart';
part 'convert_media_jobs.dart';
part 'convert_spreadsheet_jobs.dart';

/// Регистрирует обработчики заданий Этапа 5 в общей очереди.
///
/// Поддерживаемые задания:
/// * `convert.file` — конвертация документов, книг, медиа, изображений,
///   данных, писем и контактов по матрице [ConversionRegistry]; маршрут
///   `pdf-text` (PDF → TXT/Markdown/HTML/DOCX/XLSX/EPUB) использует
///   [pdfEngine] и доступен, когда он передан и установлен; маршрут `image`
///   использует [imageEngine] (ImageMagick на Windows, нативные кодеки на
///   Android); медиа-конвертация через FFmpeg принимает опции `videoCodec`,
///   `audioCodec`, `crf`, `preset`, `width`, `height`, `audioBitrateKbps`,
///   `copyVideo`, `copyAudio`, `fastStart`, `frameRate` (1..240 кадров/с,
///   только видеоцели) и `sampleRate` (8000..192000 Гц, аудио/видео цели), а
///   также `startSeconds`/`durationSeconds`; шаблон имени
///   `outputFileNameTemplate` (с `outputNumberIndex`/`outputNumberMax`)
///   применяет семантику `OutputFileNameTemplate` File Converter, а
///   `postAction` (`None`/`MoveInArchiveFolder`/`Delete`) выполняется только
///   после успешного коммита результата;
/// * `convert.zip` — пакетная конвертация файлов внутри ZIP-архива: каждый
///   поддерживаемый файл конвертируется в `targetFormat`, результат собирается
///   в `<имя>_converted.zip` (лимиты 500 файлов / 512 МБ, пропуск `__MACOSX` и
///   скрытых);
/// * `text.encoding` — перекодировка текста и нормализация окончаний строк;
/// * `media.extractAudio`, `media.trim`, `media.normalize`, `media.compress`,
///   `media.frames`, `media.cover` — операции с медиа через [MediaEngine];
/// * `speech.transcribe` — офлайн-расшифровка речи через [WhisperEngine];
/// * `spreadsheet.diff`, `spreadsheet.merge`, `spreadsheet.mailMerge` — работа
///   с книгами XLSX и шаблонами DOCX;
/// * `archive.create`, `archive.extract` — создание и распаковка архивов.
///
/// Исходные файлы только читаются. Все промежуточные результаты создаются в
/// `.omniforge/temp/<jobId>/`, проверяются по SHA-256 и атомарно переносятся в
/// целевой путь через [TempFileManager.commitFile].
void registerStage5JobHandlers(
  JobQueueService queue, {
  required DocumentConvertEngine libreOffice,
  required DocumentConvertEngine pandoc,
  required DocumentConvertEngine djvuLibre,
  required MediaEngine mediaEngine,
  required ArchiveEngine archiveEngine,
  required WhisperEngine whisperEngine,
  PdfEngine? pdfEngine,
  ImageEngine? imageEngine,
}) {
  queue.registerHandler(
    'convert.file',
    (context) => _convertFile(
      context,
      libreOffice: libreOffice,
      pandoc: pandoc,
      djvuLibre: djvuLibre,
      mediaEngine: mediaEngine,
      pdfEngine: pdfEngine,
      imageEngine: imageEngine,
    ),
  );
  queue.registerHandler(
    'convert.zip',
    (context) => _convertZip(
      context,
      libreOffice: libreOffice,
      pandoc: pandoc,
      djvuLibre: djvuLibre,
      mediaEngine: mediaEngine,
      pdfEngine: pdfEngine,
      imageEngine: imageEngine,
    ),
  );
  queue.registerHandler('text.encoding', _textEncoding);
  queue.registerHandler(
    'media.extractAudio',
    (context) => _mediaExtractAudio(context, mediaEngine),
  );
  queue.registerHandler(
    'media.trim',
    (context) => _mediaTrim(context, mediaEngine),
  );
  queue.registerHandler(
    'media.normalize',
    (context) => _mediaNormalize(context, mediaEngine),
  );
  queue.registerHandler(
    'media.compress',
    (context) => _mediaCompress(context, mediaEngine),
  );
  queue.registerHandler(
    'media.frames',
    (context) => _mediaFrames(context, mediaEngine),
  );
  queue.registerHandler(
    'media.cover',
    (context) => _mediaCover(context, mediaEngine),
  );
  queue.registerHandler(
    'speech.transcribe',
    (context) => _speechTranscribe(context, whisperEngine),
  );
  queue.registerHandler('spreadsheet.diff', _spreadsheetDiff);
  queue.registerHandler('spreadsheet.merge', _spreadsheetMerge);
  queue.registerHandler('spreadsheet.mailMerge', _spreadsheetMailMerge);
  queue.registerHandler(
    'archive.create',
    (context) => _archiveCreate(context, archiveEngine),
  );
  queue.registerHandler(
    'archive.extract',
    (context) => _archiveExtract(context, archiveEngine),
  );
}

/* --------------------------------------------------------------- helpers */

Future<File> _requireSourceFile(JobRunContext context) async {
  final path = context.sourcePath;
  if (path == null) {
    throw const EngineException('Не указан исходный файл.');
  }
  return _requireFilePath(path, 'исходный файл');
}

Future<File> _requireFilePath(String path, String label) async {
  final trimmed = path.trim();
  if (trimmed.isEmpty) {
    throw EngineException('Не указан $label.');
  }
  final file = File(trimmed);
  if (!await file.exists()) {
    throw EngineException('Файл не найден ($label): $trimmed');
  }
  if (await FileSystemEntity.isDirectory(trimmed)) {
    throw EngineException('Ожидается файл, а не каталог ($label): $trimmed');
  }
  return file;
}

Future<File> _requireNamedFile(String? path, String label) {
  if (path == null || path.trim().isEmpty) {
    return Future<File>.error(EngineException('Не указан $label.'));
  }
  return _requireFilePath(path, label);
}

List<String> _stringList(Object? raw) {
  if (raw is! List) return const <String>[];
  return raw
      .map((item) => item == null ? '' : '$item'.trim())
      .where((item) => item.isNotEmpty)
      .toList(growable: false);
}

double? _optionalDouble(JobRunContext context, String key, {String? label}) {
  final raw = context.input[key];
  if (raw == null) return null;
  if (raw is num) {
    if (!raw.isFinite) {
      throw EngineException(
        'Некорректное числовое значение «${label ?? key}».',
      );
    }
    return raw.toDouble();
  }
  final text = '$raw'.trim().replaceAll(',', '.');
  if (text.isEmpty) return null;
  final parsed = double.tryParse(text);
  if (parsed == null || !parsed.isFinite) {
    throw EngineException('Некорректное числовое значение «${label ?? key}».');
  }
  return parsed;
}

double _doubleOption(JobRunContext context, String key, double fallback) =>
    _optionalDouble(context, key, label: key) ?? fallback;

int? _optionalStrictInt(JobRunContext context, String key, {String? label}) {
  final raw = context.input[key];
  if (raw == null) return null;
  if (raw is int) return raw;
  if (raw is num) {
    if (!raw.isFinite || raw != raw.roundToDouble()) {
      throw EngineException('Некорректное целое значение «${label ?? key}».');
    }
    return raw.toInt();
  }
  final text = '$raw'.trim();
  if (text.isEmpty) return null;
  final parsed = int.tryParse(text);
  if (parsed == null) {
    throw EngineException('Некорректное целое значение «${label ?? key}».');
  }
  return parsed;
}

Duration _secondsToDuration(double seconds) =>
    Duration(microseconds: (seconds * 1000000).round());

String _normalizeExtension(String raw) {
  var value = raw.trim().toLowerCase();
  while (value.startsWith('.')) {
    value = value.substring(1);
  }
  return value;
}

String _sourceExtension(File source) {
  final ext = _normalizeExtension(p.extension(source.path));
  if (ext.isEmpty) {
    throw EngineException(
      'Не удалось определить расширение исходного файла «${p.basename(source.path)}».',
    );
  }
  return ext;
}

String _normalizeStillFormat(String? raw, {String fallback = 'jpg'}) {
  var value = (raw ?? fallback).trim().toLowerCase();
  while (value.startsWith('.')) {
    value = value.substring(1);
  }
  if (value == 'jpeg') value = 'jpg';
  if (value != 'jpg' && value != 'png') {
    throw EngineException(
      'Формат изображения «${raw ?? value}» не поддерживается (допустимо: jpg, png).',
    );
  }
  return value;
}

Future<Uint8List> _readBytes(File file, String what) async {
  try {
    return await file.readAsBytes();
  } on FileSystemException catch (error) {
    throw EngineException(
      'Не удалось прочитать $what «${p.basename(file.path)}»: ${error.message}',
      cause: error,
    );
  }
}

Future<void> _ensureFileExists(File file, String what) async {
  if (!await file.exists()) {
    throw EngineException(
      'Не создан файл результата ($what): ${p.basename(file.path)}',
    );
  }
}

Future<String> _commitResult(
  JobRunContext context, {
  required File staged,
  required String targetPath,
}) async {
  final sha = await context.tempFileManager.sha256OfFile(staged);
  final committed = await context.tempFileManager.commitFile(
    stagedFile: staged,
    targetPath: targetPath,
    expectedSha256: sha,
    overwrite: false,
  );
  context.log(
    'info',
    'Результат сохранён: $committed (SHA-256 ${sha.substring(0, 12)}…)',
  );
  return committed;
}

Future<File> _stageBytes(
  JobRunContext context,
  String name,
  List<int> bytes,
) async {
  final file = File(
    context.workspace.resolveInside(context.workspace.outputDir, name),
  );
  await file.parent.create(recursive: true);
  await file.writeAsBytes(bytes, flush: true);
  return file;
}

Future<int> _totalBytes(List<String> paths) async {
  var total = 0;
  for (final path in paths) {
    final file = File(path);
    if (await file.exists()) total += await file.length();
  }
  return total;
}

void _mapEngineProgress(
  JobRunContext context,
  double fraction,
  String? stage, {
  double start = 0.1,
  double end = 0.85,
  String? fallbackStage,
}) {
  final clamped = fraction.isFinite ? fraction.clamp(0.0, 1.0).toDouble() : 0.0;
  context.progress(
    start + (end - start) * clamped,
    stage: stage ?? fallbackStage,
  );
}

bool _pathExists(String path) {
  final type = FileSystemEntity.typeSync(path, followLinks: false);
  return type != FileSystemEntityType.notFound;
}

String _uniquePath(String directory, String baseName, String extension) {
  final dir = p.normalize(directory);
  final ext = extension.isEmpty
      ? ''
      : (extension.startsWith('.') ? extension : '.$extension');
  var candidate = p.join(dir, '$baseName$ext');
  if (!_pathExists(candidate)) return candidate;
  var counter = 2;
  while (true) {
    candidate = p.join(dir, '${baseName}_$counter$ext');
    if (!_pathExists(candidate)) return candidate;
    counter++;
    if (counter > 9999) {
      throw EngineException(
        'Не удалось подобрать свободное имя файла в каталоге «$dir».',
      );
    }
  }
}

bool _isInsideDir(String root, String path) {
  final rootNorm = p.normalize(p.absolute(root));
  final pathNorm = p.normalize(p.absolute(path));
  if (Platform.isWindows) {
    return p.isWithin(rootNorm.toLowerCase(), pathNorm.toLowerCase());
  }
  return p.isWithin(rootNorm, pathNorm);
}

/* --------------------------------------------------------- convert.file */

class _EmailAttachmentPlan {
  const _EmailAttachmentPlan({required this.files, required this.targetDir});

  final List<File> files;
  final String targetDir;
}

/// Провалидированные опции медиа-конвертации `convert.file` для FFmpeg.
class _MediaConvertParams {
  const _MediaConvertParams({
    this.videoCodec,
    this.audioCodec,
    this.crf,
    this.preset,
    this.audioBitrateKbps,
    this.width,
    this.height,
    this.copyVideo = false,
    this.copyAudio = false,
    this.start,
    this.duration,
    this.fastStart = true,
    this.frameRate,
    this.sampleRate,
  });

  final String? videoCodec;
  final String? audioCodec;
  final int? crf;
  final String? preset;
  final int? audioBitrateKbps;
  final int? width;
  final int? height;
  final bool copyVideo;
  final bool copyAudio;
  final Duration? start;
  final Duration? duration;
  final bool fastStart;
  final double? frameRate;
  final int? sampleRate;

  Map<String, Object?> toMetrics() => <String, Object?>{
    'video_codec': videoCodec,
    'audio_codec': audioCodec,
    'crf': crf,
    'preset': preset,
    'audio_bitrate_kbps': audioBitrateKbps,
    'width': width,
    'height': height,
    'copy_video': copyVideo,
    'copy_audio': copyAudio,
    'start_ms': start?.inMilliseconds,
    'duration_ms': duration?.inMilliseconds,
    'fast_start': fastStart,
    'frame_rate': frameRate,
    'sample_rate': sampleRate,
  };
}

/// Читает и валидирует опции `videoCodec`/`audioCodec`/`crf`/`preset`/
/// `width`/`height`/`audioBitrateKbps`/`copyVideo`/`copyAudio`/`fastStart`/
/// `frameRate`/`sampleRate` (и `startSeconds`/`durationSeconds`) задания
/// `convert.file` для FFmpeg.
///
/// Проверки повторяют правила [buildConvertArgs] до запуска движка, чтобы
/// ошибки параметров были понятными и не зависели от реализации движка.
_MediaConvertParams _readMediaConvertParams(
  JobRunContext context,
  MediaTargetSpec spec,
) {
  if (!spec.isKnown) {
    throw EngineException(
      'Формат «${spec.extension}» не поддерживается для конвертации FFmpeg.',
    );
  }
  final rawVideoCodec = context.stringOption('videoCodec');
  final rawAudioCodec = context.stringOption('audioCodec');
  final videoCodec = rawVideoCodec == null
      ? null
      : normalizeVideoCodec(rawVideoCodec);
  final audioCodec = rawAudioCodec == null
      ? null
      : normalizeAudioCodec(rawAudioCodec);
  final crf = _optionalStrictInt(context, 'crf');
  final rawPreset = context.stringOption('preset');
  final width = _optionalStrictInt(context, 'width');
  final height = _optionalStrictInt(context, 'height');
  final audioBitrateKbps = _optionalStrictInt(context, 'audioBitrateKbps');
  final copyVideo = context.boolOption('copyVideo');
  final copyAudio = context.boolOption('copyAudio');
  final fastStart = context.boolOption('fastStart', fallback: true);
  final frameRate = _optionalDouble(context, 'frameRate', label: 'frameRate');
  final sampleRate = _optionalStrictInt(
    context,
    'sampleRate',
    label: 'sampleRate',
  );
  final startSeconds = _optionalDouble(
    context,
    'startSeconds',
    label: 'startSeconds',
  );
  if (startSeconds != null && startSeconds < 0) {
    throw const EngineException(
      'Начало фрагмента не может быть отрицательным.',
    );
  }
  final durationSeconds = _optionalDouble(
    context,
    'durationSeconds',
    label: 'durationSeconds',
  );
  if (durationSeconds != null && durationSeconds <= 0) {
    throw const EngineException(
      'Длительность фрагмента должна быть больше нуля.',
    );
  }
  if (width != null) validateDimension(width, 'Ширина');
  if (height != null) validateDimension(height, 'Высота');
  if (frameRate != null) validateFrameRate(frameRate);
  if (sampleRate != null) validateSampleRate(sampleRate);
  if (audioBitrateKbps != null) {
    if (spec.extension == 'amr') {
      validateAudioBitrateKbps(audioBitrateKbps, min: 5, max: 13);
    } else {
      validateAudioBitrateKbps(audioBitrateKbps);
    }
  }
  if (copyVideo &&
      (videoCodec != null ||
          crf != null ||
          rawPreset != null ||
          frameRate != null)) {
    throw const EngineException(
      'Нельзя задавать видео-кодек, CRF, пресет или frameRate одновременно с '
      'copyVideo = true.',
    );
  }
  if (copyAudio && audioCodec != null) {
    throw const EngineException(
      'Нельзя задавать audioCodec одновременно с copyAudio = true.',
    );
  }
  if (copyAudio && audioBitrateKbps != null) {
    throw const EngineException(
      'Нельзя задавать audioBitrateKbps одновременно с copyAudio = true.',
    );
  }
  if (copyAudio && sampleRate != null) {
    throw const EngineException(
      'Нельзя задавать sampleRate одновременно с copyAudio = true.',
    );
  }
  if (spec.isAudioContainer && frameRate != null) {
    throw EngineException(
      'Параметр frameRate не применим к аудиоформату «${spec.extension}».',
    );
  }
  if (spec.isImage && (frameRate != null || sampleRate != null)) {
    throw EngineException(
      'Параметры frameRate/sampleRate не применимы к формату изображения '
      '«${spec.extension}».',
    );
  }
  if ((spec.is3cx || spec.extension == 'amr') &&
      sampleRate != null &&
      sampleRate != 8000) {
    throw EngineException(
      '${spec.is3cx ? 'Пресет 3cx.wav' : 'Формат AMR'} использует '
      'частоту дискретизации 8000 Гц, а не $sampleRate.',
    );
  }
  final targetCodec = spec.pseudoCodec == null
      ? null
      : normalizeVideoCodec(spec.pseudoCodec!);
  if (videoCodec != null && targetCodec != null && videoCodec != targetCodec) {
    throw EngineException(
      'Кодек из имени файла «${spec.pseudoCodec}» конфликтует с '
      'videoCodec «$rawVideoCodec».',
    );
  }
  final effectiveVideoCodec = videoCodec ?? targetCodec;
  String? preset;
  if (spec.isAudioContainer || spec.isImage) {
    if (effectiveVideoCodec != null || crf != null || rawPreset != null) {
      throw EngineException(
        spec.isAudioContainer
            ? 'Параметры видео (videoCodec/crf/preset) не применимы к '
                  'аудиоформату «${spec.extension}».'
            : 'Параметры видео (videoCodec/crf/preset) не применимы к '
                  'формату изображения «${spec.extension}».',
      );
    }
  } else {
    final effectiveForSettings =
        effectiveVideoCodec ?? defaultVideoCodecForExtension(spec.extension);
    if (rawPreset != null) {
      preset = normalizePresetForCodec(effectiveForSettings, rawPreset);
    }
    if (crf != null) validateCrfForCodec(effectiveForSettings, crf);
  }
  return _MediaConvertParams(
    videoCodec: videoCodec,
    audioCodec: audioCodec,
    crf: crf,
    preset: preset,
    audioBitrateKbps: audioBitrateKbps,
    width: width,
    height: height,
    copyVideo: copyVideo,
    copyAudio: copyAudio,
    start: startSeconds == null ? null : _secondsToDuration(startSeconds),
    duration: durationSeconds == null
        ? null
        : _secondsToDuration(durationSeconds),
    fastStart: fastStart,
    frameRate: frameRate,
    sampleRate: sampleRate,
  );
}

/// Набор движков, доступных обработчикам конвертации.
class _ConvertEngines {
  const _ConvertEngines({
    required this.libreOffice,
    required this.pandoc,
    required this.djvuLibre,
    required this.mediaEngine,
    this.pdfEngine,
    this.imageEngine,
  });

  final DocumentConvertEngine libreOffice;
  final DocumentConvertEngine pandoc;
  final DocumentConvertEngine djvuLibre;
  final MediaEngine mediaEngine;
  final PdfEngine? pdfEngine;
  final ImageEngine? imageEngine;
}

/// Подбирает доступный маршрут [inputExt] → [targetFormat] по приоритету и
/// фактической доступности движков.
ConversionRoute _selectConversionRoute({
  required String inputExt,
  required String targetFormat,
  required _ConvertEngines engines,
}) {
  final libreOffice = engines.libreOffice;
  final pandoc = engines.pandoc;
  final djvuLibre = engines.djvuLibre;
  final mediaEngine = engines.mediaEngine;
  final pdfEngine = engines.pdfEngine;
  final imageEngine = engines.imageEngine;
  final routes = ConversionRegistry.routesFor(inputExt, targetFormat);
  if (routes.isEmpty) {
    throw EngineException(
      'Конвертация «$inputExt → $targetFormat» не поддерживается.',
    );
  }

  ConversionRoute? selected;
  final unavailable = <String>[];
  for (final route in routes) {
    final converter = route.converterId;
    if (converter == ConverterIds.libreOffice) {
      if (!libreOffice.isInstalled) {
        unavailable.add('LibreOffice недоступен (не установлен)');
        continue;
      }
      if (!libreOffice.supportsTarget(targetFormat)) {
        unavailable.add('LibreOffice не поддерживает формат «$targetFormat»');
        continue;
      }
    } else if (converter == ConverterIds.pandoc) {
      if (!pandoc.isInstalled) {
        unavailable.add('Pandoc недоступен (не установлен)');
        continue;
      }
      if (!pandoc.supportsTarget(targetFormat)) {
        unavailable.add('Pandoc не поддерживает формат «$targetFormat»');
        continue;
      }
    } else if (converter == ConverterIds.djvuLibre) {
      if (!djvuLibre.isInstalled) {
        unavailable.add('DjVuLibre недоступен (не установлен)');
        continue;
      }
      if (!djvuLibre.supportsTarget(targetFormat)) {
        unavailable.add('DjVuLibre не поддерживает формат «$targetFormat»');
        continue;
      }
    } else if (converter == ConverterIds.pdfText) {
      if (pdfEngine == null || !pdfEngine.isInstalled) {
        unavailable.add('PDF-движок недоступен (не установлен)');
        continue;
      }
    } else if (converter == ConverterIds.ffmpeg) {
      if (!mediaEngine.isInstalled) {
        unavailable.add('FFmpeg недоступен (не установлен)');
        continue;
      }
    } else if (converter == ConverterIds.image) {
      if (imageEngine == null || !imageEngine.isInstalled) {
        unavailable.add('Движок изображений недоступен (не установлен)');
        continue;
      }
      if (!imageEngine.supportedInputExtensions.contains(inputExt)) {
        unavailable.add(
          'Движок изображений не поддерживает входной формат «$inputExt»',
        );
        continue;
      }
      if (!imageEngine.canEncode(targetFormat)) {
        unavailable.add(
          'Движок изображений не поддерживает формат «$targetFormat»',
        );
        continue;
      }
    } else if (converter == ConverterIds.libreOfficeMarkdown) {
      if (!libreOffice.isInstalled) {
        unavailable.add('LibreOffice недоступен (не установлен)');
        continue;
      }
    } else if (converter == ConverterIds.markdown ||
        converter == ConverterIds.book ||
        converter == ConverterIds.data ||
        converter == ConverterIds.email ||
        converter == ConverterIds.vcard ||
        converter == ConverterIds.ics ||
        converter == ConverterIds.imagePdf) {
      // Чистый Dart-конвертер: доступен всегда.
    } else {
      unavailable.add('Конвертер «$converter» недоступен');
      continue;
    }
    selected = route;
    break;
  }
  if (selected == null) {
    throw EngineException(
      'Нет доступного конвертера для «$inputExt → $targetFormat»'
      '${unavailable.isEmpty ? '' : ': ${unavailable.join('; ')}'}.',
    );
  }
  return selected;
}

String _postActionName(FileConverterPostAction action) => switch (action) {
  FileConverterPostAction.none => 'none',
  FileConverterPostAction.moveInArchiveFolder => 'moveInArchiveFolder',
  FileConverterPostAction.delete => 'delete',
};

FileConverterPostAction _parsePostActionOption(String? raw) {
  if (raw == null) return FileConverterPostAction.none;
  final value = raw.trim();
  if (value.isEmpty) return FileConverterPostAction.none;
  final lower = value.toLowerCase();
  if (lower == 'none') return FileConverterPostAction.none;
  if (lower == 'moveinarchivefolder') {
    return FileConverterPostAction.moveInArchiveFolder;
  }
  if (lower == 'delete') return FileConverterPostAction.delete;
  throw EngineException(
    'Неизвестное пост-действие «$value» '
    '(допустимо: None, MoveInArchiveFolder, Delete).',
  );
}

class _PostActionOutcome {
  const _PostActionOutcome({
    required this.postAction,
    required this.requested,
    required this.sourceAction,
    this.error,
    this.movedTo,
  });

  /// Итог: `none`, `moveInArchiveFolder`, `delete` или `error`.
  final String postAction;

  /// Запрошенное действие: `none`, `moveInArchiveFolder` или `delete`.
  final String requested;

  /// Действие с исходником: `kept`, `moved` или `deleted`.
  final String sourceAction;
  final String? error;
  final String? movedTo;
}

Future<_PostActionOutcome> _applyPostAction(
  JobRunContext context, {
  required File source,
  required FileConverterPostAction action,
}) async {
  final requested = _postActionName(action);
  if (action == FileConverterPostAction.none) {
    return _PostActionOutcome(
      postAction: 'none',
      requested: requested,
      sourceAction: 'kept',
    );
  }
  try {
    if (action == FileConverterPostAction.delete) {
      await source.delete();
      context.log('info', 'Исходный файл удалён: ${source.path}');
      return _PostActionOutcome(
        postAction: 'delete',
        requested: requested,
        sourceAction: 'deleted',
      );
    }
    final sourceDir = p.dirname(source.absolute.path);
    if (p.basename(sourceDir).toLowerCase() == 'archive') {
      context.log(
        'info',
        'Исходный файл уже находится в папке Archive — перенос пропущен: '
            '${p.basename(source.path)}',
      );
      return _PostActionOutcome(
        postAction: 'moveInArchiveFolder',
        requested: requested,
        sourceAction: 'kept',
      );
    }
    final archiveDir = Directory(p.join(sourceDir, 'Archive'));
    await archiveDir.create(recursive: true);
    final destination = _uniquePath(
      archiveDir.path,
      p.basenameWithoutExtension(source.path),
      p.extension(source.path),
    );
    await source.rename(destination);
    context.log('info', 'Исходный файл перенесён в Archive: $destination');
    return _PostActionOutcome(
      postAction: 'moveInArchiveFolder',
      requested: requested,
      sourceAction: 'moved',
      movedTo: destination,
    );
  } on Object catch (error) {
    final message = error is FileSystemException && error.message.isNotEmpty
        ? error.message
        : '$error';
    context.log(
      'warn',
      'Не удалось выполнить пост-действие «$requested» для '
          '${p.basename(source.path)}: $message (результат сохранён).',
    );
    return _PostActionOutcome(
      postAction: 'error',
      requested: requested,
      sourceAction: 'kept',
      error: message,
    );
  }
}

Future<JobOutcome> _convertFile(
  JobRunContext context, {
  required DocumentConvertEngine libreOffice,
  required DocumentConvertEngine pandoc,
  required DocumentConvertEngine djvuLibre,
  required MediaEngine mediaEngine,
  PdfEngine? pdfEngine,
  ImageEngine? imageEngine,
}) async {
  context.cancel.throwIfCancelled();
  final source = await _requireSourceFile(context);
  final bytesIn = await source.length();
  final inputExt = ConversionRegistry.extensionOfPath(source.path);
  if (inputExt.isEmpty) {
    throw EngineException(
      'Не удалось определить формат исходного файла: ${p.basename(source.path)}',
    );
  }
  final targetRaw = context.stringOption('targetFormat');
  if (targetRaw == null) {
    throw const EngineException('Не указан целевой формат (targetFormat).');
  }
  final targetFormat = ConversionRegistry.normalizeExtension(targetRaw);
  if (targetFormat.isEmpty) {
    throw const EngineException('Не указан целевой формат (targetFormat).');
  }
  final engines = _ConvertEngines(
    libreOffice: libreOffice,
    pandoc: pandoc,
    djvuLibre: djvuLibre,
    mediaEngine: mediaEngine,
    pdfEngine: pdfEngine,
    imageEngine: imageEngine,
  );
  final selected = _selectConversionRoute(
    inputExt: inputExt,
    targetFormat: targetFormat,
    engines: engines,
  );
  final converterId = selected.converterId;
  final outputDir = context.stringOption('outputDir');
  final templateRaw = context.stringOption('outputFileNameTemplate');
  final postAction = _parsePostActionOption(context.stringOption('postAction'));
  final bool templateApplied = templateRaw != null;
  final String targetPath;
  if (templateRaw != null) {
    final numberIndex = context.intOption('outputNumberIndex') ?? 1;
    final numberMax = context.intOption('outputNumberMax') ?? 1;
    try {
      targetPath = planTemplateOutputPath(
        template: templateRaw,
        inputPath: source.path,
        outputExtension: targetFormat,
        outputDir: outputDir,
        numberIndex: numberIndex,
        numberMax: numberMax,
      );
    } on OutputTemplateException catch (error) {
      throw EngineException(error.message, cause: error);
    }
  } else {
    targetPath = planOutputPath(
      sourcePath: source.path,
      outputDir: outputDir,
      extension: '.$targetFormat',
      suffix: '',
    );
  }
  final staged = File(
    context.workspace.resolveInside(
      context.workspace.outputDir,
      'staged.$targetFormat',
    ),
  );
  await staged.parent.create(recursive: true);
  context.log(
    'info',
    'Конвертация ${p.basename(source.path)}: $inputExt → $targetFormat '
        '($converterId)${templateApplied ? ', шаблон имени' : ''}',
  );
  context.progress(0.05, stage: 'Подготовка конвертации');

  final conversion = await _convertOneFile(
    context,
    engines: engines,
    source: source,
    inputExt: inputExt,
    targetFormat: targetFormat,
    route: selected,
    staged: staged,
    targetDir: p.dirname(targetPath),
  );
  final emailPlan = conversion.emailPlan;

  context.cancel.throwIfCancelled();
  await _ensureFileExists(staged, 'конвертация $inputExt → $targetFormat');
  context.progress(0.9, stage: 'Сохранение результата');
  final committedMain = await _commitResult(
    context,
    staged: staged,
    targetPath: targetPath,
  );
  final outputs = <String>[committedMain];
  if (emailPlan != null) {
    final files = emailPlan.files;
    for (var i = 0; i < files.length; i++) {
      context.cancel.throwIfCancelled();
      final savedFile = files[i];
      await _ensureFileExists(savedFile, 'вложение письма');
      final targetAttachment = _uniquePath(
        emailPlan.targetDir,
        p.basenameWithoutExtension(savedFile.path),
        p.extension(savedFile.path),
      );
      outputs.add(
        await _commitResult(
          context,
          staged: savedFile,
          targetPath: targetAttachment,
        ),
      );
      context.progress(
        0.92 + 0.06 * ((i + 1) / files.length),
        stage: 'Вложение ${i + 1}/${files.length}',
      );
    }
    context.log('info', 'Сохранено вложений письма: ${files.length}');
  }
  final indexedDocId = await _indexConvertedOutput(
    context,
    path: committedMain,
    inputExt: inputExt,
    targetFormat: targetFormat,
    converterId: converterId,
  );
  final postOutcome = await _applyPostAction(
    context,
    source: source,
    action: postAction,
  );
  context.progress(1.0, stage: 'Готово');
  final bytesOut = await _totalBytes(outputs);
  return JobOutcome(
    outputs: outputs,
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'input_format': inputExt,
      'output_format': targetFormat,
      'converter': converterId,
      'attachments': ?conversion.emailAttachmentCount,
      'bytes': bytesOut,
      'indexed_doc_id': ?indexedDocId,
      'output_name_template_applied': templateApplied,
      if (templateApplied) 'target_name': p.basename(committedMain),
      'post_action': postOutcome.postAction,
      'post_action_requested': postOutcome.requested,
      'source_action': postOutcome.sourceAction,
      if (postOutcome.error != null) 'post_action_error': postOutcome.error,
      if (postOutcome.movedTo != null) 'archive_path': postOutcome.movedTo,
      ...conversion.metrics,
    },
  );
}

/* ----------------------------------------------------------- convert.zip */

Future<JobOutcome> _convertZip(
  JobRunContext context, {
  required DocumentConvertEngine libreOffice,
  required DocumentConvertEngine pandoc,
  required DocumentConvertEngine djvuLibre,
  required MediaEngine mediaEngine,
  PdfEngine? pdfEngine,
  ImageEngine? imageEngine,
}) async {
  context.cancel.throwIfCancelled();
  final source = await _requireSourceFile(context);
  final inputExt = ConversionRegistry.extensionOfPath(source.path);
  if (inputExt != 'zip') {
    throw EngineException(
      'Ожидается ZIP-архив, а не «${p.basename(source.path)}».',
    );
  }
  final targetRaw = context.stringOption('targetFormat');
  if (targetRaw == null) {
    throw const EngineException('Не указан целевой формат (targetFormat).');
  }
  final targetFormat = ConversionRegistry.normalizeExtension(targetRaw);
  if (targetFormat.isEmpty ||
      !RegExp(r'^[a-z0-9]+(?:\.[a-z0-9]+)*$').hasMatch(targetFormat)) {
    throw EngineException('Некорректный целевой формат «$targetRaw».');
  }
  final engines = _ConvertEngines(
    libreOffice: libreOffice,
    pandoc: pandoc,
    djvuLibre: djvuLibre,
    mediaEngine: mediaEngine,
    pdfEngine: pdfEngine,
    imageEngine: imageEngine,
  );
  context.log(
    'info',
    'Конвертация ZIP-архива ${p.basename(source.path)} → $targetFormat',
  );
  context.progress(0.05, stage: 'Чтение ZIP-архива');
  final inputBytes = await _readBytes(source, 'ZIP-архив');
  final bytesIn = inputBytes.length;
  final List<ZipConvertEntry> entries;
  try {
    entries = readZipConversionEntries(inputBytes);
  } on ZipConvertException catch (error) {
    throw EngineException(error.message, cause: error);
  }
  context.log('info', 'Файлов в ZIP-архиве: ${entries.length}');

  final outputDir = context.stringOption('outputDir');
  final baseName = p.basenameWithoutExtension(source.path).trim();
  final targetZipPath = makeUniqueOutputPath(
    p.join(
      outputDir != null && outputDir.trim().isNotEmpty
          ? Directory(outputDir.trim()).absolute.path
          : p.dirname(source.absolute.path),
      '${baseName.isEmpty ? 'archive' : baseName}_converted.zip',
    ),
    sourcePath: source.path,
  );
  final stagedZip = File(
    context.workspace.resolveInside(
      context.workspace.outputDir,
      'converted.zip',
    ),
  );
  await stagedZip.parent.create(recursive: true);

  final convertedEntries = <ZipConvertEntry>[];
  final skippedFiles = <String>[];
  final failedFiles = <String>[];
  var converted = 0;

  for (var index = 0; index < entries.length; index++) {
    context.cancel.throwIfCancelled();
    final entry = entries[index];
    final entryName = entry.path;
    final entryBase = p.posix.basename(entryName);
    context.progress(
      0.1 + 0.7 * (index / entries.length),
      stage: 'Файл ${index + 1}/${entries.length}: $entryBase',
    );
    final entryExt = ConversionRegistry.extensionOfPath(entryName);
    if (entryExt.isEmpty ||
        ConversionRegistry.routesFor(entryExt, targetFormat).isEmpty) {
      skippedFiles.add(entryName);
      context.log(
        'info',
        'Пропущен $entryName: формат «${entryExt.isEmpty ? '?' : entryExt}» '
            'не конвертируется в $targetFormat.',
      );
      continue;
    }
    final rawBaseName = p.posix.basename(entryName);
    final safeBaseName = sanitizeTemplateSegment(rawBaseName);
    final entrySource = File(
      context.workspace.resolveInside(
        context.workspace.workDir,
        p.join(
          'zip_source',
          '$index',
          safeBaseName.isEmpty ? 'entry_$index.$entryExt' : safeBaseName,
        ),
      ),
    );
    await entrySource.parent.create(recursive: true);
    await entrySource.writeAsBytes(entry.bytes, flush: true);
    final stagedEntry = File(
      context.workspace.resolveInside(
        context.workspace.outputDir,
        p.join('zip_out', 'entry_$index.$targetFormat'),
      ),
    );
    await stagedEntry.parent.create(recursive: true);
    final nestedInput =
        <String, Object?>{
            ...context.input,
            'source': entrySource.path,
            'targetFormat': targetFormat,
            'extractAttachments': false,
            'postAction': 'None',
          }
          ..remove('outputDir')
          ..remove('outputFileNameTemplate')
          ..remove('outputNumberIndex')
          ..remove('outputNumberMax');
    final nestedContext = JobRunContext(
      jobId: context.jobId,
      kind: 'convert.file',
      input: nestedInput,
      workspace: context.workspace,
      cancel: context.cancel,
      database: context.database,
      tempFileManager: context.tempFileManager,
      offload: context.offload,
      pipelineId: context.pipelineId,
      onProgress: (fraction, {stage}) {},
      onLog: context.log,
    );
    try {
      final route = _selectConversionRoute(
        inputExt: entryExt,
        targetFormat: targetFormat,
        engines: engines,
      );
      await _convertOneFile(
        nestedContext,
        engines: engines,
        source: entrySource,
        inputExt: entryExt,
        targetFormat: targetFormat,
        route: route,
        staged: stagedEntry,
        targetDir: p.dirname(source.path),
      );
      await _ensureFileExists(stagedEntry, 'конвертация $entryName');
      final outBytes = await stagedEntry.readAsBytes();
      if (outBytes.isEmpty) {
        throw const EngineException('Результат конвертации пуст.');
      }
      convertedEntries.add(
        ZipConvertEntry(
          path: addExtensionToZipPath(entryName, targetFormat),
          bytes: outBytes,
        ),
      );
      converted++;
    } on CancelledException {
      rethrow;
    } on Object catch (error) {
      final message = error is AppException ? error.message : '$error';
      failedFiles.add('$entryName: $message');
      context.log('warn', 'Не удалось конвертировать $entryName: $message');
    }
  }

  if (converted == 0) {
    throw EngineException(
      'Не удалось конвертировать ни один файл из ZIP-архива в '
      '«$targetFormat» (пропущено ${skippedFiles.length}, ошибок '
      '${failedFiles.length}${failedFiles.isEmpty ? '' : ': ${failedFiles.take(3).join('; ')}'}).',
    );
  }
  context.cancel.throwIfCancelled();
  context.progress(0.86, stage: 'Сборка ZIP-архива');
  final zipBytes = buildZipBytes(convertedEntries);
  await stagedZip.writeAsBytes(zipBytes, flush: true);
  context.cancel.throwIfCancelled();
  context.progress(0.93, stage: 'Сохранение результата');
  final committed = await _commitResult(
    context,
    staged: stagedZip,
    targetPath: targetZipPath,
  );
  context.progress(1.0, stage: 'Готово');
  final bytesOut = await File(committed).length();
  context.log(
    'info',
    'ZIP-архив готов: конвертировано $converted, пропущено '
        '${skippedFiles.length}, ошибок ${failedFiles.length}.',
  );
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'input_format': 'zip',
      'output_format': 'zip',
      'target_format': targetFormat,
      'entries': entries.length,
      'converted': converted,
      'skipped': skippedFiles.length,
      'failed': failedFiles.length,
      'zip_bytes': bytesOut,
      if (skippedFiles.isNotEmpty) 'skipped_files': skippedFiles,
      if (failedFiles.isNotEmpty) 'failed_files': failedFiles,
    },
  );
}

class _SingleConversionResult {
  const _SingleConversionResult({
    this.emailPlan,
    this.emailAttachmentCount,
    this.metrics = const <String, Object?>{},
  });

  final _EmailAttachmentPlan? emailPlan;
  final int? emailAttachmentCount;
  final Map<String, Object?> metrics;
}

/// Конвертирует один файл в промежуточный [staged] без коммита и
/// пост-действий. Используется заданиями `convert.file` и `convert.zip`.
Future<_SingleConversionResult> _convertOneFile(
  JobRunContext context, {
  required _ConvertEngines engines,
  required File source,
  required String inputExt,
  required String targetFormat,
  required ConversionRoute route,
  required File staged,
  required String targetDir,
}) async {
  final converterId = route.converterId;
  final libreOffice = engines.libreOffice;
  final pandoc = engines.pandoc;
  final djvuLibre = engines.djvuLibre;
  final mediaEngine = engines.mediaEngine;
  final pdfEngine = engines.pdfEngine;
  final imageEngine = engines.imageEngine;
  _EmailAttachmentPlan? emailPlan;
  int? emailAttachmentCount;
  Map<String, Object?> mediaMetrics = const <String, Object?>{};
  Map<String, Object?> imageMetrics = const <String, Object?>{};

  if (converterId == ConverterIds.libreOffice) {
    await libreOffice.convert(
      source,
      staged,
      targetFormat: targetFormat,
      sourceFormat: inputExt,
      cancel: context.cancel,
      onProgress: (fraction, stage) => _mapEngineProgress(
        context,
        fraction,
        stage,
        start: 0.1,
        end: 0.85,
        fallbackStage: 'Конвертация LibreOffice',
      ),
    );
  } else if (converterId == ConverterIds.pandoc) {
    await pandoc.convert(
      source,
      staged,
      targetFormat: targetFormat,
      sourceFormat: inputExt,
      cancel: context.cancel,
      onProgress: (fraction, stage) => _mapEngineProgress(
        context,
        fraction,
        stage,
        start: 0.1,
        end: 0.85,
        fallbackStage: 'Конвертация Pandoc',
      ),
    );
  } else if (converterId == ConverterIds.djvuLibre) {
    await djvuLibre.convert(
      source,
      staged,
      targetFormat: targetFormat,
      sourceFormat: inputExt,
      cancel: context.cancel,
      onProgress: (fraction, stage) => _mapEngineProgress(
        context,
        fraction,
        stage,
        start: 0.1,
        end: 0.85,
        fallbackStage: 'Конвертация DjVuLibre',
      ),
    );
  } else if (converterId == ConverterIds.pdfText) {
    final engine = pdfEngine;
    if (engine == null || !engine.isInstalled) {
      throw const EngineException('PDF-движок недоступен (не установлен).');
    }
    final password = context.stringOption('password');
    context.progress(0.1, stage: 'Извлечение текста PDF');
    final rawText = await engine.extractText(
      source,
      password: password,
      cancel: context.cancel,
    );
    context.cancel.throwIfCancelled();
    if (!PdfTextExport.hasText(rawText)) {
      throw const EngineException(PdfTextExport.noTextLayerMessage);
    }
    final pages = PdfTextExport.pagesOf(rawText);
    final totalChars = pages.fold<int>(0, (sum, page) => sum + page.length);
    context.log(
      'info',
      'PDF-текст: страниц ${pages.length}, символов $totalChars → $targetFormat',
    );
    context.progress(0.6, stage: 'Формирование $targetFormat');
    final rawTitle = p.basenameWithoutExtension(source.path).trim();
    final title = rawTitle.isEmpty ? 'Документ' : rawTitle;
    final List<int> outputBytes;
    try {
      outputBytes = switch (targetFormat) {
        'txt' => utf8.encode(PdfTextExport.toPlainText(rawText)),
        'md' => utf8.encode(PdfTextExport.toMarkdown(rawText, title: title)),
        'html' => utf8.encode(PdfTextExport.toHtml(rawText, title: title)),
        'docx' => PdfDocumentExport.toDocx(rawText, title: title),
        'epub' => PdfDocumentExport.toEpub(rawText, title: title),
        'xlsx' => PdfDocumentExport.toXlsx(rawText, title: title),
        _ => throw EngineException(
          'PDF-конвертер не поддерживает целевой формат «$targetFormat».',
        ),
      };
    } on PdfDocumentExportException catch (error) {
      throw EngineException(error.message, cause: error);
    }
    await staged.writeAsBytes(outputBytes, flush: true);
    context.progress(0.85, stage: 'Запись результата');
  } else if (converterId == ConverterIds.libreOfficeMarkdown) {
    context.progress(0.2, stage: 'Подготовка конвертации в Markdown');
    final String markdown;
    try {
      final work = Directory(
        context.workspace.resolveInside(context.workspace.workDir, 'office_md'),
      );
      await work.create(recursive: true);
      if (inputExt == 'pptx') {
        markdown = MarkdownConverter.fromPptx(
          await _readBytes(source, 'исходный файл'),
        );
      } else if (inputExt == 'xlsx') {
        markdown = MarkdownConverter.fromXlsx(
          await _readBytes(source, 'исходный файл'),
          sheetName: context.stringOption('sheetName'),
        );
      } else if (inputExt == 'docx') {
        markdown = MarkdownConverter.fromDocx(
          await _readBytes(source, 'исходный файл'),
        );
      } else if (inputExt == 'html') {
        markdown = MarkdownConverter.fromHtml(
          utf8.decode(
            await _readBytes(source, 'исходный файл'),
            allowMalformed: true,
          ),
        );
      } else if (inputExt == 'txt') {
        markdown = MarkdownConverter.fromPlainText(
          utf8.decode(
            await _readBytes(source, 'исходный файл'),
            allowMalformed: true,
          ),
        );
      } else if (_presentationInputExtensions.contains(inputExt)) {
        final intermediate = File(p.join(work.path, 'intermediate.pptx'));
        await libreOffice.convert(
          source,
          intermediate,
          targetFormat: 'pptx',
          sourceFormat: inputExt,
          cancel: context.cancel,
          onProgress: (fraction, stage) => _mapEngineProgress(
            context,
            fraction,
            stage,
            start: 0.25,
            end: 0.7,
            fallbackStage: 'Конвертация LibreOffice',
          ),
        );
        markdown = MarkdownConverter.fromPptx(await intermediate.readAsBytes());
      } else if (_spreadsheetInputExtensions.contains(inputExt)) {
        final intermediate = File(p.join(work.path, 'intermediate.xlsx'));
        await libreOffice.convert(
          source,
          intermediate,
          targetFormat: 'xlsx',
          sourceFormat: inputExt,
          cancel: context.cancel,
          onProgress: (fraction, stage) => _mapEngineProgress(
            context,
            fraction,
            stage,
            start: 0.25,
            end: 0.7,
            fallbackStage: 'Конвертация LibreOffice',
          ),
        );
        markdown = MarkdownConverter.fromXlsx(
          await intermediate.readAsBytes(),
          sheetName: context.stringOption('sheetName'),
        );
      } else {
        final intermediate = File(p.join(work.path, 'intermediate.html'));
        await libreOffice.convert(
          source,
          intermediate,
          targetFormat: 'html',
          sourceFormat: inputExt,
          cancel: context.cancel,
          onProgress: (fraction, stage) => _mapEngineProgress(
            context,
            fraction,
            stage,
            start: 0.25,
            end: 0.7,
            fallbackStage: 'Конвертация LibreOffice',
          ),
        );
        markdown = MarkdownConverter.fromHtml(
          utf8.decode(await intermediate.readAsBytes(), allowMalformed: true),
        );
      }
    } on MarkdownException catch (error) {
      throw EngineException(error.message, cause: error);
    }
    final bytes = utf8.encode(markdown);
    if (bytes.isEmpty) {
      throw const EngineException(
        'Конвертация в Markdown завершилась без результата.',
      );
    }
    await staged.writeAsBytes(bytes, flush: true);
  } else if (converterId == ConverterIds.markdown) {
    context.progress(0.2, stage: 'Конвертация Markdown');
    final Uint8List outputBytes;
    try {
      if (targetFormat == 'md') {
        final inputBytes = await _readBytes(source, 'исходный файл');
        final sheetName = context.stringOption('sheetName');
        final markdown = switch (inputExt) {
          'html' => MarkdownConverter.fromHtml(
            utf8.decode(inputBytes, allowMalformed: true),
          ),
          'docx' => MarkdownConverter.fromDocx(inputBytes),
          'pptx' => MarkdownConverter.fromPptx(inputBytes),
          'xlsx' => MarkdownConverter.fromXlsx(
            inputBytes,
            sheetName: sheetName,
          ),
          'csv' || 'tsv' => MarkdownConverter.fromDelimited(
            inputBytes,
            inputExt == 'csv' ? StructuredFormat.csv : StructuredFormat.tsv,
          ),
          'json' || 'yaml' || 'xml' => MarkdownConverter.fromStructured(
            inputBytes,
            StructuredFormat.parse(inputExt),
          ),
          'txt' => MarkdownConverter.fromPlainText(
            utf8.decode(inputBytes, allowMalformed: true),
          ),
          _ => throw EngineException(
            'Markdown-конвертер не поддерживает входной формат «$inputExt».',
          ),
        };
        outputBytes = Uint8List.fromList(utf8.encode(markdown));
      } else {
        final markdown = utf8.decode(
          await _readBytes(source, 'исходный файл'),
          allowMalformed: true,
        );
        final rawTitle = p.basenameWithoutExtension(source.path).trim();
        final title = rawTitle.isEmpty ? 'Документ' : rawTitle;
        outputBytes = switch (targetFormat) {
          'html' => Uint8List.fromList(
            utf8.encode(
              MarkdownConverter.toHtmlDocument(markdown, title: title),
            ),
          ),
          'txt' => Uint8List.fromList(
            utf8.encode(MarkdownConverter.toPlainText(markdown)),
          ),
          'pdf' => await MarkdownConverter.toPdf(markdown, title: title),
          'docx' => MarkdownConverter.toDocx(markdown, title: title),
          'pptx' => MarkdownConverter.toPptx(markdown, title: title),
          'epub' => MarkdownConverter.toEpub(markdown, title: title),
          'fb2' => MarkdownConverter.toFb2(markdown, title: title),
          'xlsx' => MarkdownConverter.toXlsx(markdown),
          'csv' => MarkdownConverter.toDelimited(markdown, tsv: false),
          'tsv' => MarkdownConverter.toDelimited(markdown, tsv: true),
          _ => throw EngineException(
            'Markdown-конвертер не поддерживает целевой формат «$targetFormat».',
          ),
        };
      }
    } on MarkdownException catch (error) {
      throw EngineException(error.message, cause: error);
    } on StructuredDataException catch (error) {
      throw EngineException(error.message, cause: error);
    }
    if (outputBytes.isEmpty) {
      throw const EngineException('Результат конвертации пуст.');
    }
    context.cancel.throwIfCancelled();
    context.progress(0.75, stage: 'Сохранение результата');
    await staged.writeAsBytes(outputBytes, flush: true);
  } else if (converterId == ConverterIds.book) {
    context.progress(0.2, stage: 'Чтение книги');
    final inputBytes = await _readBytes(source, 'исходный файл');
    try {
      if (targetFormat == 'md' ||
          targetFormat == 'txt' ||
          targetFormat == 'html') {
        final markdownOrText = await OffloadTasks.booksConvert(
          context.offload,
          bytes: inputBytes,
          format: inputExt,
          sourceName: p.basename(source.path),
          target: targetFormat,
          cancel: context.cancel,
        );
        context.cancel.throwIfCancelled();
        context.progress(0.75, stage: 'Сохранение результата');
        await staged.writeAsBytes(utf8.encode(markdownOrText), flush: true);
      } else if (targetFormat == 'pdf') {
        final BookDocument book;
        if (inputExt == 'epub') {
          book = EpubReader.readBytes(
            inputBytes,
            sourceName: p.basename(source.path),
          );
        } else if (inputExt == 'fb2') {
          book = Fb2Reader.readBytes(
            inputBytes,
            sourceName: p.basename(source.path),
          );
        } else if (inputExt == 'mobi' ||
            inputExt == 'azw3' ||
            inputExt == 'azw' ||
            inputExt == 'prc') {
          book = MobiReader.readBytes(
            inputBytes,
            sourceName: p.basename(source.path),
          );
        } else {
          throw EngineException(
            'Книжный конвертер не поддерживает входной формат «$inputExt».',
          );
        }
        context.cancel.throwIfCancelled();
        context.progress(0.55, stage: 'Формирование PDF');
        final pdfBytes = await BookPdfWriter().build(book, title: book.title);
        await staged.writeAsBytes(pdfBytes, flush: true);
      } else {
        throw EngineException(
          'Книжный конвертер не поддерживает целевой формат «$targetFormat».',
        );
      }
    } on BookFormatException catch (error) {
      throw EngineException(error.message, cause: error);
    }
  } else if (converterId == ConverterIds.ffmpeg) {
    if (!mediaEngine.isInstalled) {
      throw const EngineException('FFmpeg недоступен (не установлен).');
    }
    final spec = MediaTargetSpec.parse(staged);
    final params = _readMediaConvertParams(context, spec);
    mediaMetrics = params.toMetrics();
    context.log(
      'info',
      'Параметры FFmpeg: видео ${params.videoCodec ?? 'по умолчанию'}'
          '${params.copyVideo ? ' (копирование)' : ''}, '
          'аудио ${params.audioCodec ?? 'по умолчанию'}'
          '${params.copyAudio ? ' (копирование)' : ''}'
          '${params.crf == null ? '' : ', CRF ${params.crf}'}'
          '${params.preset == null ? '' : ', пресет ${params.preset}'}'
          '${params.frameRate == null ? '' : ', кадров/с ${formatMediaNumber(params.frameRate!)}'}'
          '${params.sampleRate == null ? '' : ', Гц ${params.sampleRate}'}'
          '${params.width == null && params.height == null ? '' : ', масштаб ${params.width ?? 'авто'}×${params.height ?? 'авто'}'}',
    );
    final MediaConvertTuningSupport? tunedEngine =
        mediaEngine is MediaConvertTuningSupport
        ? mediaEngine as MediaConvertTuningSupport
        : null;
    if ((params.frameRate != null || params.sampleRate != null) &&
        tunedEngine == null) {
      throw const EngineException(
        'Медиа-движок не поддерживает параметры frameRate/sampleRate.',
      );
    }
    context.progress(0.1, stage: 'Конвертация медиа');
    if (tunedEngine != null) {
      await tunedEngine.convertWithTuning(
        source,
        staged,
        videoCodec: params.videoCodec,
        audioCodec: params.audioCodec,
        crf: params.crf,
        preset: params.preset,
        audioBitrateKbps: params.audioBitrateKbps,
        width: params.width,
        height: params.height,
        copyVideo: params.copyVideo,
        copyAudio: params.copyAudio,
        start: params.start,
        duration: params.duration,
        fastStart: params.fastStart,
        frameRate: params.frameRate,
        sampleRate: params.sampleRate,
        cancel: context.cancel,
        onProgress: (fraction, stage) => _mapEngineProgress(
          context,
          fraction,
          stage,
          start: 0.1,
          end: 0.85,
          fallbackStage: 'Конвертация медиа',
        ),
      );
    } else {
      await mediaEngine.convert(
        source,
        staged,
        videoCodec: params.videoCodec,
        audioCodec: params.audioCodec,
        crf: params.crf,
        preset: params.preset,
        audioBitrateKbps: params.audioBitrateKbps,
        width: params.width,
        height: params.height,
        copyVideo: params.copyVideo,
        copyAudio: params.copyAudio,
        start: params.start,
        duration: params.duration,
        fastStart: params.fastStart,
        cancel: context.cancel,
        onProgress: (fraction, stage) => _mapEngineProgress(
          context,
          fraction,
          stage,
          start: 0.1,
          end: 0.85,
          fallbackStage: 'Конвертация медиа',
        ),
      );
    }
  } else if (converterId == ConverterIds.image) {
    final engine = imageEngine;
    if (engine == null || !engine.isInstalled) {
      throw const EngineException(
        'Движок изображений недоступен (не установлен).',
      );
    }
    if (!engine.supportedInputExtensions.contains(inputExt)) {
      throw EngineException(
        'Движок изображений не поддерживает входной формат «$inputExt».',
      );
    }
    if (!engine.canEncode(targetFormat)) {
      throw EngineException(
        'Движок изображений не поддерживает формат «$targetFormat».',
      );
    }
    final quality = _optionalStrictInt(context, 'quality');
    if (quality != null && (quality < 1 || quality > 100)) {
      throw const EngineException('Качество должно быть в диапазоне 1–100.');
    }
    final maxWidth =
        _optionalStrictInt(context, 'maxWidth') ??
        _optionalStrictInt(context, 'width');
    final maxHeight =
        _optionalStrictInt(context, 'maxHeight') ??
        _optionalStrictInt(context, 'height');
    if (maxWidth != null && maxWidth <= 0) {
      throw const EngineException('Ширина должна быть больше нуля.');
    }
    if (maxHeight != null && maxHeight <= 0) {
      throw const EngineException('Высота должна быть больше нуля.');
    }
    final stripMetadata =
        context.boolOption('stripMetadata') || context.boolOption('strip');
    final grayscale = context.boolOption('grayscale');
    final autoOrient = context.boolOption('autoOrient', fallback: true);
    context.log(
      'info',
      'Конвертация изображения ${p.basename(source.path)}: '
          '$inputExt → $targetFormat'
          '${quality == null ? '' : ', качество $quality'}'
          '${maxWidth == null && maxHeight == null ? '' : ', размер до ${maxWidth ?? 'авто'}×${maxHeight ?? 'авто'}'}',
    );
    context.progress(0.2, stage: 'Подготовка изображения');
    await engine.convert(
      source,
      staged,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
      quality: quality,
      stripMetadata: stripMetadata,
      autoOrient: autoOrient,
      grayscale: grayscale,
      cancel: context.cancel,
    );
    context.cancel.throwIfCancelled();
    context.progress(0.85, stage: 'Запись результата');
    imageMetrics = <String, Object?>{
      'quality': quality,
      'max_width': maxWidth,
      'max_height': maxHeight,
      'strip_metadata': stripMetadata,
      'grayscale': grayscale,
      'auto_orient': autoOrient,
    };
  } else if (converterId == ConverterIds.data) {
    context.progress(0.2, stage: 'Разбор $inputExt');
    final Uint8List outputBytes;
    try {
      final from = StructuredFormat.fromExtension(inputExt);
      final to = StructuredFormat.fromExtension(targetFormat);
      final inputBytes = await _readBytes(source, 'исходный файл');
      outputBytes = await OffloadTasks.structuredConvert(
        context.offload,
        bytes: inputBytes,
        from: from,
        to: to,
        sheetName: context.stringOption('sheetName'),
        allSheets: context.boolOption('allSheets'),
        cancel: context.cancel,
      );
    } on StructuredDataException catch (error) {
      throw EngineException(error.message, cause: error);
    }
    context.cancel.throwIfCancelled();
    context.progress(0.7, stage: 'Сохранение результата');
    await staged.writeAsBytes(outputBytes, flush: true);
  } else if (converterId == ConverterIds.email) {
    context.progress(0.2, stage: 'Разбор письма');
    final inputBytes = await _readBytes(source, 'файл письма');
    final EmailMessage message;
    if (inputExt != 'eml' && inputExt != 'msg') {
      throw EngineException(
        'Почтовый конвертер не поддерживает входной формат «$inputExt».',
      );
    }
    try {
      message = await OffloadTasks.emailParse(
        context.offload,
        bytes: inputBytes,
        format: inputExt,
        cancel: context.cancel,
      );
    } on EmailParseException catch (error) {
      throw EngineException(error.message, cause: error);
    } on MsgParseException catch (error) {
      throw EngineException(error.message, cause: error);
    }
    context.cancel.throwIfCancelled();
    emailAttachmentCount = message.attachments.length;
    context.progress(0.45, stage: 'Формирование $targetFormat');
    final List<int> mainBytes;
    if (targetFormat == 'pdf') {
      mainBytes = await buildEmailPdf(message, title: message.subject);
    } else if (targetFormat == 'html') {
      mainBytes = utf8.encode(
        EmailHtmlBuilder.build(message, title: message.subject),
      );
    } else if (targetFormat == 'txt') {
      final textBody = message.textBody;
      final text = (textBody != null && textBody.trim().isNotEmpty)
          ? textBody
          : EmailHtmlParser.toPlainText(message.htmlBody ?? '');
      mainBytes = utf8.encode(text);
    } else if (targetFormat == 'md') {
      try {
        mainBytes = utf8.encode(MarkdownConverter.fromEmail(message));
      } on MarkdownException catch (error) {
        throw EngineException(error.message, cause: error);
      }
    } else {
      throw EngineException(
        'Почтовый конвертер не поддерживает целевой формат «$targetFormat».',
      );
    }
    await staged.writeAsBytes(mainBytes, flush: true);
    final extractAttachments = context.boolOption(
      'extractAttachments',
      fallback: true,
    );
    if (extractAttachments && message.attachments.isNotEmpty) {
      context.progress(0.7, stage: 'Сохранение вложений');
      final attachmentsWork = Directory(
        context.workspace.resolveInside(
          context.workspace.workDir,
          'attachments',
        ),
      );
      final List<File> saved;
      try {
        await attachmentsWork.create(recursive: true);
        saved = await message.saveAttachments(attachmentsWork);
      } on FileSystemException catch (error) {
        throw EngineException(
          'Не удалось сохранить вложения письма: ${error.message}',
          cause: error,
        );
      }
      final attachmentsDir = p.join(
        targetDir,
        '${p.basenameWithoutExtension(source.path)}_attachments',
      );
      emailPlan = _EmailAttachmentPlan(files: saved, targetDir: attachmentsDir);
    }
  } else if (converterId == ConverterIds.imagePdf) {
    context.progress(0.2, stage: 'Чтение изображения');
    final inputBytes = await _readBytes(source, 'исходный файл');
    context.cancel.throwIfCancelled();
    context.progress(0.55, stage: 'Формирование PDF');
    final Uint8List pdfBytes;
    try {
      pdfBytes = await OffloadTasks.imagePdf(
        context.offload,
        imageBytes: inputBytes,
        title: p.basename(source.path),
        cancel: context.cancel,
      );
    } on ImagePdfException catch (error) {
      throw EngineException(error.message, cause: error);
    }
    await staged.writeAsBytes(pdfBytes, flush: true);
  } else if (converterId == ConverterIds.vcard ||
      converterId == ConverterIds.ics) {
    context.progress(0.2, stage: 'Разбор ${inputExt.toUpperCase()}');
    final inputBytes = await _readBytes(source, 'исходный файл');
    final List<Map<String, String>> rows;
    try {
      rows = converterId == ConverterIds.vcard
          ? VcfParser.parseBytes(inputBytes)
          : IcsParser.parseBytes(inputBytes);
    } on VCardParseException catch (error) {
      throw EngineException(error.message, cause: error);
    } on IcsParseException catch (error) {
      throw EngineException(error.message, cause: error);
    }
    context.cancel.throwIfCancelled();
    context.progress(0.6, stage: 'Формирование $targetFormat');
    final Uint8List outputBytes;
    if (targetFormat == 'csv') {
      outputBytes = converterId == ConverterIds.vcard
          ? VcfParser.toCsv(rows)
          : IcsParser.toCsv(rows);
    } else if (targetFormat == 'xlsx') {
      outputBytes = converterId == ConverterIds.vcard
          ? VcfParser.toXlsxBytes(rows)
          : IcsParser.toXlsxBytes(rows);
    } else {
      throw EngineException(
        'Конвертер «$converterId» не поддерживает целевой формат «$targetFormat».',
      );
    }
    await staged.writeAsBytes(outputBytes, flush: true);
  } else {
    throw EngineException('Конвертер «$converterId» не поддерживается.');
  }

  return _SingleConversionResult(
    emailPlan: emailPlan,
    emailAttachmentCount: emailAttachmentCount,
    metrics: <String, Object?>{...mediaMetrics, ...imageMetrics},
  );
}

const Set<String> _ftsIndexedTargetFormats = <String>{
  'txt',
  'md',
  'html',
  'csv',
  'tsv',
  'json',
  'yaml',
  'xml',
};

const Set<String> _presentationInputExtensions = <String>{
  'pptx',
  'pptm',
  'ppt',
  'pps',
  'ppsx',
  'odp',
  'otp',
};

const Set<String> _spreadsheetInputExtensions = <String>{
  'xlsx',
  'xlsm',
  'xls',
  'ods',
  'ots',
  'csv',
  'tsv',
};

/// Автоматически индексирует текстовый результат конвертации в FTS5
/// (SPEC Этап 4: поиск по документам, прошедшим OCR, конвертер или PDF-студию).
Future<int?> _indexConvertedOutput(
  JobRunContext context, {
  required String path,
  required String inputExt,
  required String targetFormat,
  required String converterId,
}) async {
  if (!_ftsIndexedTargetFormats.contains(targetFormat)) return null;
  try {
    final file = File(path);
    if (!await file.exists()) return null;
    const maxIndexBytes = 5 * 1024 * 1024;
    if (await file.length() > maxIndexBytes) {
      context.log(
        'warn',
        'Результат больше ${maxIndexBytes ~/ (1024 * 1024)} МБ — '
            'автоиндексация FTS5 пропущена.',
      );
      return null;
    }
    final bytes = await file.readAsBytes();
    var text = utf8.decode(bytes, allowMalformed: true).trim();
    if (targetFormat == 'html') {
      text = EmailHtmlParser.toPlainText(text).trim();
    }
    if (text.isEmpty) return null;
    final sha = await context.tempFileManager.sha256OfFile(file);
    final docId = await context.database.upsertOcrDocument(
      path: path,
      text: text,
      sha256: sha,
      title: p.basename(path),
      engine: 'convert:$converterId',
      language: inputExt,
    );
    context.log('info', 'Результат проиндексирован в FTS5: документ #$docId');
    return docId;
  } on Object catch (error) {
    context.log('warn', 'Не удалось проиндексировать результат в FTS5: $error');
    return null;
  }
}

/* --------------------------------------------------------- text.encoding */

String _encodingSuffix(TextEncodingKind kind) => switch (kind) {
  TextEncodingKind.utf8 => 'utf8',
  TextEncodingKind.utf8Bom => 'utf8bom',
  TextEncodingKind.utf16Le => 'utf16le',
  TextEncodingKind.utf16Be => 'utf16be',
  TextEncodingKind.windows1251 => 'cp1251',
  TextEncodingKind.cp866 => 'cp866',
  TextEncodingKind.koi8r => 'koi8r',
  TextEncodingKind.iso88595 => 'iso88595',
};

Future<JobOutcome> _textEncoding(JobRunContext context) async {
  context.cancel.throwIfCancelled();
  final source = await _requireSourceFile(context);
  final bytesIn = await source.length();
  final targetRaw = context.stringOption('targetEncoding');
  if (targetRaw == null) {
    throw const EngineException(
      'Не указана целевая кодировка (targetEncoding).',
    );
  }
  final TextEncodingKind targetKind;
  try {
    targetKind = TextEncodingKind.parse(targetRaw);
  } on TextEncodingException catch (error) {
    throw EngineException(error.message, cause: error);
  }
  final sourceRaw = context.stringOption('sourceEncoding');
  TextEncodingKind? sourceKind;
  if (sourceRaw != null && sourceRaw.toLowerCase() != 'auto') {
    try {
      sourceKind = TextEncodingKind.parse(sourceRaw);
    } on TextEncodingException catch (error) {
      throw EngineException(error.message, cause: error);
    }
  }
  final lineEndingRaw = (context.stringOption('lineEnding') ?? 'keep')
      .toLowerCase();
  final LineEnding? lineEnding = switch (lineEndingRaw) {
    'keep' => null,
    'lf' => LineEnding.lf,
    'crlf' => LineEnding.crlf,
    _ => throw EngineException(
      'Неизвестный режим окончаний строк «$lineEndingRaw» '
      '(допустимо: keep, lf, crlf).',
    ),
  };
  final strict = context.boolOption('strict');
  context.log(
    'info',
    'Перекодировка ${p.basename(source.path)}: '
        '${sourceKind?.id ?? 'авто'} → ${targetKind.id}'
        '${lineEnding == null ? '' : ', окончания строк: ${lineEnding.name}'}',
  );
  context.progress(0.1, stage: 'Подготовка перекодировки');
  final inputBytes = await _readBytes(source, 'исходный файл');
  context.progress(0.2, stage: 'Определение кодировки');
  final String text;
  final TextEncodingKind detected;
  try {
    final decoded = decodeBytes(inputBytes, encoding: sourceKind);
    text = decoded.text;
    detected = decoded.encoding;
  } on TextEncodingException catch (error) {
    throw EngineException(error.message, cause: error);
  }
  final normalized = lineEnding == null
      ? text
      : normalizeLineEndings(text, ending: lineEnding);
  context.progress(0.55, stage: 'Кодирование ${targetKind.displayName}');
  final List<int> encoded;
  try {
    encoded = encodeText(normalized, targetKind, strict: strict);
  } on TextEncodingException catch (error) {
    throw EngineException(error.message, cause: error);
  }
  context.cancel.throwIfCancelled();
  final originalExtension = p.extension(source.path);
  final extension = originalExtension.isEmpty ? '.txt' : originalExtension;
  final targetPath = planOutputPath(
    sourcePath: source.path,
    outputDir: context.stringOption('outputDir'),
    extension: extension,
    suffix: '_${_encodingSuffix(targetKind)}',
  );
  context.progress(0.7, stage: 'Сохранение результата');
  final staged = await _stageBytes(context, 'result$extension', encoded);
  final committed = await _commitResult(
    context,
    staged: staged,
    targetPath: targetPath,
  );
  context.progress(1.0, stage: 'Готово');
  final bytesOut = await File(committed).length();
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'detected_encoding': detected.id,
      'target_encoding': targetKind.id,
      'line_ending': lineEnding?.name ?? 'keep',
      'strict': strict,
      'bytes_in': bytesIn,
      'bytes_out': bytesOut,
    },
  );
}
