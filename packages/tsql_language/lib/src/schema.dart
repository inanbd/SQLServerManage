/// Snapshot of server metadata that completion works against.
///
/// The app loads it (lazily, per database) and passes the current snapshot
/// to [completeTsql]; the engine itself never talks to a server.
class SchemaSnapshot {
  const SchemaSnapshot({
    this.databases = const [],
    this.objects = const {},
    this.currentDatabase,
  });

  /// Names of all databases on the server.
  final List<String> databases;

  /// Objects per database name (case-insensitive lookup via [objectsIn]).
  /// A database missing here simply has not been loaded yet.
  final Map<String, List<SchemaObject>> objects;

  /// Database the editor is connected to (`USE` target).
  final String? currentDatabase;

  List<SchemaObject> objectsIn(String? database) {
    final db = database ?? currentDatabase;
    if (db == null) return const [];
    for (final entry in objects.entries) {
      if (entry.key.toLowerCase() == db.toLowerCase()) return entry.value;
    }
    return const [];
  }

  SchemaSnapshot copyWith({
    List<String>? databases,
    Map<String, List<SchemaObject>>? objects,
    String? currentDatabase,
  }) =>
      SchemaSnapshot(
        databases: databases ?? this.databases,
        objects: objects ?? this.objects,
        currentDatabase: currentDatabase ?? this.currentDatabase,
      );
}

enum SchemaObjectKind {
  table,
  view,
  procedure,
  scalarFunction,
  tableFunction,
  synonym;

  bool get isTableLike =>
      this == table || this == view || this == tableFunction || this == synonym;
}

/// A table, view, procedure or function.
class SchemaObject {
  const SchemaObject({
    required this.schema,
    required this.name,
    required this.kind,
    this.columns = const [],
  });

  final String schema;
  final String name;
  final SchemaObjectKind kind;

  /// Columns (tables, views, table-valued functions) or parameters
  /// (procedures, functions; names start with `@`).
  final List<SchemaColumn> columns;

  String get qualifiedName => '$schema.$name';
}

class SchemaColumn {
  const SchemaColumn(this.name, this.type, {this.nullable = true});

  final String name;

  /// Declared type, e.g. `nvarchar(50)`.
  final String type;
  final bool nullable;
}
