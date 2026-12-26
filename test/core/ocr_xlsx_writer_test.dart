import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/ocr/xlsx_writer.dart';
import 'package:xml/xml.dart' as xml;

void main() {
  List<xml.XmlElement> elementsByLocal(xml.XmlNode node, String local) {
    final result = <xml.XmlElement>[];
    void visit(xml.XmlNode current) {
      if (current is xml.XmlDocument) {
        for (final child in current.children) {
          visit(child);
        }
      } else if (current is xml.XmlElement) {
        if (current.name.local == local) result.add(current);
        for (final child in current.children) {
          visit(child);
        }
      }
    }

    visit(node);
    return result;
  }

  String? attribute(xml.XmlElement element, String name) {
    for (final attr in element.attributes) {
      if (attr.name.qualified == name || attr.name.local == name) {
        return attr.value;
      }
    }
    return null;
  }

  String ownText(xml.XmlElement element) {
    return element.children
        .whereType<xml.XmlText>()
        .map((node) => node.value)
        .join();
  }

  Map<String, xml.XmlElement> cellsOf(xml.XmlDocument document) {
    final result = <String, xml.XmlElement>{};
    for (final cell in elementsByLocal(document, 'c')) {
      final ref = attribute(cell, 'r');
      if (ref != null) result[ref] = cell;
    }
    return result;
  }

  String inlineText(xml.XmlElement cell) {
    final textElements = elementsByLocal(cell, 't');
    expect(textElements, hasLength(1));
    return ownText(textElements.single);
  }

  test('XLSX: части OOXML, ZIP, экранирование, числа, несколько листов', () {
    final longName = 'A' * 40;
    final bytes = XlsxWriter.write(
      sheets: <XlsxSheet>[
        XlsxSheet(
          name: 'Отчёт: 2026/07 [итог]',
          rows: <List<Object?>>[
            <Object?>['Товар', 'Сумма', 'Флаг', 'Пусто', 'Пробел'],
            <Object?>[
              '<Бумага> & "кавычки" \'апостроф\'',
              1250,
              true,
              null,
              '  край  ',
            ],
            <Object?>['=SUM(A1:A2)', 2.5, false, '', 'Строка 1\nСтрока 2'],
            <Object?>[],
            <Object?>[null, null],
            <Object?>['A\u0000B'],
          ],
        ),
        XlsxSheet(
          name: '   ',
          rows: <List<Object?>>[List<Object?>.generate(27, (index) => index)],
        ),
        XlsxSheet(
          name: 'Отчёт: 2026/07 [итог]',
          rows: <List<Object?>>[
            <Object?>['дубль'],
          ],
        ),
        XlsxSheet(
          name: longName,
          rows: <List<Object?>>[
            <Object?>['длинное'],
          ],
        ),
      ],
    );

    expect(bytes.length, greaterThan(500));
    expect(bytes[0], 0x50);
    expect(bytes[1], 0x4B);

    final archive = ZipDecoder().decodeBytes(bytes);
    final names = archive.files.map((file) => file.name).toList();
    expect(
      names,
      containsAll(<String>[
        '[Content_Types].xml',
        '_rels/.rels',
        'xl/workbook.xml',
        'xl/_rels/workbook.xml.rels',
        'xl/styles.xml',
        'xl/worksheets/sheet1.xml',
        'xl/worksheets/sheet2.xml',
        'xl/worksheets/sheet3.xml',
        'xl/worksheets/sheet4.xml',
      ]),
    );
    for (final name in names) {
      expect(name.contains(r'\'), isFalse);
      final file = archive.findFile(name);
      expect(file, isNotNull);
      expect(file!.readBytes()!.length, greaterThan(0));
    }

    String part(String name) {
      final file = archive.findFile(name);
      expect(file, isNotNull, reason: 'Нет части $name');
      return utf8.decode(file!.readBytes()!);
    }

    for (final name in names) {
      final content = part(name);
      expect(content, startsWith('<?xml version="1.0" encoding="UTF-8"'));
      expect(
        () => xml.XmlDocument.parse(content),
        returnsNormally,
        reason: 'Некорректный XML в $name',
      );
    }

    final contentTypes = xml.XmlDocument.parse(part('[Content_Types].xml'));
    expect(
      elementsByLocal(
        contentTypes,
        'Override',
      ).map((element) => attribute(element, 'PartName')),
      containsAll(<String>[
        '/xl/workbook.xml',
        '/xl/styles.xml',
        '/xl/worksheets/sheet1.xml',
        '/xl/worksheets/sheet2.xml',
        '/xl/worksheets/sheet3.xml',
        '/xl/worksheets/sheet4.xml',
      ]),
    );

    final rootRels = xml.XmlDocument.parse(part('_rels/.rels'));
    final officeDocument = elementsByLocal(rootRels, 'Relationship').single;
    expect(attribute(officeDocument, 'Target'), 'xl/workbook.xml');

    final workbook = xml.XmlDocument.parse(part('xl/workbook.xml'));
    final sheetElements = elementsByLocal(workbook, 'sheet');
    expect(sheetElements, hasLength(4));
    final sheetNames = sheetElements
        .map((element) => attribute(element, 'name'))
        .toList();
    expect(sheetNames[0], 'Отчёт_ 2026_07 _итог_');
    expect(sheetNames[1], 'Sheet2');
    expect(sheetNames[2], contains(' (2)'));
    expect(sheetNames[3], 'A' * 31);
    for (final name in sheetNames) {
      expect(name, isNotNull);
      expect(name, isNotEmpty);
      expect(name!.runes.length, lessThanOrEqualTo(31));
      expect(
        name.contains(':') ||
            name.contains('/') ||
            name.contains(r'\') ||
            name.contains('?') ||
            name.contains('*') ||
            name.contains('[') ||
            name.contains(']'),
        isFalse,
      );
    }
    expect(sheetNames[0]!.toLowerCase(), isNot(sheetNames[2]!.toLowerCase()));
    for (var i = 0; i < sheetElements.length; i++) {
      expect(attribute(sheetElements[i], 'sheetId'), '${i + 1}');
      expect(attribute(sheetElements[i], 'r:id'), 'rId${i + 1}');
    }

    final workbookRels = xml.XmlDocument.parse(
      part('xl/_rels/workbook.xml.rels'),
    );
    final rels = elementsByLocal(workbookRels, 'Relationship');
    expect(rels, hasLength(5));
    expect(
      rels.map((element) => attribute(element, 'Target')),
      containsAll(<String>[
        'worksheets/sheet1.xml',
        'worksheets/sheet2.xml',
        'worksheets/sheet3.xml',
        'worksheets/sheet4.xml',
        'styles.xml',
      ]),
    );

    final sheet1 = xml.XmlDocument.parse(part('xl/worksheets/sheet1.xml'));
    final rows = elementsByLocal(sheet1, 'row');
    expect(rows, hasLength(6));
    final cells = cellsOf(sheet1);
    expect(cells.containsKey('D2'), isFalse);
    expect(inlineText(cells['A1']!), 'Товар');
    expect(attribute(cells['A1']!, 't'), 'inlineStr');
    final textA1 = elementsByLocal(cells['A1']!, 't').single;
    expect(
      textA1.attributes.any(
        (attr) =>
            attr.name.qualified == 'xml:space' && attr.value == 'preserve',
      ),
      isTrue,
    );
    expect(inlineText(cells['A2']!), '<Бумага> & "кавычки" \'апостроф\'');
    expect(inlineText(cells['E2']!), '  край  ');
    expect(attribute(cells['B2']!, 't'), isNull);
    expect(ownText(elementsByLocal(cells['B2']!, 'v').single), '1250');
    expect(attribute(cells['C2']!, 't'), 'b');
    expect(ownText(elementsByLocal(cells['C2']!, 'v').single), '1');
    expect(attribute(cells['C3']!, 't'), 'b');
    expect(ownText(elementsByLocal(cells['C3']!, 'v').single), '0');
    expect(attribute(cells['A3']!, 't'), 'inlineStr');
    expect(inlineText(cells['A3']!), '=SUM(A1:A2)');
    expect(ownText(elementsByLocal(cells['B3']!, 'v').single), '2.5');
    expect(inlineText(cells['D3']!), '');
    expect(inlineText(cells['E3']!), 'Строка 1\nСтрока 2');
    expect(inlineText(cells['A6']!), 'AB');
    expect(attribute(rows[3], 'r'), '4');
    expect(rows[3].children.whereType<xml.XmlElement>(), isEmpty);

    final sheet2 = xml.XmlDocument.parse(part('xl/worksheets/sheet2.xml'));
    final cells2 = cellsOf(sheet2);
    expect(cells2, hasLength(27));
    expect(ownText(elementsByLocal(cells2['AA1']!, 'v').single), '26');
    expect(attribute(cells2['AA1']!, 'r'), 'AA1');
  });

  test('XLSX: пустой список листов недопустим', () {
    expect(
      () => XlsxWriter.write(sheets: const <XlsxSheet>[]),
      throwsA(isA<ArgumentError>()),
    );
  });
}
