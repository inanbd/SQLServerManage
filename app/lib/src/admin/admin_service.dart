import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sqlserver_admin/sqlserver_admin.dart' as admin;
import 'package:sqlserver_admin/sqlserver_admin.dart';
import 'package:sqlserver_tds/sqlserver_tds.dart';

import '../data/database_session.dart';
import '../data/providers.dart';
import '../workspace/workspace.dart';

/// Activity Monitor sampling (mirrors the package's `ActivityMonitor` so
/// tests can substitute a fake).
abstract interface class ActivitySampler {
  ActivityOverview? get overview;
  List<ProcessInfo> get processes;
  List<WaitCategoryStat> get waits;
  List<FileIoStat> get fileIo;

  Future<void> refresh({bool includeSystemProcesses = false});

  Future<List<ExpensiveQuery>> expensiveQueries({
    ExpensiveQueryOrder orderBy = ExpensiveQueryOrder.cpu,
    int top = 25,
  });
}

/// Live Extended Events data (mirrors the package's `XeLiveReader`).
abstract interface class XeEventSource {
  /// Events captured since the previous call.
  Future<List<XeEvent>> poll();
}

/// Everything the app needs from `sqlserver_admin`, behind one interface
/// so widget tests run against a fake.
///
/// Readers take a [DatabaseSession] connected to the right database
/// (master/msdb for server-level features, the user database otherwise).
/// Actions come back as T-SQL scripts that the UI shows and then runs.
abstract class AdminService {
  const AdminService();

  Future<ServerCapabilities> capabilities(DatabaseSession session);

  // ------------------------------------------------------------- backup
  String backupScript(BackupOptions options);
  int? parseProgress(SqlMessage message);
  Future<List<BackupSetInfo>> backupHistory(
    DatabaseSession session,
    String database, {
    int limit = 100,
  });

  // ------------------------------------------------------------ restore
  Future<List<BackupHeader>> readBackupHeaders(
    DatabaseSession session,
    String path,
  );
  Future<List<BackupFileInfo>> readBackupFileList(
    DatabaseSession session,
    String path, {
    int position = 1,
  });
  Future<RestorePlan> planRestoreFromHistory(
    DatabaseSession session,
    String database, {
    String? targetDatabase,
    DateTime? pointInTime,
  });
  RestorePlan planRestoreFromHeaders(
    String targetDatabase,
    Map<String, List<BackupHeader>> headersByPath, {
    DateTime? pointInTime,
  });
  Map<String, String> relocateFiles(
    List<BackupFileInfo> files,
    String targetDatabase,
    String dataPath,
    String logPath,
  );
  String restoreScript(RestorePlan plan);

  // ----------------------------------------------------------- security
  Future<List<LoginInfo>> listLogins(DatabaseSession session);
  Future<List<DatabaseUserInfo>> listUsers(DatabaseSession session);
  Future<List<RoleInfo>> listServerRoles(DatabaseSession session);
  Future<List<RoleInfo>> listDatabaseRoles(DatabaseSession session);
  Future<List<PermissionInfo>> listPermissions(
    DatabaseSession session,
    String principal, {
    bool serverLevel = false,
  });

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
  });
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
  });
  String dropLoginScript(String name);
  String createUserScript({
    required String name,
    required UserKind kind,
    String? login,
    String? password,
    String? defaultSchema,
    List<String> roles = const [],
  });
  String alterUserScript(
    DatabaseUserInfo before, {
    String? newName,
    String? defaultSchema,
    String? login,
    List<String>? roles,
  });
  String dropUserScript(String name);
  String createRoleScript(String name, {bool server = false, String? owner});
  String dropRoleScript(String name, {bool server = false});
  String roleMembershipScript(
    String role,
    String member, {
    required bool add,
    bool server = false,
  });
  String permissionScript({
    required List<String> permissions,
    required Securable securable,
    required String principal,
    PermissionState? state,
    bool revoke = false,
    bool cascade = false,
  });
  List<String> permissionsFor(SecurableKind kind);

  /// Replaces password literals with `******` for display.
  String maskSecrets(String script);

  // ----------------------------------------------------------- activity
  ActivitySampler activitySampler(DatabaseSession session);
  Future<String?> queryPlanXml(DatabaseSession session, String planHandle);
  String killSessionScript(int sessionId);

  // -------------------------------------------------------------- agent
  Future<bool> isAgentRunning(DatabaseSession session);
  Future<List<AgentJob>> listJobs(DatabaseSession session);
  Future<AgentJob> readJob(DatabaseSession session, String jobName);
  Future<List<JobHistoryEntry>> jobHistory(
    DatabaseSession session,
    String jobName, {
    int limit = 200,
  });
  String createJobScript(AgentJob job, {bool replace = false});
  String startJobScript(String jobName, {String? stepName});
  String stopJobScript(String jobName);
  String enableJobScript(String jobName, bool enabled);
  String deleteJobScript(String jobName);

  // -------------------------------------------------------- query store
  Future<QueryStoreOptions> readQueryStoreOptions(DatabaseSession session);
  String queryStoreSetupScript({
    required bool enabled,
    String operationMode = 'READ_WRITE',
    int? maxStorageMb,
    String? captureMode,
    int? staleQueryThresholdDays,
    int? intervalLengthMinutes,
  });
  Future<List<QueryStoreQuery>> topQueries(
    DatabaseSession session, {
    QueryStoreMetric metric = QueryStoreMetric.duration,
    QueryStoreAggregate aggregate = QueryStoreAggregate.total,
    required DateTime from,
    required DateTime to,
    int top = 25,
  });
  Future<List<RegressedQuery>> regressedQueries(
    DatabaseSession session, {
    QueryStoreMetric metric = QueryStoreMetric.duration,
    required DateTime recentFrom,
    required DateTime historyFrom,
    required DateTime to,
    int minExecutions = 1,
    int top = 25,
  });
  Future<List<QueryStorePlan>> queryPlans(
    DatabaseSession session,
    int queryId, {
    required DateTime from,
  });
  String forcePlanScript(int queryId, int planId);
  String unforcePlanScript(int queryId, int planId);
  String get flushQueryStoreScript;

  // ------------------------------------------------------------ xevents
  Future<List<XeSessionInfo>> listXeSessions(
    DatabaseSession session, {
    bool databaseScoped = false,
  });
  String createXeSessionScript(
    XeSessionTemplate template, {
    bool databaseScoped = false,
  });
  String startXeSessionScript(String name, {bool databaseScoped = false});
  String stopXeSessionScript(String name, {bool databaseScoped = false});
  String dropXeSessionScript(String name, {bool databaseScoped = false});
  XeEventSource liveReader(
    DatabaseSession session,
    String sessionName, {
    bool databaseScoped = false,
  });
}

