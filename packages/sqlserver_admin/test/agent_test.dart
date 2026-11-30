// SQL Server Agent jobs against a real server with Agent running.
@Tags(['integration'])
library;

import 'package:sqlserver_admin/sqlserver_admin.dart';
import 'package:test/test.dart';

import 'support.dart';

const _job = 'SSM Test Job';

/// Waits until the job has a new outcome row (step 0) after [since].
Future<JobHistoryEntry> waitForOutcome(SqlRunner run, int since) async {
  for (var i = 0; i < 120; i++) {
    final history = await jobHistory(run, _job);
    final outcome = history.where((h) => h.stepId == 0 && h.instanceId > since);
    if (outcome.isNotEmpty) return outcome.first;
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
  throw StateError('Job did not finish in time');
}

Future<int> lastInstance(SqlRunner run) async {
  final h = await jobHistory(run, _job, limit: 1);
  return h.isEmpty ? 0 : h.first.instanceId;
}

void main() {
  test('create, read, run, history, replace, fail, disable and delete a job',
      () async {
    final admin = await connect();
    addTearDown(admin.close);
    final run = runnerOf(admin);
    expect(await isAgentRunning(run), isTrue);
    await recreateDatabase(admin, 'AgentTest');
    addTearDown(() => dropDatabase(admin, 'AgentTest'));
    await admin.query(
        'CREATE TABLE AgentTest.dbo.Runs (at datetime2 DEFAULT sysdatetime(), note nvarchar(50));');
    await admin.query(
        "IF EXISTS (SELECT 1 FROM msdb.dbo.sysjobs WHERE name = N'$_job') "
        "EXEC msdb.dbo.sp_delete_job @job_name = N'$_job';");
    addTearDown(() => admin.query(
        "IF EXISTS (SELECT 1 FROM msdb.dbo.sysjobs WHERE name = N'$_job') "
        "EXEC msdb.dbo.sp_delete_job @job_name = N'$_job';"));

    final job = AgentJob(
      name: _job,
      description: "Inserts a row; it's a test",
      steps: const [
        JobStep(
            name: 'Insert',
            database: 'AgentTest',
            command: "INSERT dbo.Runs (note) VALUES (N'from agent');",
            retryAttempts: 1,
            retryIntervalMinutes: 2),
        JobStep(name: 'Print', command: "PRINT 'done';"),
      ],
      schedules: [
        const JobSchedule(
            name: 'Nightly',
            frequency: ScheduleFrequency.daily,
            startTime: Duration(hours: 3, minutes: 15)),
        JobSchedule(
            name: 'Busy days',
            frequency: ScheduleFrequency.weekly,
            weekDays: const {1, 3, 7},
            repeatEveryMinutes: 30,
            startTime: const Duration(hours: 8),
            startDate: DateTime(2026, 1, 1),
            endDate: DateTime(2030, 12, 31)),
      ],
    );
    await admin.query(createJobScript(job));

    final read = await readJob(run, _job);
    expect(read.description, "Inserts a row; it's a test");
    expect(read.enabled, isTrue);
    expect(read.steps.map((s) => s.name), ['Insert', 'Print']);
    expect(read.steps.first.database, 'AgentTest');
    expect(read.steps.first.retryAttempts, 1);
    expect(read.steps.first.onSuccess, StepAction.goToNextStep);
    expect(read.steps.last.onSuccess, StepAction.quitWithSuccess);
    final nightly = read.schedules.firstWhere((s) => s.name == 'Nightly');
    expect(nightly.frequency, ScheduleFrequency.daily);
    expect(nightly.startTime, const Duration(hours: 3, minutes: 15));
    expect(nightly.description, 'Occurs every day at 03:15:00.');
    final busy = read.schedules.firstWhere((s) => s.name == 'Busy days');
    expect(busy.weekDays, {1, 3, 7});
    expect(busy.repeatEveryMinutes, 30);
    expect(busy.endDate, DateTime(2030, 12, 31));
    expect((await listJobs(run)).map((j) => j.name), contains(_job));

    // Run it and wait for the outcome.
    var since = await lastInstance(run);
    await admin.query(startJobScript(_job));
    var outcome = await waitForOutcome(run, since);
    expect(outcome.outcome, JobOutcome.succeeded);
    expect(
        (await admin.query('SELECT COUNT(*) FROM AgentTest.dbo.Runs')).scalar,
        1);
    final steps = (await jobHistory(run, _job))
        .where((h) => h.stepId > 0 && h.instanceId > since);
    expect(steps.map((s) => s.stepName), containsAll(['Insert', 'Print']));
    final listed = (await listJobs(run)).firstWhere((j) => j.name == _job);
    expect(listed.lastOutcome, JobOutcome.succeeded);
    expect(listed.lastRunAt, isNotNull);
    // nextRunAt comes from sysjobschedules, which Agent refreshes about
    // every 20 minutes, so a brand-new job may not have one yet.

    // Replace with a failing step.
    await admin.query(createJobScript(
        AgentJob(name: _job, steps: const [
          JobStep(
              name: 'Boom', command: "RAISERROR(N'planned failure', 16, 1);"),
        ]),
        replace: true));
    expect((await readJob(run, _job)).steps.single.name, 'Boom');
    since = await lastInstance(run);
    await admin.query(startJobScript(_job));
    outcome = await waitForOutcome(run, since);
    expect(outcome.outcome, JobOutcome.failed);
    final failedStep = (await jobHistory(run, _job))
        .firstWhere((h) => h.stepId == 1 && h.instanceId > since);
    expect(failedStep.message, contains('planned failure'));

    // Disable and delete.
    await admin.query(enableJobScript(_job, false));
    expect((await listJobs(run)).firstWhere((j) => j.name == _job).enabled,
        isFalse);
    await admin.query(deleteJobScript(_job));
    expect((await listJobs(run)).map((j) => j.name), isNot(contains(_job)));
  }, skip: skipReason, timeout: const Timeout(Duration(minutes: 3)));

  test('schedule descriptions', () {
    expect(
        describeSchedule(const JobSchedule(
            name: 'x',
            frequency: ScheduleFrequency.monthly,
            dayOfMonth: 15,
            everyNWeeksOrMonths: 2,
            startTime: Duration(hours: 1))),
        'Occurs every 2 months on day 15 at 01:00:00.');
    expect(startJobScript("O'Neil", stepName: 'Two'),
        "EXEC msdb.dbo.sp_start_job @job_name = N'O''Neil', @step_name = N'Two';");
  });
}
