import 'dart:io';

import '../../core/process/cancellation.dart';
import '../base_engine.dart';

/// Сводная информация о PDF-документе.
class PdfInfo {
  const PdfInfo({
    required this.pageCount,
    required this.encrypted,
    required this.metadata,
    required this.fileSize,
    this.version,
  });

  final int pageCount;
  final bool encrypted;
  final Map<String, String> metadata;
  final int fileSize;
  final String? version;
}

/// Метаданные PDF-документа (Info-словарь, поля XMP и маркер PDF/A).
class PdfMetadata {
  const PdfMetadata({
    this.title,
    this.author,
    this.subject,
    this.keywords,
    this.creator,
    this.producer,
    this.creationDate,
    this.modDate,
    this.hasXmp = false,
    this.pdfaPart,
    this.pdfaConformance,
  });

  /// Создаёт модель из карты полей (`title`, `author`, `subject`, `keywords`,
  /// `creator`, `producer`, `creationDate`, `modDate`); пустые строки
  /// отбрасываются, значения обрезаются по краям. [pdfaPart] и
  /// [pdfaConformance] заполняются из XMP (`pdfaid:part`/`pdfaid:conformance`).
  factory PdfMetadata.fromMap(
    Map<String, String> raw, {
    bool hasXmp = false,
    int? pdfaPart,
    String? pdfaConformance,
  }) {
    String? read(String key) {
      final value = raw[key]?.trim();
      return value == null || value.isEmpty ? null : value;
    }

    final partRaw = raw['pdfaPart']?.trim();
    final confRaw = raw['pdfaConformance']?.trim();
    return PdfMetadata(
      title: read('title'),
      author: read('author'),
      subject: read('subject'),
      keywords: read('keywords'),
      creator: read('creator'),
      producer: read('producer'),
      creationDate: read('creationDate'),
      modDate: read('modDate'),
      hasXmp: hasXmp,
      pdfaPart: pdfaPart ?? int.tryParse(partRaw ?? ''),
      pdfaConformance:
          pdfaConformance ?? (confRaw?.isEmpty ?? true ? null : confRaw),
    );
  }

  final String? title;
  final String? author;
  final String? subject;

  /// Ключевые слова строкой (как в Info/Keywords и XMP pdf:Keywords).
  final String? keywords;
  final String? creator;
  final String? producer;
  final String? creationDate;
  final String? modDate;

  /// В документе присутствует поток XMP (`/Metadata` каталога).
  final bool hasXmp;

  /// Маркер `pdfaid:part` из XMP (1, 2 или 3), если присутствует.
  final int? pdfaPart;

  /// Маркер `pdfaid:conformance` из XMP (`a`, `b`, `u`), если присутствует.
  final String? pdfaConformance;

  /// В XMP присутствуют оба маркера PDF/A.
  bool get hasPdfaMarker => pdfaPart != null && pdfaConformance != null;

  /// Ключевые слова, разобранные по разделителям `,`, `;` и переводам строк.
  List<String> get keywordList {
    final raw = keywords;
    if (raw == null) return const <String>[];
    return raw
        .split(RegExp(r'[,;\r\n]+'))
        .map((item) => item.trim())
        .where((item) => item.isNotEmpty)
        .toList(growable: false);
  }

  Map<String, String> toMap() => <String, String>{
    'title': ?title,
    'author': ?author,
    'subject': ?subject,
    'keywords': ?keywords,
    'creator': ?creator,
    'producer': ?producer,
    'creationDate': ?creationDate,
    'modDate': ?modDate,
  };

  bool get isEmpty => toMap().isEmpty;
}

/// Изменения метаданных PDF.
///
/// Для каждого поля `null` означает «не менять», пустая строка — «очистить»,
/// непустая строка — «установить значение». При [stripAll] Info и XMP
/// очищаются полностью, после чего применяются непустые значения полей.
class PdfMetadataUpdate {
  const PdfMetadataUpdate({
    this.title,
    this.author,
    this.subject,
    this.keywords,
    this.creator,
    this.producer,
    this.creationDate,
    this.modDate,
    this.stripAll = false,
    this.removeAttachments = false,
  });

  static const List<String> fieldNames = <String>[
    'title',
    'author',
    'subject',
    'keywords',
    'creator',
    'producer',
    'creationDate',
    'modDate',
  ];

