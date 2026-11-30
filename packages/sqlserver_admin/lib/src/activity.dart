import 'package:sqlserver_tds/sqlserver_tds.dart';

/// One row of Activity Monitor's "Processes".
class ProcessInfo {
  const ProcessInfo({
    required this.sessionId,
    required this.isUserProcess,
    this.login,
    this.host,
    this.program,
    this.database,
    this.status,
    this.command,
    this.waitType,
    this.waitTimeMs,
    this.waitResource,
    this.blockedBy,
    this.isHeadBlocker = false,
    this.openTransactions = 0,
    this.cpuMs = 0,
    this.logicalReads = 0,
    this.memoryKb = 0,
    this.sqlText,
    this.loginTime,
    this.lastRequestStart,
  });

  final int sessionId;
  final bool isUserProcess;
  final String? login;
  final String? host;
  final String? program;
  final String? database;

  /// `running`, `runnable`, `sleeping`, `suspended`, ...
  final String? status;
  final String? command;
  final String? waitType;
  final int? waitTimeMs;
  final String? waitResource;

  /// Session blocking this one, if any.
  final int? blockedBy;

  /// Blocks others but is not blocked itself.
  final bool isHeadBlocker;
  final int openTransactions;
  final int cpuMs;
  final int logicalReads;
  final int memoryKb;

  /// Current statement (running) or most recent batch (sleeping).
  final String? sqlText;
  final DateTime? loginTime;
  final DateTime? lastRequestStart;
}

/// Wait time per category over a sampling interval.
class WaitCategoryStat {
  const WaitCategoryStat(this.category, this.waitMsPerSecond, this.waitingTasks,
      this.cumulativeWaitMs);

  /// SSMS-style category: CPU, Lock, Latch, Buffer IO, Network IO, ...
  final String category;
  final double waitMsPerSecond;
  final int waitingTasks;
  final int cumulativeWaitMs;
}

/// Data file I/O over a sampling interval.
class FileIoStat {
  const FileIoStat({
    required this.database,
    required this.fileName,
    required this.physicalName,
    required this.readMbPerSecond,
    required this.writeMbPerSecond,
    required this.readLatencyMs,
    required this.writeLatencyMs,
  });

  final String database;
  final String fileName;
  final String physicalName;
  final double readMbPerSecond;
  final double writeMbPerSecond;

  /// Average latency of I/Os in the interval (cumulative when no I/O).
  final double readLatencyMs;
  final double writeLatencyMs;
}

/// One of "Recent Expensive Queries" (sys.dm_exec_query_stats).
class ExpensiveQuery {
  const ExpensiveQuery({
    required this.queryHash,
    required this.text,
    required this.database,
    required this.executions,
    required this.totalCpuMs,
    required this.totalDurationMs,
    required this.totalLogicalReads,
    required this.totalLogicalWrites,
    required this.lastExecution,
    required this.planHandle,
  });

  final String queryHash;
  final String text;
  final String? database;
  final int executions;
  final double totalCpuMs;
  final double totalDurationMs;
  final int totalLogicalReads;
  final int totalLogicalWrites;
  final DateTime lastExecution;

  /// Hex `0x...` plan handle for [queryPlanXml].
  final String planHandle;

  double get avgCpuMs => executions == 0 ? 0 : totalCpuMs / executions;
  double get avgDurationMs =>
      executions == 0 ? 0 : totalDurationMs / executions;
}

enum ExpensiveQueryOrder {
  cpu,
  duration,
  logicalReads,
  logicalWrites,
  executions
}

/// The "Overview" graphs.
class ActivityOverview {
  const ActivityOverview({
    required this.cpuPercent,
    required this.waitingTasks,
    required this.databaseIoMbPerSecond,
    required this.batchRequestsPerSecond,
  });

  /// SQL Server process CPU (0-100), `null` if unavailable.
  final double? cpuPercent;
  final int waitingTasks;
  final double databaseIoMbPerSecond;
  final double batchRequestsPerSecond;
}

/// Activity Monitor: call [refresh] periodically; rates are computed from
/// the difference to the previous refresh (the first refresh has none).
class ActivityMonitor {
  ActivityMonitor(this.run, {DateTime Function()? clock})
      : _clock = clock ?? DateTime.now;

  final SqlRunner run;
  final DateTime Function() _clock;

  /// Latest values (after [refresh]).
  ActivityOverview? overview;
  List<ProcessInfo> processes = const [];
  List<WaitCategoryStat> waits = const [];
  List<FileIoStat> fileIo = const [];

