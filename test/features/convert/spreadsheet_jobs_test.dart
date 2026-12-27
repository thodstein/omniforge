import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/ocr/xlsx_writer.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:path/path.dart' as p;

import 'convert_job_harness.dart';

Uint8List _zipBytes(Map<String, List<int>> entries) {
  final archive = Archive();
  for (final entry in entries.entries) {
    archive.add(ArchiveFile.bytes(entry.key, entry.value));
  }
  return ZipEncoder().encodeBytes(archive);
}

Uint8List _templateDocxBytes() {
  const contentTypes =
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
      '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
      '<Default Extension="xml" ContentType="application/xml"/>'
      '<Override PartName="/word/document.xml" '
      'ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
      '</Types>';
  const rels =
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
      '<Relationship Id="rId1" '
      'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" '
      'Target="word/document.xml"/>'
      '</Relationships>';
  const documentXml =
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
      '<w:body><w:p><w:r><w:t xml:space="preserve">'
      'Уважаемый(ая) {{ФИО}}! Сумма: {Сумма} руб. {Неизвестное}'
      '</w:t></w:r></w:p></w:body></w:document>';
  return _zipBytes(<String, List<int>>{
    '[Content_Types].xml': utf8.encode(contentTypes),
    '_rels/.rels': utf8.encode(rels),
    'word/document.xml': utf8.encode(documentXml),
  });
}

