import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../../core/error/app_exception.dart';
import '../../core/extract/metadata_writer.dart';
import '../../core/extract/requisites_extractor.dart';
import '../../core/io/output_planner.dart';
import '../../core/jobs/job_queue.dart';
import '../../core/markdown/markdown_converter.dart';
import '../../core/ocr/book_image_extractor.dart';
import '../../core/ocr/csv_writer.dart';
import '../../core/ocr/markdown_writer.dart';
import '../../core/ocr/ocr_history.dart';
import '../../core/ocr/ocr_models.dart';
import '../../core/ocr/ocr_regions.dart';
import '../../core/ocr/searchable_pdf_builder.dart';
import '../../core/ocr/table_extractor.dart';
import '../../core/ocr/text_layout.dart';
import '../../core/ocr/xlsx_writer.dart';
import '../../core/process/cancellation.dart';
import '../../core/qr/barcode_codec.dart';
import '../../core/search/ocr_models.dart';
import '../../engines/image/image_engine.dart';
import '../../engines/ocr/ocr_engine.dart';
import '../../engines/pdf/pdf_engine.dart';

/// Регистрирует обработчики заданий OCR в общей очереди.
///
/// Поддерживаемые задания:
/// * `ocr.recognize` — распознавание изображения/PDF в TXT + Markdown,
///   опционально DOCX (`docx: true`), `.omniforge.json` и индексация FTS5;
///   `jsonl: true` добавляет `<base>_ocr.jsonl` (по одному JSON-объекту
///   блока на строку), `txtPerFile: true` — отдельные `<base>_ocr_pN.txt`
///   по страницам;
/// * `ocr.searchablePdf` — сборка PDF с невидимым текстовым слоем;
/// * `ocr.tables` — извлечение таблиц в XLSX (все таблицы) и CSV;
/// * `ocr.requisites` — извлечение реквизитов в `.omniforge.json`;
/// * `ocr.barcodes` — сканирование штрихкодов (zxing-cpp) на изображениях и
///   PDF в `<base>_barcodes.json` и `<base>_barcodes.txt`;
/// * `ocr.books` — OCR изображений-страниц книг (CBZ, EPUB, FB2, MOBI, XPS)
///   в `<base>_ocr.txt` и `<base>_ocr.md`.
///
/// Общие ключи выбора страниц PDF (все четыре задания):
/// * `forceOcr` (bool, по умолчанию `false`) — принудительно распознавать
///   все страницы PDF, игнорируя готовый текстовый слой;
/// * `skipPagesWithText` (bool, по умолчанию `true`; псевдоним
///   `skipTextPages`) — пропускать OCR страниц с пригодным текстовым слоем
///   (порог: не менее 20 символов, не менее 2 непустых строк и покрытие
///   площади страницы текстом ≥ 0,005 либо не менее 3 строк). `false`
///   равносильно `forceOcr`.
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
  queue.registerHandler(
    'ocr.barcodes',
    (context) => _barcodes(context, pdfEngine),
  );
  queue.registerHandler('ocr.books', (context) => _books(context, ocrEngine));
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

Future<File> _requireBookSource(JobRunContext context) async {
  final sourcePath = context.sourcePath;
  if (sourcePath == null) {
    throw const EngineException('Не указан исходный файл книги для OCR.');
  }
  final file = File(sourcePath);
  if (!await file.exists()) {
    throw EngineException('Исходный файл не найден: $sourcePath');
  }
  if (await FileSystemEntity.isDirectory(sourcePath)) {
    throw EngineException('Ожидается файл, а не каталог: $sourcePath');
  }
  final extension = p.extension(sourcePath).replaceFirst('.', '').toLowerCase();
  if (!BookImageExtractor.isSupportedExtension(extension)) {
    throw EngineException(
      'Формат файла «${extension.isEmpty ? 'без расширения' : '.$extension'}» '
      'не поддерживается распознаванием книг (ожидается: cbz, epub, fb2, '
      'mobi, azw3, xps).',
    );
  }
  return file;
}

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

/// Строго читает булев ключ задания: отсутствие/null → [fallback], иначе
/// допустимы `bool`, `0/1` и строки `true/false/1/0`; прочее — ошибка задания.
bool _readBoolOption(
  JobRunContext context,
  String key, {
  bool fallback = false,
}) {
  if (!context.input.containsKey(key)) return fallback;
  final raw = context.input[key];
  if (raw == null) return fallback;
  if (raw is bool) return raw;
  if (raw is num) return raw != 0;
  final text = raw.toString().trim().toLowerCase();
  if (text == 'true' || text == '1') return true;
  if (text == 'false' || text == '0') return false;
  throw EngineException(
    'Параметр «$key» должен быть логическим (true/false), получено: $raw.',
  );
}

