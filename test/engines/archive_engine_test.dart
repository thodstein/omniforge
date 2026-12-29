import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/engines/archive/sevenzip_engine.dart';
import 'package:omniforge/engines/base_engine.dart';
import 'package:omniforge/engines/sidecar/sidecar_paths.dart';
import 'package:path/path.dart' as p;

const String _sample7z = '''
7-Zip (A) 9.20  Copyright (c) 1999-2010 Igor Pavlov  2010-11-18

Listing archive: archive.7z

--
Path = archive.7z
Type = 7z
Method = LZMA 7zAES
Solid = +
Blocks = 1
Physical Size = 358
Headers Size = 246

----------
Path = src\\привет.txt
Size = 6005
Packed Size = 112
Modified = 2026-12-27 03:35:03
Attributes = ....A
CRC = 2B0D13A1
Encrypted = +
Method = LZMA:16 7zAES:19
Block = 0

Path = src\\папка\\файл2.txt
Size = 26005
Packed Size = 
Modified = 2026-12-27 03:35:03
Attributes = ....A
CRC = 0C593A60
Encrypted = -
Comment = первая строка
 вторая строка комментария
Method = LZMA:16
Block = 0

Path = src\\папка
Size = 0
Packed Size = 0
Modified = 2026-12-27 03:35:03
Attributes = D....
CRC = 
Encrypted = -
Method = 
Block = 

Path = src
Size = 0
Packed Size = 0
Modified = 2026-12-27 03:35:03
Attributes = D....
CRC = 
Encrypted = -
Method = 
Block = 
''';

const String _sampleTar = '''
7-Zip (A) 9.20  Copyright (c) 1999-2010 Igor Pavlov  2010-11-18

Listing archive: data.tar

--
Path = data.tar
Type = tar
Physical Size = 15360
Headers Size = 1536

----------
Path = docs/readme.txt
Folder = -
Size = 120
Packed Size = 6144
Modified = 2026-12-27 03:35:03
Mode = -rwxrwxrwx
User = 
Group = 
Link = 

Path = docs/link.txt
Folder = -
Size = 0
Packed Size = 0
Mode = lrwxrwxrwx
Link = readme.txt

Path = docs
Folder = +
Size = 0
Packed Size = 0
Mode = drwxrwxrwx
Link = 
''';

const String _sampleGzip = '''
7-Zip (A) 9.20  Copyright (c) 1999-2010 Igor Pavlov  2010-11-18

Listing archive: single.gz

--
Path = single.gz
Type = gzip

----------
Path = привет.txt
Size = 6005
Packed Size = 81
Modified = 2026-12-27 03:35:03
Host OS = FAT
CRC = 2B0D13A1
''';

