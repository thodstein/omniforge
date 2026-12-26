import '../../engines/task_pipeline.dart';
import 'pipeline_catalog.dart';

/// Строгая валидация графа пайплайна по каталогу операций.
///
/// Дополняет обратно-совместимый [PipelineGraph.validate] проверками:
/// уникальность непустых id, наличие входа/выхода, существование узлов у
/// рёбер, отсутствие циклов, запрет входящих рёбер у `input` и исходящих у
/// `output`, существование операции в [PipelineCatalog] и соответствие типу
/// узла, обязательные параметры и корректность их типов/диапазонов/значений
/// enum, метки ветвления `true`/`false` у условных узлов (линейные рёбра без
/// метки допустимы).
abstract final class PipelineValidator {
  static List<String> validate(PipelineGraph graph) {
    final errors = <String>[];
    if (graph.nodes.isEmpty) {
      errors.add('Граф пайплайна не содержит узлов.');
      return errors;
    }

    final nodesById = <String, PipelineNode>{};
    for (final node in graph.nodes) {
      if (node.id.trim().isEmpty) {
        errors.add('Узел с пустым идентификатором.');
        continue;
      }
      if (nodesById.containsKey(node.id)) {
        errors.add('Идентификатор узла «${node.id}» повторяется.');
      } else {
        nodesById[node.id] = node;
      }
    }

    final inputNodes = graph.nodes
        .where((node) => node.type == PipelineNodeTypes.input)
        .toList(growable: false);
    final outputNodes = graph.nodes
        .where((node) => node.type == PipelineNodeTypes.output)
        .toList(growable: false);
    if (inputNodes.isEmpty) {
      errors.add('В графе нет входного узла (input).');
    }
    if (outputNodes.isEmpty) {
      errors.add('В графе нет выходного узла (output).');
    }

    final outgoing = <String, List<PipelineEdge>>{};
    final incoming = <String, List<PipelineEdge>>{};
    final adjacency = <String, List<String>>{};
    for (final edge in graph.edges) {
      final fromExists = nodesById.containsKey(edge.from);
      final toExists = nodesById.containsKey(edge.to);
      if (!fromExists) {
        errors.add('Ребро ссылается на несуществующий узел «${edge.from}».');
      }
      if (!toExists) {
        errors.add('Ребро ссылается на несуществующий узел «${edge.to}».');
      }
      if (!fromExists || !toExists) continue;
      outgoing.putIfAbsent(edge.from, () => <PipelineEdge>[]).add(edge);
      incoming.putIfAbsent(edge.to, () => <PipelineEdge>[]).add(edge);
      adjacency.putIfAbsent(edge.from, () => <String>[]).add(edge.to);
    }

    for (final edge in graph.edges) {
      if (edge.from == edge.to && nodesById.containsKey(edge.from)) {
        errors.add('Узел «${edge.from}» соединён сам с собой (цикл).');
      }
    }

    for (final node in inputNodes) {
      final inc = incoming[node.id];
      if (inc != null && inc.isNotEmpty) {
        errors.add(
          'У входного узла «${node.id}» не может быть входящих рёбер.',
        );
      }
    }
    for (final node in outputNodes) {
      final outs = outgoing[node.id];
      if (outs != null && outs.isNotEmpty) {
        errors.add(
          'У выходного узла «${node.id}» не может быть исходящих рёбер.',
        );
      }
    }

    final cycleNodes = _findCycleNodes(nodesById.keys.toSet(), adjacency);
    if (cycleNodes.isNotEmpty) {
      errors.add(
        'Обнаружен цикл в графе пайплайна: ${cycleNodes.join(' → ')}.',
      );
    }

    for (final node in graph.nodes) {
      _validateBranching(
        node,
        outgoing[node.id] ?? const <PipelineEdge>[],
        errors,
      );
      _validateNode(node, errors);
    }
    return errors;
  }

  static void _validateBranching(
    PipelineNode node,
    List<PipelineEdge> outgoing,
    List<String> errors,
  ) {
    if (node.type == PipelineNodeTypes.condition) {
      final seenLabels = <String>{};
      for (final edge in outgoing) {
        final raw = edge.condition;
        if (raw == null || raw.trim().isEmpty) continue;
        final label = raw.trim().toLowerCase();
        if (label != 'true' && label != 'false') {
          errors.add(
            'У условного узла «${node.id}» недопустимая метка ветвления '
            '«$raw» (ожидается true или false).',
          );
          continue;
        }
        if (!seenLabels.add(label)) {
          errors.add(
            'У условного узла «${node.id}» несколько рёбер с меткой «$label».',
          );
        }
      }
      return;
    }
    for (final edge in outgoing) {
      final raw = edge.condition;
      if (raw != null && raw.trim().isNotEmpty) {
        errors.add(
          'Метка ветвления «$raw» допустима только у условного узла '
          '(узел «${node.id}»).',
        );
      }
    }
  }