bool _readForceOcr(JobRunContext context) =>
    _readBoolOption(context, 'forceOcr');

bool _readSkipPagesWithText(JobRunContext context) {
  if (context.input.containsKey('skipPagesWithText')) {
    return _readBoolOption(context, 'skipPagesWithText', fallback: true);
  }
  return _readBoolOption(context, 'skipTextPages', fallback: true);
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
    this.rotation = 0,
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

  /// Поворот исходной страницы PDF (градусы, кратно 90); для изображений 0.
  final int rotation;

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

int _textLayerPagesCount(List<_RecognizedPage> pages) {
  var total = 0;
  for (final page in pages) {
    if (page.fromTextLayer) total++;
  }
  return total;
}

int _ocrPagesCount(List<_RecognizedPage> pages) =>
    pages.length - _textLayerPagesCount(pages);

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

/// JSON Lines: по одному объекту на распознанный блок (страница 1-based).
String _buildJsonl(List<_RecognizedPage> pages) {
  final buffer = StringBuffer();
  for (final page in pages) {
    for (var index = 0; index < page.blocks.length; index++) {
      final block = page.blocks[index];
      buffer.writeln(
        jsonEncode(<String, Object?>{
          'page': page.pageIndex + 1,
          'block': index,
          'text': block.text,
          'score': block.score,
          'bbox': <double>[block.left, block.top, block.right, block.bottom],
          'from_text_layer': page.fromTextLayer,
        }),
      );
    }
  }
  return buffer.toString();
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

/// Минимум символов текстового слоя, чтобы считать страницу цифровой.
const int _minTextLayerChars = 20;

/// Минимум строк, при котором текстовый слой считается плотным.
const int _minTextLayerLines = 3;

/// Минимальная доля площади страницы, занятая bbox текста, для 2 строк.
const double _minTextLayerCoverage = 0.005;

/// Проверяет, что у страницы PDF реальный текстовый слой, а не пара строк
/// колонтитула/заголовка на скане.
///
/// Страница считается текстовой, если:
/// * суммарно не менее [_minTextLayerChars] символов в непустых строках;
/// * не менее 2 непустых строк (одна строка — признак скана с заголовком);
/// * либо строк не менее [_minTextLayerLines], либо объединённый
///   ограничивающий прямоугольник текста (в долях страницы) занимает не
///   менее [_minTextLayerCoverage] её площади.
bool _hasMeaningfulText(
  List<PdfTextLine> lines, {
  double pageWidth = 595.28,
  double pageHeight = 841.89,
}) {
  if (lines.isEmpty) return false;
  var chars = 0;
  var lineCount = 0;
  var minX = double.infinity;
  var minY = double.infinity;
  var maxX = double.negativeInfinity;
  var maxY = double.negativeInfinity;
  for (final line in lines) {
    final text = line.text.trim();
    if (text.isEmpty) continue;
    lineCount++;
    chars += text.runes.length;
    if (!line.x.isFinite ||
        !line.y.isFinite ||
        !line.width.isFinite ||
        !line.height.isFinite) {
      continue;
    }
    final left = math.min(line.x, line.x + line.width);
    final right = math.max(line.x, line.x + line.width);
    final top = math.min(line.y, line.y + line.height);
    final bottom = math.max(line.y, line.y + line.height);
    minX = math.min(minX, left);
    minY = math.min(minY, top);
    maxX = math.max(maxX, right);
    maxY = math.max(maxY, bottom);
  }
  if (lineCount < 2 || chars < _minTextLayerChars) return false;
  if (lineCount >= _minTextLayerLines) return true;
  if (!minX.isFinite || !maxX.isFinite || !minY.isFinite || !maxY.isFinite) {
    return false;
  }
  final pageW = pageWidth.isFinite && pageWidth > 0 ? pageWidth : 595.28;
  final pageH = pageHeight.isFinite && pageHeight > 0 ? pageHeight : 841.89;
  final bboxWidth = (maxX - minX).clamp(0.0, pageW).toDouble();
  final bboxHeight = (maxY - minY).clamp(0.0, pageH).toDouble();
  final coverage = (bboxWidth * bboxHeight) / (pageW * pageH);
  return coverage >= _minTextLayerCoverage;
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
  bool forceOcr = false,
  bool skipPagesWithText = true,
  bool renderTextLayerForCallback = true,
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
      forceOcr: forceOcr,
      skipPagesWithText: skipPagesWithText,
      renderTextLayerForCallback: renderTextLayerForCallback,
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
  bool forceOcr = false,
  bool skipPagesWithText = true,
  bool renderTextLayerForCallback = true,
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
  final useTextLayer = !forceOcr && skipPagesWithText;
  final linesByPage = <int, List<PdfTextLine>>{};
  if (useTextLayer) {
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
  } else {
    context.log(
      'info',
      'Текстовый слой PDF игнорируется (${forceOcr ? 'forceOcr' : 'skipPagesWithText=false'}), '
          'OCR всех страниц',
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

    final geomWidth = geom?.width ?? 595.28;
    final geomHeight = geom?.height ?? 841.89;
    if (useTextLayer &&
        _hasMeaningfulText(
          lines,
          pageWidth: geomWidth,
          pageHeight: geomHeight,
        )) {
      File? pageImageFile;
      img.Image? decoded;
      if (onPageImage != null && renderTextLayerForCallback) {
        pageImageFile = await renderPng();
        decoded = await _decodeImage(pageImageFile);
      }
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
        rotation: geom?.rotation ?? 0,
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
        rotation: geom?.rotation ?? 0,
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

/// Записывает запись в историю OCR (best-effort: ошибка записи не валит
/// задание, а пишется предупреждением в журнал).
Future<void> _recordOcrHistory(
  JobRunContext context, {
  required File source,
  required String jobKind,
  required String language,
  required int pages,
  required int blocks,
  required int chars,
  required List<String> outputs,
}) async {
  try {
    final store = OcrHistoryStore(context.database);
    await store.add(
      OcrHistoryEntry(
        id: context.jobId,
        createdAt: DateTime.now().toUtc().toIso8601String(),
        sourceName: p.basename(source.path),
        jobKind: jobKind,
        language: language,
        pages: pages,
        blocks: blocks,
        chars: chars,
        outputPaths: List<String>.unmodifiable(outputs),
        ok: true,
      ),
    );
  } on Object catch (error) {
    context.log('warn', 'Не удалось записать историю OCR: $error');
  }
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
  final exportJsonl = _readBoolOption(context, 'jsonl');
  final exportTxtPerFile = _readBoolOption(context, 'txtPerFile');
  final forceOcr = _readForceOcr(context);
  final skipPagesWithText = _readSkipPagesWithText(context);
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
    forceOcr: forceOcr,
    skipPagesWithText: skipPagesWithText,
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
  File? jsonlStaged;
  if (exportJsonl) {
    jsonlStaged = await _stageText(context, 'result.jsonl', _buildJsonl(pages));
  }
  final pageTxtStaged = <({int page, File file})>[];
  if (exportTxtPerFile) {
    for (final page in pages) {
      final number = page.pageIndex + 1;
      final content = page.text.trim();
      pageTxtStaged.add((
        page: number,
        file: await _stageText(
          context,
          'result_page_$number.txt',
          content.isEmpty ? '' : '$content\n',
        ),
      ));
    }
  }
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
  String? jsonlCommitted;
  if (jsonlStaged != null) {
    final jsonlTarget = planOutputPath(
      sourcePath: source.path,
      outputDir: outputDir,
      extension: '.jsonl',
      suffix: '_ocr',
    );
    jsonlCommitted = await _commitResult(
      context,
      staged: jsonlStaged,
      targetPath: jsonlTarget,
    );
    outputs.add(jsonlCommitted);
  }
  final pageTxtFiles = <String>[];
  for (final item in pageTxtStaged) {
    final target = planOutputPath(
      sourcePath: source.path,
      outputDir: outputDir,
      extension: '.txt',
      suffix: '_ocr_p${item.page}',
    );
    final committed = await _commitResult(
      context,
      staged: item.file,
      targetPath: target,
    );
    pageTxtFiles.add(committed);
    outputs.add(committed);
  }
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
  await _recordOcrHistory(
    context,
    source: source,
    jobKind: 'ocr.recognize',
    language: _languageCode(language),
    pages: pages.length,
    blocks: blocks.length,
    chars: fullText.length,
    outputs: outputs,
  );
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: outputs,
    bytesIn: bytesIn,
    bytesOut: await _totalBytes(outputs),
    metrics: <String, Object?>{
      'pages': pages.length,
      'text_layer_pages': _textLayerPagesCount(pages),
      'ocr_pages': _ocrPagesCount(pages),
      'blocks': blocks.length,
      'ignored_blocks': _ignoredBlocksCount(pages),
      'chars': fullText.length,
      'engine': ocrEngine.id,
      'language': _languageCode(language),
      'confidence': confidence,
      'requisites': requisites.entities.length,
      'indexed': docId != null,
      'docx': ?docxCommitted,
      'jsonl': ?jsonlCommitted,
      if (exportTxtPerFile) 'txt_per_file': pageTxtFiles,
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
  final forceOcr = _readForceOcr(context);
  final skipPagesWithText = _readSkipPagesWithText(context);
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
    forceOcr: forceOcr,
    skipPagesWithText: skipPagesWithText,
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
      'text_layer_pages': _textLayerPagesCount(pages),
      'ocr_pages': _ocrPagesCount(pages),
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
  final forceOcr = _readForceOcr(context);
  final skipPagesWithText = _readSkipPagesWithText(context);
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
    forceOcr: forceOcr,
    skipPagesWithText: skipPagesWithText,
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
      'text_layer_pages': _textLayerPagesCount(pages),
      'ocr_pages': _ocrPagesCount(pages),
      'ignored_blocks': _ignoredBlocksCount(pages),
      'tables': tables.length,
      'rows': totalRows,
      'table_heuristic': true,
      'table_engine': 'heuristic',
      'xlsx': outputs.first,
      'csv': outputs.skip(1).toList(growable: false),
    },
  );
}

Future<Uint8List> _renderPageJpeg(
  JobRunContext context,
  PdfEngine pdfEngine,
  File source,
  _RecognizedPage page, {
  required int dpi,
  String? password,
}) async {
  final target = File(
    '${context.workspace.workDir.path}${Platform.pathSeparator}'
    'fallback_page_${page.pageIndex + 1}.png',
  );
  await target.parent.create(recursive: true);
  final rendered = await pdfEngine.renderPage(
    source,
    page.pageIndex,
    target,
    dpi: dpi,
    password: password,
    cancel: context.cancel,
  );
  context.cancel.throwIfCancelled();
  final decoded = await _decodeImage(rendered);
  return img.encodeJpg(decoded, quality: 85);
}

/// Сборка PDF с невидимым текстовым слоем.
///
/// Стратегии (метрика `searchable_pdf_mode`):
/// * `copy` — все страницы PDF имеют пригодный текстовый слой: исходный файл
///   сохраняется байт-в-байт (он уже доступен для поиска), без растеризации;
/// * `overlay` — оверлей только с невидимым текстом
///   ([SearchablePdfBuilder.buildOverlay]) накладывается на исходный PDF
///   через [PdfEngine.overlay] (`qpdf` на Windows, PDFBox на Android):
///   цифровые страницы и оригинальные сканы не растеризуются;
/// * `raster` — полнорастровая сборка ([SearchablePdfBuilder.build]) для
///   изображений, а также честный фолбэк для PDF при ошибке наложения или
///   повороте сканированных страниц (системы координат оверлея не совпадают).
///
/// Метрики: `rasterized_pages` — число страниц, перекодированных в JPEG;
/// `preserved_pages` — число сохранённых исходных страниц PDF;
/// `searchablePdfRasterized` — `true`, только если итоговый PDF полностью
/// растеризован (предупреждение о потере исходных страниц/векторного слоя).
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
  final forceOcr = _readForceOcr(context);
  final skipPagesWithText = _readSkipPagesWithText(context);
  final layoutMode = _readLayoutMode(context);
  final ignoreRegions = _readIgnoreRegions(context);
  final password = context.stringOption('password');
  final isPdf = _isPdf(source);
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
    forceOcr: forceOcr,
    skipPagesWithText: skipPagesWithText,
    // Цифровые страницы PDF не рендерим: они сохраняются как есть.
    renderTextLayerForCallback: !isPdf,
  );
  context.cancel.throwIfCancelled();

  Future<SearchablePdfResult> buildFullRaster() async {
    final builderPages = <SearchablePdfPage>[];
    for (final page in pages) {
      var jpeg = jpegByPage[page.pageIndex];
      if (jpeg == null || jpeg.isEmpty) {
        if (!isPdf) {
          throw EngineException(
            'Не удалось получить изображение страницы ${page.pageIndex + 1}.',
          );
        }
        jpeg = await _renderPageJpeg(
          context,
          pdfEngine,
          source,
          page,
          dpi: dpi,
          password: password,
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
    return SearchablePdfBuilder.build(pages: builderPages);
  }

  SearchablePdfResult? built;
  File? stagedFile;
  var mode = 'raster';
  var rasterizedPages = 0;
  var preservedPages = 0;
  var fullyRasterized = true;

  if (!isPdf) {
    context.progress(0.75, stage: 'Сборка PDF с текстовым слоем');
    built = await buildFullRaster();
    stagedFile = await _stageBytes(context, 'searchable.pdf', built.bytes);
    mode = 'raster';
    rasterizedPages = pages.length;
    preservedPages = 0;
    fullyRasterized = true;
  } else {
    final rasterPages = pages
        .where((page) => !page.fromTextLayer)
        .toList(growable: false);
    if (rasterPages.isEmpty) {
      // Все страницы уже цифровые: исходный PDF уже содержит текстовый слой,
      // сохраняем его байт-в-байт без растеризации.
      final bytes = await source.readAsBytes();
      stagedFile = await _stageBytes(context, 'searchable.pdf', bytes);
      mode = 'copy';
      rasterizedPages = 0;
      preservedPages = pages.length;
      fullyRasterized = false;
      context.log(
        'info',
        'Searchable PDF: все страницы имеют текстовый слой — '
            'исходный PDF сохранён без изменений',
      );
    } else {
      final rotated = rasterPages.any((page) => page.rotation % 360 != 0);
      var overlaySucceeded = false;
      if (rotated) {
        context.log(
          'warn',
          'Searchable PDF: у сканированных страниц есть поворот — '
              'наложение текстового слоя без растеризации невозможно',
        );
      } else {
        try {
          final overlayPages = <SearchablePdfOverlayPage>[];
          for (final page in pages) {
            if (page.fromTextLayer) {
              // Пустая страница-заглушка: исходная цифровая страница
              // остаётся нетронутой.
              overlayPages.add(
                SearchablePdfOverlayPage(
                  pixelWidth: page.width,
                  pixelHeight: page.height,
                  pageWidthPt: page.widthPt,
                  pageHeightPt: page.heightPt,
                  blocks: const <OcrTextBlock>[],
                ),
              );
            } else {
              // Только невидимый текст поверх исходной страницы скана.
              overlayPages.add(
                SearchablePdfOverlayPage(
                  pixelWidth: page.width,
                  pixelHeight: page.height,
                  pageWidthPt: page.widthPt,
                  pageHeightPt: page.heightPt,
                  blocks: page.blocks,
                ),
              );
            }
          }
          final overlayBuilt = await SearchablePdfBuilder.buildOverlay(
            pages: overlayPages,
          );
          final overlayFile = File(
            '${context.workspace.workDir.path}${Platform.pathSeparator}'
            'searchable_overlay.pdf',
          );
          await overlayFile.parent.create(recursive: true);
          await overlayFile.writeAsBytes(overlayBuilt.bytes, flush: true);
          final target = File(
            context.workspace.resolveInside(
              context.workspace.outputDir,
              'searchable.pdf',
            ),
          );
          await target.parent.create(recursive: true);
          if (await target.exists()) await target.delete();
          await pdfEngine.overlay(
            source,
            overlayFile,
            target,
            password: password,
            cancel: context.cancel,
          );
          context.cancel.throwIfCancelled();
          if (!await target.exists() || await target.length() == 0) {
            throw const EngineException(
              'PDF-движок не создал файл наложения текстового слоя.',
            );
          }
          built = overlayBuilt;
          stagedFile = target;
          mode = 'overlay';
          rasterizedPages = 0;
          preservedPages = pages.length;
          fullyRasterized = false;
          overlaySucceeded = true;
        } on Object catch (error) {
          context.log(
            'warn',
            'Не удалось наложить текстовый слой на исходный PDF ($error); '
                'выполняется полная растеризация страниц',
          );
        }
      }
      if (!overlaySucceeded) {
        context.progress(0.75, stage: 'Сборка PDF с текстовым слоем');
        built = await buildFullRaster();
        stagedFile = await _stageBytes(context, 'searchable.pdf', built.bytes);
        mode = 'raster';
        rasterizedPages = pages.length;
        preservedPages = 0;
        fullyRasterized = true;
      }
    }
  }
  context.cancel.throwIfCancelled();
  final staged = stagedFile!;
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
  await _recordOcrHistory(
    context,
    source: source,
    jobKind: 'ocr.searchablePdf',
    language: _languageCode(language),
    pages: pages.length,
    blocks: pages.fold<int>(0, (sum, page) => sum + page.blocks.length),
    chars: fullText.length,
    outputs: outputs,
  );
  context.progress(1.0, stage: 'Готово');
  final lineCount = built?.lineCount ?? 0;
  final skippedBlocks = built?.skippedBlocks ?? 0;
  context.log(
    'info',
    'Searchable PDF: режим $mode, страниц ${pages.length}, '
        'растрировано $rasterizedPages, сохранено $preservedPages, '
        'строк $lineCount, пропущено блоков $skippedBlocks',
  );
  return JobOutcome(
    outputs: outputs,
    bytesIn: bytesIn,
    bytesOut: await _totalBytes(outputs),
    metrics: <String, Object?>{
      'pages': pages.length,
      'lines': lineCount,
      'skipped_blocks': skippedBlocks,
      'ignored_blocks': _ignoredBlocksCount(pages),
      'text_layer_pages': _textLayerPagesCount(pages),
      'ocr_pages': _ocrPagesCount(pages),
      'rasterized_pages': rasterizedPages,
      'preserved_pages': preservedPages,
      'searchablePdfRasterized': fullyRasterized,
      'searchable_pdf_mode': mode,
      'dpi': dpi,
      'engine': ocrEngine.id,
      'indexed': docId != null,
      'doc_id': ?docId,
    },
  );
}

Future<List<ScannedBarcode>> _decodeBarcodes(
  Uint8List bytes,
  Set<String>? formats,
) async {
  try {
    return await BarcodeCodec.decodeAll(bytes, formats: formats);
  } on BarcodeDecodeException catch (error) {
    throw EngineException(error.message, cause: error);
  }
}

Map<String, Object?> _barcodeCodeJson(ScannedBarcode code) {
  final points = code.points ?? const <(double, double)>[];
  return <String, Object?>{
    'text': code.text,
    'format': code.formatId,
    'points': <List<double>>[
      for (final point in points) <double>[point.$1, point.$2],
    ],
  };
}

void _appendBarcodePage({
  required List<Map<String, Object?>> pages,
  required Map<String, int> formatCounts,
  required List<String> txtLines,
  required int page,
  required String image,
  required List<ScannedBarcode> codes,
}) {
  final codesJson = <Map<String, Object?>>[];
  for (final code in codes) {
    codesJson.add(_barcodeCodeJson(code));
    formatCounts[code.formatId] = (formatCounts[code.formatId] ?? 0) + 1;
    txtLines.add('${code.formatId}\t${code.text}');
  }
  pages.add(<String, Object?>{
    'page': page,
    'image': image,
    'codes': codesJson,
  });
}

/// Сканирование штрихкодов (zxing-cpp) на изображениях и PDF.
///
/// Параметры задания: `source`, `formats` (строка через запятую/список id или
/// названий форматов; по умолчанию все поддерживаемые), `dpi` (72…600, по
/// умолчанию 200, только PDF), `password`/`pdfPassword` (PDF), `outputDir`.
///
/// Результаты: `<base>_barcodes.json` (всегда) и `<base>_barcodes.txt`
/// (строки `FORMAT\tTEXT`, только если найдены коды). Если кодов нет,
/// задание завершается успешно с `codes: 0`.
Future<JobOutcome> _barcodes(JobRunContext context, PdfEngine pdfEngine) async {
  final source = await _requireSource(context);
  final bytesIn = await source.length();
  final dpi = _readDpi(context);
  final password =
      context.stringOption('password') ?? context.stringOption('pdfPassword');
  final formats = BarcodeCodec.parseFormatsOption(context.input['formats']);
  context.log(
    'info',
    'Сканирование штрихкодов: ${p.basename(source.path)}'
        '${formats == null ? '' : ' (форматы: ${formats.join(', ')})'}',
  );
  context.progress(0.05, stage: 'Подготовка сканирования штрихкодов');
  final pages = <Map<String, Object?>>[];
  final formatCounts = <String, int>{};
  final txtLines = <String>[];
  var totalCodes = 0;
  final workDir = context.workspace.workDir;
  await workDir.create(recursive: true);
  if (_isPdf(source)) {
    final info = await pdfEngine.info(
      source,
      password: password,
      cancel: context.cancel,
    );
    final pageCount = info.pageCount;
    if (pageCount <= 0) {
      throw EngineException('PDF не содержит страниц: ${source.path}');
    }
    for (var index = 0; index < pageCount; index++) {
      context.cancel.throwIfCancelled();
      context.progress(
        0.05 + 0.85 * (index / pageCount),
        stage: 'Страница ${index + 1}/$pageCount',
      );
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
      final Uint8List imageBytes;
      try {
        imageBytes = await rendered.readAsBytes();
      } on FileSystemException catch (error) {
        throw EngineException(
          'Не удалось прочитать отрисованную страницу ${index + 1}: '
          '${error.message}',
          cause: error,
        );
      }
      final codes = await _decodeBarcodes(imageBytes, formats);
      context.cancel.throwIfCancelled();
      _appendBarcodePage(
        pages: pages,
        formatCounts: formatCounts,
        txtLines: txtLines,
        page: index + 1,
        image: p.basename(rendered.path),
        codes: codes,
      );
      totalCodes += codes.length;
    }
  } else {
    context.progress(0.2, stage: 'Сканирование изображения');
    final Uint8List imageBytes;
    try {
      imageBytes = await source.readAsBytes();
    } on FileSystemException catch (error) {
      throw EngineException(
        'Не удалось прочитать изображение: ${error.message}',
        cause: error,
      );
    }
    final codes = await _decodeBarcodes(imageBytes, formats);
    context.cancel.throwIfCancelled();
    _appendBarcodePage(
      pages: pages,
      formatCounts: formatCounts,
      txtLines: txtLines,
      page: 1,
      image: p.basename(source.path),
      codes: codes,
    );
    totalCodes += codes.length;
    context.progress(0.9, stage: 'Запись результата');
  }
  final sortedFormats = formatCounts.keys.toList(growable: false)..sort();
  final barcodeFormats = <String, int>{
    for (final key in sortedFormats) key: formatCounts[key]!,
  };
  final jsonPayload = <String, Object?>{
    'source': p.basename(source.path),
    'total': totalCodes,
    'pages': pages,
  };
  final jsonText =
      '${const JsonEncoder.withIndent('  ').convert(jsonPayload)}\n';
  final outputDir = context.stringOption('outputDir');
  final jsonTarget = planOutputPath(
    sourcePath: source.path,
    outputDir: outputDir,
    extension: '.json',
    suffix: '_barcodes',
  );
  final jsonStaged = await _stageText(context, 'barcodes.json', jsonText);
  context.cancel.throwIfCancelled();
  final outputs = <String>[
    await _commitResult(context, staged: jsonStaged, targetPath: jsonTarget),
  ];
  if (totalCodes > 0) {
    final txtTarget = planOutputPath(
      sourcePath: source.path,
      outputDir: outputDir,
      extension: '.txt',
      suffix: '_barcodes',
    );
    final txtStaged = await _stageText(
      context,
      'barcodes.txt',
      '${txtLines.join('\n')}\n',
    );
    context.cancel.throwIfCancelled();
    outputs.add(
      await _commitResult(context, staged: txtStaged, targetPath: txtTarget),
    );
  }
  context.progress(1.0, stage: 'Готово');
  context.log(
    'info',
    'Штрихкоды: найдено $totalCodes на ${pages.length} стр., '
        'форматов ${barcodeFormats.length}',
  );
  return JobOutcome(
    outputs: outputs,
    bytesIn: bytesIn,
    bytesOut: await _totalBytes(outputs),
    metrics: <String, Object?>{
      'pages': pages.length,
      'images': pages.length,
      'codes': totalCodes,
      'formats': barcodeFormats.length,
      'barcode_formats': barcodeFormats,
      'engine': 'zxing-cpp',
      'files': 1,
    },
  );
}

/// OCR изображений-страниц книги (CBZ/ZIP, EPUB, FB2, MOBI/AZW3, XPS).
///
/// Параметры задания: `source`, `language`, `maxSideLen`, `numThread`,
/// `doAngle`, `timeoutSeconds`, `customModel`/`customKeys`, `layout`,
/// `ignoreRegions`, `ignoreTopPercent`, `ignoreBottomPercent`, `outputDir`.
///
/// Результаты: `<base>_ocr.txt` и `<base>_ocr.md` (страницы разделены
/// заголовками `--- Страница N ---` / `## Страница N`).
Future<JobOutcome> _books(JobRunContext context, OcrEngine ocrEngine) async {
  final source = await _requireBookSource(context);
  final bytesIn = await source.length();
  final language = _parseLanguage(context.stringOption('language'));
  final options = _readOcrOptions(context, language);
  final layoutMode = _readLayoutMode(context);
  final ignoreRegions = _readIgnoreRegions(context);
  final sourceFormat = p
      .extension(source.path)
      .replaceFirst('.', '')
      .toLowerCase();
  context.log('info', 'Распознавание книги: ${p.basename(source.path)}');
  context.progress(0.03, stage: 'Извлечение страниц книги');
  final List<BookPageImage> pageImages;
  try {
    pageImages = await BookImageExtractor.extract(source);
  } on BookImageException catch (error) {
    throw EngineException(error.message, cause: error);
  }
  context.cancel.throwIfCancelled();
  if (pageImages.isEmpty) {
    throw const EngineException(
      'В книге не найдено изображений для распознавания.',
    );
  }
  final workDir = context.workspace.workDir;
  await workDir.create(recursive: true);
  final pages = <_RecognizedPage>[];
  for (var index = 0; index < pageImages.length; index++) {
    context.cancel.throwIfCancelled();
    final pageImage = pageImages[index];
    final pageStart = 0.05 + 0.7 * (index / pageImages.length);
    final pageSpan = 0.7 / pageImages.length;
    context.progress(
      pageStart,
      stage: 'Страница ${index + 1}/${pageImages.length}',
    );
    final pageFile = File(
      '${workDir.path}${Platform.pathSeparator}'
      'book_page_${index + 1}.${pageImage.extension}',
    );
    await pageFile.parent.create(recursive: true);
    await pageFile.writeAsBytes(pageImage.bytes, flush: true);
    context.cancel.throwIfCancelled();
    final result = await ocrEngine.recognizeImage(
      pageFile,
      options: options,
      cancel: context.cancel,
      onProgress: (fraction, stage) => context.progress(
        pageStart +
            pageSpan * (fraction.isFinite ? fraction.clamp(0.0, 1.0) : 0.0),
        stage: stage ?? 'OCR стр. ${index + 1}',
      ),
    );
    context.cancel.throwIfCancelled();
    final rawBlocks = result.blocks
        .map((block) => block.copyWith(pageIndex: index))
        .toList(growable: false);
    final filtered = _applyIgnoreRegions(
      rawBlocks,
      ignoreRegions,
      pageWidth: result.width.toDouble(),
      pageHeight: result.height.toDouble(),
    );
    final pageResult = OcrPageResult(
      width: result.width,
      height: result.height,
      blocks: filtered.blocks,
      pageIndex: index,
      durationMs: result.durationMs,
    );
    pages.add(
      _RecognizedPage(
        pageIndex: index,
        width: result.width,
        height: result.height,
        widthPt: result.width.toDouble(),
        heightPt: result.height.toDouble(),
        blocks: filtered.blocks,
        text: _pageTextForMode(pageResult, layoutMode),
        confidence: _averageScore(filtered.blocks),
        durationMs: result.durationMs,
        fromTextLayer: false,
        ignoredBlocks: filtered.ignored,
      ),
    );
  }
  context.cancel.throwIfCancelled();
  context.progress(0.8, stage: 'Запись результата');
  final txtPages = <String>[];
  final mdPages = <String>[];
  for (final page in pages) {
    final number = page.pageIndex + 1;
    txtPages.add('--- Страница $number ---\n${page.text.trim()}');
    final markdown = MarkdownWriter.fromOcrDocument(
      OcrDocumentResult(
        pages: <OcrPageResult>[page.toPageResult()],
        engineId: ocrEngine.id,
        language: _languageCode(language),
      ),
      mode: layoutMode,
    ).trim();
    mdPages.add(
      '## Страница $number${markdown.isEmpty ? '' : '\n\n$markdown'}',
    );
  }
  final txtContent = '${txtPages.join('\n\n')}\n';
  final mdContent = '${mdPages.join('\n\n')}\n';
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
  final txtStaged = await _stageText(context, 'result.txt', txtContent);
  final mdStaged = await _stageText(context, 'result.md', mdContent);
  context.cancel.throwIfCancelled();
  final outputs = <String>[
    await _commitResult(context, staged: txtStaged, targetPath: txtTarget),
    await _commitResult(context, staged: mdStaged, targetPath: mdTarget),
  ];
  final totalBlocks = pages.fold<int>(
    0,
    (sum, page) => sum + page.blocks.length,
  );
  final fullText = _joinPageTexts(pages);
  await _recordOcrHistory(
    context,
    source: source,
    jobKind: 'ocr.books',
    language: _languageCode(language),
    pages: pages.length,
    blocks: totalBlocks,
    chars: fullText.length,
    outputs: outputs,
  );
  context.progress(1.0, stage: 'Готово');
  context.log(
    'info',
    'Книга распознана: страниц ${pages.length}, блоков $totalBlocks, '
        'символов ${fullText.length}',
  );
  return JobOutcome(
    outputs: outputs,
    bytesIn: bytesIn,
    bytesOut: await _totalBytes(outputs),
    metrics: <String, Object?>{
      'books': 1,
      'pages': pages.length,
      'ocr_pages': pages.length,
      'blocks': totalBlocks,
      'chars': fullText.length,
      'ignored_blocks': _ignoredBlocksCount(pages),
      'engine': ocrEngine.id,
      'language': _languageCode(language),
      'source_format': sourceFormat,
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
