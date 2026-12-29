import 'dart:async';
import 'dart:typed_data';

import '../../engines/pdf/pdf_engine.dart';
import '../books/book_document.dart';
import '../books/epub_reader.dart';
import '../books/fb2_reader.dart';
import '../books/mobi_reader.dart';
import '../data/structured_data.dart';
import '../data/text_encoding.dart';
import '../error/app_exception.dart';
import '../image/image_pdf.dart';
import '../mail/eml_parser.dart';
import '../mail/msg_parser.dart';
import '../pdf/image_diff.dart';
import '../pdf/pdf_extraction.dart';
import '../pdf/pdf_print_layout.dart';
import '../pdf/text_diff.dart';
import '../process/cancellation.dart';
import '../spreadsheet/xlsx_diff.dart';
import '../spreadsheet/xlsx_table.dart';
import 'cpu_executor.dart';
import 'isolate_wire.dart';

/// Обработчик фоновой задачи, выполняемой в изоляте воркера.
typedef IsolateTaskHandler = FutureOr<Object?> Function(Object? args);

/// Имена задач пула изолятов (единый реестр для main- и worker-изолята).
abstract final class IsolateTaskNames {
  /// Структурированные данные: JSON/YAML/XML/CSV/TSV/XLSX → байты.
  static const String structuredConvert = 'structured.convert';

  /// Сверка двух книг XLSX (байты → `XlsxDiffResult`).
  static const String xlsxDiff = 'xlsx.diff';

  /// Объединение книг XLSX (байты → `XlsxMergeResult`).
  static const String xlsxMerge = 'xlsx.merge';

  /// Изображение → одностраничный PDF (байты → `Uint8List`).
  static const String imagePdf = 'image.pdf';

  /// Визуальное сравнение двух PNG (байты → `ImageDiffBytesResult`).
  static const String imageDiff = 'image.diff';

  /// Разбор письма EML/MSG (байты → `EmailMessage`).
  static const String emailParse = 'email.parse';

  /// Чтение книги EPUB/FB2 и экспорт в md/txt/html (байты → `String`).
  static const String booksConvert = 'books.convert';

  /// Текстовый Diff (Майерс) двух строк → `TextDiffResult`.
  static const String textDiff = 'text.diff';

  /// Эвристическое извлечение таблиц из структурированного текста PDF.
  static const String pdfTables = 'pdf.tables';

  /// Раскладка N-up (PNG страниц → PNG листов).
  static const String printLayoutNUp = 'printLayout.nup';

  /// Сборка буклета (PNG страниц → PNG сторон).
  static const String printLayoutBooklet = 'printLayout.booklet';
}

/// Статический реестр задач (доступен и в главном, и в воркер-изоляте).
///
/// Чтобы добавить новую фоновую задачу: опишите имя в [IsolateTaskNames],
/// добавьте top-level обработчик в этот файл, зарегистрируйте его здесь и
/// добавьте типизированный метод в [OffloadTasks] (упаковка байтов через
/// `packIsolateBytes`/`unpackIsolateBytes`). Обработчик должен быть чистым
/// Dart без Flutter-плагинов, Drift и `rootBundle`; при необходимости байты
/// шрифтов/ICC читаются в главном изоляте и передаются в аргументах.
final Map<String, IsolateTaskHandler> defaultIsolateTasks =
    Map<String, IsolateTaskHandler>.unmodifiable(<String, IsolateTaskHandler>{
      IsolateTaskNames.structuredConvert: _structuredConvertTask,
      IsolateTaskNames.xlsxDiff: _xlsxDiffTask,
      IsolateTaskNames.xlsxMerge: _xlsxMergeTask,
      IsolateTaskNames.imagePdf: _imagePdfTask,
      IsolateTaskNames.imageDiff: _imageDiffTask,
      IsolateTaskNames.emailParse: _emailParseTask,
      IsolateTaskNames.booksConvert: _booksConvertTask,
      IsolateTaskNames.textDiff: _textDiffTask,
      IsolateTaskNames.pdfTables: _pdfTablesTask,
      IsolateTaskNames.printLayoutNUp: _printLayoutNUpTask,
      IsolateTaskNames.printLayoutBooklet: _printLayoutBookletTask,
    });

