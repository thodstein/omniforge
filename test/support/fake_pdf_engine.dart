import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/engines/base_engine.dart';
import 'package:omniforge/engines/pdf/pdf_engine.dart';

/// Тестовый PDF-движок для widget-тестов: детерминированно пишет PDF-заглушки,
/// записывает вызовы и не запускает внешние процессы.
class FakePdfEngine implements PdfEngine {
  FakePdfEngine({
    this.installed = true,
    this.pageCount = 3,
    this.formFieldsResult = const <PdfFormField>[
      PdfFormField(
        name: 'full_name',
        type: 'text',
        value: '',
        pageIndex: 0,
        rect: <double>[72, 700, 300, 730],
      ),
      PdfFormField(
        name: 'subscribed',
        type: 'checkbox',
        value: 'Off',
        pageIndex: 0,
        rect: <double>[72, 650, 90, 668],
      ),
      PdfFormField(
        name: 'plan',
        type: 'choice',
        value: 'Base',
        pageIndex: 0,
        options: <String>['Base', 'Pro'],
        rect: <double>[72, 600, 200, 630],
      ),
    ],
    this.structuredLines = const <PdfTextLine>[
      PdfTextLine(
        pageIndex: 0,
        text: 'ИНН 7707083893, почта user@example.com',
        x: 40,
        y: 80,
        width: 300,
        height: 12,
        fontSize: 10,
      ),
    ],
    this.metadata = const PdfMetadata(title: 'Тестовый PDF'),
  });

  bool installed;
  int pageCount;
  List<PdfFormField> formFieldsResult;
  List<PdfTextLine> structuredLines;
  PdfMetadata metadata;

  /// Если задано, [renderPage] пишет эти PNG-байты вместо стандартной картинки.
  Uint8List? renderPngBytes;
  List<PdfOutlineItem> outlineItems = const <PdfOutlineItem>[];
  final List<Map<String, Object?>> calls = <Map<String, Object?>>[];

  static final Uint8List _thumbPng = Uint8List.fromList(() {
    final image = img.Image(width: 8, height: 8, numChannels: 3);
    img.fill(image, color: img.ColorRgb8(255, 255, 255));
    return img.encodePng(image);
  }());

  static final Uint8List _pdfaBytes = Uint8List.fromList(
    utf8.encode(
      '%PDF-1.7\n'
      '<x:xmpmeta xmlns:x="adobe:ns:meta/">'
      '<rdf:Description xmlns:pdfaid="http://www.aiim.org/pdfa/ns/id/" '
      'pdfaid:part="2" pdfaid:conformance="B"/></x:xmpmeta>'
      '/OutputIntents [ /Type /OutputIntent /S /GTS_PDFA1 '
      '/DestOutputProfile 9 0 R ]\n',
    ),
  );

  void _record(String operation, Map<String, Object?> details) {
    calls.add(<String, Object?>{'operation': operation, ...details});
  }

  Future<File> _writePdf(String operation, File target, String? content) async {
    await target.parent.create(recursive: true);
    await target.writeAsBytes(
      utf8.encode(content ?? '%PDF-1.7 $operation fake payload ${'0' * 30}'),
      flush: true,
    );
    return target;
  }

  @override
  String get id => 'fake_pdf';

  @override
  String get displayName => 'Тестовый PDF-движок';

  @override
  EngineKind get kind => EngineKind.pdf;

  @override
  bool get isInstalled => installed;

  @override
  Future<EngineHealth> probe() async => EngineHealth(
    engineId: id,
    available: installed,
    version: 'fake-1.0',
    path: 'memory',
    message: installed ? 'готов' : 'не установлен',
  );

  @override
  Future<PdfInfo> info(
    File file, {
    String? password,
    CancellationToken? cancel,
  }) async {
    _record('info', <String, Object?>{'path': file.path, 'password': password});
    return PdfInfo(
      pageCount: pageCount,
      encrypted: false,
      metadata: metadata.toMap(),
      fileSize: await file.length(),
      version: '1.7',
    );
  }