  DateTime? _lastAt;
  Map<String, (int, int)> _lastWaits = const {}; // category -> (ms, count)
  Map<String, _FileSample> _lastFiles = const {};
  int? _lastBatches;

  /// Samples everything once.
  Future<void> refresh({bool includeSystemProcesses = false}) async {
    final r = await run(_refreshSql,
        parameters: {'all': includeSystemProcesses ? 1 : 0});
    final now = _clock();
    final seconds =
        _lastAt == null ? null : now.difference(_lastAt!).inMicroseconds / 1e6;
    _lastAt = now;

    // ---- Processes
    final rows = r.resultSets[0].maps.toList();
    final blockers = <int>{
      for (final m in rows)
        if (m['blocked_by'] != null) m['blocked_by'] as int,
    };
    final blocked = <int>{
      for (final m in rows)
        if (m['blocked_by'] != null) m['session_id'] as int,
    };
    final seen = <int>{};
    processes = [
      for (final m in rows)
        if (seen.add(m['session_id'] as int))
          ProcessInfo(
            sessionId: m['session_id'] as int,
            isUserProcess: m['is_user_process'] == true,
            login: m['login_name'] as String?,
            host: m['host_name'] as String?,
            program: m['program_name'] as String?,
            database: m['database_name'] as String?,
            status: m['status'] as String?,
            command: m['command'] as String?,
            waitType: m['wait_type'] as String?,
            waitTimeMs: m['wait_time'] as int?,
            waitResource: _blankToNull(m['wait_resource'] as String?),
            blockedBy: m['blocked_by'] as int?,
            isHeadBlocker: blockers.contains(m['session_id']) &&
                !blocked.contains(m['session_id']),
            openTransactions: m['open_transaction_count'] as int? ?? 0,
            cpuMs: m['cpu_time'] as int? ?? 0,
            logicalReads: m['logical_reads'] as int? ?? 0,
            memoryKb: m['memory_kb'] as int? ?? 0,
            sqlText: m['sql_text'] as String?,
            loginTime: (m['login_time'] as SqlDateTime?)?.toDateTime(),
            lastRequestStart:
                (m['last_request_start_time'] as SqlDateTime?)?.toDateTime(),
          ),
    ];

    // ---- Waits
    final cumulative = <String, (int, int)>{};
    for (final m in r.resultSets[1].maps) {
      final type = m['wait_type'] as String;
      if (_isIdleWait(type)) continue;
      final c = waitCategory(type);
      final prev = cumulative[c] ?? (0, 0);
      cumulative[c] = (
        prev.$1 + (m['wait_time_ms'] as int),
        prev.$2 + (m['waiting_tasks_count'] as int),
      );
    }
    final waitingNow = <String, int>{};
    for (final m in r.resultSets[2].maps) {
      final type = m['wait_type'] as String?;
      if (type == null || _isIdleWait(type)) continue;
      final c = waitCategory(type);
      waitingNow[c] = (waitingNow[c] ?? 0) + 1;
    }
    waits = [
      for (final e in cumulative.entries)
        WaitCategoryStat(
          e.key,
          seconds == null || seconds <= 0
              ? 0
              : ((e.value.$1 - (_lastWaits[e.key]?.$1 ?? e.value.$1)) / seconds)
                  .clamp(0, double.infinity)
                  .toDouble(),
          waitingNow[e.key] ?? 0,
          e.value.$1,
        ),
    ]..sort((a, b) {
        final c = b.waitMsPerSecond.compareTo(a.waitMsPerSecond);
        return c != 0 ? c : b.cumulativeWaitMs.compareTo(a.cumulativeWaitMs);
      });
    _lastWaits = cumulative;

    // ---- File I/O
    final files = <String, _FileSample>{};
    final io = <FileIoStat>[];
    var totalBytes = 0.0;
    for (final m in r.resultSets[3].maps) {
      final key = '${m['database_id']}:${m['file_id']}';
      final sample = _FileSample(
        m['num_of_reads'] as int,
        m['num_of_bytes_read'] as int,
        m['io_stall_read_ms'] as int,
        m['num_of_writes'] as int,
        m['num_of_bytes_written'] as int,
        m['io_stall_write_ms'] as int,
      );
      files[key] = sample;
      final prev = _lastFiles[key];
      final dReads = prev == null ? sample.reads : sample.reads - prev.reads;
      final dWrites =
          prev == null ? sample.writes : sample.writes - prev.writes;
      final dReadBytes = prev == null ? 0 : sample.bytesRead - prev.bytesRead;
      final dWriteBytes =
          prev == null ? 0 : sample.bytesWritten - prev.bytesWritten;
      final dReadStall =
          prev == null ? sample.readStall : sample.readStall - prev.readStall;
      final dWriteStall = prev == null
          ? sample.writeStall
          : sample.writeStall - prev.writeStall;
      double rate(int bytes) =>
          seconds == null || seconds <= 0 ? 0 : bytes / 1048576 / seconds;
      totalBytes += dReadBytes + dWriteBytes;
      io.add(FileIoStat(
        database: m['database_name'] as String? ?? '?',
        fileName: m['file_name'] as String,
        physicalName: m['physical_name'] as String,
        readMbPerSecond: rate(dReadBytes),
        writeMbPerSecond: rate(dWriteBytes),
        readLatencyMs: dReads > 0
            ? dReadStall / dReads
            : (sample.reads > 0 ? sample.readStall / sample.reads : 0),
        writeLatencyMs: dWrites > 0
            ? dWriteStall / dWrites
            : (sample.writes > 0 ? sample.writeStall / sample.writes : 0),
      ));
    }
    io.sort((a, b) => (b.readMbPerSecond + b.writeMbPerSecond)
        .compareTo(a.readMbPerSecond + a.writeMbPerSecond));
    fileIo = io;
    _lastFiles = files;

    // ---- Overview
    final o = r.resultSets[4].maps.first;
    final batches = o['batch_requests'] as int?;
    final batchRate = seconds == null ||
            seconds <= 0 ||
            batches == null ||
            _lastBatches == null
        ? 0.0
        : ((batches - _lastBatches!) / seconds)
            .clamp(0, double.infinity)
            .toDouble();
    _lastBatches = batches;
    final cpu = o['cpu_value'] as int?;
    final cpuBase = o['cpu_base'] as int?;
    double? cpuPercent;
    if (cpu != null && cpuBase != null && cpuBase > 0) {
      cpuPercent = (cpu / cpuBase * 100).clamp(0, 100).toDouble();
    } else if (o['ring_cpu'] != null) {
      cpuPercent = (o['ring_cpu'] as int).toDouble();
    }
    overview = ActivityOverview(
      cpuPercent: cpuPercent,
      waitingTasks: waitingNow.values.fold(0, (a, b) => a + b),
      databaseIoMbPerSecond:
          seconds == null || seconds <= 0 ? 0 : totalBytes / 1048576 / seconds,
      batchRequestsPerSecond: batchRate,
    );
  }