/// Выполняет зарегистрированную задачу в текущем изоляте.
///
/// [overrides] позволяют подменить/добавить задачи (например, в тестах);
/// они имеют приоритет над [defaultIsolateTasks].
Future<Object?> executeIsolateTask(
  String task,
  Object? args, {
  Map<String, IsolateTaskHandler>? overrides,
}) async {
  final handler = overrides?[task] ?? defaultIsolateTasks[task];
  if (handler == null) {
    throw EngineException('Неизвестная задача пула вычислений: «$task».');
  }
  return await handler(args);
}

/* ------------------------------------------------------------ tasks */

FutureOr<Object?> _structuredConvertTask(Object? args) {
  final map = _argsMap(args, IsolateTaskNames.structuredConvert);
  final bytes = _requireBytes(map, 'bytes');
  final from = StructuredFormat.parse(_requireString(map, 'from'));
  final to = StructuredFormat.parse(_requireString(map, 'to'));
  final lineEndingRaw = _optionalString(map, 'lineEnding');
  final result = StructuredDataConverter.convert(
    bytes: bytes,
    from: from,
    to: to,
    sheetName: _optionalString(map, 'sheetName'),
    inferTypes: _optionalBool(map, 'inferTypes'),
    pretty: _optionalBool(map, 'pretty', fallback: true),
    delimiter: _optionalString(map, 'delimiter'),
    inputDelimiter: _optionalString(map, 'inputDelimiter'),
    outputDelimiter: _optionalString(map, 'outputDelimiter'),
    bom: _optionalBool(map, 'bom', fallback: true),
    lineEnding: lineEndingRaw == null
        ? LineEnding.crlf
        : _parseLineEnding(lineEndingRaw),
    allSheets: _optionalBool(map, 'allSheets'),
    firstRowAsHeader: _optionalBool(map, 'firstRowAsHeader', fallback: true),
  );
  return packIsolateBytes(result);
}

FutureOr<Object?> _xlsxDiffTask(Object? args) {
  final map = _argsMap(args, IsolateTaskNames.xlsxDiff);
  final left = XlsxWorkbook.readBytes(_requireBytes(map, 'left'));
  final right = XlsxWorkbook.readBytes(_requireBytes(map, 'right'));
  return XlsxDiff.compareWorkbooks(left, right);
}

FutureOr<Object?> _xlsxMergeTask(Object? args) {
  final map = _argsMap(args, IsolateTaskNames.xlsxMerge);
  final rawInputs = map['inputs'];
  if (rawInputs is! List) {
    throw ArgumentError('Поле «inputs» должно быть списком байтов XLSX.');
  }
  final workbooks = <XlsxWorkbook>[];
  final rawBase = map['base'];
  if (rawBase != null) {
    workbooks.add(
      XlsxWorkbook.readBytes(unpackIsolateBytes(rawBase, name: 'base')),
    );
  }
  for (var i = 0; i < rawInputs.length; i++) {
    workbooks.add(
      XlsxWorkbook.readBytes(
        unpackIsolateBytes(rawInputs[i], name: 'inputs[$i]'),
      ),
    );
  }
  final strategyRaw = _optionalString(map, 'strategy');
  final strategy = strategyRaw == null
      ? XlsxMergeStrategy.appendRows
      : _parseMergeStrategy(strategyRaw);
  return XlsxMerger.mergeWorkbooks(workbooks, strategy: strategy);
}

Future<Object?> _imagePdfTask(Object? args) async {
  final map = _argsMap(args, IsolateTaskNames.imagePdf);
  final bytes = _requireBytes(map, 'bytes');
  final title = _optionalString(map, 'title');
  final pdf = await ImagePdfWriter.imageBytesToPdf(bytes, title: title);
  return packIsolateBytes(pdf);
}

