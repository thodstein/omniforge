import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/pipeline/pipeline_templates.dart';
import 'package:omniforge/core/pipeline/pipeline_validator.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/engines/task_pipeline.dart';
import 'package:omniforge/features/pipelines/pipeline_editor_screen.dart';
import 'package:omniforge/features/pipelines/pipelines_screen.dart';
import 'package:omniforge/features/shell/shell_tab_provider.dart';
import 'package:path/path.dart' as p;

class _PipelineQueue extends JobQueueService {
  _PipelineQueue({required super.database, required super.tempFileManager}) {
    registerHandler('pipeline.run', (context) async => const JobOutcome());
  }

  final List<({String kind, String? pipelineId, Map<String, Object?> input})>
  enqueued =
      <({String kind, String? pipelineId, Map<String, Object?> input})>[];

  @override
  Future<String> enqueue(JobRequest request) async {
    final id = await super.enqueue(request);
    enqueued.add((
      kind: request.kind,
      pipelineId: request.pipelineId,
      input: Map<String, Object?>.unmodifiable(request.input),
    ));
    return id;
  }
}

class _PipelinesHarness {
  _PipelinesHarness({
    required this.sandbox,
    required this.db,
    required this.tempManager,
    required this.queue,
  });

  final Directory sandbox;
  final AppDatabase db;
  final TempFileManager tempManager;
  final _PipelineQueue queue;

  static Future<_PipelinesHarness> create() async {
    final sandbox = await Directory.systemTemp.createTemp(
      'omniforge_pipelines_ui_',
    );
    final db = AppDatabase.memory();
    final tempManager = TempFileManager(
      Directory(p.join(sandbox.path, 'temp')),
    );
    final queue = _PipelineQueue(database: db, tempFileManager: tempManager);
    return _PipelinesHarness(
      sandbox: sandbox,
      db: db,
      tempManager: tempManager,
      queue: queue,
    );
  }

  Widget app(Widget child) {
    return ProviderScope(
      overrides: [
        databaseProvider.overrideWith((ref) async => db),
        tempFileManagerProvider.overrideWithValue(tempManager),
        jobQueueProvider.overrideWith((ref) async => queue),
      ],
      child: MaterialApp(theme: ThemeData(useMaterial3: true), home: child),
    );
  }

  Future<void> dispose(WidgetTester tester) async {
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
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
    await tester.pump(const Duration(milliseconds: 20));
    queue.dispose();
    await tester.runAsync(() async {
      await db.close();
      if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
    });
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
  int attempts = 250,
}) async {
  for (var i = 0; i < attempts; i++) {
    if (predicate()) return;
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    });
    await tester.pump(const Duration(milliseconds: 5));
  }
  fail(reason);
}

Future<void> _scrollToTop(WidgetTester tester) async {
  final state = tester.state<ScrollableState>(find.byType(Scrollable).first);
  state.position.jumpTo(0);
  await tester.pump();
}

Future<void> _waitForText(
  WidgetTester tester,
  String text, {
  int attempts = 250,
}) async {
  await _waitFor(
    tester,
    () => find.textContaining(text).evaluate().isNotEmpty,
    reason: 'Текст «$text» не появился',
    attempts: attempts,
  );
}

