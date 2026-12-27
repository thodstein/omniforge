import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/pipeline/pipeline_catalog.dart';

void main() {
  group('PipelineCatalog: секретные параметры', () {
    test('пароли операций помечены secret: true', () {
      for (final operationId in <String>[
        'pdf.encrypt',
        'pdf.compress',
        'pdf.toPdfA',
        'pdf.redact',
        'pdf.sanitizeMetadata',
        'pdf.linearize',
        'ocr.recognize',
        'ocr.searchablePdf',
        'ocr.tables',
        'ocr.requisites',
        'archive.create',
        'archive.extract',
      ]) {
        final operation = PipelineCatalog.operationById(operationId);
        expect(operation, isNotNull, reason: operationId);
        final passwordParams = operation!.params
            .where(
              (spec) =>
                  spec.key == 'password' ||
                  spec.key == 'userPassword' ||
                  spec.key == 'ownerPassword',
            )
            .toList(growable: false);
        expect(passwordParams, isNotEmpty, reason: operationId);
        for (final spec in passwordParams) {
          expect(spec.secret, isTrue, reason: '$operationId.${spec.key}');
        }
      }
      final encrypt = PipelineCatalog.operationById('pdf.encrypt')!;
      final printSpec = encrypt.paramByKey('print')!;
      expect(printSpec.secret, isFalse);
      final fileIn = PipelineCatalog.operationById('input.files')!;
      for (final spec in fileIn.params) {
        expect(spec.secret, isFalse);
      }
    });

    test(
      'redactSecretParamsInGraph заменяет только секреты и не мутирует вход',
      () {
        final graph = <String, Object?>{
          'nodes': <Object?>[
            <String, Object?>{
              'id': 'enc',
              'type': 'transform',
              'operation': 'pdf.encrypt',
              'params': <String, Object?>{
                'userPassword': 'u-secret',
                'ownerPassword': 'o-secret',
                'print': true,
              },
            },
            <String, Object?>{
              'id': 'ocr',
              'type': 'intelligent',
              'operation': 'ocr.recognize',
              'params': <String, Object?>{
                'password': 'pdf-secret',
                'language': 'mixed',
              },
            },
          ],
          'edges': <Object?>[],
        };
        final redacted = PipelineCatalog.redactSecretParamsInGraph(graph);
        final nodes = redacted['nodes']! as List<Object?>;
        final encParams = (nodes[0]! as Map)['params'] as Map;
        expect(encParams['userPassword'], '');
        expect(encParams['ownerPassword'], '');
        expect(encParams['print'], true);
        final ocrParams = (nodes[1]! as Map)['params'] as Map;
        expect(ocrParams['password'], '');
        expect(ocrParams['language'], 'mixed');

        // Исходный граф не изменён.
        final originalParams =
            ((graph['nodes']! as List<Object?>)[0]! as Map)['params'] as Map;
        expect(originalParams['userPassword'], 'u-secret');
      },
    );

    test('redactSecretParamsInGraphJson сохраняет строку без секретов', () {
      const plain =
          '{"nodes":[{"id":"in","type":"input","operation":"input.files","params":{"extensions":"pdf"}}],"edges":[]}';
      expect(PipelineCatalog.redactSecretParamsInGraphJson(plain), plain);
      expect(redactSecretParamsInGraphJson(plain), plain);

      const withSecret =
          '{"nodes":[{"id":"enc","type":"transform","operation":"pdf.encrypt","params":{"userPassword":"s3cr3t","print":false}}],"edges":[]}';
      final safeJson = PipelineCatalog.redactSecretParamsInGraphJson(
        withSecret,
      );
      expect(safeJson, isNot(contains('s3cr3t')));
      final decoded = jsonDecode(safeJson) as Map<String, Object?>;
      final params =
          ((decoded['nodes']! as List<Object?>).single! as Map)['params']
              as Map;
      expect(params['userPassword'], '');
      expect(params['print'], false);
    });

    test('невалидный JSON и резервные ключи паролей', () {
      expect(PipelineCatalog.redactSecretParamsInGraphJson('{oops'), '{oops');
      expect(PipelineCatalog.redactSecretParamsInGraphJson('[]'), '[]');

      final graph = <String, Object?>{
        'nodes': <Object?>[
          <String, Object?>{
            'id': 'unknown',
            'type': 'transform',
            'operation': 'future.op',
            'params': <String, Object?>{'password': 'secret', 'x': 1},
          },
        ],
      };
      final redacted = redactSecretParamsInGraph(graph);
      final params =
          ((redacted['nodes']! as List<Object?>).single! as Map)['params']
              as Map;
      expect(params['password'], '');
      expect(params['x'], 1);
    });
  });
}