/// [SqlRunner] over a [DatabaseSession].
SqlRunner adminRunner(DatabaseSession session) =>
    (sql, {parameters}) => session.query(sql, parameters: parameters);

class _PackageActivitySampler implements ActivitySampler {
  _PackageActivitySampler(DatabaseSession session)
    : _monitor = ActivityMonitor(adminRunner(session));

  final ActivityMonitor _monitor;

  @override
  ActivityOverview? get overview => _monitor.overview;
  @override
  List<ProcessInfo> get processes => _monitor.processes;
  @override
  List<WaitCategoryStat> get waits => _monitor.waits;
  @override
  List<FileIoStat> get fileIo => _monitor.fileIo;

  @override
  Future<void> refresh({bool includeSystemProcesses = false}) =>
      _monitor.refresh(includeSystemProcesses: includeSystemProcesses);

  @override
  Future<List<ExpensiveQuery>> expensiveQueries({
    ExpensiveQueryOrder orderBy = ExpensiveQueryOrder.cpu,
    int top = 25,
  }) => _monitor.expensiveQueries(orderBy: orderBy, top: top);
}

class _PackageXeSource implements XeEventSource {
  _PackageXeSource(this._reader);
  final XeLiveReader _reader;

  @override
  Future<List<XeEvent>> poll() => _reader.poll();
}

/// Production implementation backed by `sqlserver_admin`.
class PackageAdminService extends AdminService {
  const PackageAdminService();

  @override
  Future<ServerCapabilities> capabilities(DatabaseSession session) =>
      ServerCapabilities.detect(adminRunner(session));

  @override
  String backupScript(BackupOptions options) => admin.backupScript(options);

  @override
  int? parseProgress(SqlMessage message) => admin.parseProgressMessage(message);

  @override
  Future<List<BackupSetInfo>> backupHistory(
    DatabaseSession session,
    String database, {
    int limit = 100,
  }) => admin.backupHistory(adminRunner(session), database, limit: limit);

  @override
  Future<List<BackupHeader>> readBackupHeaders(
    DatabaseSession session,
    String path,
  ) => admin.readBackupHeaders(adminRunner(session), path);

  @override
  Future<List<BackupFileInfo>> readBackupFileList(
    DatabaseSession session,
    String path, {
    int position = 1,
  }) =>
      admin.readBackupFileList(adminRunner(session), path, position: position);

  @override
  Future<RestorePlan> planRestoreFromHistory(
    DatabaseSession session,
    String database, {
    String? targetDatabase,
    DateTime? pointInTime,
  }) => admin.planRestoreFromHistory(
    adminRunner(session),
    database,
    targetDatabase: targetDatabase,
    pointInTime: pointInTime,
  );

