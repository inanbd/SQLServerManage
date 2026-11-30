import 'package:sqlserver_tds/sqlserver_tds.dart';

import '../data/database_session.dart';
import 'explorer_node.dart';

/// What the server supports, as far as the Object Explorer tree cares.
class ExplorerFeatures {
  const ExplorerFeatures({
    this.engineEdition,
    this.majorVersion,
    this.agentRunning,
  });

  /// `SERVERPROPERTY('EngineEdition')` (null when unknown).
  final int? engineEdition;
  final int? majorVersion;

  /// Whether SQL Server Agent runs (null when unknown).
  final bool? agentRunning;

  bool get isAzureSqlDatabase => engineEdition == 5;

  /// SQL Server Agent exists (not on Azure SQL Database or Express).
  bool get hasAgent => engineEdition != 5 && engineEdition != 4;

  /// Logins and server roles (Azure SQL Database has database users only).
  bool get hasServerRoles => !isAzureSqlDatabase;

  /// BACKUP/RESTORE (not on Azure SQL Database; Managed Instance backs up
  /// to URL only).
  bool get supportsBackup => !isAzureSqlDatabase;

  /// Query Store: SQL Server 2016+ and Azure.
  bool get hasQueryStore =>
      isAzureSqlDatabase || engineEdition == 8 || (majorVersion ?? 13) >= 13;
}

/// Loads Object Explorer children with catalog-view queries.
///
/// Database-scoped queries use three-part names (`[db].sys.tables`) so the
/// explorer session never has to switch databases.
class ExplorerLoader {
  ExplorerLoader(this.session);

  final DatabaseSession session;

  static const systemDatabases = {'master', 'model', 'msdb', 'tempdb'};

  Future<ExplorerFeatures>? _features;

  /// The features once detected (null before the server node loaded).
  ExplorerFeatures? loadedFeatures;

  /// Detected once per loader (the tree's lifetime).
  Future<ExplorerFeatures> get features =>
      _features ??= _detect().then((f) => loadedFeatures = f);

  Future<ExplorerFeatures> _detect() async {
    try {
      final r = await session.query('''
SELECT CAST(SERVERPROPERTY('EngineEdition') AS int) AS engine_edition,
       CAST(PARSENAME(CAST(SERVERPROPERTY('ProductVersion') AS nvarchar(128)), 4)
            AS int) AS major_version;''');
      final m = r.first.maps.firstOrNull ?? const {};
      final edition = m['engine_edition'];
      final major = m['major_version'];
      final features = ExplorerFeatures(
        engineEdition: edition is int ? edition : null,
        majorVersion: major is int ? major : null,
      );
      if (!features.hasAgent) return features;
      bool? running;
      try {
        final a = await session.query(
          "SELECT COUNT(*) AS agent_sessions FROM sys.dm_exec_sessions "
          "WHERE program_name LIKE N'SQLAgent%';",
        );
        final n = a.first.maps.firstOrNull?['agent_sessions'];
        running = n is int ? n > 0 : null;
      } catch (_) {
        // No VIEW SERVER STATE: leave unknown.
      }
      return ExplorerFeatures(
        engineEdition: features.engineEdition,
        majorVersion: features.majorVersion,
        agentRunning: running,
      );
    } catch (_) {
      return const ExplorerFeatures();
    }
  }

