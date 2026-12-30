/// Встроенный каталог компонентов OmniForge.
///
/// Отображаемые названия нейтральные (без сторонних брендов), а установка
/// выполняется только из нашего репозитория (`thodstein/omniforge`).
library;

/// Пакет компонента, устанавливаемый из нашего репозитория.
class DependencyPackage {
  const DependencyPackage({
    required this.id,
    required this.titleKey,
    required this.descriptionKey,
    required this.engineIds,
    required this.assetName,
    required this.approximateSizeMb,
    required this.requiredFiles,
    required this.applicationPaths,
  });

  /// Стабильный идентификатор пакета (совпадает с `id` в манифесте).
  final String id;

  /// Ключ локализации названия (`settings.deps.<id>.title`).
  final String titleKey;

  /// Ключ локализации описания (`settings.deps.<id>.desc`).
  final String descriptionKey;

  /// Идентификаторы движков (`EngineRegistry`), которые закрывает пакет.
  final List<String> engineIds;

  /// Нейтральное имя архива в нашем релизе (`of-dep-<id>.zip`).
  final String assetName;
  final int approximateSizeMb;

  /// Файлы, по наличию которых пакет считается установленным (относительно
  /// `enginesDir` или `modelsDir`; префикс `models/` — относительно modelsDir).
  final List<String> requiredFiles;

  /// Приложения/разделы, где используется компонент (ключи l10n).
  final List<String> applicationPaths;
}

/// Единый список компонентов приложения.
const List<DependencyPackage> kDependencyPackages = <DependencyPackage>[
  DependencyPackage(
    id: 'archive',
    titleKey: 'settings.deps.archive.title',
    descriptionKey: 'settings.deps.archive.desc',
    engineIds: <String>['7zip'],
    assetName: 'of-dep-archive.zip',
    approximateSizeMb: 2,
    requiredFiles: <String>['7z.exe', '7z.dll'],
    applicationPaths: <String>['tools.archives.title'],
  ),
  DependencyPackage(
    id: 'pdf',
    titleKey: 'settings.deps.pdf.title',
    descriptionKey: 'settings.deps.pdf.desc',
    engineIds: <String>['mupdf', 'qpdf'],
    assetName: 'of-dep-pdf.zip',
    approximateSizeMb: 95,
    requiredFiles: <String>['mutool.exe', 'qpdf.exe'],
    applicationPaths: <String>['tools.pdf.title'],
  ),
  DependencyPackage(
    id: 'graphics',
    titleKey: 'settings.deps.graphics.title',
    descriptionKey: 'settings.deps.graphics.desc',
    engineIds: <String>['imagemagick'],
    assetName: 'of-dep-graphics.zip',
    approximateSizeMb: 80,
    requiredFiles: <String>['magick.exe'],
    applicationPaths: <String>['tools.images.title', 'tools.documents.title'],
  ),
  DependencyPackage(
    id: 'media',
    titleKey: 'settings.deps.media.title',
    descriptionKey: 'settings.deps.media.desc',
    engineIds: <String>['ffmpeg'],
    assetName: 'of-dep-media.zip',
    approximateSizeMb: 170,
    requiredFiles: <String>['ffmpeg.exe', 'ffprobe.exe'],
    applicationPaths: <String>['tools.media.title'],
  ),
  DependencyPackage(
    id: 'documents',
    titleKey: 'settings.deps.documents.title',
    descriptionKey: 'settings.deps.documents.desc',
    engineIds: <String>['libreoffice'],
    assetName: 'of-dep-documents.zip',
    approximateSizeMb: 520,
    requiredFiles: <String>['LibreOfficePortable/program/soffice.com'],
    applicationPaths: <String>['tools.documents.title'],
  ),
  DependencyPackage(
    id: 'markup',
    titleKey: 'settings.deps.markup.title',
    descriptionKey: 'settings.deps.markup.desc',
    engineIds: <String>['pandoc'],
    assetName: 'of-dep-markup.zip',
    approximateSizeMb: 150,
    requiredFiles: <String>['pandoc.exe'],
    applicationPaths: <String>['tools.documents.title'],
  ),
  DependencyPackage(
    id: 'djvu',
    titleKey: 'settings.deps.djvu.title',
    descriptionKey: 'settings.deps.djvu.desc',
    engineIds: <String>['djvulibre'],
    assetName: 'of-dep-djvu.zip',
    approximateSizeMb: 30,
    requiredFiles: <String>['ddjvu.exe'],
    applicationPaths: <String>['tools.documents.title'],
  ),
  DependencyPackage(
    id: 'ocr',
    titleKey: 'settings.deps.ocr.title',
    descriptionKey: 'settings.deps.ocr.desc',
    engineIds: <String>['rapidocr'],
    assetName: 'of-dep-ocr.zip',
    approximateSizeMb: 60,
    requiredFiles: <String>[
      'RapidOCR-json.exe',
      'models/ch_PP-OCRv4_det_infer.onnx',
      'models/ch_ppocr_mobile_v2.0_cls_infer.onnx',
      'models/cyrillic_PP-OCRv3_rec_infer.onnx',
      'models/en_PP-OCRv4_rec_infer.onnx',
      'models/cyrillic_dict.txt',
      'models/en_dict.txt',
    ],
    applicationPaths: <String>['tools.ocr.title'],
  ),
  DependencyPackage(
    id: 'speech',
    titleKey: 'settings.deps.speech.title',
    descriptionKey: 'settings.deps.speech.desc',
    engineIds: <String>['whisper'],
    assetName: 'of-dep-speech.zip',
    approximateSizeMb: 200,
    requiredFiles: <String>[
      'whisper-cli.exe',
      'models/whisper/ggml-small-q5_1.bin',
    ],
    applicationPaths: <String>['tools.media.title'],
  ),
];

/// Находит пакет по идентификатору.
DependencyPackage? dependencyPackageById(String id) {
  for (final package in kDependencyPackages) {
    if (package.id == id) return package;
  }
  return null;
}
