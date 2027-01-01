import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory sandbox;
  late TempFileManager manager;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('omniforge_temp_test_');
    manager = TempFileManager(
      Directory(p.join(sandbox.path, '.omniforge', 'temp')),
    );
  });

  tearDown(() async {
    if (await sandbox.exists()) {
      await sandbox.delete(recursive: true);
    }
  });

  group('TempFileManager', () {
    test('создаёт изолированное рабочее пространство задания', () async {
      final workspace = await manager.createJob('job-42');
      expect(await workspace.inputDir.exists(), isTrue);
      expect(await workspace.workDir.exists(), isTrue);
      expect(await workspace.outputDir.exists(), isTrue);
      expect(p.basename(workspace.rootDir.path), 'job-42');
      expect(p.isWithin(manager.rootDir.path, workspace.rootDir.path), isTrue);
    });

    test(
      'resolveInside отклоняет выход за пределы и абсолютные пути',
      () async {
        final workspace = await manager.createJob('job-1');
        expect(
          workspace.resolveInside(workspace.workDir, 'nested/file.txt'),
          p.join(workspace.workDir.path, 'nested', 'file.txt'),
        );
        expect(
          () => workspace.resolveInside(workspace.workDir, '../escape.txt'),
          throwsA(isA<TempFileException>()),
        );
        expect(
          () => workspace.resolveInside(
            workspace.workDir,
            r'C:\Windows\evil.txt',
          ),
          throwsA(isA<TempFileException>()),
        );
        expect(
          () => workspace.resolveInside(workspace.workDir, '/etc/passwd'),
          throwsA(isA<TempFileException>()),
        );
      },
    );

    test('commitFile проверяет SHA-256 и атомарно переносит файл', () async {
      final workspace = await manager.createJob('job-commit');
      final staged = File(p.join(workspace.outputDir.path, 'result.pdf'));
      final bytes = utf8.encode('PDF-CONTENT-СТРОКА');
      await staged.writeAsBytes(bytes, flush: true);
      final expected = sha256.convert(bytes).toString();
      final target = p.join(sandbox.path, 'exports', 'nested', 'result.pdf');

      final stages = <String>[];
      final finalPath = await manager.commitFile(
        stagedFile: staged,
        targetPath: target,
        expectedSha256: expected,
        onStage: stages.add,
      );
      expect(finalPath, target);
      expect(await File(target).readAsBytes(), bytes);
      expect(
        await staged.exists(),
        isFalse,
        reason: 'перемещённый файл не должен оставаться в temp',
      );
      expect(stages, isNotEmpty);
    });

    test('commitFile с неверным SHA-256 не создаёт целевой файл', () async {
      final workspace = await manager.createJob('job-badsha');
      final staged = File(p.join(workspace.outputDir.path, 'result.bin'));
      await staged.writeAsBytes(<int>[1, 2, 3, 4], flush: true);
      final target = p.join(sandbox.path, 'bad.bin');
      await expectLater(
        manager.commitFile(
          stagedFile: staged,
          targetPath: target,
          expectedSha256: '0' * 64,
        ),
        throwsA(isA<TempFileException>()),
      );
      expect(await File(target).exists(), isFalse);
      expect(
        await staged.exists(),
        isTrue,
        reason:
            'невалидный результат не должен удаляться до решения вызывающего',
      );
    });

    test(
      'commitFile не перезаписывает существующий файл без overwrite',
      () async {
        final workspace = await manager.createJob('job-overwrite');
        final staged = File(p.join(workspace.outputDir.path, 'result.txt'));
        await staged.writeAsString('new', flush: true);
        final target = File(p.join(sandbox.path, 'existing.txt'));
        await target.writeAsString('old', flush: true);

        await expectLater(
          manager.commitFile(stagedFile: staged, targetPath: target.path),
          throwsA(isA<TempFileException>()),
        );
        expect(await target.readAsString(), 'old');

        await manager.commitFile(
          stagedFile: staged,
          targetPath: target.path,
          overwrite: true,
        );
        expect(await target.readAsString(), 'new');
      },
    );

    test(
      'commitFile отсутствующий staged-файл даёт TempFileException',
      () async {
        await expectLater(
          manager.commitFile(
            stagedFile: File(p.join(sandbox.path, 'missing.bin')),
            targetPath: p.join(sandbox.path, 'out.bin'),
          ),
          throwsA(isA<TempFileException>()),
        );
      },
    );

    test(
      'writeTextAtomically пишет файл и не перезаписывает без разрешения',
      () async {
        final target = p.join(sandbox.path, 'meta', 'file.omniforge.json');
        await manager.writeTextAtomically(
          targetPath: target,
          contents: '{"a":1}',
        );
        expect(await File(target).readAsString(), '{"a":1}');
        await expectLater(
          manager.writeTextAtomically(
            targetPath: target,
            contents: '{"a":2}',
            overwrite: false,
          ),
          throwsA(isA<TempFileException>()),
        );
        expect(await File(target).readAsString(), '{"a":1}');
      },
    );

    test('wipeJob затирает и удаляет каталог задания', () async {
      final workspace = await manager.createJob('job-wipe');
      await File(p.join(workspace.workDir.path, 'secret.txt'))
          .writeAsString('sensitive-data-12345', flush: true);
      await Directory(p.join(workspace.workDir.path, 'sub')).create();
      await File(p.join(workspace.workDir.path, 'sub', 'deep.bin'))
          .writeAsBytes(<int>[1, 2, 3]);
      await manager.wipeJob(workspace);
      expect(await workspace.rootDir.exists(), isFalse);
    });

    test(
      'sweepStale удаляет следы прошлых запусков при холодном старте',
      () async {
        final firstRun = TempFileManager(manager.rootDir);
        final w1 = await firstRun.createJob('old-1');
        await File(p.join(w1.workDir.path, 'a.tmp')).writeAsString('x');
        final w2 = await firstRun.createJob('old-2');
        await File(p.join(w2.rootDir.path, 'stray.bin'))
            .writeAsBytes(<int>[9, 9]);
        expect(await w1.rootDir.exists(), isTrue);

        // Новый запуск приложения: активных заданий нет, все каталоги stale.
        final restarted = TempFileManager(manager.rootDir);
        final removed = await restarted.sweepStale();
        expect(removed, greaterThanOrEqualTo(2));
        final leftovers = await manager.rootDir.list().toList();
        expect(leftovers, isEmpty);
      },
    );

    test(
      'sweepStale не удаляет активные задания и защищённые каталоги',
      () async {
        final active = await manager.createJob('active-job');
        await File(p.join(active.workDir.path, 'in-progress.tmp'))
            .writeAsString('x');
        final uploads = Directory(
          p.join(manager.rootDir.path, 'api_uploads', 'upl_1'),
        )..createSync(recursive: true);
        await File(p.join(uploads.path, 'file.bin')).writeAsBytes(<int>[1, 2]);
        final updates = Directory(p.join(manager.rootDir.path, 'updates'))
          ..createSync(recursive: true);
        await File(p.join(updates.path, 'omniforge-update.apk'))
            .writeAsString('apk');
        final stale = Directory(p.join(manager.rootDir.path, 'stale-job'))
          ..createSync(recursive: true);
        await File(p.join(stale.path, 'old.tmp')).writeAsString('old');

        final removed = await manager.sweepStale();
        expect(removed, 1);
        expect(await active.rootDir.exists(), isTrue);
        expect(
          await File(p.join(active.workDir.path, 'in-progress.tmp')).exists(),
          isTrue,
        );
        expect(await uploads.exists(), isTrue);
        expect(await File(p.join(uploads.path, 'file.bin')).exists(), isTrue);
        expect(await updates.exists(), isTrue);
        expect(
          await File(p.join(updates.path, 'omniforge-update.apk')).exists(),
          isTrue,
        );
        expect(await stale.exists(), isFalse);
      },
    );

    test('sweepStale поддерживает явные protectedNames и activeJobs', () async {
      final custom = Directory(p.join(manager.rootDir.path, 'custom_keep'))
        ..createSync(recursive: true);
      await File(p.join(custom.path, 'keep.txt')).writeAsString('keep');
      final extra = Directory(p.join(manager.rootDir.path, 'extra_protected'))
        ..createSync(recursive: true);
      await File(p.join(extra.path, 'x.txt')).writeAsString('x');
      final externalActive = Directory(
        p.join(manager.rootDir.path, 'external-active'),
      )..createSync(recursive: true);
      await File(p.join(externalActive.path, 'run.tmp')).writeAsString('run');
      final stale = Directory(p.join(manager.rootDir.path, 'stale'))
        ..createSync(recursive: true);
      await File(p.join(stale.path, 'y.tmp')).writeAsString('y');

      final removed = await manager.sweepStale(
        activeJobs: const <String>{'external-active'},
        protectedNames: const <String>{'custom_keep', 'extra_protected'},
      );
      expect(removed, 1);
      expect(await custom.exists(), isTrue);
      expect(await extra.exists(), isTrue);
      expect(await externalActive.exists(), isTrue);
      expect(await stale.exists(), isFalse);
    });

    test('wipeJob снимает защиту активного задания', () async {
      final workspace = await manager.createJob('job-release');
      expect(manager.activeJobIds, contains('job-release'));
      await manager.wipeJob(workspace);
      expect(manager.activeJobIds, isNot(contains('job-release')));
      final manual = Directory(p.join(manager.rootDir.path, 'job-release'))
        ..createSync(recursive: true);
      await File(p.join(manual.path, 'stale.tmp')).writeAsString('stale');
      expect(await manager.sweepStale(), greaterThanOrEqualTo(1));
      expect(await manual.exists(), isFalse);
    });

    test('createJob с тем же id пересоздаёт каталог (reuse=false) и экранирует опасные символы', () async {
      final first = await manager.createJob('job/../x');
      await File(p.join(first.workDir.path, 'leftover.txt'))
          .writeAsString('old');
      final second = await manager.createJob('job/../x');
      expect(second.rootDir.path, first.rootDir.path);
      expect(p.isWithin(manager.rootDir.path, second.rootDir.path), isTrue);
      expect(
        await File(p.join(second.workDir.path, 'leftover.txt')).exists(),
        isFalse,
      );

      final reused = await manager.createJob('job/../x', reuse: true);
      expect(await reused.rootDir.exists(), isTrue);
    });

    test(
      'sha256OfFile совпадает с эталоном и падает на отсутствующем файле',
      () async {
        final file = File(p.join(sandbox.path, 'hash.bin'));
        final data = utf8.encode('omniforge');
        await file.writeAsBytes(data);
        expect(
          await manager.sha256OfFile(file),
          sha256.convert(data).toString(),
        );
        await expectLater(
          manager.sha256OfFile(File(p.join(sandbox.path, 'nope.bin'))),
          throwsA(isA<TempFileException>()),
        );
      },
    );
  });
}
