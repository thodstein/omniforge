import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/core/process/process_runner.dart';
import 'package:omniforge/engines/base_engine.dart';
import 'package:omniforge/engines/office/office_engine.dart';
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
    sandbox = await Directory.systemTemp.createTemp('omniforge_lo_test_');
    enginesDir = Directory(p.join(sandbox.path, 'engines'))
      ..createSync(recursive: true);
    modelsDir = Directory(p.join(sandbox.path, 'models'))
      ..createSync(recursive: true);
    paths = SidecarPaths(enginesDir: enginesDir, modelsDir: modelsDir);
  });

  tearDown(() async {
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  File writeFakeSoffice({String relative = ''}) {
    final path = relative.isEmpty
        ? p.join(
            enginesDir.path,
            'LibreOfficePortable',
            'program',
            'soffice.exe',
          )
        : p.join(enginesDir.path, relative);
    final file = File(path);
    file.parent.createSync(recursive: true);
    file.writeAsStringSync('fake-soffice');
    return file;
  }

  LibreOfficeEngine makeEngine({
    required ProcessRunner runner,
    bool? isWindows,
    Map<String, String>? environment,
    Duration timeout = const Duration(seconds: 45),
    Directory? tempRoot,
    bool searchPath = true,
  }) {
    return LibreOfficeEngine(
      paths: paths,
      runner: runner,
      defaultTimeout: timeout,
      environment: environment ?? const <String, String>{},
      isWindowsOverride: isWindows ?? true,
      tempRoot: tempRoot ?? Directory(p.join(sandbox.path, 'tmp')),
      searchPath: searchPath,
    );
  }

  _FakeRunner convertRunner({
    String producedName = '',
    String content = 'converted',
    int exitCode = 0,
    bool createFile = true,
    String stderr = '',
    List<bool>? outDirExisted,
  }) {
    return _FakeRunner((request) async {
      if (request.arguments.contains('--version')) {
        return _result(stdout: 'LibreOffice 24.8.4.2 420(Build:2)\n');
      }
      final args = request.arguments;
      final outIdx = args.indexOf('--outdir');
      if (outIdx >= 0 && outIdx + 1 < args.length) {
        final outDir = Directory(args[outIdx + 1]);
        outDirExisted?.add(outDir.existsSync());
        if (createFile && exitCode == 0) {
          final convertIdx = args.indexOf('--convert-to');
          final rawTarget = convertIdx >= 0 && convertIdx + 1 < args.length
              ? args[convertIdx + 1]
              : 'bin';
          final format = rawTarget.split(':').first;
          final source = args.last;
          final name = producedName.isNotEmpty
              ? producedName
              : '${p.basenameWithoutExtension(source)}.$format';
          final output = File(p.join(outDir.path, name));
          await output.parent.create(recursive: true);
          await output.writeAsString(content, flush: true);
        }
      }
      return _result(exitCode: exitCode, stderr: stderr);
    });
  }

  group('LibreOfficeEngine: форматы и фильтры', () {
    test('идентификатор, kind и списки форматов', () {
      final engine = makeEngine(runner: _FakeRunner((_) async => _result()));
      expect(engine.id, 'libreoffice');
      expect(engine.displayName, 'LibreOffice');
      expect(engine.kind, EngineKind.office);
      expect(engine.supportsTarget('docx'), isTrue);
      expect(engine.supportsTarget('.DOCX'), isTrue);
      expect(engine.supportsTarget('pdf'), isTrue);
      expect(engine.supportsTarget('xlsx'), isTrue);
      expect(engine.supportsTarget('pptx'), isTrue);
      expect(engine.supportsTarget('txt'), isTrue);
      expect(engine.supportsTarget('exe'), isFalse);
      expect(engine.supportsTarget(''), isFalse);
      for (final ext in <String>[
        'docx',
        'doc',
        'odt',
        'rtf',
        'dotx',
        'dot',
        'wps',
        'wpt',
        'xlsx',
        'xls',
        'ods',
        'csv',
        'tsv',
        'pptx',
        'ppt',
        'odp',
      ]) {
        expect(
          engine.supportedInputExtensions,
          contains(ext),
          reason: 'вход $ext',
        );
      }
      for (final ext in <String>[
        'pdf',
        'docx',
        'doc',
        'odt',
        'rtf',
        'txt',
        'html',
        'xlsx',
        'xls',
        'ods',
        'csv',
        'tsv',
        'pptx',
        'ppt',
        'odp',
      ]) {
        expect(
          engine.supportedTargetFormats,
          contains(ext),
          reason: 'цель $ext',
        );
      }
      expect(engine.supportedInputExtensions, isNot(contains('mp3')));
      expect(engine.supportedTargetFormats, isNot(contains('exe')));
    });

    test('resolveFilters: Writer/Calc/Impress и особые случаи', () {
      expect(
        LibreOfficeEngine.resolveFilters('docx', 'odt'),
        const OfficeFilterPair(input: 'MS Word 2007 XML', output: 'writer8'),
      );
      expect(
        LibreOfficeEngine.resolveFilters('xlsx', 'csv'),
        const OfficeFilterPair(
          input: 'Calc MS Excel 2007 XML',
          output: 'Text - txt - csv (StarCalc)',
        ),
      );
      expect(
        LibreOfficeEngine.resolveFilters('pptx', 'odp'),
        const OfficeFilterPair(
          input: 'Impress MS PowerPoint 2007 XML',
          output: 'impress8',
        ),
      );
      expect(
        LibreOfficeEngine.resolveFilters('docx', 'pdf'),
        const OfficeFilterPair(),
      );
      expect(
        LibreOfficeEngine.resolveFilters('pptx', 'pdf'),
        const OfficeFilterPair(),
      );
      expect(
        LibreOfficeEngine.resolveFilters('wps', 'docx'),
        const OfficeFilterPair(output: 'MS Word 2007 XML'),
      );
      expect(
        LibreOfficeEngine.resolveFilters('docx', 'wps'),
        const OfficeFilterPair(input: 'MS Word 2007 XML'),
      );
      expect(
        LibreOfficeEngine.resolveFilters(
          'pptx',
          'pdf',
          outputFilter: 'impress_pdf_Export',
        ),
        const OfficeFilterPair(output: 'impress_pdf_Export'),
      );
      expect(
        LibreOfficeEngine.resolveFilters('docx', 'xlsx'),
        const OfficeFilterPair(),
      );
    });
  });

  group('LibreOfficeEngine: аргументы', () {
    test('docx → odt: полный набор аргументов headless', () {
      final args = LibreOfficeEngine.buildArguments(
        sourcePath: '/tmp/doc.docx',
        targetFormat: 'odt',
        outDir: '/tmp/out',
        profileUri: 'file:///tmp/profile/',
      );
      expect(args, <String>[
        '--headless',
        '--norestore',
        '--nolockcheck',
        '--nodefault',
        '--nofirststartwizard',
        '-env:UserInstallation=file:///tmp/profile/',
        '--infilter=MS Word 2007 XML',
        '--convert-to',
        'odt:writer8',
        '--outdir',
        '/tmp/out',
        '/tmp/doc.docx',
      ]);
    });

    test('цель pdf: фильтры по умолчанию не передаются', () {
      final args = LibreOfficeEngine.buildArguments(
        sourcePath: '/tmp/doc.docx',
        targetFormat: 'pdf',
        outDir: '/tmp/out',
        profileUri: 'file:///tmp/profile/',
      );
      expect(args.where((arg) => arg.startsWith('--infilter=')), isEmpty);
      final convertIdx = args.indexOf('--convert-to');
      expect(args[convertIdx + 1], 'pdf');
      expect(args.last, '/tmp/doc.docx');
    });

    test('wps: автоопределение (null) без фильтра', () {
      final fromWps = LibreOfficeEngine.buildArguments(
        sourcePath: '/tmp/file.wps',
        targetFormat: 'docx',
        outDir: '/tmp/out',
        profileUri: 'file:///tmp/profile/',
      );
      expect(fromWps.where((arg) => arg.startsWith('--infilter=')), isEmpty);
      final convertIdx = fromWps.indexOf('--convert-to');
      expect(fromWps[convertIdx + 1], 'docx:MS Word 2007 XML');

      final toWps = LibreOfficeEngine.buildArguments(
        sourcePath: '/tmp/file.docx',
        targetFormat: 'wps',
        outDir: '/tmp/out',
        profileUri: 'file:///tmp/profile/',
      );
      final toIdx = toWps.indexOf('--convert-to');
      expect(toWps[toIdx + 1], 'wps');
      expect(toWps, contains('--infilter=MS Word 2007 XML'));
    });

    test('явные inputFilter/outputFilter перекрывают таблицу', () {
      final args = LibreOfficeEngine.buildArguments(
        sourcePath: '/tmp/slides.pptx',
        targetFormat: 'pdf',
        outDir: '/tmp/out',
        profileUri: 'file:///tmp/profile/',
        inputFilter: 'Impress MS PowerPoint 2007 XML',
        outputFilter: 'impress_pdf_Export',
      );
      expect(args, contains('--infilter=Impress MS PowerPoint 2007 XML'));
      final convertIdx = args.indexOf('--convert-to');
      expect(args[convertIdx + 1], 'pdf:impress_pdf_Export');
    });
  });

  group('LibreOfficeEngine: probe и поиск бинарника', () {
    test('приоритет: LibreOfficePortable/program/soffice.exe', () async {
      final portable = writeFakeSoffice();
      writeFakeSoffice(relative: 'soffice.exe');
      final runner = _FakeRunner(
        (_) async => _result(stdout: 'LibreOffice 24.8.4.2 420(Build:2)\n'),
      );
      final engine = makeEngine(runner: runner);
      expect(engine.isInstalled, isTrue);
      final health = await engine.probe();
      expect(health.available, isTrue);
      expect(health.version, '24.8.4.2');
      expect(health.path, portable.path);
      expect(
        runner.lastRequest!.arguments,
        containsAll(<String>[
          '--headless',
          '--norestore',
          '--nolockcheck',
          '--nofirststartwizard',
          '--version',
        ]),
      );
      expect(
        runner.lastRequest!.arguments.any(
          (argument) => argument.startsWith('-env:UserInstallation=file:///'),
        ),
        isTrue,
      );
      expect(runner.lastRequest!.arguments.last, '--version');
      expect(runner.lastRequest!.executable, portable.path);
    });

    test(
      'probe предпочитает консольный soffice.com рядом с soffice.exe',
      () async {
        final portable = writeFakeSoffice();
        final console = File(p.setExtension(portable.path, '.com'))
          ..writeAsStringSync('fake-console');
        final runner = _FakeRunner(
          (_) async => _result(stdout: 'LibreOffice 26.8.4.1\n'),
        );
        final engine = makeEngine(runner: runner);
        final health = await engine.probe();
        expect(health.available, isTrue);
        expect(health.version, '26.8.4.1');
        expect(health.path, portable.path);
        expect(runner.lastRequest!.executable, console.path);
        expect(runner.lastRequest!.arguments, contains('--headless'));
      },
    );

    test('fallback: engines/soffice.exe, OMNIFORGE_SOFFICE и PATH', () async {
      final enginesRoot = writeFakeSoffice(relative: 'soffice.exe');
      final runner = _FakeRunner(
        (_) async => _result(stdout: 'LibreOffice 7.6.7.2\n'),
      );
      final first = makeEngine(runner: runner);
      expect((await first.probe()).path, enginesRoot.path);

      File(enginesRoot.path).deleteSync();
      final envExe = File(p.join(sandbox.path, 'custom', 'soffice.exe'))
        ..createSync(recursive: true)
        ..writeAsStringSync('env');
      final second = makeEngine(
        runner: runner,
        environment: <String, String>{'OMNIFORGE_SOFFICE': envExe.path},
      );
      expect((await second.probe()).path, envExe.path);

      final pathDir = Directory(p.join(sandbox.path, 'path_dir'))
        ..createSync(recursive: true);
      final pathExe = File(p.join(pathDir.path, 'soffice.exe'))
        ..writeAsStringSync('path');
      final third = makeEngine(
        runner: runner,
        environment: <String, String>{'PATH': pathDir.path},
      );
      expect((await third.probe()).path, pathExe.path);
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

    test('не-Windows → unavailable и isInstalled false', () async {
      writeFakeSoffice();
      final runner = _FakeRunner((_) async => _result());
      final engine = makeEngine(runner: runner, isWindows: false);
      expect(engine.isInstalled, isFalse);
      final health = await engine.probe();
      expect(health.available, isFalse);
      expect(health.message, contains('Windows'));
    });

    test('--version без версии → unavailable', () async {
      writeFakeSoffice();
      final runner = _FakeRunner((_) async => _result(stdout: 'unknown'));
      final engine = makeEngine(runner: runner);
      final health = await engine.probe();
      expect(health.available, isFalse);
      expect(health.message, contains('версию'));
    });
  });

  group('LibreOfficeEngine: конвертация', () {
    test('успешная конвертация, исходник не изменяется, temp очищен', () async {
      final exe = writeFakeSoffice();
      final source = File(p.join(sandbox.path, 'doc.docx'))
        ..writeAsBytesSync(<int>[1, 2, 3, 4, 5]);
      final original = source.readAsBytesSync();
      final target = File(p.join(sandbox.path, 'out', 'result.odt'));
      final tempRoot = Directory(p.join(sandbox.path, 'tmp_work'));
      final outDirExisted = <bool>[];
      final runner = convertRunner(outDirExisted: outDirExisted);
      final engine = makeEngine(runner: runner, tempRoot: tempRoot);
      final progress = <double>[];
      final stages = <String?>[];

      final result = await engine.convert(
        source,
        target,
        targetFormat: 'odt',
        onProgress: (fraction, stage) {
          progress.add(fraction);
          stages.add(stage);
        },
      );

      expect(result.path, target.path);
      expect(target.existsSync(), isTrue);
      expect(await target.readAsString(), 'converted');
      expect(source.readAsBytesSync(), original);
      expect(progress, isNotEmpty);
      expect(progress.last, 1.0);
      for (var i = 1; i < progress.length; i++) {
        expect(progress[i], greaterThanOrEqualTo(progress[i - 1]));
      }
      expect(stages.last, 'Готово');

      final request = runner.lastRequest!;
      expect(request.executable, exe.path);
      expect(request.timeout, const Duration(seconds: 45));
      expect(request.workingDirectory, isNotNull);
      expect(request.arguments, contains('--infilter=MS Word 2007 XML'));
      expect(request.arguments, contains('--convert-to'));
      expect(
        request.arguments[request.arguments.indexOf('--convert-to') + 1],
        'odt:writer8',
      );
      final profileArg = request.arguments.firstWhere(
        (arg) => arg.startsWith('-env:UserInstallation='),
      );
      expect(profileArg, startsWith('-env:UserInstallation=file:///'));
      expect(outDirExisted, <bool>[true]);

      final leftovers = tempRoot.existsSync()
          ? tempRoot.listSync()
          : const <FileSystemEntity>[];
      expect(leftovers, isEmpty);
    });

    test(
      'результат с другим именем/расширением находится и переносится',
      () async {
        writeFakeSoffice();
        final source = File(p.join(sandbox.path, 'doc.docx'))
          ..writeAsStringSync('source');
        final target = File(p.join(sandbox.path, 'result.odt'));
        final runner = convertRunner(
          producedName: 'unexpected.bin',
          content: 'alt',
        );
        final engine = makeEngine(runner: runner);
        await engine.convert(source, target, targetFormat: 'odt');
        expect(await target.readAsString(), 'alt');
      },
    );

    test('код 0 без файла результата → EngineException', () async {
      writeFakeSoffice();
      final source = File(p.join(sandbox.path, 'doc.docx'))
        ..writeAsStringSync('source');
      final target = File(p.join(sandbox.path, 'result.odt'));
      final tempRoot = Directory(p.join(sandbox.path, 'tmp_work'));
      final engine = makeEngine(
        runner: convertRunner(createFile: false),
        tempRoot: tempRoot,
      );
      await expectLater(
        engine.convert(source, target, targetFormat: 'odt'),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('не создан'),
          ),
        ),
      );
      expect(target.existsSync(), isFalse);
      expect(tempRoot.listSync(), isEmpty);
    });

    test('пустой файл результата → EngineException', () async {
      writeFakeSoffice();
      final source = File(p.join(sandbox.path, 'doc.docx'))
        ..writeAsStringSync('source');
      final target = File(p.join(sandbox.path, 'result.odt'));
      final engine = makeEngine(runner: convertRunner(content: ''));
      await expectLater(
        engine.convert(source, target, targetFormat: 'odt'),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('пустой'),
          ),
        ),
      );
      expect(target.existsSync(), isFalse);
    });

    test('ненулевой код выхода → EngineException с кодом', () async {
      writeFakeSoffice();
      final source = File(p.join(sandbox.path, 'doc.docx'))
        ..writeAsStringSync('source');
      final target = File(p.join(sandbox.path, 'result.odt'));
      final engine = makeEngine(
        runner: convertRunner(exitCode: 7, stderr: 'boom'),
      );
      await expectLater(
        engine.convert(source, target, targetFormat: 'odt'),
        throwsA(
          isA<EngineException>()
              .having((error) => error.exitCode, 'exitCode', 7)
              .having((error) => error.message, 'message', contains('boom')),
        ),
      );
      expect(target.existsSync(), isFalse);
    });

    test('валидация форматов/исходника идёт до проверки платформы', () async {
      final source = File(p.join(sandbox.path, 'doc.docx'))
        ..writeAsStringSync('source');
      final runner = _FakeRunner((_) async => _result());

      final nonWindows = makeEngine(runner: runner, isWindows: false);

      await expectLater(
        nonWindows.convert(
          source,
          File(p.join(sandbox.path, 'out.exe')),
          targetFormat: 'exe',
        ),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('формат'),
          ),
        ),
      );
      await expectLater(
        nonWindows.convert(
          source,
          File(p.join(sandbox.path, 'out.xlsx')),
          targetFormat: 'xlsx',
        ),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('категории'),
          ),
        ),
      );
      await expectLater(
        nonWindows.convert(
          File(p.join(sandbox.path, 'missing.docx')),
          File(p.join(sandbox.path, 'out.odt')),
          targetFormat: 'odt',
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
        nonWindows.convert(
          source,
          File(p.join(sandbox.path, 'out.odt')),
          targetFormat: 'odt',
        ),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('Windows'),
          ),
        ),
      );
      expect(runner.requests, isEmpty);
    });

    test('совпадение target и source запрещено', () async {
      writeFakeSoffice();
      final source = File(p.join(sandbox.path, 'doc.docx'))
        ..writeAsStringSync('keep');
      final runner = _FakeRunner((_) async => _result());
      final engine = makeEngine(runner: runner);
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
      expect(source.readAsStringSync(), 'keep');
      expect(runner.requests, isEmpty);
    });

    test('предварительно отменённый токен → CancelledException', () async {
      writeFakeSoffice();
      final source = File(p.join(sandbox.path, 'doc.docx'))
        ..writeAsStringSync('source');
      final runner = _FakeRunner((_) async => _result());
      final engine = makeEngine(runner: runner);
      final cancel = CancellationToken()..cancel('тест');
      await expectLater(
        engine.convert(
          source,
          File(p.join(sandbox.path, 'out.odt')),
          targetFormat: 'odt',
          cancel: cancel,
        ),
        throwsA(isA<CancelledException>()),
      );
      expect(runner.requests, isEmpty);
    });

    test('отсутствующий бинарник → EngineNotFoundException', () async {
      final source = File(p.join(sandbox.path, 'doc.docx'))
        ..writeAsStringSync('source');
      final runner = _FakeRunner((_) async => _result());
      final engine = makeEngine(runner: runner);
      await expectLater(
        engine.convert(
          source,
          File(p.join(sandbox.path, 'out.odt')),
          targetFormat: 'odt',
        ),
        throwsA(isA<EngineNotFoundException>()),
      );
      expect(runner.requests, isEmpty);
    });
  });

  group('LibreOfficeEngine: execute', () {
    test('операция convert через EngineRequest', () async {
      writeFakeSoffice();
      final source = File(p.join(sandbox.path, 'doc.docx'))
        ..writeAsStringSync('source');
      final outDir = Directory(p.join(sandbox.path, 'outputs'));
      final engine = makeEngine(runner: convertRunner());
      final progress = <EngineProgress>[];
      final result = await engine.execute(
        EngineRequest(
          operation: 'convert',
          inputs: <String>[source.path],
          outputDir: outDir.path,
          options: const <String, Object?>{'targetFormat': 'odt'},
        ),
        cancel: CancellationToken(),
        onProgress: progress.add,
      );
      final expected = p.join(outDir.path, 'doc.odt');
      expect(result.exitCode, 0);
      expect(result.outputs, <String>[expected]);
      expect(File(expected).existsSync(), isTrue);
      expect(result.metrics['bytes'], isA<int>());
      expect(progress, isNotEmpty);
      expect(progress.last.percent, 100);
    });

    test(
      'неизвестная операция и отсутствие inputs → EngineException',
      () async {
        final engine = makeEngine(runner: _FakeRunner((_) async => _result()));
        await expectLater(
          engine.execute(
            const EngineRequest(operation: 'merge', inputs: <String>['a.docx']),
            cancel: CancellationToken(),
          ),
          throwsA(isA<EngineException>()),
        );
        await expectLater(
          engine.execute(
            const EngineRequest(operation: 'convert', inputs: <String>[]),
            cancel: CancellationToken(),
          ),
          throwsA(isA<EngineException>()),
        );
      },
    );
  });

  test('dispose завершается', () async {
    final engine = makeEngine(runner: _FakeRunner((_) async => _result()));
    await expectLater(engine.dispose(), completes);
  });
}
