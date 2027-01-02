import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/l10n/app_localizations.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/core/theme/app_theme.dart';
import 'package:omniforge/features/screenshot/screenshot_studio_screen.dart';
import 'package:omniforge/platform/windows_quick_capture.dart';

Uint8List _samplePng({int width = 120, int height = 80}) {
  final image = img.Image(width: width, height: height, numChannels: 3);
  img.fill(image, color: img.ColorRgb8(250, 250, 250));
  return Uint8List.fromList(img.encodePng(image));
}

Widget _app(Widget child) {
  return ProviderScope(
    overrides: [
      windowsQuickCaptureProvider.overrideWithValue(
        WindowsQuickCapture(isWindowsOverride: false),
      ),
    ],
    child: MaterialApp(
      theme: AppTheme.light(),
      locale: const Locale('ru'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: <LocalizationsDelegate<dynamic>>[
        ...GlobalMaterialLocalizations.delegates,
        AppLocalizations.delegate,
      ],
      home: child,
    ),
  );
}

Future<void> _setSurface(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1280, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

Future<void> _drag(WidgetTester tester, Offset from, Offset delta) async {
  final gesture = await tester.startGesture(from);
  await tester.pump(const Duration(milliseconds: 10));
  await gesture.moveBy(delta, timeStamp: const Duration(milliseconds: 20));
  await tester.pump(const Duration(milliseconds: 10));
  await gesture.up();
  await tester.pump(const Duration(milliseconds: 20));
}

void main() {
  testWidgets('Скриншот-студия: пустое состояние и загрузка изображения', (
    tester,
  ) async {
    await _setSurface(tester);
    await tester.pumpWidget(_app(const ScreenshotStudioScreen()));
    expect(
      find.byKey(const ValueKey<String>('screenshot-studio-screen')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('screenshot-empty-pick')),
      findsOneWidget,
    );
    expect(find.text('Нет изображения'), findsOneWidget);

    final png = _samplePng();
    await tester.pumpWidget(
      _app(ScreenshotStudioScreen(initialImageBytes: png)),
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey<String>('screenshot-canvas')),
      findsOneWidget,
    );
    final sizeText = tester.widget<Text>(
      find.byKey(const ValueKey<String>('screenshot-image-size')),
    );
    expect(sizeText.data, '120×80');
    final countText = tester.widget<Text>(
      find.byKey(const ValueKey<String>('screenshot-annotation-count')),
    );
    expect(countText.data, contains('0'));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('Скриншот-студия: фигуры, текст, undo/redo и обрезка', (
    tester,
  ) async {
    await _setSurface(tester);
    final png = _samplePng();
    await tester.pumpWidget(
      _app(
        ScreenshotStudioScreen(
          initialImageBytes: png,
          initialFileName: 'shot.png',
        ),
      ),
    );
    await tester.pump();

    final canvasRect = tester.getRect(
      find.byKey(const ValueKey<String>('screenshot-canvas')),
    );
    final start = canvasRect.center - const Offset(60, 30);

    // Прямоугольник.
    await _drag(tester, start, const Offset(80, 50));
    var countText = tester.widget<Text>(
      find.byKey(const ValueKey<String>('screenshot-annotation-count')),
    );
    expect(countText.data, contains('1'));

    // Текст через диалог (включая кириллицу).
    await tester.tap(
      find.byKey(const ValueKey<String>('screenshot-tool-text')),
    );
    await tester.pump();
    await _drag(tester, start + const Offset(10, 10), const Offset(60, 30));
    await tester.pumpAndSettle();
    expect(find.text('Текст аннотации'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey<String>('screenshot-text-field')),
      'Важно',
    );
    await tester.tap(find.byKey(const ValueKey<String>('screenshot-text-ok')));
    await tester.pumpAndSettle();
    countText = tester.widget<Text>(
      find.byKey(const ValueKey<String>('screenshot-annotation-count')),
    );
    expect(countText.data, contains('2'));

    // Undo/Redo.
    await tester.tap(find.byKey(const ValueKey<String>('screenshot-undo')));
    await tester.pump();
    countText = tester.widget<Text>(
      find.byKey(const ValueKey<String>('screenshot-annotation-count')),
    );
    expect(countText.data, contains('1'));
    await tester.tap(find.byKey(const ValueKey<String>('screenshot-redo')));
    await tester.pump();
    countText = tester.widget<Text>(
      find.byKey(const ValueKey<String>('screenshot-annotation-count')),
    );
    expect(countText.data, contains('2'));

    // Очистка.
    await tester.tap(find.byKey(const ValueKey<String>('screenshot-clear')));
    await tester.pump();
    countText = tester.widget<Text>(
      find.byKey(const ValueKey<String>('screenshot-annotation-count')),
    );
    expect(countText.data, contains('0'));

    // Обрезка: тянем от левого верхнего угла вниз-вправо.
    await tester.tap(
      find.byKey(const ValueKey<String>('screenshot-tool-crop')),
    );
    await tester.pump();
    final topLeft = canvasRect.topLeft + const Offset(5, 5);
    await _drag(tester, topLeft, const Offset(120, 80));
    expect(
      find.byKey(const ValueKey<String>('screenshot-apply-crop')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('screenshot-apply-crop')),
    );
    await tester.pump();
    final croppedText = tester.widget<Text>(
      find.byKey(const ValueKey<String>('screenshot-image-size')),
    );
    expect(croppedText.data, isNot('120×80'));
    expect(croppedText.data, contains('×'));

    // Закрываем SnackBar и снимаем дерево.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('Скриншот-студия: экспорт PNG с аннотацией рисует пиксели', (
    tester,
  ) async {
    await _setSurface(tester);
    final png = _samplePng();
    Uint8List? saved;
    String? savedName;
    await tester.pumpWidget(
      _app(
        ScreenshotStudioScreen(
          initialImageBytes: png,
          initialFileName: 'shot.png',
          saveOverride:
              ({
                required String fileName,
                required Uint8List bytes,
                String? dialogTitle,
              }) async {
                savedName = fileName;
                saved = bytes;
                return 'C:/tmp/$fileName';
              },
        ),
      ),
    );
    await tester.pump();
    final canvasRect = tester.getRect(
      find.byKey(const ValueKey<String>('screenshot-canvas')),
    );
    // Рисуем прямоугольник в центре.
    await _drag(
      tester,
      canvasRect.center - const Offset(40, 20),
      const Offset(70, 40),
    );
    await tester.tap(find.byKey(const ValueKey<String>('screenshot-save')));
    await tester.pump();
    for (var i = 0; i < 60 && saved == null; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(saved, isNotNull, reason: 'экспорт не завершился');
    expect(savedName, 'shot_annotated.png');
    final decoded = img.decodePng(saved!);
    expect(decoded, isNotNull);
    expect(decoded!.width, 120);
    expect(decoded.height, 80);
    // Аннотация нарисована: есть красные пиксели (рамка прямоугольника).
    var redPixels = 0;
    for (var y = 0; y < decoded.height; y++) {
      for (var x = 0; x < decoded.width; x++) {
        final pixel = decoded.getPixel(x, y);
        if (pixel.r.toInt() > 180 &&
            pixel.g.toInt() < 120 &&
            pixel.b.toInt() < 120) {
          redPixels++;
        }
      }
    }
    expect(redPixels, greaterThan(10));

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
