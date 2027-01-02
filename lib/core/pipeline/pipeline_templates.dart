import '../../engines/task_pipeline.dart';
import 'pipeline_catalog.dart';
import 'pipeline_templates_extended.dart';

/// Статический шаблон пайплайна для конструктора и быстрого запуска.
class PipelineTemplate {
  const PipelineTemplate({
    required this.id,
    required this.name,
    required this.description,
    required this.graph,
  });

  final String id;

  /// Русское название шаблона.
  final String name;

  /// Русское описание.
  final String description;

  /// Готовый граф, согласованный с [PipelineCatalog] и [PipelineValidator].
  final PipelineGraph graph;
}

/// Встроенные шаблоны пайплайнов (графы — константы, копируются как JSON).
abstract final class PipelineTemplates {
  static const PipelineTemplate ocrToSearchablePdf = PipelineTemplate(
    id: 'ocr-searchable-pdf',
    name: 'OCR в Searchable PDF',
    description:
        'Распознаёт сканы и PDF в PDF с невидимым текстовым слоем, '
        'добавляет .omniforge.json и сохраняет результаты.',
    graph: PipelineGraph(
      nodes: <PipelineNode>[
        PipelineNode(
          id: 'input',
          type: PipelineNodeTypes.input,
          operation: 'input.files',
          params: <String, Object?>{
            'extensions': 'pdf,png,jpg,jpeg,tif,tiff,bmp,webp',
          },
        ),
        PipelineNode(
          id: 'ocr',
          type: PipelineNodeTypes.intelligent,
          operation: 'ocr.searchablePdf',
          params: <String, Object?>{
            'language': 'mixed',
            'dpi': 200,
            'preprocess': false,
            'extractRequisites': true,
            'index': true,
          },
        ),
        PipelineNode(
          id: 'save',
          type: PipelineNodeTypes.output,
          operation: 'output.save',
        ),
      ],
      edges: <PipelineEdge>[
        PipelineEdge(from: 'input', to: 'ocr'),
        PipelineEdge(from: 'ocr', to: 'save'),
      ],
    ),
  );

  static const PipelineTemplate pdfCompressTo5Mb = PipelineTemplate(
    id: 'pdf-compress-5mb',
    name: 'Сжать PDF до 5 МБ',
    description:
        'Если PDF больше 5 МБ — сжимает до целевого размера, иначе '
        'сохраняет без изменений (ветвление по размеру файла).',
    graph: PipelineGraph(
      nodes: <PipelineNode>[
        PipelineNode(
          id: 'input',
          type: PipelineNodeTypes.input,
          operation: 'input.files',
          params: <String, Object?>{'extensions': 'pdf'},
        ),
        PipelineNode(
          id: 'check',
          type: PipelineNodeTypes.condition,
          operation: 'condition.fileSize',
          params: <String, Object?>{'operator': 'gt', 'megabytes': 5},
        ),
        PipelineNode(
          id: 'compress',
          type: PipelineNodeTypes.transform,
          operation: 'pdf.compress',
          params: <String, Object?>{
            'preset': 'office',
            'targetBytes': 5242880,
            'linearize': true,
          },
        ),
        PipelineNode(
          id: 'save',
          type: PipelineNodeTypes.output,
          operation: 'output.save',
        ),
      ],
      edges: <PipelineEdge>[
        PipelineEdge(from: 'input', to: 'check'),
        PipelineEdge(from: 'check', to: 'compress', condition: 'true'),
        PipelineEdge(from: 'compress', to: 'save'),
        PipelineEdge(from: 'check', to: 'save', condition: 'false'),
      ],
    ),
  );

  static const PipelineTemplate convertToPdfA = PipelineTemplate(
    id: 'convert-to-pdfa',
    name: 'Конвертировать в PDF/A',
    description:
        'Экспортирует PDF в PDF/A-2b, сохраняет результат и формирует '
        'манифест .omniforge.json.',
    graph: PipelineGraph(
      nodes: <PipelineNode>[
        PipelineNode(
          id: 'input',
          type: PipelineNodeTypes.input,
          operation: 'input.files',
          params: <String, Object?>{'extensions': 'pdf'},
        ),
        PipelineNode(
          id: 'pdfa',
          type: PipelineNodeTypes.transform,
          operation: 'pdf.toPdfA',
          params: <String, Object?>{'conformance': '2b'},
        ),
        PipelineNode(
          id: 'save',
          type: PipelineNodeTypes.output,
          operation: 'output.save',
        ),
        PipelineNode(
          id: 'manifest',
          type: PipelineNodeTypes.output,
          operation: 'output.manifest',
          params: <String, Object?>{'extractRequisites': true},
        ),
      ],
      edges: <PipelineEdge>[
        PipelineEdge(from: 'input', to: 'pdfa'),
        PipelineEdge(from: 'pdfa', to: 'save'),
        PipelineEdge(from: 'pdfa', to: 'manifest'),
      ],
    ),
  );

  static const PipelineTemplate archiveZip = PipelineTemplate(
    id: 'archive-zip',
    name: 'Архив ZIP',
    description: 'Упаковывает каждый входной файл в отдельный ZIP-архив.',
    graph: PipelineGraph(
      nodes: <PipelineNode>[
        PipelineNode(
          id: 'input',
          type: PipelineNodeTypes.input,
          operation: 'input.files',
        ),
        PipelineNode(
          id: 'archive',
          type: PipelineNodeTypes.transform,
          operation: 'archive.create',
          params: <String, Object?>{'format': 'zip', 'compressionLevel': 5},
        ),
        PipelineNode(
          id: 'save',
          type: PipelineNodeTypes.output,
          operation: 'output.save',
        ),
      ],
      edges: <PipelineEdge>[
        PipelineEdge(from: 'input', to: 'archive'),
        PipelineEdge(from: 'archive', to: 'save'),
      ],
    ),
  );

  static const PipelineTemplate transcribeToText = PipelineTemplate(
    id: 'transcribe-txt-srt',
    name: 'Транскрибация в TXT/SRT',
    description:
        'Расшифровывает аудио и видео офлайн (whisper.cpp) в TXT и SRT '
        'с сохранением в каталог результатов.',
    graph: PipelineGraph(
      nodes: <PipelineNode>[
        PipelineNode(
          id: 'input',
          type: PipelineNodeTypes.input,
          operation: 'input.files',
        ),
        PipelineNode(
          id: 'transcribe',
          type: PipelineNodeTypes.intelligent,
          operation: 'speech.transcribe',
          params: <String, Object?>{
            'language': 'auto',
            'txt': true,
            'srt': true,
            'vtt': false,
          },
        ),
        PipelineNode(
          id: 'save',
          type: PipelineNodeTypes.output,
          operation: 'output.save',
        ),
      ],
      edges: <PipelineEdge>[
        PipelineEdge(from: 'input', to: 'transcribe'),
        PipelineEdge(from: 'transcribe', to: 'save'),
      ],
    ),
  );

  /// Все шаблоны: 5 базовых и 30 расширенных (всего 35).
  static final List<PipelineTemplate> all = List<PipelineTemplate>.unmodifiable(
    <PipelineTemplate>[
      ocrToSearchablePdf,
      pdfCompressTo5Mb,
      convertToPdfA,
      archiveZip,
      transcribeToText,
      ...PipelineTemplatesExtended.all,
    ],
  );

  static PipelineTemplate? byId(String id) {
    for (final template in all) {
      if (template.id == id) return template;
    }
    return null;
  }
}
