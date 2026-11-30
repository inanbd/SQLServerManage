import 'package:sqlserver_scripting/sqlserver_scripting.dart';

/// Data types offered in the designer's type list (SSMS order and
/// defaults).
const designerTypeChoices = [
  'bigint',
  'binary(50)',
  'bit',
  'char(10)',
  'date',
  'datetime',
  'datetime2(7)',
  'datetimeoffset(7)',
  'decimal(18, 0)',
  'float',
  'geography',
  'geometry',
  'hierarchyid',
  'image',
  'int',
  'money',
  'nchar(10)',
  'ntext',
  'numeric(18, 0)',
  'nvarchar(50)',
  'nvarchar(MAX)',
  'real',
  'smalldatetime',
  'smallint',
  'smallmoney',
  'sql_variant',
  'text',
  'time(7)',
  'timestamp',
  'tinyint',
  'uniqueidentifier',
  'varbinary(50)',
  'varbinary(MAX)',
  'varchar(50)',
  'varchar(MAX)',
  'xml',
];

const _lengthTypes = {
  'char',
  'varchar',
  'nchar',
  'nvarchar',
  'binary',
  'varbinary',
};
const _maxTypes = {'varchar', 'nvarchar', 'varbinary'};
const _scaleTypes = {'datetime2', 'time', 'datetimeoffset'};
const _plainTypes = {
  'bigint',
  'bit',
  'date',
  'datetime',
  'float',
  'geography',
  'geometry',
  'hierarchyid',
  'image',
  'int',
  'money',
  'ntext',
  'real',
  'smalldatetime',
  'smallint',
  'smallmoney',
  'sql_variant',
  'sysname',
  'text',
  'timestamp',
  'rowversion',
  'tinyint',
  'uniqueidentifier',
  'xml',
};

/// Display text for a column's type in the designer (SSMS style:
/// `nvarchar(50)`, `varchar(MAX)`, `decimal(18, 2)`).
String typeText(ColumnDefinition c) {
  if (c.typeSchema != null && c.typeSchema != 'sys') return c.typeDeclaration;
  final t = c.dataType.toLowerCase();
  if (_lengthTypes.contains(t)) {
    final len = c.maxLength ?? 1;
    return '$t(${len < 0 ? 'MAX' : len})';
  }
  if (t == 'decimal' || t == 'numeric') {
    return '$t(${c.precision ?? 18}, ${c.scale ?? 0})';
  }
  if (_scaleTypes.contains(t)) return '$t(${c.scale ?? 7})';
  if (t == 'float' && c.precision != null && c.precision != 53) {
    return 'float(${c.precision})';
  }
  return t;
}

/// Applies a typed type declaration to [column]: `nvarchar(50)`,
/// `varchar(max)`, `decimal(10,2)`, `datetime2`, `[dbo].[Phone]`.
/// Throws [FormatException] with a user-facing message when invalid.
ColumnDefinition applyTypeText(ColumnDefinition column, String text) {
  final source = text.trim();
  if (source.isEmpty) throw const FormatException('Enter a data type.');

  // User-defined (alias) type: [schema].[name] or schema.name.
  final udt = RegExp(r'^\[?([^\]\.\(]+)\]?\.\[?([^\]\.\(]+)\]?$')
      .firstMatch(source);
  if (udt != null && udt[1]!.toLowerCase() != 'sys') {
    return column.copyWith(
      dataType: udt[2]!,
      typeSchema: udt[1]!,
      clearMaxLength: true,
      clearPrecisionScale: true,
    );
  }

  final m = RegExp(r'^\[?([A-Za-z_0-9]+)\]?\s*(?:\(\s*([^)]*)\))?$')
      .firstMatch(source);
  if (m == null) throw FormatException('"$source" is not a valid data type.');
  var name = m[1]!.toLowerCase();
  if (name == 'rowversion') name = 'timestamp';
  final args = m[2]
      ?.split(',')
      .map((a) => a.trim())
      .where((a) => a.isNotEmpty)
      .toList();

  int parse(String v, String what, int min, int max) {
    final n = int.tryParse(v);
    if (n == null || n < min || n > max) {
      throw FormatException('$what must be between $min and $max.');
    }
    return n;
  }

  ColumnDefinition base() => ColumnDefinition(
    name: column.name,
    dataType: name,
    isNullable: column.isNullable,
    identity: column.identity,
    computedExpression: column.computedExpression,
    isPersisted: column.isPersisted,
    defaultConstraint: column.defaultConstraint,
    collation: column.collation,
    isRowGuidCol: column.isRowGuidCol,
    isSparse: column.isSparse,
    description: column.description,
  ).copyWithOriginal(column.originalName);

  if (_lengthTypes.contains(name)) {
    var length = name.startsWith('n')
        ? 10
        : (name.contains('binary') ? 50 : 10);
    if (name == 'varchar' || name == 'nvarchar' || name == 'varbinary') {
      length = 50;
    }
    if (args != null && args.isNotEmpty) {
      if (args.length != 1) {
        throw FormatException('$name takes one length.');
      }
      if (args.first.toLowerCase() == 'max') {
        if (!_maxTypes.contains(name)) {
          throw FormatException('$name does not support MAX.');
        }
        length = -1;
      } else {
        final limit = name.startsWith('n') ? 4000 : 8000;
        length = parse(args.first, 'The length of $name', 1, limit);
      }
    }
    return base().copyWith(maxLength: length);
  }
  if (name == 'decimal' || name == 'numeric') {
    var precision = 18, scale = 0;
    if (args != null && args.isNotEmpty) {
      precision = parse(args[0], 'Precision', 1, 38);
      if (args.length > 1) scale = parse(args[1], 'Scale', 0, precision);
      if (args.length > 2) {
        throw FormatException('$name takes precision and scale.');
      }
    }
    return base().copyWith(precision: precision, scale: scale);
  }
  if (_scaleTypes.contains(name)) {
    var scale = 7;
    if (args != null && args.isNotEmpty) {
      scale = parse(args.first, 'The scale of $name', 0, 7);
    }
    return base().copyWith(scale: scale);
  }
  if (name == 'float') {
    if (args != null && args.isNotEmpty) {
      return base().copyWith(
        precision: parse(args.first, 'Float precision', 1, 53),
      );
    }
    return base();
  }
  if (_plainTypes.contains(name)) {
    if (args != null && args.isNotEmpty) {
      throw FormatException('$name does not take a length.');
    }
    return base();
  }
  // Unknown name: assume a user-defined type in dbo.
  if (args == null) {
    return column.copyWith(
      dataType: m[1]!,
      typeSchema: 'dbo',
      clearMaxLength: true,
      clearPrecisionScale: true,
    );
  }
  throw FormatException('"$source" is not a valid data type.');
}

extension on ColumnDefinition {
  /// Rebuilds the column keeping its [originalName] (copyWith keeps it, the
  /// constructor doesn't).
  ColumnDefinition copyWithOriginal(String? originalName) => ColumnDefinition(
    name: name,
    originalName: originalName,
    dataType: dataType,
    isNullable: isNullable,
    identity: identity,
    computedExpression: computedExpression,
    isPersisted: isPersisted,
    defaultConstraint: defaultConstraint,
    collation: collation,
    isRowGuidCol: isRowGuidCol,
    isSparse: isSparse,
    description: description,
  );
}
