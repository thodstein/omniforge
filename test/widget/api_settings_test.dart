import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/app_version.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/core/security/auth_service.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/core/storage/app_paths.dart';
import 'package:omniforge/core/storage/key_store.dart';
import 'package:omniforge/features/settings/api_section.dart';
import 'package:omniforge/features/settings/webhooks_section.dart';
import 'package:omniforge/integration/api/api_providers.dart';
import 'package:omniforge/integration/api/api_tokens.dart';
import 'package:omniforge/integration/api/webhooks.dart';
import 'package:path/path.dart' as p;

class _FakeBiometrics implements BiometricAuthenticator {
  const _FakeBiometrics();

  @override
  Future<BiometricAvailability> availability() async =>
      const BiometricAvailability.unsupported();

  @override
  Future<bool> authenticate(String reason) async => false;
}

class _ApiHarness {
  _ApiHarness({
    required this.sandbox,
    required this.db,
    required this.keyStore,
    required this.tempManager,
    required this.queue,
    required this.paths,
    required this.auth,
  });

  final Directory sandbox;
  final AppDatabase db;
  final InMemoryKeyStore keyStore;
  final TempFileManager tempManager;
  final JobQueueService queue;
  final AppPaths paths;
  final AuthService auth;
  bool _disposed = false;

  static Future<_ApiHarness> create() async {
    final sandbox = await Directory.systemTemp.createTemp('omniforge_api_ui_');
    final db = AppDatabase.memory();
    final keyStore = InMemoryKeyStore();
    final tempManager = TempFileManager(
      Directory(p.join(sandbox.path, 'temp')),
    );
    final queue = JobQueueService(
      database: db,
      tempFileManager: tempManager,
      maxConcurrent: 1,
    );
    final paths = AppPaths.create(
      dataDir: Directory(p.join(sandbox.path, 'data')),
      systemTempDir: Directory(p.join(sandbox.path, 'tmp')),
    );
    await paths.ensureDirectories();
    final auth = AuthService(
      keyStore: keyStore,
      biometrics: const _FakeBiometrics(),
    );
    return _ApiHarness(
      sandbox: sandbox,
      db: db,
      keyStore: keyStore,
      tempManager: tempManager,
      queue: queue,
      paths: paths,
      auth: auth,
    );
  }

  Widget app({Widget? section}) {
    return ProviderScope(
      overrides: [
        appPathsProvider.overrideWithValue(paths),
        keyStoreProvider.overrideWithValue(keyStore),
        authServiceProvider.overrideWithValue(auth),
        databaseProvider.overrideWith((ref) async => db),
        tempFileManagerProvider.overrideWithValue(tempManager),
        jobQueueProvider.overrideWith((ref) async => queue),
        currentVersionProvider.overrideWithValue(
          const AppVersion(1, 2, 3, build: 4),
        ),
      ],
      child: MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: section ?? const ApiSection(),
          ),
        ),
      ),
    );
  }

  Future<void> dispose(WidgetTester tester) async {
    if (_disposed) return;
    _disposed = true;
    if (find.byType(ScaffoldMessenger).evaluate().isNotEmpty) {
      for (final state in tester.stateList<ScaffoldMessengerState>(
        find.byType(ScaffoldMessenger),
      )) {
        if (state.mounted) state.removeCurrentSnackBar();
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(seconds: 5));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 150));
    });
    await tester.pump(const Duration(milliseconds: 30));
    queue.dispose();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 40));
      await db.close();
      if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
    });
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void _setSurface(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _waitFor(
  WidgetTester tester,
  bool Function() predicate, {
  String reason = 'условие не выполнилось',
  int attempts = 300,
}) async {
  for (var i = 0; i < attempts; i++) {
    if (predicate()) return;
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 8));
    });
    await tester.pump(const Duration(milliseconds: 4));
  }
  fail(reason);
}

Future<void> _waitForState(
  WidgetTester tester,
  _ApiHarness h,
  bool Function(ApiServerState state) predicate, {
  String reason = 'состояние API не изменилось',
  int attempts = 300,
}) async {
  await _waitFor(
    tester,
    () {
      final state = _readState(tester, h);
      return state != null && predicate(state);
    },
    reason: reason,
    attempts: attempts,
  );
}

