import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/image/jpeg_exif_editor.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/engines/base_engine.dart';
import 'package:omniforge/engines/image/image_engine.dart';

/// Тестовый движок изображений: детерминированно пишет файлы-результаты и
/// записывает все вызовы для проверок (не использует внешние процессы).
class FakeImageEngine implements ImageEngine {
  FakeImageEngine({
    this.installed = true,
    this.identifyInfo,
    this.imageBytes = 64,
  });

  bool installed;
  ImageInfo? identifyInfo;
  int imageBytes;
  bool failCompress = false;
  final List<Map<String, Object?>> calls = <Map<String, Object?>>[];

  @override
  String get id => 'fake_image';

  @override
  String get displayName => 'Тестовый движок изображений';

  @override
  EngineKind get kind => EngineKind.image;

  @override
  bool get isInstalled => installed;

  @override
  List<String> get supportedInputExtensions => kCommonImageExtensions;

  @override
  List<String> get outputFormats => const <String>['jpg', 'png', 'webp'];

  @override
  List<String> get compressFormats => const <String>['jpg', 'webp', 'png'];

  @override
  bool canEncode(String normalizedFormat) =>
      outputFormats.contains(normalizeImageFormat(normalizedFormat));

  void _record(String operation, Map<String, Object?> details) {
    calls.add(<String, Object?>{'operation': operation, ...details});
  }

  Future<File> _write(
    String operation,
    File source,
    File target,
    int? size,
  ) async {
    await target.parent.create(recursive: true);
    final payload = utf8.encode('$operation:${source.uri.pathSegments.last}');
    final bytes = size == null ? payload : _sizedBytes(size, payload);
    await target.writeAsBytes(bytes, flush: true);
    return target;
  }

  List<int> _sizedBytes(int size, List<int> payload) {
    final bytes = Uint8List(size);
    final copyLength = payload.length < size ? payload.length : size;
    bytes.setRange(0, copyLength, payload.sublist(0, copyLength));
    return bytes;
  }

  @override
  Future<EngineHealth> probe() async => installed
      ? const EngineHealth(
          engineId: 'fake_image',
          available: true,
          version: 'test',
        )
      : const EngineHealth.unavailable('fake_image', message: 'нет');

  @override
  Future<ImageInfo> identify(File file, {CancellationToken? cancel}) async {
    _record('identify', <String, Object?>{'source': file.path});
    return identifyInfo ??
        ImageInfo(
          format: 'JPEG',
          width: 640,
          height: 480,
          depth: 8,
          colorspace: 'sRGB',
          metadata: const <String, String>{
            'exif:Make': 'OmniCam',
            'exif:Artist': 'Test Author',
            'exif:GPSLatitude': '55/1,45/1,0/1',
            'exif:GPSLatitudeRef': 'N',
            'exif:GPSLongitude': '37/1,37/1,0/1',
            'exif:GPSLongitudeRef': 'E',
          },
        );
  }

  @override
  Future<File> convert(
    File source,
    File target, {
    int? maxWidth,
    int? maxHeight,
    int? quality,
    bool stripMetadata = false,
    bool autoOrient = true,
    bool grayscale = false,
    CancellationToken? cancel,
  }) {
    _record('convert', <String, Object?>{
      'source': source.path,
      'target': target.path,
      'maxWidth': maxWidth,
      'maxHeight': maxHeight,
      'quality': quality,
      'strip': stripMetadata,
      'autoOrient': autoOrient,
      'grayscale': grayscale,
    });
    return _write('convert', source, target, imageBytes);
  }

  @override
  Future<File> resize(
    File source,
    File target, {
    int? width,
    int? height,
    bool allowEnlarge = false,
    int? quality,
    String mode = 'fit',
    int? percent,
    CancellationToken? cancel,
  }) {
    _record('resize', <String, Object?>{
      'width': width,
      'height': height,
      'allowEnlarge': allowEnlarge,
      'quality': quality,
      'mode': mode,
      'percent': percent,
    });
    return _write('resize', source, target, imageBytes);
  }

  @override
  Future<File> crop(
    File source,
    File target, {
    required int width,
    required int height,
    int x = 0,
    int y = 0,
    CancellationToken? cancel,
  }) {
    _record('crop', <String, Object?>{
      'width': width,
      'height': height,
      'x': x,
      'y': y,
    });
    return _write('crop', source, target, imageBytes);
  }

