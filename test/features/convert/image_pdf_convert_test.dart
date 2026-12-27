import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/storage/app_database.dart';

import 'convert_job_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ConvertJobHarness h;

  setUp(() async {
    h = await ConvertJobHarness.create();
  });

  tearDown(() async {
    await h.dispose();
  });

  test(
    'convert.file: PNG и JPEG конвертируются в одностраничный PDF',
    () async {
      final png = await h.writeFile(
        'picture.png',
        img.encodePng(img.Image(width: 40, height: 30)),
      );
      final pngJob = await h.runJob('convert.file', <String, Object?>{
        'source': png.path,
        'targetFormat': 'pdf',
      });
      final pngOutput = File(jobOutputs(pngJob).single);
      expect(pngOutput.path, endsWith('.pdf'));
      final pngBytes = await pngOutput.readAsBytes();
      expect(ascii.decode(pngBytes.sublist(0, 5)), '%PDF-');
      expect(jobMetrics(pngJob)['converter'], 'image-pdf');
      expect(jobMetrics(pngJob)['input_format'], 'png');
      expect(jobMetrics(pngJob)['output_format'], 'pdf');

      final jpg = await h.writeFile(
        'photo.jpg',
        img.encodeJpg(img.Image(width: 24, height: 18)),
      );
      final jpgJob = await h.runJob('convert.file', <String, Object?>{
        'source': jpg.path,
        'targetFormat': 'pdf',
      });
      final jpgOutput = File(jobOutputs(jpgJob).single);
      expect(await jpgOutput.length(), greaterThan(500));
      expect(
        ascii.decode((await jpgOutput.readAsBytes()).sublist(0, 5)),
        '%PDF-',
      );
      h.expectTempCleaned();
    },
  );

  test('convert.file: битые байты изображения дают понятную ошибку', () async {
    final bad = await h.writeFile('broken.png', utf8.encode('not an image'));
    final job = await h.runJob('convert.file', <String, Object?>{
      'source': bad.path,
      'targetFormat': 'pdf',
    }, expectDone: false);
    expect(job.status, JobStatus.failed);
    expect(job.error ?? '', contains('изображение'));
    h.expectTempCleaned();
  });
}