  Future<List<ExpensiveQuery>> expensiveQueries(
      {ExpensiveQueryOrder orderBy = ExpensiveQueryOrder.cpu,
      int top = 25}) async {
    final order = switch (orderBy) {
      ExpensiveQueryOrder.cpu => 'qs.total_worker_time',
      ExpensiveQueryOrder.duration => 'qs.total_elapsed_time',
      ExpensiveQueryOrder.logicalReads => 'qs.total_logical_reads',
      ExpensiveQueryOrder.logicalWrites => 'qs.total_logical_writes',
      ExpensiveQueryOrder.executions => 'qs.execution_count',
    };
    final r = await run('''
SELECT TOP (@top)
       CONVERT(varchar(20), qs.query_hash, 1) AS query_hash,
       SUBSTRING(t.text, qs.statement_start_offset / 2 + 1,
         (CASE qs.statement_end_offset WHEN -1 THEN DATALENGTH(t.text)
          ELSE qs.statement_end_offset END - qs.statement_start_offset) / 2 + 1)
         AS statement_text,
       DB_NAME(CAST(pa.value AS int)) AS database_name,
       qs.execution_count,
       qs.total_worker_time / 1000.0 AS cpu_ms,
       qs.total_elapsed_time / 1000.0 AS duration_ms,
       qs.total_logical_reads, qs.total_logical_writes,
       qs.last_execution_time,
       CONVERT(varchar(130), qs.plan_handle, 1) AS plan_handle
FROM sys.dm_exec_query_stats qs
CROSS APPLY sys.dm_exec_sql_text(qs.sql_handle) t
OUTER APPLY (SELECT value FROM sys.dm_exec_plan_attributes(qs.plan_handle)
             WHERE attribute = N'dbid') pa
ORDER BY $order DESC;''', parameters: {'top': top});
    double ms(Object? v) => switch (v) {
          SqlDecimal() => v.toDouble(),
          num() => v.toDouble(),
          _ => 0,
        };
    return [
      for (final m in r.first.maps)
        ExpensiveQuery(
          queryHash: m['query_hash'] as String,
          text: (m['statement_text'] as String? ?? '').trim(),
          database: m['database_name'] as String?,
          executions: m['execution_count'] as int,
          totalCpuMs: ms(m['cpu_ms']),
          totalDurationMs: ms(m['duration_ms']),
          totalLogicalReads: m['total_logical_reads'] as int,
          totalLogicalWrites: m['total_logical_writes'] as int,
          lastExecution: (m['last_execution_time'] as SqlDateTime).toDateTime(),
          planHandle: m['plan_handle'] as String,
        ),
    ];
  }
}

