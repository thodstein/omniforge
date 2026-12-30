import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/l10n/app_localizations.dart';
import 'package:omniforge/features/media_tools/media_tools_screen.dart';
import 'package:path/path.dart' as p;

import 'stage5_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Медиа: режимы, пустое состояние и конвертация по общим целям', (
    tester,
  ) async {
    stage5SetSurface(tester, const Size(430, 2200));
    final h = (await tester.runAsync(() async {
      final harness = await Stage5Harness.create();
      await harness.writeFile('clip.mp4');
      await harness.writeFile('track.wav');
      return harness;
    }))!;
    final video = p.join(h.sandbox.path, 'clip.mp4');
    final audio = p.join(h.sandbox.path, 'track.wav');

    await tester.pumpWidget(h.app(const MediaToolsScreen()));
    await stage5PumpAsync(tester);
    expect(find.text('Файлы не выбраны'), findsOneWidget);
    expect(
      find.text('Добавьте медиафайлы — появятся общие целевые форматы'),
      findsOneWidget,
    );
    expect(stage5FilledButton(tester, 'Конвертировать').onPressed, isNull);

    await tester.pumpWidget(
      h.app(
        MediaToolsScreen(
          key: UniqueKey(),
          initialFiles: <String>[video, audio],
        ),
      ),
    );
    await stage5PumpAsync(tester);

    expect(find.text('Медиа'), findsNWidgets(2));
    expect(find.text('Выбрано файлов: 2'), findsOneWidget);
    expect(find.text('clip.mp4'), findsOneWidget);
    expect(find.text('track.wav'), findsOneWidget);
    for (final label in <String>[
      'Конвертация',
      'Извлечение аудио',
      'Обрезка',
      'Громкость',
      'Сжатие до размера',
      'Кадры',
      'Обложка',
      'Расшифровка',
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    expect(stage5Dropdown('Целевой формат'), findsOneWidget);
    expect(stage5FilledButton(tester, 'Конвертировать').onPressed, isNotNull);

    await stage5SelectDropdown(tester, 'Целевой формат', 'MP3');
    await stage5Tap(tester, find.text('Конвертировать'));
    await stage5WaitForEnqueued(tester, h, 2);
    await stage5WaitForText(tester, 'Заданий добавлено в очередь: 2');
    for (final job in h.enqueued) {
      expect(job.kind, 'convert.file');
      expect(job.input['targetFormat'], 'mp3');
      expect(job.input.containsKey('outputDir'), isFalse);
    }
    expect(h.enqueued.map((job) => job.input['source']).toSet(), <Object?>{
      video,
      audio,
    });
    await h.dispose(tester);
  });

  testWidgets('Медиа: извлечение аудио, обрезка и валидация времени', (
    tester,
  ) async {
    stage5SetSurface(tester, const Size(800, 2000));
    final h = (await tester.runAsync(() async {
      final harness = await Stage5Harness.create();
      await harness.writeFile('clip.mp4');
      return harness;
    }))!;
    final video = p.join(h.sandbox.path, 'clip.mp4');

    await tester.pumpWidget(
      h.app(MediaToolsScreen(initialFiles: <String>[video])),
    );
    await stage5PumpAsync(tester);

    await stage5TapText(tester, 'Извлечение аудио');
    expect(stage5Dropdown('Формат аудио'), findsOneWidget);
    expect(find.text('Копировать аудиопоток без пережатия'), findsOneWidget);
    await stage5EnterText(
      tester,
      'Битрейт аудио, кбит/с (необязательно)',
      '128',
    );
    await stage5Tap(tester, find.text('Извлечь аудио'));
    await stage5WaitForEnqueued(tester, h, 1);
    final extract = h.enqueued.single;
    expect(extract.kind, 'media.extractAudio');
    expect(extract.input['source'], video);
    expect(extract.input['targetFormat'], 'mp3');
    expect(extract.input['bitrateKbps'], 128);
    expect(extract.input['copy'], isFalse);
    await stage5DismissSnackBar(tester);

    await stage5TapText(tester, 'Обрезка');
    await stage5EnterText(tester, 'Начало (HH:MM:SS или секунды)', '00:00:10');
    await stage5EnterText(
      tester,
      'Конец (HH:MM:SS или секунды, необязательно)',
      '5',
    );
    await stage5Tap(tester, find.text('Обрезать'));
    await stage5WaitForText(tester, 'Конец должен быть больше начала');
    expect(h.enqueued, hasLength(1));
    await stage5DismissSnackBar(tester);

    await stage5EnterText(
      tester,
      'Конец (HH:MM:SS или секунды, необязательно)',
      'abc',
    );
    await stage5Tap(tester, find.text('Обрезать'));
    await stage5WaitForText(tester, 'Некорректное время «abc»');
    expect(h.enqueued, hasLength(1));
    await stage5DismissSnackBar(tester);

    await stage5EnterText(
      tester,
      'Конец (HH:MM:SS или секунды, необязательно)',
      '00:00:25',
    );
    await stage5Tap(tester, find.text('Обрезать'));
    await stage5WaitForEnqueued(tester, h, 2);
    final trim = h.enqueued.last;
    expect(trim.kind, 'media.trim');
    expect(trim.input['source'], video);
    expect(trim.input['startSeconds'], 10);
    expect(trim.input['endSeconds'], 25);
    expect(trim.input['streamCopy'], isTrue);
    await h.dispose(tester);
  });

  testWidgets('Медиа: нормализация громкости и сжатие до размера', (
    tester,
  ) async {
    stage5SetSurface(tester, const Size(800, 2000));
    final h = (await tester.runAsync(() async {
      final harness = await Stage5Harness.create();
      await harness.writeFile('voice.mp3');
      return harness;
    }))!;
    final audio = p.join(h.sandbox.path, 'voice.mp3');

    await tester.pumpWidget(
      h.app(MediaToolsScreen(initialFiles: <String>[audio])),
    );
    await stage5PumpAsync(tester);

    await stage5TapText(tester, 'Громкость');
    expect(stage5Field('Целевая громкость, LUFS'), findsOneWidget);
    expect(stage5Field('True Peak, dBTP'), findsOneWidget);
    expect(stage5Field('LRA'), findsOneWidget);
    expect(find.text('Копировать видеопоток'), findsOneWidget);
    await stage5EnterText(
      tester,
      'Битрейт аудио, кбит/с (необязательно)',
      '192',
    );
    await stage5Tap(tester, find.text('Нормализовать'));
    await stage5WaitForEnqueued(tester, h, 1);
    final normalize = h.enqueued.single;
    expect(normalize.kind, 'media.normalize');
    expect(normalize.input['source'], audio);
    expect(normalize.input['integratedLufs'], -16);
    expect(normalize.input['truePeak'], -1.5);
    expect(normalize.input['lra'], 11);
    expect(normalize.input['bitrateKbps'], 192);
    expect(normalize.input['copyVideo'], isTrue);
    await stage5DismissSnackBar(tester);

    await stage5TapText(tester, 'Сжатие до размера');
    expect(stage5Field('Целевой размер, КБ'), findsOneWidget);
    expect(stage5Field('Битрейт аудио, кбит/с'), findsOneWidget);
    await stage5EnterText(tester, 'Целевой размер, КБ', '500');
    await stage5Tap(tester, find.text('Сжать'));
    await stage5WaitForEnqueued(tester, h, 2);
    final compress = h.enqueued.last;
    expect(compress.kind, 'media.compress');
    expect(compress.input['source'], audio);
    expect(compress.input['targetBytes'], 500 * 1024);
    expect(compress.input['audioBitrateKbps'], 96);
    expect(compress.input['twoPass'], isTrue);
    await stage5DismissSnackBar(tester);

    await stage5EnterText(tester, 'Целевой размер, КБ', '0');
    await stage5Tap(tester, find.text('Сжать'));
    await stage5WaitForText(tester, 'Укажите целевой размер не меньше 1 КБ');
    expect(h.enqueued, hasLength(2));
    await h.dispose(tester);
  });

  testWidgets('Медиа: кадры из видео и обложка', (tester) async {
    stage5SetSurface(tester, const Size(800, 2000));
    final h = (await tester.runAsync(() async {
      final harness = await Stage5Harness.create();
      await harness.writeFile('clip.mp4');
      return harness;
    }))!;
    final video = p.join(h.sandbox.path, 'clip.mp4');

    await tester.pumpWidget(
      h.app(MediaToolsScreen(initialFiles: <String>[video])),
    );
    await stage5PumpAsync(tester);

    await stage5TapText(tester, 'Кадры');
    expect(stage5Field('Количество кадров (1–100)'), findsOneWidget);
    expect(stage5Dropdown('Формат кадров'), findsOneWidget);
    await stage5EnterText(tester, 'Количество кадров (1–100)', '6');
    await stage5EnterText(tester, 'Ширина кадра, px (необязательно)', '640');
    await stage5SelectDropdown(tester, 'Формат кадров', 'PNG');
    await stage5Tap(tester, find.text('Извлечь кадры'));
    await stage5WaitForEnqueued(tester, h, 1);
    final frames = h.enqueued.single;
    expect(frames.kind, 'media.frames');
    expect(frames.input['source'], video);
    expect(frames.input['count'], 6);
    expect(frames.input['width'], 640);
    expect(frames.input['format'], 'png');
    await stage5DismissSnackBar(tester);

    await stage5EnterText(tester, 'Количество кадров (1–100)', '0');
    await stage5Tap(tester, find.text('Извлечь кадры'));
    await stage5WaitForText(
      tester,
      'Количество кадров должно быть от 1 до 100',
    );
    expect(h.enqueued, hasLength(1));
    await stage5DismissSnackBar(tester);

    await stage5TapText(tester, 'Обложка');
    await stage5SelectDropdown(tester, 'Формат обложки', 'PNG');
    await stage5Tap(tester, find.text('Извлечь обложку'));
    await stage5WaitForEnqueued(tester, h, 2);
    final cover = h.enqueued.last;
    expect(cover.kind, 'media.cover');
    expect(cover.input['source'], video);
    expect(cover.input['format'], 'png');
    await h.dispose(tester);
  });

  testWidgets('Медиа: расшифровка Whisper — параметры и валидация потоков', (
    tester,
  ) async {
    stage5SetSurface(tester, const Size(800, 2200));
    final h = (await tester.runAsync(() async {
      final harness = await Stage5Harness.create();
      await harness.writeFile('speech.mp3');
      return harness;
    }))!;
    final audio = p.join(h.sandbox.path, 'speech.mp3');

    await tester.pumpWidget(
      h.app(MediaToolsScreen(initialFiles: <String>[audio])),
    );
    await stage5PumpAsync(tester);
    await stage5TapText(tester, 'Расшифровка');

    expect(stage5Dropdown('Язык аудио'), findsOneWidget);
    expect(stage5Field('Потоки CPU (1–64, пусто — авто)'), findsOneWidget);
    await stage5SelectDropdown(tester, 'Язык аудио', 'Русский');
    await stage5EnterText(tester, 'Потоки CPU (1–64, пусто — авто)', '4');
    await stage5TapText(tester, 'Перевести на английский');
    await stage5TapText(tester, 'Сохранить субтитры VTT');
    await stage5Tap(tester, find.text('Расшифровать'));
    await stage5WaitForEnqueued(tester, h, 1);
    final first = h.enqueued.single;
    expect(first.kind, 'speech.transcribe');
    expect(first.input['source'], audio);
    expect(first.input['language'], 'ru');
    expect(first.input['threads'], 4);
    expect(first.input['translate'], isTrue);
    expect(first.input['txt'], isTrue);
    expect(first.input['srt'], isTrue);
    expect(first.input['vtt'], isTrue);
    await stage5DismissSnackBar(tester);

    await stage5EnterText(tester, 'Потоки CPU (1–64, пусто — авто)', '100');
    await stage5Tap(tester, find.text('Расшифровать'));
    await stage5WaitForText(
      tester,
      'Число потоков должно быть от 1 до 64 (0 или пусто — авто)',
    );
    expect(h.enqueued, hasLength(1));
    await stage5DismissSnackBar(tester);

    await stage5EnterText(tester, 'Потоки CPU (1–64, пусто — авто)', '0');
    await stage5Tap(tester, find.text('Расшифровать'));
    await stage5WaitForEnqueued(tester, h, 2);
    final second = h.enqueued.last;
    expect(second.kind, 'speech.transcribe');
    expect(second.input.containsKey('threads'), isFalse);
    expect(second.input['language'], 'ru');
    expect(second.input['vtt'], isTrue);
    await h.dispose(tester);
  });

  testWidgets(
    'Медиа: баннеры недоступности FFmpeg и Whisper блокируют запуск',
    (tester) async {
      stage5SetSurface(tester, const Size(800, 2000));
      final h = (await tester.runAsync(() async {
        final harness = await Stage5Harness.create(
          mediaInstalled: false,
          whisperInstalled: false,
        );
        await harness.writeFile('clip.mp4');
        return harness;
      }))!;
      final video = p.join(h.sandbox.path, 'clip.mp4');

      await tester.pumpWidget(
        h.app(MediaToolsScreen(initialFiles: <String>[video])),
      );
      await stage5PumpAsync(tester);
      expect(find.text('Медиа-компонент недоступен'), findsOneWidget);
      expect(find.textContaining('«Медиа-пакет»'), findsOneWidget);
      expect(stage5FilledButton(tester, 'Конвертировать').onPressed, isNull);

      await stage5TapText(tester, 'Расшифровка');
      expect(find.text('Медиа-компонент недоступен'), findsNothing);
      expect(
        find.textContaining('Компонент распознавания речи недоступен'),
        findsOneWidget,
      );
      expect(stage5FilledButton(tester, 'Расшифровать').onPressed, isNull);
      await h.dispose(tester);

      // Whisper доступен, FFmpeg нет: расшифровка разрешена, конвертация — нет.
      final h2 = (await tester.runAsync(() async {
        final harness = await Stage5Harness.create(
          mediaInstalled: false,
          whisperInstalled: true,
        );
        await harness.writeFile('clip2.mp4');
        return harness;
      }))!;
      final video2 = p.join(h2.sandbox.path, 'clip2.mp4');
      await tester.pumpWidget(
        h2.app(MediaToolsScreen(initialFiles: <String>[video2])),
      );
      await stage5PumpAsync(tester);
      expect(stage5FilledButton(tester, 'Конвертировать').onPressed, isNull);
      await stage5TapText(tester, 'Расшифровка');
      expect(
        find.textContaining('Компонент распознавания речи недоступен'),
        findsNothing,
      );
      expect(stage5FilledButton(tester, 'Расшифровать').onPressed, isNotNull);
      await h2.dispose(tester);
    },
  );

  testWidgets(
    'Медиа: расширенные опции конвертации видео — кодек, CRF, потоки',
    (tester) async {
      stage5SetSurface(tester, const Size(900, 2200));
      final h = (await tester.runAsync(() async {
        final harness = await Stage5Harness.create();
        await harness.writeFile('clip.mp4');
        return harness;
      }))!;
      final video = p.join(h.sandbox.path, 'clip.mp4');

      await tester.pumpWidget(
        h.app(MediaToolsScreen(initialFiles: <String>[video])),
      );
      await stage5PumpAsync(tester);

      expect(find.text('Видео'), findsOneWidget);
      await stage5SelectDropdown(tester, 'Целевой формат', 'MKV');
      await stage5SelectDropdown(tester, 'Видеокодек', 'H.265/HEVC (libx265)');
      await stage5EnterText(tester, 'CRF (качество)', '23');
      await stage5EnterText(tester, 'Ширина, px', '640');
      await stage5EnterText(tester, 'Высота, px', '360');
      await stage5TapText(tester, 'Копировать аудио без пережатия');
      await stage5Tap(tester, find.text('Конвертировать'));
      await stage5WaitForEnqueued(tester, h, 1);

      final job = h.enqueued.single;
      expect(job.kind, 'convert.file');
      expect(job.input['targetFormat'], 'mkv');
      expect(job.input['videoCodec'], 'libx265');
      expect(job.input['crf'], 23);
      expect(job.input['width'], 640);
      expect(job.input['height'], 360);
      expect(job.input['copyAudio'], isTrue);
      expect(job.input['copyVideo'], isFalse);
      expect(job.input['fastStart'], isTrue);
      expect(job.input.containsKey('audioCodec'), isFalse);
      expect(job.input.containsKey('preset'), isFalse);
      await stage5DismissSnackBar(tester);

      // Некорректная ширина блокирует запуск.
      await stage5EnterText(tester, 'Ширина, px', '0');
      await stage5Tap(tester, find.text('Конвертировать'));
      await stage5WaitForText(
        tester,
        'Ширина и высота должны быть от 1 до 16384 px.',
      );
      expect(h.enqueued, hasLength(1));
      await stage5DismissSnackBar(tester);

      // Копирование видео скрывает кодек/CRF и передаёт copyVideo = true.
      await stage5EnterText(tester, 'Ширина, px', '640');
      await stage5TapText(tester, 'Копировать видео без пережатия');
      expect(stage5Dropdown('Видеокодек'), findsNothing);
      await stage5Tap(tester, find.text('Конвертировать'));
      await stage5WaitForEnqueued(tester, h, 2);
      final copied = h.enqueued.last;
      expect(copied.kind, 'convert.file');
      expect(copied.input['copyVideo'], isTrue);
      expect(copied.input.containsKey('videoCodec'), isFalse);
      expect(copied.input.containsKey('crf'), isFalse);
      expect(copied.input.containsKey('preset'), isFalse);
      await h.dispose(tester);
    },
  );

  testWidgets(
    'Медиа: frameRate и sampleRate — проброс, валидация и скрытие при копировании',
    (tester) async {
      const l10n = AppLocalizations(AppLocalizations.russian);
      final frameRateLabel = l10n.tr('mediaTools.convert.frameRate');
      final sampleRateLabel = l10n.tr('mediaTools.convert.sampleRate');
      stage5SetSurface(tester, const Size(900, 2600));
      final h = (await tester.runAsync(() async {
        final harness = await Stage5Harness.create();
        await harness.writeFile('clip.mp4');
        return harness;
      }))!;
      final video = p.join(h.sandbox.path, 'clip.mp4');

      await tester.pumpWidget(
        h.app(MediaToolsScreen(initialFiles: <String>[video])),
      );
      await stage5PumpAsync(tester);

      await stage5SelectDropdown(tester, 'Целевой формат', 'MKV');
      expect(stage5Field(frameRateLabel), findsOneWidget);
      expect(stage5Field(sampleRateLabel), findsOneWidget);
      await stage5EnterText(tester, frameRateLabel, '29.97');
      await stage5EnterText(tester, sampleRateLabel, '48000');
      await stage5Tap(tester, find.text('Конвертировать'));
      await stage5WaitForEnqueued(tester, h, 1);
      final job = h.enqueued.single;
      expect(job.kind, 'convert.file');
      expect(job.input['targetFormat'], 'mkv');
      expect(job.input['frameRate'], 29.97);
      expect(job.input['sampleRate'], 48000);
      await stage5DismissSnackBar(tester);

      await stage5EnterText(tester, frameRateLabel, '0');
      await stage5Tap(tester, find.text('Конвертировать'));
      await stage5WaitForText(
        tester,
        l10n.tr('mediaTools.convert.invalidFrameRate'),
      );
      expect(h.enqueued, hasLength(1));
      await stage5DismissSnackBar(tester);

      await stage5EnterText(tester, frameRateLabel, '24');
      await stage5EnterText(tester, sampleRateLabel, '7999');
      await stage5Tap(tester, find.text('Конвертировать'));
      await stage5WaitForText(
        tester,
        l10n.tr('mediaTools.convert.invalidSampleRate'),
      );
      expect(h.enqueued, hasLength(1));
      await stage5DismissSnackBar(tester);

      // Копирование видео скрывает frameRate, копирование аудио — sampleRate.
      await stage5EnterText(tester, sampleRateLabel, '44100');
      await stage5TapText(tester, 'Копировать видео без пережатия');
      expect(stage5Field(frameRateLabel), findsNothing);
      await stage5TapText(tester, 'Копировать аудио без пережатия');
      expect(stage5Field(sampleRateLabel), findsNothing);
      await stage5Tap(tester, find.text('Конвертировать'));
      await stage5WaitForEnqueued(tester, h, 2);
      final copied = h.enqueued.last;
      expect(copied.input['copyVideo'], isTrue);
      expect(copied.input['copyAudio'], isTrue);
      expect(copied.input.containsKey('frameRate'), isFalse);
      expect(copied.input.containsKey('sampleRate'), isFalse);
      await h.dispose(tester);
    },
  );

  testWidgets('Медиа: sampleRate для аудиоцели и отсутствие frameRate', (
    tester,
  ) async {
    const l10n = AppLocalizations(AppLocalizations.russian);
    final sampleRateLabel = l10n.tr('mediaTools.convert.sampleRate');
    final frameRateLabel = l10n.tr('mediaTools.convert.frameRate');
    stage5SetSurface(tester, const Size(800, 2400));
    final h = (await tester.runAsync(() async {
      final harness = await Stage5Harness.create();
      await harness.writeFile('track.wav');
      return harness;
    }))!;
    final audio = p.join(h.sandbox.path, 'track.wav');

    await tester.pumpWidget(
      h.app(MediaToolsScreen(initialFiles: <String>[audio])),
    );
    await stage5PumpAsync(tester);
    await stage5SelectDropdown(tester, 'Целевой формат', 'MP3');
    expect(stage5Field(frameRateLabel), findsNothing);
    expect(stage5Field(sampleRateLabel), findsOneWidget);
    await stage5EnterText(tester, sampleRateLabel, '22050');
    await stage5Tap(tester, find.text('Конвертировать'));
    await stage5WaitForEnqueued(tester, h, 1);
    final job = h.enqueued.single;
    expect(job.kind, 'convert.file');
    expect(job.input['sampleRate'], 22050);
    expect(job.input.containsKey('frameRate'), isFalse);
    await h.dispose(tester);
  });
}
