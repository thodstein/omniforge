import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/extract/metadata_writer.dart';
import 'package:omniforge/core/extract/requisites_extractor.dart';
import 'package:path/path.dart' as p;

void main() {
  group('OmniforgeJsonBuilder', () {
    late Directory tempDir;
    late File sourceFile;
    late File outputFile;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp(
        'omniforge_metadata_test_',
      );
      sourceFile = File(p.join(tempDir.path, 'IMG_20241024_173012.jpg'));
      await sourceFile.writeAsBytes(
        utf8.encode('исходник изображения'),
        flush: true,
      );
      outputFile = File(p.join(tempDir.path, 'IMG_20241024_173012.pdf'));
      await outputFile.writeAsBytes(
        utf8.encode('%PDF-1.4 тестовый документ'),
        flush: true,
      );
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('build: структура по контракту и значения из параметров', () {
      const text =
          'ДОГОВОР ОКАЗАНИЯ УСЛУГ № 148/24 от 24 октября 2024 г.\n'
          'Исполнитель: Иванов Иван Иванович\n'
          'ООО «Ромашка», ИНН 7707083893, КПП 770201001\n'
          'Итого: 12 500,00 руб. НДС 20% — 2 500,00 руб.';
      final requisites = RequisitesExtractor.extract(text);
      final sourceBytes = sourceFile.readAsBytesSync();
      final outputBytes = outputFile.readAsBytesSync();
      final map = OmniforgeJsonBuilder.build(
        sourcePath: sourceFile.path,
        outputPath: outputFile.path,
        jobId: 'job_test_1',
        requisites: requisites,
        ocrText: text,
        engine: 'RapidOCR-json',
        language: 'ru+en',
        confidence: 0.964,
        extra: <String, Object?>{
          'pipeline_used': 'receipts_and_contracts_standard',
          'custom_note': 'ok',
          'output': <String, Object?>{
            'page_count': 2,
            'is_searchable_pdf': true,
            'is_pdfa': false,
          },
          'ocr': <String, Object?>{
            'has_tables': true,
            'text_file_path': r'C:\Archive\IMG_20241024_173012.txt',
          },
          'extracted_entities': <String, Object?>{'custom_flag': true},
        },
      );

      expect(map[r'$schema'], OmniforgeJsonBuilder.schemaUrl);
      expect(map['schema_version'], '1.0');
      expect(map['job_id'], 'job_test_1');
      expect(
        map['processed_at'] as String,
        matches(RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$')),
      );
      expect(map['pipeline_used'], 'receipts_and_contracts_standard');
      expect(map['custom_note'], 'ok');

      final source = map['source']! as Map<String, Object?>;
      expect(source['original_filename'], 'IMG_20241024_173012.jpg');
      expect(source['original_size_bytes'], sourceBytes.length);
      expect(source['original_sha256'], sha256.convert(sourceBytes).toString());

      final output = map['output']! as Map<String, Object?>;
      expect(output['filename'], 'IMG_20241024_173012.pdf');
      expect(output['path'], p.normalize(File(outputFile.path).absolute.path));
      expect(output['mime_type'], 'application/pdf');
      expect(output['size_bytes'], outputBytes.length);
      expect(output['sha256'], sha256.convert(outputBytes).toString());
      expect(output['page_count'], 2);
      expect(output['is_searchable_pdf'], isTrue);
      expect(output['is_pdfa'], isFalse);

      final ocr = map['ocr']! as Map<String, Object?>;
      expect(ocr['engine'], 'RapidOCR-json');
      expect(ocr['languages'], <String>['ru', 'en']);
      expect(ocr['confidence_avg'], 0.964);
      expect(ocr['has_tables'], isTrue);
      expect(ocr['text_file_path'], r'C:\Archive\IMG_20241024_173012.txt');
      expect(ocr['full_text_snippet'], contains('ДОГОВОР ОКАЗАНИЯ УСЛУГ'));

      final entities = map['extracted_entities']! as Map<String, Object?>;
      expect(entities['detected_category'], 'contract');
      expect(entities['pii_redacted'], isFalse);
      expect(entities['custom_flag'], isTrue);
      expect(entities['keywords'], isA<List<Object?>>());

      final dates = entities['dates_found']! as List<Object?>;
      final firstDate = dates.first! as Map<String, Object?>;
      expect(firstDate['date_iso'], '2024-10-24');
      expect(firstDate['type'], 'issue_date');
      expect(firstDate['raw_text'], contains('24 октября 2024'));

      final numbers = entities['document_numbers']! as List<Object?>;
      final firstNumber = numbers.first! as Map<String, Object?>;
      expect(firstNumber['category'], 'contract_number');
      expect(firstNumber['value'], '148/24');
      expect(firstNumber['context'], 'ДОГОВОР ОКАЗАНИЯ УСЛУГ № 148/24');

      expect(entities['vat_rate'], 20);
      expect(entities['vat_amount'], '2500.00');
      expect(entities['amounts'], isA<List<Object?>>());
      expect(entities['bank_details'], isA<Map<String, Object?>>());
      expect(entities['organizations'], isA<List<Object?>>());
      expect(entities['persons'], isA<List<Object?>>());
      expect(entities['entities'], isA<List<Object?>>());
    });

    test('build: отсутствующие файлы и значения по умолчанию', () {
      final missingSource = p.join(tempDir.path, 'missing.bin');
      final map = OmniforgeJsonBuilder.build(
        sourcePath: missingSource,
        requisites: RequisitesExtractor.extract(''),
      );
      expect(map['job_id'] as String, startsWith('job_'));
      expect(map['pipeline_used'], 'standard');
      expect(map['output'], isNull);
      final source = map['source']! as Map<String, Object?>;
      expect(source['original_filename'], 'missing.bin');
      expect(source['original_size_bytes'], isNull);
      expect(source['original_sha256'], isNull);
      final ocr = map['ocr']! as Map<String, Object?>;
      expect(ocr['languages'], <String>[]);
      expect(ocr['full_text_snippet'], isNull);
      final entities = map['extracted_entities']! as Map<String, Object?>;
      expect(entities['dates_found'], isEmpty);
      expect(entities['detected_category'], 'other');
      expect(entities['pii_redacted'], isFalse);
    });

    test('suggestedSidecarPath: рядом с исходником и в каталоге', () {
      final sidecar = OmniforgeJsonBuilder.suggestedSidecarPath(
        sourceFile.path,
      );
      expect(
        sidecar,
        p.join(tempDir.path, 'IMG_20241024_173012.jpg.omniforge.json'),
      );
      expect(sidecar, isNot(sourceFile.path));
      expect(p.basename(sidecar), endsWith('.omniforge.json'));

      final customDir = p.join(tempDir.path, 'meta');
      final inCustomDir = OmniforgeJsonBuilder.suggestedSidecarPath(
        sourceFile.path,
        outputDir: customDir,
      );
      expect(
        inCustomDir,
        p.join(customDir, 'IMG_20241024_173012.jpg.omniforge.json'),
      );
    });

    test(
      'write: атомарная запись, UTF-8, pretty JSON и экранирование',
      () async {
        final sidecar = File(
          OmniforgeJsonBuilder.suggestedSidecarPath(outputFile.path),
        );
        const snippet = 'Привет "мир" \\ строка\nвторая';
        final requisites = RequisitesExtractor.extract(
          'ДОГОВОР № 148/24 от 24 октября 2024 г.',
        );
        await OmniforgeJsonBuilder.write(
          sidecar,
          sourcePath: sourceFile.path,
          outputPath: outputFile.path,
          jobId: 'job_write_1',
          requisites: requisites,
          ocrText: snippet,
          engine: 'RapidOCR-json',
          language: 'ru, en',
          confidence: 0.9,
        );

        expect(await sidecar.exists(), isTrue);
        final rawBytes = await sidecar.readAsBytes();
        final content = utf8.decode(rawBytes);
        expect(content.endsWith('\n'), isTrue);
        expect(content.contains('Привет'), isTrue);
        expect(
          content.contains(r'\u041f'),
          isFalse,
          reason: 'кириллица не должна экранироваться в \\uXXXX',
        );
        expect(content.contains('\n  "schema_version": "1.0"'), isTrue);

        final decoded = jsonDecode(content) as Map<String, dynamic>;
        expect(decoded[r'$schema'], OmniforgeJsonBuilder.schemaUrl);
        expect(decoded['job_id'], 'job_write_1');
        final ocr = decoded['ocr'] as Map<String, dynamic>;
        expect(ocr['languages'], <String>['ru', 'en']);
        expect(ocr['full_text_snippet'], snippet);
        final output = decoded['output'] as Map<String, dynamic>;
        expect(output['filename'], 'IMG_20241024_173012.pdf');

        final leftovers = tempDir
            .listSync()
            .map((entity) => p.basename(entity.path))
            .where((name) => name.contains('.tmp_'))
            .toList();
        expect(leftovers, isEmpty);
      },
    );

    test(
      'write: перезапись существующего sidecar без временных файлов',
      () async {
        final sidecar = File(
          p.join(tempDir.path, 'IMG_20241024_173012.pdf.omniforge.json'),
        );
        final first = RequisitesExtractor.extract(
          'ДОГОВОР № 148/24 от 24 октября 2024 г.',
        );
        await OmniforgeJsonBuilder.write(
          sidecar,
          sourcePath: sourceFile.path,
          outputPath: outputFile.path,
          jobId: 'job_first',
          requisites: first,
        );
        final second = RequisitesExtractor.extract('');
        await OmniforgeJsonBuilder.write(
          sidecar,
          sourcePath: sourceFile.path,
          outputPath: outputFile.path,
          jobId: 'job_second',
          requisites: second,
        );

        final decoded =
            jsonDecode(await sidecar.readAsString()) as Map<String, dynamic>;
        expect(decoded['job_id'], 'job_second');
        final entities = decoded['extracted_entities'] as Map<String, dynamic>;
        expect(entities['dates_found'], isEmpty);
        expect(
          tempDir
              .listSync()
              .map((entity) => p.basename(entity.path))
              .where((name) => name.contains('.tmp_')),
          isEmpty,
        );
        expect(
          tempDir
              .listSync()
              .map((entity) => p.basename(entity.path))
              .where((name) => name.endsWith('.omniforge.json'))
              .length,
          1,
        );
      },
    );

    test('write: нельзя писать sidecar поверх исходного файла', () async {
      final empty = RequisitesExtractor.extract('');
      await expectLater(
        OmniforgeJsonBuilder.write(
          sourceFile,
          sourcePath: sourceFile.path,
          requisites: empty,
        ),
        throwsArgumentError,
      );
    });
  });
}