class _FileSample {
  const _FileSample(this.reads, this.bytesRead, this.readStall, this.writes,
      this.bytesWritten, this.writeStall);
  final int reads;
  final int bytesRead;
  final int readStall;
  final int writes;
  final int bytesWritten;
  final int writeStall;
}

String? _blankToNull(String? s) => s == null || s.trim().isEmpty ? null : s;

final _idleWaits =
    RegExp(r'^(BROKER_|CHECKPOINT_QUEUE|CLR_AUTO_EVENT|CLR_MANUAL_EVENT|'
        r'CLR_SEMAPHORE|DBMIRROR|DIRTY_PAGE_POLL|DISPATCHER_QUEUE_SEMAPHORE|'
        r'FT_IFTS|FT_IFTSHC_MUTEX|HADR_|KSOURCE_WAKEUP|LAZYWRITER_SLEEP|'
        r'LOGMGR_QUEUE|MEMORY_ALLOCATION_EXT|ONDEMAND_TASK_QUEUE|PARALLEL_REDO|'
        r'PREEMPTIVE_|PVS_PREALLOCATE|PWAIT_|QDS_|REDO_THREAD_PENDING_WORK|'
        r'REQUEST_FOR_DEADLOCK_SEARCH|RESOURCE_QUEUE|SERVER_IDLE_CHECK|SLEEP_|'
        r'SNI_HTTP_ACCEPT|SOS_WORK_DISPATCHER|SP_SERVER_DIAGNOSTICS_SLEEP|'
        r'SQLTRACE_|UCS_SESSION_REGISTRATION|VDI_CLIENT_OTHER|WAIT_FOR_RESULTS|'
        r'WAITFOR|WAIT_XTP_|XE_|CXCONSUMER|SOS_SYNC_TASK_ENQUEUE_EVENT|'
        r'BACKUPTHREAD|BACKUPIO|WAIT_ON_SYNC_STATISTICS_REFRESH)');

bool _isIdleWait(String type) => _idleWaits.hasMatch(type);

/// SSMS-style category for a wait type.
String waitCategory(String type) {
  if (type.startsWith('LCK_')) return 'Lock';
  if (type.startsWith('PAGEIOLATCH_')) return 'Buffer I/O';
  if (type.startsWith('PAGELATCH_')) return 'Buffer Latch';
  if (type.startsWith('LATCH_')) return 'Latch';
  if (type == 'ASYNC_NETWORK_IO' || type.startsWith('NET_')) {
    return 'Network I/O';
  }
  if (type == 'WRITELOG' || type.startsWith('LOG')) return 'Logging';
  if (type == 'SOS_SCHEDULER_YIELD') return 'CPU';
  if (type == 'THREADPOOL') return 'Worker Thread';
  if (type.startsWith('CXPACKET') ||
      type.startsWith('EXCHANGE') ||
      type.startsWith('CX')) {
    return 'Parallelism';
  }
  if (type == 'RESOURCE_SEMAPHORE_QUERY_COMPILE') return 'Compilation';
  if (type.startsWith('RESOURCE_SEMAPHORE') ||
      type == 'CMEMTHREAD' ||
      type.startsWith('SOS_RESERVEDMEMBLOCKLIST')) {
    return 'Memory';
  }
  if (type.startsWith('IO_COMPLETION') || type.startsWith('ASYNC_IO')) {
    return 'Other Disk I/O';
  }
  if (type.startsWith('BACKUP')) return 'Backup';
  if (type.startsWith('TRAN_') ||
      type.startsWith('DTC') ||
      type.startsWith('XACT')) {
    return 'Transaction';
  }
  if (type.startsWith('SQLCLR') || type.startsWith('CLR')) return 'SQLCLR';
  return 'Other';
}

