import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../core/error/app_exception.dart';
import '../../core/logging/app_logger.dart';
import '../../core/process/cancellation.dart';
import '../base_engine.dart';
import 'pdf_engine.dart';

/// PDF-движок Android: PDFBox-Android (текст, формы, шифрование, объединение,
/// правка страниц) и `android.graphics.pdf.PdfRenderer` (рендер) через
/// MethodChannel `com.thodstein.omniforge/pdf_tools`.
///
/// Реализует тот же контракт [PdfEngine], что и Windows-движок (mutool/qpdf),
/// поэтому UI и задания работают одинаково на обеих платформах.
///
/// Платформенные ограничения (честно отражаются в контракте и метриках):
/// * редакция (`redact`) растеризует страницы с областями (200 DPI JPEG —
///   текст под областями не удаляется из потока, а заменяется растр-фоном);
///   [redactionRasterizes] = true, задание выставляет `redaction_rasterized`;
/// * линеаризация (`linearize`, Fast Web View) не поддерживается
///   ([supportsLinearize] = false) — задание падает до вызова движка с
///   понятной русской ошибкой, а прямой вызов метода также отклоняется.
class AndroidPdfEngine
    implements PdfEngine, PdfEngineCapabilities, PdfFormFillReporter {
  AndroidPdfEngine({MethodChannel? channel, bool? isAndroidOverride})
    : _channel =
          channel ?? const MethodChannel('com.thodstein.omniforge/pdf_tools'),
      _isAndroid = isAndroidOverride ?? Platform.isAndroid;

  static const String channelName = 'com.thodstein.omniforge/pdf_tools';

  final MethodChannel _channel;
  final bool _isAndroid;
  int _tokenCounter = 0;

  @override
  String get id => 'android_pdfbox';

  @override
  String get displayName => 'PDFBox-Android + PdfRenderer';

  @override
  EngineKind get kind => EngineKind.pdf;

  @override
  bool get isInstalled => _isAndroid;

  @override
  bool get redactionRasterizes => true;

  @override
  bool get supportsLinearize => false;

  @override
  Future<EngineHealth> probe() async {
    if (!_isAndroid) {
      return EngineHealth.unavailable(
        id,
        message: 'PDF-движок Android доступен только на Android',
      );
    }
    try {
      final result = await _channel.invokeMapMethod<String, Object?>('ping');
      return EngineHealth(
        engineId: id,
        available: true,
        version: (result?['version'] ?? 'PDFBox-Android').toString(),
        path: 'android:PDFBox-Android',
        message: 'готов',
      );
    } on PlatformException catch (error) {
      return EngineHealth.unavailable(id, message: error.message ?? error.code);
    } on MissingPluginException catch (error) {
      return EngineHealth.unavailable(
        id,
        message: 'Нативный PDF-канал Android недоступен: $error',
      );
    }
  }

  Future<T> _call<T>(
    String method,
    Map<String, Object?> arguments, {
    CancellationToken? cancel,
  }) async {
    if (!_isAndroid) {
      throw const EngineException(
        'PDF-движок Android доступен только в сборке для Android.',
      );
    }
    cancel?.throwIfCancelled();
    final token =
        'pdf_${DateTime.now().microsecondsSinceEpoch}_${_tokenCounter++}';
    void onCancel() {
      unawaited(
        _channel
            .invokeMethod<void>('cancel', <String, Object?>{'token': token})
            .catchError((Object error) {
              AppLogger.debug('pdf', 'Отмена PDF-операции: $error');
            }),
      );
    }

    cancel?.onCancel(onCancel);
    try {
      final result = await _channel.invokeMethod<T>(method, <String, Object?>{
        'token': token,
        ...arguments,
      });
      cancel?.throwIfCancelled();
      if (result == null) {
        throw EngineException(
          'Нативный PDF-движок не вернул результат ($method).',
        );
      }
      return result;
    } on PlatformException catch (error) {
      if (error.code == 'CANCELLED') {
        throw CancelledException(cancel?.reason ?? 'Операция отменена.');
      }
      throw EngineException(
        error.message ?? 'Ошибка PDF-движка Android: ${error.code}',
        cause: error,
      );
    } on MissingPluginException catch (error) {
      throw EngineException(
        'Нативный PDF-канал Android недоступен: $error',
        cause: error,
      );
    } finally {
      cancel?.removeOnCancel(onCancel);
    }
  }

  Future<void> _prepareTarget(File target) async {
    await target.parent.create(recursive: true);
    if (await target.exists()) await target.delete();
  }

  Future<File> _requireExists(File file, String what) async {
    if (!await file.exists()) {
      throw EngineException('$what не найден: ${file.path}');
    }
    return file;
  }

  String? _encodePassword(String? password) =>
      password == null || password.isEmpty ? null : password;

  @override
  Future<PdfInfo> info(
    File file, {
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireExists(file, 'PDF-файл');
    final result = await _call<Map<Object?, Object?>>('info', <String, Object?>{
      'path': file.path,
      'password': _encodePassword(password),
    }, cancel: cancel);
    final rawMetadata = result['metadata'];
    final metadata = <String, String>{};
    if (rawMetadata is Map) {
      for (final entry in rawMetadata.entries) {
        final key = '${entry.key ?? ''}'.trim();
        final value = '${entry.value ?? ''}'.trim();
        if (key.isNotEmpty && value.isNotEmpty) metadata[key] = value;
      }
    }
    final pageCount = (result['pageCount'] as num?)?.toInt() ?? 0;
    return PdfInfo(
      pageCount: pageCount,
      encrypted: result['encrypted'] == true,
      metadata: metadata,
      fileSize: await file.length(),
      version: result['version']?.toString(),
    );
  }

  List<double>? _box(dynamic raw) {
    if (raw is! List || raw.length < 4) return null;
    final values = <double>[];
    for (final item in raw.take(4)) {
      final value = item is num ? item.toDouble() : double.tryParse('$item');
      if (value == null || !value.isFinite) return null;
      values.add(value);
    }
    return values;
  }

  @override
  Future<List<PdfPageGeometry>> pageGeometries(
    File file, {
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireExists(file, 'PDF-файл');
    final raw = await _call<List<Object?>>('pageGeometries', <String, Object?>{
      'path': file.path,
      'password': _encodePassword(password),
    }, cancel: cancel);
    final result = <PdfPageGeometry>[];
    for (final item in raw) {
      if (item is! Map) continue;
      result.add(
        PdfPageGeometry(
          width: (item['width'] as num?)?.toDouble() ?? 0,
          height: (item['height'] as num?)?.toDouble() ?? 0,
          rotation: (item['rotation'] as num?)?.toInt() ?? 0,
          mediaBox: _box(item['mediaBox']),
          cropBox: _box(item['cropBox']),
        ),
      );
    }
    if (result.isEmpty) {
      throw const EngineException('В PDF не найдено ни одной страницы.');
    }
    return result;
  }

  @override
  Future<File> renderPage(
    File source,
    int pageIndex,
    File targetPng, {
    int dpi = 96,
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireExists(source, 'PDF-файл');
    if (pageIndex < 0) {
      throw const EngineException('Некорректный индекс страницы PDF.');
    }
    if (dpi < 12 || dpi > 600) {
      throw const EngineException(
        'DPI рендера должен быть в диапазоне 12–600.',
      );
    }
    await _prepareTarget(targetPng);
    await _call<String>('renderPage', <String, Object?>{
      'path': source.path,
      'pageIndex': pageIndex,
      'target': targetPng.path,
      'dpi': dpi,
      'password': _encodePassword(password),
    }, cancel: cancel);
    if (!await targetPng.exists() || await targetPng.length() == 0) {
      throw const EngineException('Android-движок не создал PNG страницы.');
    }
    return targetPng;
  }

  @override
  Future<String> extractText(
    File source, {
    String? password,
    int? pageIndex,
    CancellationToken? cancel,
  }) async {
    await _requireExists(source, 'PDF-файл');
    return _call<String>('extractText', <String, Object?>{
      'path': source.path,
      'password': _encodePassword(password),
      'pageIndex': pageIndex,
    }, cancel: cancel);
  }

  @override
  Future<PdfStructuredText> extractStructured(
    File source, {
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireExists(source, 'PDF-файл');
    final rawJson = await _call<String>('extractStructured', <String, Object?>{
      'path': source.path,
      'password': _encodePassword(password),
    }, cancel: cancel);
    final decoded = jsonDecode(rawJson);
    if (decoded is! Map) {
      throw const EngineException(
        'Не удалось разобрать структурированный текст PDF.',
      );
    }
    final rawPages = decoded['pages'];
    if (rawPages is! List) {
      throw const EngineException('В ответе движка отсутствуют страницы.');
    }
    final pages = <PdfTextPage>[];
    for (var pageIndex = 0; pageIndex < rawPages.length; pageIndex++) {
      final pageRaw = rawPages[pageIndex];
      if (pageRaw is! Map) continue;
      final lines = <PdfTextLine>[];
      final rawLines = pageRaw['lines'];
      if (rawLines is List) {
        for (final lineRaw in rawLines) {
          if (lineRaw is! Map) continue;
          final text = lineRaw['text']?.toString() ?? '';
          if (text.isEmpty) continue;
          lines.add(
            PdfTextLine(
              pageIndex: pageIndex,
              text: text,
              x: (lineRaw['x'] as num?)?.toDouble() ?? 0,
              y: (lineRaw['y'] as num?)?.toDouble() ?? 0,
              width: (lineRaw['width'] as num?)?.toDouble() ?? 0,
              height: (lineRaw['height'] as num?)?.toDouble() ?? 0,
              fontSize: (lineRaw['fontSize'] as num?)?.toDouble(),
            ),
          );
        }
      }
      pages.add(
        PdfTextPage(
          pageIndex: pageIndex,
          width: (pageRaw['width'] as num?)?.toDouble() ?? 595.28,
          height: (pageRaw['height'] as num?)?.toDouble() ?? 841.89,
          lines: lines,
        ),
      );
    }
    return PdfStructuredText(pages: pages);
  }

  @override
  Future<List<PdfOutlineItem>> outlines(
    File file, {
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireExists(file, 'PDF-файл');
    final rawJson = await _call<String>('outlines', <String, Object?>{
      'path': file.path,
      'password': _encodePassword(password),
    }, cancel: cancel);
    final decoded = jsonDecode(rawJson);
    return _parseOutlines(decoded);
  }

  List<PdfOutlineItem> _parseOutlines(dynamic raw) {
    if (raw is! List) return const <PdfOutlineItem>[];
    final result = <PdfOutlineItem>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final title = (item['title'] ?? '').toString().trim();
      final pageIndex = (item['pageIndex'] as num?)?.toInt();
      final children = _parseOutlines(item['children']);
      if (title.isEmpty && children.isEmpty) continue;
      result.add(
        PdfOutlineItem(
          title: title.isEmpty ? 'Раздел' : title,
          pageIndex: pageIndex,
          children: children,
        ),
      );
    }
    return result;
  }

  @override
  Future<File> merge(
    List<File> inputs,
    File target, {
    CancellationToken? cancel,
  }) async {
    if (inputs.isEmpty) {
      throw const EngineException('Не переданы PDF-файлы для объединения.');
    }
    for (final input in inputs) {
      await _requireExists(input, 'PDF-файл');
    }
    await _prepareTarget(target);
    await _call<String>('merge', <String, Object?>{
      'inputs': inputs.map((file) => file.path).toList(growable: false),
      'target': target.path,
    }, cancel: cancel);
    if (!await target.exists() || await target.length() == 0) {
      throw const EngineException('Android-движок не создал объединённый PDF.');
    }
    return target;
  }

  @override
  Future<File> extractPages(
    File source,
    List<int> pages,
    File target, {
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireExists(source, 'PDF-файл');
    if (pages.isEmpty) {
      throw const EngineException('Не выбрана ни одна страница PDF.');
    }
    if (pages.any((index) => index < 0)) {
      throw const EngineException(
        'Индекс страницы PDF не может быть отрицательным.',
      );
    }
    await _prepareTarget(target);
    await _call<String>('extractPages', <String, Object?>{
      'source': source.path,
      'pages': pages,
      'target': target.path,
      'password': _encodePassword(password),
    }, cancel: cancel);
    if (!await target.exists() || await target.length() == 0) {
      throw const EngineException('Android-движок не создал выборку страниц.');
    }
    return target;
  }

  Map<String, Object?> _encodePlanItem(PdfPagePlanItem item) {
    if (item.isBlank) {
      return <String, Object?>{
        'sourcePage': null,
        'rotation': item.rotation,
        'blankSize': <String, double>{
          'width': item.blankSize.width,
          'height': item.blankSize.height,
        },
        'background': item.background.name,
      };
    }
    return <String, Object?>{
      'sourcePage': item.sourcePage,
      'rotation': item.rotation,
      if (item.crop != null && !item.crop!.isZero)
        'crop': <String, double>{
          'left': item.crop!.left,
          'top': item.crop!.top,
          'right': item.crop!.right,
          'bottom': item.crop!.bottom,
        },
      'autoTrim': item.autoTrim,
      if (item.normalize != null)
        'normalize': <String, double>{
          'width': item.normalize!.width,
          'height': item.normalize!.height,
        },
    };
  }

  @override
  Future<File> applyPagePlan(
    File source,
    File target,
    List<PdfPagePlanItem> plan, {
    String? password,
    CancellationToken? cancel,
    void Function(double fraction, String stage)? onProgress,
  }) async {
    await _requireExists(source, 'PDF-файл');
    if (plan.isEmpty) {
      throw const EngineException('План страниц пуст.');
    }
    await _prepareTarget(target);
    onProgress?.call(0.1, 'Подготовка плана страниц');
    await _call<String>('applyPagePlan', <String, Object?>{
      'source': source.path,
      'target': target.path,
      'password': _encodePassword(password),
      'plan': plan.map(_encodePlanItem).toList(growable: false),
    }, cancel: cancel);
    if (!await target.exists() || await target.length() == 0) {
      throw const EngineException('Android-движок не применил план страниц.');
    }
    onProgress?.call(1.0, 'Готово');
    return target;
  }

  @override
  Future<PdfCompressOutcome> compress(
    File source,
    File target,
    PdfCompressOptions options, {
    String? password,
    CancellationToken? cancel,
    void Function(double fraction, String stage)? onProgress,
  }) async {
    await _requireExists(source, 'PDF-файл');
    final originalBytes = await source.length();
    final presetDpi =
        options.dpi ??
        switch (options.preset) {
          PdfCompressionPreset.screen => 72,
          PdfCompressionPreset.office => 150,
          PdfCompressionPreset.print => 300,
        };
    final presetQuality =
        options.jpegQuality ??
        switch (options.preset) {
          PdfCompressionPreset.screen => 55,
          PdfCompressionPreset.office => 75,
          PdfCompressionPreset.print => 88,
        };
    final work = await Directory.systemTemp.createTemp('of_android_pdf_');
    var attempts = 0;

    Future<File> attempt(int quality, int dpi) async {
      cancel?.throwIfCancelled();
      attempts++;
      final out = File(p.join(work.path, 'a${attempts}_q${quality}_d$dpi.pdf'));
      await _call<String>('compressOnce', <String, Object?>{
        'source': source.path,
        'target': out.path,
        'password': _encodePassword(password),
        'quality': quality.clamp(20, 95),
        'dpi': dpi.clamp(24, 600),
        'preset': options.preset.name,
        'bitonalOptimize': options.bitonalOptimize,
      }, cancel: cancel);
      if (!await out.exists() || await out.length() == 0) {
        throw const EngineException('Android-движок не создал сжатый PDF.');
      }
      return out;
    }

    Future<void> finish(File chosen) async {
      await _prepareTarget(target);
      await chosen.copy(target.path);
    }

    try {
      final targetBytes = options.targetBytes;
      if (targetBytes == null) {
        onProgress?.call(0.2, 'Сжатие изображений и потоков');
        final out = await attempt(presetQuality, presetDpi);
        final size = await out.length();
        await finish(out);
        onProgress?.call(1.0, 'Готово');
        return PdfCompressOutcome(
          file: target,
          originalBytes: originalBytes,
          outputBytes: size,
          attempts: attempts,
          quality: presetQuality,
          dpi: presetDpi,
          withinTarget: true,
        );
      }
      if (targetBytes < 1024) {
        throw const EngineException(
          'Целевой размер PDF должен быть не меньше 1 КБ.',
        );
      }
      onProgress?.call(
        0.05,
        'Подбор параметров до ${(targetBytes / 1024).round()} КБ',
      );
      final ladder = <int>{
        presetDpi,
        for (final d in <int>[
          300,
          260,
          220,
          190,
          150,
          130,
          110,
          96,
          84,
          72,
          60,
          48,
          40,
          32,
        ])
          if (d <= presetDpi) d,
      }.toList()..sort((a, b) => b.compareTo(a));
      File? bestFile;
      var bestSize = 0;
      var bestQuality = 0;
      var bestDpi = 0;
      var found = false;
      const minQuality = 20;
      const maxQuality = 92;
      for (final dpi in ladder) {
        cancel?.throwIfCancelled();
        if (attempts >= 26) break;
        final lowFile = await attempt(minQuality, dpi);
        final lowSize = await lowFile.length();
        if (lowSize > targetBytes) {
          onProgress?.call(
            (0.1 + attempts * 0.025).clamp(0.0, 0.9),
            'DPI $dpi: минимум качества не укладывается '
            '(${(lowSize / 1024).round()} КБ)',
          );
          continue;
        }
        var qLo = minQuality + 1;
        var qHi = maxQuality;
        var currentBestFile = lowFile;
        var currentBestSize = lowSize;
        var currentBestQuality = minQuality;
        while (qLo <= qHi) {
          cancel?.throwIfCancelled();
          if (attempts >= 28) break;
          final mid = (qLo + qHi) ~/ 2;
          final midFile = await attempt(mid, dpi);
          final midSize = await midFile.length();
          onProgress?.call(
            (attempts / 30).clamp(0.05, 0.92),
            'DPI $dpi, качество $mid: ${(midSize / 1024).round()} КБ',
          );
          if (midSize <= targetBytes) {
            currentBestFile = midFile;
            currentBestSize = midSize;
            currentBestQuality = mid;
            qLo = mid + 1;
          } else {
            qHi = mid - 1;
          }
        }
        if (currentBestSize > bestSize) {
          bestFile = currentBestFile;
          bestSize = currentBestSize;
          bestQuality = currentBestQuality;
          bestDpi = dpi;
        }
        found = true;
        if (bestSize >= (targetBytes * 0.95).floor()) break;
      }
      if (!found || bestFile == null) {
        throw EngineException(
          'Не удалось сжать PDF до ${(targetBytes / 1024).round()} КБ '
          '(даже минимальное качество и DPI превышают лимит).',
        );
      }
      await finish(bestFile);
      final finalSize = await target.length();
      onProgress?.call(1.0, 'Готово');
      return PdfCompressOutcome(
        file: target,
        originalBytes: originalBytes,
        outputBytes: finalSize,
        attempts: attempts,
        quality: bestQuality,
        dpi: bestDpi,
        withinTarget:
            finalSize <= targetBytes &&
            finalSize >= (targetBytes * 0.95).floor(),
      );
    } finally {
      try {
        if (await work.exists()) await work.delete(recursive: true);
      } on FileSystemException catch (error) {
        AppLogger.debug('pdf', 'Очистка временного каталога сжатия: $error');
      }
    }
  }

  @override
  Future<File> encrypt(
    File source,
    File target,
    PdfEncryptOptions options, {
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireExists(source, 'PDF-файл');
    await _prepareTarget(target);
    final perms = options.permissions;
    await _call<String>('encrypt', <String, Object?>{
      'source': source.path,
      'target': target.path,
      'password': _encodePassword(password),
      'userPassword': options.userPassword ?? '',
      'ownerPassword': options.ownerPassword ?? '',
      'permissions': <String, bool>{
        'print': perms.print,
        'printHighQuality': perms.printHighQuality,
        'copy': perms.copy,
        'modify': perms.modify,
        'annotate': perms.annotate,
        'forms': perms.forms,
        'assemble': perms.assemble,
        'accessibility': perms.accessibility,
      },
    }, cancel: cancel);
    if (!await target.exists() || await target.length() == 0) {
      throw const EngineException(
        'Android-движок не создал зашифрованный PDF.',
      );
    }
    return target;
  }

  @override
  Future<File> decrypt(
    File source,
    File target, {
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireExists(source, 'PDF-файл');
    await _prepareTarget(target);
    await _call<String>('decrypt', <String, Object?>{
      'source': source.path,
      'target': target.path,
      'password': _encodePassword(password),
    }, cancel: cancel);
    if (!await target.exists() || await target.length() == 0) {
      throw const EngineException('Android-движок не расшифровал PDF.');
    }
    return target;
  }

  /// Редакция на Android растеризует страницы с областями (200 DPI JPEG):
  /// содержимое под областями заменяется изображением, исходный текстовый
  /// поток PDFBox-Android не вычищает. Задание честно помечает это метрикой
  /// `redaction_rasterized: true` ([redactionRasterizes]).
  @override
  Future<File> redact(
    File source,
    File target,
    List<PdfRedactionRegion> regions, {
    String? password,
    CancellationToken? cancel,
    void Function(double fraction, String stage)? onProgress,
  }) async {
    await _requireExists(source, 'PDF-файл');
    await _prepareTarget(target);
    onProgress?.call(0.1, 'Подготовка редакции');
    await _call<String>('redact', <String, Object?>{
      'source': source.path,
      'target': target.path,
      'password': _encodePassword(password),
      'regions': regions
          .map((region) => region.normalized())
          .map(
            (region) => <String, Object?>{
              'pageIndex': region.pageIndex,
              'left': region.left,
              'top': region.top,
              'right': region.right,
              'bottom': region.bottom,
              'fillArgb': region.fillArgb,
            },
          )
          .toList(growable: false),
    }, cancel: cancel);
    if (!await target.exists() || await target.length() == 0) {
      throw const EngineException('Android-движок не выполнил редакцию PDF.');
    }
    onProgress?.call(1.0, 'Готово');
    return target;
  }

  @override
  Future<File> overlay(
    File base,
    File overlay,
    File target, {
    bool underlay = false,
    int? fromPage,
    int? toPage,
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireExists(base, 'Основной PDF');
    await _requireExists(overlay, 'Оверлей PDF');
    await _prepareTarget(target);
    await _call<String>('overlay', <String, Object?>{
      'base': base.path,
      'overlay': overlay.path,
      'target': target.path,
      'underlay': underlay,
      'fromPage': fromPage,
      'toPage': toPage,
      'password': _encodePassword(password),
    }, cancel: cancel);
    if (!await target.exists() || await target.length() == 0) {
      throw const EngineException('Android-движок не выполнил наложение PDF.');
    }
    return target;
  }

  @override
  Future<File> sanitizeMetadata(
    File source,
    File target, {
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireExists(source, 'PDF-файл');
    await _prepareTarget(target);
    await _call<String>('sanitizeMetadata', <String, Object?>{
      'source': source.path,
      'target': target.path,
      'password': _encodePassword(password),
    }, cancel: cancel);
    if (!await target.exists() || await target.length() == 0) {
      throw const EngineException('Android-движок не очистил метаданные PDF.');
    }
    return target;
  }

  Map<String, String> _metadataMap(dynamic raw) {
    final metadata = <String, String>{};
    if (raw is Map) {
      for (final entry in raw.entries) {
        final key = '${entry.key ?? ''}'.trim();
        final value = '${entry.value ?? ''}'.trim();
        if (key.isNotEmpty && value.isNotEmpty) metadata[key] = value;
      }
    }
    return metadata;
  }

  int? _pdfaPartFrom(Map<Object?, Object?> result, Map<String, String> map) {
    for (final raw in <Object?>[
      result['pdfaPart'],
      result['pdfaidPart'],
      result['pdfaid_part'],
      map['pdfaPart'],
      map['pdfaid:part'],
    ]) {
      if (raw is num) return raw.toInt();
      final parsed = int.tryParse('${raw ?? ''}'.trim());
      if (parsed != null) return parsed;
    }
    return null;
  }

  String? _pdfaConformanceFrom(
    Map<Object?, Object?> result,
    Map<String, String> map,
  ) {
    for (final raw in <Object?>[
      result['pdfaConformance'],
      result['pdfaidConformance'],
      result['pdfaid_conformance'],
      map['pdfaConformance'],
      map['pdfaid:conformance'],
    ]) {
      final value = '${raw ?? ''}'.trim().toLowerCase();
      if (value.isNotEmpty) return value;
    }
    return null;
  }

  @override
  Future<PdfMetadata> readMetadata(
    File source, {
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireExists(source, 'PDF-файл');
    final result = await _call<Map<Object?, Object?>>(
      'readMetadata',
      <String, Object?>{
        'path': source.path,
        'password': _encodePassword(password),
      },
      cancel: cancel,
    );
    final metadata = _metadataMap(result['metadata']);
    return PdfMetadata.fromMap(
      metadata,
      hasXmp: result['hasXmp'] == true,
      pdfaPart: _pdfaPartFrom(result, metadata),
      pdfaConformance: _pdfaConformanceFrom(result, metadata),
    );
  }

  @override
  Future<File> updateMetadata(
    File source,
    File target, {
    required PdfMetadataUpdate update,
    String? password,
    CancellationToken? cancel,
    void Function(double fraction, String stage)? onProgress,
  }) async {
    await _requireExists(source, 'PDF-файл');
    if (!update.hasAnyAction) {
      throw const EngineException('Не заданы изменения метаданных PDF.');
    }
    for (final entry in update.changedFields.entries) {
      if (entry.value.length > 4096) {
        throw EngineException(
          'Значение поля метаданных «${entry.key}» слишком длинное '
          '(максимум 4096 символов).',
        );
      }
    }
    await _prepareTarget(target);
    onProgress?.call(0.1, 'Обновление метаданных');
    await _call<String>('updateMetadata', <String, Object?>{
      'source': source.path,
      'target': target.path,
      'password': _encodePassword(password),
      'fields': update.changedFields,
      'stripAll': update.stripAll,
      'removeAttachments': update.removeAttachments,
    }, cancel: cancel);
    if (!await target.exists() || await target.length() == 0) {
      throw const EngineException('Android-движок не обновил метаданные PDF.');
    }
    onProgress?.call(1.0, 'Готово');
    return target;
  }

  @override
  Future<File> flatten(
    File source,
    File target, {
    bool annotations = true,
    bool forms = true,
    bool removeAnnotations = false,
    String? password,
    CancellationToken? cancel,
    void Function(double fraction, String stage)? onProgress,
  }) async {
    await _requireExists(source, 'PDF-файл');
    final flattenAnnotations = annotations && !removeAnnotations;
    if (!flattenAnnotations && !forms && !removeAnnotations) {
      throw const EngineException(
        'Не выбрано действие: включите объединение аннотаций/форм '
        'или удаление аннотаций.',
      );
    }
    await _prepareTarget(target);
    onProgress?.call(0.1, 'Подготовка к объединению аннотаций');
    await _call<String>('flattenPdf', <String, Object?>{
      'source': source.path,
      'target': target.path,
      'password': _encodePassword(password),
      'annotations': annotations,
      'forms': forms,
      'removeAnnotations': removeAnnotations,
    }, cancel: cancel);
    if (!await target.exists() || await target.length() == 0) {
      throw const EngineException(
        'Android-движок не объединил аннотации/формы PDF.',
      );
    }
    onProgress?.call(1.0, 'Готово');
    return target;
  }

  /// PDFBox-Android не формирует линейную структуру Fast Web View: метод
  /// всегда отклоняется до вызова нативного канала (нативная сторона также
  /// выбрасывает ошибку). Задание `pdf.linearize` проверяет
  /// [supportsLinearize] ещё до вызова движка.
  @override
  Future<File> linearize(
    File source,
    File target, {
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireExists(source, 'PDF-файл');
    throw const EngineException(
      'Линеаризация PDF (Fast Web View) не поддерживается на Android: '
      'PDFBox-Android не сохраняет линейную структуру. Откройте файл '
      'в Windows-версии OmniForge.',
    );
  }

  @override
  Future<File> repair(
    File source,
    File target, {
    CancellationToken? cancel,
  }) async {
    await _requireExists(source, 'PDF-файл');
    await _prepareTarget(target);
    await _call<String>('repair', <String, Object?>{
      'source': source.path,
      'target': target.path,
    }, cancel: cancel);
    if (!await target.exists() || await target.length() == 0) {
      throw const EngineException('Android-движок не восстановил PDF.');
    }
    return target;
  }

  @override
  Future<bool> validate(
    File source, {
    String? password,
    CancellationToken? cancel,
  }) async {
    if (!await source.exists()) return false;
    try {
      final result = await _call<bool>('validate', <String, Object?>{
        'path': source.path,
        'password': _encodePassword(password),
      }, cancel: cancel);
      return result;
    } on CancelledException {
      rethrow;
    } on EngineException catch (error) {
      if (error.message.contains('недоступен')) rethrow;
      return false;
    }
  }

  @override
  Future<File> convertToPdfA(
    File source,
    File target, {
    String conformance = '2b',
    File? iccProfile,
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireExists(source, 'PDF-файл');
    final conf = conformance.trim().toLowerCase();
    if (!RegExp(r'^[123][bu]$').hasMatch(conf)) {
      throw EngineException(
        'Некорректный профиль PDF/A: «$conformance» (ожидается 1b/2b/2u/3b).',
      );
    }
    if (iccProfile == null || !await iccProfile.exists()) {
      throw const EngineException(
        'Для экспорта PDF/A не найден ICC-профиль sRGB (assets/icc/sRGB2014.icc).',
      );
    }
    await _prepareTarget(target);
    final iccBytes = await iccProfile.readAsBytes();
    await _call<String>('convertToPdfA', <String, Object?>{
      'source': source.path,
      'target': target.path,
      'password': _encodePassword(password),
      'conformance': conf,
      'iccBytesBase64': base64Encode(iccBytes),
    }, cancel: cancel);
    if (!await target.exists() || await target.length() == 0) {
      throw const EngineException('Android-движок не сформировал PDF/A.');
    }
    return target;
  }

  @override
  Future<List<PdfFormField>> formFields(
    File source, {
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireExists(source, 'PDF-файл');
    final rawJson = await _call<String>('formFields', <String, Object?>{
      'source': source.path,
      'password': _encodePassword(password),
    }, cancel: cancel);
    final decoded = jsonDecode(rawJson);
    if (decoded is! List) return const <PdfFormField>[];
    final result = <PdfFormField>[];
    for (final item in decoded) {
      if (item is! Map) continue;
      final name = (item['name'] ?? '').toString().trim();
      if (name.isEmpty) continue;
      final rawOptions = item['options'];
      result.add(
        PdfFormField(
          name: name,
          type: (item['type'] ?? 'unknown').toString(),
          value: item['value']?.toString(),
          pageIndex: (item['pageIndex'] as num?)?.toInt(),
          rect: _box(item['rect']),
          options: rawOptions is List
              ? rawOptions.map((e) => '$e').toList(growable: false)
              : const <String>[],
          readOnly: item['readOnly'] == true,
        ),
      );
    }
    return result;
  }

  @override
  Future<File> fillForm(
    File source,
    File target,
    Map<String, String> values, {
    bool flatten = true,
    String? password,
    CancellationToken? cancel,
  }) async {
    final result = await fillFormWithReport(
      source,
      target,
      values,
      flatten: flatten,
      password: password,
      cancel: cancel,
    );
    return result.file;
  }

  List<String> _stringList(dynamic raw) {
    if (raw is! List) return const <String>[];
    return raw
        .map((item) => '${item ?? ''}'.trim())
        .where((item) => item.isNotEmpty)
        .toList(growable: false);
  }

  /// Заполняет форму через канал `fillForm`. Нативный контракт может вернуть
  /// как путь к файлу (прежний вариант), так и объект/JSON-строку с полями
  /// `filledFields`, `unfilledFields`, `radioFields` — оба варианта
  /// поддерживаются, чтобы отчёт о незаполненных полях доходил до метрик.
  @override
  Future<PdfFormFillResult> fillFormWithReport(
    File source,
    File target,
    Map<String, String> values, {
    bool flatten = true,
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireExists(source, 'PDF-файл');
    await _prepareTarget(target);
    final raw = await _call<Object?>('fillForm', <String, Object?>{
      'source': source.path,
      'target': target.path,
      'values': values,
      'flatten': flatten,
      'password': _encodePassword(password),
    }, cancel: cancel);
    if (!await target.exists() || await target.length() == 0) {
      throw const EngineException('Android-движок не заполнил форму PDF.');
    }
    Object? parsed = raw;
    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.startsWith('{') && trimmed.endsWith('}')) {
        try {
          parsed = jsonDecode(trimmed);
        } on FormatException {
          parsed = raw;
        }
      }
    }
    if (parsed is! Map) {
      return PdfFormFillResult(
        file: target,
        filledFields: List<String>.unmodifiable(values.keys),
      );
    }
    final map = <String, Object?>{
      for (final entry in parsed.entries) '${entry.key}': entry.value,
    };
    final unfilled = <String>{
      ..._stringList(map['unfilledFields']),
      ..._stringList(map['unfilled_fields']),
      ..._stringList(map['unfilled']),
    };
    final filledRaw = <String>[
      ..._stringList(map['filledFields']),
      ..._stringList(map['filled_fields']),
      ..._stringList(map['filled']),
    ];
    final filled = filledRaw.isNotEmpty
        ? filledRaw
        : values.keys.where((name) => !unfilled.contains(name)).toList();
    final radio = <String>{
      ..._stringList(map['radioFields']),
      ..._stringList(map['radio_fields']),
      ..._stringList(map['radio']),
    };
    return PdfFormFillResult(
      file: target,
      filledFields: List<String>.unmodifiable(filled),
      unfilledFields: List<String>.unmodifiable(unfilled),
      radioFields: List<String>.unmodifiable(radio),
    );
  }

  @override
  Future<EngineResult> execute(
    EngineRequest request, {
    required CancellationToken cancel,
    void Function(EngineProgress progress)? onProgress,
  }) async {
    throw EngineException(
      'Операция «${request.operation}» не поддерживается типизированным PDF-движком.',
    );
  }

  @override
  Future<void> dispose() async {}
}
