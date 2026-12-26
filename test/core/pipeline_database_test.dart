import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/jobs/job_statistics.dart';
import 'package:omniforge/core/storage/app_database.dart';

void main() {
  late AppDatabase database;

  setUp(() {
    database = AppDatabase.memory();
  });

  tearDown(() async {
    await database.close();
  });

  group('AppDatabase: пайплайны', () {
    test(
      'savePipeline: вставка и обновление с сохранением createdAt',
      () async {
        await database.savePipeline(
          id: 'p1',
          name: 'Первый',
          description: 'Описание',
          graphJson: '{"nodes":[],"edges":[]}',
          version: 2,
        );
        final inserted = await database.pipelineById('p1');
        expect(inserted, isNotNull);
        expect(inserted!.name, 'Первый');
        expect(inserted.description, 'Описание');
        expect(inserted.version, 2);
        expect(inserted.graphJson, '{"nodes":[],"edges":[]}');
        expect(inserted.isFavorite, isFalse);
        expect(inserted.createdAt, inserted.updatedAt);
        final createdAt = inserted.createdAt;

        await database.setPipelineFavorite('p1', true);
        await Future<void>.delayed(const Duration(milliseconds: 5));
        await database.savePipeline(
          id: 'p1',
          name: 'Первый (обновлён)',
          description: 'Новое описание',
          graphJson: '{"nodes":[{"id":"in"}],"edges":[]}',
          version: 3,
          isFavorite: false,
        );
        final updated = await database.pipelineById('p1');
        expect(updated!.name, 'Первый (обновлён)');
        expect(updated.description, 'Новое описание');
        expect(updated.version, 3);
        expect(updated.graphJson, '{"nodes":[{"id":"in"}],"edges":[]}');
        expect(updated.createdAt, createdAt);
        expect(updated.updatedAt, greaterThanOrEqualTo(createdAt));
        expect(updated.isFavorite, isTrue, reason: 'избранное не сбрасывается');
      },
    );

    test('savePipeline отклоняет пустые id/name/graphJson', () async {
      await expectLater(
        database.savePipeline(id: ' ', name: 'Имя', graphJson: '{}'),
        throwsArgumentError,
      );
      await expectLater(
        database.savePipeline(id: 'p', name: ' ', graphJson: '{}'),
        throwsArgumentError,
      );
      await expectLater(
        database.savePipeline(id: 'p', name: 'Имя', graphJson: '  '),
        throwsArgumentError,
      );
      expect(await database.pipelineById('p'), isNull);
    });

    test(
      'setPipelineFavorite и favoritePipelines: фильтр, сортировка, лимит',
      () async {
        await database.savePipeline(id: 'a', name: 'A', graphJson: '{}');
        await database.savePipeline(id: 'b', name: 'B', graphJson: '{}');
        await database.savePipeline(id: 'c', name: 'C', graphJson: '{}');
        await database.setPipelineFavorite('a', true);
        await Future<void>.delayed(const Duration(milliseconds: 5));
        await database.setPipelineFavorite('c', true);
        await Future<void>.delayed(const Duration(milliseconds: 5));
        await database.setPipelineFavorite('b', true);

        final favorites = await database.favoritePipelines();
        expect(favorites.map((p) => p.id), <String>['b', 'c', 'a']);
        expect(
          (await database.favoritePipelines(limit: 2)).map((p) => p.id),
          <String>['b', 'c'],
        );
        expect(await database.favoritePipelines(limit: 0), isEmpty);

        await database.setPipelineFavorite('b', false);
        expect((await database.favoritePipelines()).map((p) => p.id), <String>[
          'c',
          'a',
        ]);
        expect((await database.pipelineById('b'))!.isFavorite, isFalse);
        expect(await database.pipelineById('nope'), isNull);
      },
    );
  });

  group('AppDatabase: jobStatistics', () {
    Future<void> insertJob({
      required String id,
      required String status,
      int? bytesIn,
      int? bytesOut,
      int? durationMs,
      int? finishedAt,
      int createdAt = 1000,
    }) {
      return database
          .into(database.jobs)
          .insert(
            JobsCompanion.insert(
              id: id,
              kind: 'test',
              inputJson: '{}',
              createdAt: createdAt,
              status: Value<String>(status),
              bytesIn: Value<int?>(bytesIn),
              bytesOut: Value<int?>(bytesOut),
              durationMs: Value<int?>(durationMs),
              finishedAt: Value<int?>(finishedAt),
            ),
          );
    }

    test('пустая статистика', () async {
      final stats = await database.jobStatistics();
      expect(stats.total, 0);
      expect(stats.isEmpty, isTrue);
      expect(stats.savedBytes, 0);
      expect(stats.averageDurationMs, 0);
      expect(stats.averageBytesPerSecond, 0);
      expect(stats.lastCompletedAt, isNull);
    });

    test(
      'счётчики статусов, байты, длительность, скорость и lastCompletedAt',
      () async {
        await insertJob(
          id: 'done1',
          status: JobStatus.done,
          bytesIn: 1000,
          bytesOut: 400,
          durationMs: 1500,
          finishedAt: 4000,
        );
        await insertJob(
          id: 'done2',
          status: JobStatus.done,
          bytesIn: 500,
          bytesOut: 300,
          durationMs: 500,
          finishedAt: 5000,
        );
        await insertJob(id: 'failed', status: JobStatus.failed);
        await insertJob(id: 'cancelled', status: JobStatus.cancelled);
        await insertJob(id: 'queued', status: JobStatus.queued);
        await insertJob(id: 'running', status: JobStatus.running);
        await insertJob(id: 'paused', status: JobStatus.paused);

        final stats = await database.jobStatistics();
        expect(stats.total, 7);
        expect(stats.done, 2);
        expect(stats.failed, 1);
        expect(stats.cancelled, 1);
        expect(stats.queued, 1);
        expect(stats.running, 1);
        expect(stats.paused, 1);
        expect(stats.totalBytesIn, 1500);
        expect(stats.totalBytesOut, 700);
        expect(stats.savedBytes, 800);
        expect(stats.totalDurationMs, 2000);
        expect(stats.averageDurationMs, closeTo(1000, 1e-9));
        expect(stats.averageBytesPerSecond, closeTo(350, 1e-9));
        expect(stats.lastCompletedAt, 5000);
        expect(stats.successPercent, closeTo(2 / 7 * 100, 1e-9));
      },
    );

    test(
      'savedBytes не отрицателен, fallback длительности по finishedAt',
      () async {
        await insertJob(
          id: 'grow',
          status: JobStatus.done,
          bytesIn: 100,
          bytesOut: 300,
          durationMs: 0,
          finishedAt: 2500,
          createdAt: 1000,
        );
        await insertJob(
          id: 'nodur',
          status: JobStatus.done,
          bytesIn: 50,
          bytesOut: 50,
        );
        final stats = await database.jobStatistics();
        expect(stats.totalBytesIn, 150);
        expect(stats.totalBytesOut, 350);
        expect(stats.savedBytes, 0);
        expect(stats.totalDurationMs, 1500);
        expect(stats.averageDurationMs, closeTo(750, 1e-9));
        expect(stats.averageBytesPerSecond, closeTo(200, 1e-9));
        expect(stats.lastCompletedAt, 2500);
      },
    );

    test('JobStatistics toJson/fromJson обратимы', () {
      const stats = JobStatistics(
        total: 5,
        done: 3,
        failed: 1,
        cancelled: 1,
        totalBytesIn: 1000,
        totalBytesOut: 400,
        savedBytes: 600,
        totalDurationMs: 900,
        averageDurationMs: 300,
        averageBytesPerSecond: 444.4,
        lastCompletedAt: 123456789,
      );
      final restored = JobStatistics.fromJson(stats.toJson());
      expect(restored.total, stats.total);
      expect(restored.done, stats.done);
      expect(restored.failed, stats.failed);
      expect(restored.cancelled, stats.cancelled);
      expect(restored.totalBytesIn, stats.totalBytesIn);
      expect(restored.totalBytesOut, stats.totalBytesOut);
      expect(restored.savedBytes, stats.savedBytes);
      expect(restored.totalDurationMs, stats.totalDurationMs);
      expect(restored.averageDurationMs, stats.averageDurationMs);
      expect(restored.averageBytesPerSecond, stats.averageBytesPerSecond);
      expect(restored.lastCompletedAt, stats.lastCompletedAt);
      final defaults = JobStatistics.fromJson(const <String, Object?>{});
      expect(defaults.isEmpty, isTrue);
      expect(defaults.lastCompletedAt, isNull);
    });
  });
}
