import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../../core/error/app_exception.dart';
import '../../core/extract/metadata_writer.dart';
import '../../core/extract/requisites_extractor.dart';
import '../../core/io/output_planner.dart';
import '../../core/jobs/job_queue.dart';
import '../../core/markdown/markdown_converter.dart';
import '../../core/ocr/csv_writer.dart';
import '../../core/ocr/markdown_writer.dart';
import '../../core/ocr/ocr_models.dart';
import '../../core/ocr/ocr_regions.dart';
import '../../core/ocr/searchable_pdf_builder.dart';
import '../../core/ocr/table_extractor.dart';
import '../../core/ocr/text_layout.dart';
import '../../core/ocr/xlsx_writer.dart';
import '../../core/process/cancellation.dart';
import '../../core/search/ocr_models.dart';
import '../../engines/image/image_engine.dart';
import '../../engines/ocr/ocr_engine.dart';
import '../../engines/pdf/pdf_engine.dart';

/// Регистрирует обработчики заданий OCR в общей очереди.
///
/// Поддерживаемые задания:
/// * `ocr.recognize` — распознавание изображения/PDF в TXT + Markdown,
///   опционально DOCX (`docx: true`), `.omniforge.json` и индексация FTS5;
/// * `ocr.searchablePdf` — сборка PDF с невидимым текстовым слоем;
/// * `ocr.tables` — извлечение таблиц в XLSX (все таблицы) и CSV;
/// * `ocr.requisites` — извлечение реквизитов в `.omniforge.json`.
///
/// Исходные файлы только читаются. Результаты пишутся в `.omniforge/temp/<job>/`,
/// проверяются по SHA-256 и атомарно переносятся в целевой каталог.
void registerOcrJobHandlers(
  JobQueueService queue, {
  required OcrEngine ocrEngine,
  required PdfEngine pdfEngine,
  required ImageEngine imageEngine,
}) {
  queue.registerHandler(
    'ocr.recognize',
    (context) => _recognize(context, ocrEngine, pdfEngine, imageEngine),
  );
  queue.registerHandler(
    'ocr.searchablePdf',
    (context) => _searchablePdf(context, ocrEngine, pdfEngine, imageEngine),
  );
  queue.registerHandler(
    'ocr.tables',
    (context) => _tables(context, ocrEngine, pdfEngine, imageEngine),
  );
  queue.registerHandler(
    'ocr.requisites',
    (context) => _requisites(context, ocrEngine, pdfEngine, imageEngine),
  );
}

/* --------------------------------------------------------------- параметры */

const List<String> _imageExtensions = <String>[
  'png',
  'jpg',
  'jpeg',
  'webp',
  'bmp',
  'tif',
  'tiff',
  'gif',
];

Future<File> _requireSource(JobRunContext context) async {
  final sourcePath = context.sourcePath;
  if (sourcePath == null) {
    throw const EngineException('Не указан исходный файл для OCR.');
  }
  final file = File(sourcePath);
  if (!await file.exists()) {
    throw EngineException('Исходный файл не найден: $sourcePath');
  }
  if (await FileSystemEntity.isDirectory(sourcePath)) {
    throw EngineException('Ожидается файл, а не каталог: $sourcePath');
  }
  final extension = p.extension(sourcePath).replaceFirst('.', '').toLowerCase();
  if (extension != 'pdf' && !_imageExtensions.contains(extension)) {
    throw EngineException(
      'Формат файла «${extension.isEmpty ? 'без расширения' : '.$extension'}» '
      'не поддерживается OCR (ожидается PDF или изображение: '
      '${_imageExtensions.join(', ')}).',
    );
  }
  return file;
}

bool _isPdf(File file) => p.extension(file.path).toLowerCase() == '.pdf';

OcrLanguage _parseLanguage(String? raw) {
  final value = (raw ?? 'mixed').trim().toLowerCase();
  return switch (value) {
    '' || 'mixed' || 'ru+en' => OcrLanguage.mixed,
    'cyrillic' || 'ru' || 'rus' => OcrLanguage.cyrillic,
    'english' || 'en' || 'lat' => OcrLanguage.english,
    'custom' => OcrLanguage.custom,
    _ => throw EngineException(
      'Неизвестный язык OCR «$raw» '
      '(допустимо: mixed, cyrillic, english, custom).',
    ),
  };
}

String _languageCode(OcrLanguage language) => switch (language) {
  OcrLanguage.cyrillic => 'cyrillic',
  OcrLanguage.english => 'english',
  OcrLanguage.mixed => 'mixed',
  OcrLanguage.custom => 'custom',
};

String _languageName(OcrLanguage language) => switch (language) {
  OcrLanguage.cyrillic => 'ru',
  OcrLanguage.english => 'en',
  OcrLanguage.mixed => 'ru,en',
  OcrLanguage.custom => 'custom',
};

OcrOptions _readOcrOptions(JobRunContext context, OcrLanguage language) {
  final maxSideLen = context.intOption('maxSideLen') ?? 2048;
  if (maxSideLen < 640 || maxSideLen > 4096) {
    throw const EngineException(
      'Максимальная сторона изображения (maxSideLen) должна быть 640…4096 px.',
    );
  }
  final numThread = context.intOption('numThread');
  if (numThread != null && (numThread < 1 || numThread > 16)) {
    throw const EngineException(
      'Число потоков OCR (numThread) должно быть 1…16.',
    );
  }
  final timeoutSeconds = context.intOption('timeoutSeconds') ?? 60;
  if (timeoutSeconds < 1 || timeoutSeconds > 600) {
    throw const EngineException('Таймаут OCR должен быть 1…600 с.');
  }
  final options = OcrOptions(
    language: language,
    maxSideLen: maxSideLen,
    numThread: numThread,
    doAngle: context.boolOption('doAngle'),
    timeout: Duration(seconds: timeoutSeconds),
    customModelPath: context.stringOption('customModel'),
    customKeysPath: context.stringOption('customKeys'),
  );
  options.validate();
  return options;
}