FutureOr<Object?> _imageDiffTask(Object? args) {
  final map = _argsMap(args, IsolateTaskNames.imageDiff);
  final result = ImageDiff.comparePngBytes(
    _requireBytes(map, 'before'),
    _requireBytes(map, 'after'),
    inkThreshold: _optionalInt(map, 'inkThreshold', fallback: 235),
    tolerance: _optionalInt(map, 'tolerance', fallback: 28),
  );
  return <String, Object?>{
    'png': packIsolateBytes(result.pngBytes),
    'totalPixels': result.totalPixels,
    'removedPixels': result.removedPixels,
    'addedPixels': result.addedPixels,
  };
}

FutureOr<Object?> _emailParseTask(Object? args) {
  final map = _argsMap(args, IsolateTaskNames.emailParse);
  final bytes = _requireBytes(map, 'bytes');
  final format = _requireString(map, 'format').trim().toLowerCase();
  return switch (format) {
    'eml' => parseEmlBytes(bytes),
    'msg' => parseMsgBytes(bytes),
    _ => throw ArgumentError('Неизвестный формат письма: «$format».'),
  };
}

FutureOr<Object?> _booksConvertTask(Object? args) {
  final map = _argsMap(args, IsolateTaskNames.booksConvert);
  final bytes = _requireBytes(map, 'bytes');
  final format = _requireString(map, 'format').trim().toLowerCase();
  final sourceName = _optionalString(map, 'sourceName');
  final target = _requireString(map, 'target').trim().toLowerCase();
  final BookDocument book = switch (format) {
    'epub' => EpubReader.readBytes(bytes, sourceName: sourceName),
    'fb2' => Fb2Reader.readBytes(bytes, sourceName: sourceName),
    'mobi' ||
    'azw3' ||
    'azw' ||
    'prc' => MobiReader.readBytes(bytes, sourceName: sourceName),
    _ => throw ArgumentError('Формат книги не поддерживается: «$format».'),
  };
  return switch (target) {
    'md' => book.toMarkdown(),
    'txt' => book.toPlainText(),
    'html' => book.toHtml(),
    _ => throw ArgumentError(
      'Целевой формат книги не поддерживается: «$target» (md, txt, html).',
    ),
  };
}

FutureOr<Object?> _textDiffTask(Object? args) {
  final map = _argsMap(args, IsolateTaskNames.textDiff);
  final before = _requireString(map, 'before');
  final after = _requireString(map, 'after');
  final modeRaw = _optionalString(map, 'mode') ?? 'words';
  final TextDiffMode mode;
  switch (modeRaw) {
    case 'words':
      mode = TextDiffMode.words;
    case 'chars':
      mode = TextDiffMode.chars;
    default:
      throw ArgumentError('Неизвестный режим текстового Diff: «$modeRaw».');
  }
  return TextDiff.compare(before, after, mode: mode);
}

FutureOr<Object?> _pdfTablesTask(Object? args) {
  final map = _argsMap(args, IsolateTaskNames.pdfTables);
  final structured = map['structured'];
  if (structured is! PdfStructuredText) {
    throw ArgumentError(
      'Поле «structured» должно содержать структурированный текст PDF.',
    );
  }
  return PdfTableExtractor.extract(
    structured,
    yTolerance: _optionalDouble(map, 'yTolerance', fallback: 3.0),
    columnGap: _optionalDouble(map, 'columnGap', fallback: 12.0),
  );
}

FutureOr<Object?> _printLayoutNUpTask(Object? args) {
  final map = _argsMap(args, IsolateTaskNames.printLayoutNUp);
  final rawPages = map['pages'];
  if (rawPages is! List) {
    throw ArgumentError('Поле «pages» должно быть списком PNG-страниц.');
  }
  final pagePngs = <Uint8List>[
    for (var i = 0; i < rawPages.length; i++)
      unpackIsolateBytes(rawPages[i], name: 'pages[$i]'),
  ];
  final sheets = PdfPrintLayout.composeNUp(
    pagePngs: pagePngs,
    perSheet: _optionalInt(map, 'perSheet', fallback: 4),
    landscape: _optionalBool(map, 'landscape'),
    dpi: _optionalInt(map, 'dpi', fallback: 96),
    gap: _optionalInt(map, 'gap', fallback: 8),
    margin: _optionalInt(map, 'margin', fallback: 14),
    borders: _optionalBool(map, 'borders', fallback: true),
  );
  return <Object?>[for (final sheet in sheets) packIsolateBytes(sheet)];
}