  @override
  RestorePlan planRestoreFromHeaders(
    String targetDatabase,
    Map<String, List<BackupHeader>> headersByPath, {
    DateTime? pointInTime,
  }) => admin.planRestoreFromHeaders(
    targetDatabase,
    headersByPath,
    pointInTime: pointInTime,
  );

  @override
  Map<String, String> relocateFiles(
    List<BackupFileInfo> files,
    String targetDatabase,
    String dataPath,
    String logPath,
  ) => admin.relocateFiles(files, targetDatabase, dataPath, logPath);

  @override
  String restoreScript(RestorePlan plan) => admin.restoreScript(plan);

  @override
  Future<List<LoginInfo>> listLogins(DatabaseSession session) =>
      admin.listLogins(adminRunner(session));

  @override
  Future<List<DatabaseUserInfo>> listUsers(DatabaseSession session) =>
      admin.listUsers(adminRunner(session));

  @override
  Future<List<RoleInfo>> listServerRoles(DatabaseSession session) =>
      admin.listServerRoles(adminRunner(session));

  @override
  Future<List<RoleInfo>> listDatabaseRoles(DatabaseSession session) =>
      admin.listDatabaseRoles(adminRunner(session));

  @override
  Future<List<PermissionInfo>> listPermissions(
    DatabaseSession session,
    String principal, {
    bool serverLevel = false,
  }) => admin.listPermissions(
    adminRunner(session),
    principal,
    serverLevel: serverLevel,
  );