int _readDpi(JobRunContext context) {
  final dpi = context.intOption('dpi') ?? 200;
  if (dpi < 72 || dpi > 600) {
    throw const EngineException('DPI рендера PDF должен быть 72…600.');
  }
  return dpi;
}

OcrTextLayoutMode? _readLayoutMode(JobRunContext context) {
  final raw = context.input['layout'];
  if (raw == null) return null;
  final text = raw.toString().trim();
  if (text.isEmpty) return null;
  if (text.toLowerCase() == OcrTextLayoutMode.autoId) return null;
  final mode = OcrTextLayoutMode.tryParse(text);
  if (mode == null) {
    throw EngineException(
      'Неизвестный режим раскладки текста «$raw» '
      '(допустимо: ${OcrTextLayoutMode.autoId}, '
      '${OcrTextLayoutMode.values.map((mode) => mode.id).join(', ')}).',
    );
  }
  return mode;
}

List<OcrIgnoreRegion> _readIgnoreRegions(JobRunContext context) {
  try {
    return buildOcrIgnoreRegions(
      ignoreRegions: context.input['ignoreRegions'],
      ignoreTopPercent: context.input['ignoreTopPercent'],
      ignoreBottomPercent: context.input['ignoreBottomPercent'],
    );
  } on FormatException catch (error) {
    throw EngineException(error.message);
  }
}

({List<OcrTextBlock> blocks, int ignored}) _applyIgnoreRegions(
  List<OcrTextBlock> blocks,
  List<OcrIgnoreRegion> regions, {
  required double pageWidth,
  required double pageHeight,
}) {
  if (regions.isEmpty) return (blocks: blocks, ignored: 0);
  final kept = <OcrTextBlock>[];
  var ignored = 0;
  for (final block in blocks) {
    if (isBlockIgnored(
      block,
      regions,
      pageWidth: pageWidth,
      pageHeight: pageHeight,
    )) {
      ignored++;
    } else {
      kept.add(block);
    }
  }
  if (ignored == 0) return (blocks: blocks, ignored: 0);
  return (blocks: List<OcrTextBlock>.unmodifiable(kept), ignored: ignored);
}

String _pageTextForMode(
  OcrPageResult pageResult,
  OcrTextLayoutMode? layoutMode,
) {
  return layoutMode == null
      ? TextLayoutEngine.reflow(pageResult)
      : TextLayoutEngine.reflowWithMode(pageResult, layoutMode);
}

/* ------------------------------------------------------------ распознавание */

class _RecognizedPage {
  const _RecognizedPage({
    required this.pageIndex,
    required this.width,
    required this.height,
    required this.widthPt,
    required this.heightPt,
    required this.blocks,
    required this.text,
    required this.confidence,
    required this.durationMs,
    required this.fromTextLayer,
    this.ignoredBlocks = 0,
  });

  final int pageIndex;
  final int width;
  final int height;
  final double widthPt;
  final double heightPt;
  final List<OcrTextBlock> blocks;
  final String text;
  final double? confidence;
  final int durationMs;
  final bool fromTextLayer;
  final int ignoredBlocks;

  OcrPageResult toPageResult() => OcrPageResult(
    width: width,
    height: height,
    blocks: blocks,
    pageIndex: pageIndex,
    durationMs: durationMs,
  );
}

int _ignoredBlocksCount(List<_RecognizedPage> pages) {
  var total = 0;
  for (final page in pages) {
    total += page.ignoredBlocks;
  }
  return total;
}

typedef _PageImageCallback = Future<void> Function(
  _RecognizedPage page,
  img.Image image,
);

double? _averageScore(List<OcrTextBlock> blocks) {
  if (blocks.isEmpty) return null;
  var sum = 0.0;
  var weight = 0;
  for (final block in blocks) {
    final score = block.score.isFinite ? block.score.clamp(0.0, 1.0) : 0.0;
    final length = block.text.trim().runes.length;
    final w = length > 0 ? length : 1;
    sum += score * w;
    weight += w;
  }
  return weight == 0 ? null : sum / weight;
}

double? _documentConfidence(List<_RecognizedPage> pages) {
  var sum = 0.0;
  var count = 0;
  for (final page in pages) {
    final confidence = page.confidence;
    if (confidence != null && confidence.isFinite) {
      sum += confidence;
      count++;
    }
  }
  return count == 0 ? null : sum / count;
}

String _joinPageTexts(List<_RecognizedPage> pages) {
  return pages
      .map((page) => page.text.trim())
      .where((text) => text.isNotEmpty)
      .join('\n\n');
}

List<OcrTextBlock> _allBlocks(List<_RecognizedPage> pages) {
  return <OcrTextBlock>[for (final page in pages) ...page.blocks];
}

OcrDocumentResult _documentResult(
  List<_RecognizedPage> pages,
  OcrEngine engine,
  OcrLanguage language,
) {
  return OcrDocumentResult(
    pages: pages.map((page) => page.toPageResult()).toList(growable: false),
    engineId: engine.id,
    language: _languageCode(language),
  );
}

