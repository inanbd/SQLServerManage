import 'package:sqlserver_tds/sqlserver_tds.dart';

enum JobOutcome { failed, succeeded, retry, cancelled, inProgress, unknown }

enum StepAction {
  quitWithSuccess(1),
  quitWithFailure(2),
  goToNextStep(3),
  goToStep(4);

  const StepAction(this.code);
  final int code;
}

class JobStep {
  const JobStep({
    required this.name,
    required this.command,
    this.id,
    this.subsystem = 'TSQL',
    this.database = 'master',
    this.onSuccess = StepAction.goToNextStep,
    this.onFailure = StepAction.quitWithFailure,
    this.onSuccessStep,
    this.onFailureStep,
    this.retryAttempts = 0,
    this.retryIntervalMinutes = 0,
  });

  /// 1-based step id (`null` for new steps; assigned in order).
  final int? id;
  final String name;
  final String subsystem;
  final String command;
  final String database;
  final StepAction onSuccess;
  final StepAction onFailure;
  final int? onSuccessStep;
  final int? onFailureStep;
  final int retryAttempts;
  final int retryIntervalMinutes;
}

enum ScheduleFrequency { once, daily, weekly, monthly, agentStart, idle }

class JobSchedule {
  const JobSchedule({
    required this.name,
    required this.frequency,
    this.enabled = true,
    this.everyNDays = 1,
    this.weekDays = const {},
    this.dayOfMonth = 1,
    this.everyNWeeksOrMonths = 1,
    this.startTime = const Duration(hours: 0),
    this.repeatEveryMinutes,
    this.startDate,
    this.endDate,
    this.description,
  });

  final String name;
  final ScheduleFrequency frequency;
  final bool enabled;

  /// Daily: every N days.
  final int everyNDays;

  /// Weekly: days 1 (Monday) .. 7 (Sunday), like [DateTime.weekday].
  final Set<int> weekDays;

  /// Monthly: day of the month.
  final int dayOfMonth;

  /// Weekly: every N weeks; monthly: every N months.
  final int everyNWeeksOrMonths;

  /// Time of day (or the first run of the day when repeating).
  final Duration startTime;

  /// Repeat every N minutes during the day (`null`: once a day).
  final int? repeatEveryMinutes;
  final DateTime? startDate;
  final DateTime? endDate;

  /// Server-generated text like "Occurs every day at 02:00:00".
  final String? description;
}

class JobHistoryEntry {
  const JobHistoryEntry({
    required this.instanceId,
    required this.stepId,
    required this.stepName,
    required this.outcome,
    required this.runAt,
    required this.duration,
    required this.message,
  });

  final int instanceId;

  /// 0 is the job outcome row.
  final int stepId;
  final String stepName;
  final JobOutcome outcome;
  final DateTime runAt;
  final Duration duration;
  final String message;
}

class AgentJob {
  const AgentJob({
    required this.name,
    this.id,
    this.enabled = true,
    this.description,
    this.category,
    this.owner,
    this.steps = const [],
    this.schedules = const [],
    this.startStepId = 1,
    this.isRunning = false,
    this.lastOutcome,
    this.lastRunAt,
    this.lastRunDuration,
    this.nextRunAt,
  });

  /// `job_id` (uniqueidentifier text); `null` for new jobs.
  final String? id;
  final String name;
  final bool enabled;
  final String? description;
  final String? category;
  final String? owner;
  final List<JobStep> steps;
  final List<JobSchedule> schedules;
  final int startStepId;
  final bool isRunning;
  final JobOutcome? lastOutcome;
  final DateTime? lastRunAt;
  final Duration? lastRunDuration;
  final DateTime? nextRunAt;
}

/// Whether the SQL Server Agent service is running.
Future<bool> isAgentRunning(SqlRunner run) async {
  final r = await run("SELECT COUNT(*) FROM sys.dm_exec_sessions "
      "WHERE program_name LIKE N'SQLAgent%';");
  return ((r.scalar as int?) ?? 0) > 0;
}

/// `run_date` (yyyymmdd) + `run_time` (hhmmss) to a DateTime.
DateTime? _agentDate(int? date, int? time) {
  if (date == null || date <= 0) return null;
  final t = time ?? 0;
  return DateTime(date ~/ 10000, (date ~/ 100) % 100, date % 100, t ~/ 10000,
      (t ~/ 100) % 100, t % 100);
}

/// `run_duration` (hhmmss) to a Duration.
Duration _agentDuration(int? v) {
  final d = v ?? 0;
  return Duration(
      hours: d ~/ 10000, minutes: (d ~/ 100) % 100, seconds: d % 100);
}

