// Showplan parsing against plans captured from SQL Server 2022
// (test/fixtures/*.sqlplan).
import 'dart:io';

import 'package:test/test.dart';
import 'package:tsql_language/tsql_language.dart';

String fixture(String name) =>
    File('test/fixtures/$name').readAsStringSync();

void main() {
  group('estimated plan (two statements)', () {
    late ShowPlan plan;
    setUpAll(() => plan = ShowPlan.parse(fixture('estimated.sqlplan')));

    test('statements, types and relative costs', () {
      expect(plan.isActual, isFalse);
      expect(plan.statements.length, 2);
      final first = plan.statements.first;
      expect(first.type, 'SELECT');
      expect(first.text, startsWith('SELECT c.Name, COUNT(*) AS Orders'));
      final total = plan.statements
          .fold<double>(0, (sum, s) => sum + s.costPercentOfBatch);
      expect(total, closeTo(100, 0.01));
      expect(first.subtreeCost, greaterThan(0));
      expect(first.properties, contains('Compile Time'));
    });

    test('operator tree with costs that add up', () {
      final root = plan.statements.first.root!;
      expect(root.physicalOp, 'Sort');
      expect(root.id, 0);
      final all = root.descendantsAndSelf.toList();
      expect(all.map((n) => n.physicalOp),
          containsAll(['Sort', 'Stream Aggregate', 'Nested Loops']));
      final percent =
          all.fold<double>(0, (sum, n) => sum + n.costPercent);
      expect(percent, closeTo(100, 0.5));
      for (final n in all) {
        expect(n.operatorCost, greaterThanOrEqualTo(0));
        expect(n.actualRows, isNull);
      }
    });

    test('objects, predicates and output columns', () {
      final nodes = plan.statements.first.root!.descendantsAndSelf.toList();
      final customers = nodes.firstWhere(
          (n) => n.objectName?.contains('[Customers]') ?? false);
      expect(customers.objectName, '[Sales].[dbo].[Customers]');
      expect(customers.indexName, startsWith('[PK__Customer'));
      expect(nodes.any((n) => n.predicate != null), isTrue);
      expect(plan.statements.first.root!.outputColumns,
          contains('[c].Name'));
    });
  });

  group('actual plans', () {
    test('runtime counters', () {
      final plan = ShowPlan.parse(fixture('actual_1.sqlplan'));
      expect(plan.isActual, isTrue);
      final root = plan.statements.single.root!;
      expect(root.actualRows, 6);
      expect(root.actualExecutions, 1);
      expect(root.flowRows, 6);
      expect(plan.statements.single.properties,
          contains('Query Elapsed Time (ms)'));
    });

    test('missing index suggestion', () {
      final plan = ShowPlan.parse(fixture('missing_index_actual.sqlplan'));
      final mi = plan.statements.single.missingIndexes;
      expect(mi, isNotEmpty);
      final best = mi.first;
      expect(best.impact, greaterThan(90));
      expect(best.table, '[BigOrders]');
      expect(best.equalityColumns, ['[CustomerId]']);
      expect(best.inequalityColumns, ['[OrderDate]']);
      expect(best.includeColumns, containsAll(['[Id]', '[Total]']));
      expect(best.createStatement,
          contains('ON [Sales].[dbo].[BigOrders] ([CustomerId], [OrderDate])'));
      expect(best.createStatement, contains('INCLUDE ([Id], [Total])'));
      final nodes = plan.statements.single.root!.descendantsAndSelf;
      expect(nodes.map((n) => n.physicalOp), contains('Table Scan'));
      final seek = nodes.firstWhere(
          (n) => n.physicalOp == 'Clustered Index Seek');
      expect(seek.seekPredicate, isNotNull);
    });
  });

  test('detection and errors', () {
    expect(ShowPlan.looksLikeShowPlan(fixture('actual_2.sqlplan')), isTrue);
    expect(ShowPlan.looksLikeShowPlan('<a/>'), isFalse);
    expect(() => ShowPlan.parse('<a/>'), throwsFormatException);
    expect(() => ShowPlan.parse('not xml'), throwsFormatException);
  });
}