Future<img.Image> _decodeImage(File file) async {
  if (!await file.exists()) {
    throw EngineException('Изображение не найдено: ${file.path}');
  }
  final bytes = await file.readAsBytes();
  if (bytes.isEmpty) {
    throw EngineException('Файл изображения пуст: ${file.path}');
  }
  final image = img.decodeImage(bytes);
  if (image == null) {
    throw EngineException('Не удалось декодировать изображение: ${file.path}');
  }
  return image;
}

Future<File> _preprocessImage(
  File source,
  Directory workDir,
  String key,
  ImageEngine engine,
  CancellationToken cancel,
) async {
  final deskewed = File(
    '${workDir.path}${Platform.pathSeparator}${key}_deskew.png',
  );
  final binary = File('${workDir.path}${Platform.pathSeparator}${key}_bw.png');
  await deskewed.parent.create(recursive: true);
  await engine.deskew(source, deskewed, cancel: cancel);
  cancel.throwIfCancelled();
  await engine.binarize(deskewed, binary, cancel: cancel);
  cancel.throwIfCancelled();
  return binary;
}

bool _hasMeaningfulText(List<PdfTextLine> lines) {
  final joined = lines
      .map((line) => line.text.trim())
      .where((text) => text.isNotEmpty)
      .join(' ');
  return joined.length >= 20;
}

Future<List<_RecognizedPage>> _recognizeSource(
  JobRunContext context, {
  required File source,
  required OcrEngine ocrEngine,
  required PdfEngine pdfEngine,
  required ImageEngine imageEngine,
  required OcrLanguage language,
  required OcrOptions options,
  required bool preprocess,
  required int dpi,
  required double progressStart,
  required double progressSpan,
  required _PageImageCallback? onPageImage,
  required OcrTextLayoutMode? layoutMode,
  required List<OcrIgnoreRegion> ignoreRegions,
}) async {
  context.cancel.throwIfCancelled();
  final workDir = context.workspace.workDir;
  await workDir.create(recursive: true);
  if (_isPdf(source)) {
    return _recognizePdf(
      context,
      source: source,
      ocrEngine: ocrEngine,
      pdfEngine: pdfEngine,
      imageEngine: imageEngine,
      language: language,
      options: options,
      preprocess: preprocess,
      dpi: dpi,
      progressStart: progressStart,
      progressSpan: progressSpan,
      onPageImage: onPageImage,
      layoutMode: layoutMode,
      ignoreRegions: ignoreRegions,
    );
  }
  final prepared = preprocess
      ? await _preprocessImage(
          source,
          workDir,
          'image',
          imageEngine,
          context.cancel,
        )
      : source;
  context.log(
    'info',
    'OCR ${p.basename(source.path)}: язык ${_languageCode(language)}, '
        'maxSideLen=${options.maxSideLen}${preprocess ? ', предобработка (deskew + бинаризация)' : ''}',
  );
  final result = await ocrEngine.recognizeImage(
    prepared,
    options: options,
    cancel: context.cancel,
    onProgress: (fraction, stage) => context.progress(
      progressStart +
          progressSpan * (fraction.isFinite ? fraction.clamp(0.0, 1.0) : 0.0),
      stage: stage ?? 'OCR',
    ),
  );
  context.cancel.throwIfCancelled();
  final rawBlocks = result.blocks
      .map((block) => block.copyWith(pageIndex: 0))
      .toList(growable: false);
  final filtered = _applyIgnoreRegions(
    rawBlocks,
    ignoreRegions,
    pageWidth: result.width.toDouble(),
    pageHeight: result.height.toDouble(),
  );
  final blocks = filtered.blocks;
  final pageResult = OcrPageResult(
    width: result.width,
    height: result.height,
    blocks: blocks,
    pageIndex: 0,
    durationMs: result.durationMs,
  );
  final page = _RecognizedPage(
    pageIndex: 0,
    width: result.width,
    height: result.height,
    widthPt: result.width * 72 / dpi,
    heightPt: result.height * 72 / dpi,
    blocks: blocks,
    text: _pageTextForMode(pageResult, layoutMode),
    confidence: _averageScore(blocks),
    durationMs: result.durationMs,
    fromTextLayer: false,
    ignoredBlocks: filtered.ignored,
  );
  if (onPageImage != null) {
    final decoded = await _decodeImage(prepared);
    await onPageImage(page, decoded);
  }
  context.progress(progressStart + progressSpan, stage: 'OCR завершён');
  return <_RecognizedPage>[page];
}

