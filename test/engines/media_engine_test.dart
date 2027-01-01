import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/core/process/process_runner.dart';
import 'package:omniforge/engines/base_engine.dart';
import 'package:omniforge/engines/media/ffmpeg_media_engine.dart';
import 'package:omniforge/engines/sidecar/ffmpeg_progress.dart';
import 'package:omniforge/engines/sidecar/sidecar_paths.dart';
import 'package:path/path.dart' as p;

MediaStreamInfo _stream({
  required int index,
  required MediaStreamKind kind,
  required String codec,
  int? width,
  int? height,
  double? fps,
  int? channels,
  int? sampleRate,
  bool attachedPic = false,
  String? language,
}) {
  return MediaStreamInfo(
    index: index,
    kind: kind,
    codecName: codec,
    width: width,
    height: height,
    fps: fps,
    channels: channels,
    sampleRate: sampleRate,
    attachedPic: attachedPic,
    disposition: <String, int>{'attached_pic': attachedPic ? 1 : 0},
    language: language,
  );
}

MediaProbe _probe({bool video = true, bool audio = true, bool cover = false}) {
  return MediaProbe(
    formatName: 'mov,mp4,m4a,3gp,3g2,mj2',
    duration: const Duration(milliseconds: 1500),
    sizeBytes: 27779,
    bitRate: 148154,
    streams: <MediaStreamInfo>[
      if (video)
        _stream(
          index: 0,
          kind: MediaStreamKind.video,
          codec: 'h264',
          width: 160,
          height: 120,
          fps: 10,
        ),
      if (audio)
        _stream(
          index: 1,
          kind: MediaStreamKind.audio,
          codec: 'aac',
          channels: 1,
          sampleRate: 44100,
        ),
      if (cover)
        _stream(
          index: 2,
          kind: MediaStreamKind.video,
          codec: 'mjpeg',
          width: 200,
          height: 200,
          attachedPic: true,
        ),
    ],
  );
}

const String _ffprobeSample = '''
{
  "streams": [
    {
      "index": 0,
      "codec_name": "h264",
      "codec_long_name": "H.264 / AVC",
      "codec_type": "video",
      "width": 160,
      "height": 120,
      "r_frame_rate": "10/1",
      "avg_frame_rate": "10/1",
      "duration": "1.500000",
      "bit_rate": "72778",
      "disposition": {"default": 1, "attached_pic": 0},
      "tags": {"language": "rus", "handler_name": "VideoHandler"}
    },
    {
      "index": 1,
      "codec_name": "aac",
      "codec_type": "audio",
      "sample_rate": "44100",
      "channels": 1,
      "bit_rate": "63477",
      "duration": "1.500000",
      "disposition": {"default": 1, "attached_pic": 0},
      "tags": {"language": "eng"}
    },
    {
      "index": 2,
      "codec_name": "subrip",
      "codec_type": "subtitle",
      "tags": {"language": "rus"}
    },
    {
      "index": 3,
      "codec_name": "mjpeg",
      "codec_type": "video",
      "width": 200,
      "height": 200,
      "disposition": {"attached_pic": 1}
    }
  ],
  "chapters": [
    {
      "id": 1,
      "start_time": "0.000000",
      "end_time": "0.750000",
      "tags": {"title": "Вступление"}
    }
  ],
  "format": {
    "filename": "sample.mp4",
    "format_name": "mov,mp4,m4a,3gp,3g2,mj2",
    "format_long_name": "QuickTime / MOV",
    "start_time": "0.000000",
    "duration": "1.500000",
    "size": "27779",
    "bit_rate": "148154",
    "tags": {"major_brand": "isom", "encoder": "Lavf"}
  }
}
''';

