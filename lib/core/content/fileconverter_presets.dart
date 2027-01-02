import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

/// Пост-действие над исходным файлом после успешной конвертации
/// (`InputPostConversionAction` из File Converter).
enum FileConverterPostAction {
  none('None'),
  moveInArchiveFolder('MoveInArchiveFolder'),
  delete('Delete');

  const FileConverterPostAction(this.donorValue);

  /// Значение, используемое в XML донора и в параметрах задания.
  final String donorValue;

  static FileConverterPostAction parse(String? raw) {
    final value = (raw ?? '').trim().toLowerCase();
    for (final action in values) {
      if (action.donorValue.toLowerCase() == value ||
          action.name.toLowerCase() == value) {
        return action;
      }
    }
    return none;
  }
}

/// Пресет конвертации, разобранный из XML-файла File Converter (донор).
///
/// Скопированные XML лежат в `assets/donor/fileconverter/`:
/// * `Settings.default.xml` — побайтовая копия
///   `donors/FileConverter/Application/FileConverter/Settings.default.xml`
///   (76 встроенных пресетов);
/// * `To24fpsMp4.xml`, `To48kSampleRateWav.xml`, `ToLowBitrateMp3.xml` —
///   3 образца из `donors/FileConverter/PresetSamples/` (см.
///   `assets/fonts/DONORS.md`).
///
/// В приложении пресет превращается в параметры задания `convert.file`
/// и доступен как быстрый пресет на главной/в медиа.
class FileConverterPreset {
  const FileConverterPreset({
    required this.id,
    required this.sourceName,
    required this.outputType,
    required this.titleRu,
    required this.titleEn,
    required this.descriptionRu,
    required this.descriptionEn,
    required this.inputExtensions,
    required this.settings,
    required this.ffmpegCustomCommand,
    required this.jobInput,
    this.outputFileNameTemplate = '(p)(f)',
    this.postAction = 'None',
  });

  final String id;

  /// Имя пресета из донора (`To Mp4 (24fps)` и т. п.).
  final String sourceName;

  /// Выходной тип из донора (`Mp4`, `Mp3`, `Wav`).
  final String outputType;
  final String titleRu;
  final String titleEn;
  final String descriptionRu;
  final String descriptionEn;
  final List<String> inputExtensions;
  final Map<String, String> settings;
  final String? ffmpegCustomCommand;

  /// Шаблон имени результатного файла из `OutputFileNameTemplate`
  /// (например, `(p)(f) (24fps)`).
  final String outputFileNameTemplate;

  /// Каноническое значение `InputPostConversionAction` донора:
  /// `None`, `MoveInArchiveFolder` или `Delete`.
  final String postAction;

  /// Готовые параметры для задания `convert.file` (без `source`/`outputDir`).
  final Map<String, Object?> jobInput;

  /// Типизированное представление [postAction].
  FileConverterPostAction get postActionKind =>
      FileConverterPostAction.parse(postAction);

  /// Синоним [postAction] в терминах XML донора.
  String get inputPostConversionAction => postAction;

  /// Распознанные токены [outputFileNameTemplate] (без скобок).
  List<String> get outputFileNameTemplateTokens =>
      FileConverterPresetCatalog.templateTokens(outputFileNameTemplate);

  /// Пример пути результата по [outputFileNameTemplate] для [inputPath].
  ///
  /// Повторяет семантику `PathHelpers.GenerateFilePathFromTemplate` донора.
  String previewOutputPath({
    required String inputPath,
    String? outputExtension,
    int numberIndex = 1,
    int numberMax = 1,
    DateTime? now,
    String? documentsDir,
    String? musicDir,
    String? videosDir,
    String? picturesDir,
  }) {
    return FileConverterPresetCatalog.renderOutputPath(
      template: outputFileNameTemplate,
      inputPath: inputPath,
      outputExtension: (outputExtension ?? outputType).toLowerCase(),
      numberIndex: numberIndex,
      numberMax: numberMax,
      now: now,
      documentsDir: documentsDir,
      musicDir: musicDir,
      videosDir: videosDir,
      picturesDir: picturesDir,
    );
  }

  String title(String languageCode) => languageCode == 'en' ? titleEn : titleRu;
  String description(String languageCode) =>
      languageCode == 'en' ? descriptionEn : descriptionRu;

  /// Целевой формат конвертации.
  String get targetFormat =>
      '${jobInput['targetFormat'] ?? outputType}'.toLowerCase();

  /// Подходит ли файл с расширением [extension] под пресет.
  bool acceptsExtension(String extension) {
    final normalized = extension.trim().toLowerCase().replaceFirst('.', '');
    return inputExtensions.contains(normalized);
  }

  /// Полный ввод задания `convert.file` для запуска пресета.
  ///
  /// Дополняет [jobInput] (неизменяемый для обратной совместимости) шаблоном
  /// имени `outputFileNameTemplate`, если он отличается от стандартного
  /// `(p)(f)`, и номерами `(n:i)`/`(n:c)` при пакетном применении. `postAction`
  /// уже входит в [jobInput], когда отличается от `None`.
  Map<String, Object?> effectiveJobInput({
    int numberIndex = 1,
    int numberMax = 1,
    String? sourcePath,
    String? outputDir,
  }) {
    final result = <String, Object?>{
      for (final entry in jobInput.entries) entry.key: entry.value,
    };
    final trimmedTemplate = outputFileNameTemplate.trim();
    if (trimmedTemplate.isNotEmpty &&
        trimmedTemplate !=
            FileConverterPresetCatalog.defaultOutputFileNameTemplate) {
      result['outputFileNameTemplate'] = trimmedTemplate;
      final tokens = outputFileNameTemplateTokens;
      if (tokens.contains('n:i') && numberIndex > 1) {
        result['outputNumberIndex'] = numberIndex;
      }
      if (tokens.contains('n:c') && numberMax > 1) {
        result['outputNumberMax'] = numberMax;
      }
    }
    final source = sourcePath?.trim();
    if (source != null && source.isNotEmpty) result['source'] = source;
    final dir = outputDir?.trim();
    if (dir != null && dir.isNotEmpty) result['outputDir'] = dir;
    return result;
  }
}

/// Разбор и загрузка пресетов File Converter.
abstract final class FileConverterPresetCatalog {
  static const List<String> assetPaths = <String>[
    'assets/donor/fileconverter/Settings.default.xml',
    'assets/donor/fileconverter/To24fpsMp4.xml',
    'assets/donor/fileconverter/To48kSampleRateWav.xml',
    'assets/donor/fileconverter/ToLowBitrateMp3.xml',
  ];