  @override
  Future<List<PdfPageGeometry>> pageGeometries(
    File file, {
    String? password,
    CancellationToken? cancel,
  }) async {
    _record('pageGeometries', <String, Object?>{'path': file.path});
    return <PdfPageGeometry>[
      for (var i = 0; i < pageCount; i++)
        const PdfPageGeometry(
          width: 595.28,
          height: 841.89,
          rotation: 0,
          mediaBox: <double>[0, 0, 595.28, 841.89],
        ),
    ];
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
    _record('renderPage', <String, Object?>{
      'path': source.path,
      'pageIndex': pageIndex,
      'dpi': dpi,
    });
    await targetPng.parent.create(recursive: true);
    await targetPng.writeAsBytes(renderPngBytes ?? _thumbPng, flush: true);
    return targetPng;
  }

  @override
  Future<String> extractText(
    File source, {
    String? password,
    int? pageIndex,
    CancellationToken? cancel,
  }) async {
    _record('extractText', <String, Object?>{
      'path': source.path,
      'pageIndex': pageIndex,
    });
    return 'Тестовый текст PDF';
  }

  @override
  Future<PdfStructuredText> extractStructured(
    File source, {
    String? password,
    CancellationToken? cancel,
  }) async {
    _record('extractStructured', <String, Object?>{'path': source.path});
    return PdfStructuredText(
      pages: <PdfTextPage>[
        PdfTextPage(
          pageIndex: 0,
          width: 595.28,
          height: 841.89,
          lines: structuredLines,
        ),
      ],
    );
  }

  @override
  Future<List<PdfOutlineItem>> outlines(
    File file, {
    String? password,
    CancellationToken? cancel,
  }) async {
    _record('outlines', <String, Object?>{'path': file.path});
    return outlineItems;
  }

  @override
  Future<File> merge(
    List<File> inputs,
    File target, {
    CancellationToken? cancel,
  }) async {
    _record('merge', <String, Object?>{
      'inputs': inputs.map((file) => file.path).toList(growable: false),
    });
    return _writePdf('merge', target, null);
  }

  @override
  Future<File> extractPages(
    File source,
    List<int> pages,
    File target, {
    String? password,
    CancellationToken? cancel,
  }) async {
    _record('extractPages', <String, Object?>{
      'source': source.path,
      'pages': pages,
    });
    return _writePdf('extractPages', target, null);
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
    _record('applyPagePlan', <String, Object?>{
      'source': source.path,
      'pages': plan.length,
      'sourcePages': plan
          .map((item) => item.sourcePage)
          .toList(growable: false),
      'rotations': plan.map((item) => item.rotation).toList(growable: false),
    });
    onProgress?.call(0.5, 'Тестовая обработка');
    onProgress?.call(1.0, 'Готово');
    return _writePdf('applyPagePlan', target, null);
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
    _record('compress', <String, Object?>{
      'source': source.path,
      'preset': options.preset.name,
      'targetBytes': options.targetBytes,
      'bitonalOptimize': options.bitonalOptimize,
      'linearize': options.linearize,
    });
    onProgress?.call(0.5, 'Сжатие');
    await _writePdf(
      'compress',
      target,
      '%PDF-1.7 fake compressed payload ${'0' * 40}',
    );
    final outBytes = await target.length();
    final original = await source.length();
    onProgress?.call(1.0, 'Готово');
    return PdfCompressOutcome(
      file: target,
      originalBytes: original,
      outputBytes: outBytes,
      attempts: 1,
      quality: 70,
      dpi: 150,
      withinTarget: true,
    );
  }

  @override
  Future<File> encrypt(
    File source,
    File target,
    PdfEncryptOptions options, {
    String? password,
    CancellationToken? cancel,
  }) async {
    _record('encrypt', <String, Object?>{
      'source': source.path,
      'userPassword': options.userPassword,
      'ownerPassword': options.ownerPassword,
      'print': options.permissions.print,
      'copy': options.permissions.copy,
      'modify': options.permissions.modify,
    });
    return _writePdf('encrypt', target, null);
  }

  @override
  Future<File> decrypt(
    File source,
    File target, {
    String? password,
    CancellationToken? cancel,
  }) async {
    _record('decrypt', <String, Object?>{
      'source': source.path,
      'password': password,
    });
    return _writePdf('decrypt', target, null);
  }

