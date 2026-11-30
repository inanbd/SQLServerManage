/// Kinds of Object Explorer nodes. Folders group children; leaves are
/// objects.
enum ExplorerNodeKind {
  server,
  databasesFolder,
  systemDatabasesFolder,
  database,
  tablesFolder,
  viewsFolder,
  programmabilityFolder,
  proceduresFolder,
  functionsFolder,
  tableValuedFunctionsFolder,
  scalarFunctionsFolder,
  table,
  view,
  procedure,
  function,
  columnsFolder,
  column,
  triggersFolder,
  trigger,
  sequencesFolder,
  sequence,
  synonymsFolder,
  synonym,
  typesFolder,
  userDefinedType,
  databaseSecurityFolder,
  schemasFolder,
  schema,
  securityFolder,
  loginsFolder,
  login,

  /// Placeholder for errors ("Failed to retrieve data …").
  message;

  bool get isFolder => switch (this) {
    databasesFolder ||
    systemDatabasesFolder ||
    tablesFolder ||
    viewsFolder ||
    programmabilityFolder ||
    proceduresFolder ||
    functionsFolder ||
    tableValuedFunctionsFolder ||
    scalarFunctionsFolder ||
    columnsFolder ||
    triggersFolder ||
    sequencesFolder ||
    synonymsFolder ||
    typesFolder ||
    databaseSecurityFolder ||
    schemasFolder ||
    securityFolder ||
    loginsFolder => true,
    _ => false,
  };

  bool get isExpandable => switch (this) {
    column ||
    login ||
    procedure ||
    function ||
    trigger ||
    sequence ||
    synonym ||
    userDefinedType ||
    schema ||
    message => false,
    _ => true,
  };

  /// Objects that can be scripted (Script As, Delete).
  bool get isSchemaObject => switch (this) {
    table ||
    view ||
    procedure ||
    function ||
    trigger ||
    sequence ||
    synonym ||
    userDefinedType ||
    schema => true,
    _ => false,
  };
}

/// One node of the Object Explorer tree. Children load lazily on first
/// expansion and are cached until refreshed.
class ExplorerNode {
  ExplorerNode({
    required this.id,
    required this.kind,
    required this.label,
    this.database,
    this.schema,
    this.name,
    this.detail,
    this.isPrimaryKey = false,
    this.isError = false,
  });

  /// Stable path-like id, unique within the tree.
  final String id;
  final ExplorerNodeKind kind;
  final String label;

  /// Database the node belongs to (null for server-level nodes).
  final String? database;
  final String? schema;

  /// Object name (table, view, login, column, ...).
  final String? name;

  /// Extra information, e.g. a function's type code.
  final String? detail;
  final bool isPrimaryKey;
  final bool isError;

  List<ExplorerNode>? children;
  bool expanded = false;
  bool loading = false;

  /// `[schema].[name]`-style display name for schema objects.
  String get qualifiedName =>
      schema == null ? (name ?? label) : '$schema.$name';
}
