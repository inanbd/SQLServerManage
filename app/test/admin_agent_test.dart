import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_admin/sqlserver_admin.dart';
import 'package:sqlserver_manage/src/admin/agent_ui.dart';
import 'package:sqlserver_manage/src/workspace/workspace.dart';

import 'support/fake_admin.dart';
import 'support/fake_session.dart';
import 'support/test_app.dart';

Future<void> _rightClick(WidgetTester tester, String text) async {
  await tester.tap(find.text(text).first, buttons: kSecondaryButton);
  await settle(tester, frames: 4);
}

Future<void> _menu(WidgetTester tester, List<String> path) async {
  for (final label in path) {
    await tester.tap(find.text(label).last);
    await settle(tester, frames: 4);
  }
}

Iterable<String> _executed(FakeSessionFactory f) =>
    f.sessions.expand((s) => s.executed);

final _nightly = AgentJob(
  id: '6f1c',
  name: 'Nightly backup',
  description: 'Full backup',
  owner: 'sa',
  steps: const [
    JobStep(id: 1, name: 'Backup', command: 'BACKUP DATABASE SalesDb ...'),
    JobStep(
      id: 2,
      name: 'Cleanup',
      command: 'EXEC dbo.Cleanup',
      database: 'SalesDb',
      onSuccess: StepAction.quitWithSuccess,
    ),
  ],
  schedules: const [
    JobSchedule(
      name: 'Daily',
      frequency: ScheduleFrequency.daily,
      startTime: Duration(hours: 3, minutes: 15),
      description: 'Occurs every day at 03:15:00.',
    ),
  ],
  lastOutcome: JobOutcome.succeeded,
  lastRunAt: DateTime(2026, 11, 30, 3, 15),
);

Future<(dynamic, FakeSessionFactory, FakeAdminService)> _start(
  WidgetTester tester,
) async {
  final factory = FakeSessionFactory();
  final admin = FakeAdminService()
    ..jobs = [
      _nightly,
      const AgentJob(name: 'Purge history', enabled: false),
      AgentJob(
        name: 'Reindex',
        isRunning: true,
        lastOutcome: JobOutcome.failed,
        lastRunAt: DateTime(2026, 11, 29, 1),
      ),
    ]
    ..jobDetails = {
      'Nightly backup': _nightly,
      'Reindex': const AgentJob(
        name: 'Reindex',
        steps: [JobStep(name: 'Rebuild', command: 'ALTER INDEX ALL ...')],
      ),
    };
  final container = await pumpApp(tester, factory: factory, admin: admin);
  await connectDirectly(container, factory);
  await settle(tester);
  await tester.tap(find.text('SQL Server Agent'));
  await settle(tester);
  await tester.tap(find.text('Jobs'));
  await settle(tester);
  return (container, factory, admin);
}

