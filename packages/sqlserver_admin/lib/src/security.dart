import 'package:sqlserver_tds/sqlserver_tds.dart';

enum PrincipalType {
  sqlLogin('S'),
  windowsLogin('U'),
  windowsGroup('G'),
  externalUser('E'),
  externalGroup('X'),
  certificateMapped('C'),
  asymmetricKeyMapped('K'),
  serverRole('R'),
  databaseRole('R'),
  applicationRole('A');

  const PrincipalType(this.code);
  final String code;
}

class LoginInfo {
  const LoginInfo({
    required this.name,
    required this.type,
    required this.isDisabled,
    this.defaultDatabase,
    this.defaultLanguage,
    this.checkPolicy,
    this.checkExpiration,
    this.isLocked = false,
    this.serverRoles = const [],
    this.created,
  });

  final String name;
  final PrincipalType type;
  final bool isDisabled;
  final String? defaultDatabase;
  final String? defaultLanguage;

  /// SQL logins only.
  final bool? checkPolicy;
  final bool? checkExpiration;
  final bool isLocked;
  final List<String> serverRoles;
  final DateTime? created;
}

class DatabaseUserInfo {
  const DatabaseUserInfo({
    required this.name,
    required this.type,
    this.login,
    this.defaultSchema,
    this.authentication,
    this.roles = const [],
    this.isOrphaned = false,
  });

  final String name;
  final PrincipalType type;

  /// Mapped server login, if any.
  final String? login;
  final String? defaultSchema;

  /// `INSTANCE`, `DATABASE` (contained), `EXTERNAL`, `NONE`, `WINDOWS`.
  final String? authentication;
  final List<String> roles;

  /// SQL user whose login no longer exists.
  final bool isOrphaned;
}

class RoleInfo {
  const RoleInfo({
    required this.name,
    required this.isFixed,
    this.members = const [],
    this.owner,
  });

  final String name;
  final bool isFixed;
  final List<String> members;
  final String? owner;
}

enum PermissionState {
  grant('GRANT'),
  grantWithGrantOption('GRANT'),
  deny('DENY');

  const PermissionState(this.keyword);
  final String keyword;
}

/// What a permission applies to.
class Securable {
  const Securable.server()
      : kind = SecurableKind.server,
        schema = null,
        name = null;
  const Securable.database()
      : kind = SecurableKind.database,
        schema = null,
        name = null;
  const Securable.schema(String this.name)
      : kind = SecurableKind.schema,
        schema = null;
  const Securable.object(String this.schema, String this.name)
      : kind = SecurableKind.object;

  final SecurableKind kind;
  final String? schema;
  final String? name;

  /// `ON SCHEMA::[x]` / `ON [s].[o]`, or empty for server/database scope.
  String get onClause => switch (kind) {
        SecurableKind.server || SecurableKind.database => '',
        SecurableKind.schema => ' ON SCHEMA::${quoteIdentifier(name!)}',
        SecurableKind.object =>
          ' ON ${quoteIdentifier(schema!)}.${quoteIdentifier(name!)}',
      };

  @override
  String toString() => switch (kind) {
        SecurableKind.server => 'server',
        SecurableKind.database => 'database',
        SecurableKind.schema => 'schema $name',
        SecurableKind.object => '$schema.$name',
      };
}

enum SecurableKind { server, database, schema, object }

class PermissionInfo {
  const PermissionInfo({
    required this.permission,
    required this.state,
    required this.securable,
    required this.grantee,
    this.grantor,
    this.column,
  });

  /// e.g. `SELECT`, `EXECUTE`, `VIEW SERVER STATE`.
  final String permission;
  final PermissionState state;
  final Securable securable;
  final String grantee;
  final String? grantor;
  final String? column;
}

// ---------------------------------------------------------------- readers

PrincipalType _principalType(String code, {bool database = false}) =>
    switch (code.trim()) {
      'S' => PrincipalType.sqlLogin,
      'U' => PrincipalType.windowsLogin,
      'G' => PrincipalType.windowsGroup,
      'E' => PrincipalType.externalUser,
      'X' => PrincipalType.externalGroup,
      'C' => PrincipalType.certificateMapped,
      'K' => PrincipalType.asymmetricKeyMapped,
      'A' => PrincipalType.applicationRole,
      _ => database ? PrincipalType.databaseRole : PrincipalType.serverRole,
    };

