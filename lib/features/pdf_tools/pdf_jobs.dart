import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../../core/convert/conversion_registry.dart';
import '../../core/data/rename_template.dart';
import '../../core/error/app_exception.dart';
import '../../core/io/output_planner.dart';
import '../../core/jobs/job_queue.dart';
import '../../core/logging/app_logger.dart';
import '../../core/pdf/pades_signer.dart';
import '../../core/pdf/pdf_auto_ops.dart';
import '../../core/pdf/pdf_extraction.dart';
import '../../core/pdf/pdf_overlay_builder.dart';
import '../../core/pdf/pdf_print_layout.dart';
import '../../core/pdf/pdf_print_vector.dart';
import '../../core/pdf/pdf_redaction_planner.dart';
import '../../core/pdf/pdf_timestamp.dart';
import '../../core/pdf/pdfa_validator.dart';
import '../../core/pdf/pii_detector.dart';
import '../../core/pdf/stamp_image_processor.dart';
import '../../core/pdf/text_diff.dart';
import '../../core/qr/qr_codec.dart';
import '../../core/security/secure_cards_service.dart';
import '../../engines/pdf/pdf_engine.dart';
import '../../engines/pdf/pdf_extraction_service.dart';
import 'pdf_plan_codec.dart';

/// Регистрирует обработчики заданий PDF-студии в общей очереди.
///
/// Все операции неразрушающие: исходники только читаются, результаты
/// готовятся в `.omniforge/temp/<job>/`, проверяются по SHA-256 и атомарно
/// переносятся в целевой путь.
void registerPdfJobHandlers(
  JobQueueService queue,
  PdfEngine engine, {
  SecureCardsService? secureCards,
  PdfExtractionService? extractionService,
  TimestampClient? timestampClient,
}) {
  queue.registerHandler('pdf.merge', (c) => _merge(c, engine, queue));
  queue.registerHandler('pdf.split', (c) => _split(c, engine));
  queue.registerHandler('pdf.compress', (c) => _compress(c, engine));
  queue.registerHandler('pdf.encrypt', (c) => _encrypt(c, engine));
  queue.registerHandler('pdf.decrypt', (c) => _decrypt(c, engine));
  queue.registerHandler('pdf.redact', (c) => _redact(c, engine));
  queue.registerHandler(
    'pdf.sanitizeMetadata',
    (c) => _sanitizeMetadata(c, engine),
  );
  queue.registerHandler('pdf.toPdfA', (c) => _toPdfA(c, engine));
  queue.registerHandler('pdf.validatePdfA', (c) => _validatePdfA(c, engine));
  queue.registerHandler('pdf.pagePlan', (c) => _applyPagePlan(c, engine));
  queue.registerHandler('pdf.watermark', (c) => _watermark(c, engine));
  queue.registerHandler('pdf.pageNumbers', (c) => _pageNumbers(c, engine));
  queue.registerHandler('pdf.bates', (c) => _bates(c, engine));
  queue.registerHandler(
    'pdf.signatureStamp',
    (c) => _signatureStamp(c, engine),
  );
  queue.registerHandler(
    'pdf.fillForm',
    (c) => _fillForm(c, engine, secureCards),
  );
  queue.registerHandler('pdf.diff', (c) => _diff(c, engine));
  queue.registerHandler('pdf.print', (c) => _printLayout(c, engine));
  queue.registerHandler('pdf.qrSplit', (c) => _qrSplit(c, engine));
  queue.registerHandler('pdf.qrSheets', (c) => _qrSheets(c));
  queue.registerHandler('pdf.repair', (c) => _repair(c, engine));
  queue.registerHandler('pdf.linearize', (c) => _linearize(c, engine));
  queue.registerHandler(
    'pdf.extract',
    (c) => _extractPdf(c, engine, extractionService),
  );
  queue.registerHandler('pdf.metadata', (c) => _metadataJob(c, engine));
  queue.registerHandler('pdf.toImages', (c) => _toImages(c, engine));
  queue.registerHandler('pdf.flatten', (c) => _flattenJob(c, engine));
  queue.registerHandler(
    'pdf.sign',
    (c) => _signPdf(c, engine, timestampClient),
  );
  queue.registerHandler(
    'pdf.accessibility',
    (c) => _accessibilityJob(c, engine),
  );
  queue.registerHandler('pdf.removeBlank', (c) => _removeBlankJob(c, engine));
  queue.registerHandler('pdf.autoRotate', (c) => _autoRotateJob(c, engine));
}

/* --------------------------------------------------------------- helpers */

Future<File> _requireSource(JobRunContext context) async {
  final sourcePath = context.sourcePath;
  if (sourcePath == null) {
    throw const EngineException('Не указан исходный PDF-файл.');
  }
  final file = File(sourcePath);
  if (!await file.exists()) {
    throw EngineException('Исходный PDF не найден: $sourcePath');
  }
  return file;
}

List<String> _stringList(dynamic raw) {
  if (raw is! List) return const <String>[];
  return raw
      .map((item) => item == null ? '' : '$item'.trim())
      .where((item) => item.isNotEmpty)
      .toList(growable: false);
}

String? _password(JobRunContext context, [String key = 'password']) {
  final value = context.stringOption(key);
  return value == null || value.isEmpty ? null : value;
}

double _doubleOption(
  JobRunContext context,
  String key,
  double fallback, {
  String? label,
}) {
  final raw = context.input[key];
  if (raw == null) return fallback;
  if (raw is num) {
    if (!raw.isFinite) throw EngineException('Некорректное число: $key.');
    return raw.toDouble();
  }
  final text = '$raw'.trim().replaceAll(',', '.');
  if (text.isEmpty) return fallback;
  final parsed = double.tryParse(text);
  if (parsed == null || !parsed.isFinite) {
    throw EngineException('Некорректное числовое значение «${label ?? key}».');
  }
  return parsed;
}

int _colorOption(JobRunContext context, String key, int fallback) {
  final raw = context.input[key];
  if (raw == null) return fallback;
  if (raw is int) return raw;
  if (raw is num) return raw.toInt();
  final text = '$raw'.trim();
  if (text.startsWith('#')) {
    final hex = text.substring(1);
    final normalized = hex.length == 6 ? 'FF$hex' : hex;
    final parsed = int.tryParse(normalized, radix: 16);
    if (parsed != null) return parsed;
  }
  final parsed = int.tryParse(text);
  return parsed ?? fallback;
}

PdfHAlign _parseAlign(String? raw, PdfHAlign fallback) {
  switch ((raw ?? '').trim().toLowerCase()) {
    case 'left':
      return PdfHAlign.left;
    case 'center':
    case 'centre':
      return PdfHAlign.center;
    case 'right':
      return PdfHAlign.right;
    default:
      return fallback;
  }
}

File _stageFile(JobRunContext context, String name) =>
    File(context.workspace.resolveInside(context.workspace.outputDir, name));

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

Future<String> _commitPdf(
  JobRunContext context, {
  required File source,
  required File staged,
  required String suffix,
}) async {
  final targetPath = planOutputPath(
    sourcePath: source.path,
    outputDir: context.stringOption('outputDir'),
    extension: '.pdf',
    suffix: suffix,
  );
  return _commitResult(context, staged: staged, targetPath: targetPath);
}

Future<List<PdfSize>> _pageSizes(
  PdfEngine engine,
  File source, {
  String? password,
  dynamic cancel,
}) async {
  final geometries = await engine.pageGeometries(
    source,
    password: password,
    cancel: cancel,
  );
  if (geometries.isEmpty) {
    throw const EngineException('В PDF не найдено ни одной страницы.');
  }
  return <PdfSize>[
    for (final geometry in geometries) PdfSize(geometry.width, geometry.height),
  ];
}

String _fmtBytes(int bytes) {
  if (bytes < 1024) return '$bytes Б';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} КБ';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} МБ';
}

/* ------------------------------------------------------------------ merge */

Future<JobOutcome> _merge(
  JobRunContext context,
  PdfEngine engine,
  JobQueueService queue,
) async {
  final sources = _stringList(context.input['sources']);
  if (sources.length < 2) {
    throw const EngineException(
      'Для объединения выберите не менее двух файлов (PDF, документы или '
      'изображения).',
    );
  }
  final files = <File>[];
  var bytesIn = 0;
  var convertedCount = 0;
  Directory? convertedDir;
  for (final path in sources) {
    final file = File(path);
    if (!await file.exists()) {
      throw EngineException('Исходный файл не найден: $path');
    }
    bytesIn += await file.length();
    final ext = ConversionRegistry.extensionOfPath(path);
    if (ext == 'pdf') {
      files.add(file);
      continue;
    }
    final routes = ConversionRegistry.routesFor(ext, 'pdf');
    if (routes.isEmpty) {
      throw EngineException(
        'Формат «${ext.isEmpty ? p.basename(path) : ext}» не поддерживается '
        'для объединения в PDF (нужны PDF, офисные документы, книги, DjVu или '
        'изображения).',
      );
    }
    convertedDir ??= Directory(
      context.workspace.resolveInside(
        context.workspace.outputDir,
        '_merge_converted',
      ),
    );
    await convertedDir.create(recursive: true);
    context.log(
      'info',
      'Конвертация ${p.basename(path)} ($ext → pdf) для объединения',
    );
    final JobOutcome outcome;
    try {
      outcome = await queue.runInline(
        'convert.file',
        <String, Object?>{
          'source': path,
          'targetFormat': 'pdf',
          'outputDir': convertedDir.path,
        },
        cancel: context.cancel,
        pipelineId: context.pipelineId,
        onProgress: (fraction, {stage}) => context.progress(
          fraction * 0.5 + (convertedCount / sources.length) * 0.1,
          stage: stage ?? 'Конвертация ${p.basename(path)}',
        ),
        onLog: context.log,
      );
    } on CancelledException {
      rethrow;
    } on Object catch (error) {
      if (context.cancel.isCancelled) {
        context.cancel.throwIfCancelled();
      }
      final detail = error is AppException
          ? error.message
          : (error is FormatException ? error.message : '$error');
      throw EngineException(
        'Не удалось конвертировать «${p.basename(path)}» в PDF для '
        'объединения: $detail',
        cause: error,
      );
    }
    if (outcome.outputs.isEmpty) {
      throw EngineException(
        'Конвертация «${p.basename(path)}» в PDF не вернула файл.',
      );
    }
    final converted = File(outcome.outputs.first);
    if (!await converted.exists()) {
      throw EngineException(
        'Конвертированный PDF для «${p.basename(path)}» не найден.',
      );
    }
    files.add(converted);
    convertedCount++;
    context.cancel.throwIfCancelled();
  }
  context.log(
    'info',
    'Объединение ${files.length} файлов'
        '${convertedCount > 0 ? ' (сконвертировано в PDF: $convertedCount)' : ''}: '
        '${sources.map((s) => p.basename(s)).join(', ')}',
  );
  context.progress(0.6, stage: 'Объединение PDF');
  final staged = _stageFile(context, 'merged.pdf');
  await engine.merge(files, staged, cancel: context.cancel);
  context.cancel.throwIfCancelled();
  context.progress(0.85, stage: 'Проверка целостности');
  final info = await engine.info(staged, cancel: context.cancel);
  if (info.pageCount <= 0) {
    throw const EngineException('Объединённый PDF не содержит страниц.');
  }
  final committed = await _commitPdf(
    context,
    source: File(sources.first),
    staged: staged,
    suffix: '_merged',
  );
  final bytesOut = await File(committed).length();
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'inputs': files.length,
      'converted': convertedCount,
      'pages': info.pageCount,
      'output_bytes': bytesOut,
    },
  );
}

/* ------------------------------------------------------------------ split */

