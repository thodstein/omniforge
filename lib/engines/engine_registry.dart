import '../core/logging/app_logger.dart';
import 'base_engine.dart';
import 'sidecar/sidecar_cli_engine.dart';
import 'sidecar/sidecar_paths.dart';

/// Реестр адаптеров движков с health-check и поиском по идентификатору.
class EngineRegistry {
  EngineRegistry({required this.paths, List<ProcessingEngineAdapter>? adapters})
    : _adapters = List<ProcessingEngineAdapter>.unmodifiable(
        adapters ?? defaultSidecarAdapters(paths),
      );

  final SidecarPaths paths;
  final List<ProcessingEngineAdapter> _adapters;

  List<ProcessingEngineAdapter> get adapters => _adapters;

  ProcessingEngineAdapter? byId(String id) {
    for (final adapter in _adapters) {
      if (adapter.id == id) return adapter;
    }
    return null;
  }

  /// Опрашивает все движки (параллельно) и возвращает их состояние.
  Future<List<EngineHealth>> probeAll() async {
    final results = await Future.wait<EngineHealth>(
      _adapters.map((adapter) async {
        try {
          return await adapter.probe();
        } on Object catch (error) {
          AppLogger.warn('engines', 'probe ${adapter.id}: $error');
          return EngineHealth.unavailable(
            adapter.id,
            message: 'Ошибка проверки: $error',
          );
        }
      }),
    );
    return results;
  }

  Future<void> dispose() async {
    for (final adapter in _adapters) {
      await adapter.dispose();
    }
  }

  /// Спецификации портативных CLI-движков Windows (см. `AGENT_PLAYBOOK.md` §3).
  static List<SidecarCliSpec> get defaultSpecs => const <SidecarCliSpec>[
    SidecarCliSpec(
      id: '7zip',
      displayName: '7-Zip CLI',
      kind: EngineKind.archive,
      executableName: '7za.exe',
      versionArguments: <String>['i'],
      versionPattern: r'7-Zip[^\d]*(\d+\.\d+)',
    ),
    SidecarCliSpec(
      id: 'mupdf',
      displayName: 'MuPDF (mutool)',
      kind: EngineKind.pdf,
      executableName: 'mutool.exe',
      versionArguments: <String>['-v'],
      versionPattern: r'mutool\s+version\s+([\w.\-]+)',
    ),
    SidecarCliSpec(
      id: 'qpdf',
      displayName: 'QPDF',
      kind: EngineKind.pdf,
      executableName: 'qpdf.exe',
      versionArguments: <String>['--version'],
      versionPattern: r'qpdf\s+version\s+([\w.\-]+)',
    ),
    SidecarCliSpec(
      id: 'ffmpeg',
      displayName: 'FFmpeg',
      kind: EngineKind.media,
      executableName: 'ffmpeg.exe',
      versionArguments: <String>['-version'],
      versionPattern: r'ffmpeg\s+version\s+(\S+)',
    ),
    SidecarCliSpec(
      id: 'imagemagick',
      displayName: 'ImageMagick',
      kind: EngineKind.image,
      executableName: 'magick.exe',
      versionArguments: <String>['--version'],
      versionPattern: r'ImageMagick\s+([\w.\-]+)',
    ),
    SidecarCliSpec(
      id: 'pandoc',
      displayName: 'Pandoc',
      kind: EngineKind.office,
      executableName: 'pandoc.exe',
      versionArguments: <String>['--version'],
      versionPattern: r'pandoc\s+([\d.]+)',
    ),
    SidecarCliSpec(
      id: 'djvulibre',
      displayName: 'DjVuLibre (ddjvu)',
      kind: EngineKind.other,
      executableName: 'ddjvu.exe',
      // ddjvu не печатает версию: --help возвращает код 1 и баннер «DjVu decompression utility».
      versionArguments: <String>['--help'],
      allowNonZeroExit: true,
      fixedVersion: '3.5.29',
      optional: true,
    ),
    SidecarCliSpec(
      id: 'rapidocr',
      displayName: 'RapidOCR-json (ONNX)',
      kind: EngineKind.ocr,
      executableName: 'RapidOCR-json.exe',
      versionArguments: <String>['--version'],
    ),
    SidecarCliSpec(
      id: 'whisper',
      displayName: 'whisper.cpp (whisper-cli)',
      kind: EngineKind.speech,
      executableName: 'whisper-cli.exe',
      versionArguments: <String>['--help'],
    ),
  ];

  static List<ProcessingEngineAdapter> defaultSidecarAdapters(
    SidecarPaths paths,
  ) {
    return defaultSpecs
        .map((spec) => SidecarCliEngine(spec: spec, paths: paths))
        .toList(growable: false);
  }
}