FutureOr<Object?> _printLayoutBookletTask(Object? args) {
  final map = _argsMap(args, IsolateTaskNames.printLayoutBooklet);
  final rawPages = map['pages'];
  if (rawPages is! List) {
    throw ArgumentError('Поле «pages» должно быть списком PNG-страниц.');
  }
  final pages = <Uint8List?>[
    for (var i = 0; i < rawPages.length; i++)
      rawPages[i] == null
          ? null
          : unpackIsolateBytes(rawPages[i], name: 'pages[$i]'),
  ];
  final pageCount = map['pageCount'] is num
      ? (map['pageCount']! as num).toInt()
      : rawPages.length;
  final sides = PdfPrintLayout.composeBooklet(
    pageCount: pageCount,
    pageByOrder: (index) =>
        index >= 0 && index < pages.length ? pages[index] : null,
    dpi: _optionalInt(map, 'dpi', fallback: 96),
  );
  return <Object?>[for (final side in sides) packIsolateBytes(side)];
}

/* ----------------------------------------------------- typed helpers */

/// Типизированные вызовы фоновых задач через [CpuExecutor].
///
/// Здесь же выполняется упаковка/распаковка байтов (TransferableTypedData
/// для крупных буферов) и преобразование результатов в доменные модели.
abstract final class OffloadTasks {
  static Future<Uint8List> structuredConvert(
    CpuExecutor executor, {
    required List<int> bytes,
    required StructuredFormat from,
    required StructuredFormat to,
    String? sheetName,
    bool inferTypes = false,
    bool pretty = true,
    String? delimiter,
    String? inputDelimiter,
    String? outputDelimiter,
    bool bom = true,
    LineEnding lineEnding = LineEnding.crlf,
    bool allSheets = false,
    bool firstRowAsHeader = true,
    CancellationToken? cancel,
  }) async {
    final result = await executor.run<Object?>(
      IsolateTaskNames.structuredConvert,
      <String, Object?>{
        'bytes': packIsolateBytes(_toBytes(bytes)),
        'from': from.name,
        'to': to.name,
        'sheetName': sheetName,
        'inferTypes': inferTypes,
        'pretty': pretty,
        'delimiter': delimiter,
        'inputDelimiter': inputDelimiter,
        'outputDelimiter': outputDelimiter,
        'bom': bom,
        'lineEnding': lineEnding.name,
        'allSheets': allSheets,
        'firstRowAsHeader': firstRowAsHeader,
      },
      cancel: cancel,
    );
    return unpackIsolateBytes(result, name: 'результат');
  }

  static Future<XlsxDiffResult> xlsxDiff(
    CpuExecutor executor, {
    required List<int> left,
    required List<int> right,
    CancellationToken? cancel,
  }) {
    return executor.run<XlsxDiffResult>(
      IsolateTaskNames.xlsxDiff,
      <String, Object?>{
        'left': packIsolateBytes(_toBytes(left)),
        'right': packIsolateBytes(_toBytes(right)),
      },
      cancel: cancel,
    );
  }

  static Future<XlsxMergeResult> xlsxMerge(
    CpuExecutor executor, {
    required List<List<int>> inputs,
    List<int>? base,
    XlsxMergeStrategy strategy = XlsxMergeStrategy.appendRows,
    CancellationToken? cancel,
  }) {
    return executor.run<XlsxMergeResult>(
      IsolateTaskNames.xlsxMerge,
      <String, Object?>{
        'inputs': <Object?>[
          for (final input in inputs) packIsolateBytes(_toBytes(input)),
        ],
        'base': base == null ? null : packIsolateBytes(_toBytes(base)),
        'strategy': strategy.name,
      },
      cancel: cancel,
    );
  }

