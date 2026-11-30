import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_manage/src/plans/plan_document.dart';
import 'package:sqlserver_manage/src/plans/plan_layout.dart';
import 'package:sqlserver_manage/src/plans/plan_view.dart';
import 'package:sqlserver_manage/src/shell/main_window.dart';
import 'package:tsql_language/tsql_language.dart';

import 'support/fake_session.dart';
import 'support/fixtures.dart';
import 'support/test_app.dart';

Future<void> pumpPlan(WidgetTester tester, List<PlanDocument> docs) async {
  tester.view.physicalSize = const Size(1600, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: PlanView(documents: docs, onSave: (_) {}),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  test('layout: root left, parent on its first child\'s row', () {
    final plan = ShowPlan.parse(planFixture('estimated_join.sqlplan'));
    final root = plan.statements.single.root!;
    final layout = PlanLayout.of(root);
    final rootBox = layout.boxes[root.id]!;
    final statementBox = layout.boxes[-1]!;
    expect(statementBox.left, 0);
    expect(rootBox.left, greaterThan(statementBox.left));
    for (final node in root.descendantsAndSelf) {
      final box = layout.boxes[node.id]!;
      for (final (i, child) in node.children.indexed) {
        final c = layout.boxes[child.id]!;
        expect(c.left, greaterThan(box.left)); // children to the right
        if (i == 0) expect(c.top, box.top); // first child on same row
      }
    }
    // One edge per parent/child pair plus the statement edge.
    expect(layout.edges, hasLength(root.descendantsAndSelf.length));
    expect(layout.edges.every((e) => e.thickness >= 1), isTrue);
  });

  testWidgets('renders every operator with cost and a header per statement', (
    tester,
  ) async {
    final doc = PlanDocument(planFixture('estimated_multi_statement.sqlplan'));
    await pumpPlan(tester, [doc]);
    final statements = doc.plan!.statements;
    expect(statements.length, greaterThan(1));
    final costs = [
      for (final s in statements)
        s.subtreeCost / statements.fold<double>(0, (a, b) => a + b.subtreeCost),
    ];
    for (var i = 0; i < statements.length; i++) {
      expect(
        find.text(
          'Query ${i + 1}: Query cost (relative to the batch): '
          '${(costs[i] * 100).round()}%',
        ),
        findsOneWidget,
      );
    }
    for (final s in statements) {
      for (final node in s.root?.descendantsAndSelf ?? const <PlanNode>[]) {
        expect(find.byKey(Key('plan.node.${node.id}')), findsWidgets);
      }
    }
    expect(find.text('Estimated execution plan'), findsOneWidget);
  });

  testWidgets('actual plans show actual of estimated rows', (tester) async {
    final doc = PlanDocument(planFixture('actual_join.sqlplan'));
    await pumpPlan(tester, [doc]);
    final root = doc.plan!.statements.single.root!;
    expect(root.actualRows, isNotNull);
    expect(find.textContaining('${root.actualRows} of '), findsWidgets);
    expect(find.text('Actual execution plan'), findsOneWidget);
  });

  testWidgets('missing index hint and copy action', (tester) async {
    final doc = PlanDocument(planFixture('estimated_missing_index.sqlplan'));
    await pumpPlan(tester, [doc]);
    final mi = doc.plan!.statements.single.missingIndexes.single;
    expect(mi.impact, greaterThan(0));
    expect(find.byKey(const Key('plan.missingIndex')), findsOneWidget);
    expect(find.textContaining('OrderLines'), findsWidgets);
    expect(find.byKey(const Key('plan.copyIndex')), findsOneWidget);
  });

  testWidgets('invalid XML shows a readable error instead of crashing', (
    tester,
  ) async {
    await pumpPlan(tester, [PlanDocument('<nope/>')]);
    expect(
      find.textContaining('Could not read the execution plan'),
      findsOneWidget,
    );
  });

  test('operator icons per family', () {
    expect(
      operatorIcon('Clustered Index Seek', 'Clustered Index Seek'),
      Icons.search,
    );
    expect(operatorIcon('Table Scan', 'Table Scan'), Icons.table_rows);
    expect(operatorIcon('Hash Match', 'Inner Join'), Icons.join_inner);
    expect(operatorIcon('Hash Match', 'Aggregate'), Icons.functions);
    expect(operatorIcon('Nested Loops', 'Left Outer Join'), Icons.join_left);
    expect(operatorIcon('Sort', 'Sort'), Icons.sort);
  });

  testWidgets('Query menu lists commands with SSMS shortcuts', (tester) async {
    final factory = FakeSessionFactory();
    final container = await pumpApp(tester, factory: factory);
    final server = await connectDirectly(container, factory);
    expect(find.byType(MainWindow), findsOneWidget);
    // Commands needing a tab are disabled without one.
    await tester.tap(find.byKey(const Key('menu.Query')));
    await settle(tester, frames: 3);
    expect(find.text('Display Estimated Execution Plan'), findsOneWidget);
    expect(find.text('Ctrl+L'), findsOneWidget);
    expect(find.text('Ctrl+M'), findsOneWidget);
    expect(find.text('Ctrl+Shift+F'), findsOneWidget);
    expect(server.id, isNotEmpty);
  });
}
