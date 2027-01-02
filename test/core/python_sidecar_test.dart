import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/core/python/python_sidecar.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory sandbox;
  late Directory workDir;
  late Directory scriptsDir;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('omniforge_sidecar_test_');
    workDir = Directory(p.join(sandbox.path, 'work'))
      ..createSync(recursive: true);
    scriptsDir = Directory(p.join(sandbox.path, 'scripts'))
      ..createSync(recursive: true);
  });

  tearDown(() async {
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  Future<void> writeScript(String name, String source) async {
    await File(p.join(scriptsDir.path, '$name.py'))
        .writeAsString(source, flush: true);
  }

  group('PythonSidecar', () {
    test('доступность и поиск реального скрипта assets/python', () async {
      final sidecar = PythonSidecar();
      final available = await sidecar.isAvailable();
      if (!available) {
        markTestSkipped('Интерпретатор сайдкара недоступен на машине');
        return;
      }
      expect(await sidecar.isAvailable(), isTrue);
      final script = await sidecar.script('pdf_nup');
      expect(script.existsSync(), isTrue);
      final normalized = script.path.replaceAll('\\', '/');
      expect(normalized, contains('assets/python/pdf_nup.py'));
      final withExtension = await sidecar.script('pdf_nup.py');
      expect(withExtension.path, script.path);
      expect(await sidecar.script('vectorize_svg'), isNotNull);
      expect(await sidecar.script('slanet_tables'), isNotNull);
    });

    test('некорректные и отсутствующие скрипты — понятные ошибки', () async {
      final sidecar = PythonSidecar();
      await expectLater(
        sidecar.script('../evil'),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        sidecar.script('недопустимое-имя'),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        sidecar.script('missing_sidecar_script'),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('assets/python/missing_sidecar_script.py'),
          ),
        ),
      );
    });

    test(
      'runJson: probe реального скрипта pdf_nup и очистка workDir',
      () async {
        final sidecar = PythonSidecar();
        if (!await sidecar.isAvailable()) {
          markTestSkipped('Интерпретатор сайдкара недоступен на машине');
          return;
        }
        final response = await sidecar.runJson(
          'pdf_nup',
          const <String, Object?>{'probe': true},
          workDir: workDir,
        );
        if (response['ok'] != true && response['unavailable'] == true) {
          markTestSkipped('PyMuPDF недоступен на машине');
          return;
        }
        expect(response['ok'], isTrue);
        expect(response['available'], isTrue);
        expect(response['engine'], 'pymupdf');
        expect(workDir.listSync(), isEmpty);
      },
    );

    test('runJson: ошибка процесса содержит код и хвост stderr', () async {
      final sidecar = PythonSidecar(scriptsDirOverride: scriptsDir);
      if (!await sidecar.isAvailable()) {
        markTestSkipped('Интерпретатор сайдкара недоступен на машине');
        return;
      }
      await writeScript(
        'fail_probe',
        'import sys\n'
            'sys.stderr.write("сломалось намеренно\\n")\n'
            'sys.exit(3)\n',
      );
      await expectLater(
        sidecar.runJson(
          'fail_probe',
          const <String, Object?>{},
          workDir: workDir,
        ),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            allOf(contains('кодом 3'), contains('сломалось намеренно')),
          ),
        ),
      );
      expect(workDir.listSync(), isEmpty);
    });

    test('runJson: битый JSON-ответ — ошибка с русским текстом', () async {
      final sidecar = PythonSidecar(scriptsDirOverride: scriptsDir);
      if (!await sidecar.isAvailable()) {
        markTestSkipped('Интерпретатор сайдкара недоступен на машине');
        return;
      }
      await writeScript(
        'garbage_probe',
        'import sys\n'
            'target = sys.argv[sys.argv.index("--output") + 1]\n'
            'with open(target, "w", encoding="utf-8") as handle:\n'
            '    handle.write("не json")\n',
      );
      await expectLater(
        sidecar.runJson(
          'garbage_probe',
          const <String, Object?>{},
          workDir: workDir,
        ),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('Некорректный JSON-ответ'),
          ),
        ),
      );
      expect(workDir.listSync(), isEmpty);
    });

    test('runJson: таймаут убивает процесс', () async {
      final sidecar = PythonSidecar(scriptsDirOverride: scriptsDir);
      if (!await sidecar.isAvailable()) {
        markTestSkipped('Интерпретатор сайдкара недоступен на машине');
        return;
      }
      await writeScript('slow_probe', 'import time\ntime.sleep(15)\n');
      final stopwatch = Stopwatch()..start();
      await expectLater(
        sidecar.runJson(
          'slow_probe',
          const <String, Object?>{},
          timeout: const Duration(milliseconds: 500),
          workDir: workDir,
        ),
        throwsA(isA<ProcessTimeoutException>()),
      );
      stopwatch.stop();
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 10)));
      expect(workDir.listSync(), isEmpty);
    });

    test('runJson: отмена токеном убивает процесс', () async {
      final sidecar = PythonSidecar(scriptsDirOverride: scriptsDir);
      if (!await sidecar.isAvailable()) {
        markTestSkipped('Интерпретатор сайдкара недоступен на машине');
        return;
      }
      await writeScript('slow_probe', 'import time\ntime.sleep(15)\n');
      final token = CancellationToken();
      final stopwatch = Stopwatch()..start();
      final future = sidecar.runJson(
        'slow_probe',
        const <String, Object?>{},
        timeout: const Duration(seconds: 30),
        cancel: token,
        workDir: workDir,
      );
      Timer(
        const Duration(milliseconds: 400),
        () => token.cancel('тест отмены'),
      );
      await expectLater(future, throwsA(isA<CancelledException>()));
      stopwatch.stop();
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 10)));
      expect(workDir.listSync(), isEmpty);
    });

    test('отсутствие интерпретатора: isAvailable=false и исключение', () async {
      final sidecar = PythonSidecar(
        executableOverride: 'omniforge-missing-interpreter-xyz',
      );
      expect(await sidecar.isAvailable(), isFalse);
      await expectLater(
        sidecar.runJson('pdf_nup', const <String, Object?>{
          'probe': true,
        }, workDir: workDir),
        throwsA(isA<PythonSidecarUnavailable>()),
      );
      expect(workDir.listSync(), isEmpty);
    });
  });
}