void main() {
  group('parseSevenZipListOutput', () {
    test('разбирает заголовок 7z, записи, каталоги, пароль и кириллицу', () {
      final result = parseSevenZipListOutput(_sample7z);
      expect(result.formatType, '7z');
      expect(result.physicalSize, 358);
      expect(result.method, contains('7zAES'));
      expect(result.solid, isTrue);
      expect(result.entries, hasLength(4));
      expect(result.fileCount, 2);
      expect(result.directoryCount, 2);
      expect(result.hasEncryptedEntries, isTrue);
      expect(result.totalSize, 32010);

      final encrypted = result.entries[0];
      expect(encrypted.path, 'src/привет.txt');
      expect(encrypted.isDirectory, isFalse);
      expect(encrypted.isSymlink, isFalse);
      expect(encrypted.size, 6005);
      expect(encrypted.packedSize, 112);
      expect(encrypted.encrypted, isTrue);
      expect(encrypted.attributes, '....A');
      expect(encrypted.method, 'LZMA:16 7zAES:19');
      expect(encrypted.crc, '2B0D13A1');
      expect(encrypted.modified, DateTime(2026, 12, 27, 3, 35, 3));

      final second = result.entries[1];
      expect(second.path, 'src/папка/файл2.txt');
      expect(second.packedSize, isNull);
      expect(second.encrypted, isFalse);
      expect(second.size, 26005);

      final dir = result.entries[2];
      expect(dir.path, 'src/папка');
      expect(dir.isDirectory, isTrue);
      expect(dir.isFile, isFalse);
      expect(dir.size, 0);
      expect(dir.attributes, 'D....');
      expect(dir.crc, isNull);
      expect(dir.method, isNull);
      expect(result.entries[3].isDirectory, isTrue);
    });

    test('разбирает tar (режимы, ссылки) и gzip без атрибутов', () {
      final tar = parseSevenZipListOutput(_sampleTar);
      expect(tar.formatType, 'tar');
      expect(tar.physicalSize, 15360);
      expect(tar.entries, hasLength(3));
      expect(tar.entries[0].path, 'docs/readme.txt');
      expect(tar.entries[0].isDirectory, isFalse);
      expect(tar.entries[0].isSymlink, isFalse);
      expect(tar.entries[0].size, 120);
      expect(tar.entries[1].isSymlink, isTrue);
      expect(tar.entries[1].isDirectory, isFalse);
      expect(tar.entries[2].isDirectory, isTrue);

      final gzip = parseSevenZipListOutput(_sampleGzip);
      expect(gzip.formatType, 'gzip');
      expect(gzip.entries, hasLength(1));
      final entry = gzip.entries.single;
      expect(entry.path, 'привет.txt');
      expect(entry.isDirectory, isFalse);
      expect(entry.isSymlink, isFalse);
      expect(entry.encrypted, isFalse);
      expect(entry.size, 6005);
      expect(entry.packedSize, 81);
      expect(entry.attributes, isNull);
      expect(entry.crc, '2B0D13A1');
    });

    test('поддерживает вывод без заголовка и пустой архив', () {
      final bare = parseSevenZipListOutput(
        'Path = a/b.txt\nSize = 10\nPacked Size = 5\nAttributes = ....A\n'
        'Encrypted = -\n\nPath = empty\nSize = 0\nAttributes = D....\n',
      );
      expect(bare.entries, hasLength(2));
      expect(bare.entries[0].path, 'a/b.txt');
      expect(bare.entries[0].size, 10);
      expect(bare.entries[1].isDirectory, isTrue);

      final empty = parseSevenZipListOutput(
        '7-Zip (A) 9.20\n\nListing archive: empty.zip\n\n--\n'
        'Path = empty.zip\nType = zip\nPhysical Size = 22\n\n----------\n',
        archivePath: 'х/empty.zip',
      );
      expect(empty.entries, isEmpty);
      expect(empty.formatType, 'zip');
      expect(empty.archivePath, 'х/empty.zip');
    });

    test('разбирает xz/bzip2 без сохранённого имени (имя от архива)', () {
      const xz = '''
7-Zip (A) 9.20  Copyright (c) 1999-2010 Igor Pavlov  2010-11-18

Listing archive: hello.xz

--
Path = hello.xz
Type = xz
Method = LZMA2:24 CRC32

----------
Size = 6005
Packed Size = 112
Method = LZMA2:24 CRC32
''';
      final xzResult = parseSevenZipListOutput(xz);
      expect(xzResult.formatType, 'xz');
      expect(xzResult.entries, hasLength(1));
      expect(xzResult.entries.single.path, 'hello');
      expect(xzResult.entries.single.size, 6005);
      expect(xzResult.entries.single.packedSize, 112);
      expect(xzResult.entries.single.method, 'LZMA2:24 CRC32');

      const bz2 = '''
7-Zip (A) 9.20  Copyright (c) 1999-2010 Igor Pavlov  2010-11-18

Listing archive: data.tar.bz2

--
Path = data.tar.bz2
Type = bzip2

----------
Packed Size = 83
''';
      final bz2Result = parseSevenZipListOutput(bz2);
      expect(bz2Result.formatType, 'bzip2');
      expect(bz2Result.entries, hasLength(1));
      expect(bz2Result.entries.single.path, 'data.tar');
      expect(bz2Result.entries.single.size, 0);
      expect(bz2Result.entries.single.packedSize, 83);

      final txz = parseSevenZipListOutput(
        xz.replaceAll('hello.xz', 'backup.txz'),
      );
      expect(txz.entries.single.path, 'backup.tar');
    });

    test(
      'разбирает Rar5 (7-Zip 26.06): сжатые записи и Symbolic/Hard Link',
      () {
        const rar = '''
7-Zip 26.06 (x64) : Copyright (c) 1999-2026 Igor Pavlov : 2026-11-06

Listing archive: docs.rar

--
Path = docs.rar
Type = Rar5
Physical Size = 391
Solid = -
Blocks = 4
Method = v6:128K:m0:m3

----------
Path = hello.txt
Folder = -
Size = 29
Packed Size = 29
Modified = 2018-09-26 14:43:42.437184854
Attributes =  -rw-r--r--
Encrypted = -
Method = v6:m0:128K

Path = link.txt
Folder = -
Size = 8
Packed Size = 8
Attributes = AL
Encrypted = -
Symbolic Link = hello.txt
Hard Link = 

Path = hard.txt
Folder = -
Size = 13
Packed Size = 0
Attributes = A
Encrypted = -
Symbolic Link = 
Hard Link = hello.txt

Path = dir
Folder = +
Size = 0
Packed Size = 0
Attributes = D drwxr-xr-x
Encrypted = -
''';
        final result = parseSevenZipListOutput(rar, archivePath: 'docs.rar');
        expect(result.formatType, 'Rar5');
        expect(result.physicalSize, 391);
        expect(result.entries, hasLength(4));
        final hello = result.entries[0];
        expect(hello.path, 'hello.txt');
        expect(hello.size, 29);
        expect(hello.packedSize, 29);
        expect(hello.isDirectory, isFalse);
        expect(hello.isSymlink, isFalse);
        expect(hello.encrypted, isFalse);
        expect(hello.modified, DateTime(2018, 9, 26, 14, 43, 42));
        expect(result.entries[1].path, 'link.txt');
        expect(result.entries[1].isSymlink, isTrue);
        expect(result.entries[2].path, 'hard.txt');
        expect(result.entries[2].isSymlink, isTrue);
        expect(result.entries[3].path, 'dir');
        expect(result.entries[3].isDirectory, isTrue);
      },
    );

    test('разбирает zstd без Path: имя синтезируется из имени архива', () {
      const zstd = '''
7-Zip 26.06 (x64) : Copyright (c) 1999-2026 Igor Pavlov : 2026-11-06

Listing archive: hello.txt.zst

--
Path = hello.txt.zst
Type = zstd
Method = header-open-only: NO-XXH64 single-segments

----------
Size = 
Packed Size = 
''';
      final result = parseSevenZipListOutput(
        zstd,
        archivePath: 'hello.txt.zst',
      );
      expect(result.formatType, 'zstd');
      expect(result.entries, hasLength(1));
      expect(result.entries.single.path, 'hello.txt');
      expect(result.entries.single.isFile, isTrue);

      String nameFor(String archive) => parseSevenZipListOutput(
        zstd,
        archivePath: archive,
      ).entries.single.path;
      expect(nameFor('docs.tar.zst'), 'docs.tar');
      expect(nameFor('docs.tar.zstd'), 'docs.tar');
      expect(nameFor('docs.tzst'), 'docs.tar');
      expect(nameFor('data.zstd'), 'data');
      expect(nameFor('data.zst'), 'data');
    });

    test('toJson пригоден для сериализации', () {
      final result = parseSevenZipListOutput(_sample7z);
      expect(result.toJson()['count'], 4);
      expect(result.toJson()['format'], '7z');
    });
  });

  group('validateArchiveEntryPath / resolveInsideDirectory', () {
    test('безопасные пути допускаются и нормализуются', () {
      expect(normalizeArchiveEntryPath(r'a\b\c.txt'), 'a/b/c.txt');
      for (final path in <String>[
        'file.txt',
        'docs/привет.txt',
        r'docs\папка\файл.txt',
        'a/./b.txt',
      ]) {
        expect(() => validateArchiveEntryPath(path), returnsNormally);
      }
    });

    test('path traversal и абсолютные пути отклоняются', () {
      for (final path in <String>[
        '',
        '   ',
        '../evil.txt',
        'a/../../evil.txt',
        r'a\..\..\evil.txt',
        'a/../b',
        '/etc/passwd',
        r'\windows\system32\cmd.exe',
        'C:/evil.txt',
        r'C:\evil.txt',
        '//server/share/file.txt',
        'a/b:stream',
        'a\u0000b',
      ]) {
        expect(
          () => validateArchiveEntryPath(path),
          throwsA(isA<ArchivePathException>()),
          reason: 'путь должен быть отклонён: $path',
        );
      }
    });

    test('resolveInsideDirectory строит путь внутри каталога', () {
      final base = p.join(Directory.systemTemp.path, 'of_archive_out');
      final resolved = resolveInsideDirectory(base, r'a\b\c.txt');
      expect(resolved, p.join(base, 'a', 'b', 'c.txt'));
      expect(
        () => resolveInsideDirectory(base, '../outside.txt'),
        throwsA(isA<ArchivePathException>()),
      );
    });
  });

  group('Аргументы 7-Zip CLI', () {
    test('list/test/extract: пустой -p предотвращает запрос пароля', () {
      final archive = File(r'C:\data\archive.7z');
      final list = buildSevenZipListArgs(archive);
      expect(list, <String>['l', '-slt', '-sccUTF-8', '-p', archive.path]);
      expect(buildSevenZipListArgs(archive, password: 'Secret-1'), <String>[
        'l',
        '-slt',
        '-sccUTF-8',
        '-pSecret-1',
        archive.path,
      ]);
      expect(buildSevenZipTestArgs(archive), <String>[
        't',
        '-sccUTF-8',
        '-p',
        archive.path,
      ]);
      expect(buildSevenZipTestArgs(archive, password: 'Secret-1'), <String>[
        't',
        '-sccUTF-8',
        '-pSecret-1',
        archive.path,
      ]);
    });

    test('extract: каталог, выборка записей и отклонение traversal', () {
      final args = buildSevenZipExtractArgs(
        archivePath: r'C:\data\archive.7z',
        outputDirPath: r'C:\out',
      );
      expect(args, <String>[
        'x',
        '-y',
        '-sccUTF-8',
        '-p',
        r'-oC:\out',
        r'C:\data\archive.7z',
      ]);
      final selected = buildSevenZipExtractArgs(
        archivePath: r'C:\data\archive.7z',
        outputDirPath: r'C:\out',
        entries: <String>[r'src\привет.txt'],
        password: 'pwd',
      );
      expect(selected, <String>[
        'x',
        '-y',
        '-sccUTF-8',
        '-ppwd',
        r'-oC:\out',
        r'C:\data\archive.7z',
        'src/привет.txt',
      ]);
      expect(
        () => buildSevenZipExtractArgs(
          archivePath: r'C:\data\archive.7z',
          outputDirPath: r'C:\out',
          entries: const <String>['../evil.txt'],
        ),
        throwsA(isA<ArchivePathException>()),
      );
      expect(
        () => buildSevenZipExtractArgs(
          archivePath: r'C:\data\archive.7z',
          outputDirPath: r'C:\out',
          entries: const <String>[],
        ),
        throwsA(isA<ArchiveException>()),
      );
    });

    test('create: формат, уровень, пароли, AES-256, mhe и тома', () {
      final base = buildSevenZipCreateArgs(
        archivePath: r'C:\data\archive.7z',
        relativeInputs: const <String>['docs', 'file.txt'],
        options: const ArchiveCreateOptions(),
      );
      expect(base, <String>[
        'a',
        '-t7z',
        '-mx=5',
        '-y',
        '-sccUTF-8',
        r'C:\data\archive.7z',
        'docs',
        'file.txt',
      ]);

      final zipEncrypted = buildSevenZipCreateArgs(
        archivePath: r'C:\data\archive.zip',
        relativeInputs: const <String>['docs'],
        options: const ArchiveCreateOptions(
          format: ArchiveFormat.zip,
          compressionLevel: 9,
          password: 'ZipSecret',
        ),
      );
      expect(zipEncrypted, containsAllInOrder(<String>['-tzip', '-mx=9']));
      expect(zipEncrypted, contains('-pZipSecret'));
      expect(zipEncrypted, contains('-mem=AES256'));
      expect(zipEncrypted, isNot(contains('-mhe=on')));

      final sevenZipEncrypted = buildSevenZipCreateArgs(
        archivePath: r'C:\data\archive.7z',
        relativeInputs: const <String>['docs'],
        options: const ArchiveCreateOptions(
          password: 'SevenSecret',
          encryptHeaders: true,
          splitVolumeBytes: 20480,
        ),
      );
      expect(sevenZipEncrypted, contains('-pSevenSecret'));
      expect(sevenZipEncrypted, contains('-mhe=on'));
      expect(sevenZipEncrypted, contains('-v20480b'));
      expect(sevenZipEncrypted, isNot(contains('-mem=AES256')));

      final gzip = buildSevenZipCreateArgs(
        archivePath: r'C:\data\single.gz',
        relativeInputs: const <String>['file.txt'],
        options: const ArchiveCreateOptions(format: ArchiveFormat.gzip),
      );
      expect(gzip, contains('-tgzip'));
      expect(
        () => buildSevenZipCreateArgs(
          archivePath: r'C:\data\archive.rar',
          relativeInputs: const <String>['file.txt'],
          options: const ArchiveCreateOptions(format: ArchiveFormat.rar),
        ),
        throwsA(
          isA<ArchiveException>().having(
            (error) => error.message,
            'message',
            allOf(contains('RAR'), contains('только на чтение')),
          ),
        ),
      );
      expect(
        () => buildSevenZipCreateArgs(
          archivePath: r'C:\data\file.zst',
          relativeInputs: const <String>['file.txt'],
          options: const ArchiveCreateOptions(format: ArchiveFormat.zstd),
        ),
        throwsA(
          isA<ArchiveException>().having(
            (error) => error.message,
            'message',
            allOf(contains('ZSTD'), contains('только на чтение')),
          ),
        ),
      );
      expect(
        () => buildSevenZipCreateArgs(
          archivePath: r'C:\data\single.gz',
          relativeInputs: const <String>['a.txt', 'b.txt'],
          options: const ArchiveCreateOptions(format: ArchiveFormat.gzip),
        ),
        throwsA(isA<ArchiveException>()),
      );
      expect(
        () => buildSevenZipCreateArgs(
          archivePath: r'C:\data\archive.7z',
          relativeInputs: const <String>[],
          options: const ArchiveCreateOptions(),
        ),
        throwsA(isA<ArchiveException>()),
      );
    });
  });

  group('ArchiveCreateOptions.validate', () {
    test('допустимые параметры', () {
      expect(() => const ArchiveCreateOptions().validate(), returnsNormally);
      expect(
        () => const ArchiveCreateOptions(
          format: ArchiveFormat.sevenZip,
          compressionLevel: 9,
          password: 'pwd',
          encryptHeaders: true,
          splitVolumeBytes: 20480,
        ).validate(),
        returnsNormally,
      );
      expect(
        () => const ArchiveCreateOptions(
          format: ArchiveFormat.zip,
          compressionLevel: 1,
          password: 'pwd',
          splitVolumeBytes: 1024,
        ).validate(),
        returnsNormally,
      );
    });

    test('создание RAR и ZSTD запрещено (только чтение)', () {
      for (final format in <ArchiveFormat>[
        ArchiveFormat.rar,
        ArchiveFormat.zstd,
      ]) {
        expect(format.supportsCreate, isFalse);
        expect(
          () => ArchiveCreateOptions(format: format).validate(),
          throwsA(
            isA<ArchiveException>().having(
              (error) => error.message,
              'message',
              allOf(contains(format.displayName), contains('только на чтение')),
            ),
          ),
        );
      }
      for (final format in <ArchiveFormat>[
        ArchiveFormat.zip,
        ArchiveFormat.sevenZip,
        ArchiveFormat.tar,
        ArchiveFormat.gzip,
        ArchiveFormat.bzip2,
        ArchiveFormat.xz,
      ]) {
        expect(format.supportsCreate, isTrue, reason: format.name);
      }
    });

    test('недопустимые параметры отклоняются', () {
      expect(
        () => const ArchiveCreateOptions(compressionLevel: 0).validate(),
        throwsA(isA<ArchiveException>()),
      );
      expect(
        () => const ArchiveCreateOptions(compressionLevel: 10).validate(),
        throwsA(isA<ArchiveException>()),
      );
      expect(
        () => const ArchiveCreateOptions(password: '').validate(),
        throwsA(isA<ArchiveException>()),
      );
      expect(
        () => const ArchiveCreateOptions(encryptHeaders: true).validate(),
        throwsA(isA<ArchiveException>()),
      );
      expect(
        () => const ArchiveCreateOptions(
          format: ArchiveFormat.zip,
          password: 'pwd',
          encryptHeaders: true,
        ).validate(),
        throwsA(isA<ArchiveException>()),
      );
      expect(
        () => const ArchiveCreateOptions(splitVolumeBytes: 512).validate(),
        throwsA(isA<ArchiveException>()),
      );
      for (final format in <ArchiveFormat>[
        ArchiveFormat.gzip,
        ArchiveFormat.bzip2,
        ArchiveFormat.xz,
        ArchiveFormat.tar,
      ]) {
        expect(
          () => ArchiveCreateOptions(
            format: format,
            splitVolumeBytes: 20480,
          ).validate(),
          throwsA(isA<ArchiveException>()),
          reason: 'тома не поддерживаются для ${format.name}',
        );
      }
    });
  });

  group('Форматы архивов', () {
    test('определение по расширению и cliType', () {
      expect(archiveFormatFromPath('a.zip'), ArchiveFormat.zip);
      expect(archiveFormatFromPath('a.7z'), ArchiveFormat.sevenZip);
      expect(archiveFormatFromPath('a.tar'), ArchiveFormat.tar);
      expect(archiveFormatFromPath('a.gz'), ArchiveFormat.gzip);
      expect(archiveFormatFromPath('a.tgz'), ArchiveFormat.gzip);
      expect(archiveFormatFromPath('a.tar.gz'), ArchiveFormat.gzip);
      expect(archiveFormatFromPath('a.bz2'), ArchiveFormat.bzip2);
      expect(archiveFormatFromPath('a.tbz2'), ArchiveFormat.bzip2);
      expect(archiveFormatFromPath('a.xz'), ArchiveFormat.xz);
      expect(archiveFormatFromPath('a.txz'), ArchiveFormat.xz);
      expect(archiveFormatFromPath('a.zst'), ArchiveFormat.zstd);
      expect(archiveFormatFromPath('a.zstd'), ArchiveFormat.zstd);
      expect(archiveFormatFromPath('a.tar.zst'), ArchiveFormat.zstd);
      expect(archiveFormatFromPath('a.tar.zstd'), ArchiveFormat.zstd);
      expect(archiveFormatFromPath('a.tzst'), ArchiveFormat.zstd);
      expect(archiveFormatFromPath('a.rar'), ArchiveFormat.rar);
      expect(archiveFormatFromPath('a.RAR'), ArchiveFormat.rar);
      expect(archiveFormatFromPath('a.txt'), isNull);
      expect(isZstdArchivePath('a.zst'), isTrue);
      expect(isZstdArchivePath('a.tar.zstd'), isTrue);
      expect(isZstdArchivePath('a.tzst'), isTrue);
      expect(isZstdArchivePath('a.zip'), isFalse);
      expect(archiveFormatFromCliType('7z'), ArchiveFormat.sevenZip);
      expect(archiveFormatFromCliType('seven_zip'), ArchiveFormat.sevenZip);
      expect(archiveFormatFromCliType('GZ'), ArchiveFormat.gzip);
      expect(archiveFormatFromCliType('rar'), ArchiveFormat.rar);
      expect(archiveFormatFromCliType('rar5'), ArchiveFormat.rar);
      expect(archiveFormatFromCliType('zstd'), ArchiveFormat.zstd);
      expect(archiveFormatFromCliType('zst'), ArchiveFormat.zstd);
      expect(archiveFormatFromCliType('unknown'), isNull);
    });

    test('свойства форматов', () {
      expect(ArchiveFormat.zip.cliType, 'zip');
      expect(ArchiveFormat.sevenZip.cliType, '7z');
      expect(ArchiveFormat.gzip.extension, '.gz');
      expect(ArchiveFormat.xz.displayName, 'XZ');
      expect(ArchiveFormat.rar.cliType, 'rar');
      expect(ArchiveFormat.rar.extension, '.rar');
      expect(ArchiveFormat.rar.displayName, 'RAR');
      expect(ArchiveFormat.zstd.cliType, 'zstd');
      expect(ArchiveFormat.zstd.extension, '.zst');
      expect(ArchiveFormat.zstd.displayName, 'ZSTD');
      expect(ArchiveFormat.gzip.supportsSingleFileOnly, isTrue);
      expect(ArchiveFormat.bzip2.supportsSingleFileOnly, isTrue);
      expect(ArchiveFormat.xz.supportsSingleFileOnly, isTrue);
      expect(ArchiveFormat.zstd.supportsSingleFileOnly, isTrue);
      expect(ArchiveFormat.tar.supportsSingleFileOnly, isFalse);
      expect(ArchiveFormat.rar.supportsSingleFileOnly, isFalse);
      expect(ArchiveFormat.zip.supportsSplitVolumes, isTrue);
      expect(ArchiveFormat.sevenZip.supportsSplitVolumes, isTrue);
      expect(ArchiveFormat.tar.supportsSplitVolumes, isFalse);
      expect(ArchiveFormat.rar.supportsSplitVolumes, isFalse);
      expect(ArchiveFormat.zstd.supportsSplitVolumes, isFalse);
    });
  });

  group('planArchiveInputs', () {
    late Directory sandbox;

    setUp(() async {
      sandbox = await Directory.systemTemp.createTemp(
        'omniforge_archive_plan_',
      );
    });

    tearDown(() async {
      if (await sandbox.exists()) await sandbox.delete(recursive: true);
    });

    test('одиночный файл и одиночный каталог', () async {
      final file = File(p.join(sandbox.path, 'файл.txt'));
      await file.writeAsString('данные');
      final filePlan = planArchiveInputs(<FileSystemEntity>[file]);
      expect(filePlan.workingDirectory, sandbox.path);
      expect(filePlan.relativePaths, <String>['файл.txt']);

      final dir = Directory(p.join(sandbox.path, 'папка'));
      await dir.create();
      final dirPlan = planArchiveInputs(<FileSystemEntity>[dir]);
      expect(dirPlan.workingDirectory, sandbox.path);
      expect(dirPlan.relativePaths, <String>['папка']);
    });

    test('несколько входов из разных подкаталогов', () async {
      final subA = Directory(p.join(sandbox.path, 'a', 'dir1'));
      final subB = Directory(p.join(sandbox.path, 'a', 'sub'));
      await subA.create(recursive: true);
      await subB.create(recursive: true);
      final fileA = File(p.join(subB.path, 'file.txt'));
      await fileA.writeAsString('x');
      final plan = planArchiveInputs(<FileSystemEntity>[subA, fileA]);
      expect(plan.workingDirectory, p.join(sandbox.path, 'a'));
      expect(plan.relativePaths, <String>[
        p.join('dir1'),
        p.join('sub', 'file.txt'),
      ]);
    });

    test('ошибки пустого, отсутствующего и повторяющегося входа', () async {
      final file = File(p.join(sandbox.path, 'file.txt'));
      await file.writeAsString('x');
      expect(
        () => planArchiveInputs(const <FileSystemEntity>[]),
        throwsA(isA<ArchiveException>()),
      );
      expect(
        () => planArchiveInputs(<FileSystemEntity>[
          File(p.join(sandbox.path, 'missing.txt')),
        ]),
        throwsA(isA<ArchiveException>()),
      );
      expect(
        () => planArchiveInputs(<FileSystemEntity>[file, file]),
        throwsA(isA<ArchiveException>()),
      );
    });
  });

  group('SevenZipEngine без бинарника', () {
    late Directory sandbox;

    setUp(() async {
      sandbox = await Directory.systemTemp.createTemp('omniforge_7za_empty_');
    });

    tearDown(() async {
      if (await sandbox.exists()) await sandbox.delete(recursive: true);
    });

    test(
      'isInstalled=false, probe unavailable, операции отклоняются',
      () async {
        final engines = Directory(p.join(sandbox.path, 'engines'));
        final models = Directory(p.join(sandbox.path, 'models'));
        await engines.create(recursive: true);
        await models.create(recursive: true);
        final paths = SidecarPaths.locate(
          enginesDirOverride: engines,
          modelsDirOverride: models,
        );
        final engine = SevenZipEngine(paths: paths);
        expect(engine.isInstalled, isFalse);
        final health = await engine.probe();
        expect(health.available, isFalse);
        if (Platform.isWindows) {
          expect(health.message, contains('7z.exe'));
          expect(health.message, contains('7z.dll'));
        } else {
          expect(health.message, contains('Windows'));
        }
        final archive = File(p.join(sandbox.path, 'missing.zip'));
        await expectLater(
          engine.list(archive),
          throwsA(isA<EngineException>()),
        );
        await expectLater(
          engine.create(<FileSystemEntity>[
            archive,
          ], File(p.join(sandbox.path, 'out.zip'))),
          throwsA(isA<EngineException>()),
        );
        await expectLater(
          engine.execute(
            const EngineRequest(operation: 'list'),
            cancel: CancellationToken(),
          ),
          throwsA(isA<EngineException>()),
        );

        if (Platform.isWindows) {
          // 7z.exe без 7z.dll: движок остаётся недоступным.
          await File(p.join(engines.path, '7z.exe'))
              .writeAsBytes(const <int>[]);
          expect(engine.isInstalled, isFalse);
          final partial = await engine.probe();
          expect(partial.available, isFalse);
          expect(partial.message, contains('7z.dll'));
          expect(partial.message, isNot(contains('7z.exe')));
        }

        await engine.dispose();
      },
    );
  });
}
