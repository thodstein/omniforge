import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/ocr/csv_writer.dart';

void main() {
  test('CSV: UTF-8 BOM, CRLF и экранирование RFC 4180', () {
    final bytes = CsvWriter.write(<List<String>>[
      <String>['Имя', 'Сумма'],
      <String>['Иванов, И.И.', '1 250,50'],
      <String>['С "кавычками"', 'Строка 1\nСтрока 2'],
      <String>['Обычный', 'Текст'],
    ]);
    expect(bytes.sublist(0, 3), <int>[0xEF, 0xBB, 0xBF]);
    final text = utf8.decode(bytes.sublist(3));
    expect(
      text,
      'Имя,Сумма\r\n'
      '"Иванов, И.И.","1 250,50"\r\n'
      '"С ""кавычками""","Строка 1\nСтрока 2"\r\n'
      'Обычный,Текст\r\n',
    );
  });

  test('CSV: другой разделитель, без BOM и CRLF внутри поля', () {
    final bytes = CsvWriter.write(
      <List<String>>[
        <String>['a;b', 'c,d'],
        <String>['строка\r\nвнутри', 'x'],
      ],
      delimiter: ';',
      bom: false,
    );
    expect(bytes[0], isNot(0xEF));
    final text = utf8.decode(bytes);
    expect(text, '"a;b";c,d\r\n"строка\r\nвнутри";x\r\n');
  });

  test('CSV: пустые строки/поля и неверный разделитель', () {
    expect(
      utf8.decode(CsvWriter.write(<List<String>>[<String>[]], bom: false)),
      '\r\n',
    );
    expect(
      utf8.decode(
        CsvWriter.write(<List<String>>[
          <String>['', ''],
        ], bom: false),
      ),
      ',\r\n',
    );
    final emptyWithBom = CsvWriter.write(const <List<String>>[]);
    expect(emptyWithBom, <int>[0xEF, 0xBB, 0xBF]);
    expect(CsvWriter.write(const <List<String>>[], bom: false), isEmpty);
    expect(
      () => CsvWriter.write(const <List<String>>[], delimiter: ''),
      throwsA(isA<ArgumentError>()),
    );
    expect(
      () => CsvWriter.write(const <List<String>>[], delimiter: ';;'),
      throwsA(isA<ArgumentError>()),
    );
  });
}