void main() {
  testWidgets('Jobs: list, start at step, disable, delete, history', (
    tester,
  ) async {
    final (_, factory, admin) = await _start(tester);
    expect(find.text('Nightly backup'), findsOneWidget);
    expect(find.text('Purge history (disabled)'), findsOneWidget);
    expect(find.text('Reindex'), findsOneWidget);

    // Start at step 2 (the job has two steps).
    await _rightClick(tester, 'Nightly backup');
    await _menu(tester, ['Start Job at Step…']);
    await settle(tester);
    expect(find.byKey(const Key('job.startAt')), findsOneWidget);
    await tester.tap(find.byKey(const Key('job.startAt.2')));
    await settle(tester);
    final start = _executed(factory)
        .lastWhere((s) => s.contains('sp_start_job'));
    expect(start, contains("@job_name = N'Nightly backup'"));
    expect(start, contains("@step_name = N'Cleanup'"));

    // Disable.
    await _rightClick(tester, 'Nightly backup');
    await _menu(tester, ['Disable']);
    await settle(tester);
    expect(
      _executed(
        factory,
      ).any((s) => s.contains('sp_update_job') && s.contains('@enabled = 0')),
      isTrue,
    );

    // Enable for the disabled one.
    await _rightClick(tester, 'Purge history (disabled)');
    expect(find.byKey(const Key('oe.menu.enableJob')), findsOneWidget);
    await tester.tapAt(Offset.zero);
    await settle(tester, frames: 4);

    // History: runs with expandable step rows.
    admin.jobHistoryRows = [
      JobHistoryEntry(
        instanceId: 1,
        stepId: 1,
        stepName: 'Backup',
        outcome: JobOutcome.succeeded,
        runAt: DateTime(2026, 11, 30, 3, 15),
        duration: const Duration(seconds: 40),
        message: 'Executed as user: dbo.',
      ),
      JobHistoryEntry(
        instanceId: 2,
        stepId: 2,
        stepName: 'Cleanup',
        outcome: JobOutcome.failed,
        runAt: DateTime(2026, 11, 30, 3, 16),
        duration: const Duration(seconds: 1),
        message: 'Invalid object name.',
      ),
      JobHistoryEntry(
        instanceId: 3,
        stepId: 0,
        stepName: '(Job outcome)',
        outcome: JobOutcome.failed,
        runAt: DateTime(2026, 11, 30, 3, 15),
        duration: const Duration(seconds: 41),
        message: 'The job failed.',
      ),
    ];
    await _rightClick(tester, 'Nightly backup');
    await _menu(tester, ['View History']);
    await settle(tester);
    expect(find.byKey(const Key('job.history')), findsOneWidget);
    expect(find.textContaining('Failed'), findsOneWidget);
    expect(find.text('Step 2: Cleanup'), findsNothing);
    await tester.tap(find.byKey(const Key('job.history.run.0')));
    await settle(tester, frames: 6);
    expect(find.text('Step 1: Backup'), findsOneWidget);
    expect(find.text('Step 2: Cleanup'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await settle(tester, frames: 4);

    // Delete with confirmation.
    await _rightClick(tester, 'Reindex');
    expect(
      tester
          .widget<MenuItemButton>(find.byKey(const Key('oe.menu.stopJob')))
          .onPressed,
      isNotNull,
      reason: 'Reindex is running',
    );
    await _menu(tester, ['Delete']);
    expect(find.byKey(const Key('confirm.dialog')), findsOneWidget);
    await tester.tap(find.byKey(const Key('confirm.ok')));
    await settle(tester);
    expect(
      _executed(factory).any(
        (s) =>
            s.contains('sp_delete_job') && s.contains("@job_name = N'Reindex'"),
      ),
      isTrue,
    );
  });

  testWidgets('New Job: general, steps (add, reorder), weekly schedule', (
    tester,
  ) async {
    final (_, factory, _) = await _start(tester);
    await _rightClick(tester, 'Jobs');
    await _menu(tester, ['New Job…']);
    await settle(tester);
    expect(find.byKey(const Key('job.dialog')), findsOneWidget);
    await tester.enterText(find.byKey(const Key('job.name')), 'ETL');

    await tester.tap(find.byKey(const Key('admin.page.Steps')));
    await settle(tester, frames: 4);
    for (final (name, command) in [
      ('Load', 'EXEC dbo.Load'),
      ('Transform', 'EXEC dbo.Transform'),
    ]) {
      await tester.tap(find.byKey(const Key('job.step.new')));
      await settle(tester, frames: 6);
      await tester.enterText(find.byKey(const Key('step.name')), name);
      await tester.enterText(find.byKey(const Key('step.command')), command);
      await tester.tap(find.byKey(const Key('step.ok')));
      await settle(tester, frames: 6);
    }
    expect(find.text('Load'), findsOneWidget);
    expect(find.text('Transform'), findsOneWidget);
    // Move "Transform" up: it becomes step 1.
    await tester.tap(find.byKey(const Key('job.step.up')));
    await settle(tester, frames: 4);

    await tester.tap(find.byKey(const Key('admin.page.Schedules')));
    await settle(tester, frames: 4);
    await tester.tap(find.byKey(const Key('job.schedule.new')));
    await settle(tester, frames: 6);
    await tester.tap(find.byKey(const Key('schedule.frequency')));
    await settle(tester, frames: 4);
    await tester.tap(find.text('Recurring - weekly').last);
    await settle(tester, frames: 4);
    await tester.tap(find.byKey(const Key('schedule.ok')));
    await settle(tester, frames: 4);
    expect(find.text('Choose at least one day of the week.'), findsOneWidget);
    await tester.tap(find.byKey(const Key('schedule.day.1')));
    await tester.tap(find.byKey(const Key('schedule.day.5')));
    await tester.enterText(find.byKey(const Key('schedule.time')), '22:30');
    await tester.tap(find.byKey(const Key('schedule.ok')));
    await settle(tester, frames: 6);
    expect(find.text('Schedule 1'), findsOneWidget);

    await tester.tap(find.byKey(const Key('admin.ok')));
    await settle(tester);
    expect(find.byKey(const Key('job.dialog')), findsNothing);
    final script = _executed(factory).join('\n');
    expect(script, contains("sp_add_job @job_name = N'ETL'"));
    expect(
      script.indexOf("@step_name = N'Transform'"),
      lessThan(script.indexOf("@step_name = N'Load'")),
    );
    expect(script, contains('sp_add_jobschedule'));
    expect(script, contains('@freq_type = 8'));
  });

  testWidgets('Job Activity Monitor lists jobs with status and actions', (
    tester,
  ) async {
    final (container, factory, admin) = await _start(tester);
    await tester.tap(find.text('Job Activity Monitor'));
    await settle(tester);
    final doc = container
        .read(workspaceProvider)
        .tabs
        .whereType<JobActivityMonitorDocument>()
        .single;
    expect(admin.calls, contains('listJobs'));
    expect(find.text('Executing'), findsOneWidget);
    expect(find.text('Not scheduled'), findsNWidgets(3));
    doc.select('Reindex');
    await settle(tester, frames: 4);
    expect(
      tester
          .widget<OutlinedButton>(find.byKey(const Key('jam.start')))
          .onPressed,
      isNull,
    );
    await tester.tap(find.byKey(const Key('jam.stop')));
    await settle(tester, frames: 4);
    await tester.tap(find.byKey(const Key('confirm.ok')));
    await settle(tester);
    expect(_executed(factory).any((s) => s.contains('sp_stop_job')), isTrue);
    expect(
      admin.calls.where((c) => c == 'listJobs').length,
      greaterThanOrEqualTo(2),
      reason: 'refreshed after the action',
    );
  });

  test('groupJobHistory groups step rows under their outcome', () {
    JobHistoryEntry e(int id, int step, JobOutcome o) => JobHistoryEntry(
      instanceId: id,
      stepId: step,
      stepName: 's$step',
      outcome: o,
      runAt: DateTime(2026, 1, 1, 0, id),
      duration: Duration.zero,
      message: '',
    );
    final runs = groupJobHistory([
      e(5, 1, JobOutcome.succeeded),
      e(1, 1, JobOutcome.succeeded),
      e(3, 0, JobOutcome.succeeded),
      e(2, 2, JobOutcome.succeeded),
      e(4, 0, JobOutcome.failed),
    ]);
    expect(runs, hasLength(3));
    expect(runs[0].outcome.outcome, JobOutcome.inProgress);
    expect(runs[0].steps.map((s) => s.instanceId), [5]);
    expect(runs[1].outcome.instanceId, 4);
    expect(runs[1].steps, isEmpty);
    expect(runs[2].steps.map((s) => s.instanceId), [1, 2]);
  });

  test('moving steps keeps the start step and the last step quitting', () {
    final c = JobController(
      before: const AgentJob(
        name: 'j',
        steps: [
          JobStep(name: 'A', command: 'a'),
          JobStep(name: 'B', command: 'b'),
          JobStep(
            name: 'C',
            command: 'c',
            onSuccess: StepAction.quitWithSuccess,
          ),
        ],
      ),
    );
    c.moveStep(2, -1); // C up: A, C, B
    expect(c.steps.map((s) => s.name), ['A', 'C', 'B']);
    expect(c.steps[1].onSuccess, StepAction.goToNextStep);
    expect(c.steps[2].onSuccess, StepAction.quitWithSuccess);
    expect(c.startStepId, 1);
    c.moveStep(0, 1); // A down: C, A, B — start step follows A
    expect(c.startStepId, 2);
    expect(c.job.steps.map((s) => s.id), [1, 2, 3]);
  });
}
