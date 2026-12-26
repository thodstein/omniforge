import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' as pkg_archive;
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/engines/archive/sevenzip_engine.dart';
import 'package:omniforge/engines/base_engine.dart';
import 'package:omniforge/engines/sidecar/sidecar_paths.dart';
import 'package:path/path.dart' as p;

Uint8List _generateIncompressible(int length) {
  final bytes = Uint8List(length);
  var state = 0x12345678;
  for (var i = 0; i < length; i++) {
    state = (state * 1664525 + 1013904223) & 0xFFFFFFFF;
    bytes[i] = (state >> 24) & 0xFF;
  }
  return bytes;
}

bool _sameBytes(List<int> left, List<int> right) {
  if (left.length != right.length) return false;
  for (var i = 0; i < left.length; i++) {
    if (left[i] != right[i]) return false;
  }
  return true;
}

String? _findExtracted(List<String> paths, String suffix) {
  for (final path in paths) {
    if (path.replaceAll('\\', '/').endsWith(suffix)) return path;
  }
  return null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final paths = SidecarPaths.locate();
  final engine = SevenZipEngine(paths: paths);
  final available = Platform.isWindows && engine.isInstalled;
  const skipReason = '7-Zip CLI 9.20 не установлен (engines/7za.exe)';

  late Directory root;
  late Directory sourceDocs;
  late File helloFile;
  late File nestedFile;
  late File bigFile;
  late Uint8List bigBytes;

  Future<Directory> testDir(String name) async {
    final dir = Directory(p.join(root.path, name));
    await dir.create(recursive: true);
    return dir;
  }

  setUpAll(() async {
    if (!available) return;
    root = await Directory.systemTemp.createTemp('omniforge_7za_real_');
    final src = Directory(p.join(root.path, 'src'));
    sourceDocs = Directory(p.join(src.path, 'docs'));
    await Directory(p.join(sourceDocs.path, 'папка')).create(recursive: true);
    helloFile = File(p.join(sourceDocs.path, 'привет.txt'));
    await helloFile.writeAsString('Привет, OmniForge! ' * 200, flush: true);
    nestedFile = File(p.join(sourceDocs.path, 'папка', 'файл2.txt'));
    await nestedFile.writeAsString('Данные для архива ' * 400, flush: true);
    bigBytes = _generateIncompressible(200000);
    bigFile = File(p.join(src.path, 'big.bin'));
    await bigFile.writeAsBytes(bigBytes, flush: true);
  });

  tearDownAll(() async {
    if (available && await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  group('SevenZipEngine (реальный 7za 9.20)', () {
    test('probe сообщает версию 7-Zip', () async {
      final health = await engine.probe();
      expect(health.available, isTrue, reason: health.message);
      expect(health.version, contains('9.20'));
      expect(engine.isInstalled, isTrue);
    }, skip: available ? false : skipReason);

    test(
      'ZIP: create → list → extract с кириллицей и вложенными каталогами',
      () async {
        final dir = await testDir('zip');
        final archive = File(p.join(dir.path, 'docs.zip'));
        final progress = <double>[];
        final created = await engine.create(
          <FileSystemEntity>[sourceDocs],
          archive,
          options: const ArchiveCreateOptions(
            format: ArchiveFormat.zip,
            compressionLevel: 5,
          ),
          onProgress: (fraction, stage) => progress.add(fraction),
        );
        expect(created.files, hasLength(1));
        expect(created.files.single.path, archive.path);
        expect(created.volumeCount, 1);
        expect(created.format, ArchiveFormat.zip);
        expect(created.encrypted, isFalse);
        expect(created.encryptHeaders, isFalse);
        expect(progress, isNotEmpty);
        expect(progress.last, 1.0);
        expect(await archive.exists(), isTrue);

        final listing = await engine.listArchive(archive);
        expect(listing.formatType, 'zip');
        expect(listing.physicalSize, greaterThan(0));
        final entryPaths = listing.entries.map((entry) => entry.path).toList();
        expect(
          entryPaths,
          containsAll(<String>['docs/привет.txt', 'docs/папка/файл2.txt']),
        );
        final dirEntry = listing.entries.firstWhere(
          (entry) => entry.path == 'docs/папка',
        );
        expect(dirEntry.isDirectory, isTrue);
        final helloEntry = listing.entries.firstWhere(
          (entry) => entry.path == 'docs/привет.txt',
        );
        expect(helloEntry.size, await helloFile.length());
        expect(helloEntry.encrypted, isFalse);
        expect(await engine.test(archive), isTrue);

        final out = Directory(p.join(dir.path, 'out'));
        final extracted = await engine.extract(archive, out);
        expect(extracted, hasLength(2));
        final helloPath = _findExtracted(extracted, 'docs/привет.txt');
        final nestedPath = _findExtracted(extracted, 'docs/папка/файл2.txt');
        expect(helloPath, isNotNull);
        expect(nestedPath, isNotNull);
        expect(
          _sameBytes(
            await File(helloPath!).readAsBytes(),
            await helloFile.readAsBytes(),
          ),
          isTrue,
        );
        expect(
          _sameBytes(
            await File(nestedPath!).readAsBytes(),
            await nestedFile.readAsBytes(),
          ),
          isTrue,
        );
      },
      skip: available ? false : skipReason,
    );

    test(
      '7Z: create → list → extract, выборочная распаковка и overwrite=false',
      () async {
        final dir = await testDir('sevenzip');
        final archive = File(p.join(dir.path, 'docs.7z'));
        final created = await engine.create(
          <FileSystemEntity>[sourceDocs],
          archive,
          options: const ArchiveCreateOptions(
            format: ArchiveFormat.sevenZip,
            compressionLevel: 7,
          ),
        );
        expect(created.format, ArchiveFormat.sevenZip);
        final listing = await engine.listArchive(archive);
        expect(listing.formatType, '7z');
        expect(listing.solid, isTrue);
        expect(
          listing.entries.map((entry) => entry.path),
          containsAll(<String>['docs/привет.txt', 'docs/папка/файл2.txt']),
        );
        expect(await engine.test(archive), isTrue);

        final fullOut = Directory(p.join(dir.path, 'full'));
        final full = await engine.extract(archive, fullOut);
        expect(full, hasLength(2));
        final helloPath = _findExtracted(full, 'docs/привет.txt')!;
        expect(
          _sameBytes(
            await File(helloPath).readAsBytes(),
            await helloFile.readAsBytes(),
          ),
          isTrue,
        );

        final selectiveOut = Directory(p.join(dir.path, 'selective'));
        final selective = await engine.extract(
          archive,
          selectiveOut,
          entries: const <String>[r'docs\привет.txt'],
        );
        expect(selective, hasLength(1));
        expect(p.basename(selective.single), 'привет.txt');
        expect(
          await Directory(p.join(selectiveOut.path, 'docs', 'папка')).exists(),
          isFalse,
        );

        await expectLater(
          engine.extract(
            archive,
            Directory(p.join(dir.path, 'missing_entry')),
            entries: const <String>['docs/nope.txt'],
          ),
          throwsA(isA<ArchiveException>()),
        );
        await expectLater(
          engine.extract(
            archive,
            Directory(p.join(dir.path, 'traversal')),
            entries: const <String>['../evil.txt'],
          ),
          throwsA(isA<ArchivePathException>()),
        );
        await expectLater(
          engine.extract(archive, selectiveOut, overwrite: false),
          throwsA(isA<ArchiveException>()),
        );
        await engine.extract(archive, selectiveOut);
        expect(await engine.test(archive), isTrue);
      },
      skip: available ? false : skipReason,
    );

    test(
      '7Z AES-256 с шифрованием заголовков (-mhe=on): пароли и ошибки',
      () async {
        final dir = await testDir('sevenzip_aes');
        final archive = File(p.join(dir.path, 'secret.7z'));
        const password = 'Secret-12345';
        final created = await engine.create(
          <FileSystemEntity>[sourceDocs],
          archive,
          options: const ArchiveCreateOptions(
            format: ArchiveFormat.sevenZip,
            compressionLevel: 5,
            password: password,
            encryptHeaders: true,
          ),
        );
        expect(created.encrypted, isTrue);
        expect(created.encryptHeaders, isTrue);

        await expectLater(
          engine.list(archive),
          throwsA(isA<ArchivePasswordException>()),
        );
        await expectLater(
          engine.list(archive, password: 'Wrong-Pass'),
          throwsA(isA<ArchivePasswordException>()),
        );
        try {
          await engine.list(archive, password: 'Wrong-Pass');
          fail('ожидалось исключение пароля');
        } on ArchivePasswordException catch (error) {
          expect(error.message, isNot(contains('Wrong-Pass')));
        }

        final entries = await engine.list(archive, password: password);
        expect(entries, hasLength(4));
        final helloEntry = entries.firstWhere(
          (entry) => entry.path == 'docs/привет.txt',
        );
        expect(helloEntry.encrypted, isTrue);
        expect(helloEntry.method, contains('7zAES'));

        final wrongOut = Directory(p.join(dir.path, 'out_wrong'));
        await expectLater(
          engine.extract(archive, wrongOut, password: 'Wrong-Pass'),
          throwsA(isA<ArchivePasswordException>()),
        );
        expect(await wrongOut.exists(), isFalse);

        final out = Directory(p.join(dir.path, 'out_ok'));
        final extracted = await engine.extract(
          archive,
          out,
          password: password,
        );
        expect(extracted, hasLength(2));
        final helloPath = _findExtracted(extracted, 'docs/привет.txt')!;
        expect(
          _sameBytes(
            await File(helloPath).readAsBytes(),
            await helloFile.readAsBytes(),
          ),
          isTrue,
        );
        expect(await engine.test(archive, password: password), isTrue);
        await expectLater(
          engine.test(archive, password: 'Wrong-Pass'),
          throwsA(isA<ArchivePasswordException>()),
        );
      },
      skip: available ? false : skipReason,
    );

    test('ZIP AES-256: заголовки видны, содержимое требует пароль', () async {
      final dir = await testDir('zip_aes');
      final archive = File(p.join(dir.path, 'secret.zip'));
      const password = 'ZipSecret-1';
      final created = await engine.create(
        <FileSystemEntity>[sourceDocs],
        archive,
        options: const ArchiveCreateOptions(
          format: ArchiveFormat.zip,
          compressionLevel: 5,
          password: password,
        ),
      );
      expect(created.encrypted, isTrue);
      expect(created.encryptHeaders, isFalse);

      final entries = await engine.list(archive);
      expect(entries.any((entry) => entry.encrypted), isTrue);
      final helloEntry = entries.firstWhere(
        (entry) => entry.path == 'docs/привет.txt',
      );
      expect(helloEntry.encrypted, isTrue);
      expect(helloEntry.method, contains('AES-256'));

      await expectLater(
        engine.test(archive),
        throwsA(isA<ArchivePasswordException>()),
      );
      final noPasswordOut = Directory(p.join(dir.path, 'out_none'));
      await expectLater(
        engine.extract(archive, noPasswordOut),
        throwsA(isA<ArchivePasswordException>()),
      );
      expect(await noPasswordOut.exists(), isFalse);
      final wrongOut = Directory(p.join(dir.path, 'out_wrong'));
      await expectLater(
        engine.extract(archive, wrongOut, password: 'Wrong-Pass'),
        throwsA(isA<ArchivePasswordException>()),
      );
      expect(await wrongOut.exists(), isFalse);

      final out = Directory(p.join(dir.path, 'out_ok'));
      final extracted = await engine.extract(archive, out, password: password);
      expect(extracted, hasLength(2));
      final helloPath = _findExtracted(extracted, 'docs/привет.txt')!;
      expect(
        _sameBytes(
          await File(helloPath).readAsBytes(),
          await helloFile.readAsBytes(),
        ),
        isTrue,
      );
      expect(await engine.test(archive, password: password), isTrue);
    }, skip: available ? false : skipReason);

    test(
      'Многотомные 7z и zip: тома, список, тест и распаковка первого тома',
      () async {
        final dir = await testDir('volumes');
        final archive = File(p.join(dir.path, 'multi.7z'));
        final created = await engine.create(
          <FileSystemEntity>[bigFile],
          archive,
          options: const ArchiveCreateOptions(
            format: ArchiveFormat.sevenZip,
            compressionLevel: 1,
            splitVolumeBytes: 20480,
          ),
        );
        expect(created.volumeCount, greaterThan(1));
        expect(created.files, hasLength(created.volumeCount));
        for (final file in created.files) {
          expect(await file.exists(), isTrue);
          expect(await file.length(), lessThanOrEqualTo(20480));
        }
        final names = created.files
            .map((file) => p.basename(file.path))
            .toList();
        expect(names.first, 'multi.7z.001');
        expect(names[1], 'multi.7z.002');
        expect(await archive.exists(), isFalse);

        final listing = await engine.listArchive(created.primary);
        expect(listing.formatType, '7z');
        expect(listing.entries.single.path, 'big.bin');
        expect(listing.entries.single.size, bigBytes.length);
        expect(await engine.test(created.primary), isTrue);

        final out = Directory(p.join(dir.path, 'out_7z'));
        final extracted = await engine.extract(created.primary, out);
        expect(extracted, hasLength(1));
        expect(p.basename(extracted.single), 'big.bin');
        expect(
          _sameBytes(await File(extracted.single).readAsBytes(), bigBytes),
          isTrue,
        );

        final zipArchive = File(p.join(dir.path, 'multi.zip'));
        final zipCreated = await engine.create(
          <FileSystemEntity>[bigFile],
          zipArchive,
          options: const ArchiveCreateOptions(
            format: ArchiveFormat.zip,
            compressionLevel: 1,
            splitVolumeBytes: 20480,
          ),
        );
        expect(zipCreated.volumeCount, greaterThan(1));
        expect(p.basename(zipCreated.primary.path), 'multi.zip.001');
        expect(await engine.test(zipCreated.primary), isTrue);
        final zipOut = Directory(p.join(dir.path, 'out_zip'));
        final zipExtracted = await engine.extract(zipCreated.primary, zipOut);
        expect(zipExtracted, hasLength(1));
        expect(
          _sameBytes(await File(zipExtracted.single).readAsBytes(), bigBytes),
          isTrue,
        );
      },
      skip: available ? false : skipReason,
    );

    test(
      'TAR, GZIP, BZIP2, XZ: создание, список, распаковка и ограничения',
      () async {
        final dir = await testDir('formats');

        final tar = File(p.join(dir.path, 'docs.tar'));
        await engine.create(
          <FileSystemEntity>[sourceDocs],
          tar,
          options: const ArchiveCreateOptions(format: ArchiveFormat.tar),
        );
        final tarEntries = await engine.list(tar);
        expect(
          tarEntries.map((entry) => entry.path),
          containsAll(<String>['docs/привет.txt', 'docs/папка/файл2.txt']),
        );
        final tarOut = Directory(p.join(dir.path, 'tar_out'));
        final tarExtracted = await engine.extract(tar, tarOut);
        expect(tarExtracted, hasLength(2));
        final tarHello = _findExtracted(tarExtracted, 'docs/привет.txt')!;
        expect(
          _sameBytes(
            await File(tarHello).readAsBytes(),
            await helloFile.readAsBytes(),
          ),
          isTrue,
        );
        expect(await engine.test(tar), isTrue);

        final gz = File(p.join(dir.path, 'hello.gz'));
        final gzCreated = await engine.create(
          <FileSystemEntity>[helloFile],
          gz,
          options: const ArchiveCreateOptions(
            format: ArchiveFormat.gzip,
            compressionLevel: 5,
          ),
        );
        expect(gzCreated.files.single.path, gz.path);
        final gzEntries = await engine.list(gz);
        expect(gzEntries, hasLength(1));
        expect(gzEntries.single.path, 'привет.txt');
        final gzOut = Directory(p.join(dir.path, 'gz_out'));
        final gzExtracted = await engine.extract(gz, gzOut);
        expect(gzExtracted, hasLength(1));
        expect(
          _sameBytes(
            await File(gzExtracted.single).readAsBytes(),
            await helloFile.readAsBytes(),
          ),
          isTrue,
        );

        await expectLater(
          engine.create(
            <FileSystemEntity>[helloFile, nestedFile],
            File(p.join(dir.path, 'bad.gz')),
            options: const ArchiveCreateOptions(format: ArchiveFormat.gzip),
          ),
          throwsA(isA<ArchiveException>()),
        );
        await expectLater(
          engine.create(
            <FileSystemEntity>[sourceDocs],
            File(p.join(dir.path, 'dir.gz')),
            options: const ArchiveCreateOptions(format: ArchiveFormat.gzip),
          ),
          throwsA(isA<ArchiveException>()),
        );

        for (final entry in <(ArchiveFormat, String)>[
          (ArchiveFormat.bzip2, 'hello.bz2'),
          (ArchiveFormat.xz, 'hello.xz'),
        ]) {
          final format = entry.$1;
          final file = File(p.join(dir.path, entry.$2));
          await engine.create(
            <FileSystemEntity>[helloFile],
            file,
            options: ArchiveCreateOptions(format: format),
          );
          final entries = await engine.list(file);
          expect(entries, hasLength(1));
          expect(entries.single.path, 'hello');
          final out = Directory(p.join(dir.path, 'out_${format.name}'));
          final extracted = await engine.extract(file, out);
          expect(extracted, hasLength(1));
          expect(
            _sameBytes(
              await File(extracted.single).readAsBytes(),
              await helloFile.readAsBytes(),
            ),
            isTrue,
          );
          expect(await engine.test(file), isTrue);
        }

        final zst = File(p.join(dir.path, 'fake.zst'));
        await zst.writeAsBytes(utf8.encode('not an archive'));
        await expectLater(
          engine.list(zst),
          throwsA(
            isA<ArchiveException>().having(
              (error) => error.message,
              'message',
              contains('ZSTD'),
            ),
          ),
        );
        await expectLater(
          engine.create(
            <FileSystemEntity>[helloFile],
            File(p.join(dir.path, 'bad.zst')),
            options: const ArchiveCreateOptions(format: ArchiveFormat.gzip),
          ),
          throwsA(
            isA<ArchiveException>().having(
              (error) => error.message,
              'message',
              contains('ZSTD'),
            ),
          ),
        );
      },
      skip: available ? false : skipReason,
    );

    test(
      'Битый и усечённый архив: ArchiveCorruptedException, test=false',
      () async {
        final dir = await testDir('corrupt');
        final corrupt = File(p.join(dir.path, 'corrupt.zip'));
        await corrupt.writeAsBytes(
          List<int>.generate(256, (i) => (i * 7 + 3) % 256),
          flush: true,
        );
        await expectLater(
          engine.list(corrupt),
          throwsA(isA<ArchiveCorruptedException>()),
        );
        await expectLater(
          engine.extract(corrupt, Directory(p.join(dir.path, 'out_corrupt'))),
          throwsA(isA<ArchiveCorruptedException>()),
        );
        expect(await engine.test(corrupt), isFalse);

        final valid = File(p.join(dir.path, 'valid.zip'));
        await engine.create(
          <FileSystemEntity>[sourceDocs],
          valid,
          options: const ArchiveCreateOptions(format: ArchiveFormat.zip),
        );
        final bytes = await valid.readAsBytes();
        final truncated = File(p.join(dir.path, 'truncated.zip'));
        await truncated.writeAsBytes(
          bytes.sublist(0, bytes.length ~/ 2),
          flush: true,
        );
        await expectLater(
          engine.list(truncated),
          throwsA(isA<ArchiveCorruptedException>()),
        );
        expect(await engine.test(truncated), isFalse);

        await expectLater(
          engine.list(File(p.join(dir.path, 'missing.zip'))),
          throwsA(isA<ArchiveException>()),
        );
      },
      skip: available ? false : skipReason,
    );

    test(
      'Path traversal из архива отклоняется, файл вне каталога не создаётся',
      () async {
        final dir = await testDir('traversal');
        final zip = File(p.join(dir.path, 'evil.zip'));
        final archive = pkg_archive.Archive()
          ..add(
            pkg_archive.ArchiveFile.bytes(
              '../evil.txt',
              Uint8List.fromList(utf8.encode('bad')),
            ),
          )
          ..add(
            pkg_archive.ArchiveFile.bytes(
              'docs/ok.txt',
              Uint8List.fromList(utf8.encode('ok')),
            ),
          );
        await zip.writeAsBytes(
          pkg_archive.ZipEncoder().encodeBytes(archive),
          flush: true,
        );

        final listed = await engine.list(zip);
        expect(listed, isNotEmpty);
        final out = Directory(p.join(dir.path, 'out'));
        if (listed.any((entry) => entry.path.contains('..'))) {
          await expectLater(
            engine.extract(zip, out),
            throwsA(isA<ArchivePathException>()),
          );
          expect(await out.exists(), isFalse);
        } else {
          await engine.extract(zip, out);
        }
        expect(await File(p.join(dir.path, 'evil.txt')).exists(), isFalse);
        expect(
          await File(p.join(dir.path, 'out', 'evil.txt')).exists(),
          isFalse,
        );

        final out2 = Directory(p.join(dir.path, 'out2'));
        await expectLater(
          engine.extract(zip, out2, entries: const <String>['../evil.txt']),
          throwsA(isA<ArchivePathException>()),
        );
        expect(await out2.exists(), isFalse);
      },
      skip: available ? false : skipReason,
    );

    test('overwrite=false/true и execute list/create/extract/test', () async {
      final dir = await testDir('execute');
      final archive = File(p.join(dir.path, 'a.zip'));
      await engine.create(
        <FileSystemEntity>[sourceDocs],
        archive,
        options: const ArchiveCreateOptions(format: ArchiveFormat.zip),
      );
      await expectLater(
        engine.create(
          <FileSystemEntity>[sourceDocs],
          archive,
          options: const ArchiveCreateOptions(format: ArchiveFormat.zip),
        ),
        throwsA(isA<ArchiveException>()),
      );

      final replaced = await engine.create(
        <FileSystemEntity>[helloFile],
        archive,
        options: const ArchiveCreateOptions(
          format: ArchiveFormat.zip,
          overwrite: true,
        ),
      );
      expect(replaced.files.single.path, archive.path);
      final entries = await engine.list(archive);
      expect(entries.any((entry) => entry.path == 'привет.txt'), isTrue);
      expect(entries.any((entry) => entry.path.contains('файл2')), isFalse);

      await expectLater(
        engine.create(
          <FileSystemEntity>[helloFile],
          File(p.join(dir.path, 'mismatch.7z')),
          options: const ArchiveCreateOptions(format: ArchiveFormat.zip),
        ),
        throwsA(isA<ArchiveException>()),
      );

      final listResult = await engine.execute(
        EngineRequest(operation: 'list', inputs: <String>[archive.path]),
        cancel: CancellationToken(),
      );
      expect(listResult.success, isTrue);
      expect(listResult.metadata['count'], 1);
      expect(listResult.metadata['format'], 'zip');

      final testResult = await engine.execute(
        EngineRequest(operation: 'test', inputs: <String>[archive.path]),
        cancel: CancellationToken(),
      );
      expect(testResult.success, isTrue);
      expect(testResult.metadata['valid'], isTrue);

      final execOut = Directory(p.join(dir.path, 'exec_out'));
      await execOut.create();
      final extractResult = await engine.execute(
        EngineRequest(
          operation: 'extract',
          inputs: <String>[archive.path],
          outputDir: execOut.path,
        ),
        cancel: CancellationToken(),
      );
      expect(extractResult.outputs, hasLength(1));
      expect(p.basename(extractResult.outputs.single), 'привет.txt');

      final createResult = await engine.execute(
        EngineRequest(
          operation: 'create',
          inputs: <String>[helloFile.path],
          outputDir: dir.path,
          options: const <String, Object?>{
            'archive_name': 'exec.zip',
            'format': 'zip',
          },
        ),
        cancel: CancellationToken(),
      );
      expect(createResult.success, isTrue);
      expect(createResult.outputs.single, endsWith('exec.zip'));
      expect(await File(createResult.outputs.single).exists(), isTrue);

      await expectLater(
        engine.execute(
          EngineRequest(operation: 'nope', inputs: <String>[archive.path]),
          cancel: CancellationToken(),
        ),
        throwsA(isA<ArchiveException>()),
      );
    }, skip: available ? false : skipReason);

    test('Отмена токена: CancelledException без создания архива', () async {
      final dir = await testDir('cancel');
      final cancel = CancellationToken()..cancel('тест отмены');
      final archive = File(p.join(dir.path, 'cancelled.zip'));
      await expectLater(
        engine.create(<FileSystemEntity>[sourceDocs], archive, cancel: cancel),
        throwsA(isA<CancelledException>()),
      );
      expect(await archive.exists(), isFalse);

      final valid = File(p.join(dir.path, 'valid.zip'));
      await engine.create(
        <FileSystemEntity>[helloFile],
        valid,
        options: const ArchiveCreateOptions(format: ArchiveFormat.zip),
      );
      await expectLater(
        engine.list(valid, cancel: cancel),
        throwsA(isA<CancelledException>()),
      );
      await expectLater(
        engine.test(valid, cancel: cancel),
        throwsA(isA<CancelledException>()),
      );
    }, skip: available ? false : skipReason);
  });
}