Future<JobOutcome> _split(JobRunContext context, PdfEngine engine) async {
  final source = await _requireSource(context);
  final password = _password(context);
  final mode = (context.stringOption('mode') ?? 'ranges').toLowerCase();
  final info = await engine.info(
    source,
    password: password,
    cancel: context.cancel,
  );
  final pageCount = info.pageCount;
  if (pageCount <= 0) {
    throw const EngineException('В PDF не найдено страниц.');
  }
  final outputDir = context.stringOption('outputDir');
  final bytesIn = await source.length();
  final work = Directory(
    context.workspace.resolveInside(
      context.workspace.outputDir,
      '_split_${DateTime.now().microsecondsSinceEpoch}',
    ),
  );
  await work.create(recursive: true);
  var stagedCounter = 0;

  Future<String> extractAndCommit({
    required List<int> pages,
    required String suffix,
  }) async {
    if (pages.isEmpty) {
      throw const EngineException('Пустая выборка страниц PDF.');
    }
    final staged = File(p.join(work.path, 'part_${++stagedCounter}.pdf'));
    await engine.extractPages(
      source,
      pages,
      staged,
      password: password,
      cancel: context.cancel,
    );
    context.cancel.throwIfCancelled();
    final targetPath = planOutputPath(
      sourcePath: source.path,
      outputDir: outputDir,
      extension: '.pdf',
      suffix: suffix,
    );
    return _commitResult(context, staged: staged, targetPath: targetPath);
  }

  final outputs = <String>[];
  final labels = <String>[];
  final metrics = <String, Object?>{'mode': mode, 'source_pages': pageCount};

  switch (mode) {
    case 'ranges':
      final raw = context.stringOption('ranges') ?? '';
      final selections = parsePdfPageRanges(raw, pageCount);
      context.log(
        'info',
        'Разбиение по диапазонам: ${selections.map((s) => s.label).join(', ')}',
      );
      for (var i = 0; i < selections.length; i++) {
        final selection = selections[i];
        context.progress(
          0.05 + 0.85 * i / selections.length,
          stage: 'Диапазон ${selection.label}',
        );
        outputs.add(
          await extractAndCommit(
            pages: selection.pages,
            suffix:
                '_part${(i + 1).toString().padLeft(2, '0')}_${selection.label}',
          ),
        );
        labels.add(selection.label);
      }
      break;

    case 'steps':
      final step = context.intOption('step') ?? 1;
      if (step < 1) {
        throw const EngineException('Шаг разбиения должен быть больше нуля.');
      }
      final totalParts = (pageCount / step).ceil();
      context.log('info', 'Разбиение по $step стр.: частей $totalParts');
      for (var part = 0; part * step < pageCount; part++) {
        final start = part * step;
        final end = math.min(start + step, pageCount);
        final label = '${start + 1}-$end';
        context.progress(
          0.05 + 0.85 * part / totalParts,
          stage: 'Часть ${part + 1} из $totalParts',
        );
        outputs.add(
          await extractAndCommit(
            pages: <int>[for (var page = start; page < end; page++) page],
            suffix: '_part${(part + 1).toString().padLeft(2, '0')}_$label',
          ),
        );
        labels.add(label);
      }
      break;

    case 'bookmarks':
      final depthRaw = context.input['bookmarkDepth'];
      int bookmarkDepth = 0;
      if (depthRaw != null) {
        final int? parsed;
        if (depthRaw is int) {
          parsed = depthRaw;
        } else if (depthRaw is double &&
            depthRaw.isFinite &&
            depthRaw == depthRaw.truncateToDouble()) {
          parsed = depthRaw.toInt();
        } else if (depthRaw is String) {
          parsed = int.tryParse(depthRaw.trim());
        } else {
          parsed = null;
        }
        if (parsed == null || parsed < 0 || parsed > 6) {
          throw const EngineException(
            'Глубина закладок должна быть от 1 до 6 (0 — все уровни).',
          );
        }
        bookmarkDepth = parsed;
      }
      final outlines = await engine.outlines(
        source,
        password: password,
        cancel: context.cancel,
      );
      final targets = <({String title, int pageIndex})>[];
      void collect(List<PdfOutlineItem> items, int level) {
        if (bookmarkDepth > 0 && level > bookmarkDepth) return;
        for (final item in items) {
          final index = item.pageIndex;
          if (index != null && index >= 0 && index < pageCount) {
            targets.add((title: item.title.trim(), pageIndex: index));
          }
          collect(item.children, level + 1);
        }
      }

      collect(outlines, 1);
      metrics['bookmark_depth'] = bookmarkDepth;
      if (targets.isEmpty) {
        throw const EngineException(
          'В PDF не найдено закладок с указанием страниц.',
        );
      }
      // Несколько закладок на одну страницу объединяем в один раздел, чтобы
      // не дублировать страницы в результатах разбиения.
      final titlesByPage = <int, List<String>>{};
      for (final target in targets) {
        titlesByPage
            .putIfAbsent(target.pageIndex, () => <String>[])
            .add(target.title);
      }
      final starts = titlesByPage.keys.toList()..sort();
      final sections = <({String title, int start, int end})>[];
      if (starts.first > 0) {
        sections.add((title: 'Начало', start: 0, end: starts.first - 1));
      }
      for (var i = 0; i < starts.length; i++) {
        final start = starts[i];
        final end = i + 1 < starts.length ? starts[i + 1] - 1 : pageCount - 1;
        final titles = titlesByPage[start]!
            .where((title) => title.isNotEmpty)
            .toList(growable: false);
        sections.add((
          title: titles.isEmpty
              ? 'Раздел ${sections.length + 1}'
              : titles.join(' / '),
          start: start,
          end: end,
        ));
      }
      context.log(
        'info',
        'Разбиение по закладкам: разделов ${sections.length}'
            '${bookmarkDepth > 0 ? ', глубина H$bookmarkDepth' : ', все уровни'}',
      );
      for (var i = 0; i < sections.length; i++) {
        final section = sections[i];
        final slug = pdfSafeFileSlug(section.title, maxLength: 32);
        context.progress(
          0.05 + 0.85 * i / sections.length,
          stage: 'Раздел «${section.title}»',
        );
        outputs.add(
          await extractAndCommit(
            pages: <int>[
              for (var page = section.start; page <= section.end; page++) page,
            ],
            suffix: '_part${(i + 1).toString().padLeft(2, '0')}_$slug',
          ),
        );
        labels.add(section.title);
      }
      break;

    case 'blank':
      final blankPages = <int>[];
      for (var page = 0; page < pageCount; page++) {
        context.progress(
          0.05 + 0.55 * page / pageCount,
          stage: 'Поиск белых листов ${page + 1} из $pageCount',
        );
        if (await _isBlankPage(engine, source, page, work, password, context)) {
          blankPages.add(page);
        }
      }
      if (blankPages.isEmpty) {
        throw const EngineException(
          'В PDF не найдены белые листы-разделители.',
        );
      }
      final segments = <({int start, int end})>[];
      var cursor = 0;
      for (final blank in blankPages) {
        if (blank > cursor) segments.add((start: cursor, end: blank - 1));
        cursor = blank + 1;
      }
      if (cursor < pageCount) segments.add((start: cursor, end: pageCount - 1));
      if (segments.isEmpty) {
        throw const EngineException(
          'Все страницы PDF оказались пустыми — нечего сохранять.',
        );
      }
      context.log(
        'info',
        'Найдено белых листов: ${blankPages.length}, частей: ${segments.length}',
      );
      for (var i = 0; i < segments.length; i++) {
        final segment = segments[i];
        final label = '${segment.start + 1}-${segment.end + 1}';
        context.progress(
          0.65 + 0.3 * i / segments.length,
          stage: 'Часть ${i + 1} из ${segments.length}',
        );
        outputs.add(
          await extractAndCommit(
            pages: <int>[
              for (var page = segment.start; page <= segment.end; page++) page,
            ],
            suffix: '_part${(i + 1).toString().padLeft(2, '0')}_p$label',
          ),
        );
        labels.add(label);
      }
      metrics['blank_pages'] = blankPages.length;
      break;

    case 'maxsize':
      final maxBytes = context.intOption('maxBytes');
      if (maxBytes == null || maxBytes < 1000) {
        throw const EngineException(
          'Укажите максимальный размер части PDF (не менее 1000 байт).',
        );
      }
      final parts = <({int start, int end})>[];
      var start = 0;
      var probeCounter = 0;
      while (start < pageCount) {
        context.progress(
          0.05 + 0.6 * start / pageCount,
          stage: 'Подбор части с ${start + 1} стр.',
        );
        var low = start;
        var high = pageCount - 1;
        var best = -1;
        while (low <= high) {
          final mid = (low + high) ~/ 2;
          final probe = File(p.join(work.path, 'probe_${probeCounter++}.pdf'));
          await engine.extractPages(
            source,
            <int>[for (var page = start; page <= mid; page++) page],
            probe,
            password: password,
            cancel: context.cancel,
          );
          final size = await probe.length();
          if (size <= maxBytes) {
            best = mid;
            low = mid + 1;
          } else {
            high = mid - 1;
          }
          if (await probe.exists()) await probe.delete();
        }
        if (best < 0) {
          throw EngineException(
            'Страница ${start + 1} превышает лимит ${_fmtBytes(maxBytes)}.',
          );
        }
        parts.add((start: start, end: best));
        start = best + 1;
      }
      context.log(
        'info',
        'Разбиение по размеру ≤ ${_fmtBytes(maxBytes)}: частей ${parts.length}',
      );
      for (var i = 0; i < parts.length; i++) {
        final part = parts[i];
        final label = '${part.start + 1}-${part.end + 1}';
        context.progress(
          0.65 + 0.3 * i / parts.length,
          stage: 'Часть ${i + 1} из ${parts.length}',
        );
        outputs.add(
          await extractAndCommit(
            pages: <int>[
              for (var page = part.start; page <= part.end; page++) page,
            ],
            suffix: '_part${(i + 1).toString().padLeft(2, '0')}_p$label',
          ),
        );
        labels.add(label);
      }
      metrics['max_bytes'] = maxBytes;
      break;

    default:
      throw EngineException(
        'Неизвестный режим разбиения PDF: «$mode» '
        '(допустимо ranges, steps, bookmarks, blank, maxsize).',
      );
  }

  metrics['parts'] = outputs.length;
  metrics['labels'] = labels;
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: outputs,
    bytesIn: bytesIn,
    bytesOut: 0,
    metrics: metrics,
  );
}

Future<bool> _isBlankPage(
  PdfEngine engine,
  File source,
  int pageIndex,
  Directory work,
  String? password,
  JobRunContext context,
) {
  return isPdfPageBlank(
    engine,
    source,
    pageIndex,
    work,
    password: password,
    cancel: context.cancel,
  );
}

/* --------------------------------------------------------------- compress */

Future<JobOutcome> _compress(JobRunContext context, PdfEngine engine) async {
  final source = await _requireSource(context);
  final password = _password(context);
  final presetRaw = (context.stringOption('preset') ?? 'office').toLowerCase();
  final preset = switch (presetRaw) {
    'screen' => PdfCompressionPreset.screen,
    'office' || 'ebook' => PdfCompressionPreset.office,
    'print' || 'prepress' => PdfCompressionPreset.print,
    _ => throw EngineException(
      'Неизвестный пресет сжатия «$presetRaw» (screen, office, print).',
    ),
  };
  final targetBytes = context.intOption('targetBytes');
  if (targetBytes != null && targetBytes <= 0) {
    throw const EngineException(
      'Целевой размер файла должен быть больше нуля.',
    );
  }
  final jpegQuality = context.intOption('jpegQuality');
  final dpi = context.intOption('dpi');
  final bitonal = context.boolOption('bitonalOptimize');
  final linearize = context.boolOption('linearize', fallback: true);
  context.log(
    'info',
    'Сжатие ${p.basename(source.path)} ($presetRaw'
        '${targetBytes != null ? ', цель ${_fmtBytes(targetBytes)}' : ''}'
        '${bitonal ? ', битональная оптимизация' : ''})',
  );
  final staged = _stageFile(context, 'compressed.pdf');
  final result = await engine.compress(
    source,
    staged,
    PdfCompressOptions(
      preset: preset,
      targetBytes: targetBytes,
      jpegQuality: jpegQuality,
      dpi: dpi,
      bitonalOptimize: bitonal,
      linearize: linearize,
    ),
    password: password,
    cancel: context.cancel,
    onProgress: (fraction, stage) =>
        context.progress(0.02 + fraction * 0.88, stage: stage),
  );
  context.cancel.throwIfCancelled();
  if (targetBytes != null && result.outputBytes > targetBytes) {
    throw EngineException(
      'Результат ${_fmtBytes(result.outputBytes)} превысил цель '
      '${_fmtBytes(targetBytes)}.',
    );
  }
  context.progress(0.93, stage: 'Проверка целостности');
  final committed = await _commitPdf(
    context,
    source: source,
    staged: staged,
    suffix: '_compressed',
  );
  final bytesOut = await File(committed).length();
  context.log(
    'info',
    'Итог сжатия: ${_fmtBytes(result.originalBytes)} → ${_fmtBytes(bytesOut)} '
        '(-${result.savedPercent.toStringAsFixed(1)}%, попыток ${result.attempts}, '
        'качество ${result.quality}, ${result.dpi} DPI)',
  );
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: result.originalBytes,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'preset': preset.name,
      'original_bytes': result.originalBytes,
      'output_bytes': bytesOut,
      'saved_percent': result.savedPercent,
      'attempts': result.attempts,
      'quality': result.quality,
      'dpi': result.dpi,
      'within_target': result.withinTarget,
      'bitonal_optimize': bitonal,
      'linearized': linearize,
    },
  );
}

/* --------------------------------------------------- encryption/decryption */

bool _permission(
  JobRunContext context,
  Map<dynamic, dynamic>? nested,
  String key,
  bool fallback,
) {
  final raw = nested != null && nested.containsKey(key)
      ? nested[key]
      : context.input[key];
  if (raw is bool) return raw;
  if (raw is num) return raw != 0;
  final text = '${raw ?? ''}'.trim().toLowerCase();
  if (text == 'true' || text == '1') return true;
  if (text == 'false' || text == '0') return false;
  return fallback;
}

Future<JobOutcome> _encrypt(JobRunContext context, PdfEngine engine) async {
  final source = await _requireSource(context);
  final sourcePassword = _password(context);
  final userPassword = context.stringOption('userPassword') ?? '';
  final ownerPassword = context.stringOption('ownerPassword') ?? '';
  if (userPassword.isEmpty && ownerPassword.isEmpty) {
    throw const EngineException(
      'Укажите пароль пользователя или владельца для шифрования PDF.',
    );
  }
  final nested = context.input['permissions'];
  final permissionsMap = nested is Map ? nested : null;
  final print = _permission(context, permissionsMap, 'print', true);
  final printHighQuality = _permission(
    context,
    permissionsMap,
    'printHighQuality',
    print,
  );
  final copy = _permission(context, permissionsMap, 'copy', true);
  final modify = _permission(context, permissionsMap, 'modify', true);
  final annotate = _permission(context, permissionsMap, 'annotate', true);
  final forms = _permission(context, permissionsMap, 'forms', true);
  final assemble = _permission(context, permissionsMap, 'assemble', true);
  final accessibility = _permission(
    context,
    permissionsMap,
    'accessibility',
    true,
  );
  final permissions = PdfPermissions(
    print: print,
    printHighQuality: printHighQuality,
    copy: copy,
    modify: modify,
    annotate: annotate,
    forms: forms,
    assemble: assemble,
    accessibility: accessibility,
  );
  context.log(
    'info',
    'Шифрование AES-256 ${p.basename(source.path)}: '
        '${userPassword.isNotEmpty ? 'с паролем пользователя' : 'без пароля пользователя'}'
        ', права: печать=${print ? 'да' : 'нет'}, копирование=${copy ? 'да' : 'нет'}, '
        'изменение=${modify ? 'да' : 'нет'}',
  );
  context.progress(0.2, stage: 'Шифрование AES-256');
  final staged = _stageFile(context, 'encrypted.pdf');
  await engine.encrypt(
    source,
    staged,
    PdfEncryptOptions(
      userPassword: userPassword,
      ownerPassword: ownerPassword.isEmpty ? null : ownerPassword,
      permissions: permissions,
    ),
    password: sourcePassword,
    cancel: context.cancel,
  );
  context.cancel.throwIfCancelled();
  context.progress(0.9, stage: 'Проверка целостности');
  final committed = await _commitPdf(
    context,
    source: source,
    staged: staged,
    suffix: '_encrypted',
  );
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: await source.length(),
    bytesOut: await File(committed).length(),
    metrics: <String, Object?>{
      'encryption': 'AES-256',
      'user_password_set': userPassword.isNotEmpty,
      'owner_password_set': ownerPassword.isNotEmpty,
      'print': print,
      'print_high_quality': printHighQuality,
      'copy': copy,
      'modify': modify,
      'annotate': annotate,
      'forms': forms,
      'assemble': assemble,
      'accessibility': accessibility,
    },
  );
}

Future<JobOutcome> _decrypt(JobRunContext context, PdfEngine engine) async {
  final source = await _requireSource(context);
  final password = context.stringOption('password');
  if (password == null || password.isEmpty) {
    throw const EngineException('Укажите пароль для снятия защиты PDF.');
  }
  context.log('info', 'Снятие пароля/защиты ${p.basename(source.path)}');
  context.progress(0.2, stage: 'Расшифровка PDF');
  final staged = _stageFile(context, 'decrypted.pdf');
  await engine.decrypt(
    source,
    staged,
    password: password,
    cancel: context.cancel,
  );
  context.cancel.throwIfCancelled();
  final info = await engine.info(staged, cancel: context.cancel);
  if (info.encrypted) {
    throw const EngineException('PDF остался зашифрованным после расшифровки.');
  }
  context.progress(0.9, stage: 'Проверка целостности');
  final committed = await _commitPdf(
    context,
    source: source,
    staged: staged,
    suffix: '_decrypted',
  );
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: await source.length(),
    bytesOut: await File(committed).length(),
    metrics: <String, Object?>{'encrypted': false, 'pages': info.pageCount},
  );
}

/* ----------------------------------------------------------------- redact */

Set<PiiType>? _parsePiiTypes(JobRunContext context) {
  final raw = context.input['piiTypes'];
  if (raw == null) return null;
  if (raw is! List) {
    throw const EngineException('Список типов PII должен быть массивом.');
  }
  final names = raw.map((item) => '$item'.trim()).where((s) => s.isNotEmpty);
  final result = <PiiType>{};
  for (final name in names) {
    final match = PiiType.values.where((type) => type.name == name);
    if (match.isEmpty) {
      throw EngineException('Неизвестный тип персональных данных: «$name».');
    }
    result.add(match.first);
  }
  return result.isEmpty ? null : result;
}

Future<JobOutcome> _redact(JobRunContext context, PdfEngine engine) async {
  final source = await _requireSource(context);
  final password = _password(context);
  final autoPii = context.boolOption('autoPii');
  final regions = <PdfRedactionRegion>[];
  final countsByType = <String, int>{};
  var matchedPii = 0;
  var customMatches = 0;
  final customPatterns = <RegExp>[];
  final customRaw = context.input['customRegex'];
  if (customRaw != null) {
    if (customRaw is! List) {
      throw const EngineException(
        'Поле customRegex должно быть массивом строк.',
      );
    }
    if (customRaw.length > 32) {
      throw const EngineException(
        'Слишком много правил customRegex (максимум 32).',
      );
    }
    for (final raw in customRaw) {
      if (raw is! String || raw.trim().isEmpty) {
        throw const EngineException(
          'Правило customRegex должно быть непустой строкой.',
        );
      }
      if (raw.length > 512) {
        throw const EngineException(
          'Правило customRegex длиннее 512 символов.',
        );
      }
      try {
        customPatterns.add(RegExp(raw));
      } on FormatException catch (error) {
        throw EngineException(
          'Некорректное регулярное выражение customRegex: ${error.message}',
          cause: error,
        );
      }
    }
  }

  PdfStructuredText? structured;
  if (autoPii || customPatterns.isNotEmpty) {
    structured = await engine.extractStructured(
      source,
      password: password,
      cancel: context.cancel,
    );
  }
  if (autoPii && structured != null) {
    final plan = PdfRedactionPlanner.fromPii(
      structured,
      types: _parsePiiTypes(context),
    );
    regions.addAll(plan.regions);
    matchedPii = plan.matches.length;
    for (final entry in plan.countsByType.entries) {
      countsByType[entry.key.name] = entry.value;
    }
    context.log(
      'info',
      plan.isEmpty
          ? 'Автопоиск PII: совпадений не найдено'
          : 'Автопоиск PII: ${plan.count} област(ей) — '
                '${plan.countsByType.entries.map((e) => '${e.key.name}: ${e.value}').join(', ')}',
    );
  }
  if (customPatterns.isNotEmpty && structured != null) {
    final customPlan = PdfRedactionPlanner.fromCustomPatterns(
      structured,
      customPatterns,
    );
    regions.addAll(customPlan.regions);
    customMatches = customPlan.count;
    countsByType['custom'] = customMatches;
    context.log(
      'info',
      customMatches == 0
          ? 'Автопоиск по custom_regex: совпадений не найдено'
          : 'Автопоиск по custom_regex: областей $customMatches '
                '(правил ${customPatterns.length})',
    );
  }

  final manualRaw = context.input['regions'];
  if (manualRaw is List) {
    for (var i = 0; i < manualRaw.length; i++) {
      final raw = manualRaw[i];
      if (raw is! Map) {
        throw EngineException(
          'Область редакции №${i + 1} должна быть объектом.',
        );
      }
      double numValue(String key) {
        final value = raw[key];
        if (value is num) return value.toDouble();
        final parsed = double.tryParse('${value ?? ''}'.replaceAll(',', '.'));
        if (parsed == null || !parsed.isFinite) {
          throw EngineException(
            'Область редакции №${i + 1}: некорректное поле «$key».',
          );
        }
        return parsed;
      }

      final pageValue = raw['pageIndex'];
      final page = pageValue is num
          ? pageValue.toInt()
          : int.tryParse('${pageValue ?? ''}');
      if (page == null || page < 0) {
        throw EngineException(
          'Область редакции №${i + 1}: некорректный номер страницы.',
        );
      }
      final fill = raw['fillArgb'];
      regions.add(
        PdfRedactionRegion(
          pageIndex: page,
          left: numValue('left'),
          top: numValue('top'),
          right: numValue('right'),
          bottom: numValue('bottom'),
          label: raw['label']?.toString(),
          fillArgb: fill is num ? fill.toInt() : 0xFF000000,
        ).normalized(),
      );
    }
  }
  if (regions.isEmpty) {
    throw const EngineException(
      'Не заданы области редакции и не найдено персональных данных для скрытия.',
    );
  }
  context.log(
    'info',
    'Необратимая редакция ${p.basename(source.path)}: областей ${regions.length}',
  );
  if (engine.redactionRasterizes) {
    context.log(
      'warn',
      'Редакция на Android растеризует страницы с областями (текст '
          'заменяется растровым изображением) — метрика redaction_rasterized.',
    );
  }
  final staged = _stageFile(context, 'redacted.pdf');
  await engine.redact(
    source,
    staged,
    regions,
    password: password,
    cancel: context.cancel,
    onProgress: (fraction, stage) =>
        context.progress(0.05 + fraction * 0.82, stage: stage),
  );
  context.cancel.throwIfCancelled();
  context.progress(0.92, stage: 'Проверка целостности');
  final committed = await _commitPdf(
    context,
    source: source,
    staged: staged,
    suffix: '_redacted',
  );
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: await source.length(),
    bytesOut: await File(committed).length(),
    metrics: <String, Object?>{
      'regions_count': regions.length,
      'auto_pii': autoPii,
      'pii_matches': matchedPii,
      'custom_regex_matches': customMatches,
      'pii_counts': countsByType,
      'redaction_rasterized': engine.redactionRasterizes,
    },
  );
}

