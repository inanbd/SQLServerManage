import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sqlserver_tds/sqlserver_tds.dart';
import 'package:tsql_language/tsql_language.dart';

import '../data/database_session.dart';

/// IntelliSense metadata per server, shared by the server's query tabs.
///
/// Loading is lazy: database names on first use, a database's objects the
/// first time completion needs them. Loads run on whichever tab session asks
/// (queued behind its running query by the driver) and never block typing.
class IntelliSenseCache extends ChangeNotifier {
  final Map<String, _ServerMetadata> _servers = {};

  _ServerMetadata _server(String serverId) =>
      _servers.putIfAbsent(serverId, _ServerMetadata.new);

  /// Whether completion has been used for [serverId] (then database
  /// switches prefetch the new database).
  bool isActive(String serverId) => _servers.containsKey(serverId);

  /// Snapshot of what is loaded so far for [serverId].
  SchemaSnapshot snapshot(String serverId, String currentDatabase) {
    final s = _servers[serverId];
    if (s == null) return SchemaSnapshot(currentDatabase: currentDatabase);
    return SchemaSnapshot(
      databases: s.databases ?? const [],
      objects: Map.unmodifiable(s.objects),
      currentDatabase: currentDatabase,
    );
  }

  /// Whether [database]'s objects are loaded (or loading).
  bool isLoaded(String serverId, String database) {
    final s = _servers[serverId];
    return s != null && s.loading.containsKey(database.toLowerCase());
  }

  /// Ensures database names and [database]'s objects are loaded. Completes
  /// when both are available; errors are swallowed (completion just has
  /// less to offer).
  Future<void> ensureLoaded(
    String serverId,
    String database,
    Future<DatabaseSession?> Function() session,
  ) {
    final s = _server(serverId);
    final futures = <Future<void>>[
      s.databasesLoading ??= _loadDatabases(s, session),
      s.loading.putIfAbsent(
        database.toLowerCase(),
        () => _loadObjects(s, database, session),
      ),
    ];
    return Future.wait(futures).then((_) {});
  }

  /// Forgets everything loaded for [serverId] ("Refresh IntelliSense Cache").
  void refresh(String serverId) {
    if (_servers.remove(serverId) != null) notifyListeners();
  }

  Future<void> _loadDatabases(
    _ServerMetadata s,
    Future<DatabaseSession?> Function() sessionFor,
  ) async {
    try {
      final session = await sessionFor();
      if (session == null) return;
      final r = await session.query(SchemaQueries.databases);
      s.databases = [
        for (final row in r.first.rows)
          if (row.isNotEmpty && row[0] is String) row[0] as String,
      ];
      notifyListeners();
    } catch (e) {
      debugPrint('IntelliSense: could not load databases: $e');
      s.databases ??= const [];
    }
  }

  Future<void> _loadObjects(
    _ServerMetadata s,
    String database,
    Future<DatabaseSession?> Function() sessionFor,
  ) async {
    try {
      final session = await sessionFor();
      if (session == null) return;
      final r = await session.query(SchemaQueries.objects(database));
      s.objects[database] = SchemaQueries.parseObjects(r);
      notifyListeners();
    } catch (e) {
      debugPrint('IntelliSense: could not load $database: $e');
      s.objects[database] = const [];
    }
  }
}

class _ServerMetadata {
  List<String>? databases;
  Future<void>? databasesLoading;
  final Map<String, List<SchemaObject>> objects = {};

  /// Keyed by lower-cased database name.
  final Map<String, Future<void>> loading = {};
}

/// Catalog queries used to build IntelliSense metadata.
abstract final class SchemaQueries {
  static const databases =
      'SELECT name FROM sys.databases '
      'WHERE state = 0 AND HAS_DBACCESS(name) = 1 ORDER BY name;';

