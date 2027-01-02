import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:path/path.dart' as p;

import 'convert_job_harness.dart';

Uint8List _zip(Map<String, List<int>> files) {
  final archive = Archive();
  for (final entry in files.entries) {
    archive.add(ArchiveFile.bytes(entry.key, entry.value));
  }
  return ZipEncoder().encodeBytes(archive);
}

Map<String, Uint8List> _unzip(File file) {
  final archive = ZipDecoder().decodeBytes(file.readAsBytesSync());
  return <String, Uint8List>{
    for (final entry in archive.files)
      if (entry.isFile) entry.name: entry.readBytes() ?? Uint8List(0),
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ConvertJobHarness h;

  setUp(() async {
    h = await ConvertJobHarness.create();
  });

  tearDown(() async {
    await h.dispose();
  });

  test('convert.zip: png/jpg → webp, txt пропущен, __MACOSX и скрытые игнорируются', () async {
    final zipFile = await h.writeFile(
      'bundle.zip',
      _zip(<String, List<int>>{
        'images/a.png': <int>[1, 2, 3],
        'images/b.jpg': <int>[4, 5, 6],
        'docs/note.txt': utf8.encode('заметка'),
        '__MACOSX/._a.png': <int>[9],
        '.hidden/secret.png': <int>[9],
        'folder/': <int>[],
      }),
    );
    final job = await h.runJob('convert.zip', <String, Object?>{
      'source': zipFile.path,
      'targetFormat': 'webp',
    });
    final output = jobOutputs(job).single;
    expect(p.basename(output), 'bundle_converted.zip');
    expect(p.dirname(output), p.dirname(zipFile.path));
    final entries = _unzip(File(output));
    expect(entries.keys.toSet(), <String>{'images/a.webp', 'images/b.webp'});
    expect(
      utf8.decode(entries['images/a.webp']!, allowMalformed: true),
      startsWith('convert:a.png'),
    );
    expect(
      utf8.decode(entries['images/b.webp']!, allowMalformed: true),
      startsWith('convert:b.jpg'),
    );
    final metrics = jobMetrics(job);
    expect(metrics['entries'], 3);
    expect(metrics['converted'], 2);
    expect(metrics['skipped'], 1);
    expect(metrics['failed'], 0);
    expect(metrics['target_format'], 'webp');
    expect(metrics['zip_bytes'], File(output).lengthSync());
    expect(metrics['skipped_files'], <String>['docs/note.txt']);
    expect(job.bytesIn, zipFile.lengthSync());
    expect(job.bytesOut, File(output).lengthSync());
    h.expectTempCleaned();
  });

  test(
    'convert.zip: вложенные пути, outputDir и уникализация совпадающих имён',
    () async {
      final outDir = Directory(p.join(h.sandbox.path, 'out'));
      await outDir.create(recursive: true);
      final zipFile = await h.writeFile(
        'data.zip',
        _zip(<String, List<int>>{
          'docs/report.json': utf8.encode('{"a":1}'),
          'docs/report.xml': utf8.encode('<root><b>2</b></root>'),
          'top.csv': utf8.encode('x,y\n1,2\n'),
        }),
      );
      final job = await h.runJob('convert.zip', <String, Object?>{
        'source': zipFile.path,
        'targetFormat': 'yaml',
        'outputDir': outDir.path,
      });
      final output = jobOutputs(job).single;
      expect(output, p.join(outDir.path, 'data_converted.zip'));
      final entries = _unzip(File(output));
      expect(entries.keys.toSet(), <String>{
        'docs/report.yaml',
        'docs/report_2.yaml',
        'top.yaml',
      });
      expect(utf8.decode(entries['docs/report.yaml']!), contains('a: 1'));
      expect(utf8.decode(entries['docs/report_2.yaml']!), contains('b:'));
      expect(utf8.decode(entries['top.yaml']!), isNotEmpty);
      final metrics = jobMetrics(job);
      expect(metrics['entries'], 3);
      expect(metrics['converted'], 3);
      expect(metrics['skipped'], 0);
      expect(metrics['failed'], 0);
      h.expectTempCleaned();
    },
  );

  test(
    'convert.zip: ошибка одного файла не валит задание (failed=1)',
    () async {
      // note.txt → md пойдёт через Pandoc (приоритет 20) и упадёт,
      // data.json → md остаётся за чистым Dart-конвертером разметки.
      h.pandoc.failWith = const EngineException('Сбой конвертера');
      final zipFile = await h.writeFile(
        'mixed.zip',
        _zip(<String, List<int>>{
          'data.json': utf8.encode('{"key":"value"}'),
          'note.txt': utf8.encode('привет'),
        }),
      );
      final job = await h.runJob('convert.zip', <String, Object?>{
        'source': zipFile.path,
        'targetFormat': 'md',
      });
      final output = jobOutputs(job).single;
      final entries = _unzip(File(output));
      expect(entries.keys.toSet(), <String>{'data.md'});
      expect(utf8.decode(entries['data.md']!), contains('value'));
      final metrics = jobMetrics(job);
      expect(metrics['entries'], 2);
      expect(metrics['converted'], 1);
      expect(metrics['failed'], 1);
      expect(metrics['skipped'], 0);
      final failed = metrics['failed_files'];
      expect(failed, isA<List<Object?>>());
      expect(
        (failed! as List<Object?>).single.toString(),
        contains('note.txt'),
      );
      h.expectTempCleaned();
    },
  );

  test(
    'convert.zip: повторный запуск не перезаписывает существующий архив',
    () async {
      final zipFile = await h.writeFile(
        'again.zip',
        _zip(<String, List<int>>{'a.json': utf8.encode('{"a":1}')}),
      );
      final first = await h.runJob('convert.zip', <String, Object?>{
        'source': zipFile.path,
        'targetFormat': 'yaml',
      });
      final second = await h.runJob('convert.zip', <String, Object?>{
        'source': zipFile.path,
        'targetFormat': 'yaml',
      });
      expect(p.basename(jobOutputs(first).single), 'again_converted.zip');
      expect(p.basename(jobOutputs(second).single), 'again_converted_2.zip');
      expect(File(jobOutputs(first).single).existsSync(), isTrue);
      expect(File(jobOutputs(second).single).existsSync(), isTrue);
      h.expectTempCleaned();
    },
  );

  test('convert.zip: битый архив → понятная ошибка, temp очищен', () async {
    final bad = await h.writeText('broken.zip', 'not a zip file');
    final job = await h.runJob('convert.zip', <String, Object?>{
      'source': bad.path,
      'targetFormat': 'yaml',
    }, expectDone: false);
    expect(job.status, JobStatus.failed);
    expect(job.error ?? '', contains('Не удалось прочитать ZIP-архив'));
    expect(
      File(p.join(h.inputDir.path, 'broken_converted.zip')).existsSync(),
      isFalse,
    );
    h.expectTempCleaned();
  });

  test('convert.zip: пустой архив → ошибка', () async {
    final emptyZip = await h.writeFile(
      'empty.zip',
      _zip(const <String, List<int>>{}),
    );
    final job = await h.runJob('convert.zip', <String, Object?>{
      'source': emptyZip.path,
      'targetFormat': 'yaml',
    }, expectDone: false);
    expect(job.status, JobStatus.failed);
    expect(job.error ?? '', contains('не содержит файлов'));
    h.expectTempCleaned();
  });

  test('convert.zip: нет ни одного конвертируемого файла → ошибка', () async {
    final zipFile = await h.writeFile(
      'onlytxt.zip',
      _zip(<String, List<int>>{
        'note.txt': utf8.encode('привет'),
        'readme.txt': utf8.encode('мир'),
      }),
    );
    final job = await h.runJob('convert.zip', <String, Object?>{
      'source': zipFile.path,
      'targetFormat': 'webp',
    }, expectDone: false);
    expect(job.status, JobStatus.failed);
    expect(job.error ?? '', contains('Не удалось конвертировать ни один файл'));
    expect(
      File(p.join(h.inputDir.path, 'onlytxt_converted.zip')).existsSync(),
      isFalse,
    );
    h.expectTempCleaned();
  });

  test('convert.zip: требуется ZIP-источник и targetFormat', () async {
    final source = await h.writeText('archive.tar', 'tar');
    final wrongExt = await h.runJob('convert.zip', <String, Object?>{
      'source': source.path,
      'targetFormat': 'yaml',
    }, expectDone: false);
    expect(wrongExt.status, JobStatus.failed);
    expect(wrongExt.error ?? '', contains('Ожидается ZIP-архив'));

    final zipFile = await h.writeFile(
      'x.zip',
      _zip(<String, List<int>>{'a.json': utf8.encode('{}')}),
    );
    final noTarget = await h.runJob('convert.zip', <String, Object?>{
      'source': zipFile.path,
    }, expectDone: false);
    expect(noTarget.status, JobStatus.failed);
    expect(noTarget.error ?? '', contains('targetFormat'));
    h.expectTempCleaned();
  });
}
