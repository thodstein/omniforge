import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/engines/archive/archive_engine.dart';
import 'package:omniforge/features/archive_tools/archive_tools_screen.dart';
import 'package:path/path.dart' as p;

import '../../widget/stage5_fakes.dart';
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

  List<Map<String, Object?>> createCalls() => h.archive.calls
      .where((call) => call['operation'] == 'create')
      .toList(growable: false);

  group('archive.create batchPerInput', () {
    test('по умолчанию (false) упаковывает все inputs в один архив', () async {
      final a = await h.writeText('a.txt', 'a');
      final b = await h.writeText('b.txt', 'bb');
      final job = await h.runJob('archive.create', <String, Object?>{
        'inputs': <String>[a.path, b.path],
        'format': 'zip',
      });
      final outputs = jobOutputs(job);
      expect(outputs, hasLength(1));
      expect(p.basename(outputs.single), 'a.zip');
      final call = createCalls().single;
      expect(call['inputs'], <String>[a.path, b.path]);
      expect(call['overwrite'], false);
      expect(await File(outputs.single).readAsString(), 'fake-archive:zip:2');
      expect(jobMetrics(job)['batch'], isNull);
      h.expectTempCleaned();
    });

    test('true создаёт отдельный архив для каждого файла и папки', () async {
      final folder = Directory(p.join(h.inputDir.path, 'my.docs'));
      final inner = File(p.join(folder.path, 'inner.txt'));
      await inner.parent.create(recursive: true);
      await inner.writeAsString('12345');
      final report = await h.writeText('report.txt', '1234');
      final data = await h.writeText('data.csv', 'x,y');
      final inputs = <String>[folder.path, report.path, data.path];

      final job = await h.runJob('archive.create', <String, Object?>{
        'inputs': inputs,
        'format': 'zip',
        'batchPerInput': true,
      });
      final outputs = jobOutputs(job);
      expect(outputs.map(p.basename).toList(), <String>[
        'my.docs.zip',
        'report.zip',
        'data.zip',
      ]);
      for (final output in outputs) {
        expect(p.dirname(output), h.inputDir.path);
        expect(await File(output).readAsString(), 'fake-archive:zip:1');
      }
      final calls = createCalls();
      expect(calls, hasLength(3));
      for (var i = 0; i < inputs.length; i++) {
        expect(calls[i]['inputs'], <String>[inputs[i]]);
        expect(calls[i]['overwrite'], false);
      }
      final metrics = jobMetrics(job);
      expect(metrics['batch'], isTrue);
      expect(metrics['archives'], 3);
      expect(metrics['entries'], 3);
      expect(metrics['volumes'], 3);
      expect(metrics['format'], 'zip');
      expect(job.bytesIn, 5 + 4 + 3);
      expect(job.bytesOut, await _totalBytes(outputs));
      final logs = await h.logsOf(job.id);
      expect(logs.any((log) => log.message.contains('Архивы созданы')), isTrue);
      h.expectTempCleaned();
    });

    test(
      'совпадающие имена и outputDir: уникальные пути без перезаписи',
      () async {
        final a1 = await h.writeText('one/same.txt', 'one');
        final a2 = await h.writeText('two/same.txt', 'two');
        final outDir = p.join(h.inputDir.path, 'out');

        final job = await h.runJob('archive.create', <String, Object?>{
          'inputs': <String>[a1.path, a2.path],
          'format': '7z',
          'batchPerInput': true,
          'outputDir': outDir,
        });
        final outputs = jobOutputs(job);
        expect(outputs.map(p.basename).toList(), <String>[
          'same.7z',
          'same_2.7z',
        ]);
        for (final output in outputs) {
          expect(p.dirname(output), outDir);
          expect(await File(output).readAsString(), 'fake-archive:7z:1');
        }
        expect(await a1.readAsString(), 'one');
        expect(await a2.readAsString(), 'two');
        h.expectTempCleaned();
      },
    );

    test(
      'тома, пароль и шифрование заголовков применяются к каждому архиву',
      () async {
        h.archive.volumeCount = 2;
        final a = await h.writeText('a.txt', 'a');
        final b = await h.writeText('b.txt', 'b');

        final job = await h.runJob('archive.create', <String, Object?>{
          'inputs': <String>[a.path, b.path],
          'format': '7z',
          'password': 'секрет',
          'encryptHeaders': true,
          'volumeMb': 1,
          'batchPerInput': true,
        });
        final outputs = jobOutputs(job);
        expect(outputs.map(p.basename).toList(), <String>[
          'a.7z.001',
          'a.7z.002',
          'b.7z.001',
          'b.7z.002',
        ]);
        for (final output in outputs) {
          expect(await File(output).exists(), isTrue);
        }
        final calls = createCalls();
        expect(calls, hasLength(2));
        for (final call in calls) {
          expect(call['inputs'], hasLength(1));
          expect(call['password'], 'секрет');
          expect(call['encryptHeaders'], true);
          expect(call['splitVolumeBytes'], 1048576);
        }
        final metrics = jobMetrics(job);
        expect(metrics['archives'], 2);
        expect(metrics['volumes'], 4);
        expect(metrics['encrypted'], true);
        expect(metrics['encrypt_headers'], true);
        final logs = await h.logsOf(job.id);
        expect(logs.any((log) => log.message.contains('секрет')), isFalse);
        h.expectTempCleaned();
      },
    );

    test(
      'GZ/BZ2/XZ в пакетном режиме: по архиву на файл, папки запрещены',
      () async {
        final a = await h.writeText('a.txt', 'a');
        final b = await h.writeText('b.txt', 'bb');
        final job = await h.runJob('archive.create', <String, Object?>{
          'inputs': <String>[a.path, b.path],
          'format': 'gz',
          'batchPerInput': true,
        });
        final outputs = jobOutputs(job);
        expect(outputs.map(p.basename).toList(), <String>['a.gz', 'b.gz']);
        expect(await File(outputs[0]).readAsString(), 'fake-archive:gzip:1');
        expect(await File(outputs[1]).readAsString(), 'fake-archive:gzip:1');

        final folder = Directory(p.join(h.inputDir.path, 'folder'));
        await folder.create(recursive: true);
        final bad = await h.runJob('archive.create', <String, Object?>{
          'inputs': <String>[a.path, folder.path],
          'format': 'xz',
          'batchPerInput': true,
        }, expectDone: false);
        expect(bad.status, JobStatus.failed);
        expect(bad.error ?? '', contains('только одного файла'));
        expect(File(p.join(h.inputDir.path, 'a.xz')).existsSync(), isFalse);
        expect(
          File(p.join(h.inputDir.path, 'folder.xz')).existsSync(),
          isFalse,
        );
        expect(createCalls(), hasLength(2));
        h.expectTempCleaned();
      },
    );

    test(
      'ошибка движка в пакетном режиме: задание failed, temp очищен',
      () async {
        h.archive.createError = const ArchiveException('Диск переполнен');
        final a = await h.writeText('a.txt', 'a');
        final job = await h.runJob('archive.create', <String, Object?>{
          'inputs': <String>[a.path],
          'batchPerInput': true,
        }, expectDone: false);
        expect(job.status, JobStatus.failed);
        expect(job.error ?? '', contains('Диск переполнен'));
        expect(File(p.join(h.inputDir.path, 'a.7z')).existsSync(), isFalse);
        h.expectTempCleaned();
      },
    );
  });

  testWidgets('UI Архивы: переключатель batchPerInput попадает в задание', (
    tester,
  ) async {
    stage5SetSurface(tester, const Size(430, 2400));
    final h = (await tester.runAsync(() async {
      final harness = await Stage5Harness.create();
      await harness.writeFile('a.txt', contents: 'a');
      await harness.writeFile('b.txt', contents: 'b');
      return harness;
    }))!;
    final a = p.join(h.sandbox.path, 'a.txt');
    final b = p.join(h.sandbox.path, 'b.txt');

    await tester.pumpWidget(
      h.app(ArchiveToolsScreen(initialFiles: <String>[a, b])),
    );
    await stage5PumpAsync(tester);

    final switchFinder = find.byKey(
      const ValueKey<String>('archive-batch-per-input'),
    );
    expect(switchFinder, findsOneWidget);
    expect(tester.widget<SwitchListTile>(switchFinder).value, isFalse);

    await tester.ensureVisible(switchFinder);
    await tester.pump();
    await tester.tap(switchFinder);
    await tester.pump();
    expect(tester.widget<SwitchListTile>(switchFinder).value, isTrue);

    await stage5Tap(tester, find.text('Создать архив'));
    await stage5WaitForEnqueued(tester, h, 1);
    final job = h.enqueued.single;
    expect(job.kind, 'archive.create');
    expect(job.input['inputs'], <String>[a, b]);
    expect(job.input['batchPerInput'], isTrue);
    await h.dispose(tester);
  });
}

Future<int> _totalBytes(List<String> paths) async {
  var total = 0;
  for (final path in paths) {
    total += await File(path).length();
  }
  return total;
}
