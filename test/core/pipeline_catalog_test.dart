import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/pipeline/pipeline_catalog.dart';
import 'package:omniforge/core/pipeline/pipeline_templates.dart';
import 'package:omniforge/core/pipeline/pipeline_validator.dart';
import 'package:omniforge/engines/task_pipeline.dart';

void main() {
  group('PipelineCatalog', () {
    test('операции уникальны, типы узлов и параметры согласованы', () {
      final ids = <String>{};
      for (final operation in PipelineCatalog.operations) {
        expect(
          ids.add(operation.id),
          isTrue,
          reason: 'дубликат операции ${operation.id}',
        );
        expect(operation.title.trim(), isNotEmpty);
        expect(operation.description.trim(), isNotEmpty);
        expect(PipelineCatalog.nodeTypeById(operation.nodeType), isNotNull);
        expect(
          PipelineCatalog.operationsForType(operation.nodeType),
          contains(operation),
        );
        final keys = <String>{};
        for (final param in operation.params) {
          expect(
            keys.add(param.key),
            isTrue,
            reason: '${operation.id}: дубликат параметра ${param.key}',
          );
          expect(param.label.trim(), isNotEmpty);
          if (param.kind == PipelineParamKind.enumeration) {
            expect(
              param.options,
              isNotEmpty,
              reason: '${operation.id}.${param.key}: нужны options',
            );
            final values = param.options
                .map((option) => option.value.toLowerCase())
                .toList(growable: false);
            expect(
              values.toSet().length,
              values.length,
              reason: '${operation.id}.${param.key}: дубликат options',
            );
            if (param.defaultValue != null) {
              expect(
                values,
                contains('${param.defaultValue}'.toLowerCase()),
                reason: '${operation.id}.${param.key}: default не из options',
              );
            }
          }
          final defaultValue = param.defaultValue;
          if (defaultValue != null &&
              (param.kind == PipelineParamKind.integer ||
                  param.kind == PipelineParamKind.number)) {
            final numeric = defaultValue as num;
            if (param.min != null) {
              expect(
                numeric,
                greaterThanOrEqualTo(param.min!),
                reason: '${operation.id}.${param.key}: default < min',
              );
            }
            if (param.max != null) {
              expect(
                numeric,
                lessThanOrEqualTo(param.max!),
                reason: '${operation.id}.${param.key}: default > max',
              );
            }
          }
        }
      }
      expect(PipelineCatalog.operationById('ocr.recognize'), isNotNull);
      expect(PipelineCatalog.operationById('ocr.searchablePdf'), isNotNull);
      expect(PipelineCatalog.operationById('ocr.tables'), isNotNull);
      expect(PipelineCatalog.operationById('ocr.requisites'), isNotNull);
      expect(PipelineCatalog.operationById('convert.file'), isNotNull);
      expect(PipelineCatalog.operationById('text.encoding'), isNotNull);
      expect(PipelineCatalog.operationById('image.toSize'), isNotNull);
      expect(PipelineCatalog.operationById('image.resize'), isNotNull);
      expect(PipelineCatalog.operationById('image.convert'), isNotNull);
      expect(PipelineCatalog.operationById('image.preprocess'), isNotNull);
      expect(PipelineCatalog.operationById('pdf.compress'), isNotNull);
      expect(PipelineCatalog.operationById('pdf.toPdfA'), isNotNull);
      expect(PipelineCatalog.operationById('pdf.redact'), isNotNull);
      expect(PipelineCatalog.operationById('archive.create'), isNotNull);
      expect(PipelineCatalog.operationById('media.compress'), isNotNull);
      expect(PipelineCatalog.operationById('media.extractAudio'), isNotNull);
      expect(PipelineCatalog.operationById('speech.transcribe'), isNotNull);
      expect(PipelineCatalog.operationById('condition.fileSize'), isNotNull);
      expect(PipelineCatalog.operationById('condition.extensionIn'), isNotNull);
      expect(PipelineCatalog.operationById('condition.nameMatches'), isNotNull);
      expect(
        PipelineCatalog.operationById('condition.variableEquals'),
        isNotNull,
      );
      expect(
        PipelineCatalog.operationById('condition.hasTextLayer'),
        isNotNull,
      );
      expect(PipelineCatalog.operationById('output.save'), isNotNull);
      expect(PipelineCatalog.operationById('output.manifest'), isNotNull);
      expect(
        PipelineCatalog.operationById('output.save')!.nodeType,
        PipelineNodeTypes.output,
      );
      expect(
        PipelineCatalog.operationById('ocr.recognize')!.nodeType,
        PipelineNodeTypes.intelligent,
      );
      expect(
        PipelineCatalog.operationById('archive.create')!.passInputsList,
        isTrue,
      );
      expect(PipelineCatalog.operationById('input.files')!.jobKind, isNull);
    });

    test('каталог типов узлов содержит все пять типов', () {
      expect(
        PipelineCatalog.nodeTypes.map((spec) => spec.type).toList(),
        PipelineNodeTypes.all,
      );
      for (final type in PipelineNodeTypes.all) {
        final spec = PipelineCatalog.nodeTypeById(type);
        expect(spec, isNotNull);
        expect(spec!.title.trim(), isNotEmpty);
        expect(PipelineCatalog.operationsForType(type), isNotEmpty);
      }
      expect(PipelineCatalog.nodeTypeById('unknown'), isNull);
      expect(PipelineCatalog.operationById('unknown.op'), isNull);
    });

    test('PipelineParamKind.tryParse понимает wire-имена', () {
      expect(PipelineParamKind.tryParse('string'), PipelineParamKind.string);
      expect(PipelineParamKind.tryParse('int'), PipelineParamKind.integer);
      expect(PipelineParamKind.tryParse('double'), PipelineParamKind.number);
      expect(PipelineParamKind.tryParse('bool'), PipelineParamKind.boolean);
      expect(PipelineParamKind.tryParse('enum'), PipelineParamKind.enumeration);
      expect(PipelineParamKind.tryParse('text'), PipelineParamKind.multiline);
      expect(PipelineParamKind.tryParse(''), isNull);
      expect(PipelineParamKind.tryParse('nope'), isNull);
    });
  });

  group('PipelineCatalog: новые операции и параметры', () {
    test('OCR-операции содержат раскладку и игнорируемые области', () {
      for (final id in <String>[
        'ocr.recognize',
        'ocr.searchablePdf',
        'ocr.tables',
        'ocr.requisites',
      ]) {
        final operation = PipelineCatalog.operationById(id)!;
        final keys = operation.params.map((param) => param.key).toSet();
        expect(
          keys,
          containsAll(<String>[
            'layout',
            'ignoreTopPercent',
            'ignoreBottomPercent',
            'ignoreRegions',
          ]),
          reason: id,
        );
        final layout = operation.paramByKey('layout')!;
        expect(layout.kind, PipelineParamKind.enumeration);
        expect(layout.defaultValue, 'auto');
        expect(layout.options, hasLength(9));
        expect(operation.paramByKey('ignoreTopPercent')!.max, 40);
        expect(operation.paramByKey('ignoreTopPercent')!.defaultValue, 0);
        expect(operation.paramByKey('ignoreBottomPercent')!.defaultValue, 0);
      }
    });

    test('image.split и image.adjust описаны с валидацией', () {
      final split = PipelineCatalog.operationById('image.split')!;
      expect(split.jobKind, 'image.split');
      expect(split.multiOutput, isTrue);
      expect(
        split.params.map((param) => param.key).toSet(),
        containsAll(<String>[
          'rows',
          'columns',
          'rowPercentages',
          'columnPercentages',
          'format',
          'quality',
        ]),
      );
      expect(split.paramByKey('rows')!.required, isTrue);
      expect(split.paramByKey('format')!.defaultValue, 'keep');

      final adjust = PipelineCatalog.operationById('image.adjust')!;
      expect(adjust.jobKind, 'image.adjust');
      expect(
        adjust.params.map((param) => param.key).toSet(),
        containsAll(<String>[
          'preset',
          'brightness',
          'contrast',
          'saturation',
          'gamma',
          'exposure',
          'hue',
          'format',
          'quality',
        ]),
      );
      expect(adjust.validator!(const <String, Object?>{}), isNotNull);
      expect(
        adjust.validator!(const <String, Object?>{'preset': 'none'}),
        isNotNull,
      );
      expect(
        adjust.validator!(const <String, Object?>{'preset': 'sepia'}),
        isNull,
      );
      expect(
        adjust.validator!(const <String, Object?>{'brightness': 10}),
        isNull,
      );
    });

    test('PDF: метаданные, экспорт страниц и flatten описаны в каталоге', () {
      final metadata = PipelineCatalog.operationById('pdf.metadata')!;
      expect(metadata.jobKind, 'pdf.metadata');
      final metadataKeys = metadata.params.map((param) => param.key).toSet();
      expect(
        metadataKeys,
        containsAll(<String>[
          'title',
          'author',
          'subject',
          'keywords',
          'creator',
          'producer',
          'creationDate',
          'modDate',
          'stripAll',
          'removeAttachments',
          'readOnly',
          'password',
        ]),
      );
      expect(metadata.paramByKey('password')!.secret, isTrue);

      final toImages = PipelineCatalog.operationById('pdf.toImages')!;
      expect(toImages.jobKind, 'pdf.toImages');
      expect(toImages.multiOutput, isTrue);
      expect(
        toImages.params.map((param) => param.key).toSet(),
        containsAll(<String>[
          'pages',
          'dpi',
          'format',
          'quality',
          'grayscale',
          'password',
        ]),
      );
      expect(toImages.paramByKey('dpi')!.defaultValue, 150);
      expect(toImages.paramByKey('format')!.defaultValue, 'png');

      final flatten = PipelineCatalog.operationById('pdf.flatten')!;
      expect(flatten.jobKind, 'pdf.flatten');
      expect(
        flatten.validator!(const <String, Object?>{
          'annotations': false,
          'forms': false,
          'removeAnnotations': false,
        }),
        isNotNull,
      );
      expect(
        flatten.validator!(const <String, Object?>{
          'annotations': false,
          'forms': false,
          'removeAnnotations': true,
        }),
        isNull,
      );
      expect(flatten.validator!(const <String, Object?>{}), isNull);
    });

    test('convert.file содержит опции изображений и медиа', () {
      final convert = PipelineCatalog.operationById('convert.file')!;
      final keys = convert.params.map((param) => param.key).toSet();
      expect(
        keys,
        containsAll(<String>[
          'quality',
          'maxWidth',
          'maxHeight',
          'stripMetadata',
          'grayscale',
          'autoOrient',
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
          'startSeconds',
          'durationSeconds',
        ]),
      );
    });
  });

  group('PipelineTemplates', () {
    test('шаблоны валидны, согласованы с каталогом и сериализуются в JSON', () {
      expect(PipelineTemplates.all.length, inInclusiveRange(3, 5));
      final ids = <String>{};
      for (final template in PipelineTemplates.all) {
        expect(ids.add(template.id), isTrue);
        expect(template.name.trim(), isNotEmpty);
        expect(template.description.trim(), isNotEmpty);
        expect(
          PipelineValidator.validate(template.graph),
          isEmpty,
          reason: 'шаблон ${template.id} должен быть валиден',
        );
        for (final node in template.graph.nodes) {
          final operation = PipelineCatalog.operationById(node.operation);
          expect(operation, isNotNull);
          expect(operation!.nodeType, node.type);
          for (final param in operation.params.where((p) => p.required)) {
            expect(
              node.params[param.key],
              isNotNull,
              reason: '${template.id}/${node.id}: нет ${param.key}',
            );
          }
        }
        final decoded = PipelineGraph.decode(template.graph.encode());
        expect(PipelineValidator.validate(decoded), isEmpty);
        expect(decoded.nodes.length, template.graph.nodes.length);
        expect(decoded.edges.length, template.graph.edges.length);
        expect(PipelineTemplates.byId(template.id), same(template));
      }
      expect(PipelineTemplates.byId('nope'), isNull);
    });

    test('шаблон сжатия PDF содержит ветвление condition true/false', () {
      final template = PipelineTemplates.pdfCompressTo5Mb;
      expect(template.graph.nodes.any((n) => n.type == 'condition'), isTrue);
      final labels = template.graph.edges
          .where((e) => e.condition != null)
          .map((e) => e.condition)
          .toSet();
      expect(labels, <String>{'true', 'false'});
    });
  });
}