Future<void> _tapAsync(
  WidgetTester tester,
  Finder finder, {
  int delayMs = 60,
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

Future<void> _tapText(WidgetTester tester, String text) async {
  await _tapAsync(tester, find.text(text).last);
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

Finder _field(String label) {
  return find.byWidgetPredicate(
    (widget) => widget is TextField && widget.decoration?.labelText == label,
  );
}

Finder _dropdown(String label) {
  return find.byWidgetPredicate(
    (widget) =>
        widget is DropdownButtonFormField &&
        widget.decoration.labelText == label,
  );
}

Future<void> _selectDropdown(
  WidgetTester tester,
  String label,
  String optionText,
) async {
  final dropdown = _dropdown(label);
  await tester.ensureVisible(dropdown);
  await tester.pump();
  await tester.tap(dropdown);
  await tester.pumpAndSettle();
  final option = find.text(optionText).last;
  await tester.ensureVisible(option);
  await tester.pump();
  await tester.tap(option);
  await tester.pumpAndSettle();
}

Future<void> _enterText(WidgetTester tester, Finder field, String text) async {
  await tester.ensureVisible(field);
  await tester.pump();
  await tester.enterText(field, text);
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Пайплайны: пустое состояние, шаблоны, уникальные имена, избранное и удаление',
    (tester) async {
      _setSurface(tester, const Size(800, 2200));
      final h = (await tester.runAsync(_PipelinesHarness.create))!;
      addTearDown(() async {
        await h.dispose(tester);
      });

      await tester.pumpWidget(h.app(const PipelinesScreen()));
      await _waitForText(tester, 'Пайплайнов пока нет');

      expect(find.byType(PipelinesScreen), findsOneWidget);
      expect(find.text('Пайплайны'), findsNWidgets(2));
      expect(
        find.textContaining('Конструктор цепочек обработки'),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('pipelines-open-schedules')),
        findsOneWidget,
      );
      expect(PipelineTemplates.all.length, greaterThanOrEqualTo(35));
      expect(find.text(PipelineTemplates.all.first.name), findsWidgets);
      expect(find.text('Создать из шаблона'), findsWidgets);

      // Создание из шаблона (повторно — уникальные id и имя).
      await _tapAsync(tester, find.text('Создать из шаблона').first);
      await _waitForText(tester, 'Пайплайн создан из шаблона');
      await _scrollToTop(tester);
      await _waitFor(
        tester,
        () => find.text('OCR в Searchable PDF').evaluate().isNotEmpty,
        reason: 'Созданный пайплайн не появился в списке',
      );
      final firstList = await tester.runAsync(() => h.db.listPipelines());
      expect(firstList, hasLength(1));
      expect(firstList!.single.id, 'ocr-searchable-pdf');
      expect(
        PipelineValidator.validate(
          PipelineGraph.decode(firstList.single.graphJson),
        ),
        isEmpty,
      );
      await _dismissSnackBar(tester);

      await _tapAsync(tester, find.text('Создать из шаблона').first);
      await _waitForText(tester, 'Пайплайн создан из шаблона');
      await _scrollToTop(tester);
      await _waitFor(
        tester,
        () => find.text('OCR в Searchable PDF (2)').evaluate().isNotEmpty,
        reason: 'Второй пайплайн из шаблона не появился',
      );
      final secondList = await tester.runAsync(() => h.db.listPipelines());
      expect(secondList, hasLength(2));
      expect(secondList!.map((pipeline) => pipeline.id).toSet(), <String>{
        'ocr-searchable-pdf',
        'ocr-searchable-pdf-2',
      });
      await _dismissSnackBar(tester);

      // Поиск по названию.
      await _enterText(
        tester,
        _field('Поиск по названию'),
        'нет такого пайплайна',
      );
      await tester.pump();
      expect(
        find.text('Пайплайны с таким названием не найдены.'),
        findsOneWidget,
      );
      await _enterText(tester, _field('Поиск по названию'), 'OCR');
      await tester.pump();
      expect(find.text('ocr-searchable-pdf'), findsOneWidget);
      expect(find.text('ocr-searchable-pdf-2'), findsOneWidget);
      await _enterText(tester, _field('Поиск по названию'), '');
      await tester.pump();

      // Избранное.
      await _tapAsync(tester, find.byTooltip('В избранное').first);
      await _waitFor(
        tester,
        () => find.byTooltip('Убрать из избранного').evaluate().isNotEmpty,
        reason: 'Признак избранного не обновился',
      );
      final favoriteList = await tester.runAsync(() => h.db.listPipelines());
      expect(
        favoriteList!.where((pipeline) => pipeline.isFavorite),
        hasLength(1),
      );

      // Удаление с подтверждением.
      await _tapAsync(tester, find.text('Удалить').first);
      await tester.pumpAndSettle();
      expect(find.text('Удалить пайплайн?'), findsOneWidget);
      await _tapAsync(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Удалить'),
        ),
      );
      await _waitForText(tester, 'Пайплайн удалён');
      await _waitFor(
        tester,
        () => find.text('ocr-searchable-pdf').evaluate().isEmpty,
        reason: 'Удалённый пайплайн остался в списке',
      );
      final afterDelete = await tester.runAsync(() => h.db.listPipelines());
      expect(afterDelete, hasLength(1));
      expect(afterDelete!.single.id, 'ocr-searchable-pdf-2');
      await _dismissSnackBar(tester);
    },
  );

  testWidgets('Пайплайны: дублирование создаёт уникальную копию', (
    tester,
  ) async {
    _setSurface(tester, const Size(800, 1800));
    final h = (await tester.runAsync(_PipelinesHarness.create))!;
    addTearDown(() async {
      await h.dispose(tester);
    });

    await tester.pumpWidget(h.app(const PipelinesScreen()));
    await _waitForText(tester, 'Пайплайнов пока нет');

    await _tapAsync(tester, find.text('Создать из шаблона').first);
    await _waitForText(tester, 'Пайплайн создан из шаблона');
    await _scrollToTop(tester);
    await _waitFor(
      tester,
      () => find.text('OCR в Searchable PDF').evaluate().isNotEmpty,
      reason: 'Созданный пайплайн не появился в списке',
    );
    await _dismissSnackBar(tester);

    await _tapAsync(tester, find.text('Дублировать').first);
    await _waitForText(tester, 'Пайплайн продублирован');
    await _scrollToTop(tester);
    await _waitFor(
      tester,
      () => find.text('OCR в Searchable PDF (копия)').evaluate().isNotEmpty,
      reason: 'Копия пайплайна не появилась в списке',
    );
    final pipelines = await tester.runAsync(() => h.db.listPipelines());
    expect(pipelines, hasLength(2));
    expect(pipelines!.map((item) => item.id).toSet(), <String>{
      'ocr-searchable-pdf',
      'ocr-searchable-pdf-copy',
    });
    final original = pipelines.firstWhere(
      (item) => item.id == 'ocr-searchable-pdf',
    );
    final copy = pipelines.firstWhere(
      (item) => item.id == 'ocr-searchable-pdf-copy',
    );
    expect(copy.name, 'OCR в Searchable PDF (копия)');
    expect(copy.graphJson, original.graphJson);
    await _dismissSnackBar(tester);
  });

  testWidgets(
    'Редактор: узлы, параметры, связи, валидация, сохранение и изменение',
    (tester) async {
      _setSurface(tester, const Size(1000, 3000));
      final h = (await tester.runAsync(_PipelinesHarness.create))!;
      addTearDown(() async {
        await h.dispose(tester);
      });

      await tester.pumpWidget(h.app(const PipelinesScreen()));
      await _waitForText(tester, 'Пайплайнов пока нет');

      await _tapAsync(tester, find.text('Создать пайплайн').first);
      await tester.pumpAndSettle();
      expect(find.byType(PipelineEditorScreen), findsOneWidget);
      expect(find.text('Новый пайплайн'), findsOneWidget);
      await _waitFor(
        tester,
        () => find
            .byKey(const ValueKey('pipeline-node-input'))
            .evaluate()
            .isNotEmpty,
        reason: 'Схема графа не отрисована',
      );
      expect(find.byKey(const ValueKey('pipeline-node-save')), findsOneWidget);
      expect(find.text('input → save (без условия)'), findsOneWidget);
      expect(find.textContaining('Выберите узел на схеме'), findsOneWidget);

      await _enterText(tester, _field('Название'), 'Мой пайплайн');
      await _enterText(tester, _field('Описание'), 'Описание теста');

      // Проверка валидного графа.
      await _tapText(tester, 'Проверить');
      await _waitForText(tester, 'Граф корректен');
      await _dismissSnackBar(tester);

      // Добавление узла convert.file (тип transform по умолчанию).
      await _tapText(tester, 'Добавить узел');
      await tester.pumpAndSettle();
      expect(find.text('Новый узел'), findsOneWidget);
      await _enterText(tester, _field('Идентификатор узла'), 'convert');
      await _tapAsync(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Добавить узел'),
        ),
      );
      await _waitForText(tester, 'Узел добавлен');
      expect(
        find.byKey(const ValueKey('pipeline-node-convert')),
        findsOneWidget,
      );
      expect(_field('Целевой формат'), findsOneWidget);
      await _dismissSnackBar(tester);

      // Валидация: обязательный параметр не задан.
      await _tapText(tester, 'Проверить');
      await _waitForText(tester, 'не задан обязательный параметр');
      expect(find.text('Ошибки графа'), findsWidgets);
      expect(find.textContaining('Целевой формат'), findsWidgets);
      await _dismissSnackBar(tester);

      // Заполнение параметра операции.
      await _enterText(tester, _field('Целевой формат'), 'md');
      await tester.pump();
      await _tapText(tester, 'Применить');
      await _waitForText(tester, 'Параметры применены');
      expect(
        find.textContaining('не задан обязательный параметр'),
        findsNothing,
      );
      await _dismissSnackBar(tester);

      // Добавление связи input → convert.
      await _tapText(tester, 'Добавить связь');
      await tester.pumpAndSettle();
      expect(find.text('Новая связь'), findsOneWidget);
      await _selectDropdown(tester, 'Откуда', 'input');
      await _selectDropdown(tester, 'Куда', 'convert');
      await _tapAsync(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Добавить связь'),
        ),
      );
      await _waitForText(tester, 'Связь добавлена');
      expect(find.text('input → convert (без условия)'), findsOneWidget);
      await _dismissSnackBar(tester);

      // Связь convert → save.
      await _tapText(tester, 'Добавить связь');
      await tester.pumpAndSettle();
      await _selectDropdown(tester, 'Откуда', 'convert');
      await _selectDropdown(tester, 'Куда', 'save');
      await _tapAsync(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Добавить связь'),
        ),
      );
      await _waitForText(tester, 'Связь добавлена');
      expect(find.text('convert → save (без условия)'), findsOneWidget);
      expect(find.text('Связи (3)'), findsOneWidget);
      await _dismissSnackBar(tester);

      // Запрет петли на уровне UI.
      await _tapText(tester, 'Добавить связь');
      await tester.pumpAndSettle();
      await _selectDropdown(tester, 'Откуда', 'input');
      await _selectDropdown(tester, 'Куда', 'input');
      await _tapAsync(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Добавить связь'),
        ),
      );
      await tester.pump();
      expect(find.text('Нельзя соединить узел сам с собой.'), findsOneWidget);
      await _tapText(tester, 'Отмена');
      await tester.pumpAndSettle();

      // Избранное и сохранение.
      await tester.ensureVisible(find.text('Избранный'));
      await tester.pump();
      await _tapAsync(tester, find.text('Избранный'));
      await tester.pump();
      await _tapAsync(tester, find.text('Сохранить').last);
      await _waitFor(
        tester,
        () => find.byType(PipelineEditorScreen).evaluate().isEmpty,
        reason: 'Редактор не закрылся после сохранения',
      );
      await _waitForText(tester, 'Пайплайн сохранён');
      await _waitFor(
        tester,
        () => find.text('Мой пайплайн').evaluate().isNotEmpty,
        reason: 'Сохранённый пайплайн не появился в списке',
      );

      final saved = await tester.runAsync(() => h.db.listPipelines());
      expect(saved, hasLength(1));
      final pipeline = saved!.single;
      expect(pipeline.name, 'Мой пайплайн');
      expect(pipeline.description, 'Описание теста');
      expect(pipeline.isFavorite, isTrue);
      final graph = PipelineGraph.decode(pipeline.graphJson);
      expect(PipelineValidator.validate(graph), isEmpty);
      expect(graph.nodes.map((node) => node.id).toSet(), <String>{
        'input',
        'convert',
        'save',
      });
      expect(
        graph.edges
            .map((edge) => '${edge.from}>${edge.to}>${edge.condition ?? ''}')
            .toSet(),
        <String>{'input>save>', 'input>convert>', 'convert>save>'},
      );
      final convert = graph.nodes.firstWhere((node) => node.id == 'convert');
      expect(convert.operation, 'convert.file');
      expect(convert.params['targetFormat'], 'md');
      await _dismissSnackBar(tester);

      // Редактирование существующего пайплайна: смена параметра.
      await _tapAsync(tester, find.text('Изменить').first);
      await tester.pumpAndSettle();
      expect(find.text('Редактор пайплайна'), findsOneWidget);
      await _tapAsync(
        tester,
        find.byKey(const ValueKey('pipeline-node-convert')),
      );
      await tester.pump();
      expect(_field('Целевой формат'), findsOneWidget);
      await _enterText(tester, _field('Целевой формат'), 'html');
      await _tapAsync(tester, find.text('Проверить').last);
      await _waitForText(tester, 'Граф корректен');
      await _dismissSnackBar(tester);
      await _tapAsync(tester, find.text('Сохранить').last);
      await _waitFor(
        tester,
        () => find.byType(PipelineEditorScreen).evaluate().isEmpty,
        reason: 'Редактор не закрылся после изменения',
      );
      await _waitForText(tester, 'Пайплайн сохранён');
      final edited = await tester.runAsync(
        () => h.db.pipelineById(pipeline.id),
      );
      final editedGraph = PipelineGraph.decode(edited!.graphJson);
      expect(
        editedGraph.nodes
            .firstWhere((node) => node.id == 'convert')
            .params['targetFormat'],
        'html',
      );
      expect(editedGraph.nodes, hasLength(3));
      await _dismissSnackBar(tester);

      // Удаление узла с подтверждением и сохранение графа без него.
      await _tapAsync(tester, find.text('Изменить').first);
      await tester.pumpAndSettle();
      await _tapAsync(
        tester,
        find.byKey(const ValueKey('pipeline-node-convert')),
      );
      await tester.pump();
      await _tapAsync(tester, find.text('Удалить узел').last);
      await tester.pumpAndSettle();
      expect(find.text('Удалить узел?'), findsOneWidget);
      await _tapAsync(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Удалить'),
        ),
      );
      await _waitForText(tester, 'Узел удалён');
      expect(find.byKey(const ValueKey('pipeline-node-convert')), findsNothing);
      await _dismissSnackBar(tester);
      await _tapAsync(tester, find.text('Сохранить').last);
      await _waitFor(
        tester,
        () => find.byType(PipelineEditorScreen).evaluate().isEmpty,
        reason: 'Редактор не закрылся после удаления узла',
      );
      await _waitForText(tester, 'Пайплайн сохранён');
      final withoutNode = await tester.runAsync(
        () => h.db.pipelineById(pipeline.id),
      );
      final trimmed = PipelineGraph.decode(withoutNode!.graphJson);
      expect(PipelineValidator.validate(trimmed), isEmpty);
      expect(trimmed.nodes.map((node) => node.id).toSet(), <String>{
        'input',
        'save',
      });
      expect(trimmed.edges, hasLength(1));
      await _dismissSnackBar(tester);
    },
  );

  testWidgets('Запуск пайплайна: валидация пустых входов', (tester) async {
    _setSurface(tester, const Size(800, 1600));
    final h = (await tester.runAsync(_PipelinesHarness.create))!;
    addTearDown(() async {
      await h.dispose(tester);
    });
    await tester.runAsync(() async {
      await h.db.savePipeline(
        id: 'run-empty',
        name: 'Проверка валидации',
        graphJson: PipelineTemplates.archiveZip.graph.encode(),
      );
    });

    await tester.pumpWidget(h.app(const PipelinesScreen()));
    await _waitForText(tester, 'Проверка валидации');
    await _tapAsync(tester, find.text('Запустить').first);
    await tester.pumpAndSettle();
    expect(find.text('Запуск пайплайна'), findsOneWidget);
    expect(find.text('Файлы не выбраны'), findsOneWidget);
    await _tapAsync(
      tester,
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Запустить'),
      ),
    );
    await _waitForText(tester, 'Добавьте хотя бы один входной файл.');
    expect(h.queue.enqueued, isEmpty);
    await _dismissSnackBar(tester);
    await _tapText(tester, 'Отмена');
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets(
    'Запуск пайплайна: initialRunFiles/initialRunOutputDir, pipeline.run в очереди и «Открыть задачи»',
    (tester) async {
      _setSurface(tester, const Size(800, 1800));
      final h = (await tester.runAsync(() async {
        final harness = await _PipelinesHarness.create();
        await harness.db.savePipeline(
          id: 'run-me',
          name: 'Запуск теста',
          graphJson: PipelineTemplates.archiveZip.graph.encode(),
        );
        return harness;
      }))!;
      addTearDown(() async {
        await h.dispose(tester);
      });
      final file1 = p.join(h.sandbox.path, 'first.txt');
      final file2 = p.join(h.sandbox.path, 'second.txt');
      final outDir = p.join(h.sandbox.path, 'out');
      final typedDir = p.join(h.sandbox.path, 'typed-out');

      await tester.pumpWidget(
        h.app(
          PipelinesScreen(
            initialRunFiles: <String>[file1, file2],
            initialRunOutputDir: outDir,
          ),
        ),
      );
      await _waitForText(tester, 'Запуск теста');
      await _tapAsync(tester, find.text('Запустить').first);
      await tester.pumpAndSettle();
      expect(find.text('Запуск пайплайна'), findsOneWidget);
      expect(find.text('Выбрано файлов: 2'), findsOneWidget);
      expect(find.text(file1), findsOneWidget);
      expect(find.text(file2), findsOneWidget);
      final dirField = tester.widget<TextField>(_field('Папка результатов'));
      expect(dirField.controller?.text, outDir);

      // Меняем каталог результатов вручную.
      await _enterText(tester, _field('Папка результатов'), typedDir);
      await _tapAsync(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Запустить'),
        ),
      );
      await _waitFor(
        tester,
        () => h.queue.enqueued.isNotEmpty,
        reason: 'Задание pipeline.run не поставлено в очередь',
      );
      await _waitForText(tester, 'Задание добавлено в очередь');
      await _waitFor(
        tester,
        () => find.byType(AlertDialog).evaluate().isEmpty,
        reason: 'Диалог запуска не закрылся',
      );
      final job = h.queue.enqueued.single;
      expect(job.kind, 'pipeline.run');
      expect(job.pipelineId, 'run-me');
      expect(job.input['pipelineId'], 'run-me');
      expect(job.input['inputs'], <String>[file1, file2]);
      expect(job.input['outputDir'], typedDir);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(PipelinesScreen)),
      );
      expect(container.read(selectedTabProvider), 0);
      await _tapAsync(tester, find.text('Открыть задачи'));
      await tester.pump();
      expect(container.read(selectedTabProvider), 2);
      await _dismissSnackBar(tester);
    },
  );
}