int _hhmmss(Duration d) =>
    d.inHours * 10000 + (d.inMinutes % 60) * 100 + d.inSeconds % 60;

int _yyyymmdd(DateTime d) => d.year * 10000 + d.month * 100 + d.day;

JobOutcome _outcome(Object? status) => switch (status) {
      0 => JobOutcome.failed,
      1 => JobOutcome.succeeded,
      2 => JobOutcome.retry,
      3 => JobOutcome.cancelled,
      4 => JobOutcome.inProgress,
      _ => JobOutcome.unknown,
    };

StepAction _action(Object? code) => switch (code) {
      1 => StepAction.quitWithSuccess,
      2 => StepAction.quitWithFailure,
      4 => StepAction.goToStep,
      _ => StepAction.goToNextStep,
    };

const _jobsSql = '''
SELECT CONVERT(nvarchar(36), j.job_id) AS job_id, j.name, j.enabled,
       j.description, c.name AS category, SUSER_SNAME(j.owner_sid) AS owner,
       j.start_step_id, ja.start_execution_date, ja.stop_execution_date,
       last.run_status, last.run_date, last.run_time, last.run_duration,
       nxt.next_run_date, nxt.next_run_time
FROM msdb.dbo.sysjobs j
LEFT JOIN msdb.dbo.syscategories c ON c.category_id = j.category_id
OUTER APPLY (SELECT TOP (1) a.start_execution_date, a.stop_execution_date
             FROM msdb.dbo.sysjobactivity a
             WHERE a.job_id = j.job_id
               AND a.session_id = (SELECT MAX(session_id) FROM msdb.dbo.syssessions)
             ORDER BY a.run_requested_date DESC) ja
OUTER APPLY (SELECT TOP (1) h.run_status, h.run_date, h.run_time, h.run_duration
             FROM msdb.dbo.sysjobhistory h
             WHERE h.job_id = j.job_id AND h.step_id = 0
             ORDER BY h.instance_id DESC) last
OUTER APPLY (SELECT TOP (1) js.next_run_date, js.next_run_time
             FROM msdb.dbo.sysjobschedules js
             WHERE js.job_id = j.job_id AND js.next_run_date > 0
             ORDER BY js.next_run_date, js.next_run_time) nxt
WHERE (@name IS NULL OR j.name = @name)
ORDER BY j.name;''';

AgentJob _jobFromRow(Map<String, Object?> m,
        {List<JobStep> steps = const [],
        List<JobSchedule> schedules = const []}) =>
    AgentJob(
      id: m['job_id'] as String?,
      name: m['name'] as String,
      enabled: m['enabled'] == 1,
      description: m['description'] as String?,
      category: m['category'] as String?,
      owner: m['owner'] as String?,
      startStepId: m['start_step_id'] as int? ?? 1,
      isRunning:
          m['start_execution_date'] != null && m['stop_execution_date'] == null,
      lastOutcome: m['run_status'] == null ? null : _outcome(m['run_status']),
      lastRunAt: _agentDate(m['run_date'] as int?, m['run_time'] as int?),
      lastRunDuration: m['run_duration'] == null
          ? null
          : _agentDuration(m['run_duration'] as int?),
      nextRunAt:
          _agentDate(m['next_run_date'] as int?, m['next_run_time'] as int?),
      steps: steps,
      schedules: schedules,
    );

/// Jobs with status (no steps/schedules; see [readJob]).
Future<List<AgentJob>> listJobs(SqlRunner run) async {
  final r = await run(_jobsSql, parameters: {'name': null});
  return [for (final m in r.first.maps) _jobFromRow(m)];
}