Map<String, List<String>> _membership(Iterable<Map<String, Object?>> rows,
    {required String key, required String value}) {
  final out = <String, List<String>>{};
  for (final r in rows) {
    (out[r[key] as String] ??= []).add(r[value] as String);
  }
  for (final l in out.values) {
    l.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  }
  return out;
}

/// Server logins (excluding certificate/internal `##...##` logins).
Future<List<LoginInfo>> listLogins(SqlRunner run) async {
  final r = await run('''
SELECT sp.name, sp.type, sp.is_disabled, sp.default_database_name,
       sp.default_language_name, sp.create_date,
       sl.is_policy_checked, sl.is_expiration_checked,
       CAST(LOGINPROPERTY(sp.name, 'IsLocked') AS int) AS is_locked
FROM sys.server_principals sp
LEFT JOIN sys.sql_logins sl ON sl.principal_id = sp.principal_id
WHERE sp.type IN ('S', 'U', 'G', 'E', 'X', 'C', 'K') AND sp.name NOT LIKE '##%'
ORDER BY sp.name;
SELECT r.name AS role_name, m.name AS member_name
FROM sys.server_role_members rm
JOIN sys.server_principals r ON r.principal_id = rm.role_principal_id
JOIN sys.server_principals m ON m.principal_id = rm.member_principal_id;''');
  final roles =
      _membership(r.resultSets[1].maps, key: 'member_name', value: 'role_name');
  return [
    for (final m in r.first.maps)
      LoginInfo(
        name: m['name'] as String,
        type: _principalType(m['type'] as String),
        isDisabled: m['is_disabled'] == true,
        defaultDatabase: m['default_database_name'] as String?,
        defaultLanguage: m['default_language_name'] as String?,
        checkPolicy: m['is_policy_checked'] as bool?,
        checkExpiration: m['is_expiration_checked'] as bool?,
        isLocked: m['is_locked'] == 1,
        serverRoles: roles[m['name']] ?? const [],
        created: (m['create_date'] as SqlDateTime?)?.toDateTime(),
      ),
  ];
}

/// Users of the current database with their role memberships.
Future<List<DatabaseUserInfo>> listUsers(SqlRunner run) async {
  final r = await run('''
SELECT dp.name, dp.type, dp.default_schema_name,
       dp.authentication_type_desc, sp.name AS login_name,
       CASE WHEN dp.type = 'S' AND dp.authentication_type = 1
                 AND sp.sid IS NULL AND dp.principal_id > 4
            THEN 1 ELSE 0 END AS orphaned
FROM sys.database_principals dp
LEFT JOIN sys.server_principals sp ON sp.sid = dp.sid
WHERE dp.type IN ('S', 'U', 'G', 'E', 'X', 'C', 'K')
ORDER BY dp.name;
SELECT r.name AS role_name, m.name AS member_name
FROM sys.database_role_members rm
JOIN sys.database_principals r ON r.principal_id = rm.role_principal_id
JOIN sys.database_principals m ON m.principal_id = rm.member_principal_id;''');
  final roles =
      _membership(r.resultSets[1].maps, key: 'member_name', value: 'role_name');
  return [
    for (final m in r.first.maps)
      DatabaseUserInfo(
        name: m['name'] as String,
        type: _principalType(m['type'] as String, database: true),
        login: m['login_name'] as String?,
        defaultSchema: m['default_schema_name'] as String?,
        authentication: m['authentication_type_desc'] as String?,
        roles: roles[m['name']] ?? const [],
        isOrphaned: m['orphaned'] == 1,
      ),
  ];
}

