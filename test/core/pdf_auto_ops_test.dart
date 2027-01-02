import 'dart:convert';
import 'dart:io' show ZLibEncoder;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/pdf/pdf_auto_ops.dart';
import 'package:omniforge/engines/pdf/pdf_engine.dart';

PdfTextLine _line({
  required int pageIndex,
  String text = 'Текст',
  double x = 40,
  double y = 40,
  double width = 120,
  double height = 10,
}) => PdfTextLine(
  pageIndex: pageIndex,
  text: text,
  x: x,
  y: y,
  width: width,
  height: height,
);

void main() {
  group('PdfAccessibilityAnalyzer', () {
    test('размеченный документ: признаки, оценка и замечания', () {
      final bytes = Uint8List.fromList(
        utf8.encode(
          '%PDF-1.7\n'
          '1 0 obj << /Type /Catalog /Pages 2 0 R '
          '/MarkInfo << /Marked true >> /StructTreeRoot 5 0 R '
          '/Lang (ru-RU) /ViewerPreferences << /DisplayDocTitle true >> '
          '/AcroForm 6 0 R >> endobj\n'
          '5 0 obj << /Type /StructTreeRoot /K [7 0 R] >> endobj\n'
          '7 0 obj << /Type /Figure /Alt (Схема процесса) >> endobj\n'
          '2 0 obj << /Type /Pages /Tabs /S >> endobj\n',
        ),
      );
      final report = PdfAccessibilityAnalyzer.analyze(
        pdfBytes: bytes,
        metadata: const PdfMetadata(title: 'Документ доступности'),
        outlines: const <PdfOutlineItem>[
          PdfOutlineItem(
            title: 'Раздел 1',
            pageIndex: 0,
            children: <PdfOutlineItem>[
              PdfOutlineItem(title: 'Подраздел', pageIndex: 1),
              PdfOutlineItem(title: 'Ещё', pageIndex: 2),
            ],
          ),
          PdfOutlineItem(title: 'Раздел 2', pageIndex: 2),
        ],
        structured: PdfStructuredText(
          pages: <PdfTextPage>[
            PdfTextPage(
              pageIndex: 0,
              width: 595.28,
              height: 841.89,
              lines: <PdfTextLine>[_line(pageIndex: 0, text: 'Текст страницы')],
            ),
            const PdfTextPage(
              pageIndex: 1,
              width: 595.28,
              height: 841.89,
              lines: <PdfTextLine>[],
            ),
            PdfTextPage(
              pageIndex: 2,
              width: 595.28,
              height: 841.89,
              lines: <PdfTextLine>[_line(pageIndex: 2, text: '   ')],
            ),
          ],
        ),
        pageCount: 3,
      );

      expect(report.pages, 3);
      expect(report.tagged, isTrue);
      expect(report.hasMarkInfo, isTrue);
      expect(report.markedTrue, isTrue);
      expect(report.hasStructTree, isTrue);
      expect(report.hasLang, isTrue);
      expect(report.lang, 'ru-RU');
      expect(report.hasTitle, isTrue);
      expect(report.title, 'Документ доступности');
      expect(report.altTextsCount, 1);
      expect(report.hasDisplayDocTitle, isTrue);
      expect(report.hasTabsStructure, isTrue);
      expect(report.bookmarks, 4);
      expect(report.textPages, 1);
      expect(report.scannedPages, 2);
      // 20 + 15 + 10 + 10 + 10 + round(1/3*20)=7 + 5 + 5 + 5 = 87.
      expect(report.score, 87);
      expect(report.findings, hasLength(1));
      final finding = report.findings.single;
      expect(finding.code, 'scanned_pages');
      expect(finding.severity, 'warning');
      expect(finding.message, contains('2 из 3'));

      final json = report.toJson(sourceName: 'doc.pdf');
      expect(json['format'], 1);
      expect(json['kind'], 'pdf.accessibility');
      expect(json['source'], 'doc.pdf');
      expect(json['tagged'], isTrue);
      expect(json['lang'], 'ru-RU');
      expect(json['bookmarks'], 4);
      expect(json['findings'], <Object?>[finding.toJson()]);
      expect(jsonEncode(json), contains('"disclaimer"'));
    });

    test(
      'без разметки: замечания об отсутствии тегов, языка (hex), альтов',
      () {
        final bytes = Uint8List.fromList(
          utf8.encode(
            '%PDF-1.7\n'
            '1 0 obj << /Type /Catalog /Lang <FEFF00720075002D00520055> >> '
            'endobj\n',
          ),
        );
        final report = PdfAccessibilityAnalyzer.analyze(
          pdfBytes: bytes,
          metadata: const PdfMetadata(title: '   '),
          outlines: const <PdfOutlineItem>[],
          structured: PdfStructuredText(
            pages: <PdfTextPage>[
              PdfTextPage(
                pageIndex: 0,
                width: 595,
                height: 842,
                lines: <PdfTextLine>[_line(pageIndex: 0)],
              ),
            ],
          ),
          pageCount: 2,
        );
        expect(report.tagged, isFalse);
        expect(report.hasMarkInfo, isFalse);
        expect(report.markedTrue, isFalse);
        expect(report.hasStructTree, isFalse);
        expect(report.hasLang, isTrue);
        expect(report.lang, 'ru-RU');
        expect(report.hasTitle, isFalse);
        expect(report.title, isNull);
        expect(report.altTextsCount, 0);
        expect(report.bookmarks, 0);
        expect(report.textPages, 1);
        expect(report.scannedPages, 1);
        // Язык (10) + текстовый слой round(1/2*20)=10.
        expect(report.score, 20);
        final codes = report.findings.map((finding) => finding.code).toSet();
        expect(
          codes,
          containsAll(<String>[
            'not_tagged',
            'no_struct_tree',
            'no_title',
            'no_bookmarks',
            'scanned_pages',
            'no_alt_text',
            'no_display_doc_title',
            'no_tabs_structure',
          ]),
        );
        expect(codes, isNot(contains('no_lang')));
        expect(codes, isNot(contains('structure_ok')));
        final notTagged = report.findings.firstWhere(
          (finding) => finding.code == 'not_tagged',
        );
        expect(notTagged.severity, 'error');
      },
    );

    test('документ без текстового слоя: scanned_pages — ошибка', () {
      final report = PdfAccessibilityAnalyzer.analyze(
        pdfBytes: Uint8List.fromList(utf8.encode('%PDF-1.7\n')),
        metadata: const PdfMetadata(),
        outlines: const <PdfOutlineItem>[],
        structured: const PdfStructuredText(pages: <PdfTextPage>[]),
        pageCount: 1,
      );
      expect(report.textPages, 0);
      expect(report.scannedPages, 1);
      final scanned = report.findings.firstWhere(
        (finding) => finding.code == 'scanned_pages',
      );
      expect(scanned.severity, 'error');
      expect(report.score, 0);
    });

    test('распаковывает сжатые объектные потоки /ObjStm (FlateDecode)', () {
      const objStmContent =
          '1 0 << /Type /Catalog /MarkInfo << /Marked true >> '
          '/StructTreeRoot 9 0 R >>';
      final first = objStmContent.indexOf('<<');
      final compressed = Uint8List.fromList(
        ZLibEncoder().convert(utf8.encode(objStmContent)),
      );
      final header =
          '%PDF-1.7\n'
          '1 0 obj << /Type /ObjStm /N 1 /First $first '
          '/Filter /FlateDecode /Length ${compressed.length} >>\n'
          'stream\n';
      final suffix = '\nendstream\nendobj\n';
      final bytes = Uint8List.fromList(<int>[
        ...latin1.encode(header),
        ...compressed,
        ...latin1.encode(suffix),
      ]);
      final report = PdfAccessibilityAnalyzer.analyze(
        pdfBytes: bytes,
        metadata: const PdfMetadata(title: 'Сжатый каталог'),
        outlines: const <PdfOutlineItem>[],
        structured: PdfStructuredText(
          pages: <PdfTextPage>[
            PdfTextPage(
              pageIndex: 0,
              width: 595,
              height: 842,
              lines: <PdfTextLine>[_line(pageIndex: 0)],
            ),
          ],
        ),
        pageCount: 1,
      );
      expect(report.tagged, isTrue);
      expect(report.hasStructTree, isTrue);
      expect(report.hasTitle, isTrue);
      expect(report.textPages, 1);
    });

    test('JSON отчёта сериализуется и разбирается', () {
      final report = PdfAccessibilityAnalyzer.analyze(
        pdfBytes: Uint8List.fromList(utf8.encode('%PDF-1.7\n')),
        metadata: const PdfMetadata(title: 'Заголовок'),
        outlines: const <PdfOutlineItem>[
          PdfOutlineItem(title: 'Глава', pageIndex: 0),
        ],
        structured: PdfStructuredText(
          pages: <PdfTextPage>[
            PdfTextPage(
              pageIndex: 0,
              width: 595,
              height: 842,
              lines: <PdfTextLine>[_line(pageIndex: 0)],
            ),
          ],
        ),
        pageCount: 1,
      );
      final map = report.toJson(sourceName: 'x.pdf');
      final decoded = jsonDecode(jsonEncode(map)) as Map<String, dynamic>;
      expect(decoded['kind'], 'pdf.accessibility');
      expect(decoded['findings'], isA<List<dynamic>>());
      expect(decoded['disclaimer'], isA<String>());
    });
  });

  group('PdfAutoRotateDetector', () {
    const geometry = PdfPageGeometry(width: 595.28, height: 841.89);

    test('вертикальные строки слева/справа → 90°/270°, горизонтальные и без '
        'текста → 0°', () {
      final structured = PdfStructuredText(
        pages: <PdfTextPage>[
          PdfTextPage(
            pageIndex: 0,
            width: 595.28,
            height: 841.89,
            lines: <PdfTextLine>[
              _line(pageIndex: 0, x: 30, y: 10, width: 8, height: 40),
              _line(pageIndex: 0, x: 45, y: 20, width: 8, height: 40),
              _line(pageIndex: 0, x: 60, y: 30, width: 8, height: 40),
            ],
          ),
          PdfTextPage(
            pageIndex: 1,
            width: 595.28,
            height: 841.89,
            lines: <PdfTextLine>[
              _line(pageIndex: 1, x: 500, y: 10, width: 9, height: 45),
              _line(pageIndex: 1, x: 515, y: 20, width: 9, height: 45),
              _line(pageIndex: 1, x: 530, y: 30, width: 9, height: 45),
            ],
          ),
          PdfTextPage(
            pageIndex: 2,
            width: 595.28,
            height: 841.89,
            lines: <PdfTextLine>[
              _line(pageIndex: 2, x: 40, y: 40, width: 120, height: 10),
              _line(pageIndex: 2, x: 40, y: 60, width: 120, height: 10),
              _line(pageIndex: 2, x: 40, y: 80, width: 120, height: 10),
            ],
          ),
        ],
      );
      final decisions = PdfAutoRotateDetector.detect(
        geometries: const <PdfPageGeometry>[
          geometry,
          geometry,
          geometry,
          geometry,
        ],
        structured: structured,
      );
      expect(decisions, hasLength(4));
      expect(decisions[0].rotation, 90);
      expect(decisions[0].reason, 'vertical_left');
      expect(decisions[0].verticalLines, 3);
      expect(decisions[0].totalLines, 3);
      expect(decisions[0].pageIndex, 0);

      expect(decisions[1].rotation, 270);
      expect(decisions[1].reason, 'vertical_right');
      expect(decisions[1].verticalLines, 3);

      expect(decisions[2].rotation, 0);
      expect(decisions[2].reason, 'horizontal');
      expect(decisions[2].verticalLines, 0);
      expect(decisions[2].totalLines, 3);

      expect(decisions[3].rotation, 0);
      expect(decisions[3].reason, 'no_text');
      expect(decisions[3].totalLines, 0);
    });

    test('меньшинство вертикальных строк и пустые строки игнорируются', () {
      final structured = PdfStructuredText(
        pages: <PdfTextPage>[
          PdfTextPage(
            pageIndex: 0,
            width: 595.28,
            height: 841.89,
            lines: <PdfTextLine>[
              _line(pageIndex: 0, x: 30, y: 10, width: 8, height: 40),
              _line(pageIndex: 0, x: 100, y: 100, width: 120, height: 10),
              _line(pageIndex: 0, x: 100, y: 120, width: 120, height: 10),
              _line(
                pageIndex: 0,
                text: '   ',
                x: 10,
                y: 10,
                width: 5,
                height: 50,
              ),
              _line(pageIndex: 0, text: '', x: 10, y: 10, width: 5, height: 50),
            ],
          ),
        ],
      );
      final decisions = PdfAutoRotateDetector.detect(
        geometries: const <PdfPageGeometry>[geometry],
        structured: structured,
      );
      expect(decisions.single.rotation, 0);
      expect(decisions.single.reason, 'horizontal');
      expect(decisions.single.verticalLines, 1);
      expect(decisions.single.totalLines, 3);
    });

    test('текст есть, а геометрии меньше — лишние страницы без текста', () {
      final structured = PdfStructuredText(
        pages: <PdfTextPage>[
          PdfTextPage(
            pageIndex: 0,
            width: 595.28,
            height: 841.89,
            lines: <PdfTextLine>[
              _line(pageIndex: 0, x: 30, y: 10, width: 8, height: 40),
            ],
          ),
        ],
      );
      final decisions = PdfAutoRotateDetector.detect(
        geometries: const <PdfPageGeometry>[geometry, geometry],
        structured: structured,
      );
      expect(decisions, hasLength(2));
      // Одна вертикальная строка из одной — порог 60 % достигнут.
      expect(decisions[0].rotation, 90);
      expect(decisions[1].rotation, 0);
      expect(decisions[1].reason, 'no_text');
    });

    test('structuredLines с pageIndex вне диапазона не ломают детектор', () {
      final structured = PdfStructuredText(
        pages: <PdfTextPage>[
          PdfTextPage(
            pageIndex: 5,
            width: 595.28,
            height: 841.89,
            lines: <PdfTextLine>[
              _line(pageIndex: 5, x: 30, y: 10, width: 8, height: 40),
            ],
          ),
        ],
      );
      final decisions = PdfAutoRotateDetector.detect(
        geometries: const <PdfPageGeometry>[geometry],
        structured: structured,
      );
      expect(decisions.single.rotation, 0);
      expect(decisions.single.reason, 'no_text');
    });
  });
}