ApiServerState? _readState(WidgetTester tester, _ApiHarness h) {
  final container = ProviderScope.containerOf(
    tester.element(find.byType(ApiSection)),
  );
  return container.read(apiServerControllerProvider).asData?.value;
}

Future<ApiServerState> _awaitState(WidgetTester tester, _ApiHarness h) async {
  final container = ProviderScope.containerOf(
    tester.element(find.byType(ApiSection)),
  );
  final state = await tester.runAsync(
    () => container.read(apiServerControllerProvider.future),
  );
  return state!;
}

Future<void> _tapAsync(
  WidgetTester tester,
  Finder finder, {
  int delayMs = 70,
}) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await tester.tap(finder);
    await Future<void>.delayed(Duration(milliseconds: delayMs));
  });
  await tester.pump();
}

Future<void> _dismissSnackBar(WidgetTester tester) async {
  if (find.byType(ScaffoldMessenger).evaluate().isNotEmpty) {
    for (final state in tester.stateList<ScaffoldMessengerState>(
      find.byType(ScaffoldMessenger),
    )) {
      if (state.mounted) state.removeCurrentSnackBar();
    }
  }
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(seconds: 5));
  await tester.pump(const Duration(milliseconds: 50));
}

Future<int> _freePort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return port;
}

Future<bool> _canBind(int port) async {
  try {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
    await socket.close();
    return true;
  } on SocketException {
    return false;
  }
}

