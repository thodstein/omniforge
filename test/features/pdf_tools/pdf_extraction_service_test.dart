import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/engines/pdf/pdf_extraction_service.dart';
import 'package:omniforge/engines/sidecar/sidecar_paths.dart';
import 'package:path/path.dart' as p;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

Future<Uint8List> _buildImagePdf() async {
  final image = img.Image(width: 24, height: 18, numChannels: 3);
  img.fill(image, color: img.ColorRgb8(10, 120, 220));
  final pngBytes = img.encodePng(image);
  final doc = pw.Document(compress: false);
  doc.addPage(
    pw.Page(
      pageFormat: const PdfPageFormat(200, 150),
      build: (_) => pw.Image(pw.MemoryImage(pngBytes), width: 24, height: 18),
    ),
  );
  return doc.save();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final realPaths = SidecarPaths.locate();
  final realService = PdfExtractionService(paths: realPaths);
  final realAvailable =
      Platform.isWindows &&
      realService.imagesAvailable &&
      realService.attachmentsAvailable;
  final realSkipReason = realAvailable ? null : 'mutool/qpdf не установлены';

  group('PdfExtractionService (без движков)', () {
    late Directory sandbox;
    late PdfExtractionService service;
    late File source;
    late Directory workDir;

    setUp(() async {
      sandbox = await Directory.systemTemp.createTemp(
        'omniforge_pdf_extract_service_',
      );
      final emptyEngines = Directory(p.join(sandbox.path, 'engines'))
        ..createSync(recursive: true);
      final emptyModels = Directory(p.join(sandbox.path, 'models'))
        ..createSync(recursive: true);
      service = PdfExtractionService(
        paths: SidecarPaths(enginesDir: emptyEngines, modelsDir: emptyModels),
      );
      source = File(p.join(sandbox.path, 'doc.pdf'));
      await source.writeAsBytes(utf8.encode('%PDF-1.7'), flush: true);
      workDir = Directory(p.join(sandbox.path, 'work'));
    });

    tearDown(() async {
      if (await sandbox.exists()) await sandbox.delete(recursive: true);
    });

    test('валидация параметров конструктора', () {
      final paths = SidecarPaths(
        enginesDir: Directory(p.join(sandbox.path, 'engines')),
        modelsDir: Directory(p.join(sandbox.path, 'models')),
      );
      expect(
        () => PdfExtractionService(paths: paths, timeout: Duration.zero),
        throwsArgumentError,
      );
      expect(
        () => PdfExtractionService(paths: paths, maxAttachmentBytes: 0),
        throwsArgumentError,
      );
    });

    test(
      'недоступные sidecar-бинарники → EngineException с объяснением',
      () async {
        expect(service.imagesAvailable, isFalse);
        expect(service.attachmentsAvailable, isFalse);
        expect(service.imagesUnavailableReason, contains('mutool.exe'));
        expect(service.attachmentsUnavailableReason, contains('qpdf.exe'));

        await expectLater(
          service.extractImages(source, workDir: workDir),
          throwsA(
            isA<EngineException>().having(
              (error) => error.message,
              'message',
              contains('mutool.exe'),
            ),
          ),
        );
        await expectLater(
          service.listAttachments(source),
          throwsA(
            isA<EngineException>().having(
              (error) => error.message,
              'message',
              contains('qpdf.exe'),
            ),
          ),
        );
        final target = File(p.join(sandbox.path, 'att.bin'));
        await expectLater(
          service.extractAttachment(source, 'key', target),
          throwsA(isA<EngineException>()),
        );
        expect(target.existsSync(), isFalse);
      },
    );

    test('отсутствующий исходный PDF → ошибка', () async {
      final missing = File(p.join(sandbox.path, 'nope.pdf'));
      // На Windows без движков сначала срабатывает проверка доступности.
      await expectLater(
        service.extractImages(missing, workDir: workDir),
        throwsA(isA<EngineException>()),
      );
      await expectLater(
        service.listAttachments(missing),
        throwsA(isA<EngineException>()),
      );
    });
  });

  group('PdfExtractionService (Android, мок MethodChannel)', () {
    const channel = MethodChannel(PdfExtractionService.androidChannelName);
    late Directory sandbox;
    late List<MethodCall> calls;
    late Future<Object?> Function(MethodCall call) responder;
    late PdfExtractionService service;
    late File source;
    late Directory workDir;

    PdfExtractionService buildService({Duration? timeout}) {
      final engines = Directory(p.join(sandbox.path, 'engines'))
        ..createSync(recursive: true);
      final models = Directory(p.join(sandbox.path, 'models'))
        ..createSync(recursive: true);
      return PdfExtractionService(
        paths: SidecarPaths(enginesDir: engines, modelsDir: models),
        channel: channel,
        isAndroidOverride: true,
        timeout: timeout ?? const Duration(seconds: 5),
        maxAttachmentBytes: 8,
      );
    }

    setUp(() async {
      sandbox = await Directory.systemTemp.createTemp('omniforge_pdf_android_');
      calls = <MethodCall>[];
      responder = (MethodCall call) async => null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            calls.add(call);
            return responder(call);
          });
      service = buildService();
      source = File(p.join(sandbox.path, 'doc.pdf'));
      await source.writeAsBytes(utf8.encode('%PDF-1.7'), flush: true);
      workDir = Directory(p.join(sandbox.path, 'work'));
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      if (await sandbox.exists()) await sandbox.delete(recursive: true);
    });

    test('доступность true и пустые причины', () {
      expect(service.imagesAvailable, isTrue);
      expect(service.attachmentsAvailable, isTrue);
      expect(service.imagesUnavailableReason, isEmpty);
      expect(service.attachmentsUnavailableReason, isEmpty);
    });

    test('extractImages: канал, фильтрация имён и сортировка', () async {
      responder = (MethodCall call) async {
        expect(call.method, 'extractImages');
        final args = (call.arguments as Map).cast<String, Object?>();
        expect(args['path'], source.absolute.path);
        expect(args['password'], 'secret');
        expect(args['token'], isA<String>());
        final outDir = Directory(args['outDir']! as String);
        expect(p.isWithin(workDir.path, outDir.path), isTrue);
        await File(p.join(outDir.path, 'image-0002.png'))
            .writeAsBytes(<int>[1, 2], flush: true);
        await File(p.join(outDir.path, 'image-0001.jpg'))
            .writeAsBytes(<int>[3], flush: true);
        await File(p.join(outDir.path, 'empty.png'))
            .writeAsBytes(<int>[], flush: true);
        return <String>[
          'image-0002.png',
          'image-0001.jpg',
          'empty.png',
          '../evil.png',
        ];
      };
      final images = await service.extractImages(
        source,
        workDir: workDir,
        password: 'secret',
      );
      expect(images.map((image) => image.sourceName), <String>[
        'image-0001.jpg',
        'image-0002.png',
      ]);
      expect(images.first.extension, '.jpg');
      expect(images.last.extension, '.png');
      expect(images.last.file.lengthSync(), 2);
    });

    test('listAttachments и extractAttachment через канал', () async {
      responder = (MethodCall call) async {
        final args = (call.arguments as Map).cast<String, Object?>();
        switch (call.method) {
          case 'listAttachments':
            expect(args['path'], source.absolute.path);
            return <String>[
              'report 2026.bin',
              ' отчёт.pdf ',
              '',
              'report 2026.bin',
            ];
          case 'extractAttachment':
            expect(args['key'], 'report 2026.bin');
            expect(args['maxAttachmentBytes'], 8);
            final target = File(args['target']! as String);
            await target.writeAsBytes(<int>[1, 2, 3], flush: true);
            return 3;
          default:
            throw StateError('Неожиданный метод ${call.method}');
        }
      };
      final entries = await service.listAttachments(source);
      expect(entries.map((entry) => entry.key), <String>[
        'report 2026.bin',
        'отчёт.pdf',
      ]);
      final target = File(p.join(sandbox.path, 'out', 'a.bin'));
      final size = await service.extractAttachment(
        source,
        'report 2026.bin',
        target,
      );
      expect(size, 3);
      expect(await target.readAsBytes(), <int>[1, 2, 3]);

      // Перезапись исходника запрещена.
      await expectLater(
        service.extractAttachment(source, 'report 2026.bin', source),
        throwsA(isA<EngineException>()),
      );

      // Ошибка канала → EngineException и удаление частичного файла.
      responder = (MethodCall call) async {
        if (call.method == 'extractAttachment') {
          final target = File(((call.arguments as Map)['target']) as String);
          await target.writeAsBytes(<int>[9], flush: true);
          throw PlatformException(
            code: 'ENGINE_ERROR',
            message: 'Вложение «k» превышает лимит 8 байт',
          );
        }
        return <String>[];
      };
      final bad = File(p.join(sandbox.path, 'out', 'bad.bin'));
      await expectLater(
        service.extractAttachment(source, 'k', bad),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('превышает лимит'),
          ),
        ),
      );
      expect(bad.existsSync(), isFalse);

      responder = (MethodCall call) async {
        throw PlatformException(code: 'CANCELLED', message: 'Отменено');
      };
      await expectLater(
        service.extractAttachment(source, 'k', bad),
        throwsA(isA<CancelledException>()),
      );
      expect(bad.existsSync(), isFalse);
    });

    test('таймаут Android-вызова → cancel и EngineException', () async {
      final gate = Completer<Object?>();
      responder = (MethodCall call) async {
        if (call.method == 'cancel') return null;
        return gate.future;
      };
      final fast = buildService(timeout: const Duration(milliseconds: 50));
      await expectLater(
        fast.listAttachments(source),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('таймаут'),
          ),
        ),
      );
      expect(calls.any((call) => call.method == 'cancel'), isTrue);
      gate.complete(null);
    });
  });

  group('PdfExtractionService (реальные mutool/qpdf)', () {
    late Directory sandbox;

    setUp(() async {
      sandbox = await Directory.systemTemp.createTemp(
        'omniforge_pdf_extract_real_',
      );
    });

    tearDown(() async {
      if (await sandbox.exists()) await sandbox.delete(recursive: true);
    });

    test(
      'extractImages, listAttachments и extractAttachment (бинарный stdout)',
      () async {
        final service = PdfExtractionService(paths: realPaths);
        final pdf = File(p.join(sandbox.path, 'images.pdf'));
        await pdf.writeAsBytes(await _buildImagePdf(), flush: true);

        final workDir = Directory(p.join(sandbox.path, 'images_work'));
        final images = await service.extractImages(
          pdf,
          workDir: workDir,
          password: null,
        );
        expect(images, isNotEmpty);
        for (final image in images) {
          expect(image.sourceName, startsWith('image-'));
          expect(image.file.existsSync(), isTrue);
          expect(
            image.extension,
            anyOf('.png', '.jpg', '.jpeg', '.jpx', '.jb2'),
          );
          expect(await image.file.length(), greaterThan(0));
        }

        final payload = Uint8List.fromList(<int>[
          0,
          255,
          1,
          254,
          ...utf8.encode('вложение PDF'),
        ]);
        final payloadName = 'report 2026.bin';
        final payloadFile = File(p.join(sandbox.path, payloadName));
        await payloadFile.writeAsBytes(payload, flush: true);
        final attached = File(p.join(sandbox.path, 'with_attachment.pdf'));
        final addResult = await Process.run(service.qpdfPath, <String>[
          pdf.path,
          '--add-attachment',
          payloadFile.path,
          '--',
          attached.path,
        ]);
        expect(addResult.exitCode, 0, reason: '${addResult.stderr}');

        final entries = await service.listAttachments(attached);
        expect(entries.map((entry) => entry.key), <String>[payloadName]);

        final target = File(p.join(sandbox.path, 'out', 'extracted.bin'));
        final size = await service.extractAttachment(
          attached,
          entries.single.key,
          target,
        );
        expect(size, payload.length);
        expect(await target.readAsBytes(), payload);

        // Несуществующий ключ: ошибка и очистка частично записанного файла.
        final badTarget = File(p.join(sandbox.path, 'out', 'bad.bin'));
        await expectLater(
          service.extractAttachment(attached, 'no-such-key', badTarget),
          throwsA(isA<EngineException>()),
        );
        expect(badTarget.existsSync(), isFalse);

        // Пустой ключ не передаётся процессу.
        await expectLater(
          service.extractAttachment(attached, '  ', badTarget),
          throwsA(isA<EngineException>()),
        );
      },
      skip: realSkipReason,
    );

    test(
      'изображения отсутствуют в PDF с одним текстом → пустой список',
      () async {
        final service = PdfExtractionService(paths: realPaths);
        final doc = pw.Document(compress: false);
        doc.addPage(
          pw.Page(
            pageFormat: const PdfPageFormat(200, 100),
            build: (_) => pw.Text('No images here'),
          ),
        );
        final pdf = File(p.join(sandbox.path, 'text_only.pdf'));
        await pdf.writeAsBytes(await doc.save(), flush: true);
        final workDir = Directory(p.join(sandbox.path, 'work'));
        final images = await service.extractImages(pdf, workDir: workDir);
        expect(images, isEmpty);
      },
      skip: realSkipReason,
    );
  });
}