  /// Стандартный шаблон имени результата донора (совпадает с обычным
  /// поведением `convert.file`: имя исходника + целевое расширение).
  static const String defaultOutputFileNameTemplate = '(p)(f)';

  /// Ключи `convert.file`, которые читает обработчик
  /// `lib/features/convert/convert_jobs.dart` (медиа/изображения/имена),
  /// плюс `targetFormat`, `postAction` (пост-обработка исходника) и
  /// `outputFileNameTemplate`/`outputNumberIndex`/`outputNumberMax`.
  static const Set<String> jobInputKeys = <String>{
    'targetFormat',
    'outputFileNameTemplate',
    'outputNumberIndex',
    'outputNumberMax',
    'videoCodec',
    'audioCodec',
    'crf',
    'preset',
    'width',
    'height',
    'audioBitrateKbps',
    'copyVideo',
    'copyAudio',
    'fastStart',
    'frameRate',
    'sampleRate',
    'startSeconds',
    'durationSeconds',
    'quality',
    'maxWidth',
    'maxHeight',
    'stripMetadata',
    'strip',
    'grayscale',
    'autoOrient',
    'postAction',
  };

  /// Допустимые пресеты кодирования (синхронизировано с
  /// `kFfmpegVideoPresets` в `lib/engines/media/ffmpeg_arguments.dart`).
  static const List<String> _videoEncodingPresets = <String>[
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
  ];

  static const Set<String> _videoTargets = <String>{
    'mp4',
    'mkv',
    'webm',
    'ogv',
    'avi',
  };
  static const Set<String> _audioTargets = <String>{
    'mp3',
    'wav',
    'flac',
    'ogg',
    'aac',
  };
  static const Set<String> _imageTargets = <String>{
    'png',
    'jpg',
    'jpeg',
    'webp',
    'avif',
    'ico',
  };
  static const Set<String> _internalSettingKeys = <String>{
    'EnableFFMPEGCustomCommand',
    'FFMPEGCustomCommand',
  };

  /// Три образца из донора оставляем первыми (быстрые пресеты на главной).
  static const Map<String, int> _curatedOrder = <String, int>{
    'to-48k-sample-rate-wav': 0,
    'to-low-bitrate-mp3': 1,
    'to-mp4-24fps': 2,
  };

  static const String _defaultTemplate = defaultOutputFileNameTemplate;

  /// Загружает пресеты из ассетов приложения (пути [assetPaths]).
  static Future<List<FileConverterPreset>> loadFromAssets() async {
    final xmlByPath = <String, String>{};
    for (final path in assetPaths) {
      xmlByPath[path] = await rootBundle.loadString(path);
    }
    return parseAll(xmlByPath);
  }

  /// Загружает пресеты из локальных файлов (удобно в тестах и скриптах).
  static Future<List<FileConverterPreset>> loadFromFiles(
    Iterable<File> files,
  ) async {
    final xmlByPath = <String, String>{};
    for (final file in files) {
      xmlByPath[file.path] = await file.readAsString();
    }
    return parseAll(xmlByPath);
  }

  /// Разбирает несколько XML-документов и возвращает пресеты.
  ///
  /// Три образца донора (`to-48k-sample-rate-wav`, `to-low-bitrate-mp3`,
  /// `to-mp4-24fps`) идут первыми (быстрые пресеты на главной), остальные —
  /// по идентификатору.
  static List<FileConverterPreset> parseAll(Map<String, String> xmlByPath) {
    final presets = <FileConverterPreset>[];
    final usedIds = <String>{};
    final sortedPaths = xmlByPath.keys.toList(growable: false)..sort();
    for (final path in sortedPaths) {
      presets.addAll(
        _parseXmlInternal(xmlByPath[path]!, sourcePath: path, usedIds: usedIds),
      );
    }
    presets.sort((a, b) {
      final rankA = _curatedOrder[a.id] ?? _curatedOrder.length;
      final rankB = _curatedOrder[b.id] ?? _curatedOrder.length;
      if (rankA != rankB) return rankA.compareTo(rankB);
      return a.id.compareTo(b.id);
    });
    return List<FileConverterPreset>.unmodifiable(presets);
  }

  /// Разбирает один XML-документ File Converter.
  static List<FileConverterPreset> parseXml(
    String xml, {
    String sourcePath = '',
  }) {
    return _parseXmlInternal(xml, sourcePath: sourcePath, usedIds: <String>{});
  }

  static List<FileConverterPreset> _parseXmlInternal(
    String xml, {
    required String sourcePath,
    required Set<String> usedIds,
  }) {
    final document = XmlDocument.parse(xml);
    final presets = <FileConverterPreset>[];
    for (final element in document.findAllElements('ConversionPreset')) {
      final sourceName = (element.getAttribute('Name') ?? '').trim();
      final outputType = (element.getAttribute('OutputType') ?? '').trim();
      if (sourceName.isEmpty || outputType.isEmpty) continue;
      final inputTypes = _parseInputTypes(element);
      final settings = _parseSettings(element);
      final rawTemplate = _directChildText(element, 'OutputFileNameTemplate');
      final template = rawTemplate == null || rawTemplate.isEmpty
          ? _defaultTemplate
          : rawTemplate;
      final postAction = FileConverterPostAction.parse(
        _directChildText(element, 'InputPostConversionAction'),
      ).donorValue;
      final rawCommand = settings['FFMPEGCustomCommand']?.trim();
      final command = rawCommand == null || rawCommand.isEmpty
          ? null
          : rawCommand;
      final effectiveCommand = _isCustomCommandEnabled(settings)
          ? command
          : null;
      final id = _uniqueId(_slug(sourceName), usedIds);
      final mapping = _mapToJobInput(
        outputType: outputType,
        settings: settings,
        command: effectiveCommand,
        postAction: postAction,
      );
      final localized = _localizedCopy(
        id: id,
        sourceName: sourceName,
        outputType: outputType,
        mapped: mapping,
      );
      presets.add(
        FileConverterPreset(
          id: id,
          sourceName: sourceName,
          outputType: outputType,
          titleRu: localized.ruTitle,
          titleEn: localized.enTitle,
          descriptionRu: localized.ruDescription,
          descriptionEn: localized.enDescription,
          inputExtensions: List<String>.unmodifiable(inputTypes),
          settings: Map<String, String>.unmodifiable(settings),
          ffmpegCustomCommand: command,
          jobInput: Map<String, Object?>.unmodifiable(mapping.jobInput),
          outputFileNameTemplate: template,
          postAction: postAction,
        ),
      );
    }
    return List<FileConverterPreset>.unmodifiable(presets);
  }