/* ----------------------------------------------------- metadata / PDF-A */

Future<JobOutcome> _sanitizeMetadata(
  JobRunContext context,
  PdfEngine engine,
) async {
  final source = await _requireSource(context);
  final password = _password(context);
  final before = await engine.info(
    source,
    password: password,
    cancel: context.cancel,
  );
  context.log(
    'info',
    'Очистка метаданных PDF: тегов ${before.metadata.length}, '
        'вложений/закладок не затрагиваем',
  );
  context.progress(0.2, stage: 'Очистка Info/XMP/вложений');
  final staged = _stageFile(context, 'sanitized.pdf');
  await engine.sanitizeMetadata(
    source,
    staged,
    password: password,
    cancel: context.cancel,
  );
  context.cancel.throwIfCancelled();
  final after = await engine.info(staged, cancel: context.cancel);
  if (after.metadata.isNotEmpty) {
    context.log(
      'warn',
      'После очистки остались метаданные: ${after.metadata.keys.join(', ')}',
    );
  }
  context.progress(0.9, stage: 'Проверка целостности');
  final committed = await _commitPdf(
    context,
    source: source,
    staged: staged,
    suffix: '_sanitized',
  );
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: await source.length(),
    bytesOut: await File(committed).length(),
    metrics: <String, Object?>{
      'metadata_before': before.metadata.length,
      'metadata_after': after.metadata.length,
      'pages': after.pageCount,
    },
  );
}

Future<File> _resolveIcc(JobRunContext context, Directory work) async {
  final explicit = context.stringOption('iccPath');
  if (explicit != null) {
    final file = File(explicit);
    if (!await file.exists()) {
      throw EngineException('ICC-профиль не найден: $explicit');
    }
    return file;
  }
  final candidates = <String>[
    'assets/icc/sRGB2014.icc',
    p.join(
      p.dirname(Platform.resolvedExecutable),
      'data',
      'flutter_assets',
      'assets',
      'icc',
      'sRGB2014.icc',
    ),
    p.join(
      Directory.current.path,
      'data',
      'flutter_assets',
      'assets',
      'icc',
      'sRGB2014.icc',
    ),
  ];
  for (final candidate in candidates) {
    final file = File(candidate);
    if (await file.exists()) return file;
  }
  try {
    final data = await rootBundle.load('assets/icc/sRGB2014.icc');
    final bytes = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    final file = File(p.join(work.path, 'sRGB2014.icc'));
    await file.writeAsBytes(bytes, flush: true);
    return file;
  } on Object catch (error) {
    AppLogger.debug('pdf', 'ICC-профиль из ресурсов недоступен: $error');
  }
  throw const EngineException(
    'Не найден ICC-профиль sRGB (assets/icc/sRGB2014.icc).',
  );
}

Future<JobOutcome> _toPdfA(JobRunContext context, PdfEngine engine) async {
  final source = await _requireSource(context);
  final password = _password(context);
  final conformance = (context.stringOption('conformance') ?? '2b')
      .toLowerCase();
  if (!RegExp(r'^[123][bu]$').hasMatch(conformance)) {
    throw EngineException(
      'Некорректный профиль PDF/A: «$conformance» (ожидается 1b, 2b, 2u, 3b).',
    );
  }
  final work = Directory(
    context.workspace.resolveInside(
      context.workspace.outputDir,
      '_pdfa_${DateTime.now().microsecondsSinceEpoch}',
    ),
  );
  await work.create(recursive: true);
  final icc = await _resolveIcc(context, work);
  context.log(
    'info',
    'Экспорт PDF/A-$conformance: ${p.basename(source.path)} '
        '(ICC ${p.basename(icc.path)})',
  );
  context.progress(0.15, stage: 'Проверка шрифтов и ICC');
  final staged = _stageFile(context, 'pdfa.pdf');
  await engine.convertToPdfA(
    source,
    staged,
    conformance: conformance,
    iccProfile: icc,
    password: password,
    cancel: context.cancel,
  );
  context.cancel.throwIfCancelled();
  final nonEmbedded = await engine.nonEmbeddedFonts(
    staged,
    cancel: context.cancel,
  );
  final report = PdfAValidator.analyze(
    await staged.readAsBytes(),
    encrypted: (await engine.info(staged, cancel: context.cancel)).encrypted,
    nonEmbeddedFonts: nonEmbedded,
  );
  if (!report.valid) {
    throw EngineException(
      'PDF/A не прошёл структурную проверку: ${report.issues.join(' ')}',
    );
  }
  context.log('warn', PdfAValidator.structuralOnlyWarning);
  context.progress(0.9, stage: 'Проверка целостности');
  final committed = await _commitPdf(
    context,
    source: source,
    staged: staged,
    suffix: '_pdfa_$conformance',
  );
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: await source.length(),
    bytesOut: await File(committed).length(),
    metrics: <String, Object?>{
      'conformance': conformance,
      'pdfa_part': report.part,
      'pdfa_conformance': report.conformance,
      'structural_validation': report.valid,
      'structuralOnly': true,
      'certified': false,
      'non_embedded_fonts': nonEmbedded,
    },
  );
}

Future<JobOutcome> _validatePdfA(
  JobRunContext context,
  PdfEngine engine,
) async {
  final source = await _requireSource(context);
  final password = _password(context);
  context.progress(0.15, stage: 'Чтение и анализ PDF');
  String? openError;
  PdfInfo? info;
  try {
    info = await engine.info(
      source,
      password: password,
      cancel: context.cancel,
    );
  } on AppException catch (error) {
    openError = error.message;
  }
  final bytes = await source.readAsBytes();
  var pdfValid = false;
  final nonEmbedded = info == null
      ? const <String>[]
      : await engine.nonEmbeddedFonts(
          source,
          password: password,
          cancel: context.cancel,
        );
  PdfAValidationReport report;
  if (info == null) {
    report = PdfAValidator.analyze(
      bytes,
      encrypted: false,
      knownIssue: <String>[
        'PDF не открывается: ${openError ?? 'неизвестная ошибка'}.',
      ],
    );
  } else {
    pdfValid = await engine.validate(
      source,
      password: password,
      cancel: context.cancel,
    );
    report = PdfAValidator.analyze(
      bytes,
      encrypted: info.encrypted,
      nonEmbeddedFonts: nonEmbedded,
      knownIssue: <String>[
        if (!pdfValid) 'Структурная проверка PDF выявила ошибки.',
      ],
    );
  }
  final lines = <String>[
    'Проверка PDF/A (структурная, без сертификации ISO 19005 / veraPDF)',
    'Файл: ${p.basename(source.path)}',
    'Размер: ${_fmtBytes(bytes.length)}',
    'Страниц: ${info?.pageCount ?? '—'}',
    'PDF валиден: ${pdfValid ? 'да' : 'нет'}',
    'Зашифрован: ${info?.encrypted == true ? 'да' : 'нет'}',
    'Версия PDF/A: ${report.versionLabel}',
    'XMP pdfaid: ${report.hasXmpMarker ? 'да' : 'нет'}',
    'OutputIntent GTS_PDFA1: ${report.hasOutputIntent ? 'да' : 'нет'}',
    'ICC DestOutputProfile: ${report.hasIccProfile ? 'да' : 'нет'}',
    'Итог PDF/A: ${report.valid ? 'соответствует (структурно)' : 'не соответствует'}',
    ...report.warnings.map((warning) => 'Предупреждение: $warning'),
  ];
  if (report.issues.isNotEmpty) {
    lines.add('Замечания:');
    for (final issue in report.issues) {
      lines.add('— $issue');
    }
  }
  context.progress(0.75, stage: 'Сохранение отчёта');
  final staged = _stageFile(context, 'validation_report.txt');
  await staged.writeAsString(
    '${lines.join('\n')}\n',
    encoding: utf8,
    flush: true,
  );
  final targetPath = planOutputPath(
    sourcePath: source.path,
    outputDir: context.stringOption('outputDir'),
    extension: '.txt',
    suffix: '_check',
  );
  final committed = await _commitResult(
    context,
    staged: staged,
    targetPath: targetPath,
  );
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytes.length,
    bytesOut: await File(committed).length(),
    metrics: <String, Object?>{
      'pdf_valid': pdfValid,
      'pdfa_valid': report.valid,
      'pdfa_version': report.versionLabel,
      'pdfa_part': report.part,
      'pdfa_conformance': report.conformance,
      'structuralOnly': true,
      'certified': false,
      'warnings': report.warnings,
      'non_embedded_fonts': nonEmbedded,
      'encrypted': info?.encrypted ?? false,
      'issues': report.issues,
    },
  );
}

/* --------------------------------------------------------------- page plan */

Future<JobOutcome> _applyPagePlan(
  JobRunContext context,
  PdfEngine engine,
) async {
  final source = await _requireSource(context);
  final password = _password(context);
  final rawPlan = context.input['plan'];
  if (rawPlan is! List) {
    throw const EngineException('Не передан план страниц PDF.');
  }
  final plan = parsePdfPagePlan(rawPlan);
  final geometries = await engine.pageGeometries(
    source,
    password: password,
    cancel: context.cancel,
  );
  final sourcePages = plan
      .where((item) => item.sourcePage != null)
      .map((item) => item.sourcePage!)
      .toList();
  if (sourcePages.isNotEmpty &&
      sourcePages.any((index) => index >= geometries.length)) {
    throw EngineException(
      'План ссылается на страницу вне диапазона PDF '
      '(в документе ${geometries.length} стр.).',
    );
  }
  context.log(
    'info',
    'Редактор страниц: ${plan.length} стр. результата '
        '(пустых: ${plan.where((item) => item.isBlank).length}, '
        'источник: ${geometries.length} стр.)',
  );
  final staged = _stageFile(context, 'edited.pdf');
  await engine.applyPagePlan(
    source,
    staged,
    plan,
    password: password,
    cancel: context.cancel,
    onProgress: (fraction, stage) =>
        context.progress(0.03 + fraction * 0.87, stage: stage),
  );
  context.cancel.throwIfCancelled();
  context.progress(0.93, stage: 'Проверка целостности');
  final info = await engine.info(staged, cancel: context.cancel);
  if (info.pageCount != plan.length) {
    context.log(
      'warn',
      'Число страниц результата ${info.pageCount} не совпало с планом ${plan.length}',
    );
  }
  final committed = await _commitPdf(
    context,
    source: source,
    staged: staged,
    suffix: '_edited',
  );
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: await source.length(),
    bytesOut: await File(committed).length(),
    metrics: <String, Object?>{
      'pages_in': geometries.length,
      'pages_out': info.pageCount,
      'blank_pages': plan.where((item) => item.isBlank).length,
    },
  );
}

/* --------------------------------------------------------------- overlays */

Future<JobOutcome> _watermark(JobRunContext context, PdfEngine engine) async {
  final source = await _requireSource(context);
  final password = _password(context);
  final text = context.stringOption('text');
  if (text == null) {
    throw const EngineException('Укажите текст водяного знака.');
  }
  final fontSize = _doubleOption(
    context,
    'fontSize',
    42,
    label: 'размер шрифта',
  );
  final opacity = _doubleOption(
    context,
    'opacity',
    0.18,
    label: 'прозрачность',
  );
  final angle = _doubleOption(context, 'angle', -35, label: 'угол наклона');
  final tile = context.boolOption('tile');
  final color = _colorOption(context, 'colorArgb', 0xFF1565C0);
  if (fontSize < 6 || fontSize > 400) {
    throw const EngineException('Размер шрифта водяного знака: 6…400 pt.');
  }
  if (opacity <= 0 || opacity > 1) {
    throw const EngineException('Прозрачность водяного знака: от 0.05 до 1.');
  }
  final sizes = await _pageSizes(
    engine,
    source,
    password: password,
    cancel: context.cancel,
  );
  context.log(
    'info',
    'Водяной знак «$text» на ${sizes.length} стр. '
        '(${tile ? 'плиткой' : 'по центру'}, прозрачность $opacity)',
  );
  context.progress(0.15, stage: 'Подготовка слоя');
  final overlayBytes = await PdfOverlayBuilder.watermarkPdf(
    pages: sizes,
    text: text,
    fontSize: fontSize,
    opacity: opacity,
    angleDegrees: angle,
    tile: tile,
    colorArgb: color,
  );
  final committed = await _applyOverlayBytes(
    context,
    engine,
    source: source,
    overlayBytes: overlayBytes,
    suffix: '_watermark',
    password: password,
    overlayName: 'watermark.pdf',
  );
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: await source.length(),
    bytesOut: await File(committed).length(),
    metrics: <String, Object?>{
      'pages': sizes.length,
      'text_length': text.length,
      'opacity': opacity,
      'angle': angle,
      'tile': tile,
      'font_size': fontSize,
    },
  );
}

Future<String> _applyOverlayBytes(
  JobRunContext context,
  PdfEngine engine, {
  required File source,
  required Uint8List overlayBytes,
  required String suffix,
  required String overlayName,
  String? password,
  int? fromPage,
  int? toPage,
}) async {
  final overlayFile = _stageFile(context, overlayName);
  await overlayFile.writeAsBytes(overlayBytes, flush: true);
  final staged = _stageFile(
    context,
    'overlaid_${suffix.replaceAll('.', '_')}.pdf',
  );
  context.progress(0.55, stage: 'Наложение слоя на документ');
  await engine.overlay(
    source,
    overlayFile,
    staged,
    fromPage: fromPage,
    toPage: toPage,
    password: password,
    cancel: context.cancel,
  );
  context.cancel.throwIfCancelled();
  context.progress(0.9, stage: 'Проверка целостности');
  final committed = await _commitPdf(
    context,
    source: source,
    staged: staged,
    suffix: suffix,
  );
  return committed;
}

