import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/storage/app_database.dart';

void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase.memory();
  });

  tearDown(() async {
    await db.close();
  });

  test('pruneAuditLogs оставляет только последние записи', () async {
    for (var i = 0; i < 12; i++) {
      await db.addAuditEntry(
        interfaceName: 'REST',
        operation: 'op-$i',
        status: '200',
      );
    }
    await db.pruneAuditLogs(maxEntries: 4);
    final rows = await db.recentAudit(limit: 50);
    expect(rows, hasLength(4));
    expect(rows.map((row) => row.operation), <String>[
      'op-11',
      'op-10',
      'op-9',
      'op-8',
    ]);
    // Некорректный лимит не удаляет данные.
    await db.pruneAuditLogs(maxEntries: 0);
    expect(await db.recentAudit(limit: 50), hasLength(4));
  });

  test('trimJobLogs ограничивает журнал заданий и сохраняет свежие', () async {
    await db.enqueueJob(kind: 'test.log', inputJson: '{}', id: 'job-log-1');
    for (var i = 0; i < 10; i++) {
      await db.addJobLog('job-log-1', 'info', 'entry-$i');
    }
    await db.trimJobLogs(maxEntries: 3);
    final logs = await db.jobLogsFor('job-log-1');
    expect(logs, hasLength(3));
    expect(logs.map((log) => log.message), <String>[
      'entry-7',
      'entry-8',
      'entry-9',
    ]);
  });
}
