import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/ocr/ocr_models.dart';
import 'package:omniforge/core/ocr/searchable_pdf_builder.dart';
import 'package:omniforge/core/pdf/pdf_overlay_builder.dart';
import 'package:path/path.dart' as p;
import 'package:pdf/pdf.dart';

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
    sandbox = await Directory.systemTemp.createTemp(
      'omniforge_searchable_pdf_test_',
    );
  });

  tearDown(() async {
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  Uint8List makeJpeg(int width, int height, {bool noise = false}) {
    final image = img.Image(width: width, height: height, numChannels: 3);
    if (!noise) {
      img.fill(image, color: img.ColorRgb8(255, 255, 255));
    } else {
      var seed = 0x1234567;
      for (var y = 0; y < height; y++) {
        for (var x = 0; x < width; x++) {
          seed = (seed * 1103515245 + 12345) & 0x7fffffff;
          final r = (seed >> 16) & 0xFF;
          seed = (seed * 1103515245 + 12345) & 0x7fffffff;
          final g = (seed >> 16) & 0xFF;
          seed = (seed * 1103515245 + 12345) & 0x7fffffff;
          final b = (seed >> 16) & 0xFF;
          image.setPixelRgb(x, y, r, g, b);
        }
      }
    }
    return Uint8List.fromList(img.encodeJpg(image, quality: 82));
  }

  OcrTextBlock block(
    String text,
    double left,
    double top,
    double right,
    double bottom, {
    double score = 0.9,
  }) {
    return OcrTextBlock(
      text: text,
      left: left,
      top: top,
      right: right,
      bottom: bottom,
      score: score,
    );
  }

  bool looksLikePdf(List<int> bytes) {
    if (bytes.length < 200) return false;
    final head = String.fromCharCodes(bytes.sublist(0, 5));
    final tail = String.fromCharCodes(bytes.sublist(bytes.length - 16));
    return head == '%PDF-' && tail.contains('%%EOF');
  }

  bool containsBytes(List<int> haystack, List<int> needle) {
    if (needle.isEmpty || needle.length > haystack.length) return false;
    for (var i = 0; i <= haystack.length - needle.length; i++) {
      var match = true;
      for (var j = 0; j < needle.length; j++) {
        if (haystack[i + j] != needle[j]) {
          match = false;
          break;
        }
      }
      if (match) return true;
    }
    return false;
  }

  Future<File> writePdf(String name, Uint8List bytes) async {
    final file = File(p.join(sandbox.path, name));
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  List<Map<String, Object?>> collectSpans(Object? node) {
    final spans = <Map<String, Object?>>[];
    void visit(Object? current) {
      if (current is Map) {
        final text = current['text'];
        if (text is String) {
          final bbox = current['bbox'];
          double? left;
          double? top;
          double? right;
          double? bottom;
          if (bbox is Map) {
            final x = bbox['x'];
            final y = bbox['y'];
            final w = bbox['w'];
            final h = bbox['h'];
            if (x is num && y is num && w is num && h is num) {
              left = x.toDouble();
              top = y.toDouble();
              right = left + w.toDouble();
              bottom = top + h.toDouble();
            }
          } else if (bbox is List &&
              bbox.length == 4 &&
              bbox.every((value) => value is num)) {
            left = (bbox[0] as num).toDouble();
            top = (bbox[1] as num).toDouble();
            right = (bbox[2] as num).toDouble();
            bottom = (bbox[3] as num).toDouble();
          }
          if (left != null && top != null && right != null && bottom != null) {
            spans.add(<String, Object?>{
              'text': text,
              'bbox': <double>[left, top, right, bottom],
            });
          }
        }
        for (final value in current.values) {
          visit(value);
        }
      } else if (current is List) {
        for (final value in current) {
          visit(value);
        }
      }
    }

    visit(node);
    return spans;
  }

  test('собирает Searchable PDF из JPEG: /DCTDecode, passthrough и меньше '
      'перекодированного варианта', () async {
    final jpeg = makeJpeg(1200, 520, noise: true);
    final blocks = <OcrTextBlock>[
      block('Сумма', 100, 80, 260, 130),
      block('Бумага A4', 100, 180, 420, 230),
      block('Total: 123.45', 600, 300, 900, 350),
      block('Первая строка\nВторая строка', 100, 380, 500, 480),
    ];
    final result = await SearchablePdfBuilder.build(
      pages: <SearchablePdfPage>[
        SearchablePdfPage(
          jpegBytes: jpeg,
          pixelWidth: 1200,
          pixelHeight: 520,
          pageWidthPt: 600,
          pageHeightPt: 260,
          blocks: blocks,
        ),
      ],
    );
    expect(looksLikePdf(result.bytes), isTrue);
    expect(result.pageCount, 1);
    expect(result.lineCount, 5);
    expect(result.skippedBlocks, 0);
    final asLatin1 = latin1.decode(result.bytes, allowInvalid: true);
    expect(asLatin1, contains('/DCTDecode'));
    expect(containsBytes(result.bytes, jpeg), isTrue);

    final decoded = img.decodeJpg(jpeg);
    expect(decoded, isNotNull);
    final reference = PdfDocument(compress: true);
    final page = PdfPage(reference, pageFormat: const PdfPageFormat(600, 260));
    page.getGraphics().drawImage(
      PdfImage.fromImage(reference, image: decoded!),
      0,
      0,
      600,
      260,
    );
    final referenceBytes = await reference.save();
    expect(
      result.bytes.length,
      lessThan(referenceBytes.length),
      reason:
          'JPEG passthrough должен быть компактнее перекодированного '
          'растра (${result.bytes.length} против ${referenceBytes.length})',
    );
  });

  test(
    'mutool извлекает текст и координаты близки к исходным блокам',
    () async {
      final mutool = File(p.join('engines', 'mutool.exe'));
      if (!mutool.existsSync()) {
        markTestSkipped('engines/mutool.exe не установлен');
        return;
      }
      final jpeg = makeJpeg(1200, 520);
      final result = await SearchablePdfBuilder.build(
        pages: <SearchablePdfPage>[
          SearchablePdfPage(
            jpegBytes: jpeg,
            pixelWidth: 1200,
            pixelHeight: 520,
            pageWidthPt: 600,
            pageHeightPt: 260,
            blocks: <OcrTextBlock>[
              block('Сумма', 100, 80, 260, 130),
              block('Бумага A4', 100, 180, 420, 230),
              block('Total: 123.45', 600, 300, 900, 350),
            ],
          ),
        ],
      );
      final pdf = await writePdf('searchable.pdf', result.bytes);
      final jsonOut = File(p.join(sandbox.path, 'stext.json'));
      final draw = await Process.run(mutool.path, <String>[
        'draw',
        '-q',
        '-F',
        'stext.json',
        '-o',
        jsonOut.path,
        pdf.path,
      ]);
      expect(draw.exitCode, 0, reason: '${draw.stderr}');
      final decoded = jsonDecode(await jsonOut.readAsString());
      final spans = collectSpans(decoded);
      final texts = spans.map((span) => '${span['text']}').toList();
      expect(texts.join(' '), contains('Сумма'));
      expect(texts.join(' '), contains('Бумага'));
      expect(texts.join(' '), contains('Total'));

      List<double>? bboxOf(String prefix) {
        for (final span in spans) {
          final text = '${span['text']}';
          if (!text.startsWith(prefix)) continue;
          final bbox = (span['bbox']! as List)
              .map((value) => (value as num).toDouble())
              .toList();
          return bbox;
        }
        return null;
      }

      final sumBbox = bboxOf('Сумма');
      expect(sumBbox, isNotNull);
      expect(sumBbox![0], closeTo(50, 5));
      expect(sumBbox[1], closeTo(45, 5));
      expect(sumBbox[3], closeTo(64, 5));
      final paperBbox = bboxOf('Бумага');
      expect(paperBbox, isNotNull);
      expect(paperBbox![0], closeTo(50, 5));
      expect(paperBbox[1], closeTo(96, 5));
      expect(paperBbox[3], closeTo(115, 5));
      expect(paperBbox[2], greaterThan(paperBbox[0]));
    },
  );

  test('пустой список блоков даёт валидный PDF без текста', () async {
    final jpeg = makeJpeg(800, 400);
    final result = await SearchablePdfBuilder.build(
      pages: <SearchablePdfPage>[
        SearchablePdfPage(
          jpegBytes: jpeg,
          pixelWidth: 800,
          pixelHeight: 400,
          pageWidthPt: 400,
          pageHeightPt: 200,
          blocks: const <OcrTextBlock>[],
        ),
      ],
    );
    expect(looksLikePdf(result.bytes), isTrue);
    expect(result.pageCount, 1);
    expect(result.lineCount, 0);
    expect(result.skippedBlocks, 0);
    final mutool = File(p.join('engines', 'mutool.exe'));
    if (mutool.existsSync()) {
      final pdf = await writePdf('empty.pdf', result.bytes);
      final draw = await Process.run(
        mutool.path,
        <String>['draw', '-q', '-F', 'txt', pdf.path],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      expect(draw.exitCode, 0, reason: '${draw.stderr}');
      expect('${draw.stdout}'.trim(), isEmpty);
    }
  });

  test('несколько страниц и разные размеры листов', () async {
    final first = makeJpeg(1200, 520);
    final second = makeJpeg(800, 800);
    final result = await SearchablePdfBuilder.build(
      pages: <SearchablePdfPage>[
        SearchablePdfPage(
          jpegBytes: first,
          pixelWidth: 1200,
          pixelHeight: 520,
          pageWidthPt: 600,
          pageHeightPt: 260,
          blocks: <OcrTextBlock>[block('Страница один', 100, 100, 500, 150)],
        ),
        SearchablePdfPage(
          jpegBytes: second,
          pixelWidth: 800,
          pixelHeight: 800,
          pageWidthPt: 300,
          pageHeightPt: 300,
          blocks: <OcrTextBlock>[block('Страница два', 50, 50, 350, 100)],
        ),
      ],
    );
    expect(looksLikePdf(result.bytes), isTrue);
    expect(result.pageCount, 2);
    expect(result.lineCount, 2);
    expect(result.skippedBlocks, 0);
    final mutool = File(p.join('engines', 'mutool.exe'));
    if (mutool.existsSync()) {
      final pdf = await writePdf('multi.pdf', result.bytes);
      final info = await Process.run(mutool.path, <String>['info', pdf.path]);
      expect(info.exitCode, 0, reason: '${info.stderr}');
      expect('${info.stdout}', contains('Pages: 2'));
      final page1 = await Process.run(
        mutool.path,
        <String>['draw', '-q', '-F', 'txt', pdf.path, '1'],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      final page2 = await Process.run(
        mutool.path,
        <String>['draw', '-q', '-F', 'txt', pdf.path, '2'],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      expect('${page1.stdout}', contains('Страница один'));
      expect('${page2.stdout}', contains('Страница два'));
    }
  });

  test('непечатные символы, пустые и слишком маленькие блоки не ломают '
      'сборку', () async {
    final jpeg = makeJpeg(800, 400);
    final result = await SearchablePdfBuilder.build(
      pages: <SearchablePdfPage>[
        SearchablePdfPage(
          jpegBytes: jpeg,
          pixelWidth: 800,
          pixelHeight: 400,
          pageWidthPt: 400,
          pageHeightPt: 200,
          blocks: <OcrTextBlock>[
            block('   ', 50, 50, 200, 80),
            block('Крошечный', 50, 100, 50.4, 100.4),
            block('\u0000\u0001\u0007', 50, 120, 200, 150),
            block('\uE000\uE001', 50, 160, 200, 190),
            block('При\u0000вет \uE000', 50, 200, 350, 240),
            block('\u0007Норма', 400, 50, 700, 90),
            // Перепутанные координаты должны нормализоваться.
            block('Обратный', 600, 300, 450, 270),
          ],
        ),
      ],
    );
    expect(looksLikePdf(result.bytes), isTrue);
    expect(result.lineCount, 3);
    expect(result.skippedBlocks, 4);
    final mutool = File(p.join('engines', 'mutool.exe'));
    if (mutool.existsSync()) {
      final pdf = await writePdf('sanitized.pdf', result.bytes);
      final draw = await Process.run(
        mutool.path,
        <String>['draw', '-q', '-F', 'txt', pdf.path],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      expect(draw.exitCode, 0, reason: '${draw.stderr}');
      final text = '${draw.stdout}';
      expect(text, contains('Привет'));
      expect(text, contains('Норма'));
      expect(text, contains('Обратный'));
    }
  });

  test(
    'валидация входа: пустые страницы, битый JPEG, нулевые размеры',
    () async {
      await expectLater(
        SearchablePdfBuilder.build(pages: const <SearchablePdfPage>[]),
        throwsA(isA<ArgumentError>()),
      );
      final jpeg = makeJpeg(100, 100);
      await expectLater(
        SearchablePdfBuilder.build(
          pages: <SearchablePdfPage>[
            SearchablePdfPage(
              jpegBytes: Uint8List.fromList(<int>[1, 2, 3, 4, 5]),
              pixelWidth: 100,
              pixelHeight: 100,
              pageWidthPt: 100,
              pageHeightPt: 100,
              blocks: const <OcrTextBlock>[],
            ),
          ],
        ),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        SearchablePdfBuilder.build(
          pages: <SearchablePdfPage>[
            SearchablePdfPage(
              jpegBytes: jpeg,
              pixelWidth: 0,
              pixelHeight: 100,
              pageWidthPt: 100,
              pageHeightPt: 100,
              blocks: const <OcrTextBlock>[],
            ),
          ],
        ),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        SearchablePdfBuilder.build(
          pages: <SearchablePdfPage>[
            SearchablePdfPage(
              jpegBytes: jpeg,
              pixelWidth: 100,
              pixelHeight: 100,
              pageWidthPt: double.infinity,
              pageHeightPt: 100,
              blocks: const <OcrTextBlock>[],
            ),
          ],
        ),
        throwsA(isA<ArgumentError>()),
      );
    },
  );

  test('buildOverlay: пустые страницы без растра и невидимый текст', () async {
    final result = await SearchablePdfBuilder.buildOverlay(
      pages: <SearchablePdfOverlayPage>[
        const SearchablePdfOverlayPage(
          pageWidthPt: 200,
          pageHeightPt: 100,
          pixelWidth: 200,
          pixelHeight: 100,
          blocks: <OcrTextBlock>[],
        ),
        SearchablePdfOverlayPage(
          pageWidthPt: 300,
          pageHeightPt: 150,
          pixelWidth: 600,
          pixelHeight: 300,
          blocks: <OcrTextBlock>[block('Невидимый текст', 100, 60, 500, 120)],
        ),
      ],
    );
    expect(looksLikePdf(result.bytes), isTrue);
    expect(result.pageCount, 2);
    expect(result.lineCount, 1);
    expect(result.skippedBlocks, 0);
    final latin = latin1.decode(result.bytes, allowInvalid: true);
    expect(latin, isNot(contains('/DCTDecode')));
    final mutool = File(p.join('engines', 'mutool.exe'));
    if (mutool.existsSync()) {
      final pdf = await writePdf('overlay.pdf', result.bytes);
      final info = await Process.run(mutool.path, <String>['info', pdf.path]);
      expect(info.exitCode, 0, reason: '${info.stderr}');
      expect('${info.stdout}', contains('Pages: 2'));
      final draw = await Process.run(
        mutool.path,
        <String>['draw', '-q', '-F', 'txt', pdf.path, '2'],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      expect(draw.exitCode, 0, reason: '${draw.stderr}');
      expect('${draw.stdout}', contains('Невидимый текст'));
    }
  });

  test('buildOverlay: валидация размеров и JPEG', () async {
    await expectLater(
      SearchablePdfBuilder.buildOverlay(
        pages: const <SearchablePdfOverlayPage>[],
      ),
      throwsA(isA<ArgumentError>()),
    );
    await expectLater(
      SearchablePdfBuilder.buildOverlay(
        pages: const <SearchablePdfOverlayPage>[
          SearchablePdfOverlayPage(
            pageWidthPt: 100,
            pageHeightPt: 100,
            pixelWidth: 0,
            pixelHeight: 100,
            blocks: <OcrTextBlock>[],
          ),
        ],
      ),
      throwsA(isA<ArgumentError>()),
    );
    await expectLater(
      SearchablePdfBuilder.buildOverlay(
        pages: <SearchablePdfOverlayPage>[
          SearchablePdfOverlayPage(
            jpegBytes: Uint8List.fromList(<int>[1, 2, 3, 4]),
            pageWidthPt: 100,
            pageHeightPt: 100,
            pixelWidth: 100,
            pixelHeight: 100,
            blocks: const <OcrTextBlock>[],
          ),
        ],
      ),
      throwsA(isA<ArgumentError>()),
    );
  });
}