Future<List<RoleInfo>> listServerRoles(SqlRunner run) async {
  final r = await run('''
SELECT r.name, r.is_fixed_role, o.name AS owner_name
FROM sys.server_principals r
LEFT JOIN sys.server_principals o ON o.principal_id = r.owning_principal_id
WHERE r.type = 'R'
ORDER BY r.is_fixed_role DESC, r.name;
SELECT r.name AS role_name, m.name AS member_name
FROM sys.server_role_members rm
JOIN sys.server_principals r ON r.principal_id = rm.role_principal_id
JOIN sys.server_principals m ON m.principal_id = rm.member_principal_id;''');
  final members =
      _membership(r.resultSets[1].maps, key: 'role_name', value: 'member_name');
  return [
    for (final m in r.first.maps)
      RoleInfo(
        name: m['name'] as String,
        isFixed: m['is_fixed_role'] == true,
        owner: m['owner_name'] as String?,
        members: members[m['name']] ?? const [],
      ),
  ];
}

/// Database roles of the current database with members.
Future<List<RoleInfo>> listDatabaseRoles(SqlRunner run) async {
  final r = await run('''
SELECT r.name, r.is_fixed_role, o.name AS owner_name
FROM sys.database_principals r
LEFT JOIN sys.database_principals o ON o.principal_id = r.owning_principal_id
WHERE r.type = 'R'
ORDER BY r.is_fixed_role DESC, r.name;
SELECT r.name AS role_name, m.name AS member_name
FROM sys.database_role_members rm
JOIN sys.database_principals r ON r.principal_id = rm.role_principal_id
JOIN sys.database_principals m ON m.principal_id = rm.member_principal_id;''');
  final members =
      _membership(r.resultSets[1].maps, key: 'role_name', value: 'member_name');
  return [
    for (final m in r.first.maps)
      RoleInfo(
        name: m['name'] as String,
        // "public" is not flagged as fixed but cannot be changed either.
        isFixed: m['is_fixed_role'] == true || m['name'] == 'public',
        owner: m['owner_name'] as String?,
        members: members[m['name']] ?? const [],
      ),
  ];
}

PermissionState _state(String code) => switch (code.trim()) {
      'W' => PermissionState.grantWithGrantOption,
      'D' => PermissionState.deny,
      _ => PermissionState.grant,
    };

/// Explicit permissions granted to/denied for [principal] in the current
/// database (and at server level when [serverLevel]).
Future<List<PermissionInfo>> listPermissions(SqlRunner run, String principal,
    {bool serverLevel = false}) async {
  final r = await run('''
SELECT p.permission_name, p.state, p.class,
       SCHEMA_NAME(o.schema_id) AS object_schema, o.name AS object_name,
       s.name AS schema_name, c.name AS column_name, gtor.name AS grantor
FROM sys.database_permissions p
JOIN sys.database_principals gtee ON gtee.principal_id = p.grantee_principal_id
LEFT JOIN sys.database_principals gtor ON gtor.principal_id = p.grantor_principal_id
LEFT JOIN sys.objects o ON p.class = 1 AND o.object_id = p.major_id
LEFT JOIN sys.columns c
  ON p.class = 1 AND c.object_id = p.major_id AND c.column_id = p.minor_id
 AND p.minor_id > 0
LEFT JOIN sys.schemas s ON p.class = 3 AND s.schema_id = p.major_id
WHERE gtee.name = @principal AND p.class IN (0, 1, 3)
ORDER BY p.class, object_schema, object_name, p.permission_name;
${serverLevel ? '''
SELECT p.permission_name, p.state, gtor.name AS grantor
FROM sys.server_permissions p
JOIN sys.server_principals gtee ON gtee.principal_id = p.grantee_principal_id
LEFT JOIN sys.server_principals gtor ON gtor.principal_id = p.grantor_principal_id
WHERE gtee.name = @principal AND p.class = 100
ORDER BY p.permission_name;''' : ''}''', parameters: {'principal': principal});
  final out = <PermissionInfo>[];
  for (final m in r.first.maps) {
    final securable = switch (m['class']) {
      1 => Securable.object(
          m['object_schema'] as String, m['object_name'] as String),
      3 => Securable.schema(m['schema_name'] as String),
      _ => const Securable.database(),
    };
    out.add(PermissionInfo(
      permission: m['permission_name'] as String,
      state: _state(m['state'] as String),
      securable: securable,
      grantee: principal,
      grantor: m['grantor'] as String?,
      column: m['column_name'] as String?,
    ));
  }
  if (serverLevel && r.resultSets.length > 1) {
    for (final m in r.resultSets[1].maps) {
      out.add(PermissionInfo(
        permission: m['permission_name'] as String,
        state: _state(m['state'] as String),
        securable: const Securable.server(),
        grantee: principal,
        grantor: m['grantor'] as String?,
      ));
    }
  }
  return out;
}