  @override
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
  }) => admin.createLoginScript(
    name: name,
    kind: kind,
    password: password,
    defaultDatabase: defaultDatabase,
    defaultLanguage: defaultLanguage,
    checkPolicy: checkPolicy,
    checkExpiration: checkExpiration,
    mustChange: mustChange,
    disabled: disabled,
    serverRoles: serverRoles,
  );

  @override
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
  }) => admin.alterLoginScript(
    before,
    newPassword: newPassword,
    oldPassword: oldPassword,
    disabled: disabled,
    defaultDatabase: defaultDatabase,
    defaultLanguage: defaultLanguage,
    checkPolicy: checkPolicy,
    checkExpiration: checkExpiration,
    unlock: unlock,
    serverRoles: serverRoles,
  );

  @override
  String dropLoginScript(String name) => admin.dropLoginScript(name);

  @override
  String createUserScript({
    required String name,
    required UserKind kind,
    String? login,
    String? password,
    String? defaultSchema,
    List<String> roles = const [],
  }) => admin.createUserScript(
    name: name,
    kind: kind,
    login: login,
    password: password,
    defaultSchema: defaultSchema,
    roles: roles,
  );

  @override
  String alterUserScript(
    DatabaseUserInfo before, {
    String? newName,
    String? defaultSchema,
    String? login,
    List<String>? roles,
  }) => admin.alterUserScript(
    before,
    newName: newName,
    defaultSchema: defaultSchema,
    login: login,
    roles: roles,
  );

  @override
  String dropUserScript(String name) => admin.dropUserScript(name);

  @override
  String createRoleScript(String name, {bool server = false, String? owner}) =>
      admin.createRoleScript(name, server: server, owner: owner);

  @override
  String dropRoleScript(String name, {bool server = false}) =>
      admin.dropRoleScript(name, server: server);

  @override
  String roleMembershipScript(
    String role,
    String member, {
    required bool add,
    bool server = false,
  }) => admin.roleMembershipScript(role, member, add: add, server: server);

  @override
  String permissionScript({
    required List<String> permissions,
    required Securable securable,
    required String principal,
    PermissionState? state,
    bool revoke = false,
    bool cascade = false,
  }) => admin.permissionScript(
    permissions: permissions,
    securable: securable,
    principal: principal,
    state: state,
    revoke: revoke,
    cascade: cascade,
  );

  @override
  List<String> permissionsFor(SecurableKind kind) => admin.permissionsFor(kind);

  @override
  String maskSecrets(String script) => admin.maskSecrets(script);

  @override
  ActivitySampler activitySampler(DatabaseSession session) =>
      _PackageActivitySampler(session);

  @override
  Future<String?> queryPlanXml(DatabaseSession session, String planHandle) =>
      admin.queryPlanXml(adminRunner(session), planHandle);

  @override
  String killSessionScript(int sessionId) => admin.killSessionScript(sessionId);

  @override
  Future<bool> isAgentRunning(DatabaseSession session) =>
      admin.isAgentRunning(adminRunner(session));

  @override
  Future<List<AgentJob>> listJobs(DatabaseSession session) =>
      admin.listJobs(adminRunner(session));

  @override
  Future<AgentJob> readJob(DatabaseSession session, String jobName) =>
      admin.readJob(adminRunner(session), jobName);

  @override
  Future<List<JobHistoryEntry>> jobHistory(
    DatabaseSession session,
    String jobName, {
    int limit = 200,
  }) => admin.jobHistory(adminRunner(session), jobName, limit: limit);

  @override
  String createJobScript(AgentJob job, {bool replace = false}) =>
      admin.createJobScript(job, replace: replace);

  @override
  String startJobScript(String jobName, {String? stepName}) =>
      admin.startJobScript(jobName, stepName: stepName);

  @override
  String stopJobScript(String jobName) => admin.stopJobScript(jobName);

  @override
  String enableJobScript(String jobName, bool enabled) =>
      admin.enableJobScript(jobName, enabled);

  @override
  String deleteJobScript(String jobName) => admin.deleteJobScript(jobName);

  @override
  Future<QueryStoreOptions> readQueryStoreOptions(DatabaseSession session) =>
      admin.readQueryStoreOptions(adminRunner(session));

  @override
  String queryStoreSetupScript({
    required bool enabled,
    String operationMode = 'READ_WRITE',
    int? maxStorageMb,
    String? captureMode,
    int? staleQueryThresholdDays,
    int? intervalLengthMinutes,
  }) => admin.queryStoreSetupScript(
    enabled: enabled,
    operationMode: operationMode,
    maxStorageMb: maxStorageMb,
    captureMode: captureMode,
    staleQueryThresholdDays: staleQueryThresholdDays,
    intervalLengthMinutes: intervalLengthMinutes,
  );

  @override
  Future<List<QueryStoreQuery>> topQueries(
    DatabaseSession session, {
    QueryStoreMetric metric = QueryStoreMetric.duration,
    QueryStoreAggregate aggregate = QueryStoreAggregate.total,
    required DateTime from,
    required DateTime to,
    int top = 25,
  }) => admin.topQueries(
    adminRunner(session),
    metric: metric,
    aggregate: aggregate,
    from: from,
    to: to,
    top: top,
  );

  @override
  Future<List<RegressedQuery>> regressedQueries(
    DatabaseSession session, {
    QueryStoreMetric metric = QueryStoreMetric.duration,
    required DateTime recentFrom,
    required DateTime historyFrom,
    required DateTime to,
    int minExecutions = 1,
    int top = 25,
  }) => admin.regressedQueries(
    adminRunner(session),
    metric: metric,
    recentFrom: recentFrom,
    historyFrom: historyFrom,
    to: to,
    minExecutions: minExecutions,
    top: top,
  );

  @override
  Future<List<QueryStorePlan>> queryPlans(
    DatabaseSession session,
    int queryId, {
    required DateTime from,
  }) => admin.queryPlans(adminRunner(session), queryId, from: from);

  @override
  String forcePlanScript(int queryId, int planId) =>
      admin.forcePlanScript(queryId, planId);

  @override
  String unforcePlanScript(int queryId, int planId) =>
      admin.unforcePlanScript(queryId, planId);

  @override
  String get flushQueryStoreScript => admin.flushQueryStoreScript;

  @override
  Future<List<XeSessionInfo>> listXeSessions(
    DatabaseSession session, {
    bool databaseScoped = false,
  }) => admin.listXeSessions(
    adminRunner(session),
    databaseScoped: databaseScoped,
  );

  @override
  String createXeSessionScript(
    XeSessionTemplate template, {
    bool databaseScoped = false,
  }) => admin.createXeSessionScript(template, databaseScoped: databaseScoped);

  @override
  String startXeSessionScript(String name, {bool databaseScoped = false}) =>
      admin.startXeSessionScript(name, databaseScoped: databaseScoped);

  @override
  String stopXeSessionScript(String name, {bool databaseScoped = false}) =>
      admin.stopXeSessionScript(name, databaseScoped: databaseScoped);

  @override
  String dropXeSessionScript(String name, {bool databaseScoped = false}) =>
      admin.dropXeSessionScript(name, databaseScoped: databaseScoped);

  @override
  XeEventSource liveReader(
    DatabaseSession session,
    String sessionName, {
    bool databaseScoped = false,
  }) => _PackageXeSource(
    XeLiveReader(
      adminRunner(session),
      sessionName,
      databaseScoped: databaseScoped,
    ),
  );
}

/// The admin service. Tests override this with a fake.
final adminServiceProvider = Provider<AdminService>(
  (ref) => const PackageAdminService(),
);

/// Capabilities of a connected server (cached per server id).
final serverCapabilitiesProvider =
    FutureProvider.family<ServerCapabilities, String>((ref, serverId) async {
      final server = ref.read(workspaceProvider).serverById(serverId);
      if (server == null) throw StateError('Server is not connected.');
      final session = await server.databaseSession(
        ref.read(sessionFactoryProvider),
        'master',
      );
      return ref.read(adminServiceProvider).capabilities(session);
    });
