/// Definitions of SQL Server objects as read from the catalog (and as
/// edited by the table designer).
library;

import 'package:sqlserver_tds/sqlserver_tds.dart' show quoteIdentifier;

/// Kinds of objects that can be scripted.
enum ScriptableObjectType {
  table,
  view,
  procedure,
  scalarFunction,
  tableFunction,
  trigger,
  schema,
  sequence,
  synonym,
  userDefinedType;

  /// Whether the object's body is a SQL module (sys.sql_modules).
  bool get isModule =>
      this == view ||
      this == procedure ||
      this == scalarFunction ||
      this == tableFunction ||
      this == trigger;
}

/// Reference to an object in the current database.
class ObjectRef {
  const ObjectRef(this.schema, this.name, this.type);

  /// Owning schema; for [ScriptableObjectType.schema] the schema name itself.
  final String schema;
  final String name;
  final ScriptableObjectType type;

  /// `[schema].[name]`, or `[name]` for schemas.
  String get quotedName => type == ScriptableObjectType.schema
      ? quoteIdentifier(name)
      : '${quoteIdentifier(schema)}.${quoteIdentifier(name)}';

  @override
  bool operator ==(Object other) =>
      other is ObjectRef &&
      other.schema.toLowerCase() == schema.toLowerCase() &&
      other.name.toLowerCase() == name.toLowerCase() &&
      other.type == type;

  @override
  int get hashCode =>
      Object.hash(schema.toLowerCase(), name.toLowerCase(), type);

  @override
  String toString() => '$type $schema.$name';
}

class IdentitySpec {
  const IdentitySpec({this.seed = 1, this.increment = 1});
  final int seed;
  final int increment;

  @override
  bool operator ==(Object other) =>
      other is IdentitySpec &&
      other.seed == seed &&
      other.increment == increment;

  @override
  int get hashCode => Object.hash(seed, increment);
}

class DefaultConstraint {
  const DefaultConstraint({required this.name, required this.definition});

  /// Constraint name; `null` lets the server generate one.
  final String? name;

  /// Expression as stored, e.g. `((0))` or `(getdate())`.
  final String definition;
}

class ColumnDefinition {
  const ColumnDefinition({
    required this.name,
    required this.dataType,
    this.originalName,
    this.typeSchema,
    this.baseType,
    this.maxLength,
    this.precision,
    this.scale,
    this.isNullable = true,
    this.identity,
    this.computedExpression,
    this.isPersisted = false,
    this.defaultConstraint,
    this.collation,
    this.isRowGuidCol = false,
    this.isSparse = false,
    this.description,
  });

  final String name;

  /// Name the column had when read from the server; `null` for columns
  /// added in the designer. Lets the designer tell renames from drop+add.
  final String? originalName;

  /// Base type name in lower case: `int`, `nvarchar`, `decimal`, ...
  /// For alias/user-defined types, the type's own name with [typeSchema].
  final String dataType;
  final String? typeSchema;

  /// System type behind an alias type (e.g. `varchar` for `[dbo].[Code]`);
  /// `null` for system types.
  final String? baseType;

  /// Length in characters for (n)char/(n)varchar, bytes for (var)binary;
  /// `-1` means `max`. `null` when the type has no length.
  final int? maxLength;
  final int? precision;
  final int? scale;
  final bool isNullable;
  final IdentitySpec? identity;

  /// Computed column expression (as stored, e.g. `([Qty]*[Price])`).
  final String? computedExpression;
  final bool isPersisted;
  final DefaultConstraint? defaultConstraint;

  /// Explicit collation (only for character types; `null` = database
  /// default).
  final String? collation;
  final bool isRowGuidCol;
  final bool isSparse;

  /// `MS_Description` extended property.
  final String? description;

  bool get isComputed => computedExpression != null;

  /// `rowversion`/`timestamp` columns are maintained by the server.
  bool get isRowVersion => dataType == 'timestamp' || dataType == 'rowversion';

  /// Whether users can write this column (insert/update).
  bool get isWritable => !isComputed && !isRowVersion && identity == null;

  /// Type as declared in T-SQL: `nvarchar(50)`, `decimal(18,2)`,
  /// `varbinary(max)`, `datetime2(3)`, `[dbo].[Phone]`.
  String get typeDeclaration {
    if (typeSchema != null && typeSchema != 'sys') {
      return '${quoteIdentifier(typeSchema!)}.${quoteIdentifier(dataType)}';
    }
    return _declare(dataType);
  }

