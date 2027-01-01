import 'dart:ui' show PointerDeviceKind, SemanticsRole;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/l10n/app_localizations.dart';
import 'package:omniforge/core/theme/app_theme.dart';
import 'package:omniforge/core/widgets/omni_components.dart';
import 'package:omniforge/core/widgets/status_views.dart';

Widget _app(Widget home) {
  return MaterialApp(
    theme: AppTheme.light(platform: TargetPlatform.android),
    locale: const Locale('ru'),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: <LocalizationsDelegate<dynamic>>[
      ...GlobalMaterialLocalizations.delegates,
      AppLocalizations.delegate,
    ],
    home: home,
  );
}

void main() {
  testWidgets(
    'OmniPageScaffold: один заголовок, SafeArea, maxWidth и прокрутка',
    (tester) async {
      tester.view.physicalSize = const Size(2000, 1100);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = ScrollController();
      addTearDown(controller.dispose);
      var actions = 0;

      await tester.pumpWidget(
        _app(
          OmniPageScaffold(
            title: 'Заголовок страницы',
            subtitle: 'Подзаголовок',
            scrollable: true,
            scrollController: controller,
            actions: <Widget>[
              FilledButton(
                key: const ValueKey<String>('page-action'),
                onPressed: () => actions++,
                child: const Text('Действие'),
              ),
            ],
            child: Column(
              children: <Widget>[
                for (var i = 0; i < 30; i++) Text('Строка $i'),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Заголовок страницы'), findsOneWidget);
      expect(find.text('Подзаголовок'), findsOneWidget);
      expect(find.byType(AppBar), findsNothing);
      expect(find.byType(SafeArea), findsWidgets);
      expect(find.byType(WorkspaceHeader), findsOneWidget);
      final headerWidth = tester.getSize(find.byType(WorkspaceHeader)).width;
      expect(headerWidth, lessThanOrEqualTo(OmniSpace.contentMaxWidth));
      expect(headerWidth, greaterThan(600));

      await tester.tap(find.byKey(const ValueKey<String>('page-action')));
      await tester.pump();
      expect(actions, 1);

      // Узкое окно: содержимое прокручивается.
      tester.view.physicalSize = const Size(900, 500);
      await tester.pumpAndSettle();
      await tester.drag(find.text('Строка 0'), const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(controller.offset, greaterThan(0));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets('WorkspaceScaffold ограничивает ширину заданным maxWidth', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(2000, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      _app(
        const WorkspaceScaffold(
          title: 'Рабочая область',
          maxWidth: 720,
          child: SizedBox(height: 100, child: Text('Контент')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(WorkspaceScaffold), findsOneWidget);
    expect(find.byType(WorkspaceHeader), findsOneWidget);
    expect(
      tester.getSize(find.byType(WorkspaceHeader)).width,
      lessThanOrEqualTo(720),
    );
    expect(find.text('Контент'), findsOneWidget);
  });

  testWidgets('HoverSurface: ховер, фокусное кольцо и семантика', (
    tester,
  ) async {
    final focusNode = FocusNode();
    addTearDown(focusNode.dispose);
    var taps = 0;
    await tester.pumpWidget(
      _app(
        Scaffold(
          body: Center(
            child: SizedBox(
              width: 280,
              child: HoverSurface(
                focusNode: focusNode,
                selected: true,
                toggled: true,
                semanticLabel: 'Плитка',
                onTap: () => taps++,
                child: const Text('Плитка'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final semantics = tester.widget<OmniSemantics>(
      find.descendant(
        of: find.byType(HoverSurface),
        matching: find.byType(OmniSemantics),
      ),
    );
    expect(semantics.label, 'Плитка');
    expect(semantics.button, isTrue);
    expect(semantics.selected, isTrue);
    expect(semantics.toggled, isTrue);
    expect(semantics.excludeSemantics, isTrue);

    await tester.tap(find.byType(HoverSurface));
    await tester.pump();
    expect(taps, 1);

    BoxDecoration decoration() {
      final container = tester.widget<AnimatedContainer>(
        find.descendant(
          of: find.byType(HoverSurface),
          matching: find.byType(AnimatedContainer),
        ),
      );
      return container.decoration! as BoxDecoration;
    }

    final beforeHover = decoration().color;
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await tester.pump();
    await gesture.moveTo(tester.getCenter(find.byType(HoverSurface)));
    await tester.pump(const Duration(milliseconds: 200));
    expect(decoration().color, isNot(beforeHover));

    focusNode.requestFocus();
    await tester.pump(const Duration(milliseconds: 200));
    final focused = decoration();
    expect(focused.border!.top.width, 2);
    expect(focused.boxShadow, isNotNull);
    expect(focused.boxShadow, isNotEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('HoverSurface: отключённый элемент не нажимается', (
    tester,
  ) async {
    var taps = 0;
    await tester.pumpWidget(
      _app(
        Scaffold(
          body: HoverSurface(
            enabled: false,
            semanticLabel: 'Недоступно',
            onTap: () => taps++,
            child: const Text('Недоступно'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(HoverSurface));
    await tester.pump();
    expect(taps, 0);
    final semantics = tester.widget<OmniSemantics>(
      find.descendant(
        of: find.byType(HoverSurface),
        matching: find.byType(OmniSemantics),
      ),
    );
    expect(semantics.enabled, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('OmniSemantics передаёт выбранное/переключённое состояние', (
    tester,
  ) async {
    var taps = 0;
    await tester.pumpWidget(
      _app(
        Scaffold(
          body: Semantics(
            container: true,
            explicitChildNodes: true,
            role: SemanticsRole.list,
            child: OmniSemantics(
              label: 'Переключатель',
              hint: 'Подсказка',
              button: true,
              selected: true,
              toggled: false,
              role: SemanticsRole.listItem,
              onTap: () => taps++,
              excludeSemantics: true,
              child: const Text('Визуальный текст'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final semanticsWidget = tester.widget<Semantics>(
      find.descendant(
        of: find.byType(OmniSemantics),
        matching: find.byType(Semantics),
      ),
    );
    expect(semanticsWidget.properties.label, 'Переключатель');
    expect(semanticsWidget.properties.hint, 'Подсказка');
    expect(semanticsWidget.properties.selected, isTrue);
    expect(semanticsWidget.properties.toggled, isFalse);
    expect(semanticsWidget.properties.button, isTrue);
    expect(semanticsWidget.properties.role, SemanticsRole.listItem);
    expect(semanticsWidget.properties.onTap, isNotNull);
    expect(taps, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('Состояния пусто/ошибка/загрузка устойчивы к масштабу 2.0', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 320);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    var actionTaps = 0;
    var retries = 0;
    await tester.pumpWidget(
      _app(
        Scaffold(
          body: EmptyState(
            icon: Icons.inbox_outlined,
            title: 'Пока ничего нет',
            message: 'Добавьте файлы, чтобы начать работу с документами.',
            action: OutlinedButton(
              onPressed: () => actionTaps++,
              child: const Text('Добавить файл'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Пока ничего нет'), findsOneWidget);
    await tester.ensureVisible(find.text('Добавить файл'));
    await tester.tap(find.text('Добавить файл'));
    await tester.pump();
    expect(actionTaps, 1);

    await tester.pumpWidget(
      _app(
        Scaffold(
          body: ErrorState(
            message:
                'Не удалось выполнить операцию: подробное описание ошибки.',
            onRetry: () => retries++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Повторить'));
    await tester.tap(find.text('Повторить'));
    await tester.pump();
    expect(retries, 1);

    await tester.pumpWidget(
      _app(const Scaffold(body: LoadingState(label: 'Загрузка данных'))),
    );
    await tester.pump();
    expect(find.text('Загрузка данных'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    await tester.pumpWidget(
      _app(
        const Scaffold(
          body: SectionHeader(
            icon: Icons.settings_outlined,
            title: 'Раздел настроек',
            subtitle: 'Краткое описание раздела',
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Раздел настроек'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