/// Full job definition with steps and schedules.
Future<AgentJob> readJob(SqlRunner run, String jobName) async {
  final r = await run('''
$_jobsSql
SELECT s.step_id, s.step_name, s.subsystem, s.command, s.database_name,
       s.on_success_action, s.on_success_step_id, s.on_fail_action,
       s.on_fail_step_id, s.retry_attempts, s.retry_interval
FROM msdb.dbo.sysjobsteps s
JOIN msdb.dbo.sysjobs j ON j.job_id = s.job_id
WHERE j.name = @name
ORDER BY s.step_id;
SELECT sc.name, sc.enabled, sc.freq_type, sc.freq_interval,
       sc.freq_subday_type, sc.freq_subday_interval,
       sc.freq_recurrence_factor, sc.active_start_date, sc.active_end_date,
       sc.active_start_time
FROM msdb.dbo.sysjobschedules js
JOIN msdb.dbo.sysschedules sc ON sc.schedule_id = js.schedule_id
JOIN msdb.dbo.sysjobs j ON j.job_id = js.job_id
WHERE j.name = @name
ORDER BY sc.name;''', parameters: {'name': jobName});
  if (r.first.rows.isEmpty) throw StateError('Job "$jobName" does not exist.');
  final steps = [
    for (final s in r.resultSets[1].maps)
      JobStep(
        id: s['step_id'] as int,
        name: s['step_name'] as String,
        subsystem: s['subsystem'] as String,
        command: s['command'] as String? ?? '',
        database: s['database_name'] as String? ?? 'master',
        onSuccess: _action(s['on_success_action']),
        onSuccessStep: s['on_success_step_id'] as int?,
        onFailure: _action(s['on_fail_action']),
        onFailureStep: s['on_fail_step_id'] as int?,
        retryAttempts: s['retry_attempts'] as int? ?? 0,
        retryIntervalMinutes: s['retry_interval'] as int? ?? 0,
      ),
  ];
  final schedules = [
    for (final c in r.resultSets[2].maps) _scheduleFromRow(c),
  ];
  return _jobFromRow(r.first.maps.first, steps: steps, schedules: schedules);
}

JobSchedule _scheduleFromRow(Map<String, Object?> c) {
  final freqType = c['freq_type'] as int;
  final interval = c['freq_interval'] as int? ?? 0;
  final subType = c['freq_subday_type'] as int? ?? 1;
  final subInterval = c['freq_subday_interval'] as int? ?? 0;
  final endDate = c['active_end_date'] as int?;
  final frequency = switch (freqType) {
    1 => ScheduleFrequency.once,
    4 => ScheduleFrequency.daily,
    8 => ScheduleFrequency.weekly,
    16 || 32 => ScheduleFrequency.monthly,
    64 => ScheduleFrequency.agentStart,
    _ => ScheduleFrequency.idle,
  };
  final schedule = JobSchedule(
    name: c['name'] as String,
    enabled: c['enabled'] == 1,
    frequency: frequency,
    everyNDays: freqType == 4 ? interval : 1,
    weekDays: freqType == 8 ? _weekDaysFromMask(interval) : const {},
    dayOfMonth: freqType == 16 ? interval : 1,
    everyNWeeksOrMonths: (c['freq_recurrence_factor'] as int?) ?? 1,
    startTime: _agentDuration(c['active_start_time'] as int?),
    repeatEveryMinutes: switch (subType) {
      4 => subInterval,
      8 => subInterval * 60,
      _ => null,
    },
    startDate: _agentDate(c['active_start_date'] as int?, 0),
    endDate:
        endDate == null || endDate >= 99991231 ? null : _agentDate(endDate, 0),
  );
  return JobSchedule(
    name: schedule.name,
    frequency: schedule.frequency,
    enabled: schedule.enabled,
    everyNDays: schedule.everyNDays,
    weekDays: schedule.weekDays,
    dayOfMonth: schedule.dayOfMonth,
    everyNWeeksOrMonths: schedule.everyNWeeksOrMonths,
    startTime: schedule.startTime,
    repeatEveryMinutes: schedule.repeatEveryMinutes,
    startDate: schedule.startDate,
    endDate: schedule.endDate,
    description: describeSchedule(schedule),
  );
}

// Agent weekday bits: 1 Sunday, 2 Monday, ... 64 Saturday.
Set<int> _weekDaysFromMask(int mask) => {
      for (var day = 1; day <= 7; day++)
        if (mask & _weekDayBit(day) != 0) day,
    };

int _weekDayBit(int dartWeekday) => dartWeekday == 7 ? 1 : 1 << dartWeekday;

const _dayNames = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday'
];