  /// Like [typeDeclaration] but with alias types resolved to their system
  /// type (`varchar(10)` for `[dbo].[Code]`), e.g. for table variables.
  String get systemTypeDeclaration =>
      baseType != null ? _declare(baseType!) : typeDeclaration;

  String _declare(String dataType) {
    final len =
        maxLength == null ? null : (maxLength! < 0 ? 'max' : '$maxLength');
    switch (dataType) {
      case 'char' ||
            'varchar' ||
            'nchar' ||
            'nvarchar' ||
            'binary' ||
            'varbinary':
        return '$dataType(${len ?? 1})';
      case 'decimal' || 'numeric':
        return '$dataType(${precision ?? 18},${scale ?? 0})';
      case 'datetime2' || 'time' || 'datetimeoffset':
        return scale == null ? dataType : '$dataType($scale)';
      case 'float':
        return precision == null || precision == 53
            ? 'float'
            : 'float($precision)';
      default:
        return dataType;
    }
  }

  ColumnDefinition copyWith({
    String? name,
    String? dataType,
    String? typeSchema,
    int? maxLength,
    bool clearMaxLength = false,
    int? precision,
    int? scale,
    bool clearPrecisionScale = false,
    bool? isNullable,
    IdentitySpec? identity,
    bool clearIdentity = false,
    String? computedExpression,
    bool clearComputed = false,
    bool? isPersisted,
    DefaultConstraint? defaultConstraint,
    bool clearDefault = false,
    String? collation,
    bool clearCollation = false,
    bool? isRowGuidCol,
    bool? isSparse,
    String? description,
    bool clearDescription = false,
  }) {
    return ColumnDefinition(
      name: name ?? this.name,
      originalName: originalName,
      dataType: dataType ?? this.dataType,
      typeSchema: typeSchema ?? this.typeSchema,
      baseType: dataType != null ? null : baseType,
      maxLength: clearMaxLength ? null : (maxLength ?? this.maxLength),
      precision: clearPrecisionScale ? null : (precision ?? this.precision),
      scale: clearPrecisionScale ? null : (scale ?? this.scale),
      isNullable: isNullable ?? this.isNullable,
      identity: clearIdentity ? null : (identity ?? this.identity),
      computedExpression: clearComputed
          ? null
          : (computedExpression ?? this.computedExpression),
      isPersisted: isPersisted ?? this.isPersisted,
      defaultConstraint:
          clearDefault ? null : (defaultConstraint ?? this.defaultConstraint),
      collation: clearCollation ? null : (collation ?? this.collation),
      isRowGuidCol: isRowGuidCol ?? this.isRowGuidCol,
      isSparse: isSparse ?? this.isSparse,
      description: clearDescription ? null : (description ?? this.description),
    );
  }
}

/// A column in a key or index.
class IndexColumn {
  const IndexColumn(this.name, {this.descending = false});
  final String name;
  final bool descending;

  @override
  bool operator ==(Object other) =>
      other is IndexColumn &&
      other.name.toLowerCase() == name.toLowerCase() &&
      other.descending == descending;

  @override
  int get hashCode => Object.hash(name.toLowerCase(), descending);
}

/// PRIMARY KEY or UNIQUE constraint.
class KeyConstraint {
  const KeyConstraint({
    required this.name,
    required this.columns,
    this.isPrimaryKey = false,
    this.isClustered = false,
  });

  final String name;
  final List<IndexColumn> columns;
  final bool isPrimaryKey;
  final bool isClustered;
}

enum ReferentialAction {
  noAction('NO ACTION'),
  cascade('CASCADE'),
  setNull('SET NULL'),
  setDefault('SET DEFAULT');

  const ReferentialAction(this.sql);
  final String sql;
}

class ForeignKeyDefinition {
  const ForeignKeyDefinition({
    required this.name,
    required this.columns,
    required this.referencedSchema,
    required this.referencedTable,
    required this.referencedColumns,
    this.onDelete = ReferentialAction.noAction,
    this.onUpdate = ReferentialAction.noAction,
    this.isDisabled = false,
    this.isNotTrusted = false,
  });