Future<List<_RecognizedPage>> _recognizePdf(
  JobRunContext context, {
  required File source,
  required OcrEngine ocrEngine,
  required PdfEngine pdfEngine,
  required ImageEngine imageEngine,
  required OcrLanguage language,
  required OcrOptions options,
  required bool preprocess,
  required int dpi,
  required double progressStart,
  required double progressSpan,
  required _PageImageCallback? onPageImage,
  required OcrTextLayoutMode? layoutMode,
  required List<OcrIgnoreRegion> ignoreRegions,
}) async {
  final password = context.stringOption('password');
  final info = await pdfEngine.info(
    source,
    password: password,
    cancel: context.cancel,
  );
  final pageCount = info.pageCount;
  if (pageCount <= 0) {
    throw EngineException('PDF не содержит страниц: ${source.path}');
  }
  var geoms = const <PdfPageGeometry>[];
  try {
    geoms = await pdfEngine.pageGeometries(
      source,
      password: password,
      cancel: context.cancel,
    );
  } on Object catch (error) {
    context.log('warn', 'Не удалось получить геометрию страниц PDF: $error');
  }
  final linesByPage = <int, List<PdfTextLine>>{};
  try {
    final structured = await pdfEngine.extractStructured(
      source,
      password: password,
      cancel: context.cancel,
    );
    for (final page in structured.pages) {
      linesByPage[page.pageIndex] = page.lines;
    }
  } on Object catch (error) {
    context.log(
      'warn',
      'Текстовый слой PDF недоступен, будет выполнен OCR всех страниц: $error',
    );
  }

  final pages = <_RecognizedPage>[];
  final workDir = context.workspace.workDir;
  var textPages = 0;
  var ocrPages = 0;
  for (var index = 0; index < pageCount; index++) {
    context.cancel.throwIfCancelled();
    final geom = index < geoms.length ? geoms[index] : null;
    final lines = (linesByPage[index] ?? const <PdfTextLine>[])
        .where((line) => line.text.trim().isNotEmpty)
        .toList(growable: false);
    final pageStart = progressStart + progressSpan * (index / pageCount);
    final pageSpan = progressSpan / pageCount;
    context.progress(pageStart, stage: 'Страница ${index + 1}/$pageCount');

    Future<File> renderPng() async {
      final target = File(
        '${workDir.path}${Platform.pathSeparator}page_${index + 1}.png',
      );
      await target.parent.create(recursive: true);
      final rendered = await pdfEngine.renderPage(
        source,
        index,
        target,
        dpi: dpi,
        password: password,
        cancel: context.cancel,
      );
      context.cancel.throwIfCancelled();
      return rendered;
    }

    if (_hasMeaningfulText(lines)) {
      File? pageImageFile;
      img.Image? decoded;
      if (onPageImage != null) {
        pageImageFile = await renderPng();
        decoded = await _decodeImage(pageImageFile);
      }
      final geomWidth = geom?.width ?? 595.28;
      final geomHeight = geom?.height ?? 841.89;
      final width =
          decoded?.width ??
          (geomWidth * dpi / 72).round().clamp(1, 1 << 30).toInt();
      final height =
          decoded?.height ??
          (geomHeight * dpi / 72).round().clamp(1, 1 << 30).toInt();
      final sx = width / geomWidth;
      final sy = height / geomHeight;
      final rawBlocks = lines
          .map(
            (line) => OcrTextBlock(
              text: line.text.trim(),
              left: line.x * sx,
              top: line.y * sy,
              right: (line.x + line.width) * sx,
              bottom: (line.y + line.height) * sy,
              score: 1.0,
              pageIndex: index,
            ),
          )
          .toList(growable: false);
      final filtered = _applyIgnoreRegions(
        rawBlocks,
        ignoreRegions,
        pageWidth: width.toDouble(),
        pageHeight: height.toDouble(),
      );
      final blocks = filtered.blocks;
      final pageResult = OcrPageResult(
        width: width,
        height: height,
        blocks: blocks,
        pageIndex: index,
        durationMs: 0,
      );
      final text = layoutMode == null
          ? blocks.map((block) => block.text).join('\n')
          : _pageTextForMode(pageResult, layoutMode);
      final page = _RecognizedPage(
        pageIndex: index,
        width: width,
        height: height,
        widthPt: geomWidth,
        heightPt: geomHeight,
        blocks: blocks,
        text: text,
        confidence: 1.0,
        durationMs: 0,
        fromTextLayer: true,
        ignoredBlocks: filtered.ignored,
      );
      if (onPageImage != null && decoded != null) {
        await onPageImage(page, decoded);
      }
      pages.add(page);
      textPages++;
      context.progress(pageStart + pageSpan, stage: 'Текстовый слой PDF');
    } else {
      final rendered = await renderPng();
      final prepared = preprocess
          ? await _preprocessImage(
              rendered,
              workDir,
              'page_${index + 1}',
              imageEngine,
              context.cancel,
            )
          : rendered;
      final result = await ocrEngine.recognizeImage(
        prepared,
        options: options,
        cancel: context.cancel,
        onProgress: (fraction, stage) => context.progress(
          pageStart +
              pageSpan * (fraction.isFinite ? fraction.clamp(0.0, 1.0) : 0.0),
          stage: stage ?? 'OCR стр. ${index + 1}',
        ),
      );
      context.cancel.throwIfCancelled();
      img.Image? decoded;
      if (onPageImage != null) {
        decoded = await _decodeImage(prepared);
      }
      final rawBlocks = result.blocks
          .map((block) => block.copyWith(pageIndex: index))
          .toList(growable: false);
      final filtered = _applyIgnoreRegions(
        rawBlocks,
        ignoreRegions,
        pageWidth: result.width.toDouble(),
        pageHeight: result.height.toDouble(),
      );
      final blocks = filtered.blocks;
      final pageResult = OcrPageResult(
        width: result.width,
        height: result.height,
        blocks: blocks,
        pageIndex: index,
        durationMs: result.durationMs,
      );
      final actualWidth = decoded?.width ?? result.width;
      final actualHeight = decoded?.height ?? result.height;
      final geomWidth = geom?.width ?? (actualWidth * 72 / dpi);
      final geomHeight = geom?.height ?? (actualHeight * 72 / dpi);
      final page = _RecognizedPage(
        pageIndex: index,
        width: actualWidth,
        height: actualHeight,
        widthPt: geomWidth,
        heightPt: geomHeight,
        blocks: blocks,
        text: _pageTextForMode(pageResult, layoutMode),
        confidence: _averageScore(blocks),
        durationMs: result.durationMs,
        fromTextLayer: false,
        ignoredBlocks: filtered.ignored,
      );
      if (onPageImage != null && decoded != null) {
        await onPageImage(page, decoded);
      }
      pages.add(page);
      ocrPages++;
      context.progress(
        pageStart + pageSpan,
        stage: 'OCR страница ${index + 1}',
      );
    }
  }
  context.log(
    'info',
    'PDF: страниц $pageCount, из текстового слоя $textPages, через OCR $ocrPages',
  );
  return pages;
}