Future<JobOutcome> _pageNumbers(JobRunContext context, PdfEngine engine) async {
  final source = await _requireSource(context);
  final password = _password(context);
  final template =
      context.stringOption('template') ?? 'Страница {page} из {total}';
  if (!template.contains('{page}') && !template.contains('{total}')) {
    context.log(
      'warn',
      'Шаблон нумерации не содержит {page}/{total} — номера будут одинаковыми',
    );
  }
  final startNumber = context.intOption('startNumber') ?? 1;
  if (startNumber < 0 || startNumber > 999999) {
    throw const EngineException('Начальный номер страницы вне диапазона.');
  }
  final align = _parseAlign(context.stringOption('align'), PdfHAlign.center);
  final fontSize = _doubleOption(
    context,
    'fontSize',
    10,
    label: 'размер шрифта',
  );
  final margin = _doubleOption(context, 'margin', 24, label: 'отступ');
  final color = _colorOption(context, 'colorArgb', 0xFF424242);
  if (fontSize < 4 || fontSize > 72) {
    throw const EngineException('Размер шрифта нумерации: 4…72 pt.');
  }
  if (margin < 0 || margin > 200) {
    throw const EngineException('Отступ нумерации: 0…200 pt.');
  }
  final sizes = await _pageSizes(
    engine,
    source,
    password: password,
    cancel: context.cancel,
  );
  context.log(
    'info',
    'Нумерация страниц: «$template», старт $startNumber, '
        'выравнивание ${align.name}, страниц ${sizes.length}',
  );
  context.progress(0.15, stage: 'Подготовка номеров');
  final overlayBytes = await PdfOverlayBuilder.pageNumbersPdf(
    pages: sizes,
    template: template,
    startNumber: startNumber,
    align: align,
    fontSize: fontSize,
    margin: margin,
    colorArgb: color,
  );
  final committed = await _applyOverlayBytes(
    context,
    engine,
    source: source,
    overlayBytes: overlayBytes,
    suffix: '_numbered',
    password: password,
    overlayName: 'page_numbers.pdf',
  );
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: await source.length(),
    bytesOut: await File(committed).length(),
    metrics: <String, Object?>{
      'pages': sizes.length,
      'start_number': startNumber,
      'align': align.name,
      'font_size': fontSize,
    },
  );
}

Future<JobOutcome> _bates(JobRunContext context, PdfEngine engine) async {
  final source = await _requireSource(context);
  final password = _password(context);
  final prefix = context.stringOption('prefix') ?? '';
  final suffix = context.stringOption('suffix') ?? '';
  final startNumber = context.intOption('startNumber') ?? 1;
  if (startNumber < 0 || startNumber > 999999999) {
    throw const EngineException('Начальный номер Бейтса вне диапазона.');
  }
  final digits = context.intOption('digits') ?? 6;
  if (digits < 1 || digits > 12) {
    throw const EngineException('Разрядность номера Бейтса: 1…12.');
  }
  final align = _parseAlign(context.stringOption('align'), PdfHAlign.right);
  final fontSize = _doubleOption(
    context,
    'fontSize',
    9,
    label: 'размер шрифта',
  );
  final margin = _doubleOption(context, 'margin', 20, label: 'отступ');
  final color = _colorOption(context, 'colorArgb', 0xFF212121);
  if (fontSize < 4 || fontSize > 72) {
    throw const EngineException('Размер шрифта Бейтса: 4…72 pt.');
  }
  if (margin < 0 || margin > 200) {
    throw const EngineException('Отступ Бейтса: 0…200 pt.');
  }
  final sizes = await _pageSizes(
    engine,
    source,
    password: password,
    cancel: context.cancel,
  );
  final sample =
      '$prefix${(startNumber + sizes.length - 1).toString().padLeft(digits, '0')}$suffix';
  context.log(
    'info',
    'Нумерация Бейтса: старт $startNumber, разрядов $digits, '
        'последний номер «$sample», страниц ${sizes.length}',
  );
  context.progress(0.15, stage: 'Подготовка номеров Бейтса');
  final overlayBytes = await PdfOverlayBuilder.batesPdf(
    pages: sizes,
    prefix: prefix,
    suffix: suffix,
    startNumber: startNumber,
    digits: digits,
    align: align,
    fontSize: fontSize,
    margin: margin,
    colorArgb: color,
  );
  final committed = await _applyOverlayBytes(
    context,
    engine,
    source: source,
    overlayBytes: overlayBytes,
    suffix: '_bates',
    password: password,
    overlayName: 'bates.pdf',
  );
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: await source.length(),
    bytesOut: await File(committed).length(),
    metrics: <String, Object?>{
      'pages': sizes.length,
      'start_number': startNumber,
      'digits': digits,
      'prefix': prefix,
      'suffix': suffix,
    },
  );
}

Future<JobOutcome> _signatureStamp(
  JobRunContext context,
  PdfEngine engine,
) async {
  final source = await _requireSource(context);
  final password = _password(context);
  final sizes = await _pageSizes(
    engine,
    source,
    password: password,
    cancel: context.cancel,
  );
  final pageOption = context.intOption('page');
  if (pageOption != null && (pageOption < 1 || pageOption > sizes.length)) {
    throw EngineException(
      'Страница для штампа вне диапазона PDF (1…${sizes.length}).',
    );
  }
  final x = _doubleOption(context, 'x', 48, label: 'координата X');
  final y = _doubleOption(context, 'y', 48, label: 'координата Y');
  final width = _doubleOption(context, 'width', 280, label: 'ширина штампа');
  final height = _doubleOption(context, 'height', 112, label: 'высота штампа');
  if (x < 0 || y < 0) {
    throw const EngineException(
      'Координаты штампа не могут быть отрицательными.',
    );
  }
  if (width < 8 || height < 8 || width > 2000 || height > 2000) {
    throw const EngineException(
      'Размер штампа должен быть в диапазоне 8…2000 pt.',
    );
  }
  final title =
      context.stringOption('title') ?? 'Документ подписан электронной подписью';
  final imagePath = context.stringOption('imagePath');
  final Uint8List? stampImage;
  final lines = <String>[];
  if (imagePath != null) {
    final imageFile = File(imagePath);
    if (!await imageFile.exists()) {
      throw EngineException('Файл изображения штампа не найден: $imagePath');
    }
    final threshold = context.intOption('threshold') ?? 235;
    final padding = context.intOption('padding') ?? 2;
    stampImage = StampImageProcessor.removeWhiteBackground(
      await imageFile.readAsBytes(),
      threshold: threshold,
      padding: padding,
    );
  } else {
    final rawLines = context.input['lines'];
    if (rawLines is List) {
      lines.addAll(_stringList(rawLines));
    } else if (rawLines is String) {
      lines.addAll(
        rawLines
            .split(RegExp(r'\r?\n'))
            .map((line) => line.trim())
            .where((line) => line.isNotEmpty),
      );
    }
    if (lines.isEmpty) {
      throw const EngineException(
        'Для штампа ЭП укажите реквизиты (lines) или изображение (imagePath).',
      );
    }
    stampImage = null;
  }
  final placement = PdfStampPlacement(x: x, y: y, width: width, height: height);
  final indices = pageOption != null
      ? <int>[pageOption - 1]
      : <int>[for (var i = 0; i < sizes.length; i++) i];
  context.log(
    'info',
    'Штамп ЭП на ${indices.length} стр.: '
        '${stampImage != null ? 'факсимиле (фон удалён)' : 'реквизиты «${lines.first}»'} '
        '(${width.round()}×${height.round()} pt @ $x,$y)',
  );
  context.progress(0.15, stage: 'Подготовка штампа');
  final work = Directory(
    context.workspace.resolveInside(
      context.workspace.outputDir,
      '_stamp_${DateTime.now().microsecondsSinceEpoch}',
    ),
  );
  await work.create(recursive: true);
  final stampFiles = <File>[];
  for (var i = 0; i < indices.length; i++) {
    final pageIndex = indices[i];
    final bytes = stampImage != null
        ? await PdfOverlayBuilder.stampImagePdf(
            pageSize: sizes[pageIndex],
            placement: placement,
            pngBytes: stampImage,
          )
        : await PdfOverlayBuilder.signatureStampPdf(
            pageSize: sizes[pageIndex],
            placement: placement,
            title: title,
            lines: lines,
          );
    final file = File(p.join(work.path, 'stamp_$i.pdf'));
    await file.writeAsBytes(bytes, flush: true);
    stampFiles.add(file);
    context.progress(
      0.15 + 0.25 * (i + 1) / indices.length,
      stage: 'Страница ${pageIndex + 1}',
    );
  }
  File overlayDoc = stampFiles.first;
  if (stampFiles.length > 1) {
    final merged = File(p.join(work.path, 'stamp_all.pdf'));
    await engine.merge(stampFiles, merged, cancel: context.cancel);
    overlayDoc = merged;
  }
  final overlayBytes = await overlayDoc.readAsBytes();
  final stageFile = await _applyOverlayBytes(
    context,
    engine,
    source: source,
    overlayBytes: overlayBytes,
    suffix: '_stamp',
    password: password,
    overlayName: 'stamp_overlay.pdf',
    fromPage: pageOption != null ? pageOption - 1 : null,
    toPage: pageOption != null ? pageOption - 1 : null,
  );
  return JobOutcome(
    outputs: <String>[stageFile],
    bytesIn: await source.length(),
    bytesOut: await File(stageFile).length(),
    metrics: <String, Object?>{
      'pages_stamped': indices.length,
      'single_page': pageOption,
      'has_image': stampImage != null,
      'width': width,
      'height': height,
      'x': x,
      'y': y,
    },
  );
}

/* -------------------------------------------------------------- forms fill */

Future<JobOutcome> _fillForm(
  JobRunContext context,
  PdfEngine engine,
  SecureCardsService? secureCards,
) async {
  final source = await _requireSource(context);
  final password = _password(context);
  final values = <String, String>{};
  final cardId = context.stringOption('cardId');
  var cardTitle = '';
  if (cardId != null) {
    if (secureCards == null) {
      throw const EngineException(
        'Сервис защищённых карточек реквизитов недоступен.',
      );
    }
    final card = await secureCards.getCard(cardId);
    if (card == null) {
      throw EngineException('Карточка реквизитов не найдена: $cardId');
    }
    cardTitle = card.title;
    values.addAll(card.fields);
  }
  final rawValues = context.input['values'];
  if (rawValues != null && rawValues is! Map) {
    throw const EngineException('Значения полей формы должны быть объектом.');
  }
  if (rawValues is Map) {
    for (final entry in rawValues.entries) {
      final name = '${entry.key}'.trim();
      if (name.isEmpty) continue;
      values[name] = entry.value == null ? '' : '${entry.value}';
    }
  }
  if (values.isEmpty) {
    throw const EngineException('Не заданы значения полей формы PDF.');
  }
  final flatten = context.boolOption('flatten', fallback: true);
  context.log(
    'info',
    'Заполнение AcroForm ${p.basename(source.path)}: полей ${values.length}'
        '${cardTitle.isNotEmpty ? ', карточка «$cardTitle»' : ''}'
        ', ${flatten ? 'с объединением (flatten)' : 'с сохранением полей'}',
  );
  context.progress(0.2, stage: 'Заполнение полей');
  final staged = _stageFile(context, 'filled_form.pdf');
  final fillResult = await engine.fillFormWithReport(
    source,
    staged,
    values,
    flatten: flatten,
    password: password,
    cancel: context.cancel,
  );
  context.cancel.throwIfCancelled();
  final unfilled = List<String>.unmodifiable(fillResult.unfilledFields);
  if (unfilled.isNotEmpty) {
    final radioSuffix = fillResult.radioFields.isEmpty
        ? ''
        : ' (radio: ${fillResult.radioFields.join(', ')})';
    context.log(
      'warn',
      'Не заполнено полей формы PDF: ${unfilled.length} — '
          '${unfilled.join(', ')}$radioSuffix',
    );
  }
  context.progress(0.9, stage: 'Проверка целостности');
  final committed = await _commitPdf(
    context,
    source: source,
    staged: staged,
    suffix: '_filled',
  );
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: await source.length(),
    bytesOut: await File(committed).length(),
    metrics: <String, Object?>{
      'fields_set': fillResult.filledFields.length,
      'fields_unfilled': unfilled,
      'fields_requested': values.length,
      'radio_fields': fillResult.radioFields,
      'flatten': flatten,
      'card_id': cardId,
    },
  );
}

/* ------------------------------------------------------------------- diff */

