import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/core/process/process_runner.dart';
import 'package:omniforge/engines/sidecar/ffmpeg_progress.dart';

void main() {
  const runner = ProcessRunner();
  final bool isWindows = Platform.isWindows;

  ProcessRequest shell(
    String script, {
    Duration timeout = const Duration(seconds: 20),
    ProgressParser? parser,
  }) {
    if (isWindows) {
      return ProcessRequest(
        executable: 'cmd',
        arguments: <String>['/c', script],
        timeout: timeout,
        progressParser: parser,
      );
    }
    return ProcessRequest(
      executable: '/bin/sh',
      arguments: <String>['-c', script],
      timeout: timeout,
      progressParser: parser,
    );
  }

  group('ProcessRunner', () {
    test('выполняет процесс и собирает stdout/stderr', () async {
      final result = await runner.run(
        shell('echo out-line & echo err-line 1>&2'),
      );
      expect(result.exitCode, 0);
      expect(result.success, isTrue);
      expect(result.stdout, contains('out-line'));
      expect(result.stderr, contains('err-line'));
      expect(result.duration, isNot(Duration.zero));
    });

    test('возвращает ненулевой код выхода без исключения', () async {
      final result = await runner.run(shell('exit 7'));
      expect(result.exitCode, 7);
      expect(result.success, isFalse);
    });

    test('транслирует прогресс через Stream<double> в реальном времени', () async {
      final script = isWindows
          ? 'for %i in (1 2 3) do @echo time=00:00:0%i.00'
          : 'echo time=00:00:01.00; echo time=00:00:02.00; echo time=00:00:03.00';
      final execution = await runner.start(
        shell(
          script,
          parser: FfmpegProgressParser(duration: const Duration(seconds: 4))
              .parse,
        ),
      );
      final events = <double>[];
      final sub = execution.progress.listen(events.add);
      final result = await execution.result;
      await sub.cancel();
      await Future<void>.delayed(Duration.zero);
      expect(result.exitCode, 0);
      expect(events, hasLength(3));
      expect(events[0], closeTo(25, 0.01));
      expect(events[1], closeTo(50, 0.01));
      expect(events[2], closeTo(75, 0.01));
    });

    test('отмена по CancellationToken убивает процесс и возвращает CancelledException', () async {
      final token = CancellationToken();
      final longScript = isWindows ? 'ping -n 30 127.0.0.1 >nul' : 'sleep 30';
      final stopwatch = Stopwatch()..start();
      final execution = await runner.start(shell(longScript), cancel: token);
      final resultFuture = execution.result;
      Future<void>.delayed(
        const Duration(milliseconds: 400),
        () => token.cancel('тест отмены'),
      );
      await expectLater(resultFuture, throwsA(isA<CancelledException>()));
      stopwatch.stop();
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 10)));
      // Процесс действительно завершён: повторный сигнал невозможен.
      expect(Process.killPid(execution.pid, ProcessSignal.sigterm), isFalse);
    });

    test('отмена через execution.cancel() завершает процесс', () async {
      final longScript = isWindows ? 'ping -n 30 127.0.0.1 >nul' : 'sleep 30';
      final execution = await runner.start(shell(longScript));
      final expectation = expectLater(
        execution.result,
        throwsA(isA<CancelledException>()),
      );
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await execution.cancel();
      await expectation;
    });

    test(
      'таймаут завершает процесс и возвращает ProcessTimeoutException',
      () async {
        final longScript = isWindows ? 'ping -n 30 127.0.0.1 >nul' : 'sleep 30';
        await expectLater(
          runner.run(
            shell(longScript, timeout: const Duration(milliseconds: 500)),
          ),
          throwsA(isA<ProcessTimeoutException>()),
        );
      },
    );

    test('уже отменённый токен не запускает процесс', () async {
      final token = CancellationToken()..cancel('заранее');
      await expectLater(
        runner.run(shell('echo never'), cancel: token),
        throwsA(isA<CancelledException>()),
      );
    });

    test('несуществующий исполняемый файл даёт EngineException', () async {
      await expectLater(
        runner.run(
          const ProcessRequest(executable: 'omniforge_no_such_binary_xyz'),
        ),
        throwsA(isA<EngineException>()),
      );
    });

    test('не блокируется большим объёмом вывода в stdout и stderr', () async {
      final script = isWindows
          ? 'for /L %i in (1,1,400) do @(echo stdout-line-%i-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx & echo stderr-line-%i-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx 1>&2)'
          : 'i=1; while [ \$i -le 400 ]; do echo "stdout-line-\$i-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"; echo "stderr-line-\$i-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx" >&2; i=\$((i+1)); done';
      final result = await runner.run(shell(script));
      expect(result.exitCode, 0);
      expect(result.stdout, contains('stdout-line-400'));
      expect(result.stderr, contains('stderr-line-400'));
    });

    test('вызывает onLine для строк вывода', () async {
      final lines = <String>[];
      final result = await runner.run(
        ProcessRequest(
          executable: isWindows ? 'cmd' : '/bin/sh',
          arguments: isWindows
              ? <String>['/c', 'echo alpha & echo beta']
              : <String>['-c', 'echo alpha; echo beta'],
          onLine: (stream, line) {
            if (line.trim().isNotEmpty) lines.add('$stream:${line.trim()}');
          },
        ),
      );
      expect(result.exitCode, 0);
      expect(lines, containsAll(<String>['stdout:alpha', 'stdout:beta']));
    });
  });

  group('ProcessRunner session', () {
    ProcessSessionRequest echoServer() {
      if (isWindows) {
        return const ProcessSessionRequest(
          executable: 'cmd',
          arguments: <String>[
            '/v:on',
            '/c',
            'chcp 65001>nul & echo ready& for /L %i in (1,1,50) do @(set /p x= & echo got:!x!)',
          ],
        );
      }
      return const ProcessSessionRequest(
        executable: '/bin/sh',
        arguments: <String>[
          '-c',
          'echo ready; while IFS= read -r line; do printf "got:%s\\n" "\$line"; done',
        ],
      );
    }

    ProcessSessionRequest quickExit(int code) {
      if (isWindows) {
        return ProcessSessionRequest(
          executable: 'cmd',
          arguments: <String>['/c', 'echo ready & exit $code'],
        );
      }
      return ProcessSessionRequest(
        executable: '/bin/sh',
        arguments: <String>['-c', 'echo ready; exit $code'],
      );
    }

    test(
      'читает строки, отвечает на запросы и переиспользует процесс',
      () async {
        final session = await runner.openSession(echoServer());
        addTearDown(session.close);
        final ready = await session.waitForStdoutLine(
          (line) => line.trim() == 'ready',
          timeout: const Duration(seconds: 20),
          description: 'стартовой строки ready',
        );
        expect(ready.trim(), 'ready');
        expect(session.isRunning, isTrue);

        await session.writeLine('ping');
        final first = await session.waitForStdoutLine(
          (line) => line.trim().startsWith('got:'),
          timeout: const Duration(seconds: 10),
          description: 'ответа на ping',
        );
        expect(first.trim(), 'got:ping');

        await session.writeLine('привет');
        final second = await session.waitForStdoutLine(
          (line) => line.trim().startsWith('got:'),
          timeout: const Duration(seconds: 10),
          description: 'ответа на привет',
        );
        expect(second.trim(), 'got:привет');
        expect(session.recentStdout, contains('got:ping'));

        await session.close();
        expect(session.isRunning, isFalse);
        expect(session.isClosed, isTrue);
        expect(Process.killPid(session.pid, ProcessSignal.sigterm), isFalse);
      },
    );

    test('таймаут ожидания строки убивает процесс', () async {
      final session = await runner.openSession(echoServer());
      await session.waitForStdoutLine(
        (line) => line.trim() == 'ready',
        timeout: const Duration(seconds: 20),
      );
      final pid = session.pid;
      await expectLater(
        session.waitForStdoutLine(
          (line) => line.contains('never-arrives'),
          timeout: const Duration(milliseconds: 300),
          description: 'тестового ответа',
        ),
        throwsA(isA<ProcessTimeoutException>()),
      );
      await session.exitCode;
      expect(session.isRunning, isFalse);
      expect(Process.killPid(pid, ProcessSignal.sigterm), isFalse);
      await session.close();
    });

    test('отмена через CancellationToken завершает сессию', () async {
      final token = CancellationToken();
      final session = await runner.openSession(echoServer(), cancel: token);
      await session.waitForStdoutLine(
        (line) => line.trim() == 'ready',
        timeout: const Duration(seconds: 20),
      );
      final pid = session.pid;
      final waiter = session.waitForStdoutLine(
        (line) => line.contains('never-arrives'),
        timeout: const Duration(seconds: 20),
        cancel: token,
      );
      unawaited(
        Future<void>.delayed(
          const Duration(milliseconds: 100),
          () => token.cancel('тест отмены сессии'),
        ),
      );
      await expectLater(waiter, throwsA(isA<CancelledException>()));
      await session.exitCode;
      expect(Process.killPid(pid, ProcessSignal.sigterm), isFalse);
      await session.close();
    });

    test('неожиданное завершение процесса даёт EngineException', () async {
      final session = await runner.openSession(quickExit(3));
      addTearDown(session.close);
      final ready = await session.waitForStdoutLine(
        (line) => line.trim() == 'ready',
        timeout: const Duration(seconds: 20),
      );
      expect(ready.trim(), 'ready');
      expect(await session.exitCode, 3);
      await expectLater(
        session.waitForStdoutLine(
          (line) => line.contains('never'),
          timeout: const Duration(seconds: 5),
        ),
        throwsA(
          isA<EngineException>().having((e) => e.exitCode, 'exitCode', 3),
        ),
      );
    });

    test('запись в stdin после закрытия даёт EngineException', () async {
      final session = await runner.openSession(echoServer());
      await session.waitForStdoutLine(
        (line) => line.trim() == 'ready',
        timeout: const Duration(seconds: 20),
      );
      await session.close();
      await expectLater(
        session.writeLine('late'),
        throwsA(isA<EngineException>()),
      );
    });

    test('уже отменённый токен не запускает сессию', () async {
      final token = CancellationToken()..cancel('заранее');
      await expectLater(
        runner.openSession(echoServer(), cancel: token),
        throwsA(isA<CancelledException>()),
      );
    });
  });

  group('FfmpegProgressParser', () {
    test('парсит time=... в проценты', () {
      final parser = FfmpegProgressParser(
        duration: const Duration(seconds: 100),
      );
      expect(
        parser.parse(
          'frame= 10 fps=0.0 q=28.0 size= 1kB time=00:00:50.00 bitrate=1.0kbits/s',
        ),
        closeTo(50, 0.001),
      );
      expect(parser.parse('time=00:01:40.00'), closeTo(100, 0.001));
      expect(parser.parse('time=-00:00:01.00'), isNull);
      expect(parser.parse('no time here'), isNull);
    });

    test('нулевая длительность не даёт деления на ноль', () {
      final parser = FfmpegProgressParser(duration: Duration.zero);
      expect(parser.parse('time=00:00:10.00'), isNull);
    });

    test('извлекает Duration из вывода ffprobe/ffmpeg', () {
      expect(
        FfmpegProgressParser.parseDuration(
          '  Duration: 00:01:23.45, start: 0.000000, bitrate: 1234 kb/s',
        ),
        const Duration(minutes: 1, seconds: 23, milliseconds: 450),
      );
      expect(FfmpegProgressParser.parseDuration('no duration'), isNull);
    });
  });

  group('ProcessRunner stdoutFile', () {
    test('бинарный/текстовый stdout пишется в файл, stdout пуст', () async {
      final dir = await Directory.systemTemp.createTemp('of_proc_file_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final out = File('${dir.path}${Platform.pathSeparator}stdout.bin');
      final base = shell('echo file-line & echo err-line 1>&2');
      final result = await runner.run(
        ProcessRequest(
          executable: base.executable,
          arguments: base.arguments,
          timeout: base.timeout,
          stdoutFile: out,
        ),
      );
      expect(result.exitCode, 0);
      expect(result.stdout, isEmpty);
      expect(result.stderr, contains('err-line'));
      expect(await out.readAsString(), contains('file-line'));
    });

    test('превышение лимита stdoutFile завершает процесс ошибкой', () async {
      final dir = await Directory.systemTemp.createTemp('of_proc_limit_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final out = File('${dir.path}${Platform.pathSeparator}stdout.bin');
      final script = isWindows
          ? 'for /L %i in (1,1,500) do @echo 0123456789012345678901234567890123456789'
          : 'i=0; while [ \$i -lt 500 ]; do echo 0123456789012345678901234567890123456789; i=\$((i+1)); done';
      final base = shell(script);
      await expectLater(
        runner.run(
          ProcessRequest(
            executable: base.executable,
            arguments: base.arguments,
            timeout: base.timeout,
            stdoutFile: out,
            maxStdoutFileBytes: 256,
          ),
        ),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('лимит'),
          ),
        ),
      );
    });
  });
}
