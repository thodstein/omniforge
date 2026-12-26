import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/core/process/process_runner.dart';
import 'package:omniforge/engines/base_engine.dart';
import 'package:omniforge/engines/sidecar/sidecar_paths.dart';
import 'package:omniforge/engines/speech/whisper_engine.dart';
import 'package:path/path.dart' as p;

const String _sampleSrt =
    '1\n'
    '00:00:00,500 --> 00:00:02,000\n'
    ' Привет, мир\n'
    '\n'
    '2\n'
    '00:00:02,100 --> 00:00:04,250\n'
    'Вторая\n'
    'строка\n';

Uint8List _silenceWav({
  int sampleRate = 16000,
  double seconds = 1,
  int channels = 1,
}) {
  final sampleCount = (sampleRate * seconds).round();
  final dataSize = sampleCount * channels * 2;
  final bytes = Uint8List(44 + dataSize);
  final data = ByteData.sublistView(bytes);
  void ascii(int offset, String text) {
    for (var i = 0; i < text.length; i++) {
      bytes[offset + i] = text.codeUnitAt(i);
    }
  }

  ascii(0, 'RIFF');
  data.setUint32(4, 36 + dataSize, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, channels, Endian.little);
  data.setUint32(24, sampleRate, Endian.little);
  data.setUint32(28, sampleRate * channels * 2, Endian.little);
  data.setUint16(32, channels * 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  data.setUint32(40, dataSize, Endian.little);
  return bytes;
}

final File _realWhisperExe = File(
  SidecarPaths.locate().executablePath(WhisperEngine.executableName),
);
final String? _windowsExeSkipReason = !Platform.isWindows
    ? 'whisper-cli.exe — Windows sidecar'
    : !_realWhisperExe.existsSync()
    ? 'Нет ${_realWhisperExe.path}'
    : null;

class _FakeProcessRunner extends ProcessRunner {
  _FakeProcessRunner(this.onRun);

  final Future<ProcessResult> Function(ProcessRequest request) onRun;

  @override
  Future<ProcessResult> run(
    ProcessRequest request, {
    CancellationToken? cancel,
  }) {
    cancel?.throwIfCancelled();
    return onRun(request);
  }
}

void main() {
  group('WhisperOptions и аргументы', () {
    test('buildArguments: значения по умолчанию и все флаги', () {
      final audio = File(p.join('audio', 'sample.wav'));
      final defaults = WhisperEngine.buildArguments(
        audio: audio,
        options: const WhisperOptions(),
        modelPath: 'models/whisper/model.bin',
        outputPrefix: 'work/transcript',
      );
      expect(
        defaults,
        containsAllInOrder(<String>['-m', 'models/whisper/model.bin']),
      );
      expect(defaults, containsAllInOrder(<String>['-f', audio.path]));
      expect(defaults, containsAllInOrder(<String>['-l', 'auto']));
      expect(defaults, contains('-osrt'));
      expect(defaults, containsAllInOrder(<String>['-of', 'work/transcript']));
      expect(defaults, contains('-pp'));
      expect(defaults, isNot(contains('-t')));
      expect(defaults, isNot(contains('-tr')));
      expect(defaults, isNot(contains('-otxt')));
      expect(defaults, isNot(contains('-ovtt')));
      expect(defaults.where((arg) => arg == '-osrt').length, 1);

      final full = WhisperEngine.buildArguments(
        audio: audio,
        options: const WhisperOptions(
          language: 'RU',
          threads: 4,
          translate: true,
          outputTxt: true,
          outputSrt: true,
          outputVtt: true,
        ),
        modelPath: 'model.bin',
        outputPrefix: 'prefix',
      );
      expect(full, containsAllInOrder(<String>['-l', 'ru']));
      expect(full, containsAllInOrder(<String>['-t', '4']));
      expect(full, contains('-tr'));
      expect(full, containsAllInOrder(<String>['-osrt', '-otxt', '-ovtt']));
      expect(full.where((arg) => arg == '-osrt').length, 1);
    });

    test('validate: некорректные язык, потоки, таймаут', () {
      expect(
        () => const WhisperOptions(language: 'ru ru').validate(),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => const WhisperOptions(language: 'english').validate(),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => const WhisperOptions(threads: 0).validate(),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => const WhisperOptions(threads: 257).validate(),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => const WhisperOptions(timeout: Duration.zero).validate(),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => const WhisperOptions(
          language: 'Auto',
          threads: 8,
          timeout: Duration(seconds: 1),
        ).validate(),
        returnsNormally,
      );
    });
  });

  group('Парсинг SRT и прогресса', () {
    test(
      'parseSrt: BOM, CRLF, запятая/точка, многострочный текст, без индекса',
      () {
        final content =
            '\uFEFF1\r\n00:00:01,500 --> 00:00:04,250\r\n Привет\r\nмир\r\n\r\n'
            '2\r\n00:01:00.005 --> 00:01:03.010\r\nВторой\r\n\r\n'
            '00:00:00,5 --> 00:00:00,05\r\nБез индекса\r\n';
        final segments = WhisperEngine.parseSrt(content);
        expect(segments, hasLength(3));
        expect(
          segments[0].start,
          const Duration(seconds: 1, milliseconds: 500),
        );
        expect(segments[0].end, const Duration(seconds: 4, milliseconds: 250));
        expect(segments[0].text, 'Привет\nмир');
        expect(segments[1].start, const Duration(minutes: 1, milliseconds: 5));
        expect(
          segments[1].end,
          const Duration(minutes: 1, seconds: 3, milliseconds: 10),
        );
        expect(segments[1].text, 'Второй');
        expect(segments[2].start, const Duration(milliseconds: 500));
        expect(segments[2].end, const Duration(milliseconds: 50));
        expect(segments[2].text, 'Без индекса');
      },
    );

    test('parseSrt: пустой файл и ошибки формата', () {
      expect(WhisperEngine.parseSrt(''), isEmpty);
      expect(WhisperEngine.parseSrt('  \r\n\n '), isEmpty);
      expect(
        () => WhisperEngine.parseSrt('1\n00:00:01 --> 00:00:02\nТекст\n'),
        throwsFormatException,
      );
      expect(
        () => WhisperEngine.parseSrt(
          'абв\n00:00:01,000 --> 00:00:02,000\nТекст\n',
        ),
        throwsFormatException,
      );
      expect(
        () =>
            WhisperEngine.parseSrt('1\n00:99:01,000 --> 00:00:02,000\nТекст\n'),
        throwsFormatException,
      );
    });

    test('parseProgressFraction', () {
      expect(
        WhisperEngine.parseProgressFraction(
          'whisper_print_progress_callback: progress = 42%',
        ),
        0.42,
      );
      expect(WhisperEngine.parseProgressFraction('PROGRESS = 100 %'), 1.0);
      expect(WhisperEngine.parseProgressFraction('progress = 150%'), 1.0);
      expect(WhisperEngine.parseProgressFraction('progress = 12.5%'), 0.125);
      expect(WhisperEngine.parseProgressFraction('ничего'), isNull);
    });
  });

  group('WhisperEngine: доступность и валидация', () {
    test('resolveModelPath и isInstalled на пустых каталогах', () async {
      final sandbox = await Directory.systemTemp.createTemp(
        'omniforge_whisper_paths_',
      );
      addTearDown(() async {
        if (await sandbox.exists()) await sandbox.delete(recursive: true);
      });
      final engine = WhisperEngine(
        paths: SidecarPaths(
          enginesDir: Directory(p.join(sandbox.path, 'engines')),
          modelsDir: Directory(p.join(sandbox.path, 'models')),
        ),
      );
      expect(
        engine.defaultModelPath,
        p.join(sandbox.path, 'models', 'whisper', 'ggml-small-q5_1.bin'),
      );
      final env = Platform.environment[WhisperEngine.modelEnvVar]?.trim();
      final expectedDefault = env != null && env.isNotEmpty
          ? env
          : engine.defaultModelPath;
      expect(engine.resolveModelPath(), expectedDefault);
      expect(
        engine.resolveModelPath(
          const WhisperOptions(modelPath: ' custom/model.bin '),
        ),
        'custom/model.bin',
      );
      expect(engine.isInstalled, isFalse);
      expect(engine.id, 'whisper');
      expect(engine.kind, EngineKind.speech);
      final health = await engine.probe();
      expect(health.available, isFalse);
      if (Platform.isWindows) {
        expect(health.message, contains('не найден'));
      } else {
        expect(health.message, contains('Windows'));
      }
    });

    test(
      'transcribe: валидация до проверки платформы, отмена и отсутствие exe',
      () async {
        final sandbox = await Directory.systemTemp.createTemp(
          'omniforge_whisper_validation_',
        );
        addTearDown(() async {
          if (await sandbox.exists()) await sandbox.delete(recursive: true);
        });
        final engine = WhisperEngine(
          paths: SidecarPaths(
            enginesDir: Directory(p.join(sandbox.path, 'engines')),
            modelsDir: Directory(p.join(sandbox.path, 'models')),
          ),
        );
        final audio = File(p.join(sandbox.path, 'audio.wav'));
        await audio.writeAsBytes(_silenceWav(seconds: 0.01));
        final missing = File(p.join(sandbox.path, 'missing.wav'));

        await expectLater(
          engine.transcribe(
            audio,
            options: const WhisperOptions(language: 'ru ru'),
          ),
          throwsA(
            isA<EngineException>().having(
              (error) => error.message,
              'message',
              contains('язык'),
            ),
          ),
        );
        await expectLater(
          engine.transcribe(audio, options: const WhisperOptions(threads: 0)),
          throwsA(
            isA<EngineException>().having(
              (error) => error.message,
              'message',
              contains('потоков'),
            ),
          ),
        );
        await expectLater(
          engine.transcribe(
            audio,
            options: const WhisperOptions(timeout: Duration.zero),
          ),
          throwsA(isA<EngineException>()),
        );
        await expectLater(
          engine.transcribe(missing),
          throwsA(
            isA<EngineException>().having(
              (error) => error.message,
              'message',
              contains('не найден'),
            ),
          ),
        );
        final token = CancellationToken()..cancel('тест');
        await expectLater(
          engine.transcribe(audio, cancel: token),
          throwsA(isA<CancelledException>()),
        );

        if (Platform.isWindows) {
          await expectLater(
            engine.transcribe(
              audio,
              options: const WhisperOptions(language: 'ru'),
            ),
            throwsA(isA<EngineNotFoundException>()),
          );
        } else {
          await expectLater(
            engine.transcribe(
              audio,
              options: const WhisperOptions(language: 'ru'),
            ),
            throwsA(
              isA<EngineException>().having(
                (error) => error.message,
                'message',
                contains('только на Windows'),
              ),
            ),
          );
        }
      },
    );

    test('execute: неизвестная операция и отсутствие входа', () async {
      final sandbox = await Directory.systemTemp.createTemp(
        'omniforge_whisper_execute_',
      );
      addTearDown(() async {
        if (await sandbox.exists()) await sandbox.delete(recursive: true);
      });
      final engine = WhisperEngine(
        paths: SidecarPaths(
          enginesDir: Directory(p.join(sandbox.path, 'engines')),
          modelsDir: Directory(p.join(sandbox.path, 'models')),
        ),
      );
      final token = CancellationToken();
      await expectLater(
        engine.execute(
          const EngineRequest(operation: 'translate'),
          cancel: token,
        ),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('translate'),
          ),
        ),
      );
      await expectLater(
        engine.execute(
          const EngineRequest(operation: 'transcribe'),
          cancel: token,
        ),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('аудиофайл'),
          ),
        ),
      );
    });

    test('transcribe: отсутствующая модель при наличии exe', () async {
      final sandbox = await Directory.systemTemp.createTemp(
        'omniforge_whisper_model_missing_',
      );
      addTearDown(() async {
        if (await sandbox.exists()) await sandbox.delete(recursive: true);
      });
      final audio = File(p.join(sandbox.path, 'audio.wav'));
      await audio.writeAsBytes(_silenceWav(seconds: 0.01));
      final realPaths = SidecarPaths.locate();
      final engine = WhisperEngine(
        paths: SidecarPaths(
          enginesDir: realPaths.enginesDir,
          modelsDir: Directory(p.join(sandbox.path, 'empty_models')),
        ),
      );
      await expectLater(
        engine.transcribe(audio, options: const WhisperOptions(language: 'ru')),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('Модель Whisper не найдена'),
          ),
        ),
      );
    }, skip: _windowsExeSkipReason ?? false);
  });

  group('WhisperEngine: fake ProcessRunner', () {
    test(
      'transcribe: аргументы, прогресс, файлы, автоязык и очистка temp',
      () async {
        final sandbox = await Directory.systemTemp.createTemp(
          'omniforge_whisper_fake_',
        );
        addTearDown(() async {
          if (await sandbox.exists()) await sandbox.delete(recursive: true);
        });
        final enginesDir = Directory(p.join(sandbox.path, 'engines'));
        final modelsDir = Directory(p.join(sandbox.path, 'models'));
        await Directory(p.join(modelsDir.path, 'whisper'))
            .create(recursive: true);
        await enginesDir.create(recursive: true);
        await File(p.join(enginesDir.path, WhisperEngine.executableName))
            .writeAsBytes(const <int>[0]);
        await File(p.join(modelsDir.path, 'whisper', 'ggml-small-q5_1.bin'))
            .writeAsBytes(const <int>[0]);
        final paths = SidecarPaths(
          enginesDir: enginesDir,
          modelsDir: modelsDir,
        );
        final audio = File(p.join(sandbox.path, 'sample.wav'));
        await audio.writeAsBytes(_silenceWav(seconds: 0.01));
        final workDir = Directory(p.join(sandbox.path, 'work'));
        await workDir.create();

        late List<String> capturedArgs;
        final runner = _FakeProcessRunner((request) async {
          capturedArgs = List<String>.of(request.arguments);
          final ofIndex = request.arguments.indexOf('-of');
          expect(ofIndex, greaterThanOrEqualTo(0));
          final prefix = request.arguments[ofIndex + 1];
          request.onLine?.call('stderr', 'whisper_model_load: loading model');
          request.onLine?.call(
            'stderr',
            'whisper_print_progress_callback: progress = 50%',
          );
          if (request.arguments.contains('-otxt')) {
            await File('$prefix.txt')
                .writeAsString('Привет, мир\nВторая строка');
          }
          await File('$prefix.srt').writeAsString(_sampleSrt);
          if (request.arguments.contains('-ovtt')) {
            await File('$prefix.vtt').writeAsString('WEBVTT\n\n');
          }
          request.onLine?.call(
            'stderr',
            'auto-detected language: ru (p = 0.99)',
          );
          request.onLine?.call(
            'stderr',
            "output_srt: saving output to '$prefix.srt'",
          );
          return const ProcessResult(
            exitCode: 0,
            stdout: '',
            stderr: 'ok',
            duration: Duration(milliseconds: 123),
          );
        });
        final engine = WhisperEngine(paths: paths, runner: runner);
        final progress = <(double, String?)>[];
        final result = await engine.transcribe(
          audio,
          options: const WhisperOptions(
            language: 'ru',
            threads: 2,
            translate: true,
            outputTxt: true,
            outputSrt: true,
            outputVtt: true,
            timeout: Duration(seconds: 5),
          ),
          workDir: workDir,
          onProgress: (fraction, stage) {
            progress.add((fraction, stage));
          },
        );

        final modelPath = p.join(
          modelsDir.path,
          'whisper',
          'ggml-small-q5_1.bin',
        );
        expect(capturedArgs, containsAllInOrder(<String>['-m', modelPath]));
        expect(capturedArgs, containsAllInOrder(<String>['-f', audio.path]));
        expect(capturedArgs, containsAllInOrder(<String>['-l', 'ru']));
        expect(capturedArgs, containsAllInOrder(<String>['-t', '2']));
        expect(capturedArgs, contains('-tr'));
        expect(capturedArgs, contains('-osrt'));
        expect(capturedArgs, contains('-otxt'));
        expect(capturedArgs, contains('-ovtt'));
        expect(capturedArgs, contains('-pp'));
        final ofIndex = capturedArgs.indexOf('-of');
        expect(p.basename(capturedArgs[ofIndex + 1]), 'transcript');
        expect(p.dirname(capturedArgs[ofIndex + 1]), startsWith(workDir.path));

        expect(result.text, 'Привет, мир\nВторая строка');
        expect(result.segments, hasLength(2));
        expect(result.segments[0].start, const Duration(milliseconds: 500));
        expect(result.segments[0].end, const Duration(seconds: 2));
        expect(result.segments[0].text, 'Привет, мир');
        expect(result.segments[1].start, const Duration(milliseconds: 2100));
        expect(result.segments[1].end, const Duration(milliseconds: 4250));
        expect(result.segments[1].text, 'Вторая\nстрока');
        expect(result.language, 'ru');
        expect(result.duration, const Duration(milliseconds: 123));
        expect(result.txtFile?.path, p.join(workDir.path, 'sample.txt'));
        expect(result.srtFile?.path, p.join(workDir.path, 'sample.srt'));
        expect(result.vttFile?.path, p.join(workDir.path, 'sample.vtt'));
        expect(await result.txtFile!.readAsString(), contains('Привет'));
        expect(await result.srtFile!.readAsString(), _sampleSrt);
        expect(await result.vttFile!.readAsString(), 'WEBVTT\n\n');

        expect(progress, contains((0.0, 'Загрузка модели Whisper')));
        expect(progress, contains((0.5, 'Распознавание речи')));
        expect(progress, contains((1.0, 'Сохранение результата')));
        expect(progress.last, (1.0, 'Готово'));

        final leftoverDirs = workDir
            .listSync()
            .whereType<Directory>()
            .where((dir) => p.basename(dir.path).startsWith('.whisper_run_'))
            .toList();
        expect(leftoverDirs, isEmpty);

        // Автоопределение языка, без запрошенных файлов.
        final autoRunner = _FakeProcessRunner((request) async {
          final prefix =
              request.arguments[request.arguments.indexOf('-of') + 1];
          await File('$prefix.srt').writeAsString(_sampleSrt);
          request.onLine?.call(
            'stderr',
            'auto-detected language: en (p = 0.80)',
          );
          return const ProcessResult(
            exitCode: 0,
            stdout: '',
            stderr: '',
            duration: Duration(milliseconds: 50),
          );
        });
        final autoEngine = WhisperEngine(paths: paths, runner: autoRunner);
        final autoResult = await autoEngine.transcribe(
          audio,
          options: const WhisperOptions(language: 'auto'),
          workDir: workDir,
        );
        expect(autoResult.language, 'en');
        expect(autoResult.txtFile, isNull);
        expect(autoResult.srtFile, isNull);
        expect(autoResult.vttFile, isNull);
        expect(autoResult.text, 'Привет, мир\nВторая\nстрока');
        expect(
          workDir.listSync().whereType<Directory>().where(
            (dir) => p.basename(dir.path).startsWith('.whisper_run_'),
          ),
          isEmpty,
        );

        // Без workDir запрошенные файлы сохраняются рядом с аудио без перезаписи.
        final noWorkRunner = _FakeProcessRunner((request) async {
          final prefix =
              request.arguments[request.arguments.indexOf('-of') + 1];
          await File('$prefix.srt').writeAsString(_sampleSrt);
          return const ProcessResult(
            exitCode: 0,
            stdout: '',
            stderr: '',
            duration: Duration(milliseconds: 10),
          );
        });
        final noWorkEngine = WhisperEngine(paths: paths, runner: noWorkRunner);
        final noWorkResult = await noWorkEngine.transcribe(
          audio,
          options: const WhisperOptions(language: 'ru', outputSrt: true),
        );
        expect(noWorkResult.srtFile?.path, p.join(sandbox.path, 'sample.srt'));
        expect(await noWorkResult.srtFile!.exists(), isTrue);
        final repeated = await noWorkEngine.transcribe(
          audio,
          options: const WhisperOptions(language: 'ru', outputSrt: true),
        );
        expect(repeated.srtFile?.path, p.join(sandbox.path, 'sample_2.srt'));
        expect(await repeated.srtFile!.exists(), isTrue);
      },
      skip: Platform.isWindows
          ? false
          : 'Fake ProcessRunner проверяет Windows-ветку whisper',
    );

    test(
      'transcribe: ненулевой exitCode даёт EngineException и чистит temp',
      () async {
        final sandbox = await Directory.systemTemp.createTemp(
          'omniforge_whisper_fail_',
        );
        addTearDown(() async {
          if (await sandbox.exists()) await sandbox.delete(recursive: true);
        });
        final enginesDir = Directory(p.join(sandbox.path, 'engines'));
        final modelsDir = Directory(p.join(sandbox.path, 'models'));
        await Directory(p.join(modelsDir.path, 'whisper'))
            .create(recursive: true);
        await enginesDir.create(recursive: true);
        await File(p.join(enginesDir.path, WhisperEngine.executableName))
            .writeAsBytes(const <int>[0]);
        await File(p.join(modelsDir.path, 'whisper', 'ggml-small-q5_1.bin'))
            .writeAsBytes(const <int>[0]);
        final audio = File(p.join(sandbox.path, 'sample.wav'));
        await audio.writeAsBytes(_silenceWav(seconds: 0.01));
        final workDir = Directory(p.join(sandbox.path, 'work'));
        await workDir.create();
        final engine = WhisperEngine(
          paths: SidecarPaths(enginesDir: enginesDir, modelsDir: modelsDir),
          runner: _FakeProcessRunner((request) async {
            return const ProcessResult(
              exitCode: 3,
              stdout: '',
              stderr: 'ошибка декодирования\nподробности',
              duration: Duration(milliseconds: 10),
            );
          }),
        );
        await expectLater(
          engine.transcribe(
            audio,
            options: const WhisperOptions(language: 'ru'),
            workDir: workDir,
          ),
          throwsA(
            isA<EngineException>()
                .having((error) => error.exitCode, 'exitCode', 3)
                .having(
                  (error) => error.message,
                  'message',
                  contains('ошибка декодирования'),
                ),
          ),
        );
        final leftoverDirs = workDir
            .listSync()
            .whereType<Directory>()
            .where((dir) => p.basename(dir.path).startsWith('.whisper_run_'))
            .toList();
        expect(leftoverDirs, isEmpty);
        expect(workDir.listSync(), isEmpty);
      },
      skip: Platform.isWindows
          ? false
          : 'Fake ProcessRunner проверяет Windows-ветку whisper',
    );

    test(
      'execute: transcribe возвращает outputs, metrics и прогресс',
      () async {
        final sandbox = await Directory.systemTemp.createTemp(
          'omniforge_whisper_execute_ok_',
        );
        addTearDown(() async {
          if (await sandbox.exists()) await sandbox.delete(recursive: true);
        });
        final enginesDir = Directory(p.join(sandbox.path, 'engines'));
        final modelsDir = Directory(p.join(sandbox.path, 'models'));
        await Directory(p.join(modelsDir.path, 'whisper'))
            .create(recursive: true);
        await enginesDir.create(recursive: true);
        await File(p.join(enginesDir.path, WhisperEngine.executableName))
            .writeAsBytes(const <int>[0]);
        await File(p.join(modelsDir.path, 'whisper', 'ggml-small-q5_1.bin'))
            .writeAsBytes(const <int>[0]);
        final audio = File(p.join(sandbox.path, 'sample.wav'));
        await audio.writeAsBytes(_silenceWav(seconds: 0.01));
        final outDir = Directory(p.join(sandbox.path, 'out'));
        final engine = WhisperEngine(
          paths: SidecarPaths(enginesDir: enginesDir, modelsDir: modelsDir),
          runner: _FakeProcessRunner((request) async {
            final prefix =
                request.arguments[request.arguments.indexOf('-of') + 1];
            request.onLine?.call(
              'stderr',
              'whisper_print_progress_callback: progress = 50%',
            );
            await File('$prefix.srt').writeAsString(_sampleSrt);
            await File('$prefix.txt')
                .writeAsString('Привет, мир\nВторая строка');
            return const ProcessResult(
              exitCode: 0,
              stdout: '',
              stderr: '',
              duration: Duration(milliseconds: 77),
            );
          }),
        );
        final progress = <EngineProgress>[];
        final result = await engine.execute(
          EngineRequest(
            operation: 'transcribe',
            inputs: <String>[audio.path],
            outputDir: outDir.path,
            options: const <String, Object?>{
              'language': 'ru',
              'threads': 2,
              'timeout': Duration(seconds: 5),
            },
          ),
          cancel: CancellationToken(),
          onProgress: progress.add,
        );
        expect(result.success, isTrue);
        expect(result.outputs, hasLength(2));
        expect(p.basename(result.outputs[0]), 'sample.txt');
        expect(p.basename(result.outputs[1]), 'sample.srt');
        expect(File(result.outputs[0]).existsSync(), isTrue);
        expect(File(result.outputs[1]).existsSync(), isTrue);
        expect(result.metrics['segments'], 2);
        expect(result.metrics['duration_ms'], 77);
        expect(result.metadata['engine'], 'whisper');
        expect(result.metadata['language'], 'ru');
        expect(result.metadata['text'], 'Привет, мир\nВторая строка');
        expect(progress, isNotEmpty);
        expect(progress.any((item) => item.percent == 50), isTrue);
        expect(progress.last.percent, 100);
      },
      skip: Platform.isWindows
          ? false
          : 'Fake ProcessRunner проверяет Windows-ветку whisper',
    );
  });

  group('WhisperEngine: реальный whisper.cpp', () {
    final realPaths = SidecarPaths.locate();
    final realExe = File(
      realPaths.executablePath(WhisperEngine.executableName),
    );
    final realModel = File(
      p.join(realPaths.modelsDir.path, 'whisper', 'ggml-small-q5_1.bin'),
    );
    final bool available =
        Platform.isWindows && realExe.existsSync() && realModel.existsSync();
    final String skipReason = !Platform.isWindows
        ? 'whisper-cli.exe — Windows sidecar'
        : !realExe.existsSync()
        ? 'Нет ${realExe.path}'
        : 'Нет модели ${realModel.path}';

    test('probe: доступен, версия и путь к модели', () async {
      final engine = WhisperEngine(paths: realPaths);
      expect(engine.isInstalled, isTrue);
      final health = await engine.probe();
      expect(health.available, isTrue);
      expect(health.version, isNotNull);
      expect(health.version, isNotEmpty);
      expect(health.path, contains('whisper-cli.exe'));
      expect(health.details['model'], realModel.path);
      expect(health.details['model_bytes'], greaterThan(0));
    }, skip: available ? false : skipReason);

    test(
      'transcribe: реальная расшифровка 1 с WAV и SRT/TXT',
      () async {
        final sandbox = await Directory.systemTemp.createTemp(
          'omniforge_whisper_real_',
        );
        addTearDown(() async {
          if (await sandbox.exists()) await sandbox.delete(recursive: true);
        });
        final audio = File(p.join(sandbox.path, 'silence.wav'));
        await audio.writeAsBytes(_silenceWav());
        final workDir = Directory(p.join(sandbox.path, 'work'));
        await workDir.create();
        final engine = WhisperEngine(paths: realPaths);
        final progress = <double>[];
        final result = await engine.transcribe(
          audio,
          options: const WhisperOptions(
            language: 'ru',
            outputTxt: true,
            outputSrt: true,
            timeout: Duration(seconds: 120),
          ),
          workDir: workDir,
          onProgress: (fraction, stage) {
            progress.add(fraction);
          },
        );

        expect(result.language, 'ru');
        expect(result.duration, isNotNull);
        expect(result.duration!.inMilliseconds, greaterThan(0));
        expect(result.srtFile, isNotNull);
        expect(result.txtFile, isNotNull);
        expect(result.vttFile, isNull);
        expect(await result.srtFile!.exists(), isTrue);
        expect(await result.txtFile!.exists(), isTrue);
        final srt = await result.srtFile!.readAsString();
        expect(srt, contains('-->'));
        expect(result.segments, isNotEmpty);
        expect(result.text, isNotEmpty);
        expect(result.segments, WhisperEngine.parseSrt(srt));
        for (final segment in result.segments) {
          expect(segment.start <= segment.end, isTrue);
        }
        expect(progress, isNotEmpty);
        expect(progress.last, 1.0);

        final leftoverDirs = workDir
            .listSync()
            .whereType<Directory>()
            .where((dir) => p.basename(dir.path).startsWith('.whisper_run_'))
            .toList();
        expect(leftoverDirs, isEmpty);
        final workFiles =
            workDir
                .listSync()
                .whereType<File>()
                .map((file) => p.basename(file.path))
                .toList()
              ..sort();
        expect(workFiles, <String>['silence.srt', 'silence.txt']);
      },
      skip: available ? false : skipReason,
      timeout: const Timeout(Duration(minutes: 2)),
    );
  });
}