bool _hasSelectable(String value) {
  return find
      .byWidgetPredicate(
        (widget) => widget is SelectableText && (widget.data ?? '') == value,
      )
      .evaluate()
      .isNotEmpty;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Локальный API: запуск, адреса, токен, LAN-режим и регенерация токена',
    (tester) async {
      _setSurface(tester, const Size(430, 2600));
      final h = (await tester.runAsync(_ApiHarness.create))!;
      addTearDown(() async {
        await h.dispose(tester);
      });
      final port = (await tester.runAsync(_freePort))!;
      await tester.runAsync(() async {
        await h.db.setSetting(ApiSettingKeys.port, '$port');
        await h.db.setSetting(ApiSettingKeys.enabled, 'true');
      });

      await tester.pumpWidget(h.app());
      await _waitFor(
        tester,
        () => _hasSelectable('http://127.0.0.1:$port'),
        reason: 'адрес локального API не появился',
      );
      expect(find.textContaining('Запущен'), findsOneWidget);

      final initial = await _awaitState(tester, h);
      expect(initial.enabled, isTrue);
      expect(initial.running, isTrue);
      expect(initial.port, port);
      expect(initial.loopbackUrl, 'http://127.0.0.1:$port');
      expect(initial.token.length, greaterThanOrEqualTo(64));
      expect(_hasSelectable(initial.token), isTrue);
      final storedToken = await tester.runAsync(
        () => h.keyStore.read(ApiSettingKeys.token),
      );
      expect(storedToken, initial.token);

      // LAN-режим: предупреждение, сохранение настройки, сервер перезапущен.
      await _tapAsync(
        tester,
        find.text('Разрешить доступ из локальной сети (LAN)'),
      );
      await _waitFor(
        tester,
        () =>
            find.textContaining('Внимание: в LAN-режиме').evaluate().isNotEmpty,
        reason: 'предупреждение LAN не появилось',
      );
      await _waitForState(
        tester,
        h,
        (state) => state.allowLan && state.running,
        reason: 'LAN-режим не применился',
      );
      final lanState = await _awaitState(tester, h);
      expect(lanState.allowLan, isTrue);
      expect(lanState.running, isTrue);
      expect(lanState.token, initial.token);
      expect(
        await tester.runAsync(() => h.db.getSetting(ApiSettingKeys.allowLan)),
        'true',
      );
      await _dismissSnackBar(tester);

      // Регенерация токена: подтверждение, новый токен в KeyStore и UI.
      final oldToken = lanState.token;
      await _tapAsync(tester, find.text('Регенерировать токен'));
      await _waitFor(
        tester,
        () => find.text('Регенерировать токен доступа?').evaluate().isNotEmpty,
        reason: 'диалог подтверждения не открылся',
      );
      await _tapAsync(tester, find.text('Регенерировать'));
      await _waitForState(
        tester,
        h,
        (state) => state.token != oldToken && state.running,
        reason: 'токен не обновился',
      );
      final regenerated = await _awaitState(tester, h);
      expect(regenerated.token, isNot(oldToken));
      expect(regenerated.token.length, greaterThanOrEqualTo(64));
      expect(regenerated.allowLan, isTrue);
      expect(
        await tester.runAsync(() => h.keyStore.read(ApiSettingKeys.token)),
        regenerated.token,
      );
      await _waitFor(
        tester,
        () => _hasSelectable(regenerated.token),
        reason: 'новый токен не отображён',
      );
      expect(_hasSelectable(oldToken), isFalse);
      await _dismissSnackBar(tester);

      // Неверный порт: ошибка валидации, настройка не меняется.
      await tester.enterText(find.byKey(const Key('api-port-field')), '80');
      await tester.pump();
      await _tapAsync(tester, find.text('Применить и перезапустить'));
      await _waitFor(
        tester,
        () => find
            .text('Порт должен быть целым числом от 1024 до 65535.')
            .evaluate()
            .isNotEmpty,
        reason: 'ошибка валидации порта не показана',
      );
      final afterInvalid = await _awaitState(tester, h);
      expect(afterInvalid.port, port);
      expect(afterInvalid.running, isTrue);
      expect(
        await tester.runAsync(() => h.db.getSetting(ApiSettingKeys.port)),
        '$port',
      );
      await _dismissSnackBar(tester);

      // Остановка: выключение сервера, статус «Остановлен», порт свободен.
      await tester.enterText(find.byKey(const Key('api-port-field')), '$port');
      await tester.pump();
      await _tapAsync(tester, find.text('Запускать локальный API'));
      await _waitForState(
        tester,
        h,
        (state) => !state.enabled && !state.running,
        reason: 'сервер не остановился',
      );
      expect(
        await tester.runAsync(() => h.db.getSetting(ApiSettingKeys.enabled)),
        'false',
      );
      await _waitFor(
        tester,
        () => find.textContaining('Остановлен').evaluate().isNotEmpty,
        reason: 'статус «Остановлен» не показан',
      );
      await _waitFor(
        tester,
        () => find
            .byWidgetPredicate(
              (widget) =>
                  widget is SelectableText &&
                  (widget.data ?? '').contains('http://127.0.0.1:$port'),
            )
            .evaluate()
            .isEmpty,
        reason: 'адрес остановленного API остался на экране',
      );
      await _dismissSnackBar(tester);
      var freed = false;
      for (var i = 0; i < 60 && !freed; i++) {
        freed = await tester.runAsync(() => _canBind(port)) ?? false;
        if (!freed) {
          await tester.runAsync(() async {
            await Future<void>.delayed(const Duration(milliseconds: 20));
          });
          await tester.pump();
        }
      }
      expect(freed, isTrue, reason: 'порт не освободился после остановки');
      await h.dispose(tester);
    },
  );

  testWidgets(
    'Локальный API: разрешённые каталоги — добавление, удаление, сохранение',
    (tester) async {
      _setSurface(tester, const Size(430, 3200));
      final h = (await tester.runAsync(_ApiHarness.create))!;
      addTearDown(() async {
        await h.dispose(tester);
      });
      final port = (await tester.runAsync(_freePort))!;
      final allowedDir = Directory(p.join(h.sandbox.path, 'allowed_root'));
      await tester.runAsync(() async {
        await allowedDir.create(recursive: true);
        await h.db.setSetting(ApiSettingKeys.port, '$port');
        await h.db.setSetting(ApiSettingKeys.enabled, 'true');
      });
      var pickCalls = 0;
      final section = ApiSection(
        pickDirectory: () async {
          pickCalls++;
          if (pickCalls == 1) return Uri.parse('content://not-a-file');
          return Uri.file(allowedDir.path);
        },
      );

      await tester.pumpWidget(h.app(section: section));
      await _waitFor(
        tester,
        () => find
            .byKey(const ValueKey<String>('api-allowed-empty-warning'))
            .evaluate()
            .isNotEmpty,
        reason: 'предупреждение о пустом allowlist не показано',
      );
      expect(find.textContaining('path_not_allowed'), findsOneWidget);

      // Не-file схема отклоняется с ошибкой.
      await _tapAsync(
        tester,
        find.byKey(const ValueKey<String>('api-allowed-add-button')),
      );
      await _waitFor(
        tester,
        () => find
            .textContaining('Поддерживаются только локальные каталоги')
            .evaluate()
            .isNotEmpty,
        reason: 'ошибка схемы выбора каталога не показана',
      );
      await _dismissSnackBar(tester);

      // Повторный выбор добавляет каталог в список.
      await _tapAsync(
        tester,
        find.byKey(const ValueKey<String>('api-allowed-add-button')),
      );
      await _waitFor(
        tester,
        () => find.text(allowedDir.path).evaluate().isNotEmpty,
        reason: 'выбранный каталог не появился в списке',
      );

      await _tapAsync(
        tester,
        find.byKey(const ValueKey<String>('api-allowed-save-button')),
      );
      await _waitForState(
        tester,
        h,
        (state) =>
            state.allowedRoots.isNotEmpty && state.running && !state.busy,
        reason: 'разрешённый каталог не применён',
      );
      final state = await _awaitState(tester, h);
      expect(state.allowedRoots, <String>[allowedDir.path]);
      expect(
        await tester.runAsync(
          () => h.db.getSetting(ApiSettingKeys.allowedRoots),
        ),
        contains(allowedDir.path),
      );
      await _waitFor(
        tester,
        () => find
            .byKey(const ValueKey<String>('api-allowed-empty-warning'))
            .evaluate()
            .isEmpty,
        reason: 'предупреждение о пустом allowlist осталось',
      );
      await _waitFor(
        tester,
        () => find.text('Разрешённые каталоги сохранены').evaluate().isNotEmpty,
        reason: 'снекбар сохранения каталогов не показан',
      );
      await _dismissSnackBar(tester);

      // Удаление и сохранение пустого allowlist возвращает предупреждение.
      await _tapAsync(
        tester,
        find.byKey(const ValueKey<String>('api-allowed-remove-0')),
      );
      await _waitFor(
        tester,
        () => find
            .byKey(const ValueKey<String>('api-allowed-empty-warning'))
            .evaluate()
            .isNotEmpty,
      );
      await _tapAsync(
        tester,
        find.byKey(const ValueKey<String>('api-allowed-save-button')),
      );
      await _waitForState(
        tester,
        h,
        (state) => state.allowedRoots.isEmpty && state.running && !state.busy,
        reason: 'пустой allowlist не применён',
      );
      expect(
        await tester.runAsync(
          () => h.db.getSetting(ApiSettingKeys.allowedRoots),
        ),
        '',
      );
      await _dismissSnackBar(tester);
    },
  );

  testWidgets(
    'Локальный API: занятый порт показывает ошибку, смена порта перезапускает сервер',
    (tester) async {
      _setSurface(tester, const Size(430, 2600));
      final h = (await tester.runAsync(_ApiHarness.create))!;
      addTearDown(() async {
        await h.dispose(tester);
      });
      final freePort = (await tester.runAsync(_freePort))!;
      final blocker = (await tester.runAsync(
        () => ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
      ))!;
      var blockerClosed = false;
      addTearDown(() async {
        if (!blockerClosed) {
          blockerClosed = true;
          try {
            await blocker.close();
          } on Object {
            // Сокет уже закрыт тестом.
          }
        }
      });
      final busyPort = blocker.port;
      await tester.runAsync(() async {
        await h.db.setSetting(ApiSettingKeys.port, '$busyPort');
        await h.db.setSetting(ApiSettingKeys.enabled, 'true');
      });

      await tester.pumpWidget(h.app());
      await _waitForState(
        tester,
        h,
        (state) => state.enabled && !state.running && state.error != null,
        reason: 'ошибка занятого порта не появилась',
      );
      final errorState = await _awaitState(tester, h);
      expect(errorState.error, contains('Не удалось запустить локальный API'));
      await _waitFor(
        tester,
        () => find
            .textContaining('Не удалось запустить локальный API')
            .evaluate()
            .isNotEmpty,
        reason: 'текст ошибки не показан',
      );
      expect(find.textContaining('Ошибка запуска'), findsOneWidget);

      // Свободный порт: применяем и перезапускаем сервер.
      await tester.enterText(
        find.byKey(const Key('api-port-field')),
        '$freePort',
      );
      await tester.pump();
      await _tapAsync(tester, find.text('Применить и перезапустить'));
      await _waitForState(
        tester,
        h,
        (state) =>
            state.enabled &&
            state.running &&
            state.port == freePort &&
            (state.error == null || state.error!.isEmpty),
        reason: 'сервер не запустился на свободном порту',
      );
      await _waitFor(
        tester,
        () => _hasSelectable('http://127.0.0.1:$freePort'),
        reason: 'новый адрес API не появился',
      );
      expect(find.textContaining('Ошибка запуска'), findsNothing);
      expect(
        await tester.runAsync(() => h.db.getSetting(ApiSettingKeys.port)),
        '$freePort',
      );
      await _dismissSnackBar(tester);

      // «Обновить статус» сохраняет работающий сервер.
      await _tapAsync(tester, find.text('Обновить статус'));
      await _waitForState(
        tester,
        h,
        (state) => state.running && state.port == freePort,
        reason: 'сервер не работает после обновления статуса',
      );
      await _dismissSnackBar(tester);

      // Снимаем блокировку и закрываем приложение — порт освобождается.
      blockerClosed = true;
      await tester.runAsync(() => blocker.close());
      await h.dispose(tester);
      var freed = false;
      for (var i = 0; i < 60 && !freed; i++) {
        freed = await tester.runAsync(() => _canBind(freePort)) ?? false;
        if (!freed) {
          await tester.runAsync(() async {
            await Future<void>.delayed(const Duration(milliseconds: 20));
          });
          await tester.pump();
        }
      }
      expect(freed, isTrue, reason: 'порт не освободился после закрытия');
    },
  );

  testWidgets('Локальный API: scoped-токены — создание, QR, отзыв', (
    tester,
  ) async {
    _setSurface(tester, const Size(430, 3600));
    final h = (await tester.runAsync(_ApiHarness.create))!;
    addTearDown(() async {
      await h.dispose(tester);
    });
    final port = (await tester.runAsync(_freePort))!;
    await tester.runAsync(() async {
      await h.db.setSetting(ApiSettingKeys.port, '$port');
      await h.db.setSetting(ApiSettingKeys.enabled, 'true');
    });
    await tester.pumpWidget(h.app());
    await _waitForState(
      tester,
      h,
      (state) => state.running,
      reason: 'API не запустился',
    );
    await _waitFor(
      tester,
      () => find
          .byKey(const ValueKey<String>('api-qr-token-button'))
          .evaluate()
          .isNotEmpty,
      reason: 'секция API не отрисована',
    );

    // QR основного токена.
    await _tapAsync(
      tester,
      find.byKey(const ValueKey<String>('api-qr-token-button')),
    );
    await _waitFor(
      tester,
      () => find
          .byKey(const ValueKey<String>('api-token-qr-image'))
          .evaluate()
          .isNotEmpty,
      reason: 'QR-код токена не показан',
    );
    await _tapAsync(tester, find.text('Закрыть'));
    await _dismissSnackBar(tester);

    // Создание scoped-токена.
    await _tapAsync(
      tester,
      find.byKey(const ValueKey<String>('api-scoped-create-button')),
    );
    await _waitFor(
      tester,
      () => find.text('Новый токен API').evaluate().isNotEmpty,
      reason: 'диалог создания токена не открылся',
    );
    await tester.enterText(
      find.byKey(const ValueKey<String>('api-scoped-label')),
      'Телефон',
    );
    await tester.pump();
    await _tapAsync(
      tester,
      find.byKey(const ValueKey<String>('api-scoped-scope-jobs:ocr')),
    );
    await _tapAsync(
      tester,
      find.byKey(const ValueKey<String>('api-scoped-create-confirm')),
    );
    await _waitForState(
      tester,
      h,
      (state) => state.scopedTokens.length == 1 && state.running,
      reason: 'scoped-токен не создан',
    );
    final createdState = await _awaitState(tester, h);
    final created = createdState.scopedTokens.single;
    expect(created.label, 'Телефон');
    expect(created.scopes, <String>['read:presets', 'jobs:ocr']);
    expect(created.token.length, 64);
    await _waitFor(
      tester,
      () => _hasSelectable(created.token),
      reason: 'новый токен не показан в QR-диалоге',
    );
    expect(
      find.byKey(const ValueKey<String>('api-token-qr-image')),
      findsOneWidget,
    );
    await _tapAsync(tester, find.text('Закрыть'));
    await _dismissSnackBar(tester);

    final stored = await tester.runAsync(
      () => h.keyStore.read(ApiSettingKeys.scopedTokens),
    );
    expect(parseApiScopedTokens(stored).single.token, created.token);
    expect(
      find.byKey(ValueKey<String>('api-scoped-token-${created.id}')),
      findsOneWidget,
    );

    // Отзыв токена.
    await _tapAsync(
      tester,
      find.byKey(ValueKey<String>('api-scoped-revoke-${created.id}')),
    );
    await _waitFor(
      tester,
      () => find.text('Отозвать токен?').evaluate().isNotEmpty,
      reason: 'диалог отзыва не открылся',
    );
    await _tapAsync(
      tester,
      find.byKey(const ValueKey<String>('api-scoped-revoke-confirm')),
    );
    await _waitForState(
      tester,
      h,
      (state) => state.scopedTokens.isEmpty && state.running,
      reason: 'scoped-токен не отозван',
    );
    final afterRevoke = await tester.runAsync(
      () => h.keyStore.read(ApiSettingKeys.scopedTokens),
    );
    expect(parseApiScopedTokens(afterRevoke), isEmpty);
    await tester.pump(const Duration(milliseconds: 50));
    await _dismissSnackBar(tester);
    await h.dispose(tester);
  });

  testWidgets('Локальный API: HTTPS-переключатель и сертификат', (
    tester,
  ) async {
    _setSurface(tester, const Size(430, 3900));
    final h = (await tester.runAsync(_ApiHarness.create))!;
    addTearDown(() async {
      await h.dispose(tester);
    });
    final port = (await tester.runAsync(_freePort))!;
    await tester.runAsync(() async {
      await h.db.setSetting(ApiSettingKeys.port, '$port');
      await h.db.setSetting(ApiSettingKeys.enabled, 'true');
    });
    await tester.pumpWidget(h.app());
    await _waitForState(
      tester,
      h,
      (state) => state.running && !state.tlsEnabled,
      reason: 'HTTP-API не запустился',
    );
    await _waitFor(
      tester,
      () => find
          .byKey(const ValueKey<String>('api-tls-switch'))
          .evaluate()
          .isNotEmpty,
      reason: 'переключатель HTTPS не показан',
    );

    await _tapAsync(
      tester,
      find.byKey(const ValueKey<String>('api-tls-switch')),
      delayMs: 100,
    );
    await _waitForState(
      tester,
      h,
      (state) => state.tlsEnabled && state.running,
      reason: 'HTTPS-сервер не запустился',
      attempts: 600,
    );
    final tlsState = await _awaitState(tester, h);
    expect(tlsState.loopbackUrl, startsWith('https://127.0.0.1:'));
    expect(tlsState.tlsFingerprint, hasLength(64));
    expect(tlsState.tlsCertificatePem, contains('BEGIN CERTIFICATE'));
    await _waitFor(
      tester,
      () =>
          find.text('Отпечаток SHA-256').evaluate().isNotEmpty &&
          find
              .byKey(const ValueKey<String>('api-copy-cert-button'))
              .evaluate()
              .isNotEmpty,
      reason: 'сведения о сертификате не показаны',
    );
    final hex = tlsState.tlsFingerprint!.toUpperCase();
    final colonFingerprint = <String>[
      for (var i = 0; i < hex.length; i += 2)
        hex.substring(i, i + 2 < hex.length ? i + 2 : hex.length),
    ].join(':');
    expect(_hasSelectable(colonFingerprint), isTrue);
    await _dismissSnackBar(tester);

    await _tapAsync(
      tester,
      find.byKey(const ValueKey<String>('api-tls-switch')),
      delayMs: 100,
    );
    await _waitForState(
      tester,
      h,
      (state) => !state.tlsEnabled && state.running,
      reason: 'HTTPS не отключён',
    );
    final httpState = await _awaitState(tester, h);
    expect(httpState.loopbackUrl, startsWith('http://127.0.0.1:'));
    expect(
      await tester.runAsync(() => h.db.getSetting(ApiSettingKeys.tlsEnabled)),
      'false',
    );
    await _dismissSnackBar(tester);
    await h.dispose(tester);
  });

  testWidgets(
    'Webhooks: валидация loopback, добавление, переключение и удаление',
    (tester) async {
      _setSurface(tester, const Size(430, 2200));
      final h = (await tester.runAsync(_ApiHarness.create))!;
      addTearDown(() async {
        await h.dispose(tester);
      });
      await tester.pumpWidget(h.app(section: const WebhooksSection()));
      await _waitFor(
        tester,
        () => find
            .byKey(const ValueKey<String>('webhook-add-button'))
            .evaluate()
            .isNotEmpty,
        reason: 'секция webhooks не загрузилась',
      );
      expect(find.text('Webhooks не настроены'), findsOneWidget);

      // Внешний адрес отклоняется валидацией.
      await tester.enterText(
        find.byKey(const ValueKey<String>('webhook-url-field')),
        'http://10.0.0.5:8080/hook',
      );
      await tester.pump();
      await _tapAsync(
        tester,
        find.byKey(const ValueKey<String>('webhook-add-button')),
      );
      await _waitFor(
        tester,
        () => find
            .textContaining('Webhook разрешён только на локальный')
            .evaluate()
            .isNotEmpty,
        reason: 'ошибка внешнего URL не показана',
      );
      await _dismissSnackBar(tester);

      final port = (await tester.runAsync(_freePort))!;
      await tester.enterText(
        find.byKey(const ValueKey<String>('webhook-url-field')),
        'http://127.0.0.1:$port/hook',
      );
      await tester.enterText(
        find.byKey(const ValueKey<String>('webhook-secret-field')),
        'secret-1234',
      );
      await tester.pump();
      await _tapAsync(
        tester,
        find.byKey(const ValueKey<String>('webhook-add-button')),
      );
      await _waitFor(
        tester,
        () => find
            .textContaining('http://127.0.0.1:$port/hook')
            .evaluate()
            .isNotEmpty,
        reason: 'webhook не добавлен',
      );
      final raw = await tester.runAsync(
        () => h.db.getSetting(WebhookSettingKeys.subscriptions),
      );
      final saved = parseWebhookSubscriptions(raw);
      expect(saved, hasLength(1));
      expect(saved.single.url, 'http://127.0.0.1:$port/hook');
      expect(saved.single.secret, 'secret-1234');
      expect(saved.single.enabled, isTrue);
      final id = saved.single.id;
      await _dismissSnackBar(tester);

      // Переключение активности.
      await _tapAsync(
        tester,
        find.byKey(ValueKey<String>('webhook-enabled-$id')),
      );
      List<WebhookSubscription> toggled = <WebhookSubscription>[];
      for (var i = 0; i < 100 && toggled.isEmpty; i++) {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        });
        await tester.pump(const Duration(milliseconds: 10));
        final parsed = parseWebhookSubscriptions(
          await tester.runAsync<String?>(
            () => h.db.getSetting(WebhookSettingKeys.subscriptions),
          ),
        );
        if (parsed.isNotEmpty && !parsed.single.enabled) {
          toggled = parsed;
        }
      }
      expect(toggled, hasLength(1));
      expect(toggled.single.enabled, isFalse);

      // Удаление.
      await _tapAsync(
        tester,
        find.byKey(ValueKey<String>('webhook-remove-$id')),
      );
      var removed = false;
      for (var i = 0; i < 100 && !removed; i++) {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        });
        await tester.pump(const Duration(milliseconds: 10));
        final parsed = parseWebhookSubscriptions(
          await tester.runAsync<String?>(
            () => h.db.getSetting(WebhookSettingKeys.subscriptions),
          ),
        );
        removed = parsed.isEmpty;
      }
      expect(removed, isTrue, reason: 'webhook не удалён');
      await _waitFor(
        tester,
        () => find.text('Webhooks не настроены').evaluate().isNotEmpty,
        reason: 'пустое состояние не показано',
      );
      await _dismissSnackBar(tester);
      await h.dispose(tester);
    },
  );
}
