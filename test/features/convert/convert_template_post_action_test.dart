import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/content/fileconverter_presets.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/storage/app_database.dart';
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

  group('convert.file: outputFileNameTemplate', () {
    test(
      'шаблон (p)(f) (24fps) без outputDir сохраняет в каталог исходника',
      () async {
        final source = await h.writeText('clips/clip.json', '{"a":1}');
        final job = await h.runJob('convert.file', <String, Object?>{
          'source': source.path,
          'targetFormat': 'yaml',
          'outputFileNameTemplate': '(p)(f) (24fps)',
        });
        final output = jobOutputs(job).single;
        expect(p.basename(output), 'clip (24fps).yaml');
        expect(p.dirname(output), p.dirname(source.path));
        expect(await File(output).readAsString(), contains('a: 1'));
        final metrics = jobMetrics(job);
        expect(metrics['output_name_template_applied'], isTrue);
        expect(metrics['target_name'], 'clip (24fps).yaml');
        expect(metrics['post_action'], 'none');
        expect(metrics['source_action'], 'kept');
        expect(source.existsSync(), isTrue);
        h.expectTempCleaned();
      },
    );

    test(
      'шаблон с outputDir использует только имя файла внутри outputDir',
      () async {
        final outDir = Directory(p.join(h.sandbox.path, 'out'));
        await outDir.create(recursive: true);
        final source = await h.writeText('in/doc.json', '{"b":2}');
        final job = await h.runJob('convert.file', <String, Object?>{
          'source': source.path,
          'targetFormat': 'yaml',
          'outputDir': outDir.path,
          'outputFileNameTemplate': '(p)(f) (720p)',
        });
        final output = jobOutputs(job).single;
        expect(output, p.join(outDir.path, 'doc (720p).yaml'));
        expect(await File(output).exists(), isTrue);
        expect(jobMetrics(job)['output_name_template_applied'], isTrue);
        h.expectTempCleaned();
      },
    );

    test('уникальность имени: повторный запуск создаёт _2', () async {
      final source = await h.writeText('uniq/doc.json', '{"c":3}');
      final first = await h.runJob('convert.file', <String, Object?>{
        'source': source.path,
        'targetFormat': 'yaml',
        'outputFileNameTemplate': '(p)(f) (copy)',
      });
      final second = await h.runJob('convert.file', <String, Object?>{
        'source': source.path,
        'targetFormat': 'yaml',
        'outputFileNameTemplate': '(p)(f) (copy)',
      });
      expect(p.basename(jobOutputs(first).single), 'doc (copy).yaml');
      expect(p.basename(jobOutputs(second).single), 'doc (copy)_2.yaml');
      expect(
        await File(jobOutputs(first).single).readAsString(),
        await File(jobOutputs(second).single).readAsString(),
      );
      h.expectTempCleaned();
    });

    test('номера (n:i)/(n:c) из outputNumberIndex/outputNumberMax', () async {
      final source = await h.writeText('paged/scan.json', '{"d":4}');
      final job = await h.runJob('convert.file', <String, Object?>{
        'source': source.path,
        'targetFormat': 'yaml',
        'outputFileNameTemplate': '(p)(f) (n:i) of (n:c)',
        'outputNumberIndex': 2,
        'outputNumberMax': 5,
      });
      expect(p.basename(jobOutputs(job).single), 'scan 2 of 5.yaml');
      h.expectTempCleaned();
    });

    test('запрет перехода .. в шаблоне (в т.ч. с outputDir)', () async {
      final source = await h.writeText('sec/doc.json', '{"e":5}');
      final outDir = Directory(p.join(h.sandbox.path, 'safe_out'));
      await outDir.create(recursive: true);
      for (final withDir in <bool>[false, true]) {
        final job = await h.runJob('convert.file', <String, Object?>{
          'source': source.path,
          'targetFormat': 'yaml',
          'outputFileNameTemplate': '../evil/(f)',
          if (withDir) 'outputDir': outDir.path,
        }, expectDone: false);
        expect(job.status, JobStatus.failed);
        expect(job.error ?? '', contains('Запрещён переход'));
        expect(Directory(p.join(h.sandbox.path, 'evil')).existsSync(), isFalse);
        expect(
          Directory(p.join(h.inputDir.path, 'evil')).existsSync(),
          isFalse,
        );
        expect(source.existsSync(), isTrue);
      }
      h.expectTempCleaned();
    });

    test(
      'без шаблона поведение прежнее (output_name_template_applied=false)',
      () async {
        final source = await h.writeText('plain/doc.json', '{"f":6}');
        final job = await h.runJob('convert.file', <String, Object?>{
          'source': source.path,
          'targetFormat': 'yaml',
        });
        expect(p.basename(jobOutputs(job).single), 'doc.yaml');
        expect(jobMetrics(job)['output_name_template_applied'], isFalse);
        expect(jobMetrics(job).containsKey('target_name'), isFalse);
        h.expectTempCleaned();
      },
    );
  });

  group('convert.file: postAction', () {
    test(
      'MoveInArchiveFolder переносит исходник в Archive после коммита',
      () async {
        final source = await h.writeText('move/doc.json', '{"a":1}');
        final job = await h.runJob('convert.file', <String, Object?>{
          'source': source.path,
          'targetFormat': 'yaml',
          'postAction': 'MoveInArchiveFolder',
        });
        final output = jobOutputs(job).single;
        expect(p.basename(output), 'doc.yaml');
        expect(await File(output).exists(), isTrue);
        expect(source.existsSync(), isFalse);
        final archived = File(
          p.join(p.dirname(source.path), 'Archive', 'doc.json'),
        );
        expect(archived.existsSync(), isTrue);
        expect(await archived.readAsString(), '{"a":1}');
        final metrics = jobMetrics(job);
        expect(metrics['post_action'], 'moveInArchiveFolder');
        expect(metrics['post_action_requested'], 'moveInArchiveFolder');
        expect(metrics['source_action'], 'moved');
        expect(metrics['archive_path'], archived.path);
        h.expectTempCleaned();
      },
    );

    test(
      'MoveInArchiveFolder не затирает существующий файл в Archive',
      () async {
        final source = await h.writeText('conflict/doc.json', '{"new":true}');
        final archiveDir = Directory(p.join(p.dirname(source.path), 'Archive'));
        await archiveDir.create(recursive: true);
        final existing = File(p.join(archiveDir.path, 'doc.json'))
          ..writeAsStringSync('{"old":true}');
        final job = await h.runJob('convert.file', <String, Object?>{
          'source': source.path,
          'targetFormat': 'yaml',
          'postAction': 'MoveInArchiveFolder',
        });
        expect(source.existsSync(), isFalse);
        expect(existing.readAsStringSync(), '{"old":true}');
        final moved = File(p.join(archiveDir.path, 'doc_2.json'));
        expect(moved.readAsStringSync(), '{"new":true}');
        expect(jobMetrics(job)['source_action'], 'moved');
        expect(jobMetrics(job)['archive_path'], moved.path);
        h.expectTempCleaned();
      },
    );

    test('Delete удаляет исходник только после успешного коммита', () async {
      final source = await h.writeText('del/doc.json', '{"a":1}');
      final job = await h.runJob('convert.file', <String, Object?>{
        'source': source.path,
        'targetFormat': 'yaml',
        'postAction': 'delete',
      });
      final output = jobOutputs(job).single;
      expect(await File(output).exists(), isTrue);
      expect(source.existsSync(), isFalse);
      final metrics = jobMetrics(job);
      expect(metrics['post_action'], 'delete');
      expect(metrics['source_action'], 'deleted');
      expect(metrics.containsKey('archive_path'), isFalse);
      h.expectTempCleaned();
    });

    test(
      'ошибка пост-действия не отменяет результат: warn и metric error',
      () async {
        final folder = Directory(p.join(h.sandbox.path, 'blocked'));
        await folder.create(recursive: true);
        final source = File(p.join(folder.path, 'doc.json'))
          ..writeAsStringSync('{"a":1}');
        // Файл с именем Archive блокирует создание каталога Archive.
        File(p.join(folder.path, 'Archive')).writeAsStringSync('not a dir');
        final job = await h.runJob('convert.file', <String, Object?>{
          'source': source.path,
          'targetFormat': 'yaml',
          'postAction': 'MoveInArchiveFolder',
        });
        final output = jobOutputs(job).single;
        expect(await File(output).readAsString(), contains('a: 1'));
        expect(source.existsSync(), isTrue);
        final metrics = jobMetrics(job);
        expect(metrics['post_action'], 'error');
        expect(metrics['post_action_requested'], 'moveInArchiveFolder');
        expect(metrics['source_action'], 'kept');
        expect('${metrics['post_action_error']}', isNotEmpty);
        var hasWarnLog = false;
        for (var attempt = 0; attempt < 50 && !hasWarnLog; attempt++) {
          final logs = await h.logsOf(job.id);
          hasWarnLog = logs.any(
            (log) =>
                log.level == 'warn' &&
                log.message.contains('Не удалось выполнить пост-действие'),
          );
        }
        expect(hasWarnLog, isTrue);
        h.expectTempCleaned();
      },
    );

    test('неизвестное пост-действие отклоняется до конвертации', () async {
      final source = await h.writeText('bad/doc.json', '{"a":1}');
      final job = await h.runJob('convert.file', <String, Object?>{
        'source': source.path,
        'targetFormat': 'yaml',
        'postAction': 'Explode',
      }, expectDone: false);
      expect(job.status, JobStatus.failed);
      expect(job.error ?? '', contains('Неизвестное пост-действие'));
      expect(source.existsSync(), isTrue);
      expect(
        File(p.join(p.dirname(source.path), 'doc.yaml')).existsSync(),
        isFalse,
      );
      h.expectTempCleaned();
    });

    test('при ошибке конвертации postAction Delete не выполняется', () async {
      h.libreOffice.failWith = const EngineException('Сбой конвертера');
      final source = await h.writeText('fail/note.txt', 'привет');
      final job = await h.runJob('convert.file', <String, Object?>{
        'source': source.path,
        'targetFormat': 'docx',
        'postAction': 'Delete',
      }, expectDone: false);
      expect(job.status, JobStatus.failed);
      expect(job.error ?? '', contains('Сбой конвертера'));
      expect(source.existsSync(), isTrue);
      expect(
        File(p.join(p.dirname(source.path), 'note.docx')).existsSync(),
        isFalse,
      );
      h.expectTempCleaned();
    });

    test(
      'шаблон и postAction вместе: имя по шаблону и перенос в Archive',
      () async {
        final source = await h.writeText('combo/clip.json', '{"a":1}');
        final job = await h.runJob('convert.file', <String, Object?>{
          'source': source.path,
          'targetFormat': 'yaml',
          'outputFileNameTemplate': '(p)(f) (24fps)',
          'postAction': 'MoveInArchiveFolder',
        });
        expect(p.basename(jobOutputs(job).single), 'clip (24fps).yaml');
        expect(source.existsSync(), isFalse);
        expect(
          File(p.join(p.dirname(source.path), 'Archive', 'clip.json'))
              .existsSync(),
          isTrue,
        );
        expect(jobMetrics(job)['output_name_template_applied'], isTrue);
        expect(jobMetrics(job)['source_action'], 'moved');
        h.expectTempCleaned();
      },
    );
  });

  group('пресеты File Converter: effectiveJobInput', () {
    test('шаблон, номера и postAction попадают в задание', () {
      final preset = FileConverterPresetCatalog.parseXml('''
<Settings>
  <ConversionPreset Name="Custom" OutputType="Png">
    <InputTypes>jpg</InputTypes>
    <InputPostConversionAction>MoveInArchiveFolder</InputPostConversionAction>
    <OutputFileNameTemplate>(p)(f) (n:i) of (n:c)</OutputFileNameTemplate>
    <Settings Key="ImageQuality" Value="80" />
  </ConversionPreset>
</Settings>
''').single;
      expect(preset.jobInput.containsKey('outputFileNameTemplate'), isFalse);
      final input = preset.effectiveJobInput(
        sourcePath: 'in/a.jpg',
        outputDir: 'out',
        numberIndex: 2,
        numberMax: 3,
      );
      expect(input['source'], 'in/a.jpg');
      expect(input['targetFormat'], 'png');
      expect(input['quality'], 80);
      expect(input['postAction'], 'MoveInArchiveFolder');
      expect(input['outputFileNameTemplate'], '(p)(f) (n:i) of (n:c)');
      expect(input['outputNumberIndex'], 2);
      expect(input['outputNumberMax'], 3);
      expect(input['outputDir'], 'out');
    });

    test('стандартный шаблон (p)(f) не добавляет лишних ключей', () {
      final preset = FileConverterPresetCatalog.parseXml('''
<Settings>
  <ConversionPreset Name="Plain" OutputType="Png">
    <InputTypes>jpg</InputTypes>
  </ConversionPreset>
</Settings>
''').single;
      final input = preset.effectiveJobInput(sourcePath: 'a.jpg');
      expect(input, <String, Object?>{
        'targetFormat': 'png',
        'source': 'a.jpg',
      });
    });

    test(
      'применение пресета с шаблоном и Archive через convert.file',
      () async {
        final preset = FileConverterPresetCatalog.parseXml('''
<Settings>
  <ConversionPreset Name="Yaml Pack" OutputType="Yaml">
    <InputTypes>json</InputTypes>
    <InputPostConversionAction>MoveInArchiveFolder</InputPostConversionAction>
    <OutputFileNameTemplate>(p)(f) (pack)</OutputFileNameTemplate>
  </ConversionPreset>
</Settings>
''').single;
        final source = await h.writeText('preset/data.json', '{"k":1}');
        final job = await h.runJob(
          'convert.file',
          preset.effectiveJobInput(sourcePath: source.path),
        );
        expect(p.basename(jobOutputs(job).single), 'data (pack).yaml');
        expect(source.existsSync(), isFalse);
        expect(
          File(p.join(p.dirname(source.path), 'Archive', 'data.json'))
              .existsSync(),
          isTrue,
        );
        expect(jobMetrics(job)['output_name_template_applied'], isTrue);
        h.expectTempCleaned();
      },
    );
  });
}