/* ------------------------------------------------------------- файл-утилиты */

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

Future<File> _stageText(JobRunContext context, String name, String text) async {
  final file = File(
    context.workspace.resolveInside(context.workspace.outputDir, name),
  );
  await file.parent.create(recursive: true);
  await file.writeAsString(text, flush: true);
  return file;
}

String _planSidecarTarget(JobRunContext context, File source) {
  final outputDir = context.stringOption('outputDir');
  final base = OmniforgeJsonBuilder.suggestedSidecarPath(
    source.path,
    outputDir: outputDir,
  );
  if (!File(base).existsSync()) return base;
  final suffix = '.omniforge.json';
  final stem = base.toLowerCase().endsWith(suffix)
      ? base.substring(0, base.length - suffix.length)
      : base;
  var counter = 2;
  var candidate = '${stem}_$counter$suffix';
  while (File(candidate).existsSync()) {
    counter++;
    candidate = '${stem}_$counter$suffix';
  }
  return candidate;
}

Future<String> _writeSidecar(
  JobRunContext context, {
  required File source,
  String? outputPath,
  required RequisitesResult requisites,
  required String ocrText,
  required String engineId,
  required OcrLanguage language,
  required double? confidence,
  required Map<String, Object?> extra,
}) async {
  final targetPath = _planSidecarTarget(context, source);
  final staged = File(
    context.workspace.resolveInside(
      context.workspace.outputDir,
      'metadata.omniforge.json',
    ),
  );
  await staged.parent.create(recursive: true);
  await OmniforgeJsonBuilder.write(
    staged,
    sourcePath: source.path,
    outputPath: outputPath,
    jobId: context.jobId,
    requisites: requisites,
    ocrText: ocrText,
    engine: engineId,
    language: _languageName(language),
    confidence: confidence,
    extra: extra,
  );
  return _commitResult(context, staged: staged, targetPath: targetPath);
}

String? _mimeForSource(File source) {
  return switch (p.extension(source.path).toLowerCase()) {
    '.pdf' => 'application/pdf',
    '.png' => 'image/png',
    '.jpg' || '.jpeg' => 'image/jpeg',
    '.webp' => 'image/webp',
    '.bmp' => 'image/bmp',
    '.tif' || '.tiff' => 'image/tiff',
    '.gif' => 'image/gif',
    _ => null,
  };
}

Future<int> _indexDocument(
  JobRunContext context, {
  required File source,
  required String fullText,
  required List<_RecognizedPage> pages,
  required RequisitesResult requisites,
  required String engineId,
  required OcrLanguage language,
  required double? confidence,
}) async {
  final absPath = p.normalize(source.absolute.path);
  final sha256 = await context.tempFileManager.sha256OfFile(source);
  final pageRecords = <OcrPageRecord>[];
  final blockRecords = <OcrBlockRecord>[];
  for (final page in pages) {
    final pageNo = page.pageIndex + 1;
    pageRecords.add(
      OcrPageRecord(
        pageNo: pageNo,
        width: page.width,
        height: page.height,
        text: page.text,
        confidence: page.confidence,
      ),
    );
    var lineNo = 0;
    for (final block in page.blocks) {
      lineNo++;
      blockRecords.add(
        OcrBlockRecord(
          pageNo: pageNo,
          lineNo: lineNo,
          x0: block.left,
          y0: block.top,
          x1: block.right,
          y1: block.bottom,
          text: block.text,
          score: block.score,
        ),
      );
    }
  }
  final entities = requisites.entities
      .map(
        (entity) => OcrEntityRecord(
          kind: entity.type,
          value: entity.value,
          normalized: entity.normalized,
          confidence: entity.confidence,
        ),
      )
      .toList(growable: false);
  final docId = await context.database.upsertOcrDocument(
    path: absPath,
    text: fullText,
    sha256: sha256,
    title: p.basename(source.path),
    mime: _mimeForSource(source),
    engine: engineId,
    language: _languageName(language),
    pageCount: pages.length,
    confidence: confidence,
    pages: pageRecords,
    blocks: blockRecords,
    entities: entities,
  );
  context.log(
    'info',
    'Проиндексировано в FTS5: документ #$docId, страниц ${pages.length}, '
        'блоков ${blockRecords.length}, реквизитов ${entities.length}',
  );
  return docId;
}

Map<String, Object?> _docExtra({
  required List<_RecognizedPage> pages,
  required int tableCount,
  required bool searchablePdf,
  String? textFilePath,
  String? docxFilePath,
}) {
  return <String, Object?>{
    'output': <String, Object?>{
      'page_count': pages.length,
      'is_searchable_pdf': searchablePdf,
      'is_pdfa': false,
    },
    'ocr': <String, Object?>{
      'pages': pages.length,
      'blocks': pages.fold<int>(0, (sum, page) => sum + page.blocks.length),
      'tables': tableCount,
      'has_tables': tableCount > 0,
      'text_file_path': textFilePath,
      'docx_file_path': docxFilePath,
    },
  };
}