  /// One batch returning tables/views/TVFs with columns, then procedures
  /// and functions with parameters, then synonyms.
  static String objects(String database) {
    final db = quoteIdentifier(database);
    return '''
SELECT s.name AS schema_name, o.name AS object_name, o.type AS object_type,
       c.name AS column_name, t.name AS type_name, c.max_length, c.precision,
       c.scale, c.is_nullable
FROM $db.sys.all_objects AS o
JOIN $db.sys.schemas AS s ON s.schema_id = o.schema_id
LEFT JOIN $db.sys.all_columns AS c ON c.object_id = o.object_id
LEFT JOIN $db.sys.types AS t ON t.user_type_id = c.user_type_id
WHERE o.type IN ('U', 'V', 'IF', 'TF', 'FT')
  AND (o.is_ms_shipped = 0 OR s.name IN ('sys', 'INFORMATION_SCHEMA'))
ORDER BY s.name, o.name, c.column_id;
SELECT s.name AS schema_name, o.name AS object_name, o.type AS object_type,
       p.name AS column_name, t.name AS type_name, p.max_length, p.precision,
       p.scale, CAST(1 AS bit) AS is_nullable
FROM $db.sys.objects AS o
JOIN $db.sys.schemas AS s ON s.schema_id = o.schema_id
LEFT JOIN $db.sys.parameters AS p
  ON p.object_id = o.object_id AND p.parameter_id > 0
LEFT JOIN $db.sys.types AS t ON t.user_type_id = p.user_type_id
WHERE o.type IN ('P', 'PC', 'X', 'FN', 'FS', 'AF')
ORDER BY s.name, o.name, p.parameter_id;
SELECT s.name AS schema_name, sn.name AS object_name, 'SN' AS object_type,
       NULL AS column_name, NULL AS type_name, NULL AS max_length,
       NULL AS precision, NULL AS scale, NULL AS is_nullable
FROM $db.sys.synonyms AS sn
JOIN $db.sys.schemas AS s ON s.schema_id = sn.schema_id;''';
  }

  /// Builds [SchemaObject]s from [objects]'s result sets. Rows of one
  /// object are consecutive.
  static List<SchemaObject> parseObjects(BatchResult result) {
    final objects = <SchemaObject>[];
    for (final set in result.resultSets) {
      if (set.columns.length < 9) continue;
      String? schema, name, type;
      var columns = <SchemaColumn>[];
      void flush() {
        if (schema == null || name == null || type == null) return;
        final kind = _kind(type);
        if (kind != null) {
          objects.add(
            SchemaObject(
              schema: schema,
              name: name,
              kind: kind,
              columns: List.unmodifiable(columns),
            ),
          );
        }
      }

      for (final row in set.rows) {
        final s = row[0], n = row[1], t = row[2];
        if (s is! String || n is! String || t is! String) continue;
        if (s != schema || n != name) {
          flush();
          schema = s;
          name = n;
          type = t.trim();
          columns = [];
        }
        final column = row[3];
        if (column is String && column.isNotEmpty) {
          columns.add(
            SchemaColumn(
              column,
              typeDisplay(
                row[4] as String? ?? '',
                _int(row[5]),
                _int(row[6]),
                _int(row[7]),
              ),
              nullable: row[8] == true,
            ),
          );
        }
      }
      flush();
    }
    return objects;
  }

  static SchemaObjectKind? _kind(String type) => switch (type) {
    'U' => SchemaObjectKind.table,
    'V' => SchemaObjectKind.view,
    'IF' || 'TF' || 'FT' => SchemaObjectKind.tableFunction,
    'P' || 'PC' || 'X' => SchemaObjectKind.procedure,
    'FN' || 'FS' || 'AF' => SchemaObjectKind.scalarFunction,
    'SN' => SchemaObjectKind.synonym,
    _ => null,
  };

  static int _int(Object? v) => v is int ? v : 0;

  /// SSMS-style type text: `nvarchar(50)`, `decimal(10,2)`, `varchar(max)`.
  static String typeDisplay(
    String type,
    int maxLength,
    int precision,
    int scale,
  ) {
    final t = type.toLowerCase();
    String len(int bytesPerChar) {
      if (maxLength == -1) return 'max';
      return '${maxLength ~/ bytesPerChar}';
    }

    return switch (t) {
      'varchar' || 'char' || 'varbinary' || 'binary' => '$type(${len(1)})',
      'nvarchar' || 'nchar' => '$type(${len(2)})',
      'decimal' || 'numeric' => '$type($precision,$scale)',
      'datetime2' || 'time' || 'datetimeoffset' => '$type($scale)',
      _ => type,
    };
  }
}

/// IntelliSense metadata shared by all query tabs.
final intelliSenseCacheProvider = Provider<IntelliSenseCache>((ref) {
  final cache = IntelliSenseCache();
  ref.onDispose(cache.dispose);
  return cache;
});