  /// Нормализует список входных расширений: несколько `<InputTypes>`,
  /// многострочный текст, запятые/точки с запятой, верхний регистр и точка.
  static List<String> _parseInputTypes(XmlElement element) {
    final result = <String>[];
    final seen = <String>{};
    for (final node in element.findElements('InputTypes')) {
      for (final raw in node.innerText.split(RegExp(r'[\s,;]+'))) {
        var value = raw.trim().toLowerCase();
        while (value.startsWith('.')) {
          value = value.substring(1);
        }
        if (value.isEmpty) continue;
        if (seen.add(value)) result.add(value);
      }
    }
    return result;
  }

  static Map<String, String> _parseSettings(XmlElement element) {
    final settings = <String, String>{};
    for (final node in element.findElements('Settings')) {
      final rawKey = (node.getAttribute('Key') ?? '').trim();
      if (rawKey.isEmpty) continue;
      final key = switch (rawKey) {
        'Bitrate' => 'AudioBitrate',
        'Encoding' => 'AudioEncodingMode',
        _ => rawKey,
      };
      settings[key] = (node.getAttribute('Value') ?? '').trim();
    }
    return settings;
  }

  static String? _directChildText(XmlElement element, String localName) {
    for (final child in element.childElements) {
      if (child.name.local == localName) return child.innerText.trim();
    }
    return null;
  }

  static bool _isCustomCommandEnabled(Map<String, String> settings) {
    final raw = settings['EnableFFMPEGCustomCommand'];
    if (raw == null || raw.trim().isEmpty) return true;
    final value = raw.trim().toLowerCase();
    return value != 'false' && value != '0' && value != 'no';
  }

  static String _slug(String value) {
    final normalized = value.toLowerCase().replaceAll('+', ' plus ');
    final buffer = StringBuffer();
    for (final rune in normalized.runes) {
      final char = String.fromCharCode(rune);
      if (RegExp(r'[a-z0-9]').hasMatch(char)) {
        buffer.write(char);
      } else if (buffer.isNotEmpty && !buffer.toString().endsWith('-')) {
        buffer.write('-');
      }
    }
    return buffer
        .toString()
        .replaceAll(RegExp(r'-+$'), '')
        .replaceAll(RegExp(r'^-+'), '');
  }

  static String _uniqueId(String base, Set<String> usedIds) {
    final seed = base.isEmpty ? 'preset' : base;
    if (usedIds.add(seed)) return seed;
    var index = 2;
    while (!usedIds.add('$seed-$index')) {
      index++;
    }
    return '$seed-$index';
  }

  /* ------------------------------------------------ mapping to convert.file */

