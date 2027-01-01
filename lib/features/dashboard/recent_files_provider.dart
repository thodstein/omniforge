import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../core/storage/app_database.dart';

/// Последние входные файлы рабочей области из таблицы `recent_files`.
///
/// Провайдер инвалидируется контроллером очереди импорта после записи или
/// удаления файла, а также панелью «Недавние файлы» при действиях пользователя.
final recentFilesProvider = FutureProvider<List<RecentFile>>((ref) async {
  final database = await ref.watch(databaseProvider.future);
  return database.recentFiles(limit: 12);
});

/// Пути, скрытые из панели «Недавние файлы» до повторного добавления.
///
/// Нужен для мгновенной согласованности интерфейса: удаление из очереди или
/// из панели сразу убирает запись из списка, не дожидаясь асинхронной записи
/// в Drift; повторное добавление файла снимает скрытие.
class HiddenRecentFiles extends Notifier<Set<String>> {
  @override
  Set<String> build() => const <String>{};

  void hide(String path) {
    if (state.contains(path)) return;
    state = Set<String>.unmodifiable(<String>{...state, path});
  }

  void unhide(String path) {
    if (!state.contains(path)) return;
    state = Set<String>.unmodifiable(<String>{...state}..remove(path));
  }
}

final hiddenRecentFilesProvider =
    NotifierProvider<HiddenRecentFiles, Set<String>>(HiddenRecentFiles.new);