  final String? title;
  final String? author;
  final String? subject;
  final String? keywords;
  final String? creator;
  final String? producer;
  final String? creationDate;
  final String? modDate;
  final bool stripAll;
  final bool removeAttachments;

  /// Только заданные поля (значение может быть пустой строкой для очистки).
  Map<String, String> get changedFields => <String, String>{
    'title': ?title,
    'author': ?author,
    'subject': ?subject,
    'keywords': ?keywords,
    'creator': ?creator,
    'producer': ?producer,
    'creationDate': ?creationDate,
    'modDate': ?modDate,
  };

  bool get hasFieldChanges =>
      title != null ||
      author != null ||
      subject != null ||
      keywords != null ||
      creator != null ||
      producer != null ||
      creationDate != null ||
      modDate != null;

  bool get touchesMetadata => stripAll || hasFieldChanges;

  bool get hasAnyAction => touchesMetadata || removeAttachments;
}

/// Геометрия страницы PDF (точки, 1/72 дюйма).
class PdfPageGeometry {
  const PdfPageGeometry({
    required this.width,
    required this.height,
    this.rotation = 0,
    this.mediaBox,
    this.cropBox,
  });

  /// Размер отображаемой страницы с учётом поворота [rotation] (кратно 90°).
  final double width;
  final double height;
  final int rotation;

  /// Исходные боксы [x0, y0, x1, y1] в точках PDF (если доступны движку).
  final List<double>? mediaBox;
  final List<double>? cropBox;
}

/// Строка текстового слоя с координатами (от левого верхнего угла страницы, pt).
class PdfTextLine {
  const PdfTextLine({
    required this.pageIndex,
    required this.text,
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    this.fontSize,
  });

  final int pageIndex;
  final String text;
  final double x;
  final double y;
  final double width;
  final double height;
  final double? fontSize;
}

/// Страница структурированного текста.
class PdfTextPage {
  const PdfTextPage({
    required this.pageIndex,
    required this.width,
    required this.height,
    required this.lines,
  });

  final int pageIndex;
  final double width;
  final double height;
  final List<PdfTextLine> lines;
}

/// Структурированный текст всего документа (для Diff, PII, форм, QR).
class PdfStructuredText {
  const PdfStructuredText({required this.pages});

  final List<PdfTextPage> pages;

  String get fullText => pages
      .map((page) => page.lines.map((line) => line.text).join('\n'))
      .join('\n\f\n');
}

/// Отступы обрезки/поля в точках PDF.
class PdfMargins {
  const PdfMargins({
    this.left = 0,
    this.top = 0,
    this.right = 0,
    this.bottom = 0,
  });

  final double left;
  final double top;
  final double right;
  final double bottom;

  bool get isZero => left == 0 && top == 0 && right == 0 && bottom == 0;
}

/// Подложка новой пустой страницы.
enum PdfBackgroundStyle { white, grid, ruled }

/// Целевой формат нормализации страницы.
class PdfTargetSize {
  const PdfTargetSize(this.width, this.height);

  static const PdfTargetSize a4Portrait = PdfTargetSize(595.28, 841.89);
  static const PdfTargetSize a4Landscape = PdfTargetSize(841.89, 595.28);

  final double width;
  final double height;
}

/// Операция визуального редактора страниц (в порядке итогового документа).
class PdfPagePlanItem {
  const PdfPagePlanItem._({
    this.sourcePage,
    this.rotation = 0,
    this.crop,
    this.autoTrim = false,
    this.normalize,
    this.blankSize = const PdfTargetSize(595.28, 841.89),
    this.background = PdfBackgroundStyle.white,
  });

  const PdfPagePlanItem.source(
    int sourcePage, {
    int rotation = 0,
    PdfMargins? crop,
    bool autoTrim = false,
    PdfTargetSize? normalize,
  }) : this._(
         sourcePage: sourcePage,
         rotation: rotation,
         crop: crop,
         autoTrim: autoTrim,
         normalize: normalize,
       );

  const PdfPagePlanItem.blank({
    PdfTargetSize size = const PdfTargetSize(595.28, 841.89),
    PdfBackgroundStyle background = PdfBackgroundStyle.white,
    int rotation = 0,
  }) : this._(blankSize: size, background: background, rotation: rotation);

  final int? sourcePage;
  final int rotation;
  final PdfMargins? crop;
  final bool autoTrim;
  final PdfTargetSize? normalize;
  final PdfTargetSize blankSize;
  final PdfBackgroundStyle background;

