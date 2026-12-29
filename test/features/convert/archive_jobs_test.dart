import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/engines/archive/archive_engine.dart';
import 'package:path/path.dart' as p;

import 'convert_job_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ConvertJobHarness h;

  setUp(() async {
    h = await ConvertJobHarness.create();
  });

  tearDown(() async {
    await h.dispose();
  });

  Map<String, Object?> lastArchiveCall(String operation) =>
      h.archive.calls.lastWhere((call) => call['operation'] == operation);

  group('archive.create', () {
    test('одиночный 7z по умолчанию: файл и каталог, метрики и лог', () async {
      final folder = Directory(p.join(h.inputDir.path, 'docs'));
      final firstFile = File(p.join(folder.path, 'a.txt'));
      final nested = File(p.join(folder.path, 'nested', 'b.txt'));
      await firstFile.parent.create(recursive: true);
      await firstFile.writeAsString('12345');
      await nested.parent.create(recursive: true);
      await nested.writeAsString('123');
      final report = await h.writeText('report.txt', '1234');
      final before = await report.readAsBytes();

      final job = await h.runJob('archive.create', <String, Object?>{
        'inputs': <String>[folder.path, report.path],
      });
      final output = jobOutputs(job).single;
      expect(p.basename(output), 'docs.7z');
      expect(p.dirname(output), h.inputDir.path);
      expect(await File(output).readAsString(), 'fake-archive:7z:2');
      expect(await report.readAsBytes(), before);
      final call = lastArchiveCall('create');
      expect(call['inputs'], <String>[folder.path, report.path]);
      expect(call['archive'], endsWith('archive.7z'));
      expect(call['format'], ArchiveFormat.sevenZip);
      expect(call['compressionLevel'], 5);
      expect(call['password'], isNull);
      expect(call['encryptHeaders'], false);
      expect(call['splitVolumeBytes'], isNull);
      expect(call['overwrite'], false);
      final metrics = jobMetrics(job);
      expect(metrics['format'], '7z');
      expect(metrics['volumes'], 1);
      expect(metrics['encrypted'], false);
      expect(metrics['encrypt_headers'], false);
      expect(metrics['entries'], 2);
      expect(job.bytesIn, 5 + 3 + 4);
      expect(job.bytesOut, await File(output).length());
      h.expectTempCleaned();
    });

    test('ZIP с паролем, уровнем сжатия, томом и outputDir; 7z с шифрованием заголовков', () async {
      final source = await h.writeText('secret.txt', 'данные');
      final outDir = p.join(h.inputDir.path, 'archives');
      final zipJob = await h.runJob('archive.create', <String, Object?>{
        'inputs': <String>[source.path],
        'format': 'zip',
        'password': 'секрет',
        'compressionLevel': 9,
        'volumeMb': 1.5,
        'outputDir': outDir,
      });
      final zipOutput = jobOutputs(zipJob).single;
      expect(p.dirname(zipOutput), outDir);
      expect(p.basename(zipOutput), 'secret.zip');
      final zipCall = lastArchiveCall('create');
      expect(zipCall['format'], ArchiveFormat.zip);
      expect(zipCall['compressionLevel'], 9);
      expect(zipCall['password'], 'секрет');
      expect(zipCall['encryptHeaders'], false);
      expect(zipCall['splitVolumeBytes'], 1572864);
      final zipMetrics = jobMetrics(zipJob);
      expect(zipMetrics['format'], 'zip');
      expect(zipMetrics['encrypted'], true);
      expect(zipMetrics['encrypt_headers'], false);
      expect(zipMetrics['volumes'], 1);
      final zipLogs = await h.logsOf(zipJob.id);
      expect(
        zipLogs.any((log) => log.message.contains('секрет')),
        isFalse,
        reason: 'Пароль не должен попадать в журнал задания',
      );

      final sevenJob = await h.runJob('archive.create', <String, Object?>{
        'inputs': <String>[source.path],
        'format': '7z',
        'password': 'секрет',
        'encryptHeaders': true,
        'volumeMb': 0,
        'outputDir': outDir,
      });
      final sevenOutput = jobOutputs(sevenJob).single;
      expect(p.basename(sevenOutput), 'secret.7z');
      final sevenCall = lastArchiveCall('create');
      expect(sevenCall['encryptHeaders'], true);
      expect(sevenCall['splitVolumeBytes'], isNull);
      final sevenMetrics = jobMetrics(sevenJob);
      expect(sevenMetrics['encrypted'], true);
      expect(sevenMetrics['encrypt_headers'], true);
      h.expectTempCleaned();
    });

    test(
      'многотомный архив: нумерация томов и обход существующих томов',
      () async {
        h.archive.volumeCount = 2;
        final source = await h.writeText('multi.txt', 'данные');
        final firstJob = await h.runJob('archive.create', <String, Object?>{
          'inputs': <String>[source.path],
          'format': '7z',
          'volumeMb': 1,
        });
        final firstOutputs = jobOutputs(firstJob);
        expect(firstOutputs.map(p.basename).toList(), <String>[
          'multi.7z.001',
          'multi.7z.002',
        ]);
        expect(await File(firstOutputs[0]).readAsString(), 'fake-volume:1/2');
        expect(await File(firstOutputs[1]).readAsString(), 'fake-volume:2/2');
        expect(jobMetrics(firstJob)['volumes'], 2);
        expect(lastArchiveCall('create')['splitVolumeBytes'], 1048576);

        final secondJob = await h.runJob('archive.create', <String, Object?>{
          'inputs': <String>[source.path],
          'format': '7z',
          'volumeMb': 1,
        });
        final secondOutputs = jobOutputs(secondJob);
        expect(secondOutputs.map(p.basename).toList(), <String>[
          'multi_2.7z.001',
          'multi_2.7z.002',
        ]);
        expect(await File(firstOutputs[0]).readAsString(), 'fake-volume:1/2');

        // Занят первый том следующего варианта — берётся следующий свободный.
        await File(p.join(h.inputDir.path, 'multi_3.7z.001'))
            .writeAsString('old');
        final thirdJob = await h.runJob('archive.create', <String, Object?>{
          'inputs': <String>[source.path],
          'format': '7z',
          'volumeMb': 1,
        });
        final thirdOutputs = jobOutputs(thirdJob);
        expect(thirdOutputs.map(p.basename).toList(), <String>[
          'multi_4.7z.001',
          'multi_4.7z.002',
        ]);
        expect(
          await File(p.join(h.inputDir.path, 'multi_2.7z.001')).readAsString(),
          'fake-volume:1/2',
        );
        expect(
          await File(p.join(h.inputDir.path, 'multi_3.7z.001')).readAsString(),
          'old',
        );
        h.expectTempCleaned();
      },
    );

    test(
      'валидация archive.create: входы, формат, пароль, тома, движок',
      () async {
        final source = await h.writeText('doc.txt', '12345');
        final noInputs = await h.runJob('archive.create', <String, Object?>{
          'inputs': const <String>[],
        }, expectDone: false);
        expect(noInputs.status, JobStatus.failed);
        expect(noInputs.error ?? '', contains('inputs'));

        final missing = await h.runJob('archive.create', <String, Object?>{
          'inputs': <String>[p.join(h.inputDir.path, 'nope.txt')],
        }, expectDone: false);
        expect(missing.status, JobStatus.failed);
        expect(missing.error ?? '', contains('не найден'));

        final badFormat = await h.runJob('archive.create', <String, Object?>{
          'inputs': <String>[source.path],
          'format': 'rar',
        }, expectDone: false);
        expect(badFormat.status, JobStatus.failed);
        expect(
          badFormat.error ?? '',
          anyOf(
            contains('Создание RAR-архивов не поддерживается'),
            contains('только на чтение'),
          ),
        );

        final badLevel = await h.runJob('archive.create', <String, Object?>{
          'inputs': <String>[source.path],
          'compressionLevel': 10,
        }, expectDone: false);
        expect(badLevel.status, JobStatus.failed);
        expect(badLevel.error ?? '', contains('1..9'));

        final headersNoPassword = await h.runJob(
          'archive.create',
          <String, Object?>{
            'inputs': <String>[source.path],
            'encryptHeaders': true,
          },
          expectDone: false,
        );
        expect(headersNoPassword.status, JobStatus.failed);
        expect(headersNoPassword.error ?? '', contains('требуется пароль'));

        final headersZip = await h.runJob('archive.create', <String, Object?>{
          'inputs': <String>[source.path],
          'format': 'zip',
          'password': 'секрет',
          'encryptHeaders': true,
        }, expectDone: false);
        expect(headersZip.status, JobStatus.failed);
        expect(headersZip.error ?? '', contains('только для формата 7Z'));

        final volumeTar = await h.runJob('archive.create', <String, Object?>{
          'inputs': <String>[source.path],
          'format': 'tar',
          'volumeMb': 1,
        }, expectDone: false);
        expect(volumeTar.status, JobStatus.failed);
        expect(volumeTar.error ?? '', contains('только для ZIP и 7Z'));

        final negativeVolume = await h.runJob(
          'archive.create',
          <String, Object?>{
            'inputs': <String>[source.path],
            'volumeMb': -1,
          },
          expectDone: false,
        );
        expect(negativeVolume.status, JobStatus.failed);
        expect(negativeVolume.error ?? '', contains('отрицательным'));

        h.archive.installed = false;
        final noEngine = await h.runJob('archive.create', <String, Object?>{
          'inputs': <String>[source.path],
        }, expectDone: false);
        expect(noEngine.status, JobStatus.failed);
        expect(noEngine.error ?? '', contains('7-Zip'));
        h.archive.installed = true;

        h.archive.createError = const ArchiveException('Диск переполнен');
        final failed = await h.runJob('archive.create', <String, Object?>{
          'inputs': <String>[source.path],
        }, expectDone: false);
        expect(failed.status, JobStatus.failed);
        expect(failed.error ?? '', contains('Диск переполнен'));
        expect(File(p.join(h.inputDir.path, 'doc.7z')).existsSync(), isFalse);
        h.expectTempCleaned();
      },
    );
  });

  group('archive.extract', () {
    test(
      'распаковка во вложенный каталог по умолчанию и outputDir с коллизиями',
      () async {
        final archive = await h.writeFile('bundle.zip', <int>[
          0x50,
          0x4B,
          0x03,
          0x04,
          1,
          2,
          3,
          4,
        ]);
        final original = await archive.readAsBytes();
        final job = await h.runJob('archive.extract', <String, Object?>{
          'source': archive.path,
        });
        final outputs = jobOutputs(job);
        expect(outputs, hasLength(2));
        final baseDir = p.join(h.inputDir.path, 'bundle');
        expect(outputs[0], p.join(baseDir, 'docs', 'report.txt'));
        expect(outputs[1], p.join(baseDir, 'docs', 'nested', 'note.txt'));
        expect(
          await File(outputs[0]).readAsString(),
          'fake-extracted:docs/report.txt',
        );
        expect(
          await File(outputs[1]).readAsString(),
          'fake-extracted:docs/nested/note.txt',
        );
        expect(await archive.readAsBytes(), original);
        final call = lastArchiveCall('extract');
        expect(call['archive'], archive.path);
        expect(p.basename(call['outputDir']! as String), 'extracted');
        expect(
          p.isWithin(h.tempManager.rootDir.path, call['outputDir']! as String),
          isTrue,
        );
        expect(call['password'], isNull);
        expect(call['overwrite'], true);
        final metrics = jobMetrics(job);
        expect(metrics['files'], 2);
        expect(metrics['archive'], 'bundle.zip');
        expect(job.bytesIn, original.length);
        expect(
          job.bytesOut,
          await File(outputs[0]).length() + await File(outputs[1]).length(),
        );

        final outDir = Directory(p.join(h.inputDir.path, 'extracted_out'));
        final existing = File(p.join(outDir.path, 'docs', 'report.txt'));
        await existing.parent.create(recursive: true);
        await existing.writeAsString('старый файл');
        final second = await h.runJob('archive.extract', <String, Object?>{
          'source': archive.path,
          'outputDir': outDir.path,
          'password': 'секрет',
        });
        final secondOutputs = jobOutputs(second);
        expect(secondOutputs[0], p.join(outDir.path, 'docs', 'report_2.txt'));
        expect(
          secondOutputs[1],
          p.join(outDir.path, 'docs', 'nested', 'note.txt'),
        );
        expect(await existing.readAsString(), 'старый файл');
        expect(lastArchiveCall('extract')['password'], 'секрет');
        final logs = await h.logsOf(second.id);
        expect(logs.any((log) => log.message.contains('секрет')), isFalse);
        h.expectTempCleaned();
      },
    );

    test('базовые имена архивов (.tar.gz, .7z.001), пустой архив', () async {
      final tarGz = await h.writeFile('data.tar.gz', <int>[1, 2, 3]);
      final tarJob = await h.runJob('archive.extract', <String, Object?>{
        'source': tarGz.path,
      });
      expect(
        jobOutputs(tarJob).first,
        p.join(h.inputDir.path, 'data', 'docs', 'report.txt'),
      );

      final volume = await h.writeFile('doc.7z.001', <int>[4, 5, 6]);
      final volumeJob = await h.runJob('archive.extract', <String, Object?>{
        'source': volume.path,
      });
      expect(
        jobOutputs(volumeJob).first,
        p.join(h.inputDir.path, 'doc', 'docs', 'report.txt'),
      );

      h.archive.extractRelativePaths = const <String>[];
      final emptyArchive = await h.writeFile('empty.zip', <int>[7, 8, 9]);
      final emptyJob = await h.runJob('archive.extract', <String, Object?>{
        'source': emptyArchive.path,
      });
      expect(emptyJob.status, JobStatus.done);
      expect(jobOutputs(emptyJob), isEmpty);
      final metrics = jobMetrics(emptyJob);
      expect(metrics['files'], 0);
      expect(metrics['archive'], 'empty.zip');
      expect(emptyJob.bytesOut, 0);
      final logs = await h.logsOf(emptyJob.id);
      expect(logs.any((log) => log.message.contains('Архив пуст')), isTrue);
      h.expectTempCleaned();
    });

    test('ошибки распаковки, path traversal и недоступный движок', () async {
      final archive = await h.writeFile('protected.zip', <int>[1, 2, 3]);
      h.archive.extractError = const ArchivePasswordException(
        'Неверный пароль или архив защищён паролем.',
      );
      final passwordError = await h.runJob('archive.extract', <String, Object?>{
        'source': archive.path,
      }, expectDone: false);
      expect(passwordError.status, JobStatus.failed);
      expect(passwordError.error ?? '', contains('Неверный пароль'));
      h.archive.extractError = null;

      h.archive.extractRelativePaths = const <String>['../evil.txt'];
      final traversal = await h.runJob('archive.extract', <String, Object?>{
        'source': archive.path,
      }, expectDone: false);
      expect(traversal.status, JobStatus.failed);
      expect(traversal.error ?? '', contains('вне рабочего каталога'));
      expect(File(p.join(h.inputDir.path, 'evil.txt')).existsSync(), isFalse);

      h.archive.extractRelativePaths = const <String>['docs/report.txt'];
      h.archive.extractWriteFiles = false;
      final missing = await h.runJob('archive.extract', <String, Object?>{
        'source': archive.path,
      }, expectDone: false);
      expect(missing.status, JobStatus.failed);
      expect(missing.error ?? '', contains('не найден'));
      h.archive.extractWriteFiles = true;

      h.archive.installed = false;
      final noEngine = await h.runJob('archive.extract', <String, Object?>{
        'source': archive.path,
      }, expectDone: false);
      expect(noEngine.status, JobStatus.failed);
      expect(noEngine.error ?? '', contains('7-Zip'));

      final noSource = await h.runJob('archive.extract', <String, Object?>{
        'source': p.join(h.inputDir.path, 'missing.zip'),
      }, expectDone: false);
      expect(noSource.status, JobStatus.failed);
      expect(noSource.error ?? '', contains('не найден'));
      h.expectTempCleaned();
    });
  });
}