// ---------------------------------------------------------------- scripts

String _q(String name) => quoteIdentifier(name);

/// Replaces password literals (`PASSWORD = N'...'`) with `N'******'` for
/// display.
String maskSecrets(String script) => script.replaceAllMapped(
    RegExp(r"(PASSWORD\s*=\s*N')((?:[^']|'')*)(')", caseSensitive: false),
    (m) => "${m[1]}******${m[3]}");

enum LoginKind { sql, windows, entra }

String createLoginScript({
  required String name,
  required LoginKind kind,
  String? password,
  String? defaultDatabase,
  String? defaultLanguage,
  bool checkPolicy = true,
  bool checkExpiration = false,
  bool mustChange = false,
  bool disabled = false,
  List<String> serverRoles = const [],
}) {
  final login = _q(name);
  final options = <String>[
    if (defaultDatabase != null) 'DEFAULT_DATABASE = ${_q(defaultDatabase)}',
    if (defaultLanguage != null) 'DEFAULT_LANGUAGE = ${_q(defaultLanguage)}',
  ];
  final b = StringBuffer();
  switch (kind) {
    case LoginKind.sql:
      if (password == null) {
        throw ArgumentError.notNull('password');
      }
      final expiration = checkExpiration || mustChange;
      b.write('CREATE LOGIN $login WITH PASSWORD = ${quoteString(password)}'
          '${mustChange ? ' MUST_CHANGE' : ''}');
      for (final o in [
        ...options,
        'CHECK_POLICY = ${checkPolicy || mustChange ? 'ON' : 'OFF'}',
        'CHECK_EXPIRATION = ${expiration ? 'ON' : 'OFF'}',
      ]) {
        b.write(', $o');
      }
      b.write(';\n');
    case LoginKind.windows:
      b.write('CREATE LOGIN $login FROM WINDOWS'
          '${options.isEmpty ? '' : ' WITH ${options.join(', ')}'};\n');
    case LoginKind.entra:
      b.write('CREATE LOGIN $login FROM EXTERNAL PROVIDER;\n');
  }
  if (disabled) b.write('ALTER LOGIN $login DISABLE;\n');
  for (final r in serverRoles) {
    b.write('ALTER SERVER ROLE ${_q(r)} ADD MEMBER $login;\n');
  }
  return b.toString();
}

/// Changes between [before] and the new settings (only what changed).
String alterLoginScript(
  LoginInfo before, {
  String? newPassword,
  String? oldPassword,
  bool? disabled,
  String? defaultDatabase,
  String? defaultLanguage,
  bool? checkPolicy,
  bool? checkExpiration,
  bool unlock = false,
  List<String>? serverRoles,
}) {
  final login = _q(before.name);
  final b = StringBuffer();
  if (newPassword != null) {
    b.write('ALTER LOGIN $login WITH PASSWORD = ${quoteString(newPassword)}'
        '${oldPassword != null ? ' OLD_PASSWORD = ${quoteString(oldPassword)}' : ''}'
        '${unlock ? ' UNLOCK' : ''};\n');
  } else if (unlock) {
    // Without a new password, toggling the policy check unlocks the login.
    b.write('ALTER LOGIN $login WITH CHECK_POLICY = OFF;\n'
        'ALTER LOGIN $login WITH CHECK_POLICY = ON;\n');
  }
  final options = <String>[
    if (defaultDatabase != null && defaultDatabase != before.defaultDatabase)
      'DEFAULT_DATABASE = ${_q(defaultDatabase)}',
    if (defaultLanguage != null && defaultLanguage != before.defaultLanguage)
      'DEFAULT_LANGUAGE = ${_q(defaultLanguage)}',
  ];
  if (options.isNotEmpty) {
    b.write('ALTER LOGIN $login WITH ${options.join(', ')};\n');
  }
  // CHECK_EXPIRATION = ON needs CHECK_POLICY = ON: order the changes.
  final policyChanged =
      checkPolicy != null && checkPolicy != before.checkPolicy;
  final expirationChanged =
      checkExpiration != null && checkExpiration != before.checkExpiration;
  if (policyChanged && checkPolicy) {
    b.write('ALTER LOGIN $login WITH CHECK_POLICY = ON;\n');
  }
  if (expirationChanged) {
    b.write('ALTER LOGIN $login WITH CHECK_EXPIRATION = '
        '${checkExpiration ? 'ON' : 'OFF'};\n');
  }
  if (policyChanged && !checkPolicy) {
    b.write('ALTER LOGIN $login WITH CHECK_POLICY = OFF;\n');
  }
  if (disabled != null && disabled != before.isDisabled) {
    b.write('ALTER LOGIN $login ${disabled ? 'DISABLE' : 'ENABLE'};\n');
  }
  if (serverRoles != null) {
    b.write(_roleChanges(before.serverRoles, serverRoles, before.name,
        server: true));
  }
  return b.toString();
}