  Future<List<ExplorerNode>> loadChildren(ExplorerNode node) async {
    final db = node.database;
    final id = node.id;
    switch (node.kind) {
      case ExplorerNodeKind.server:
        final f = await features;
        return [
          ExplorerNode(
            id: '$id/databases',
            kind: ExplorerNodeKind.databasesFolder,
            label: 'Databases',
          ),
          ExplorerNode(
            id: '$id/security',
            kind: ExplorerNodeKind.securityFolder,
            label: 'Security',
          ),
          ExplorerNode(
            id: '$id/management',
            kind: ExplorerNodeKind.managementFolder,
            label: 'Management',
          ),
          if (f.hasAgent)
            ExplorerNode(
              id: '$id/agent',
              kind: ExplorerNodeKind.agent,
              label: f.agentRunning == false
                  ? 'SQL Server Agent (stopped)'
                  : 'SQL Server Agent',
              detail: f.agentRunning == false ? 'stopped' : 'running',
            ),
        ];

      case ExplorerNodeKind.managementFolder:
        return [
          ExplorerNode(
            id: '$id/xe',
            kind: ExplorerNodeKind.extendedEventsFolder,
            label: 'Extended Events',
          ),
        ];

      case ExplorerNodeKind.extendedEventsFolder:
        return [
          ExplorerNode(
            id: '$id/sessions',
            kind: ExplorerNodeKind.xeSessionsFolder,
            label: 'Sessions',
          ),
        ];

      case ExplorerNodeKind.xeSessionsFolder:
        final scoped = (await features).isAzureSqlDatabase;
        final rows = await _rows(
          scoped
              ? '''
SELECT s.name, CAST(CASE WHEN r.name IS NULL THEN 0 ELSE 1 END AS bit) AS is_running
FROM sys.database_event_sessions AS s
LEFT JOIN sys.dm_xe_database_sessions AS r ON r.name = s.name
ORDER BY s.name;'''
              : '''
SELECT s.name, CAST(CASE WHEN r.name IS NULL THEN 0 ELSE 1 END AS bit) AS is_running
FROM sys.server_event_sessions AS s
LEFT JOIN sys.dm_xe_sessions AS r ON r.name = s.name
ORDER BY s.name;''',
        );
        return [
          for (final r in rows)
            if (r['name'] is String)
              ExplorerNode(
                id: '$id/${r['name']}',
                kind: ExplorerNodeKind.xeSession,
                label: _isTrue(r['is_running'])
                    ? r['name'] as String
                    : '${r['name']} (stopped)',
                name: r['name'] as String,
                detail: _isTrue(r['is_running']) ? 'running' : 'stopped',
              ),
        ];

      case ExplorerNodeKind.agent:
        return [
          ExplorerNode(
            id: '$id/jobs',
            kind: ExplorerNodeKind.jobsFolder,
            label: 'Jobs',
          ),
          ExplorerNode(
            id: '$id/jam',
            kind: ExplorerNodeKind.jobActivityMonitor,
            label: 'Job Activity Monitor',
          ),
        ];

      case ExplorerNodeKind.jobsFolder:
        final rows = await _rows('''
SELECT j.name, j.enabled,
       CAST(CASE WHEN EXISTS (
         SELECT 1 FROM msdb.dbo.sysjobactivity AS a
         WHERE a.job_id = j.job_id
           AND a.session_id = (SELECT MAX(session_id) FROM msdb.dbo.syssessions)
           AND a.start_execution_date IS NOT NULL
           AND a.stop_execution_date IS NULL) THEN 1 ELSE 0 END AS bit) AS is_running,
       (SELECT TOP (1) h.run_status FROM msdb.dbo.sysjobhistory AS h
        WHERE h.job_id = j.job_id AND h.step_id = 0
        ORDER BY h.instance_id DESC) AS last_run_status
FROM msdb.dbo.sysjobs AS j
ORDER BY j.name;''');
        return [
          for (final r in rows)
            if (r['name'] is String)
              ExplorerNode(
                id: '$id/${r['name']}',
                kind: ExplorerNodeKind.job,
                label: _isTrue(r['enabled'])
                    ? r['name'] as String
                    : '${r['name']} (disabled)',
                name: r['name'] as String,
                detail: _isTrue(r['is_running'])
                    ? 'running'
                    : !_isTrue(r['enabled'])
                    ? 'disabled'
                    : switch (r['last_run_status']) {
                        0 => 'failed',
                        1 => 'succeeded',
                        3 => 'cancelled',
                        _ => 'idle',
                      },
              ),
        ];

      case ExplorerNodeKind.queryStoreFolder:
        return [
          ExplorerNode(
            id: '$id/regressed',
            kind: ExplorerNodeKind.queryStoreReport,
            label: 'Regressed Queries',
            database: db,
            detail: 'regressed',
          ),
          ExplorerNode(
            id: '$id/top',
            kind: ExplorerNodeKind.queryStoreReport,
            label: 'Top Resource Consuming Queries',
            database: db,
            detail: 'top',
          ),
        ];

      case ExplorerNodeKind.databasesFolder:
        final rows = await _rows(
          'SELECT name, state_desc FROM sys.databases ORDER BY name;',
        );
        return [
          ExplorerNode(
            id: '$id/system',
            kind: ExplorerNodeKind.systemDatabasesFolder,
            label: 'System Databases',
          ),
          for (final r in rows)
            if (!systemDatabases.contains(r['name']))
              _databaseNode(
                id,
                r['name'] as String,
                r['state_desc'] as String?,
              ),
        ];

      case ExplorerNodeKind.systemDatabasesFolder:
        final rows = await _rows(
          'SELECT name, state_desc FROM sys.databases ORDER BY name;',
        );
        return [
          for (final r in rows)
            if (systemDatabases.contains(r['name']))
              _databaseNode(
                id,
                r['name'] as String,
                r['state_desc'] as String?,
              ),
        ];

      case ExplorerNodeKind.database:
        final f = await features;
        return [
          _folder(id, 'tables', ExplorerNodeKind.tablesFolder, 'Tables', db),
          _folder(id, 'views', ExplorerNodeKind.viewsFolder, 'Views', db),
          _folder(
            id,
            'programmability',
            ExplorerNodeKind.programmabilityFolder,
            'Programmability',
            db,
          ),
          _folder(
            id,
            'security',
            ExplorerNodeKind.databaseSecurityFolder,
            'Security',
            db,
          ),
          if (f.hasQueryStore && db != 'master' && db != 'tempdb')
            _folder(
              id,
              'querystore',
              ExplorerNodeKind.queryStoreFolder,
              'Query Store',
              db,
            ),
        ];

      case ExplorerNodeKind.databaseSecurityFolder:
        return [
          _folder(id, 'users', ExplorerNodeKind.usersFolder, 'Users', db),
          _folder(
            id,
            'roles',
            ExplorerNodeKind.databaseRolesFolder,
            'Roles',
            db,
          ),
          _folder(id, 'schemas', ExplorerNodeKind.schemasFolder, 'Schemas', db),
        ];

      case ExplorerNodeKind.usersFolder:
        final q = quoteIdentifier(db!);
        final rows = await _rows('''
SELECT p.name, p.type_desc
FROM $q.sys.database_principals AS p
WHERE p.type NOT IN ('R', 'A')
ORDER BY p.name;''');
        return [
          for (final r in rows)
            if (r['name'] is String)
              ExplorerNode(
                id: '$id/${r['name']}',
                kind: ExplorerNodeKind.user,
                label: r['name'] as String,
                database: db,
                name: r['name'] as String,
                detail: r['type_desc'] as String?,
              ),
        ];

      case ExplorerNodeKind.databaseRolesFolder:
        final q = quoteIdentifier(db!);
        final rows = await _rows('''
SELECT p.name, p.is_fixed_role
FROM $q.sys.database_principals AS p
WHERE p.type = 'R'
ORDER BY p.is_fixed_role DESC, p.name;''');
        return [
          for (final r in rows)
            if (r['name'] is String)
              ExplorerNode(
                id: '$id/${r['name']}',
                kind: ExplorerNodeKind.databaseRole,
                label: r['name'] as String,
                database: db,
                name: r['name'] as String,
                detail: _isTrue(r['is_fixed_role']) || r['name'] == 'public'
                    ? 'fixed'
                    : null,
              ),
        ];

      case ExplorerNodeKind.schemasFolder:
        final q = quoteIdentifier(db!);
        final rows = await _rows('''
SELECT name FROM $q.sys.schemas
WHERE schema_id = 1 OR (schema_id >= 5 AND schema_id < 16384)
ORDER BY name;''');
        return [
          for (final r in rows)
            ExplorerNode(
              id: '$id/${r['name']}',
              kind: ExplorerNodeKind.schema,
              label: r['name'] as String,
              database: db,
              schema: r['name'] as String,
              name: r['name'] as String,
            ),
        ];

      case ExplorerNodeKind.sequencesFolder:
        return _schemaObjects(node, 'sequences', ExplorerNodeKind.sequence);
      case ExplorerNodeKind.synonymsFolder:
        return _schemaObjects(node, 'synonyms', ExplorerNodeKind.synonym);
      case ExplorerNodeKind.typesFolder:
        final q = quoteIdentifier(db!);
        final rows = await _rows('''
SELECT s.name AS schema_name, t.name
FROM $q.sys.types AS t
JOIN $q.sys.schemas AS s ON s.schema_id = t.schema_id
WHERE t.is_user_defined = 1 AND t.is_table_type = 0
ORDER BY s.name, t.name;''');
        return [
          for (final r in rows)
            ExplorerNode(
              id: '$id/${r['schema_name']}.${r['name']}',
              kind: ExplorerNodeKind.userDefinedType,
              label: '${r['schema_name']}.${r['name']}',
              database: db,
              schema: r['schema_name'] as String,
              name: r['name'] as String,
            ),
        ];

      case ExplorerNodeKind.triggersFolder:
        final q = quoteIdentifier(db!);
        final table = quoteString(
          '$q.${quoteIdentifier(node.schema!)}.${quoteIdentifier(node.name!)}',
        );
        final rows = await _rows('''
SELECT tr.name, tr.is_disabled
FROM $q.sys.triggers AS tr
WHERE tr.parent_id = OBJECT_ID($table)
ORDER BY tr.name;''');
        return [
          for (final r in rows)
            ExplorerNode(
              id: '$id/${r['name']}',
              kind: ExplorerNodeKind.trigger,
              label: _isTrue(r['is_disabled'])
                  ? '${r['name']} (disabled)'
                  : r['name'] as String,
              database: db,
              schema: node.schema,
              name: r['name'] as String,
            ),
        ];

      case ExplorerNodeKind.programmabilityFolder:
        return [
          _folder(
            id,
            'procs',
            ExplorerNodeKind.proceduresFolder,
            'Stored Procedures',
            db,
          ),
          _folder(
            id,
            'functions',
            ExplorerNodeKind.functionsFolder,
            'Functions',
            db,
          ),
          _folder(
            id,
            'sequences',
            ExplorerNodeKind.sequencesFolder,
            'Sequences',
            db,
          ),
          _folder(
            id,
            'synonyms',
            ExplorerNodeKind.synonymsFolder,
            'Synonyms',
            db,
          ),
          _folder(
            id,
            'types',
            ExplorerNodeKind.typesFolder,
            'User-Defined Data Types',
            db,
          ),
        ];

      case ExplorerNodeKind.functionsFolder:
        return [
          _folder(
            id,
            'tvf',
            ExplorerNodeKind.tableValuedFunctionsFolder,
            'Table-valued Functions',
            db,
          ),
          _folder(
            id,
            'scalar',
            ExplorerNodeKind.scalarFunctionsFolder,
            'Scalar-valued Functions',
            db,
          ),
        ];

      case ExplorerNodeKind.tablesFolder:
        return _schemaObjects(node, 'tables', ExplorerNodeKind.table);
      case ExplorerNodeKind.viewsFolder:
        return _schemaObjects(node, 'views', ExplorerNodeKind.view);
      case ExplorerNodeKind.proceduresFolder:
        return _schemaObjects(node, 'procedures', ExplorerNodeKind.procedure);
      case ExplorerNodeKind.tableValuedFunctionsFolder:
        return _schemaObjects(
          node,
          'objects',
          ExplorerNodeKind.function,
          typeFilter: "type IN ('IF','TF','FT')",
        );
      case ExplorerNodeKind.scalarFunctionsFolder:
        return _schemaObjects(
          node,
          'objects',
          ExplorerNodeKind.function,
          typeFilter: "type IN ('FN','FS')",
        );

      case ExplorerNodeKind.table:
      case ExplorerNodeKind.view:
        return [
          ExplorerNode(
            id: '$id/columns',
            kind: ExplorerNodeKind.columnsFolder,
            label: 'Columns',
            database: db,
            schema: node.schema,
            name: node.name,
          ),
          if (node.kind == ExplorerNodeKind.table)
            ExplorerNode(
              id: '$id/triggers',
              kind: ExplorerNodeKind.triggersFolder,
              label: 'Triggers',
              database: db,
              schema: node.schema,
              name: node.name,
            ),
        ];

      case ExplorerNodeKind.columnsFolder:
        return _columns(node);

      case ExplorerNodeKind.securityFolder:
        final f = await features;
        return [
          ExplorerNode(
            id: '$id/logins',
            kind: ExplorerNodeKind.loginsFolder,
            label: 'Logins',
          ),
          if (f.hasServerRoles)
            ExplorerNode(
              id: '$id/serverroles',
              kind: ExplorerNodeKind.serverRolesFolder,
              label: 'Server Roles',
            ),
        ];

      case ExplorerNodeKind.serverRolesFolder:
        final rows = await _rows('''
SELECT name, is_fixed_role
FROM sys.server_principals
WHERE type = 'R'
ORDER BY name;''');
        return [
          for (final r in rows)
            if (r['name'] is String)
              ExplorerNode(
                id: '$id/${r['name']}',
                kind: ExplorerNodeKind.serverRole,
                label: r['name'] as String,
                name: r['name'] as String,
                detail: _isTrue(r['is_fixed_role']) || r['name'] == 'public'
                    ? 'fixed'
                    : null,
              ),
        ];

      case ExplorerNodeKind.loginsFolder:
        final rows = await _rows('''
SELECT name, type_desc, is_disabled
FROM sys.server_principals
WHERE type IN ('S','U','G','E','X') AND name NOT LIKE '##%'
ORDER BY name;''');
        return [
          for (final r in rows)
            ExplorerNode(
              id: '$id/${r['name']}',
              kind: ExplorerNodeKind.login,
              label: _isTrue(r['is_disabled'])
                  ? '${r['name']} (disabled)'
                  : r['name'] as String,
              name: r['name'] as String,
              detail: r['type_desc'] as String?,
            ),
        ];

      case ExplorerNodeKind.column:
      case ExplorerNodeKind.procedure:
      case ExplorerNodeKind.function:
      case ExplorerNodeKind.trigger:
      case ExplorerNodeKind.sequence:
      case ExplorerNodeKind.synonym:
      case ExplorerNodeKind.userDefinedType:
      case ExplorerNodeKind.schema:
      case ExplorerNodeKind.login:
      case ExplorerNodeKind.serverRole:
      case ExplorerNodeKind.user:
      case ExplorerNodeKind.databaseRole:
      case ExplorerNodeKind.xeSession:
      case ExplorerNodeKind.job:
      case ExplorerNodeKind.jobActivityMonitor:
      case ExplorerNodeKind.queryStoreReport:
      case ExplorerNodeKind.message:
        return const [];
    }
  }

