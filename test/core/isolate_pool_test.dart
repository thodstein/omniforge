import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/data/structured_data.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/isolate/isolate_pool.dart';
import 'package:omniforge/core/isolate/isolate_wire.dart';
import 'package:omniforge/core/pdf/text_diff.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/engines/pdf/pdf_engine.dart';

Future<void> _waitFor(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 5),
  String reason = 'условие не выполнено вовремя',
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      fail(reason);
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

int _maxOverlap(List<(int, int)> intervals) {
  final events = <(int, int)>[];
  for (final (start, end) in intervals) {
    events.add((start, 1));
    events.add((end, -1));
  }
  events.sort((a, b) {
    final byTime = a.$1.compareTo(b.$1);
    if (byTime != 0) return byTime;
    return a.$2.compareTo(b.$2);
  });
  var current = 0;
  var best = 0;
  for (final (_, delta) in events) {
    current += delta;
    if (current > best) best = current;
  }
  return best;
}

/* ------------------------------------------- test tasks (top-level) */

FutureOr<Object?> _testEcho(Object? args) => args;

FutureOr<Object?> _testDelayedEcho(Object? args) async {
  final map = (args! as Map).cast<String, Object?>();
  final delayMs = (map['delayMs'] as num?)?.toInt() ?? 0;
  final start = DateTime.now().toUtc();
  await Future<void>.delayed(Duration(milliseconds: delayMs));
  final end = DateTime.now().toUtc();
  return <String, Object?>{
    'value': map['value'],
    'startMicros': start.microsecondsSinceEpoch,
    'endMicros': end.microsecondsSinceEpoch,
  };
}

FutureOr<Object?> _testThrowStructured(Object? args) {
  throw const StructuredDataException('Тестовый сбой структурированных данных');
}

FutureOr<Object?> _testThrowFormat(Object? args) {
  throw const FormatException('Тестовый сбой формата');
}

FutureOr<Object?> _testThrowState(Object? args) {
  throw StateError('Тестовое состояние');
}

FutureOr<Object?> _testThrowArgument(Object? args) {
  throw ArgumentError('Тестовый аргумент');
}

