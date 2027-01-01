import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/pipeline/pipeline_validator.dart';
import 'package:omniforge/engines/task_pipeline.dart';

PipelineNode _node(
  String id,
  String type,
  String operation, [
  Map<String, Object?> params = const <String, Object?>{},
]) {
  return PipelineNode(id: id, type: type, operation: operation, params: params);
}

PipelineGraph _linearGraph({
  Map<String, Object?> transformParams = const <String, Object?>{},
}) {
  return PipelineGraph(
    nodes: <PipelineNode>[
      _node('in', 'input', 'input.files'),
      _node('t', 'transform', 'text.encoding', <String, Object?>{
        'targetEncoding': 'utf-8',
        ...transformParams,
      }),
      _node('out', 'output', 'output.save'),
    ],
    edges: const <PipelineEdge>[
      PipelineEdge(from: 'in', to: 't'),
      PipelineEdge(from: 't', to: 'out'),
    ],
  );
}

void main() {
  group('PipelineValidator', () {
    test('валидный линейный граф не имеет ошибок', () {
      expect(PipelineValidator.validate(_linearGraph()), isEmpty);
    });

    test('пустой граф и отсутствие входа/выхода', () {
      expect(
        PipelineValidator.validate(const PipelineGraph(nodes: [])),
        contains('Граф пайплайна не содержит узлов.'),
      );
      final noInput = PipelineGraph(
        nodes: <PipelineNode>[_node('t', 'transform', 'text.encoding')],
        edges: const <PipelineEdge>[],
      );
      final errors = PipelineValidator.validate(noInput);
      expect(errors.any((e) => e.contains('нет входного узла')), isTrue);
      expect(errors.any((e) => e.contains('нет выходного узла')), isTrue);
    });

    test('пустые и повторяющиеся идентификаторы', () {
      final graph = PipelineGraph(
        nodes: <PipelineNode>[
          _node('', 'input', 'input.files'),
          _node('out', 'output', 'output.save'),
          _node('out', 'output', 'output.save'),
        ],
      );
      final errors = PipelineValidator.validate(graph);
      expect(errors.any((e) => e.contains('пустым идентификатором')), isTrue);
      expect(errors.any((e) => e.contains('повторяется')), isTrue);
    });

    test('рёбра на несуществующие узлы, циклы, самоссылка', () {
      final graph = PipelineGraph(
        nodes: <PipelineNode>[
          _node('in', 'input', 'input.files'),
          _node('a', 'transform', 'image.stripMetadata'),
          _node('b', 'transform', 'image.stripMetadata'),
          _node('out', 'output', 'output.save'),
        ],
        edges: const <PipelineEdge>[
          PipelineEdge(from: 'in', to: 'a'),
          PipelineEdge(from: 'a', to: 'b'),
          PipelineEdge(from: 'b', to: 'a'),
          PipelineEdge(from: 'b', to: 'out'),
          PipelineEdge(from: 'ghost', to: 'out'),
          PipelineEdge(from: 'out', to: 'missing'),
          PipelineEdge(from: 'b', to: 'b'),
        ],
      );
      final errors = PipelineValidator.validate(graph);
      expect(
        errors.any((e) => e.contains('несуществующий узел «ghost»')),
        isTrue,
      );
      expect(
        errors.any((e) => e.contains('несуществующий узел «missing»')),
        isTrue,
      );
      expect(errors.any((e) => e.contains('цикл')), isTrue);
      expect(errors.any((e) => e.contains('сам с собой')), isTrue);
    });

    test('вход не имеет входящих, выход — исходящих рёбер', () {
      final graph = PipelineGraph(
        nodes: <PipelineNode>[
          _node('in', 'input', 'input.files'),
          _node('out', 'output', 'output.save'),
          _node('out2', 'output', 'output.save'),
        ],
        edges: const <PipelineEdge>[
          PipelineEdge(from: 'out', to: 'in'),
          PipelineEdge(from: 'in', to: 'out'),
          PipelineEdge(from: 'out', to: 'out2'),
        ],
      );
      final errors = PipelineValidator.validate(graph);
      expect(errors.any((e) => e.contains('входного узла «in»')), isTrue);
      expect(errors.any((e) => e.contains('выходного узла «out»')), isTrue);
    });

    test('неизвестный тип узла, неизвестная операция, несовпадение типа', () {
      final graph = PipelineGraph(
        nodes: <PipelineNode>[
          _node('in', 'input', 'input.files'),
          _node('x', 'weird', 'text.encoding'),
          _node('t', 'transform', 'ocr.recognize'),
          _node('u', 'transform', 'no.such.op'),
          _node('out', 'output', 'output.save'),
        ],
        edges: const <PipelineEdge>[],
      );
      final errors = PipelineValidator.validate(graph);
      expect(errors.any((e) => e.contains('неизвестный тип «weird»')), isTrue);
      expect(
        errors.any((e) => e.contains('операция «ocr.recognize» предназначена')),
        isTrue,
      );
      expect(
        errors.any((e) => e.contains('операция «no.such.op» не найдена')),
        isTrue,
      );
    });

    test('обязательные параметры и типы значений', () {
      final missing = PipelineGraph(
        nodes: <PipelineNode>[
          _node('in', 'input', 'input.files'),
          _node('t', 'transform', 'text.encoding'),
          _node('out', 'output', 'output.save'),
        ],
        edges: const <PipelineEdge>[
          PipelineEdge(from: 'in', to: 't'),
          PipelineEdge(from: 't', to: 'out'),
        ],
      );
      final missingErrors = PipelineValidator.validate(missing);
      expect(
        missingErrors.any(
          (e) =>
              e.contains('не задан обязательный параметр «Целевая кодировка»'),
        ),
        isTrue,
      );

      final wrongTypes = PipelineGraph(
        nodes: <PipelineNode>[
          _node('in', 'input', 'input.files'),
          _node('size', 'transform', 'image.toSize', <String, Object?>{
            'maxBytes': 'abc',
          }),
          _node('resize', 'transform', 'image.resize', <String, Object?>{
            'width': 100,
            'mode': 'stretch',
          }),
          _node('pdf', 'transform', 'pdf.compress', <String, Object?>{
            'preset': 'ultra',
            'dpi': 10,
            'linearize': 'maybe',
          }),
          _node('out', 'output', 'output.save'),
        ],
        edges: const <PipelineEdge>[],
      );
      final typeErrors = PipelineValidator.validate(wrongTypes);
      expect(
        typeErrors.any((e) => e.contains('ожидается целое число')),
        isTrue,
      );
      expect(
        typeErrors.any((e) => e.contains('недопустимое значение «stretch»')),
        isTrue,
      );
      expect(
        typeErrors.any((e) => e.contains('недопустимое значение «ultra»')),
        isTrue,
      );
      expect(typeErrors.any((e) => e.contains('меньше минимума')), isTrue);
      expect(
        typeErrors.any((e) => e.contains('ожидается логическое значение')),
        isTrue,
      );

      final okRange = _linearGraph(
        transformParams: <String, Object?>{'targetEncoding': 'UTF-8'},
      );
      expect(PipelineValidator.validate(okRange), isEmpty);
    });

    test('кастомные проверки параметров операций', () {
      PipelineGraph single(PipelineNode node) => PipelineGraph(
        nodes: <PipelineNode>[
          _node('in', 'input', 'input.files'),
          node,
          _node('out', 'output', 'output.save'),
        ],
        edges: <PipelineEdge>[
          const PipelineEdge(from: 'in', to: 'node'),
          const PipelineEdge(from: 'node', to: 'out'),
        ],
      );

      final fileSizeNone = PipelineValidator.validate(
        single(
          _node('node', 'condition', 'condition.fileSize', <String, Object?>{
            'operator': 'gt',
          }),
        ),
      );
      expect(
        fileSizeNone.any((e) => e.contains('Укажите порог размера')),
        isTrue,
      );
      final fileSizeBoth = PipelineValidator.validate(
        single(
          _node('node', 'condition', 'condition.fileSize', <String, Object?>{
            'bytes': 10,
            'megabytes': 1,
          }),
        ),
      );
      expect(
        fileSizeBoth.any((e) => e.contains('Укажите что-то одно')),
        isTrue,
      );
      final badRegex = PipelineValidator.validate(
        single(
          _node('node', 'condition', 'condition.nameMatches', <String, Object?>{
            'pattern': '[unclosed',
          }),
        ),
      );
      expect(
        badRegex.any((e) => e.contains('Некорректное регулярное выражение')),
        isTrue,
      );
      final resizeBoth = PipelineValidator.validate(
        single(
          _node('node', 'transform', 'image.resize', <String, Object?>{
            'percent': 50,
            'width': 100,
          }),
        ),
      );
      expect(resizeBoth.any((e) => e.contains('Нельзя одновременно')), isTrue);
      final resizeFill = PipelineValidator.validate(
        single(
          _node('node', 'transform', 'image.resize', <String, Object?>{
            'width': 100,
            'mode': 'fill',
          }),
        ),
      );
      expect(resizeFill.any((e) => e.contains('и width, и height')), isTrue);
      final preprocessNone = PipelineValidator.validate(
        single(
          _node('node', 'transform', 'image.preprocess', <String, Object?>{
            'deskew': false,
            'binarize': false,
          }),
        ),
      );
      expect(
        preprocessNone.any((e) => e.contains('deskew или binarize')),
        isTrue,
      );
      final redact = PipelineValidator.validate(
        single(
          _node('node', 'transform', 'pdf.redact', <String, Object?>{
            'autoPii': false,
          }),
        ),
      );
      expect(redact.any((e) => e.contains('autoPii')), isTrue);
      final encrypt = PipelineValidator.validate(
        single(_node('node', 'transform', 'pdf.encrypt')),
      );
      expect(
        encrypt.any((e) => e.contains('userPassword или ownerPassword')),
        isTrue,
      );
      expect(
        PipelineValidator.validate(
          single(_node('node', 'transform', 'pdf.redact')),
        ),
        isEmpty,
        reason: 'autoPii по умолчанию true',
      );
      final badSubdir = PipelineValidator.validate(
        single(
          _node('node', 'output', 'output.save', <String, Object?>{
            'subdir': '../escape',
          }),
        ),
      );
      expect(badSubdir.any((e) => e.contains('«..»')), isTrue);
      final badManifestSubdir = PipelineValidator.validate(
        single(
          _node('node', 'output', 'output.manifest', <String, Object?>{
            'subdir': r'C:\temp',
          }),
        ),
      );
      expect(badManifestSubdir.any((e) => e.contains('абсолютным')), isTrue);
    });

    test('минимумы входов stitch/contactSheet/merge и входящие файлы для pdf/spreadsheet', () {
      PipelineGraph single(PipelineNode node) => PipelineGraph(
        nodes: <PipelineNode>[
          _node('in', 'input', 'input.files'),
          node,
          _node('out', 'output', 'output.save'),
        ],
        edges: <PipelineEdge>[
          const PipelineEdge(from: 'in', to: 'node'),
          const PipelineEdge(from: 'node', to: 'out'),
        ],
      );

      for (final op in const <String>[
        'image.stitch',
        'image.contactSheet',
        'spreadsheet.merge',
      ]) {
        final one = PipelineValidator.validate(
          single(
            _node('node', 'transform', op, <String, Object?>{
              'inputs': 'a.bin',
            }),
          ),
        );
        expect(
          one.any((error) => error.contains('не менее двух')),
          isTrue,
          reason: op,
        );
        expect(
          PipelineValidator.validate(
            single(
              _node('node', 'transform', op, <String, Object?>{
                'inputs': 'a.bin\nb.bin',
              }),
            ),
          ),
          isEmpty,
          reason: op,
        );
        expect(
          PipelineValidator.validate(single(_node('node', 'transform', op))),
          isEmpty,
          reason: '$op без inputs берёт входящие файлы',
        );
      }

      expect(
        PipelineValidator.validate(
          single(_node('node', 'transform', 'pdf.merge')),
        ),
        isEmpty,
      );
      expect(
        PipelineValidator.validate(
          single(
            _node('node', 'transform', 'pdf.merge', <String, Object?>{
              'sources': 'a.pdf',
            }),
          ),
        ),
        isNotEmpty,
      );
      expect(
        PipelineValidator.validate(
          single(
            _node('node', 'transform', 'pdf.merge', <String, Object?>{
              'sources': 'a.pdf\nb.pdf',
            }),
          ),
        ),
        isEmpty,
      );
      expect(
        PipelineValidator.validate(
          single(_node('node', 'transform', 'pdf.diff')),
        ),
        isEmpty,
      );
      expect(
        PipelineValidator.validate(
          single(
            _node('node', 'transform', 'pdf.diff', <String, Object?>{
              'sources': 'a.pdf',
            }),
          ),
        ),
        isNotEmpty,
      );
      expect(
        PipelineValidator.validate(
          single(
            _node('node', 'transform', 'pdf.diff', <String, Object?>{
              'sources': 'a.pdf\nb.pdf',
            }),
          ),
        ),
        isEmpty,
      );
      expect(
        PipelineValidator.validate(
          single(_node('node', 'transform', 'spreadsheet.diff')),
        ),
        isEmpty,
      );
      expect(
        PipelineValidator.validate(
          single(
            _node('node', 'transform', 'spreadsheet.diff', <String, Object?>{
              'left': 'a.xlsx',
              'right': 'b.xlsx',
            }),
          ),
        ),
        isEmpty,
      );
      expect(
        PipelineValidator.validate(
          single(
            _node('node', 'transform', 'spreadsheet.diff', <String, Object?>{
              'left': 'a.xlsx',
              'right': 'a.xlsx',
            }),
          ),
        ),
        isNotEmpty,
      );
    });

    test('метки ветвления condition: true/false допустимы, иные — ошибка', () {
      PipelineGraph branchGraph(List<PipelineEdge> branchEdges) =>
          PipelineGraph(
            nodes: <PipelineNode>[
              _node('in', 'input', 'input.files'),
              _node(
                'cond',
                'condition',
                'condition.extensionIn',
                <String, Object?>{'extensions': 'pdf'},
              ),
              _node('a', 'transform', 'image.stripMetadata'),
              _node('b', 'transform', 'image.stripMetadata'),
              _node('out', 'output', 'output.save'),
            ],
            edges: <PipelineEdge>[
              const PipelineEdge(from: 'in', to: 'cond'),
              ...branchEdges,
              const PipelineEdge(from: 'a', to: 'out'),
              const PipelineEdge(from: 'b', to: 'out'),
            ],
          );

      expect(
        PipelineValidator.validate(
          branchGraph(const <PipelineEdge>[
            PipelineEdge(from: 'cond', to: 'a', condition: 'true'),
            PipelineEdge(from: 'cond', to: 'b', condition: 'false'),
          ]),
        ),
        isEmpty,
      );
      // Отсутствие метки (линейное ребро) допустимо.
      expect(
        PipelineValidator.validate(
          branchGraph(const <PipelineEdge>[
            PipelineEdge(from: 'cond', to: 'a'),
          ]),
        ),
        isEmpty,
      );
      final badLabel = PipelineValidator.validate(
        branchGraph(const <PipelineEdge>[
          PipelineEdge(from: 'cond', to: 'a', condition: 'yes'),
        ]),
      );
      expect(
        badLabel.any((e) => e.contains('недопустимая метка ветвления «yes»')),
        isTrue,
      );
      final duplicate = PipelineValidator.validate(
        branchGraph(const <PipelineEdge>[
          PipelineEdge(from: 'cond', to: 'a', condition: 'true'),
          PipelineEdge(from: 'cond', to: 'b', condition: 'TRUE'),
        ]),
      );
      expect(
        duplicate.any((e) => e.contains('несколько рёбер с меткой «true»')),
        isTrue,
      );
      final labelOnPlainNode = PipelineGraph(
        nodes: <PipelineNode>[
          _node('in', 'input', 'input.files'),
          _node('t', 'transform', 'image.stripMetadata'),
          _node('out', 'output', 'output.save'),
        ],
        edges: const <PipelineEdge>[
          PipelineEdge(from: 'in', to: 't', condition: 'true'),
          PipelineEdge(from: 't', to: 'out'),
        ],
      );
      expect(
        PipelineValidator.validate(labelOnPlainNode)
            .any((e) => e.contains('только у условного узла')),
        isTrue,
      );
    });

    test('базовый PipelineGraph.validate остаётся обратно совместимым', () {
      expect(const PipelineGraph(nodes: []).validate(), isNotEmpty);
      expect(_linearGraph().validate(), isEmpty);
    });
  });
}