  ExplorerNode _databaseNode(String parentId, String name, String? state) {
    final online = state == null || state == 'ONLINE';
    return ExplorerNode(
      id: '$parentId/db:$name',
      kind: ExplorerNodeKind.database,
      label: online ? name : '$name (${_titleCase(state)})',
      database: name,
      name: name,
    );
  }

  ExplorerNode _folder(
    String parentId,
    String key,
    ExplorerNodeKind kind,
    String label,
    String? db,
  ) => ExplorerNode(
    id: '$parentId/$key',
    kind: kind,
    label: label,
    database: db,
  );

  Future<List<ExplorerNode>> _schemaObjects(
    ExplorerNode folder,
    String catalogView,
    ExplorerNodeKind kind, {
    String? typeFilter,
  }) async {
    final db = quoteIdentifier(folder.database!);
    final where = [
      'o.is_ms_shipped = 0',
      if (typeFilter != null) 'o.$typeFilter',
    ].join(' AND ');
    final rows = await _rows('''
SELECT s.name AS schema_name, o.name, o.type
FROM $db.sys.$catalogView AS o
JOIN $db.sys.schemas AS s ON s.schema_id = o.schema_id
WHERE $where
ORDER BY s.name, o.name;''');
    return [
      for (final r in rows)
        ExplorerNode(
          id: '${folder.id}/${r['schema_name']}.${r['name']}',
          kind: kind,
          label: '${r['schema_name']}.${r['name']}',
          database: folder.database,
          schema: r['schema_name'] as String,
          name: r['name'] as String,
          detail: (r['type'] as String?)?.trim(),
        ),
    ];
  }