  @override
  Future<File> redact(
    File source,
    File target,
    List<PdfRedactionRegion> regions, {
    String? password,
    CancellationToken? cancel,
    void Function(double fraction, String stage)? onProgress,
  }) async {
    _record('redact', <String, Object?>{
      'source': source.path,
      'regions': regions.length,
      'pages': regions.map((region) => region.pageIndex).toList(),
    });
    onProgress?.call(1.0, 'Готово');
    return _writePdf('redact', target, null);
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
    _record('overlay', <String, Object?>{
      'base': base.path,
      'overlay': overlay.path,
      'underlay': underlay,
      'fromPage': fromPage,
      'toPage': toPage,
    });
    return _writePdf('overlay', target, null);
  }

  @override
  Future<File> sanitizeMetadata(
    File source,
    File target, {
    String? password,
    CancellationToken? cancel,
  }) async {
    _record('sanitizeMetadata', <String, Object?>{'source': source.path});
    return _writePdf('sanitizeMetadata', target, null);
  }

  @override
  Future<PdfMetadata> readMetadata(
    File source, {
    String? password,
    CancellationToken? cancel,
  }) async {
    _record('readMetadata', <String, Object?>{
      'path': source.path,
      'password': password,
    });
    return metadata;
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
    _record('updateMetadata', <String, Object?>{
      'source': source.path,
      'fields': Map<String, String>.of(update.changedFields),
      'stripAll': update.stripAll,
      'removeAttachments': update.removeAttachments,
      'password': password,
    });
    onProgress?.call(0.4, 'Обновление Info и XMP');
    final base = update.stripAll
        ? <String, String>{}
        : Map<String, String>.of(metadata.toMap());
    for (final entry in update.changedFields.entries) {
      final value = entry.value.trim();
      if (value.isEmpty) {
        base.remove(entry.key);
      } else {
        base[entry.key] = value;
      }
    }
    metadata = PdfMetadata.fromMap(
      base,
      hasXmp: update.touchesMetadata ? base.isNotEmpty : metadata.hasXmp,
    );
    await _writePdf('updateMetadata', target, null);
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
    _record('flatten', <String, Object?>{
      'source': source.path,
      'annotations': annotations,
      'forms': forms,
      'removeAnnotations': removeAnnotations,
      'password': password,
    });
    onProgress?.call(0.5, 'Объединение аннотаций/форм');
    await _writePdf('flatten', target, null);
    onProgress?.call(1.0, 'Готово');
    return target;
  }

  @override
  Future<File> linearize(
    File source,
    File target, {
    String? password,
    CancellationToken? cancel,
  }) async {
    _record('linearize', <String, Object?>{'source': source.path});
    return _writePdf('linearize', target, null);
  }

  @override
  Future<File> repair(
    File source,
    File target, {
    CancellationToken? cancel,
  }) async {
    _record('repair', <String, Object?>{'source': source.path});
    return _writePdf('repair', target, null);
  }

  @override
  Future<bool> validate(
    File source, {
    String? password,
    CancellationToken? cancel,
  }) async {
    _record('validate', <String, Object?>{'source': source.path});
    return true;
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
    _record('convertToPdfA', <String, Object?>{
      'source': source.path,
      'conformance': conformance,
      'icc': iccProfile?.path,
    });
    await target.parent.create(recursive: true);
    await target.writeAsBytes(_pdfaBytes, flush: true);
    return target;
  }

  @override
  Future<List<PdfFormField>> formFields(
    File source, {
    String? password,
    CancellationToken? cancel,
  }) async {
    _record('formFields', <String, Object?>{
      'source': source.path,
      'password': password,
    });
    return formFieldsResult;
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
    _record('fillForm', <String, Object?>{
      'source': source.path,
      'values': Map<String, String>.of(values),
      'flatten': flatten,
      'password': password,
    });
    return _writePdf('fillForm', target, null);
  }

  @override
  Future<EngineResult> execute(
    EngineRequest request, {
    required CancellationToken cancel,
    void Function(EngineProgress progress)? onProgress,
  }) async {
    throw const EngineException('FakePdfEngine не поддерживает execute.');
  }

  @override
  Future<void> dispose() async {}
}
