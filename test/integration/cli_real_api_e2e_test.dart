import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/integration/api/api_config.dart';
import 'package:omniforge/integration/api/local_api_server.dart';
import 'package:omniforge/integration/cli/omniforge_cli.dart';
import 'package:path/path.dart' as p;

class _Call {
  _Call(this.kind, this.input);

  final String kind;
  final Map<String, Object?> input;
}

class _CliResult {
  _CliResult(this.exitCode, this.stdout, this.stderr);

  final int exitCode;
  final String stdout;
  final String stderr;

  Map<String, Object?> get json {
    final lines = stdout
        .trim()
        .split('\n')
        .where((line) => line.trim().isNotEmpty)
        .toList();
    expect(lines, hasLength(1), reason: 'Ожидалась одна строка JSON: $stdout');
    final decoded = jsonDecode(lines.single);
    expect(decoded, isA<Map<String, Object?>>());
    return (decoded as Map).cast<String, Object?>();
  }
}

/// Сквозной контракт: реальный `runOmniforgeCli` ↔ реальный `LocalApiServer`
/// на loopback (без фейкового HTTP), настоящие `JobQueueService`/Drift.
void main() {
  const token = 'cli-e2e-tok';
  late Directory sandbox;
  late AppDatabase db;
  late TempFileManager tempManager;
  late JobQueueService queue;
  late LocalApiServer server;
  late List<_Call> calls;
  late bool failConvert;

  Future<String> writeFile(String name, String content) async {
    final file = File(p.join(sandbox.path, name));
    await file.parent.create(recursive: true);
    await file.writeAsString(content, flush: true);
    return file.path;
  }

  Future<_CliResult> runCli(List<String> args) async {
    final out = StringBuffer();
    final err = StringBuffer();
    final code = await runOmniforgeCli(
      args,
      stdout: out,
      stderr: err,
      pollInterval: const Duration(milliseconds: 10),
      environment: const <String, String>{},
    );
    return _CliResult(code, out.toString(), err.toString());
  }

  List<String> authed(List<String> command) => <String>[
    ...command,
    '--api-url',
    'http://127.0.0.1:${server.port}',
    '--token',
    token,
  ];

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('omniforge_cli_e2e_');
    db = AppDatabase.memory();
    tempManager = TempFileManager(Directory(p.join(sandbox.path, 'temp')));
    queue = JobQueueService(database: db, tempFileManager: tempManager);
    calls = <_Call>[];
    failConvert = false;
    for (final kind in <String>[
      'ocr.recognize',
      'ocr.searchablePdf',
      'ocr.tables',
      'convert.file',
      'pdf.compress',
    ]) {
      queue.registerHandler(kind, (context) async {
        calls.add(_Call(kind, Map<String, Object?>.of(context.input)));
        if (kind == 'convert.file' && failConvert) {
          throw StateError('Смоделированный сбой конвертации');
        }
        final source = context.input['source'];
        final size = source is String && File(source).existsSync()
            ? File(source).lengthSync()
            : 0;
        return JobOutcome(
          outputs: const <String>[],
          bytesIn: size,
          bytesOut: size,
        );
      });
    }
    server = LocalApiServer(
      database: db,
      queue: queue,
      config: ApiConfig(port: 0, token: token),
      appVersion: '0.1.0-e2e',
      eventPollInterval: const Duration(milliseconds: 100),
      allowedRoots: <String>[sandbox.path],
    );
    await server.start();
  });

  tearDown(() async {
    await server.stop();
    queue.dispose();
    await db.close();
    if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
  });

  test('health открыт, остальные эндпоинты требуют токен', () async {
    final health = await runCli(<String>[
      'health',
      '--json',
      '--api-url',
      'http://127.0.0.1:${server.port}',
    ]);
    expect(health.exitCode, 0, reason: health.stderr);
    expect(health.stderr, isEmpty);
    final healthJson = health.json;
    expect(healthJson['status'], 'ready');
    expect(healthJson['version'], '0.1.0-e2e');

    final noToken = await runCli(<String>[
      'search',
      '--query',
      'договор',
      '--json',
      '--api-url',
      'http://127.0.0.1:${server.port}',
    ]);
    expect(noToken.exitCode, 4);
    final noTokenJson = noToken.json;
    expect(noTokenJson['ok'], isFalse);
    expect(noTokenJson['error'], isA<Map<String, Object?>>());

    final badToken = await runCli(<String>[
      'search',
      '--query',
      'договор',
      '--token',
      'wrong-token',
      '--json',
      '--api-url',
      'http://127.0.0.1:${server.port}',
    ]);
    expect(badToken.exitCode, 4);

    final ok = await runCli(
      authed(<String>[
        'search',
        '--query',
        'договор',
        '--limit',
        '5',
        '--json',
      ]),
    );
    expect(ok.exitCode, 0, reason: ok.stderr);
    expect(ok.stderr, isEmpty);
    expect(ok.stdout, isNot(contains(token)));

    final audits = await db.recentAudit(limit: 50);
    final cliAudit = audits.firstWhere(
      (entry) =>
          entry.operation == 'GET /api/v1/search' && entry.status == '200',
    );
    expect(cliAudit.interfaceName, 'CLI');
  });

  test('OCR, compress и convert через реальную очередь заданий', () async {
    final scan = await writeFile('scan.pdf', '%PDF-1.7 scan');
    final report = await writeFile('report.pdf', '%PDF-1.7 report');

    final ocr = await runCli(
      authed(<String>[
        'ocr',
        '--input',
        scan,
        '--lang',
        'ru,en',
        '--format',
        'text',
        '--json',
      ]),
    );
    expect(ocr.exitCode, 0, reason: ocr.stderr);
    expect(ocr.json['status'], 'done');
    expect(ocr.json['job_id'], isA<String>());
    expect(calls.last.kind, 'ocr.recognize');
    expect(calls.last.input['source'], p.normalize(scan));
    expect(calls.last.input['language'], 'mixed');
    expect(calls.last.input['extractRequisites'], isFalse);

    final searchable = await runCli(
      authed(<String>[
        'ocr',
        '--input',
        scan,
        '--lang',
        'ru',
        '--searchable-pdf',
        '--extract-meta',
        '--json',
      ]),
    );
    expect(searchable.exitCode, 0, reason: searchable.stderr);
    expect(calls.last.kind, 'ocr.searchablePdf');
    expect(calls.last.input['language'], 'cyrillic');
    expect(calls.last.input['extractRequisites'], isTrue);

    final compress = await runCli(
      authed(<String>[
        'compress',
        '--input',
        report,
        '--max-size',
        '500KB',
        '--preset',
        'screen',
        '--json',
      ]),
    );
    expect(compress.exitCode, 0, reason: compress.stderr);
    expect(compress.json['status'], 'done');
    expect(calls.last.kind, 'pdf.compress');
    expect(calls.last.input['targetBytes'], 512000);
    expect(calls.last.input['preset'], 'screen');

    final convert = await runCli(
      authed(<String>['convert', '--input', scan, '--to', 'txt', '--json']),
    );
    expect(convert.exitCode, 0, reason: convert.stderr);
    expect(calls.last.kind, 'convert.file');
    expect(calls.last.input['targetFormat'], 'txt');
  });

  test('сбой задания → exit 2 и JSON-конверт ошибки', () async {
    final scan = await writeFile('fail_scan.png', 'fake');
    failConvert = true;
    final result = await runCli(
      authed(<String>['convert', '--input', scan, '--to', 'docx', '--json']),
    );
    expect(result.exitCode, 2);
    expect(calls.single.kind, 'convert.file');
    final envelope = result.json;
    expect(envelope['ok'], isFalse);
    final error = (envelope['error']! as Map).cast<String, Object?>();
    expect(error['code'], 2);
    expect('${error['message']}', contains('Смоделированный сбой конвертации'));
    expect(result.stdout, isNot(contains(token)));
    expect(result.stderr, isNot(contains(token)));
  });
}