String _roleChanges(List<String> before, List<String> after, String member,
    {required bool server}) {
  final had = {for (final r in before) r.toLowerCase()};
  final has = {for (final r in after) r.toLowerCase()};
  final b = StringBuffer();
  for (final r in after) {
    if (!had.contains(r.toLowerCase())) {
      b.write(roleMembershipScript(r, member, add: true, server: server));
    }
  }
  for (final r in before) {
    if (!has.contains(r.toLowerCase())) {
      b.write(roleMembershipScript(r, member, add: false, server: server));
    }
  }
  return b.toString();
}

String dropLoginScript(String name) => 'DROP LOGIN ${_q(name)};\n';

enum UserKind {
  /// `FOR LOGIN [login]`.
  forLogin,

  /// `WITHOUT LOGIN`.
  withoutLogin,

  /// Contained database user `WITH PASSWORD`.
  withPassword,

  /// `FROM EXTERNAL PROVIDER` (Entra ID).
  external,
}

String createUserScript({
  required String name,
  required UserKind kind,
  String? login,
  String? password,
  String? defaultSchema,
  List<String> roles = const [],
}) {
  final user = _q(name);
  final schema =
      defaultSchema == null ? null : 'DEFAULT_SCHEMA = ${_q(defaultSchema)}';
  final b = StringBuffer();
  switch (kind) {
    case UserKind.forLogin:
      b.write('CREATE USER $user FOR LOGIN ${_q(login ?? name)}'
          '${schema == null ? '' : ' WITH $schema'};\n');
    case UserKind.withoutLogin:
      b.write('CREATE USER $user WITHOUT LOGIN'
          '${schema == null ? '' : ' WITH $schema'};\n');
    case UserKind.withPassword:
      if (password == null) throw ArgumentError.notNull('password');
      b.write('CREATE USER $user WITH PASSWORD = ${quoteString(password)}'
          '${schema == null ? '' : ', $schema'};\n');
    case UserKind.external:
      b.write('CREATE USER $user FROM EXTERNAL PROVIDER'
          '${schema == null ? '' : ' WITH $schema'};\n');
  }
  for (final r in roles) {
    b.write(roleMembershipScript(r, name, add: true));
  }
  return b.toString();
}

String alterUserScript(DatabaseUserInfo before,
    {String? newName,
    String? defaultSchema,
    String? login,
    List<String>? roles}) {
  final b = StringBuffer();
  final options = <String>[
    if (newName != null && newName != before.name) 'NAME = ${_q(newName)}',
    if (defaultSchema != null && defaultSchema != before.defaultSchema)
      'DEFAULT_SCHEMA = ${_q(defaultSchema)}',
    if (login != null && login != before.login) 'LOGIN = ${_q(login)}',
  ];
  if (options.isNotEmpty) {
    b.write('ALTER USER ${_q(before.name)} WITH ${options.join(', ')};\n');
  }
  if (roles != null) {
    b.write(_roleChanges(before.roles, roles, newName ?? before.name,
        server: false));
  }
  return b.toString();
}

String dropUserScript(String name) => 'DROP USER ${_q(name)};\n';