  static _PresetMapping _mapToJobInput({
    required String outputType,
    required Map<String, String> settings,
    required String? command,
    required String postAction,
  }) {
    final target = outputType.trim().toLowerCase();
    final mapped = <String, Object?>{'targetFormat': target};
    final summaryNotesRu = <String>[];
    final summaryNotesEn = <String>[];
    final notesRu = <String>[];
    final notesEn = <String>[];
    final args = _commandTokens(command);
    final handled = <String>{..._internalSettingKeys};

    int? intSetting(String key) {
      if (!settings.containsKey(key)) return null;
      handled.add(key);
      final raw = settings[key]!.trim();
      if (raw.isEmpty) return null;
      return int.tryParse(raw);
    }

    double? doubleSetting(String key) {
      if (!settings.containsKey(key)) return null;
      handled.add(key);
      final raw = settings[key]!.trim();
      if (raw.isEmpty) return null;
      return double.tryParse(raw.replaceAll(',', '.'));
    }

    bool? boolSetting(String key) {
      if (!settings.containsKey(key)) return null;
      handled.add(key);
      final raw = settings[key]!.trim().toLowerCase();
      if (raw.isEmpty) return null;
      if (raw == 'true' || raw == '1' || raw == 'yes') return true;
      if (raw == 'false' || raw == '0' || raw == 'no') return false;
      return null;
    }

    String? stringSetting(String key) {
      if (!settings.containsKey(key)) return null;
      handled.add(key);
      final raw = settings[key]!.trim();
      return raw.isEmpty ? null : raw;
    }

    if (_videoTargets.contains(target)) {
      final defaultVideo = switch (target) {
        'webm' => 'libvpx-vp9',
        'ogv' => 'libtheora',
        'avi' => 'mpeg4',
        _ => 'libx264',
      };
      final defaultAudio = switch (target) {
        'webm' || 'ogv' => 'libvorbis',
        'avi' => 'libmp3lame',
        _ => 'aac',
      };
      final commandVideo = _canonicalVideoCodec(
        _stringAfterAny(args, const <String>['-c:v', '-codec:v', '-vcodec']),
      );
      final videoCodec = commandVideo.isEmpty ? defaultVideo : commandVideo;
      mapped['videoCodec'] = videoCodec;

      final enableAudio = boolSetting('EnableAudio') ?? true;
      final commandNoAudio = args.contains('-an');
      if (!enableAudio || commandNoAudio) {
        _addNote(
          notesRu,
          notesEn,
          'без аудио${enableAudio ? '' : ' (EnableAudio=False)'}',
          'no audio${enableAudio ? '' : ' (EnableAudio=False)'}',
        );
        final channels = intSetting('AudioChannelCount');
        if (channels != null && channels > 0) {
          _addNote(
            notesRu,
            notesEn,
            'каналов $channels (AudioChannelCount)',
            'channels $channels (AudioChannelCount)',
          );
        }
      } else {
        final commandAudio = _canonicalAudioCodec(
          _stringAfterAny(args, const <String>['-c:a', '-codec:a', '-acodec']),
        );
        final audioCodec = commandAudio.isEmpty ? defaultAudio : commandAudio;
        mapped['audioCodec'] = audioCodec;
        final bitrate =
            _validAudioBitrate(_bitrateAfter(args, '-b:a')) ??
            _validAudioBitrate(intSetting('AudioBitrate'));
        if (bitrate != null) mapped['audioBitrateKbps'] = bitrate;
        final sampleRate = _validSampleRate(_intAfter(args, '-ar'));
        if (sampleRate != null) mapped['sampleRate'] = sampleRate;
        final settingChannels = intSetting('AudioChannelCount');
        final commandChannels = _intAfter(args, '-ac');
        if (settingChannels != null && settingChannels > 0) {
          _addNote(
            notesRu,
            notesEn,
            'каналов $settingChannels (AudioChannelCount)',
            'channels $settingChannels (AudioChannelCount)',
          );
        } else if (commandChannels != null && commandChannels > 0) {
          _addNote(
            notesRu,
            notesEn,
            'каналов $commandChannels',
            'channels $commandChannels',
          );
        }
      }

      final videoQuality = intSetting('VideoQuality');
      final crfFromCommand = _intAfter(args, '-crf');
      final maxCrf = _maxCrfForCodec(videoCodec);
      final supportsCrf =
          target == 'mp4' || target == 'mkv' || target == 'webm';
      int? crf;
      if (supportsCrf) {
        if (crfFromCommand != null &&
            crfFromCommand >= 0 &&
            crfFromCommand <= maxCrf) {
          crf = crfFromCommand;
        } else if (videoQuality != null) {
          final computed = target == 'webm'
              ? 63 - videoQuality
              : 51 - videoQuality;
          if (computed >= 0 && computed <= maxCrf) {
            crf = computed;
          } else {
            _addNote(
              notesRu,
              notesEn,
              'качество видео $videoQuality (VideoQuality)',
              'video quality $videoQuality (VideoQuality)',
            );
          }
        }
      } else if (videoQuality != null) {
        _addNote(
          notesRu,
          notesEn,
          'качество видео $videoQuality (VideoQuality)',
          'video quality $videoQuality (VideoQuality)',
        );
      }
      if (crf != null) mapped['crf'] = crf;

      final encodingSpeed = stringSetting('VideoEncodingSpeed');
      final commandPreset = _stringAfterAny(args, const <String>['-preset']);
      if (target == 'mp4' || target == 'mkv') {
        final rawPreset = (commandPreset ?? encodingSpeed ?? '')
            .trim()
            .toLowerCase();
        if (rawPreset.isNotEmpty) {
          if (_videoEncodingPresets.contains(rawPreset)) {
            mapped['preset'] = rawPreset;
          } else {
            _addNote(
              notesRu,
              notesEn,
              'пресет $rawPreset (VideoEncodingSpeed)',
              'preset $rawPreset (VideoEncodingSpeed)',
            );
          }
        }
      } else if (encodingSpeed != null) {
        _addNote(
          notesRu,
          notesEn,
          'скорость кодирования $encodingSpeed (VideoEncodingSpeed)',
          'encoding speed $encodingSpeed (VideoEncodingSpeed)',
        );
      }

      final frameRateSetting = doubleSetting('VideoFramesPerSecond');
      final frameRate =
          _validFrameRate(_doubleAfter(args, '-r')) ??
          _validFrameRate(frameRateSetting);
      if (frameRate != null) mapped['frameRate'] = frameRate;

      final commandScale = _scaleFromArgs(args);
      final videoScale = doubleSetting('VideoScale');
      final mappedScaleWidth = commandScale == null
          ? null
          : _validDimension(commandScale.width);
      final mappedScaleHeight = commandScale == null
          ? null
          : _validDimension(commandScale.height);
      if (mappedScaleWidth != null && mappedScaleHeight != null) {
        mapped['width'] = mappedScaleWidth;
        mapped['height'] = mappedScaleHeight;
      } else if (videoScale != null && (videoScale - 1).abs() >= 0.005) {
        _addNote(
          notesRu,
          notesEn,
          'масштаб ${_formatPercent(videoScale)} (VideoScale)',
          'scale ${_formatPercent(videoScale)} (VideoScale)',
        );
      }

      final rotation = doubleSetting('VideoRotation');
      if (rotation != null && rotation.abs() >= 0.05) {
        _addNote(
          notesRu,
          notesEn,
          'поворот ${_formatAngle(rotation)}° (VideoRotation)',
          'rotation ${_formatAngle(rotation)}° (VideoRotation)',
        );
      }
    } else if (_audioTargets.contains(target)) {
      final defaultAudio = switch (target) {
        'mp3' => 'libmp3lame',
        'wav' => 'pcm_s16le',
        'flac' => 'flac',
        'ogg' => 'libvorbis',
        'aac' => 'aac',
        _ => 'aac',
      };
      final encodingMode = stringSetting('AudioEncodingMode');
      var audioCodec = _canonicalAudioCodec(
        _stringAfterAny(args, const <String>['-c:a', '-codec:a', '-acodec']),
      );
      if (audioCodec.isEmpty && target == 'wav' && encodingMode != null) {
        audioCodec = switch (encodingMode.toLowerCase()) {
          'wav8' => 'pcm_s8le',
          'wav16' => 'pcm_s16le',
          'wav24' => 'pcm_s24le',
          'wav32' => 'pcm_s32le',
          _ => '',
        };
        if (audioCodec.isEmpty) {
          _addNote(
            notesRu,
            notesEn,
            'режим $encodingMode (AudioEncodingMode)',
            'mode $encodingMode (AudioEncodingMode)',
          );
        }
      }
      if (audioCodec.isEmpty) audioCodec = defaultAudio;
      mapped['audioCodec'] = audioCodec;

      final audioBitrateSetting = intSetting('AudioBitrate');
      final lossless = target == 'wav' || target == 'flac';
      if (!lossless) {
        final bitrate =
            _validAudioBitrate(_bitrateAfter(args, '-b:a')) ??
            _validAudioBitrate(audioBitrateSetting);
        if (bitrate != null) mapped['audioBitrateKbps'] = bitrate;
      } else if (audioBitrateSetting != null && audioBitrateSetting > 0) {
        _addNote(
          notesRu,
          notesEn,
          'битрейт не применяется (AudioBitrate=$audioBitrateSetting)',
          'bitrate not applicable (AudioBitrate=$audioBitrateSetting)',
        );
      }
      final sampleRate = _validSampleRate(_intAfter(args, '-ar'));
      if (sampleRate != null) mapped['sampleRate'] = sampleRate;
      final settingChannels = intSetting('AudioChannelCount');
      final commandChannels = _intAfter(args, '-ac');
      if (settingChannels != null && settingChannels > 0) {
        _addNote(
          notesRu,
          notesEn,
          'каналов $settingChannels (AudioChannelCount)',
          'channels $settingChannels (AudioChannelCount)',
        );
      } else if (commandChannels != null && commandChannels > 0) {
        _addNote(
          notesRu,
          notesEn,
          'каналов $commandChannels',
          'channels $commandChannels',
        );
      }
      if (encodingMode != null && target != 'wav') {
        _addNote(
          notesRu,
          notesEn,
          'режим $encodingMode (AudioEncodingMode)',
          'mode $encodingMode (AudioEncodingMode)',
        );
      }
    } else if (target == 'gif') {
      final frameRateSetting = doubleSetting('VideoFramesPerSecond');
      final frameRate =
          _validFrameRate(_doubleAfter(args, '-r')) ??
          _validFrameRate(frameRateSetting);
      if (frameRate != null) mapped['frameRate'] = frameRate;
      final videoScale = doubleSetting('VideoScale');
      if (videoScale != null && (videoScale - 1).abs() >= 0.005) {
        _addNote(
          notesRu,
          notesEn,
          'масштаб ${_formatPercent(videoScale)} (VideoScale)',
          'scale ${_formatPercent(videoScale)} (VideoScale)',
        );
      }
      final rotation = doubleSetting('VideoRotation');
      if (rotation != null && rotation.abs() >= 0.05) {
        _addNote(
          notesRu,
          notesEn,
          'поворот ${_formatAngle(rotation)}° (VideoRotation)',
          'rotation ${_formatAngle(rotation)}° (VideoRotation)',
        );
      }
      final videoQuality = intSetting('VideoQuality');
      if (videoQuality != null) {
        _addNote(
          notesRu,
          notesEn,
          'качество видео $videoQuality (VideoQuality)',
          'video quality $videoQuality (VideoQuality)',
        );
      }
    } else if (_imageTargets.contains(target)) {
      final quality = intSetting('ImageQuality');
      if (quality != null) {
        if (quality >= 1 && quality <= 100) {
          mapped['quality'] = quality;
        } else {
          _addNote(
            notesRu,
            notesEn,
            'качество $quality (ImageQuality)',
            'quality $quality (ImageQuality)',
          );
        }
      }
      final maximumSize = intSetting('ImageMaximumSize');
      if (maximumSize != null && maximumSize > 0) {
        if (maximumSize >= 1 && maximumSize <= 16384) {
          mapped['maxWidth'] = maximumSize;
          mapped['maxHeight'] = maximumSize;
        } else {
          _addNote(
            notesRu,
            notesEn,
            'максимальный размер $maximumSize (ImageMaximumSize)',
            'maximum size $maximumSize (ImageMaximumSize)',
          );
        }
      }
      final imageScale = doubleSetting('ImageScale');
      if (imageScale != null && (imageScale - 1).abs() >= 0.005) {
        _addNote(
          notesRu,
          notesEn,
          'масштаб ${_formatPercent(imageScale)} (ImageScale)',
          'scale ${_formatPercent(imageScale)} (ImageScale)',
        );
      }
      final rotation = doubleSetting('ImageRotation');
      if (rotation != null && rotation.abs() >= 0.05) {
        _addNote(
          notesRu,
          notesEn,
          'поворот ${_formatAngle(rotation)}° (ImageRotation)',
          'rotation ${_formatAngle(rotation)}° (ImageRotation)',
        );
      }
      final clamp = boolSetting('ImageClampSizePowerOf2');
      if (clamp == true) {
        _addNote(
          notesRu,
          notesEn,
          'размер до степени двойки (ImageClampSizePowerOf2)',
          'size clamped to power of two (ImageClampSizePowerOf2)',
        );
      }
    }

    if (command != null && command.trim().isNotEmpty) {
      _addNote(
        notesRu,
        notesEn,
        'свои параметры FFmpeg (FFMPEGCustomCommand)',
        'custom FFmpeg parameters (FFMPEGCustomCommand)',
      );
    }
    if (postAction != FileConverterPostAction.none.donorValue) {
      mapped['postAction'] = postAction;
      final kind = FileConverterPostAction.parse(postAction);
      final noteRu = switch (kind) {
        FileConverterPostAction.moveInArchiveFolder => 'после конвертации: исходник в архив (postAction=MoveInArchiveFolder)',
        FileConverterPostAction.delete =>
          'после конвертации: удалить исходник (postAction=Delete)',
        FileConverterPostAction.none => '',
      };
      final noteEn = switch (kind) {
        FileConverterPostAction.moveInArchiveFolder => 'after conversion: move source to archive (postAction=MoveInArchiveFolder)',
        FileConverterPostAction.delete =>
          'after conversion: delete source (postAction=Delete)',
        FileConverterPostAction.none => '',
      };
      if (noteRu.isNotEmpty) {
        _addNote(notesRu, notesEn, noteRu, noteEn);
      }
    }
    final summary = _describeJobInput(mapped);
    summaryNotesRu.addAll(summary.ru);
    summaryNotesEn.addAll(summary.en);

    for (final entry in settings.entries) {
      if (handled.contains(entry.key)) continue;
      final value = entry.value.trim();
      if (value.isEmpty) continue;
      _addNote(notesRu, notesEn, '${entry.key}=$value', '${entry.key}=$value');
    }

    return (
      jobInput: mapped,
      notesRu: <String>[...summaryNotesRu, ...notesRu],
      notesEn: <String>[...summaryNotesEn, ...notesEn],
    );
  }