  static void _validateNode(PipelineNode node, List<String> errors) {
    final typeSpec = PipelineCatalog.nodeTypeById(node.type);
    if (typeSpec == null) {
      errors.add(
        'Узел «${node.id}»: неизвестный тип «${node.type}» '
        '(допустимо: ${PipelineNodeTypes.all.join(', ')}).',
      );
      return;
    }
    final operation = PipelineCatalog.operationById(node.operation);
    if (operation == null) {
      errors.add(
        'Узел «${node.id}»: операция «${node.operation}» не найдена в каталоге.',
      );
      return;
    }
    if (operation.nodeType != node.type) {
      errors.add(
        'Узел «${node.id}»: операция «${node.operation}» предназначена для '
        'узла типа «${operation.nodeType}», а указан «${node.type}».',
      );
    }
    _validateParams(node, operation, errors);
  }

  static void _validateParams(
    PipelineNode node,
    PipelineOperationSpec operation,
    List<String> errors,
  ) {
    final prefix = 'Узел «${node.id}» (${operation.id})';
    for (final spec in operation.params) {
      final raw = node.params[spec.key];
      if (raw == null) {
        if (spec.required) {
          errors.add(
            '$prefix: не задан обязательный параметр «${spec.label}» '
            '(${spec.key}).',
          );
        }
        continue;
      }
      final valueError = _validateValue(spec, raw);
      if (valueError != null) {
        errors.add(
          '$prefix: параметр «${spec.label}» (${spec.key}): $valueError',
        );
      }
    }
    final customError = operation.validator?.call(node.params);
    if (customError != null && customError.trim().isNotEmpty) {
      errors.add('$prefix: $customError');
    }
  }

  static String? _validateValue(PipelineParamSpec spec, Object? raw) {
    switch (spec.kind) {
      case PipelineParamKind.string:
      case PipelineParamKind.multiline:
        if (raw is! String) return 'ожидается строка.';
        if (spec.required && raw.trim().isEmpty) {
          return 'обязательный параметр не может быть пустым.';
        }
        return null;
      case PipelineParamKind.integer:
        int? value;
        if (raw is int) {
          value = raw;
        } else if (raw is num) {
          if (raw.isFinite && raw == raw.roundToDouble()) {
            value = raw.toInt();
          }
        } else if (raw is String) {
          value = int.tryParse(raw.trim());
        }
        if (value == null) return 'ожидается целое число.';
        if (spec.min != null && value < spec.min!) {
          return 'значение $value меньше минимума (${spec.min}).';
        }
        if (spec.max != null && value > spec.max!) {
          return 'значение $value больше максимума (${spec.max}).';
        }
        return null;
      case PipelineParamKind.number:
        double? value;
        if (raw is num) {
          if (raw.isFinite) value = raw.toDouble();
        } else if (raw is String) {
          value = double.tryParse(raw.trim().replaceAll(',', '.'));
        }
        if (value == null || !value.isFinite) return 'ожидается число.';
        if (spec.min != null && value < spec.min!) {
          return 'значение $value меньше минимума (${spec.min}).';
        }
        if (spec.max != null && value > spec.max!) {
          return 'значение $value больше максимума (${spec.max}).';
        }
        return null;
      case PipelineParamKind.boolean:
        if (raw is bool) return null;
        if (raw is num && (raw == 0 || raw == 1)) return null;
        if (raw is String) {
          final text = raw.trim().toLowerCase();
          if (text == 'true' || text == 'false' || text == '1' || text == '0') {
            return null;
          }
        }
        return 'ожидается логическое значение (true/false).';
      case PipelineParamKind.enumeration:
        final allowed = spec.options.map((option) => option.value).join(', ');
        if (raw is! String) {
          return 'ожидается одно из значений: $allowed.';
        }
        final normalized = raw.trim().toLowerCase();
        final matched = spec.options.any(
          (option) => option.value.toLowerCase() == normalized,
        );
        if (!matched) {
          return 'недопустимое значение «$raw» (допустимо: $allowed).';
        }
        return null;
    }
  }

  /// Возвращает узлы, оставшиеся в цикле (алгоритм Кана), либо пустой список.
  static List<String> _findCycleNodes(
    Set<String> ids,
    Map<String, List<String>> adjacency,
  ) {
    final indegree = <String, int>{for (final id in ids) id: 0};
    for (final entry in adjacency.entries) {
      if (!ids.contains(entry.key)) continue;
      for (final target in entry.value) {
        if (!ids.contains(target)) continue;
        indegree[target] = (indegree[target] ?? 0) + 1;
      }
    }
    final queue = <String>[
      for (final id in ids)
        if ((indegree[id] ?? 0) == 0) id,
    ];
    final visited = <String>{};
    while (queue.isNotEmpty) {
      final current = queue.removeAt(0);
      if (!visited.add(current)) continue;
      for (final target in adjacency[current] ?? const <String>[]) {
        if (!ids.contains(target)) continue;
        final remaining = (indegree[target] ?? 0) - 1;
        indegree[target] = remaining;
        if (remaining == 0) queue.add(target);
      }
    }
    if (visited.length == ids.length) return const <String>[];
    final remaining = ids.where((id) => !visited.contains(id)).toList()..sort();
    return remaining;
  }
}