  final String name;
  final List<String> columns;
  final String referencedSchema;
  final String referencedTable;
  final List<String> referencedColumns;
  final ReferentialAction onDelete;
  final ReferentialAction onUpdate;
  final bool isDisabled;
  final bool isNotTrusted;
}

class CheckConstraintDefinition {
  const CheckConstraintDefinition({
    required this.name,
    required this.definition,
    this.isDisabled = false,
  });

  final String name;

  /// Expression as stored, e.g. `([Total]>=(0))`.
  final String definition;
  final bool isDisabled;
}

/// An index that is not backing a PRIMARY KEY/UNIQUE constraint.
class IndexDefinition {
  const IndexDefinition({
    required this.name,
    required this.keyColumns,
    this.includedColumns = const [],
    this.isUnique = false,
    this.isClustered = false,
    this.isColumnstore = false,
    this.filter,
  });

  final String name;
  final List<IndexColumn> keyColumns;
  final List<String> includedColumns;
  final bool isUnique;
  final bool isClustered;
  final bool isColumnstore;

  /// Filter predicate as stored, e.g. `([Deleted]=(0))`.
  final String? filter;
}

class TableDefinition {
  const TableDefinition({
    required this.schema,
    required this.name,
    required this.columns,
    this.originalSchema,
    this.originalName,
    this.primaryKey,
    this.uniqueConstraints = const [],
    this.foreignKeys = const [],
    this.checkConstraints = const [],
    this.indexes = const [],
    this.triggers = const [],
    this.description,
  });

  final String schema;
  final String name;

  /// Schema/name when read from the server; `null` for new tables.
  final String? originalSchema;
  final String? originalName;

  final List<ColumnDefinition> columns;
  final KeyConstraint? primaryKey;
  final List<KeyConstraint> uniqueConstraints;
  final List<ForeignKeyDefinition> foreignKeys;
  final List<CheckConstraintDefinition> checkConstraints;
  final List<IndexDefinition> indexes;

  /// DML triggers on the table (scripted with their definitions).
  final List<ModuleDefinition> triggers;

  /// `MS_Description` extended property.
  final String? description;

  bool get isNew => originalName == null;
  String get quotedName =>
      '${quoteIdentifier(schema)}.${quoteIdentifier(name)}';

  ColumnDefinition? column(String name) {
    for (final c in columns) {
      if (c.name.toLowerCase() == name.toLowerCase()) return c;
    }
    return null;
  }

  TableDefinition copyWith({
    String? schema,
    String? name,
    List<ColumnDefinition>? columns,
    KeyConstraint? primaryKey,
    bool clearPrimaryKey = false,
    List<KeyConstraint>? uniqueConstraints,
    List<ForeignKeyDefinition>? foreignKeys,
    List<CheckConstraintDefinition>? checkConstraints,
    List<IndexDefinition>? indexes,
    List<ModuleDefinition>? triggers,
    String? description,
    bool clearDescription = false,
  }) {
    return TableDefinition(
      schema: schema ?? this.schema,
      name: name ?? this.name,
      originalSchema: originalSchema,
      originalName: originalName,
      columns: columns ?? this.columns,
      primaryKey: clearPrimaryKey ? null : (primaryKey ?? this.primaryKey),
      uniqueConstraints: uniqueConstraints ?? this.uniqueConstraints,
      foreignKeys: foreignKeys ?? this.foreignKeys,
      checkConstraints: checkConstraints ?? this.checkConstraints,
      indexes: indexes ?? this.indexes,
      triggers: triggers ?? this.triggers,
      description: clearDescription ? null : (description ?? this.description),
    );
  }
}

/// A view, procedure, function or trigger with its source text.
class ModuleDefinition {
  const ModuleDefinition({
    required this.schema,
    required this.name,
    required this.type,
    required this.definition,
    this.usesAnsiNulls = true,
    this.usesQuotedIdentifier = true,
    this.parentTable,
    this.isDisabled = false,
  });

  final String schema;
  final String name;
  final ScriptableObjectType type;

  /// Source as stored in sys.sql_modules (starts with CREATE ...); `null`
  /// when the module is encrypted.
  final String? definition;
  final bool usesAnsiNulls;
  final bool usesQuotedIdentifier;

  /// `[schema].[table]` for triggers.
  final String? parentTable;
  final bool isDisabled;

  ObjectRef get ref => ObjectRef(schema, name, type);
}