  bool get isBlank => sourcePage == null;
}

/// Пресеты сжатия PDF.
enum PdfCompressionPreset { screen, office, print }

/// Параметры сжатия PDF (пресет или точный целевой размер).
class PdfCompressOptions {
  const PdfCompressOptions({
    this.preset = PdfCompressionPreset.office,
    this.targetBytes,
    this.jpegQuality,
    this.dpi,
    this.bitonalOptimize = false,
    this.linearize = true,
  });

  final PdfCompressionPreset preset;

  /// Точный целевой вес файла в байтах: итеративный подбор качества/DPI.
  final int? targetBytes;
  final int? jpegQuality;
  final int? dpi;

  /// Перевод битональных/серых сканов в 1-бит (JBIG2/CCITT).
  final bool bitonalOptimize;
  final bool linearize;
}

/// Результат сжатия PDF.
class PdfCompressOutcome {
  const PdfCompressOutcome({
    required this.file,
    required this.originalBytes,
    required this.outputBytes,
    required this.attempts,
    required this.quality,
    required this.dpi,
    required this.withinTarget,
  });

  final File file;
  final int originalBytes;
  final int outputBytes;
  final int attempts;
  final int quality;
  final int dpi;
  final bool withinTarget;

  double get savedPercent => originalBytes > 0
      ? (originalBytes - outputBytes) / originalBytes * 100
      : 0;
}

/// Права доступа зашифрованного PDF.
class PdfPermissions {
  const PdfPermissions({
    this.print = true,
    this.printHighQuality = true,
    this.copy = true,
    this.modify = true,
    this.annotate = true,
    this.forms = true,
    this.assemble = true,
    this.accessibility = true,
  });

  /// Полный запрет печати/копирования/изменения (только просмотр).
  const PdfPermissions.viewOnly()
    : print = false,
      printHighQuality = false,
      copy = false,
      modify = false,
      annotate = false,
      forms = false,
      assemble = false,
      accessibility = true;

  final bool print;
  final bool printHighQuality;
  final bool copy;
  final bool modify;
  final bool annotate;
  final bool forms;
  final bool assemble;
  final bool accessibility;
}

/// Параметры шифрования PDF (AES-256).
class PdfEncryptOptions {
  const PdfEncryptOptions({
    this.userPassword,
    this.ownerPassword,
    this.permissions = const PdfPermissions(),
  });

  final String? userPassword;
  final String? ownerPassword;
  final PdfPermissions permissions;
}

/// Нормализованная область необратимой редакции страницы (0..1 от левого
/// верхнего угла отображаемой страницы).
class PdfRedactionRegion {
  const PdfRedactionRegion({
    required this.pageIndex,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
    this.label,
    this.fillArgb = 0xFF000000,
  });

  final int pageIndex;
  final double left;
  final double top;
  final double right;
  final double bottom;
  final String? label;
  final int fillArgb;

  PdfRedactionRegion normalized() {
    double clamp01(double v) => v.isFinite ? v.clamp(0.0, 1.0).toDouble() : 0;
    final l = clamp01(left < right ? left : right);
    final r = clamp01(left < right ? right : left);
    final t = clamp01(top < bottom ? top : bottom);
    final b = clamp01(top < bottom ? bottom : top);
    return PdfRedactionRegion(
      pageIndex: pageIndex,
      left: l,
      top: t,
      right: r,
      bottom: b,
      label: label,
      fillArgb: fillArgb,
    );
  }
}

/// Поле формы AcroForm.
class PdfFormField {
  const PdfFormField({
    required this.name,
    required this.type,
    this.value,
    this.pageIndex,
    this.rect,
    this.options = const <String>[],
    this.readOnly = false,
  });

  /// Полное имя поля (`full_name` / `address.city`).
  final String name;

  /// `text`, `checkbox`, `radio`, `choice`, `button`, `signature`.
  final String type;
  final String? value;
  final int? pageIndex;

  /// Прямоугольник поля [x0, y0, x1, y1] в точках от левого верхнего угла.
  final List<double>? rect;
  final List<String> options;
  final bool readOnly;
}

/// Результат заполнения AcroForm: файл и отчёт по запрошенным полям.
class PdfFormFillResult {
  const PdfFormFillResult({
    required this.file,
    this.filledFields = const <String>[],
    this.unfilledFields = const <String>[],
    this.radioFields = const <String>[],
  });

