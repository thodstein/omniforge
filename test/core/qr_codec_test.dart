import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/pdf/pdf_overlay_builder.dart';
import 'package:omniforge/core/qr/qr_codec.dart';
import 'package:path/path.dart' as p;
import 'package:zxing2/qrcode.dart';

const String _cyrillicPayload = 'OF-SEP|DOC|0001|Договор поставки № 42';
const String _asciiPayload = 'OF-SEP|DOC|0002|Invoice 2026-12';

/// Прямой вызов zxing2 для получения сырого [Result] (проверка extractText).
Result _decodeWithZxing(img.Image image) {
  final rgba = image
      .convert(format: img.Format.uint8, numChannels: 4)
      .toUint8List();
  final pixels = Int32List(image.width * image.height);
  for (var i = 0; i < pixels.length; i++) {
    final offset = i * 4;
    pixels[i] =
        0xFF000000 |
        (rgba[offset] << 16) |
        (rgba[offset + 1] << 8) |
        rgba[offset + 2];
  }
  final bitmap = BinaryBitmap(
    HybridBinarizer(RGBLuminanceSource(image.width, image.height, pixels)),
  );
  return QRCodeReader().decode(bitmap, hints: DecodeHints());
}

bool _looksLikePdf(Uint8List bytes) {
  if (bytes.length < 200) return false;
  final head = String.fromCharCodes(bytes.sublist(0, 5));
  final tail = String.fromCharCodes(bytes.sublist(bytes.length - 32));
  return head == '%PDF-' && tail.contains('%%EOF');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final String? mutoolPath = File(p.join('engines', 'mutool.exe')).existsSync()
      ? p.join('engines', 'mutool.exe')
      : null;
  late Directory sandbox;

  setUpAll(() {
    PdfFonts.loader = (asset) async {
      final bytes = await File(asset).readAsBytes();
      return ByteData.sublistView(bytes);
    };
    PdfFonts.resetCache();
  });

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('omniforge_qr_test_');
  });

  tearDown(() async {
    if (await sandbox.exists()) {
      await sandbox.delete(recursive: true);
    }
  });

  group('QrCodec', () {
    test('encodePng → decodeImageBytes/decodeImage: ASCII roundtrip', () async {
      final png = QrCodec.encodePng(_asciiPayload);
      expect(png.sublist(0, 4), <int>[0x89, 0x50, 0x4E, 0x47]);

      final image = img.decodeImage(png)!;
      expect(image.width, image.height);
      expect(image.width, inInclusiveRange(140, 480));
      // Тихая зона 4 модуля при масштабе 8: угол белый, (0,0) модуль чёрный.
      expect(image.getPixel(0, 0).r, 255);
      expect(image.getPixel(32, 32).r, 0);

      expect(QrCodec.decodeImage(image), _asciiPayload);
      expect(await QrCodec.decodeImageBytes(png), _asciiPayload);
    });

    test(
      'кириллица: encodePng → decode без U+FFFD, extractText из Result',
      () async {
        final png = QrCodec.encodePng(_cyrillicPayload, scale: 8);
        final image = img.decodeImage(png)!;

        final fromBytes = await QrCodec.decodeImageBytes(png);
        expect(fromBytes, _cyrillicPayload);
        expect(fromBytes, isNot(contains('\uFFFD')));

        final raw = _decodeWithZxing(image);
        expect(
          raw.resultMetadata[ResultMetadataType.byteSegments],
          isA<List<Int8List>>(),
        );
        final extracted = QrCodec.extractText(raw);
        expect(extracted, _cyrillicPayload);
        expect(extracted, isNot(contains('\uFFFD')));
      },
    );

    test('масштабы: изображения 140–480 px декодируются', () async {
      for (final payload in <String>[_asciiPayload, _cyrillicPayload]) {
        for (final scale in <int>[4, 9]) {
          final png = QrCodec.encodePng(payload, scale: scale);
          final image = img.decodeImage(png)!;
          expect(
            image.width,
            inInclusiveRange(140, 480),
            reason: 'scale=$scale, payload=$payload',
          );
          expect(image.height, image.width);
          expect(await QrCodec.decodeImageBytes(png), payload);
        }
      }
    });

    test('поворот 90/180/270 и режимы pureBarcode/globalHistogram', () {
      final png = QrCodec.encodePng(_cyrillicPayload, scale: 8);
      final source = img.decodeImage(png)!;

      for (final angle in <num>[90, 180, 270]) {
        final rotated = img.copyRotate(source, angle: angle);
        expect(
          QrCodec.decodeImage(rotated),
          _cyrillicPayload,
          reason: 'поворот $angle°',
        );
      }

      expect(QrCodec.decodeImage(source, pureBarcode: true), _cyrillicPayload);
      expect(
        QrCodec.decodeImage(source, globalHistogram: true),
        _cyrillicPayload,
      );
      expect(QrCodec.decodeImage(source, tryHarder: false), _cyrillicPayload);
    });

    test('низкий контраст: серые модули на сером фоне декодируются', () {
      final source = img.decodeImage(
        QrCodec.encodePng(_cyrillicPayload, scale: 8),
      )!;
      final lowContrast = source.clone();
      for (var y = 0; y < lowContrast.height; y++) {
        for (var x = 0; x < lowContrast.width; x++) {
          final pixel = lowContrast.getPixel(x, y);
          lowContrast.setPixelRgb(
            x,
            y,
            80 + (pixel.r * 0.42).round(),
            80 + (pixel.g * 0.42).round(),
            80 + (pixel.b * 0.42).round(),
          );
        }
      }
      // Белый стал 187, чёрный — 80: диапазон ~107 уровней вместо 255.
      expect(lowContrast.getPixel(0, 0).r, 187);

      expect(QrCodec.decodeImage(lowContrast), _cyrillicPayload);
    });

    test('пустое/белое изображение и мусор → null', () async {
      final blank = img.Image(width: 240, height: 240, numChannels: 3);
      img.fill(blank, color: img.ColorRgb8(255, 255, 255));
      expect(QrCodec.decodeImage(blank), isNull);
      expect(QrCodec.decodeImage(blank, pureBarcode: true), isNull);
      expect(QrCodec.decodeImage(blank, globalHistogram: true), isNull);
      expect(QrCodec.decodeImage(img.Image(width: 0, height: 0)), isNull);

      expect(await QrCodec.decodeImageBytes(Uint8List(0)), isNull);
      expect(
        await QrCodec.decodeImageBytes(Uint8List.fromList(<int>[1, 2, 3, 4])),
        isNull,
      );
    });

    test('PNG/JPEG файлы: decodeImageFile и ошибки ввода-вывода', () async {
      final png = QrCodec.encodePng(_cyrillicPayload, scale: 8);
      final image = img.decodeImage(png)!;
      final jpg = img.encodeJpg(image, quality: 90);

      final pngFile = File(p.join(sandbox.path, 'qr.png'));
      await pngFile.writeAsBytes(png, flush: true);
      expect(await QrCodec.decodeImageFile(pngFile), _cyrillicPayload);

      final jpgFile = File(p.join(sandbox.path, 'qr.jpg'));
      await jpgFile.writeAsBytes(jpg, flush: true);
      expect(await QrCodec.decodeImageFile(jpgFile), _cyrillicPayload);
      expect(await QrCodec.decodeImageBytes(jpg), _cyrillicPayload);

      await expectLater(
        QrCodec.decodeImageFile(File(p.join(sandbox.path, 'missing.png'))),
        throwsA(isA<FileSystemException>()),
      );
    });

    test('encodePng: валидация аргументов', () {
      expect(() => QrCodec.encodePng(''), throwsArgumentError);
      expect(() => QrCodec.encodePng('x', scale: 0), throwsArgumentError);
      expect(() => QrCodec.encodePng('x', quietZone: -1), throwsArgumentError);
    });

    test('extractText: UTF-8 из byteSegments, Latin-1 и fallback', () {
      final recovered = Result('bad \uFFFD', null, BarcodeFormat.qrCode)
        ..putMetadata(ResultMetadataType.byteSegments, <Int8List>[
          Int8List.fromList(utf8.encode(_cyrillicPayload)),
        ]);
      expect(QrCodec.extractText(recovered), _cyrillicPayload);

      // Склейка нескольких byte-сегментов.
      final multi = Result('AB\uFFFD', null, BarcodeFormat.qrCode)
        ..putMetadata(ResultMetadataType.byteSegments, <Int8List>[
          Int8List.fromList(utf8.encode('AB')),
          Int8List.fromList(utf8.encode('Договор')),
        ]);
      expect(QrCodec.extractText(multi), 'ABДоговор');

      // Текст без U+FFFD возвращается как есть, даже если есть byteSegments.
      final intact = Result('plain', null, BarcodeFormat.qrCode)
        ..putMetadata(ResultMetadataType.byteSegments, <Int8List>[
          Int8List.fromList(utf8.encode('other')),
        ]);
      expect(QrCodec.extractText(intact), 'plain');

      // Невалидный UTF-8 → запасной Latin-1.
      final latinBytes = <int>[0xC3, 0x28, 0xFF];
      final latin = Result('\uFFFD', null, BarcodeFormat.qrCode)
        ..putMetadata(ResultMetadataType.byteSegments, <Int8List>[
          Int8List.fromList(latinBytes),
        ]);
      expect(QrCodec.extractText(latin), latin1.decode(latinBytes));

      // Нет метаданных, пустые сегменты или неожиданный тип → исходный текст.
      final noMeta = Result('x \uFFFD', null, BarcodeFormat.qrCode);
      expect(QrCodec.extractText(noMeta), 'x \uFFFD');

      final empty = Result('x \uFFFD', null, BarcodeFormat.qrCode)
        ..putMetadata(ResultMetadataType.byteSegments, <Int8List>[]);
      expect(QrCodec.extractText(empty), 'x \uFFFD');

      final badValue = Result('x \uFFFD', null, BarcodeFormat.qrCode)
        ..putMetadata(ResultMetadataType.byteSegments, 'not-a-list');
      expect(QrCodec.extractText(badValue), 'x \uFFFD');

      final badSegment = Result('x \uFFFD', null, BarcodeFormat.qrCode)
        ..putMetadata(ResultMetadataType.byteSegments, <Object>['oops']);
      expect(QrCodec.extractText(badSegment), 'x \uFFFD');
    });

    test('buildSeparatorPdf: валидация и корректный PDF', () async {
      await expectLater(
        QrCodec.buildSeparatorPdf(const <String>[]),
        throwsArgumentError,
      );
      await expectLater(
        QrCodec.buildSeparatorPdf(const <String>['']),
        throwsArgumentError,
      );

      final pdf = await QrCodec.buildSeparatorPdf(const <String>[
        _cyrillicPayload,
      ]);
      expect(_looksLikePdf(pdf), isTrue);

      final custom = await QrCodec.buildSeparatorPdf(const <String>[
        _asciiPayload,
      ], title: 'Разделитель документов');
      expect(_looksLikePdf(custom), isTrue);
    });

    test(
      'buildSeparatorPdf → mutool → decode: payloads совпадают',
      () async {
        final payloads = <String>[
          _cyrillicPayload,
          'OF-SEP|DOC|0003|Акт приёмки № 7',
        ];
        final pdf = await QrCodec.buildSeparatorPdf(payloads);
        expect(_looksLikePdf(pdf), isTrue);

        final pdfFile = File(p.join(sandbox.path, 'separators.pdf'));
        await pdfFile.writeAsBytes(pdf, flush: true);

        final draw = await Process.run(mutoolPath!, <String>[
          'draw',
          '-q',
          '-r',
          '150',
          '-o',
          'page-%d.png',
          pdfFile.path,
        ], workingDirectory: sandbox.path);
        expect(draw.exitCode, 0, reason: '${draw.stderr}');

        for (var i = 0; i < payloads.length; i++) {
          final pageFile = File(p.join(sandbox.path, 'page-${i + 1}.png'));
          expect(
            pageFile.existsSync(),
            isTrue,
            reason: 'mutool не отрендерил страницу ${i + 1}',
          );
          expect(await QrCodec.decodeImageFile(pageFile), payloads[i]);
        }
        expect(
          File(p.join(sandbox.path, 'page-${payloads.length + 1}.png'))
              .existsSync(),
          isFalse,
        );
      },
      skip: mutoolPath == null
          ? 'engines/mutool.exe не установлен (движки не загружены)'
          : false,
    );
  });
}
