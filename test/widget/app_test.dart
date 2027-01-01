import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/app.dart';
import 'package:omniforge/core/app_version.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/core/security/auth_service.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/core/storage/app_paths.dart';
import 'package:omniforge/core/storage/key_store.dart';
import 'package:omniforge/engines/sidecar/sidecar_paths.dart';
import 'package:omniforge/features/archive_tools/archive_tools_screen.dart';
import 'package:omniforge/features/convert/document_tools_screen.dart';
import 'package:omniforge/features/dashboard/import_queue_controller.dart';
import 'package:omniforge/features/image_tools/image_tools_screen.dart';
import 'package:omniforge/features/media_tools/media_tools_screen.dart';
import 'package:omniforge/features/ocr/ocr_tools_screen.dart';
import 'package:omniforge/features/pipelines/pipelines_screen.dart';
import 'package:omniforge/features/scanner/scanner_screen.dart';
import 'package:omniforge/features/settings/settings_screen.dart';
import 'package:path/path.dart' as p;

const String _testKey =
    '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f';

class _FakeBiometrics implements BiometricAuthenticator {
  const _FakeBiometrics();

  @override
  Future<BiometricAvailability> availability() async =>
      const BiometricAvailability.unsupported();

  @override
  Future<bool> authenticate(String reason) async => false;
}

/// Синхронная обвязка для widget-тестов: файловые операции и Drift-запросы,
/// требующие реального event loop, выполняются через `tester.runAsync`.
class _Harness {
  _Harness(this.sandbox, this.db, this.keyStore);

  final Directory sandbox;
  final AppDatabase db;
  final InMemoryKeyStore keyStore;

  factory _Harness.create() {
    final sandbox = Directory.systemTemp.createTempSync(
      'omniforge_widget_test_',
    );
    return _Harness(
      sandbox,
      AppDatabase.memory(keyHex: _testKey),
      InMemoryKeyStore(),
    );
  }

  AppPaths get paths => AppPaths.create(
    dataDir: Directory(p.join(sandbox.path, 'data')),
    systemTempDir: Directory(p.join(sandbox.path, 'tmp')),
  );

  Widget app({
    http.Client? client,
    BiometricAuthenticator? biometrics,
    AppVersion version = const AppVersion(0, 1, 0, build: 1),
  }) {
    final engines = Directory(p.join(sandbox.path, 'engines'));
    final models = Directory(p.join(sandbox.path, 'models'));
    // Всегда подменяем HTTP-клиент: реальный dart:io HttpClient создаёт
    // таймеры простоя и запрещён в widget-тестах.
    final httpClient =
        client ?? MockClient((request) async => http.Response('offline', 503));
    return ProviderScope(
      overrides: [
        appPathsProvider.overrideWithValue(paths),
        keyStoreProvider.overrideWithValue(keyStore),
        databaseProvider.overrideWith((ref) async => db),
        currentVersionProvider.overrideWithValue(version),
        sidecarPathsProvider.overrideWithValue(
          SidecarPaths(enginesDir: engines, modelsDir: models),
        ),
        authServiceProvider.overrideWith(
          (ref) => AuthService(
            keyStore: keyStore,
            biometrics: biometrics ?? _FakeBiometrics(),
          ),
        ),
        httpClientProvider.overrideWithValue(httpClient),
      ],
      child: const OmniForgeApp(),
    );
  }

  void dispose() {
    try {
      if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
    } on FileSystemException {
      // Временный каталог теста мог быть уже удалён — не влияет на результат.
    }
  }
}

void _setSurface(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

/// Снимает дерево виджетов и даёт Drift выполнить отложенный zero-timer
/// (`StreamQueryStore.markAsClosed`), иначе invariant-проверка теста падает
/// из-за «висящего» таймера.
Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pump(const Duration(milliseconds: 50));
}

