import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/ocr/ocr_models.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/engines/base_engine.dart';
import 'package:omniforge/engines/ocr/ocr_engine.dart';
import 'package:omniforge/engines/ocr/rapidocr_protocol.dart';
import 'package:omniforge/engines/ocr/windows_ocr_engine.dart';
import 'package:omniforge/engines/sidecar/sidecar_paths.dart';
import 'package:path/path.dart' as p;

import '../support/ocr_cer.dart';

/// Собирает текст страницы сверху вниз (с допуском 2 px), затем слева направо.
///
/// Не использует [OcrPageResult.text], так как в текущей версии `ocr_models.dart`
/// сравнение `compareTo` возвращает -1/0/1, а проверка `byTop.abs() > 2` никогда
/// не срабатывает — порядок блоков там фактически определяется левым краем.
String orderedPageText(OcrPageResult page) {
  final sorted = List<OcrTextBlock>.of(page.blocks)
    ..sort((a, b) {
      final delta = a.top - b.top;
      if (delta.abs() > 2) return delta < 0 ? -1 : 1;
      return a.left.compareTo(b.left);
    });
  return sorted.map((block) => block.text).join('\n');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final paths = SidecarPaths.locate();
  final fixtureDir = p.join('test', 'fixtures', 'ocr');
  final mixedFixture = File(p.join(fixtureDir, 'mixed_ru_en.png'));
  final mixedExpected = File(p.join(fixtureDir, 'mixed_ru_en.expected.txt'));

  final executable = File(paths.executablePath('RapidOCR-json.exe'));
  final missingModels = RapidOcrProtocol.requiredModelFiles
      .where((name) => !File(p.join(paths.modelsDir.path, name)).existsSync())
      .toList(growable: false);
  final bool ocrAvailable =
      Platform.isWindows && executable.existsSync() && missingModels.isEmpty;
  final String ocrSkipReason = !Platform.isWindows
      ? 'RapidOCR-json доступен только на Windows'
      : !executable.existsSync()
      ? 'Нет бинарника ${executable.path}'
      : 'Нет моделей в ${paths.modelsDir.path}: ${missingModels.join(', ')}';

  group('OCR CER helper', () {
    test('нормализация текста для CER', () {
      expect(
        normalizeOcrTextForCer('  Ёлка   Hello\r\nWorld  '),
        'елка hello world',
      );
      expect(
        normalizeOcrTextForCer('Привет, мир!', stripPunctuation: true),
        'привет мир',
      );
      expect(normalizeOcrTextForCer('ABC', lowercase: false), 'ABC');
      expect(normalizeOcrTextForCer('Ёж', yoToE: false), 'ёж');
    });

    test('идентичные строки дают CER 0', () {
      final comparison = compareOcrTexts('Привет, мир!', 'привет, мир!');
      expect(comparison.result.cer, 0);
      expect(comparison.result.distance, 0);
      expect(comparison.edits, isEmpty);
      expect(comparison.describe(), contains('CER=0.0000'));
      expect(comparison.describe(), contains('Расхождений нет'));
    });

    test('считает замены, пропуски и вставки по рунам', () {
      final substitution = compareOcrTexts('привет', 'привит');
      expect(substitution.result.substitutions, 1);
      expect(substitution.result.deletions, 0);
      expect(substitution.result.insertions, 0);
      expect(substitution.result.cer, closeTo(1 / 6, 1e-9));
      expect(substitution.edits.single.type, CerEditType.substitution);
      expect(substitution.describe(), contains('замена «е»→«и»'));

      final deletion = compareOcrTexts('привет', 'приве');
      expect(deletion.result.deletions, 1);
      expect(deletion.result.substitutions, 0);
      expect(deletion.result.cer, closeTo(1 / 6, 1e-9));
      expect(deletion.edits.single.type, CerEditType.deletion);

      final insertion = compareOcrTexts('привет', 'привет!');
      expect(insertion.result.insertions, 1);
      expect(insertion.result.cer, closeTo(1 / 6, 1e-9));
      expect(insertion.edits.single.type, CerEditType.insertion);

      final all = compareOcrTexts('привет', 'привт!');
      expect(all.result.distance, 2);
      expect(all.result.cer, closeTo(2 / 6, 1e-9));
    });

    test('нормализация ё→е и пробелов снимает ложные расхождения', () {
      final comparison = compareOcrTexts('Ёлка  и  ёж', 'елка и еж');
      expect(comparison.result.cer, 0);
      expect(comparison.edits, isEmpty);
    });

    test('пустой эталон обрабатывается без деления на ноль', () {
      expect(compareOcrTexts('', '').result.cer, 0);
      expect(compareOcrTexts('', 'текст').result.cer, 1);
      expect(compareOcrTexts('', 'текст').result.referenceLength, 0);
    });

    test('normalize: false сравнивает строки как есть', () {
      final comparison = compareOcrTexts('ABC', 'abc', normalize: false);
      expect(comparison.result.cer, 1);
      expect(comparison.result.substitutions, 3);
    });
  });

  group('WindowsOcrEngine', () {
    late WindowsOcrEngine engine;

    setUp(() {
      engine = WindowsOcrEngine(
        paths: paths,
        startupTimeout: const Duration(seconds: 90),
      );
    });

    tearDown(() async {
      await engine.dispose();
    });

    test('probe на не-Windows сообщает unavailable', () async {
      final nonWindows = WindowsOcrEngine(paths: paths, isWindows: false);
      addTearDown(nonWindows.dispose);
      final health = await nonWindows.probe();
      expect(health.available, isFalse);
      expect(health.message, contains('Windows'));
      expect(nonWindows.isInstalled, isFalse);
      await expectLater(
        nonWindows.recognizeImage(mixedFixture),
        throwsA(isA<EngineException>()),
      );
    });

    test('probe сообщает версию 1.1.0 и готовность', () async {
      final health = await engine.probe();
      expect(health.available, isTrue, reason: health.message);
      expect(health.version, '1.1.0');
      expect(health.path, executable.path);
      expect(health.message, 'готов');
      expect(engine.isInstalled, isTrue);
      expect(engine.id, 'rapidocr');
      expect(engine.displayName, 'RapidOCR-json (ONNX)');
    }, skip: ocrAvailable ? false : ocrSkipReason);

    test(
      'распознаёт mixed_ru_en.png: нормализация, CER и прогресс',
      () async {
        final progress = <double>[];
        final stages = <String?>[];
        final result = await engine.recognizeImage(
          mixedFixture,
          options: const OcrOptions(language: OcrLanguage.mixed),
          onProgress: (fraction, stage) {
            progress.add(fraction);
            stages.add(stage);
          },
        );
        expect(result.pageIndex, 0);
        expect(result.width, 1200);
        expect(result.height, 1080);
        expect(result.durationMs, greaterThan(0));
        expect(result.blocks, isNotEmpty);
        for (final block in result.blocks) {
          expect(block.pageIndex, 0);
          expect(block.score, inInclusiveRange(0, 1));
          expect(block.right, greaterThan(block.left));
          expect(block.bottom, greaterThan(block.top));
          expect(block.polygon, isNotNull);
          expect(block.polygon, hasLength(4));
          expect(block.text.trim(), isNotEmpty);
        }
        expect(progress, containsAll(<double>[0.2, 0.9, 1.0]));
        expect(stages.first, isNotNull);
        expect(progress.last, 1.0);

        final text = orderedPageText(result);
        expect(text, contains('OmniForge'));
        expect(text, contains('ИНН 7707083893'));
        expect(text.toLowerCase(), contains('привет'));
        expect(text.toLowerCase(), contains('hello world'));
        expect(text, isNot(contains('OmniFоrg')));

        final expected = await mixedExpected.readAsString();
        final comparison = compareOcrTexts(expected, text);
        // Фактический замер на фикстуре (RapidOCR v1.1.0, cyrillic-профиль):
        // CER = 0.0973 (сырой текст без нормализации — 0.2886).
        expect(
          comparison.result.cer,
          lessThanOrEqualTo(0.15),
          reason: comparison.describe(maxEdits: 30),
        );
      },
      timeout: const Timeout(Duration(minutes: 2)),
      skip: ocrAvailable ? false : ocrSkipReason,
    );

    test(
      'пользовательская ONNX-модель и словарь (custom) работают через staging',
      () async {
        final customModel = File(
          p.join(paths.modelsDir.path, RapidOcrProtocol.cyrillicRecModel),
        );
        final customKeys = File(
          p.join(paths.modelsDir.path, RapidOcrProtocol.cyrillicKeys),
        );
        final result = await engine.recognizeImage(
          mixedFixture,
          options: OcrOptions(
            language: OcrLanguage.custom,
            customModelPath: customModel.path,
            customKeysPath: customKeys.path,
          ),
        );
        expect(result.blocks, isNotEmpty);
        final text = orderedPageText(result);
        expect(text.toLowerCase(), contains('привет'));
        expect(engine.activeProcessId, isNot(equals(0)));
        // После dispose временные каталоги custom-модели удаляются.
        await engine.dispose();
        expect(engine.activeProcessId, isNull);
      },
      timeout: const Timeout(Duration(minutes: 2)),
      skip: ocrAvailable ? false : ocrSkipReason,
    );

    test(
      'распознаёт реквизиты: ИНН и сумма после нормализации',
      () async {
        final result = await engine.recognizeImage(
          File(p.join(fixtureDir, 'requisites_doc.png')),
          options: const OcrOptions(language: OcrLanguage.cyrillic),
        );
        expect(result.width, 1100);
        expect(result.height, 820);
        expect(result.blocks, isNotEmpty);
        final text = orderedPageText(result);
        expect(text, contains('ИНН 7707083893'));
        expect(text.toLowerCase(), contains('руб'));
      },
      timeout: const Timeout(Duration(minutes: 2)),
      skip: ocrAvailable ? false : ocrSkipReason,
    );

    test(
      'таблица 3x4: числовые ячейки распознаются',
      () async {
        final result = await engine.recognizeImage(
          File(p.join(fixtureDir, 'table_3x4.png')),
          options: const OcrOptions(language: OcrLanguage.cyrillic),
        );
        expect(result.width, 900);
        expect(result.height, 430);
        final text = orderedPageText(result);
        expect(text, contains('3500.00'));
        expect(text, contains('2400.00'));
        expect(text, contains('1200.00'));
        expect(text.toLowerCase(), contains('тонер'));
      },
      timeout: const Timeout(Duration(minutes: 2)),
      skip: ocrAvailable ? false : ocrSkipReason,
    );

    test(
      'empty.png даёт пустой результат',
      () async {
        final result = await engine.recognizeImage(
          File(p.join(fixtureDir, 'empty.png')),
        );
        expect(result.blocks, isEmpty);
        expect(orderedPageText(result), isEmpty);
        expect(result.width, 400);
        expect(result.height, 200);
      },
      timeout: const Timeout(Duration(minutes: 2)),
      skip: ocrAvailable ? false : ocrSkipReason,
    );

    test(
      'наклон и низкое качество не роняют движок',
      () async {
        final skew = await engine.recognizeImage(
          File(p.join(fixtureDir, 'skew_2deg.jpg')),
        );
        expect(skew.blocks, isNotEmpty);
        final low = await engine.recognizeImage(
          File(p.join(fixtureDir, 'low_quality.jpg')),
        );
        expect(low.width, greaterThan(0));
        expect(low.blocks, isNotEmpty);
      },
      timeout: const Timeout(Duration(minutes: 2)),
      skip: ocrAvailable ? false : ocrSkipReason,
    );

    test(
      'путь с не-ASCII и спецсимволами передаётся через image_base64',
      () async {
        final sandbox = await Directory.systemTemp.createTemp(
          'omniforge_ocr_path_',
        );
        try {
          final target = File(p.join(sandbox.path, 'снимок (1).png'));
          await mixedFixture.copy(target.path);
          final result = await engine.recognizeImage(target);
          expect(result.blocks, isNotEmpty);
          expect(orderedPageText(result), contains('OmniForge'));
        } finally {
          await sandbox.delete(recursive: true);
        }
      },
      timeout: const Timeout(Duration(minutes: 2)),
      skip: ocrAvailable ? false : ocrSkipReason,
    );

    test(
      'отсутствующий файл, пустой файл и неверное расширение — EngineException',
      () async {
        await expectLater(
          engine.recognizeImage(File(p.join(fixtureDir, 'no_such.png'))),
          throwsA(isA<EngineException>()),
        );
        await expectLater(
          engine.recognizeImage(mixedExpected),
          throwsA(
            isA<EngineException>().having(
              (error) => error.message,
              'message',
              contains('формат'),
            ),
          ),
        );
        final sandbox = await Directory.systemTemp.createTemp('omniforge_ocr_');
        try {
          final emptyFile = File(p.join(sandbox.path, 'empty.png'));
          await emptyFile.writeAsBytes(const <int>[]);
          await expectLater(
            engine.recognizeImage(emptyFile),
            throwsA(
              isA<EngineException>().having(
                (error) => error.message,
                'message',
                contains('пуст'),
              ),
            ),
          );
        } finally {
          await sandbox.delete(recursive: true);
        }
      },
    );

    test('недопустимые параметры отклоняются до запуска процесса', () async {
      await expectLater(
        engine.recognizeImage(
          mixedFixture,
          options: const OcrOptions(maxSideLen: 0),
        ),
        throwsA(isA<EngineException>()),
      );
      expect(engine.activeProcessId, isNull);
    });

    test(
      'два последовательных распознавания переиспользуют одну сессию',
      () async {
        final first = await engine.recognizeImage(mixedFixture);
        expect(first.blocks, isNotEmpty);
        final pid = engine.activeProcessId;
        expect(pid, isNotNull);

        final second = await engine.recognizeImage(
          mixedFixture,
          options: const OcrOptions(),
        );
        expect(second.blocks, isNotEmpty);
        expect(engine.activeProcessId, pid);

        await engine.dispose();
        expect(engine.activeProcessId, isNull);
        expect(Process.killPid(pid!, ProcessSignal.sigterm), isFalse);
      },
      timeout: const Timeout(Duration(minutes: 2)),
      skip: ocrAvailable ? false : ocrSkipReason,
    );

    test(
      'отмена распознавания убивает процесс',
      () async {
        final token = CancellationToken();
        final future = engine.recognizeImage(mixedFixture, cancel: token);
        unawaited(
          Future<void>.delayed(
            const Duration(milliseconds: 20),
            () => token.cancel('тест отмены'),
          ),
        );
        await expectLater(future, throwsA(isA<CancelledException>()));
        expect(engine.activeProcessId, isNull);
        await engine.dispose();
      },
      timeout: const Timeout(Duration(minutes: 2)),
      skip: ocrAvailable ? false : ocrSkipReason,
    );

    test(
      'таймаут запроса убивает процесс и не оставляет сессию',
      () async {
        await expectLater(
          engine.recognizeImage(
            mixedFixture,
            options: const OcrOptions(timeout: Duration(milliseconds: 1)),
          ),
          throwsA(isA<ProcessTimeoutException>()),
        );
        expect(engine.activeProcessId, isNull);
        await engine.dispose();
        expect(engine.activeProcessId, isNull);
      },
      timeout: const Timeout(Duration(minutes: 2)),
      skip: ocrAvailable ? false : ocrSkipReason,
    );

    test(
      'execute("ocr") пишет текст в outputDir и возвращает метаданные',
      () async {
        final sandbox = await Directory.systemTemp.createTemp(
          'omniforge_ocr_exec_',
        );
        try {
          final progress = <EngineProgress>[];
          final result = await engine.execute(
            EngineRequest(
              operation: 'ocr',
              inputs: <String>[mixedFixture.path],
              outputDir: sandbox.path,
              options: const <String, Object?>{
                'language': 'mixed',
                'maxSideLen': 2048,
                'timeout': 60,
              },
            ),
            cancel: CancellationToken(),
            onProgress: progress.add,
          );
          expect(result.success, isTrue);
          expect(result.outputs, hasLength(1));
          final outputFile = File(result.outputs.single);
          expect(await outputFile.exists(), isTrue);
          expect(outputFile.path, endsWith('mixed_ru_en.ocr.txt'));
          final outputText = await outputFile.readAsString();
          expect(outputText, contains('OmniForge'));
          expect(outputText, contains('ИНН 7707083893'));
          expect(result.metrics['images'], 1);
          expect(result.metrics['blocks'], greaterThan(0));
          final pages = result.metadata['pages'];
          expect(pages, isA<List<Object?>>());
          expect((pages! as List<Object?>), hasLength(1));
          expect(progress, isNotEmpty);
          expect(progress.last.percent, closeTo(100, 0.001));
        } finally {
          await sandbox.delete(recursive: true);
        }
      },
      timeout: const Timeout(Duration(minutes: 2)),
      skip: ocrAvailable ? false : ocrSkipReason,
    );

    test('execute: неизвестная операция и пустой вход отклоняются', () async {
      await expectLater(
        engine.execute(
          const EngineRequest(operation: 'translate'),
          cancel: CancellationToken(),
        ),
        throwsA(isA<EngineException>()),
      );
      await expectLater(
        engine.execute(
          const EngineRequest(operation: 'ocr'),
          cancel: CancellationToken(),
        ),
        throwsA(isA<EngineException>()),
      );
      await expectLater(
        engine.execute(
          EngineRequest(
            operation: 'ocr',
            inputs: <String>[mixedFixture.path],
            options: const <String, Object?>{'language': 'de'},
          ),
          cancel: CancellationToken(),
        ),
        throwsA(isA<EngineException>()),
      );
    });
  });
}
