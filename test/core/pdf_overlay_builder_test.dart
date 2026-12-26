import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/pdf/pdf_overlay_builder.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory sandbox;

  setUpAll(() async {
    PdfFonts.loader = (asset) async {
      final bytes = await File(asset).readAsBytes();
      return ByteData.sublistView(bytes);
    };
    PdfFonts.resetCache();
  });

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('omniforge_overlay_test_');
  });

  tearDown(() async {
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  Future<File> writePdf(String name, Uint8List bytes) async {
    final file = File(p.join(sandbox.path, name));
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  bool looksLikePdf(List<int> bytes) {
    if (bytes.length < 200) return false;
    final head = String.fromCharCodes(bytes.sublist(0, 5));
    final tail = String.fromCharCodes(bytes.sublist(bytes.length - 16));
    return head == '%PDF-' && tail.contains('%%EOF');
  }

  test(
    'blankPdf: A4/Letter, белый/миллиметровка/линейка, несколько страниц',
    () async {
      final white = await PdfOverlayBuilder.blankPdf(
        count: 2,
        background: 'white',
      );
      expect(looksLikePdf(white), isTrue);
      final grid = await PdfOverlayBuilder.blankPdf(
        count: 1,
        background: 'grid',
        pageSize: const PdfSize(612, 792),
      );
      expect(looksLikePdf(grid), isTrue);
      final ruled = await PdfOverlayBuilder.blankPdf(
        count: 1,
        background: 'ruled',
      );
      expect(looksLikePdf(ruled), isTrue);
      await expectLater(
        PdfOverlayBuilder.blankPdf(count: 0),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        PdfOverlayBuilder.blankPdf(background: 'dots'),
        throwsA(isA<ArgumentError>()),
      );

      final mutool = File(p.join('engines', 'mutool.exe'));
      if (mutool.existsSync()) {
        final file = await writePdf('blank.pdf', white);
        final result = await Process.run(mutool.path, <String>[
          'info',
          file.path,
        ]);
        expect(result.exitCode, 0, reason: '${result.stderr}');
        expect('${result.stdout}', contains('Pages: 2'));
        final rendered = File(p.join(sandbox.path, 'grid.png'));
        final gridFile = await writePdf('grid.pdf', grid);
        final draw = await Process.run(mutool.path, <String>[
          'draw',
          '-q',
          '-r',
          '72',
          '-o',
          rendered.path,
          gridFile.path,
        ]);
        expect(draw.exitCode, 0, reason: '${draw.stderr}');
        expect(await rendered.exists(), isTrue);
        expect(await rendered.length(), greaterThan(500));
      }
    },
  );

  test(
    'водяной знак, номера страниц и Бейтс имеют кириллицу и валидный PDF',
    () async {
      final pages = const <PdfSize>[
        PdfSize.a4Portrait,
        PdfSize.a4Landscape,
        PdfSize.a4Portrait,
      ];
      final watermark = await PdfOverlayBuilder.watermarkPdf(
        pages: pages,
        text: 'КОПИЯ · ОБРАЗЕЦ',
        tile: true,
        opacity: 0.25,
      );
      expect(looksLikePdf(watermark), isTrue);
      final numbers = await PdfOverlayBuilder.pageNumbersPdf(
        pages: pages,
        template: 'Страница {page} из {total}',
        startNumber: 2,
      );
      expect(looksLikePdf(numbers), isTrue);
      final bates = await PdfOverlayBuilder.batesPdf(
        pages: pages,
        prefix: 'ДЕЛО-',
        suffix: '-ТОМ1',
        startNumber: 45,
        digits: 6,
        align: PdfHAlign.left,
      );
      expect(looksLikePdf(bates), isTrue);

      final mutool = File(p.join('engines', 'mutool.exe'));
      if (mutool.existsSync()) {
        Future<String> textOf(File pdf, int page) async {
          final res = await Process.run(
            mutool.path,
            <String>['draw', '-q', '-F', 'txt', pdf.path, '$page'],
            stdoutEncoding: utf8,
            stderrEncoding: utf8,
          );
          expect(res.exitCode, 0, reason: '${res.stderr}');
          return '${res.stdout}';
        }

        final watermarkFile = await writePdf('watermark.pdf', watermark);
        expect(await textOf(watermarkFile, 1), contains('КОПИЯ'));
        final numbersFile = await writePdf('numbers.pdf', numbers);
        expect(await textOf(numbersFile, 1), contains('Страница 2 из 4'));
        expect(await textOf(numbersFile, 3), contains('Страница 4 из 4'));
        final batesFile = await writePdf('bates.pdf', bates);
        expect(await textOf(batesFile, 2), contains('ДЕЛО-000046-ТОМ1'));
      }
    },
  );

  test('штамп ЭП: синяя рамка с реквизитами и текстом на странице', () async {
    final stamp = await PdfOverlayBuilder.signatureStampPdf(
      pageSize: PdfSize.a4Portrait,
      placement: const PdfStampPlacement(
        x: 60,
        y: 520,
        width: 300,
        height: 120,
      ),
      lines: const <String>[
        'Владелец: Иванов Иван Иванович',
        'Организация: ООО «Ромашка»',
        'Действителен до: 26.12.2027',
      ],
    );
    expect(looksLikePdf(stamp), isTrue);
    final mutool = File(p.join('engines', 'mutool.exe'));
    if (mutool.existsSync()) {
      final file = await writePdf('stamp.pdf', stamp);
      final res = await Process.run(
        mutool.path,
        <String>['draw', '-q', '-F', 'txt', file.path],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      expect(res.exitCode, 0, reason: '${res.stderr}');
      final text = '${res.stdout}';
      expect(text, contains('Документ подписан электронной подписью'));
      expect(text, contains('Иванов Иван Иванович'));
      expect(text, contains('Ромашка'));
    }
  });

  test('текстовый оверлей и растровые страницы для редакции', () async {
    final overlay = await PdfOverlayBuilder.textOverlayPdf(
      pageSize: PdfSize.a4Portrait,
      texts: const <PdfOverlayText>[
        PdfOverlayText(
          text: 'Значение поля',
          x: 40,
          y: 100,
          width: 200,
          height: 24,
        ),
      ],
    );
    expect(looksLikePdf(overlay), isTrue);

    final image = img.Image(width: 120, height: 160);
    img.fill(image, color: img.ColorRgb8(255, 255, 255));
    final png = Uint8List.fromList(img.encodePng(image));
    final raster = await PdfOverlayBuilder.imagePagesPdf(
      pages: <PdfRasterPage>[
        PdfRasterPage(pngBytes: png, size: PdfSize.a4Portrait),
        PdfRasterPage(pngBytes: png, size: PdfSize.a4Landscape),
      ],
    );
    expect(looksLikePdf(raster), isTrue);
    await expectLater(
      PdfOverlayBuilder.imagePagesPdf(pages: const <PdfRasterPage>[]),
      throwsA(isA<ArgumentError>()),
    );
  });
}