/// Human-readable schedule summary, e.g. "Occurs every day at 02:00:00."
String describeSchedule(JobSchedule s) {
  String time(Duration d) => '${d.inHours.toString().padLeft(2, '0')}:'
      '${(d.inMinutes % 60).toString().padLeft(2, '0')}:'
      '${(d.inSeconds % 60).toString().padLeft(2, '0')}';
  final when = s.repeatEveryMinutes == null
      ? 'at ${time(s.startTime)}'
      : 'every ${s.repeatEveryMinutes} minute(s) starting at ${time(s.startTime)}';
  return switch (s.frequency) {
    ScheduleFrequency.once =>
      'Occurs once${s.startDate == null ? '' : ' on ${s.startDate!.toIso8601String().substring(0, 10)}'} at ${time(s.startTime)}.',
    ScheduleFrequency.daily =>
      'Occurs every ${s.everyNDays == 1 ? 'day' : '${s.everyNDays} days'} $when.',
    ScheduleFrequency.weekly =>
      'Occurs every ${s.everyNWeeksOrMonths == 1 ? 'week' : '${s.everyNWeeksOrMonths} weeks'} on '
          '${(s.weekDays.toList()..sort()).map((d) => _dayNames[d - 1]).join(', ')} $when.',
    ScheduleFrequency.monthly =>
      'Occurs every ${s.everyNWeeksOrMonths == 1 ? 'month' : '${s.everyNWeeksOrMonths} months'} on day ${s.dayOfMonth} $when.',
    ScheduleFrequency.agentStart =>
      'Starts automatically when SQL Server Agent starts.',
    ScheduleFrequency.idle => 'Starts whenever the CPUs become idle.',
  };
}

/// Newest first; step rows and job-outcome rows (stepId 0).
Future<List<JobHistoryEntry>> jobHistory(SqlRunner run, String jobName,
    {int limit = 200}) async {
  final r = await run('''
SELECT TOP (@limit) h.instance_id, h.step_id, h.step_name, h.run_status,
       h.run_date, h.run_time, h.run_duration, h.message
FROM msdb.dbo.sysjobhistory h
JOIN msdb.dbo.sysjobs j ON j.job_id = h.job_id
WHERE j.name = @name
ORDER BY h.instance_id DESC;''', parameters: {'name': jobName, 'limit': limit});
  return [
    for (final m in r.first.maps)
      JobHistoryEntry(
        instanceId: m['instance_id'] as int,
        stepId: m['step_id'] as int,
        stepName: m['step_name'] as String? ?? '',
        outcome: _outcome(m['run_status']),
        runAt: _agentDate(m['run_date'] as int?, m['run_time'] as int?) ??
            DateTime.fromMillisecondsSinceEpoch(0),
        duration: _agentDuration(m['run_duration'] as int?),
        message: m['message'] as String? ?? '',
      ),
  ];
}

String _s(String v) => quoteString(v);