const _refreshSql = '''
SELECT s.session_id, s.is_user_process, s.login_name, s.host_name,
       s.program_name,
       DB_NAME(COALESCE(r.database_id, s.database_id)) AS database_name,
       COALESCE(r.status, s.status) AS status, r.command, r.wait_type,
       r.wait_time, r.wait_resource,
       NULLIF(r.blocking_session_id, 0) AS blocked_by,
       s.open_transaction_count, s.cpu_time, s.logical_reads,
       s.memory_usage * 8 AS memory_kb, s.login_time,
       s.last_request_start_time,
       COALESCE(
         SUBSTRING(t.text, r.statement_start_offset / 2 + 1,
           (CASE r.statement_end_offset WHEN -1 THEN DATALENGTH(t.text)
            ELSE r.statement_end_offset END - r.statement_start_offset) / 2 + 1),
         recent.text) AS sql_text
FROM sys.dm_exec_sessions s
LEFT JOIN sys.dm_exec_requests r ON r.session_id = s.session_id
OUTER APPLY sys.dm_exec_sql_text(r.sql_handle) t
OUTER APPLY (SELECT TOP (1) st.text
             FROM sys.dm_exec_connections c
             CROSS APPLY sys.dm_exec_sql_text(c.most_recent_sql_handle) st
             WHERE c.session_id = s.session_id) recent
WHERE @all = 1 OR s.is_user_process = 1
ORDER BY s.session_id;

SELECT wait_type, waiting_tasks_count, wait_time_ms
FROM sys.dm_os_wait_stats
WHERE wait_time_ms > 0;

SELECT wait_type FROM sys.dm_os_waiting_tasks;

SELECT DB_NAME(vfs.database_id) AS database_name, vfs.database_id,
       vfs.file_id, mf.name AS file_name, mf.physical_name,
       vfs.num_of_reads, vfs.num_of_bytes_read, vfs.io_stall_read_ms,
       vfs.num_of_writes, vfs.num_of_bytes_written, vfs.io_stall_write_ms
FROM sys.dm_io_virtual_file_stats(NULL, NULL) vfs
JOIN sys.master_files mf
  ON mf.database_id = vfs.database_id AND mf.file_id = vfs.file_id;

SELECT
  (SELECT cntr_value FROM sys.dm_os_performance_counters
    WHERE counter_name = N'Batch Requests/sec'
      AND object_name LIKE N'%SQL Statistics%') AS batch_requests,
  (SELECT SUM(cntr_value) FROM sys.dm_os_performance_counters
    WHERE counter_name = N'CPU usage %'
      AND object_name LIKE N'%Resource Pool Stats%') AS cpu_value,
  (SELECT SUM(cntr_value) FROM sys.dm_os_performance_counters
    WHERE counter_name = N'CPU usage % base'
      AND object_name LIKE N'%Resource Pool Stats%') AS cpu_base,
  (SELECT TOP (1) x.record.value(
      '(./Record/SchedulerMonitorEvent/SystemHealth/ProcessUtilization)[1]',
      'int')
   FROM (SELECT CONVERT(xml, record) AS record, timestamp
         FROM sys.dm_os_ring_buffers
         WHERE ring_buffer_type = N'RING_BUFFER_SCHEDULER_MONITOR'
           AND record LIKE N'%<SystemHealth>%') x
   ORDER BY x.timestamp DESC) AS ring_cpu;''';

/// Cached plan of a query (showplan XML), or `null` if evicted.
Future<String?> queryPlanXml(SqlRunner run, String planHandle) async {
  if (!RegExp(r'^0x[0-9A-Fa-f]+$').hasMatch(planHandle)) {
    throw ArgumentError.value(planHandle, 'planHandle', 'Not a hex handle');
  }
  final r = await run(
      'SELECT CAST(query_plan AS nvarchar(max)) FROM '
      'sys.dm_exec_query_plan(CONVERT(varbinary(64), @h, 1));',
      parameters: {'h': planHandle});
  return r.scalar as String?;
}

/// `KILL n`.
String killSessionScript(int sessionId) {
  if (sessionId <= 0) {
    throw ArgumentError.value(sessionId, 'sessionId', 'Invalid session id');
  }
  return 'KILL $sessionId;';
}