String _manifestJson({String version = '0.3.0', int build = 7}) {
  final bytes = utf8.encode('payload');
  return jsonEncode(<String, Object?>{
    'format': 2,
    'version': version,
    'build': build,
    'release_tag': 'auto-latest',
    'released_at': '2026-12-26T12:00:00Z',
    'notes': 'Улучшения и исправления',
    'assets': <String, Object?>{
      'windows': <String, Object?>{
        'file_name': 'OmniForge-windows-x64.zip',
        'size': bytes.length,
        'sha256': 'a' * 64,
        'url': 'https://github.com/thodstein/omniforge/releases/download/auto-latest/OmniForge-windows-x64.zip',
        'mirrors': <String>[],
      },
    },
  });
}

void main() {
  testWidgets(
    'узкий экран: NavigationBar, пустая рабочая область и добавление файла',
    (tester) async {
      _setSurface(tester, const Size(430, 950));
      final harness = _Harness.create();
      addTearDown(harness.dispose);
      final file = File(p.join(harness.sandbox.path, 'Отчёт.pdf'))
        ..writeAsBytesSync(<int>[1, 2, 3, 4]);

      await tester.pumpWidget(harness.app());
      await tester.pumpAndSettle();

      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.byType(NavigationRail), findsNothing);
      expect(find.text('Рабочая область'), findsOneWidget);
      expect(find.text('Перетащите файлы или папки сюда'), findsOneWidget);
      expect(find.text('Пока ничего не добавлено'), findsOneWidget);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(OmniForgeApp)),
      );
      final added = await tester.runAsync(
        () => container.read(importQueueProvider.notifier).addPaths(<String>[
          file.path,
        ]),
      );
      expect(added, 1);
      await tester.pumpAndSettle();
      expect(find.text('Отчёт.pdf'), findsOneWidget);
      expect(find.textContaining('PDF-документ'), findsOneWidget);
      expect(find.text('Пока ничего не добавлено'), findsNothing);

      final removeButton = find.byTooltip('Убрать из списка');
      await tester.ensureVisible(removeButton);
      await tester.pumpAndSettle();
      await tester.tap(removeButton);
      await tester.pumpAndSettle();
      expect(find.text('Отчёт.pdf'), findsNothing);
      await _unmount(tester);
    },
  );

  testWidgets('широкий экран: NavigationRail и переключение вкладок', (
    tester,
  ) async {
    _setSurface(tester, const Size(1400, 900));
    final harness = _Harness.create();
    addTearDown(harness.dispose);

    await tester.pumpWidget(harness.app());
    await tester.pumpAndSettle();

    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.text('Рабочая область'), findsOneWidget);

    await tester.tap(find.text('Настройки').last);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('settings-nav-updates')),
      findsOneWidget,
    );
    expect(find.text('Обновления'), findsWidgets);

    await tester.tap(find.text('Главная').last);
    await tester.pumpAndSettle();
    expect(find.text('Рабочая область'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets(
    'настройки: кнопка «Проверить обновления» — единственный триггер сети',
    (tester) async {
      _setSurface(tester, const Size(430, 1100));
      final harness = _Harness.create();
      addTearDown(harness.dispose);
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        return http.Response(
          _manifestJson(),
          200,
          headers: <String, String>{
            'content-type': 'application/json; charset=utf-8',
          },
        );
      });

      await tester.pumpWidget(harness.app(client: client));
      await tester.pumpAndSettle();
      // До нажатия кнопки сетевых запросов нет (Offline-First).
      expect(requests, 0);

      await tester.tap(find.text('Настройки'));
      await tester.pumpAndSettle();
      expect(find.text('Текущая версия: 0.1.0 (сборка 1)'), findsOneWidget);
      expect(requests, 0);

      final checkButton = find.text('Проверить обновления');
      await tester.ensureVisible(checkButton);
      await tester.pumpAndSettle();
      await tester.tap(checkButton);
      await tester.pumpAndSettle();

      expect(requests, greaterThan(0));
      expect(
        find.textContaining('Доступна версия 0.3.0 (сборка 7)'),
        findsOneWidget,
      );
      expect(find.text('Скачать и установить'), findsOneWidget);
      expect(find.text('Улучшения и исправления'), findsOneWidget);
      expect(find.textContaining('Размер:'), findsOneWidget);
      await _unmount(tester);
    },
  );

  testWidgets(
    'настройки: ошибка проверки обновлений показывает причину и «Проверить ещё раз»',
    (tester) async {
      _setSurface(tester, const Size(430, 1100));
      final harness = _Harness.create();
      addTearDown(harness.dispose);
      final client = MockClient((request) async => http.Response('fail', 500));

      await tester.pumpWidget(harness.app(client: client));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Настройки'));
      await tester.pumpAndSettle();

      final checkButton = find.text('Проверить обновления');
      await tester.ensureVisible(checkButton);
      await tester.pumpAndSettle();
      await tester.tap(checkButton);
      await tester.pumpAndSettle();

      expect(find.text('Не удалось проверить обновления'), findsOneWidget);
      expect(find.text('Проверить ещё раз'), findsOneWidget);
      expect(find.textContaining('HTTP 500'), findsOneWidget);
      await _unmount(tester);
    },
  );

  testWidgets(
    'блокировка: неверный PIN отклоняется, верный открывает приложение',
    (tester) async {
      _setSurface(tester, const Size(430, 950));
      final harness = _Harness.create();
      addTearDown(harness.dispose);
      await tester.runAsync(() async {
        final auth = AuthService(
          keyStore: harness.keyStore,
          biometrics: _FakeBiometrics(),
        );
        await auth.setPin('2468');
        await harness.db.setSetting('security.requirePinOnStart', 'true');
      });

      await tester.pumpWidget(harness.app(biometrics: _FakeBiometrics()));
      await tester.pumpAndSettle();

      expect(find.text('OmniForge заблокирован'), findsOneWidget);
      expect(find.byType(NavigationBar), findsNothing);

      await tester.enterText(find.byType(TextField), '1111');
      await tester.runAsync(() async {
        await tester.tap(find.text('Разблокировать'));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      expect(
        find.text('Неверный PIN-код. Попробуйте ещё раз.'),
        findsOneWidget,
      );
      expect(find.text('OmniForge заблокирован'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '2468');
      await tester.runAsync(() async {
        await tester.tap(find.text('Разблокировать'));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      expect(find.text('Рабочая область'), findsOneWidget);
      expect(find.byType(NavigationBar), findsOneWidget);
      await _unmount(tester);
    },
  );

  testWidgets(
    'оболочка: Ctrl+K открывает палитру, Ctrl+2 переключает вкладку',
    (tester) async {
      _setSurface(tester, const Size(900, 900));
      final harness = _Harness.create();
      addTearDown(harness.dispose);

      await tester.pumpWidget(harness.app());
      await tester.pumpAndSettle();

      Future<void> shortcut(LogicalKeyboardKey key) async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(key);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
      }

      await shortcut(LogicalKeyboardKey.keyK);
      expect(
        find.byKey(const ValueKey<String>('command-palette-dialog')),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const ValueKey<String>('command-palette-input')),
        'задачи',
      );
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey<String>('command-palette-tab-jobs')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('command-palette-dialog')),
        findsNothing,
      );
      expect(find.text('История задач'), findsOneWidget);

      await shortcut(LogicalKeyboardKey.digit2);
      expect(
        find.byKey(const ValueKey<String>('tools-search-field')),
        findsOneWidget,
      );

      await shortcut(LogicalKeyboardKey.keyK);
      expect(
        find.byKey(const ValueKey<String>('command-palette-dialog')),
        findsOneWidget,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('command-palette-dialog')),
        findsNothing,
      );
      await _unmount(tester);
    },
  );

  testWidgets(
    'вкладка «Инструменты»: хаб открывает изображения, OCR, сканер, медиа, архивы, документы и пайплайны',
    (tester) async {
      _setSurface(tester, const Size(430, 1000));
      final harness = _Harness.create();
      addTearDown(harness.dispose);

      await tester.pumpWidget(harness.app());
      await tester.pumpAndSettle();

      await tester.tap(find.text('Инструменты'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('tools-search-field')), findsOneWidget);
      expect(find.text('PDF-студия'), findsOneWidget);
      expect(find.text('Мобильный сканер'), findsOneWidget);
      expect(find.text('OCR и реквизиты'), findsOneWidget);
      expect(find.text('Архивы'), findsOneWidget);
      expect(find.text('Документы и данные'), findsOneWidget);
      expect(find.text('Пайплайны'), findsWidgets);
      // «Изображения» и «Медиа» встречаются и в категориях, и в карточках.
      expect(find.text('Изображения'), findsWidgets);
      expect(find.text('Медиа'), findsWidgets);

      Future<void> openTool(String id, Type screenType) async {
        final card = find.byKey(ValueKey<String>('tool-card-$id'));
        await tester.ensureVisible(card);
        await tester.pumpAndSettle();
        await tester.tap(card);
        await tester.pumpAndSettle();
        expect(find.byType(screenType), findsOneWidget);
      }

      await openTool('images', ImageToolsScreen);
      expect(find.text('Добавьте изображения для обработки'), findsOneWidget);
      expect(
        find.textContaining('Движок обработки изображений недоступен'),
        findsOneWidget,
      );
      Navigator.of(tester.element(find.byType(ImageToolsScreen))).pop();
      await tester.pumpAndSettle();

      await openTool('ocr', OcrToolsScreen);
      expect(find.text('Файлы не выбраны'), findsOneWidget);
      Navigator.of(tester.element(find.byType(OcrToolsScreen))).pop();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('tool-card-ocr')), findsOneWidget);

      await openTool('scanner', ScannerScreen);
      expect(
        find.text('Сканер документов доступен в версии для Android'),
        findsOneWidget,
      );
      Navigator.of(tester.element(find.byType(ScannerScreen))).pop();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('tool-card-scanner')), findsOneWidget);

      await openTool('media', MediaToolsScreen);
      expect(find.text('Файлы не выбраны'), findsOneWidget);
      Navigator.of(tester.element(find.byType(MediaToolsScreen))).pop();
      await tester.pumpAndSettle();
      expect(find.byType(MediaToolsScreen), findsNothing);

      await openTool('archives', ArchiveToolsScreen);
      expect(find.text('Добавить папку'), findsOneWidget);
      Navigator.of(tester.element(find.byType(ArchiveToolsScreen))).pop();
      await tester.pumpAndSettle();
      expect(find.byType(ArchiveToolsScreen), findsNothing);

      await openTool('documents', DocumentToolsScreen);
      expect(find.text('Файлы не выбраны'), findsOneWidget);
      Navigator.of(tester.element(find.byType(DocumentToolsScreen))).pop();
      await tester.pumpAndSettle();
      expect(find.byType(DocumentToolsScreen), findsNothing);
      expect(find.byKey(const ValueKey('tool-card-documents')), findsOneWidget);

      await openTool('pipelines', PipelinesScreen);
      expect(find.text('Пайплайнов пока нет'), findsOneWidget);
      Navigator.of(tester.element(find.byType(PipelinesScreen))).pop();
      await tester.pumpAndSettle();
      expect(find.byType(PipelinesScreen), findsNothing);
      expect(find.byKey(const ValueKey('tool-card-pipelines')), findsOneWidget);
      await _unmount(tester);
    },
  );

  testWidgets('задачи: история из Drift отображается, завершённые очищаются', (
    tester,
  ) async {
    _setSurface(tester, const Size(430, 1400));
    final harness = _Harness.create();
    addTearDown(harness.dispose);

    await tester.runAsync(() async {
      await harness.db.enqueueJob(
        id: 'job-done',
        kind: 'ocr',
        inputJson: '["scan.pdf"]',
      );
      await harness.db.markJobRunning('job-done');
      await harness.db.completeJob('job-done', bytesIn: 2048, bytesOut: 1024);
      await harness.db.enqueueJob(
        id: 'job-run',
        kind: 'pdf.compress',
        inputJson: '["big.pdf"]',
      );
      await harness.db.markJobRunning('job-run');
      await harness.db.updateJobProgress(
        'job-run',
        progress: 0.5,
        stage: 'compressing',
      );
    });

    await tester.pumpWidget(harness.app());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Задачи'));
    await tester.pumpAndSettle();

    expect(find.text('OCR: распознавание'), findsOneWidget);
    expect(find.text('PDF: сжатие'), findsOneWidget);
    expect(find.text('Готово'), findsOneWidget);
    expect(find.text('Выполняется'), findsOneWidget);

    await tester.tap(find.text('Очистить завершённые'));
    await tester.pumpAndSettle();
    expect(find.text('Очистить завершённые задания?'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey<String>('jobs-clear-confirm-button')),
    );
    await tester.pumpAndSettle();
    expect(find.text('OCR: распознавание'), findsNothing);
    expect(find.text('PDF: сжатие'), findsOneWidget);
    expect(
      find.textContaining('Удалено завершённых заданий: 1'),
      findsOneWidget,
    );
    await expectLater(harness.db.jobById('job-done'), completion(isNull));
    await expectLater(harness.db.jobById('job-run'), completion(isNotNull));
    // Даём SnackBar (4 с) закрыться, чтобы не оставалось таймеров.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await _unmount(tester);
  });

  testWidgets('оболочка: Ctrl+K и Ctrl+1..4 работают на вложенном маршруте', (
    tester,
  ) async {
    _setSurface(tester, const Size(1200, 900));
    final harness = _Harness.create();
    addTearDown(harness.dispose);
    await tester.pumpWidget(harness.app());
    await tester.pumpAndSettle();

    final navigator = Navigator.of(tester.element(find.byType(Scaffold).first));
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) =>
              const Scaffold(body: Center(child: Text('Вложенная страница'))),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Вложенная страница'), findsOneWidget);

    Future<void> shortcut(LogicalKeyboardKey key) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    // Ctrl+K открывает палитру поверх вложенного маршрута.
    await shortcut(LogicalKeyboardKey.keyK);
    expect(
      find.byKey(const ValueKey<String>('command-palette-dialog')),
      findsOneWidget,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('command-palette-dialog')),
      findsNothing,
    );
    expect(find.text('Вложенная страница'), findsOneWidget);

    // Ctrl+2 закрывает вложенный маршрут и переключает вкладку.
    await shortcut(LogicalKeyboardKey.digit2);
    expect(find.text('Вложенная страница'), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('tools-search-field')),
      findsOneWidget,
    );
    await _unmount(tester);
  });

  testWidgets(
    'палитра: действие открывает раздел настроек по ключу навигации',
    (tester) async {
      _setSurface(tester, const Size(1400, 900));
      final harness = _Harness.create();
      addTearDown(harness.dispose);
      await tester.pumpWidget(harness.app());
      await tester.pumpAndSettle();

      // Сначала уходим с раздела «Обновления» на «Оформление».
      await tester.tap(find.text('Настройки').last);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('settings-nav-appearance')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('settings-section-appearance')),
        findsOneWidget,
      );

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey<String>('command-palette-input')),
        'обновления',
      );
      await tester.pump();
      expect(
        find.byKey(
          const ValueKey<String>('command-palette-action-settings-updates'),
        ),
        findsOneWidget,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('command-palette-dialog')),
        findsNothing,
      );
      expect(find.byType(SettingsScreen), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('settings-section-updates')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('settings-section-appearance')),
        findsNothing,
      );
      expect(find.text('Обновления'), findsWidgets);

      // Повторное открытие палитры показывает выбранное действие в «Недавних».
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(find.text('Недавние'), findsOneWidget);
      expect(
        find.byKey(
          const ValueKey<String>('command-palette-recent-settings-updates'),
        ),
        findsOneWidget,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await _unmount(tester);
    },
  );

  testWidgets('оболочка: масштаб текста 1.5 и 2.0 без переполнений', (
    tester,
  ) async {
    _setSurface(tester, const Size(1400, 1000));
    final harness = _Harness.create();
    addTearDown(harness.dispose);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    for (final scale in <double>[1.5, 2.0]) {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      await tester.pumpWidget(harness.app());
      await tester.pumpAndSettle();
      expect(find.byType(NavigationRail), findsOneWidget);
      expect(find.text('Рабочая область'), findsOneWidget);

      // Палитра при увеличенном масштабе также не переполняется.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('command-palette-dialog')),
        findsOneWidget,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await _unmount(tester);
    }
  });
}