  static void _addNote(
    List<String> ru,
    List<String> en,
    String ruNote,
    String enNote,
  ) {
    if (ruNote.isNotEmpty) ru.add(ruNote);
    if (enNote.isNotEmpty) en.add(enNote);
  }

  static ({List<String> ru, List<String> en}) _describeJobInput(
    Map<String, Object?> input,
  ) {
    final ru = <String>[];
    final en = <String>[];
    final videoCodec = input['videoCodec'];
    if (videoCodec is String && videoCodec.isNotEmpty) {
      final label = _videoCodecLabel(videoCodec);
      ru.add('видео $label');
      en.add('video $label');
    }
    final crf = input['crf'];
    if (crf is int) {
      ru.add('CRF $crf');
      en.add('CRF $crf');
    }
    final preset = input['preset'];
    if (preset is String && preset.isNotEmpty) {
      ru.add('пресет $preset');
      en.add('preset $preset');
    }
    final width = input['width'];
    final height = input['height'];
    if (width is int && height is int && width > 0 && height > 0) {
      ru.add('масштаб $width×$height');
      en.add('scale $width×$height');
    } else if (width is int && width > 0) {
      ru.add('ширина $width');
      en.add('width $width');
    } else if (height is int && height > 0) {
      ru.add('высота $height');
      en.add('height $height');
    }
    final frameRate = input['frameRate'];
    if (frameRate is num && frameRate > 0) {
      final text = _formatNumber(frameRate.toDouble());
      ru.add('$text кадр/с');
      en.add('$text fps');
    }
    final audioCodec = input['audioCodec'];
    final audioLabel = audioCodec is String && audioCodec.isNotEmpty
        ? _audioCodecLabel(audioCodec)
        : null;
    final audioBitrate = input['audioBitrateKbps'];
    if (audioLabel != null && audioBitrate is int) {
      ru.add('аудио $audioLabel $audioBitrate кбит/с');
      en.add('audio $audioLabel $audioBitrate kbps');
    } else if (audioLabel != null) {
      ru.add('аудио $audioLabel');
      en.add('audio $audioLabel');
    } else if (audioBitrate is int) {
      ru.add('аудио $audioBitrate кбит/с');
      en.add('audio $audioBitrate kbps');
    }
    final sampleRate = input['sampleRate'];
    if (sampleRate is int) {
      ru.add('$sampleRate Гц');
      en.add('$sampleRate Hz');
    }
    final quality = input['quality'];
    if (quality is int) {
      ru.add('качество $quality');
      en.add('quality $quality');
    }
    final maxWidth = input['maxWidth'];
    final maxHeight = input['maxHeight'];
    if (maxWidth is int &&
        maxHeight is int &&
        maxWidth > 0 &&
        maxHeight > 0 &&
        maxWidth == maxHeight) {
      ru.add('до $maxWidth px');
      en.add('up to $maxWidth px');
    }
    return (ru: ru, en: en);
  }

