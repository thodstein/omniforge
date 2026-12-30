import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:xml/xml.dart';

/// Пресет конвертации, разобранный из XML-файла File Converter (донор).
///
/// Скопированные XML лежат в `assets/donor/fileconverter/` (см.
/// `assets/fonts/DONORS.md`). В приложении пресет превращается в параметры
/// задания `convert.file` и доступен как быстрый пресет на главной/в медиа.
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

  /// Готовые параметры для задания `convert.file` (без `source`/`outputDir`).
  final Map<String, Object?> jobInput;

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
}

/// Разбор и загрузка пресетов File Converter.
abstract final class FileConverterPresetCatalog {
  static const List<String> assetPaths = <String>[
    'assets/donor/fileconverter/To24fpsMp4.xml',
    'assets/donor/fileconverter/To48kSampleRateWav.xml',
    'assets/donor/fileconverter/ToLowBitrateMp3.xml',
  ];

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

  /// Разбирает несколько XML-документов и возвращает пресеты в порядке имён.
  static List<FileConverterPreset> parseAll(Map<String, String> xmlByPath) {
    final presets = <FileConverterPreset>[];
    final sortedPaths = xmlByPath.keys.toList(growable: false)..sort();
    for (final path in sortedPaths) {
      presets.addAll(parseXml(xmlByPath[path]!, sourcePath: path));
    }
    presets.sort((a, b) => a.id.compareTo(b.id));
    return List<FileConverterPreset>.unmodifiable(presets);
  }

  /// Разбирает один XML-документ File Converter.
  static List<FileConverterPreset> parseXml(
    String xml, {
    String sourcePath = '',
  }) {
    final document = XmlDocument.parse(xml);
    final presets = <FileConverterPreset>[];
    for (final element in document.findAllElements('ConversionPreset')) {
      final sourceName = (element.getAttribute('Name') ?? '').trim();
      final outputType = (element.getAttribute('OutputType') ?? '').trim();
      if (sourceName.isEmpty || outputType.isEmpty) continue;
      final inputTypes = <String>[
        for (final node in element.findElements('InputTypes'))
          if ((node.innerText).trim().isNotEmpty)
            (node.innerText).trim().toLowerCase(),
      ];
      final settings = <String, String>{
        for (final node in element.findElements('Settings'))
          if ((node.getAttribute('Key') ?? '').trim().isNotEmpty)
            node.getAttribute('Key')!.trim(): (node.getAttribute('Value') ?? '')
                .trim(),
      };
      final command = settings['FFMPEGCustomCommand'];
      final id = _slug(sourceName);
      final mapped = _mapToJobInput(
        id: id,
        outputType: outputType,
        settings: settings,
        command: command,
      );
      final localized = _localizedCopy(
        id: id,
        sourceName: sourceName,
        outputType: outputType,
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
          ffmpegCustomCommand: command == null || command.trim().isEmpty
              ? null
              : command.trim(),
          jobInput: Map<String, Object?>.unmodifiable(mapped),
        ),
      );
    }
    return List<FileConverterPreset>.unmodifiable(presets);
  }

  static String _slug(String value) {
    final buffer = StringBuffer();
    for (final rune in value.toLowerCase().runes) {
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

  static Map<String, Object?> _mapToJobInput({
    required String id,
    required String outputType,
    required Map<String, String> settings,
    required String? command,
  }) {
    final target = outputType.toLowerCase();
    final args = _commandTokens(command);
    final mapped = <String, Object?>{'targetFormat': target};
    if (target == 'mp4') {
      mapped['videoCodec'] = 'libx264';
      mapped['audioCodec'] = 'aac';
      final crf = _intAfter(args, '-crf');
      if (crf != null) mapped['crf'] = crf;
      final preset = _stringAfter(args, '-preset');
      if (preset != null) mapped['preset'] = preset;
      final fps = _doubleAfter(args, '-r');
      if (fps != null) mapped['frameRate'] = fps;
      final audioBitrate = int.tryParse(settings['AudioBitrate'] ?? '');
      if (audioBitrate != null && audioBitrate > 0) {
        mapped['audioBitrateKbps'] = audioBitrate;
      }
    } else if (target == 'mp3') {
      mapped['audioCodec'] = 'libmp3lame';
      final bitrate =
          _bitrateAfter(args, '-b:a') ??
          int.tryParse(settings['AudioBitrate'] ?? '');
      if (bitrate != null && bitrate > 0) {
        mapped['audioBitrateKbps'] = bitrate;
      }
      final sampleRate = _intAfter(args, '-ar');
      if (sampleRate != null) mapped['sampleRate'] = sampleRate;
    } else if (target == 'wav') {
      mapped['audioCodec'] = 'pcm_s16le';
      final sampleRate = _intAfter(args, '-ar');
      if (sampleRate != null) mapped['sampleRate'] = sampleRate;
    }
    return mapped;
  }

  static List<String> _commandTokens(String? command) {
    if (command == null || command.trim().isEmpty) return const <String>[];
    return command
        .split(RegExp(r'\s+'))
        .map((token) => token.trim())
        .where((token) => token.isNotEmpty)
        .toList(growable: false);
  }

  static String? _stringAfter(List<String> args, String flag) {
    final index = args.indexOf(flag);
    if (index < 0 || index + 1 >= args.length) return null;
    final value = args[index + 1];
    if (value.startsWith('-')) return null;
    return value;
  }

  static int? _intAfter(List<String> args, String flag) {
    final value = _stringAfter(args, flag);
    return value == null ? null : int.tryParse(value);
  }

  static double? _doubleAfter(List<String> args, String flag) {
    final value = _stringAfter(args, flag);
    return value == null ? null : double.tryParse(value);
  }

  static int? _bitrateAfter(List<String> args, String flag) {
    final raw = _stringAfter(args, flag);
    if (raw == null) return null;
    final normalized = raw.toLowerCase().endsWith('k')
        ? raw.substring(0, raw.length - 1)
        : raw;
    return int.tryParse(normalized);
  }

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
  }) {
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
          ruDescription: 'Пресет конвертации в ${outputType.toUpperCase()}.',
          enDescription: 'Conversion preset to ${outputType.toUpperCase()}.',
        );
    }
  }
}
