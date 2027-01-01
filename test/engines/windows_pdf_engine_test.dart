import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/pdf/pdf_overlay_builder.dart';
import 'package:omniforge/engines/pdf/pdf_engine.dart';
import 'package:omniforge/engines/pdf/windows_pdf_engine.dart';
import 'package:omniforge/engines/sidecar/sidecar_paths.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final paths = SidecarPaths.locate();
  final engine = WindowsPdfEngine(paths: paths);
  final available = Platform.isWindows && engine.isInstalled;
  const qpdf = 'engines/qpdf.exe';
  const mutool = 'engines/mutool.exe';

  setUpAll(() {
    PdfFonts.loader = (asset) async =>
        ByteData.sublistView(await File(asset).readAsBytes());
    PdfFonts.resetCache();
  });

  late Directory sandbox;

  Future<File> fixture(String relative, [String? name]) async {
    final source = File(relative);
    final target = File(p.join(sandbox.path, name ?? p.basename(relative)));
    await source.copy(target.path);
    return target;
  }

  Future<String> text(File file, {int? page}) async {
    final result = await engine.extractText(file, pageIndex: page);
    return result;
  }

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('omniforge_pdf_engine_');
  });

  tearDown(() async {
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  group('WindowsPdfEngine (mutool + qpdf)', () {
    test('probe сообщает версии MuPDF и QPDF', () async {
      final health = await engine.probe();
      expect(health.available, isTrue, reason: health.message);
      expect(health.version, contains('MuPDF'));
      expect(health.version, contains('QPDF'));
      expect(engine.isInstalled, isTrue);
    }, skip: available ? false : 'PDF-движки не установлены');

    test(
      'info, геометрия страниц, рендер PNG, текст и структура stext',
      () async {
        final pdf = await fixture('test/fixtures/pdf/test-3page.pdf');
        final info = await engine.info(pdf);
        expect(info.pageCount, 3);
        expect(info.encrypted, isFalse);
        expect(info.version, '1.3');
        expect(info.fileSize, greaterThan(1000));

        final geometries = await engine.pageGeometries(pdf);
        expect(geometries, hasLength(3));
        expect(geometries.first.width, closeTo(419.53, 0.1));
        expect(geometries.first.height, closeTo(595.28, 0.1));
        expect(geometries.first.rotation, 0);

        final png = File(p.join(sandbox.path, 'page1.png'));
        await engine.renderPage(pdf, 0, png, dpi: 72);
        expect(await png.exists(), isTrue);
        final decoded = img.decodePng(await png.readAsBytes());
        expect(decoded, isNotNull);
        expect(decoded!.width, closeTo(420, 2));
        expect(decoded.height, closeTo(595, 2));

        final allText = await text(pdf);
        expect(allText, contains('Page 1'));
        expect(allText, contains('Page 3'));
        final page2 = await text(pdf, page: 1);
        expect(page2, contains('Page 2'));
        expect(page2, isNot(contains('Page 3')));

        final structured = await engine.extractStructured(pdf);
        expect(structured.pages, hasLength(3));
        final firstLines = structured.pages.first.lines;
        expect(firstLines, isNotEmpty);
        expect(firstLines.any((line) => line.text.contains('Page 1')), isTrue);
        expect(firstLines.first.pageIndex, 0);
        expect(firstLines.first.width, greaterThan(0));
        expect(firstLines.first.height, greaterThan(0));
      },
      skip: available ? false : 'PDF-движки не установлены',
    );

    test(
      'merge и extractPages: порядок, дубликаты, ошибки пустого входа',
      () async {
        final a = await fixture('test/fixtures/pdf/test-3page.pdf', 'a.pdf');
        final b = await fixture('test/fixtures/pdf/multipage-6.pdf', 'b.pdf');
        final merged = File(p.join(sandbox.path, 'merged.pdf'));
        await engine.merge(<File>[a, b], merged);
        expect((await engine.info(merged)).pageCount, 9);
        expect(await engine.validate(merged), isTrue);

        final selected = File(p.join(sandbox.path, 'selected.pdf'));
        await engine.extractPages(a, <int>[2, 0], selected);
        expect((await engine.info(selected)).pageCount, 2);
        final selectedText = await text(selected);
        expect(selectedText, contains('Page 3'));
        expect(
          selectedText.indexOf('Page 3'),
          lessThan(selectedText.indexOf('Page 1')),
        );

        final duplicate = File(p.join(sandbox.path, 'dup.pdf'));
        await engine.extractPages(a, <int>[0, 0, 1], duplicate);
        expect((await engine.info(duplicate)).pageCount, 3);

        await expectLater(
          engine.merge(const <File>[], merged),
          throwsA(isA<EngineException>()),
        );
        await expectLater(
          engine.extractPages(a, const <int>[], selected),
          throwsA(isA<EngineException>()),
        );
      },
      skip: available ? false : 'PDF-движки не установлены',
    );

    test('overlay: водяной знак и постраничные номера на всех страницах', () async {
      final base = await fixture('test/fixtures/pdf/test-3page.pdf');
      final sizes = const <PdfSize>[
        PdfSize(419.53, 595.28),
        PdfSize(419.53, 595.28),
        PdfSize(419.53, 595.28),
      ];
      final watermarkFile = File(p.join(sandbox.path, 'watermark.pdf'));
      await watermarkFile.writeAsBytes(
        await PdfOverlayBuilder.watermarkPdf(
          pages: sizes,
          text: 'КОПИЯ',
          opacity: 0.2,
          fontSize: 60,
          angleDegrees: 0,
        ),
      );
      final stamped = File(p.join(sandbox.path, 'stamped.pdf'));
      await engine.overlay(base, watermarkFile, stamped);
      expect(await engine.validate(stamped), isTrue);
      for (var i = 0; i < 3; i++) {
        final pageText = await text(stamped, page: i);
        expect(pageText, contains('КОПИЯ'), reason: 'страница ${i + 1}');
        expect(pageText, contains('Page ${i + 1}'));
      }

      final numbers = await PdfOverlayBuilder.pageNumbersPdf(
        pages: sizes,
        template: 'Стр. {page} из {total}',
      );
      final numbersFile = File(p.join(sandbox.path, 'numbers.pdf'));
      await numbersFile.writeAsBytes(numbers);
      final numbered = File(p.join(sandbox.path, 'numbered.pdf'));
      await engine.overlay(base, numbersFile, numbered);
      expect(await text(numbered, page: 0), contains('Стр. 1 из 3'));
      expect(await text(numbered, page: 2), contains('Стр. 3 из 3'));

      // Многостраничный оверлей: страницы накладываются по порядку и циклично.
      final twoPages = File(p.join(sandbox.path, 'two_overlay.pdf'));
      final pageA = File(p.join(sandbox.path, 'ov_a.pdf'));
      final pageB = File(p.join(sandbox.path, 'ov_b.pdf'));
      await pageA.writeAsBytes(
        await PdfOverlayBuilder.textOverlayPdf(
          pageSize: sizes[0],
          texts: const <PdfOverlayText>[
            PdfOverlayText(
              text: 'ОВЕРЛЕЙ-A',
              x: 40,
              y: 40,
              width: 200,
              height: 20,
              fontSize: 12,
            ),
          ],
        ),
      );
      await pageB.writeAsBytes(
        await PdfOverlayBuilder.textOverlayPdf(
          pageSize: sizes[0],
          texts: const <PdfOverlayText>[
            PdfOverlayText(
              text: 'ОВЕРЛЕЙ-B',
              x: 40,
              y: 40,
              width: 200,
              height: 20,
              fontSize: 12,
            ),
          ],
        ),
      );
      await engine.merge(<File>[pageA, pageB], twoPages);
      final multi = File(p.join(sandbox.path, 'multi_overlay.pdf'));
      await engine.overlay(base, twoPages, multi);
      expect(await engine.validate(multi), isTrue);
      expect(await text(multi, page: 0), contains('ОВЕРЛЕЙ-A'));
      expect(await text(multi, page: 1), contains('ОВЕРЛЕЙ-B'));
      expect(await text(multi, page: 2), contains('ОВЕРЛЕЙ-A'));
      expect(await text(multi, page: 1), isNot(contains('ОВЕРЛЕЙ-A')));

      // Наложение только на выбранную страницу (pageB — одностраничный оверлей).
      final selective = File(p.join(sandbox.path, 'selective_overlay.pdf'));
      await engine.overlay(base, pageB, selective, fromPage: 1, toPage: 1);
      expect(await text(selective, page: 0), isNot(contains('ОВЕРЛЕЙ-B')));
      expect(await text(selective, page: 1), contains('ОВЕРЛЕЙ-B'));
      expect(await text(selective, page: 2), isNot(contains('ОВЕРЛЕЙ-B')));
      expect(await text(selective, page: 1), contains('Page 2'));
    }, skip: available ? false : 'PDF-движки не установлены');

    test(
      'шифрование AES-256 с правами, расшифровка и неверный пароль',
      () async {
        final clear = await fixture('test/fixtures/pdf/test-3page.pdf');
        final encrypted = File(p.join(sandbox.path, 'encrypted.pdf'));
        await engine.encrypt(
          clear,
          encrypted,
          const PdfEncryptOptions(
            userPassword: 'user123',
            ownerPassword: 'owner456',
            permissions: PdfPermissions.viewOnly(),
          ),
        );
        expect(await encrypted.exists(), isTrue);
        final encInfo = await engine.info(encrypted, password: 'user123');
        expect(encInfo.encrypted, isTrue);
        expect(encInfo.pageCount, 3);
        await expectLater(
          engine.info(encrypted),
          throwsA(isA<EngineException>()),
        );
        final encText = await engine.extractText(
          encrypted,
          password: 'user123',
          pageIndex: 0,
        );
        expect(encText, contains('Page 1'));

        final show = await Process.run(
          qpdf,
          <String>['--password=user123', '--show-encryption', encrypted.path],
          stdoutEncoding: utf8,
          stderrEncoding: utf8,
        );
        expect(show.exitCode, 0);
        final showText = '${show.stdout}\n${show.stderr}';
        expect(showText, contains('AESv3'));
        expect(showText, contains('extract for any purpose: not allowed'));
        expect(showText, contains('print low resolution: not allowed'));

        final decrypted = File(p.join(sandbox.path, 'decrypted.pdf'));
        await engine.decrypt(encrypted, decrypted, password: 'user123');
        final decInfo = await engine.info(decrypted);
        expect(decInfo.encrypted, isFalse);
        expect(decInfo.pageCount, 3);
        expect(
          await engine.extractText(decrypted, pageIndex: 0),
          contains('Page 1'),
        );

        final wrong = File(p.join(sandbox.path, 'wrong.pdf'));
        await expectLater(
          engine.decrypt(encrypted, wrong, password: 'bad-password'),
          throwsA(isA<EngineException>()),
        );
      },
      skip: available ? false : 'PDF-движки не установлены',
    );

    test(
      'repair восстанавливает XRef, но отклоняет не-PDF, не трогая исходник',
      () async {
        final original = await fixture('test/fixtures/pdf/test-3page.pdf');
        final bytes = await original.readAsBytes();
        final textBytes = latin1.decode(bytes);
        final index = textBytes.lastIndexOf('startxref');
        expect(index, greaterThan(0));
        final digitStart = textBytes.indexOf('\n', index) + 1;
        final digitEnd = textBytes.indexOf('\n', digitStart);
        final broken = StringBuffer(textBytes.substring(0, digitStart))
          ..write('999999')
          ..write(textBytes.substring(digitEnd));
        final damaged = File(p.join(sandbox.path, 'damaged.pdf'));
        await damaged.writeAsBytes(latin1.encode(broken.toString()));
        final damagedBytes = await damaged.readAsBytes();

        final repaired = File(p.join(sandbox.path, 'repaired.pdf'));
        await engine.repair(damaged, repaired);
        expect(await repaired.exists(), isTrue);
        expect(await engine.validate(repaired), isTrue);
        expect((await engine.info(repaired)).pageCount, 3);
        expect(await damaged.readAsBytes(), damagedBytes);

        final garbage = await fixture('test/fixtures/pdf/garbage.pdf');
        final failed = File(p.join(sandbox.path, 'failed.pdf'));
        await expectLater(
          engine.repair(garbage, failed),
          throwsA(isA<EngineException>()),
        );
      },
      skip: available ? false : 'PDF-движки не установлены',
    );

    test('сжатие пресетами Screen/Office/Print и до целевого веса', () async {
      final scan = await fixture('test/fixtures/pdf/ocr-scanned.pdf');
      final originalBytes = await scan.length();
      final screen = File(p.join(sandbox.path, 'screen.pdf'));
      final screenResult = await engine.compress(
        scan,
        screen,
        const PdfCompressOptions(preset: PdfCompressionPreset.screen),
      );
      expect(screenResult.outputBytes, lessThan(originalBytes * 0.7));
      expect(screenResult.outputBytes, lessThan(screenResult.originalBytes));
      expect(await engine.validate(screen), isTrue);

      final screenText = await text(screen);
      expect(screenText, isNotEmpty);

      final office = File(p.join(sandbox.path, 'office.pdf'));
      final officeResult = await engine.compress(
        scan,
        office,
        const PdfCompressOptions(preset: PdfCompressionPreset.office),
      );
      expect(officeResult.outputBytes, lessThan(originalBytes * 0.8));
      expect(await engine.validate(office), isTrue);

      final print = File(p.join(sandbox.path, 'print.pdf'));
      final printResult = await engine.compress(
        scan,
        print,
        const PdfCompressOptions(preset: PdfCompressionPreset.print),
      );
      expect(printResult.outputBytes, lessThan(originalBytes));
      expect(await engine.validate(print), isTrue);

      final targetBytes = 220 * 1024;
      final target = File(p.join(sandbox.path, 'target.pdf'));
      final progress = <double>[];
      final targetResult = await engine.compress(
        scan,
        target,
        PdfCompressOptions(
          preset: PdfCompressionPreset.office,
          targetBytes: targetBytes,
        ),
        onProgress: (fraction, stage) => progress.add(fraction),
      );
      expect(targetResult.outputBytes, lessThanOrEqualTo(targetBytes));
      expect(await target.length(), targetResult.outputBytes);
      expect(targetResult.attempts, greaterThan(1));
      expect(await engine.validate(target), isTrue);
      expect(progress, isNotEmpty);

      final impossible = File(p.join(sandbox.path, 'impossible.pdf'));
      await expectLater(
        engine.compress(
          scan,
          impossible,
          const PdfCompressOptions(targetBytes: 1500),
        ),
        throwsA(isA<EngineException>()),
      );
    }, skip: available ? false : 'PDF-движки не установлены');

    test('applyPagePlan: перестановка/удаление, поворот, обрезка, A4, пустые листы', () async {
      final source = await fixture('test/fixtures/pdf/mushroom-life.pdf');
      final originalInfo = await engine.info(source);
      expect(originalInfo.pageCount, 4);
      final originalPage0Text = await text(source, page: 2);

      final target = File(p.join(sandbox.path, 'plan.pdf'));
      final progress = <double>[];
      await engine.applyPagePlan(source, target, const <PdfPagePlanItem>[
        PdfPagePlanItem.source(2, rotation: 90),
        PdfPagePlanItem.blank(
          size: PdfTargetSize(595.28, 841.89),
          background: PdfBackgroundStyle.grid,
        ),
        PdfPagePlanItem.source(
          0,
          crop: PdfMargins(left: 36, top: 36, right: 36, bottom: 36),
        ),
        PdfPagePlanItem.source(1, normalize: PdfTargetSize.a4Portrait),
      ], onProgress: (fraction, stage) => progress.add(fraction));
      final geometries = await engine.pageGeometries(target);
      expect(geometries, hasLength(4));
      // Стр. 1: исходная 3-я, повёрнутая на 90°.
      expect(geometries[0].rotation, 90);
      expect(geometries[0].width, closeTo(792, 0.5));
      expect(geometries[0].height, closeTo(612, 0.5));
      // Стр. 2: пустая A4 с сеткой.
      expect(geometries[1].width, closeTo(595.28, 0.2));
      expect(geometries[1].height, closeTo(841.89, 0.2));
      expect((await text(target, page: 1)).trim(), isEmpty);
      // Стр. 3: исходная 1-я, обрезанная на 36 pt с каждой стороны (Letter 612x792).
      expect(geometries[2].width, closeTo(540, 0.5));
      expect(geometries[2].height, closeTo(720, 0.5));
      // Стр. 4: исходная 2-я, нормализованная в A4 портрет с поворотом 0.
      expect(geometries[3].width, closeTo(595.28, 0.2));
      expect(geometries[3].height, closeTo(841.89, 0.2));
      expect(geometries[3].rotation, 0);
      expect(originalPage0Text.trim(), isNotEmpty);
      expect(await text(target, page: 3), contains('secretes enzymes'));
      expect(await engine.validate(target), isTrue);
      expect(progress, isNotEmpty);

      final autoTrimmed = File(p.join(sandbox.path, 'autotrim.pdf'));
      final page = await fixture(
        'test/fixtures/pdf/test-3page.pdf',
        'autotrim_src.pdf',
      );
      final before = await engine.pageGeometries(page);
      await engine.applyPagePlan(page, autoTrimmed, const <PdfPagePlanItem>[
        PdfPagePlanItem.source(0, autoTrim: true),
      ]);
      final after = await engine.pageGeometries(autoTrimmed);
      expect(after.first.width, lessThan(before.first.width));
      expect(after.first.height, lessThan(before.first.height));
      expect(await text(autoTrimmed), contains('Page 1'));
    }, skip: available ? false : 'PDF-движки не установлены');

    test('redact: необратимо удаляет текст страницы, сохраняет остальные и метаданные чисты', () async {
      final source = await fixture('test/fixtures/pdf/mushroom-life.pdf');
      final structured = await engine.extractStructured(source);
      final titleLine = structured.pages.first.lines.firstWhere(
        (line) => line.text.contains('Lifecycle'),
      );
      final pageGeom = (await engine.pageGeometries(source)).first;
      final rect = PdfRedactionRegion(
        pageIndex: 0,
        left: (titleLine.x - 4) / pageGeom.width,
        top: (titleLine.y - 4) / pageGeom.height,
        right: (titleLine.x + titleLine.width + 4) / pageGeom.width,
        bottom: (titleLine.y + titleLine.height + 4) / pageGeom.height,
      ).normalized();
      final target = File(p.join(sandbox.path, 'redacted.pdf'));
      await engine.redact(source, target, <PdfRedactionRegion>[rect]);
      expect(await engine.validate(target), isTrue);
      final redactedPage0 = await text(target, page: 0);
      expect(redactedPage0, isNot(contains('Lifecycle')));
      expect(redactedPage0, contains('Introduction'));
      expect(redactedPage0, contains('Mushrooms represent'));
      expect(await text(target, page: 1), contains('secretes enzymes'));
      expect((await engine.info(target)).metadata, isEmpty);

      final png = File(p.join(sandbox.path, 'redacted.png'));
      await engine.renderPage(target, 0, png, dpi: 72);
      final image = img.decodePng(await png.readAsBytes())!;
      final cx = ((rect.left + rect.right) / 2 * image.width).round();
      final cy = ((rect.top + rect.bottom) / 2 * image.height).round();
      final pixel = image.getPixel(
        cx.clamp(0, image.width - 1),
        cy.clamp(0, image.height - 1),
      );
      expect((pixel.r + pixel.g + pixel.b) / 3, lessThan(80));
    }, skip: available ? false : 'PDF-движки не установлены');

    test(
      'redact на повёрнутой странице: координаты отображаемой страницы',
      () async {
        final base = await fixture('test/fixtures/pdf/test-3page.pdf');
        final rotated = File(p.join(sandbox.path, 'rotated.pdf'));
        await engine.applyPagePlan(base, rotated, const <PdfPagePlanItem>[
          PdfPagePlanItem.source(0, rotation: 90),
        ]);
        final geom = (await engine.pageGeometries(rotated)).first;
        expect(geom.rotation, 90);
        expect(geom.width, closeTo(595.28, 0.5));
        expect(geom.height, closeTo(419.53, 0.5));
        final line = (await engine.extractStructured(rotated)).pages.first.lines
            .firstWhere((item) => item.text.contains('Page 1'));
        expect(line.width, lessThan(line.height), reason: 'текст вертикальный');
        final target = File(p.join(sandbox.path, 'rotated_redacted.pdf'));
        await engine.redact(rotated, target, <PdfRedactionRegion>[
          PdfRedactionRegion(
            pageIndex: 0,
            left: (line.x - 3) / geom.width,
            top: (line.y - 3) / geom.height,
            right: (line.x + line.width + 3) / geom.width,
            bottom: (line.y + line.height + 3) / geom.height,
          ).normalized(),
        ]);
        expect(await engine.validate(target), isTrue);
        expect(
          (await text(target)).replaceAll(RegExp(r'[\s\f]+'), ''),
          isEmpty,
        );
        expect((await engine.pageGeometries(target)).first.rotation, 90);
      },
      skip: available ? false : 'PDF-движки не установлены',
    );

    test('sanitizeMetadata, linearize, validate и оглавление', () async {
      final source = await fixture('test/fixtures/pdf/mushroom-life.pdf');
      expect((await engine.info(source)).metadata, isNotEmpty);
      final clean = File(p.join(sandbox.path, 'clean.pdf'));
      await engine.sanitizeMetadata(source, clean);
      expect((await engine.info(clean)).metadata, isEmpty);
      expect(await engine.validate(clean), isTrue);
      expect(await text(clean, page: 0), contains('Mushroom'));

      final linear = File(p.join(sandbox.path, 'linear.pdf'));
      await engine.linearize(clean, linear);
      expect(await engine.validate(linear), isTrue);
      final check = await Process.run(
        qpdf,
        <String>['--check-linearization', linear.path],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      expect(check.exitCode, 0, reason: '${check.stdout}\n${check.stderr}');

      final withBookmarks = File(p.join(sandbox.path, 'bookmarks.pdf'));
      final script = File(p.join(sandbox.path, 'bookmarks.js'))
        ..writeAsStringSync('''
var doc = new PDFDocument(${jsonEncode(clean.path.replaceAll('\\', '/'))});
var it = doc.outlineIterator();
it.insert({ title: "Введение", uri: "#page=1" });
it.next();
it.insert({ title: "Спороношение", uri: "#page=2" });
it.prev();
it.down();
it.insert({ title: "Мицелий", uri: "#page=2" });
it.up();
it.next();
it.insert({ title: "Размножение", uri: "#page=3" });
doc.save(${jsonEncode(withBookmarks.path.replaceAll('\\', '/'))}, "garbage=deduplicate,compress=yes");
''');
      final create = await Process.run(
        mutool,
        <String>['run', script.path],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      expect(create.exitCode, 0, reason: '${create.stdout}\n${create.stderr}');
      final outlines = await engine.outlines(withBookmarks);
      expect(outlines.map((item) => item.title), contains('Введение'));
      expect(outlines.map((item) => item.title), contains('Спороношение'));
      final intro = outlines.firstWhere((item) => item.title == 'Введение');
      expect(intro.pageIndex, 0);
      final spore = outlines.firstWhere((item) => item.title == 'Спороношение');
      expect(spore.pageIndex, 1);
      expect(spore.children.map((c) => c.title), contains('Мицелий'));
      expect(spore.children.first.pageIndex, 1);
    }, skip: available ? false : 'PDF-движки не установлены');

    test('PDF/A: структурный экспорт с XMP и OutputIntent, отказ без встроенных шрифтов', () async {
      final source = await fixture('test/fixtures/pdf/mushroom-life.pdf');
      final icc = File('assets/icc/sRGB2014.icc');
      final target = File(p.join(sandbox.path, 'pdfa.pdf'));
      await engine.convertToPdfA(
        source,
        target,
        conformance: '2b',
        iccProfile: icc,
      );
      expect(await target.exists(), isTrue);
      expect(await engine.validate(target), isTrue);
      final raw = latin1.decode(await target.readAsBytes(), allowInvalid: true);
      expect(raw, contains('pdfaid:part'));
      expect(raw, contains('2'));
      expect(raw, contains('GTS_PDFA1'));
      expect(
        await engine.extractText(target, pageIndex: 0),
        contains('Mushroom'),
      );

      final noFonts = await fixture('test/fixtures/pdf/test-3page.pdf');
      expect(await engine.nonEmbeddedFonts(source), isEmpty);
      expect(await engine.nonEmbeddedFonts(noFonts), contains('Helvetica'));
      await expectLater(
        engine.convertToPdfA(
          noFonts,
          File(p.join(sandbox.path, 'bad_pdfa.pdf')),
          iccProfile: icc,
        ),
        throwsA(isA<EngineException>()),
      );
      await expectLater(
        engine.convertToPdfA(
          source,
          File(p.join(sandbox.path, 'bad_conf.pdf')),
          conformance: '9z',
          iccProfile: icc,
        ),
        throwsA(isA<EngineException>()),
      );
    }, skip: available ? false : 'PDF-движки не установлены');

    test(
      'AcroForm: чтение полей, заполнение кириллицей, flatten и read-only',
      () async {
        final form = await fixture('test/fixtures/pdf/form-acroform.pdf');
        final fields = await engine.formFields(form);
        final names = fields.map((field) => field.name).toSet();
        expect(
          names,
          containsAll(<String>[
            'full_name',
            'subscribed',
            'plan',
            'country',
            'notes',
            'reference',
          ]),
        );
        final fullName = fields.firstWhere(
          (field) => field.name == 'full_name',
        );
        expect(fullName.type, 'text');
        expect(fullName.pageIndex, 0);
        expect(fullName.rect, isNotNull);
        expect(
          fields.firstWhere((field) => field.name == 'reference').readOnly,
          isTrue,
        );
        expect(
          fields.firstWhere((field) => field.name == 'subscribed').type,
          'checkbox',
        );
        expect(
          fields.firstWhere((field) => field.name == 'plan').type,
          'choice',
        );
        final radioField = fields.firstWhere(
          (field) => field.name == 'color_pick',
        );
        expect(radioField.type, 'radio');
        expect(radioField.options, containsAll(<String>['Yes', 'No']));

        final filled = File(p.join(sandbox.path, 'filled.pdf'));
        await engine.fillForm(form, filled, const <String, String>{
          'full_name': 'Иван Петров',
          'subscribed': 'true',
          'plan': 'Pro',
          'country': 'Canada',
          'notes': 'Проверено. Комментарий на русском.',
          'reference': 'HACK',
        }, flatten: false);
        expect(await engine.validate(filled), isTrue);
        final filledText = await text(filled);
        expect(filledText, contains('Иван Петров'));
        expect(filledText, contains('Проверено. Комментарий на русском.'));
        final afterFields = await engine.formFields(filled);
        expect(
          afterFields.firstWhere((field) => field.name == 'full_name').value,
          'Иван Петров',
        );
        expect(
          afterFields.firstWhere((field) => field.name == 'reference').value,
          'LOCKED-123',
        );
        expect(
          afterFields.firstWhere((field) => field.name == 'plan').value,
          'Pro',
        );

        // Radio-группа: реальное переключение on-state через объекты виджетов,
        // а не молчаливый пропуск.
        final radioSelected = File(p.join(sandbox.path, 'radio_yes.pdf'));
        final radioResult = await engine.fillFormWithReport(
          form,
          radioSelected,
          const <String, String>{'color_pick': 'Yes'},
          flatten: false,
        );
        expect(radioResult.filledFields, <String>['color_pick']);
        expect(radioResult.unfilledFields, isEmpty);
        expect(radioResult.radioFields, isEmpty);
        expect(await engine.validate(radioSelected), isTrue);
        expect(
          (await engine.formFields(radioSelected))
              .firstWhere((field) => field.name == 'color_pick')
              .value,
          'Yes',
        );

        final radioOther = File(p.join(sandbox.path, 'radio_no.pdf'));
        final radioOtherResult = await engine.fillFormWithReport(
          radioSelected,
          radioOther,
          const <String, String>{'color_pick': 'no'},
          flatten: false,
        );
        expect(radioOtherResult.filledFields, <String>['color_pick']);
        expect(
          (await engine.formFields(radioOther))
              .firstWhere((field) => field.name == 'color_pick')
              .value,
          'No',
        );

        final radioBad = File(p.join(sandbox.path, 'radio_bad.pdf'));
        final radioBadResult = await engine.fillFormWithReport(
          form,
          radioBad,
          const <String, String>{'color_pick': 'Purple'},
          flatten: false,
        );
        expect(radioBadResult.filledFields, isEmpty);
        expect(radioBadResult.unfilledFields, <String>['color_pick']);
        expect(radioBadResult.radioFields, <String>['color_pick']);
        expect(
          (await engine.formFields(radioBad))
              .firstWhere((field) => field.name == 'color_pick')
              .value,
          anyOf(isNull, 'Off'),
        );

        final partialResult = await engine.fillFormWithReport(
          form,
          File(p.join(sandbox.path, 'partial_form.pdf')),
          const <String, String>{
            'full_name': 'Пётр',
            'reference': 'HACK',
            'no_such_field': 'X',
          },
          flatten: false,
        );
        expect(partialResult.filledFields, <String>['full_name']);
        expect(
          partialResult.unfilledFields,
          containsAll(<String>['reference', 'no_such_field']),
        );

        // Выбранный radio виден в отрендеренном/объединённом виде.
        final radioFlatYes = File(p.join(sandbox.path, 'radio_flat_yes.pdf'));
        await engine.fillForm(form, radioFlatYes, const <String, String>{
          'color_pick': 'Yes',
        }, flatten: true);
        expect(await engine.formFields(radioFlatYes), isEmpty);
        final radioFlatNone = File(p.join(sandbox.path, 'radio_flat_none.pdf'));
        await engine.fillForm(
          form,
          radioFlatNone,
          const <String, String>{},
          flatten: true,
        );
        final pngYes = File(p.join(sandbox.path, 'radio_flat_yes.png'));
        final pngNone = File(p.join(sandbox.path, 'radio_flat_none.png'));
        await engine.renderPage(radioFlatYes, 0, pngYes, dpi: 72);
        await engine.renderPage(radioFlatNone, 0, pngNone, dpi: 72);
        final imageYes = img.decodePng(await pngYes.readAsBytes())!;
        final imageNone = img.decodePng(await pngNone.readAsBytes())!;
        expect(imageYes.width, imageNone.width);
        expect(imageYes.height, imageNone.height);
        var differingPixels = 0;
        for (var y = 0; y < imageYes.height; y++) {
          for (var x = 0; x < imageYes.width; x++) {
            final a = imageYes.getPixel(x, y);
            final b = imageNone.getPixel(x, y);
            if (a.r != b.r || a.g != b.g || a.b != b.b) differingPixels++;
          }
        }
        expect(differingPixels, greaterThan(0));

        final flat = File(p.join(sandbox.path, 'flat.pdf'));
        await engine.fillForm(form, flat, const <String, String>{
          'full_name': 'Мария Иванова',
        });
        expect(await engine.validate(flat), isTrue);
        expect(await engine.formFields(flat), isEmpty);
        expect(await text(flat), contains('Мария Иванова'));
      },
      skip: available ? false : 'PDF-движки не установлены',
    );

    test('ошибки: отсутствующий файл и неподдерживаемый execute', () async {
      final missing = File(p.join(sandbox.path, 'missing.pdf'));
      await expectLater(engine.info(missing), throwsA(isA<EngineException>()));
      await expectLater(
        engine.renderPage(missing, 0, File(p.join(sandbox.path, 'x.png'))),
        throwsA(isA<EngineException>()),
      );
      final health = await engine.probe();
      if (available) expect(health.available, isTrue);
    });

    test('readMetadata/updateMetadata: Info и XMP, очистка полей, stripAll, вложения', () async {
      final source = await fixture('test/fixtures/pdf/mushroom-life.pdf');
      final before = await engine.readMetadata(source);
      expect(before.title, isNull);
      expect(before.author, isNull);
      expect(before.creator, 'TeX');
      expect(before.producer, 'pdfTeX-1.40.26');
      expect(before.creationDate, isNotNull);
      expect(before.modDate, isNotNull);
      expect(before.hasXmp, isFalse);
      expect(before.toMap().containsKey('title'), isFalse);

      final updated = File(p.join(sandbox.path, 'meta_updated.pdf'));
      await engine.updateMetadata(
        source,
        updated,
        update: const PdfMetadataUpdate(
          title: 'Новый заголовок',
          author: 'Иван Петров',
          subject: 'Тестовый документ',
          keywords: 'альфа, бета; гамма',
          creator: 'OmniForge',
          modDate: 'D:20261229120000Z',
        ),
      );
      var meta = await engine.readMetadata(updated);
      expect(meta.title, 'Новый заголовок');
      expect(meta.author, 'Иван Петров');
      expect(meta.subject, 'Тестовый документ');
      expect(meta.keywords, 'альфа, бета; гамма');
      expect(meta.keywordList, <String>['альфа', 'бета', 'гамма']);
      expect(meta.creator, 'OmniForge');
      expect(meta.producer, 'pdfTeX-1.40.26');
      expect(meta.modDate, 'D:20261229120000Z');
      expect(meta.hasXmp, isTrue);
      expect((await engine.info(updated)).metadata['title'], 'Новый заголовок');
      final updatedRaw = latin1.decode(
        await updated.readAsBytes(),
        allowInvalid: true,
      );
      expect(updatedRaw, contains('xmpmeta'));
      expect(updatedRaw, contains('dc:title'));
      expect(updatedRaw, contains('&#x41D;'));
      expect(await engine.validate(updated), isTrue);
      expect(
        await engine.extractText(updated, pageIndex: 0),
        contains('Mushroom'),
      );

      final cleared = File(p.join(sandbox.path, 'meta_cleared.pdf'));
      await engine.updateMetadata(
        updated,
        cleared,
        update: const PdfMetadataUpdate(
          title: '',
          author: '',
          keywords: '',
          modDate: '',
        ),
      );
      meta = await engine.readMetadata(cleared);
      expect(meta.title, isNull);
      expect(meta.author, isNull);
      expect(meta.keywords, isNull);
      expect(meta.modDate, isNull);
      expect(meta.subject, 'Тестовый документ');
      expect(meta.creator, 'OmniForge');
      expect(meta.hasXmp, isTrue);

      final strippedWithTitle = File(p.join(sandbox.path, 'meta_strip1.pdf'));
      await engine.updateMetadata(
        updated,
        strippedWithTitle,
        update: const PdfMetadataUpdate(
          stripAll: true,
          title: 'Только заголовок',
        ),
      );
      meta = await engine.readMetadata(strippedWithTitle);
      expect(meta.toMap(), <String, String>{'title': 'Только заголовок'});
      expect(meta.hasXmp, isTrue);

      final fullyStripped = File(p.join(sandbox.path, 'meta_strip2.pdf'));
      await engine.updateMetadata(
        updated,
        fullyStripped,
        update: const PdfMetadataUpdate(stripAll: true),
      );
      meta = await engine.readMetadata(fullyStripped);
      expect(meta.toMap(), isEmpty);
      expect(meta.hasXmp, isFalse);
      expect((await engine.info(fullyStripped)).metadata, isEmpty);
      final strippedRaw = latin1.decode(
        await fullyStripped.readAsBytes(),
        allowInvalid: true,
      );
      expect(strippedRaw, isNot(contains('xmpmeta')));

      final portfolio = await fixture(
        'test/fixtures/pdf/viewer-portfolio-sample.pdf',
        'portfolio.pdf',
      );
      Future<Map<String, Object?>> attachmentsOf(File file) async {
        final res = await Process.run(
          qpdf,
          <String>['--json', '--json-key=attachments', file.path],
          stdoutEncoding: utf8,
          stderrEncoding: utf8,
        );
        expect(res.exitCode, 0, reason: '${res.stdout}\n${res.stderr}');
        final decoded = jsonDecode(res.stdout as String) as Map;
        return (decoded['attachments'] as Map).cast<String, Object?>();
      }

      expect(await attachmentsOf(portfolio), isNotEmpty);
      final withoutAttachments = File(
        p.join(sandbox.path, 'portfolio_noatt.pdf'),
      );
      await engine.updateMetadata(
        portfolio,
        withoutAttachments,
        update: const PdfMetadataUpdate(removeAttachments: true),
      );
      expect(await attachmentsOf(withoutAttachments), isEmpty);
      expect(
        (await engine.info(withoutAttachments)).pageCount,
        (await engine.info(portfolio)).pageCount,
      );

      final strippedKeepAttachments = File(
        p.join(sandbox.path, 'portfolio_strip.pdf'),
      );
      await engine.updateMetadata(
        portfolio,
        strippedKeepAttachments,
        update: const PdfMetadataUpdate(stripAll: true),
      );
      expect(await attachmentsOf(strippedKeepAttachments), isNotEmpty);

      await expectLater(
        engine.updateMetadata(
          source,
          File(p.join(sandbox.path, 'meta_noop.pdf')),
          update: const PdfMetadataUpdate(),
        ),
        throwsA(isA<EngineException>()),
      );
    }, skip: available ? false : 'PDF-движки не установлены');

    test('readMetadata/updateMetadata: XMP-only поля, сохранение pdfaid и неизвестных свойств', () async {
      final base = await fixture(
        'test/fixtures/pdf/test-3page.pdf',
        'xmp_base.pdf',
      );
      const xmp =
          '<?xpacket begin="\uFEFF" id="W5M0MpCehiHzreSzNTczkc9d"?>'
          '<x:xmpmeta xmlns:x="adobe:ns:meta/">'
          '<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">'
          '<rdf:Description rdf:about="" '
          'xmlns:dc="http://purl.org/dc/elements/1.1/" '
          'xmlns:xmp="http://ns.adobe.com/xap/1.0/" '
          'xmlns:pdf="http://ns.adobe.com/pdf/1.3/" '
          'xmlns:pdfaid="http://www.aiim.org/pdfa/ns/id/" '
          'xmlns:custom="https://example.test/ns">'
          '<dc:title><rdf:Alt><rdf:li xml:lang="x-default">'
          'XMP заголовок</rdf:li></rdf:Alt></dc:title>'
          '<dc:creator><rdf:Seq><rdf:li>Автор XMP</rdf:li></rdf:Seq>'
          '</dc:creator>'
          '<dc:description><rdf:Alt><rdf:li xml:lang="x-default">'
          'Описание XMP</rdf:li></rdf:Alt></dc:description>'
          '<pdf:Keywords>ключ1, ключ2</pdf:Keywords>'
          '<xmp:CreatorTool>XMP инструмент</xmp:CreatorTool>'
          '<pdf:Producer>XMP продюсер</pdf:Producer>'
          '<xmp:CreateDate>D:20260101000000Z</xmp:CreateDate>'
          '<xmp:ModifyDate>D:20260102000000Z</xmp:ModifyDate>'
          '<pdfaid:part>2</pdfaid:part>'
          '<pdfaid:conformance>B</pdfaid:conformance>'
          '<custom:Keep>неизвестное свойство</custom:Keep>'
          '</rdf:Description></rdf:RDF></x:xmpmeta>'
          '<?xpacket end="w"?>';
      final xmpBytes = utf8.encode(xmp);
      final writes = StringBuffer();
      for (final byte in xmpBytes) {
        writes.writeln('xmpBuf.writeByte(${byte & 0xFF});');
      }
      final scriptFile = File(p.join(sandbox.path, 'embed_xmp.js'));
      await scriptFile.writeAsString('''
var doc = new PDFDocument(${jsonEncode(base.absolute.path.replaceAll('\\', '/'))});
var xmpBuf = new Buffer(null);
$writes
var meta = doc.addStream(xmpBuf, doc.newDictionary());
meta.put("Type", doc.newName("Metadata"));
meta.put("Subtype", doc.newName("XML"));
doc.getTrailer().delete("Info");
doc.getTrailer().get("Root").put("Metadata", meta);
doc.save(${jsonEncode(p.join(sandbox.path, 'xmp_only.pdf').replaceAll('\\', '/'))}, "garbage=deduplicate,compress=yes");
''');
      final embed = await Process.run(
        mutool,
        <String>['run', scriptFile.path],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      expect(embed.exitCode, 0, reason: '${embed.stdout}\n${embed.stderr}');
      final xmpOnly = File(p.join(sandbox.path, 'xmp_only.pdf'));

      final meta = await engine.readMetadata(xmpOnly);
      expect(meta.hasXmp, isTrue);
      expect(meta.title, 'XMP заголовок');
      expect(meta.author, 'Автор XMP');
      expect(meta.subject, 'Описание XMP');
      expect(meta.keywords, 'ключ1, ключ2');
      expect(meta.creator, 'XMP инструмент');
      expect(meta.producer, 'XMP продюсер');
      expect(meta.creationDate, 'D:20260101000000Z');
      expect(meta.modDate, 'D:20260102000000Z');
      expect(meta.pdfaPart, 2);
      expect(meta.pdfaConformance, 'b');
      expect(meta.hasPdfaMarker, isTrue);
      expect((await engine.info(xmpOnly)).metadata['title'], 'XMP заголовок');

      final updated = File(p.join(sandbox.path, 'xmp_updated.pdf'));
      await engine.updateMetadata(
        xmpOnly,
        updated,
        update: const PdfMetadataUpdate(title: 'Обновлённый заголовок'),
      );
      expect(await engine.validate(updated), isTrue);
      final updatedMeta = await engine.readMetadata(updated);
      expect(updatedMeta.title, 'Обновлённый заголовок');
      expect(updatedMeta.author, 'Автор XMP');
      expect(updatedMeta.subject, 'Описание XMP');
      expect(updatedMeta.keywords, 'ключ1, ключ2');
      expect(updatedMeta.creator, 'XMP инструмент');
      expect(updatedMeta.producer, 'XMP продюсер');
      expect(updatedMeta.pdfaPart, 2);
      expect(updatedMeta.pdfaConformance, 'b');
      final rawUpdated = latin1.decode(
        await updated.readAsBytes(),
        allowInvalid: true,
      );
      expect(rawUpdated, contains('pdfaid:part'));
      expect(rawUpdated, contains('pdfaid:conformance'));
      expect(rawUpdated, contains('custom:Keep'));
      expect(rawUpdated, contains('xmlns:custom'));
      expect(rawUpdated, isNot(contains('неизвестное свойство')));

      // stripAll полностью пересобирает XMP: pdfaid и неизвестные свойства уходят.
      final stripped = File(p.join(sandbox.path, 'xmp_stripped.pdf'));
      await engine.updateMetadata(
        updated,
        stripped,
        update: const PdfMetadataUpdate(
          stripAll: true,
          title: 'Только заголовок',
        ),
      );
      final strippedMeta = await engine.readMetadata(stripped);
      expect(strippedMeta.title, 'Только заголовок');
      expect(strippedMeta.pdfaPart, isNull);
      expect(strippedMeta.pdfaConformance, isNull);
      final rawStripped = latin1.decode(
        await stripped.readAsBytes(),
        allowInvalid: true,
      );
      expect(rawStripped, isNot(contains('pdfaid:part')));
      expect(rawStripped, isNot(contains('custom:Keep')));
    }, skip: available ? false : 'PDF-движки не установлены');

    test(
      'flatten: аннотации, формы, удаление аннотаций и сохранение виджетов',
      () async {
        final base = await fixture(
          'test/fixtures/pdf/test-3page.pdf',
          'base.pdf',
        );
        final annotated = File(p.join(sandbox.path, 'annotated.pdf'));
        final script = File(p.join(sandbox.path, 'annot.js'))
          ..writeAsStringSync('''
var doc = new PDFDocument(${jsonEncode(base.path.replaceAll('\\', '/'))});
var page = doc.loadPage(0);
var square = page.createAnnotation("Square");
square.setRect([72, 72, 172, 152]);
if (square.setContents) square.setContents("Заметка");
var free = page.createAnnotation("FreeText");
free.setRect([100, 200, 300, 240]);
free.setDefaultAppearance("Helvetica", 14, [0, 0, 0]);
free.setContents("Примечание FreeText");
doc.save(${jsonEncode(annotated.path.replaceAll('\\', '/'))}, "garbage=deduplicate,compress=yes");
''');
        final mk = await Process.run(
          mutool,
          <String>['run', script.path],
          stdoutEncoding: utf8,
          stderrEncoding: utf8,
        );
        expect(mk.exitCode, 0, reason: '${mk.stdout}\n${mk.stderr}');

        Future<String> annotsOf(File file) async {
          final res = await Process.run(
            mutool,
            <String>['show', file.path, 'pages/1/Annots'],
            stdoutEncoding: utf8,
            stderrEncoding: utf8,
          );
          expect(res.exitCode, 0, reason: '${res.stdout}\n${res.stderr}');
          return (res.stdout as String).trim();
        }

        bool noAnnots(String raw) =>
            raw == 'null' || raw.replaceAll(RegExp(r'\s+'), '').contains('[]');

        expect(await annotsOf(annotated), contains('0 R'));

        final flatAnnotations = File(
          p.join(sandbox.path, 'flat_annotations.pdf'),
        );
        await engine.flatten(
          annotated,
          flatAnnotations,
          annotations: true,
          forms: false,
        );
        expect(await engine.validate(flatAnnotations), isTrue);
        expect((await engine.info(flatAnnotations)).pageCount, 3);
        expect(noAnnots(await annotsOf(flatAnnotations)), isTrue);
        final flatText = await text(flatAnnotations, page: 0);
        expect(flatText, contains('Примечание FreeText'));
        expect(flatText, contains('Page 1'));
        expect(await text(flatAnnotations, page: 1), contains('Page 2'));

        final removedAnnotations = File(
          p.join(sandbox.path, 'removed_annotations.pdf'),
        );
        await engine.flatten(
          annotated,
          removedAnnotations,
          annotations: true,
          forms: false,
          removeAnnotations: true,
        );
        expect(await engine.validate(removedAnnotations), isTrue);
        expect(noAnnots(await annotsOf(removedAnnotations)), isTrue);
        final removedText = await text(removedAnnotations, page: 0);
        expect(removedText, isNot(contains('Примечание FreeText')));
        expect(removedText, contains('Page 1'));

        final form = await fixture('test/fixtures/pdf/form-acroform.pdf');
        final filled = File(p.join(sandbox.path, 'form_filled.pdf'));
        await engine.fillForm(form, filled, const <String, String>{
          'full_name': 'Мария Иванова',
        }, flatten: false);
        expect(await engine.formFields(filled), isNotEmpty);

        final flatForms = File(p.join(sandbox.path, 'flat_forms.pdf'));
        await engine.flatten(
          filled,
          flatForms,
          annotations: false,
          forms: true,
        );
        expect(await engine.validate(flatForms), isTrue);
        expect(await engine.formFields(flatForms), isEmpty);
        expect(await text(flatForms), contains('Мария Иванова'));

        final keepWidgets = File(p.join(sandbox.path, 'keep_widgets.pdf'));
        await engine.flatten(
          filled,
          keepWidgets,
          annotations: false,
          forms: false,
          removeAnnotations: true,
        );
        expect(await engine.formFields(keepWidgets), isNotEmpty);
        expect(await text(keepWidgets), contains('Мария Иванова'));

        await expectLater(
          engine.flatten(
            annotated,
            File(p.join(sandbox.path, 'flat_none.pdf')),
            annotations: false,
            forms: false,
          ),
          throwsA(isA<EngineException>()),
        );
      },
      skip: available ? false : 'PDF-движки не установлены',
    );
  });
}
