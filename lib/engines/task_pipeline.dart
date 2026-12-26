import 'dart:convert';

import '../core/process/cancellation.dart';

/// Граф пайплайна: узлы (вход, трансформация, условие, выход) и рёбра.
class PipelineGraph {
  const PipelineGraph({
    required this.nodes,
    this.edges = const <PipelineEdge>[],
  });

  final List<PipelineNode> nodes;
  final List<PipelineEdge> edges;

  factory PipelineGraph.fromJson(Map<String, Object?> json) {
    final rawNodes = json['nodes'];
    final rawEdges = json['edges'];
    return PipelineGraph(
      nodes: rawNodes is List
          ? rawNodes
                .whereType<Map<Object?, Object?>>()
                .map(
                  (item) => PipelineNode.fromJson(
                    item.map((k, v) => MapEntry(k.toString(), v)),
                  ),
                )
                .toList(growable: false)
          : const <PipelineNode>[],
      edges: rawEdges is List
          ? rawEdges
                .whereType<Map<Object?, Object?>>()
                .map(
                  (item) => PipelineEdge.fromJson(
                    item.map((k, v) => MapEntry(k.toString(), v)),
                  ),
                )
                .toList(growable: false)
          : const <PipelineEdge>[],
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'nodes': nodes.map((n) => n.toJson()).toList(growable: false),
    'edges': edges.map((e) => e.toJson()).toList(growable: false),
  };

  String encode() => jsonEncode(toJson());

  static PipelineGraph decode(String source) {
    final decoded = jsonDecode(source);
    if (decoded is! Map<Object?, Object?>) {
      return const PipelineGraph(nodes: <PipelineNode>[]);
    }
    return PipelineGraph.fromJson(
      decoded.map((k, v) => MapEntry(k.toString(), v)),
    );
  }

  /// Проверяет базовую целостность графа: есть вход и выход, рёбра ссылаются на узлы.
  List<String> validate() {
    final errors = <String>[];
    final ids = nodes.map((n) => n.id).toSet();
    if (ids.length != nodes.length) {
      errors.add('Идентификаторы узлов должны быть уникальными.');
    }
    if (!nodes.any((n) => n.type == 'input')) {
      errors.add('В графе нет входного узла.');
    }
    if (!nodes.any((n) => n.type == 'output')) {
      errors.add('В графе нет выходного узла.');
    }
    for (final edge in edges) {
      if (!ids.contains(edge.from)) {
        errors.add('Ребро ссылается на несуществующий узел «${edge.from}».');
      }
      if (!ids.contains(edge.to)) {
        errors.add('Ребро ссылается на несуществующий узел «${edge.to}».');
      }
    }
    return errors;
  }
}

/// Узел пайплайна.
class PipelineNode {
  const PipelineNode({
    required this.id,
    required this.type,
    required this.operation,
    this.params = const <String, Object?>{},
  });

  final String id;

  /// `input`, `transform`, `condition`, `intelligent`, `output`.
  final String type;
  final String operation;
  final Map<String, Object?> params;

  factory PipelineNode.fromJson(Map<String, Object?> json) {
    final params = json['params'];
    return PipelineNode(
      id: (json['id'] ?? '').toString(),
      type: (json['type'] ?? 'transform').toString(),
      operation: (json['operation'] ?? '').toString(),
      params: params is Map
          ? params.map((k, v) => MapEntry(k.toString(), v))
          : const <String, Object?>{},
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'type': type,
    'operation': operation,
    'params': params,
  };
}

/// Направленное ребро пайплайна (возможно с условием ветвления).
class PipelineEdge {
  const PipelineEdge({required this.from, required this.to, this.condition});

  final String from;
  final String to;
  final String? condition;

  factory PipelineEdge.fromJson(Map<String, Object?> json) => PipelineEdge(
    from: (json['from'] ?? '').toString(),
    to: (json['to'] ?? '').toString(),
    condition: json['condition']?.toString(),
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'from': from,
    'to': to,
    if (condition != null) 'condition': condition,
  };
}

/// Контекст запуска пайплайна.
class PipelineContext {
  PipelineContext({
    required this.jobId,
    required this.inputPaths,
    required this.outputDir,
    this.workDir,
    this.variables = const <String, Object?>{},
  });

  final String jobId;
  final List<String> inputPaths;
  final String outputDir;
  final String? workDir;
  final Map<String, Object?> variables;
}

/// Прогресс выполнения пайплайна.
class PipelineProgress {
  const PipelineProgress({
    required this.percent,
    required this.nodeId,
    this.stage,
  });

  final double percent;
  final String nodeId;
  final String? stage;
}

/// Итог выполнения пайплайна.
class PipelineRunResult {
  const PipelineRunResult({
    required this.outputs,
    required this.metadata,
    required this.durationMs,
  });

  final List<String> outputs;
  final Map<String, Object?> metadata;
  final int durationMs;
}

/// Контракт исполняемого пайплайна (последовательность шагов над файлами).
abstract interface class TaskPipeline {
  String get id;
  String get name;
  PipelineGraph get graph;

  Future<PipelineRunResult> run(
    PipelineContext context, {
    required CancellationToken cancel,
    void Function(PipelineProgress progress)? onProgress,
  });

  Future<void> dispose();
}
