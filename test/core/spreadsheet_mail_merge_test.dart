import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/ocr/xlsx_writer.dart';
import 'package:omniforge/core/spreadsheet/mail_merge.dart';
import 'package:omniforge/core/spreadsheet/xlsx_table.dart';
import 'package:xml/xml.dart' as xml;

const String _contentTypesXml =
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
    '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
    '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
    '<Default Extension="xml" ContentType="application/xml"/>'
    '<Override PartName="/word/document.xml" '
    'ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
    '<Override PartName="/word/header1.xml" '
    'ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.header+xml"/>'
    '</Types>';

const String _rootRelsXml =
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
    '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
    '<Relationship Id="rId1" '
    'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" '
    'Target="word/document.xml"/>'
    '</Relationships>';

const String _documentXml =
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
    '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
    '<w:body>'
    '<w:p>'
    '<w:r><w:t xml:space="preserve">Уважаемый(ая) {{</w:t></w:r>'
    '<w:r><w:rPr><w:b/></w:rPr><w:t>ФИО</w:t></w:r>'
    '<w:r><w:t xml:space="preserve">}}!</w:t></w:r>'
    '<w:r><w:t xml:space="preserve"> Сумма: {Сумма} руб. (строка)</w:t></w:r>'
    '</w:p>'
    '<w:p>'
    '<w:r><w:t xml:space="preserve">Комментарий: {{ Примечание }}</w:t></w:r>'
    '<w:r><w:t xml:space="preserve"> и {Неизвестное}</w:t></w:r>'
    '</w:p>'
    '<w:p>'
    '<w:r><w:t>Без замен</w:t></w:r>'
    '<w:r><w:tab/><w:t xml:space="preserve"> и табуляции</w:t></w:r>'
    '<w:r><w:br/><w:t>после разрыва</w:t></w:r>'
    '</w:p>'
    '</w:body>'
    '</w:document>';

const String _headerXml =
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
    '<w:hdr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
    '<w:p><w:r><w:t>Договор № {Номер} — {{ФИО}}</w:t></w:r></w:p>'
    '</w:hdr>';

const String _settingsXml =
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
    '<w:settings xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"/>';

Uint8List _buildZip(Map<String, String> parts) {
  final archive = Archive();
  for (final entry in parts.entries) {
    archive.add(ArchiveFile.string(entry.key, entry.value));
  }
  return ZipEncoder().encodeBytes(archive);
}

Map<String, String> _templateParts({
  String document = _documentXml,
  String header = _headerXml,
}) {
  return <String, String>{
    '[Content_Types].xml': _contentTypesXml,
    '_rels/.rels': _rootRelsXml,
    'word/document.xml': document,
    'word/header1.xml': header,
    'word/settings.xml': _settingsXml,
  };
}

Future<File> _writeTemplate(Directory dir, Map<String, String> parts) async {
  final file = File('${dir.path}${Platform.pathSeparator}Шаблон.docx');
  await file.writeAsBytes(_buildZip(parts));
  return file;
}

List<xml.XmlElement> _elementsByLocal(xml.XmlNode root, String local) {
  final result = <xml.XmlElement>[];
  void visit(xml.XmlNode node) {
    if (node is xml.XmlElement) {
      if (node.name.local == local) result.add(node);
      for (final child in node.children) {
        visit(child);
      }
    }
  }

  visit(root);
  return result;
}

List<String> _paragraphTexts(String xmlSource) {
  final doc = xml.XmlDocument.parse(xmlSource);
  return _elementsByLocal(
    doc.rootElement,
    'p',
  ).map((paragraph) => paragraph.innerText).toList(growable: false);
}

String _partText(Archive archive, String name) {
  final file = archive.findFile(name);
  expect(file, isNotNull, reason: 'Нет части $name');
  return utf8.decode(file!.readBytes()!);
}