/* --------------------------------------------------------------- обработчики */

Future<JobOutcome> _recognize(
  JobRunContext context,
  OcrEngine ocrEngine,
  PdfEngine pdfEngine,
  ImageEngine imageEngine,
) async {
  final source = await _requireSource(context);
  final bytesIn = await source.length();
  final language = _parseLanguage(context.stringOption('language'));
  final options = _readOcrOptions(context, language);
  final dpi = _readDpi(context);
  final preprocess = context.boolOption('preprocess');
  final extractRequisites = context.boolOption(
    'extractRequisites',
    fallback: true,
  );
  final index = context.boolOption('index', fallback: true);
  final exportDocx = context.boolOption('docx');
  final layoutMode = _readLayoutMode(context);
  final ignoreRegions = _readIgnoreRegions(context);

  context.log('info', 'Распознавание текста: ${p.basename(source.path)}');
  context.progress(0.05, stage: 'Подготовка OCR');
  final pages = await _recognizeSource(
    context,
    source: source,
    ocrEngine: ocrEngine,
    pdfEngine: pdfEngine,
    imageEngine: imageEngine,
    language: language,
    options: options,
    preprocess: preprocess,
    dpi: dpi,
    progressStart: 0.05,
    progressSpan: 0.65,
    onPageImage: null,
    layoutMode: layoutMode,
    ignoreRegions: ignoreRegions,
  );
  context.cancel.throwIfCancelled();
  final blocks = _allBlocks(pages);
  final fullText = _joinPageTexts(pages);
  final confidence = _documentConfidence(pages);
  final document = _documentResult(pages, ocrEngine, language);
  final markdown = MarkdownWriter.fromOcrDocument(document, mode: layoutMode);
  final requisites = RequisitesExtractor.extract(fullText, blocks: blocks);
  context.progress(0.75, stage: 'Запись результата');
  final outputDir = context.stringOption('outputDir');
  final txtTarget = planOutputPath(
    sourcePath: source.path,
    outputDir: outputDir,
    extension: '.txt',
    suffix: '_ocr',
  );
  final mdTarget = planOutputPath(
    sourcePath: source.path,
    outputDir: outputDir,
    extension: '.md',
    suffix: '_ocr',
  );
  final docxTarget = exportDocx
      ? planOutputPath(
          sourcePath: source.path,
          outputDir: outputDir,
          extension: '.docx',
          suffix: '_ocr',
        )
      : null;
  final txtStaged = await _stageText(
    context,
    'result.txt',
    fullText.isEmpty ? '' : '$fullText\n',
  );
  final mdStaged = await _stageText(
    context,
    'result.md',
    markdown.isEmpty ? '' : '$markdown\n',
  );
  File? docxStaged;
  if (exportDocx) {
    final docxBytes = MarkdownConverter.toDocx(
      markdown,
      title: p.basenameWithoutExtension(source.path).trim(),
    );
    docxStaged = await _stageBytes(context, 'result.docx', docxBytes);
  }
  context.cancel.throwIfCancelled();
  context.progress(0.85, stage: 'Индексация и проверка');
  int? docId;
  if (index) {
    docId = await _indexDocument(
      context,
      source: source,
      fullText: fullText,
      pages: pages,
      requisites: requisites,
      engineId: ocrEngine.id,
      language: language,
      confidence: confidence,
    );
  }
  final txtCommitted = await _commitResult(
    context,
    staged: txtStaged,
    targetPath: txtTarget,
  );
  final mdCommitted = await _commitResult(
    context,
    staged: mdStaged,
    targetPath: mdTarget,
  );
  final outputs = <String>[txtCommitted, mdCommitted];
  String? docxCommitted;
  if (docxStaged != null && docxTarget != null) {
    docxCommitted = await _commitResult(
      context,
      staged: docxStaged,
      targetPath: docxTarget,
    );
    outputs.add(docxCommitted);
  }
  if (extractRequisites) {
    final sidecar = await _writeSidecar(
      context,
      source: source,
      outputPath: txtCommitted,
      requisites: requisites,
      ocrText: fullText,
      engineId: ocrEngine.id,
      language: language,
      confidence: confidence,
      extra: _docExtra(
        pages: pages,
        tableCount: 0,
        searchablePdf: false,
        textFilePath: txtCommitted,
        docxFilePath: docxCommitted,
      ),
    );
    outputs.add(sidecar);
  }
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: outputs,
    bytesIn: bytesIn,
    bytesOut: await _totalBytes(outputs),
    metrics: <String, Object?>{
      'pages': pages.length,
      'blocks': blocks.length,
      'ignored_blocks': _ignoredBlocksCount(pages),
      'chars': fullText.length,
      'engine': ocrEngine.id,
      'language': _languageCode(language),
      'confidence': confidence,
      'requisites': requisites.entities.length,
      'indexed': docId != null,
      'docx': ?docxCommitted,
      'doc_id': ?docId,
    },
  );
}

