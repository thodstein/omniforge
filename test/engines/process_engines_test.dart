import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/core/process/process_runner.dart';
import 'package:omniforge/engines/base_engine.dart';
import 'package:omniforge/engines/engine_registry.dart';
import 'package:omniforge/engines/sidecar/sidecar_cli_engine.dart';
import 'package:omniforge/engines/sidecar/sidecar_paths.dart';
import 'package:path/path.dart' as p;

class _FakeRunner extends ProcessRunner {
  _FakeRunner(this.result, {this.progress = const <double>[]});

  final ProcessResult result;
  final List<double> progress;
  ProcessRequest? lastRequest;

  @override
  Future<ProcessResult> run(
    ProcessRequest request, {
    CancellationToken? cancel,
  }) async {
    lastRequest = request;
    return result;
  }

  @override
  Future<ProcessExecution> start(
    ProcessRequest request, {
    CancellationToken? cancel,
  }) async {
    lastRequest = request;
    final controller = StreamController<double>.broadcast();
    final completer = Completer<ProcessResult>();
    unawaited(
      Future<void>(() async {
        for (final value in progress) {
          controller.add(value);
          await Future<void>.delayed(Duration.zero);
        }
        await controller.close();
        completer.complete(result);
      }),
    );
    return ProcessExecution(
      pid: 4242,
      progress: controller.stream,
      result: completer.future,
      cancel: () async {},
    );
  }
}

class _FakeAdapter implements ProcessingEngineAdapter {
  _FakeAdapter(this.id, this.health);

  @override
  final String id;
  final EngineHealth health;
  @override
  final EngineKind kind = EngineKind.other;
  bool disposed = false;

  @override
  String get displayName => 'Движок $id';

  @override
  Future<EngineHealth> probe() async => health;

