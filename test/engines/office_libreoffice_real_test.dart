import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/engines/office/libreoffice_engine.dart';
import 'package:omniforge/engines/sidecar/sidecar_paths.dart';
import 'package:path/path.dart' as p;

Uint8List _minimalDocx(String text) {
  final archive = Archive();
  void add(String name, String body) {
    final data = Uint8List.fromList(utf8.encode(body));
    archive.addFile(ArchiveFile(name, data.length, data));
  }

  add(
    '[Content_Types].xml',
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
        '</Types>',
  );
  add(
    '_rels/.rels',
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>'
        '</Relationships>',
  );
  add(
    'word/document.xml',
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
        '<w:body><w:p><w:r><w:t>$text</w:t></w:r></w:p></w:body></w:document>',
  );
  return Uint8List.fromList(ZipEncoder().encodeBytes(archive));
}

void main() {
  test(
    'LibreOffice 26 реально конвертирует DOCX/CSV/XLSX/PPTX в PDF/XLSX',
    () async {
      final paths = SidecarPaths.locate();
      final sandbox = await Directory.systemTemp.createTemp(
        'omniforge_lo_real_',
      );
      final engine = LibreOfficeEngine(
        paths: paths,
        tempRoot: Directory(p.join(sandbox.path, 'tmp')),
      );
      addTearDown(() async {
        await engine.dispose();
        if (await sandbox.exists()) await sandbox.delete(recursive: true);
      });
      if (!engine.isInstalled) {
        // На Linux CI LibreOffice отсутствует — тест честно пропускается.
        return;
      }

      final health = await engine.probe();
      expect(health.available, isTrue, reason: health.message);
      expect(health.version, isNotNull);
      expect(
        RegExp(r'^\d+\.\d+').hasMatch(health.version!),
        isTrue,
        reason: 'Версия: ${health.version}',
      );

      // DOCX (минимальный OOXML) → PDF.
      final docx = File(p.join(sandbox.path, 'sample.docx'));
      await docx.writeAsBytes(_minimalDocx('Привет, OmniForge!'), flush: true);
      final pdf = File(p.join(sandbox.path, 'sample.pdf'));
      await engine.convert(docx, pdf, targetFormat: 'pdf');
      expect(await pdf.exists(), isTrue);
      final pdfBytes = await pdf.readAsBytes();
      expect(pdfBytes.length, greaterThan(1000));
      expect(ascii.decode(pdfBytes.sublist(0, 5)), '%PDF-');

      // CSV → XLSX → PDF (Calc-категория).
      final csv = File(p.join(sandbox.path, 'table.csv'));
      await csv.writeAsString(
        'Товар;Сумма\nАльфа;100\nБета;250\n',
        encoding: utf8,
        flush: true,
      );
      final xlsx = File(p.join(sandbox.path, 'table.xlsx'));
      await engine.convert(csv, xlsx, targetFormat: 'xlsx');
      expect(await xlsx.exists(), isTrue);
      expect((await xlsx.readAsBytes()).sublist(0, 2), <int>[0x50, 0x4B]);
      final xlsxPdf = File(p.join(sandbox.path, 'table.pdf'));
      await engine.convert(xlsx, xlsxPdf, targetFormat: 'pdf');
      expect(await xlsxPdf.exists(), isTrue);
      expect(await xlsxPdf.length(), greaterThan(1000));

      // PPTX через Pandoc (если доступен) → PDF (Impress-категория).
      final pandoc = File(p.join(paths.enginesDir.path, 'pandoc.exe'));
      if (Platform.isWindows && pandoc.existsSync()) {
        final md = File(p.join(sandbox.path, 'slides.md'));
        await md.writeAsString(
          '# OmniForge\n\n---\n\n## Слайд 2\n\nТекст\n',
          flush: true,
        );
        final pptx = File(p.join(sandbox.path, 'slides.pptx'));
        final result = await Process.run(pandoc.path, <String>[
          md.path,
          '-o',
          pptx.path,
        ]);
        expect(result.exitCode, 0, reason: '${result.stderr}');
        final pptxPdf = File(p.join(sandbox.path, 'slides.pdf'));
        await engine.convert(pptx, pptxPdf, targetFormat: 'pdf');
        expect(await pptxPdf.exists(), isTrue);
        expect(await pptxPdf.length(), greaterThan(1000));
      }
    },
    skip: !Platform.isWindows,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