  static Future<Uint8List> imagePdf(
    CpuExecutor executor, {
    required List<int> imageBytes,
    String? title,
    CancellationToken? cancel,
  }) async {
    final result = await executor.run<Object?>(
      IsolateTaskNames.imagePdf,
      <String, Object?>{
        'bytes': packIsolateBytes(_toBytes(imageBytes)),
        'title': title,
      },
      cancel: cancel,
    );
    return unpackIsolateBytes(result, name: 'PDF');
  }

  static Future<ImageDiffBytesResult> imageDiff(
    CpuExecutor executor, {
    required List<int> beforePng,
    required List<int> afterPng,
    int inkThreshold = 235,
    int tolerance = 28,
    CancellationToken? cancel,
  }) async {
    final raw = await executor.run<Object?>(
      IsolateTaskNames.imageDiff,
      <String, Object?>{
        'before': packIsolateBytes(_toBytes(beforePng)),
        'after': packIsolateBytes(_toBytes(afterPng)),
        'inkThreshold': inkThreshold,
        'tolerance': tolerance,
      },
      cancel: cancel,
    );
    final map = _resultMap(raw, IsolateTaskNames.imageDiff);
    return ImageDiffBytesResult(
      pngBytes: unpackIsolateBytes(map['png'], name: 'png'),
      totalPixels: _resultInt(map, 'totalPixels', IsolateTaskNames.imageDiff),
      removedPixels: _resultInt(
        map,
        'removedPixels',
        IsolateTaskNames.imageDiff,
      ),
      addedPixels: _resultInt(map, 'addedPixels', IsolateTaskNames.imageDiff),
    );
  }

  static Future<EmailMessage> emailParse(
    CpuExecutor executor, {
    required List<int> bytes,
    required String format,
    CancellationToken? cancel,
  }) {
    return executor.run<EmailMessage>(
      IsolateTaskNames.emailParse,
      <String, Object?>{
        'bytes': packIsolateBytes(_toBytes(bytes)),
        'format': format,
      },
      cancel: cancel,
    );
  }

  static Future<String> booksConvert(
    CpuExecutor executor, {
    required List<int> bytes,
    required String format,
    String? sourceName,
    required String target,
    CancellationToken? cancel,
  }) {
    return executor.run<String>(
      IsolateTaskNames.booksConvert,
      <String, Object?>{
        'bytes': packIsolateBytes(_toBytes(bytes)),
        'format': format,
        'sourceName': sourceName,
        'target': target,
      },
      cancel: cancel,
    );
  }

  static Future<TextDiffResult> textDiff(
    CpuExecutor executor, {
    required String before,
    required String after,
    TextDiffMode mode = TextDiffMode.words,
    CancellationToken? cancel,
  }) {
    return executor.run<TextDiffResult>(
      IsolateTaskNames.textDiff,
      <String, Object?>{'before': before, 'after': after, 'mode': mode.name},
      cancel: cancel,
    );
  }

  static Future<PdfTableExtractionResult> pdfTables(
    CpuExecutor executor, {
    required PdfStructuredText structured,
    double yTolerance = 3.0,
    double columnGap = 12.0,
    CancellationToken? cancel,
  }) {
    return executor.run<PdfTableExtractionResult>(
      IsolateTaskNames.pdfTables,
      <String, Object?>{
        'structured': structured,
        'yTolerance': yTolerance,
        'columnGap': columnGap,
      },
      cancel: cancel,
    );
  }

  static Future<List<Uint8List>> printLayoutNUp(
    CpuExecutor executor, {
    required List<Uint8List> pagePngs,
    int perSheet = 4,
    bool landscape = false,
    int dpi = 96,
    int gap = 8,
    int margin = 14,
    bool borders = true,
    CancellationToken? cancel,
  }) async {
    final raw = await executor.run<Object?>(
      IsolateTaskNames.printLayoutNUp,
      <String, Object?>{
        'pages': <Object?>[for (final page in pagePngs) packIsolateBytes(page)],
        'perSheet': perSheet,
        'landscape': landscape,
        'dpi': dpi,
        'gap': gap,
        'margin': margin,
        'borders': borders,
      },
      cancel: cancel,
    );
    return _resultBytesList(raw, IsolateTaskNames.printLayoutNUp);
  }

