import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_zxing/core.dart' as zxing;
import 'package:image/image.dart' as img;
import 'package:omniforge/core/qr/barcode_codec.dart';
import 'package:omniforge/core/qr/qr_codec.dart';
import 'package:path/path.dart' as p;

Uint8List _renderSymbolPng(
  zxing.BarcodeSymbol symbol, {
  int matrixModuleSize = 4,
}) {
  final bool linear = symbol.format.isLinear;
  final int moduleX = linear ? 3 : matrixModuleSize;
  final int moduleY = linear
      ? math.max(3, (80 / math.max(1, symbol.height)).ceil())
      : matrixModuleSize;
  final int marginX = math.max(symbol.quietZone, 2) * moduleX + moduleX * 2;
  final int marginY = 16;
  final int width = symbol.width * moduleX + marginX * 2;
  final int height = symbol.height * moduleY + marginY * 2;
  final image = img.Image(width: width, height: height, numChannels: 3);
  img.fill(image, color: img.ColorRgb8(255, 255, 255));
  final black = img.ColorRgb8(0, 0, 0);
  for (var y = 0; y < symbol.height; y++) {
    for (var x = 0; x < symbol.width; x++) {
      if (!symbol.isDark(x, y)) continue;
      img.fillRect(
        image,
        x1: marginX + x * moduleX,
        y1: marginY + y * moduleY,
        x2: marginX + (x + 1) * moduleX - 1,
        y2: marginY + (y + 1) * moduleY - 1,
        color: black,
      );
    }
  }
  return img.encodePng(image);
}

