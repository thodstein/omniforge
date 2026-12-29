import '../process/cancellation.dart';

/// Исполнитель CPU-тяжёлых чистых задач вне UI-изолята.
///
/// Реализации:
/// * [IsolatePool] — переиспользуемый пул изолятов (production);
/// * `InlineCpuExecutor` — выполнение в текущем изоляте (тесты, отладка).
///
/// Контракт: [task] — имя зарегистрированной задачи, [args] и результат
/// должны быть sendable (примитивы, `List`/`Map`, `Uint8List` /
/// `TransferableTypedData`, а также простые неизменяемые модели). Ошибки
/// задач восстанавливаются в вызывающем изоляте с сохранением известных
/// типов (`EngineException`, `FormatException`, `StructuredDataException` и
/// т.п.). При отмене [cancel] задача должна быть прервана, а вызов завершён
/// [CancelledException].
abstract class CpuExecutor {
  Future<R> run<R>(String task, Object? args, {CancellationToken? cancel});

  /// Освобождает ресурсы исполнителя (идемпотентно).
  void dispose();
}

/// Псевдоним интерфейса для случаев, когда термин «offload» читается лучше.
typedef CpuOffload = CpuExecutor;
