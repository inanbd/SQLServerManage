import 'package:sqlserver_tds/sqlserver_tds.dart';

import '../data/database_session.dart';
import 'explorer_node.dart';

/// "Select Top 1000 Rows" for Object Explorer nodes (three-part names, so
/// it runs on the explorer session). Other scripts come from
/// `sqlserver_scripting` (see `explorer_menu.dart`).
class ExplorerScripts {
  const ExplorerScripts(this.session);

  final DatabaseSession session;

  String _threePartName(ExplorerNode node) =>
      '${quoteIdentifier(node.database!)}.${quoteIdentifier(node.schema!)}'
      '.${quoteIdentifier(node.name!)}';

  /// SSMS's "Select Top 1000 Rows" script, listing every column.
  Future<String> selectTopRows(ExplorerNode node, {int top = 1000}) async {
    final db = quoteIdentifier(node.database!);
    final result = await session.query('''
SELECT c.name
FROM $db.sys.columns AS c
WHERE c.object_id = OBJECT_ID(${quoteString(_threePartName(node))})
ORDER BY c.column_id;''');
    final columns = [for (final r in result.first.rows) r[0] as String];
    final list = columns.isEmpty
        ? '*'
        : [
            quoteIdentifier(columns.first),
            for (final c in columns.skip(1)) '      ,${quoteIdentifier(c)}',
          ].join('\n');
    return '/****** Script for SelectTopNRows command from SQLServerManage ******/\n'
        'SELECT TOP ($top) $list\n'
        '  FROM ${_threePartName(node)}';
  }
}
