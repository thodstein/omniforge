import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/convert/conversion_registry.dart';
import '../../core/jobs/job_queue.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/providers.dart';
import '../../engines/media/ffmpeg_arguments.dart';
import '../shell/shell_tab_provider.dart';

const List<String> _convertVideoCodecs = <String>[
  'libx264',
  'libx265',
  'libaom-av1',
  'libsvtav1',
  'libvpx-vp9',
  'libvpx',
  'libvvenc',
];

const List<String> _convertAudioCodecs = <String>[
  'aac',
  'libmp3lame',
  'libvorbis',
  'libopus',
  'flac',
  'pcm_s16le',
  'wmav2',
];

String _videoCodecLabel(String value) => switch (value) {
  'libx264' => 'H.264 (libx264)',
  'libx265' => 'H.265/HEVC (libx265)',
  'libaom-av1' => 'AV1 (libaom-av1)',
  'libsvtav1' => 'AV1 (libsvtav1)',
  'libvpx-vp9' => 'VP9 (libvpx-vp9)',
  'libvpx' => 'VP8 (libvpx)',
  'libvvenc' => 'H.266/VVC (libvvenc)',
  _ => value,
};

String _audioCodecLabel(String value) => switch (value) {
  'aac' => 'AAC',
  'libmp3lame' => 'MP3 (libmp3lame)',
  'libvorbis' => 'Vorbis (libvorbis)',
  'libopus' => 'Opus (libopus)',
  'flac' => 'FLAC',
  'pcm_s16le' => 'PCM 16-bit (pcm_s16le)',
  'wmav2' => 'WMA (wmav2)',
  _ => value,
};

/// Р РµР¶РёРјС‹ СЌРєСЂР°РЅР° В«РњРµРґРёР°В».
enum MediaToolMode {
  convert,
  extractAudio,
  trim,
  normalize,
  compress,
  frames,
  cover,
  transcribe,
}

extension on MediaToolMode {
  String get titleKey => switch (this) {
    MediaToolMode.convert => 'mediaTools.mode.convert',
    MediaToolMode.extractAudio => 'mediaTools.mode.extractAudio',
    MediaToolMode.trim => 'mediaTools.mode.trim',
    MediaToolMode.normalize => 'mediaTools.mode.normalize',
    MediaToolMode.compress => 'mediaTools.mode.compress',
    MediaToolMode.frames => 'mediaTools.mode.frames',
    MediaToolMode.cover => 'mediaTools.mode.cover',
    MediaToolMode.transcribe => 'mediaTools.mode.transcribe',
  };

  String get descKey => '$titleKey.desc';

  IconData get icon => switch (this) {
    MediaToolMode.convert => Icons.sync_alt,
    MediaToolMode.extractAudio => Icons.music_note_outlined,
    MediaToolMode.trim => Icons.content_cut,
    MediaToolMode.normalize => Icons.graphic_eq,
    MediaToolMode.compress => Icons.compress,
    MediaToolMode.frames => Icons.photo_library_outlined,
    MediaToolMode.cover => Icons.album_outlined,
    MediaToolMode.transcribe => Icons.record_voice_over_outlined,
  };

  String get actionKey => switch (this) {
    MediaToolMode.convert => 'mediaTools.action.convert',
    MediaToolMode.extractAudio => 'mediaTools.action.extractAudio',
    MediaToolMode.trim => 'mediaTools.action.trim',
    MediaToolMode.normalize => 'mediaTools.action.normalize',
    MediaToolMode.compress => 'mediaTools.action.compress',
    MediaToolMode.frames => 'mediaTools.action.frames',
    MediaToolMode.cover => 'mediaTools.action.cover',
    MediaToolMode.transcribe => 'mediaTools.action.transcribe',
  };
}

class _ValidationError implements Exception {
  const _ValidationError(this.message);

  final String message;
}

const List<String> _mediaExtensions = <String>[
  'mp3',
  'wav',
  'flac',
  'm4a',
  'm4b',
  'aac',
  'ogg',
  'opus',
  'wma',
  'aiff',
  'amr',
  'mp4',
  'mkv',
  'mov',
  'webm',
  'avi',
  'flv',
  'wmv',
  'm4v',
  'ts',
  'mpg',
  'mpeg',
  '3gp',
];

const List<String> _extractFormats = <String>[
  'mp3',
  'm4a',
  'm4b',
  'aac',
  'wav',
  'flac',
  'ogg',
  'opus',
];

const List<String> _imageFormats = <String>['jpg', 'png'];

const List<String> _whisperLanguages = <String>[
  'auto',
  'ru',
  'en',
  'uk',
  'de',
  'fr',
  'es',
  'it',
  'pl',
  'pt',
  'tr',
  'zh',
  'ja',
];

/// Р­РєСЂР°РЅ В«РњРµРґРёР°В» (Р­С‚Р°Рї 5): РєРѕРЅРІРµСЂС‚Р°С†РёСЏ FFmpeg, РёР·РІР»РµС‡РµРЅРёРµ Р°СѓРґРёРѕ, СЂРµР·РєР°,
/// РЅРѕСЂРјР°Р»РёР·Р°С†РёСЏ EBU R128, СЃР¶Р°С‚РёРµ РґРѕ СЂР°Р·РјРµСЂР°, РєР°РґСЂС‹, РѕР±Р»РѕР¶РєР° Рё СЂР°СЃС€РёС„СЂРѕРІРєР°
/// СЂРµС‡Рё Whisper. РСЃС…РѕРґРЅС‹Рµ С„Р°Р№Р»С‹ РЅРµ РёР·РјРµРЅСЏСЋС‚СЃСЏ вЂ” Р·Р°РґР°РЅРёСЏ РёРґСѓС‚ С‡РµСЂРµР· РѕС‡РµСЂРµРґСЊ.
class MediaToolsScreen extends ConsumerStatefulWidget {
  const MediaToolsScreen({super.key, this.initialFiles = const <String>[]});

  /// РџСЂРµРґР·Р°РїРѕР»РЅРµРЅРЅС‹Р№ СЃРїРёСЃРѕРє С„Р°Р№Р»РѕРІ (РёСЃРїРѕР»СЊР·СѓРµС‚СЃСЏ С‚РµСЃС‚Р°РјРё Рё РїРµСЂРµС…РѕРґР°РјРё).
  final List<String> initialFiles;

  @override
  ConsumerState<MediaToolsScreen> createState() => _MediaToolsScreenState();
}

