import 'package:sqlserver_admin/sqlserver_admin.dart';
import 'package:sqlserver_manage/src/admin/admin_service.dart';
import 'package:sqlserver_manage/src/data/database_session.dart';

/// Admin service with canned readers; scripts come from the real package
/// (so tests check the SQL the UI would run). Reader calls are recorded.
class FakeAdminService extends PackageAdminService {
  FakeAdminService();

  final List<String> calls = [];

  ServerCapabilities caps = const ServerCapabilities(
    engineEdition: 3,
    majorVersion: 16,
    edition: 'Developer Edition (64-bit)',
    productVersion: '16.0.4135.4',
    serverName: 'sql1',
    isAgentRunning: true,
    defaultBackupPath: '/var/opt/mssql/data',
    defaultDataPath: '/var/opt/mssql/data',
    defaultLogPath: '/var/opt/mssql/log',
    isSysAdmin: true,
  );

  List<BackupSetInfo> backupSets = const [];
  Map<String, List<BackupHeader>> headers = {};
  List<BackupFileInfo> fileList = const [
    BackupFileInfo(
      logicalName: 'SalesDb',
      physicalName: '/var/opt/mssql/data/SalesDb.mdf',
      isLog: false,
      sizeBytes: 8388608,
    ),
    BackupFileInfo(
      logicalName: 'SalesDb_log',
      physicalName: '/var/opt/mssql/data/SalesDb_log.ldf',
      isLog: true,
      sizeBytes: 8388608,
    ),
  ];

  List<LoginInfo> logins = const [
    LoginInfo(
      name: 'sa',
      type: PrincipalType.sqlLogin,
      isDisabled: false,
      defaultDatabase: 'master',
      checkPolicy: true,
      checkExpiration: false,
      serverRoles: ['sysadmin'],
    ),
    LoginInfo(
      name: 'app_login',
      type: PrincipalType.sqlLogin,
      isDisabled: false,
      defaultDatabase: 'SalesDb',
      checkPolicy: true,
      checkExpiration: false,
    ),
  ];
  List<DatabaseUserInfo> users = const [
    DatabaseUserInfo(
      name: 'app_user',
      type: PrincipalType.sqlLogin,
      login: 'app_login',
      defaultSchema: 'dbo',
      authentication: 'INSTANCE',
      roles: ['db_datareader'],
    ),
  ];
  List<RoleInfo> serverRoles = const [
    RoleInfo(name: 'public', isFixed: true),
    RoleInfo(name: 'sysadmin', isFixed: true, members: ['sa']),
    RoleInfo(name: 'dbcreator', isFixed: true),
  ];
  List<RoleInfo> databaseRoles = const [
    RoleInfo(name: 'public', isFixed: true),
    RoleInfo(name: 'db_datareader', isFixed: true, members: ['app_user']),
    RoleInfo(name: 'db_datawriter', isFixed: true),
    RoleInfo(name: 'reporting', isFixed: false, owner: 'dbo'),
  ];
  List<PermissionInfo> permissions = const [];

  FakeActivitySampler sampler = FakeActivitySampler();
  String? planXml;

  List<AgentJob> jobs = const [];
  Map<String, AgentJob> jobDetails = {};
  List<JobHistoryEntry> jobHistoryRows = const [];
  bool agentRunning = true;

  QueryStoreOptions qsOptions = const QueryStoreOptions(
    desiredState: 'READ_WRITE',
    actualState: 'READ_WRITE',
    currentStorageMb: 3,
    maxStorageMb: 1000,
    captureMode: 'AUTO',
    staleQueryThresholdDays: 30,
    intervalLengthMinutes: 60,
  );
  List<QueryStoreQuery> top = const [];
  List<RegressedQuery> regressed = const [];
  List<QueryStorePlan> plans = const [];

  List<XeSessionInfo> xeSessions = const [];
  FakeXeSource xeSource = FakeXeSource();

  @override
  Future<ServerCapabilities> capabilities(DatabaseSession session) async {
    calls.add('capabilities');
    return caps;
  }

  @override
  Future<List<BackupSetInfo>> backupHistory(
    DatabaseSession session,
    String database, {
    int limit = 100,
  }) async {
    calls.add('backupHistory:$database');
    return backupSets;
  }

  @override
  Future<List<BackupHeader>> readBackupHeaders(
    DatabaseSession session,
    String path,
  ) async {
    calls.add('readBackupHeaders:$path');
    final h = headers[path];
    if (h == null) throw StateError('Cannot open backup device $path.');
    return h;
  }

  @override
  Future<List<BackupFileInfo>> readBackupFileList(
    DatabaseSession session,
    String path, {
    int position = 1,
  }) async {
    calls.add('readBackupFileList:$path:$position');
    return fileList;
  }

  @override
  Future<RestorePlan> planRestoreFromHistory(
    DatabaseSession session,
    String database, {
    String? targetDatabase,
    DateTime? pointInTime,
  }) async {
    calls.add('planRestoreFromHistory:$database');
    return planRestoreFromHeaders(
      targetDatabase ?? database,
      headers,
      pointInTime: pointInTime,
    );
  }