Future<JobOutcome> _diff(JobRunContext context, PdfEngine engine) async {
  final rawSources = context.input['sources'];
  final sources = _stringList(rawSources);
  if (sources.length != 2) {
    throw const EngineException('Для сравнения выберите ровно два PDF-файла.');
  }
  final fileA = File(sources[0]);
  final fileB = File(sources[1]);
  for (final file in <File>[fileA, fileB]) {
    if (!await file.exists()) {
      throw EngineException('Файл для сравнения не найден: ${file.path}');
    }
  }
  final mode = (context.stringOption('mode') ?? 'both').toLowerCase();
  if (mode != 'text' && mode != 'visual' && mode != 'both') {
    throw EngineException(
      'Неизвестный режим сравнения «$mode» (text, visual, both).',
    );
  }
  final textMode =
      (context.stringOption('textMode') ?? 'words').toLowerCase() == 'chars'
      ? TextDiffMode.chars
      : TextDiffMode.words;
  final dpi = context.intOption('dpi') ?? 96;
  if (dpi < 24 || dpi > 300) {
    throw const EngineException('DPI визуального сравнения: 24…300.');
  }
  final passwordA = _password(context, 'passwordA') ?? _password(context);
  final passwordB = _password(context, 'passwordB') ?? _password(context);
  final bytesIn = await fileA.length() + await fileB.length();
  final outputDir = context.stringOption('outputDir');
  final outputs = <String>[];
  final metrics = <String, Object?>{'mode': mode};

  if (mode == 'text' || mode == 'both') {
    context.progress(0.1, stage: 'Извлечение текста');
    final textA = await engine.extractText(
      fileA,
      password: passwordA,
      cancel: context.cancel,
    );
    final textB = await engine.extractText(
      fileB,
      password: passwordB,
      cancel: context.cancel,
    );
    final diff = await OffloadTasks.textDiff(
      context.offload,
      before: textA,
      after: textB,
      mode: textMode,
      cancel: context.cancel,
    );
    final report = diff.toReport(
      labelA: p.basename(fileA.path),
      labelB: p.basename(fileB.path),
    );
    final staged = _stageFile(context, 'text_diff.txt');
    await staged.writeAsString(report, encoding: utf8, flush: true);
    final targetPath = planOutputPath(
      sourcePath: fileA.path,
      outputDir: outputDir,
      extension: '.txt',
      suffix: '_diff_report',
    );
    outputs.add(
      await _commitResult(context, staged: staged, targetPath: targetPath),
    );
    metrics.addAll(<String, Object?>{
      'text_identical': diff.identical,
      'text_similarity': diff.similarity,
      'added_chars': diff.addedChars,
      'removed_chars': diff.removedChars,
      'text_mode': textMode.name,
    });
  }

  if (mode == 'visual' || mode == 'both') {
    final infoA = await engine.info(
      fileA,
      password: passwordA,
      cancel: context.cancel,
    );
    final infoB = await engine.info(
      fileB,
      password: passwordB,
      cancel: context.cancel,
    );
    final countA = infoA.pageCount;
    final countB = infoB.pageCount;
    final maxPages = math.max(countA, countB);
    if (maxPages <= 0) {
      throw const EngineException('В сравниваемых PDF нет страниц.');
    }
    final geoA = await engine.pageGeometries(
      fileA,
      password: passwordA,
      cancel: context.cancel,
    );
    final geoB = await engine.pageGeometries(
      fileB,
      password: passwordB,
      cancel: context.cancel,
    );
    final work = Directory(
      context.workspace.resolveInside(
        context.workspace.outputDir,
        '_diff_${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    await work.create(recursive: true);
    var removedTotal = 0;
    var addedTotal = 0;
    var totalPixels = 0;
    final changedPages = <int>[];
    for (var page = 0; page < maxPages; page++) {
      context.progress(
        0.2 + 0.7 * page / maxPages,
        stage: 'Сравнение страницы ${page + 1} из $maxPages',
      );
      final hasA = page < countA;
      final hasB = page < countB;
      final pngA = File(p.join(work.path, 'a_$page.png'));
      final pngB = File(p.join(work.path, 'b_$page.png'));
      if (hasA) {
        await engine.renderPage(
          fileA,
          page,
          pngA,
          dpi: dpi,
          password: passwordA,
          cancel: context.cancel,
        );
      } else {
        await _writeBlankPng(pngA, geoB[page], dpi);
      }
      if (hasB) {
        await engine.renderPage(
          fileB,
          page,
          pngB,
          dpi: dpi,
          password: passwordB,
          cancel: context.cancel,
        );
      } else {
        await _writeBlankPng(pngB, geoA[page], dpi);
      }
      final diffPng = File(p.join(work.path, 'diff_$page.png'));
      final beforeBytes = await pngA.readAsBytes();
      final afterBytes = await pngB.readAsBytes();
      context.cancel.throwIfCancelled();
      final result = await OffloadTasks.imageDiff(
        context.offload,
        beforePng: beforeBytes,
        afterPng: afterBytes,
        cancel: context.cancel,
      );
      await diffPng.parent.create(recursive: true);
      await diffPng.writeAsBytes(result.pngBytes, flush: true);
      removedTotal += result.removedPixels;
      addedTotal += result.addedPixels;
      totalPixels += result.totalPixels;
      if (result.removedPixels > 0 || result.addedPixels > 0) {
        changedPages.add(page + 1);
      }
      final targetPath = planOutputPath(
        sourcePath: fileA.path,
        outputDir: outputDir,
        extension: '.png',
        suffix: '_diff_p${page + 1}',
      );
      outputs.add(
        await _commitResult(context, staged: diffPng, targetPath: targetPath),
      );
    }
    metrics.addAll(<String, Object?>{
      'pages_a': countA,
      'pages_b': countB,
      'visual_changed_pages': changedPages,
      'removed_pixels': removedTotal,
      'added_pixels': addedTotal,
      'changed_fraction': totalPixels == 0
          ? 0.0
          : (removedTotal + addedTotal) / totalPixels,
    });
  }
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: outputs,
    bytesIn: bytesIn,
    bytesOut: 0,
    metrics: metrics,
  );
}

Future<void> _writeBlankPng(
  File target,
  PdfPageGeometry geometry,
  int dpi,
) async {
  final width = math.max(1, (geometry.width / 72 * dpi).round());
  final height = math.max(1, (geometry.height / 72 * dpi).round());
  final image = img.Image(width: width, height: height, numChannels: 3);
  img.fill(image, color: img.ColorRgb8(255, 255, 255));
  await target.writeAsBytes(
    Uint8List.fromList(img.encodePng(image)),
    flush: true,
  );
}

/* ------------------------------------------------------------ print layout */

Future<JobOutcome> _printLayout(JobRunContext context, PdfEngine engine) async {
  final source = await _requireSource(context);
  final password = _password(context);
  final layout = (context.stringOption('layout') ?? 'nUp').toLowerCase();
  final dpi = context.intOption('dpi') ?? PdfPrintLayout.defaultDpi;
  if (dpi < PdfPrintLayout.minDpi || dpi > PdfPrintLayout.maxDpi) {
    throw const EngineException('DPI печатной раскладки: 72…600.');
  }
  final geometries = await engine.pageGeometries(
    source,
    password: password,
    cancel: context.cancel,
  );
  if (geometries.isEmpty) {
    throw const EngineException('В PDF нет страниц.');
  }
  final pageCount = geometries.length;

  switch (layout) {
    case 'nup':
      final perSheet = context.intOption('perSheet') ?? 4;
      final grid = PdfPrintLayout.gridFor(perSheet);
      final landscape = context.boolOption('landscape');
      final gap = context.intOption('gap') ?? 8;
      final margin = context.intOption('margin') ?? 14;
      final borders = context.boolOption('borders', fallback: true);
      context.log(
        'info',
        'N-up ${grid.columns}×${grid.rows} ($perSheet стр./лист), '
            '${landscape ? 'альбомная' : 'портретная'} ориентация, '
            'страниц $pageCount, DPI $dpi',
      );
      final vectorOutcome = await _tryVectorPrintLayout(
        context,
        source: source,
        password: password,
        plan: PdfPrintPlan.nUp(
          perSheet: perSheet,
          landscape: landscape,
          dpi: dpi,
          gap: gap,
          margin: margin,
          borders: borders,
        ),
        suffix: '_nup$perSheet',
        metrics: <String, Object?>{
          'layout': 'nUp',
          'per_sheet': perSheet,
          'sheets': (pageCount + perSheet - 1) ~/ perSheet,
          'source_pages': pageCount,
          'dpi': dpi,
          'landscape': landscape,
        },
      );
      if (vectorOutcome != null) return vectorOutcome;
      final sheets = <Uint8List>[];
      final chunkSize = perSheet * 4;
      final work = Directory(
        context.workspace.resolveInside(
          context.workspace.outputDir,
          '_nup_${DateTime.now().microsecondsSinceEpoch}',
        ),
      );
      await work.create(recursive: true);
      for (var start = 0; start < pageCount; start += chunkSize) {
        final end = math.min(start + chunkSize, pageCount);
        final chunkPngs = <Uint8List>[];
        for (var page = start; page < end; page++) {
          final png = File(p.join(work.path, 'nup_page_$page.png'));
          await engine.renderPage(
            source,
            page,
            png,
            dpi: dpi,
            password: password,
            cancel: context.cancel,
          );
          chunkPngs.add(await png.readAsBytes());
          context.progress(
            0.05 + 0.55 * (page + 1) / pageCount,
            stage: 'Рендер страницы ${page + 1} из $pageCount',
          );
        }
        sheets.addAll(
          await OffloadTasks.printLayoutNUp(
            context.offload,
            pagePngs: chunkPngs,
            perSheet: perSheet,
            landscape: landscape,
            dpi: dpi,
            gap: gap,
            margin: margin,
            borders: borders,
            cancel: context.cancel,
          ),
        );
        context.progress(
          0.6 + 0.25 * end / pageCount,
          stage: 'Сборка листов N-up',
        );
      }
      return _commitPrintSheets(
        context,
        engine,
        source: source,
        sheets: sheets,
        sheetSize: landscape
            ? PrintSheetSize.a4Landscape
            : PrintSheetSize.a4Portrait,
        suffix: '_nup$perSheet',
        metrics: <String, Object?>{
          'layout': 'nUp',
          'per_sheet': perSheet,
          'sheets': sheets.length,
          'source_pages': pageCount,
          'dpi': dpi,
          'landscape': landscape,
          'print_engine': 'raster',
        },
      );

    case 'booklet':
      context.log(
        'info',
        'Буклет (2 стр./сторона, A4 landscape): страниц $pageCount, DPI $dpi',
      );
      final vectorOutcome = await _tryVectorPrintLayout(
        context,
        source: source,
        password: password,
        plan: PdfPrintPlan.booklet(dpi: dpi),
        suffix: '_booklet',
        metrics: <String, Object?>{
          'layout': 'booklet',
          'sheets': ((pageCount + 3) ~/ 4) * 2,
          'source_pages': pageCount,
          'padded_pages': ((pageCount + 3) ~/ 4) * 4,
          'dpi': dpi,
        },
      );
      if (vectorOutcome != null) return vectorOutcome;
      final work = Directory(
        context.workspace.resolveInside(
          context.workspace.outputDir,
          '_booklet_${DateTime.now().microsecondsSinceEpoch}',
        ),
      );
      await work.create(recursive: true);
      final pagePngs = <Uint8List>[];
      for (var page = 0; page < pageCount; page++) {
        final png = File(p.join(work.path, 'booklet_page_$page.png'));
        await engine.renderPage(
          source,
          page,
          png,
          dpi: dpi,
          password: password,
          cancel: context.cancel,
        );
        pagePngs.add(await png.readAsBytes());
        context.progress(
          0.05 + 0.55 * (page + 1) / pageCount,
          stage: 'Рендер страницы ${page + 1} из $pageCount',
        );
      }
      context.progress(0.65, stage: 'Спуск полос буклета');
      final sides = await OffloadTasks.printLayoutBooklet(
        context.offload,
        pagePngs: pagePngs,
        dpi: dpi,
        cancel: context.cancel,
      );
      return _commitPrintSheets(
        context,
        engine,
        source: source,
        sheets: sides,
        sheetSize: PrintSheetSize.a4Landscape,
        suffix: '_booklet',
        metrics: <String, Object?>{
          'layout': 'booklet',
          'sheets': sides.length,
          'source_pages': pageCount,
          'padded_pages': ((pageCount + 3) ~/ 4) * 4,
          'dpi': dpi,
          'print_engine': 'raster',
        },
      );

    case 'spread':
    case 'spreadsplit':
      context.log(
        'info',
        'Разделение разворотов: страниц $pageCount → ${pageCount * 2}',
      );
      final spreadPlan = <PdfPagePlanItem>[];
      for (var i = 0; i < pageCount; i++) {
        final half = geometries[i].width / 2;
        spreadPlan
          ..add(PdfPagePlanItem.source(i, crop: PdfMargins(right: half)))
          ..add(PdfPagePlanItem.source(i, crop: PdfMargins(left: half)));
      }
      final staged = _stageFile(context, 'spreads.pdf');
      await engine.applyPagePlan(
        source,
        staged,
        spreadPlan,
        password: password,
        cancel: context.cancel,
        onProgress: (fraction, stage) =>
            context.progress(0.1 + fraction * 0.8, stage: stage),
      );
      context.cancel.throwIfCancelled();
      context.progress(0.93, stage: 'Проверка целостности');
      final committed = await _commitPdf(
        context,
        source: source,
        staged: staged,
        suffix: '_spreads',
      );
      context.progress(1.0, stage: 'Готово');
      return JobOutcome(
        outputs: <String>[committed],
        bytesIn: await source.length(),
        bytesOut: await File(committed).length(),
        metrics: <String, Object?>{
          'layout': 'spread',
          'source_pages': pageCount,
          'pages_out': pageCount * 2,
        },
      );

    default:
      throw EngineException(
        'Неизвестная печатная раскладка «$layout» (nUp, booklet, spread).',
      );
  }
}

/// Пробует собрать печатную раскладку векторно (PyMuPDF-сайдкар) до
/// растрового рендера. Возвращает результат задания или `null`, если
/// векторный путь недоступен/не удался — тогда используется растровый фолбэк.
Future<JobOutcome?> _tryVectorPrintLayout(
  JobRunContext context, {
  required File source,
  required String? password,
  required PdfPrintPlan plan,
  required String suffix,
  required Map<String, Object?> metrics,
}) async {
  if (!context.boolOption('vector', fallback: true)) return null;
  final staged = _stageFile(context, 'print_vector.pdf');
  try {
    await PdfPrintVector().render(
      source: source,
      target: staged,
      plan: plan,
      password: password,
      cancel: context.cancel,
      workDir: context.workspace.outputDir,
    );
  } on CancelledException {
    rethrow;
  } on PdfPrintVectorUnavailable catch (error) {
    context.log(
      'warn',
      'Векторная печать недоступна (${error.message}) — растровый фолбэк.',
    );
    return null;
  } on Object catch (error) {
    context.log(
      'warn',
      'Векторная печать не удалась ($error) — растровый фолбэк.',
    );
    return null;
  }
  context.cancel.throwIfCancelled();
  context.progress(0.9, stage: 'Проверка и сохранение');
  final committed = await _commitPdf(
    context,
    source: source,
    staged: staged,
    suffix: suffix,
  );
  final bytesOut = await File(committed).length();
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: await source.length(),
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      ...metrics,
      'print_engine': 'vector',
      'vector': true,
      'output_bytes': bytesOut,
    },
  );
}

Future<JobOutcome> _commitPrintSheets(
  JobRunContext context,
  PdfEngine engine, {
  required File source,
  required List<Uint8List> sheets,
  required PrintSheetSize sheetSize,
  required String suffix,
  required Map<String, Object?> metrics,
}) async {
  if (sheets.isEmpty) {
    throw const EngineException('Раскладка не создала ни одного листа.');
  }
  context.progress(0.8, stage: 'Упаковка листов в PDF');
  final pdfBytes = await PdfOverlayBuilder.imagePagesPdf(
    pages: <PdfRasterPage>[
      for (final sheet in sheets)
        PdfRasterPage(
          pngBytes: sheet,
          size: PdfSize(sheetSize.width, sheetSize.height),
        ),
    ],
  );
  final staged = _stageFile(context, 'print_layout.pdf');
  await staged.writeAsBytes(pdfBytes, flush: true);
  context.cancel.throwIfCancelled();
  final committed = await _commitPdf(
    context,
    source: source,
    staged: staged,
    suffix: suffix,
  );
  final bytesOut = await File(committed).length();
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: await source.length(),
    bytesOut: bytesOut,
    metrics: <String, Object?>{...metrics, 'output_bytes': bytesOut},
  );
}

/* ------------------------------------------------------------------ QR */

Future<JobOutcome> _qrSplit(JobRunContext context, PdfEngine engine) async {
  final source = await _requireSource(context);
  final password = _password(context);
  final info = await engine.info(
    source,
    password: password,
    cancel: context.cancel,
  );
  final pageCount = info.pageCount;
  if (pageCount < 2) {
    throw const EngineException(
      'Для разделения по QR-листам нужно минимум 2 страницы.',
    );
  }
  final dpi = context.intOption('dpi') ?? 120;
  if (dpi < 72 || dpi > 300) {
    throw const EngineException('DPI распознавания QR: 72…300.');
  }
  final work = Directory(
    context.workspace.resolveInside(
      context.workspace.outputDir,
      '_qr_${DateTime.now().microsecondsSinceEpoch}',
    ),
  );
  await work.create(recursive: true);
  final groups = <({String label, List<int> pages})>[];
  var currentPages = <int>[];
  String? activeLabel;
  var qrCount = 0;
  var fallbackCounter = 0;

  for (var page = 0; page < pageCount; page++) {
    context.progress(
      0.05 + 0.65 * page / pageCount,
      stage: 'Поиск QR-разделителя ${page + 1} из $pageCount',
    );
    final png = File(p.join(work.path, 'qr_page_$page.png'));
    await engine.renderPage(
      source,
      page,
      png,
      dpi: dpi,
      password: password,
      cancel: context.cancel,
    );
    final payload = (await QrCodec.decodeImageFile(png))?.trim();
    if (payload != null && payload.isNotEmpty) {
      qrCount++;
      if (currentPages.isEmpty) {
        activeLabel = payload;
      } else {
        final label = activeLabel ?? payload;
        groups.add((label: label, pages: List<int>.unmodifiable(currentPages)));
        currentPages = <int>[];
        activeLabel = null;
      }
    } else {
      currentPages.add(page);
    }
  }
  if (currentPages.isNotEmpty) {
    final label = activeLabel ?? 'part_${++fallbackCounter}';
    groups.add((label: label, pages: List<int>.unmodifiable(currentPages)));
  }
  if (qrCount == 0) {
    throw const EngineException('В PDF не найдены QR-листы-разделители.');
  }
  if (groups.isEmpty) {
    throw const EngineException(
      'После исключения QR-листов-разделителей не осталось страниц.',
    );
  }
  context.log(
    'info',
    'QR-разделителей: $qrCount, пачек: ${groups.length}, '
        'страниц: ${groups.fold<int>(0, (sum, g) => sum + g.pages.length)}',
  );
  final outputs = <String>[];
  final labels = <String>[];
  final outputDir = context.stringOption('outputDir');
  for (var i = 0; i < groups.length; i++) {
    final group = groups[i];
    final slug = pdfSafeFileSlug(group.label);
    final staged = File(p.join(work.path, 'qr_part_$i.pdf'));
    await engine.extractPages(
      source,
      group.pages,
      staged,
      password: password,
      cancel: context.cancel,
    );
    final targetPath = planOutputPath(
      sourcePath: source.path,
      outputDir: outputDir,
      extension: '.pdf',
      suffix: '_part${(i + 1).toString().padLeft(2, '0')}_$slug',
    );
    outputs.add(
      await _commitResult(context, staged: staged, targetPath: targetPath),
    );
    labels.add(group.label);
    context.progress(
      0.72 + 0.25 * (i + 1) / groups.length,
      stage: 'Сохранение пачки ${i + 1} из ${groups.length}',
    );
  }
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: outputs,
    bytesIn: await source.length(),
    bytesOut: 0,
    metrics: <String, Object?>{
      'source_pages': pageCount,
      'qr_pages': qrCount,
      'groups': groups.length,
      'labels': labels,
    },
  );
}

Future<JobOutcome> _qrSheets(JobRunContext context) async {
  final outputDir = context.stringOption('outputDir');
  if (outputDir == null) {
    throw const EngineException('Укажите папку результатов для QR-листов.');
  }
  final payloads = <String>[];
  final raw = context.input['payloads'];
  if (raw is List) {
    payloads.addAll(_stringList(raw));
  } else if (raw is String) {
    payloads.addAll(
      raw
          .split(RegExp(r'\r?\n'))
          .map((line) => line.trim())
          .where((line) => line.isNotEmpty),
    );
  }
  if (payloads.isEmpty) {
    throw const EngineException(
      'Укажите хотя бы одну метку (payload) для QR-листов.',
    );
  }
  final title = context.stringOption('title') ?? 'QR-разделитель';
  context.log('info', 'Генерация QR-листов: ${payloads.length} шт.');
  context.progress(0.2, stage: 'Генерация QR-кодов');
  final bytes = await QrCodec.buildSeparatorPdf(payloads, title: title);
  final staged = _stageFile(context, 'qr_sheets.pdf');
  await staged.writeAsBytes(bytes, flush: true);
  final targetPath = planOutputPath(
    sourcePath: p.join(outputDir, 'qr_sheets.pdf'),
    outputDir: outputDir,
    extension: '.pdf',
    suffix: '',
  );
  final committed = await _commitResult(
    context,
    staged: staged,
    targetPath: targetPath,
  );
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesOut: await File(committed).length(),
    metrics: <String, Object?>{'sheets': payloads.length, 'title': title},
  );
}