/// `msdb.dbo.sp_add_job` / steps / schedules / `sp_add_jobserver`, in a
/// transaction; with [replace], deletes an existing job of the same name.
String createJobScript(AgentJob job, {bool replace = false}) {
  final b = StringBuffer()
    ..writeln('BEGIN TRANSACTION;')
    ..writeln('DECLARE @ReturnCode int = 0;')
    ..writeln('DECLARE @jobId uniqueidentifier;');
  if (replace) {
    b
      ..writeln(
          'IF EXISTS (SELECT 1 FROM msdb.dbo.sysjobs WHERE name = ${_s(job.name)})')
      ..writeln(
          '    EXEC @ReturnCode = msdb.dbo.sp_delete_job @job_name = ${_s(job.name)}, '
          '@delete_unused_schedule = 1;')
      ..writeln('IF @ReturnCode <> 0 GOTO QuitWithRollback;');
  }
  final category = job.category ?? '[Uncategorized (Local)]';
  b
    ..writeln('IF NOT EXISTS (SELECT 1 FROM msdb.dbo.syscategories '
        'WHERE name = ${_s(category)} AND category_class = 1)')
    ..writeln(
        '    EXEC @ReturnCode = msdb.dbo.sp_add_category @class = N\'JOB\', '
        '@type = N\'LOCAL\', @name = ${_s(category)};')
    ..writeln('IF @ReturnCode <> 0 GOTO QuitWithRollback;')
    ..writeln(
        'EXEC @ReturnCode = msdb.dbo.sp_add_job @job_name = ${_s(job.name)}, '
        '@enabled = ${job.enabled ? 1 : 0}, '
        '@description = ${_s(job.description ?? '')}, '
        '@category_name = ${_s(category)}, '
        '${job.owner == null ? '' : '@owner_login_name = ${_s(job.owner!)}, '}'
        '@job_id = @jobId OUTPUT;')
    ..writeln('IF @ReturnCode <> 0 GOTO QuitWithRollback;');
  for (var i = 0; i < job.steps.length; i++) {
    final s = job.steps[i];
    final isLast = i == job.steps.length - 1;
    // "Go to the next step" on the last step means "quit with success".
    final onSuccess = isLast && s.onSuccess == StepAction.goToNextStep
        ? StepAction.quitWithSuccess
        : s.onSuccess;
    final onFailure = isLast && s.onFailure == StepAction.goToNextStep
        ? StepAction.quitWithFailure
        : s.onFailure;
    b
      ..writeln('EXEC @ReturnCode = msdb.dbo.sp_add_jobstep @job_id = @jobId, '
          '@step_name = ${_s(s.name)}, @step_id = ${i + 1}, '
          '@subsystem = ${_s(s.subsystem)}, @command = ${_s(s.command)}, '
          '@database_name = ${_s(s.database)}, '
          '@on_success_action = ${onSuccess.code}, '
          '@on_success_step_id = ${onSuccess == StepAction.goToStep ? s.onSuccessStep ?? 0 : 0}, '
          '@on_fail_action = ${onFailure.code}, '
          '@on_fail_step_id = ${onFailure == StepAction.goToStep ? s.onFailureStep ?? 0 : 0}, '
          '@retry_attempts = ${s.retryAttempts}, '
          '@retry_interval = ${s.retryIntervalMinutes};')
      ..writeln('IF @ReturnCode <> 0 GOTO QuitWithRollback;');
  }
  if (job.steps.isNotEmpty) {
    b
      ..writeln('EXEC @ReturnCode = msdb.dbo.sp_update_job @job_id = @jobId, '
          '@start_step_id = ${job.startStepId.clamp(1, job.steps.length)};')
      ..writeln('IF @ReturnCode <> 0 GOTO QuitWithRollback;');
  }
  for (final s in job.schedules) {
    final (freqType, freqInterval, recurrence) = switch (s.frequency) {
      ScheduleFrequency.once => (1, 0, 0),
      ScheduleFrequency.daily => (4, s.everyNDays, 0),
      ScheduleFrequency.weekly => (
          8,
          s.weekDays.fold<int>(0, (m, d) => m | _weekDayBit(d)),
          s.everyNWeeksOrMonths
        ),
      ScheduleFrequency.monthly => (16, s.dayOfMonth, s.everyNWeeksOrMonths),
      ScheduleFrequency.agentStart => (64, 0, 0),
      ScheduleFrequency.idle => (128, 0, 0),
    };
    final repeat = s.repeatEveryMinutes;
    b
      ..writeln(
          'EXEC @ReturnCode = msdb.dbo.sp_add_jobschedule @job_id = @jobId, '
          '@name = ${_s(s.name)}, @enabled = ${s.enabled ? 1 : 0}, '
          '@freq_type = $freqType, @freq_interval = $freqInterval, '
          '@freq_subday_type = ${repeat == null ? 1 : 4}, '
          '@freq_subday_interval = ${repeat ?? 0}, '
          '@freq_relative_interval = 0, '
          '@freq_recurrence_factor = $recurrence, '
          '@active_start_date = ${_yyyymmdd(s.startDate ?? DateTime.now())}, '
          '@active_end_date = ${s.endDate == null ? 99991231 : _yyyymmdd(s.endDate!)}, '
          '@active_start_time = ${_hhmmss(s.startTime)}, '
          '@active_end_time = 235959;')
      ..writeln('IF @ReturnCode <> 0 GOTO QuitWithRollback;');
  }
  b
    ..writeln("EXEC @ReturnCode = msdb.dbo.sp_add_jobserver @job_id = @jobId, "
        "@server_name = N'(local)';")
    ..writeln('IF @ReturnCode <> 0 GOTO QuitWithRollback;')
    ..writeln('COMMIT TRANSACTION;')
    ..writeln('GOTO EndSave;')
    ..writeln('QuitWithRollback:')
    ..writeln('    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;')
    ..writeln("    THROW 50000, N'Creating the job failed.', 1;")
    ..writeln('EndSave:');
  return b.toString();
}

String startJobScript(String jobName, {String? stepName}) =>
    'EXEC msdb.dbo.sp_start_job @job_name = ${_s(jobName)}'
    '${stepName == null ? '' : ', @step_name = ${_s(stepName)}'};';

String stopJobScript(String jobName) =>
    'EXEC msdb.dbo.sp_stop_job @job_name = ${_s(jobName)};';

String enableJobScript(String jobName, bool enabled) =>
    'EXEC msdb.dbo.sp_update_job @job_name = ${_s(jobName)}, '
    '@enabled = ${enabled ? 1 : 0};';

String deleteJobScript(String jobName) =>
    'EXEC msdb.dbo.sp_delete_job @job_name = ${_s(jobName)}, '
    '@delete_unused_schedule = 1;';