  static String _videoCodecLabel(String codec) {
    return switch (codec) {
      'libx264' => 'H.264',
      'libx265' => 'H.265',
      'libvpx-vp9' => 'VP9',
      'libtheora' => 'Theora',
      'libaom-av1' || 'libsvtav1' => 'AV1',
      'mpeg4' => 'MPEG-4',
      'libvvenc' => 'H.266',
      _ => codec,
    };
  }

  static String _audioCodecLabel(String codec) {
    return switch (codec) {
      'aac' => 'AAC',
      'libmp3lame' => 'MP3',
      'libvorbis' => 'Vorbis',
      'libopus' => 'Opus',
      'flac' => 'FLAC',
      'pcm_s16le' ||
      'pcm_s24le' ||
      'pcm_s32le' ||
      'pcm_s8le' ||
      'pcm_s16be' => 'PCM',
      _ => codec,
    };
  }

  static String _canonicalVideoCodec(String? raw) {
    final value = (raw ?? '').trim().toLowerCase();
    return switch (value) {
      'h264' || 'avc' || 'x264' || 'libx264' => 'libx264',
      'h265' || 'hevc' || 'x265' || 'libx265' => 'libx265',
      'av1' || 'aom' || 'libaom-av1' => 'libaom-av1',
      'svtav1' || 'libsvtav1' => 'libsvtav1',
      'vp9' || 'libvpx-vp9' => 'libvpx-vp9',
      'vp8' || 'libvpx' => 'libvpx',
      'h266' || 'vvc' || 'libx266' || 'libvvenc' => 'libvvenc',
      'copy' => '',
      _ => value,
    };
  }

  static String _canonicalAudioCodec(String? raw) {
    final value = (raw ?? '').trim().toLowerCase();
    return switch (value) {
      'mp3' || 'lame' || 'libmp3lame' => 'libmp3lame',
      'aac' || 'm4a' => 'aac',
      'vorbis' || 'libvorbis' => 'libvorbis',
      'opus' || 'libopus' => 'libopus',
      'flac' => 'flac',
      'wav' || 'pcm' || 'pcm_s16le' => 'pcm_s16le',
      'copy' => '',
      _ => value,
    };
  }

  static int _maxCrfForCodec(String codec) {
    return const <String>{
          'libaom-av1',
          'libsvtav1',
          'libvpx-vp9',
          'libvvenc',
        }.contains(codec)
        ? 63
        : 51;
  }

  static int? _validAudioBitrate(int? value) {
    if (value == null || value < 8 || value > 512) return null;
    return value;
  }

  static int? _validSampleRate(int? value) {
    if (value == null || value < 8000 || value > 192000) return null;
    return value;
  }

  static double? _validFrameRate(double? value) {
    if (value == null || !value.isFinite || value < 1 || value > 240) {
      return null;
    }
    return value;
  }

  static int? _validDimension(int? value) {
    if (value == null || value < 1 || value > 16384) return null;
    return value;
  }

  static List<String> _commandTokens(String? command) {
    if (command == null || command.trim().isEmpty) return const <String>[];
    final tokens = <String>[];
    final buffer = StringBuffer();
    String? quote;
    for (final rune in command.trim().runes) {
      final char = String.fromCharCode(rune);
      if (quote != null) {
        if (char == quote) {
          quote = null;
        } else {
          buffer.write(char);
        }
        continue;
      }
      if (char == '"' || char == "'") {
        quote = char;
        continue;
      }
      if (RegExp(r'\s').hasMatch(char)) {
        if (buffer.isNotEmpty) {
          tokens.add(buffer.toString());
          buffer.clear();
        }
        continue;
      }
      buffer.write(char);
    }
    if (buffer.isNotEmpty) tokens.add(buffer.toString());
    return tokens;
  }

  static String? _stringAfterAny(List<String> args, List<String> flags) {
    for (var index = 0; index < args.length; index++) {
      if (!flags.contains(args[index])) continue;
      if (index + 1 >= args.length) return null;
      final value = args[index + 1];
      if (value.startsWith('-')) return null;
      return value;
    }
    return null;
  }

  static int? _intAfter(List<String> args, String flag) {
    final value = _stringAfterAny(args, <String>[flag]);
    return value == null ? null : int.tryParse(value);
  }

  static double? _doubleAfter(List<String> args, String flag) {
    final value = _stringAfterAny(args, <String>[flag]);
    if (value == null) return null;
    return double.tryParse(value.replaceAll(',', '.'));
  }

  static int? _bitrateAfter(List<String> args, String flag) {
    final raw = _stringAfterAny(args, <String>[flag]);
    if (raw == null) return null;
    var normalized = raw.trim().toLowerCase();
    if (normalized.endsWith('kbps')) {
      normalized = normalized.substring(0, normalized.length - 4);
    } else if (normalized.endsWith('k')) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    return int.tryParse(normalized);
  }

  static ({int width, int height})? _scaleFromArgs(List<String> args) {
    final filter = _stringAfterAny(args, const <String>[
      '-vf',
      '-filter:v',
      '-filter',
    ]);
    if (filter == null) return null;
    final match = RegExp(r'(?:^|,)scale=([0-9]{1,5}):([0-9]{1,5})(?:,|$)')
        .firstMatch(filter);
    if (match == null) return null;
    final width = int.tryParse(match.group(1)!);
    final height = int.tryParse(match.group(2)!);
    if (width == null || height == null) return null;
    return (width: width, height: height);
  }

  static String _formatNumber(double value) {
    if (!value.isFinite) return '$value';
    if (value == value.roundToDouble()) return value.toStringAsFixed(0);
    var text = value.toStringAsFixed(3);
    text = text.replaceFirst(RegExp(r'0+$'), '');
    if (text.endsWith('.')) {
      text = text.substring(0, text.length - 1);
    }
    return text;
  }