void main() {
  group('parseFfprobeJson', () {
    test('разбирает полный вывод ffprobe: потоки, обложку, главы и теги', () {
      final probe = parseFfprobeJson(_ffprobeSample);
      expect(probe.formatName, 'mov,mp4,m4a,3gp,3g2,mj2');
      expect(probe.formatLongName, 'QuickTime / MOV');
      expect(probe.duration, const Duration(milliseconds: 1500));
      expect(probe.sizeBytes, 27779);
      expect(probe.bitRate, 148154);
      expect(probe.tags['major_brand'], 'isom');
      expect(probe.videoStreams, hasLength(2));
      expect(probe.audioStreams, hasLength(1));
      expect(probe.subtitleStreams, hasLength(1));
      expect(probe.hasVideo, isTrue);
      expect(probe.hasAudio, isTrue);
      expect(probe.hasSubtitles, isTrue);
      expect(probe.hasCoverArt, isTrue);
      expect(probe.coverStream?.codecName, 'mjpeg');
      expect(probe.coverStream?.attachedPic, isTrue);
      final video = probe.videoStream!;
      expect(video.index, 0);
      expect(video.codecName, 'h264');
      expect(video.width, 160);
      expect(video.height, 120);
      expect(video.fps, closeTo(10, 0.001));
      expect(video.language, 'rus');
      expect(video.disposition['default'], 1);
      final audio = probe.audioStream!;
      expect(audio.codecName, 'aac');
      expect(audio.channels, 1);
      expect(audio.sampleRate, 44100);
      expect(audio.language, 'eng');
      expect(audio.fps, isNull);
      expect(probe.chapters, hasLength(1));
      expect(probe.chapters.first.title, 'Вступление');
      expect(probe.chapters.first.start, const Duration(milliseconds: 0));
      expect(probe.chapters.first.end, const Duration(milliseconds: 750));
      expect(() => jsonEncode(probe.toJson()), returnsNormally);
      final encoded = jsonEncode(probe.toJson());
      expect(encoded, contains('attached_pic'));
    });

    test('устойчив к отсутствующим полям и подставляет размер файла', () {
      final probe = parseFfprobeJson(
        '{"format":{"format_name":"wav"},"streams":[{"codec_type":"audio"}]}',
        fallbackSizeBytes: 1234,
      );
      expect(probe.formatName, 'wav');
      expect(probe.duration, isNull);
      expect(probe.sizeBytes, 1234);
      expect(probe.bitRate, isNull);
      expect(probe.hasAudio, isTrue);
      expect(probe.audioStream?.codecName, 'unknown');
      expect(probe.audioStream?.channels, isNull);
      expect(probe.audioStream?.fps, isNull);
      expect(probe.hasVideo, isFalse);
      expect(probe.chapters, isEmpty);
      expect(probe.tags, isEmpty);
    });

    test('берёт длительность из потока, если формат её не содержит', () {
      final probe = parseFfprobeJson(
        '{"format":{"format_name":"mpegts"},"streams":['
        '{"codec_type":"audio","duration":"2.250000","codec_name":"mp2"}]}',
      );
      expect(probe.duration, const Duration(milliseconds: 2250));
      expect(probe.audioStream?.duration, const Duration(milliseconds: 2250));
    });

    test('некорректный JSON и пустая структура отклоняются', () {
      expect(
        () => parseFfprobeJson('{not json'),
        throwsA(isA<MediaProbeException>()),
      );
      expect(() => parseFfprobeJson('[]'), throwsA(isA<MediaProbeException>()));
      expect(() => parseFfprobeJson('{}'), throwsA(isA<MediaProbeException>()));
    });

    test('пакетная дробь fps и «0/0» обрабатываются корректно', () {
      final probe = parseFfprobeJson(
        '{"format":{"format_name":"mp4","duration":"N/A"},"streams":['
        '{"codec_type":"video","avg_frame_rate":"0/0","r_frame_rate":"30000/1001"},'
        '{"codec_type":"audio","avg_frame_rate":"0/0","r_frame_rate":"0/0"}'
        ']}',
      );
      expect(probe.videoStream?.fps, closeTo(29.97, 0.01));
      expect(probe.audioStream?.fps, isNull);
      expect(probe.duration, isNull);
    });
  });

  group('MediaTargetSpec и нормализация кодеков', () {
    test('распознаёт псевдо-цели h264/h265/av1 и 3cx.wav', () {
      final h265 = MediaTargetSpec.parse(File('/tmp/movie.h265.mkv'));
      expect(h265.extension, 'mkv');
      expect(h265.pseudoCodec, 'h265');
      expect(h265.isVideoContainer, isTrue);

      final h264 = MediaTargetSpec.parse(File('/tmp/h264.mp4'));
      expect(h264.pseudoCodec, 'h264');
      expect(h264.supportsFastStart, isTrue);

      final av1 = MediaTargetSpec.parse(File('/tmp/movie.av1.mp4'));
      expect(av1.pseudoCodec, 'av1');

      final threeCx = MediaTargetSpec.parse(File('/tmp/voice.3cx.wav'));
      expect(threeCx.is3cx, isTrue);
      expect(threeCx.extension, 'wav');
      expect(threeCx.isNoCoverAudio, isTrue);

      final m4a = MediaTargetSpec.parse(File('/tmp/song.m4a'));
      expect(m4a.supportsAttachedCover, isTrue);
      expect(m4a.isAudioContainer, isTrue);
      expect(m4a.supportsFastStart, isTrue);

      final wav = MediaTargetSpec.parse(File('/tmp/song.wav'));
      expect(wav.isNoCoverAudio, isTrue);
      expect(wav.supportsAttachedCover, isFalse);
    });

    test('h266/h266.mkv и алиасы H.266/VVC нормализуются в libvvenc', () {
      final mp4 = MediaTargetSpec.parse(File('/tmp/movie.h266.mp4'));
      expect(mp4.extension, 'mp4');
      expect(mp4.pseudoCodec, 'h266');
      expect(mp4.isVideoContainer, isTrue);
      expect(mp4.supportsFastStart, isTrue);

      final mkv = MediaTargetSpec.parse(File('/tmp/h266.mkv'));
      expect(mkv.extension, 'mkv');
      expect(mkv.pseudoCodec, 'h266');
      expect(mkv.isVideoContainer, isTrue);
      expect(mkv.supportsFastStart, isFalse);

      expect(kH266CodecName, 'libvvenc');
      expect(normalizeVideoCodec('h266'), 'libvvenc');
      expect(normalizeVideoCodec('H266'), 'libvvenc');
      expect(normalizeVideoCodec('vvc'), 'libvvenc');
      expect(normalizeVideoCodec('libvvenc'), 'libvvenc');
      expect(normalizeVideoCodec('libx266'), 'libvvenc');
    });

    test('пустое расширение отклоняется', () {
      expect(
        () => MediaTargetSpec.parse(File('/tmp/out')),
        throwsA(isA<EngineException>()),
      );
    });

    test('нормализация алиасов кодеков', () {
      expect(normalizeVideoCodec('h264'), 'libx264');
      expect(normalizeVideoCodec('avc'), 'libx264');
      expect(normalizeVideoCodec('hevc'), 'libx265');
      expect(normalizeVideoCodec('av1'), 'libaom-av1');
      expect(normalizeVideoCodec('vp9'), 'libvpx-vp9');
      expect(
        () => normalizeVideoCodec('copy'),
        throwsA(isA<EngineException>()),
      );
      expect(normalizeAudioCodec('mp3'), 'libmp3lame');
      expect(normalizeAudioCodec('vorbis'), 'libvorbis');
      expect(normalizeAudioCodec('opus'), 'libopus');
      expect(normalizeAudioCodec('pcm'), 'pcm_s16le');
      expect(
        () => normalizeAudioCodec('copy'),
        throwsA(isA<EngineException>()),
      );
      expect(defaultVideoCodecForExtension('webm'), 'libvpx-vp9');
      expect(defaultVideoCodecForExtension('mp4'), 'libx264');
      expect(defaultAudioCodecForExtension('mp3'), 'libmp3lame');
      expect(defaultAudioCodecForExtension('webm'), 'libopus');
      expect(defaultAudioCodecForExtension('wav'), 'pcm_s16le');
      expect(isLosslessAudioCodec('flac'), isTrue);
      expect(isLosslessAudioCodec('aac'), isFalse);
    });

    test('новые контейнеры и аудиоформаты распознаются и имеют кодеки', () {
      expect(
        kMediaAudioContainers,
        containsAll(<String>['aiff', 'aif', 'oga', 'wma', 'amr']),
      );
      expect(defaultVideoCodecForExtension('ogv'), 'libtheora');
      expect(defaultAudioCodecForExtension('aiff'), 'pcm_s16be');
      expect(defaultAudioCodecForExtension('aif'), 'pcm_s16be');
      expect(defaultAudioCodecForExtension('oga'), 'libvorbis');
      expect(defaultAudioCodecForExtension('wma'), 'wmav2');
      expect(defaultAudioCodecForExtension('amr'), 'libopencore_amrnb');
      expect(defaultAudioCodecForExtension('mpg'), 'libmp3lame');
      expect(defaultAudioCodecForExtension('mpeg'), 'libmp3lame');
      expect(isLosslessAudioCodec('pcm_s16be'), isTrue);
      for (final ext in <String>[
        'wmv',
        'flv',
        'ts',
        'mts',
        'm2ts',
        '3gp',
        '3g2',
        'mpg',
        'mpeg',
        'ogv',
        'm4v',
      ]) {
        final spec = MediaTargetSpec.parse(File('/tmp/out.$ext'));
        expect(spec.isVideoContainer, isTrue, reason: ext);
        expect(spec.isKnown, isTrue, reason: ext);
      }
      for (final ext in <String>['aiff', 'aif', 'oga', 'wma', 'amr']) {
        final spec = MediaTargetSpec.parse(File('/tmp/out.$ext'));
        expect(spec.isAudioContainer, isTrue, reason: ext);
        expect(spec.isKnown, isTrue, reason: ext);
      }
      final pseudo = MediaTargetSpec.parse(File('/tmp/out.h266.mkv'));
      expect(pseudo.pseudoCodec, 'h266');
      final threeCx = MediaTargetSpec.parse(File('/tmp/voice.3cx.wav'));
      expect(threeCx.is3cx, isTrue);
    });
  });

  group('buildFfprobeArgs', () {
    test('содержит json, format, streams, chapters и путь файла', () {
      final args = buildFfprobeArgs(File(r'C:\media\sample.mp4'));
      expect(
        args,
        containsAllInOrder(<String>[
          '-v',
          'error',
          '-print_format',
          'json',
          '-show_format',
          '-show_streams',
          '-show_chapters',
        ]),
      );
      expect(args.last, r'C:\media\sample.mp4');
    });
  });

  group('buildConvertArgs', () {
    final source = File(r'C:\media\in.mp4');

    test('видео mp4: кодеки, CRF, пресет, масштаб, faststart, фрагмент', () {
      final args = buildConvertArgs(
        probe: _probe(),
        source: source,
        outputPath: r'C:\out\out.mp4',
        target: MediaTargetSpec.parse(File(r'C:\out\out.mp4')),
        videoCodec: 'h264',
        audioCodec: 'aac',
        crf: 23,
        preset: 'veryfast',
        audioBitrateKbps: 128,
        width: 320,
        height: 240,
        start: const Duration(milliseconds: 500),
        duration: const Duration(milliseconds: 1500),
      );
      expect(
        args,
        containsAllInOrder(<String>[
          '-ss',
          '0.500',
          '-i',
          source.path,
          '-t',
          '1.500',
        ]),
      );
      expect(
        args,
        containsAllInOrder(<String>[
          '-c:v',
          'libx264',
          '-preset',
          'veryfast',
          '-crf',
          '23',
        ]),
      );
      expect(args, containsAllInOrder(<String>['-c:a', 'aac', '-b:a', '128k']));
      expect(args, containsAllInOrder(<String>['-vf', 'scale=320:240']));
      expect(args, containsAllInOrder(<String>['-movflags', '+faststart']));
      expect(args.last, r'C:\out\out.mp4');
    });

    test('псевдо-цели h265.mkv и av1.mp4 выбирают кодеки', () {
      final h265 = buildConvertArgs(
        probe: _probe(),
        source: source,
        outputPath: r'C:\out\movie.h265.mkv',
        target: MediaTargetSpec.parse(File(r'C:\out\movie.h265.mkv')),
        audioCodec: 'aac',
      );
      expect(h265, containsAllInOrder(<String>['-c:v', 'libx265']));
      expect(h265, isNot(contains('-movflags')));

      final av1 = buildConvertArgs(
        probe: _probe(),
        source: source,
        outputPath: r'C:\out\movie.av1.mp4',
        target: MediaTargetSpec.parse(File(r'C:\out\movie.av1.mp4')),
        audioCodec: 'aac',
      );
      expect(av1, containsAllInOrder(<String>['-c:v', 'libaom-av1']));
      expect(av1, containsAllInOrder(<String>['-movflags', '+faststart']));
    });

    test('h266.mp4/h266.mkv: libvvenc, yuv420p10le, пресет и -qp', () {
      final mp4 = buildConvertArgs(
        probe: _probe(),
        source: source,
        outputPath: r'C:\out\movie.h266.mp4',
        target: MediaTargetSpec.parse(File(r'C:\out\movie.h266.mp4')),
        preset: 'faster',
        crf: 30,
        audioCodec: 'aac',
        audioBitrateKbps: 64,
      );
      expect(
        mp4,
        containsAllInOrder(<String>[
          '-c:v',
          'libvvenc',
          '-pix_fmt',
          'yuv420p10le',
          '-preset',
          'faster',
          '-qp',
          '30',
        ]),
      );
      expect(mp4, isNot(contains('-crf')));
      expect(mp4, containsAllInOrder(<String>['-c:a', 'aac', '-b:a', '64k']));
      expect(mp4, containsAllInOrder(<String>['-movflags', '+faststart']));

      final mkv = buildConvertArgs(
        probe: _probe(),
        source: source,
        outputPath: r'C:\out\movie.h266.mkv',
        target: MediaTargetSpec.parse(File(r'C:\out\movie.h266.mkv')),
        videoCodec: 'h266',
        preset: '2',
        crf: 63,
        audioCodec: 'aac',
      );
      expect(
        mkv,
        containsAllInOrder(<String>[
          '-c:v',
          'libvvenc',
          '-pix_fmt',
          'yuv420p10le',
          '-preset',
          'medium',
          '-qp',
          '63',
        ]),
      );
      expect(mkv, isNot(contains('-crf')));
      expect(mkv, isNot(contains('-movflags')));

      final defaults = buildConvertArgs(
        probe: _probe(),
        source: source,
        outputPath: r'C:\out\default.h266.mp4',
        target: MediaTargetSpec.parse(File(r'C:\out\default.h266.mp4')),
        videoCodec: 'libvvenc',
      );
      expect(
        defaults,
        containsAllInOrder(<String>[
          '-c:v',
          'libvvenc',
          '-pix_fmt',
          'yuv420p10le',
        ]),
      );
      expect(defaults, isNot(contains('-preset')));
      expect(defaults, isNot(contains('-qp')));
      expect(defaults, isNot(contains('-crf')));

      expect(
        () => buildConvertArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\bad.h266.mp4',
          target: MediaTargetSpec.parse(File(r'C:\out\bad.h266.mp4')),
          preset: 'veryfast',
        ),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => buildConvertArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\bad.h266.mp4',
          target: MediaTargetSpec.parse(File(r'C:\out\bad.h266.mp4')),
          crf: 64,
        ),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => buildConvertArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\bad.h266.mp4',
          target: MediaTargetSpec.parse(File(r'C:\out\bad.h266.mp4')),
          videoCodec: 'h264',
        ),
        throwsA(isA<EngineException>()),
      );

      final h264 = buildConvertArgs(
        probe: _probe(),
        source: source,
        outputPath: r'C:\out\out.mp4',
        target: MediaTargetSpec.parse(File(r'C:\out\out.mp4')),
        videoCodec: 'h264',
        preset: 'veryfast',
        crf: 23,
      );
      expect(
        h264,
        containsAllInOrder(<String>[
          '-c:v',
          'libx264',
          '-preset',
          'veryfast',
          '-crf',
          '23',
        ]),
      );
      expect(h264, isNot(contains('-pix_fmt')));
      expect(h264, isNot(contains('-qp')));
    });

    test('конфликт кодека из имени файла и videoCodec', () {
      expect(
        () => buildConvertArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\movie.h265.mp4',
          target: MediaTargetSpec.parse(File(r'C:\out\movie.h265.mp4')),
          videoCodec: 'h264',
        ),
        throwsA(isA<EngineException>()),
      );
    });

    test('copyVideo / copyAudio и конфликты параметров', () {
      final copy = buildConvertArgs(
        probe: _probe(),
        source: source,
        outputPath: r'C:\out\copy.mp4',
        target: MediaTargetSpec.parse(File(r'C:\out\copy.mp4')),
        copyVideo: true,
        copyAudio: true,
      );
      expect(copy, containsAllInOrder(<String>['-c:v', 'copy']));
      expect(copy, containsAllInOrder(<String>['-c:a', 'copy']));
      expect(copy, isNot(contains('-crf')));
      expect(
        () => buildConvertArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\x.mp4',
          target: MediaTargetSpec.parse(File(r'C:\out\x.mp4')),
          copyVideo: true,
          crf: 20,
        ),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => buildConvertArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\x.mp4',
          target: MediaTargetSpec.parse(File(r'C:\out\x.mp4')),
          copyVideo: true,
          preset: 'fast',
        ),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => buildConvertArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\x.mp4',
          target: MediaTargetSpec.parse(File(r'C:\out\x.mp4')),
          copyVideo: true,
          videoCodec: 'h264',
        ),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => buildConvertArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\x.mp4',
          target: MediaTargetSpec.parse(File(r'C:\out\x.mp4')),
          copyAudio: true,
          audioCodec: 'aac',
        ),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => buildConvertArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\x.mp4',
          target: MediaTargetSpec.parse(File(r'C:\out\x.mp4')),
          copyAudio: true,
          audioBitrateKbps: 128,
        ),
        throwsA(isA<EngineException>()),
      );
    });

    test('аудио-цели с обложкой: рецепт ConvertX (map 0:a + attached_pic)', () {
      final args = buildConvertArgs(
        probe: _probe(video: false, audio: true, cover: true),
        source: File(r'C:\media\song.mp3'),
        outputPath: r'C:\out\song.m4a',
        target: MediaTargetSpec.parse(File(r'C:\out\song.m4a')),
        audioCodec: 'aac',
        audioBitrateKbps: 64,
      );
      expect(
        args,
        containsAllInOrder(<String>[
          '-map',
          '0:a',
          '-map',
          '0:v:disp:attached_pic?',
          '-c:v',
          'copy',
          '-disposition:v',
          'attached_pic',
        ]),
      );
      expect(args, containsAllInOrder(<String>['-c:a', 'aac', '-b:a', '64k']));
      expect(args, containsAllInOrder(<String>['-movflags', '+faststart']));
      expect(args, isNot(contains('-vn')));
    });

    test('аудио-цель mp3 без обложки не добавляет video map', () {
      final args = buildConvertArgs(
        probe: _probe(),
        source: source,
        outputPath: r'C:\out\song.mp3',
        target: MediaTargetSpec.parse(File(r'C:\out\song.mp3')),
      );
      expect(args, containsAllInOrder(<String>['-map', '0:a']));
      expect(args, isNot(contains('0:v:disp:attached_pic?')));
      expect(args, containsAllInOrder(<String>['-c:a', 'libmp3lame']));
    });

    test('аудио-цели wav/aac получают -vn и кодек по умолчанию', () {
      final wav = buildConvertArgs(
        probe: _probe(),
        source: source,
        outputPath: r'C:\out\sound.wav',
        target: MediaTargetSpec.parse(File(r'C:\out\sound.wav')),
      );
      expect(wav, contains('-vn'));
      expect(wav, containsAllInOrder(<String>['-c:a', 'pcm_s16le']));
      expect(wav, isNot(contains('0:v:disp:attached_pic?')));

      final aac = buildConvertArgs(
        probe: _probe(cover: true),
        source: File(r'C:\media\song.m4a'),
        outputPath: r'C:\out\sound.aac',
        target: MediaTargetSpec.parse(File(r'C:\out\sound.aac')),
      );
      expect(aac, contains('-vn'));
      expect(aac, containsAllInOrder(<String>['-c:a', 'aac']));
      expect(aac, isNot(contains('0:v:disp:attached_pic?')));
    });

    test('пресет 3cx.wav: mono 8 кГц pcm_s16le и запреты', () {
      final args = buildConvertArgs(
        probe: _probe(),
        source: source,
        outputPath: r'C:\out\voice.3cx.wav',
        target: MediaTargetSpec.parse(File(r'C:\out\voice.3cx.wav')),
      );
      expect(
        args,
        containsAllInOrder(<String>[
          '-vn',
          '-ac',
          '1',
          '-ar',
          '8000',
          '-c:a',
          'pcm_s16le',
        ]),
      );
      expect(
        () => buildConvertArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\voice.3cx.wav',
          target: MediaTargetSpec.parse(File(r'C:\out\voice.3cx.wav')),
          audioCodec: 'aac',
        ),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => buildConvertArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\voice.3cx.wav',
          target: MediaTargetSpec.parse(File(r'C:\out\voice.3cx.wav')),
          copyAudio: true,
        ),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => buildConvertArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\voice.3cx.wav',
          target: MediaTargetSpec.parse(File(r'C:\out\voice.3cx.wav')),
          audioBitrateKbps: 64,
        ),
        throwsA(isA<EngineException>()),
      );
    });

    test('ico: фильтр ограничения 256x256 из ConvertX', () {
      final args = buildConvertArgs(
        probe: _probe(),
        source: source,
        outputPath: r'C:\out\favicon.ico',
        target: MediaTargetSpec.parse(File(r'C:\out\favicon.ico')),
        width: 64,
        height: 64,
      );
      expect(args, containsAllInOrder(<String>['-filter:v', kFfmpegIcoFilter]));
      expect(args, containsAllInOrder(<String>['-frames:v', '1', '-an']));
      expect(args, isNot(contains('-vf')));
      expect(args.last, r'C:\out\favicon.ico');
    });

    test('изображение из аудио с обложкой использует attached_pic', () {
      final args = buildConvertArgs(
        probe: _probe(video: false, audio: true, cover: true),
        source: File(r'C:\media\song.mp3'),
        outputPath: r'C:\out\cover.jpg',
        target: MediaTargetSpec.parse(File(r'C:\out\cover.jpg')),
      );
      expect(
        args,
        containsAllInOrder(<String>[
          '-map',
          '0:v:disp:attached_pic?',
          '-frames:v',
          '1',
          '-an',
        ]),
      );
      expect(
        () => buildConvertArgs(
          probe: _probe(video: false, audio: true, cover: false),
          source: File(r'C:\media\song.wav'),
          outputPath: r'C:\out\cover.jpg',
          target: MediaTargetSpec.parse(File(r'C:\out\cover.jpg')),
        ),
        throwsA(isA<EngineException>()),
      );
    });

    test('новые контейнеры: кодеки по умолчанию, AMR и ошибки', () {
      final wma = buildConvertArgs(
        probe: _probe(video: false),
        source: source,
        outputPath: r'C:\out\song.wma',
        target: MediaTargetSpec.parse(File(r'C:\out\song.wma')),
        audioBitrateKbps: 128,
      );
      expect(
        wma,
        containsAllInOrder(<String>['-vn', '-c:a', 'wmav2', '-b:a', '128k']),
      );

      final aiff = buildConvertArgs(
        probe: _probe(video: false),
        source: source,
        outputPath: r'C:\out\song.aiff',
        target: MediaTargetSpec.parse(File(r'C:\out\song.aiff')),
      );
      expect(aiff, containsAllInOrder(<String>['-vn', '-c:a', 'pcm_s16be']));
      expect(aiff, isNot(contains('-b:a')));

      final oga = buildConvertArgs(
        probe: _probe(video: false),
        source: source,
        outputPath: r'C:\out\song.oga',
        target: MediaTargetSpec.parse(File(r'C:\out\song.oga')),
      );
      expect(oga, containsAllInOrder(<String>['-c:a', 'libvorbis']));

      final amr = buildConvertArgs(
        probe: _probe(video: false),
        source: source,
        outputPath: r'C:\out\voice.amr',
        target: MediaTargetSpec.parse(File(r'C:\out\voice.amr')),
        audioBitrateKbps: 12,
      );
      expect(
        amr,
        containsAllInOrder(<String>[
          '-vn',
          '-ac',
          '1',
          '-ar',
          '8000',
          '-c:a',
          'libopencore_amrnb',
          '-b:a',
          '12k',
        ]),
      );
      expect(
        () => buildConvertArgs(
          probe: _probe(video: false),
          source: source,
          outputPath: r'C:\out\voice.amr',
          target: MediaTargetSpec.parse(File(r'C:\out\voice.amr')),
          copyAudio: true,
        ),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => buildConvertArgs(
          probe: _probe(video: false),
          source: source,
          outputPath: r'C:\out\voice.amr',
          target: MediaTargetSpec.parse(File(r'C:\out\voice.amr')),
          audioCodec: 'aac',
        ),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => buildConvertArgs(
          probe: _probe(video: false),
          source: source,
          outputPath: r'C:\out\voice.amr',
          target: MediaTargetSpec.parse(File(r'C:\out\voice.amr')),
          audioBitrateKbps: 128,
        ),
        throwsA(isA<EngineException>()),
      );

      final ogv = buildConvertArgs(
        probe: _probe(),
        source: source,
        outputPath: r'C:\out\clip.ogv',
        target: MediaTargetSpec.parse(File(r'C:\out\clip.ogv')),
      );
      expect(
        ogv,
        containsAllInOrder(<String>['-c:v', 'libtheora', '-c:a', 'libvorbis']),
      );

      final mpg = buildConvertArgs(
        probe: _probe(),
        source: source,
        outputPath: r'C:\out\clip.mpg',
        target: MediaTargetSpec.parse(File(r'C:\out\clip.mpg')),
      );
      expect(
        mpg,
        containsAllInOrder(<String>['-c:v', 'libx264', '-c:a', 'libmp3lame']),
      );

      final m2ts = buildConvertArgs(
        probe: _probe(),
        source: source,
        outputPath: r'C:\out\clip.m2ts',
        target: MediaTargetSpec.parse(File(r'C:\out\clip.m2ts')),
      );
      expect(m2ts, containsAllInOrder(<String>['-c:v', 'libx264']));
      expect(m2ts, containsAllInOrder(<String>['-c:a', 'aac']));
      expect(m2ts, isNot(contains('-movflags')));
    });

    test('масштабирование только по одной стороне', () {
      final widthOnly = buildConvertArgs(
        probe: _probe(),
        source: source,
        outputPath: r'C:\out\a.mp4',
        target: MediaTargetSpec.parse(File(r'C:\out\a.mp4')),
        width: 320,
      );
      expect(widthOnly, containsAllInOrder(<String>['-vf', 'scale=320:-2']));
      final heightOnly = buildConvertArgs(
        probe: _probe(),
        source: source,
        outputPath: r'C:\out\b.mp4',
        target: MediaTargetSpec.parse(File(r'C:\out\b.mp4')),
        height: 240,
      );
      expect(heightOnly, containsAllInOrder(<String>['-vf', 'scale=-2:240']));
    });

    test('валидация параметров конвертации', () {
      final target = MediaTargetSpec.parse(File(r'C:\out\x.mp4'));
      expect(
        () => buildConvertArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\x.mp4',
          target: target,
          crf: 52,
        ),
        throwsA(isA<EngineException>()),
      );
      final av1 = buildConvertArgs(
        probe: _probe(),
        source: source,
        outputPath: r'C:\out\x.mp4',
        target: MediaTargetSpec.parse(File(r'C:\out\x.av1.mp4')),
        crf: 60,
      );
      expect(
        av1,
        containsAllInOrder(<String>['-c:v', 'libaom-av1', '-crf', '60']),
      );
      expect(
        () => buildConvertArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\x.mp4',
          target: target,
          preset: 'turbo',
        ),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => buildConvertArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\x.mp4',
          target: target,
          width: 0,
        ),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => buildConvertArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\x.mp4',
          target: target,
          start: const Duration(seconds: -1),
        ),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => buildConvertArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\x.mp4',
          target: target,
          duration: Duration.zero,
        ),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => buildConvertArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\x.mp4',
          target: target,
          audioBitrateKbps: 4,
        ),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => buildConvertArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\x.xyz',
          target: MediaTargetSpec.parse(File(r'C:\out\x.xyz')),
        ),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => buildConvertArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\x.mp3',
          target: MediaTargetSpec.parse(File(r'C:\out\x.mp3')),
          videoCodec: 'h264',
        ),
        throwsA(isA<EngineException>()),
      );
      final noFastStart = buildConvertArgs(
        probe: _probe(),
        source: source,
        outputPath: r'C:\out\x.mp4',
        target: target,
        fastStart: false,
      );
      expect(noFastStart, isNot(contains('-movflags')));
    });

    test('frameRate (-r) и sampleRate (-ar): формат, аудио и видео', () {
      final video = buildConvertArgs(
        probe: _probe(),
        source: source,
        outputPath: r'C:\out\fps.mp4',
        target: MediaTargetSpec.parse(File(r'C:\out\fps.mp4')),
        frameRate: 29.97,
        sampleRate: 48000,
      );
      expect(video, containsAllInOrder(<String>['-r', '29.97']));
      expect(video, containsAllInOrder(<String>['-ar', '48000']));

      final integerFps = buildConvertArgs(
        probe: _probe(),
        source: source,
        outputPath: r'C:\out\fps24.mp4',
        target: MediaTargetSpec.parse(File(r'C:\out\fps24.mp4')),
        frameRate: 24,
      );
      expect(integerFps, containsAllInOrder(<String>['-r', '24']));
      expect(integerFps, isNot(contains('24.0')));

      final audio = buildConvertArgs(
        probe: _probe(video: false),
        source: File(r'C:\media\song.mp3'),
        outputPath: r'C:\out\song.mp3',
        target: MediaTargetSpec.parse(File(r'C:\out\song.mp3')),
        sampleRate: 44100,
      );
      expect(audio, containsAllInOrder(<String>['-c:a', 'libmp3lame']));
      expect(audio, containsAllInOrder(<String>['-ar', '44100']));

      final withCover = buildConvertArgs(
        probe: _probe(video: false, cover: true),
        source: File(r'C:\media\song.mp3'),
        outputPath: r'C:\out\song.m4a',
        target: MediaTargetSpec.parse(File(r'C:\out\song.m4a')),
        sampleRate: 22050,
        audioCodec: 'aac',
      );
      expect(withCover, containsAllInOrder(<String>['-ar', '22050']));
      expect(withCover, containsAllInOrder(<String>['-c:a', 'aac']));

      // AMR и 3cx.wav: фиксированные 8000 Гц.
      final amr = buildConvertArgs(
        probe: _probe(video: false),
        source: source,
        outputPath: r'C:\out\voice.amr',
        target: MediaTargetSpec.parse(File(r'C:\out\voice.amr')),
        sampleRate: 8000,
      );
      expect(amr.where((arg) => arg == '-ar').length, 1);
      expect(amr, containsAllInOrder(<String>['-ar', '8000']));
      final threeCx = buildConvertArgs(
        probe: _probe(video: false),
        source: source,
        outputPath: r'C:\out\voice.3cx.wav',
        target: MediaTargetSpec.parse(File(r'C:\out\voice.3cx.wav')),
        sampleRate: 8000,
      );
      expect(threeCx.where((arg) => arg == '-ar').length, 1);
      expect(threeCx, containsAllInOrder(<String>['-ar', '8000']));

      final target = MediaTargetSpec.parse(File(r'C:\out\x.mp4'));
      EngineException expectInvalid(void Function() action) {
        try {
          action();
        } on EngineException catch (error) {
          return error;
        }
        fail('Ожидалось EngineException');
      }

      expectInvalid(
        () => buildConvertArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\x.mp4',
          target: target,
          frameRate: 0.5,
        ),
      );
      expectInvalid(
        () => buildConvertArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\x.mp4',
          target: target,
          frameRate: 241,
        ),
      );
      expectInvalid(
        () => buildConvertArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\x.mp4',
          target: target,
          sampleRate: 7999,
        ),
      );
      expectInvalid(
        () => buildConvertArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\x.mp4',
          target: target,
          sampleRate: 192001,
        ),
      );
      expectInvalid(
        () => buildConvertArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\x.mp3',
          target: MediaTargetSpec.parse(File(r'C:\out\x.mp3')),
          frameRate: 24,
        ),
      );
      expectInvalid(
        () => buildConvertArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\x.jpg',
          target: MediaTargetSpec.parse(File(r'C:\out\x.jpg')),
          frameRate: 24,
        ),
      );
      expectInvalid(
        () => buildConvertArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\x.jpg',
          target: MediaTargetSpec.parse(File(r'C:\out\x.jpg')),
          sampleRate: 44100,
        ),
      );
      expectInvalid(
        () => buildConvertArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\x.mp4',
          target: target,
          copyVideo: true,
          frameRate: 24,
        ),
      );
      expectInvalid(
        () => buildConvertArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\x.mp4',
          target: target,
          copyAudio: true,
          sampleRate: 44100,
        ),
      );
      expectInvalid(
        () => buildConvertArgs(
          probe: _probe(video: true, audio: false),
          source: source,
          outputPath: r'C:\out\x.mp4',
          target: target,
          sampleRate: 44100,
        ),
      );
      expectInvalid(
        () => buildConvertArgs(
          probe: _probe(video: false, audio: true),
          source: source,
          outputPath: r'C:\out\x.mp4',
          target: target,
          frameRate: 24,
        ),
      );
      expectInvalid(
        () => buildConvertArgs(
          probe: _probe(video: false),
          source: source,
          outputPath: r'C:\out\x.amr',
          target: MediaTargetSpec.parse(File(r'C:\out\x.amr')),
          sampleRate: 44100,
        ),
      );
      expectInvalid(
        () => buildConvertArgs(
          probe: _probe(video: false),
          source: source,
          outputPath: r'C:\out\x.3cx.wav',
          target: MediaTargetSpec.parse(File(r'C:\out\x.3cx.wav')),
          sampleRate: 44100,
        ),
      );
    });
  });

  group('buildExtractAudioArgs', () {
    final source = File(r'C:\media\in.mp4');

    test('mp3 с битрейтом и map 0:a:0', () {
      final args = buildExtractAudioArgs(
        probe: _probe(),
        source: source,
        outputPath: r'C:\out\audio.mp3',
        target: MediaTargetSpec.parse(File(r'C:\out\audio.mp3')),
        codec: 'mp3',
        bitrateKbps: 192,
      );
      expect(
        args,
        containsAllInOrder(<String>[
          '-map',
          '0:a:0',
          '-c:a',
          'libmp3lame',
          '-b:a',
          '192k',
        ]),
      );
      expect(args, contains('-vn'));
      expect(args.last, r'C:\out\audio.mp3');
    });

    test('копирование потока и конфликты', () {
      final args = buildExtractAudioArgs(
        probe: _probe(),
        source: source,
        outputPath: r'C:\out\audio.m4a',
        target: MediaTargetSpec.parse(File(r'C:\out\audio.m4a')),
        copy: true,
      );
      expect(
        args,
        containsAllInOrder(<String>['-vn', '-map', '0:a:0', '-c:a', 'copy']),
      );
      expect(
        () => buildExtractAudioArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\audio.m4a',
          target: MediaTargetSpec.parse(File(r'C:\out\audio.m4a')),
          copy: true,
          codec: 'aac',
        ),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => buildExtractAudioArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\audio.mp4',
          target: MediaTargetSpec.parse(File(r'C:\out\audio.mp4')),
        ),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => buildExtractAudioArgs(
          probe: _probe(audio: false),
          source: source,
          outputPath: r'C:\out\audio.mp3',
          target: MediaTargetSpec.parse(File(r'C:\out\audio.mp3')),
        ),
        throwsA(isA<EngineException>()),
      );
    });

    test('обложка и faststart для m4a; 3cx.wav пресет', () {
      final args = buildExtractAudioArgs(
        probe: _probe(video: false, audio: true, cover: true),
        source: File(r'C:\media\song.mp3'),
        outputPath: r'C:\out\song.m4a',
        target: MediaTargetSpec.parse(File(r'C:\out\song.m4a')),
        bitrateKbps: 128,
      );
      expect(
        args,
        containsAllInOrder(<String>[
          '-map',
          '0:a:0',
          '-map',
          '0:v:disp:attached_pic?',
          '-c:v',
          'copy',
          '-disposition:v',
          'attached_pic',
        ]),
      );
      expect(args, containsAllInOrder(<String>['-c:a', 'aac', '-b:a', '128k']));
      expect(args, containsAllInOrder(<String>['-movflags', '+faststart']));

      final threeCx = buildExtractAudioArgs(
        probe: _probe(),
        source: source,
        outputPath: r'C:\out\voice.3cx.wav',
        target: MediaTargetSpec.parse(File(r'C:\out\voice.3cx.wav')),
      );
      expect(
        threeCx,
        containsAllInOrder(<String>[
          '-vn',
          '-ac',
          '1',
          '-ar',
          '8000',
          '-c:a',
          'pcm_s16le',
        ]),
      );
    });
  });

  group('buildTrimArgs / buildTrimReencodeArgs', () {
    final source = File(r'C:\media\in.mp4');

    test('stream copy: -ss/-t, -c copy, avoid_negative_ts и faststart', () {
      final args = buildTrimArgs(
        source: source,
        outputPath: r'C:\out\trim.mp4',
        target: MediaTargetSpec.parse(File(r'C:\out\trim.mp4')),
        start: const Duration(milliseconds: 500),
        duration: const Duration(milliseconds: 1000),
      );
      expect(
        args,
        containsAllInOrder(<String>[
          '-ss',
          '0.500',
          '-i',
          source.path,
          '-t',
          '1.000',
          '-c',
          'copy',
          '-avoid_negative_ts',
          'make_zero',
        ]),
      );
      expect(args, containsAllInOrder(<String>['-movflags', '+faststart']));
      expect(args.last, r'C:\out\trim.mp4');
    });

    test('stream copy в аудио добавляет -vn', () {
      final args = buildTrimArgs(
        source: File(r'C:\media\in.mp3'),
        outputPath: r'C:\out\trim.mp3',
        target: MediaTargetSpec.parse(File(r'C:\out\trim.mp3')),
        start: Duration.zero,
        duration: const Duration(seconds: 1),
      );
      expect(args, contains('-vn'));
      expect(args, isNot(contains('-movflags')));
    });

    test('перекодирование: libx264/aac по умолчанию и выбор кодеков', () {
      final args = buildTrimReencodeArgs(
        probe: _probe(),
        source: source,
        outputPath: r'C:\out\trim.mp4',
        target: MediaTargetSpec.parse(File(r'C:\out\trim.mp4')),
        start: const Duration(milliseconds: 250),
        duration: const Duration(milliseconds: 750),
      );
      expect(
        args,
        containsAllInOrder(<String>[
          '-c:v',
          'libx264',
          '-preset',
          'veryfast',
          '-crf',
          '23',
        ]),
      );
      expect(args, containsAllInOrder(<String>['-c:a', 'aac', '-b:a', '192k']));
      expect(args, isNot(contains('-c')));
      expect(args, containsAllInOrder(<String>['-movflags', '+faststart']));

      final custom = buildTrimReencodeArgs(
        probe: _probe(),
        source: source,
        outputPath: r'C:\out\trim.mp4',
        target: MediaTargetSpec.parse(File(r'C:\out\trim.mp4')),
        start: Duration.zero,
        duration: const Duration(seconds: 1),
        videoCodec: 'h265',
        audioCodec: 'mp3',
      );
      expect(custom, containsAllInOrder(<String>['-c:v', 'libx265']));
      expect(custom, containsAllInOrder(<String>['-c:a', 'libmp3lame']));

      final vvc = buildTrimReencodeArgs(
        probe: _probe(),
        source: source,
        outputPath: r'C:\out\trim.h266.mkv',
        target: MediaTargetSpec.parse(File(r'C:\out\trim.h266.mkv')),
        start: Duration.zero,
        duration: const Duration(seconds: 1),
      );
      expect(
        vvc,
        containsAllInOrder(<String>[
          '-c:v',
          'libvvenc',
          '-pix_fmt',
          'yuv420p10le',
          '-preset',
          'fast',
          '-qp',
          '23',
        ]),
      );
      expect(vvc, isNot(contains('-crf')));

      final audio = buildTrimReencodeArgs(
        probe: _probe(),
        source: source,
        outputPath: r'C:\out\trim.mp3',
        target: MediaTargetSpec.parse(File(r'C:\out\trim.mp3')),
        start: Duration.zero,
        duration: const Duration(seconds: 1),
      );
      expect(audio, contains('-vn'));
      expect(
        audio,
        containsAllInOrder(<String>['-map', '0:a:0', '-c:a', 'libmp3lame']),
      );
    });

    test('валидация обрезки', () {
      final imageTarget = MediaTargetSpec.parse(File(r'C:\out\frame.jpg'));
      expect(
        () => buildTrimArgs(
          source: source,
          outputPath: r'C:\out\frame.jpg',
          target: imageTarget,
          start: Duration.zero,
          duration: const Duration(seconds: 1),
        ),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => buildTrimArgs(
          source: source,
          outputPath: r'C:\out\trim.mp4',
          target: MediaTargetSpec.parse(File(r'C:\out\trim.mp4')),
          start: const Duration(seconds: -1),
          duration: const Duration(seconds: 1),
        ),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => buildTrimArgs(
          source: source,
          outputPath: r'C:\out\trim.mp4',
          target: MediaTargetSpec.parse(File(r'C:\out\trim.mp4')),
          start: Duration.zero,
          duration: Duration.zero,
        ),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => buildTrimReencodeArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\trim.mp4',
          target: MediaTargetSpec.parse(File(r'C:\out\trim.mp4')),
          start: Duration.zero,
          duration: const Duration(seconds: 1),
          videoCodec: 'copy',
        ),
        throwsA(isA<EngineException>()),
      );
    });
  });

  group('buildNormalizeLoudnessArgs', () {
    final source = File(r'C:\media\in.mp4');

    test('видео: копирование видео, loudnorm и AAC', () {
      final args = buildNormalizeLoudnessArgs(
        probe: _probe(),
        source: source,
        outputPath: r'C:\out\norm.mp4',
        target: MediaTargetSpec.parse(File(r'C:\out\norm.mp4')),
      );
      expect(args, containsAllInOrder(<String>['-c:v', 'copy']));
      expect(
        args,
        containsAllInOrder(<String>[
          '-af',
          'loudnorm=I=-16:TP=-1.5:LRA=11',
          '-c:a',
          'aac',
          '-b:a',
          '192k',
        ]),
      );
      expect(args, containsAllInOrder(<String>['-movflags', '+faststart']));
      expect(args.last, r'C:\out\norm.mp4');
    });

    test('кастомные параметры и аудио-цель mp3', () {
      final args = buildNormalizeLoudnessArgs(
        probe: _probe(video: false, audio: true),
        source: File(r'C:\media\in.wav'),
        outputPath: r'C:\out\norm.mp3',
        target: MediaTargetSpec.parse(File(r'C:\out\norm.mp3')),
        integratedLufs: -14.0,
        truePeak: -1.0,
        lra: 7.0,
        audioCodec: 'mp3',
        bitrateKbps: 256,
      );
      expect(args, contains('-vn'));
      expect(
        args,
        containsAllInOrder(<String>[
          '-af',
          'loudnorm=I=-14:TP=-1:LRA=7',
          '-c:a',
          'libmp3lame',
          '-b:a',
          '256k',
        ]),
      );
    });

    test('copyVideo=false перекодирует видео; обложка сохраняется для m4a', () {
      final reencode = buildNormalizeLoudnessArgs(
        probe: _probe(),
        source: source,
        outputPath: r'C:\out\norm.mp4',
        target: MediaTargetSpec.parse(File(r'C:\out\norm.mp4')),
        copyVideo: false,
      );
      expect(reencode, containsAllInOrder(<String>['-c:v', 'libx264']));
      expect(reencode, isNot(containsAllInOrder(<String>['-c:v', 'copy'])));

      final withCover = buildNormalizeLoudnessArgs(
        probe: _probe(video: false, audio: true, cover: true),
        source: File(r'C:\media\song.mp3'),
        outputPath: r'C:\out\norm.m4a',
        target: MediaTargetSpec.parse(File(r'C:\out\norm.m4a')),
      );
      expect(
        withCover,
        containsAllInOrder(<String>[
          '-map',
          '0:a',
          '-map',
          '0:v:disp:attached_pic?',
          '-c:v',
          'copy',
          '-disposition:v',
          'attached_pic',
        ]),
      );
      expect(
        withCover,
        containsAllInOrder(<String>['-movflags', '+faststart']),
      );
    });

    test('валидация параметров EBU R128', () {
      MediaTargetSpec target() => MediaTargetSpec.parse(File(r'C:\out\x.mp4'));
      for (final call in <void Function()>[
        () => buildNormalizeLoudnessArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\x.mp4',
          target: target(),
          integratedLufs: -80,
        ),
        () => buildNormalizeLoudnessArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\x.mp4',
          target: target(),
          integratedLufs: -4,
        ),
        () => buildNormalizeLoudnessArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\x.mp4',
          target: target(),
          truePeak: -10,
        ),
        () => buildNormalizeLoudnessArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\x.mp4',
          target: target(),
          truePeak: 0.5,
        ),
        () => buildNormalizeLoudnessArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\x.mp4',
          target: target(),
          lra: 0,
        ),
        () => buildNormalizeLoudnessArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\x.mp4',
          target: target(),
          lra: 51,
        ),
        () => buildNormalizeLoudnessArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\x.mp4',
          target: target(),
          integratedLufs: double.nan,
        ),
        () => buildNormalizeLoudnessArgs(
          probe: _probe(audio: false),
          source: source,
          outputPath: r'C:\out\x.mp4',
          target: target(),
        ),
        () => buildNormalizeLoudnessArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\x.jpg',
          target: MediaTargetSpec.parse(File(r'C:\out\x.jpg')),
        ),
        () => buildNormalizeLoudnessArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\x.mp4',
          target: target(),
          bitrateKbps: 0,
        ),
      ]) {
        expect(call, throwsA(isA<EngineException>()));
      }
    });
  });

  group('buildCompress*Args', () {
    final source = File(r'C:\media\in.mp4');

    test('pass1 и pass2: битрейт, passlog, аудио и faststart', () {
      final pass1 = buildCompressPass1Args(
        source: source,
        videoBitrateKbps: 400,
        passlogPrefix: r'C:\out\.of_pass_1',
        nullSink: 'NUL',
      );
      expect(
        pass1,
        containsAllInOrder(<String>[
          '-c:v',
          'libx264',
          '-preset',
          'medium',
          '-b:v',
          '400k',
          '-pix_fmt',
          'yuv420p',
          '-pass:v',
          '1',
          '-passlogfile',
          r'C:\out\.of_pass_1',
          '-f',
          'null',
          'NUL',
        ]),
      );
      expect(pass1, containsAllInOrder(<String>['-an']));
      expect(pass1.last, 'NUL');

      final pass2 = buildCompressPass2Args(
        source: source,
        outputPath: r'C:\out\small.mp4',
        target: MediaTargetSpec.parse(File(r'C:\out\small.mp4')),
        videoBitrateKbps: 300,
        passlogPrefix: r'C:\out\.of_pass_1',
        preset: 'veryfast',
        audioBitrateKbps: 96,
      );
      expect(
        pass2,
        containsAllInOrder(<String>[
          '-pass:v',
          '2',
          '-passlogfile',
          r'C:\out\.of_pass_1',
          '-c:a',
          'aac',
          '-b:a',
          '96k',
        ]),
      );
      expect(pass2, containsAllInOrder(<String>['-movflags', '+faststart']));
      expect(pass2, containsAllInOrder(<String>['-b:v', '300k']));
      expect(pass2.last, r'C:\out\small.mp4');

      final noAudio = buildCompressPass2Args(
        source: source,
        outputPath: r'C:\out\small.mkv',
        target: MediaTargetSpec.parse(File(r'C:\out\small.mkv')),
        videoBitrateKbps: 300,
        passlogPrefix: r'C:\out\.of_pass_1',
        hasAudio: false,
      );
      expect(noAudio, containsAllInOrder(<String>['-an']));
      expect(noAudio, isNot(containsAllInOrder(<String>['-c:a', 'aac'])));
      expect(noAudio, isNot(contains('-movflags')));
    });

    test('одиночный проход без pass-аргументов', () {
      final single = buildCompressSinglePassArgs(
        source: source,
        outputPath: r'C:\out\small.mp4',
        target: MediaTargetSpec.parse(File(r'C:\out\small.mp4')),
        videoBitrateKbps: 250,
        hasAudio: true,
        audioBitrateKbps: 64,
      );
      expect(single, isNot(contains('-pass:v')));
      expect(single, isNot(contains('-passlogfile')));
      expect(single, containsAllInOrder(<String>['-b:v', '250k']));
      expect(
        single,
        containsAllInOrder(<String>['-c:a', 'aac', '-b:a', '64k']),
      );
    });

    test('валидация параметров сжатия видео', () {
      expect(
        () => buildCompressPass1Args(
          source: source,
          videoBitrateKbps: 8,
          passlogPrefix: r'C:\out\p',
          nullSink: 'NUL',
        ),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => buildCompressPass1Args(
          source: source,
          videoBitrateKbps: 300,
          passlogPrefix: '',
          nullSink: 'NUL',
        ),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => buildCompressPass2Args(
          source: source,
          outputPath: r'C:\out\small.avi',
          target: MediaTargetSpec.parse(File(r'C:\out\small.avi')),
          videoBitrateKbps: 300,
          passlogPrefix: r'C:\out\p',
        ),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => buildCompressSinglePassArgs(
          source: source,
          outputPath: r'C:\out\small.mp4',
          target: MediaTargetSpec.parse(File(r'C:\out\small.mp4')),
          videoBitrateKbps: 300,
          preset: 'ultra',
        ),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => buildCompressSinglePassArgs(
          source: source,
          outputPath: r'C:\out\small.mp4',
          target: MediaTargetSpec.parse(File(r'C:\out\small.mp4')),
          videoBitrateKbps: 300,
          audioBitrateKbps: 4,
        ),
        throwsA(isA<EngineException>()),
      );
    });

    test('сжатие аудио: CBR-битрейт, кодек по расширению, запреты', () {
      final mp3 = buildAudioCompressArgs(
        source: File(r'C:\media\in.wav'),
        outputPath: r'C:\out\small.mp3',
        target: MediaTargetSpec.parse(File(r'C:\out\small.mp3')),
        bitrateKbps: 96,
      );
      expect(
        mp3,
        containsAllInOrder(<String>[
          '-vn',
          '-map',
          '0:a:0',
          '-c:a',
          'libmp3lame',
          '-b:a',
          '96k',
        ]),
      );
      final m4a = buildAudioCompressArgs(
        source: File(r'C:\media\in.wav'),
        outputPath: r'C:\out\small.m4a',
        target: MediaTargetSpec.parse(File(r'C:\out\small.m4a')),
        bitrateKbps: 128,
      );
      expect(m4a, containsAllInOrder(<String>['-c:a', 'aac', '-b:a', '128k']));
      expect(m4a, containsAllInOrder(<String>['-movflags', '+faststart']));
      expect(
        () => buildAudioCompressArgs(
          source: source,
          outputPath: r'C:\out\small.flac',
          target: MediaTargetSpec.parse(File(r'C:\out\small.flac')),
          bitrateKbps: 96,
        ),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => buildAudioCompressArgs(
          source: source,
          outputPath: r'C:\out\small.3cx.wav',
          target: MediaTargetSpec.parse(File(r'C:\out\small.3cx.wav')),
          bitrateKbps: 96,
        ),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => buildAudioCompressArgs(
          source: source,
          outputPath: r'C:\out\small.mp4',
          target: MediaTargetSpec.parse(File(r'C:\out\small.mp4')),
          bitrateKbps: 96,
        ),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => buildAudioCompressArgs(
          source: source,
          outputPath: r'C:\out\small.mp3',
          target: MediaTargetSpec.parse(File(r'C:\out\small.mp3')),
          bitrateKbps: 4,
        ),
        throwsA(isA<EngineException>()),
      );
    });
  });

  group('buildExtractFrameArgs / buildExtractCoverArgs', () {
    final source = File(r'C:\media\in.mp4');

    test('кадр jpg с масштабом и png без -q:v', () {
      final jpg = buildExtractFrameArgs(
        source: source,
        outputPath: r'C:\out\frame_001.jpg',
        position: const Duration(milliseconds: 250),
        format: 'jpeg',
        width: 64,
      );
      expect(
        jpg,
        containsAllInOrder(<String>[
          '-ss',
          '0.250',
          '-i',
          source.path,
          '-frames:v',
          '1',
          '-vf',
          'scale=64:-2',
          '-q:v',
          '2',
          '-an',
          r'C:\out\frame_001.jpg',
        ]),
      );
      final png = buildExtractFrameArgs(
        source: source,
        outputPath: r'C:\out\frame_001.png',
        position: Duration.zero,
        format: 'png',
      );
      expect(png, isNot(contains('-q:v')));
      expect(png, contains('-ss'));
      expect(png, contains('0.000'));
      expect(
        () => buildExtractFrameArgs(
          source: source,
          outputPath: r'C:\out\frame_001.gif',
          position: Duration.zero,
          format: 'gif',
        ),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => buildExtractFrameArgs(
          source: source,
          outputPath: r'C:\out\frame_001.jpg',
          position: const Duration(seconds: -1),
        ),
        throwsA(isA<EngineException>()),
      );
    });

    test('обложка: attached_pic или первый кадр видео', () {
      final cover = buildExtractCoverArgs(
        probe: _probe(video: false, audio: true, cover: true),
        source: File(r'C:\media\song.mp3'),
        outputPath: r'C:\out\cover.jpg',
        target: MediaTargetSpec.parse(File(r'C:\out\cover.jpg')),
      );
      expect(
        cover,
        containsAllInOrder(<String>[
          '-i',
          r'C:\media\song.mp3',
          '-map',
          '0:v:disp:attached_pic?',
          '-frames:v',
          '1',
          '-q:v',
          '2',
          '-an',
          r'C:\out\cover.jpg',
        ]),
      );
      expect(cover, isNot(contains('-ss')));

      final videoFrame = buildExtractCoverArgs(
        probe: _probe(),
        source: source,
        outputPath: r'C:\out\cover.png',
        target: MediaTargetSpec.parse(File(r'C:\out\cover.png')),
      );
      expect(
        videoFrame,
        containsAllInOrder(<String>[
          '-ss',
          '0.000',
          '-i',
          source.path,
          '-frames:v',
          '1',
        ]),
      );
      expect(videoFrame, isNot(contains('-q:v')));
      expect(videoFrame, isNot(contains('-map')));
      expect(
        () => buildExtractCoverArgs(
          probe: _probe(video: false, audio: true, cover: false),
          source: File(r'C:\media\song.wav'),
          outputPath: r'C:\out\cover.jpg',
          target: MediaTargetSpec.parse(File(r'C:\out\cover.jpg')),
        ),
        throwsA(isA<EngineException>()),
      );
      expect(
        () => buildExtractCoverArgs(
          probe: _probe(),
          source: source,
          outputPath: r'C:\out\cover.gif',
          target: MediaTargetSpec.parse(File(r'C:\out\cover.gif')),
        ),
        throwsA(isA<EngineException>()),
      );
    });
  });

  group('FfmpegMediaEngine без бинарников', () {
    late Directory sandbox;

    setUp(() async {
      sandbox = await Directory.systemTemp.createTemp('omniforge_media_empty_');
    });

    tearDown(() async {
      if (await sandbox.exists()) await sandbox.delete(recursive: true);
    });

    test(
      'isInstalled=false, probe unavailable, операции отклоняются',
      () async {
        final engines = Directory(
          '${sandbox.path}${Platform.pathSeparator}engines',
        );
        final models = Directory(
          '${sandbox.path}${Platform.pathSeparator}models',
        );
        await engines.create(recursive: true);
        await models.create(recursive: true);
        final paths = SidecarPaths.locate(
          enginesDirOverride: engines,
          modelsDirOverride: models,
        );
        final engine = FfmpegMediaEngine(paths: paths);
        expect(engine.isInstalled, isFalse);
        final health = await engine.probe();
        expect(health.available, isFalse);
        expect(health.message, contains('Не найдены'));
        expect(
          () => engine.probeMedia(File('missing.mp4')),
          throwsA(isA<EngineNotFoundException>()),
        );
        expect(
          () => engine.convert(File('a.mp4'), File('b.mp4')),
          throwsA(isA<EngineException>()),
        );
        expect(
          () => engine.execute(
            const EngineRequest(operation: 'unknown'),
            cancel: CancellationToken(),
          ),
          throwsA(isA<EngineException>()),
        );
        await engine.dispose();
      },
    );
  });

  group('FfmpegProgressParser', () {
    test('разбирает строки -progress pipe:1 (out_time=...) и time=', () {
      final parser = FfmpegProgressParser(duration: const Duration(seconds: 2));
      expect(parser.parse('out_time=00:00:01.000000'), closeTo(50, 0.01));
      expect(parser.parse('out_time_us=500000'), isNull);
      expect(parser.parse('frame=10'), isNull);
      expect(
        FfmpegProgressParser.parseDuration('Duration: 00:00:01.50'),
        const Duration(milliseconds: 1500),
      );
    });
  });

  group('buildSpeechWavArgs', () {
    test('строит аргументы 16 кГц mono PCM WAV', () {
      final args = buildSpeechWavArgs(
        source: File(r'C:\media\speech.mp3'),
        outputPath: r'C:\work\prepared.wav',
      );
      expect(
        args,
        containsAllInOrder(<String>[
          '-i',
          r'C:\media\speech.mp3',
          '-map',
          '0:a:0',
          '-vn',
          '-ac',
          '1',
          '-ar',
          '16000',
          '-c:a',
          'pcm_s16le',
          r'C:\work\prepared.wav',
        ]),
      );
      expect(args.last, r'C:\work\prepared.wav');
    });

    test('пустой путь результата отклоняется', () {
      expect(
        () => buildSpeechWavArgs(source: File('speech.mp3'), outputPath: '  '),
        throwsA(isA<EngineException>()),
      );
    });
  });

  group('FfmpegMediaEngine.prepareSpeechWav (fake runner)', () {
    const String probeJson =
        '{"format":{"format_name":"mp3","duration":"1.000000"},'
        '"streams":[{"index":0,"codec_type":"audio","codec_name":"mp3",'
        '"sample_rate":"44100","channels":2}]}';

    Future<
      ({
        FfmpegMediaEngine engine,
        File source,
        File target,
        Directory dir,
        List<List<String>> ffmpegCalls,
      })
    >
    setup({
      required Future<ProcessResult> Function(ProcessRequest request) onFfmpeg,
      String probeStdout = probeJson,
    }) async {
      final sandbox = await Directory.systemTemp.createTemp(
        'omniforge_ffmpeg_speech_',
      );
      addTearDown(() async {
        if (await sandbox.exists()) await sandbox.delete(recursive: true);
      });
      final enginesDir = Directory(p.join(sandbox.path, 'engines'));
      await enginesDir.create(recursive: true);
      for (final name in <String>['ffmpeg.exe', 'ffprobe.exe']) {
        await File(p.join(enginesDir.path, name)).writeAsBytes(const <int>[0]);
      }
      final source = File(p.join(sandbox.path, 'input.mp3'));
      await source.writeAsBytes(const <int>[1, 2, 3, 4]);
      final dir = Directory(p.join(sandbox.path, 'out'));
      await dir.create(recursive: true);
      final target = File(p.join(dir.path, 'prepared.wav'));
      final ffmpegCalls = <List<String>>[];
      final runner = _FakeFfmpegRunner(
        onFfprobe: (request) async => ProcessResult(
          exitCode: 0,
          stdout: probeStdout,
          stderr: '',
          duration: const Duration(milliseconds: 5),
        ),
        onFfmpeg: (request) async {
          ffmpegCalls.add(List<String>.of(request.arguments));
          return onFfmpeg(request);
        },
      );
      final engine = FfmpegMediaEngine(
        paths: SidecarPaths(enginesDir: enginesDir, modelsDir: sandbox),
        runner: runner,
      );
      return (
        engine: engine,
        source: source,
        target: target,
        dir: dir,
        ffmpegCalls: ffmpegCalls,
      );
    }

    test('перекодирует в WAV 16 кГц mono и чистит staging', () async {
      final s = await setup(
        onFfmpeg: (request) async {
          final staged = request.arguments.last;
          expect(p.basename(staged), startsWith('.prepared.of_part_'));
          await File(staged).writeAsBytes(_wavBytes(bytes: 4000), flush: true);
          return const ProcessResult(
            exitCode: 0,
            stdout: '',
            stderr: '',
            duration: Duration(milliseconds: 10),
          );
        },
      );
      final progress = <(double, String?)>[];
      final result = await s.engine.prepareSpeechWav(
        s.source,
        s.target,
        onProgress: (fraction, stage) {
          progress.add((fraction, stage));
        },
      );
      expect(result.path, s.target.path);
      expect(await s.target.exists(), isTrue);
      expect(await s.target.length(), greaterThan(44));
      expect(s.ffmpegCalls, hasLength(1));
      final args = s.ffmpegCalls.single;
      expect(args, containsAllInOrder(<String>['-i', s.source.path]));
      expect(
        args,
        containsAllInOrder(<String>[
          '-vn',
          '-ac',
          '1',
          '-ar',
          '16000',
          '-c:a',
          'pcm_s16le',
        ]),
      );
      expect(progress.first.$2, 'Подготовка аудио 16 кГц');
      expect(progress.last, (1.0, 'Готово'));
      expect(
        s.dir.listSync().map((entity) => p.basename(entity.path)).toList(),
        <String>['prepared.wav'],
      );
    });

    test('ошибка FFmpeg: EngineException без временных файлов', () async {
      final s = await setup(
        onFfmpeg: (request) async => const ProcessResult(
          exitCode: 1,
          stdout: '',
          stderr: 'кодек недоступен\nподробности',
          duration: Duration(milliseconds: 10),
        ),
      );
      await expectLater(
        s.engine.prepareSpeechWav(s.source, s.target),
        throwsA(
          isA<EngineException>()
              .having((error) => error.exitCode, 'exitCode', 1)
              .having(
                (error) => error.message,
                'message',
                contains('кодек недоступен'),
              ),
        ),
      );
      expect(await s.target.exists(), isFalse);
      expect(s.dir.listSync(), isEmpty);
    });

    test('пустой результат <= 44 Б отклоняется и удаляется', () async {
      final s = await setup(
        onFfmpeg: (request) async {
          await File(request.arguments.last)
              .writeAsBytes(List<int>.filled(10, 1), flush: true);
          return const ProcessResult(
            exitCode: 0,
            stdout: '',
            stderr: '',
            duration: Duration(milliseconds: 10),
          );
        },
      );
      await expectLater(
        s.engine.prepareSpeechWav(s.source, s.target),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('пустой или повреждённый'),
          ),
        ),
      );
      expect(await s.target.exists(), isFalse);
      expect(s.dir.listSync(), isEmpty);
    });

    test('файл без аудиодорожки отклоняется до запуска FFmpeg', () async {
      final s = await setup(
        probeStdout:
            '{"format":{"format_name":"mp4"},"streams":['
            '{"index":0,"codec_type":"video","codec_name":"h264"}]}',
        onFfmpeg: (request) async => const ProcessResult(
          exitCode: 0,
          stdout: '',
          stderr: '',
          duration: Duration(milliseconds: 1),
        ),
      );
      await expectLater(
        s.engine.prepareSpeechWav(s.source, s.target),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('аудиодорожки'),
          ),
        ),
      );
      expect(s.ffmpegCalls, isEmpty);
      expect(await s.target.exists(), isFalse);
    });

    test('отменённый токен прерывает подготовку', () async {
      final s = await setup(
        onFfmpeg: (request) async => const ProcessResult(
          exitCode: 0,
          stdout: '',
          stderr: '',
          duration: Duration(milliseconds: 1),
        ),
      );
      final cancel = CancellationToken()..cancel('тест');
      await expectLater(
        s.engine.prepareSpeechWav(s.source, s.target, cancel: cancel),
        throwsA(isA<CancelledException>()),
      );
      expect(s.ffmpegCalls, isEmpty);
    });
  });

  group('parseFfmpegEncoderList', () {
    test('извлекает имена энкодеров и игнорирует заголовки/пояснения', () {
      const output = '''
Encoders:
 V..... = Video
 A..... = Audio
 S..... = Subtitle
 .F.... = Frame-level multithreading
 ..S... = Slice-level multithreading
 ...X.. = Codec is experimental
 ....B. = Supports draw_horiz_band
 .....D = Supports direct rendering method 1
 ------
 V....D libx264              libx264 H.264 / AVC / MPEG-4 AVC / MPEG-4 part 10
 A....D aac                  AAC (Advanced Audio Coding)
 V....D libvvenc             libvvenc H.266 / VVC (codec vvc)
 V..... libsvtav1            SVT-AV1 encoder (codec av1)
''';
      final encoders = parseFfmpegEncoderList(output);
      expect(
        encoders,
        containsAll(<String>['libx264', 'aac', 'libvvenc', 'libsvtav1']),
      );
      expect(encoders, hasLength(4));
      expect(encoders, isNot(contains('=')));
      expect(encoders, isNot(contains('Video')));
    });

    test('пустой вывод и вывод без libvvenc', () {
      expect(parseFfmpegEncoderList(''), isEmpty);
      const output = '''
 V..... = Video
 ------
 V....D libx264              libx264 H.264 / AVC
 A....D aac                  AAC
''';
      final encoders = parseFfmpegEncoderList(output);
      expect(encoders, <String>{'libx264', 'aac'});
      expect(encoders.contains(kH266CodecName), isFalse);
    });
  });

  group('FfmpegMediaEngine: доступность libvvenc', () {
    const probeJson =
        '{"format":{"format_name":"mov,mp4,m4a,3gp,3g2,mj2",'
        '"duration":"1.000000"},"streams":['
        '{"index":0,"codec_type":"video","codec_name":"h264",'
        '"width":64,"height":64,"r_frame_rate":"10/1"},'
        '{"index":1,"codec_type":"audio","codec_name":"aac",'
        '"sample_rate":"44100","channels":1}]}';
    const withVvenc = '''
Encoders:
 V..... = Video
 ------
 V....D libx264              libx264 H.264 / AVC
 V....D libvvenc             libvvenc H.266 / VVC (codec vvc)
 A....D aac                  AAC
''';
    const withoutVvenc = '''
Encoders:
 V..... = Video
 ------
 V....D libx264              libx264 H.264 / AVC
 A....D aac                  AAC
''';

    Future<
      ({
        Directory sandbox,
        SidecarPaths paths,
        File source,
        List<List<String>> encodeCalls,
        _ScriptedFfmpegRunner Function(String encoders) makeRunner,
      })
    >
    setup() async {
      final sandbox = await Directory.systemTemp.createTemp('omniforge_vvenc_');
      addTearDown(() async {
        if (await sandbox.exists()) await sandbox.delete(recursive: true);
      });
      final enginesDir = Directory(p.join(sandbox.path, 'engines'));
      await enginesDir.create(recursive: true);
      for (final name in <String>['ffmpeg.exe', 'ffprobe.exe']) {
        await File(p.join(enginesDir.path, name)).writeAsBytes(const <int>[0]);
      }
      final source = File(p.join(sandbox.path, 'input.mp4'));
      await source.writeAsBytes(const <int>[1, 2, 3, 4]);
      final encodeCalls = <List<String>>[];
      _ScriptedFfmpegRunner makeRunner(String encoders) {
        encodeCalls.clear();
        return _ScriptedFfmpegRunner(
          encodersOutput: encoders,
          probeJson: probeJson,
          onEncode: (request) async {
            encodeCalls.add(List<String>.of(request.arguments));
            final target = File(request.arguments.last);
            await target.parent.create(recursive: true);
            await target.writeAsBytes(const <int>[5, 6, 7], flush: true);
            return const ProcessResult(
              exitCode: 0,
              stdout: '',
              stderr: '',
              duration: Duration(milliseconds: 1),
            );
          },
        );
      }

      return (
        sandbox: sandbox,
        paths: SidecarPaths(enginesDir: enginesDir, modelsDir: sandbox),
        source: source,
        encodeCalls: encodeCalls,
        makeRunner: makeRunner,
      );
    }

    test(
      'supportsEncoder читает список один раз и кэширует результат',
      () async {
        final s = await setup();
        final runner = s.makeRunner(withVvenc);
        final engine = FfmpegMediaEngine(paths: s.paths, runner: runner);

        expect(await engine.supportsEncoder('libvvenc'), isTrue);
        expect(await engine.supportsEncoder(kH266CodecName), isTrue);
        expect(await engine.supportsEncoder('libx264'), isTrue);
        expect(await engine.supportsEncoder('nonexistent'), isFalse);
        expect(runner.encoderCalls, hasLength(1));
        expect(await engine.supportsEncoder(''), isFalse);
      },
    );

    test('probe сообщает libvvenc в details', () async {
      final s = await setup();
      final runner = s.makeRunner(withVvenc);
      final engine = FfmpegMediaEngine(paths: s.paths, runner: runner);
      final health = await engine.probe();
      expect(health.available, isTrue);
      expect(health.details['libvvenc'], isTrue);

      final runnerNo = s.makeRunner(withoutVvenc);
      final engineNo = FfmpegMediaEngine(paths: s.paths, runner: runnerNo);
      final healthNo = await engineNo.probe();
      expect(healthNo.available, isTrue);
      expect(healthNo.details['libvvenc'], isFalse);
    });

    test(
      'H.266 без libvvenc: понятная ошибка до probe и кодирования',
      () async {
        final s = await setup();
        final runner = s.makeRunner(withoutVvenc);
        final engine = FfmpegMediaEngine(paths: s.paths, runner: runner);
        final target = File(p.join(s.sandbox.path, 'out.h266.mp4'));
        await expectLater(
          engine.convert(s.source, target),
          throwsA(
            isA<MediaFormatException>().having(
              (error) => error.message,
              'message',
              allOf(contains('H.266'), contains('libvvenc')),
            ),
          ),
        );
        expect(runner.encoderCalls, hasLength(1));
        expect(runner.ffprobeCalls, isEmpty);
        expect(s.encodeCalls, isEmpty);
        expect(await target.exists(), isFalse);

        await expectLater(
          engine.trim(
            s.source,
            File(p.join(s.sandbox.path, 'trim.h266.mkv')),
            start: Duration.zero,
            end: const Duration(seconds: 1),
            streamCopy: false,
            videoCodec: 'h266',
          ),
          throwsA(
            isA<MediaFormatException>().having(
              (error) => error.message,
              'message',
              allOf(contains('H.266'), contains('libvvenc')),
            ),
          ),
        );
        expect(runner.ffprobeCalls, isEmpty);
        expect(s.encodeCalls, isEmpty);
      },
    );

    test('H.266 при наличии libvvenc: кодирует с -qp/-pix_fmt', () async {
      final s = await setup();
      final runner = s.makeRunner(withVvenc);
      final engine = FfmpegMediaEngine(paths: s.paths, runner: runner);
      final target = File(p.join(s.sandbox.path, 'out.h266.mp4'));
      final result = await engine.convert(
        s.source,
        target,
        preset: 'faster',
        crf: 30,
        copyAudio: true,
      );
      expect(result.path, target.path);
      expect(await target.exists(), isTrue);
      expect(runner.encoderCalls, hasLength(1));
      expect(runner.ffprobeCalls, isNotEmpty);
      expect(s.encodeCalls, hasLength(1));
      final args = s.encodeCalls.single;
      expect(args, containsAllInOrder(<String>['-c:v', 'libvvenc']));
      expect(args, containsAllInOrder(<String>['-pix_fmt', 'yuv420p10le']));
      expect(args, containsAllInOrder(<String>['-preset', 'faster']));
      expect(args, containsAllInOrder(<String>['-qp', '30']));
      expect(args, isNot(contains('-crf')));

      // Повторный конверт использует кэш списка энкодеров.
      final second = File(p.join(s.sandbox.path, 'second.h266.mkv'));
      await engine.convert(
        s.source,
        second,
        videoCodec: 'h266',
        copyAudio: true,
      );
      expect(runner.encoderCalls, hasLength(1));
      expect(s.encodeCalls, hasLength(2));
    });

    test('обычный H.264 не запрашивает список энкодеров', () async {
      final s = await setup();
      final runner = s.makeRunner(withVvenc);
      final engine = FfmpegMediaEngine(paths: s.paths, runner: runner);
      final target = File(p.join(s.sandbox.path, 'out.mp4'));
      await engine.convert(s.source, target, copyAudio: true);
      expect(runner.encoderCalls, isEmpty);
      expect(s.encodeCalls, hasLength(1));
    });
  });

  group('FfmpegMediaEngine.convertWithTuning (fake runner)', () {
    test('передаёт -r и -ar в FFmpeg и валидирует до запуска', () async {
      const probeJson =
          '{"format":{"format_name":"mov,mp4,m4a,3gp,3g2,mj2",'
          '"duration":"1.000000"},"streams":['
          '{"index":0,"codec_type":"video","codec_name":"h264",'
          '"width":160,"height":120,"r_frame_rate":"10/1"},'
          '{"index":1,"codec_type":"audio","codec_name":"aac",'
          '"sample_rate":"44100","channels":1}]}';
      final sandbox = await Directory.systemTemp.createTemp(
        'omniforge_ffmpeg_tuning_',
      );
      addTearDown(() async {
        if (await sandbox.exists()) await sandbox.delete(recursive: true);
      });
      final enginesDir = Directory(p.join(sandbox.path, 'engines'));
      await enginesDir.create(recursive: true);
      for (final name in <String>['ffmpeg.exe', 'ffprobe.exe']) {
        await File(p.join(enginesDir.path, name)).writeAsBytes(const <int>[0]);
      }
      final source = File(p.join(sandbox.path, 'input.mp4'));
      await source.writeAsBytes(const <int>[1, 2, 3, 4]);
      final target = File(p.join(sandbox.path, 'out', 'converted.mp4'));
      final calls = <List<String>>[];
      final runner = _FakeFfmpegRunner(
        onFfprobe: (request) async => ProcessResult(
          exitCode: 0,
          stdout: probeJson,
          stderr: '',
          duration: const Duration(milliseconds: 5),
        ),
        onFfmpeg: (request) async {
          calls.add(List<String>.of(request.arguments));
          await File(request.arguments.last)
              .writeAsBytes(const <int>[5, 6, 7], flush: true);
          return const ProcessResult(
            exitCode: 0,
            stdout: '',
            stderr: '',
            duration: Duration(milliseconds: 10),
          );
        },
      );
      final engine = FfmpegMediaEngine(
        paths: SidecarPaths(enginesDir: enginesDir, modelsDir: sandbox),
        runner: runner,
      );
      expect(engine, isA<MediaConvertTuningSupport>());
      final tuned = engine as MediaConvertTuningSupport;
      final result = await tuned.convertWithTuning(
        source,
        target,
        frameRate: 23.976,
        sampleRate: 48000,
      );
      expect(result.path, target.path);
      expect(await target.exists(), isTrue);
      expect(calls, hasLength(1));
      final args = calls.single;
      expect(args, containsAllInOrder(<String>['-r', '23.976']));
      expect(args, containsAllInOrder(<String>['-ar', '48000']));
      expect(args, containsAllInOrder(<String>['-i', source.path]));
      expect(p.basename(args.last), startsWith('.converted.of_part_'));
      await expectLater(
        tuned.convertWithTuning(source, target, frameRate: 0),
        throwsA(isA<EngineException>()),
      );
      expect(calls, hasLength(1));
    });
  });
}

