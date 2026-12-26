import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/core/process/process_runner.dart';
import 'package:omniforge/engines/base_engine.dart';
import 'package:omniforge/engines/office/djvu_engine.dart';
import 'package:omniforge/engines/sidecar/sidecar_paths.dart';
import 'package:path/path.dart' as p;

class _FakeRunner extends ProcessRunner {
  _FakeRunner(this.handler);

  final Future<ProcessResult> Function(ProcessRequest request) handler;
  final List<ProcessRequest> requests = <ProcessRequest>[];

  ProcessRequest? get lastRequest => requests.isEmpty ? null : requests.last;

  @override
  Future<ProcessResult> run(
    ProcessRequest request, {
    CancellationToken? cancel,
  }) async {
    requests.add(request);
    return handler(request);
  }
}

ProcessResult _result({
  int exitCode = 0,
  String stdout = '',
  String stderr = '',
}) {
  return ProcessResult(
    exitCode: exitCode,
    stdout: stdout,
    stderr: stderr,
    duration: const Duration(milliseconds: 5),
  );
}

void main() {
  late Directory sandbox;
  late Directory enginesDir;
  late Directory modelsDir;
  late SidecarPaths paths;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('omniforge_djvu_test_');
    enginesDir = Directory(p.join(sandbox.path, 'engines'))
      ..createSync(recursive: true);
    modelsDir = Directory(p.join(sandbox.path, 'models'))
      ..createSync(recursive: true);
    paths = SidecarPaths(enginesDir: enginesDir, modelsDir: modelsDir);
  });

  tearDown(() async {
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  File writeFakeDdjvu({String name = 'ddjvu.exe'}) {
    final file = File(p.join(enginesDir.path, name));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync('fake-ddjvu');
    return file;
  }

  DjvuEngine makeEngine({
    required ProcessRunner runner,
    bool? isAndroid,
    bool? isWindows,
    Map<String, String>? environment,
    Directory? tempRoot,
    Duration timeout = const Duration(seconds: 45),
  }) {
    return DjvuEngine(
      paths: paths,
      runner: runner,
      defaultTimeout: timeout,
      environment: environment ?? const <String, String>{},
      isAndroidOverride: isAndroid ?? false,
      isWindowsOverride: isWindows ?? true,
      tempRoot: tempRoot ?? Directory(p.join(sandbox.path, 'tmp')),
    );
  }

  _FakeRunner convertRunner({
    List<int> content = const <int>[0x25, 0x50, 0x44, 0x46],
    int exitCode = 0,
    bool createFile = true,
    String stderr = '',
  }) {
    return _FakeRunner((request) async {
      if (exitCode == 0 && createFile) {
        final outputPath = request.arguments.last;
        final output = File(outputPath);
        await output.parent.create(recursive: true);
        await output.writeAsBytes(content, flush: true);
      }
      return _result(exitCode: exitCode, stderr: stderr);
    });
  }

  group('DjvuEngine: форматы и аргументы', () {
    test('идентификатор, kind и поддерживаемые форматы', () {
      final engine = makeEngine(runner: _FakeRunner((_) async => _result()));
      expect(engine.id, 'djvulibre');
      expect(engine.displayName, contains('DjVu'));
      expect(engine.kind, EngineKind.office);
      expect(
        engine.supportedInputExtensions,
        containsAll(<String>['djvu', 'djv']),
      );
      expect(
        engine.supportedTargetFormats,
        containsAll(<String>['pdf', 'tiff']),
      );
      expect(engine.supportsTarget('pdf'), isTrue);
      expect(engine.supportsTarget('tiff'), isTrue);
      expect(engine.supportsTarget('tif'), isTrue);
      expect(engine.supportsTarget('TIF'), isTrue);
      expect(engine.supportsTarget('png'), isFalse);
      expect(engine.supportsTarget('jpg'), isFalse);
      expect(engine.supportsTarget(''), isFalse);
      expect(DjvuEngine.resolveTargetFormat('tif'), 'tiff');
      expect(DjvuEngine.resolveTargetFormat('pdf'), 'pdf');
      expect(DjvuEngine.resolveTargetFormat('png'), isNull);
    });

    test('buildArguments: -format=pdf|tiff, вход, выход', () {
      expect(
        DjvuEngine.buildArguments(
          sourcePath: 'in.djvu',
          targetPath: 'out.pdf',
          targetFormat: 'pdf',
        ),
        <String>['-format=pdf', 'in.djvu', 'out.pdf'],
      );
      expect(
        DjvuEngine.buildArguments(
          sourcePath: 'in.djv',
          targetPath: 'out.tiff',
          targetFormat: 'tif',
        ),
        <String>['-format=tiff', 'in.djv', 'out.tiff'],
      );
      expect(
        () => DjvuEngine.buildArguments(
          sourcePath: 'in.djvu',
          targetPath: 'out.png',
          targetFormat: 'png',
        ),
        throwsA(isA<EngineException>()),
      );
    });
  });

  group('DjvuEngine: валидация до платформы/бинарника', () {
    test(
      'неподдерживаемая цель/вход, фильтры, отсутствующий файл, совпадение',
      () async {
        final source = File(p.join(sandbox.path, 'scan.djvu'))
          ..writeAsBytesSync(<int>[1, 2, 3]);
        final txtSource = File(p.join(sandbox.path, 'scan.txt'))
          ..writeAsStringSync('text');
        final runner = _FakeRunner((_) async => _result());
        final engine = makeEngine(runner: runner, isAndroid: true);

        await expectLater(
          engine.convert(
            source,
            File(p.join(sandbox.path, 'out.png')),
            targetFormat: 'png',
          ),
          throwsA(
            isA<EngineException>().having(
              (error) => error.message,
              'message',
              contains('pdf и tiff'),
            ),
          ),
        );
        await expectLater(
          engine.convert(
            txtSource,
            File(p.join(sandbox.path, 'out.pdf')),
            targetFormat: 'pdf',
          ),
          throwsA(
            isA<EngineException>().having(
              (error) => error.message,
              'message',
              contains('DjVu'),
            ),
          ),
        );
        await expectLater(
          engine.convert(
            source,
            File(p.join(sandbox.path, 'out.pdf')),
            targetFormat: 'pdf',
            outputFilter: 'x',
          ),
          throwsA(
            isA<EngineException>().having(
              (error) => error.message,
              'message',
              contains('outputFilter'),
            ),
          ),
        );
        await expectLater(
          engine.convert(
            File(p.join(sandbox.path, 'missing.djvu')),
            File(p.join(sandbox.path, 'out.pdf')),
            targetFormat: 'pdf',
          ),
          throwsA(
            isA<EngineException>().having(
              (error) => error.message,
              'message',
              contains('не найден'),
            ),
          ),
        );
        await expectLater(
          engine.convert(source, source, targetFormat: 'pdf'),
          throwsA(
            isA<EngineException>().having(
              (error) => error.message,
              'message',
              contains('совпадает'),
            ),
          ),
        );
        expect(runner.requests, isEmpty);
      },
    );
  });

  group('DjvuEngine: probe', () {
    test('баннер и код 1 при --help — штатное поведение', () async {
      final fake = writeFakeDdjvu();
      final runner = _FakeRunner(
        (_) async => _result(
          exitCode: 1,
          stderr: 'DjVu decompression utility\nUsage: ddjvu [options] [<djvufile> [<outputfile>]]\n',
        ),
      );
      final engine = makeEngine(runner: runner);
      expect(engine.isInstalled, isTrue);
      final health = await engine.probe();
      expect(health.available, isTrue);
      expect(health.version, '3.5.29');
      expect(health.path, fake.path);
      expect(runner.lastRequest!.arguments, <String>['--help']);
      expect(runner.lastRequest!.executable, fake.path);
      expect(health.details['help_exit_code'], 1);
    });

    test('версия из вывода DjVuLibre, если присутствует', () async {
      writeFakeDdjvu();
      final runner = _FakeRunner(
        (_) async => _result(
          stdout:
              'DjVu decompression utility\nDjVuLibre 3.6.0\nUsage: ddjvu ...',
        ),
      );
      final engine = makeEngine(runner: runner);
      final health = await engine.probe();
      expect(health.available, isTrue);
      expect(health.version, '3.6.0');
    });

    test('отсутствует баннер → unavailable', () async {
      writeFakeDdjvu();
      final runner = _FakeRunner(
        (_) async => _result(exitCode: 1, stderr: 'unknown error'),
      );
      final engine = makeEngine(runner: runner);
      final health = await engine.probe();
      expect(health.available, isFalse);
      expect(health.message, contains('баннер'));
    });

    test('отсутствует бинарник → unavailable, isInstalled false', () async {
      final runner = _FakeRunner((_) async => _result());
      final engine = makeEngine(runner: runner);
      expect(engine.isInstalled, isFalse);
      final health = await engine.probe();
      expect(health.available, isFalse);
      expect(health.message, contains('не найден'));
      expect(runner.requests, isEmpty);
    });

    test('Android: недоступен даже при наличии файла', () async {
      writeFakeDdjvu();
      final runner = _FakeRunner((_) async => _result());
      final engine = makeEngine(runner: runner, isAndroid: true);
      expect(engine.isInstalled, isFalse);
      final health = await engine.probe();
      expect(health.available, isFalse);
      expect(health.message, contains('Android'));
      expect(runner.requests, isEmpty);
    });

    test('PATH fallback', () async {
      final pathDir = Directory(p.join(sandbox.path, 'path_dir'))
        ..createSync(recursive: true);
      final exe = File(p.join(pathDir.path, 'ddjvu.exe'))
        ..writeAsStringSync('fake');
      final runner = _FakeRunner(
        (_) async =>
            _result(exitCode: 1, stderr: 'DjVu decompression utility\n'),
      );
      final engine = makeEngine(
        runner: runner,
        environment: <String, String>{'PATH': pathDir.path},
      );
      final health = await engine.probe();
      expect(health.available, isTrue);
      expect(health.path, exe.path);
    });
  });

  group('DjvuEngine: конвертация', () {
    test('djvu → pdf: аргументы, temp очищен, исходник не изменён', () async {
      final fake = writeFakeDdjvu();
      final source = File(p.join(sandbox.path, 'scan.djvu'))
        ..writeAsBytesSync(<int>[9, 8, 7, 6]);
      final original = source.readAsBytesSync();
      final target = File(p.join(sandbox.path, 'out', 'scan.pdf'));
      final tempRoot = Directory(p.join(sandbox.path, 'tmp_work'));
      final runner = convertRunner(
        content: const <int>[0x25, 0x50, 0x44, 0x46, 0x2D, 0x31, 0x2E, 0x34],
      );
      final engine = makeEngine(
        runner: runner,
        tempRoot: tempRoot,
        timeout: const Duration(seconds: 21),
      );
      final progress = <double>[];

      final result = await engine.convert(
        source,
        target,
        targetFormat: 'pdf',
        onProgress: (fraction, stage) => progress.add(fraction),
      );

      expect(result.path, target.path);
      expect(await target.readAsBytes(), <int>[
        0x25,
        0x50,
        0x44,
        0x46,
        0x2D,
        0x31,
        0x2E,
        0x34,
      ]);
      expect(source.readAsBytesSync(), original);
      expect(progress, isNotEmpty);
      expect(progress.last, 1.0);
      final request = runner.lastRequest!;
      expect(request.executable, fake.path);
      expect(request.timeout, const Duration(seconds: 21));
      expect(request.workingDirectory, isNotNull);
      expect(request.arguments, hasLength(3));
      expect(request.arguments[0], '-format=pdf');
      expect(request.arguments[1], source.path);
      expect(request.arguments[2], endsWith('output.pdf'));
      expect(request.arguments[2], isNot(target.path));
      expect(tempRoot.listSync(), isEmpty);
    });

    test('алиас цели tif → -format=tiff', () async {
      writeFakeDdjvu();
      final source = File(p.join(sandbox.path, 'scan.djvu'))
        ..writeAsBytesSync(<int>[1]);
      final target = File(p.join(sandbox.path, 'scan.tiff'));
      final runner = convertRunner(content: const <int>[0x49, 0x49, 0x2A, 0]);
      final engine = makeEngine(runner: runner);
      await engine.convert(source, target, targetFormat: 'tif');
      expect(runner.lastRequest!.arguments[0], '-format=tiff');
      expect(runner.lastRequest!.arguments.last, endsWith('output.tiff'));
      expect(await target.length(), 4);
    });

    test('ошибки процесса и пустого/отсутствующего результата', () async {
      writeFakeDdjvu();
      final source = File(p.join(sandbox.path, 'scan.djvu'))
        ..writeAsBytesSync(<int>[1]);
      final target = File(p.join(sandbox.path, 'scan.pdf'));

      final failed = makeEngine(
        runner: convertRunner(exitCode: 4, stderr: 'ddjvu failed'),
      );
      await expectLater(
        failed.convert(source, target, targetFormat: 'pdf'),
        throwsA(
          isA<EngineException>()
              .having((error) => error.exitCode, 'exitCode', 4)
              .having(
                (error) => error.message,
                'message',
                contains('ddjvu failed'),
              ),
        ),
      );
      expect(target.existsSync(), isFalse);

      final empty = makeEngine(runner: convertRunner(content: const <int>[]));
      await expectLater(
        empty.convert(source, target, targetFormat: 'pdf'),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('не создан или пуст'),
          ),
        ),
      );

      final none = makeEngine(runner: convertRunner(createFile: false));
      await expectLater(
        none.convert(source, target, targetFormat: 'pdf'),
        throwsA(isA<EngineException>()),
      );
      expect(target.existsSync(), isFalse);
    });

    test('Android и отмена', () async {
      writeFakeDdjvu();
      final source = File(p.join(sandbox.path, 'scan.djvu'))
        ..writeAsBytesSync(<int>[1]);
      final runner = _FakeRunner((_) async => _result());

      final android = makeEngine(runner: runner, isAndroid: true);
      await expectLater(
        android.convert(
          source,
          File(p.join(sandbox.path, 'out.pdf')),
          targetFormat: 'pdf',
        ),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('Android'),
          ),
        ),
      );

      final engine = makeEngine(runner: runner);
      final cancel = CancellationToken()..cancel('стоп');
      await expectLater(
        engine.convert(
          source,
          File(p.join(sandbox.path, 'out.pdf')),
          targetFormat: 'pdf',
          cancel: cancel,
        ),
        throwsA(isA<CancelledException>()),
      );
      expect(runner.requests, isEmpty);
    });

    test('execute convert и неизвестная операция', () async {
      writeFakeDdjvu();
      final source = File(p.join(sandbox.path, 'scan.djvu'))
        ..writeAsBytesSync(<int>[1]);
      final outDir = Directory(p.join(sandbox.path, 'out'));
      final engine = makeEngine(runner: convertRunner());
      final progress = <EngineProgress>[];
      final result = await engine.execute(
        EngineRequest(
          operation: 'convert',
          inputs: <String>[source.path],
          outputDir: outDir.path,
          options: const <String, Object?>{'targetFormat': 'tiff'},
        ),
        cancel: CancellationToken(),
        onProgress: progress.add,
      );
      final expected = p.join(outDir.path, 'scan.tiff');
      expect(result.outputs, <String>[expected]);
      expect(File(expected).existsSync(), isTrue);
      expect(progress.last.percent, 100);

      await expectLater(
        engine.execute(
          const EngineRequest(operation: 'merge', inputs: <String>['a.djvu']),
          cancel: CancellationToken(),
        ),
        throwsA(isA<EngineException>()),
      );
    });
  });

  test('dispose завершается', () async {
    final engine = makeEngine(runner: _FakeRunner((_) async => _result()));
    await expectLater(engine.dispose(), completes);
  });

  group('DjvuEngine: реальный ddjvu (если установлен)', () {
    final realEngine = DjvuEngine(paths: SidecarPaths.locate());
    final available = !Platform.isAndroid && realEngine.isInstalled;

    test('probe реального ddjvu: баннер и версия', () async {
      final health = await realEngine.probe();
      expect(health.available, isTrue, reason: health.message);
      expect(health.version, isNotEmpty);
      expect(health.path, endsWith('ddjvu.exe'));
      expect(health.details['help_exit_code'], 1);
    }, skip: available ? false : 'ddjvu.exe не найден (Linux CI)');
  });
}
