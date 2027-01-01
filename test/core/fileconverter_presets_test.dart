import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/content/fileconverter_presets.dart';
import 'package:omniforge/core/convert/conversion_registry.dart';
import 'package:path/path.dart' as p;

Future<List<FileConverterPreset>> _loadCatalog() async {
  final files = Directory('assets/donor/fileconverter')
      .listSync()
      .whereType<File>()
      .where((file) => file.path.endsWith('.xml'))
      .toList(growable: false);
  return FileConverterPresetCatalog.loadFromFiles(files);
}

FileConverterPreset _byName(List<FileConverterPreset> presets, String name) {
  return presets.firstWhere((preset) => preset.sourceName == name);
}

FileConverterPreset _parseSingle(String xml) =>
    FileConverterPresetCatalog.parseXml(xml, sourcePath: 'test.xml').single;

void main() {
  late List<FileConverterPreset> presets;

  setUpAll(() async {
    presets = await _loadCatalog();
  });

  group('FileConverterPresetCatalog: загрузка', () {
    test('загружает 76 пресетов из Settings.default.xml и 3 образца', () async {
      expect(presets, hasLength(79));
      expect(
        presets.map((preset) => preset.id).toSet(),
        hasLength(79),
        reason: 'идентификаторы пресетов должны быть уникальны',
      );
      expect(
        presets.map((preset) => preset.sourceName).toSet(),
        hasLength(79),
        reason: 'имена пресетов донора не должны дублироваться',
      );

      final settingsFile = File(
        'assets/donor/fileconverter/Settings.default.xml',
      );
      expect(settingsFile.existsSync(), isTrue);
      expect(
        FileConverterPresetCatalog.assetPaths,
        contains('assets/donor/fileconverter/Settings.default.xml'),
      );
      for (final path in FileConverterPresetCatalog.assetPaths) {
        expect(File(path).existsSync(), isTrue, reason: path);
      }
      final donorPresets = await FileConverterPresetCatalog.loadFromFiles(
        <File>[settingsFile],
      );
      expect(donorPresets, hasLength(76));

      final sampleTail = presets.take(3).map((preset) => preset.id).toList();
      expect(sampleTail, <String>[
        'to-48k-sample-rate-wav',
        'to-low-bitrate-mp3',
        'to-mp4-24fps',
      ]);
      expect(_byName(presets, 'To Mp4 (24fps)').title('ru'), 'MP4 24 кадра/с');
      expect(_byName(presets, 'To Mp4 (24fps)').title('en'), 'MP4 24 fps');
      expect(
        _byName(presets, 'To low bitrate Mp3').title('ru'),
        'MP3 32 кбит/с',
      );
      expect(
        _byName(presets, 'To 48k sample rate Wav').title('ru'),
        'WAV 48 кГц',
      );

      for (final name in <String>[
        'To Mkv',
        'To Mp4',
        'To Mp4 (low quality)',
        'Scale 75%/To Mp4',
        'Scale 25%/To Webm',
        'Scale 720p/To Mp4',
        'Scale 1080p/To Webm',
        'Rotate left/To Mp4',
        'Rotate right/To Png',
        'Extract DVD to Mp4',
        'Extract DVD to Flac',
        'Extract CDA to Mp3',
        'To Png (paged)',
        'Tempo - Pitch/To Mp3 (25% slower)',
        'Tempo - Pitch/To Mp3 (pitched -1st)',
        'Tempo - Pitch/To Mp3 (pitched +1st)',
      ]) {
        expect(
          presets.where((preset) => preset.sourceName == name),
          hasLength(1),
          reason: name,
        );
      }
    });

    test(
      'loadFromAssets читает Settings.default.xml и 3 образца из ассетов',
      () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        final loaded = await FileConverterPresetCatalog.loadFromAssets();
        expect(loaded, hasLength(79));
        expect(
          loaded.any((preset) => preset.id == 'scale-720p-to-mp4'),
          isTrue,
        );
      },
    );

    test(
      'имена донора используются как ru/en заголовки, описания заполнены',
      () {
        for (final preset in presets) {
          expect(preset.title('ru').trim(), isNotEmpty, reason: preset.id);
          expect(preset.title('en').trim(), isNotEmpty, reason: preset.id);
          expect(
            preset.description('ru').trim(),
            isNotEmpty,
            reason: preset.id,
          );
          expect(
            preset.description('en').trim(),
            isNotEmpty,
            reason: preset.id,
          );
          expect(preset.inputExtensions, isNotEmpty, reason: preset.id);
          expect(
            preset.inputExtensions.toSet(),
            hasLength(preset.inputExtensions.length),
            reason: preset.id,
          );
          for (final extension in preset.inputExtensions) {
            expect(extension, extension.toLowerCase(), reason: preset.id);
            expect(extension.startsWith('.'), isFalse, reason: preset.id);
          }
        }
        final mp4 = _byName(presets, 'To Mp4');
        expect(mp4.title('ru'), 'To Mp4');
        expect(mp4.title('en'), 'To Mp4');
        final scale = _byName(presets, 'Scale 720p/To Mp4');
        expect(scale.title('ru'), 'Scale 720p/To Mp4');
        expect(scale.title('en'), 'Scale 720p/To Mp4');
      },
    );

    test('нормализует многострочные InputTypes и разбирает новые поля', () {
      final preset = _parseSingle('''
<Settings>
  <ConversionPreset Name="Multi" OutputType="Mp3" IsDefaultSettings="true">
    <InputTypes>  MP4
      .MKV, avi;mov </InputTypes>
    <InputTypes>.mp4</InputTypes>
    <InputPostConversionAction>MoveInArchiveFolder</InputPostConversionAction>
    <OutputFileNameTemplate>(p)(f) (multi)</OutputFileNameTemplate>
    <Settings Key="AudioBitrate" Value="128" />
    <Settings Key="EnableFFMPEGCustomCommand" Value="False" />
    <Settings Key="FFMPEGCustomCommand" Value="-b:a 64k" />
  </ConversionPreset>
  <ConversionPreset Name="" OutputType="Mp4" />
</Settings>
''');
      expect(preset.id, 'multi');
      expect(preset.inputExtensions, <String>['mp4', 'mkv', 'avi', 'mov']);
      expect(preset.acceptsExtension('.MKV'), isTrue);
      expect(preset.outputFileNameTemplate, '(p)(f) (multi)');
      expect(preset.postAction, 'MoveInArchiveFolder');
      expect(
        preset.postActionKind,
        FileConverterPostAction.moveInArchiveFolder,
      );
      expect(preset.inputPostConversionAction, 'MoveInArchiveFolder');
      expect(preset.jobInput['targetFormat'], 'mp3');
      expect(preset.jobInput['audioCodec'], 'libmp3lame');
      expect(preset.jobInput['audioBitrateKbps'], 128);
      expect(preset.jobInput['postAction'], 'MoveInArchiveFolder');
      expect(preset.jobInput.containsKey('videoCodec'), isFalse);
      // Выключенная пользовательская команда не переопределяет параметры.
      expect(preset.ffmpegCustomCommand, '-b:a 64k');
      expect(
        _byName(presets, 'To low bitrate Mp3').settings['FFMPEGCustomCommand'],
        isNotEmpty,
      );
    });

    test('поддерживает совместимые ключи Bitrate/Encoding донора', () {
      final wav = _parseSingle('''
<Settings>
  <ConversionPreset Name="Legacy Wav" OutputType="Wav">
    <InputTypes>mp3</InputTypes>
    <Settings Key="Encoding" Value="Wav24" />
    <Settings Key="Bitrate" Value="128" />
  </ConversionPreset>
</Settings>
''');
      expect(wav.settings['AudioEncodingMode'], 'Wav24');
      expect(wav.settings['AudioBitrate'], '128');
      expect(wav.jobInput['audioCodec'], 'pcm_s24le');
    });
  });

  group('FileConverterPresetCatalog: postAction', () {
    test(
      'разбирает None/MoveInArchiveFolder/Delete и не пишет None в jobInput',
      () {
        final none = _parseSingle('''
<Settings>
  <ConversionPreset Name="No Action" OutputType="Png">
    <InputTypes>jpg</InputTypes>
  </ConversionPreset>
</Settings>
''');
        expect(none.postAction, 'None');
        expect(none.postActionKind, FileConverterPostAction.none);
        expect(none.jobInput.containsKey('postAction'), isFalse);

        final delete = _parseSingle('''
<Settings>
  <ConversionPreset Name="Delete Action" OutputType="Png">
    <InputTypes>jpg</InputTypes>
    <InputPostConversionAction>delete</InputPostConversionAction>
  </ConversionPreset>
</Settings>
''');
        expect(delete.postAction, 'Delete');
        expect(delete.postActionKind, FileConverterPostAction.delete);
        expect(delete.jobInput['postAction'], 'Delete');
        expect(delete.description('ru'), contains('postAction=Delete'));
        expect(delete.description('en'), contains('postAction=Delete'));

        final unknown = _parseSingle('''
<Settings>
  <ConversionPreset Name="Unknown Action" OutputType="Png">
    <InputTypes>jpg</InputTypes>
    <InputPostConversionAction>SomethingElse</InputPostConversionAction>
  </ConversionPreset>
</Settings>
''');
        expect(unknown.postAction, 'None');
        expect(unknown.postActionKind, FileConverterPostAction.none);
      },
    );
  });

  group('FileConverterPresetCatalog: маппинг convert.file', () {
    test('MP4: To Mp4, To Mkv, Scale 720p/To Mp4, Scale 75%/To Mp4', () {
      final mp4 = _byName(presets, 'To Mp4');
      expect(mp4.targetFormat, 'mp4');
      expect(mp4.jobInput['videoCodec'], 'libx264');
      expect(mp4.jobInput['audioCodec'], 'aac');
      expect(mp4.jobInput['crf'], 21);
      expect(mp4.jobInput['preset'], 'medium');
      expect(mp4.jobInput['audioBitrateKbps'], 155);
      expect(mp4.jobInput.containsKey('width'), isFalse);

      final mkv = _byName(presets, 'To Mkv');
      expect(mkv.targetFormat, 'mkv');
      expect(mkv.jobInput['videoCodec'], 'libx264');
      expect(mkv.jobInput['audioCodec'], 'aac');
      expect(mkv.jobInput['crf'], 21);
      expect(mkv.jobInput['preset'], 'medium');
      expect(mkv.jobInput['audioBitrateKbps'], 155);

      final scale720 = _byName(presets, 'Scale 720p/To Mp4');
      expect(scale720.targetFormat, 'mp4');
      expect(scale720.outputFileNameTemplate, '(p)(f) (720p)');
      expect(scale720.jobInput['videoCodec'], 'libx264');
      expect(scale720.jobInput['audioCodec'], 'aac');
      expect(scale720.jobInput['crf'], 21);
      expect(scale720.jobInput['preset'], 'medium');
      expect(scale720.jobInput['audioBitrateKbps'], 128);
      expect(scale720.jobInput['width'], 1280);
      expect(scale720.jobInput['height'], 720);

      final scale720Mkv = _byName(presets, 'Scale 720p/To Mkv');
      expect(scale720Mkv.jobInput['width'], 1280);
      expect(scale720Mkv.jobInput['height'], 720);
      expect(scale720Mkv.jobInput['audioBitrateKbps'], 155);

      final scale1080Webm = _byName(presets, 'Scale 1080p/To Webm');
      expect(scale1080Webm.targetFormat, 'webm');
      expect(scale1080Webm.jobInput['videoCodec'], 'libvpx-vp9');
      expect(scale1080Webm.jobInput['audioCodec'], 'libvorbis');
      expect(scale1080Webm.jobInput['crf'], 23);
      expect(scale1080Webm.jobInput['audioBitrateKbps'], 160);
      expect(scale1080Webm.jobInput['width'], 1920);
      expect(scale1080Webm.jobInput['height'], 1080);
      expect(scale1080Webm.jobInput.containsKey('preset'), isFalse);

      final scale75 = _byName(presets, 'Scale 75%/To Mp4');
      expect(scale75.jobInput['crf'], 21);
      expect(scale75.jobInput['preset'], 'medium');
      expect(scale75.jobInput['audioBitrateKbps'], 155);
      expect(scale75.jobInput.containsKey('width'), isFalse);
      expect(scale75.jobInput.containsKey('height'), isFalse);
      expect(scale75.settings['VideoScale'], '0.75');
      expect(scale75.description('ru'), contains('VideoScale'));
      expect(scale75.description('ru'), contains('75%'));

      final rotate = _byName(presets, 'Rotate left/To Mp4');
      expect(rotate.targetFormat, 'mp4');
      expect(rotate.jobInput['crf'], 21);
      expect(rotate.jobInput.containsKey('width'), isFalse);
      expect(rotate.settings['VideoRotation'], '90');
      expect(rotate.jobInput.containsKey('rotate'), isFalse);
      expect(rotate.jobInput.containsKey('VideoRotation'), isFalse);
      expect(rotate.description('ru'), contains('VideoRotation'));
      expect(rotate.description('ru'), contains('90'));
    });

    test('Webm/Ogv/Avi: кодеки и допустимые параметры', () {
      final webm = _byName(presets, 'To Webm');
      expect(webm.targetFormat, 'webm');
      expect(webm.jobInput['videoCodec'], 'libvpx-vp9');
      expect(webm.jobInput['audioCodec'], 'libvorbis');
      expect(webm.jobInput['crf'], 23);
      expect(webm.jobInput['audioBitrateKbps'], 160);

      final ogv = _byName(presets, 'To Ogv');
      expect(ogv.targetFormat, 'ogv');
      expect(ogv.jobInput['videoCodec'], 'libtheora');
      expect(ogv.jobInput['audioCodec'], 'libvorbis');
      expect(ogv.jobInput['audioBitrateKbps'], 160);
      expect(ogv.jobInput.containsKey('crf'), isFalse);
      expect(ogv.settings['VideoQuality'], '8');
      expect(ogv.description('ru'), contains('VideoQuality'));

      final avi = _byName(presets, 'To Avi');
      expect(avi.targetFormat, 'avi');
      expect(avi.jobInput['videoCodec'], 'mpeg4');
      expect(avi.jobInput['audioCodec'], 'libmp3lame');
      expect(avi.jobInput['audioBitrateKbps'], 190);
      expect(avi.jobInput.containsKey('crf'), isFalse);
      expect(avi.settings['AudioBitrate'], '190');
    });

    test('GIF: кадры в секунду из VideoFramesPerSecond', () {
      final gif = _byName(presets, 'To Gif');
      expect(gif.targetFormat, 'gif');
      expect(gif.jobInput['frameRate'], 15);
      expect(gif.jobInput.keys.toSet(), <String>{'targetFormat', 'frameRate'});

      final lowGif = _byName(presets, 'To Gif (low quality)');
      expect(lowGif.targetFormat, 'gif');
      expect(lowGif.jobInput['frameRate'], 10);
      expect(lowGif.settings['VideoScale'], '0.75');
      expect(lowGif.description('ru'), contains('VideoScale'));
    });

    test('MP3/WAV/FLAC/OGG/AAC: аудио-параметры', () {
      final mp3 = _byName(presets, 'To Mp3');
      expect(mp3.targetFormat, 'mp3');
      expect(mp3.jobInput['audioCodec'], 'libmp3lame');
      expect(mp3.jobInput['audioBitrateKbps'], 190);
      expect(mp3.jobInput.containsKey('sampleRate'), isFalse);
      expect(mp3.jobInput.containsKey('videoCodec'), isFalse);
      expect(mp3.settings['AudioEncodingMode'], 'Mp3VBR');

      final wav = _byName(presets, 'To Wav');
      expect(wav.targetFormat, 'wav');
      expect(wav.jobInput['audioCodec'], 'pcm_s16le');
      expect(wav.jobInput.containsKey('audioBitrateKbps'), isFalse);

      final flac = _byName(presets, 'To Flac');
      expect(flac.targetFormat, 'flac');
      expect(flac.jobInput['audioCodec'], 'flac');
      expect(flac.jobInput.keys.toSet(), <String>{
        'targetFormat',
        'audioCodec',
      });

      final ogg = _byName(presets, 'To Ogg');
      expect(ogg.targetFormat, 'ogg');
      expect(ogg.jobInput['audioCodec'], 'libvorbis');
      expect(ogg.jobInput['audioBitrateKbps'], 160);

      final aac = _byName(presets, 'To Aac');
      expect(aac.targetFormat, 'aac');
      expect(aac.jobInput['audioCodec'], 'aac');
      expect(aac.jobInput['audioBitrateKbps'], 128);

      final lowMp3 = _byName(presets, 'To low bitrate Mp3');
      expect(lowMp3.jobInput['audioCodec'], 'libmp3lame');
      expect(lowMp3.jobInput['audioBitrateKbps'], 32);
      expect(lowMp3.jobInput['sampleRate'], 44100);

      final wav48 = _byName(presets, 'To 48k sample rate Wav');
      expect(wav48.jobInput['audioCodec'], 'pcm_s16le');
      expect(wav48.jobInput['sampleRate'], 48000);

      final tempoSlow = _byName(presets, 'Tempo - Pitch/To Mp3 (25% slower)');
      expect(tempoSlow.jobInput['audioCodec'], 'libmp3lame');
      expect(tempoSlow.jobInput['audioBitrateKbps'], 192);
      expect(tempoSlow.outputFileNameTemplate, '(p)(f) (slow)');

      final pitchedMinus = _byName(
        presets,
        'Tempo - Pitch/To Mp3 (pitched -1st)',
      );
      final pitchedPlus = _byName(
        presets,
        'Tempo - Pitch/To Mp3 (pitched +1st)',
      );
      expect(pitchedMinus.id, isNot(pitchedPlus.id));
      expect(pitchedPlus.jobInput['audioBitrateKbps'], 175);
    });

    test('PNG/Webp/Jpg/Avif/Ico/Pdf: изображения и качество', () {
      final png = _byName(presets, 'To Png');
      expect(png.targetFormat, 'png');
      expect(png.jobInput, <String, Object?>{'targetFormat': 'png'});

      final webp = _byName(presets, 'To Webp');
      expect(webp.targetFormat, 'webp');
      expect(webp.jobInput['quality'], 40);
      expect(webp.jobInput.containsKey('width'), isFalse);

      final avif = _byName(presets, 'To Avif');
      expect(avif.targetFormat, 'avif');
      expect(avif.jobInput['quality'], 50);

      final jpg = _byName(presets, 'To Jpg');
      expect(jpg.targetFormat, 'jpg');
      expect(jpg.jobInput['quality'], 40);

      final ico = _byName(presets, 'To Ico');
      expect(ico.targetFormat, 'ico');
      expect(ico.jobInput, <String, Object?>{'targetFormat': 'ico'});

      final pdf = _byName(presets, 'To Pdf');
      expect(pdf.targetFormat, 'pdf');
      expect(pdf.jobInput, <String, Object?>{'targetFormat': 'pdf'});

      final scalePng = _byName(presets, 'Scale 75%/To Png');
      expect(scalePng.outputFileNameTemplate, '(p)(f)-small');
      expect(scalePng.jobInput, <String, Object?>{'targetFormat': 'png'});
      expect(scalePng.description('ru'), contains('ImageScale'));
      expect(scalePng.description('ru'), contains('75%'));

      final rotateJpg = _byName(presets, 'Rotate right/To Jpg');
      expect(rotateJpg.jobInput['quality'], 40);
      expect(rotateJpg.settings['ImageRotation'], '270');
      expect(rotateJpg.jobInput.containsKey('rotate'), isFalse);
      expect(rotateJpg.description('ru'), contains('ImageRotation'));
      expect(rotateJpg.description('ru'), contains('270'));

      final paged = _byName(presets, 'To Png (paged)');
      expect(paged.outputFileNameTemplate, '(p)(f) (n:i) of (n:c)');
      expect(paged.targetFormat, 'png');
    });

    test('Extract DVD/CDA: шаблоны имён и параметры', () {
      final dvdMp4 = _byName(presets, 'Extract DVD to Mp4');
      expect(dvdMp4.inputExtensions, <String>['vob']);
      expect(dvdMp4.outputFileNameTemplate, r'(p:v)DVD Extraction\(f)');
      expect(dvdMp4.targetFormat, 'mp4');
      expect(dvdMp4.jobInput['crf'], 21);
      expect(dvdMp4.jobInput['audioBitrateKbps'], 155);

      final dvdFlac = _byName(presets, 'Extract DVD to Flac');
      expect(dvdFlac.outputFileNameTemplate, r'(p:m)DVD Extraction\(f)');
      expect(dvdFlac.targetFormat, 'flac');
      expect(dvdFlac.jobInput['audioCodec'], 'flac');

      final cdaMp3 = _byName(presets, 'Extract CDA to Mp3');
      expect(cdaMp3.inputExtensions, <String>['cda']);
      expect(cdaMp3.targetFormat, 'mp3');
      expect(cdaMp3.jobInput['audioCodec'], 'libmp3lame');
      expect(cdaMp3.jobInput['audioBitrateKbps'], 225);
    });

    test(
      'все пресеты дают допустимый targetFormat и валидные ключи jobInput',
      () {
        const lossyAudio = <String>{'mp3', 'ogg', 'aac'};
        const losslessAudio = <String>{'wav', 'flac'};
        const audioTargets = <String>{...lossyAudio, ...losslessAudio};
        const imageTargets = <String>{
          'png',
          'jpg',
          'jpeg',
          'webp',
          'avif',
          'ico',
        };
        const videoTargets = <String>{'mp4', 'mkv', 'webm', 'ogv', 'avi'};
        var supported = 0;
        final skipped = <String>[];
        for (final preset in presets) {
          final target = preset.targetFormat;
          expect(
            ConversionRegistry.outputExtensions,
            contains(target),
            reason: '${preset.sourceName}: неизвестный targetFormat $target',
          );
          expect(target, preset.outputType.toLowerCase());
          for (final key in preset.jobInput.keys) {
            expect(
              FileConverterPresetCatalog.jobInputKeys,
              contains(key),
              reason: '${preset.sourceName}: недопустимый ключ $key',
            );
          }
          final input = preset.jobInput;
          final crf = input['crf'];
          if (crf != null) {
            expect(crf, isA<int>(), reason: preset.sourceName);
            final codec = '${input['videoCodec'] ?? ''}';
            final maxCrf =
                const <String>{
                  'libvpx-vp9',
                  'libaom-av1',
                  'libsvtav1',
                  'libvvenc',
                }.contains(codec)
                ? 63
                : 51;
            expect(crf, inInclusiveRange(0, maxCrf), reason: preset.sourceName);
          }
          final presetValue = input['preset'];
          if (presetValue != null) {
            expect(presetValue, isA<String>());
            expect(
              const <String>[
                'ultrafast',
                'superfast',
                'veryfast',
                'faster',
                'fast',
                'medium',
                'slow',
                'slower',
                'veryslow',
                'placebo',
              ],
              contains(presetValue),
              reason: preset.sourceName,
            );
          }
          final bitrate = input['audioBitrateKbps'];
          if (bitrate != null) {
            expect(bitrate, isA<int>());
            expect(
              bitrate,
              inInclusiveRange(8, 512),
              reason: preset.sourceName,
            );
          }
          final sampleRate = input['sampleRate'];
          if (sampleRate != null) {
            expect(sampleRate, isA<int>());
            expect(
              sampleRate,
              inInclusiveRange(8000, 192000),
              reason: preset.sourceName,
            );
          }
          final frameRate = input['frameRate'];
          if (frameRate != null) {
            expect(frameRate, isA<num>());
            expect(
              frameRate,
              inInclusiveRange(1, 240),
              reason: preset.sourceName,
            );
          }
          for (final key in const <String>['width', 'height']) {
            final dimension = input[key];
            if (dimension != null) {
              expect(dimension, isA<int>());
              expect(
                dimension,
                inInclusiveRange(1, 16384),
                reason: '${preset.sourceName}: $key',
              );
            }
          }
          final quality = input['quality'];
          if (quality != null) {
            expect(quality, isA<int>());
            expect(
              quality,
              inInclusiveRange(1, 100),
              reason: preset.sourceName,
            );
          }
          if (audioTargets.contains(target)) {
            for (final key in const <String>[
              'videoCodec',
              'crf',
              'preset',
              'frameRate',
              'width',
              'height',
              'quality',
            ]) {
              expect(
                input.containsKey(key),
                isFalse,
                reason: '${preset.sourceName}: $key не применим к аудио',
              );
            }
            expect(
              input['audioCodec'],
              isA<String>(),
              reason: preset.sourceName,
            );
            if (losslessAudio.contains(target)) {
              expect(
                input.containsKey('audioBitrateKbps'),
                isFalse,
                reason: '${preset.sourceName}: битрейт не применим к lossless',
              );
            }
          }
          if (imageTargets.contains(target)) {
            for (final key in const <String>[
              'videoCodec',
              'audioCodec',
              'crf',
              'preset',
              'frameRate',
              'sampleRate',
              'audioBitrateKbps',
            ]) {
              expect(
                input.containsKey(key),
                isFalse,
                reason: '${preset.sourceName}: $key не применим к изображению',
              );
            }
          }
          if (videoTargets.contains(target)) {
            expect(
              input['videoCodec'],
              isA<String>(),
              reason: preset.sourceName,
            );
            expect(
              input['audioCodec'],
              isA<String>(),
              reason: preset.sourceName,
            );
            expect(input.containsKey('quality'), isFalse);
          }
          if (target == 'gif') {
            expect(
              input.keys.toSet(),
              everyElement(isIn(<String>{'targetFormat', 'frameRate'})),
            );
          }
          if (target == 'pdf') {
            expect(input.keys.toSet(), <String>{'targetFormat'});
          }

          final hasRoute = preset.inputExtensions.any(
            (extension) =>
                ConversionRegistry.routesFor(extension, target).isNotEmpty,
          );
          if (hasRoute) {
            supported++;
          } else {
            skipped.add(preset.sourceName);
          }
        }
        // 8 пресетов Extract DVD/CDA используют vob/cda вне матрицы реестра;
        // остальные 71 имеют хотя бы один маршрут input → target.
        expect(supported, greaterThanOrEqualTo(70));
        expect(
          skipped.length,
          lessThanOrEqualTo(9),
          reason: 'пропущены: $skipped',
        );
        expect(skipped.length, presets.length - supported);
        expect(ConversionRegistry.routesFor('mp4', 'mp4'), isEmpty);
        expect(ConversionRegistry.routesFor('mp4', 'mp3'), isNotEmpty);
        expect(ConversionRegistry.routesFor('jpg', 'png'), isNotEmpty);
        expect(ConversionRegistry.routesFor('wav', 'flac'), isNotEmpty);
      },
    );

    test('неизвестные и невалидные настройки не попадают в jobInput', () {
      final preset = _parseSingle('''
<Settings>
  <ConversionPreset Name="Weird" OutputType="Mp4">
    <InputTypes>mp4</InputTypes>
    <Settings Key="CustomUnknown" Value="42" />
    <Settings Key="AudioBitrate" Value="9999" />
    <Settings Key="VideoQuality" Value="999" />
    <Settings Key="VideoRotation" Value="45" />
    <Settings Key="VideoEncodingSpeed" Value="Oblivion" />
  </ConversionPreset>
</Settings>
''');
      expect(preset.settings['CustomUnknown'], '42');
      expect(preset.settings['VideoRotation'], '45');
      for (final key in preset.jobInput.keys) {
        expect(FileConverterPresetCatalog.jobInputKeys, contains(key));
      }
      expect(preset.jobInput.containsKey('audioBitrateKbps'), isFalse);
      expect(preset.jobInput.containsKey('crf'), isFalse);
      expect(preset.jobInput.containsKey('preset'), isFalse);
      expect(preset.jobInput.containsKey('CustomUnknown'), isFalse);
      expect(preset.description('ru'), contains('CustomUnknown=42'));
      expect(preset.description('en'), contains('CustomUnknown=42'));
      expect(preset.description('ru'), contains('VideoRotation'));
      expect(preset.description('ru'), contains('45'));
    });
  });

  group('FileConverterPresetCatalog: OutputFileNameTemplate', () {
    test('разбирает шаблоны и известные токены донора', () {
      final mp4 = _byName(presets, 'To Mp4 (24fps)');
      expect(mp4.outputFileNameTemplate, '(p)(f) (24fps)');
      expect(mp4.outputFileNameTemplateTokens, <String>['p', 'f']);

      final paged = _byName(presets, 'To Png (paged)');
      expect(paged.outputFileNameTemplate, '(p)(f) (n:i) of (n:c)');
      expect(paged.outputFileNameTemplateTokens, <String>[
        'p',
        'f',
        'n:i',
        'n:c',
      ]);

      final dvd = _byName(presets, 'Extract DVD to Flac');
      expect(dvd.outputFileNameTemplate, r'(p:m)DVD Extraction\(f)');
      expect(dvd.outputFileNameTemplateTokens, <String>['p:m', 'f']);

      expect(
        FileConverterPresetCatalog.templateTokens('(d:yyyy-MM-dd)-(f)-(d0)'),
        <String>['d:yyyy-MM-dd', 'f', 'd0'],
      );
    });

    test('строит путь результата для (p)(f) (24fps)', () {
      final mp4 = _byName(presets, 'To Mp4 (24fps)');
      final root = p.join(Directory.systemTemp.path, 'of_preset_tpl');
      final input = p.join(root, 'clips', 'clip.mp4');
      final output = mp4.previewOutputPath(
        inputPath: input,
        now: DateTime(2027, 1, 1),
      );
      expect(output, p.join(root, 'clips', 'clip (24fps).mp4'));
    });

    test('поддерживает токены (F)/(i)/(I)/(o)/(O)/(n:i)/(n:c)/(dN) и дату', () {
      final root = p.join(Directory.systemTemp.path, 'of_preset_tpl');
      final input = p.join(root, 'Music', 'Album', 'Song.MP4');
      final output = FileConverterPresetCatalog.renderOutputPath(
        template:
            r'(p)(F) (d:yyyy-MM-dd) (n:i)-(n:c) (i)-(o)-(I)-(O)-(d0)-(d1)',
        inputPath: input,
        outputExtension: 'PNG',
        numberIndex: 2,
        numberMax: 5,
        now: DateTime(2027, 1, 2, 3, 4, 5),
      );
      expect(
        output,
        p.join(
          root,
          'Music',
          'Album',
          'SONG 2027-01-02 2-5 MP4-png-MP4-PNG-Album-Music.png',
        ),
      );
    });

    test('спец-каталоги (p:v)/(p:m)/(p:d)/(p:p) и пустой шаблон', () {
      final root = p.join(Directory.systemTemp.path, 'of_preset_tpl2');
      final sep = p.separator;
      final dvd = _byName(presets, 'Extract DVD to Mp4');
      final dvdOutput = dvd.previewOutputPath(
        inputPath: p.join(root, 'in', 'movie.vob'),
        videosDir: p.join(root, 'Videos'),
        now: DateTime(2027, 1, 1),
      );
      expect(
        dvdOutput,
        '${p.join(root, 'Videos')}${sep}DVD Extraction${sep}movie.mp4',
      );
      final cda = _byName(presets, 'Extract CDA to Flac');
      final cdaOutput = cda.previewOutputPath(
        inputPath: p.join(root, 'in', 'Track01.cda'),
        musicDir: p.join(root, 'Music'),
      );
      expect(
        cdaOutput,
        '${p.join(root, 'Music')}${sep}CDA Extraction${sep}Track01.flac',
      );

      final documents = p.join(root, 'Docs');
      final pictures = p.join(root, 'Pics');
      final special = FileConverterPresetCatalog.renderOutputPath(
        template: r'(p:documents)(f)-(p:pictures)(f)',
        inputPath: p.join(root, 'x', 'q.txt'),
        outputExtension: 'pdf',
        documentsDir: documents,
        picturesDir: pictures,
      );
      expect(special, '$documents${sep}q-$pictures${sep}q.pdf');

      final fallback = FileConverterPresetCatalog.renderOutputPath(
        template: '',
        inputPath: p.join(root, 'a', 'b.mov'),
        outputExtension: 'mkv',
      );
      expect(fallback, p.join(root, 'a', 'b.mkv'));
    });

    test('использует текущую дату, если она не передана, и не падает на 0', () {
      final root = p.join(Directory.systemTemp.path, 'of_preset_tpl3');
      final png = _byName(presets, 'To Png (paged)');
      final output = png.previewOutputPath(
        inputPath: p.join(root, 'doc.pdf'),
        numberIndex: 1,
        numberMax: 3,
      );
      expect(output, p.join(root, 'doc 1 of 3.png'));
    });
  });
}