  static String _formatPercent(double value) =>
      '${_formatNumber(value * 100)}%';

  static String _formatAngle(double value) => _formatNumber(value);

  /* ------------------------------------------- шаблон имени результата */

  static const Set<String> _knownTemplateTokens = <String>{
    'path',
    'p',
    'filename',
    'f',
    'F',
    'outputext',
    'o',
    'O',
    'inputext',
    'i',
    'I',
    'p:d',
    'p:documents',
    'p:m',
    'p:music',
    'p:v',
    'p:videos',
    'p:p',
    'p:pictures',
    'n:i',
    'n:c',
  };

  static bool _isKnownTemplateToken(String token) {
    if (_knownTemplateTokens.contains(token)) return true;
    if (RegExp(r'^[dD]\d+$').hasMatch(token)) return true;
    return token.startsWith('d:');
  }

  /// Известные токены шаблона [template] (без скобок, в порядке появления).
  static List<String> templateTokens(String template) {
    final tokens = <String>[];
    for (final match in RegExp(r'\(([^()]+)\)').allMatches(template)) {
      final token = match.group(1)!;
      if (_isKnownTemplateToken(token)) tokens.add(token);
    }
    return List<String>.unmodifiable(tokens);
  }

  /// Строит пример пути результата по шаблону [template] и [inputPath]
  /// (аналог `PathHelpers.GenerateFilePathFromTemplate` донора).
  ///
  /// Токены: `(p)`/`(path)` — каталог исходника, `(f)`/`(filename)` — имя без
  /// расширения, `(F)` — верхний регистр, `(i)`/`(inputext)` — расширение
  /// исходника, `(o)`/`(outputext)` — расширение результата (и заглавные
  /// варианты `(I)`, `(O)`), `(p:d)`/`(p:documents)`, `(p:m)`/`(p:music)`,
  /// `(p:v)`/`(p:videos)`, `(p:p)`/`(p:pictures)` — системные каталоги,
  /// `(d0)`…`(dN)`/`(D0)`…`(DN)` — сегменты пути к исходнику, `(n:i)`/`(n:c)` —
  /// номер и количество результатов, `(d:<формат>)` — дата.
  static String renderOutputPath({
    required String template,
    required String inputPath,
    required String outputExtension,
    int numberIndex = 1,
    int numberMax = 1,
    DateTime? now,
    String? documentsDir,
    String? musicDir,
    String? videosDir,
    String? picturesDir,
  }) {
    final sep = p.separator;
    final normalizedInput = inputPath.replaceAll('\\', '/');
    final slash = normalizedInput.lastIndexOf('/');
    final directoryRaw = slash >= 0 ? normalizedInput.substring(0, slash) : '';
    final fileNameWithExt = slash >= 0
        ? normalizedInput.substring(slash + 1)
        : normalizedInput;
    final lastDot = fileNameWithExt.lastIndexOf('.');
    final hasExtension = lastDot > 0 && lastDot < fileNameWithExt.length - 1;
    final inputExtension = hasExtension
        ? fileNameWithExt.substring(lastDot + 1)
        : '';
    final fileName = hasExtension
        ? fileNameWithExt.substring(0, lastDot)
        : fileNameWithExt;
    final extension = outputExtension.trim().toLowerCase().replaceFirst(
      RegExp(r'^\.+'),
      '',
    );
    final absolute =
        normalizedInput.startsWith('/') ||
        RegExp(r'^[A-Za-z]:/').hasMatch(normalizedInput);
    final parentDirectory = _formattedDirectory(
      directoryRaw,
      sep,
      absolute: absolute,
    );
    final trimmedTemplate = template.trim();
    if (trimmedTemplate.isEmpty) {
      final base = directoryRaw.isEmpty
          ? fileName
          : '${_convertSeparators(directoryRaw, sep)}$sep$fileName';
      return '$base.$extension';
    }
    final home =
        Platform.environment['USERPROFILE'] ??
        Platform.environment['HOME'] ??
        '';
    String specialFolder(String? override, String fallbackName) {
      final base = override ?? (home.isEmpty ? '' : p.join(home, fallbackName));
      return _formattedDirectory(base, sep, absolute: base.isNotEmpty);
    }

    final documents = specialFolder(documentsDir, 'Documents');
    final music = specialFolder(musicDir, 'Music');
    final videos = specialFolder(videosDir, 'Videos');
    final pictures = specialFolder(picturesDir, 'Pictures');

    var outputPath = trimmedTemplate;
    outputPath = outputPath.replaceAll('(path)', parentDirectory);
    outputPath = outputPath.replaceAll('(p)', parentDirectory);
    outputPath = outputPath.replaceAll('(filename)', fileName);
    outputPath = outputPath.replaceAll('(f)', fileName);
    outputPath = outputPath.replaceAll('(F)', fileName.toUpperCase());
    outputPath = outputPath.replaceAll('(outputext)', extension);
    outputPath = outputPath.replaceAll('(o)', extension);
    outputPath = outputPath.replaceAll('(O)', extension.toUpperCase());
    outputPath = outputPath.replaceAll('(inputext)', inputExtension);
    outputPath = outputPath.replaceAll('(i)', inputExtension);
    outputPath = outputPath.replaceAll('(I)', inputExtension.toUpperCase());
    outputPath = outputPath.replaceAll('(p:d)', documents);
    outputPath = outputPath.replaceAll('(p:documents)', documents);
    outputPath = outputPath.replaceAll('(p:m)', music);
    outputPath = outputPath.replaceAll('(p:music)', music);
    outputPath = outputPath.replaceAll('(p:v)', videos);
    outputPath = outputPath.replaceAll('(p:videos)', videos);
    outputPath = outputPath.replaceAll('(p:p)', pictures);
    outputPath = outputPath.replaceAll('(p:pictures)', pictures);

    final segments = directoryRaw
        .split('/')
        .where((segment) => segment.isNotEmpty)
        .toList(growable: false);
    for (var index = 0; index < segments.length; index++) {
      final depth = segments.length - index - 1;
      final segment = _convertSeparators(segments[index], sep);
      outputPath = outputPath.replaceAll('(d$depth)', segment);
      outputPath = outputPath.replaceAll('(D$depth)', segment.toUpperCase());
    }

    outputPath = outputPath.replaceAll('(n:i)', '$numberIndex');
    outputPath = outputPath.replaceAll('(n:c)', '$numberMax');
    final moment = now ?? DateTime.now();
    outputPath = outputPath.replaceAllMapped(
      RegExp(r'\(d:([^)]*)\)'),
      (match) => _formatDotNetDate(moment, match.group(1) ?? ''),
    );
    if (sep != '\\') {
      outputPath = outputPath.replaceAll('\\', sep);
    }
    return '$outputPath.$extension';
  }