Future<JobOutcome> _requisites(
  JobRunContext context,
  OcrEngine ocrEngine,
  PdfEngine pdfEngine,
  ImageEngine imageEngine,
) async {
  final source = await _requireSource(context);
  final bytesIn = await source.length();
  final language = _parseLanguage(context.stringOption('language'));
  final options = _readOcrOptions(context, language);
  final dpi = _readDpi(context);
  final preprocess = context.boolOption('preprocess');
  final layoutMode = _readLayoutMode(context);
  final ignoreRegions = _readIgnoreRegions(context);
  context.log('info', 'Извлечение реквизитов: ${p.basename(source.path)}');
  context.progress(0.05, stage: 'Подготовка OCR');
  final pages = await _recognizeSource(
    context,
    source: source,
    ocrEngine: ocrEngine,
    pdfEngine: pdfEngine,
    imageEngine: imageEngine,
    language: language,
    options: options,
    preprocess: preprocess,
    dpi: dpi,
    progressStart: 0.05,
    progressSpan: 0.75,
    onPageImage: null,
    layoutMode: layoutMode,
    ignoreRegions: ignoreRegions,
  );
  context.cancel.throwIfCancelled();
  final fullText = _joinPageTexts(pages);
  final requisites = RequisitesExtractor.extract(
    fullText,
    blocks: _allBlocks(pages),
  );
  context.progress(0.88, stage: 'Запись .omniforge.json');
  final sidecar = await _writeSidecar(
    context,
    source: source,
    outputPath: null,
    requisites: requisites,
    ocrText: fullText,
    engineId: ocrEngine.id,
    language: language,
    confidence: _documentConfidence(pages),
    extra: _docExtra(pages: pages, tableCount: 0, searchablePdf: false),
  );
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[sidecar],
    bytesIn: bytesIn,
    bytesOut: await _totalBytes(<String>[sidecar]),
    metrics: <String, Object?>{
      'pages': pages.length,
      'ignored_blocks': _ignoredBlocksCount(pages),
      'chars': fullText.length,
      'entities': requisites.entities.length,
      'dates': requisites.dates.length,
      'amounts': requisites.amounts.length,
      'organizations': requisites.organizations.length,
      'persons': requisites.persons.length,
      'category': requisites.documentCategory,
    },
  );
}

Future<JobOutcome> _tables(
  JobRunContext context,
  OcrEngine ocrEngine,
  PdfEngine pdfEngine,
  ImageEngine imageEngine,
) async {
  final source = await _requireSource(context);
  final bytesIn = await source.length();
  final language = _parseLanguage(context.stringOption('language'));
  final options = _readOcrOptions(context, language);
  final dpi = _readDpi(context);
  final preprocess = context.boolOption('preprocess');
  final layoutMode = _readLayoutMode(context);
  final ignoreRegions = _readIgnoreRegions(context);
  context.log('info', 'Извлечение таблиц: ${p.basename(source.path)}');
  context.progress(0.05, stage: 'Подготовка OCR');
  final tables = <ExtractedTable>[];
  final pages = await _recognizeSource(
    context,
    source: source,
    ocrEngine: ocrEngine,
    pdfEngine: pdfEngine,
    imageEngine: imageEngine,
    language: language,
    options: options,
    preprocess: preprocess,
    dpi: dpi,
    progressStart: 0.05,
    progressSpan: 0.65,
    onPageImage: (page, image) async {
      context.cancel.throwIfCancelled();
      final extracted = TableExtractor.extract(
        image: image,
        blocks: page.blocks,
      );
      for (final table in extracted) {
        tables.add(
          ExtractedTable(
            pageIndex: page.pageIndex,
            rows: table.rows,
            cellRects: table.cellRects,
            confidence: table.confidence,
          ),
        );
      }
      context.log(
        'info',
        'Страница ${page.pageIndex + 1}: таблиц ${extracted.length}',
      );
    },
    layoutMode: layoutMode,
    ignoreRegions: ignoreRegions,
  );
  context.cancel.throwIfCancelled();
  if (tables.isEmpty) {
    throw const EngineException(
      'В документе не найдено таблиц (нужна сетка или выраженные строки/колонки).',
    );
  }
  context.progress(0.75, stage: 'Запись XLSX/CSV');
  final sheets = <XlsxSheet>[];
  for (var i = 0; i < tables.length; i++) {
    final table = tables[i];
    sheets.add(
      XlsxSheet(
        name: 'Страница ${table.pageIndex + 1} табл. ${i + 1}',
        rows: table.rows
            .map((row) => row.map<Object?>((cell) => cell).toList())
            .toList(),
      ),
    );
  }
  final xlsxBytes = XlsxWriter.write(sheets: sheets);
  final xlsxTarget = planOutputPath(
    sourcePath: source.path,
    outputDir: context.stringOption('outputDir'),
    extension: '.xlsx',
    suffix: '_tables',
  );
  final xlsxStaged = await _stageBytes(context, 'tables.xlsx', xlsxBytes);
  context.cancel.throwIfCancelled();
  final outputs = <String>[
    await _commitResult(context, staged: xlsxStaged, targetPath: xlsxTarget),
  ];
  for (var i = 0; i < tables.length; i++) {
    final table = tables[i];
    final csvTarget = planOutputPath(
      sourcePath: source.path,
      outputDir: context.stringOption('outputDir'),
      extension: '.csv',
      suffix: i == 0 ? '_tables' : '_tables_${i + 1}',
    );
    final csvStaged = await _stageBytes(
      context,
      i == 0 ? 'tables.csv' : 'tables_${i + 1}.csv',
      CsvWriter.write(table.rows),
    );
    context.cancel.throwIfCancelled();
    outputs.add(
      await _commitResult(context, staged: csvStaged, targetPath: csvTarget),
    );
  }
  context.progress(1.0, stage: 'Готово');
  final totalRows = tables.fold<int>(
    0,
    (sum, table) => sum + table.rows.length,
  );
  context.log(
    'info',
    'Таблиц: ${tables.length}, строк: $totalRows, файлов: ${outputs.length}',
  );
  return JobOutcome(
    outputs: outputs,
    bytesIn: bytesIn,
    bytesOut: await _totalBytes(outputs),
    metrics: <String, Object?>{
      'pages': pages.length,
      'ignored_blocks': _ignoredBlocksCount(pages),
      'tables': tables.length,
      'rows': totalRows,
      'xlsx': outputs.first,
      'csv': outputs.skip(1).toList(growable: false),
    },
  );
}