void main() {
  late Directory sandbox;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp(
      'omniforge_mail_merge_test_',
    );
  });

  tearDown(() async {
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  test(
    'Mail Merge: подстановка по XLSX, разбитые раны, экранирование, header',
    () async {
      final template = await _writeTemplate(sandbox, _templateParts());
      final originalTemplateBytes = await template.readAsBytes();
      final dataXlsx = File(
        '${sandbox.path}${Platform.pathSeparator}data.xlsx',
      );
      await dataXlsx.writeAsBytes(
        XlsxWriter.write(
          sheets: <XlsxSheet>[
            XlsxSheet(
              name: 'Данные',
              rows: <List<Object?>>[
                <Object?>['ФИО', 'Сумма', 'Примечание', 'Номер'],
                <Object?>[
                  'Иванов Иван',
                  1250.5,
                  'ООО "Ромашка" & <Ко> \'тест\'',
                  'A-1',
                ],
                <Object?>['Петров Пётр', 500, null, 'Б/2'],
                <Object?>['Сидорова Анна', 0, '', 'В-3'],
              ],
            ),
          ],
        ),
      );
      final outputDir = Directory(
        '${sandbox.path}${Platform.pathSeparator}out',
      );

      final result = await MailMerge.run(
        templateDocx: template,
        dataXlsx: dataXlsx,
        outputDir: outputDir,
        fileNameTemplate: 'Договор_{Номер}_{row}',
      );

      expect(result.rowCount, 3);
      expect(result.files, hasLength(3));
      expect(result.files.map((file) => file.uri.pathSegments.last), <String>[
        'Договор_A-1_1.docx',
        'Договор_Б_2_2.docx',
        'Договор_В-3_3.docx',
      ]);
      expect(result.warnings, hasLength(1));
      expect(result.warnings.single, contains('Неизвестное'));

      final entries = await outputDir.list().toList();
      expect(entries, hasLength(3));
      expect(
        (await template.readAsBytes()).length,
        originalTemplateBytes.length,
      );

      final expected =
          <
            ({
              String fio,
              String amount,
              String comment,
              String number,
              String headerLine,
              String commentLine,
            })
          >[
            (
              fio: 'Иванов Иван',
              amount: '1250.5',
              comment: 'ООО "Ромашка" & <Ко> \'тест\'',
              number: 'A-1',
              headerLine: 'Договор № A-1 — Иванов Иван',
              commentLine:
                  'Комментарий: ООО "Ромашка" & <Ко> \'тест\' и {Неизвестное}',
            ),
            (
              fio: 'Петров Пётр',
              amount: '500',
              comment: '',
              number: 'Б/2',
              headerLine: 'Договор № Б/2 — Петров Пётр',
              commentLine: 'Комментарий:  и {Неизвестное}',
            ),
            (
              fio: 'Сидорова Анна',
              amount: '0',
              comment: '',
              number: 'В-3',
              headerLine: 'Договор № В-3 — Сидорова Анна',
              commentLine: 'Комментарий:  и {Неизвестное}',
            ),
          ];

      final templateArchive = ZipDecoder().decodeBytes(originalTemplateBytes);
      final templateNames = templateArchive.files
          .map((file) => file.name)
          .toList(growable: false);

      for (var i = 0; i < result.files.length; i++) {
        final file = result.files[i];
        expect(await file.exists(), isTrue);
        final bytes = await file.readAsBytes();
        final archive = ZipDecoder().decodeBytes(bytes);
        expect(
          archive.files.map((entry) => entry.name).toList(growable: false),
          templateNames,
        );
        expect(_partText(archive, '[Content_Types].xml'), _contentTypesXml);
        expect(_partText(archive, '_rels/.rels'), _rootRelsXml);
        expect(_partText(archive, 'word/settings.xml'), _settingsXml);

        final documentXml = _partText(archive, 'word/document.xml');
        final document = xml.XmlDocument.parse(documentXml);
        final paragraphs = _paragraphTexts(documentXml);
        expect(paragraphs, hasLength(3));
        expect(
          paragraphs[0],
          'Уважаемый(ая) ${expected[i].fio}! '
          'Сумма: ${expected[i].amount} руб. (строка)',
        );
        expect(paragraphs[1], expected[i].commentLine);
        expect(paragraphs[2], 'Без замен и табуляциипосле разрыва');

        final paragraphElements = _elementsByLocal(document.rootElement, 'p');
        final firstRuns = _elementsByLocal(
          paragraphElements[0],
          't',
        ).map((element) => element.innerText).toList(growable: false);
        expect(firstRuns, hasLength(4));
        expect(firstRuns.where((text) => text.isNotEmpty), hasLength(1));
        expect(firstRuns.first, paragraphs[0]);

        final secondRuns = _elementsByLocal(
          paragraphElements[1],
          't',
        ).map((element) => element.innerText).toList(growable: false);
        expect(secondRuns, hasLength(2));
        expect(secondRuns.first, paragraphs[1]);
        expect(secondRuns[1], isEmpty);

        final thirdRuns = _elementsByLocal(
          paragraphElements[2],
          't',
        ).map((element) => element.innerText).toList(growable: false);
        expect(thirdRuns, <String>[
          'Без замен',
          ' и табуляции',
          'после разрыва',
        ]);
        expect(_elementsByLocal(document.rootElement, 'tab'), hasLength(1));
        expect(_elementsByLocal(document.rootElement, 'br'), hasLength(1));

        if (i == 0) {
          expect(documentXml, contains('&amp;'));
          expect(documentXml, contains('&lt;Ко'));
          expect(documentXml, isNot(contains('"Ромашка" & <Ко>')));
        }

        final headerXml = _partText(archive, 'word/header1.xml');
        final headerParagraphs = _paragraphTexts(headerXml);
        expect(headerParagraphs, <String>[expected[i].headerLine]);
      }
    },
  );

  test('Mail Merge: default-имена, пропуск пустых строк, rows-источник, коллизии и overwrite', () async {
    final template = await _writeTemplate(sandbox, _templateParts());
    final outputDir = Directory(
      '${sandbox.path}${Platform.pathSeparator}default_out',
    );
    await outputDir.create(recursive: true);
    final existing = File(
      '${outputDir.path}${Platform.pathSeparator}Шаблон_1.docx',
    );
    await existing.writeAsString('existing');

    final rows = <List<Object?>>[
      <Object?>['ФИО', 'Сумма'],
      <Object?>['Первый', 10],
      <Object?>[null, ''],
      <Object?>['Второй', 20],
    ];
    final result = await MailMerge.run(
      templateDocx: template,
      rows: rows,
      outputDir: outputDir,
    );
    expect(result.rowCount, 2);
    expect(result.files.map((file) => file.uri.pathSegments.last), <String>[
      'Шаблон_1_2.docx',
      'Шаблон_2.docx',
    ]);
    expect(await existing.readAsString(), 'existing');
    expect(await outputDir.list().length, 3);
    final firstDoc = ZipDecoder().decodeBytes(
      await result.files[0].readAsBytes(),
    );
    expect(
      _paragraphTexts(_partText(firstDoc, 'word/document.xml'))[0],
      'Уважаемый(ая) Первый! Сумма: 10 руб. (строка)',
    );

    final overwritten = await MailMerge.run(
      templateDocx: template,
      rows: rows,
      outputDir: outputDir,
      overwrite: true,
    );
    expect(
      overwritten.files.map((file) => file.uri.pathSegments.last),
      <String>['Шаблон_1.docx', 'Шаблон_2.docx'],
    );
    final overwrittenDoc = ZipDecoder().decodeBytes(
      await existing.readAsBytes(),
    );
    expect(
      _paragraphTexts(_partText(overwrittenDoc, 'word/document.xml'))[0],
      'Уважаемый(ая) Первый! Сумма: 10 руб. (строка)',
    );

    final customDir = Directory(
      '${sandbox.path}${Platform.pathSeparator}custom_out',
    );
    final custom = await MailMerge.run(
      templateDocx: template,
      rows: rows,
      outputDir: customDir,
      fileNameTemplate: 'Акт',
    );
    expect(custom.files.map((file) => file.uri.pathSegments.last), <String>[
      'Акт_1.docx',
      'Акт_2.docx',
    ]);
  });

  test('Mail Merge: выбор листа XLSX по имени', () async {
    final template = await _writeTemplate(sandbox, _templateParts());
    final dataXlsx = File('${sandbox.path}${Platform.pathSeparator}multi.xlsx');
    await dataXlsx.writeAsBytes(
      XlsxWriter.write(
        sheets: <XlsxSheet>[
          XlsxSheet(
            name: 'Первый',
            rows: <List<Object?>>[
              <Object?>['ФИО', 'Сумма', 'Примечание', 'Номер'],
              <Object?>['Не тот', 1, 'x', '1'],
            ],
          ),
          XlsxSheet(
            name: 'Второй',
            rows: <List<Object?>>[
              <Object?>['ФИО', 'Сумма', 'Примечание', 'Номер'],
              <Object?>['Нужный', 2, 'y', '2'],
            ],
          ),
        ],
      ),
    );
    final result = await MailMerge.run(
      templateDocx: template,
      dataXlsx: dataXlsx,
      sheetName: 'Второй',
      outputDir: Directory('${sandbox.path}${Platform.pathSeparator}sheet_out'),
    );
    expect(result.files, hasLength(1));
    final archive = ZipDecoder().decodeBytes(
      await result.files.single.readAsBytes(),
    );
    final paragraphs = _paragraphTexts(_partText(archive, 'word/document.xml'));
    expect(paragraphs[0], contains('Нужный'));
    await expectLater(
      MailMerge.run(
        templateDocx: template,
        dataXlsx: dataXlsx,
        sheetName: 'Нет такого',
        outputDir: Directory('${sandbox.path}${Platform.pathSeparator}no'),
      ),
      throwsA(isA<SpreadsheetException>()),
    );
  });

  test(
    'Mail Merge: ошибки входных данных и шаблона → SpreadsheetException',
    () async {
      final template = await _writeTemplate(sandbox, _templateParts());
      final out = Directory('${sandbox.path}${Platform.pathSeparator}out');

      Future<void> expectSpreadsheet(Future<Object?> future) async {
        await expectLater(future, throwsA(isA<SpreadsheetException>()));
      }

      await expectSpreadsheet(
        MailMerge.run(templateDocx: template, outputDir: out),
      );
      await expectSpreadsheet(
        MailMerge.run(
          templateDocx: template,
          rows: <List<Object?>>[
            <Object?>['A'],
          ],
          dataXlsx: File('${sandbox.path}${Platform.pathSeparator}no.xlsx'),
          outputDir: out,
        ),
      );
      await expectSpreadsheet(
        MailMerge.run(
          templateDocx: template,
          rows: const <List<Object?>>[],
          outputDir: out,
        ),
      );
      await expectSpreadsheet(
        MailMerge.run(
          templateDocx: template,
          rows: <List<Object?>>[
            <Object?>['A'],
          ],
          outputDir: out,
        ),
      );
      await expectSpreadsheet(
        MailMerge.run(
          templateDocx: template,
          rows: <List<Object?>>[
            <Object?>['A'],
            <Object?>[null, ''],
          ],
          outputDir: out,
        ),
      );
      await expectSpreadsheet(
        MailMerge.run(
          templateDocx: template,
          rows: <List<Object?>>[
            <Object?>['A', 'a'],
            <Object?>['1', '2'],
          ],
          outputDir: out,
        ),
      );
      await expectSpreadsheet(
        MailMerge.run(
          templateDocx: template,
          rows: <List<Object?>>[
            <Object?>[null, ''],
            <Object?>['x', 'y'],
          ],
          outputDir: out,
        ),
      );

      final invalidData = File(
        '${sandbox.path}${Platform.pathSeparator}invalid.xlsx',
      );
      await invalidData.writeAsString('не xlsx');
      await expectSpreadsheet(
        MailMerge.run(
          templateDocx: template,
          dataXlsx: invalidData,
          outputDir: out,
        ),
      );

      final missingTemplate = File(
        '${sandbox.path}${Platform.pathSeparator}missing.docx',
      );
      await expectSpreadsheet(
        MailMerge.run(
          templateDocx: missingTemplate,
          rows: <List<Object?>>[
            <Object?>['A'],
            <Object?>['1'],
          ],
          outputDir: out,
        ),
      );

      final notZip = File(
        '${sandbox.path}${Platform.pathSeparator}not_zip.docx',
      );
      await notZip.writeAsString('не docx');
      await expectSpreadsheet(
        MailMerge.run(
          templateDocx: notZip,
          rows: <List<Object?>>[
            <Object?>['A'],
            <Object?>['1'],
          ],
          outputDir: out,
        ),
      );

      File writePartZip(String name, Map<String, String> parts) {
        final file = File('${sandbox.path}${Platform.pathSeparator}$name');
        file.writeAsBytesSync(_buildZip(parts));
        return file;
      }

      final withoutDocument = writePartZip(
        'without_document.docx',
        <String, String>{'[Content_Types].xml': _contentTypesXml},
      );
      await expectSpreadsheet(
        MailMerge.run(
          templateDocx: withoutDocument,
          rows: <List<Object?>>[
            <Object?>['A'],
            <Object?>['1'],
          ],
          outputDir: out,
        ),
      );

      final withoutContentTypes = writePartZip(
        'without_types.docx',
        <String, String>{'word/document.xml': _documentXml},
      );
      await expectSpreadsheet(
        MailMerge.run(
          templateDocx: withoutContentTypes,
          rows: <List<Object?>>[
            <Object?>['A'],
            <Object?>['1'],
          ],
          outputDir: out,
        ),
      );

      final badXml = writePartZip('bad_xml.docx', <String, String>{
        '[Content_Types].xml': _contentTypesXml,
        'word/document.xml': '<w:document><w:p>',
      });
      await expectSpreadsheet(
        MailMerge.run(
          templateDocx: badXml,
          rows: <List<Object?>>[
            <Object?>['A'],
            <Object?>['1'],
          ],
          outputDir: out,
        ),
      );

      expect(await out.exists(), isFalse);
    },
  );

  test(
    'Mail Merge: неизвестный плейсхолдер остаётся и предупреждает',
    () async {
      final template = File(
        '${sandbox.path}${Platform.pathSeparator}unknown.docx',
      );
      await template.writeAsBytes(
        _buildZip(
          _templateParts(
            header:
                '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
                '<w:hdr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
                '<w:p><w:r><w:t>Без подстановки</w:t></w:r></w:p>'
                '</w:hdr>',
            document:
                '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
                '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
                '<w:body><w:p><w:r><w:t>Значение: {{Есть}} / {Нет}</w:t></w:r></w:p></w:body>'
                '</w:document>',
          ),
        ),
      );
      final result = await MailMerge.run(
        templateDocx: template,
        rows: <List<Object?>>[
          <Object?>['Есть'],
          <Object?>['да'],
        ],
        outputDir: Directory(
          '${sandbox.path}${Platform.pathSeparator}unknown_out',
        ),
      );
      expect(result.rowCount, 1);
      expect(result.warnings, hasLength(1));
      expect(result.warnings.single, contains('{Нет}'));
      final archive = ZipDecoder().decodeBytes(
        await result.files.single.readAsBytes(),
      );
      final paragraphs = _paragraphTexts(
        _partText(archive, 'word/document.xml'),
      );
      expect(paragraphs, <String>['Значение: да / {Нет}']);
    },
  );
}
