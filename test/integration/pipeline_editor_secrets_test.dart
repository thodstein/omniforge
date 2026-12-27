import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/engines/task_pipeline.dart';
import 'package:omniforge/features/pipelines/pipeline_editor_screen.dart';

void main() {
  testWidgets(
    'PipelineEditorScreen: secret-параметры скрыты и не раскрываются в UI',
    (tester) async {
      tester.view.physicalSize = const Size(500, 2000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final db = AppDatabase.memory();
      addTearDown(db.close);
      final graph = const PipelineGraph(
        nodes: <PipelineNode>[
          PipelineNode(id: 'in', type: 'input', operation: 'input.files'),
          PipelineNode(
            id: 'enc',
            type: 'transform',
            operation: 'pdf.encrypt',
            params: <String, Object?>{
              'userPassword': 'super-secret-user-pass',
              'ownerPassword': 'super-secret-owner-pass',
              'print': true,
            },
          ),
          PipelineNode(id: 'out', type: 'output', operation: 'output.save'),
        ],
        edges: <PipelineEdge>[
          PipelineEdge(from: 'in', to: 'enc'),
          PipelineEdge(from: 'enc', to: 'out'),
        ],
      );
      final now = DateTime.now().millisecondsSinceEpoch;
      final pipeline = Pipeline(
        id: 'p-secret-editor',
        name: 'Секретный',
        description: '',
        version: 1,
        graphJson: graph.encode(),
        isFavorite: false,
        createdAt: now,
        updatedAt: now,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [databaseProvider.overrideWith((ref) async => db)],
          child: MaterialApp(
            theme: ThemeData(useMaterial3: true),
            home: PipelineEditorScreen(pipeline: pipeline),
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey<String>('pipeline-node-enc')));
      await tester.pump();

      final passwordField = find.byKey(
        const ValueKey<String>('param-enc-userPassword'),
      );
      expect(passwordField, findsOneWidget);
      final userField = tester.widget<TextField>(
        find.descendant(of: passwordField, matching: find.byType(TextField)),
      );
      expect(userField.obscureText, isTrue);

      final ownerField = tester.widget<TextField>(
        find.descendant(
          of: find.byKey(const ValueKey<String>('param-enc-ownerPassword')),
          matching: find.byType(TextField),
        ),
      );
      expect(ownerField.obscureText, isTrue);

      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is Text && (widget.data ?? '').contains('super-secret'),
        ),
        findsNothing,
      );
      expect(find.textContaining('секретный параметр'), findsWidgets);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );
}