  static String _convertSeparators(String path, String sep) =>
      path.replaceAll('\\', '/').replaceAll('/', sep);

  static String _formattedDirectory(
    String raw,
    String sep, {
    required bool absolute,
  }) {
    if (raw.isEmpty) return absolute ? sep : '';
    final converted = raw.replaceAll('\\', '/');
    final leadingSlash = converted.startsWith('/');
    final segments = converted
        .split('/')
        .where((segment) => segment.isNotEmpty)
        .toList(growable: false);
    var result = segments.join(sep);
    if (leadingSlash) {
      result = result.isEmpty ? sep : '$sep$result';
    }
    if (result.isEmpty) return sep;
    return result.endsWith(sep) ? result : '$result$sep';
  }

  static const List<String> _monthNamesEn = <String>[
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];

  static const List<String> _weekdayNamesEn = <String>[
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];

  static String _formatDotNetDate(DateTime value, String format) {
    final buffer = StringBuffer();
    var index = 0;
    String two(int number) => number.toString().padLeft(2, '0');
    while (index < format.length) {
      final rest = format.substring(index);
      if (rest.startsWith('yyyy')) {
        buffer.write(value.year.toString().padLeft(4, '0'));
        index += 4;
      } else if (rest.startsWith('yy')) {
        buffer.write(two(value.year % 100));
        index += 2;
      } else if (rest.startsWith('MMMM')) {
        buffer.write(_monthNamesEn[value.month - 1]);
        index += 4;
      } else if (rest.startsWith('MMM')) {
        buffer.write(_monthNamesEn[value.month - 1].substring(0, 3));
        index += 3;
      } else if (rest.startsWith('MM')) {
        buffer.write(two(value.month));
        index += 2;
      } else if (rest.startsWith('M')) {
        buffer.write('${value.month}');
        index += 1;
      } else if (rest.startsWith('dddd')) {
        buffer.write(_weekdayNamesEn[value.weekday - 1]);
        index += 4;
      } else if (rest.startsWith('ddd')) {
        buffer.write(_weekdayNamesEn[value.weekday - 1].substring(0, 3));
        index += 3;
      } else if (rest.startsWith('dd')) {
        buffer.write(two(value.day));
        index += 2;
      } else if (rest.startsWith('d')) {
        buffer.write('${value.day}');
        index += 1;
      } else if (rest.startsWith('HH')) {
        buffer.write(two(value.hour));
        index += 2;
      } else if (rest.startsWith('H')) {
        buffer.write('${value.hour}');
        index += 1;
      } else if (rest.startsWith('hh')) {
        final hour12 = value.hour % 12 == 0 ? 12 : value.hour % 12;
        buffer.write(two(hour12));
        index += 2;
      } else if (rest.startsWith('h')) {
        final hour12 = value.hour % 12 == 0 ? 12 : value.hour % 12;
        buffer.write('$hour12');
        index += 1;
      } else if (rest.startsWith('mm')) {
        buffer.write(two(value.minute));
        index += 2;
      } else if (rest.startsWith('m')) {
        buffer.write('${value.minute}');
        index += 1;
      } else if (rest.startsWith('ss')) {
        buffer.write(two(value.second));
        index += 2;
      } else if (rest.startsWith('s')) {
        buffer.write('${value.second}');
        index += 1;
      } else if (rest.startsWith('fff')) {
        buffer.write(value.millisecond.toString().padLeft(3, '0'));
        index += 3;
      } else if (rest.startsWith('ff')) {
        buffer.write((value.millisecond ~/ 10).toString().padLeft(2, '0'));
        index += 2;
      } else if (rest.startsWith('f')) {
        buffer.write('${value.millisecond ~/ 100}');
        index += 1;
      } else {
        buffer.write(format[index]);
        index += 1;
      }
    }
    return buffer.toString().replaceAll('/', '-').replaceAll(':', "'");
  }

  /* ---------------------------------------------------- локализация */

  static ({
    String ruTitle,
    String enTitle,
    String ruDescription,
    String enDescription,
  })
  _localizedCopy({
    required String id,
    required String sourceName,
    required String outputType,
    required _PresetMapping mapped,
  }) {
    final upperType = outputType.toUpperCase();
    final ruBase = 'Пресет конвертации в $upperType';
    final enBase = 'Conversion preset to $upperType';
    final defaultRuDescription = mapped.notesRu.isEmpty
        ? '$ruBase.'
        : '$ruBase: ${mapped.notesRu.join(', ')}.';
    final defaultEnDescription = mapped.notesEn.isEmpty
        ? '$enBase.'
        : '$enBase: ${mapped.notesEn.join(', ')}.';
    switch (id) {
      case 'to-mp4-24fps':
        return (
          ruTitle: 'MP4 24 кадра/с',
          enTitle: 'MP4 24 fps',
          ruDescription:
              'H.264 со средним пресетом и CRF 21, аудио AAC 155 кбит/с, 24 кадра/с. '
              'Компактный ролик для почты и мессенджеров.',
          enDescription:
              'H.264 with medium preset and CRF 21, AAC audio at 155 kbps, 24 fps. '
              'A compact clip for mail and messengers.',
        );
      case 'to-low-bitrate-mp3':
        return (
          ruTitle: 'MP3 32 кбит/с',
          enTitle: 'MP3 32 kbps',
          ruDescription: 'Голосовые заметки и длинные записи: MP3 32 кбит/с, 44,1 кГц, стерео.',
          enDescription:
              'Voice notes and long recordings: MP3 32 kbps, 44.1 kHz, stereo.',
        );
      case 'to-48k-sample-rate-wav':
        return (
          ruTitle: 'WAV 48 кГц',
          enTitle: 'WAV 48 kHz',
          ruDescription:
              'PCM 16 бит с частотой 48 кГц — совместимость с монтажом, диктофонами и '
              'транскрибацией.',
          enDescription: '16-bit PCM at 48 kHz — compatible with editing, recorders and transcription.',
        );
      default:
        return (
          ruTitle: sourceName,
          enTitle: sourceName,
          ruDescription: defaultRuDescription,
          enDescription: defaultEnDescription,
        );
    }
  }
}

typedef _PresetMapping = ({
  Map<String, Object?> jobInput,
  List<String> notesRu,
  List<String> notesEn,
});