/* ------------------------------------------------------ repair/linearize */

Future<JobOutcome> _repair(JobRunContext context, PdfEngine engine) async {
  final source = await _requireSource(context);
  context.log(
    'info',
    'Восстановление структуры PDF ${p.basename(source.path)}',
  );
  context.progress(0.2, stage: 'Пересборка XRef');
  final staged = _stageFile(context, 'repaired.pdf');
  await engine.repair(source, staged, cancel: context.cancel);
  context.cancel.throwIfCancelled();
  final info = await engine.info(staged, cancel: context.cancel);
  context.progress(0.9, stage: 'Проверка целостности');
  final committed = await _commitPdf(
    context,
    source: source,
    staged: staged,
    suffix: '_repaired',
  );
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: await source.length(),
    bytesOut: await File(committed).length(),
    metrics: <String, Object?>{'pages': info.pageCount, 'repaired': true},
  );
}

Future<JobOutcome> _linearize(JobRunContext context, PdfEngine engine) async {
  if (!engine.supportsLinearize) {
    throw const EngineException(
      'Линеаризация PDF (Fast Web View) не поддерживается на Android: '
      'PDFBox-Android не сохраняет линейную структуру. Откройте файл '
      'в Windows-версии OmniForge.',
    );
  }
  final source = await _requireSource(context);
  final password = _password(context);
  context.log(
    'info',
    'Линеаризация PDF (fast web view) ${p.basename(source.path)}',
  );
  context.progress(0.2, stage: 'Линеаризация');
  final staged = _stageFile(context, 'linearized.pdf');
  await engine.linearize(
    source,
    staged,
    password: password,
    cancel: context.cancel,
  );
  context.cancel.throwIfCancelled();
  final valid = await engine.validate(staged, cancel: context.cancel);
  if (!valid) {
    throw const EngineException('Линеаризованный PDF не прошёл проверку.');
  }
  final committed = await _commitPdf(
    context,
    source: source,
    staged: staged,
    suffix: '_linearized',
  );
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: await source.length(),
    bytesOut: await File(committed).length(),
    metrics: <String, Object?>{'linearized': true},
  );
}

/* ------------------------------------------- массовая экстракция из PDF */

const List<String> _pdfExtractAllParts = <String>[
  'text',
  'tables',
  'images',
  'attachments',
];

/// Разбирает список частей извлечения (`parts`) с проверкой допустимых значений.
List<String> _parsePdfExtractParts(JobRunContext context) {
  final raw = context.input['parts'];
  if (raw == null) return _pdfExtractAllParts;
  if (raw is! List) {
    throw const EngineException(
      'Список частей извлечения (parts) должен быть массивом.',
    );
  }
  final parts = <String>[];
  for (final item in raw) {
    final value = '${item ?? ''}'.trim().toLowerCase();
    if (value.isEmpty) continue;
    if (!_pdfExtractAllParts.contains(value)) {
      throw EngineException(
        'Неизвестная часть извлечения «$value» '
        '(допустимо: ${_pdfExtractAllParts.join(', ')}).',
      );
    }
    if (!parts.contains(value)) parts.add(value);
  }
  if (parts.isEmpty) {
    throw const EngineException('Не заданы части извлечения PDF (parts).');
  }
  return parts;
}

String _safeFileStem(
  String raw, {
  String fallback = 'document',
  int maxLength = 80,
}) {
  var stem = RenameTemplate.sanitizeFileName(raw.trim(), fallback: fallback);
  if (stem.length > maxLength) stem = stem.substring(0, maxLength);
  while (stem.endsWith('.') || stem.endsWith(' ')) {
    stem = stem.substring(0, stem.length - 1);
  }
  return stem.isEmpty ? fallback : stem;
}

String _truncateFileName(String name, {int maxLength = 100}) {
  if (name.length <= maxLength) return name;
  final extension = p.extension(name);
  final stem = p.basenameWithoutExtension(name);
  final keep = maxLength - extension.length;
  if (keep <= 0) return name.substring(0, maxLength);
  return '${stem.substring(0, math.min(stem.length, keep))}$extension';
}

/// Подбирает свободное имя файла в [directory], не перезаписывая существующие
/// файлы и не повторяя уже зарезервированные в текущем задании имена.
String _uniqueExtractPath(
  String directory,
  String fileName,
  Set<String> reserved,
) {
  final dir = Directory(directory).absolute.path;
  final safeName = RenameTemplate.sanitizeFileName(
    p.basename(fileName),
    fallback: 'file',
  );
  final extension = p.extension(safeName);
  final stem = extension.isEmpty
      ? safeName
      : safeName.substring(0, safeName.length - extension.length);
  String keyOf(String path) =>
      Platform.isWindows ? p.normalize(path).toLowerCase() : p.normalize(path);
  String candidate = p.join(dir, safeName);
  if (!File(candidate).existsSync() && reserved.add(keyOf(candidate))) {
    return candidate;
  }
  for (var counter = 2; counter <= 9999; counter++) {
    candidate = p.join(dir, '${stem}_$counter$extension');
    if (File(candidate).existsSync()) continue;
    if (reserved.add(keyOf(candidate))) return candidate;
  }
  throw EngineException(
    'Не удалось подобрать свободное имя файла в каталоге «$dir».',
  );
}

/// `pdf.extract`: массовое извлечение текста (TXT/MD), таблиц (CSV),
/// внедрённых изображений и вложений PDF.
///
/// Вход: `source` (PDF), `outputDir` (обязательный каталог результатов),
/// `parts` (список из `text`, `tables`, `images`, `attachments`; по умолчанию
/// все), `password` (опционально).
///
/// Выходы (уникальные имена, существующие файлы не перезаписываются):
/// * текст — `<base>_extract.txt` и `<base>_extract.md` (только при наличии
///   текстового слоя);
/// * таблицы — `<base>_tables.csv` (RFC 4180, UTF-8 BOM; только если найдены
///   строки с ≥2 колонками);
/// * изображения — `<base>_image_0001.<ext>`, … (Windows, `mutool extract`);
/// * вложения — `<base>_attachment_<safe_name>` (Windows, `qpdf`).
///
/// Если запрошены только `text`/`tables` и ничего не извлечено — ошибка
/// [EngineException]. Если дополнительно запрошены `images`/`attachments`,
/// пустые/недоступные части пропускаются с предупреждением в лог; ошибка
/// возникает только если в итоге не извлечено ничего.
Future<JobOutcome> _extractPdf(
  JobRunContext context,
  PdfEngine engine,
  PdfExtractionService? extractionService,
) async {
  context.cancel.throwIfCancelled();
  final source = await _requireSource(context);
  final outputDirRaw = context.stringOption('outputDir');
  if (outputDirRaw == null) {
    throw const EngineException('Не указан каталог результатов (outputDir).');
  }
  if (FileSystemEntity.isFileSync(outputDirRaw)) {
    throw EngineException(
      'Каталог результатов указывает на файл: $outputDirRaw',
    );
  }
  final outputDir = Directory(outputDirRaw).absolute.path;
  final parts = _parsePdfExtractParts(context);
  final password = _password(context);
  final bytesIn = await source.length();
  final rawBaseName = p.basenameWithoutExtension(source.path).trim();
  final safeBase = _safeFileStem(rawBaseName);
  final title = rawBaseName.isEmpty ? 'Документ' : rawBaseName;
  final reserved = <String>{};
  final outputs = <String>[];
  final metrics = <String, Object?>{'parts': parts};
  PdfExtractionService? service;
  PdfExtractionService serviceInstance() =>
      service ??= extractionService ?? PdfExtractionService();

  final textRequested = parts.contains('text');
  final tablesRequested = parts.contains('tables');
  final imagesRequested = parts.contains('images');
  final attachmentsRequested = parts.contains('attachments');
  var textFound = false;

  context.log(
    'info',
    'Извлечение из PDF ${p.basename(source.path)}: части ${parts.join(', ')}',
  );

  if (textRequested) {
    context.progress(0.08, stage: 'Извлечение текста PDF');
    final rawText = await engine.extractText(
      source,
      password: password,
      cancel: context.cancel,
    );
    context.cancel.throwIfCancelled();
    if (PdfTextExport.hasText(rawText)) {
      textFound = true;
      final pages = PdfTextExport.pagesOf(rawText);
      final plain = PdfTextExport.toPlainText(rawText);
      final markdown = PdfTextExport.toMarkdown(rawText, title: title);
      final txtStaged = _stageFile(context, 'extract.txt');
      await txtStaged.writeAsString(plain, encoding: utf8, flush: true);
      final txtTarget = planOutputPath(
        sourcePath: source.path,
        outputDir: outputDir,
        extension: '.txt',
        suffix: '_extract',
      );
      final txtCommitted = await _commitResult(
        context,
        staged: txtStaged,
        targetPath: txtTarget,
      );
      outputs.add(txtCommitted);
      try {
        final txtFile = File(txtCommitted);
        final sha = await context.tempFileManager.sha256OfFile(txtFile);
        final docId = await context.database.upsertOcrDocument(
          path: txtCommitted,
          text: plain,
          sha256: sha,
          title: p.basename(txtCommitted),
          engine: 'pdf.extract',
          pageCount: pages.length,
        );
        metrics['indexed_doc_id'] = docId;
      } on Object catch (error) {
        context.log('warn', 'Не удалось проиндексировать текст PDF: $error');
      }
      context.progress(0.2, stage: 'Markdown текста PDF');
      final mdStaged = _stageFile(context, 'extract.md');
      await mdStaged.writeAsString(markdown, encoding: utf8, flush: true);
      final mdTarget = planOutputPath(
        sourcePath: source.path,
        outputDir: outputDir,
        extension: '.md',
        suffix: '_extract',
      );
      outputs.add(
        await _commitResult(context, staged: mdStaged, targetPath: mdTarget),
      );
      metrics['text_chars'] = plain.length;
      metrics['text_pages'] = pages.length;
      metrics['text_files'] = 2;
      context.log(
        'info',
        'Текст PDF: страниц ${pages.length}, символов ${plain.length} → '
            '${p.basename(txtTarget)}, ${p.basename(mdTarget)}',
      );
    } else {
      metrics['text_chars'] = 0;
      context.log('warn', 'В PDF не найден текстовый слой.');
    }
  }

  if (tablesRequested) {
    context.progress(0.3, stage: 'Извлечение таблиц PDF');
    final structured = await engine.extractStructured(
      source,
      password: password,
      cancel: context.cancel,
    );
    context.cancel.throwIfCancelled();
    final tables = await OffloadTasks.pdfTables(
      context.offload,
      structured: structured,
      cancel: context.cancel,
    );
    if (tables.hasTables) {
      final staged = _stageFile(context, 'tables.csv');
      await staged.writeAsBytes(tables.toCsvBytes(), flush: true);
      final target = planOutputPath(
        sourcePath: source.path,
        outputDir: outputDir,
        extension: '.csv',
        suffix: '_tables',
      );
      outputs.add(
        await _commitResult(context, staged: staged, targetPath: target),
      );
      metrics['tables'] = tables.tableCount;
      metrics['table_rows'] = tables.rowCount;
      metrics['table_columns'] = tables.columnCount;
      context.log(
        'info',
        'Таблицы PDF: страниц с таблицами ${tables.tableCount}, '
            'строк ${tables.rowCount}, колонок ${tables.columnCount} → '
            '${p.basename(target)}',
      );
    } else {
      metrics['tables'] = 0;
      metrics['table_rows'] = 0;
      metrics['table_columns'] = 0;
      context.log(
        'warn',
        'В PDF не найдено таблиц (строки с двумя и более колонками).',
      );
    }
  }

  if (imagesRequested) {
    final svc = serviceInstance();
    if (!svc.imagesAvailable) {
      final reason = svc.imagesUnavailableReason;
      if (parts.length == 1) {
        throw EngineException(reason);
      }
      metrics['images'] = 0;
      metrics['images_skipped'] = true;
      context.log('warn', '$reason Часть «images» пропущена.');
    } else {
      context.progress(0.45, stage: 'Извлечение изображений PDF');
      final work = Directory(
        context.workspace.resolveInside(
          context.workspace.workDir,
          'extract_images_${DateTime.now().microsecondsSinceEpoch}',
        ),
      );
      await work.create(recursive: true);
      final images = await svc.extractImages(
        source,
        workDir: work,
        password: password,
        cancel: context.cancel,
      );
      if (images.isEmpty) {
        metrics['images'] = 0;
        context.log('warn', 'В PDF не найдено внедрённых изображений.');
      } else {
        final saved = <String>[];
        for (var i = 0; i < images.length; i++) {
          context.cancel.throwIfCancelled();
          final image = images[i];
          final extension = image.extension.isEmpty ? '.bin' : image.extension;
          final candidate =
              '${safeBase}_image_${(i + 1).toString().padLeft(4, '0')}'
              '$extension';
          final target = _uniqueExtractPath(outputDir, candidate, reserved);
          outputs.add(
            await _commitResult(
              context,
              staged: image.file,
              targetPath: target,
            ),
          );
          saved.add(p.basename(target));
          context.progress(
            0.45 + 0.2 * (i + 1) / images.length,
            stage: 'Сохранение изображения ${i + 1}/${images.length}',
          );
        }
        metrics['images'] = saved.length;
        metrics['image_names'] = saved;
        context.log('info', 'Извлечено изображений: ${saved.length}');
      }
    }
  }

  if (attachmentsRequested) {
    final svc = serviceInstance();
    if (!svc.attachmentsAvailable) {
      final reason = svc.attachmentsUnavailableReason;
      if (parts.length == 1) {
        throw EngineException(reason);
      }
      metrics['attachments'] = 0;
      metrics['attachments_skipped'] = true;
      context.log('warn', '$reason Часть «attachments» пропущена.');
    } else {
      context.progress(0.68, stage: 'Поиск вложений PDF');
      final entries = await svc.listAttachments(
        source,
        password: password,
        cancel: context.cancel,
      );
      context.cancel.throwIfCancelled();
      if (entries.isEmpty) {
        metrics['attachments'] = 0;
        context.log('warn', 'В PDF не найдено вложений.');
      } else {
        final work = Directory(
          context.workspace.resolveInside(
            context.workspace.workDir,
            'extract_attachments_${DateTime.now().microsecondsSinceEpoch}',
          ),
        );
        await work.create(recursive: true);
        final saved = <String>[];
        for (var i = 0; i < entries.length; i++) {
          context.cancel.throwIfCancelled();
          final entry = entries[i];
          context.progress(
            0.68 + 0.25 * i / entries.length,
            stage: 'Извлечение вложения ${i + 1}/${entries.length}',
          );
          final staged = File(p.join(work.path, 'attachment_${i + 1}.bin'));
          final bytes = await svc.extractAttachment(
            source,
            entry.key,
            staged,
            password: password,
            cancel: context.cancel,
          );
          final rawName = p.basename(entry.key.replaceAll('\\', '/')).trim();
          final safeName = _truncateFileName(
            RenameTemplate.sanitizeFileName(
              rawName,
              fallback: 'attachment_${i + 1}',
            ),
          );
          final candidate = '${safeBase}_attachment_$safeName';
          final target = _uniqueExtractPath(outputDir, candidate, reserved);
          outputs.add(
            await _commitResult(context, staged: staged, targetPath: target),
          );
          saved.add(p.basename(target));
          context.log(
            'info',
            'Вложение извлечено: ${p.basename(target)} ($bytes Б)',
          );
        }
        metrics['attachments'] = saved.length;
        metrics['attachment_names'] = saved;
        context.log('info', 'Извлечено вложений: ${saved.length}');
      }
    }
  }

  if (outputs.isEmpty) {
    final onlyTextAndTables = parts.every(
      (part) => part == 'text' || part == 'tables',
    );
    if (onlyTextAndTables) {
      if (textRequested && tablesRequested) {
        throw const EngineException(
          'В PDF не найден текстовый слой и таблицы; '
          'используйте OCR (Searchable PDF).',
        );
      }
      if (tablesRequested) {
        throw const EngineException(
          'В PDF не найдено таблиц (строки с двумя и более колонками).',
        );
      }
      throw const EngineException(PdfTextExport.noTextLayerMessage);
    }
    final reasons = <String>[
      if (textRequested && !textFound) 'текстовый слой не найден',
      if (tablesRequested) 'таблицы не найдены',
      if (imagesRequested) 'изображения не найдены или извлечение недоступно',
      if (attachmentsRequested) 'вложения не найдены или извлечение недоступно',
    ];
    throw EngineException(
      'Не удалось извлечь ни одной части из PDF'
      '${reasons.isEmpty ? '' : ': ${reasons.join('; ')}'}.',
    );
  }

  var bytesOut = 0;
  for (final path in outputs) {
    final file = File(path);
    if (await file.exists()) bytesOut += await file.length();
  }
  metrics['bytes_in'] = bytesIn;
  metrics['bytes_out'] = bytesOut;
  context.progress(1.0, stage: 'Готово');
  context.log(
    'info',
    'Экстракция PDF завершена: файлов ${outputs.length} '
        '(${_fmtBytes(bytesOut)}), части: ${parts.join(', ')}',
  );
  return JobOutcome(
    outputs: outputs,
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: metrics,
  );
}

