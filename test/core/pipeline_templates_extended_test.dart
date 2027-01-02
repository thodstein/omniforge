import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/pipeline/pipeline_catalog.dart';
import 'package:omniforge/core/pipeline/pipeline_templates.dart';
import 'package:omniforge/core/pipeline/pipeline_templates_extended.dart';
import 'package:omniforge/core/pipeline/pipeline_validator.dart';
import 'package:omniforge/engines/task_pipeline.dart';

const List<String> _expectedIds = <String>[
  'web-optimize',
  'email-friendly',
  'privacy-scrub',
  'social-square',
  'watermark-batch',
  'shrink-pdf-email',
  'podcast-polish',
  'cut-out-subject',
  'restore-old-photo',
  'anonymize-photo',
  'product-photo-white',
  'profile-avatar',
  'scan-cleanup',
  'gif-web-share',
  'web-ready-video',
  'vertical-social-video',
  'short-gif-clip',
  'video-to-clean-mp3',
  'muted-webm-loop',
  'voice-memo-cleanup',
  'transcription-prep',
  'web-ready-pdf',
  'shrink-scanned-pdf',
  'markdown-report-pdf',
  'print-booklet-pdf',
  'pdf-to-epub',
  'word-to-shareable-pdf',
  'csv-to-pdf',
  'csv-to-xml',
  'chart-share-image',
];

void main() {
  group('PipelineTemplatesExtended', () {
    test('ровно 30 шаблонов с ожидаемыми уникальными id', () {
      final templates = PipelineTemplatesExtended.all;
      expect(templates, hasLength(30));
      final ids = templates.map((template) => template.id).toList();
      expect(ids.toSet(), hasLength(ids.length));
      expect(ids.toSet(), _expectedIds.toSet());
      expect(PipelineTemplatesExtended.ids, _expectedIds.toSet());
      for (final id in _expectedIds) {
        expect(
          PipelineTemplatesExtended.byId(id),
          isNotNull,
          reason: 'нет шаблона $id',
        );
      }
      expect(PipelineTemplatesExtended.byId('nope'), isNull);
    });

    test('все 35 шаблонов PipelineTemplates.all уникальны и валидны', () {
      expect(PipelineTemplates.all, hasLength(35));
      final ids = <String>{};
      for (final template in PipelineTemplates.all) {
        expect(
          ids.add(template.id),
          isTrue,
          reason: 'дубликат id шаблона ${template.id}',
        );
        expect(template.name.trim(), isNotEmpty, reason: template.id);
        expect(
          template.name.length,
          lessThanOrEqualTo(80),
          reason: '${template.id}: имя длиннее 80 символов',
        );
        expect(template.description.trim(), isNotEmpty, reason: template.id);
        expect(
          PipelineValidator.validate(template.graph),
          isEmpty,
          reason: 'шаблон ${template.id} должен проходить валидатор',
        );
        expect(PipelineTemplates.byId(template.id), same(template));
      }
      // Базовые шаблоны сохранены.
      for (final id in <String>[
        'ocr-searchable-pdf',
        'pdf-compress-5mb',
        'convert-to-pdfa',
        'archive-zip',
        'transcribe-txt-srt',
      ]) {
        expect(PipelineTemplates.byId(id), isNotNull, reason: id);
      }
    });

    test('узлы и параметры расширенных шаблонов согласованы с каталогом', () {
      for (final template in PipelineTemplatesExtended.all) {
        final nodeIds = <String>{};
        for (final node in template.graph.nodes) {
          expect(
            nodeIds.add(node.id),
            isTrue,
            reason: '${template.id}/${node.id}',
          );
          final operation = PipelineCatalog.operationById(node.operation);
          expect(
            operation,
            isNotNull,
            reason: '${template.id}/${node.id}: операция ${node.operation}',
          );
          expect(
            operation!.nodeType,
            node.type,
            reason: '${template.id}/${node.id}: тип узла',
          );
          final allowedKeys = operation.params.map((p) => p.key).toSet();
          for (final key in node.params.keys) {
            expect(
              allowedKeys,
              contains(key),
              reason: '${template.id}/${node.id}: лишний параметр $key',
            );
          }
          for (final param in operation.params.where((p) => p.required)) {
            expect(
              node.params[param.key],
              isNotNull,
              reason: '${template.id}/${node.id}: нет ${param.key}',
            );
          }
        }
        expect(
          template.graph.nodes.where((n) => n.type == PipelineNodeTypes.input),
          hasLength(1),
          reason: template.id,
        );
        expect(
          template.graph.nodes.where((n) => n.type == PipelineNodeTypes.output),
          isNotEmpty,
          reason: template.id,
        );
        // Линейная цепочка: узлов на один больше, чем рёбер.
        expect(
          template.graph.edges.length,
          template.graph.nodes.length - 1,
          reason: template.id,
        );

        final decoded = PipelineGraph.decode(template.graph.encode());
        expect(
          PipelineValidator.validate(decoded),
          isEmpty,
          reason: template.id,
        );
        expect(decoded.nodes.length, template.graph.nodes.length);
        expect(decoded.edges.length, template.graph.edges.length);
      }
    });

    test(
      'описания не содержат заглушек и шаблоны покрывают ключевые сценарии',
      () {
        for (final template in PipelineTemplatesExtended.all) {
          final text = '${template.name} ${template.description}'.toLowerCase();
          expect(text.contains('todo'), isFalse, reason: template.id);
          expect(text.contains('fixme'), isFalse, reason: template.id);
        }
        final byId = <String, PipelineTemplate>{
          for (final template in PipelineTemplatesExtended.all)
            template.id: template,
        };
        expect(
          byId['privacy-scrub']!.graph.nodes.map((n) => n.operation),
          containsAll(<String>['image.stripMetadata', 'image.convert']),
        );
        expect(
          byId['web-ready-video']!.graph.nodes.map((n) => n.operation),
          containsAll(<String>['convert.file', 'media.compress']),
        );
        expect(
          byId['print-booklet-pdf']!.graph.nodes.map((n) => n.operation),
          containsAll(<String>['pdf.pageNumbers', 'pdf.print']),
        );
        expect(
          byId['csv-to-xml']!.graph.nodes
              .where((n) => n.operation == 'convert.file')
              .map((n) => n.params['targetFormat'])
              .toList(),
          <String>['json', 'xml'],
        );
        expect(
          byId['transcription-prep']!.graph.nodes.map((n) => n.operation),
          containsAll(<String>[
            'media.normalize',
            'media.extractAudio',
            'speech.transcribe',
          ]),
        );
      },
    );
  });
}