  Future<List<ExplorerNode>> _columns(ExplorerNode folder) async {
    final db = quoteIdentifier(folder.database!);
    final objectName = quoteString(
      '${quoteIdentifier(folder.database!)}.${quoteIdentifier(folder.schema!)}'
      '.${quoteIdentifier(folder.name!)}',
    );
    final rows = await _rows('''
SELECT c.name, ty.name AS type_name, c.max_length, c.precision, c.scale,
       c.is_nullable, c.is_computed,
       CAST(CASE WHEN EXISTS (
         SELECT 1 FROM $db.sys.index_columns AS ic
         JOIN $db.sys.indexes AS i
           ON i.object_id = ic.object_id AND i.index_id = ic.index_id
         WHERE i.is_primary_key = 1 AND ic.object_id = c.object_id
           AND ic.column_id = c.column_id) THEN 1 ELSE 0 END AS bit) AS is_pk,
       CAST(CASE WHEN EXISTS (
         SELECT 1 FROM $db.sys.foreign_key_columns AS fk
         WHERE fk.parent_object_id = c.object_id
           AND fk.parent_column_id = c.column_id) THEN 1 ELSE 0 END AS bit) AS is_fk
FROM $db.sys.columns AS c
JOIN $db.sys.types AS ty ON ty.user_type_id = c.user_type_id
WHERE c.object_id = OBJECT_ID($objectName)
ORDER BY c.column_id;''');
    return [
      for (final r in rows)
        ExplorerNode(
          id: '${folder.id}/${r['name']}',
          kind: ExplorerNodeKind.column,
          label: columnLabel(
            name: r['name'] as String,
            typeName: r['type_name'] as String,
            maxLength: _int(r['max_length']),
            precision: _int(r['precision']),
            scale: _int(r['scale']),
            nullable: _isTrue(r['is_nullable']),
            isPrimaryKey: _isTrue(r['is_pk']),
            isForeignKey: _isTrue(r['is_fk']),
            isComputed: _isTrue(r['is_computed']),
          ),
          database: folder.database,
          schema: folder.schema,
          name: r['name'] as String,
          isPrimaryKey: _isTrue(r['is_pk']),
        ),
    ];
  }

