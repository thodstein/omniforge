import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/core/process/process_runner.dart';
import 'package:omniforge/engines/base_engine.dart';
import 'package:omniforge/engines/office/pandoc_engine.dart';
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
    sandbox = await Directory.systemTemp.createTemp('omniforge_pandoc_test_');
    enginesDir = Directory(p.join(sandbox.path, 'engines'))
      ..createSync(recursive: true);
    modelsDir = Directory(p.join(sandbox.path, 'models'))
      ..createSync(recursive: true);
    paths = SidecarPaths(enginesDir: enginesDir, modelsDir: modelsDir);
  });

  tearDown(() async {
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  File writeFakePandoc({String name = 'pandoc.exe'}) {
    final file = File(p.join(enginesDir.path, name));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync('fake-pandoc');
    return file;
  }

  PandocEngine makeEngine({
    required ProcessRunner runner,
    bool? isAndroid,
    bool? isWindows,
    Map<String, String>? environment,
    Directory? tempRoot,
    Duration timeout = const Duration(seconds: 45),
  }) {
    return PandocEngine(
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
    String content = '<h1>ok</h1>',
    int exitCode = 0,
    bool createFile = true,
    String stderr = '',
  }) {
    return _FakeRunner((request) async {
      if (request.arguments.contains('--version')) {
        return _result(stdout: 'pandoc 3.15\n');
      }
      if (createFile && exitCode == 0) {
        final outIdx = request.arguments.indexOf('-o');
        if (outIdx >= 0 && outIdx + 1 < request.arguments.length) {
          final staged = File(request.arguments[outIdx + 1]);
          await staged.parent.create(recursive: true);
          await staged.writeAsString(content, flush: true);
        }
      }
      return _result(exitCode: exitCode, stderr: stderr);
    });
  }

  group('PandocEngine: форматы и алиасы', () {
    test('идентификатор, kind, списки форматов', () {
      final engine = makeEngine(runner: _FakeRunner((_) async => _result()));
      expect(engine.id, 'pandoc');
      expect(engine.displayName, 'Pandoc');
      expect(engine.kind, EngineKind.office);
      expect(PandocEngine.resolveReader('md'), 'markdown');
      expect(PandocEngine.resolveReader('.MD'), 'markdown');
      expect(PandocEngine.resolveReader('htm'), 'html');
      expect(PandocEngine.resolveReader('html'), 'html');
      expect(PandocEngine.resolveReader('docx'), 'docx');
      expect(PandocEngine.resolveReader('odt'), 'odt');
      expect(PandocEngine.resolveReader('epub'), 'epub');
      expect(PandocEngine.resolveReader('fb2'), 'fb2');
      expect(PandocEngine.resolveReader('rtf'), 'rtf');
      expect(PandocEngine.resolveReader('tex'), 'latex');
      expect(PandocEngine.resolveReader('rst'), 'rst');
      expect(PandocEngine.resolveReader('org'), 'org');
      expect(PandocEngine.resolveReader('mediawiki'), 'mediawiki');
      expect(PandocEngine.resolveReader('json'), 'json');
      expect(PandocEngine.resolveReader('txt'), 'markdown');
      expect(PandocEngine.resolveReader('unknown'), isNull);

      expect(PandocEngine.resolveWriter('md'), 'markdown');
      expect(PandocEngine.resolveWriter('htm'), 'html');
      expect(PandocEngine.resolveWriter('txt'), 'plain');
      expect(PandocEngine.resolveWriter('plain'), 'plain');
      expect(PandocEngine.resolveWriter('latex'), 'latex');
      expect(PandocEngine.resolveWriter('pdf'), isNull);

      expect(engine.supportsTarget('html'), isTrue);
      expect(engine.supportsTarget('docx'), isTrue);
      expect(engine.supportsTarget('epub'), isTrue);
      expect(engine.supportsTarget('latex'), isTrue);
      expect(engine.supportsTarget('md'), isTrue);
      expect(engine.supportsTarget('txt'), isTrue);
      expect(engine.supportsTarget('pdf'), isFalse);
      expect(engine.supportsTarget('unknown'), isFalse);
      expect(engine.supportedTargetFormats, isNot(contains('pdf')));
      expect(
        engine.supportedInputExtensions,
        containsAll(<String>[
          'md',
          'html',
          'docx',
          'odt',
          'epub',
          'fb2',
          'rtf',
          'latex',
          'rst',
          'org',
          'mediawiki',
          'json',
          'txt',
        ]),
      );
    });

    test('аргументы pandoc: порядок и --standalone', () {
      expect(
        PandocEngine.buildArguments(
          sourcePath: 'in.md',
          targetPath: 'out.html',
          readerFormat: 'markdown',
          writerFormat: 'html',
          standalone: true,
        ),
        <String>[
          'in.md',
          '-f',
          'markdown',
          '-t',
          'html',
          '--standalone',
          '-o',
          'out.html',
        ],
      );
      expect(
        PandocEngine.buildArguments(
          sourcePath: 'in.md',
          targetPath: 'out.docx',
          readerFormat: 'markdown',
          writerFormat: 'docx',
        ),
        <String>['in.md', '-f', 'markdown', '-t', 'docx', '-o', 'out.docx'],
      );
      expect(PandocEngine.isStandaloneWriter('html'), isTrue);
      expect(PandocEngine.isStandaloneWriter('docx'), isTrue);
      expect(PandocEngine.isStandaloneWriter('plain'), isFalse);
    });
  });

  group('PandocEngine: валидация до платформы/бинарника', () {
    test('цель pdf запрещена с понятным сообщением', () async {
      final source = File(p.join(sandbox.path, 'source.md'))
        ..writeAsStringSync('# T');
      final runner = _FakeRunner((_) async => _result());
      final engine = makeEngine(runner: runner);
      await expectLater(
        engine.convert(
          source,
          File(p.join(sandbox.path, 'out.pdf')),
          targetFormat: 'pdf',
        ),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('PDF через Pandoc требует XeLaTeX'),
              contains('LibreOffice'),
            ),
          ),
        ),
      );
      expect(runner.requests, isEmpty);
    });

    test('неизвестные форматы, фильтры, отсутствующий исходник', () async {
      final source = File(p.join(sandbox.path, 'source.md'))
        ..writeAsStringSync('# T');
      final unknownSource = File(p.join(sandbox.path, 'source.xyz'))
        ..writeAsStringSync('data');
      final engine = makeEngine(runner: _FakeRunner((_) async => _result()));
      await expectLater(
        engine.convert(
          source,
          File(p.join(sandbox.path, 'out.xyz')),
          targetFormat: 'xyz',
        ),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('целевой формат'),
          ),
        ),
      );
      await expectLater(
        engine.convert(
          unknownSource,
          File(p.join(sandbox.path, 'out.html')),
          targetFormat: 'html',
        ),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('исходный формат'),
          ),
        ),
      );
      await expectLater(
        engine.convert(
          source,
          File(p.join(sandbox.path, 'out.html')),
          targetFormat: 'html',
          inputFilter: 'x',
        ),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('inputFilter'),
          ),
        ),
      );
      await expectLater(
        engine.convert(
          File(p.join(sandbox.path, 'missing.md')),
          File(p.join(sandbox.path, 'out.html')),
          targetFormat: 'html',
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
        engine.convert(source, source, targetFormat: 'html'),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('совпадает'),
          ),
        ),
      );
    });
  });

  group('PandocEngine: probe', () {
    test('бинарник из engines + версия из --version', () async {
      final fake = writeFakePandoc();
      final runner = _FakeRunner(
        (_) async => _result(stdout: 'pandoc 3.15\nFeatures: +server +lua\n'),
      );
      final engine = makeEngine(runner: runner);
      expect(engine.isInstalled, isTrue);
      final health = await engine.probe();
      expect(health.available, isTrue);
      expect(health.version, '3.15');
      expect(health.path, fake.path);
      expect(runner.lastRequest!.arguments, <String>['--version']);
      expect(runner.lastRequest!.executable, fake.path);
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
      writeFakePandoc();
      final runner = _FakeRunner((_) async => _result());
      final engine = makeEngine(runner: runner, isAndroid: true);
      expect(engine.isInstalled, isFalse);
      final health = await engine.probe();
      expect(health.available, isFalse);
      expect(health.message, contains('Android'));
      expect(runner.requests, isEmpty);
    });

    test('PATH fallback и имя pandoc на не-Windows', () async {
      final pathDir = Directory(p.join(sandbox.path, 'path_dir'))
        ..createSync(recursive: true);
      final pathExe = File(p.join(pathDir.path, 'pandoc.exe'))
        ..writeAsStringSync('fake');
      final runner = _FakeRunner((_) async => _result(stdout: 'pandoc 3.15\n'));
      final engine = makeEngine(
        runner: runner,
        environment: <String, String>{'PATH': pathDir.path},
      );
      final health = await engine.probe();
      expect(health.available, isTrue);
      expect(health.path, pathExe.path);

      final posixFake = writeFakePandoc(name: 'pandoc');
      final posixEngine = makeEngine(runner: runner, isWindows: false);
      expect(posixEngine.isInstalled, isTrue);
      expect((await posixEngine.probe()).path, posixFake.path);
    });

    test('ошибка/отсутствие версии в --version → unavailable', () async {
      writeFakePandoc();
      final failed = makeEngine(
        runner: _FakeRunner((_) async => _result(exitCode: 2, stderr: 'bad')),
      );
      final failedHealth = await failed.probe();
      expect(failedHealth.available, isFalse);
      expect(failedHealth.message, contains('не удалась'));

      final noVersion = makeEngine(
        runner: _FakeRunner((_) async => _result(stdout: 'hello')),
      );
      final noVersionHealth = await noVersion.probe();
      expect(noVersionHealth.available, isFalse);
      expect(noVersionHealth.message, contains('не удалась'));
    });
  });

  group('PandocEngine: конвертация', () {
    test('markdown → html: аргументы, temp, исходник не изменён', () async {
      final fake = writeFakePandoc();
      final source = File(p.join(sandbox.path, 'note.md'))
        ..writeAsStringSync('# Привет\n\nТекст');
      final original = source.readAsBytesSync();
      final target = File(p.join(sandbox.path, 'out', 'note.html'));
      final tempRoot = Directory(p.join(sandbox.path, 'tmp_work'));
      final runner = convertRunner();
      final engine = makeEngine(
        runner: runner,
        tempRoot: tempRoot,
        timeout: const Duration(seconds: 33),
      );
      final progress = <double>[];

      final result = await engine.convert(
        source,
        target,
        targetFormat: 'html',
        onProgress: (fraction, stage) => progress.add(fraction),
      );

      expect(result.path, target.path);
      expect(await target.readAsString(), '<h1>ok</h1>');
      expect(source.readAsBytesSync(), original);
      expect(progress, isNotEmpty);
      expect(progress.last, 1.0);
      final request = runner.lastRequest!;
      expect(request.executable, fake.path);
      expect(request.timeout, const Duration(seconds: 33));
      expect(request.workingDirectory, isNotNull);
      final args = request.arguments;
      expect(args[0], source.path);
      expect(args.sublist(1, 6), <String>[
        '-f',
        'markdown',
        '-t',
        'html',
        '--standalone',
      ]);
      final outIdx = args.indexOf('-o');
      expect(outIdx, 6);
      expect(args[outIdx + 1], endsWith('output.html'));
      expect(args[outIdx + 1], isNot(target.path));
      expect(tempRoot.listSync(), isEmpty);
    });

    test('алиас txt→md: -f markdown, -t markdown, без standalone', () async {
      writeFakePandoc();
      final txtSource = File(p.join(sandbox.path, 'plain.txt'))
        ..writeAsStringSync('text');
      final runner = convertRunner(content: 'md');
      final engine = makeEngine(runner: runner);
      final mdTarget = File(p.join(sandbox.path, 'plain.md'));
      await engine.convert(txtSource, mdTarget, targetFormat: 'md');
      expect(await mdTarget.readAsString(), 'md');
      final args = runner.lastRequest!.arguments;
      expect(args.sublist(0, 6), <String>[
        txtSource.path,
        '-f',
        'markdown',
        '-t',
        'markdown',
        '-o',
      ]);
      expect(args[6], endsWith('output.md'));
    });

    test('явный sourceFormat', () async {
      writeFakePandoc();
      final source = File(p.join(sandbox.path, 'book.bin'))
        ..writeAsStringSync('# Book');
      final runner = convertRunner(content: 'docx-bytes');
      final engine = makeEngine(runner: runner);
      final target = File(p.join(sandbox.path, 'book.docx'));
      await engine.convert(
        source,
        target,
        targetFormat: 'docx',
        sourceFormat: 'md',
      );
      expect(await target.readAsString(), 'docx-bytes');
      final args = runner.lastRequest!.arguments;
      expect(args.sublist(0, 6), <String>[
        source.path,
        '-f',
        'markdown',
        '-t',
        'docx',
        '--standalone',
      ]);
    });

    test('ненулевой код, пустой/отсутствующий результат', () async {
      writeFakePandoc();
      final source = File(p.join(sandbox.path, 'in.md'))
        ..writeAsStringSync('# T');
      final target = File(p.join(sandbox.path, 'out.html'));

      final failed = makeEngine(
        runner: convertRunner(exitCode: 5, stderr: 'pandoc error'),
      );
      await expectLater(
        failed.convert(source, target, targetFormat: 'html'),
        throwsA(
          isA<EngineException>()
              .having((error) => error.exitCode, 'exitCode', 5)
              .having(
                (error) => error.message,
                'message',
                contains('pandoc error'),
              ),
        ),
      );
      expect(target.existsSync(), isFalse);

      final empty = makeEngine(runner: convertRunner(content: ''));
      await expectLater(
        empty.convert(source, target, targetFormat: 'html'),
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
        none.convert(source, target, targetFormat: 'html'),
        throwsA(isA<EngineException>()),
      );
      expect(target.existsSync(), isFalse);
    });

    test('Android convert → EngineException, runner не вызывается', () async {
      writeFakePandoc();
      final source = File(p.join(sandbox.path, 'in.md'))
        ..writeAsStringSync('# T');
      final runner = _FakeRunner((_) async => _result());
      final engine = makeEngine(runner: runner, isAndroid: true);
      await expectLater(
        engine.convert(
          source,
          File(p.join(sandbox.path, 'out.html')),
          targetFormat: 'html',
        ),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('Android'),
          ),
        ),
      );
      expect(runner.requests, isEmpty);
    });

    test('отменённый токен → CancelledException', () async {
      writeFakePandoc();
      final source = File(p.join(sandbox.path, 'in.md'))
        ..writeAsStringSync('# T');
      final runner = _FakeRunner((_) async => _result());
      final engine = makeEngine(runner: runner);
      final cancel = CancellationToken()..cancel('стоп');
      await expectLater(
        engine.convert(
          source,
          File(p.join(sandbox.path, 'out.html')),
          targetFormat: 'html',
          cancel: cancel,
        ),
        throwsA(isA<CancelledException>()),
      );
      expect(runner.requests, isEmpty);
    });

    test('execute convert с targetPath', () async {
      writeFakePandoc();
      final source = File(p.join(sandbox.path, 'in.md'))
        ..writeAsStringSync('# T');
      final target = File(p.join(sandbox.path, 'explicit.html'));
      final engine = makeEngine(runner: convertRunner());
      final progress = <EngineProgress>[];
      final result = await engine.execute(
        EngineRequest(
          operation: 'convert',
          inputs: <String>[source.path],
          options: <String, Object?>{
            'targetFormat': 'html',
            'targetPath': target.path,
          },
        ),
        cancel: CancellationToken(),
        onProgress: progress.add,
      );
      expect(result.exitCode, 0);
      expect(result.outputs, <String>[target.path]);
      expect(target.existsSync(), isTrue);
      expect(progress.last.percent, 100);

      await expectLater(
        engine.execute(
          const EngineRequest(operation: 'other', inputs: <String>['a.md']),
          cancel: CancellationToken(),
        ),
        throwsA(isA<EngineException>()),
      );
    });
  });

  group('PandocEngine: реальный pandoc (если установлен)', () {
    final realEngine = PandocEngine(paths: SidecarPaths.locate());
    final available = !Platform.isAndroid && realEngine.isInstalled;

    test('probe реального pandoc сообщает версию', () async {
      final health = await realEngine.probe();
      expect(health.available, isTrue, reason: health.message);
      expect(health.version, matches(RegExp(r'^\d+\.\d+')));
    }, skip: available ? false : 'pandoc.exe не найден (Linux CI)');

    test('markdown → html и docx (кириллица)', () async {
      final dir = await Directory.systemTemp.createTemp('of_pandoc_real_');
      try {
        final source = File(p.join(dir.path, 'in.md'))
          ..writeAsStringSync(
            '# Привет мир\n\nЭто **тест** кириллицы и Latin text.\n',
          );
        final original = source.readAsBytesSync();
        final htmlTarget = File(p.join(dir.path, 'out.html'));
        await realEngine.convert(source, htmlTarget, targetFormat: 'html');
        final html = await htmlTarget.readAsString();
        expect(html, contains('<!DOCTYPE html>'));
        expect(html, contains('Привет мир'));
        expect(html, contains('<strong>тест</strong>'));

        final docxTarget = File(p.join(dir.path, 'out.docx'));
        await realEngine.convert(source, docxTarget, targetFormat: 'docx');
        final docxBytes = await docxTarget.readAsBytes();
        expect(docxBytes.length, greaterThan(1000));
        expect(docxBytes[0], 0x50);
        expect(docxBytes[1], 0x4B);
        expect(source.readAsBytesSync(), original);
      } finally {
        if (await dir.exists()) await dir.delete(recursive: true);
      }
    }, skip: available ? false : 'pandoc.exe не найден (Linux CI)');
  });
}
