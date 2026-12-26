import 'dart:async';

import '../error/app_exception.dart';

/// Токен отмены долгих операций (по образцу `CancellationToken` из ТЗ).
///
/// Отмена идемпотентна. Подписчики [onCancel] вызываются синхронно в момент
/// отмены; [whenCancelled] завершается, когда токен отменён.
class CancellationToken {
  bool _cancelled = false;
  String? _reason;
  final List<void Function()> _listeners = <void Function()>[];
  final Completer<void> _cancelledCompleter = Completer<void>();

  bool get isCancelled => _cancelled;
  String? get reason => _reason;

  /// Завершается после отмены токена (никогда не падает с ошибкой).
  Future<void> get whenCancelled => _cancelledCompleter.future;

  /// Бросает [CancelledException], если токен уже отменён.
  void throwIfCancelled() {
    if (_cancelled) {
      throw CancelledException(_reason ?? 'Операция отменена.');
    }
  }

  /// Регистрирует обработчик отмены. Если токен уже отменён — вызывает сразу.
  void onCancel(void Function() listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  /// Снимает ранее зарегистрированный обработчик.
  void removeOnCancel(void Function() listener) {
    _listeners.remove(listener);
  }

  /// Отменяет операцию. Повторный вызов ничего не делает.
  void cancel([String? reason]) {
    if (_cancelled) return;
    _cancelled = true;
    _reason = reason;
    final snapshot = List<void Function()>.of(_listeners);
    _listeners.clear();
    for (final listener in snapshot) {
      try {
        listener();
      } on Object {
        // Ошибка отдельного обработчика не должна мешать остальным.
      }
    }
    if (!_cancelledCompleter.isCompleted) {
      _cancelledCompleter.complete();
    }
  }
}
