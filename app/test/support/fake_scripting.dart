import 'dart:async';

import 'package:sqlserver_manage/src/data/database_session.dart';
import 'package:sqlserver_manage/src/scripting/scripting_service.dart';
import 'package:sqlserver_scripting/sqlserver_scripting.dart';
import 'package:sqlserver_scripting/sqlserver_scripting.dart' as pkg;

/// `dbo.Customers`: identity key, nullable text, decimal, computed column.
const customersTable = TableDefinition(
  schema: 'dbo',
  name: 'Customers',
  originalSchema: 'dbo',
  originalName: 'Customers',
  columns: [
    ColumnDefinition(
      name: 'Id',
      originalName: 'Id',
      dataType: 'int',
      isNullable: false,
      identity: IdentitySpec(),
    ),
    ColumnDefinition(
      name: 'Name',
      originalName: 'Name',
      dataType: 'nvarchar',
      maxLength: 100,
    ),
    ColumnDefinition(
      name: 'Balance',
      originalName: 'Balance',
      dataType: 'decimal',
      precision: 18,
      scale: 2,
    ),
    ColumnDefinition(
      name: 'Upper',
      originalName: 'Upper',
      dataType: 'nvarchar',
      maxLength: 100,
      computedExpression: '(upper([Name]))',
    ),
  ],
  primaryKey: KeyConstraint(
    name: 'PK_Customers',
    isPrimaryKey: true,
    isClustered: true,
    columns: [IndexColumn('Id')],
  ),
);

/// `dbo.Log`: no key at all.
const logTable = TableDefinition(
  schema: 'dbo',
  name: 'Log',
  originalSchema: 'dbo',
  originalName: 'Log',
  columns: [
    ColumnDefinition(name: 'At', originalName: 'At', dataType: 'datetime'),
    ColumnDefinition(
      name: 'Text',
      originalName: 'Text',
      dataType: 'nvarchar',
      maxLength: 200,
    ),
  ],
);

const defaultObjects = [
  ObjectRef('dbo', 'dbo', ScriptableObjectType.schema),
  ObjectRef('dbo', 'Customers', ScriptableObjectType.table),
  ObjectRef('dbo', 'Orders', ScriptableObjectType.table),
  ObjectRef('dbo', 'ActiveCustomers', ScriptableObjectType.view),
  ObjectRef('dbo', 'GetCustomer', ScriptableObjectType.procedure),
];

/// Scripting with canned catalog reads and recorded calls. Pure helpers
/// (actions per type, diff, change script text, row DML) use the real
/// package, which needs no server.
class FakeScriptingService extends ScriptingService {
  FakeScriptingService({
    Map<String, TableDefinition>? tables,
    this.objects = defaultObjects,
  }) : tables =
           tables ?? {'dbo.Customers': customersTable, 'dbo.Log': logTable};

  final Map<String, TableDefinition> tables;
  final List<ObjectRef> objects;

  final List<(ObjectRef, ScriptAction, ScriptOptions)> scripted = [];
  final List<(List<ObjectRef>, GenerateScriptsOptions)> generated = [];

  /// When set, generateScripts waits for it (to test cancellation).
  Completer<void>? generateGate;

  /// Last table passed to diffTables (what a save would create).
  TableDefinition? lastDiffTarget;

  @override
  Future<TableDefinition> readTable(
    DatabaseSession session,
    String schema,
    String name,
  ) async {
    final t = tables['$schema.$name'];
    if (t != null) return t;
    final target = lastDiffTarget;
    if (target != null && target.schema == schema && target.name == name) {
      // A table the designer just created: read it back as the server would.
      return tables['$schema.$name'] = TableDefinition(
        schema: schema,
        name: name,
        originalSchema: schema,
        originalName: name,
        columns: [
          for (final c in target.columns)
            ColumnDefinition(
              name: c.name,
              originalName: c.name,
              dataType: c.dataType,
              maxLength: c.maxLength,
              precision: c.precision,
              scale: c.scale,
              isNullable: c.isNullable,
              identity: c.identity,
            ),
        ],
        primaryKey: target.primaryKey,
      );
    }
    throw StateError('Table $schema.$name does not exist.');
  }

  @override
  Future<List<ObjectRef>> listObjects(
    DatabaseSession session, {
    Set<ScriptableObjectType>? types,
  }) async => [
    for (final o in objects)
      if (types == null || types.contains(o.type)) o,
  ];

  @override
  Future<String> scriptObject(
    DatabaseSession session,
    ObjectRef object,
    ScriptAction action, {
    ScriptOptions options = const ScriptOptions(),
  }) async {
    scripted.add((object, action, options));
    final use = options.useDatabase == null
        ? ''
        : 'USE [${options.useDatabase}]\nGO\n';
    return switch (action) {
      ScriptAction.drop =>
        '${use}DROP ${object.type.name.toUpperCase()} ${object.quotedName};\nGO\n',
      _ => '$use-- ${action.name} ${object.schema}.${object.name}\n',
    };
  }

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
  }) async {
    generated.add((objects, options));
    for (var i = 0; i < objects.length; i++) {
      onProgress?.call(i, objects.length, objects[i]);
      final gate = generateGate;
      if (gate != null) await gate.future;
      if (cancel?.isCancelled ?? false) throw const ScriptingCancelled();
    }
    return [for (final o in objects) '-- create ${o.schema}.${o.name}']
        .join('\n');
  }

  @override
  TableChangeScript diffTables(
    TableDefinition? original,
    TableDefinition updated,
  ) {
    lastDiffTarget = updated;
    return pkg.diffTables(original, updated);
  }

  @override
  String changeScriptText(TableChangeScript change) => change.script;

  @override
  RowEditing rowEditor(TableDefinition table) =>
      const PackageScriptingService().rowEditor(table);
}
