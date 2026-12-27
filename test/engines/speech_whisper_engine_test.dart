import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/core/process/process_runner.dart';
import 'package:omniforge/engines/base_engine.dart';
import 'package:omniforge/engines/media/ffmpeg_media_engine.dart';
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

const String _ffprobeAudioJson =
    '{"format":{"format_name":"mp3","duration":"1.000000"},"streams":'
    '[{"index":0,"codec_type":"audio","codec_name":"mp3",'
    '"sample_rate":"44100","channels":2}]}';

class _FakeFfmpegRunner extends ProcessRunner {
  _FakeFfmpegRunner({required this.onFfprobe, required this.onFfmpeg});

  final Future<ProcessResult> Function(ProcessRequest request) onFfprobe;
  final Future<ProcessResult> Function(ProcessRequest request) onFfmpeg;

  bool _isProbe(ProcessRequest request) =>
      request.arguments.contains('-print_format');

  @override
  Future<ProcessResult> run(
    ProcessRequest request, {
    CancellationToken? cancel,
  }) async {
    cancel?.throwIfCancelled();
    return _isProbe(request) ? onFfprobe(request) : onFfmpeg(request);
  }

  @override
  Future<ProcessExecution> start(
    ProcessRequest request, {
    CancellationToken? cancel,
  }) async {
    cancel?.throwIfCancelled();
    final result = await run(request, cancel: cancel);
    return ProcessExecution(
      pid: 0,
      progress: const Stream<double>.empty(),
      result: Future<ProcessResult>.value(result),
      cancel: () async {},
    );
  }
}

/// Создаёт FfmpegMediaEngine с фиктивными бинарниками и фейковым раннером.
FfmpegMediaEngine _fakeFfmpegEngine(
  Directory sandbox, {
  required Future<ProcessResult> Function(ProcessRequest request) onFfmpeg,
  String probeJson = _ffprobeAudioJson,
}) {
  final enginesDir = Directory(p.join(sandbox.path, 'engines'));
  enginesDir.createSync(recursive: true);
  for (final name in <String>['ffmpeg.exe', 'ffprobe.exe']) {
    File(p.join(enginesDir.path, name)).writeAsBytesSync(const <int>[0]);
  }
  return FfmpegMediaEngine(
    paths: SidecarPaths(
      enginesDir: enginesDir,
      modelsDir: Directory(p.join(sandbox.path, 'models')),
    ),
    runner: _FakeFfmpegRunner(
      onFfprobe: (request) async => ProcessResult(
        exitCode: 0,
        stdout: probeJson,
        stderr: '',
        duration: const Duration(milliseconds: 1),
      ),
      onFfmpeg: onFfmpeg,
    ),
  );
}

/// Песочница с фейковыми whisper-cli.exe и моделью для unit-тестов.
Future<({SidecarPaths paths, Directory sandbox, File audio, Directory workDir})>
_setupWhisperSandbox(String prefix, {String audioName = 'sample.wav'}) async {
  final sandbox = await Directory.systemTemp.createTemp(prefix);
  addTearDown(() async {
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });
  final enginesDir = Directory(p.join(sandbox.path, 'engines'));
  final modelsDir = Directory(p.join(sandbox.path, 'models'));
  await Directory(p.join(modelsDir.path, 'whisper')).create(recursive: true);
  await enginesDir.create(recursive: true);
  await File(p.join(enginesDir.path, WhisperEngine.executableName))
      .writeAsBytes(const <int>[0]);
  await File(p.join(modelsDir.path, 'whisper', 'ggml-small-q5_1.bin'))
      .writeAsBytes(const <int>[0]);
  final audio = File(p.join(sandbox.path, audioName));
  await audio.writeAsBytes(_silenceWav(seconds: 0.01));
  final workDir = Directory(p.join(sandbox.path, 'work'));
  await workDir.create(recursive: true);
  return (
    paths: SidecarPaths(enginesDir: enginesDir, modelsDir: modelsDir),
    sandbox: sandbox,
    audio: audio,
    workDir: workDir,
  );
}