String createRoleScript(String name, {bool server = false, String? owner}) =>
    'CREATE ${server ? 'SERVER ' : ''}ROLE ${_q(name)}'
    '${owner == null ? '' : ' AUTHORIZATION ${_q(owner)}'};\n';

String dropRoleScript(String name, {bool server = false}) =>
    'DROP ${server ? 'SERVER ' : ''}ROLE ${_q(name)};\n';

String roleMembershipScript(String role, String member,
        {required bool add, bool server = false}) =>
    'ALTER ${server ? 'SERVER ' : ''}ROLE ${_q(role)} '
    '${add ? 'ADD' : 'DROP'} MEMBER ${_q(member)};\n';

/// `GRANT|DENY|REVOKE <permissions> [ON ...] TO|FROM [principal]`.
String permissionScript({
  required List<String> permissions,
  required Securable securable,
  required String principal,
  PermissionState? state,
  bool revoke = false,
  bool cascade = false,
}) {
  if (permissions.isEmpty) {
    throw ArgumentError.value(permissions, 'permissions', 'empty');
  }
  for (final p in permissions) {
    if (!RegExp(r'^[A-Za-z ]+$').hasMatch(p)) {
      throw ArgumentError.value(p, 'permissions', 'Invalid permission name');
    }
  }
  final perms = permissions.map((p) => p.toUpperCase()).join(', ');
  final on = securable.onClause;
  final who = _q(principal);
  if (revoke) {
    return 'REVOKE $perms$on FROM $who${cascade ? ' CASCADE' : ''};\n';
  }
  return switch (state ?? PermissionState.grant) {
    PermissionState.grant => 'GRANT $perms$on TO $who;\n',
    PermissionState.grantWithGrantOption =>
      'GRANT $perms$on TO $who WITH GRANT OPTION;\n',
    PermissionState.deny =>
      'DENY $perms$on TO $who${cascade ? ' CASCADE' : ''};\n',
  };
}

/// Permissions that apply to [kind] (for the permission pickers).
List<String> permissionsFor(SecurableKind kind) => switch (kind) {
      SecurableKind.server => const [
          'ALTER ANY DATABASE',
          'ALTER ANY LOGIN',
          'ALTER ANY SERVER ROLE',
          'ALTER SERVER STATE',
          'ALTER TRACE',
          'CONNECT ANY DATABASE',
          'CONNECT SQL',
          'CONTROL SERVER',
          'CREATE ANY DATABASE',
          'IMPERSONATE ANY LOGIN',
          'SELECT ALL USER SECURABLES',
          'SHUTDOWN',
          'VIEW ANY DATABASE',
          'VIEW ANY DEFINITION',
          'VIEW SERVER STATE',
        ],
      SecurableKind.database => const [
          'ALTER',
          'ALTER ANY ROLE',
          'ALTER ANY SCHEMA',
          'ALTER ANY USER',
          'BACKUP DATABASE',
          'BACKUP LOG',
          'CONNECT',
          'CONTROL',
          'CREATE FUNCTION',
          'CREATE PROCEDURE',
          'CREATE ROLE',
          'CREATE SCHEMA',
          'CREATE TABLE',
          'CREATE VIEW',
          'DELETE',
          'EXECUTE',
          'INSERT',
          'REFERENCES',
          'SELECT',
          'SHOWPLAN',
          'UPDATE',
          'VIEW DATABASE STATE',
          'VIEW DEFINITION',
        ],
      SecurableKind.schema => const [
          'ALTER',
          'CONTROL',
          'CREATE SEQUENCE',
          'DELETE',
          'EXECUTE',
          'INSERT',
          'REFERENCES',
          'SELECT',
          'TAKE OWNERSHIP',
          'UPDATE',
          'VIEW CHANGE TRACKING',
          'VIEW DEFINITION',
        ],
      SecurableKind.object => const [
          'ALTER',
          'CONTROL',
          'DELETE',
          'EXECUTE',
          'INSERT',
          'REFERENCES',
          'SELECT',
          'TAKE OWNERSHIP',
          'UPDATE',
          'VIEW CHANGE TRACKING',
          'VIEW DEFINITION',
        ],
    };