  static Future<List<Uint8List>> printLayoutBooklet(
    CpuExecutor executor, {
    required List<Uint8List?> pagePngs,
    int dpi = 96,
    CancellationToken? cancel,
  }) async {
    final raw = await executor.run<Object?>(
      IsolateTaskNames.printLayoutBooklet,
      <String, Object?>{
        'pages': <Object?>[
          for (final page in pagePngs)
            page == null ? null : packIsolateBytes(page),
        ],
        'pageCount': pagePngs.length,
        'dpi': dpi,
      },
      cancel: cancel,
    );
    return _resultBytesList(raw, IsolateTaskNames.printLayoutBooklet);
  }
}

/* --------------------------------------------------------- arg utils */

Uint8List _toBytes(List<int> bytes) =>
    bytes is Uint8List ? bytes : Uint8List.fromList(bytes);

Map<Object?, Object?> _argsMap(Object? args, String task) {
  if (args is Map) return args;
  throw ArgumentError('Задача «$task» ожидает Map аргументов.');
}

Map<Object?, Object?> _resultMap(Object? raw, String task) {
  if (raw is Map) return raw;
  throw EngineException('Задача «$task» вернула неожиданный результат.');
}

int _resultInt(Map<Object?, Object?> map, String key, String task) {
  final value = map[key];
  if (value is num) return value.toInt();
  throw EngineException('Задача «$task» не вернула числовое поле «$key».');
}

List<Uint8List> _resultBytesList(Object? raw, String task) {
  if (raw is! List) {
    throw EngineException('Задача «$task» вернула неожиданный результат.');
  }
  return <Uint8List>[
    for (var i = 0; i < raw.length; i++)
      unpackIsolateBytes(raw[i], name: '$task[$i]'),
  ];
}

Uint8List _requireBytes(Map<Object?, Object?> map, String key) {
  if (!map.containsKey(key) || map[key] == null) {
    throw ArgumentError('Не передано обязательное поле «$key».');
  }
  return unpackIsolateBytes(map[key], name: key);
}

String _requireString(Map<Object?, Object?> map, String key) {
  final value = map[key];
  if (value is String) return value;
  throw ArgumentError('Поле «$key» должно быть строкой.');
}

String? _optionalString(Map<Object?, Object?> map, String key) {
  final value = map[key];
  if (value == null) return null;
  if (value is String) return value;
  throw ArgumentError('Поле «$key» должно быть строкой.');
}

bool _optionalBool(
  Map<Object?, Object?> map,
  String key, {
  bool fallback = false,
}) {
  final value = map[key];
  if (value == null) return fallback;
  if (value is bool) return value;
  throw ArgumentError('Поле «$key» должно быть логическим значением.');
}

int _optionalInt(Map<Object?, Object?> map, String key, {int fallback = 0}) {
  final value = map[key];
  if (value == null) return fallback;
  if (value is int) return value;
  if (value is num) return value.toInt();
  throw ArgumentError('Поле «$key» должно быть целым числом.');
}

double _optionalDouble(
  Map<Object?, Object?> map,
  String key, {
  double fallback = 0,
}) {
  final value = map[key];
  if (value == null) return fallback;
  if (value is num) return value.toDouble();
  throw ArgumentError('Поле «$key» должно быть числом.');
}

LineEnding _parseLineEnding(String name) => switch (name) {
  'lf' => LineEnding.lf,
  'crlf' => LineEnding.crlf,
  _ => throw ArgumentError('Неизвестное окончание строк: «$name».'),
};

XlsxMergeStrategy _parseMergeStrategy(String name) => switch (name) {
  'appendRows' => XlsxMergeStrategy.appendRows,
  'separateSheets' => XlsxMergeStrategy.separateSheets,
  'replace' => XlsxMergeStrategy.replace,
  _ => throw ArgumentError('Неизвестная стратегия объединения XLSX: «$name».'),
};
