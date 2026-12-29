import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/core/process/process_runner.dart';
import 'package:omniforge/engines/base_engine.dart';
import 'package:omniforge/engines/media/ffmpeg_media_engine.dart';
import 'package:omniforge/engines/sidecar/sidecar_paths.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final paths = SidecarPaths.locate();
  final engine = FfmpegMediaEngine(paths: paths);
  final available = engine.isInstalled;
  const skipReason =
      'FFmpeg/FFprobe не установлены (engines/ffmpeg.exe, ffprobe.exe)';

  late Directory root;
  late File video;
  late File audioWav;
  late File audioWithCover;
  late File coverJpg;
  late File vvcClip;

  Future<ProcessResult> runFfmpeg(List<String> args) {
    return const ProcessRunner().run(
      ProcessRequest(
        executable: paths.executablePath('ffmpeg.exe'),
        arguments: args,
        timeout: const Duration(seconds: 40),
      ),
    );
  }

  Future<Directory> testDir(String name) async {
    final dir = Directory(p.join(root.path, name));
    await dir.create(recursive: true);
    return dir;
  }

  List<String> leftovers(Directory dir) {
    return dir
        .listSync(followLinks: false)
        .map((entity) => p.basename(entity.path))
        .where(
          (name) =>
              name.startsWith('.of_pass_') ||
              name.contains('.of_part_') ||
              name.endsWith('.mbtree'),
        )
        .toList(growable: false);
  }

  setUpAll(() async {
    if (!available) return;
    root = await Directory.systemTemp.createTemp('omniforge_media_real_');
    final fixtures = Directory(p.join(root.path, 'fixtures'));
    await fixtures.create(recursive: true);

    video = File(p.join(fixtures.path, 'sample.mp4'));
    final videoResult = await runFfmpeg(<String>[
      '-hide_banner',
      '-loglevel',
      'error',
      '-y',
      '-f',
      'lavfi',
      '-i',
      'testsrc=size=160x120:rate=10',
      '-f',
      'lavfi',
      '-i',
      'sine=frequency=440:sample_rate=44100',
      '-t',
      '1.5',
      '-c:v',
      'libx264',
      '-preset',
      'ultrafast',
      '-g',
      '5',
      '-pix_fmt',
      'yuv420p',
      '-c:a',
      'aac',
      '-b:a',
      '64k',
      '-shortest',
      video.path,
    ]);
    expect(videoResult.exitCode, 0, reason: videoResult.stderr);

    audioWav = File(p.join(fixtures.path, 'sample.wav'));
    final wavResult = await runFfmpeg(<String>[
      '-hide_banner',
      '-loglevel',
      'error',
      '-y',
      '-f',
      'lavfi',
      '-i',
      'sine=frequency=440:sample_rate=44100',
      '-t',
      '1.5',
      '-c:a',
      'pcm_s16le',
      audioWav.path,
    ]);
    expect(wavResult.exitCode, 0, reason: wavResult.stderr);

    coverJpg = File(p.join(fixtures.path, 'cover.jpg'));
    final coverResult = await runFfmpeg(<String>[
      '-hide_banner',
      '-loglevel',
      'error',
      '-y',
      '-f',
      'lavfi',
      '-i',
      'testsrc=size=300x200:rate=1',
      '-frames:v',
      '1',
      coverJpg.path,
    ]);
    expect(coverResult.exitCode, 0, reason: coverResult.stderr);

    final plainMp3 = File(p.join(fixtures.path, 'plain.mp3'));
    final mp3Result = await runFfmpeg(<String>[
      '-hide_banner',
      '-loglevel',
      'error',
      '-y',
      '-f',
      'lavfi',
      '-i',
      'sine=frequency=440:sample_rate=44100',
      '-t',
      '1.5',
      '-c:a',
      'libmp3lame',
      '-b:a',
      '64k',
      plainMp3.path,
    ]);
    expect(mp3Result.exitCode, 0, reason: mp3Result.stderr);

    audioWithCover = File(p.join(fixtures.path, 'with_cover.mp3'));
    final coverMp3Result = await runFfmpeg(<String>[
      '-hide_banner',
      '-loglevel',
      'error',
      '-y',
      '-i',
      plainMp3.path,
      '-i',
      coverJpg.path,
      '-map',
      '0:a',
      '-map',
      '1:v',
      '-c:a',
      'copy',
      '-c:v',
      'mjpeg',
      '-disposition:v',
      'attached_pic',
      audioWithCover.path,
    ]);
    expect(coverMp3Result.exitCode, 0, reason: coverMp3Result.stderr);

    vvcClip = File(p.join(fixtures.path, 'vvc_source.mp4'));
    final vvcSourceResult = await runFfmpeg(<String>[
      '-hide_banner',
      '-loglevel',
      'error',
      '-y',
      '-f',
      'lavfi',
      '-i',
      'testsrc=size=64x64:rate=10:duration=0.4',
      '-c:v',
      'libx264',
      '-preset',
      'ultrafast',
      '-pix_fmt',
      'yuv420p',
      vvcClip.path,
    ]);
    expect(vvcSourceResult.exitCode, 0, reason: vvcSourceResult.stderr);
  });

  tearDownAll(() async {
    if (available && await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  group('FfmpegMediaEngine (реальный FFmpeg)', () {
    test('probe сообщает версии FFmpeg и FFprobe', () async {
      final health = await engine.probe();
      expect(health.available, isTrue, reason: health.message);
      expect(health.version, contains('FFmpeg'));
      expect(health.version, contains('FFprobe'));
      expect(engine.isInstalled, isTrue);
    }, skip: available ? false : skipReason);

    test('probeMedia: видео, аудио, обложка и отсутствующий файл', () async {
      final info = await engine.probeMedia(video);
      expect(info.formatName, contains('mp4'));
      expect(info.duration, isNotNull);
      expect(info.duration!.inMilliseconds, inInclusiveRange(1300, 1700));
      expect(info.sizeBytes, await video.length());
      final v = info.videoStream!;
      expect(v.codecName, 'h264');
      expect(v.width, 160);
      expect(v.height, 120);
      expect(v.fps, closeTo(10, 0.1));
      expect(info.hasCoverArt, isFalse);
      final a = info.audioStream!;
      expect(a.codecName, 'aac');
      expect(a.sampleRate, 44100);
      expect(a.channels, 1);

      final wavInfo = await engine.probeMedia(audioWav);
      expect(wavInfo.hasVideo, isFalse);
      expect(wavInfo.audioStream!.codecName, 'pcm_s16le');
      expect(wavInfo.duration!.inMilliseconds, inInclusiveRange(1300, 1700));

      final coverInfo = await engine.probeMedia(audioWithCover);
      expect(coverInfo.hasCoverArt, isTrue);
      expect(coverInfo.hasVideo, isFalse);
      expect(coverInfo.coverStream!.codecName, 'mjpeg');
      expect(coverInfo.coverStream!.width, 300);
      expect(coverInfo.coverStream!.height, 200);
      expect(coverInfo.audioStream!.codecName, 'mp3');

      await expectLater(
        engine.probeMedia(File(p.join(root.path, 'missing.mp4'))),
        throwsA(isA<EngineException>()),
      );
    }, skip: available ? false : skipReason);

    test(
      'convert видео: кодек/CRF/пресет/масштаб/фрагмент и faststart',
      () async {
        final dir = await testDir('convert_video');
        final target = File(p.join(dir.path, 'out.mp4'));
        final progress = <double>[];
        final result = await engine.convert(
          video,
          target,
          videoCodec: 'h264',
          crf: 28,
          preset: 'ultrafast',
          audioCodec: 'aac',
          audioBitrateKbps: 64,
          width: 80,
          height: 60,
          start: const Duration(milliseconds: 200),
          duration: const Duration(milliseconds: 1000),
          onProgress: (fraction, stage) => progress.add(fraction),
        );
        expect(await result.exists(), isTrue);
        final info = await engine.probeMedia(result);
        expect(info.videoStream!.codecName, 'h264');
        expect(info.videoStream!.width, 80);
        expect(info.videoStream!.height, 60);
        expect(info.audioStream!.codecName, 'aac');
        expect(info.duration!.inMilliseconds, inInclusiveRange(800, 1200));
        expect(progress, isNotEmpty);
        expect(progress.last, 1.0);
        final bytes = await result.readAsBytes();
        final text = latin1.decode(bytes, allowInvalid: true);
        final moov = text.indexOf('moov');
        final mdat = text.indexOf('mdat');
        expect(moov, greaterThanOrEqualTo(0));
        expect(mdat, greaterThanOrEqualTo(0));
        expect(moov, lessThan(mdat));
        expect(leftovers(dir), isEmpty);
      },
      skip: available ? false : skipReason,
    );

    test('convert: псевдо-цель h265.mkv, 3cx.wav и ico', () async {
      final dir = await testDir('convert_targets');

      final h265 = File(p.join(dir.path, 'out.h265.mkv'));
      await engine.convert(
        video,
        h265,
        preset: 'ultrafast',
        crf: 30,
        audioCodec: 'aac',
        audioBitrateKbps: 64,
      );
      final h265Info = await engine.probeMedia(h265);
      expect(h265Info.videoStream!.codecName, 'hevc');
      expect(h265Info.duration!.inMilliseconds, inInclusiveRange(1300, 1700));

      final threeCx = File(p.join(dir.path, 'voice.3cx.wav'));
      await engine.convert(video, threeCx);
      final threeCxInfo = await engine.probeMedia(threeCx);
      expect(threeCxInfo.hasVideo, isFalse);
      final audio = threeCxInfo.audioStream!;
      expect(audio.codecName, 'pcm_s16le');
      expect(audio.sampleRate, 8000);
      expect(audio.channels, 1);

      final ico = File(p.join(dir.path, 'favicon.ico'));
      await engine.convert(coverJpg, ico);
      final icoInfo = await engine.probeMedia(ico);
      expect(icoInfo.videoStream, isNotNull);
      expect(icoInfo.videoStream!.width, lessThanOrEqualTo(256));
      expect(icoInfo.videoStream!.height, lessThanOrEqualTo(256));
      expect(icoInfo.videoStream!.width, 256);

      expect(leftovers(dir), isEmpty);
    }, skip: available ? false : skipReason);

    test('convert: обложка mp3→m4a и защита исходника', () async {
      final dir = await testDir('convert_cover');
      final song = File(p.join(dir.path, 'song.m4a'));
      await engine.convert(
        audioWithCover,
        song,
        audioCodec: 'aac',
        audioBitrateKbps: 64,
      );
      final info = await engine.probeMedia(song);
      expect(info.hasCoverArt, isTrue);
      expect(info.coverStream!.width, 300);
      expect(info.audioStream!.codecName, 'aac');
      expect(info.duration!.inMilliseconds, inInclusiveRange(1300, 1700));

      final sizeBefore = await video.length();
      await expectLater(
        engine.convert(video, video),
        throwsA(isA<EngineException>()),
      );
      expect(await video.length(), sizeBefore);

      await expectLater(
        engine.convert(
          video,
          File(p.join(dir.path, 'x.mp4')),
          videoCodec: 'h264',
          crf: 99,
        ),
        throwsA(isA<EngineException>()),
      );
    }, skip: available ? false : skipReason);

    test(
      'convert: H.266/VVC (libvvenc) → h266.mp4 и h266.mkv с декодированием',
      () async {
        final dir = await testDir('convert_vvc');
        for (final entry in <(String, String)>[
          ('clip.h266.mp4', 'mp4'),
          ('clip.h266.mkv', 'mkv'),
        ]) {
          final target = File(p.join(dir.path, entry.$1));
          final progress = <double>[];
          final result = await engine.convert(
            vvcClip,
            target,
            preset: 'faster',
            crf: 30,
            audioCodec: 'aac',
            audioBitrateKbps: 64,
            onProgress: (fraction, stage) => progress.add(fraction),
          );
          expect(result.path, target.path);
          expect(await result.exists(), isTrue);
          expect(await result.length(), greaterThan(0));
          final info = await engine.probeMedia(result);
          final stream = info.videoStream!;
          expect(stream.codecName, 'vvc');
          expect(stream.codecLongName ?? '', contains('H.266'));
          expect(stream.width, 64);
          expect(stream.height, 64);
          expect(info.duration, isNotNull);
          expect(progress, isNotEmpty);
          expect(progress.last, 1.0);
          final decode = await runFfmpeg(<String>[
            '-hide_banner',
            '-loglevel',
            'error',
            '-i',
            result.path,
            '-f',
            'null',
            '-',
          ]);
          expect(decode.exitCode, 0, reason: decode.stderr);
        }

        final explicit = File(p.join(dir.path, 'explicit.mp4'));
        await engine.convert(
          vvcClip,
          explicit,
          videoCodec: 'h266',
          preset: 'fast',
          crf: 32,
        );
        final explicitInfo = await engine.probeMedia(explicit);
        expect(explicitInfo.videoStream!.codecName, 'vvc');

        final bad = File(p.join(dir.path, 'bad.h266.mp4'));
        await expectLater(
          engine.convert(vvcClip, bad, preset: 'veryfast'),
          throwsA(isA<EngineException>()),
        );
        expect(await bad.exists(), isFalse);
        expect(leftovers(dir), isEmpty);
      },
      skip: available ? false : skipReason,
    );

    test(
      'trim: stream copy, точное перекодирование и fallback mp4→mp3',
      () async {
        final dir = await testDir('trim');

        final copy = File(p.join(dir.path, 'copy.mp4'));
        await engine.trim(
          video,
          copy,
          start: const Duration(milliseconds: 500),
          end: const Duration(milliseconds: 1500),
        );
        final copyInfo = await engine.probeMedia(copy);
        expect(copyInfo.duration!.inMilliseconds, inInclusiveRange(700, 1300));

        final reencoded = File(p.join(dir.path, 'reencoded.mp4'));
        await engine.trim(
          video,
          reencoded,
          start: const Duration(milliseconds: 500),
          end: const Duration(milliseconds: 1500),
          streamCopy: false,
        );
        final reencodedInfo = await engine.probeMedia(reencoded);
        expect(
          reencodedInfo.duration!.inMilliseconds,
          inInclusiveRange(850, 1150),
        );

        final tail = File(p.join(dir.path, 'tail.mp4'));
        await engine.trim(
          video,
          tail,
          start: const Duration(milliseconds: 1000),
        );
        final tailInfo = await engine.probeMedia(tail);
        expect(tailInfo.duration!.inMilliseconds, inInclusiveRange(300, 700));

        final mp3 = File(p.join(dir.path, 'audio.mp3'));
        await engine.trim(
          video,
          mp3,
          start: const Duration(milliseconds: 500),
          end: const Duration(milliseconds: 1500),
          streamCopy: true,
          reencodeIfNeeded: true,
        );
        final mp3Info = await engine.probeMedia(mp3);
        expect(mp3Info.hasVideo, isFalse);
        expect(mp3Info.audioStream!.codecName, 'mp3');
        expect(mp3Info.duration!.inMilliseconds, inInclusiveRange(700, 1300));

        await expectLater(
          engine.trim(
            video,
            File(p.join(dir.path, 'bad.mp4')),
            start: const Duration(seconds: 5),
          ),
          throwsA(isA<EngineException>()),
        );
        expect(leftovers(dir), isEmpty);
      },
      skip: available ? false : skipReason,
    );

    test(
      'extractAudio: перекодирование, копирование и сохранение обложки',
      () async {
        final dir = await testDir('extract_audio');
        final mp3 = File(p.join(dir.path, 'audio.mp3'));
        await engine.extractAudio(video, mp3, codec: 'mp3', bitrateKbps: 96);
        final mp3Info = await engine.probeMedia(mp3);
        expect(mp3Info.hasVideo, isFalse);
        expect(mp3Info.audioStream!.codecName, 'mp3');
        expect(mp3Info.duration!.inMilliseconds, inInclusiveRange(1300, 1700));

        final m4a = File(p.join(dir.path, 'audio.m4a'));
        await engine.extractAudio(video, m4a, copy: true);
        final m4aInfo = await engine.probeMedia(m4a);
        expect(m4aInfo.hasVideo, isFalse);
        expect(m4aInfo.audioStream!.codecName, 'aac');

        final coverM4a = File(p.join(dir.path, 'cover.m4a'));
        await engine.extractAudio(audioWithCover, coverM4a, codec: 'aac');
        final coverInfo = await engine.probeMedia(coverM4a);
        expect(coverInfo.hasCoverArt, isTrue);
        expect(coverInfo.audioStream!.codecName, 'aac');

        final badCopy = File(p.join(dir.path, 'bad.mp3'));
        await expectLater(
          engine.extractAudio(video, badCopy, copy: true),
          throwsA(isA<EngineException>()),
        );
        expect(await badCopy.exists(), isFalse);
        expect(leftovers(dir), isEmpty);
      },
      skip: available ? false : skipReason,
    );

    test('prepareSpeechWav: WAV 44.1 кГц → 16 кГц mono PCM', () async {
      final dir = await testDir('speech_wav');
      final prepared = File(p.join(dir.path, 'speech_16k.wav'));
      final progress = <(double, String?)>[];
      final result = await engine.prepareSpeechWav(
        audioWav,
        prepared,
        onProgress: (fraction, stage) {
          progress.add((fraction, stage));
        },
      );
      expect(result.path, prepared.path);
      expect(await prepared.exists(), isTrue);
      expect(await prepared.length(), greaterThan(44));
      final info = await engine.probeMedia(prepared);
      expect(info.hasVideo, isFalse);
      final audio = info.audioStream!;
      expect(audio.codecName, 'pcm_s16le');
      expect(audio.sampleRate, 16000);
      expect(audio.channels, 1);
      expect(info.duration!.inMilliseconds, inInclusiveRange(1300, 1700));
      expect(progress, isNotEmpty);
      expect(progress.first.$2, 'Подготовка аудио 16 кГц');
      expect(progress.last, (1.0, 'Готово'));
      expect(
        dir.listSync().map((entity) => p.basename(entity.path)).toList(),
        <String>['speech_16k.wav'],
      );
    }, skip: available ? false : skipReason);

    test('normalizeLoudness: видео с копированием видео и аудио mp3', () async {
      final dir = await testDir('loudness');
      final normVideo = File(p.join(dir.path, 'norm.mp4'));
      await engine.normalizeLoudness(video, normVideo);
      final videoInfo = await engine.probeMedia(normVideo);
      expect(videoInfo.videoStream!.codecName, 'h264');
      expect(videoInfo.audioStream!.codecName, 'aac');
      expect(videoInfo.duration!.inMilliseconds, inInclusiveRange(1300, 1700));

      final normAudio = File(p.join(dir.path, 'norm.mp3'));
      await engine.normalizeLoudness(
        audioWav,
        normAudio,
        integratedLufs: -14,
        truePeak: -1,
        lra: 7,
        audioCodec: 'mp3',
        bitrateKbps: 128,
      );
      final audioInfo = await engine.probeMedia(normAudio);
      expect(audioInfo.hasVideo, isFalse);
      expect(audioInfo.audioStream!.codecName, 'mp3');
      expect(audioInfo.duration!.inMilliseconds, inInclusiveRange(1300, 1700));

      final bad = File(p.join(dir.path, 'bad.mp4'));
      await expectLater(
        engine.normalizeLoudness(video, bad, integratedLufs: -80),
        throwsA(isA<EngineException>()),
      );
      expect(await bad.exists(), isFalse);
      expect(leftovers(dir), isEmpty);
    }, skip: available ? false : skipReason);

    test(
      'compressToSize видео: 2-pass ≤ цели, одиночный проход и очистка passlog',
      () async {
        final dir = await testDir('compress_video');
        final target = File(p.join(dir.path, 'small.mp4'));
        const targetBytes = 80 * 1024;
        final progress = <double>[];
        final result = await engine.compressToSize(
          video,
          target,
          targetBytes: targetBytes,
          audioBitrateKbps: 64,
          onProgress: (fraction, stage) => progress.add(fraction),
        );
        expect(result.file.path, target.path);
        expect(result.actualBytes, lessThanOrEqualTo(targetBytes));
        expect(result.actualBytes, await target.length());
        expect(result.videoBitrateKbps, isNotNull);
        expect(result.videoBitrateKbps!, greaterThanOrEqualTo(16));
        expect(result.audioBitrateKbps, 64);
        expect(result.attempts, greaterThanOrEqualTo(1));
        expect(result.withinTarget, isTrue);
        expect(progress, isNotEmpty);
        expect(progress.last, 1.0);
        final info = await engine.probeMedia(target);
        expect(info.videoStream!.codecName, 'h264');
        expect(info.audioStream!.codecName, 'aac');
        expect(info.duration!.inMilliseconds, inInclusiveRange(1300, 1700));
        expect(leftovers(dir), isEmpty);

        final singleTarget = File(p.join(dir.path, 'single.mp4'));
        final single = await engine.compressToSize(
          video,
          singleTarget,
          targetBytes: 60 * 1024,
          audioBitrateKbps: 64,
          twoPass: false,
        );
        expect(single.actualBytes, lessThanOrEqualTo(60 * 1024));
        expect(single.attempts, greaterThanOrEqualTo(1));
        expect(await singleTarget.exists(), isTrue);
        expect(leftovers(dir), isEmpty);

        final tooSmall = File(p.join(dir.path, 'too_small.mp4'));
        await expectLater(
          engine.compressToSize(video, tooSmall, targetBytes: 1024),
          throwsA(isA<EngineException>()),
        );
        expect(await tooSmall.exists(), isFalse);
        expect(leftovers(dir), isEmpty);
      },
      skip: available ? false : skipReason,
    );

    test(
      'compressToSize аудио: CBR ≤ цели (с повтором) и слишком малый размер',
      () async {
        final dir = await testDir('compress_audio');
        final mp3 = File(p.join(dir.path, 'small.mp3'));
        const targetBytes = 20 * 1024;
        final result = await engine.compressToSize(
          audioWav,
          mp3,
          targetBytes: targetBytes,
        );
        expect(result.actualBytes, lessThanOrEqualTo(targetBytes));
        expect(result.actualBytes, await mp3.length());
        expect(result.videoBitrateKbps, isNull);
        expect(result.audioBitrateKbps, isNotNull);
        expect(result.audioBitrateKbps!, greaterThanOrEqualTo(16));
        expect(result.attempts, inInclusiveRange(1, 3));
        final info = await engine.probeMedia(mp3);
        expect(info.hasVideo, isFalse);
        expect(info.audioStream!.codecName, 'mp3');
        expect(info.duration!.inMilliseconds, inInclusiveRange(1200, 1800));
        expect(leftovers(dir), isEmpty);

        final tooSmall = File(p.join(dir.path, 'too_small.mp3'));
        await expectLater(
          engine.compressToSize(audioWav, tooSmall, targetBytes: 1024),
          throwsA(isA<EngineException>()),
        );
        expect(await tooSmall.exists(), isFalse);
      },
      skip: available ? false : skipReason,
    );

    test(
      'extractFrames: равномерные кадры jpg/png, масштаб и ошибки',
      () async {
        final dir = await testDir('frames');
        final frames = await engine.extractFrames(
          video,
          dir,
          count: 3,
          width: 80,
        );
        expect(frames.map((file) => p.basename(file.path)).toList(), <String>[
          'frame_001.jpg',
          'frame_002.jpg',
          'frame_003.jpg',
        ]);
        for (final frame in frames) {
          expect(await frame.exists(), isTrue);
          expect(await frame.length(), greaterThan(0));
          final info = await engine.probeMedia(frame);
          expect(info.videoStream!.width, 80);
          expect(info.videoStream!.height, 60);
        }
        expect(leftovers(dir), isEmpty);

        final pngDir = await testDir('frames_png');
        final pngFrames = await engine.extractFrames(
          video,
          pngDir,
          count: 1,
          format: 'png',
          start: const Duration(milliseconds: 200),
          end: const Duration(milliseconds: 1000),
        );
        expect(pngFrames, hasLength(1));
        expect(p.basename(pngFrames.single.path), 'frame_001.png');
        final pngInfo = await engine.probeMedia(pngFrames.single);
        expect(pngInfo.videoStream!.codecName, 'png');
        expect(pngInfo.videoStream!.width, 160);

        final audioDir = await testDir('frames_audio');
        await expectLater(
          engine.extractFrames(audioWav, audioDir, count: 2),
          throwsA(isA<EngineException>()),
        );
        await expectLater(
          engine.extractFrames(video, audioDir, count: 0),
          throwsA(isA<EngineException>()),
        );
        expect(audioDir.listSync(), isEmpty);
      },
      skip: available ? false : skipReason,
    );

    test(
      'extractCover: attached_pic, первый кадр видео и отсутствие обложки',
      () async {
        final dir = await testDir('cover');
        final cover = File(p.join(dir.path, 'cover.jpg'));
        await engine.extractCover(audioWithCover, cover);
        expect(await cover.exists(), isTrue);
        expect(await cover.length(), greaterThan(500));
        final coverInfo = await engine.probeMedia(cover);
        expect(coverInfo.videoStream!.width, 300);
        expect(coverInfo.videoStream!.height, 200);

        final videoCover = File(p.join(dir.path, 'video_cover.png'));
        await engine.extractCover(video, videoCover);
        expect(await videoCover.exists(), isTrue);
        final videoInfo = await engine.probeMedia(videoCover);
        expect(videoInfo.videoStream!.codecName, 'png');
        expect(videoInfo.videoStream!.width, 160);
        expect(videoInfo.videoStream!.height, 120);

        final noCover = File(p.join(dir.path, 'none.jpg'));
        await expectLater(
          engine.extractCover(audioWav, noCover),
          throwsA(isA<EngineException>()),
        );
        expect(await noCover.exists(), isFalse);
        expect(leftovers(dir), isEmpty);
      },
      skip: available ? false : skipReason,
    );

    test('отмена токена: CancelledException без временных файлов', () async {
      final dir = await testDir('cancel');
      final cancel = CancellationToken()..cancel('тест отмены');
      final target = File(p.join(dir.path, 'cancelled.mp4'));
      await expectLater(
        engine.convert(video, target, cancel: cancel),
        throwsA(isA<CancelledException>()),
      );
      expect(await target.exists(), isFalse);
      await expectLater(
        engine.probeMedia(video, cancel: cancel),
        throwsA(isA<CancelledException>()),
      );
      await expectLater(
        engine.compressToSize(
          video,
          target,
          targetBytes: 80 * 1024,
          cancel: cancel,
        ),
        throwsA(isA<CancelledException>()),
      );
      expect(await target.exists(), isFalse);
      expect(dir.listSync(), isEmpty);
    }, skip: available ? false : skipReason);

    test(
      'execute: probe/convert/extractFrames и неизвестная операция',
      () async {
        final dir = await testDir('execute');
        final probeResult = await engine.execute(
          EngineRequest(operation: 'probe', inputs: <String>[video.path]),
          cancel: CancellationToken(),
        );
        expect(probeResult.success, isTrue);
        expect(probeResult.metadata['probe'], isA<Map>());

        final convertResult = await engine.execute(
          EngineRequest(
            operation: 'convert',
            inputs: <String>[video.path],
            outputDir: dir.path,
            options: const <String, Object?>{
              'output_name': 'by_execute.mp4',
              'video_codec': 'h264',
              'preset': 'ultrafast',
              'crf': 30,
              'copy_audio': true,
            },
          ),
          cancel: CancellationToken(),
        );
        expect(convertResult.success, isTrue);
        expect(convertResult.outputs.single, endsWith('by_execute.mp4'));
        expect(await File(convertResult.outputs.single).exists(), isTrue);

        final framesDir = await testDir('execute_frames');
        final framesResult = await engine.execute(
          EngineRequest(
            operation: 'extractFrames',
            inputs: <String>[video.path],
            outputDir: framesDir.path,
            options: const <String, Object?>{'count': 2, 'width': 64},
          ),
          cancel: CancellationToken(),
        );
        expect(framesResult.outputs, hasLength(2));
        expect(framesResult.metadata['count'], 2);

        await expectLater(
          engine.execute(
            EngineRequest(operation: 'nope', inputs: <String>[video.path]),
            cancel: CancellationToken(),
          ),
          throwsA(isA<EngineException>()),
        );
        expect(leftovers(dir), isEmpty);
      },
      skip: available ? false : skipReason,
    );
  });
}