class _TestCustomFailure implements Exception {
  const _TestCustomFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

FutureOr<Object?> _testThrowCustom(Object? args) {
  throw const _TestCustomFailure('Неизвестный сбой');
}

FutureOr<Object?> _testKillSelf(Object? args) {
  Isolate.current.kill(priority: Isolate.immediate);
  return 'недостижимо';
}

void main() {
  group('IsolatePool', () {
    test('размер по умолчанию ограничен 1..4, воркеры стартуют лениво', () {
      expect(IsolatePool.defaultWorkerCount, inInclusiveRange(1, 4));
      final pool = IsolatePool();
      addTearDown(pool.dispose);
      expect(pool.maxWorkers, IsolatePool.defaultWorkerCount);
      expect(pool.workerCount, 0);
      expect(pool.idleWorkerCount, 0);
      expect(pool.isDisposed, isFalse);
      expect(pool.idleTimeout, const Duration(seconds: 30));
    });

    test(
      'возвращает примитивы, Map, List, Uint8List и TransferableTypedData',
      () async {
        final pool = IsolatePool(
          maxWorkers: 1,
          tasks: <String, IsolateTaskHandler>{'test.echo': _testEcho},
        );
        addTearDown(pool.dispose);
        expect(pool.workerCount, 0);
        expect(await pool.run<Object?>('test.echo', 42), 42);
        expect(pool.workerCount, 1);
        expect(await pool.run<Object?>('test.echo', 'текст'), 'текст');
        expect(await pool.run<Object?>('test.echo', true), isTrue);
        expect(await pool.run<Object?>('test.echo', 3.5), 3.5);
        expect(
          await pool.run<Object?>('test.echo', <Object?>[1, 'два', null]),
          <Object?>[1, 'два', null],
        );
        expect(
          await pool.run<Object?>('test.echo', <String, Object?>{
            'k': 'значение',
            'n': 7,
          }),
          <String, Object?>{'k': 'значение', 'n': 7},
        );
        final bytes = Uint8List.fromList(
          List<int>.generate(1024, (index) => index % 256),
        );
        expect(await pool.run<Object?>('test.echo', bytes), bytes);

        // Крупные байты передаются как TransferableTypedData в обе стороны.
        final large = Uint8List.fromList(
          List<int>.generate(200 * 1024, (index) => index % 251),
        );
        final echoed = await pool.run<Object?>(
          'test.echo',
          packIsolateBytes(large),
        );
        expect(unpackIsolateBytes(echoed), large);
        expect(pool.workerCount, 1, reason: 'воркер должен переиспользоваться');
      },
    );

    test(
      'ограничивает параллельность maxWorkers и переиспользует воркеры',
      () async {
        final pool = IsolatePool(
          maxWorkers: 2,
          tasks: <String, IsolateTaskHandler>{
            'test.delayed': _testDelayedEcho,
            'test.echo': _testEcho,
          },
        );
        addTearDown(pool.dispose);
        final futures = <Future<Object?>>[
          for (var i = 1; i <= 3; i++)
            pool.run<Object?>('test.delayed', <String, Object?>{
              'value': i,
              'delayMs': 300,
            }),
        ];
        // Первые две задачи назначены воркерам, третья ждёт в очереди.
        expect(pool.activeTaskCount, 2);
        expect(pool.pendingTaskCount, 1);
        expect(pool.workerCount, 2);
        final results = await Future.wait(futures);
        expect(pool.pendingTaskCount, 0);
        expect(pool.activeTaskCount, 0);
        expect(pool.workerCount, 2);

        final values = <Object?>{};
        final intervals = <(int, int)>[];
        for (final raw in results) {
          final map = (raw! as Map).cast<String, Object?>();
          values.add(map['value']);
          intervals.add((
            (map['startMicros']! as num).toInt(),
            (map['endMicros']! as num).toInt(),
          ));
        }
        expect(values, <Object?>{1, 2, 3});
        expect(_maxOverlap(intervals), lessThanOrEqualTo(2));
        final starts = intervals.map((item) => item.$1).toList()..sort();
        final ends = intervals.map((item) => item.$2).toList()..sort();
        expect(
          starts[2],
          greaterThanOrEqualTo(ends[0]),
          reason: 'третий воркер не должен стартовать до освобождения первого',
        );

        // Следующие задачи идут на те же воркеры (без роста пула).
        for (var i = 0; i < 4; i++) {
          expect(await pool.run<Object?>('test.echo', i), i);
        }
        expect(pool.workerCount, lessThanOrEqualTo(2));
      },
    );

    test('ошибки восстанавливаются с типами и сообщениями', () async {
      final pool = IsolatePool(
        maxWorkers: 1,
        tasks: <String, IsolateTaskHandler>{
          'test.echo': _testEcho,
          'test.structuredError': _testThrowStructured,
          'test.formatError': _testThrowFormat,
          'test.stateError': _testThrowState,
          'test.argumentError': _testThrowArgument,
          'test.customError': _testThrowCustom,
        },
      );
      addTearDown(pool.dispose);
      await expectLater(
        pool.run<Object?>('test.structuredError', null),
        throwsA(
          isA<StructuredDataException>().having(
            (error) => error.message,
            'message',
            'Тестовый сбой структурированных данных',
          ),
        ),
      );
      await expectLater(
        pool.run<Object?>('test.formatError', null),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            'Тестовый сбой формата',
          ),
        ),
      );
      await expectLater(
        pool.run<Object?>('test.stateError', null),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'Тестовое состояние',
          ),
        ),
      );
      await expectLater(
        pool.run<Object?>('test.argumentError', null),
        throwsA(
          isA<ArgumentError>().having(
            (error) => '${error.message}',
            'message',
            'Тестовый аргумент',
          ),
        ),
      );
      await expectLater(
        pool.run<Object?>('test.customError', null),
        throwsA(
          isA<IsolateTaskException>()
              .having(
                (error) => error.remoteType,
                'remoteType',
                contains('_TestCustomFailure'),
              )
              .having(
                (error) => error.message,
                'message',
                contains('Неизвестный сбой'),
              ),
        ),
      );
      await expectLater(
        pool.run<Object?>('no.such.task', null),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('Неизвестная задача пула вычислений'),
          ),
        ),
      );
      // Ошибки обрабатываются в воркере и не ломают его.
      expect(pool.workerCount, 1);
      expect(await pool.run<Object?>('test.echo', 'жив'), 'жив');
      expect(pool.workerCount, 1);
    });

    test('отмена выполняющейся задачи убивает воркер и пул восстанавливается', () async {
      final pool = IsolatePool(
        maxWorkers: 1,
        tasks: <String, IsolateTaskHandler>{
          'test.delayed': _testDelayedEcho,
          'test.echo': _testEcho,
        },
      );
      addTearDown(pool.dispose);
      // Прогреваем воркер, чтобы отмена пришлась на реально выполняемую задачу.
      expect(await pool.run<Object?>('test.echo', 'прогрев'), 'прогрев');
      expect(pool.workerCount, 1);
      expect(pool.idleWorkerCount, 1);

      final token = CancellationToken();
      final future = pool.run<Object?>('test.delayed', <String, Object?>{
        'value': 'долгая',
        'delayMs': 10000,
      }, cancel: token);
      final expectation = expectLater(
        future,
        throwsA(
          isA<CancelledException>().having(
            (error) => error.message,
            'message',
            'Отменено в тесте',
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(pool.activeTaskCount, 1);
      expect(pool.idleWorkerCount, 0);
      token.cancel('Отменено в тесте');
      await expectation;
      expect(pool.activeTaskCount, 0);
      expect(pool.workerCount, 0, reason: 'воркер с задачей должен быть убит');

      // Пул пересоздаёт воркер для следующих задач.
      expect(
        await pool.run<Object?>('test.echo', 'после отмены'),
        'после отмены',
      );
      expect(pool.workerCount, 1);
    });

    test('отмена ожидающей задачи удаляет её из очереди', () async {
      final pool = IsolatePool(
        maxWorkers: 1,
        tasks: <String, IsolateTaskHandler>{
          'test.delayed': _testDelayedEcho,
          'test.echo': _testEcho,
        },
      );
      addTearDown(pool.dispose);
      expect(await pool.run<Object?>('test.echo', 'тёплый'), 'тёплый');

      final token1 = CancellationToken();
      final first = pool.run<Object?>('test.delayed', <String, Object?>{
        'delayMs': 10000,
      }, cancel: token1);
      final firstExpectation = expectLater(
        first,
        throwsA(isA<CancelledException>()),
      );
      final token2 = CancellationToken();
      final second = pool.run<Object?>('test.delayed', <String, Object?>{
        'delayMs': 10000,
      }, cancel: token2);
      final secondExpectation = expectLater(
        second,
        throwsA(
          isA<CancelledException>().having(
            (error) => error.message,
            'message',
            'В очереди',
          ),
        ),
      );
      expect(pool.pendingTaskCount, 1);
      token2.cancel('В очереди');
      await secondExpectation;
      expect(pool.pendingTaskCount, 0);
      expect(pool.activeTaskCount, 1);

      token1.cancel('Готово');
      await firstExpectation;
      await _waitFor(() => pool.activeTaskCount == 0 && pool.workerCount == 0);
      expect(await pool.run<Object?>('test.echo', 123), 123);
    });

    test('dispose прерывает задачи, закрывает порты и идемпотентен', () async {
      final pool = IsolatePool(
        maxWorkers: 1,
        tasks: <String, IsolateTaskHandler>{
          'test.delayed': _testDelayedEcho,
          'test.echo': _testEcho,
        },
      );
      expect(await pool.run<Object?>('test.echo', 'прогрев'), 'прогрев');
      final running = pool.run<Object?>('test.delayed', <String, Object?>{
        'delayMs': 10000,
      });
      final runningExpectation = expectLater(
        running,
        throwsA(
          isA<CancelledException>().having(
            (error) => error.message,
            'message',
            'Пул изолятов остановлен.',
          ),
        ),
      );
      final pending = pool.run<Object?>('test.delayed', <String, Object?>{
        'delayMs': 10000,
      });
      final pendingExpectation = expectLater(
        pending,
        throwsA(
          isA<CancelledException>().having(
            (error) => error.message,
            'message',
            'Пул изолятов остановлен.',
          ),
        ),
      );
      expect(pool.activeTaskCount, 1);
      expect(pool.pendingTaskCount, 1);
      pool.dispose();
      expect(pool.isDisposed, isTrue);
      expect(pool.workerCount, 0);
      await runningExpectation;
      await pendingExpectation;
      pool.dispose();
      await expectLater(
        pool.run<Object?>('test.echo', 1),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'Пул изолятов остановлен.',
          ),
        ),
      );
    });

    test('idleTimeout освобождает простаивающий воркер', () async {
      final pool = IsolatePool(
        maxWorkers: 1,
        idleTimeout: const Duration(milliseconds: 80),
        tasks: <String, IsolateTaskHandler>{'test.echo': _testEcho},
      );
      addTearDown(pool.dispose);
      expect(await pool.run<Object?>('test.echo', 1), 1);
      expect(pool.workerCount, 1);
      await _waitFor(() => pool.workerCount == 0);
      expect(await pool.run<Object?>('test.echo', 2), 2);
      expect(pool.workerCount, 1);
    });

    test('аварийное завершение воркера пересоздаёт его для очереди', () async {
      final pool = IsolatePool(
        maxWorkers: 1,
        tasks: <String, IsolateTaskHandler>{
          'test.echo': _testEcho,
          'test.killSelf': _testKillSelf,
        },
      );
      addTearDown(pool.dispose);
      expect(await pool.run<Object?>('test.echo', 'прогрев'), 'прогрев');
      final crashed = pool.run<Object?>('test.killSelf', null);
      final queued = pool.run<Object?>('test.echo', 'после сбоя');
      final expectation = expectLater(
        crashed,
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('завершился неожиданно'),
          ),
        ),
      );
      await expectation;
      expect(await queued, 'после сбоя');
      expect(pool.workerCount, 1);
      expect(pool.activeTaskCount, 0);
    });

    test('уже отменённый токен не запускает задачу', () async {
      final pool = IsolatePool(
        maxWorkers: 1,
        tasks: <String, IsolateTaskHandler>{'test.echo': _testEcho},
      );
      addTearDown(pool.dispose);
      final token = CancellationToken()..cancel('Отменено заранее');
      await expectLater(
        pool.run<Object?>('test.echo', 1, cancel: token),
        throwsA(
          isA<CancelledException>().having(
            (error) => error.message,
            'message',
            'Отменено заранее',
          ),
        ),
      );
      expect(pool.workerCount, 0);
      final inline = InlineCpuExecutor(
        tasks: <String, IsolateTaskHandler>{'test.echo': _testEcho},
      );
      await expectLater(
        inline.run<Object?>('test.echo', 1, cancel: token),
        throwsA(isA<CancelledException>()),
      );
      expect(await inline.run<Object?>('test.echo', 2), 2);
    });
  });

  group('Задачи пула', () {
    test(
      'structured.convert: pool совпадает с inline, крупные байты и ошибки',
      () async {
        final pool = IsolatePool(maxWorkers: 1);
        addTearDown(pool.dispose);
        const inline = InlineCpuExecutor();
        final rows = List<Map<String, Object?>>.generate(
          4000,
          (index) => <String, Object?>{
            'id': index,
            'name': 'Строка №$index — договор поставки',
            'amount': index * 1.5,
          },
        );
        final sourceBytes = utf8.encode(jsonEncode(rows));
        expect(sourceBytes.length, greaterThan(binaryTransferThreshold));
        final pooled = await OffloadTasks.structuredConvert(
          pool,
          bytes: sourceBytes,
          from: StructuredFormat.json,
          to: StructuredFormat.csv,
          cancel: CancellationToken(),
        );
        final direct = await OffloadTasks.structuredConvert(
          inline,
          bytes: sourceBytes,
          from: StructuredFormat.json,
          to: StructuredFormat.csv,
        );
        expect(pooled, direct);
        expect(pooled.length, greaterThan(binaryTransferThreshold));
        expect(utf8.decode(pooled), contains('Строка №3999'));

        await expectLater(
          OffloadTasks.structuredConvert(
            pool,
            bytes: utf8.encode('{битый json'),
            from: StructuredFormat.json,
            to: StructuredFormat.csv,
          ),
          throwsA(isA<StructuredDataException>()),
        );
        // После ошибки та же задача снова выполняется пулом.
        final ok = await OffloadTasks.structuredConvert(
          pool,
          bytes: utf8.encode('{"ключ":"значение"}'),
          from: StructuredFormat.json,
          to: StructuredFormat.csv,
        );
        expect(utf8.decode(ok), contains('ключ'));
      },
    );

    test('text.diff и pdf.tables возвращают корректные модели', () async {
      final pool = IsolatePool(maxWorkers: 1);
      addTearDown(pool.dispose);
      const before = 'Договор поставки № 42 от 1 января';
      const after = 'Договор поставки № 43 от 2 января';
      final pooled = await OffloadTasks.textDiff(
        pool,
        before: before,
        after: after,
      );
      final direct = TextDiff.compare(before, after);
      expect(pooled.identical, isFalse);
      expect(pooled.addedChars, direct.addedChars);
      expect(pooled.removedChars, direct.removedChars);
      expect(
        pooled.chunks.map((chunk) => chunk.kind.name).toList(),
        direct.chunks.map((chunk) => chunk.kind.name).toList(),
      );
      expect(
        pooled.chunks.map((chunk) => chunk.text).toList(),
        direct.chunks.map((chunk) => chunk.text).toList(),
      );

      final structured = PdfStructuredText(
        pages: <PdfTextPage>[
          PdfTextPage(
            pageIndex: 0,
            width: 595,
            height: 842,
            lines: const <PdfTextLine>[
              PdfTextLine(
                pageIndex: 0,
                text: 'Наименование',
                x: 40,
                y: 100,
                width: 90,
                height: 12,
              ),
              PdfTextLine(
                pageIndex: 0,
                text: 'Сумма',
                x: 300,
                y: 100,
                width: 40,
                height: 12,
              ),
              PdfTextLine(
                pageIndex: 0,
                text: 'Товар',
                x: 40,
                y: 120,
                width: 40,
                height: 12,
              ),
              PdfTextLine(
                pageIndex: 0,
                text: '100',
                x: 300,
                y: 120,
                width: 20,
                height: 12,
              ),
            ],
          ),
        ],
      );
      final tables = await OffloadTasks.pdfTables(pool, structured: structured);
      expect(tables.columnCount, 2);
      expect(tables.rowCount, 2);
      expect(tables.rows.map((row) => row.cells).toList(), <List<String>>[
        <String>['Наименование', 'Сумма'],
        <String>['Товар', '100'],
      ]);
    });

    test('email.parse и books.convert выполняются в изоляте', () async {
      final pool = IsolatePool(maxWorkers: 1);
      addTearDown(pool.dispose);
      const eml =
          'From: Иван <ivan@example.ru>\r\n'
          'To: petr@example.ru\r\n'
          'Subject: Тестовое письмо\r\n'
          'Date: Mon, 01 Dec 2025 10:00:00 +0300\r\n'
          'MIME-Version: 1.0\r\n'
          'Content-Type: text/plain; charset=utf-8\r\n'
          'Content-Transfer-Encoding: 8bit\r\n'
          '\r\n'
          'Привет, это тело письма.';
      final message = await OffloadTasks.emailParse(
        pool,
        bytes: utf8.encode(eml),
        format: 'eml',
      );
      expect(message.subject, 'Тестовое письмо');
      expect(message.from?.email, 'ivan@example.ru');
      expect(message.textBody?.trim(), 'Привет, это тело письма.');

      const fb2 = '''<?xml version="1.0" encoding="UTF-8"?>
<FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0">
  <description><title-info><book-title>Тестовая книга</book-title><lang>ru</lang></title-info></description>
  <body><section><title><p>Глава 1</p></title><p>Текст главы.</p></section></body>
</FictionBook>''';
      final markdown = await OffloadTasks.booksConvert(
        pool,
        bytes: utf8.encode(fb2),
        format: 'fb2',
        sourceName: 'book.fb2',
        target: 'md',
      );
      expect(markdown, contains('Тестовая книга'));
      expect(markdown, contains('Текст главы.'));
    });

    test('image.pdf, image.diff и printLayout работают в изоляте', () async {
      final pool = IsolatePool(maxWorkers: 1);
      addTearDown(pool.dispose);
      final before = img.Image(width: 4, height: 4, numChannels: 3);
      img.fill(before, color: img.ColorRgb8(255, 255, 255));
      final after = before.clone();
      after.setPixelRgb(0, 0, 0, 0, 0);
      final beforePng = Uint8List.fromList(img.encodePng(before));
      final afterPng = Uint8List.fromList(img.encodePng(after));

      final diff = await OffloadTasks.imageDiff(
        pool,
        beforePng: beforePng,
        afterPng: afterPng,
      );
      expect(diff.totalPixels, 16);
      expect(diff.removedPixels, 0);
      expect(diff.addedPixels, 1);
      expect(diff.pngBytes.sublist(0, 4), <int>[0x89, 0x50, 0x4E, 0x47]);

      final pdf = await OffloadTasks.imagePdf(
        pool,
        imageBytes: beforePng,
        title: 'Тест',
      );
      expect(String.fromCharCodes(pdf.sublist(0, 5)), '%PDF-');

      final sheets = await OffloadTasks.printLayoutNUp(
        pool,
        pagePngs: <Uint8List>[beforePng, beforePng],
        perSheet: 2,
        dpi: 36,
      );
      expect(sheets, hasLength(1));
      expect(sheets.single.sublist(0, 4), <int>[0x89, 0x50, 0x4E, 0x47]);

      final sides = await OffloadTasks.printLayoutBooklet(
        pool,
        pagePngs: <Uint8List?>[beforePng, beforePng, null, null],
        dpi: 36,
      );
      expect(sides, hasLength(2));
      for (final side in sides) {
        expect(side.sublist(0, 4), <int>[0x89, 0x50, 0x4E, 0x47]);
      }
    });
  });
}
