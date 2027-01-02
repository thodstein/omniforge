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

  group('PipelineCatalog: все зарегистрированные операции', () {
    test('каждая зарегистрированная операция задания есть в каталоге', () {
      const registeredKinds = <String>[
        'convert.file',
        'text.encoding',
        'spreadsheet.diff',
        'spreadsheet.merge',
        'spreadsheet.mailMerge',
        'media.extractAudio',
        'media.trim',
        'media.normalize',
        'media.compress',
        'media.frames',
        'media.cover',
        'speech.transcribe',
        'archive.create',
        'archive.extract',
        'ocr.recognize',
        'ocr.searchablePdf',
        'ocr.tables',
        'ocr.requisites',
        'image.convert',
        'image.toSize',
        'image.stripMetadata',
        'image.updateMetadata',
        'image.resize',
        'image.crop',
        'image.rotate',
        'image.identify',
        'image.deskew',
        'image.binarize',
        'image.preprocess',
        'image.stitch',
        'image.contactSheet',
        'image.split',
        'image.adjust',
        'pdf.merge',
        'pdf.split',
        'pdf.compress',
        'pdf.encrypt',
        'pdf.decrypt',
        'pdf.redact',
        'pdf.sanitizeMetadata',
        'pdf.toPdfA',
        'pdf.validatePdfA',
        'pdf.pagePlan',
        'pdf.watermark',
        'pdf.pageNumbers',
        'pdf.bates',
        'pdf.signatureStamp',
        'pdf.fillForm',
        'pdf.diff',
        'pdf.print',
        'pdf.qrSplit',
        'pdf.qrSheets',
        'pdf.repair',
        'pdf.linearize',
        'pdf.extract',
        'pdf.metadata',
        'pdf.toImages',
        'pdf.flatten',
        'convert.zip',
        'ocr.barcodes',
        'ocr.books',
        'image.watermark',
        'image.collage',
        'image.compare',
        'image.curves',
        'image.lut',
        'image.filter',
        'image.privacyRedact',
        'image.idPhoto',
        'image.vectorize',
        'pdf.sign',
        'pdf.accessibility',
        'pdf.removeBlank',
        'pdf.autoRotate',
      ];
      final catalogKinds = <String>{};
      for (final operation in PipelineCatalog.operations) {
        final kind = operation.jobKind;
        if (kind != null) catalogKinds.add(kind);
      }
      for (final kind in registeredKinds) {
        final operation = PipelineCatalog.operationById(kind);
        expect(operation, isNotNull, reason: kind);
        expect(operation!.jobKind, kind, reason: kind);
        expect(
          operation.nodeType,
          isNot(PipelineNodeTypes.input),
          reason: kind,
        );
        expect(
          operation.nodeType,
          isNot(PipelineNodeTypes.condition),
          reason: kind,
        );
        expect(
          operation.nodeType,
          isNot(PipelineNodeTypes.output),
          reason: kind,
        );
      }
      expect(catalogKinds, containsAll(registeredKinds));
      expect(
        catalogKinds.difference(registeredKinds.toSet()),
        isEmpty,
        reason: 'в каталоге есть jobKind без зарегистрированного обработчика',
      );
    });

    test('PDF: merge/split/decrypt/watermark/нумерация/штамп/форма', () {
      final merge = PipelineCatalog.operationById('pdf.merge')!;
      expect(merge.jobKind, 'pdf.merge');
      expect(merge.multiOutput, isFalse);
      expect(merge.paramByKey('sources')!.required, isFalse);
      expect(
        merge.validator!(const <String, Object?>{}),
        isNull,
        reason: 'без sources используются входящие файлы узла',
      );
      expect(
        merge.validator!(const <String, Object?>{'sources': 'a.pdf'}),
        isNotNull,
      );
      expect(
        merge.validator!(const <String, Object?>{'sources': 'a.pdf\nb.pdf'}),
        isNull,
      );

      final metadata = PipelineCatalog.operationById('pdf.metadata')!;
      expect(metadata.allowNoOutputs, isTrue);
      expect(
        PipelineCatalog.operationById('convert.file')!.allowNoOutputs,
        isFalse,
      );
      final compress = PipelineCatalog.operationById('pdf.compress')!;
      expect(
        compress.paramByKey('preset')!.options.map((option) => option.value),
        containsAll(<String>['screen', 'office', 'ebook', 'print', 'prepress']),
      );

      final split = PipelineCatalog.operationById('pdf.split')!;
      expect(split.jobKind, 'pdf.split');
      expect(split.multiOutput, isTrue);
      expect(
        split.params.map((param) => param.key).toSet(),
        containsAll(<String>['mode', 'ranges', 'step', 'maxBytes', 'password']),
      );
      expect(split.paramByKey('password')!.secret, isTrue);
      expect(split.validator!(const <String, Object?>{}), isNotNull);
      expect(
        split.validator!(const <String, Object?>{'mode': 'ranges'}),
        isNotNull,
      );
      expect(
        split.validator!(const <String, Object?>{
          'mode': 'ranges',
          'ranges': '1-3,5',
        }),
        isNull,
      );
      expect(
        split.validator!(const <String, Object?>{'mode': 'steps'}),
        isNotNull,
      );
      expect(
        split.validator!(const <String, Object?>{'mode': 'steps', 'step': 2}),
        isNull,
      );
      expect(
        split.validator!(const <String, Object?>{
          'mode': 'maxsize',
          'maxBytes': 500,
        }),
        isNotNull,
      );
      expect(
        split.validator!(const <String, Object?>{
          'mode': 'maxsize',
          'maxBytes': 100000,
        }),
        isNull,
      );
      expect(
        split.validator!(const <String, Object?>{'mode': 'bookmarks'}),
        isNull,
      );
      expect(
        split.validator!(const <String, Object?>{'mode': 'blank'}),
        isNull,
      );

      final decrypt = PipelineCatalog.operationById('pdf.decrypt')!;
      expect(decrypt.jobKind, 'pdf.decrypt');
      expect(decrypt.paramByKey('password')!.secret, isTrue);
      expect(decrypt.paramByKey('password')!.required, isTrue);

      final watermark = PipelineCatalog.operationById('pdf.watermark')!;
      expect(
        watermark.params.map((param) => param.key).toSet(),
        containsAll(<String>[
          'text',
          'opacity',
          'fontSize',
          'angle',
          'tile',
          'colorArgb',
          'password',
        ]),
      );
      expect(watermark.paramByKey('opacity')!.defaultValue, 0.18);
      expect(watermark.paramByKey('fontSize')!.defaultValue, 42);
      expect(
        watermark.validator!(const <String, Object?>{'opacity': 0}),
        isNotNull,
      );
      expect(
        watermark.validator!(const <String, Object?>{'fontSize': 500}),
        isNotNull,
      );
      expect(
        watermark.validator!(const <String, Object?>{'opacity': 0.3}),
        isNull,
      );

      final pageNumbers = PipelineCatalog.operationById('pdf.pageNumbers')!;
      expect(
        pageNumbers.params.map((param) => param.key).toSet(),
        containsAll(<String>[
          'template',
          'startNumber',
          'align',
          'fontSize',
          'margin',
          'colorArgb',
          'password',
        ]),
      );
      expect(pageNumbers.paramByKey('align')!.defaultValue, 'center');

      final bates = PipelineCatalog.operationById('pdf.bates')!;
      expect(
        bates.params.map((param) => param.key).toSet(),
        containsAll(<String>[
          'prefix',
          'suffix',
          'startNumber',
          'digits',
          'align',
          'fontSize',
          'margin',
          'colorArgb',
          'password',
        ]),
      );
      expect(bates.paramByKey('align')!.defaultValue, 'right');
      expect(bates.paramByKey('digits')!.defaultValue, 6);

      final stamp = PipelineCatalog.operationById('pdf.signatureStamp')!;
      expect(
        stamp.params.map((param) => param.key).toSet(),
        containsAll(<String>[
          'imagePath',
          'lines',
          'title',
          'x',
          'y',
          'width',
          'height',
          'page',
          'password',
        ]),
      );
      expect(stamp.validator!(const <String, Object?>{}), isNotNull);
      expect(
        stamp.validator!(const <String, Object?>{'lines': 'Владелец: Иван'}),
        isNull,
      );
      expect(
        stamp.validator!(const <String, Object?>{'imagePath': '/tmp/s.png'}),
        isNull,
      );

      final fillForm = PipelineCatalog.operationById('pdf.fillForm')!;
      expect(fillForm.paramByKey('flatten')!.defaultValue, isTrue);
      expect(fillForm.validator!(const <String, Object?>{}), isNotNull);
      expect(
        fillForm.validator!(const <String, Object?>{'cardId': 'card-1'}),
        isNull,
      );
      expect(
        fillForm.validator!(const <String, Object?>{
          'values': '{"ФИО": "Иван"}',
        }),
        isNull,
      );
      expect(
        fillForm.validator!(const <String, Object?>{'values': 'not-json'}),
        isNotNull,
      );
      expect(
        fillForm.validator!(const <String, Object?>{'values': '[]'}),
        isNotNull,
      );
    });

    test('PDF: сравнение, печать, QR, извлечение, PDF/A, план, ремонт', () {
      final diff = PipelineCatalog.operationById('pdf.diff')!;
      expect(diff.multiOutput, isTrue);
      expect(diff.paramByKey('passwordA')!.secret, isTrue);
      expect(diff.paramByKey('passwordB')!.secret, isTrue);
      expect(diff.paramByKey('sources')!.required, isFalse);
      expect(diff.validator!(const <String, Object?>{}), isNull);
      expect(
        diff.validator!(const <String, Object?>{'sources': 'a.pdf'}),
        isNotNull,
      );
      expect(
        diff.validator!(const <String, Object?>{'sources': 'a.pdf\nb.pdf'}),
        isNull,
      );

      final print = PipelineCatalog.operationById('pdf.print')!;
      expect(
        print.params.map((param) => param.key).toSet(),
        containsAll(<String>[
          'layout',
          'dpi',
          'perSheet',
          'landscape',
          'password',
        ]),
      );
      expect(print.paramByKey('layout')!.defaultValue, 'nUp');
      expect(
        print.validator!(const <String, Object?>{
          'layout': 'nUp',
          'perSheet': 3,
        }),
        isNotNull,
      );
      expect(
        print.validator!(const <String, Object?>{
          'layout': 'nUp',
          'perSheet': 9,
        }),
        isNull,
      );
      expect(
        print.validator!(const <String, Object?>{'layout': 'booklet'}),
        isNull,
      );

      final qrSplit = PipelineCatalog.operationById('pdf.qrSplit')!;
      expect(qrSplit.multiOutput, isTrue);
      expect(qrSplit.paramByKey('dpi')!.defaultValue, 120);
      expect(qrSplit.paramByKey('password')!.secret, isTrue);

      final qrSheets = PipelineCatalog.operationById('pdf.qrSheets')!;
      expect(qrSheets.paramByKey('payloads')!.required, isTrue);
      expect(qrSheets.paramByKey('title')!.defaultValue, 'QR-разделитель');

      final extract = PipelineCatalog.operationById('pdf.extract')!;
      expect(extract.multiOutput, isTrue);
      expect(
        extract.params.map((param) => param.key).toSet(),
        containsAll(<String>['parts', 'password']),
      );
      expect(
        extract.validator!(const <String, Object?>{'parts': 'text,images'}),
        isNull,
      );
      expect(
        extract.validator!(const <String, Object?>{'parts': 'text,bad'}),
        isNotNull,
      );
      expect(extract.validator!(const <String, Object?>{}), isNull);

      final validatePdfA = PipelineCatalog.operationById('pdf.validatePdfA')!;
      expect(validatePdfA.paramByKey('password')!.secret, isTrue);

      final pagePlan = PipelineCatalog.operationById('pdf.pagePlan')!;
      expect(
        pagePlan.params.map((param) => param.key).toSet(),
        containsAll(<String>['plan', 'password']),
      );
      expect(
        pagePlan.validator!(const <String, Object?>{'plan': 'not-json'}),
        isNotNull,
      );
      expect(
        pagePlan.validator!(const <String, Object?>{'plan': '[]'}),
        isNotNull,
      );
      expect(
        pagePlan.validator!(const <String, Object?>{
          'plan': '[{"source_page": 0}]',
        }),
        isNull,
      );

      final repair = PipelineCatalog.operationById('pdf.repair')!;
      expect(repair.jobKind, 'pdf.repair');
      expect(repair.params, isEmpty);
    });

    test('изображения: crop/rotate/identify/deskew/binarize/EXIF/stitch/contactSheet', () {
      final crop = PipelineCatalog.operationById('image.crop')!;
      expect(crop.paramByKey('width')!.required, isTrue);
      expect(crop.paramByKey('height')!.required, isTrue);
      expect(crop.paramByKey('x')!.defaultValue, 0);
      expect(crop.paramByKey('y')!.defaultValue, 0);

      final rotate = PipelineCatalog.operationById('image.rotate')!;
      expect(rotate.paramByKey('degrees')!.required, isTrue);
      expect(rotate.paramByKey('degrees')!.kind, PipelineParamKind.integer);
      expect(PipelineCatalog.operationById('image.identify'), isNotNull);
      expect(
        PipelineCatalog.operationById('image.deskew')!
            .paramByKey('threshold')!
            .defaultValue,
        40,
      );
      expect(PipelineCatalog.operationById('image.binarize'), isNotNull);

      final metadata = PipelineCatalog.operationById('image.updateMetadata')!;
      expect(
        metadata.params.map((param) => param.key).toSet(),
        containsAll(<String>[
          'description',
          'artist',
          'copyright',
          'software',
          'dateTime',
          'latitude',
          'longitude',
          'removeGps',
        ]),
      );
      expect(metadata.validator!(const <String, Object?>{}), isNotNull);
      expect(
        metadata.validator!(const <String, Object?>{
          'description': 'Скан договора',
        }),
        isNull,
      );
      expect(
        metadata.validator!(const <String, Object?>{'latitude': 55.7}),
        isNotNull,
      );
      expect(
        metadata.validator!(const <String, Object?>{
          'latitude': 55.7,
          'longitude': 37.6,
        }),
        isNull,
      );
      expect(
        metadata.validator!(const <String, Object?>{'removeGps': true}),
        isNull,
      );

      final stitch = PipelineCatalog.operationById('image.stitch')!;
      expect(stitch.passInputsList, isTrue);
      expect(
        stitch.params.map((param) => param.key).toSet(),
        containsAll(<String>['inputs', 'horizontal']),
      );
      expect(stitch.paramByKey('horizontal')!.defaultValue, isFalse);
      expect(stitch.validator!(const <String, Object?>{}), isNull);
      expect(
        stitch.validator!(const <String, Object?>{'inputs': 'a.png'}),
        isNotNull,
      );
      expect(
        stitch.validator!(const <String, Object?>{'inputs': 'a.png\nb.png'}),
        isNull,
      );

      final sheet = PipelineCatalog.operationById('image.contactSheet')!;
      expect(sheet.passInputsList, isTrue);
      expect(
        sheet.params.map((param) => param.key).toSet(),
        containsAll(<String>['inputs', 'columns', 'tileSize']),
      );
      expect(sheet.paramByKey('columns')!.defaultValue, 4);
      expect(sheet.paramByKey('tileSize')!.defaultValue, 240);
      expect(sheet.validator!(const <String, Object?>{}), isNull);
      expect(
        sheet.validator!(const <String, Object?>{
          'inputs': <String>['a.png'],
        }),
        isNotNull,
      );
      expect(
        sheet.validator!(const <String, Object?>{
          'inputs': <String>['a.png', 'b.png'],
        }),
        isNull,
      );
    });

    test('медиа, таблицы, речь и batchPerInput архива', () {
      final trim = PipelineCatalog.operationById('media.trim')!;
      expect(
        trim.params.map((param) => param.key).toSet(),
        containsAll(<String>[
          'startSeconds',
          'endSeconds',
          'durationSeconds',
          'streamCopy',
        ]),
      );
      expect(trim.paramByKey('startSeconds')!.required, isTrue);
      expect(trim.paramByKey('streamCopy')!.defaultValue, isTrue);
      expect(
        trim.paramByKey('durationSeconds')!.description,
        contains('Длительность фрагмента'),
      );
      expect(
        trim.paramByKey('durationSeconds')!.label,
        contains('Длительность фрагмента'),
      );
      expect(
        trim.validator!(const <String, Object?>{
          'startSeconds': 5,
          'endSeconds': 5,
        }),
        isNotNull,
      );
      expect(
        trim.validator!(const <String, Object?>{
          'startSeconds': 5,
          'endSeconds': 10,
        }),
        isNull,
      );
      expect(
        trim.validator!(const <String, Object?>{
          'startSeconds': 10,
          'durationSeconds': 5,
        }),
        isNull,
      );
      expect(
        trim.validator!(const <String, Object?>{
          'startSeconds': 10,
          'durationSeconds': 0,
        }),
        isNotNull,
      );

      final frames = PipelineCatalog.operationById('media.frames')!;
      expect(frames.multiOutput, isTrue);
      expect(
        frames.params.map((param) => param.key).toSet(),
        containsAll(<String>[
          'count',
          'format',
          'width',
          'startSeconds',
          'endSeconds',
        ]),
      );
      expect(frames.paramByKey('count')!.defaultValue, 4);
      expect(frames.paramByKey('format')!.defaultValue, 'jpg');
      expect(
        frames.validator!(const <String, Object?>{
          'startSeconds': 10,
          'endSeconds': 5,
        }),
        isNotNull,
      );
      expect(
        frames.validator!(const <String, Object?>{
          'startSeconds': 1,
          'endSeconds': 5,
        }),
        isNull,
      );

      final cover = PipelineCatalog.operationById('media.cover')!;
      expect(cover.paramByKey('format')!.defaultValue, 'jpg');

      final diff = PipelineCatalog.operationById('spreadsheet.diff')!;
      expect(diff.multiOutput, isTrue);
      expect(diff.paramByKey('left')!.required, isFalse);
      expect(diff.paramByKey('right')!.required, isFalse);
      expect(diff.validator!(const <String, Object?>{}), isNull);
      expect(
        diff.validator!(const <String, Object?>{
          'left': 'a.xlsx',
          'right': 'b.xlsx',
        }),
        isNull,
      );
      expect(
        diff.validator!(const <String, Object?>{
          'left': 'a.xlsx',
          'right': 'a.xlsx',
        }),
        isNotNull,
      );

      final merge = PipelineCatalog.operationById('spreadsheet.merge')!;
      expect(merge.passInputsList, isTrue);
      expect(
        merge.params.map((param) => param.key).toSet(),
        containsAll(<String>['inputs', 'base', 'strategy']),
      );
      expect(merge.paramByKey('strategy')!.defaultValue, 'appendRows');
      expect(merge.validator!(const <String, Object?>{}), isNull);
      expect(
        merge.validator!(const <String, Object?>{'inputs': 'a.xlsx'}),
        isNotNull,
      );
      expect(
        merge.validator!(const <String, Object?>{'inputs': 'a.xlsx\nb.xlsx'}),
        isNull,
      );
      expect(
        merge.validator!(const <String, Object?>{
          'inputs': <String>['a.xlsx', 'b.xlsx'],
        }),
        isNull,
      );

      final mailMerge = PipelineCatalog.operationById('spreadsheet.mailMerge')!;
      expect(mailMerge.multiOutput, isTrue);
      expect(
        mailMerge.params.map((param) => param.key).toSet(),
        containsAll(<String>[
          'template',
          'data',
          'fileNameTemplate',
          'sheetName',
        ]),
      );

      final speech = PipelineCatalog.operationById('speech.transcribe')!;
      expect(
        speech.params.map((param) => param.key).toSet(),
        containsAll(<String>['md', 'modelPath']),
      );

      final archive = PipelineCatalog.operationById('archive.create')!;
      final batch = archive.paramByKey('batchPerInput')!;
      expect(batch.kind, PipelineParamKind.boolean);
      expect(batch.defaultValue, isFalse);
      expect(batch.label.trim(), isNotEmpty);
    });
  });

  group('PipelineTemplates', () {
    test('шаблоны валидны, согласованы с каталогом и сериализуются в JSON', () {
      expect(PipelineTemplates.all.length, greaterThanOrEqualTo(30));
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
