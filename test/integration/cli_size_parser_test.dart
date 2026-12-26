import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/integration/cli/cli_size_parser.dart';

void main() {
  group('parseByteSize', () {
    test('разбирает B/KB/MB/GB, пробелы, регистр и дробные значения', () {
      expect(parseByteSize('2MB'), 2 * 1024 * 1024);
      expect(parseByteSize('2 MB'), 2 * 1024 * 1024);
      expect(parseByteSize('1.5MB'), 1572864);
      expect(parseByteSize('1,5 MB'), 1572864);
      expect(parseByteSize('500KB'), 500 * 1024);
      expect(parseByteSize('2048kb'), 2048 * 1024);
      expect(parseByteSize('100000B'), 100000);
      expect(parseByteSize('500000'), 500000);
      expect(parseByteSize('1GB'), 1024 * 1024 * 1024);
      expect(parseByteSize('1024KiB'), 1024 * 1024);
      expect(parseByteSize(' 2 mb '), 2 * 1024 * 1024);
      expect(parseByteSize('1.1KB'), 1126);
    });

    test('отклоняет некорректные значения и единицы', () {
      const bad = <String>[
        '',
        '   ',
        'abc',
        '-1MB',
        '0',
        '0B',
        '0.0KB',
        '10XB',
        '1.2.3MB',
        'MB',
        '1e3KB',
        '2,5,1MB',
      ];
      for (final value in bad) {
        expect(
          () => parseByteSize(value),
          throwsFormatException,
          reason: value,
        );
      }
    });
  });
}