/* ---------------------------------------------------------------- metadata */

/// Читает значение поля метаданных из `fields` (вложенный объект) или
/// верхнего уровня входа. `null` — поле не задано, пустая строка — очистить.
String? _readMetadataField(
  JobRunContext context,
  Map<String, Object?>? nested,
  String key,
) {
  Object? raw;
  var present = false;
  if (nested != null && nested.containsKey(key)) {
    raw = nested[key];
    present = true;
  } else if (context.input.containsKey(key)) {
    raw = context.input[key];
    present = true;
  }
  if (!present || raw == null) return null;
  String value;
  if (key == 'keywords' && raw is List) {
    value = raw
        .map((item) => item == null ? '' : '$item'.trim())
        .where((item) => item.isNotEmpty)
        .join(', ');
  } else if (raw is String) {
    value = raw.trim();
  } else {
    throw EngineException(
      'Поле метаданных «$key» должно быть строкой'
      '${key == 'keywords' ? ' или списком строк' : ''}.',
    );
  }
  if (value.length > 4096) {
    throw EngineException(
      'Значение поля метаданных «$key» слишком длинное '
      '(максимум 4096 символов).',
    );
  }
  return value;
}

/// `pdf.metadata`: чтение (`readOnly: true`) и согласованное редактирование
/// метаданных PDF (Info + XMP), опциональная очистка и удаление вложений.
///
/// Вход: `source`, `outputDir?`, `password?`, `readOnly?`, `stripAll?`,
/// `removeAttachments?`, поля метаданных — на верхнем уровне или во вложенном
/// объекте `fields`: `title`, `author`, `subject`, `keywords` (строка или
/// список), `creator`, `producer`, `creationDate`, `modDate`.
/// Пустая строка (или пустой список) очищает поле; отсутствие поля — не менять.
///
/// При `readOnly: true` файл не создаётся: итоговые метаданные возвращаются в
/// `metrics.metadata` (`has_xmp`, `fields_count`, `keyword_list`). При изменении
/// результат сохраняется рядом с исходником/в `outputDir` с суффиксом
/// `_metadata`, исходник не перезаписывается.
Future<JobOutcome> _metadataJob(JobRunContext context, PdfEngine engine) async {
  final source = await _requireSource(context);
  final password = _password(context);
  final bytesIn = await source.length();
  Map<String, Object?>? nested;
  final rawFields = context.input['fields'];
  if (rawFields != null) {
    if (rawFields is! Map) {
      throw const EngineException(
        'Поле fields должно быть объектом с полями метаданных PDF.',
      );
    }
    nested = rawFields.map((key, value) => MapEntry('$key', value));
  }
  final before = await engine.readMetadata(
    source,
    password: password,
    cancel: context.cancel,
  );
  final readOnly = context.boolOption('readOnly');
  if (readOnly) {
    final fields = before.toMap();
    context.log(
      'info',
      'Метаданные PDF ${p.basename(source.path)}: полей ${fields.length}'
          '${before.hasXmp ? ', есть XMP' : ''}',
    );
    context.progress(1.0, stage: 'Готово');
    return JobOutcome(
      outputs: const <String>[],
      bytesIn: bytesIn,
      bytesOut: 0,
      metrics: <String, Object?>{
        'read_only': true,
        'metadata': fields,
        'has_xmp': before.hasXmp,
        'fields_count': fields.length,
        'keyword_list': before.keywordList,
        'pdfa_part': before.pdfaPart,
        'pdfa_conformance': before.pdfaConformance,
      },
    );
  }
  final update = PdfMetadataUpdate(
    title: _readMetadataField(context, nested, 'title'),
    author: _readMetadataField(context, nested, 'author'),
    subject: _readMetadataField(context, nested, 'subject'),
    keywords: _readMetadataField(context, nested, 'keywords'),
    creator: _readMetadataField(context, nested, 'creator'),
    producer: _readMetadataField(context, nested, 'producer'),
    creationDate: _readMetadataField(context, nested, 'creationDate'),
    modDate: _readMetadataField(context, nested, 'modDate'),
    stripAll: context.boolOption('stripAll'),
    removeAttachments: context.boolOption('removeAttachments'),
  );
  if (!update.hasAnyAction) {
    throw const EngineException(
      'Не заданы изменения метаданных PDF: укажите поля (title, author, …), '
      'stripAll или removeAttachments (для чтения используйте readOnly).',
    );
  }
  final changedKeys = update.changedFields.keys.toList(growable: false);
  context.log(
    'info',
    'Обновление метаданных PDF ${p.basename(source.path)}: '
        '${update.stripAll ? 'полная очистка Info/XMP' : 'поля: ${changedKeys.join(', ')}'}'
        '${update.removeAttachments ? ', удаление вложений' : ''}',
  );
  context.progress(0.05, stage: 'Обновление метаданных');
  final staged = _stageFile(context, 'metadata.pdf');
  await engine.updateMetadata(
    source,
    staged,
    update: update,
    password: password,
    cancel: context.cancel,
    onProgress: (fraction, stage) =>
        context.progress(0.05 + fraction * 0.82, stage: stage),
  );
  context.cancel.throwIfCancelled();
  final after = await engine.readMetadata(staged, cancel: context.cancel);
  final info = await engine.info(staged, cancel: context.cancel);
  if (info.pageCount <= 0) {
    throw const EngineException(
      'После обновления метаданных PDF не содержит страниц.',
    );
  }
  if (update.stripAll && after.toMap().isNotEmpty) {
    final expectedKeys = update.changedFields.entries
        .where((entry) => entry.value.trim().isNotEmpty)
        .map((entry) => entry.key)
        .toSet();
    final unexpected = after
        .toMap()
        .keys
        .where((key) => !expectedKeys.contains(key))
        .toList(growable: false);
    if (unexpected.isNotEmpty) {
      context.log(
        'warn',
        'После очистки метаданных остались поля: ${unexpected.join(', ')}',
      );
    }
  }
  context.progress(0.92, stage: 'Проверка целостности');
  final committed = await _commitPdf(
    context,
    source: source,
    staged: staged,
    suffix: '_metadata',
  );
  final bytesOut = await File(committed).length();
  context.progress(1.0, stage: 'Готово');
  context.log(
    'info',
    'Метаданные сохранены: ${p.basename(committed)} '
        '(${_fmtBytes(bytesOut)}, полей ${after.toMap().length}'
        '${after.hasXmp ? ', XMP' : ''})',
  );
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'read_only': false,
      'strip_all': update.stripAll,
      'remove_attachments': update.removeAttachments,
      'fields_changed': changedKeys,
      'changed_count': changedKeys.length,
      'metadata_before': before.toMap(),
      'metadata_after': after.toMap(),
      'has_xmp_before': before.hasXmp,
      'has_xmp_after': after.hasXmp,
      'pdfa_part_before': before.pdfaPart,
      'pdfa_conformance_before': before.pdfaConformance,
      'pdfa_part_after': after.pdfaPart,
      'pdfa_conformance_after': after.pdfaConformance,
      'pages': info.pageCount,
      'output_bytes': bytesOut,
    },
  );
}

/* --------------------------------------------------------------- to images */

const int _toImagesMaxPages = 1000;
const int _toImagesMaxPixels = 80 * 1000 * 1000;

/// `pdf.toImages`: экспорт страниц PDF в PNG/JPG.
///
/// Вход: `source`, `outputDir?` (по умолчанию рядом с исходником), `pages?`
/// (`1-3,5`, по умолчанию все страницы), `dpi?` (72…600, по умолчанию 150),
/// `format?` (`png`/`jpg`, по умолчанию `png`), `quality?` (JPG 1…100,
/// по умолчанию 85), `grayscale?`, `password?`.
///
/// Имена файлов: `<base>-page-<NNN>.<ext>`, где `NNN` — номер страницы
/// исходного документа с 1 (дополнен до 3 цифр). Существующие файлы не
/// перезаписываются (подбирается суффикс `_2`, `_3`, …). PNG без оттенков
/// серого сохраняется без повторного кодирования (passthrough рендера).
Future<JobOutcome> _toImages(JobRunContext context, PdfEngine engine) async {
  final source = await _requireSource(context);
  final password = _password(context);
  final outputDirRaw = context.stringOption('outputDir');
  if (outputDirRaw != null && FileSystemEntity.isFileSync(outputDirRaw)) {
    throw EngineException(
      'Каталог результатов указывает на файл: $outputDirRaw',
    );
  }
  final formatRaw = (context.stringOption('format') ?? 'png').toLowerCase();
  final String format;
  final String extension;
  switch (formatRaw) {
    case 'png':
      format = 'png';
      extension = '.png';
    case 'jpg' || 'jpeg':
      format = 'jpg';
      extension = '.jpg';
    default:
      throw EngineException(
        'Неизвестный формат экспорта «$formatRaw» '
        '(допустимо png, jpg).',
      );
  }
  final dpi = context.intOption('dpi') ?? 150;
  if (dpi < 72 || dpi > 600) {
    throw const EngineException('DPI экспорта страниц: 72…600.');
  }
  final quality = context.intOption('quality') ?? 85;
  if (quality < 1 || quality > 100) {
    throw const EngineException('Качество JPG: 1…100.');
  }
  final grayscale = context.boolOption('grayscale');
  final geometries = await engine.pageGeometries(
    source,
    password: password,
    cancel: context.cancel,
  );
  if (geometries.isEmpty) {
    throw const EngineException('В PDF не найдено ни одной страницы.');
  }
  final pageCount = geometries.length;
  final pagesRaw = context.stringOption('pages')?.trim();
  final List<int> selectedPages;
  if (pagesRaw == null || pagesRaw.isEmpty || pagesRaw.toLowerCase() == 'all') {
    selectedPages = <int>[for (var i = 0; i < pageCount; i++) i];
  } else {
    final selections = parsePdfPageRanges(pagesRaw, pageCount);
    final ordered = <int>{};
    for (final selection in selections) {
      ordered.addAll(selection.pages);
    }
    selectedPages = ordered.toList(growable: false);
  }
  if (selectedPages.isEmpty) {
    throw const EngineException('Не выбрано ни одной страницы для экспорта.');
  }
  if (selectedPages.length > _toImagesMaxPages) {
    throw const EngineException(
      'Слишком много страниц для экспорта в изображения '
      '(максимум $_toImagesMaxPages).',
    );
  }
  for (final page in selectedPages) {
    if (page < 0 || page >= pageCount) {
      throw EngineException(
        'Страница ${page + 1} вне диапазона PDF ($pageCount стр.).',
      );
    }
    final geometry = geometries[page];
    final width = math.max(1, (geometry.width / 72 * dpi).round());
    final height = math.max(1, (geometry.height / 72 * dpi).round());
    if (width * height > _toImagesMaxPixels) {
      throw EngineException(
        'Страница ${page + 1} при $dpi DPI даёт $width×$height пикселей — '
        'превышен лимит (${_toImagesMaxPixels ~/ 1000000} МП).',
      );
    }
  }
  final work = Directory(
    context.workspace.resolveInside(
      context.workspace.outputDir,
      '_toimages_${DateTime.now().microsecondsSinceEpoch}',
    ),
  );
  await work.create(recursive: true);
  final outputs = <String>[];
  final pageNumbers = <int>[];
  var bytesOut = 0;
  context.log(
    'info',
    'Экспорт страниц PDF ${p.basename(source.path)}: '
        '${selectedPages.length} из $pageCount, DPI $dpi, '
        'формат ${format.toUpperCase()}'
        '${grayscale ? ', оттенки серого' : ''}',
  );
  for (var index = 0; index < selectedPages.length; index++) {
    context.cancel.throwIfCancelled();
    final pageIndex = selectedPages[index];
    final pageLabel = (pageIndex + 1).toString().padLeft(3, '0');
    context.progress(
      0.03 + 0.9 * index / selectedPages.length,
      stage: 'Страница ${pageIndex + 1} из $pageCount',
    );
    final rendered = File(p.join(work.path, 'page_$pageLabel.png'));
    await engine.renderPage(
      source,
      pageIndex,
      rendered,
      dpi: dpi,
      password: password,
      cancel: context.cancel,
    );
    if (!await rendered.exists() || await rendered.length() == 0) {
      throw EngineException('Не удалось отрисовать страницу ${pageIndex + 1}.');
    }
    final File staged;
    if (format == 'png' && !grayscale) {
      staged = rendered;
    } else {
      final decoded = img.decodeImage(await rendered.readAsBytes());
      if (decoded == null) {
        throw EngineException(
          'Не удалось декодировать изображение страницы ${pageIndex + 1}.',
        );
      }
      var image = decoded;
      if (grayscale) {
        image = img.grayscale(image);
        if (format == 'png' && image.numChannels > 1) {
          image = image.convert(numChannels: 1);
        }
      }
      final encoded = format == 'png'
          ? img.encodePng(image)
          : img.encodeJpg(image, quality: quality);
      if (encoded.isEmpty) {
        throw EngineException(
          'Не удалось закодировать изображение страницы ${pageIndex + 1}.',
        );
      }
      final converted = File(p.join(work.path, 'out_$pageLabel$extension'));
      await converted.writeAsBytes(encoded, flush: true);
      staged = converted;
    }
    final targetPath = planOutputPath(
      sourcePath: source.path,
      outputDir: outputDirRaw,
      extension: extension,
      suffix: '-page-$pageLabel',
    );
    final committed = await _commitResult(
      context,
      staged: staged,
      targetPath: targetPath,
    );
    outputs.add(committed);
    pageNumbers.add(pageIndex + 1);
    bytesOut += await File(committed).length();
  }
  context.progress(1.0, stage: 'Готово');
  context.log(
    'info',
    'Экспортировано изображений: ${outputs.length} (${_fmtBytes(bytesOut)}) → '
        '${outputs.map((path) => p.basename(path)).join(', ')}',
  );
  return JobOutcome(
    outputs: outputs,
    bytesIn: await source.length(),
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'format': format,
      'extension': extension,
      'dpi': dpi,
      'quality': format == 'jpg' ? quality : null,
      'grayscale': grayscale,
      'source_pages': pageCount,
      'pages': outputs.length,
      'page_numbers': pageNumbers,
      'output_bytes': bytesOut,
    },
  );
}

/* ---------------------------------------------------------------- flatten */

/// `pdf.flatten`: объединение аннотаций и/или полей AcroForm с содержимым
/// страниц либо удаление аннотаций.
///
/// Вход: `source`, `outputDir?`, `password?`, `annotations?` (по умолчанию
/// true), `forms?` (по умолчанию true), `removeAnnotations?` (по умолчанию
/// false). Если задан `removeAnnotations`, обычные (не-виджет) аннотации
/// удаляются вместо объединения; поля формы обрабатываются по `forms`.
Future<JobOutcome> _flattenJob(JobRunContext context, PdfEngine engine) async {
  final source = await _requireSource(context);
  final password = _password(context);
  final annotations = context.boolOption('annotations', fallback: true);
  final forms = context.boolOption('forms', fallback: true);
  final removeAnnotations = context.boolOption('removeAnnotations');
  final flattenAnnotations = annotations && !removeAnnotations;
  if (!flattenAnnotations && !forms && !removeAnnotations) {
    throw const EngineException(
      'Не выбрано действие: включите объединение аннотаций/форм '
      'или удаление аннотаций.',
    );
  }
  final beforeInfo = await engine.info(
    source,
    password: password,
    cancel: context.cancel,
  );
  final bytesIn = await source.length();
  context.log(
    'info',
    'PDF ${p.basename(source.path)}: '
        '${removeAnnotations ? 'удаление аннотаций' : 'объединение аннотаций: ${flattenAnnotations ? 'да' : 'нет'}'}'
        ', формы: ${forms ? 'объединить' : 'оставить'}, '
        'страниц ${beforeInfo.pageCount}',
  );
  context.progress(0.05, stage: 'Объединение аннотаций/форм');
  final staged = _stageFile(context, 'flattened.pdf');
  await engine.flatten(
    source,
    staged,
    annotations: annotations,
    forms: forms,
    removeAnnotations: removeAnnotations,
    password: password,
    cancel: context.cancel,
    onProgress: (fraction, stage) =>
        context.progress(0.05 + fraction * 0.85, stage: stage),
  );
  context.cancel.throwIfCancelled();
  final afterInfo = await engine.info(staged, cancel: context.cancel);
  if (afterInfo.pageCount != beforeInfo.pageCount) {
    throw EngineException(
      'Число страниц изменилось после объединения: '
      '${beforeInfo.pageCount} → ${afterInfo.pageCount}.',
    );
  }
  context.progress(0.92, stage: 'Проверка целостности');
  final committed = await _commitPdf(
    context,
    source: source,
    staged: staged,
    suffix: '_flattened',
  );
  final bytesOut = await File(committed).length();
  context.progress(1.0, stage: 'Готово');
  context.log(
    'info',
    'Результат сохранён: ${p.basename(committed)} (${_fmtBytes(bytesOut)})',
  );
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'annotations': annotations,
      'annotations_flattened': flattenAnnotations,
      'remove_annotations': removeAnnotations,
      'forms': forms,
      'pages': afterInfo.pageCount,
      'output_bytes': bytesOut,
    },
  );
}

