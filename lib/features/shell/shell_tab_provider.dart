import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Выбранная вкладка корневой навигации (0 — Главная, 1 — Инструменты, 2 — Задачи, 3 — Настройки).
class SelectedTabController extends Notifier<int> {
  @override
  int build() => 0;

  void select(int index) {
    state = index.clamp(0, 3);
  }
}

final selectedTabProvider = NotifierProvider<SelectedTabController, int>(
  SelectedTabController.new,
);
