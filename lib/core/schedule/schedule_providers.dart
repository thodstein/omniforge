import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../error/app_exception.dart';
import '../jobs/job_queue.dart';
import '../providers.dart';
import 'pipeline_scheduler.dart';
import 'schedule_store.dart';

/// Хранилище расписаний пайплайнов поверх зашифрованной БД.
final pipelineScheduleStoreProvider = FutureProvider<PipelineScheduleStore>((
  ref,
) async {
  final database = await ref.watch(databaseProvider.future);
  return PipelineScheduleStore(database);
});

/// Планировщик расписаний: ставит задания `pipeline.run` в общую очередь.
final pipelineSchedulerProvider = FutureProvider<PipelineScheduler>((
  ref,
) async {
  final store = await ref.watch(pipelineScheduleStoreProvider.future);
  final queue = await ref.watch(jobQueueProvider.future);
  final scheduler = PipelineScheduler(
    store: store,
    onRun: (schedule) async {
      final inputs = schedule.inputs
          .map((item) => item.trim())
          .where((item) => item.isNotEmpty)
          .toList(growable: false);
      if (inputs.isEmpty) {
        throw EngineException(
          'У расписания «${schedule.name}» не указаны входные файлы.',
        );
      }
      final outputDir = schedule.outputDir.trim();
      if (outputDir.isEmpty) {
        throw EngineException(
          'У расписания «${schedule.name}» не указана папка результатов.',
        );
      }
      await queue.enqueue(
        JobRequest(
          kind: 'pipeline.run',
          pipelineId: schedule.pipelineId,
          input: <String, Object?>{
            'pipelineId': schedule.pipelineId,
            'inputs': inputs,
            'outputDir': outputDir,
          },
        ),
      );
    },
  );
  await scheduler.start();
  ref.onDispose(scheduler.dispose);
  return scheduler;
});