class _MediaToolsScreenState extends ConsumerState<MediaToolsScreen> {
  final List<String> _files = <String>[];
  final Set<String> _fileKeys = <String>{};

  final TextEditingController _extractBitrateController =
      TextEditingController();
  final TextEditingController _trimStartController = TextEditingController(
    text: '0',
  );
  final TextEditingController _trimEndController = TextEditingController();
  final TextEditingController _normLufsController = TextEditingController(
    text: '-16',
  );
  final TextEditingController _normPeakController = TextEditingController(
    text: '-1.5',
  );
  final TextEditingController _normLraController = TextEditingController(
    text: '11',
  );
  final TextEditingController _normBitrateController = TextEditingController();
  final TextEditingController _compressTargetController = TextEditingController(
    text: '1024',
  );
  final TextEditingController _compressAudioController = TextEditingController(
    text: '96',
  );
  final TextEditingController _framesCountController = TextEditingController(
    text: '4',
  );
  final TextEditingController _framesWidthController = TextEditingController();
  final TextEditingController _threadsController = TextEditingController();
  final TextEditingController _convertCrfController = TextEditingController();
  final TextEditingController _convertWidthController = TextEditingController();
  final TextEditingController _convertHeightController =
      TextEditingController();
  final TextEditingController _convertAudioBitrateController =
      TextEditingController();
  final TextEditingController _convertStartController = TextEditingController();
  final TextEditingController _convertDurationController =
      TextEditingController();
  final TextEditingController _convertFrameRateController =
      TextEditingController();
  final TextEditingController _convertSampleRateController =
      TextEditingController();

  MediaToolMode _mode = MediaToolMode.convert;
  bool _processing = false;
  String? _outputDir;
  String? _convertTarget;
  String? _convertVideoCodec;
  String? _convertAudioCodec;
  String? _convertPreset;
  bool _convertCopyVideo = false;
  bool _convertCopyAudio = false;
  bool _convertFastStart = true;
  String _extractFormat = 'mp3';
  bool _extractCopy = false;
  bool _trimStreamCopy = true;
  bool _normCopyVideo = true;
  bool _compressTwoPass = true;
  String _framesFormat = 'jpg';
  String _coverFormat = 'jpg';
  String _transcribeLanguage = 'auto';
  bool _translate = false;
  bool _outTxt = true;
  bool _outSrt = true;
  bool _outVtt = false;

  @override
  void initState() {
    super.initState();
    _appendPaths(widget.initialFiles);
  }

  @override
  void dispose() {
    _extractBitrateController.dispose();
    _trimStartController.dispose();
    _trimEndController.dispose();
    _normLufsController.dispose();
    _normPeakController.dispose();
    _normLraController.dispose();
    _normBitrateController.dispose();
    _compressTargetController.dispose();
    _compressAudioController.dispose();
    _framesCountController.dispose();
    _framesWidthController.dispose();
    _threadsController.dispose();
    _convertCrfController.dispose();
    _convertWidthController.dispose();
    _convertHeightController.dispose();
    _convertAudioBitrateController.dispose();
    _convertStartController.dispose();
    _convertDurationController.dispose();
    _convertFrameRateController.dispose();
    _convertSampleRateController.dispose();
    super.dispose();
  }

  bool get _canPickDir =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  String _keyFor(String path) {
    final normalized = p.normalize(File(path.trim()).absolute.path);
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }

  int _appendPaths(Iterable<String> paths) {
    var added = 0;
    for (final raw in paths) {
      final path = raw.trim();
      if (path.isEmpty) continue;
      if (_fileKeys.add(_keyFor(path))) {
        _files.add(path);
        added++;
      }
    }
    return added;
  }

