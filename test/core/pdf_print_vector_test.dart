import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/pdf/pdf_print_vector.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/core/python/python_sidecar.dart';
import 'package:path/path.dart' as p;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

Future<Uint8List> _buildPdf(int pages) async {
  final doc = pw.Document(compress: true);
  final fontBytes = await File('assets/fonts/Roboto-Regular.ttf').readAsBytes();
  final font = pw.Font.ttf(ByteData.sublistView(fontBytes));
  for (var i = 0; i < pages; i++) {
    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        build: (context) => pw.Center(
          child: pw.Text(
            'Page ${i + 1}',
            style: pw.TextStyle(font: font, fontSize: 24),
          ),
        ),
      ),
    );
  }
  return doc.save();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory sandbox;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('omniforge_print_vector_');
  });

  tearDown(() async {
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  group('PdfPrintPlan', () {
    test('валидация N-up и буклета повторяет PdfPrintLayout', () {
      final nUp = PdfPrintPlan.nUp(perSheet: 4);
      expect(nUp.mode, PdfPrintMode.nUp);
      expect(nUp.perSheet, 4);
      expect(nUp.columns, 2);
      expect(nUp.rows, 2);
      expect(nUp.borders, isTrue);
      expect(nUp.sheet.width, closeTo(595.28, 0.001));
      expect(nUp.sheet.height, closeTo(841.89, 0.001));

      final landscape = PdfPrintPlan.nUp(perSheet: 2, landscape: true);
      expect(landscape.columns, 1);
      expect(landscape.rows, 2);
      expect(landscape.sheet.width, closeTo(841.89, 0.001));
      expect(landscape.sheet.height, closeTo(595.28, 0.001));

      expect(
        () => PdfPrintPlan.nUp(perSheet: 3),
        throwsA(isA<ArgumentError>()),
      );
      expect(() => PdfPrintPlan.nUp(dpi: 10), throwsA(isA<ArgumentError>()));
      expect(() => PdfPrintPlan.nUp(gap: -1), throwsA(isA<ArgumentError>()));
      expect(
        () => PdfPrintPlan.nUp(perSheet: 16, dpi: 72, margin: 500),
        throwsA(isA<ArgumentError>()),
      );

      final booklet = PdfPrintPlan.booklet();
      expect(booklet.mode, PdfPrintMode.booklet);
      expect(booklet.sheet.width, closeTo(841.89, 0.001));
      expect(booklet.sheet.height, closeTo(595.28, 0.001));
      expect(
        () => PdfPrintPlan.booklet(dpi: 601),
        throwsA(isA<ArgumentError>()),
      );
    });

    test(
      'недоступный сайдкар: PdfPrintVectorUnavailable и отсутствие файла',
      () async {
        final source = File(p.join(sandbox.path, 'src.pdf'));
        await source.writeAsBytes(await _buildPdf(1));
        final vector = PdfPrintVector(
          sidecar: PythonSidecar(
            executableOverride: 'omniforge-missing-interpreter-xyz',
          ),
        );
        expect(await vector.isAvailable(), isFalse);
        final target = File(p.join(sandbox.path, 'out.pdf'));
        await expectLater(
          vector.render(
            source: source,
            target: target,
            plan: PdfPrintPlan.nUp(perSheet: 4),
            workDir: Directory(p.join(sandbox.path, 'work')),
          ),
          throwsA(isA<PdfPrintVectorUnavailable>()),
        );
        expect(target.existsSync(), isFalse);
        await expectLater(
          vector.inspect(source),
          throwsA(isA<PdfPrintVectorUnavailable>()),
        );
      },
    );

    test('отсутствующий исходник и отмена проверяются до запуска', () async {
      final vector = PdfPrintVector(
        sidecar: PythonSidecar(
          executableOverride: 'omniforge-missing-interpreter-xyz',
        ),
      );
      await expectLater(
        vector.render(
          source: File(p.join(sandbox.path, 'missing.pdf')),
          target: File(p.join(sandbox.path, 'out.pdf')),
          plan: PdfPrintPlan.nUp(perSheet: 4),
        ),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('Исходный PDF не найден'),
          ),
        ),
      );
      final source = File(p.join(sandbox.path, 'cancel.pdf'));
      await source.writeAsBytes(await _buildPdf(1));
      final token = CancellationToken()..cancel('тест отмены');
      await expectLater(
        vector.render(
          source: source,
          target: File(p.join(sandbox.path, 'cancel_out.pdf')),
          plan: PdfPrintPlan.nUp(perSheet: 4),
          cancel: token,
        ),
        throwsA(isA<CancelledException>()),
      );
    });
  });

  group('PdfPrintVector.render', () {
    test(
      'N-up 2×2: 5 страниц → 2 листа A4, текст и векторы сохранены',
      () async {
        final vector = PdfPrintVector();
        if (!await vector.isAvailable()) {
          markTestSkipped('Сайдкар векторной печати (PyMuPDF) недоступен');
          return;
        }
        final source = File(p.join(sandbox.path, 'five.pdf'));
        final sourceBytes = await _buildPdf(5);
        await source.writeAsBytes(sourceBytes, flush: true);
        final target = File(p.join(sandbox.path, 'out', 'nup.pdf'));
        final ok = await vector.render(
          source: source,
          target: target,
          plan: PdfPrintPlan.nUp(perSheet: 4, landscape: false),
          workDir: Directory(p.join(sandbox.path, 'work_nup')),
        );
        expect(ok, isTrue);
        expect(target.existsSync(), isTrue);
        expect(await target.length(), greaterThan(1000));
        expect(await source.readAsBytes(), sourceBytes);

        final inspection = await vector.inspect(target);
        expect(inspection.pages, 2);
        expect(inspection.pageList, hasLength(2));
        for (final page in inspection.pageList) {
          expect(page.width, closeTo(595.28, 0.1));
          expect(page.height, closeTo(841.89, 0.1));
          expect(
            page.images,
            0,
            reason: 'векторный N-up не должен растеризовать',
          );
          expect(page.drawings, greaterThanOrEqualTo(1));
        }
        final firstText = inspection.pageList[0].text;
        for (final page in <int>[1, 2, 3, 4]) {
          expect(firstText, contains('Page $page'));
        }
        expect(firstText, isNot(contains('Page 5')));
        final secondText = inspection.pageList[1].text;
        expect(secondText, contains('Page 5'));
        for (final page in <int>[1, 2, 3, 4]) {
          expect(secondText, isNot(contains('Page $page')));
        }
      },
    );

    test('N-up 2 на альбомном листе: 5 страниц → 3 листа', () async {
      final vector = PdfPrintVector();
      if (!await vector.isAvailable()) {
        markTestSkipped('Сайдкар векторной печати (PyMuPDF) недоступен');
        return;
      }
      final source = File(p.join(sandbox.path, 'five_wide.pdf'));
      await source.writeAsBytes(await _buildPdf(5), flush: true);
      final target = File(p.join(sandbox.path, 'nup_wide.pdf'));
      final ok = await vector.render(
        source: source,
        target: target,
        plan: PdfPrintPlan.nUp(perSheet: 2, landscape: true, borders: false),
      );
      expect(ok, isTrue);
      final inspection = await vector.inspect(target);
      expect(inspection.pages, 3);
      for (final page in inspection.pageList) {
        expect(page.width, closeTo(841.89, 0.1));
        expect(page.height, closeTo(595.28, 0.1));
        expect(page.images, 0);
        expect(page.drawings, 0, reason: 'рамки отключены');
      }
      expect(inspection.pageList[0].text, contains('Page 1'));
      expect(inspection.pageList[0].text, contains('Page 2'));
      expect(inspection.pageList[2].text, contains('Page 5'));
    });

    test(
      'буклет: 5 страниц → 2 листа / 4 стороны, порядок спуска полос',
      () async {
        final vector = PdfPrintVector();
        if (!await vector.isAvailable()) {
          markTestSkipped('Сайдкар векторной печати (PyMuPDF) недоступен');
          return;
        }
        final source = File(p.join(sandbox.path, 'book_source.pdf'));
        await source.writeAsBytes(await _buildPdf(5), flush: true);
        final target = File(p.join(sandbox.path, 'booklet.pdf'));
        final ok = await vector.render(
          source: source,
          target: target,
          plan: PdfPrintPlan.booklet(),
        );
        expect(ok, isTrue);
        final inspection = await vector.inspect(target);
        expect(inspection.pages, 4);
        for (final page in inspection.pageList) {
          expect(page.width, closeTo(841.89, 0.1));
          expect(page.height, closeTo(595.28, 0.1));
          expect(page.images, 0);
          expect(page.drawings, greaterThanOrEqualTo(1));
        }
        expect(inspection.pageList[0].text, contains('Page 1'));
        expect(inspection.pageList[1].text, contains('Page 2'));
        expect(inspection.pageList[2].text, contains('Page 3'));
        expect(inspection.pageList[3].text, contains('Page 4'));
        expect(inspection.pageList[3].text, contains('Page 5'));
      },
    );
  });
}