Future<String> _docxDocumentXml(File file) async {
  final archive = ZipDecoder().decodeBytes(await file.readAsBytes());
  final entry = archive.findFile('word/document.xml');
  expect(entry, isNotNull, reason: 'В DOCX нет word/document.xml');
  return utf8.decode(entry!.readBytes()!);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ConvertJobHarness h;

  setUp(() async {
    h = await ConvertJobHarness.create();
  });

  tearDown(() async {
    await h.dispose();
  });

  group('spreadsheet.diff', () {
    test('реальный отчёт XLSX/CSV, сводка и метрики', () async {
      final left = await h.writeFile(
        'left.xlsx',
        XlsxWriter.write(
          sheets: <XlsxSheet>[
            XlsxSheet(
              name: 'Данные',
              rows: <List<Object?>>[
                <Object?>['A', 'B'],
                <Object?>['x', 1],
              ],
            ),
          ],
        ),
      );
      final right = await h.writeFile(
        'right.xlsx',
        XlsxWriter.write(
          sheets: <XlsxSheet>[
            XlsxSheet(
              name: 'Данные',
              rows: <List<Object?>>[
                <Object?>['A', 'B'],
                <Object?>['x', 2],
              ],
            ),
          ],
        ),
      );
      final leftBytes = await left.readAsBytes();
      final rightBytes = await right.readAsBytes();
      final job = await h.runJob('spreadsheet.diff', <String, Object?>{
        'left': left.path,
        'right': right.path,
      });
      final outputs = jobOutputs(job);
      expect(outputs, hasLength(2));
      expect(p.basename(outputs[0]), 'left_diff.xlsx');
      expect(p.basename(outputs[1]), 'left_diff.csv');
      final book = ZipDecoder().decodeBytes(
        await File(outputs[0]).readAsBytes(),
      );
      expect(
        book.files.map((entry) => entry.name),
        containsAll(<String>[
          'xl/worksheets/sheet1.xml',
          'xl/worksheets/sheet2.xml',
        ]),
      );
      final csvBytes = await File(outputs[1]).readAsBytes();
      expect(csvBytes.sublist(0, 3), <int>[0xEF, 0xBB, 0xBF]);
      final csv = utf8.decode(csvBytes.sublist(3));
      expect(csv, contains('Лист,Строка,Колонка,Тип,Было,Стало'));
      expect(csv, contains('Данные,2,B,изменено,1,2'));
      final metrics = jobMetrics(job);
      expect(metrics['total_changes'], 1);
      expect(metrics['has_changes'], true);
      expect(metrics['sheets'], <Object?>['Данные']);
      expect(metrics['sheet_count'], 1);
      expect(job.bytesIn, leftBytes.length + rightBytes.length);
      expect(
        job.bytesOut,
        await File(outputs[0]).length() + await File(outputs[1]).length(),
      );
      expect(await left.readAsBytes(), leftBytes);
      expect(await right.readAsBytes(), rightBytes);
      h.expectTempCleaned();
    });

    test('без изменений, outputDir и ошибки входа XLSX', () async {
      final workbook = XlsxWriter.write(
        sheets: <XlsxSheet>[
          XlsxSheet(
            name: 'Лист',
            rows: <List<Object?>>[
              <Object?>['Колонка'],
              <Object?>['Значение'],
            ],
          ),
        ],
      );
      final a = await h.writeFile('a.xlsx', workbook);
      final b = await h.writeFile('b.xlsx', workbook);
      final outDir = p.join(h.inputDir.path, 'diff_out');
      final same = await h.runJob('spreadsheet.diff', <String, Object?>{
        'left': a.path,
        'right': b.path,
        'outputDir': outDir,
      });
      final outputs = jobOutputs(same);
      expect(p.dirname(outputs[0]), outDir);
      expect(p.basename(outputs[0]), 'a_diff.xlsx');
      expect(p.basename(outputs[1]), 'a_diff.csv');
      final metrics = jobMetrics(same);
      expect(metrics['total_changes'], 0);
      expect(metrics['has_changes'], false);
      final csv = utf8.decode(
        (await File(outputs[1]).readAsBytes()).sublist(3),
      );
      expect(csv, 'Лист,Строка,Колонка,Тип,Было,Стало\r\n');

      final missing = await h.runJob('spreadsheet.diff', <String, Object?>{
        'left': a.path,
        'right': p.join(h.inputDir.path, 'nope.xlsx'),
      }, expectDone: false);
      expect(missing.status, JobStatus.failed);
      expect(missing.error ?? '', contains('не найден'));

      final invalid = await h.writeText('bad.xlsx', 'не xlsx');
      final bad = await h.runJob('spreadsheet.diff', <String, Object?>{
        'left': invalid.path,
        'right': b.path,
      }, expectDone: false);
      expect(bad.status, JobStatus.failed);
      expect(bad.error ?? '', contains('XLSX'));
      h.expectTempCleaned();
    });
  });

  group('spreadsheet.merge', () {
    test('appendRows, separateSheets, replace и base', () async {
      final a = await h.writeFile(
        'a.xlsx',
        XlsxWriter.write(
          sheets: <XlsxSheet>[
            XlsxSheet(
              name: 'Данные',
              rows: <List<Object?>>[
                <Object?>['Имя', 'Сумма'],
                <Object?>['А', 1],
              ],
            ),
          ],
        ),
      );
      final b = await h.writeFile(
        'b.xlsx',
        XlsxWriter.write(
          sheets: <XlsxSheet>[
            XlsxSheet(
              name: 'Данные',
              rows: <List<Object?>>[
                <Object?>['Имя', 'Сумма'],
                <Object?>['Б', 2],
              ],
            ),
          ],
        ),
      );
      final aBytes = await a.readAsBytes();
      final appendJob = await h.runJob('spreadsheet.merge', <String, Object?>{
        'inputs': <String>[a.path, b.path],
      });
      final appendOut = jobOutputs(appendJob).single;
      expect(p.basename(appendOut), 'a_merged.xlsx');
      final appendBook = ZipDecoder().decodeBytes(
        await File(appendOut).readAsBytes(),
      );
      expect(appendBook.files.length, greaterThan(3));
      final appendXml = utf8.decode(
        appendBook.findFile('xl/worksheets/sheet1.xml')!.readBytes()!,
      );
      expect(appendXml, contains('А'));
      expect(appendXml, contains('Б'));
      final appendMetrics = jobMetrics(appendJob);
      expect(appendMetrics['sheets'], 1);
      expect(appendMetrics['rows'], 3);
      expect(appendMetrics['warnings'], 0);
      expect(appendMetrics['strategy'], 'appendRows');
      expect(await a.readAsBytes(), aBytes);

      final c = await h.writeFile(
        'c.xlsx',
        XlsxWriter.write(
          sheets: <XlsxSheet>[
            XlsxSheet(
              name: 'Лист',
              rows: <List<Object?>>[
                <Object?>['H'],
                <Object?>['1'],
              ],
            ),
          ],
        ),
      );
      final d = await h.writeFile(
        'd.xlsx',
        XlsxWriter.write(
          sheets: <XlsxSheet>[
            XlsxSheet(
              name: 'Лист',
              rows: <List<Object?>>[
                <Object?>['H'],
                <Object?>['2'],
              ],
            ),
          ],
        ),
      );
      final separateJob = await h.runJob('spreadsheet.merge', <String, Object?>{
        'inputs': <String>[c.path, d.path],
        'strategy': 'separateSheets',
      });
      final separateMetrics = jobMetrics(separateJob);
      expect(separateMetrics['sheets'], 2);
      expect(separateMetrics['rows'], 4);
      expect(separateMetrics['strategy'], 'separateSheets');
      expect(separateMetrics['warnings'], 0);

      final base = await h.writeFile(
        'base.xlsx',
        XlsxWriter.write(
          sheets: <XlsxSheet>[
            XlsxSheet(
              name: 'Основа',
              rows: <List<Object?>>[
                <Object?>['H'],
                <Object?>['v'],
              ],
            ),
          ],
        ),
      );
      final withBase = await h.runJob('spreadsheet.merge', <String, Object?>{
        'inputs': <String>[a.path, b.path],
        'base': base.path,
        'strategy': 'appendRows',
        'outputDir': p.join(h.inputDir.path, 'merged_out'),
      });
      final baseMetrics = jobMetrics(withBase);
      expect(baseMetrics['sheets'], 2);
      expect(baseMetrics['rows'], 5);
      expect(
        p.dirname(jobOutputs(withBase).single),
        p.join(h.inputDir.path, 'merged_out'),
      );
      h.expectTempCleaned();
    });

    test('предупреждения, replace и ошибки валидации/входа', () async {
      final w1 = await h.writeFile(
        'w1.xlsx',
        XlsxWriter.write(
          sheets: <XlsxSheet>[
            XlsxSheet(
              name: 'Данные',
              rows: <List<Object?>>[
                <Object?>['A', 'B'],
                <Object?>['1', '2'],
              ],
            ),
          ],
        ),
      );
      final w2 = await h.writeFile(
        'w2.xlsx',
        XlsxWriter.write(
          sheets: <XlsxSheet>[
            XlsxSheet(
              name: 'Данные',
              rows: <List<Object?>>[
                <Object?>['A', 'A'],
                <Object?>['3', '4'],
              ],
            ),
          ],
        ),
      );
      final warned = await h.runJob('spreadsheet.merge', <String, Object?>{
        'inputs': <String>[w1.path, w2.path],
      });
      expect(jobMetrics(warned)['warnings'], 1);
      final logs = await h.logsOf(warned.id);
      expect(logs.any((log) => log.message.contains('позиционно')), isTrue);

      final replaceJob = await h.runJob('spreadsheet.merge', <String, Object?>{
        'inputs': <String>[w1.path, w2.path],
        'strategy': 'replace',
      });
      expect(jobMetrics(replaceJob)['strategy'], 'replace');
      expect(jobMetrics(replaceJob)['rows'], 2);

      final single = await h.runJob('spreadsheet.merge', <String, Object?>{
        'inputs': <String>[w1.path],
      }, expectDone: false);
      expect(single.status, JobStatus.failed);
      expect(single.error ?? '', contains('не менее двух'));

      final badStrategy = await h.runJob('spreadsheet.merge', <String, Object?>{
        'inputs': <String>[w1.path, w2.path],
        'strategy': 'unknown',
      }, expectDone: false);
      expect(badStrategy.status, JobStatus.failed);
      expect(badStrategy.error ?? '', contains('Неизвестная стратегия'));

      final missing = await h.runJob('spreadsheet.merge', <String, Object?>{
        'inputs': <String>[w1.path, p.join(h.inputDir.path, 'nope.xlsx')],
      }, expectDone: false);
      expect(missing.status, JobStatus.failed);
      expect(missing.error ?? '', contains('не найден'));
      h.expectTempCleaned();
    });
  });

  group('spreadsheet.mailMerge', () {
    test(
      'генерация DOCX по XLSX, плейсхолдеры, предупреждения и метрики',
      () async {
        final template = await h.writeFile(
          'dogovor.docx',
          _templateDocxBytes(),
        );
        final templateBytes = await template.readAsBytes();
        final data = await h.writeFile(
          'data.xlsx',
          XlsxWriter.write(
            sheets: <XlsxSheet>[
              XlsxSheet(
                name: 'Данные',
                rows: <List<Object?>>[
                  <Object?>['ФИО', 'Сумма'],
                  <Object?>['Иванов Иван', 1250.5],
                  <Object?>['Петров Пётр', 500],
                ],
              ),
            ],
          ),
        );
        final dataBytes = await data.readAsBytes();
        final job = await h.runJob('spreadsheet.mailMerge', <String, Object?>{
          'template': template.path,
          'data': data.path,
        });
        final outputs = jobOutputs(job);
        expect(outputs, hasLength(2));
        final targetDir = p.join(h.inputDir.path, 'dogovor_mailmerge');
        expect(outputs[0], p.join(targetDir, 'dogovor_1.docx'));
        expect(outputs[1], p.join(targetDir, 'dogovor_2.docx'));
        final firstXml = await _docxDocumentXml(File(outputs[0]));
        expect(
          firstXml,
          contains(
            'Уважаемый(ая) Иванов Иван! Сумма: 1250.5 руб. {Неизвестное}',
          ),
        );
        final secondXml = await _docxDocumentXml(File(outputs[1]));
        expect(
          secondXml,
          contains('Уважаемый(ая) Петров Пётр! Сумма: 500 руб. {Неизвестное}'),
        );
        expect(await template.readAsBytes(), templateBytes);
        expect(await data.readAsBytes(), dataBytes);
        final metrics = jobMetrics(job);
        expect(metrics['rows'], 2);
        expect(metrics['files'], 2);
        expect(metrics['warnings'], 1);
        expect(job.bytesIn, templateBytes.length + dataBytes.length);
        expect(
          job.bytesOut,
          await File(outputs[0]).length() + await File(outputs[1]).length(),
        );
        final logs = await h.logsOf(job.id);
        expect(
          logs.any((log) => log.message.contains('Неизвестный плейсхолдер')),
          isTrue,
        );
        h.expectTempCleaned();
      },
    );

    test('outputDir, fileNameTemplate, sheetName, коллизии имён', () async {
      final template = await h.writeFile('akt.docx', _templateDocxBytes());
      final data = await h.writeFile(
        'multi.xlsx',
        XlsxWriter.write(
          sheets: <XlsxSheet>[
            XlsxSheet(
              name: 'Первый',
              rows: <List<Object?>>[
                <Object?>['ФИО', 'Сумма'],
                <Object?>['Не тот', 1],
              ],
            ),
            XlsxSheet(
              name: 'Второй',
              rows: <List<Object?>>[
                <Object?>['ФИО', 'Сумма'],
                <Object?>['Нужный', 2],
              ],
            ),
          ],
        ),
      );
      final outDir = p.join(h.inputDir.path, 'merge_out');
      final existing = File(p.join(outDir, 'Акт_1.docx'));
      await existing.parent.create(recursive: true);
      await existing.writeAsString('старый документ');
      final job = await h.runJob('spreadsheet.mailMerge', <String, Object?>{
        'template': template.path,
        'data': data.path,
        'outputDir': outDir,
        'fileNameTemplate': 'Акт_{row}',
        'sheetName': 'Второй',
      });
      final outputs = jobOutputs(job);
      expect(outputs, hasLength(1));
      expect(outputs.single, p.join(outDir, 'Акт_1_2.docx'));
      expect(await existing.readAsString(), 'старый документ');
      final xml = await _docxDocumentXml(File(outputs.single));
      expect(xml, contains('Уважаемый(ая) Нужный! Сумма: 2 руб.'));
      expect(jobMetrics(job)['files'], 1);
      expect(jobMetrics(job)['rows'], 1);
      h.expectTempCleaned();
    });

    test('ошибки: отсутствующие файлы, битый DOCX/XLSX, нет листа', () async {
      final template = await h.writeFile('tpl.docx', _templateDocxBytes());
      final data = await h.writeFile(
        'rows.xlsx',
        XlsxWriter.write(
          sheets: <XlsxSheet>[
            XlsxSheet(
              name: 'Лист',
              rows: <List<Object?>>[
                <Object?>['ФИО'],
                <Object?>['Иван'],
              ],
            ),
          ],
        ),
      );
      final missing = await h.runJob('spreadsheet.mailMerge', <String, Object?>{
        'template': p.join(h.inputDir.path, 'no.docx'),
        'data': data.path,
      }, expectDone: false);
      expect(missing.status, JobStatus.failed);
      expect(missing.error ?? '', contains('не найден'));

      final badSheet = await h.runJob(
        'spreadsheet.mailMerge',
        <String, Object?>{
          'template': template.path,
          'data': data.path,
          'sheetName': 'Нет такого',
          'outputDir': p.join(h.inputDir.path, 'never_created'),
        },
        expectDone: false,
      );
      expect(badSheet.status, JobStatus.failed);
      expect(badSheet.error ?? '', contains('Нет такого'));
      expect(
        Directory(p.join(h.inputDir.path, 'never_created')).existsSync(),
        isFalse,
      );

      final invalidDocx = await h.writeText('bad.docx', 'не docx');
      final badDocx = await h.runJob('spreadsheet.mailMerge', <String, Object?>{
        'template': invalidDocx.path,
        'data': data.path,
      }, expectDone: false);
      expect(badDocx.status, JobStatus.failed);
      expect(badDocx.error ?? '', contains('DOCX'));

      final invalidXlsx = await h.writeText('bad_data.xlsx', 'не xlsx');
      final badXlsx = await h.runJob('spreadsheet.mailMerge', <String, Object?>{
        'template': template.path,
        'data': invalidXlsx.path,
      }, expectDone: false);
      expect(badXlsx.status, JobStatus.failed);
      expect(badXlsx.error ?? '', contains('XLSX'));
      h.expectTempCleaned();
    });
  });

  group('spreadsheet.diff/merge CSV и TSV', () {
    test('CSV diff: сравнивает таблицы и создаёт XLSX/CSV-отчёты', () async {
      final left = await h.writeText('left.csv', 'Код,Сумма\nA,100\nB,200\n');
      final right = await h.writeText('right.csv', 'Код,Сумма\nA,100\nB,250\n');
      final job = await h.runJob('spreadsheet.diff', <String, Object?>{
        'left': left.path,
        'right': right.path,
      });
      final outputs = jobOutputs(job);
      expect(outputs, hasLength(2));
      expect(p.basename(outputs[0]), 'left_diff.xlsx');
      expect(p.basename(outputs[1]), 'left_diff.csv');
      expect(jobMetrics(job)['total_changes'], greaterThan(0));
      expect(
        utf8.decode(await File(outputs[1]).readAsBytes()),
        contains('250'),
      );
      h.expectTempCleaned();
    });

    test('CSV merge: объединяет строки CSV/TSV в XLSX', () async {
      final a = await h.writeText('a.csv', 'Код,Сумма\nA,100\n');
      final b = await h.writeText('b.tsv', 'Код\tСумма\nB\t200\n');
      final job = await h.runJob('spreadsheet.merge', <String, Object?>{
        'inputs': <String>[a.path, b.path],
        'strategy': 'appendRows',
      });
      final outputs = jobOutputs(job);
      expect(outputs, hasLength(1));
      expect(p.basename(outputs.single), 'a_merged.xlsx');
      expect(await File(outputs.single).length(), greaterThan(100));
      expect(jobMetrics(job)['rows'], greaterThanOrEqualTo(2));
      h.expectTempCleaned();
    });

    test('неподдерживаемый формат в diff → понятная ошибка', () async {
      final a = await h.writeText('a.txt', 'not a table');
      final b = await h.writeText('b.csv', 'A\n1\n');
      final job = await h.runJob('spreadsheet.diff', <String, Object?>{
        'left': a.path,
        'right': b.path,
      }, expectDone: false);
      expect(job.status, JobStatus.failed);
      expect(job.error ?? '', contains('XLSX, CSV или TSV'));
      h.expectTempCleaned();
    });
  });
}