  void _showSnack(String message, {SnackBarAction? action}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message), action: action));
  }

  void _openJobs() {
    final tabController = ref.read(selectedTabProvider.notifier);
    Navigator.of(context).popUntil((route) => route.isFirst);
    tabController.select(2);
  }

  void _selectMode(MediaToolMode mode) {
    if (_mode == mode) return;
    setState(() => _mode = mode);
  }

  Future<void> _pickFiles() async {
    final l10n = AppLocalizations.of(context);
    try {
      final selected = await FilePicker.pickFiles(
        dialogTitle: l10n.tr('mediaTools.addFiles'),
        type: FileType.custom,
        allowedExtensions: _mediaExtensions,
      );
      final paths = selected
          .map((file) => file.path)
          .whereType<String>()
          .toList(growable: false);
      if (!mounted) return;
      final added = _appendPaths(paths);
      if (added > 0) {
        setState(() {});
        _showSnack(
          l10n.tr(
            'mediaTools.addedFiles',
            params: <String, String>{'count': '$added'},
          ),
        );
      }
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'mediaTools.pickError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _chooseOutputDir() async {
    final l10n = AppLocalizations.of(context);
    try {
      final uri = await FilePicker.pickDirectory(
        dialogTitle: l10n.tr('imageTools.chooseDir'),
      );
      if (uri == null || !mounted) return;
      if (uri.scheme != 'file') {
        _showSnack(l10n.tr('imageTools.dirUnsupported'));
        return;
      }
      final directory = Directory(uri.toFilePath());
      if (!await directory.exists()) {
        if (mounted) _showSnack(l10n.tr('imageTools.dirUnsupported'));
        return;
      }
      if (!mounted) return;
      setState(() => _outputDir = directory.path);
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'mediaTools.pickFolderError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  void _clearFiles() {
    if (_files.isEmpty) return;
    setState(() {
      _files.clear();
      _fileKeys.clear();
    });
  }

  void _removeFile(String path) {
    setState(() {
      _files.remove(path);
      _fileKeys.remove(_keyFor(path));
    });
  }

  Map<String, Object?> _outputInput() {
    final dir = _outputDir;
    if (dir == null || dir.trim().isEmpty) return const <String, Object?>{};
    return <String, Object?>{'outputDir': dir.trim()};
  }

  List<String> _commonMediaTargets() {
    if (_files.isEmpty) return const <String>[];
    Set<String>? common;
    for (final path in _files) {
      final ext = ConversionRegistry.extensionOfPath(path);
      final targets = ConversionRegistry.targetsFor(
        ext,
        category: ConversionCategory.media,
      ).toSet();
      common = common == null ? targets : common.intersection(targets);
      if (common.isEmpty) return const <String>[];
    }
    if (common == null || common.isEmpty) return const <String>[];
    final ordered = ConversionRegistry.targetsFor(
      ConversionRegistry.extensionOfPath(_files.first),
      category: ConversionCategory.media,
    );
    return <String>[
      for (final target in ordered)
        if (common.contains(target)) target,
    ];
  }

  String? _effectiveConvertTarget(List<String> targets) {
    if (targets.isEmpty) return null;
    final chosen = _convertTarget;
    if (chosen != null && targets.contains(chosen)) return chosen;
    return targets.first;
  }

  double? _parseSeconds(String raw) {
    final text = raw.trim().replaceAll(',', '.');
    if (text.isEmpty) return null;
    if (text.contains(':')) {
      final parts = text.split(':');
      if (parts.length != 3) return null;
      final hours = int.tryParse(parts[0].trim());
      final minutes = int.tryParse(parts[1].trim());
      final seconds = double.tryParse(parts[2].trim());
      if (hours == null ||
          minutes == null ||
          seconds == null ||
          hours < 0 ||
          minutes < 0 ||
          minutes >= 60 ||
          seconds < 0 ||
          seconds >= 60) {
        return null;
      }
      return hours * 3600 + minutes * 60 + seconds;
    }
    final value = double.tryParse(text);
    if (value == null || !value.isFinite || value < 0) return null;
    return value;
  }

  double _parseDouble(String raw, String message) {
    final value = double.tryParse(raw.trim().replaceAll(',', '.'));
    if (value == null || !value.isFinite) {
      throw _ValidationError(message);
    }
    return value;
  }

  int? _parseOptionalBitrate(TextEditingController controller, String message) {
    final raw = controller.text.trim();
    if (raw.isEmpty) return null;
    final value = int.tryParse(raw);
    if (value == null || value <= 0) {
      throw _ValidationError(message);
    }
    return value;
  }

  int? _parseOptionalInt(
    TextEditingController controller,
    String message, {
    int? min,
    int? max,
  }) {
    final raw = controller.text.trim();
    if (raw.isEmpty) return null;
    final value = int.tryParse(raw);
    if (value == null ||
        (min != null && value < min) ||
        (max != null && value > max)) {
      throw _ValidationError(message);
    }
    return value;
  }

  double? _parseOptionalNumber(
    TextEditingController controller,
    String message, {
    double? min,
    double? max,
  }) {
    final raw = controller.text.trim().replaceAll(',', '.');
    if (raw.isEmpty) return null;
    final value = double.tryParse(raw);
    if (value == null ||
        !value.isFinite ||
        (min != null && value < min) ||
        (max != null && value > max)) {
      throw _ValidationError(message);
    }
    return value;
  }

  String? _nonEmptyOption(String? value) {
    final trimmed = value?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  List<JobRequest> _buildRequests(AppLocalizations l10n) {
    if (_files.isEmpty) {
      throw _ValidationError(l10n.tr('mediaTools.needFiles'));
    }
    final output = _outputInput();
    switch (_mode) {
      case MediaToolMode.convert:
        final targets = _commonMediaTargets();
        if (targets.isEmpty) {
          throw _ValidationError(l10n.tr('mediaTools.noTargets'));
        }
        final target = _effectiveConvertTarget(targets)!;
        final isAudio = kMediaAudioContainers.contains(target);
        final isImage = kMediaImageContainers.contains(target);
        final isVideo = !isAudio && !isImage;
        String? videoCodec;
        String? audioCodec;
        String? preset;
        int? crf;
        int? width;
        int? height;
        int? audioBitrate;
        double? frameRate;
        int? sampleRate;
        var copyVideo = false;
        var copyAudio = false;
        var fastStart = true;
        double? start;
        double? duration;
        if (isVideo) {
          copyVideo = _convertCopyVideo;
          if (!copyVideo) {
            videoCodec = _nonEmptyOption(_convertVideoCodec);
            crf = _parseOptionalInt(
              _convertCrfController,
              l10n.tr('mediaTools.convert.invalidCrf'),
              min: 0,
              max: 63,
            );
            preset = _nonEmptyOption(_convertPreset);
            if (preset != null) {
              final allowed = videoCodec == kH266CodecName
                  ? kLibvvencPresets
                  : kFfmpegVideoPresets;
              if (!allowed.contains(preset)) {
                throw _ValidationError(
                  l10n.tr('mediaTools.convert.invalidPreset'),
                );
              }
            }
            frameRate = _parseOptionalNumber(
              _convertFrameRateController,
              l10n.tr('mediaTools.convert.invalidFrameRate'),
              min: 1,
              max: 240,
            );
          }
          fastStart = _convertFastStart;
        }
        if (isAudio || isVideo) {
          copyAudio = target == 'amr' ? false : _convertCopyAudio;
          if (!copyAudio && target != 'amr') {
            audioCodec = _nonEmptyOption(_convertAudioCodec);
            audioBitrate = _parseOptionalInt(
              _convertAudioBitrateController,
              l10n.tr('mediaTools.invalidBitrate'),
              min: target == 'amr' ? 5 : 8,
              max: target == 'amr' ? 13 : 512,
            );
            sampleRate = _parseOptionalInt(
              _convertSampleRateController,
              l10n.tr('mediaTools.convert.invalidSampleRate'),
              min: 8000,
              max: 192000,
            );
          } else if (!copyAudio && target == 'amr') {
            audioBitrate = _parseOptionalInt(
              _convertAudioBitrateController,
              l10n.tr('mediaTools.invalidBitrate'),
              min: 5,
              max: 13,
            );
            sampleRate = _parseOptionalInt(
              _convertSampleRateController,
              l10n.tr('mediaTools.convert.invalidSampleRate'),
              min: 8000,
              max: 192000,
            );
          }
          final startRaw = _convertStartController.text.trim();
          if (startRaw.isNotEmpty) {
            start = _parseSeconds(startRaw);
            if (start == null) {
              throw _ValidationError(
                l10n.tr('mediaTools.convert.invalidStart'),
              );
            }
          }
          final durationRaw = _convertDurationController.text.trim();
          if (durationRaw.isNotEmpty) {
            duration = _parseSeconds(durationRaw);
            if (duration == null || duration <= 0) {
              throw _ValidationError(
                l10n.tr('mediaTools.convert.invalidDuration'),
              );
            }
          }
        }
        if (!isAudio) {
          width = _parseOptionalInt(
            _convertWidthController,
            l10n.tr('mediaTools.convert.invalidDimension'),
            min: 1,
            max: 16384,
          );
          height = _parseOptionalInt(
            _convertHeightController,
            l10n.tr('mediaTools.convert.invalidDimension'),
            min: 1,
            max: 16384,
          );
        }
        final extra = <String, Object?>{
          if (isVideo) 'videoCodec': ?videoCodec,
          if (isAudio || isVideo) 'audioCodec': ?audioCodec,
          if (isVideo) 'crf': ?crf,
          if (isVideo) 'preset': ?preset,
          'width': ?width,
          'height': ?height,
          if (isAudio || isVideo) 'audioBitrateKbps': ?audioBitrate,
          if (isVideo) 'copyVideo': copyVideo,
          if (isAudio || isVideo) 'copyAudio': copyAudio,
          if (isVideo) 'fastStart': fastStart,
          if (isVideo) 'frameRate': ?frameRate,
          if (isAudio || isVideo) 'sampleRate': ?sampleRate,
          'startSeconds': ?start,
          'durationSeconds': ?duration,
        };
        return <JobRequest>[
          for (final path in _files)
            JobRequest(
              kind: 'convert.file',
              input: <String, Object?>{
                'source': path,
                'targetFormat': target,
                ...extra,
                ...output,
              },
            ),
        ];
      case MediaToolMode.extractAudio:
        final bitrate = _parseOptionalBitrate(
          _extractBitrateController,
          l10n.tr('mediaTools.invalidBitrate'),
        );
        return <JobRequest>[
          for (final path in _files)
            JobRequest(
              kind: 'media.extractAudio',
              input: <String, Object?>{
                'source': path,
                'targetFormat': _extractFormat,
                'bitrateKbps': ?bitrate,
                'copy': _extractCopy,
                ...output,
              },
            ),
        ];
      case MediaToolMode.trim:
        final start = _parseSeconds(_trimStartController.text);
        if (start == null) {
          throw _ValidationError(l10n.tr('mediaTools.trim.startRequired'));
        }
        final endRaw = _trimEndController.text.trim();
        double? end;
        if (endRaw.isNotEmpty) {
          end = _parseSeconds(endRaw);
          if (end == null) {
            throw _ValidationError(
              l10n.tr(
                'mediaTools.trim.invalidTime',
                params: <String, String>{'value': endRaw},
              ),
            );
          }
          if (end <= start) {
            throw _ValidationError(l10n.tr('mediaTools.trim.endBeforeStart'));
          }
        }
        return <JobRequest>[
          for (final path in _files)
            JobRequest(
              kind: 'media.trim',
              input: <String, Object?>{
                'source': path,
                'startSeconds': start,
                'endSeconds': ?end,
                'streamCopy': _trimStreamCopy,
                ...output,
              },
            ),
        ];
      case MediaToolMode.normalize:
        final lufs = _parseDouble(
          _normLufsController.text,
          l10n.tr('mediaTools.normalize.invalidLufs'),
        );
        if (lufs < -70 || lufs > 0) {
          throw _ValidationError(l10n.tr('mediaTools.normalize.invalidLufs'));
        }
        final peak = _parseDouble(
          _normPeakController.text,
          l10n.tr('mediaTools.normalize.invalidPeak'),
        );
        if (peak < -20 || peak > 0) {
          throw _ValidationError(l10n.tr('mediaTools.normalize.invalidPeak'));
        }
        final lra = _parseDouble(
          _normLraController.text,
          l10n.tr('mediaTools.normalize.invalidLra'),
        );
        if (lra < 1 || lra > 50) {
          throw _ValidationError(l10n.tr('mediaTools.normalize.invalidLra'));
        }
        final bitrate = _parseOptionalBitrate(
          _normBitrateController,
          l10n.tr('mediaTools.invalidBitrate'),
        );
        return <JobRequest>[
          for (final path in _files)
            JobRequest(
              kind: 'media.normalize',
              input: <String, Object?>{
                'source': path,
                'integratedLufs': lufs,
                'truePeak': peak,
                'lra': lra,
                'bitrateKbps': ?bitrate,
                'copyVideo': _normCopyVideo,
                ...output,
              },
            ),
        ];
      case MediaToolMode.compress:
        final targetKb = int.tryParse(_compressTargetController.text.trim());
        if (targetKb == null || targetKb < 1) {
          throw _ValidationError(l10n.tr('mediaTools.compress.invalidTarget'));
        }
        final audioBitrate = int.tryParse(_compressAudioController.text.trim());
        if (audioBitrate == null || audioBitrate <= 0) {
          throw _ValidationError(l10n.tr('mediaTools.invalidBitrate'));
        }
        return <JobRequest>[
          for (final path in _files)
            JobRequest(
              kind: 'media.compress',
              input: <String, Object?>{
                'source': path,
                'targetBytes': targetKb * 1024,
                'audioBitrateKbps': audioBitrate,
                'twoPass': _compressTwoPass,
                ...output,
              },
            ),
        ];
      case MediaToolMode.frames:
        final count = int.tryParse(_framesCountController.text.trim());
        if (count == null || count < 1 || count > 100) {
          throw _ValidationError(l10n.tr('mediaTools.frames.invalidCount'));
        }
        int? width;
        final widthRaw = _framesWidthController.text.trim();
        if (widthRaw.isNotEmpty) {
          width = int.tryParse(widthRaw);
          if (width == null || width <= 0) {
            throw _ValidationError(l10n.tr('mediaTools.frames.invalidWidth'));
          }
        }
        return <JobRequest>[
          for (final path in _files)
            JobRequest(
              kind: 'media.frames',
              input: <String, Object?>{
                'source': path,
                'count': count,
                'format': _framesFormat,
                'width': ?width,
                ...output,
              },
            ),
        ];
      case MediaToolMode.cover:
        return <JobRequest>[
          for (final path in _files)
            JobRequest(
              kind: 'media.cover',
              input: <String, Object?>{
                'source': path,
                'format': _coverFormat,
                ...output,
              },
            ),
        ];
      case MediaToolMode.transcribe:
        final threadsRaw = _threadsController.text.trim();
        int? threads;
        if (threadsRaw.isNotEmpty && threadsRaw != '0') {
          threads = int.tryParse(threadsRaw);
          if (threads == null || threads < 1 || threads > 64) {
            throw _ValidationError(
              l10n.tr('mediaTools.transcribe.invalidThreads'),
            );
          }
        }
        return <JobRequest>[
          for (final path in _files)
            JobRequest(
              kind: 'speech.transcribe',
              input: <String, Object?>{
                'source': path,
                'language': _transcribeLanguage,
                'threads': ?threads,
                'translate': _translate,
                'txt': _outTxt,
                'srt': _outSrt,
                'vtt': _outVtt,
                ...output,
              },
            ),
        ];
    }
  }

  Future<void> _submit() async {
    if (_processing) return;
    final l10n = AppLocalizations.of(context);
    final transcribeMode = _mode == MediaToolMode.transcribe;
    final available = transcribeMode
        ? ref.read(whisperEngineProvider).isInstalled
        : ref.read(mediaEngineProvider).isInstalled;
    if (!available) {
      _showSnack(
        l10n.tr(
          transcribeMode
              ? 'mediaTools.whisperUnavailable'
              : 'mediaTools.engineUnavailable',
        ),
      );
      return;
    }
    final List<JobRequest> requests;
    try {
      requests = _buildRequests(l10n);
    } on _ValidationError catch (error) {
      _showSnack(error.message);
      return;
    }
    setState(() => _processing = true);
    try {
      final queue = await ref.read(jobQueueProvider.future);
      for (final request in requests) {
        await queue.enqueue(request);
      }
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'mediaTools.queued',
          params: <String, String>{'count': '${requests.length}'},
        ),
        action: SnackBarAction(
          label: l10n.tr('mediaTools.openJobs'),
          onPressed: _openJobs,
        ),
      );
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'mediaTools.enqueueError',
          params: <String, String>{'error': '$error'},
        ),
      );
    } finally {
      if (mounted) setState(() => _processing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final queueAsync = ref.watch(jobQueueProvider);
    final mediaEngine = ref.watch(mediaEngineProvider);
    final whisperEngine = ref.watch(whisperEngineProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('mediaTools.title')),
        actions: <Widget>[
          TextButton.icon(
            onPressed: _openJobs,
            icon: const Icon(Icons.queue_outlined),
            label: Text(l10n.tr('mediaTools.openJobs')),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 980),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
              children: <Widget>[
                Text(
                  l10n.tr('mediaTools.title'),
                  style: theme.textTheme.headlineSmall,
                ),
                const SizedBox(height: 4),
                Text(
                  l10n.tr('mediaTools.subtitle'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 16),
                _buildModeCard(l10n, theme),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    l10n.tr(_mode.descKey),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                _buildFilesCard(l10n, theme),
                const SizedBox(height: 12),
                _buildOptionsCard(
                  l10n,
                  theme,
                  queueAsync,
                  mediaEngine.isInstalled,
                  whisperEngine.isInstalled,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildModeCard(AppLocalizations l10n, ThemeData theme) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            for (final mode in MediaToolMode.values)
              ChoiceChip(
                avatar: Icon(mode.icon, size: 18),
                label: Text(l10n.tr(mode.titleKey)),
                selected: _mode == mode,
                showCheckmark: false,
                materialTapTargetSize: MaterialTapTargetSize.padded,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                onSelected: _processing ? null : (_) => _selectMode(mode),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilesCard(AppLocalizations l10n, ThemeData theme) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    l10n.tr('mediaTools.filesTitle'),
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                Text(
                  l10n.tr(
                    'mediaTools.filesSelected',
                    params: <String, String>{'count': '${_files.length}'},
                  ),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              l10n.tr('mediaTools.filesHint'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                FilledButton.tonalIcon(
                  onPressed: _processing ? null : _pickFiles,
                  icon: const Icon(Icons.add),
                  label: Text(l10n.tr('mediaTools.addFiles')),
                ),
                if (_files.isNotEmpty)
                  TextButton.icon(
                    onPressed: _processing ? null : _clearFiles,
                    icon: const Icon(Icons.clear_all),
                    label: Text(l10n.tr('mediaTools.clearFiles')),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            if (_files.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  l10n.tr('mediaTools.noFiles'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              )
            else
              for (final path in _files)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(_iconForPath(path)),
                  title: Text(
                    p.basename(path),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    path,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: IconButton(
                    tooltip: l10n.tr('imageTools.removeFile'),
                    onPressed: _processing ? null : () => _removeFile(path),
                    icon: const Icon(Icons.close),
                  ),
                ),
          ],
        ),
      ),
    );
  }

  IconData _iconForPath(String path) {
    final ext = ConversionRegistry.extensionOfPath(path);
    switch (ext) {
      case 'mp3':
      case 'wav':
      case 'flac':
      case 'm4a':
      case 'm4b':
      case 'aac':
      case 'ogg':
      case 'opus':
      case 'wma':
      case 'aiff':
      case 'amr':
        return Icons.music_note_outlined;
      default:
        return Icons.movie_outlined;
    }
  }

  Widget _buildOptionsCard(
    AppLocalizations l10n,
    ThemeData theme,
    AsyncValue<JobQueueService> queueAsync,
    bool mediaInstalled,
    bool whisperInstalled,
  ) {
    final hintStyle = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final transcribeMode = _mode == MediaToolMode.transcribe;
    final engineAvailable = transcribeMode ? whisperInstalled : mediaInstalled;
    final baseCanRun =
        !_processing &&
        queueAsync.hasValue &&
        _files.isNotEmpty &&
        engineAvailable;
    var canRun = baseCanRun;
    List<Widget> content;

    switch (_mode) {
      case MediaToolMode.convert:
        final targets = _commonMediaTargets();
        final target = _effectiveConvertTarget(targets);
        canRun = baseCanRun && targets.isNotEmpty && target != null;
        if (_files.isEmpty) {
          content = <Widget>[
            Text(l10n.tr('mediaTools.selectFilesForTargets'), style: hintStyle),
            const SizedBox(height: 12),
            Text(l10n.tr('mediaTools.hint.convert'), style: hintStyle),
          ];
        } else if (target == null) {
          content = <Widget>[
            _NoticeBanner(
              icon: Icons.info_outline,
              background: theme.colorScheme.secondaryContainer,
              foreground: theme.colorScheme.onSecondaryContainer,
              title: l10n.tr('mediaTools.noTargets'),
            ),
            const SizedBox(height: 12),
            Text(l10n.tr('mediaTools.hint.convert'), style: hintStyle),
          ];
        } else {
          final activeTarget = target;
          final isAudioTarget = kMediaAudioContainers.contains(activeTarget);
          final isImageTarget = kMediaImageContainers.contains(activeTarget);
          final isVideoTarget = !isAudioTarget && !isImageTarget;
          final isAmr = activeTarget == 'amr';
          final presetOptions = _convertVideoCodec == kH266CodecName
              ? kLibvvencPresets
              : kFfmpegVideoPresets;
          final options = <Widget>[
            _dropdown<String>(
              label: l10n.tr('mediaTools.target'),
              value: activeTarget,
              items: targets,
              labelBuilder: (value) => value.toUpperCase(),
              onChanged: (value) => setState(() => _convertTarget = value),
            ),
            if (isVideoTarget) ...<Widget>[
              const SizedBox(height: 12),
              Text(
                l10n.tr('mediaTools.convert.videoSection'),
                style: theme.textTheme.titleSmall,
              ),
              SwitchListTile(
                key: const ValueKey<String>('media-convert-copy-video'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.tr('mediaTools.convert.copyVideo')),
                value: _convertCopyVideo,
                onChanged: _processing
                    ? null
                    : (value) => setState(() => _convertCopyVideo = value),
              ),
              if (!_convertCopyVideo)
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: <Widget>[
                    SizedBox(
                      width: 260,
                      child: _dropdown<String>(
                        label: l10n.tr('mediaTools.convert.videoCodec'),
                        value: _convertVideoCodec ?? '',
                        items: <String>['', ..._convertVideoCodecs],
                        labelBuilder: (value) => value.isEmpty
                            ? l10n.tr('mediaTools.convert.auto')
                            : _videoCodecLabel(value),
                        onChanged: (value) => setState(() {
                          _convertVideoCodec = value.isEmpty ? null : value;
                          final allowed = _convertVideoCodec == kH266CodecName
                              ? kLibvvencPresets
                              : kFfmpegVideoPresets;
                          if (_convertPreset != null &&
                              !allowed.contains(_convertPreset)) {
                            _convertPreset = null;
                          }
                        }),
                      ),
                    ),
                    SizedBox(
                      width: 200,
                      child: _dropdown<String>(
                        label: l10n.tr('mediaTools.convert.preset'),
                        value: _convertPreset ?? '',
                        items: <String>['', ...presetOptions],
                        labelBuilder: (value) => value.isEmpty
                            ? l10n.tr('mediaTools.convert.auto')
                            : value,
                        onChanged: (value) => setState(
                          () => _convertPreset = value.isEmpty ? null : value,
                        ),
                      ),
                    ),
                    SizedBox(
                      width: 170,
                      child: _textField(
                        controller: _convertCrfController,
                        label: l10n.tr('mediaTools.convert.crf'),
                        enabled: !_processing,
                        keyboardType: TextInputType.number,
                      ),
                    ),
                    SizedBox(
                      width: 210,
                      child: _textField(
                        controller: _convertFrameRateController,
                        label: l10n.tr('mediaTools.convert.frameRate'),
                        enabled: !_processing,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                      ),
                    ),
                  ],
                ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                children: <Widget>[
                  SizedBox(
                    width: 200,
                    child: _textField(
                      controller: _convertWidthController,
                      label: l10n.tr('mediaTools.convert.width'),
                      enabled: !_processing,
                      keyboardType: TextInputType.number,
                    ),
                  ),
                  SizedBox(
                    width: 200,
                    child: _textField(
                      controller: _convertHeightController,
                      label: l10n.tr('mediaTools.convert.height'),
                      enabled: !_processing,
                      keyboardType: TextInputType.number,
                    ),
                  ),
                ],
              ),
              SwitchListTile(
                key: const ValueKey<String>('media-convert-faststart'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.tr('mediaTools.convert.fastStart')),
                value: _convertFastStart,
                onChanged: _processing
                    ? null
                    : (value) => setState(() => _convertFastStart = value),
              ),
            ],
            if (isAudioTarget || isVideoTarget) ...<Widget>[
              const SizedBox(height: 12),
              Text(
                l10n.tr('mediaTools.convert.audioSection'),
                style: theme.textTheme.titleSmall,
              ),
              if (!isAmr)
                SwitchListTile(
                  key: const ValueKey<String>('media-convert-copy-audio'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(l10n.tr('mediaTools.convert.copyAudio')),
                  value: _convertCopyAudio,
                  onChanged: _processing
                      ? null
                      : (value) => setState(() => _convertCopyAudio = value),
                ),
              if (!_convertCopyAudio && !isAmr)
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: <Widget>[
                    SizedBox(
                      width: 240,
                      child: _dropdown<String>(
                        label: l10n.tr('mediaTools.convert.audioCodec'),
                        value: _convertAudioCodec ?? '',
                        items: <String>['', ..._convertAudioCodecs],
                        labelBuilder: (value) => value.isEmpty
                            ? l10n.tr('mediaTools.convert.auto')
                            : _audioCodecLabel(value),
                        onChanged: (value) => setState(
                          () =>
                              _convertAudioCodec = value.isEmpty ? null : value,
                        ),
                      ),
                    ),
                    SizedBox(
                      width: 230,
                      child: _textField(
                        controller: _convertAudioBitrateController,
                        label: l10n.tr('mediaTools.convert.audioBitrate'),
                        enabled: !_processing,
                        keyboardType: TextInputType.number,
                      ),
                    ),
                    SizedBox(
                      width: 240,
                      child: _textField(
                        controller: _convertSampleRateController,
                        label: l10n.tr('mediaTools.convert.sampleRate'),
                        enabled: !_processing,
                        keyboardType: TextInputType.number,
                      ),
                    ),
                  ],
                ),
              if (!_convertCopyAudio)
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: <Widget>[
                    if (isAmr) ...<Widget>[
                      SizedBox(
                        width: 230,
                        child: _textField(
                          controller: _convertAudioBitrateController,
                          label: l10n.tr('mediaTools.convert.audioBitrate'),
                          enabled: !_processing,
                          keyboardType: TextInputType.number,
                        ),
                      ),
                      SizedBox(
                        width: 240,
                        child: _textField(
                          controller: _convertSampleRateController,
                          label: l10n.tr('mediaTools.convert.sampleRate'),
                          enabled: !_processing,
                          keyboardType: TextInputType.number,
                        ),
                      ),
                    ],
                  ],
                ),
              if (isAmr)
                Text(l10n.tr('mediaTools.convert.amrHint'), style: hintStyle),
              const SizedBox(height: 8),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                children: <Widget>[
                  SizedBox(
                    width: 240,
                    child: _textField(
                      controller: _convertStartController,
                      label: l10n.tr('mediaTools.convert.start'),
                      enabled: !_processing,
                    ),
                  ),
                  SizedBox(
                    width: 240,
                    child: _textField(
                      controller: _convertDurationController,
                      label: l10n.tr('mediaTools.convert.duration'),
                      enabled: !_processing,
                    ),
                  ),
                ],
              ),
            ],
            if (isImageTarget) ...<Widget>[
              const SizedBox(height: 8),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                children: <Widget>[
                  SizedBox(
                    width: 200,
                    child: _textField(
                      controller: _convertWidthController,
                      label: l10n.tr('mediaTools.convert.width'),
                      enabled: !_processing,
                      keyboardType: TextInputType.number,
                    ),
                  ),
                  SizedBox(
                    width: 200,
                    child: _textField(
                      controller: _convertHeightController,
                      label: l10n.tr('mediaTools.convert.height'),
                      enabled: !_processing,
                      keyboardType: TextInputType.number,
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 12),
            Text(l10n.tr('mediaTools.hint.convert'), style: hintStyle),
          ];
          content = options;
        }
      case MediaToolMode.extractAudio:
        content = _withSpacing(<Widget>[
          _dropdown<String>(
            label: l10n.tr('mediaTools.extract.target'),
            value: _extractFormat,
            items: _extractFormats,
            labelBuilder: (value) => value.toUpperCase(),
            onChanged: (value) => setState(() => _extractFormat = value),
          ),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: <Widget>[
              SizedBox(
                width: 240,
                child: _textField(
                  controller: _extractBitrateController,
                  label: l10n.tr('mediaTools.extract.bitrate'),
                  enabled: !_processing,
                  keyboardType: TextInputType.number,
                ),
              ),
            ],
          ),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(l10n.tr('mediaTools.extract.copy')),
            value: _extractCopy,
            onChanged: _processing
                ? null
                : (value) => setState(() => _extractCopy = value),
          ),
          Text(l10n.tr('mediaTools.extract.hint'), style: hintStyle),
        ]);
      case MediaToolMode.trim:
        content = _withSpacing(<Widget>[
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: <Widget>[
              SizedBox(
                width: 240,
                child: _textField(
                  controller: _trimStartController,
                  label: l10n.tr('mediaTools.trim.start'),
                  enabled: !_processing,
                ),
              ),
              SizedBox(
                width: 240,
                child: _textField(
                  controller: _trimEndController,
                  label: l10n.tr('mediaTools.trim.end'),
                  enabled: !_processing,
                ),
              ),
            ],
          ),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(l10n.tr('mediaTools.trim.streamCopy')),
            value: _trimStreamCopy,
            onChanged: _processing
                ? null
                : (value) => setState(() => _trimStreamCopy = value),
          ),
          Text(l10n.tr('mediaTools.trim.hint'), style: hintStyle),
        ]);
      case MediaToolMode.normalize:
        content = _withSpacing(<Widget>[
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: <Widget>[
              SizedBox(
                width: 190,
                child: _textField(
                  controller: _normLufsController,
                  label: l10n.tr('mediaTools.normalize.lufs'),
                  enabled: !_processing,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                    signed: true,
                  ),
                ),
              ),
              SizedBox(
                width: 170,
                child: _textField(
                  controller: _normPeakController,
                  label: l10n.tr('mediaTools.normalize.truePeak'),
                  enabled: !_processing,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                    signed: true,
                  ),
                ),
              ),
              SizedBox(
                width: 120,
                child: _textField(
                  controller: _normLraController,
                  label: l10n.tr('mediaTools.normalize.lra'),
                  enabled: !_processing,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                ),
              ),
              SizedBox(
                width: 240,
                child: _textField(
                  controller: _normBitrateController,
                  label: l10n.tr('mediaTools.normalize.bitrate'),
                  enabled: !_processing,
                  keyboardType: TextInputType.number,
                ),
              ),
            ],
          ),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(l10n.tr('mediaTools.normalize.copyVideo')),
            value: _normCopyVideo,
            onChanged: _processing
                ? null
                : (value) => setState(() => _normCopyVideo = value),
          ),
          Text(l10n.tr('mediaTools.normalize.hint'), style: hintStyle),
        ]);
      case MediaToolMode.compress:
        content = _withSpacing(<Widget>[
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: <Widget>[
              SizedBox(
                width: 190,
                child: _textField(
                  controller: _compressTargetController,
                  label: l10n.tr('mediaTools.compress.targetKb'),
                  enabled: !_processing,
                  keyboardType: TextInputType.number,
                ),
              ),
              SizedBox(
                width: 190,
                child: _textField(
                  controller: _compressAudioController,
                  label: l10n.tr('mediaTools.compress.audioBitrate'),
                  enabled: !_processing,
                  keyboardType: TextInputType.number,
                ),
              ),
            ],
          ),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(l10n.tr('mediaTools.compress.twoPass')),
            value: _compressTwoPass,
            onChanged: _processing
                ? null
                : (value) => setState(() => _compressTwoPass = value),
          ),
          Text(l10n.tr('mediaTools.compress.hint'), style: hintStyle),
        ]);
      case MediaToolMode.frames:
        content = _withSpacing(<Widget>[
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: <Widget>[
              SizedBox(
                width: 150,
                child: _textField(
                  controller: _framesCountController,
                  label: l10n.tr('mediaTools.frames.count'),
                  enabled: !_processing,
                  keyboardType: TextInputType.number,
                ),
              ),
              SizedBox(
                width: 200,
                child: _textField(
                  controller: _framesWidthController,
                  label: l10n.tr('mediaTools.frames.width'),
                  enabled: !_processing,
                  keyboardType: TextInputType.number,
                ),
              ),
            ],
          ),
          _dropdown<String>(
            label: l10n.tr('mediaTools.frames.format'),
            value: _framesFormat,
            items: _imageFormats,
            labelBuilder: (value) => l10n.tr('mediaTools.format.$value'),
            onChanged: (value) => setState(() => _framesFormat = value),
          ),
          Text(l10n.tr('mediaTools.frames.hint'), style: hintStyle),
        ]);
      case MediaToolMode.cover:
        content = _withSpacing(<Widget>[
          _dropdown<String>(
            label: l10n.tr('mediaTools.cover.format'),
            value: _coverFormat,
            items: _imageFormats,
            labelBuilder: (value) => l10n.tr('mediaTools.format.$value'),
            onChanged: (value) => setState(() => _coverFormat = value),
          ),
          Text(l10n.tr('mediaTools.cover.hint'), style: hintStyle),
        ]);
      case MediaToolMode.transcribe:
        content = _withSpacing(<Widget>[
          _dropdown<String>(
            label: l10n.tr('mediaTools.transcribe.language'),
            value: _transcribeLanguage,
            items: _whisperLanguages,
            labelBuilder: (value) => _languageLabel(value, l10n),
            onChanged: (value) => setState(() => _transcribeLanguage = value),
          ),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: <Widget>[
              SizedBox(
                width: 260,
                child: _textField(
                  controller: _threadsController,
                  label: l10n.tr('mediaTools.transcribe.threads'),
                  enabled: !_processing,
                  keyboardType: TextInputType.number,
                ),
              ),
            ],
          ),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(l10n.tr('mediaTools.transcribe.translate')),
            value: _translate,
            onChanged: _processing
                ? null
                : (value) => setState(() => _translate = value),
          ),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(l10n.tr('mediaTools.transcribe.txt')),
            value: _outTxt,
            onChanged: _processing
                ? null
                : (value) => setState(() => _outTxt = value),
          ),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(l10n.tr('mediaTools.transcribe.srt')),
            value: _outSrt,
            onChanged: _processing
                ? null
                : (value) => setState(() => _outSrt = value),
          ),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(l10n.tr('mediaTools.transcribe.vtt')),
            value: _outVtt,
            onChanged: _processing
                ? null
                : (value) => setState(() => _outVtt = value),
          ),
          Text(l10n.tr('mediaTools.transcribe.hint'), style: hintStyle),
        ]);
    }

    final children = <Widget>[...content];
    if (!engineAvailable) {
      children.add(const SizedBox(height: 12));
      children.add(
        _NoticeBanner(
          icon: Icons.warning_amber_rounded,
          background: theme.colorScheme.errorContainer,
          foreground: theme.colorScheme.onErrorContainer,
          title: l10n.tr(
            transcribeMode
                ? 'mediaTools.whisperUnavailable'
                : 'mediaTools.engineUnavailable',
          ),
          message: l10n.tr(
            transcribeMode
                ? 'mediaTools.whisperUnavailableHint'
                : 'mediaTools.engineUnavailableHint',
          ),
        ),
      );
    }
    children.add(const SizedBox(height: 16));
    children.add(_buildOutputDirSection(l10n, theme));
    if (queueAsync.hasError) {
      children.add(const SizedBox(height: 12));
      children.add(
        Text(
          l10n.tr(
            'mediaTools.enqueueError',
            params: <String, String>{'error': '${queueAsync.error}'},
          ),
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.error,
          ),
        ),
      );
    }
    children.add(const SizedBox(height: 16));
    children.add(
      SizedBox(
        width: double.infinity,
        child: FilledButton.icon(
          onPressed: canRun ? _submit : null,
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
          icon: Icon(
            _processing ? Icons.hourglass_top : Icons.play_arrow_rounded,
          ),
          label: Text(
            _processing
                ? l10n.tr('mediaTools.processing')
                : l10n.tr(_mode.actionKey),
          ),
        ),
      ),
    );

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: children,
        ),
      ),
    );
  }

  List<Widget> _withSpacing(List<Widget> widgets) {
    final result = <Widget>[];
    for (var i = 0; i < widgets.length; i++) {
      if (i > 0) result.add(const SizedBox(height: 12));
      result.add(widgets[i]);
    }
    return result;
  }

  String _languageLabel(String code, AppLocalizations l10n) {
    switch (code) {
      case 'auto':
        return l10n.tr('mediaTools.transcribe.lang.auto');
      case 'ru':
        return l10n.tr('mediaTools.transcribe.lang.ru');
      case 'en':
        return l10n.tr('mediaTools.transcribe.lang.en');
      default:
        return code;
    }
  }

  Widget _buildOutputDirSection(AppLocalizations l10n, ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        const Divider(height: 24),
        Text(
          l10n.tr('imageTools.outputDir'),
          style: theme.textTheme.labelLarge,
        ),
        const SizedBox(height: 4),
        Text(
          _outputDir ?? l10n.tr('common.outputNearby'),
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 8),
        if (_canPickDir)
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              OutlinedButton.icon(
                onPressed: _processing ? null : _chooseOutputDir,
                icon: const Icon(Icons.folder_open_outlined),
                label: Text(l10n.tr('imageTools.chooseDir')),
              ),
              if (_outputDir != null)
                TextButton(
                  onPressed: _processing
                      ? null
                      : () => setState(() => _outputDir = null),
                  child: Text(l10n.tr('imageTools.resetDir')),
                ),
            ],
          )
        else
          Text(
            l10n.tr('imageTools.dirUnsupported'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
      ],
    );
  }

  Widget _textField({
    required TextEditingController controller,
    required String label,
    bool enabled = true,
    TextInputType? keyboardType,
  }) {
    return TextField(
      controller: controller,
      enabled: enabled,
      keyboardType: keyboardType,
      decoration: InputDecoration(
        labelText: label,
        isDense: true,
        border: const OutlineInputBorder(),
      ),
    );
  }

  Widget _dropdown<T>({
    required String label,
    required T value,
    required List<T> items,
    required String Function(T value) labelBuilder,
    required ValueChanged<T> onChanged,
  }) {
    return DropdownButtonFormField<T>(
      key: ValueKey<String>('$label-$value-${items.length}'),
      initialValue: value,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: label,
        isDense: true,
        border: const OutlineInputBorder(),
      ),
      items: <DropdownMenuItem<T>>[
        for (final item in items)
          DropdownMenuItem<T>(
            value: item,
            child: Text(
              labelBuilder(item),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
      onChanged: _processing || items.length <= 1
          ? null
          : (selected) {
              if (selected != null) onChanged(selected);
            },
    );
  }
}

class _NoticeBanner extends StatelessWidget {
  const _NoticeBanner({
    required this.icon,
    required this.background,
    required this.foreground,
    required this.title,
    this.message,
  });

  final IconData icon;
  final Color background;
  final Color foreground;
  final String title;
  final String? message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(icon, color: foreground),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  title,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: foreground,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (message != null) ...<Widget>[
                  const SizedBox(height: 2),
                  Text(
                    message!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: foreground,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