Iterable<Directory> _leftoverRunDirs(Directory workDir) => workDir
    .listSync()
    .whereType<Directory>()
    .where((dir) => p.basename(dir.path).startsWith('.whisper_run_'));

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

  group('Модель и Markdown', () {
    test('resolveModelSelection: путь, имена small/medium и ошибки', () async {
      final sandbox = await Directory.systemTemp.createTemp(
        'omniforge_whisper_model_select_',
      );
      addTearDown(() async {
        if (await sandbox.exists()) await sandbox.delete(recursive: true);
      });
      final paths = SidecarPaths(
        enginesDir: Directory(p.join(sandbox.path, 'engines')),
        modelsDir: Directory(p.join(sandbox.path, 'models')),
      );
      final engine = WhisperEngine(paths: paths);
      final whisperDir = Directory(p.join(paths.modelsDir.path, 'whisper'));
      await whisperDir.create(recursive: true);
      final medium = File(p.join(whisperDir.path, 'ggml-medium.bin'));
      await medium.writeAsBytes(const <int>[1]);
      final smallQ5 = File(p.join(whisperDir.path, 'ggml-small-q5_1.bin'));
      await smallQ5.writeAsBytes(const <int>[1]);
      final explicit = File(p.join(sandbox.path, 'custom.bin'));
      await explicit.writeAsBytes(const <int>[1]);

      expect(engine.resolveModelSelection(explicit.path).path, explicit.path);
      expect(engine.resolveModelSelection('medium').path, medium.path);
      expect(engine.resolveModelSelection('small').path, smallQ5.path);
      expect(
        engine.resolveModelSelection('ggml-small-q5_1.bin').path,
        smallQ5.path,
      );
      expect(engine.resolveModelSelection('ggml-medium.bin').path, medium.path);
      await expectLater(
        () => engine.resolveModelSelection('large'),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('не найдена'),
          ),
        ),
      );
      await expectLater(
        () => engine.resolveModelSelection(p.join(sandbox.path, 'missing.bin')),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('не найден'),
          ),
        ),
      );
      await expectLater(
        () => engine.resolveModelSelection('   '),
        throwsA(isA<EngineException>()),
      );
    });

    test('buildMarkdownTranscript: заголовок и текст', () {
      expect(
        WhisperEngine.buildMarkdownTranscript(
          title: 'speech',
          text: 'Привет, мир\nВторая строка',
        ),
        '# Расшифровка: speech\n\nПривет, мир\nВторая строка\n',
      );
      expect(
        WhisperEngine.buildMarkdownTranscript(
          title: ' line\nbreak ',
          text: '  ',
        ),
        '# Расшифровка: line break\n',
      );
      expect(
        WhisperEngine.buildMarkdownTranscript(title: '', text: 'Текст'),
        '# Расшифровка аудио\n\nТекст\n',
      );
    });
  });

  group('Подготовка аудио 16 кГц (whisper_audio_preparer)', () {
    test('перекодирует mp3 и WAV через FFmpeg в 16 кГц mono PCM WAV', () async {
      final sandbox = await Directory.systemTemp.createTemp(
        'omniforge_whisper_prep_',
      );
      addTearDown(() async {
        if (await sandbox.exists()) await sandbox.delete(recursive: true);
      });
      final calls = <List<String>>[];
      final engine = _fakeFfmpegEngine(
        sandbox,
        onFfmpeg: (request) async {
          calls.add(List<String>.of(request.arguments));
          await File(request.arguments.last)
              .writeAsBytes(_silenceWav(seconds: 0.1), flush: true);
          return const ProcessResult(
            exitCode: 0,
            stdout: '',
            stderr: '',
            duration: Duration(milliseconds: 5),
          );
        },
      );
      final preparer = buildWhisperAudioPreparer(engine);
      final mp3 = File(p.join(sandbox.path, 'speech.mp3'));
      await mp3.writeAsBytes(const <int>[1, 2, 3]);
      final work1 = Directory(p.join(sandbox.path, 'work1'));
      final prepared1 = await preparer(mp3, work1, null);
      expect(prepared1.path, p.join(work1.path, kWhisperPreparedWavName));
      expect(await prepared1.exists(), isTrue);
      expect(await prepared1.length(), greaterThan(44));
      expect(calls, hasLength(1));
      expect(
        calls.single,
        containsAllInOrder(<String>[
          '-i',
          mp3.path,
          '-vn',
          '-ac',
          '1',
          '-ar',
          '16000',
          '-c:a',
          'pcm_s16le',
        ]),
      );
      expect(
        work1.listSync().map((entity) => p.basename(entity.path)).toList(),
        <String>[kWhisperPreparedWavName],
      );

      // WAV с другой частотой/каналами тоже всегда перекодируется.
      final wav = File(p.join(sandbox.path, 'speech.wav'));
      await wav.writeAsBytes(
        _silenceWav(sampleRate: 44100, channels: 2, seconds: 0.1),
      );
      final work2 = Directory(p.join(sandbox.path, 'work2'));
      final prepared2 = await preparer(wav, work2, null);
      expect(calls, hasLength(2));
      expect(prepared2.path, p.join(work2.path, kWhisperPreparedWavName));
      expect(prepared2.path, isNot(wav.path));
      expect(
        work2.listSync().map((entity) => p.basename(entity.path)).toList(),
        <String>[kWhisperPreparedWavName],
      );
    });

    test('без FFmpeg WAV передаётся как есть, не-WAV отклоняется', () async {
      final sandbox = await Directory.systemTemp.createTemp(
        'omniforge_whisper_prep_missing_',
      );
      addTearDown(() async {
        if (await sandbox.exists()) await sandbox.delete(recursive: true);
      });
      final emptyEngines = Directory(p.join(sandbox.path, 'empty_engines'))
        ..createSync(recursive: true);
      final unavailable = FfmpegMediaEngine(
        paths: SidecarPaths(
          enginesDir: emptyEngines,
          modelsDir: Directory(p.join(sandbox.path, 'models')),
        ),
      );
      final preparer = buildWhisperAudioPreparer(unavailable);
      final wav = File(p.join(sandbox.path, 'speech.wav'));
      await wav.writeAsBytes(_silenceWav(seconds: 0.05));
      final passed = await preparer(
        wav,
        Directory(p.join(sandbox.path, 'work_wav')),
        null,
      );
      expect(passed.path, wav.path);

      final mp3 = File(p.join(sandbox.path, 'speech.mp3'));
      await mp3.writeAsBytes(const <int>[1, 2, 3]);
      await expectLater(
        preparer(mp3, Directory(p.join(sandbox.path, 'work_mp3')), null),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('Для не-WAV аудио нужен FFmpeg'),
          ),
        ),
      );
      final cancel = CancellationToken()..cancel('тест');
      await expectLater(
        preparer(wav, Directory(p.join(sandbox.path, 'work_cancel')), cancel),
        throwsA(isA<CancelledException>()),
      );
    });

    test('ошибка FFmpeg и короткий WAV чистят временный файл', () async {
      final sandbox = await Directory.systemTemp.createTemp(
        'omniforge_whisper_prep_errors_',
      );
      addTearDown(() async {
        if (await sandbox.exists()) await sandbox.delete(recursive: true);
      });
      final input = File(p.join(sandbox.path, 'voice.mp3'));
      await input.writeAsBytes(const <int>[1, 2, 3]);

      final shortEngine = _fakeFfmpegEngine(
        sandbox,
        onFfmpeg: (request) async {
          await File(request.arguments.last)
              .writeAsBytes(List<int>.filled(10, 1), flush: true);
          return const ProcessResult(
            exitCode: 0,
            stdout: '',
            stderr: '',
            duration: Duration(milliseconds: 1),
          );
        },
      );
      final shortWork = Directory(p.join(sandbox.path, 'work_short'));
      await expectLater(
        buildWhisperAudioPreparer(shortEngine)(input, shortWork, null),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('пустой или повреждённый'),
          ),
        ),
      );
      expect(
        await File(p.join(shortWork.path, kWhisperPreparedWavName)).exists(),
        isFalse,
      );
      expect(shortWork.listSync(), isEmpty);

      final failEngine = _fakeFfmpegEngine(
        sandbox,
        onFfmpeg: (request) async => const ProcessResult(
          exitCode: 2,
          stdout: '',
          stderr: 'ошибка перекодирования',
          duration: Duration(milliseconds: 1),
        ),
      );
      final failWork = Directory(p.join(sandbox.path, 'work_fail'));
      await expectLater(
        buildWhisperAudioPreparer(failEngine)(input, failWork, null),
        throwsA(
          isA<EngineException>()
              .having(
                (error) => error.message,
                'message',
                contains('ошибка перекодирования'),
              )
              .having((error) => error.exitCode, 'exitCode', 2),
        ),
      );
      expect(
        await File(p.join(failWork.path, kWhisperPreparedWavName)).exists(),
        isFalse,
      );
      expect(failWork.listSync(), isEmpty);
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

    test(
      'transcribe: audioPreparer готовит WAV, Markdown и чистит temp',
      () async {
        final s = await _setupWhisperSandbox(
          'omniforge_whisper_prep_engine_',
          audioName: 'sample.mp3',
        );
        await s.audio.writeAsBytes(const <int>[1, 2, 3]);
        var preparedPath = '';
        var preparedCallDir = '';
        late List<String> capturedArgs;
        final progress = <(double, String?)>[];
        final engine = WhisperEngine(
          paths: s.paths,
          audioPreparer: (input, dir, cancel) async {
            preparedCallDir = dir.path;
            final file = File(p.join(dir.path, 'prepared.wav'));
            await file.writeAsBytes(_silenceWav(seconds: 0.05), flush: true);
            preparedPath = file.path;
            return file;
          },
          runner: _FakeProcessRunner((request) async {
            capturedArgs = List<String>.of(request.arguments);
            final prefix = capturedArgs[capturedArgs.indexOf('-of') + 1];
            await File('$prefix.srt').writeAsString(_sampleSrt);
            await File('$prefix.txt')
                .writeAsString('Привет, мир\nВторая строка');
            return const ProcessResult(
              exitCode: 0,
              stdout: '',
              stderr: '',
              duration: Duration(milliseconds: 12),
            );
          }),
        );
        final result = await engine.transcribe(
          s.audio,
          options: const WhisperOptions(
            language: 'ru',
            outputTxt: true,
            outputSrt: true,
            outputMd: true,
          ),
          workDir: s.workDir,
          onProgress: (fraction, stage) => progress.add((fraction, stage)),
        );
        expect(capturedArgs, containsAllInOrder(<String>['-f', preparedPath]));
        expect(p.basename(preparedCallDir), startsWith('.whisper_run_'));
        expect(result.txtFile, isNotNull);
        expect(result.srtFile, isNotNull);
        expect(result.vttFile, isNull);
        expect(result.mdFile, isNotNull);
        expect(p.basename(result.mdFile!.path), 'sample.md');
        final md = await result.mdFile!.readAsString();
        expect(md, startsWith('# Расшифровка: sample\n'));
        expect(md, contains('Привет, мир\nВторая строка'));
        expect(progress.first, (0.0, 'Подготовка аудио 16 кГц'));
        expect(progress.last, (1.0, 'Готово'));
        expect(_leftoverRunDirs(s.workDir), isEmpty);
        expect(await File(preparedPath).exists(), isFalse);
        final files =
            s.workDir
                .listSync()
                .whereType<File>()
                .map((file) => p.basename(file.path))
                .toList()
              ..sort();
        expect(files, <String>['sample.md', 'sample.srt', 'sample.txt']);
      },
      skip: Platform.isWindows
          ? false
          : 'Fake ProcessRunner проверяет Windows-ветку whisper',
    );

    test(
      'transcribe: ошибки и короткий результат audioPreparer чистой temp',
      () async {
        final s = await _setupWhisperSandbox(
          'omniforge_whisper_prep_errors_engine_',
        );
        var runnerCalls = 0;
        _FakeProcessRunner runner() => _FakeProcessRunner((request) async {
          runnerCalls++;
          final prefix =
              request.arguments[request.arguments.indexOf('-of') + 1];
          await File('$prefix.srt').writeAsString(_sampleSrt);
          return const ProcessResult(
            exitCode: 0,
            stdout: '',
            stderr: '',
            duration: Duration(milliseconds: 5),
          );
        });
        WhisperEngine build(WhisperAudioPreparer preparer) => WhisperEngine(
          paths: s.paths,
          runner: runner(),
          audioPreparer: preparer,
        );

        final throwing = build(
          (input, dir, cancel) async =>
              throw const EngineException('FFmpeg упал в тесте'),
        );
        await expectLater(
          throwing.transcribe(
            s.audio,
            options: const WhisperOptions(language: 'ru'),
            workDir: s.workDir,
          ),
          throwsA(
            isA<EngineException>().having(
              (error) => error.message,
              'message',
              contains('FFmpeg упал в тесте'),
            ),
          ),
        );

        final missing = build(
          (input, dir, cancel) async => File(p.join(dir.path, 'nope.wav')),
        );
        await expectLater(
          missing.transcribe(
            s.audio,
            options: const WhisperOptions(language: 'ru'),
            workDir: s.workDir,
          ),
          throwsA(
            isA<EngineException>().having(
              (error) => error.message,
              'message',
              contains('не найден'),
            ),
          ),
        );

        final tiny = build((input, dir, cancel) async {
          final file = File(p.join(dir.path, 'tiny.wav'));
          await file.writeAsBytes(const <int>[1, 2, 3]);
          return file;
        });
        await expectLater(
          tiny.transcribe(
            s.audio,
            options: const WhisperOptions(language: 'ru'),
            workDir: s.workDir,
          ),
          throwsA(
            isA<EngineException>().having(
              (error) => error.message,
              'message',
              contains('пуст или повреждён'),
            ),
          ),
        );
        expect(runnerCalls, 0);
        expect(_leftoverRunDirs(s.workDir), isEmpty);
        expect(s.workDir.listSync(), isEmpty);

        // Ошибка whisper после подготовки тоже удаляет временный WAV.
        var preparedPath = '';
        final failingWhisper = WhisperEngine(
          paths: s.paths,
          audioPreparer: (input, dir, cancel) async {
            final file = File(p.join(dir.path, 'prepared.wav'));
            await file.writeAsBytes(_silenceWav(seconds: 0.05), flush: true);
            preparedPath = file.path;
            return file;
          },
          runner: _FakeProcessRunner((request) async {
            return const ProcessResult(
              exitCode: 3,
              stdout: '',
              stderr: 'сбой whisper',
              duration: Duration(milliseconds: 5),
            );
          }),
        );
        await expectLater(
          failingWhisper.transcribe(
            s.audio,
            options: const WhisperOptions(language: 'ru'),
            workDir: s.workDir,
          ),
          throwsA(isA<EngineException>()),
        );
        expect(await File(preparedPath).exists(), isFalse);
        expect(_leftoverRunDirs(s.workDir), isEmpty);
        expect(s.workDir.listSync(), isEmpty);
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

    test(
      'transcribe: MP3 → FFmpeg 16 кГц WAV → whisper и Markdown',
      () async {
        final realFfmpeg = FfmpegMediaEngine(paths: realPaths);
        final sandbox = await Directory.systemTemp.createTemp(
          'omniforge_whisper_real_mp3_',
        );
        addTearDown(() async {
          if (await sandbox.exists()) await sandbox.delete(recursive: true);
        });
        final wavSource = File(p.join(sandbox.path, 'tone.wav'));
        await wavSource.writeAsBytes(
          _silenceWav(sampleRate: 44100, channels: 2, seconds: 1),
        );
        final mp3 = File(p.join(sandbox.path, 'speech.mp3'));
        await realFfmpeg.extractAudio(
          wavSource,
          mp3,
          codec: 'mp3',
          bitrateKbps: 64,
        );
        final workDir = Directory(p.join(sandbox.path, 'work'));
        await workDir.create();
        final engine = WhisperEngine(
          paths: realPaths,
          audioPreparer: buildWhisperAudioPreparer(realFfmpeg),
        );
        final result = await engine.transcribe(
          mp3,
          options: const WhisperOptions(
            language: 'ru',
            outputTxt: true,
            outputSrt: true,
            outputMd: true,
            timeout: Duration(seconds: 120),
          ),
          workDir: workDir,
        );
        expect(result.txtFile, isNotNull);
        expect(result.srtFile, isNotNull);
        expect(result.mdFile, isNotNull);
        expect(result.vttFile, isNull);
        expect(await result.txtFile!.exists(), isTrue);
        expect(await result.srtFile!.exists(), isTrue);
        expect(await result.mdFile!.exists(), isTrue);
        final md = await result.mdFile!.readAsString();
        expect(md, startsWith('# Расшифровка: speech\n'));
        final text = result.text.trim();
        if (text.isNotEmpty) {
          expect(md, contains(text));
        }
        expect(_leftoverRunDirs(workDir), isEmpty);
        final files =
            workDir
                .listSync()
                .whereType<File>()
                .map((file) => p.basename(file.path))
                .toList()
              ..sort();
        expect(files, <String>['speech.md', 'speech.srt', 'speech.txt']);
        expect(files.where((name) => name == kWhisperPreparedWavName), isEmpty);
      },
      skip: available
          ? (FfmpegMediaEngine(paths: realPaths).isInstalled
                ? false
                : 'FFmpeg/FFprobe не установлены')
          : skipReason,
      timeout: const Timeout(Duration(minutes: 2)),
    );
  });
}