  @override
  Future<File> rotate(
    File source,
    File target, {
    required int degrees,
    CancellationToken? cancel,
  }) {
    _record('rotate', <String, Object?>{'degrees': degrees});
    return _write('rotate', source, target, imageBytes);
  }

  @override
  Future<File> stripMetadata(
    File source,
    File target, {
    CancellationToken? cancel,
  }) {
    _record('stripMetadata', <String, Object?>{
      'source': source.path,
      'target': target.path,
    });
    return _write('stripMetadata', source, target, imageBytes);
  }

  @override
  Future<File> updateMetadata(
    File source,
    File target, {
    required ExifEditRequest request,
    CancellationToken? cancel,
  }) {
    _record('updateMetadata', <String, Object?>{
      'description': request.imageDescription,
      'artist': request.artist,
      'copyright': request.copyright,
      'software': request.software,
      'dateTime': request.dateTime,
      'latitude': request.latitude,
      'longitude': request.longitude,
      'removeGps': request.removeGps,
    });
    return _write('updateMetadata', source, target, imageBytes);
  }

  @override
  Future<File> deskew(
    File source,
    File target, {
    double thresholdPercent = 40,
    CancellationToken? cancel,
  }) {
    _record('deskew', <String, Object?>{
      'source': source.path,
      'target': target.path,
      'threshold': thresholdPercent,
    });
    return _write('deskew', source, target, imageBytes);
  }

  @override
  Future<File> binarize(File source, File target, {CancellationToken? cancel}) {
    _record('binarize', <String, Object?>{
      'source': source.path,
      'target': target.path,
    });
    return _write('binarize', source, target, imageBytes);
  }

  @override
  Future<CompressResult> compressToSize(
    File source,
    File target, {
    required int maxBytes,
    String format = 'jpg',
    int minQuality = 25,
    int maxQuality = 92,
    CancellationToken? cancel,
    void Function(double fraction, String stage)? onProgress,
  }) async {
    _record('compressToSize', <String, Object?>{
      'maxBytes': maxBytes,
      'format': format,
      'minQuality': minQuality,
      'maxQuality': maxQuality,
    });
    if (failCompress) {
      throw const EngineException('Не удалось ужать тестовое изображение');
    }
    onProgress?.call(0.5, 'Подбор качества');
    final originalBytes = await source.length();
    final half = maxBytes ~/ 2;
    final targetBytes = maxBytes < 32
        ? maxBytes
        : (half < 8 ? 8 : (half > maxBytes ? maxBytes : half));
    await _write('compressToSize', source, target, targetBytes);
    final actual = await target.length();
    onProgress?.call(1.0, 'Готово');
    return CompressResult(
      file: target,
      originalBytes: originalBytes,
      outputBytes: actual,
      quality: 77,
      width: 120,
      height: 90,
      attempts: 2,
    );
  }

  @override
  Future<File> stitch(
    List<File> inputs,
    File target, {
    bool horizontal = false,
    CancellationToken? cancel,
  }) async {
    _record('stitch', <String, Object?>{
      'inputs': inputs.map((file) => file.path).toList(),
      'horizontal': horizontal,
    });
    await target.parent.create(recursive: true);
    await target.writeAsBytes(
      utf8.encode('stitch:${inputs.length}'),
      flush: true,
    );
    return target;
  }

  @override
  Future<File> contactSheet(
    List<File> inputs,
    File target, {
    int columns = 4,
    int tileSize = 240,
    CancellationToken? cancel,
  }) async {
    _record('contactSheet', <String, Object?>{
      'inputs': inputs.map((file) => file.path).toList(),
      'columns': columns,
      'tileSize': tileSize,
    });
    await target.parent.create(recursive: true);
    await target.writeAsBytes(
      utf8.encode('sheet:${inputs.length}'),
      flush: true,
    );
    return target;
  }

  @override
  Future<EngineResult> execute(
    EngineRequest request, {
    required CancellationToken cancel,
    void Function(EngineProgress progress)? onProgress,
  }) async {
    throw const EngineException('execute не используется в тестовом движке');
  }

  @override
  Future<void> dispose() async {}
}