  final File file;

  /// Имена полей, значения которых реально применены движком.
  final List<String> filledFields;

  /// Запрошенные поля, которые не удалось заполнить (read-only, отсутствуют
  /// в форме, неподходящее значение radio/choice и т.п.).
  final List<String> unfilledFields;

  /// Radio-поля из [unfilledFields] (недопустимое значение или не найдено
  /// подходящего on-state).
  final List<String> radioFields;
}

/// Пункт оглавления (закладок) PDF.
class PdfOutlineItem {
  const PdfOutlineItem({
    required this.title,
    this.pageIndex,
    this.children = const <PdfOutlineItem>[],
  });

  final String title;

  /// 0-based индекс страницы назначения (null — внешняя/неразрешённая ссылка).
  final int? pageIndex;
  final List<PdfOutlineItem> children;

  Map<String, Object?> toJson() => <String, Object?>{
    'title': title,
    'pageIndex': pageIndex,
    'children': children.map((child) => child.toJson()).toList(),
  };
}

/// Контракт PDF-движка (Windows — mutool/qpdf, Android — PDFBox/PdfRenderer).
abstract class PdfEngine implements ProcessingEngineAdapter {
  bool get isInstalled;

  /// Оглавление/закладки документа.
  Future<List<PdfOutlineItem>> outlines(
    File file, {
    String? password,
    CancellationToken? cancel,
  });

  Future<PdfInfo> info(
    File file, {
    String? password,
    CancellationToken? cancel,
  });

  Future<List<PdfPageGeometry>> pageGeometries(
    File file, {
    String? password,
    CancellationToken? cancel,
  });

  Future<File> renderPage(
    File source,
    int pageIndex,
    File targetPng, {
    int dpi = 96,
    String? password,
    CancellationToken? cancel,
  });

  Future<String> extractText(
    File source, {
    String? password,
    int? pageIndex,
    CancellationToken? cancel,
  });

  Future<PdfStructuredText> extractStructured(
    File source, {
    String? password,
    CancellationToken? cancel,
  });

  Future<File> merge(
    List<File> inputs,
    File target, {
    CancellationToken? cancel,
  });

  Future<File> extractPages(
    File source,
    List<int> pages,
    File target, {
    String? password,
    CancellationToken? cancel,
  });

  Future<File> applyPagePlan(
    File source,
    File target,
    List<PdfPagePlanItem> plan, {
    String? password,
    CancellationToken? cancel,
    void Function(double fraction, String stage)? onProgress,
  });

  Future<PdfCompressOutcome> compress(
    File source,
    File target,
    PdfCompressOptions options, {
    String? password,
    CancellationToken? cancel,
    void Function(double fraction, String stage)? onProgress,
  });

  Future<File> encrypt(
    File source,
    File target,
    PdfEncryptOptions options, {
    String? password,
    CancellationToken? cancel,
  });

  Future<File> decrypt(
    File source,
    File target, {
    String? password,
    CancellationToken? cancel,
  });

  Future<File> redact(
    File source,
    File target,
    List<PdfRedactionRegion> regions, {
    String? password,
    CancellationToken? cancel,
    void Function(double fraction, String stage)? onProgress,
  });

  Future<File> overlay(
    File base,
    File overlay,
    File target, {
    bool underlay = false,
    int? fromPage,
    int? toPage,
    String? password,
    CancellationToken? cancel,
  });

  Future<File> sanitizeMetadata(
    File source,
    File target, {
    String? password,
    CancellationToken? cancel,
  });

  /// Чтение метаданных PDF (Info-словарь и признак XMP).
  Future<PdfMetadata> readMetadata(
    File source, {
    String? password,
    CancellationToken? cancel,
  });

  /// Согласованное обновление Info-словаря и XMP-потока.
  Future<File> updateMetadata(
    File source,
    File target, {
    required PdfMetadataUpdate update,
    String? password,
    CancellationToken? cancel,
    void Function(double fraction, String stage)? onProgress,
  });

  /// Объединение аннотаций и/или полей AcroForm с содержимым страниц либо
  /// удаление аннотаций. Если [removeAnnotations] задан, обычные (не-виджет)
  /// аннотации удаляются вместо объединения; поля формы обрабатываются по
  /// флагу [forms].
  Future<File> flatten(
    File source,
    File target, {
    bool annotations = true,
    bool forms = true,
    bool removeAnnotations = false,
    String? password,
    CancellationToken? cancel,
    void Function(double fraction, String stage)? onProgress,
  });

