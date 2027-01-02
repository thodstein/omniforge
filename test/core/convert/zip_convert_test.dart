import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/convert/zip_convert.dart';

Uint8List _zip(Map<String, List<int>> files) {
  final archive = Archive();
  for (final entry in files.entries) {
    archive.add(ArchiveFile.bytes(entry.key, entry.value));
  }
  return ZipEncoder().encodeBytes(archive);
}

void main() {
  test('normalizeZipEntryPath: слэши, ./ и запрет .. / абсолютных путей', () {
    expect(normalizeZipEntryPath(r'docs\sub\a.txt'), 'docs/sub/a.txt');
    expect(normalizeZipEntryPath('./docs/./a.txt'), 'docs/a.txt');
    expect(normalizeZipEntryPath('docs//a.txt'), 'docs/a.txt');
    expect(normalizeZipEntryPath('../evil.txt'), isNull);
    expect(normalizeZipEntryPath('docs/../../evil.txt'), isNull);
    expect(normalizeZipEntryPath('/abs/a.txt'), isNull);
    expect(normalizeZipEntryPath(r'C:\abs\a.txt'), isNull);
    expect(normalizeZipEntryPath(''), isNull);
    expect(normalizeZipEntryPath('./'), isNull);
  });

  test('isIgnoredZipEntry: __MACOSX и скрытые элементы', () {
    expect(isIgnoredZipEntry('__MACOSX/._photo.png'), isTrue);
    expect(isIgnoredZipEntry('docs/__MACOSX/a.txt'), isTrue);
    expect(isIgnoredZipEntry('.DS_Store'), isTrue);
    expect(isIgnoredZipEntry('docs/.git/config'), isTrue);
    expect(isIgnoredZipEntry('.hidden/a.txt'), isTrue);
    expect(isIgnoredZipEntry('docs/photo.png'), isFalse);
    expect(isIgnoredZipEntry('docs/Thumbs.db'), isFalse);
  });

  test('readZipConversionEntries: фильтрация, пути и содержимое', () {
    final bytes = _zip(<String, List<int>>{
      'folder/': <int>[],
      'docs/a.txt': utf8.encode('привет'),
      'docs/b.png': <int>[1, 2, 3],
      '__MACOSX/._a.txt': <int>[9],
      '.hidden/secret.txt': <int>[9],
      '../evil.txt': <int>[9],
    });
    final entries = readZipConversionEntries(bytes);
    expect(entries.map((e) => e.path).toList(), <String>[
      'docs/a.txt',
      'docs/b.png',
    ]);
    expect(utf8.decode(entries.first.bytes), 'привет');
    expect(entries.last.bytes, <int>[1, 2, 3]);
  });

  test('readZipConversionEntries: ошибки пустого и битого архива', () {
    expect(
      () => readZipConversionEntries(Uint8List(0)),
      throwsA(
        isA<ZipConvertException>().having(
          (e) => e.message,
          'message',
          contains('пуст'),
        ),
      ),
    );
    expect(
      () => readZipConversionEntries(
        Uint8List.fromList(utf8.encode('not a zip at all')),
      ),
      throwsA(
        isA<ZipConvertException>().having(
          (e) => e.message,
          'message',
          contains('Не удалось прочитать ZIP-архив'),
        ),
      ),
    );
    final emptyZip = _zip(<String, List<int>>{});
    expect(
      () => readZipConversionEntries(emptyZip),
      throwsA(
        isA<ZipConvertException>().having(
          (e) => e.message,
          'message',
          contains('не содержит файлов'),
        ),
      ),
    );
    final onlyIgnored = _zip(<String, List<int>>{
      '__MACOSX/._a.txt': <int>[1],
      '.DS_Store': <int>[2],
    });
    expect(
      () => readZipConversionEntries(onlyIgnored),
      throwsA(isA<ZipConvertException>()),
    );
  });

  test('readZipConversionEntries: лимиты количества и размера', () {
    final zip = _zip(<String, List<int>>{
      'a.txt': List<int>.filled(10, 1),
      'b.txt': List<int>.filled(10, 2),
      'c.txt': List<int>.filled(10, 3),
    });
    expect(readZipConversionEntries(zip).length, 3);
    expect(
      () => readZipConversionEntries(zip, maxEntries: 2),
      throwsA(
        isA<ZipConvertException>().having(
          (e) => e.message,
          'message',
          contains('слишком много файлов'),
        ),
      ),
    );
    expect(
      () => readZipConversionEntries(zip, maxTotalUncompressedBytes: 20),
      throwsA(
        isA<ZipConvertException>().having(
          (e) => e.message,
          'message',
          contains('превышает лимит'),
        ),
      ),
    );
  });

  test('addExtensionToZipPath: замена расширения и составные цели', () {
    expect(addExtensionToZipPath('docs/a.txt', 'md'), 'docs/a.md');
    expect(addExtensionToZipPath('docs/noext', 'webp'), 'docs/noext.webp');
    expect(addExtensionToZipPath('docs/a.tar.gz', 'xlsx'), 'docs/a.tar.xlsx');
    expect(addExtensionToZipPath('a.mp4', 'h264.mp4'), 'a.h264.mp4');
    expect(addExtensionToZipPath('a.txt', '.pdf'), 'a.pdf');
  });

  test('buildZipBytes: уникальные пути и читаемые записи', () {
    final bytes = buildZipBytes(<ZipConvertEntry>[
      ZipConvertEntry(path: 'docs/a.md', bytes: utf8.encode('one')),
      ZipConvertEntry(path: 'docs/a.md', bytes: utf8.encode('two')),
      ZipConvertEntry(path: '../evil.md', bytes: utf8.encode('evil')),
    ]);
    final archive = ZipDecoder().decodeBytes(bytes);
    final names = archive.files
        .where((file) => file.isFile)
        .map((file) => file.name)
        .toList();
    expect(names, containsAll(<String>['docs/a.md', 'docs/a_2.md']));
    for (final name in names) {
      expect(name, isNot(contains('..')));
      expect(name.startsWith('/'), isFalse);
    }
    final first = archive.findFile('docs/a.md')!.readBytes()!;
    expect(utf8.decode(first), 'one');
  });
}
