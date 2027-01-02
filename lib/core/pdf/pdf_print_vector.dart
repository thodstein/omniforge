import 'dart:io';

import '../error/app_exception.dart';
import '../logging/app_logger.dart';
import '../process/cancellation.dart';
import '../python/python_sidecar.dart';
import 'pdf_print_layout.dart';

/// Ошибка: векторная печать PDF недоступна (нет интерпретатора сайдкара или
/// модуля PyMuPDF). Вызывающий код может откатиться на растровый путь
/// [PdfPrintLayout].
class PdfPrintVectorUnavailable implements Exception {
  const PdfPrintVectorUnavailable(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Режим векторной печатной раскладки.
enum PdfPrintMode { nUp, booklet }

/// План векторной печатной раскладки.
///
/// Повторяет проверки и геометрию [PdfPrintLayout] (сетка N-up, размеры листов
/// A4, ориентация, поля/промежутки в пикселях при выбранном DPI), но результат
/// собирается векторно: страницы встраиваются в PDF без растеризации.
class PdfPrintPlan {
  PdfPrintPlan._({
    required this.mode,
    required this.perSheet,
    required this.landscape,
    required this.dpi,
    required this.gap,
    required this.margin,
    required this.borders,
    required this.columns,
    required this.rows,
    required this.sheet,
  });

  /// N-up: [perSheet] страниц на лист (2, 4, 6, 9 или 16).
  factory PdfPrintPlan.nUp({
    int perSheet = 4,
    bool landscape = false,
    int dpi = PdfPrintLayout.defaultDpi,
    int gap = 8,
    int margin = 14,
    bool borders = true,
  }) {
    final grid = PdfPrintLayout.gridFor(perSheet);
    final sheet = landscape
        ? PrintSheetSize.a4Landscape
        : PrintSheetSize.a4Portrait;
    _validateGeometry(
      dpi: dpi,
      gap: gap,
      margin: margin,
      columns: grid.columns,
      rows: grid.rows,
      landscape: landscape,
    );
    return PdfPrintPlan._(
      mode: PdfPrintMode.nUp,
      perSheet: perSheet,
      landscape: landscape,
      dpi: dpi,
      gap: gap,
      margin: margin,
      borders: borders,
      columns: grid.columns,
      rows: grid.rows,
      sheet: sheet,
    );
  }

  /// Буклет: 2 страницы на стороне A4 landscape, спуск полос как в
  /// [PdfPrintLayout.composeBooklet].
  factory PdfPrintPlan.booklet({int dpi = PdfPrintLayout.defaultDpi}) {
    if (dpi < PdfPrintLayout.minDpi || dpi > PdfPrintLayout.maxDpi) {
      throw ArgumentError.value(dpi, 'dpi', 'Допустимо 72…600 DPI');
    }
    return PdfPrintPlan._(
      mode: PdfPrintMode.booklet,
      perSheet: 4,
      landscape: true,
      dpi: dpi,
      gap: 0,
      margin: 14,
      borders: false,
      columns: 2,
      rows: 1,
      sheet: PrintSheetSize.a4Landscape,
    );
  }

  final PdfPrintMode mode;
  final int perSheet;
  final bool landscape;
  final int dpi;
  final int gap;
  final int margin;
  final bool borders;
  final int columns;
  final int rows;
  final PrintSheetSize sheet;

  static void _validateGeometry({
    required int dpi,
    required int gap,
    required int margin,
    required int columns,
    required int rows,
    required bool landscape,
  }) {
    if (dpi < PdfPrintLayout.minDpi || dpi > PdfPrintLayout.maxDpi) {
      throw ArgumentError.value(dpi, 'dpi', 'Допустимо 72…600 DPI');
    }
    if (gap < 0 || margin < 0) {
      throw ArgumentError('Отступы раскладки не могут быть отрицательными.');
    }
    final px = PdfPrintLayout.sheetPixels(landscape: landscape, dpi: dpi);
    final cellWidth = (px.width - margin * 2 - gap * (columns - 1)) / columns;
    final cellHeight = (px.height - margin * 2 - gap * (rows - 1)) / rows;
    if (cellWidth < 8 || cellHeight < 8) {
      throw ArgumentError('Слишком маленький лист или большие отступы.');
    }
  }
}

/// Сведения об одной странице PDF (для проверки результата и диагностики).
class PdfPrintPageInspection {
  const PdfPrintPageInspection({
    required this.width,
    required this.height,
    required this.text,
    required this.images,
    required this.drawings,
  });

  final double width;
  final double height;
  final String text;
  final int images;
  final int drawings;
}

/// Сведения о PDF, полученные через PyMuPDF (векторная печать/инспекция).
class PdfPrintInspection {
  const PdfPrintInspection({required this.pages, required this.pageList});

  final int pages;
  final List<PdfPrintPageInspection> pageList;
}

/// Векторная печатная раскладка PDF через `assets/python/pdf_nup.py` (PyMuPDF).
///
/// Страницы исходного PDF встраиваются в новые листы векторно
/// (`Page.show_pdf_page`), без растеризации; если сайдкар или PyMuPDF
/// недоступны, [render] бросает [PdfPrintVectorUnavailable], и вызывающий код
/// использует существующий растровый путь [PdfPrintLayout].
class PdfPrintVector {
  PdfPrintVector({PythonSidecar? sidecar})
    : _sidecar = sidecar ?? PythonSidecar();

  static const String scriptName = 'pdf_nup';
  static const String engineId = 'pymupdf';

  final PythonSidecar _sidecar;
  bool? _available;

  /// Доступен ли сайдкар векторной печати (кэшируется на экземпляр).
  Future<bool> isAvailable({Directory? workDir}) async {
    final cached = _available;
    if (cached != null) return cached;
    final value = await _probe(workDir);
    _available = value;
    return value;
  }

  Future<bool> _probe(Directory? workDir) async {
    final created = workDir == null
        ? await Directory.systemTemp.createTemp('omniforge_pdf_nup_probe_')
        : null;
    final dir = workDir ?? created!;
    try {
      final response = await _sidecar.runJson(
        scriptName,
        const <String, Object?>{'probe': true},
        timeout: const Duration(seconds: 30),
        workDir: dir,
      );
      return response['ok'] == true && response['available'] == true;
    } on PythonSidecarUnavailable {
      return false;
    } on Object catch (error) {
      AppLogger.debug('pdf', 'Проверка векторной печати недоступна: $error');
      return false;
    } finally {
      if (created != null) await _deleteDirQuietly(created);
    }
  }

  /// Собирает векторный PDF по [plan] из [source] в [target].
  ///
  /// Возвращает `true` при успехе. Бросает [PdfPrintVectorUnavailable], если
  /// сайдкар или PyMuPDF недоступны (тогда нужен растровый фолбэк), а также
  /// [EngineException] при ошибках входного PDF/записи результата и
  /// [CancelledException] при отмене.
  Future<bool> render({
    required File source,
    required File target,
    required PdfPrintPlan plan,
    String? password,
    CancellationToken? cancel,
    Directory? workDir,
  }) async {
    cancel?.throwIfCancelled();
    if (!await source.exists()) {
      throw EngineException('Исходный PDF не найден: ${source.path}');
    }
    if (!await isAvailable(workDir: workDir)) {
      throw const PdfPrintVectorUnavailable(
        'Векторная печать PDF недоступна: не найден интерпретатор сайдкара '
        'или модуль PyMuPDF.',
      );
    }
    final created = workDir == null
        ? await Directory.systemTemp.createTemp('omniforge_pdf_nup_')
        : null;
    final dir = workDir ?? created!;
    try {
      await target.parent.create(recursive: true);
      final payload = _buildPayload(
        source: source,
        target: target,
        plan: plan,
        password: password,
      );
      final response = await _sidecar.runJson(
        scriptName,
        payload,
        timeout: const Duration(seconds: 180),
        cancel: cancel,
        workDir: dir,
      );
      cancel?.throwIfCancelled();
      if (response['ok'] != true) {
        final rawError = response['error'];
        final message = rawError == null || '$rawError'.trim().isEmpty
            ? 'неизвестная ошибка'
            : '$rawError';
        if (response['unavailable'] == true) {
          throw PdfPrintVectorUnavailable(
            'Векторная печать PDF недоступна: $message',
          );
        }
        throw EngineException(
          'Не удалось собрать векторную печатную раскладку: $message',
        );
      }
      if (!await target.exists() || await target.length() == 0) {
        throw const EngineException(
          'Скрипт векторной печати не создал PDF-файл.',
        );
      }
      return true;
    } on PythonSidecarUnavailable catch (error) {
      throw PdfPrintVectorUnavailable(
        'Векторная печать PDF недоступна: ${error.message}',
      );
    } finally {
      if (created != null) await _deleteDirQuietly(created);
    }
  }

  /// Возвращает сведения о PDF (число страниц, размеры, текст, изображения и
  /// векторные отрисовки) через PyMuPDF — для проверок и диагностики.
  Future<PdfPrintInspection> inspect(
    File file, {
    CancellationToken? cancel,
    Directory? workDir,
  }) async {
    cancel?.throwIfCancelled();
    if (!await file.exists()) {
      throw EngineException('PDF-файл не найден: ${file.path}');
    }
    if (!await isAvailable(workDir: workDir)) {
      throw const PdfPrintVectorUnavailable(
        'Инспекция PDF недоступна: не найден интерпретатор сайдкара '
        'или модуль PyMuPDF.',
      );
    }
    final created = workDir == null
        ? await Directory.systemTemp.createTemp('omniforge_pdf_inspect_')
        : null;
    final dir = workDir ?? created!;
    try {
      final response = await _sidecar.runJson(
        scriptName,
        <String, Object?>{'inspect': file.absolute.path},
        timeout: const Duration(seconds: 60),
        cancel: cancel,
        workDir: dir,
      );
      if (response['ok'] != true) {
        final rawError = response['error'];
        throw EngineException(
          'Не удалось прочитать PDF: '
          '${rawError == null || '$rawError'.trim().isEmpty ? 'неизвестная ошибка' : rawError}',
        );
      }
      final data = response['inspect'];
      if (data is! Map) {
        throw const EngineException('Некорректный ответ инспекции PDF.');
      }
      final pageListRaw = data['page_list'];
      final pageList = <PdfPrintPageInspection>[];
      if (pageListRaw is List) {
        for (final item in pageListRaw) {
          if (item is! Map) continue;
          pageList.add(
            PdfPrintPageInspection(
              width: _asDouble(item['width']),
              height: _asDouble(item['height']),
              text: '${item['text'] ?? ''}',
              images: _asInt(item['images']),
              drawings: _asInt(item['drawings']),
            ),
          );
        }
      }
      return PdfPrintInspection(
        pages: _asInt(data['pages']),
        pageList: pageList,
      );
    } on PythonSidecarUnavailable catch (error) {
      throw PdfPrintVectorUnavailable(
        'Инспекция PDF недоступна: ${error.message}',
      );
    } finally {
      if (created != null) await _deleteDirQuietly(created);
    }
  }

  Map<String, Object?> _buildPayload({
    required File source,
    required File target,
    required PdfPrintPlan plan,
    required String? password,
  }) {
    final sheet = plan.sheet;
    final pxToPt = 72.0 / plan.dpi;
    final payload = <String, Object?>{
      'source': source.absolute.path,
      'target': target.absolute.path,
      if (password != null && password.isNotEmpty) 'password': password,
      'sheet': <String, double>{'width': sheet.width, 'height': sheet.height},
    };
    if (plan.mode == PdfPrintMode.nUp) {
      final marginPt = plan.margin * pxToPt;
      final gapPt = plan.gap * pxToPt;
      final cellWidthPt =
          (sheet.width - marginPt * 2 - gapPt * (plan.columns - 1)) /
          plan.columns;
      final cellHeightPt =
          (sheet.height - marginPt * 2 - gapPt * (plan.rows - 1)) / plan.rows;
      final cells = <List<double>>[];
      for (var row = 0; row < plan.rows; row++) {
        for (var column = 0; column < plan.columns; column++) {
          final left = marginPt + column * (cellWidthPt + gapPt);
          final top = marginPt + row * (cellHeightPt + gapPt);
          cells.add(<double>[
            left,
            top,
            left + cellWidthPt,
            top + cellHeightPt,
          ]);
        }
      }
      payload.addAll(<String, Object?>{
        'mode': 'nUp',
        'perSheet': plan.perSheet,
        'cells': cells,
        'borders': plan.borders,
        'borderColor': <double>[170 / 255, 170 / 255, 170 / 255],
        'borderWidth': pxToPt,
      });
    } else {
      const marginPx = 14;
      const foldExtraPx = 10;
      final marginPt = marginPx * pxToPt;
      final foldExtraPt = foldExtraPx * pxToPt;
      final halfWidthPt = (sheet.width - marginPt * 2 - foldExtraPt) / 2;
      final cellHeightPt = sheet.height - marginPt * 2;
      final rightLeft = marginPt + halfWidthPt + foldExtraPt;
      payload.addAll(<String, Object?>{
        'mode': 'booklet',
        'leftRect': <double>[
          marginPt,
          marginPt,
          marginPt + halfWidthPt,
          marginPt + cellHeightPt,
        ],
        'rightRect': <double>[
          rightLeft,
          marginPt,
          rightLeft + halfWidthPt,
          marginPt + cellHeightPt,
        ],
        'foldLine': <double>[
          sheet.width / 2,
          marginPt,
          sheet.width / 2,
          sheet.height - marginPt,
        ],
        'foldColor': <double>[190 / 255, 190 / 255, 190 / 255],
        'foldWidth': pxToPt,
      });
    }
    return payload;
  }

  static double _asDouble(Object? value) {
    if (value is num) return value.toDouble();
    return double.tryParse('${value ?? ''}') ?? 0;
  }

  static int _asInt(Object? value) {
    if (value is num) return value.toInt();
    return int.tryParse('${value ?? ''}') ?? 0;
  }

  static Future<void> _deleteDirQuietly(Directory dir) async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on Object catch (error) {
      AppLogger.debug(
        'pdf',
        'Не удалось удалить временный каталог ${dir.path}: $error',
      );
    }
  }
}
