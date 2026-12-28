import 'dart:io';

import 'package:image/image.dart' as img;
import 'package:omniforge/core/ocr/ocr_models.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/engines/base_engine.dart';
import 'package:omniforge/engines/ocr/ocr_engine.dart';

/// Тестовый OCR-движок: детерминированно возвращает блоки, записывает вызовы,
/// не запускает внешние процессы и не требует моделей.
class FakeOcrEngine implements OcrEngine {
  FakeOcrEngine({this.installed = true, this.resultBuilder});

  bool installed;

  /// Построитель результата по файлу и опциям; по умолчанию — одна строка
  /// «Тестовый текст OCR» в координатах реального изображения (если декодируется).
  OcrPageResult Function(File image, OcrOptions options)? resultBuilder;

  final List<Map<String, Object?>> calls = <Map<String, Object?>>[];
  bool disposed = false;

  @override
  String get id => 'fake_ocr';

  @override
  String get displayName => 'Тестовый OCR-движок';

  @override
  EngineKind get kind => EngineKind.ocr;

  @override
  bool get isInstalled => installed;

  @override
  Future<EngineHealth> probe() async => EngineHealth(
    engineId: id,
    available: installed,
    version: 'test-1.0',
    path: 'memory',
    message: installed ? 'готов' : 'не установлен',
  );

  @override
  Future<OcrPageResult> recognizeImage(
    File image, {
    OcrOptions options = const OcrOptions(),
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  }) async {
    calls.add(<String, Object?>{
      'path': image.path,
      'language': options.language.name,
      'maxSideLen': options.maxSideLen,
      'doAngle': options.doAngle,
      'numThread': options.numThread,
      'customModel': options.customModelPath,
      'customKeys': options.customKeysPath,
    });
    cancel?.throwIfCancelled();
    onProgress?.call(0.4, 'Тестовый OCR');
    final builder = resultBuilder;
    if (builder != null) {
      final result = builder(image, options);
      cancel?.throwIfCancelled();
      onProgress?.call(1.0, 'Готово');
      return result;
    }
    var width = 200;
    var height = 100;
    try {
      final decoded = img.decodeImage(await image.readAsBytes());
      if (decoded != null) {
        width = decoded.width;
        height = decoded.height;
      }
    } on Object {
      // Для тестового движка важны только координаты по умолчанию.
    }
    cancel?.throwIfCancelled();
    onProgress?.call(1.0, 'Готово');
    return OcrPageResult(
      width: width,
      height: height,
      blocks: <OcrTextBlock>[
        OcrTextBlock(
          text: 'Тестовый текст OCR',
          left: 4,
          top: 4,
          right: width > 12 ? (width - 4).toDouble() : width.toDouble(),
          bottom: height > 8 ? 20 : height.toDouble(),
          score: 0.91,
        ),
      ],
    );
  }

  @override
  Future<EngineResult> execute(
    EngineRequest request, {
    required CancellationToken cancel,
    void Function(EngineProgress progress)? onProgress,
  }) async {
    calls.add(<String, Object?>{
      'operation': request.operation,
      'inputs': request.inputs,
    });
    return const EngineResult(exitCode: 0);
  }

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}