Future<JobOutcome> _searchablePdf(
  JobRunContext context,
  OcrEngine ocrEngine,
  PdfEngine pdfEngine,
  ImageEngine imageEngine,
) async {
  final source = await _requireSource(context);
  final bytesIn = await source.length();
  final language = _parseLanguage(context.stringOption('language'));
  final options = _readOcrOptions(context, language);
  final dpi = _readDpi(context);
  final preprocess = context.boolOption('preprocess');
  final extractRequisites = context.boolOption(
    'extractRequisites',
    fallback: true,
  );
  final index = context.boolOption('index', fallback: true);
  final layoutMode = _readLayoutMode(context);
  final ignoreRegions = _readIgnoreRegions(context);
  context.log(
    'info',
    'Сборка Searchable PDF: ${p.basename(source.path)} (DPI $dpi)',
  );
  context.progress(0.05, stage: 'Подготовка OCR');
  final jpegByPage = <int, Uint8List>{};
  final pages = await _recognizeSource(
    context,
    source: source,
    ocrEngine: ocrEngine,
    pdfEngine: pdfEngine,
    imageEngine: imageEngine,
    language: language,
    options: options,
    preprocess: preprocess,
    dpi: dpi,
    progressStart: 0.05,
    progressSpan: 0.65,
    onPageImage: (page, image) async {
      context.cancel.throwIfCancelled();
      jpegByPage[page.pageIndex] = img.encodeJpg(image, quality: 85);
    },
    layoutMode: layoutMode,
    ignoreRegions: ignoreRegions,
  );
  context.cancel.throwIfCancelled();
  final builderPages = <SearchablePdfPage>[];
  for (final page in pages) {
    final jpeg = jpegByPage[page.pageIndex];
    if (jpeg == null || jpeg.isEmpty) {
      throw EngineException(
        'Не удалось получить изображение страницы ${page.pageIndex + 1}.',
      );
    }
    builderPages.add(
      SearchablePdfPage(
        jpegBytes: jpeg,
        pixelWidth: page.width,
        pixelHeight: page.height,
        pageWidthPt: page.widthPt,
        pageHeightPt: page.heightPt,
        blocks: page.blocks,
      ),
    );
  }
  context.progress(0.75, stage: 'Сборка PDF с текстовым слоем');
  final built = await SearchablePdfBuilder.build(pages: builderPages);
  context.cancel.throwIfCancelled();
  final staged = await _stageBytes(context, 'searchable.pdf', built.bytes);
  final target = planOutputPath(
    sourcePath: source.path,
    outputDir: context.stringOption('outputDir'),
    extension: '.pdf',
    suffix: '_searchable',
  );
  final fullText = _joinPageTexts(pages);
  final confidence = _documentConfidence(pages);
  final requisites = RequisitesExtractor.extract(
    fullText,
    blocks: _allBlocks(pages),
  );
  context.progress(0.88, stage: 'Индексация и проверка');
  int? docId;
  if (index) {
    docId = await _indexDocument(
      context,
      source: source,
      fullText: fullText,
      pages: pages,
      requisites: requisites,
      engineId: ocrEngine.id,
      language: language,
      confidence: confidence,
    );
  }
  final committed = await _commitResult(
    context,
    staged: staged,
    targetPath: target,
  );
  final outputs = <String>[committed];
  if (extractRequisites) {
    final sidecar = await _writeSidecar(
      context,
      source: source,
      outputPath: committed,
      requisites: requisites,
      ocrText: fullText,
      engineId: ocrEngine.id,
      language: language,
      confidence: confidence,
      extra: _docExtra(pages: pages, tableCount: 0, searchablePdf: true),
    );
    outputs.add(sidecar);
  }
  context.progress(1.0, stage: 'Готово');
  context.log(
    'info',
    'Searchable PDF: страниц ${built.pageCount}, строк ${built.lineCount}, '
        'пропущено блоков ${built.skippedBlocks}',
  );
  return JobOutcome(
    outputs: outputs,
    bytesIn: bytesIn,
    bytesOut: await _totalBytes(outputs),
    metrics: <String, Object?>{
      'pages': built.pageCount,
      'lines': built.lineCount,
      'skipped_blocks': built.skippedBlocks,
      'ignored_blocks': _ignoredBlocksCount(pages),
      'dpi': dpi,
      'engine': ocrEngine.id,
      'indexed': docId != null,
      'doc_id': ?docId,
    },
  );
}

Future<int> _totalBytes(List<String> paths) async {
  var total = 0;
  for (final path in paths) {
    final file = File(path);
    if (await file.exists()) total += await file.length();
  }
  return total;
}