/* ----------------------------------------------------------- PAdES-подпись */

/// `pdf.sign`: PAdES-подпись PDF (detached CMS SignedData, SHA-256,
/// RSA PKCS#1 v1.5, subFilter `adobe.pkcs7.detached`) инкрементальным
/// обновлением без изменения исходных байтов.
///
/// Вход: `source`, `certPath` (PEM/DER сертификат или PKCS#12 `.p12`/`.pfx`),
/// `certPassword?`, `keyPath?` (PEM/DER ключ, если сертификат отдельно),
/// `keyPassword?`, `fieldName?` (по умолчанию свободное `Signature1`,
/// `Signature2`, …), `reason?`, `location?`, `contactInfo?`, `timestampUrl?`
/// (RFC 3161; сеть только при явно заданном URL), `outputDir?`, `password?`.
/// Результат: `<base>_signed.pdf`.
Future<JobOutcome> _signPdf(
  JobRunContext context,
  PdfEngine engine,
  TimestampClient? timestampClient,
) async {
  final source = await _requireSource(context);
  final password = _password(context);
  final certPath = context.stringOption('certPath');
  if (certPath == null) {
    throw const EngineException(
      'Укажите файл сертификата (certPath) — PEM/DER или PKCS#12 (.p12/.pfx).',
    );
  }
  final certFile = File(certPath);
  if (!await certFile.exists()) {
    throw EngineException('Файл сертификата не найден: $certPath');
  }
  final keyPath = context.stringOption('keyPath');
  Uint8List? keyBytes;
  if (keyPath != null) {
    final keyFile = File(keyPath);
    if (!await keyFile.exists()) {
      throw EngineException('Файл закрытого ключа не найден: $keyPath');
    }
    keyBytes = await keyFile.readAsBytes();
  }
  final certBytes = await certFile.readAsBytes();
  final extension = p.extension(certPath).toLowerCase();
  final PadesSigningIdentity identity;
  try {
    identity = PadesCredentialLoader.load(
      certOrStoreBytes: certBytes,
      privateKeyBytes: keyBytes,
      certPassword: context.stringOption('certPassword'),
      keyPassword: context.stringOption('keyPassword'),
      pkcs12: extension == '.p12' || extension == '.pfx' ? true : null,
    );
  } on PadesSignException catch (error) {
    throw EngineException(error.message, cause: error);
  }
  if (identity.expired) {
    context.log(
      'warn',
      'Срок действия сертификата подписанта истёк '
          '(${identity.certificate.notAfter?.toUtc().toIso8601String() ?? 'неизвестно'}).',
    );
  } else if (identity.notYetValid) {
    context.log(
      'warn',
      'Сертификат подписанта ещё не вступил в силу '
          '(${identity.certificate.notBefore?.toUtc().toIso8601String() ?? 'неизвестно'}).',
    );
  }
  final info = await engine.info(
    source,
    password: password,
    cancel: context.cancel,
  );
  if (info.encrypted) {
    throw const EngineException(
      'Подписание зашифрованных PDF не поддерживается: сначала снимите '
      'защиту (pdf.decrypt).',
    );
  }
  final pdfBytes = await source.readAsBytes();
  final fieldName = context.stringOption('fieldName');
  final timestampUrl = context.stringOption('timestampUrl');
  final reason = context.stringOption('reason');
  final location = context.stringOption('location');
  final contactInfo = context.stringOption('contactInfo');
  final signerLabel =
      identity.commonName ?? identity.organization ?? 'сертификат X.509';
  context.log(
    'info',
    'Подписание PDF ${p.basename(source.path)}: $signerLabel'
        '${fieldName != null ? ', поле $fieldName' : ''}'
        '${timestampUrl != null ? ', метка времени RFC 3161' : ', без метки времени'}',
  );
  context.progress(0.15, stage: 'Формирование подписи CMS');
  final PadesSignResult result;
  try {
    result = await PadesSigner.sign(
      pdfBytes: pdfBytes,
      identity: identity,
      options: PadesSignOptions(
        fieldName: fieldName,
        reason: reason,
        location: location,
        contactInfo: contactInfo,
        timestampUrl: timestampUrl,
      ),
      timestampClient: timestampClient,
    );
  } on PadesSignException catch (error) {
    throw EngineException(error.message, cause: error);
  }
  context.cancel.throwIfCancelled();
  context.progress(0.75, stage: 'Сохранение подписанного PDF');
  final staged = _stageFile(context, 'signed.pdf');
  await staged.writeAsBytes(result.pdfBytes, flush: true);
  context.progress(0.9, stage: 'Проверка целостности');
  final valid = await engine.validate(staged, cancel: context.cancel);
  if (!valid) {
    throw const EngineException(
      'Подписанный PDF не прошёл структурную проверку.',
    );
  }
  final committed = await _commitPdf(
    context,
    source: source,
    staged: staged,
    suffix: '_signed',
  );
  final bytesOut = await File(committed).length();
  context.progress(1.0, stage: 'Готово');
  final signerName =
      identity.commonName ?? identity.organization ?? 'Не указано';
  context.log(
    'info',
    'PDF подписан: поле ${result.fieldName}, подписант $signerName, '
        'CMS ${result.signatureBytes} Б'
        '${result.timestamped ? ', метка времени ${result.timestampGenTime}' : ''}',
  );
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: pdfBytes.length,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'signed': true,
      'field_name': result.fieldName,
      'signer_name': signerName,
      'signer_organization': identity.organization,
      'signer_common_name': identity.commonName,
      'digest_sha256': result.digestSha256Hex,
      'byte_range': result.byteRange,
      'timestamped': result.timestamped,
      if (result.timestampUrl != null) 'timestamp_url': result.timestampUrl,
      if (result.timestampGenTime != null)
        'timestamp_time': result.timestampGenTime,
      'algorithm': result.algorithm,
      'output_bytes': bytesOut,
      'pages': info.pageCount,
      'certificate_expired': identity.expired,
      'certificate_not_yet_valid': identity.notYetValid,
      'certificate_valid_now': identity.validNow,
      'certificate_not_before': identity.certificate.notBefore
          ?.toUtc()
          .toIso8601String(),
      'certificate_not_after': identity.certificate.notAfter
          ?.toUtc()
          .toIso8601String(),
      'signature_bytes': result.signatureBytes,
    },
  );
}

/* ------------------------------------------------------ доступность PDF */

/// `pdf.accessibility`: структурный отчёт доступности PDF (не сертификация
/// PDF/UA или WCAG).
///
/// Вход: `source`, `password?`, `outputDir?`. Результат:
/// `<base>_accessibility.json` (UTF-8) с признаками `/MarkInfo`, `/Marked`,
/// `/StructTreeRoot`, `/Lang`, `/Alt`, `/Tabs`, `/DisplayDocTitle`, заголовком
/// метаданных, закладками, текстовым слоем по страницам, оценкой 0…100 и
/// списком замечаний на русском.
Future<JobOutcome> _accessibilityJob(
  JobRunContext context,
  PdfEngine engine,
) async {
  final source = await _requireSource(context);
  final password = _password(context);
  context.progress(0.05, stage: 'Чтение структуры PDF');
  final info = await engine.info(
    source,
    password: password,
    cancel: context.cancel,
  );
  if (info.pageCount <= 0) {
    throw const EngineException('В PDF не найдено ни одной страницы.');
  }
  final bytes = await source.readAsBytes();
  final metadata = await engine.readMetadata(
    source,
    password: password,
    cancel: context.cancel,
  );
  final outlines = await engine.outlines(
    source,
    password: password,
    cancel: context.cancel,
  );
  context.progress(0.35, stage: 'Анализ текстового слоя');
  final structured = await engine.extractStructured(
    source,
    password: password,
    cancel: context.cancel,
  );
  context.cancel.throwIfCancelled();
  context.progress(0.7, stage: 'Оценка доступности');
  final report = PdfAccessibilityAnalyzer.analyze(
    pdfBytes: bytes,
    metadata: metadata,
    outlines: outlines,
    structured: structured,
    pageCount: info.pageCount,
  );
  context.log(
    'info',
    'Доступность PDF ${p.basename(source.path)}: оценка ${report.score}/100, '
        'тегированный: ${report.tagged ? 'да' : 'нет'}, текстовых страниц '
        '${report.textPages}/${report.pages}, замечаний ${report.findings.length}',
  );
  final staged = _stageFile(context, 'accessibility.json');
  final json = const JsonEncoder.withIndent('  ')
      .convert(report.toJson(sourceName: p.basename(source.path)));
  await staged.writeAsString('$json\n', encoding: utf8, flush: true);
  context.progress(0.9, stage: 'Сохранение отчёта');
  final targetPath = planOutputPath(
    sourcePath: source.path,
    outputDir: context.stringOption('outputDir'),
    extension: '.json',
    suffix: '_accessibility',
  );
  final committed = await _commitResult(
    context,
    staged: staged,
    targetPath: targetPath,
  );
  final bytesOut = await File(committed).length();
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytes.length,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'pages': report.pages,
      'tagged': report.tagged,
      'has_lang': report.hasLang,
      'lang': report.lang,
      'has_struct_tree': report.hasStructTree,
      'has_title': report.hasTitle,
      'title': report.title,
      'alt_texts_count': report.altTextsCount,
      'has_display_doc_title': report.hasDisplayDocTitle,
      'has_tabs_structure': report.hasTabsStructure,
      'bookmarks': report.bookmarks,
      'text_pages': report.textPages,
      'scanned_pages': report.scannedPages,
      'score': report.score,
      'findings': report.findings
          .map((finding) => finding.toJson())
          .toList(growable: false),
      'structural_only': true,
      'certified': false,
      'output_bytes': bytesOut,
    },
  );
}

/* -------------------------------------------------- удаление пустых страниц */

/// `pdf.removeBlank`: удаляет пустые (белые и без текстового слоя) страницы.
///
/// Вход: `source`, `password?`, `threshold?` (допустимое число «чернильных»
/// пикселей рендера 48 DPI, 0…1000000; по умолчанию адаптивный порог),
/// `outputDir?`. Результат: `<base>_noblank.pdf`. Если все страницы пустые —
/// ошибка «Не осталось непустых страниц.».
Future<JobOutcome> _removeBlankJob(
  JobRunContext context,
  PdfEngine engine,
) async {
  final source = await _requireSource(context);
  final password = _password(context);
  final threshold = context.intOption('threshold');
  if (threshold != null && (threshold < 0 || threshold > 1000000)) {
    throw const EngineException(
      'Порог пустой страницы (threshold): 0…1000000 пикселей.',
    );
  }
  final info = await engine.info(
    source,
    password: password,
    cancel: context.cancel,
  );
  if (info.pageCount <= 0) {
    throw const EngineException('В PDF не найдено ни одной страницы.');
  }
  final pageCount = info.pageCount;
  final work = Directory(
    context.workspace.resolveInside(
      context.workspace.outputDir,
      '_noblank_${DateTime.now().microsecondsSinceEpoch}',
    ),
  );
  await work.create(recursive: true);
  final keptPages = <int>[];
  final removedPages = <int>[];
  for (var page = 0; page < pageCount; page++) {
    context.cancel.throwIfCancelled();
    context.progress(
      0.05 + 0.55 * page / pageCount,
      stage: 'Проверка страницы ${page + 1} из $pageCount',
    );
    final blank = await isPdfPageBlank(
      engine,
      source,
      page,
      work,
      password: password,
      cancel: context.cancel,
      inkThreshold: threshold,
    );
    if (blank) {
      removedPages.add(page);
    } else {
      keptPages.add(page);
    }
  }
  if (keptPages.isEmpty) {
    throw const EngineException('Не осталось непустых страниц.');
  }
  context.log(
    'info',
    'Удаление пустых страниц ${p.basename(source.path)}: всего $pageCount, '
        'пустых ${removedPages.length}, остаётся ${keptPages.length}',
  );
  context.progress(0.7, stage: 'Сборка результата');
  final staged = _stageFile(context, 'noblank.pdf');
  await engine.extractPages(
    source,
    keptPages,
    staged,
    password: password,
    cancel: context.cancel,
  );
  context.cancel.throwIfCancelled();
  context.progress(0.92, stage: 'Проверка целостности');
  final committed = await _commitPdf(
    context,
    source: source,
    staged: staged,
    suffix: '_noblank',
  );
  final bytesOut = await File(committed).length();
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: await source.length(),
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'source_pages': pageCount,
      'kept_pages': keptPages.length,
      'removed_pages': removedPages.length,
      'removed_page_numbers': <int>[
        for (final index in removedPages) index + 1,
      ],
      'threshold': threshold,
      'output_bytes': bytesOut,
    },
  );
}

/* ------------------------------------------------------- автоповорот PDF */

/// `pdf.autoRotate`: эвристический автоповорот страниц по ориентации
/// текстовых строк (`engine.extractStructured`).
///
/// Если не менее 60 % непустых строк страницы вертикальные
/// (`height > width × 1.2`), страница поворачивается на 90° (верхняя строка в
/// левой половине) или 270° (в правой половине) через `applyPagePlan`.
/// Страницы без текстового слоя не изменяются. Вход: `source`, `password?`,
/// `outputDir?`. Результат: `<base>_autorotated.pdf`.
Future<JobOutcome> _autoRotateJob(
  JobRunContext context,
  PdfEngine engine,
) async {
  final source = await _requireSource(context);
  final password = _password(context);
  final geometries = await engine.pageGeometries(
    source,
    password: password,
    cancel: context.cancel,
  );
  if (geometries.isEmpty) {
    throw const EngineException('В PDF не найдено ни одной страницы.');
  }
  context.progress(0.15, stage: 'Анализ ориентации текста');
  final structured = await engine.extractStructured(
    source,
    password: password,
    cancel: context.cancel,
  );
  context.cancel.throwIfCancelled();
  final decisions = PdfAutoRotateDetector.detect(
    geometries: geometries,
    structured: structured,
  );
  final rotated = decisions
      .where((decision) => decision.rotation != 0)
      .toList(growable: false);
  context.log(
    'info',
    'Автоповорот PDF ${p.basename(source.path)}: страниц ${geometries.length}, '
        'к повороту ${rotated.length}'
        '${rotated.isEmpty ? '' : ' (${rotated.map((d) => '${d.pageIndex + 1}:${d.rotation}°').join(', ')})'}',
  );
  final plan = <PdfPagePlanItem>[
    for (var index = 0; index < geometries.length; index++)
      PdfPagePlanItem.source(index, rotation: decisions[index].rotation),
  ];
  context.progress(0.35, stage: 'Применение поворотов');
  final staged = _stageFile(context, 'autorotated.pdf');
  await engine.applyPagePlan(
    source,
    staged,
    plan,
    password: password,
    cancel: context.cancel,
    onProgress: (fraction, stage) =>
        context.progress(0.3 + fraction * 0.55, stage: stage),
  );
  context.cancel.throwIfCancelled();
  context.progress(0.92, stage: 'Проверка целостности');
  final committed = await _commitPdf(
    context,
    source: source,
    staged: staged,
    suffix: '_autorotated',
  );
  final bytesOut = await File(committed).length();
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: await source.length(),
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'source_pages': geometries.length,
      'rotated_pages': rotated.length,
      'detected_rotations': <Map<String, Object?>>[
        for (final decision in rotated)
          <String, Object?>{
            'page': decision.pageIndex + 1,
            'rotation': decision.rotation,
            'existing_rotation': geometries[decision.pageIndex].rotation,
            'vertical_lines': decision.verticalLines,
            'total_lines': decision.totalLines,
            'reason': decision.reason,
          },
      ],
      'pages_with_text': decisions
          .where((decision) => decision.totalLines > 0)
          .length,
      'output_bytes': bytesOut,
    },
  );
}
