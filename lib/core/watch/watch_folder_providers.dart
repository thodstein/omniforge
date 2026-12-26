import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers.dart';
import 'watch_folder_service.dart';

export 'watch_folder_service.dart';

/// Сервис фонового мониторинга «горячих папок» (`watch_folders`).
///
/// Запускается после готовности БД и очереди заданий; при освобождении
/// провайдера наблюдатели и таймеры закрываются.
final watchFolderServiceProvider = FutureProvider<WatchFolderService>((
  ref,
) async {
  final database = await ref.watch(databaseProvider.future);
  final queue = await ref.watch(jobQueueProvider.future);
  final service = WatchFolderService(database: database, queue: queue);
  ref.onDispose(service.dispose);
  await service.start();
  return service;
});