  Future<List<Map<String, Object?>>> _rows(String sql) async {
    final result = await session.query(sql);
    return result.first.maps.toList();
  }

  static int _int(Object? v) => v is int ? v : int.tryParse('$v') ?? 0;
  static bool _isTrue(Object? v) => v == true || v == 1;
  static String _titleCase(String? s) => s == null || s.isEmpty
      ? ''
      : s[0].toUpperCase() + s.substring(1).toLowerCase().replaceAll('_', ' ');
}

/// SSMS-style column label, e.g. `Id (PK, int, not null)`.
String columnLabel({
  required String name,
  required String typeName,
  required int maxLength,
  required int precision,
  required int scale,
  required bool nullable,
  bool isPrimaryKey = false,
  bool isForeignKey = false,
  bool isComputed = false,
}) {
  final parts = [
    if (isPrimaryKey) 'PK',
    if (isForeignKey) 'FK',
    if (isComputed) 'Computed',
    formatColumnType(typeName, maxLength, precision, scale),
    nullable ? 'null' : 'not null',
  ];
  return '$name (${parts.join(', ')})';
}

/// Formats a `sys.types` name with its length/precision as SQL declares it:
/// `nvarchar(50)`, `varchar(max)`, `decimal(18,2)`, `datetime2(7)`.
String formatColumnType(
  String typeName,
  int maxLength,
  int precision,
  int scale,
) {
  switch (typeName.toLowerCase()) {
    case 'varchar' || 'char' || 'varbinary' || 'binary':
      return '$typeName(${maxLength == -1 ? 'max' : maxLength})';
    case 'nvarchar' || 'nchar':
      return '$typeName(${maxLength == -1 ? 'max' : maxLength ~/ 2})';
    case 'decimal' || 'numeric':
      return '$typeName($precision,$scale)';
    case 'datetime2' || 'time' || 'datetimeoffset':
      return '$typeName($scale)';
    default:
      return typeName;
  }
}