Future<Uint8List> _encodeBarcodePng(
  zxing.BarcodeFormat format,
  String payload, {
  bool showText = false,
}) async {
  final writer = zxing.BarcodeWriter(format, showText: showText);
  final symbol = await writer.encode(payload);
  return _renderSymbolPng(symbol);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('каталог форматов', () {
    test('≥ 19 поддерживаемых форматов, только читаемые canRead', () {
      expect(BarcodeCodec.supportedFormats.length, greaterThanOrEqualTo(19));
      final ids = BarcodeCodec.supportedFormats
          .map((info) => info.id)
          .toList(growable: false);
      expect(
        ids,
        containsAll(<String>[
          'qrCode',
          'microQrCode',
          'aztec',
          'dataMatrix',
          'pdf417',
          'maxiCode',
          'code128',
          'code39',
          'code93',
          'codabar',
          'itf',
          'ean13',
          'ean8',
          'upcA',
          'upcE',
          'dataBar',
          'dataBarExpanded',
          'dxFilmEdge',
        ]),
      );
      expect(ids.toSet().length, ids.length, reason: 'id уникальны');
      for (final info in BarcodeCodec.supportedFormats) {
        expect(info.labelEn.trim(), isNotEmpty);
        final format = zxing.BarcodeFormat.values.firstWhere(
          (value) => value.name == info.id,
          orElse: () => fail('Нет формата ${info.id} в flutter_zxing'),
        );
        expect(
          format.canRead,
          isTrue,
          reason: 'Формат ${info.id} должен быть читаемым',
        );
      }
    });

    test('parseFormatsOption: строка, список, JSON, пустые и ошибки', () {
      expect(BarcodeCodec.parseFormatsOption(null), isNull);
      expect(BarcodeCodec.parseFormatsOption('  '), isNull);
      expect(BarcodeCodec.parseFormatsOption('qrCode, ean13'), <String>{
        'qrCode',
        'ean13',
      });
      expect(
        BarcodeCodec.parseFormatsOption('QR Code; EAN-13; qr_code'),
        <String>{'qrCode', 'ean13'},
      );
      expect(
        BarcodeCodec.parseFormatsOption(<String>['QR Code', 'EAN-13']),
        <String>{'qrCode', 'ean13'},
      );
      expect(BarcodeCodec.parseFormatsOption('["qrCode", "ean13"]'), <String>{
        'qrCode',
        'ean13',
      });
      expect(
        () => BarcodeCodec.parseFormatsOption(<Object?>['qrCode', 'bogus']),
        throwsA(
          isA<BarcodeDecodeException>()
              .having((e) => e.message, 'message', contains('bogus'))
              .having((e) => e.message, 'message', contains('qrCode')),
        ),
      );
      expect(
        () => BarcodeCodec.parseFormatsOption(' , , '),
        throwsA(isA<BarcodeDecodeException>()),
      );
      expect(
        () => BarcodeCodec.parseFormatsOption(42),
        throwsA(isA<BarcodeDecodeException>()),
      );
    });
  });

  group('BarcodeCodec.decodeAll', () {
    test(
      'QR Code: генерация BarcodeWriter → декодирование, точки и байты',
      () async {
        const payload = 'OmniForge QR 2027';
        final png = await _encodeBarcodePng(
          zxing.BarcodeFormat.qrCode,
          payload,
        );
        final codes = await BarcodeCodec.decodeAll(png);
        expect(codes, hasLength(1));
        final code = codes.single;
        expect(code.text, payload);
        expect(code.formatId, 'qrCode');
        expect(code.formatLabel, 'QR Code');
        expect(code.bytes, isNotEmpty);
        expect(code.points, isNotNull);
        expect(code.points, hasLength(4));
        for (final point in code.points!) {
          expect(point.$1.isFinite, isTrue);
          expect(point.$2.isFinite, isTrue);
        }
        final json = code.toJobJson();
        expect(json['text'], payload);
        expect(json['format'], 'qrCode');
        expect(json['points'], hasLength(4));
      },
    );

    test(
      'QR Code: кириллица из QrCodec.encodePng декодируется без U+FFFD',
      () async {
        const payload = 'Договор поставки № 42';
        final png = QrCodec.encodePng(payload, scale: 8);
        final codes = await BarcodeCodec.decodeAll(png);
        expect(codes, hasLength(1));
        expect(codes.single.text, payload);
        expect(codes.single.formatId, 'qrCode');
      },
    );

    test('Code 128: генерация и декодирование', () async {
      const payload = 'CODE128-2027-ABC';
      final png = await _encodeBarcodePng(zxing.BarcodeFormat.code128, payload);
      final codes = await BarcodeCodec.decodeAll(png);
      expect(codes, hasLength(1));
      expect(codes.single.text, payload);
      expect(codes.single.formatId, 'code128');
    });

    test('EAN-13: генерация и декодирование', () async {
      const payload = '9501101530003';
      final png = await _encodeBarcodePng(zxing.BarcodeFormat.ean13, payload);
      final codes = await BarcodeCodec.decodeAll(png);
      expect(codes, hasLength(1));
      expect(codes.single.text, payload);
      expect(codes.single.formatId, 'ean13');
    });

    test('Data Matrix: генерация и декодирование', () async {
      const payload = 'DM-42-OK';
      final png = await _encodeBarcodePng(
        zxing.BarcodeFormat.dataMatrix,
        payload,
      );
      final codes = await BarcodeCodec.decodeAll(png);
      expect(codes, hasLength(1));
      expect(codes.single.text, payload);
      expect(codes.single.formatId, 'dataMatrix');
    });

    test(
      'фильтр форматов: совпадение, несовпадение и неизвестный формат',
      () async {
        const payload = 'FILTER-QR';
        final png = await _encodeBarcodePng(
          zxing.BarcodeFormat.qrCode,
          payload,
        );
        final filtered = await BarcodeCodec.decodeAll(
          png,
          formats: <String>{'qrCode'},
        );
        expect(filtered.map((code) => code.text), <String>[payload]);

        final aliasFiltered = await BarcodeCodec.decodeAll(
          png,
          formats: <String>{'QR Code'},
        );
        expect(aliasFiltered.map((code) => code.text), <String>[payload]);

        final wrong = await BarcodeCodec.decodeAll(
          png,
          formats: <String>{'ean13'},
        );
        expect(wrong, isEmpty);

        expect(
          () => BarcodeCodec.decodeAll(png, formats: <String>{'nope'}),
          throwsA(
            isA<BarcodeDecodeException>().having(
              (error) => error.message,
              'message',
              contains('Неизвестный формат'),
            ),
          ),
        );
      },
    );

    test('несколько кодов в одном изображении', () async {
      final qrPng = await _encodeBarcodePng(
        zxing.BarcodeFormat.qrCode,
        'MULTI-QR',
      );
      final codePng = await _encodeBarcodePng(
        zxing.BarcodeFormat.code128,
        'MULTI-128',
      );
      final qr = img.decodeImage(qrPng)!;
      final code = img.decodeImage(codePng)!;
      final width = math.max(qr.width, code.width) + 40;
      final height = qr.height + code.height + 80;
      final canvas = img.Image(width: width, height: height, numChannels: 3);
      img.fill(canvas, color: img.ColorRgb8(255, 255, 255));
      img.compositeImage(canvas, qr, dstX: 20, dstY: 20);
      img.compositeImage(canvas, code, dstX: 20, dstY: qr.height + 50);
      final codes = await BarcodeCodec.decodeAll(img.encodePng(canvas));
      final texts = codes.map((barcode) => barcode.text).toSet();
      expect(texts, containsAll(<String>['MULTI-QR', 'MULTI-128']));
      final formats = codes.map((barcode) => barcode.formatId).toSet();
      expect(formats, containsAll(<String>['qrCode', 'code128']));
    });

    test(
      'пустой буфер, мусор и превышение лимита 64 МБ — понятные ошибки',
      () async {
        expect(
          () => BarcodeCodec.decodeAll(Uint8List(0)),
          throwsA(
            isA<BarcodeDecodeException>().having(
              (error) => error.message,
              'message',
              contains('пуст'),
            ),
          ),
        );
        expect(
          () =>
              BarcodeCodec.decodeAll(Uint8List.fromList(<int>[1, 2, 3, 4, 5])),
          throwsA(
            isA<BarcodeDecodeException>().having(
              (error) => error.message,
              'message',
              contains('декодировать'),
            ),
          ),
        );
        expect(
          () =>
              BarcodeCodec.decodeAll(Uint8List(BarcodeCodec.maxImageBytes + 1)),
          throwsA(
            isA<BarcodeDecodeException>().having(
              (error) => error.message,
              'message',
              contains('64 МБ'),
            ),
          ),
        );
        final png = await _encodeBarcodePng(
          zxing.BarcodeFormat.qrCode,
          'LIMIT',
        );
        expect(
          () => BarcodeCodec.decodeAll(png, maxBarcodes: 0),
          throwsA(isA<BarcodeDecodeException>()),
        );
      },
    );
  });

  group('BarcodeCodec.decodeFile', () {
    late Directory sandbox;

    setUp(() async {
      sandbox = await Directory.systemTemp.createTemp(
        'omniforge_barcode_test_',
      );
    });

    tearDown(() async {
      if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
    });

    test('читает файл изображения и возвращает коды', () async {
      final png = await _encodeBarcodePng(
        zxing.BarcodeFormat.qrCode,
        'FILE-QR',
      );
      final file = File(p.join(sandbox.path, 'code.png'));
      await file.writeAsBytes(png, flush: true);
      final codes = await BarcodeCodec.decodeFile(file);
      expect(codes, hasLength(1));
      expect(codes.single.text, 'FILE-QR');
      expect(codes.single.formatId, 'qrCode');
    });

    test(
      'отсутствующий файл, каталог и пустой файл — понятные ошибки',
      () async {
        final missing = File(p.join(sandbox.path, 'missing.png'));
        await expectLater(
          BarcodeCodec.decodeFile(missing),
          throwsA(
            isA<BarcodeDecodeException>().having(
              (error) => error.message,
              'message',
              contains('не найден'),
            ),
          ),
        );
        final dirPath = p.join(sandbox.path, 'folder.png');
        await Directory(dirPath).create();
        await expectLater(
          BarcodeCodec.decodeFile(File(dirPath)),
          throwsA(
            isA<BarcodeDecodeException>().having(
              (error) => error.message,
              'message',
              contains('каталог'),
            ),
          ),
        );
        final empty = File(p.join(sandbox.path, 'empty.png'));
        await empty.writeAsBytes(<int>[], flush: true);
        await expectLater(
          BarcodeCodec.decodeFile(empty),
          throwsA(
            isA<BarcodeDecodeException>().having(
              (error) => error.message,
              'message',
              contains('пуст'),
            ),
          ),
        );
      },
    );
  });
}