  @override
  Future<EngineResult> execute(
    EngineRequest request, {
    required CancellationToken cancel,
    void Function(EngineProgress progress)? onProgress,
  }) async {
    onProgress?.call(const EngineProgress(percent: 100, stage: 'done'));
    return const EngineResult(exitCode: 0, outputs: <String>['out.txt']);
  }

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

void main() {
  late Directory sandbox;
  late SidecarPaths paths;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('omniforge_engines_test_');
    final engines = Directory(p.join(sandbox.path, 'engines'))..createSync();
    final models = Directory(p.join(sandbox.path, 'models'))..createSync();
    File(p.join(engines.path, 'mutool.exe')).writeAsStringSync('fake');
    paths = SidecarPaths(enginesDir: engines, modelsDir: models);
  });

  tearDown(() async {
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  group('SidecarPaths', () {
    test('locate использует override и находит бинарники', () {
      final located = SidecarPaths.locate(
        enginesDirOverride: paths.enginesDir,
        modelsDirOverride: paths.modelsDir,
      );
      expect(located.hasExecutable('mutool.exe'), isTrue);
      expect(located.hasExecutable('ffmpeg.exe'), isFalse);
      expect(
        located.executablePath('mutool.exe'),
        p.join(paths.enginesDir.path, 'mutool.exe'),
      );
    });
  });

  group('SidecarCliEngine', () {
    const spec = SidecarCliSpec(
      id: 'mupdf',
      displayName: 'MuPDF (mutool)',
      kind: EngineKind.pdf,
      executableName: 'mutool.exe',
      versionArguments: <String>['-v'],
      versionPattern: r'mutool\s+version\s+([\w.\-]+)',
    );

    ProcessResult okResult(String stdout, [String stderr = '']) =>
        ProcessResult(
          exitCode: 0,
          stdout: stdout,
          stderr: stderr,
          duration: const Duration(milliseconds: 12),
        );

    test('probe: отсутствующий бинарник → unavailable', () async {
      const missingSpec = SidecarCliSpec(
        id: 'qpdf',
        displayName: 'QPDF',
        kind: EngineKind.pdf,
        executableName: 'qpdf.exe',
        versionArguments: <String>['--version'],
      );
      final engine = SidecarCliEngine(spec: missingSpec, paths: paths);
      final health = await engine.probe();
      expect(health.available, isFalse);
      expect(health.message, contains('не найден'));
    });

    test('probe: запускает бинарник и извлекает версию', () async {
      final runner = _FakeRunner(okResult('mutool version 1.28.5\n'));
      final engine = SidecarCliEngine(spec: spec, paths: paths, runner: runner);
      final health = await engine.probe();
      expect(health.available, isTrue);
      expect(health.version, '1.28.5');
      expect(health.path, p.join(paths.enginesDir.path, 'mutool.exe'));
      expect(runner.lastRequest!.arguments, <String>['-v']);
      expect(runner.lastRequest!.timeout, const Duration(seconds: 15));
    });

    test('probe: версия может быть в stderr, а нестандартный код выхода при наличии версии допустим', () async {
      final runner = _FakeRunner(
        ProcessResult(
          exitCode: 1,
          stdout: '',
          stderr: 'mutool version 1.28.5',
          duration: Duration.zero,
        ),
      );
      final engine = SidecarCliEngine(spec: spec, paths: paths, runner: runner);
      final health = await engine.probe();
      expect(health.available, isTrue);
      expect(health.version, '1.28.5');
    });

    test('probe: без версии и с ошибкой запуска → unavailable', () async {
      final runner = _FakeRunner(
        ProcessResult(
          exitCode: 2,
          stdout: '',
          stderr: 'boom',
          duration: Duration.zero,
        ),
      );
      final engine = SidecarCliEngine(spec: spec, paths: paths, runner: runner);
      final health = await engine.probe();
      expect(health.available, isFalse);
      expect(health.message, contains('кодом 2'));
    });

    test('execute: требует аргументы и установленный движок', () async {
      final engine = SidecarCliEngine(
        spec: spec,
        paths: paths,
        runner: _FakeRunner(okResult('')),
      );
      await expectLater(
        engine.execute(
          const EngineRequest(operation: 'merge'),
          cancel: CancellationToken(),
        ),
        throwsA(isA<EngineException>()),
      );
      const missingSpec = SidecarCliSpec(
        id: 'qpdf',
        displayName: 'QPDF',
        kind: EngineKind.pdf,
        executableName: 'qpdf.exe',
        versionArguments: <String>['--version'],
      );
      final missing = SidecarCliEngine(spec: missingSpec, paths: paths);
      await expectLater(
        missing.execute(
          const EngineRequest(
            operation: 'merge',
            options: <String, Object?>{
              'arguments': <String>['--version'],
            },
          ),
          cancel: CancellationToken(),
        ),
        throwsA(isA<EngineNotFoundException>()),
      );
    });

    test('execute: транслирует прогресс, лог и возвращает результат', () async {
      final runner = _FakeRunner(
        okResult('done\n'),
        progress: const <double>[10, 55, 100],
      );
      final engine = SidecarCliEngine(spec: spec, paths: paths, runner: runner);
      final progress = <double>[];
      final output = <String>[];
      final result = await engine.execute(
        EngineRequest(
          operation: 'draw',
          outputDir: sandbox.path,
          options: const <String, Object?>{
            'arguments': <String>['draw', '-o', 'out.png', 'in.pdf'],
          },
          progressParser: (line) =>
              line.startsWith('p=') ? double.tryParse(line.substring(2)) : null,
          onOutput: (stream, line) => output.add('$stream:$line'),
        ),
        cancel: CancellationToken(),
        onProgress: (event) => progress.add(event.percent),
      );
      await Future<void>.delayed(Duration.zero);
      expect(result.exitCode, 0);
      expect(result.metadata['engine'], 'mupdf');
      expect(result.metadata['operation'], 'draw');
      expect(runner.lastRequest!.arguments, <String>[
        'draw',
        '-o',
        'out.png',
        'in.pdf',
      ]);
      expect(runner.lastRequest!.workingDirectory, sandbox.path);
      expect(runner.lastRequest!.progressParser, isNotNull);
      expect(runner.lastRequest!.progressParser!('p=25'), 25);
      expect(runner.lastRequest!.progressParser!('no'), isNull);
      expect(progress, <double>[10, 55, 100]);
    });

    test(
      'execute: ненулевой код выхода → EngineException с хвостом stderr',
      () async {
        final runner = _FakeRunner(
          ProcessResult(
            exitCode: 3,
            stdout: '',
            stderr: 'line1\nline2\nline3\nerror: broken xref\n',
            duration: Duration.zero,
          ),
        );
        final engine = SidecarCliEngine(
          spec: spec,
          paths: paths,
          runner: runner,
        );
        await expectLater(
          engine.execute(
            const EngineRequest(
              operation: 'merge',
              options: <String, Object?>{
                'arguments': <String>['merge'],
              },
            ),
            cancel: CancellationToken(),
          ),
          throwsA(
            isA<EngineException>()
                .having((e) => e.exitCode, 'exitCode', 3)
                .having((e) => e.message, 'message', contains('broken xref')),
          ),
        );
      },
    );
  });

  group('EngineRegistry', () {
    test(
      'probeAll опрашивает все адаптеры и перехватывает исключения',
      () async {
        final adapters = <ProcessingEngineAdapter>[
          _FakeAdapter(
            'a',
            const EngineHealth(engineId: 'a', available: true, version: '1.0'),
          ),
          _FakeAdapter(
            'b',
            const EngineHealth.unavailable('b', message: 'нет'),
          ),
          _ThrowingAdapter(),
        ];
        final registry = EngineRegistry(paths: paths, adapters: adapters);
        final healths = await registry.probeAll();
        expect(healths, hasLength(3));
        expect(healths[0].available, isTrue);
        expect(healths[1].available, isFalse);
        expect(healths[2].message, contains('boom'));
        expect(registry.byId('a')!.displayName, 'Движок a');
        expect(registry.byId('missing'), isNull);
        await registry.dispose();
        expect((adapters[0] as _FakeAdapter).disposed, isTrue);
      },
    );

    test('defaultSpecs содержит все движки манифеста', () {
      final ids = EngineRegistry.defaultSpecs.map((s) => s.id).toSet();
      expect(
        ids,
        containsAll(<String>[
          '7zip',
          'mupdf',
          'qpdf',
          'ffmpeg',
          'imagemagick',
          'pandoc',
          'djvulibre',
          'rapidocr',
          'whisper',
        ]),
      );
    });
  });

  group('Реальные движки (если установлены)', () {
    final realPaths = SidecarPaths.locate();
    final hasMutool = realPaths.hasExecutable('mutool.exe');
    final hasQpdf = realPaths.hasExecutable('qpdf.exe');

    test(
      'probe mutool.exe возвращает версию',
      () async {
        final registry = EngineRegistry(paths: realPaths);
        final mutool = registry.byId('mupdf')!;
        final health = await mutool.probe();
        expect(health.available, isTrue, reason: health.message);
        expect(health.version, matches(RegExp(r'^\d+\.\d+')));
        await registry.dispose();
      },
      skip: hasMutool
          ? false
          : 'движки не установлены (scripts/fetch_engines.ps1)',
    );

    test(
      'probe qpdf.exe возвращает версию',
      () async {
        final registry = EngineRegistry(paths: realPaths);
        final qpdf = registry.byId('qpdf')!;
        final health = await qpdf.probe();
        expect(health.available, isTrue, reason: health.message);
        expect(health.version, matches(RegExp(r'^\d+\.\d+')));
        await registry.dispose();
      },
      skip: hasQpdf
          ? false
          : 'движки не установлены (scripts/fetch_engines.ps1)',
    );
  });
}

class _ThrowingAdapter implements ProcessingEngineAdapter {
  @override
  String get id => 'throws';

  @override
  String get displayName => 'Падающий движок';

  @override
  EngineKind get kind => EngineKind.other;

  @override
  Future<EngineHealth> probe() async => throw StateError('boom');

  @override
  Future<EngineResult> execute(
    EngineRequest request, {
    required CancellationToken cancel,
    void Function(EngineProgress progress)? onProgress,
  }) async => throw StateError('boom');

  @override
  Future<void> dispose() async {}
}