  Future<File> linearize(
    File source,
    File target, {
    String? password,
    CancellationToken? cancel,
  });

  Future<File> repair(File source, File target, {CancellationToken? cancel});

  Future<bool> validate(
    File source, {
    String? password,
    CancellationToken? cancel,
  });

  Future<File> convertToPdfA(
    File source,
    File target, {
    String conformance = '2b',
    File? iccProfile,
    String? password,
    CancellationToken? cancel,
  });

  Future<List<PdfFormField>> formFields(
    File source, {
    String? password,
    CancellationToken? cancel,
  });

  Future<File> fillForm(
    File source,
    File target,
    Map<String, String> values, {
    bool flatten = true,
    String? password,
    CancellationToken? cancel,
  });
}

/// Необязательные платформенные возможности PDF-движка.
///
/// Движки, не реализующие интерфейс, считаются поддерживающими линеаризацию
/// и не растеризующими редакцию (расширение [PdfEngineCapabilitiesExtension]).
abstract interface class PdfEngineCapabilities {
  /// Растеризует ли движок области необратимой редакции (Android PDFBox):
  /// содержимое страницы в областях заменяется растровым изображением, а не
  /// удаляется из текстового потока. Задание помечает это метрикой
  /// `redaction_rasterized`.
  bool get redactionRasterizes;

  /// Поддерживает ли движок линеаризацию PDF (Fast Web View). Android
  /// PDFBox-Android её не поддерживает — задание завершается ошибкой до вызова.
  bool get supportsLinearize;
}

/// Необязательная возможность: сообщать имена невстроенных шрифтов документа.
abstract interface class PdfNonEmbeddedFontsReporter {
  /// Имена шрифтов без встраивания (без префикса подмножества `ABCDEF+`).
  Future<List<String>> nonEmbeddedFonts(
    File source, {
    String? password,
    CancellationToken? cancel,
  });
}

/// Необязательная возможность: отчёт о заполнении AcroForm.
abstract interface class PdfFormFillReporter {
  /// Заполняет форму и возвращает отчёт о реально заполненных и незаполненных
  /// полях.
  Future<PdfFormFillResult> fillFormWithReport(
    File source,
    File target,
    Map<String, String> values, {
    bool flatten = true,
    String? password,
    CancellationToken? cancel,
  });
}

/// Возможности платформы с безопасными значениями по умолчанию для движков,
/// не реализующих [PdfEngineCapabilities].
extension PdfEngineCapabilitiesExtension on PdfEngine {
  bool get redactionRasterizes =>
      this is PdfEngineCapabilities &&
      (this as PdfEngineCapabilities).redactionRasterizes;

  bool get supportsLinearize =>
      this is! PdfEngineCapabilities ||
      (this as PdfEngineCapabilities).supportsLinearize;
}

extension PdfEngineFontsExtension on PdfEngine {
  Future<List<String>> nonEmbeddedFonts(
    File source, {
    String? password,
    CancellationToken? cancel,
  }) async {
    final self = this;
    if (self is PdfNonEmbeddedFontsReporter) {
      return (self as PdfNonEmbeddedFontsReporter).nonEmbeddedFonts(
        source,
        password: password,
        cancel: cancel,
      );
    }
    return const <String>[];
  }
}

extension PdfEngineFormReportExtension on PdfEngine {
  /// Заполняет форму и возвращает отчёт. Движки без собственного отчёта
  /// ([PdfFormFillReporter]) возвращают все запрошенные поля заполненными.
  Future<PdfFormFillResult> fillFormWithReport(
    File source,
    File target,
    Map<String, String> values, {
    bool flatten = true,
    String? password,
    CancellationToken? cancel,
  }) async {
    final self = this;
    if (self is PdfFormFillReporter) {
      return (self as PdfFormFillReporter).fillFormWithReport(
        source,
        target,
        values,
        flatten: flatten,
        password: password,
        cancel: cancel,
      );
    }
    final file = await self.fillForm(
      source,
      target,
      values,
      flatten: flatten,
      password: password,
      cancel: cancel,
    );
    return PdfFormFillResult(
      file: file,
      filledFields: List<String>.unmodifiable(values.keys),
    );
  }
}