/// WAV-заголовок (44 байта) и полезная нагрузка для тестовых файлов.
List<int> _wavBytes({required int bytes}) {
  final data = List<int>.filled(bytes, 0);
  final header = List<int>.filled(44, 0);
  header[0] = 0x52; // R
  header[1] = 0x49; // I
  header[2] = 0x46; // F
  header[3] = 0x46; // F
  return <int>[...header, ...data];
}

class _ScriptedFfmpegRunner extends ProcessRunner {
  _ScriptedFfmpegRunner({
    required this.encodersOutput,
    required this.probeJson,
    required this.onEncode,
  });

  final String encodersOutput;
  final String probeJson;
  final Future<ProcessResult> Function(ProcessRequest request) onEncode;

  final List<List<String>> encoderCalls = <List<String>>[];
  final List<List<String>> ffprobeCalls = <List<String>>[];

  @override
  Future<ProcessResult> run(
    ProcessRequest request, {
    CancellationToken? cancel,
  }) async {
    cancel?.throwIfCancelled();
    final args = List<String>.of(request.arguments);
    final executable = request.executable.toLowerCase();
    if (executable.endsWith('ffprobe.exe') || args.contains('-print_format')) {
      ffprobeCalls.add(args);
      if (args.contains('-version')) {
        return const ProcessResult(
          exitCode: 0,
          stdout: 'ffprobe version 7.1\n',
          stderr: '',
          duration: Duration(milliseconds: 1),
        );
      }
      return ProcessResult(
        exitCode: 0,
        stdout: probeJson,
        stderr: '',
        duration: const Duration(milliseconds: 1),
      );
    }
    if (args.contains('-encoders')) {
      encoderCalls.add(args);
      return ProcessResult(
        exitCode: 0,
        stdout: encodersOutput,
        stderr: '',
        duration: const Duration(milliseconds: 1),
      );
    }
    if (args.contains('-version')) {
      return const ProcessResult(
        exitCode: 0,
        stdout: 'ffmpeg version 7.1\n',
        stderr: '',
        duration: Duration(milliseconds: 1),
      );
    }
    return onEncode(request);
  }

  @override
  Future<ProcessExecution> start(
    ProcessRequest request, {
    CancellationToken? cancel,
  }) async {
    cancel?.throwIfCancelled();
    final result = await onEncode(request);
    return ProcessExecution(
      pid: 0,
      progress: const Stream<double>.empty(),
      result: Future<ProcessResult>.value(result),
      cancel: () async {},
    );
  }
}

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
