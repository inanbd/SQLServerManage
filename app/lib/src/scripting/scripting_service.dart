import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sqlserver_scripting/sqlserver_scripting.dart';
import 'package:sqlserver_scripting/sqlserver_scripting.dart' as pkg;

import '../data/database_session.dart';

/// Row-edit DML for one table (mirrors the package's [RowEditor] so tests
/// can substitute a fake).
abstract interface class RowEditing {
  /// `SELECT TOP (n)` over the table, columns in table order.
  String selectTop(int n);

  /// Whether rows are identified by a key (otherwise by all values).
  bool get hasKey;

  EditCommand update(
    Map<String, Object?> original,
    Map<String, Object?> changes,
  );
  EditCommand insert(Map<String, Object?> values);
  EditCommand delete(Map<String, Object?> original);
}

/// Everything the app needs from `sqlserver_scripting`, behind one
/// interface so widget tests run against a fake.
///
/// Every method that reads the catalog takes a [DatabaseSession] connected
/// to the object's database.
abstract class ScriptingService {
  const ScriptingService();

  Future<TableDefinition> readTable(
    DatabaseSession session,
    String schema,
    String name,
  );

  Future<List<ObjectRef>> listObjects(
    DatabaseSession session, {
    Set<ScriptableObjectType>? types,
  });

  /// "Script X as" for one object.
  Future<String> scriptObject(
    DatabaseSession session,
    ObjectRef object,
    ScriptAction action, {
    ScriptOptions options = const ScriptOptions(),
  });

  /// Actions offered for [type], in menu order.
  List<ScriptAction> actionsFor(ScriptableObjectType type);

  /// The Generate Scripts wizard's output. Throws [ScriptingCancelled]
  /// after [cancel] is triggered.
  Future<String> generateScripts(
    DatabaseSession session,
    List<ObjectRef> objects, {
    GenerateScriptsOptions options = const GenerateScriptsOptions(),
    ScriptProgress? onProgress,
    GenerateScriptsCancel? cancel,
  });

  /// Designer change script from [original] (null for a new table).
  TableChangeScript diffTables(
    TableDefinition? original,
    TableDefinition updated,
  );

  /// The change as one runnable script (transaction included).
  String changeScriptText(TableChangeScript change);

  RowEditing rowEditor(TableDefinition table);
}

/// [SqlRunner] over a [DatabaseSession].
SqlRunner runnerFor(DatabaseSession session) =>
    (sql, {parameters}) => session.query(sql, parameters: parameters);

/// Production implementation backed by `sqlserver_scripting`.
class PackageScriptingService extends ScriptingService {
  const PackageScriptingService();

  SchemaReader _reader(DatabaseSession session) =>
      SchemaReader(runnerFor(session));

  @override
  Future<TableDefinition> readTable(
    DatabaseSession session,
    String schema,
    String name,
  ) => _reader(session).readTable(schema, name);

  @override
  Future<List<ObjectRef>> listObjects(
    DatabaseSession session, {
    Set<ScriptableObjectType>? types,
  }) => _reader(session).listObjects(types: types);

  @override
  Future<String> scriptObject(
    DatabaseSession session,
    ObjectRef object,
    ScriptAction action, {
    ScriptOptions options = const ScriptOptions(),
  }) => pkg.scriptObject(_reader(session), object, action, options: options);

  @override
  List<ScriptAction> actionsFor(ScriptableObjectType type) =>
      pkg.scriptActionsFor(type);

  @override
  Future<String> generateScripts(
    DatabaseSession session,
    List<ObjectRef> objects, {
    GenerateScriptsOptions options = const GenerateScriptsOptions(),
    ScriptProgress? onProgress,
    GenerateScriptsCancel? cancel,
  }) => pkg.generateScripts(
    _reader(session),
    objects,
    options: options,
    onProgress: onProgress,
    cancel: cancel,
  );

  @override
  TableChangeScript diffTables(
    TableDefinition? original,
    TableDefinition updated,
  ) => pkg.diffTables(original, updated);

  @override
  String changeScriptText(TableChangeScript change) => change.script;

  @override
  RowEditing rowEditor(TableDefinition table) =>
      _PackageRowEditing(RowEditor(table));
}

class _PackageRowEditing implements RowEditing {
  _PackageRowEditing(this._editor);
  final RowEditor _editor;

  @override
  String selectTop(int n) => _editor.selectTop(n);

  @override
  bool get hasKey => _editor.hasKey;

  @override
  EditCommand update(
    Map<String, Object?> original,
    Map<String, Object?> changes,
  ) => _editor.update(original, changes);

  @override
  EditCommand insert(Map<String, Object?> values) => _editor.insert(values);

  @override
  EditCommand delete(Map<String, Object?> original) => _editor.delete(original);
}

/// The scripting implementation. Tests override it with a fake.
final scriptingServiceProvider = Provider<ScriptingService>(
  (ref) => const PackageScriptingService(),
);

/// Maps an Object Explorer function type code (`sys.objects.type`) to the
/// scriptable kind.
ScriptableObjectType functionTypeFor(String? typeCode) =>
    switch (typeCode?.trim()) {
      'IF' || 'TF' || 'FT' => ScriptableObjectType.tableFunction,
      _ => ScriptableObjectType.scalarFunction,
    };

/// SSMS's names for object kinds in "Script X as" menus.
String scriptableTypeLabel(ScriptableObjectType type) => switch (type) {
  ScriptableObjectType.table => 'Table',
  ScriptableObjectType.view => 'View',
  ScriptableObjectType.procedure => 'Stored Procedure',
  ScriptableObjectType.scalarFunction ||
  ScriptableObjectType.tableFunction => 'Function',
  ScriptableObjectType.trigger => 'Trigger',
  ScriptableObjectType.schema => 'Schema',
  ScriptableObjectType.sequence => 'Sequence',
  ScriptableObjectType.synonym => 'Synonym',
  ScriptableObjectType.userDefinedType => 'User-Defined Type',
};

/// SSMS's menu label for a script action ("CREATE To", ...).
String scriptActionLabel(ScriptAction action) => '${action.label} To';
