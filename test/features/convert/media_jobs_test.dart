import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/engines/media/media_engine.dart';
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

  Map<String, Object?> lastMediaCall(String operation) =>
      h.media.calls.lastWhere((call) => call['operation'] == operation);

  group('media.extractAudio', () {
    test('извлекает аудио с параметрами и сохраняет исходник', () async {
      final source = await h.writeFile('voice.wav', <int>[1, 2, 3, 4, 5]);
      final original = await source.readAsBytes();
      final job = await h.runJob('media.extractAudio', <String, Object?>{
        'source': source.path,
        'targetFormat': 'mp3',
        'bitrateKbps': 192,
        'copy': false,
      });
      final output = jobOutputs(job).single;
      expect(p.basename(output), 'voice.mp3');
      expect(File(output).existsSync(), isTrue);
      expect(await File(output).readAsString(), 'fake-media:extractAudio:mp3');
      expect(await source.readAsBytes(), original);
      final call = lastMediaCall('extractAudio');
      expect(call['targetBasename'], 'staged.mp3');
      expect(call['extension'], 'mp3');
      expect(call['bitrateKbps'], 192);
      expect(call['copy'], false);
      expect(call['codec'], isNull);
      final metrics = jobMetrics(job);
      expect(metrics['format'], 'mp3');
      expect(metrics['bitrate_kbps'], 192);
      expect(metrics['copy'], false);
      expect(job.bytesIn, original.length);
      expect(job.bytesOut, await File(output).length());
      h.expectTempCleaned();
    });

    test('copy=true, outputDir и ошибки движка/формата', () async {
      final source = await h.writeFile('track.flac', <int>[1, 2, 3]);
      final outDir = p.join(h.inputDir.path, 'audio_out');
      final job = await h.runJob('media.extractAudio', <String, Object?>{
        'source': source.path,
        'targetFormat': '.m4a',
        'copy': true,
        'outputDir': outDir,
      });
      final output = jobOutputs(job).single;
      expect(p.dirname(output), outDir);
      expect(p.basename(output), 'track.m4a');
      final call = lastMediaCall('extractAudio');
      expect(call['copy'], true);
      expect(call['extension'], 'm4a');

      final badFormat = await h.runJob('media.extractAudio', <String, Object?>{
        'source': source.path,
        'targetFormat': 'xyz',
      }, expectDone: false);
      expect(badFormat.status, JobStatus.failed);
      expect(badFormat.error ?? '', contains('Неизвестный формат аудио'));

      final noFormat = await h.runJob('media.extractAudio', <String, Object?>{
        'source': source.path,
      }, expectDone: false);
      expect(noFormat.status, JobStatus.failed);
      expect(noFormat.error ?? '', contains('targetFormat'));

      final missing = await h.runJob('media.extractAudio', <String, Object?>{
        'source': p.join(h.inputDir.path, 'nope.wav'),
        'targetFormat': 'mp3',
      }, expectDone: false);
      expect(missing.status, JobStatus.failed);
      expect(missing.error ?? '', contains('не найден'));

      h.media.installed = false;
      final noEngine = await h.runJob('media.extractAudio', <String, Object?>{
        'source': source.path,
        'targetFormat': 'ogg',
      }, expectDone: false);
      expect(noEngine.status, JobStatus.failed);
      expect(noEngine.error ?? '', contains('FFmpeg'));
      h.expectTempCleaned();
    });
  });

  group('media.trim', () {
    test('обрезка по endSeconds и durationSeconds, streamCopy', () async {
      final source = await h.writeFile('video.mp4', <int>[9, 8, 7]);
      final original = await source.readAsBytes();
      final job = await h.runJob('media.trim', <String, Object?>{
        'source': source.path,
        'startSeconds': 1.5,
        'endSeconds': 4.25,
        'streamCopy': false,
      });
      final output = jobOutputs(job).single;
      expect(p.basename(output), 'video_trim.mp4');
      expect(await File(output).readAsString(), 'fake-media:trim:mp4');
      expect(await source.readAsBytes(), original);
      final call = lastMediaCall('trim');
      expect(call['startMs'], 1500);
      expect(call['endMs'], 4250);
      expect(call['streamCopy'], false);
      expect(call['target'], endsWith('staged.mp4'));
      final metrics = jobMetrics(job);
      expect(metrics['start_ms'], 1500);
      expect(metrics['end_ms'], 4250);
      expect(metrics['stream_copy'], false);

      final byDuration = await h.runJob('media.trim', <String, Object?>{
        'source': source.path,
        'startSeconds': 2,
        'durationSeconds': 7,
      });
      final durationCall = lastMediaCall('trim');
      expect(durationCall['startMs'], 2000);
      expect(durationCall['endMs'], 7000);
      expect(durationCall['streamCopy'], true);
      expect(jobMetrics(byDuration)['end_ms'], 7000);

      final openEnded = await h.runJob('media.trim', <String, Object?>{
        'source': source.path,
        'startSeconds': 3,
      });
      final openCall = lastMediaCall('trim');
      expect(openCall['startMs'], 3000);
      expect(openCall['endMs'], isNull);
      expect(jobMetrics(openEnded)['end_ms'], isNull);
      h.expectTempCleaned();
    });

    test('валидация диапазона и проброс MediaFormatException', () async {
      final source = await h.writeFile('clip.mkv', <int>[1, 2, 3]);
      final badStart = await h.runJob('media.trim', <String, Object?>{
        'source': source.path,
        'startSeconds': -1,
        'endSeconds': 2,
      }, expectDone: false);
      expect(badStart.status, JobStatus.failed);
      expect(badStart.error ?? '', contains('отрицательным'));

      final missingStart = await h.runJob('media.trim', <String, Object?>{
        'source': source.path,
        'endSeconds': 2,
      }, expectDone: false);
      expect(missingStart.status, JobStatus.failed);
      expect(missingStart.error ?? '', contains('startSeconds'));

      final badEnd = await h.runJob('media.trim', <String, Object?>{
        'source': source.path,
        'startSeconds': 5,
        'endSeconds': 5,
      }, expectDone: false);
      expect(badEnd.status, JobStatus.failed);
      expect(badEnd.error ?? '', contains('позже начала'));

      final badDuration = await h.runJob('media.trim', <String, Object?>{
        'source': source.path,
        'startSeconds': 5,
        'durationSeconds': 4,
      }, expectDone: false);
      expect(badDuration.status, JobStatus.failed);
      expect(badDuration.error ?? '', contains('позже начала'));

      h.media.failure = const MediaFormatException(
        'Формат не поддерживается тестом',
      );
      final failed = await h.runJob('media.trim', <String, Object?>{
        'source': source.path,
        'startSeconds': 0,
        'endSeconds': 1,
      }, expectDone: false);
      expect(failed.status, JobStatus.failed);
      expect(failed.error ?? '', contains('Формат не поддерживается тестом'));
      h.media.failure = null;
      expect(
        File(p.join(h.inputDir.path, 'clip_trim.mkv')).existsSync(),
        isFalse,
      );
      h.expectTempCleaned();
    });
  });

  group('media.normalize', () {
    test('значения по умолчанию и пользовательские параметры', () async {
      final source = await h.writeFile('song.mp3', <int>[4, 5, 6]);
      final defaultJob = await h.runJob('media.normalize', <String, Object?>{
        'source': source.path,
      });
      final defaultOut = jobOutputs(defaultJob).single;
      expect(p.basename(defaultOut), 'song_normalized.mp3');
      var call = lastMediaCall('normalizeLoudness');
      expect(call['integratedLufs'], -16.0);
      expect(call['truePeak'], -1.5);
      expect(call['lra'], 11.0);
      expect(call['copyVideo'], true);
      expect(call['bitrateKbps'], isNull);
      var metrics = jobMetrics(defaultJob);
      expect(metrics['integrated_lufs'], -16.0);
      expect(metrics['true_peak'], -1.5);
      expect(metrics['lra'], 11.0);

      final customJob = await h.runJob('media.normalize', <String, Object?>{
        'source': source.path,
        'integratedLufs': -14,
        'truePeak': -1,
        'lra': 7,
        'bitrateKbps': 256,
        'copyVideo': false,
      });
      expect(p.basename(jobOutputs(customJob).single), 'song_normalized_2.mp3');
      call = lastMediaCall('normalizeLoudness');
      expect(call['integratedLufs'], -14.0);
      expect(call['truePeak'], -1.0);
      expect(call['lra'], 7.0);
      expect(call['bitrateKbps'], 256);
      expect(call['copyVideo'], false);
      metrics = jobMetrics(customJob);
      expect(metrics['integrated_lufs'], -14.0);
      expect(metrics['true_peak'], -1.0);
      expect(metrics['lra'], 7.0);

      final badLufs = await h.runJob('media.normalize', <String, Object?>{
        'source': source.path,
        'integratedLufs': -2,
      }, expectDone: false);
      expect(badLufs.status, JobStatus.failed);
      expect(badLufs.error ?? '', contains('integratedLufs'));

      final badPeak = await h.runJob('media.normalize', <String, Object?>{
        'source': source.path,
        'truePeak': 1,
      }, expectDone: false);
      expect(badPeak.status, JobStatus.failed);
      expect(badPeak.error ?? '', contains('truePeak'));

      final badLra = await h.runJob('media.normalize', <String, Object?>{
        'source': source.path,
        'lra': 0,
      }, expectDone: false);
      expect(badLra.status, JobStatus.failed);
      expect(badLra.error ?? '', contains('lra'));
      h.expectTempCleaned();
    });
  });

  group('media.compress', () {
    test('сжатие в пределах цели и точные аргументы движка', () async {
      final source = await h.writeFile('movie.mp4', <int>[1, 2, 3, 4]);
      final job = await h.runJob('media.compress', <String, Object?>{
        'source': source.path,
        'targetBytes': 200000,
        'audioBitrateKbps': 64,
        'twoPass': false,
      });
      final output = jobOutputs(job).single;
      expect(p.basename(output), 'movie_compressed.mp4');
      final call = lastMediaCall('compressToSize');
      expect(call['targetBytes'], 200000);
      expect(call['audioBitrateKbps'], 64);
      expect(call['twoPass'], false);
      expect(call['target'], endsWith('staged.mp4'));
      final metrics = jobMetrics(job);
      expect(metrics['target_bytes'], 200000);
      expect(metrics['actual_bytes'], await File(output).length());
      expect(metrics['video_bitrate_kbps'], 900);
      expect(metrics['audio_bitrate_kbps'], 64);
      expect(metrics['attempts'], 2);
      h.expectTempCleaned();
    });

    test('не уложился в цель: ошибка и отсутствие коммита', () async {
      final source = await h.writeFile('big.mp4', <int>[1, 2, 3]);
      h.media.compressActualBytes = 300000;
      h.media.compressAttempts = 3;
      final job = await h.runJob('media.compress', <String, Object?>{
        'source': source.path,
        'targetBytes': 200000,
      }, expectDone: false);
      expect(job.status, JobStatus.failed);
      expect(
        job.error ?? '',
        'Не удалось уложиться в целевой размер: получено 300000 Б при цели '
        '200000 Б (попыток: 3).',
      );
      expect(
        File(p.join(h.inputDir.path, 'big_compressed.mp4')).existsSync(),
        isFalse,
      );

      h.media.compressActualBytes = null;
      final tooSmall = await h.runJob('media.compress', <String, Object?>{
        'source': source.path,
        'targetBytes': 512,
      }, expectDone: false);
      expect(tooSmall.status, JobStatus.failed);
      expect(tooSmall.error ?? '', contains('1024'));

      final noTarget = await h.runJob('media.compress', <String, Object?>{
        'source': source.path,
      }, expectDone: false);
      expect(noTarget.status, JobStatus.failed);
      expect(noTarget.error ?? '', contains('targetBytes'));

      final badAudio = await h.runJob('media.compress', <String, Object?>{
        'source': source.path,
        'targetBytes': 200000,
        'audioBitrateKbps': 4,
      }, expectDone: false);
      expect(badAudio.status, JobStatus.failed);
      expect(badAudio.error ?? '', contains('Битрейт'));
      h.expectTempCleaned();
    });
  });

  group('media.frames и media.cover', () {
    test('кадры: параметры, имена файлов, outputDir и коллизии', () async {
      final source = await h.writeFile('clip.mp4', <int>[1, 2, 3]);
      final outDir = p.join(h.inputDir.path, 'frames_out');
      final existing = File(p.join(outDir, 'clip_frame_001.png'));
      await existing.parent.create(recursive: true);
      await existing.writeAsString('старый кадр');

      final job = await h.runJob('media.frames', <String, Object?>{
        'source': source.path,
        'count': 3,
        'startSeconds': 0.5,
        'endSeconds': 2.5,
        'width': 320,
        'format': 'png',
        'outputDir': outDir,
      });
      final outputs = jobOutputs(job);
      expect(outputs, hasLength(3));
      expect(p.dirname(outputs[0]), outDir);
      expect(p.basename(outputs[0]), 'clip_frame_001_2.png');
      expect(p.basename(outputs[1]), 'clip_frame_002.png');
      expect(p.basename(outputs[2]), 'clip_frame_003.png');
      expect(await existing.readAsString(), 'старый кадр');
      expect(await File(outputs[1]).readAsString(), 'fake-frame-2');
      final call = lastMediaCall('extractFrames');
      expect(call['count'], 3);
      expect(call['startMs'], 500);
      expect(call['endMs'], 2500);
      expect(call['width'], 320);
      expect(call['format'], 'png');
      final metrics = jobMetrics(job);
      expect(metrics['frames'], 3);
      expect(metrics['format'], 'png');
      expect(metrics['width'], 320);
      expect(metrics['count'], 3);
      h.expectTempCleaned();
    });

    test(
      'кадры по умолчанию и ошибки: пусто, count, формат, диапазон',
      () async {
        final source = await h.writeFile('movie.mp4', <int>[7, 8]);
        final job = await h.runJob('media.frames', <String, Object?>{
          'source': source.path,
        });
        final outputs = jobOutputs(job);
        expect(outputs, hasLength(4));
        expect(p.basename(outputs.first), 'movie_frame_001.jpg');
        expect(jobMetrics(job)['format'], 'jpg');

        h.media.framesEmpty = true;
        final empty = await h.runJob('media.frames', <String, Object?>{
          'source': source.path,
        }, expectDone: false);
        expect(empty.status, JobStatus.failed);
        expect(empty.error ?? '', contains('не извлёк'));
        h.media.framesEmpty = false;

        final badCount = await h.runJob('media.frames', <String, Object?>{
          'source': source.path,
          'count': 101,
        }, expectDone: false);
        expect(badCount.status, JobStatus.failed);
        expect(badCount.error ?? '', contains('1..100'));

        final badFormat = await h.runJob('media.frames', <String, Object?>{
          'source': source.path,
          'format': 'gif',
        }, expectDone: false);
        expect(badFormat.status, JobStatus.failed);
        expect(badFormat.error ?? '', contains('jpg, png'));

        final badRange = await h.runJob('media.frames', <String, Object?>{
          'source': source.path,
          'startSeconds': 2,
          'endSeconds': 2,
        }, expectDone: false);
        expect(badRange.status, JobStatus.failed);
        expect(badRange.error ?? '', contains('позже начала'));

        final badWidth = await h.runJob('media.frames', <String, Object?>{
          'source': source.path,
          'width': 0,
        }, expectDone: false);
        expect(badWidth.status, JobStatus.failed);
        expect(badWidth.error ?? '', contains('Ширина'));
        h.expectTempCleaned();
      },
    );

    test('обложка: jpg по умолчанию, png и ошибки', () async {
      final source = await h.writeFile('album.mp3', <int>[1, 2, 3]);
      final defaultJob = await h.runJob('media.cover', <String, Object?>{
        'source': source.path,
      });
      final defaultOut = jobOutputs(defaultJob).single;
      expect(p.basename(defaultOut), 'album_cover.jpg');
      expect(await File(defaultOut).readAsString(), 'fake-media:cover:jpg');
      expect(jobMetrics(defaultJob)['format'], 'jpg');
      final call = lastMediaCall('extractCover');
      expect(call['target'], endsWith('staged.jpg'));

      final pngJob = await h.runJob('media.cover', <String, Object?>{
        'source': source.path,
        'format': 'png',
      });
      expect(p.basename(jobOutputs(pngJob).single), 'album_cover.png');
      expect(lastMediaCall('extractCover')['target'], endsWith('staged.png'));

      final badFormat = await h.runJob('media.cover', <String, Object?>{
        'source': source.path,
        'format': 'webp',
      }, expectDone: false);
      expect(badFormat.status, JobStatus.failed);
      expect(badFormat.error ?? '', contains('jpg, png'));

      h.media.installed = false;
      final noEngine = await h.runJob('media.cover', <String, Object?>{
        'source': source.path,
      }, expectDone: false);
      expect(noEngine.status, JobStatus.failed);
      expect(noEngine.error ?? '', contains('FFmpeg'));
      h.expectTempCleaned();
    });
  });

  group('speech.transcribe', () {
    test('по умолчанию TXT и SRT, метрики и неизменный исходник', () async {
      final source = await h.writeFile('speech.mp3', <int>[1, 2, 3]);
      final original = await source.readAsBytes();
      final job = await h.runJob('speech.transcribe', <String, Object?>{
        'source': source.path,
      });
      final outputs = jobOutputs(job);
      expect(outputs, hasLength(2));
      expect(p.basename(outputs[0]), 'speech_transcript.txt');
      expect(p.basename(outputs[1]), 'speech_transcript.srt');
      expect(
        await File(outputs[0]).readAsString(),
        contains('Тестовая расшифровка'),
      );
      expect(await File(outputs[1]).readAsString(), contains('00:00:00,000'));
      expect(await source.readAsBytes(), original);
      final call = h.whisper.calls.single;
      expect(call['language'], 'auto');
      expect(call['threads'], isNull);
      expect(call['translate'], false);
      expect(call['outputTxt'], true);
      expect(call['outputSrt'], true);
      expect(call['outputVtt'], false);
      expect(call['workDir'], isNotNull);
      final metrics = jobMetrics(job);
      expect(metrics['segments'], 1);
      expect(metrics['characters'], 'Тестовая расшифровка'.length);
      expect(metrics['duration_ms'], 1200);
      expect(metrics['language'], 'ru');
      expect(job.bytesIn, original.length);
      expect(
        job.bytesOut,
        await File(outputs[0]).length() + await File(outputs[1]).length(),
      );
      h.expectTempCleaned();
    });

    test(
      'все флаги false → TXT+SRT; только VTT → один VTT; параметры',
      () async {
        final source = await h.writeFile('talk.mp3', <int>[4, 5]);
        final allFalse = await h.runJob('speech.transcribe', <String, Object?>{
          'source': source.path,
          'txt': false,
          'srt': false,
          'vtt': false,
          'threads': 0,
        });
        var call = h.whisper.calls.last;
        expect(call['outputTxt'], true);
        expect(call['outputSrt'], true);
        expect(call['outputVtt'], false);
        expect(call['threads'], isNull);
        expect(jobOutputs(allFalse), hasLength(2));

        final vttOnly = await h.runJob('speech.transcribe', <String, Object?>{
          'source': source.path,
          'txt': false,
          'srt': false,
          'vtt': true,
          'language': 'en',
          'threads': 4,
          'translate': true,
        });
        call = h.whisper.calls.last;
        expect(call['language'], 'en');
        expect(call['threads'], 4);
        expect(call['translate'], true);
        expect(call['outputTxt'], false);
        expect(call['outputSrt'], false);
        expect(call['outputVtt'], true);
        final outputs = jobOutputs(vttOnly);
        expect(outputs, hasLength(1));
        expect(p.basename(outputs.single), 'talk_transcript.vtt');
        expect(await File(outputs.single).readAsString(), startsWith('WEBVTT'));
        expect(jobMetrics(vttOnly)['language'], 'en');

        final outDir = p.join(h.inputDir.path, 'transcripts');
        final withOutDir = await h.runJob(
          'speech.transcribe',
          <String, Object?>{
            'source': source.path,
            'outputDir': outDir,
            'txt': true,
            'srt': false,
            'vtt': true,
            'language': 'ru',
          },
        );
        final outDirOutputs = jobOutputs(withOutDir);
        expect(outDirOutputs, hasLength(2));
        expect(p.dirname(outDirOutputs[0]), outDir);
        expect(p.basename(outDirOutputs[0]), 'talk_transcript.txt');
        expect(p.basename(outDirOutputs[1]), 'talk_transcript.vtt');
        h.expectTempCleaned();
      },
    );

    test('валидация, недоступный движок и ошибка transcribe', () async {
      final source = await h.writeFile('voice.mp3', <int>[1]);
      final badLanguage = await h.runJob('speech.transcribe', <String, Object?>{
        'source': source.path,
        'language': 'klingon',
      }, expectDone: false);
      expect(badLanguage.status, JobStatus.failed);
      expect(badLanguage.error ?? '', contains('Некорректный код языка'));
      expect(h.whisper.calls, isEmpty);

      final badThreads = await h.runJob('speech.transcribe', <String, Object?>{
        'source': source.path,
        'threads': 300,
      }, expectDone: false);
      expect(badThreads.status, JobStatus.failed);
      expect(badThreads.error ?? '', contains('1 до 256'));
      expect(h.whisper.calls, isEmpty);

      h.whisper.installed = false;
      final notInstalled = await h.runJob(
        'speech.transcribe',
        <String, Object?>{'source': source.path},
        expectDone: false,
      );
      expect(notInstalled.status, JobStatus.failed);
      expect(notInstalled.error ?? '', contains('Whisper'));
      expect(h.whisper.calls, isEmpty);

      h.whisper.installed = true;
      h.whisper.transcribeError = const EngineException(
        'Тестовый сбой Whisper',
      );
      final failed = await h.runJob('speech.transcribe', <String, Object?>{
        'source': source.path,
      }, expectDone: false);
      expect(failed.status, JobStatus.failed);
      expect(failed.error ?? '', contains('Тестовый сбой Whisper'));
      expect(
        File(p.join(h.inputDir.path, 'voice_transcript.txt')).existsSync(),
        isFalse,
      );
      h.expectTempCleaned();
    });
  });
}
