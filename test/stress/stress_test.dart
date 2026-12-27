import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/engines/pdf/windows_pdf_engine.dart';
import 'package:omniforge/engines/sidecar/sidecar_paths.dart';
import 'package:path/path.dart' as p;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

/// Стресс-тесты Этапа 7. По умолчанию пропускаются (тяжёлые/долгие);
/// запускаются явно: `OMNIFORGE_STRESS=1 flutter test --no-pub test/stress/stress_test.dart`.
bool _enabledByEnv() {
  final value = Platform.environment['OMNIFORGE_STRESS'];
  return value == '1' || value == 'true';
}

String _fmtBytes(int bytes) {
  if (bytes < 1024) return '$bytes Б';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} КБ';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} МБ';
}

void main() {
  final enabled = _enabledByEnv();
  const skipReason =
      'Стресс-тест пропущен (запуск: OMNIFORGE_STRESS=1 flutter test --no-pub test/stress/stress_test.dart)';

  test(
    'Стресс: 10 000 файлов через JobQueueService (изоляция, память, скорость)',
    () async {
      expect(enabled, isTrue);
      final sandbox = Directory.systemTemp.createTempSync(
        'omniforge_stress_10k_',
      );
      final db = AppDatabase.memory();
      final tempManager = TempFileManager(
        Directory(p.join(sandbox.path, 'temp')),
      );
      final queue = JobQueueService(
        database: db,
        tempFileManager: tempManager,
        maxConcurrent: 8,
      );
      final processed = <String>[];
      queue.registerHandler('stress.touch', (context) async {
        final source = context.sourcePath!;
        final file = File(source);
        final bytes = await file.length();
        context.cancel.throwIfCancelled();
        processed.add(source);
        return JobOutcome(
          outputs: <String>[source],
          bytesIn: bytes,
          bytesOut: bytes,
        );
      });

      const count = 10000;
      final rssBefore = ProcessInfo.currentRss;
      final stopwatch = Stopwatch()..start();
      final root = Directory(p.join(sandbox.path, 'files'));
      root.createSync(recursive: true);
      // 100 каталогов × 100 файлов разных расширений.
      final paths = <String>[];
      for (var i = 0; i < count; i++) {
        final dir = Directory(p.join(root.path, 'd${i % 100}'));
        if (i < 100) dir.createSync(recursive: true);
        final ext = switch (i % 3) {
          0 => 'txt',
          1 => 'json',
          _ => 'csv',
        };
        final path = p.join(dir.path, 'f_${i.toString().padLeft(5, '0')}.$ext');
        File(path).writeAsStringSync('file $i');
        paths.add(path);
      }
      final creationMs = stopwatch.elapsedMilliseconds;
      final rssAfterFiles = ProcessInfo.currentRss;

      final enqueueWatch = Stopwatch()..start();
      for (final path in paths) {
        await queue.enqueue(
          JobRequest(
            kind: 'stress.touch',
            input: <String, Object?>{'source': path},
          ),
        );
      }
      final enqueueMs = enqueueWatch.elapsedMilliseconds;

      final deadline = DateTime.now().add(const Duration(minutes: 10));
      while (processed.length < count || queue.isBusy) {
        if (DateTime.now().isAfter(deadline)) {
          fail('Обработано только ${processed.length} из $count заданий');
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      stopwatch.stop();
      final rssAfter = ProcessInfo.currentRss;
      final doneJobs = await db.recentJobs(limit: count);
      final doneCount = doneJobs
          .where((job) => job.status == JobStatus.done)
          .length;
      final failedCount = doneJobs
          .where((job) => job.status == JobStatus.failed)
          .length;

      final report = StringBuffer()
        ..writeln('=== Стресс-тест 10 000 файлов ===')
        ..writeln('Файлов: $count (txt/json/csv, 100 каталогов)')
        ..writeln('Создание файлов: $creationMs мс')
        ..writeln('Постановка в очередь: $enqueueMs мс')
        ..writeln(
          'Обработка: ${stopwatch.elapsedMilliseconds} мс '
          '(${((count / stopwatch.elapsedMilliseconds) * 1000).toStringAsFixed(0)} файлов/с)',
        )
        ..writeln('Готово в БД: $doneCount, ошибок: $failedCount')
        ..writeln(
          'RSS: до=${_fmtBytes(rssBefore)}, '
          'после файлов=${_fmtBytes(rssAfterFiles)}, '
          'после обработки=${_fmtBytes(rssAfter)}',
        );
      stdout.write(report.toString());

      expect(processed.length, count);
      expect(doneCount, count);
      expect(failedCount, 0);
      expect(tempManager.rootDir.listSync(), isEmpty);
      // Разумный потолок памяти для 10 000 заданий.
      expect(rssAfter, lessThan(1024 * 1024 * 1024));

      queue.dispose();
      await db.close();
      if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
    },
    timeout: const Timeout(Duration(minutes: 15)),
    skip: enabled ? false : skipReason,
  );

  test(
    'Стресс: PDF 1200 страниц — метаданные, геометрия, рендер 300/600 DPI',
    () async {
      final sandbox = Directory.systemTemp.createTempSync(
        'omniforge_stress_pdf_',
      );
      try {
        final doc = pw.Document(compress: true);
        const pageCount = 1200;
        final fontBytes = await File('assets/fonts/Roboto-Regular.ttf')
            .readAsBytes();
        final font = pw.Font.ttf(ByteData.sublistView(fontBytes));
        for (var i = 0; i < pageCount; i++) {
          doc.addPage(
            pw.Page(
              pageFormat: PdfPageFormat.a4,
              build: (context) => pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: <pw.Widget>[
                  pw.Text(
                    'Стресс-документ OmniForge, страница ${i + 1} из $pageCount',
                    style: pw.TextStyle(font: font, fontSize: 14),
                  ),
                  pw.SizedBox(height: 12),
                  pw.Text(
                    'Проверка потоковой обработки многостраничного PDF: '
                    'страницы обрабатываются постранично, без загрузки '
                    'всего документа в память.',
                    style: pw.TextStyle(font: font, fontSize: 10),
                  ),
                ],
              ),
            ),
          );
        }
        final pdfFile = File(p.join(sandbox.path, 'stress_1200.pdf'));
        final bytes = await doc.save();
        await pdfFile.writeAsBytes(bytes, flush: true);

        final paths = SidecarPaths.locate();
        final engine = WindowsPdfEngine(paths: paths);
        addTearDown(engine.dispose);
        if (!Platform.isWindows || !engine.isInstalled) {
          stdout.writeln(
            '=== Стресс PDF 1200 страниц: SKIP (WindowsPdfEngine недоступен) ===',
          );
          return;
        }
        final rssBefore = ProcessInfo.currentRss;
        final sw = Stopwatch()..start();
        final info = await engine.info(pdfFile);
        final infoMs = sw.elapsedMilliseconds;
        final geoms = await engine.pageGeometries(pdfFile);
        final geomMs = sw.elapsedMilliseconds - infoMs;
        final png300 = File(p.join(sandbox.path, 'p1_300.png'));
        final rssBeforeRender = ProcessInfo.currentRss;
        final swRender = Stopwatch()..start();
        await engine.renderPage(pdfFile, 0, png300, dpi: 300);
        final render300Ms = swRender.elapsedMilliseconds;
        final png600 = File(p.join(sandbox.path, 'p1_600.png'));
        await engine.renderPage(pdfFile, 0, png600, dpi: 600);
        final render600Ms = swRender.elapsedMilliseconds - render300Ms;
        final lastText = await engine.extractText(
          pdfFile,
          pageIndex: pageCount - 1,
        );
        final rssAfter = ProcessInfo.currentRss;
        stdout.write(
          '=== Стресс-тест PDF $pageCount страниц ===\n'
          'PDF: ${_fmtBytes(bytes.length)}\n'
          'info (${info.pageCount} стр.): $infoMs мс\n'
          'pageGeometries (${geoms.length}): $geomMs мс\n'
          'render 300 DPI: $render300Ms мс, PNG ${_fmtBytes(png300.lengthSync())}\n'
          'render 600 DPI: $render600Ms мс, PNG ${_fmtBytes(png600.lengthSync())}\n'
          'RSS до=${_fmtBytes(rssBefore)}, перед рендером=${_fmtBytes(rssBeforeRender)}, '
          'после=${_fmtBytes(rssAfter)}\n'
          'extractText последней страницы: ${lastText.trim().isEmpty ? "(пусто)" : lastText.trim().substring(0, lastText.trim().length.clamp(0, 60))}\n',
        );
        expect(info.pageCount, pageCount);
        expect(geoms.length, pageCount);
        expect(png300.lengthSync(), greaterThan(0));
        expect(png600.lengthSync(), greaterThan(png300.lengthSync()));
        expect(lastText, contains('${pageCount - 1 + 1}'));
        expect(rssAfter, lessThan(1536 * 1024 * 1024));
      } finally {
        if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
      }
    },
    timeout: const Timeout(Duration(minutes: 10)),
    skip: enabled ? false : skipReason,
  );
}