  @override
  Future<List<LoginInfo>> listLogins(DatabaseSession session) async {
    calls.add('listLogins');
    return logins;
  }

  @override
  Future<List<DatabaseUserInfo>> listUsers(DatabaseSession session) async {
    calls.add('listUsers:${session.database}');
    return users;
  }

  @override
  Future<List<RoleInfo>> listServerRoles(DatabaseSession session) async {
    calls.add('listServerRoles');
    return serverRoles;
  }

  @override
  Future<List<RoleInfo>> listDatabaseRoles(DatabaseSession session) async {
    calls.add('listDatabaseRoles:${session.database}');
    return databaseRoles;
  }

  @override
  Future<List<PermissionInfo>> listPermissions(
    DatabaseSession session,
    String principal, {
    bool serverLevel = false,
  }) async {
    calls.add('listPermissions:$principal:$serverLevel');
    return [
      for (final p in permissions)
        if (p.grantee == principal) p,
    ];
  }

  @override
  ActivitySampler activitySampler(DatabaseSession session) {
    calls.add('activitySampler');
    return sampler;
  }

  @override
  Future<String?> queryPlanXml(
    DatabaseSession session,
    String planHandle,
  ) async {
    calls.add('queryPlanXml:$planHandle');
    return planXml;
  }

  @override
  Future<bool> isAgentRunning(DatabaseSession session) async => agentRunning;

  @override
  Future<List<AgentJob>> listJobs(DatabaseSession session) async {
    calls.add('listJobs');
    return jobs;
  }

  @override
  Future<AgentJob> readJob(DatabaseSession session, String jobName) async {
    calls.add('readJob:$jobName');
    final j = jobDetails[jobName];
    if (j == null) throw StateError("Job '$jobName' does not exist.");
    return j;
  }

  @override
  Future<List<JobHistoryEntry>> jobHistory(
    DatabaseSession session,
    String jobName, {
    int limit = 200,
  }) async {
    calls.add('jobHistory:$jobName');
    return jobHistoryRows;
  }

  @override
  Future<QueryStoreOptions> readQueryStoreOptions(
    DatabaseSession session,
  ) async {
    calls.add('readQueryStoreOptions:${session.database}');
    return qsOptions;
  }

  @override
  Future<List<QueryStoreQuery>> topQueries(
    DatabaseSession session, {
    QueryStoreMetric metric = QueryStoreMetric.duration,
    QueryStoreAggregate aggregate = QueryStoreAggregate.total,
    required DateTime from,
    required DateTime to,
    int top = 25,
  }) async {
    calls.add('topQueries:${metric.name}:${aggregate.name}');
    return this.top;
  }

  @override
  Future<List<RegressedQuery>> regressedQueries(
    DatabaseSession session, {
    QueryStoreMetric metric = QueryStoreMetric.duration,
    required DateTime recentFrom,
    required DateTime historyFrom,
    required DateTime to,
    int minExecutions = 1,
    int top = 25,
  }) async {
    calls.add('regressedQueries:${metric.name}');
    return regressed;
  }

  @override
  Future<List<QueryStorePlan>> queryPlans(
    DatabaseSession session,
    int queryId, {
    required DateTime from,
  }) async {
    calls.add('queryPlans:$queryId');
    return plans;
  }

  @override
  Future<List<XeSessionInfo>> listXeSessions(
    DatabaseSession session, {
    bool databaseScoped = false,
  }) async {
    calls.add('listXeSessions');
    return xeSessions;
  }

  @override
  XeEventSource liveReader(
    DatabaseSession session,
    String sessionName, {
    bool databaseScoped = false,
  }) {
    calls.add('liveReader:$sessionName');
    return xeSource;
  }
}

class FakeActivitySampler implements ActivitySampler {
  int refreshes = 0;
  final List<ExpensiveQueryOrder> orders = [];

  @override
  ActivityOverview? overview;
  @override
  List<ProcessInfo> processes = const [];
  @override
  List<WaitCategoryStat> waits = const [];
  @override
  List<FileIoStat> fileIo = const [];
  List<ExpensiveQuery> queries = const [];

  @override
  Future<void> refresh({bool includeSystemProcesses = false}) async {
    refreshes++;
    overview = ActivityOverview(
      cpuPercent: 10.0 + refreshes,
      waitingTasks: refreshes,
      databaseIoMbPerSecond: 0.5,
      batchRequestsPerSecond: 20.0 * refreshes,
    );
  }

  @override
  Future<List<ExpensiveQuery>> expensiveQueries({
    ExpensiveQueryOrder orderBy = ExpensiveQueryOrder.cpu,
    int top = 25,
  }) async {
    orders.add(orderBy);
    return queries;
  }
}

class FakeXeSource implements XeEventSource {
  final List<List<XeEvent>> batches = [];
  int polls = 0;

  @override
  Future<List<XeEvent>> poll() async {
    polls++;
    return batches.isEmpty ? const [] : batches.removeAt(0);
  }
}
