import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_admin/sqlserver_admin.dart';

import '../data/database_session.dart';
import '../data/providers.dart';
import '../object_explorer/explorer_node.dart';
import '../workspace/connected_server.dart';
import '../workspace/document.dart';
import '../workspace/workspace.dart';
import 'admin_dialog.dart';
import 'admin_service.dart';

/// Agent objects live in msdb.
Future<DatabaseSession> _msdb(WidgetRef ref, ConnectedServer server) =>
    server.databaseSession(ref.read(sessionFactoryProvider), 'msdb');

String jobOutcomeLabel(JobOutcome? o) => switch (o) {
  null => 'Unknown',
  JobOutcome.failed => 'Failed',
  JobOutcome.succeeded => 'Succeeded',
  JobOutcome.retry => 'Retry',
  JobOutcome.cancelled => 'Cancelled',
  JobOutcome.inProgress => 'In Progress',
  JobOutcome.unknown => 'Unknown',
};

String scheduleText(JobSchedule s) {
  final d = s.description;
  if (d != null && d.trim().isNotEmpty) return d;
  try {
    return describeSchedule(s);
  } catch (_) {
    return s.frequency.name;
  }
}

String _stepActionLabel(StepAction a) => switch (a) {
  StepAction.quitWithSuccess => 'Quit the job reporting success',
  StepAction.quitWithFailure => 'Quit the job reporting failure',
  StepAction.goToNextStep => 'Go to the next step',
  StepAction.goToStep => 'Go to step…',
};

const _weekDayNames = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

String _hms(Duration d) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(d.inHours)}:${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)}';
}

Duration? _parseHms(String s) {
  final m = RegExp(r'^(\d{1,2}):(\d{2})(?::(\d{2}))?$').firstMatch(s.trim());
  if (m == null) return null;
  final h = int.parse(m.group(1)!);
  final min = int.parse(m.group(2)!);
  final sec = int.parse(m.group(3) ?? '0');
  if (h > 23 || min > 59 || sec > 59) return null;
  return Duration(hours: h, minutes: min, seconds: sec);
}

// ------------------------------------------------------------- job dialog

/// State of Job Properties / New Job.
class JobController extends ChangeNotifier {
  JobController({this.before}) {
    final b = before;
    if (b != null) {
      name = b.name;
      enabled = b.enabled;
      description = b.description ?? '';
      category = b.category ?? '';
      owner = b.owner ?? '';
      steps = [...b.steps];
      schedules = [...b.schedules];
      startStepId = b.startStepId;
    }
  }

  final AgentJob? before;
  bool get isNew => before == null;

  String name = '';
  bool enabled = true;
  String description = '';
  String category = '';
  String owner = '';
  List<JobStep> steps = [];
  List<JobSchedule> schedules = [];
  int startStepId = 1;
  int? selectedStep;
  int? selectedSchedule;

  void update(void Function() change) {
    change();
    notifyListeners();
  }

  void putStep(JobStep step, {int? index}) => update(() {
    if (index == null) {
      steps.add(step);
      selectedStep = steps.length - 1;
    } else {
      steps[index] = step;
    }
  });

  void deleteStep(int index) => update(() {
    steps.removeAt(index);
    selectedStep = null;
    if (startStepId > steps.length) startStepId = steps.isEmpty ? 1 : 1;
  });

  /// Moves a step up (-1) or down (+1), keeping the start step pointing at
  /// the same step.
  ///
  /// The last step quits reporting success (as new jobs do): a step that
  /// stops being last goes on to the next step instead, and the step that
  /// becomes last quits.
  void moveStep(int index, int delta) => update(() {
    final to = index + delta;
    if (to < 0 || to >= steps.length) return;
    final startStep = startStepId - 1;
    final lastIndex = steps.length - 1;
    final wasLast = steps[lastIndex];
    final s = steps.removeAt(index);
    steps.insert(to, s);
    final nowLast = steps[lastIndex];
    if (!identical(wasLast, nowLast)) {
      final i = steps.indexOf(wasLast);
      if (wasLast.onSuccess == StepAction.quitWithSuccess) {
        steps[i] = _withOnSuccess(wasLast, StepAction.goToNextStep);
      }
      if (nowLast.onSuccess == StepAction.goToNextStep) {
        steps[lastIndex] = _withOnSuccess(nowLast, StepAction.quitWithSuccess);
      }
    }
    if (startStep == index) {
      startStepId = to + 1;
    } else if (startStep == to) {
      startStepId = index + 1;
    }
    selectedStep = to;
  });

  static JobStep _withOnSuccess(JobStep s, StepAction action) => JobStep(
    id: s.id,
    name: s.name,
    subsystem: s.subsystem,
    command: s.command,
    database: s.database,
    onSuccess: action,
    onFailure: s.onFailure,
    onSuccessStep: s.onSuccessStep,
    onFailureStep: s.onFailureStep,
    retryAttempts: s.retryAttempts,
    retryIntervalMinutes: s.retryIntervalMinutes,
  );

  void putSchedule(JobSchedule schedule, {int? index}) => update(() {
    if (index == null) {
      schedules.add(schedule);
      selectedSchedule = schedules.length - 1;
    } else {
      schedules[index] = schedule;
    }
  });

  void deleteSchedule(int index) => update(() {
    schedules.removeAt(index);
    selectedSchedule = null;
  });

  String? validate() {
    if (name.trim().isEmpty) return 'Enter a job name.';
    if (steps.isNotEmpty && (startStepId < 1 || startStepId > steps.length)) {
      return 'Choose a valid start step.';
    }
    return null;
  }

  /// The edited job. Steps are renumbered in list order.
  AgentJob get job => AgentJob(
    id: before?.id,
    name: name.trim(),
    enabled: enabled,
    description: description.trim().isEmpty ? null : description.trim(),
    category: category.trim().isEmpty ? null : category.trim(),
    owner: owner.trim().isEmpty ? null : owner.trim(),
    startStepId: steps.isEmpty ? 1 : startStepId,
    steps: [
      for (var i = 0; i < steps.length; i++)
        JobStep(
          id: i + 1,
          name: steps[i].name,
          subsystem: steps[i].subsystem,
          command: steps[i].command,
          database: steps[i].database,
          onSuccess: steps[i].onSuccess,
          onFailure: steps[i].onFailure,
          onSuccessStep: steps[i].onSuccessStep,
          onFailureStep: steps[i].onFailureStep,
          retryAttempts: steps[i].retryAttempts,
          retryIntervalMinutes: steps[i].retryIntervalMinutes,
        ),
    ],
    schedules: schedules,
  );
}

/// SQL Server Agent → Jobs → New Job… / Properties.
Future<void> showJobDialog(
  BuildContext context,
  WidgetRef ref,
  ConnectedServer server, {
  String? jobName,
}) async {
  final admin = ref.read(adminServiceProvider);
  final msdb = await _msdb(ref, server);
  final before = jobName == null ? null : await admin.readJob(msdb, jobName);
  final databases = await ref.read(databaseNamesProvider(server.id).future);
  final c = JobController(before: before);
  if (!context.mounted) return;
  final ok = await showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (context) => AdminDialog(
      key: const Key('job.dialog'),
      title: c.isNew ? 'New Job' : 'Job Properties - ${c.name}',
      listenable: c,
      validate: c.validate,
      buildScript: () async => admin.createJobScript(c.job, replace: !c.isNew),
      onScriptToQuery: (script) => ref
          .read(workspaceProvider.notifier)
          .newQuery(server, database: 'msdb', text: script),
      execute: (script, run) async {
        await runAdminScript(msdb, script);
        return null;
      },
      pages: [
        AdminPage('General', (context) => _JobGeneral(c), icon: Icons.tune),
        AdminPage(
          'Steps',
          (context) => _JobSteps(c, databases: databases),
          icon: Icons.format_list_numbered,
        ),
        AdminPage(
          'Schedules',
          (context) => _JobSchedules(c),
          icon: Icons.schedule,
        ),
      ],
    ),
  );
  c.dispose();
  if (ok != null) {
    await server.explorer.refreshWhere(
      (n) => n.kind == ExplorerNodeKind.jobsFolder,
    );
    _refreshJobMonitors(ref, server);
  }
}

class _JobGeneral extends StatelessWidget {
  const _JobGeneral(this.c);
  final JobController c;

  @override
  Widget build(BuildContext context) {
    final b = c.before;
    return ListView(
      children: [
        FormRow(
          label: 'Name',
          child: AdminTextField(
            key: const Key('job.name'),
            value: c.name,
            onChanged: (v) => c.name = v,
          ),
        ),
        FormRow(
          label: 'Owner',
          child: AdminTextField(
            key: const Key('job.owner'),
            value: c.owner,
            hint: '<current login>',
            onChanged: (v) => c.owner = v,
          ),
        ),
        FormRow(
          label: 'Category',
          child: AdminTextField(
            key: const Key('job.category'),
            value: c.category,
            hint: '[Uncategorized (Local)]',
            onChanged: (v) => c.category = v,
          ),
        ),
        FormRow(
          label: 'Description',
          child: AdminTextField(
            key: const Key('job.description'),
            value: c.description,
            maxLines: 4,
            onChanged: (v) => c.description = v,
          ),
        ),
        CheckboxListTile(
          key: const Key('job.enabled'),
          dense: true,
          title: const Text('Enabled'),
          value: c.enabled,
          onChanged: (v) => c.update(() => c.enabled = v ?? true),
        ),
        if (b != null) ...[
          const Divider(),
          Text(
            'Last run: ${b.lastRunAt == null ? 'Never' : '${formatDateTime(b.lastRunAt)} (${jobOutcomeLabel(b.lastOutcome)})'}',
          ),
          Text(
            'Next run: ${b.nextRunAt == null ? 'Not scheduled yet' : formatDateTime(b.nextRunAt)}',
          ),
        ],
      ],
    );
  }
}

class _JobSteps extends StatelessWidget {
  const _JobSteps(this.c, {required this.databases});
  final JobController c;
  final List<String> databases;

  Future<void> _edit(BuildContext context, {int? index}) async {
    final step = await showDialog<JobStep>(
      context: context,
      builder: (context) => _StepEditor(
        step: index == null ? null : c.steps[index],
        databases: databases,
        stepCount: c.steps.length + (index == null ? 1 : 0),
        defaultName: 'Step ${c.steps.length + 1}',
      ),
    );
    if (step != null) c.putStep(step, index: index);
  }

  @override
  Widget build(BuildContext context) {
    final sel = c.selectedStep;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: SimpleGrid(
            key: const Key('job.steps'),
            columns: const ['Step', 'Name', 'Type', 'On Success', 'On Failure'],
            flex: const [1, 3, 1, 3, 3],
            selected: sel,
            onSelect: (i) => c.update(() => c.selectedStep = i),
            onDoubleTap: (i) => _edit(context, index: i),
            emptyText: 'No steps. Add one with New….',
            rows: [
              for (var i = 0; i < c.steps.length; i++)
                [
                  '${i + 1}',
                  c.steps[i].name,
                  c.steps[i].subsystem,
                  _stepActionLabel(c.steps[i].onSuccess),
                  _stepActionLabel(c.steps[i].onFailure),
                ],
            ],
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            OutlinedButton(
              key: const Key('job.step.new'),
              onPressed: () => _edit(context),
              child: const Text('New…'),
            ),
            OutlinedButton(
              key: const Key('job.step.edit'),
              onPressed: sel == null ? null : () => _edit(context, index: sel),
              child: const Text('Edit…'),
            ),
            OutlinedButton(
              key: const Key('job.step.delete'),
              onPressed: sel == null ? null : () => c.deleteStep(sel),
              child: const Text('Delete'),
            ),
            IconButton(
              key: const Key('job.step.up'),
              tooltip: 'Move step up',
              icon: const Icon(Icons.arrow_upward),
              onPressed: sel == null || sel == 0
                  ? null
                  : () => c.moveStep(sel, -1),
            ),
            IconButton(
              key: const Key('job.step.down'),
              tooltip: 'Move step down',
              icon: const Icon(Icons.arrow_downward),
              onPressed: sel == null || sel >= c.steps.length - 1
                  ? null
                  : () => c.moveStep(sel, 1),
            ),
            if (c.steps.isNotEmpty) ...[
              const Text('Start step:'),
              DropdownButton<int>(
                key: const Key('job.startStep'),
                value: c.startStepId.clamp(1, c.steps.length),
                items: [
                  for (var i = 0; i < c.steps.length; i++)
                    DropdownMenuItem(
                      value: i + 1,
                      child: Text('[${i + 1}] ${c.steps[i].name}'),
                    ),
                ],
                onChanged: (v) => c.update(() => c.startStepId = v!),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

class _StepEditor extends StatefulWidget {
  const _StepEditor({
    required this.step,
    required this.databases,
    required this.stepCount,
    required this.defaultName,
  });

  final JobStep? step;
  final List<String> databases;
  final int stepCount;
  final String defaultName;

  @override
  State<_StepEditor> createState() => _StepEditorState();
}

class _StepEditorState extends State<_StepEditor> {
  late String _name = widget.step?.name ?? widget.defaultName;
  late String _subsystem = widget.step?.subsystem ?? 'TSQL';
  late String _database = widget.step?.database ?? 'master';
  late String _command = widget.step?.command ?? '';
  late StepAction _onSuccess =
      widget.step?.onSuccess ?? StepAction.goToNextStep;
  late StepAction _onFailure =
      widget.step?.onFailure ?? StepAction.quitWithFailure;
  late int? _onSuccessStep = widget.step?.onSuccessStep;
  late int? _onFailureStep = widget.step?.onFailureStep;
  late String _retries = '${widget.step?.retryAttempts ?? 0}';
  late String _retryInterval = '${widget.step?.retryIntervalMinutes ?? 0}';
  String? _error;

  Widget _action(
    String label,
    String key,
    StepAction value,
    int? step,
    void Function(StepAction, int?) onChanged,
  ) {
    return Column(
      children: [
        FormRow(
          label: label,
          child: DropdownButton<StepAction>(
            key: Key('step.$key'),
            isExpanded: true,
            value: value,
            items: [
              for (final a in StepAction.values)
                DropdownMenuItem(value: a, child: Text(_stepActionLabel(a))),
            ],
            onChanged: (v) => onChanged(v!, step),
          ),
        ),
        if (value == StepAction.goToStep)
          FormRow(
            label: 'Step',
            child: DropdownButton<int>(
              key: Key('step.${key}Step'),
              isExpanded: true,
              value: step != null && step <= widget.stepCount ? step : null,
              hint: const Text('Choose a step'),
              items: [
                for (var i = 1; i <= widget.stepCount; i++)
                  DropdownMenuItem(value: i, child: Text('Step $i')),
              ],
              onChanged: (v) => onChanged(value, v),
            ),
          ),
      ],
    );
  }

  void _ok() {
    if (_name.trim().isEmpty) {
      setState(() => _error = 'Enter a step name.');
      return;
    }
    if (_command.trim().isEmpty) {
      setState(() => _error = 'Enter the command.');
      return;
    }
    final retries = int.tryParse(_retries.trim());
    final interval = int.tryParse(_retryInterval.trim());
    if (retries == null || retries < 0 || interval == null || interval < 0) {
      setState(() => _error = 'Retry values must be whole numbers.');
      return;
    }
    if ((_onSuccess == StepAction.goToStep && _onSuccessStep == null) ||
        (_onFailure == StepAction.goToStep && _onFailureStep == null)) {
      setState(() => _error = 'Choose the step to go to.');
      return;
    }
    Navigator.pop(
      context,
      JobStep(
        id: widget.step?.id,
        name: _name.trim(),
        subsystem: _subsystem,
        command: _command,
        database: _database,
        onSuccess: _onSuccess,
        onFailure: _onFailure,
        onSuccessStep: _onSuccess == StepAction.goToStep
            ? _onSuccessStep
            : null,
        onFailureStep: _onFailure == StepAction.goToStep
            ? _onFailureStep
            : null,
        retryAttempts: retries,
        retryIntervalMinutes: interval,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: const Key('step.dialog'),
      title: Text(widget.step == null ? 'New Job Step' : 'Job Step Properties'),
      content: SizedBox(
        width: 640,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              FormRow(
                label: 'Step name',
                child: AdminTextField(
                  key: const Key('step.name'),
                  value: _name,
                  onChanged: (v) => _name = v,
                ),
              ),
              FormRow(
                label: 'Type',
                child: DropdownButton<String>(
                  key: const Key('step.type'),
                  isExpanded: true,
                  value: _subsystem,
                  items: const [
                    DropdownMenuItem(
                      value: 'TSQL',
                      child: Text('Transact-SQL script (T-SQL)'),
                    ),
                    DropdownMenuItem(
                      value: 'CmdExec',
                      child: Text('Operating system (CmdExec)'),
                    ),
                    DropdownMenuItem(
                      value: 'PowerShell',
                      child: Text('PowerShell'),
                    ),
                  ],
                  onChanged: (v) => setState(() => _subsystem = v!),
                ),
              ),
              if (_subsystem == 'TSQL')
                FormRow(
                  label: 'Database',
                  child: DropdownButton<String>(
                    key: const Key('step.database'),
                    isExpanded: true,
                    value: widget.databases.contains(_database)
                        ? _database
                        : null,
                    hint: Text(_database),
                    items: [
                      for (final d in widget.databases)
                        DropdownMenuItem(value: d, child: Text(d)),
                    ],
                    onChanged: (v) => setState(() => _database = v!),
                  ),
                ),
              FormRow(
                label: 'Command',
                child: AdminTextField(
                  key: const Key('step.command'),
                  value: _command,
                  maxLines: 8,
                  monospace: true,
                  onChanged: (v) => _command = v,
                ),
              ),
              _action(
                'On success',
                'onSuccess',
                _onSuccess,
                _onSuccessStep,
                (a, s) => setState(() {
                  _onSuccess = a;
                  _onSuccessStep = s;
                }),
              ),
              _action(
                'On failure',
                'onFailure',
                _onFailure,
                _onFailureStep,
                (a, s) => setState(() {
                  _onFailure = a;
                  _onFailureStep = s;
                }),
              ),
              FormRow(
                label: 'Retry attempts',
                child: AdminTextField(
                  key: const Key('step.retries'),
                  value: _retries,
                  onChanged: (v) => _retries = v,
                ),
              ),
              FormRow(
                label: 'Retry interval (minutes)',
                child: AdminTextField(
                  key: const Key('step.retryInterval'),
                  value: _retryInterval,
                  onChanged: (v) => _retryInterval = v,
                ),
              ),
              if (_error != null)
                Text(
                  _error!,
                  key: const Key('step.error'),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('step.ok'),
          onPressed: _ok,
          child: const Text('OK'),
        ),
      ],
    );
  }
}

class _JobSchedules extends StatelessWidget {
  const _JobSchedules(this.c);
  final JobController c;

  Future<void> _edit(BuildContext context, {int? index}) async {
    final s = await showDialog<JobSchedule>(
      context: context,
      builder: (context) => _ScheduleEditor(
        schedule: index == null ? null : c.schedules[index],
        defaultName: 'Schedule ${c.schedules.length + 1}',
      ),
    );
    if (s != null) c.putSchedule(s, index: index);
  }

  @override
  Widget build(BuildContext context) {
    final sel = c.selectedSchedule;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: SimpleGrid(
            key: const Key('job.schedules'),
            columns: const ['Name', 'Enabled', 'Description'],
            flex: const [2, 1, 5],
            selected: sel,
            onSelect: (i) => c.update(() => c.selectedSchedule = i),
            onDoubleTap: (i) => _edit(context, index: i),
            emptyText: 'No schedules.',
            rows: [
              for (final s in c.schedules)
                [s.name, s.enabled ? 'Yes' : 'No', scheduleText(s)],
            ],
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          children: [
            OutlinedButton(
              key: const Key('job.schedule.new'),
              onPressed: () => _edit(context),
              child: const Text('New…'),
            ),
            OutlinedButton(
              key: const Key('job.schedule.edit'),
              onPressed: sel == null ? null : () => _edit(context, index: sel),
              child: const Text('Edit…'),
            ),
            OutlinedButton(
              key: const Key('job.schedule.delete'),
              onPressed: sel == null ? null : () => c.deleteSchedule(sel),
              child: const Text('Delete'),
            ),
          ],
        ),
      ],
    );
  }
}

class _ScheduleEditor extends StatefulWidget {
  const _ScheduleEditor({required this.schedule, required this.defaultName});
  final JobSchedule? schedule;
  final String defaultName;

  @override
  State<_ScheduleEditor> createState() => _ScheduleEditorState();
}

class _ScheduleEditorState extends State<_ScheduleEditor> {
  late String _name = widget.schedule?.name ?? widget.defaultName;
  late ScheduleFrequency _frequency =
      widget.schedule?.frequency ?? ScheduleFrequency.daily;
  late bool _enabled = widget.schedule?.enabled ?? true;
  late String _everyNDays = '${widget.schedule?.everyNDays ?? 1}';
  late final Set<int> _weekDays = {...?widget.schedule?.weekDays};
  late String _dayOfMonth = '${widget.schedule?.dayOfMonth ?? 1}';
  late String _everyN = '${widget.schedule?.everyNWeeksOrMonths ?? 1}';
  late String _time = _hms(widget.schedule?.startTime ?? Duration.zero);
  late bool _repeat = widget.schedule?.repeatEveryMinutes != null;
  late String _repeatMinutes = '${widget.schedule?.repeatEveryMinutes ?? 60}';
  String? _error;

  void _ok() {
    int? n(String s) {
      final v = int.tryParse(s.trim());
      return v == null || v < 1 ? null : v;
    }

    final time = _parseHms(_time);
    final days = n(_everyNDays);
    final dom = n(_dayOfMonth);
    final everyN = n(_everyN);
    final repeat = _repeat ? n(_repeatMinutes) : null;
    String? error;
    if (_name.trim().isEmpty) error = 'Enter a schedule name.';
    if (time == null) error ??= 'Enter the time as HH:MM:SS.';
    if (days == null || dom == null || dom > 31 || everyN == null) {
      error ??= 'Recurrence values must be positive whole numbers.';
    }
    if (_frequency == ScheduleFrequency.weekly && _weekDays.isEmpty) {
      error ??= 'Choose at least one day of the week.';
    }
    if (_repeat && repeat == null) error ??= 'Enter the repeat interval.';
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    Navigator.pop(
      context,
      JobSchedule(
        name: _name.trim(),
        frequency: _frequency,
        enabled: _enabled,
        everyNDays: days!,
        weekDays: _weekDays,
        dayOfMonth: dom!,
        everyNWeeksOrMonths: everyN!,
        startTime: time!,
        repeatEveryMinutes: repeat,
        startDate: widget.schedule?.startDate,
        endDate: widget.schedule?.endDate,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final recurring =
        _frequency == ScheduleFrequency.daily ||
        _frequency == ScheduleFrequency.weekly ||
        _frequency == ScheduleFrequency.monthly;
    return AlertDialog(
      key: const Key('schedule.dialog'),
      title: Text(
        widget.schedule == null ? 'New Job Schedule' : 'Job Schedule',
      ),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FormRow(
                label: 'Name',
                child: AdminTextField(
                  key: const Key('schedule.name'),
                  value: _name,
                  onChanged: (v) => _name = v,
                ),
              ),
              FormRow(
                label: 'Schedule type',
                child: DropdownButton<ScheduleFrequency>(
                  key: const Key('schedule.frequency'),
                  isExpanded: true,
                  value: _frequency,
                  items: const [
                    DropdownMenuItem(
                      value: ScheduleFrequency.once,
                      child: Text('One time'),
                    ),
                    DropdownMenuItem(
                      value: ScheduleFrequency.daily,
                      child: Text('Recurring - daily'),
                    ),
                    DropdownMenuItem(
                      value: ScheduleFrequency.weekly,
                      child: Text('Recurring - weekly'),
                    ),
                    DropdownMenuItem(
                      value: ScheduleFrequency.monthly,
                      child: Text('Recurring - monthly'),
                    ),
                    DropdownMenuItem(
                      value: ScheduleFrequency.agentStart,
                      child: Text('Start automatically when Agent starts'),
                    ),
                    DropdownMenuItem(
                      value: ScheduleFrequency.idle,
                      child: Text('Start whenever the CPUs become idle'),
                    ),
                  ],
                  onChanged: (v) => setState(() => _frequency = v!),
                ),
              ),
              CheckboxListTile(
                key: const Key('schedule.enabled'),
                dense: true,
                title: const Text('Enabled'),
                value: _enabled,
                onChanged: (v) => setState(() => _enabled = v ?? true),
              ),
              if (_frequency == ScheduleFrequency.daily)
                FormRow(
                  label: 'Recurs every (days)',
                  child: AdminTextField(
                    key: const Key('schedule.everyNDays'),
                    value: _everyNDays,
                    onChanged: (v) => _everyNDays = v,
                  ),
                ),
              if (_frequency == ScheduleFrequency.weekly ||
                  _frequency == ScheduleFrequency.monthly)
                FormRow(
                  label: _frequency == ScheduleFrequency.weekly
                      ? 'Recurs every (weeks)'
                      : 'Recurs every (months)',
                  child: AdminTextField(
                    key: const Key('schedule.everyN'),
                    value: _everyN,
                    onChanged: (v) => _everyN = v,
                  ),
                ),
              if (_frequency == ScheduleFrequency.weekly)
                Wrap(
                  spacing: 4,
                  children: [
                    for (var d = 1; d <= 7; d++)
                      FilterChip(
                        key: Key('schedule.day.$d'),
                        label: Text(_weekDayNames[d - 1]),
                        selected: _weekDays.contains(d),
                        onSelected: (v) => setState(
                          () => v ? _weekDays.add(d) : _weekDays.remove(d),
                        ),
                      ),
                  ],
                ),
              if (_frequency == ScheduleFrequency.monthly)
                FormRow(
                  label: 'Day of month',
                  child: AdminTextField(
                    key: const Key('schedule.dayOfMonth'),
                    value: _dayOfMonth,
                    onChanged: (v) => _dayOfMonth = v,
                  ),
                ),
              if (recurring || _frequency == ScheduleFrequency.once)
                FormRow(
                  label: _repeat ? 'Starting at' : 'Occurs at',
                  child: AdminTextField(
                    key: const Key('schedule.time'),
                    value: _time,
                    hint: 'HH:MM:SS',
                    onChanged: (v) => _time = v,
                  ),
                ),
              if (recurring) ...[
                CheckboxListTile(
                  key: const Key('schedule.repeat'),
                  dense: true,
                  title: const Text('Repeat during the day'),
                  value: _repeat,
                  onChanged: (v) => setState(() => _repeat = v ?? false),
                ),
                if (_repeat)
                  FormRow(
                    label: 'Every (minutes)',
                    child: AdminTextField(
                      key: const Key('schedule.repeatMinutes'),
                      value: _repeatMinutes,
                      onChanged: (v) => _repeatMinutes = v,
                    ),
                  ),
              ],
              if (_error != null)
                Text(
                  _error!,
                  key: const Key('schedule.error'),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('schedule.ok'),
          onPressed: _ok,
          child: const Text('OK'),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- history

/// One run of a job: the outcome row (step 0) and its step rows.
class JobRun {
  JobRun(this.outcome, this.steps);
  final JobHistoryEntry outcome;
  final List<JobHistoryEntry> steps;
}

/// Groups history rows into runs. Step rows of a run precede its outcome
/// row in instance order; rows of an unfinished run are returned as a run
/// with an "In Progress" outcome.
List<JobRun> groupJobHistory(List<JobHistoryEntry> entries) {
  final sorted = [...entries]
    ..sort((a, b) => a.instanceId.compareTo(b.instanceId));
  final runs = <JobRun>[];
  var pending = <JobHistoryEntry>[];
  for (final e in sorted) {
    if (e.stepId == 0) {
      runs.add(JobRun(e, pending));
      pending = [];
    } else {
      pending.add(e);
    }
  }
  if (pending.isNotEmpty) {
    final first = pending.first;
    runs.add(
      JobRun(
        JobHistoryEntry(
          instanceId: pending.last.instanceId,
          stepId: 0,
          stepName: '(Job outcome)',
          outcome: JobOutcome.inProgress,
          runAt: first.runAt,
          duration: Duration.zero,
          message: 'The job is running.',
        ),
        pending,
      ),
    );
  }
  return runs.reversed.toList();
}

IconData _outcomeIcon(JobOutcome o) => switch (o) {
  JobOutcome.succeeded => Icons.check_circle,
  JobOutcome.failed => Icons.cancel,
  JobOutcome.cancelled => Icons.block,
  JobOutcome.inProgress => Icons.play_circle,
  JobOutcome.retry => Icons.replay,
  JobOutcome.unknown => Icons.help_outline,
};

Color _outcomeColor(JobOutcome o, ColorScheme scheme) => switch (o) {
  JobOutcome.succeeded => Colors.green,
  JobOutcome.failed => scheme.error,
  JobOutcome.inProgress => scheme.primary,
  _ => scheme.onSurfaceVariant,
};

/// "View History" (Log File Viewer) for [jobName].
Future<void> showJobHistory(
  BuildContext context,
  WidgetRef ref,
  ConnectedServer server,
  String jobName,
) async {
  final admin = ref.read(adminServiceProvider);
  final msdb = await _msdb(ref, server);
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (context) => _JobHistoryDialog(
      jobName: jobName,
      load: () => admin.jobHistory(msdb, jobName),
    ),
  );
}

class _JobHistoryDialog extends StatefulWidget {
  const _JobHistoryDialog({required this.jobName, required this.load});
  final String jobName;
  final Future<List<JobHistoryEntry>> Function() load;

  @override
  State<_JobHistoryDialog> createState() => _JobHistoryDialogState();
}

class _JobHistoryDialogState extends State<_JobHistoryDialog> {
  List<JobRun>? _runs;
  String? _error;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    try {
      final rows = await widget.load();
      if (mounted) setState(() => _runs = groupJobHistory(rows));
    } catch (e) {
      if (mounted) setState(() => _error = describeError(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final runs = _runs;
    Widget entry(JobHistoryEntry e, {bool step = false}) => ListTile(
      dense: true,
      leading: Icon(
        _outcomeIcon(e.outcome),
        color: _outcomeColor(e.outcome, scheme),
        size: 18,
      ),
      title: Text(
        step
            ? 'Step ${e.stepId}: ${e.stepName}'
            : '${formatDateTime(e.runAt)}  ${jobOutcomeLabel(e.outcome)}',
      ),
      subtitle: Text(
        '${step ? '${formatDateTime(e.runAt)} · ' : ''}'
        'Duration ${_hms(e.duration)}\n${e.message}',
        maxLines: 4,
        overflow: TextOverflow.ellipsis,
      ),
    );
    return AlertDialog(
      key: const Key('job.history'),
      title: Text('Job History - ${widget.jobName}'),
      content: SizedBox(
        width: 720,
        height: 460,
        child: _error != null
            ? Text(_error!)
            : runs == null
            ? const Center(child: CircularProgressIndicator())
            : runs.isEmpty
            ? const Center(child: Text('This job has not run yet.'))
            : ListView(
                children: [
                  for (var i = 0; i < runs.length; i++)
                    ExpansionTile(
                      key: Key('job.history.run.$i'),
                      tilePadding: EdgeInsets.zero,
                      title: entry(runs[i].outcome),
                      children: [
                        for (final s in runs[i].steps)
                          Padding(
                            padding: const EdgeInsets.only(left: 24),
                            child: entry(s, step: true),
                          ),
                      ],
                    ),
                ],
              ),
      ),
      actions: [
        TextButton(
          key: const Key('job.history.refresh'),
          onPressed: () {
            setState(() => _runs = null);
            _reload();
          },
          child: const Text('Refresh'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- actions

/// Job commands shared by the Object Explorer and Job Activity Monitor.
class JobActions {
  JobActions(this.context, this.ref, this.server);

  final BuildContext context;
  final WidgetRef ref;
  final ConnectedServer server;

  AdminService get _admin => ref.read(adminServiceProvider);

  Future<void> _run(
    String title,
    String message,
    String script,
    String done, {
    String okLabel = 'OK',
    bool destructive = false,
    bool confirm = true,
  }) async {
    try {
      if (confirm &&
          !await confirmScript(
            context,
            title: title,
            message: message,
            script: script,
            okLabel: okLabel,
            destructive: destructive,
          )) {
        return;
      }
      await runAdminScript(await _msdb(ref, server), script);
      if (context.mounted) showAdminSnack(context, done);
      await server.explorer.refreshWhere(
        (n) => n.kind == ExplorerNodeKind.jobsFolder,
      );
      _refreshJobMonitors(ref, server);
    } catch (e) {
      if (context.mounted) showAdminSnack(context, describeError(e));
    }
  }

  /// "Start Job at Step…": asks for the step when the job has several.
  Future<void> start(String jobName) async {
    try {
      final job = await _admin.readJob(await _msdb(ref, server), jobName);
      String? stepName;
      if (job.steps.length > 1) {
        if (!context.mounted) return;
        final picked = await showDialog<int>(
          context: context,
          builder: (context) => SimpleDialog(
            key: const Key('job.startAt'),
            title: Text('Start Job "$jobName" at step'),
            children: [
              for (var i = 0; i < job.steps.length; i++)
                SimpleDialogOption(
                  key: Key('job.startAt.${i + 1}'),
                  onPressed: () => Navigator.pop(context, i),
                  child: Text(
                    '[${i + 1}] ${job.steps[i].name}'
                    '${i + 1 == job.startStepId ? '  (start step)' : ''}',
                  ),
                ),
            ],
          ),
        );
        if (picked == null) return;
        if (picked + 1 != job.startStepId) stepName = job.steps[picked].name;
      }
      await _run(
        'Start Job',
        '',
        _admin.startJobScript(jobName, stepName: stepName),
        "Job '$jobName' was started.",
        confirm: false,
      );
    } catch (e) {
      if (context.mounted) showAdminSnack(context, describeError(e));
    }
  }

  Future<void> stop(String jobName) => _run(
    'Stop Job',
    "Stop job '$jobName'?",
    _admin.stopJobScript(jobName),
    "Job '$jobName' was asked to stop.",
    okLabel: 'Stop',
  );

  Future<void> setEnabled(String jobName, bool enabled) => _run(
    enabled ? 'Enable Job' : 'Disable Job',
    '',
    _admin.enableJobScript(jobName, enabled),
    "Job '$jobName' was ${enabled ? 'enabled' : 'disabled'}.",
    confirm: false,
  );

  Future<void> delete(String jobName) => _run(
    'Delete Job',
    "Delete job '$jobName' and its history? This cannot be undone.",
    _admin.deleteJobScript(jobName),
    "Job '$jobName' was deleted.",
    okLabel: 'Delete',
    destructive: true,
  );

  Future<void> history(String jobName) =>
      showJobHistory(context, ref, server, jobName);

  Future<void> properties(String? jobName) async {
    try {
      await showJobDialog(context, ref, server, jobName: jobName);
    } catch (e) {
      if (context.mounted) showAdminSnack(context, describeError(e));
    }
  }
}

void _refreshJobMonitors(WidgetRef ref, ConnectedServer server) {
  for (final d
      in ref
          .read(workspaceProvider)
          .tabs
          .whereType<JobActivityMonitorDocument>()) {
    if (d.server == server) unawaited(d.refresh());
  }
}

// --------------------------------------------------- Job Activity Monitor

/// The "Job Activity Monitor" tab.
class JobActivityMonitorDocument extends ChangeNotifier
    implements ToolDocument {
  JobActivityMonitorDocument({
    required this.id,
    required this.server,
    required this.admin,
    required this.session,
  });

  @override
  final String id;
  @override
  final ConnectedServer server;
  final AdminService admin;

  /// Opens the msdb session.
  final Future<DatabaseSession> Function() session;

  @override
  String get toolKey => 'jobActivity';
  @override
  IconData get icon => Icons.work_history_outlined;
  @override
  String get database => 'msdb';
  @override
  String get displayTitle => 'Job Activity Monitor';
  @override
  String get tooltip => 'Job Activity Monitor - ${server.profile.server}';
  @override
  bool get isDirty => false;
  @override
  bool get isBusy => loading;

  List<AgentJob> jobs = const [];
  bool? agentRunning;
  bool loading = false;
  String? error;
  String? selected;
  bool _disposed = false;

  @override
  void start() => unawaited(refresh());

  Future<void> refresh() async {
    if (loading || _disposed) return;
    loading = true;
    _notify();
    try {
      final s = await session();
      agentRunning = await admin.isAgentRunning(s);
      jobs = await admin.listJobs(s);
      error = null;
    } catch (e) {
      error = describeError(e);
    } finally {
      loading = false;
      _notify();
    }
  }

  void select(String? name) {
    selected = name;
    _notify();
  }

  AgentJob? get selectedJob {
    for (final j in jobs) {
      if (j.name == selected) return j;
    }
    return null;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  Widget buildView(BuildContext context) => _JobActivityMonitorView(doc: this);

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// Opens (or activates) the Job Activity Monitor for [server].
JobActivityMonitorDocument openJobActivityMonitor(
  WidgetRef ref,
  ConnectedServer server,
) {
  return ref
      .read(workspaceProvider.notifier)
      .openTool(
        server,
        'jobActivity',
        (id) => JobActivityMonitorDocument(
          id: id,
          server: server,
          admin: ref.read(adminServiceProvider),
          session: () => _msdb(ref, server),
        ),
      );
}

String jobStatusLabel(AgentJob j) {
  if (j.isRunning) return 'Executing';
  return 'Idle';
}

class _JobActivityMonitorView extends ConsumerWidget {
  const _JobActivityMonitorView({required this.doc});
  final JobActivityMonitorDocument doc;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final actions = JobActions(context, ref, doc.server);
    return ListenableBuilder(
      listenable: doc,
      builder: (context, _) {
        final theme = Theme.of(context);
        final scheme = theme.colorScheme;
        final jobs = doc.jobs;
        final sel = doc.selectedJob;
        final selIndex = sel == null ? null : jobs.indexOf(sel);
        return Padding(
          padding: const EdgeInsets.all(8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    doc.agentRunning == false
                        ? 'SQL Server Agent is not running'
                        : 'SQL Server Agent',
                    key: const Key('jam.agentStatus'),
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: doc.agentRunning == false ? scheme.error : null,
                    ),
                  ),
                  IconButton(
                    key: const Key('jam.refresh'),
                    tooltip: 'Refresh',
                    icon: const Icon(Icons.refresh),
                    onPressed: doc.refresh,
                  ),
                  OutlinedButton(
                    key: const Key('jam.start'),
                    onPressed: sel == null || sel.isRunning
                        ? null
                        : () => actions.start(sel.name),
                    child: const Text('Start Job at Step…'),
                  ),
                  OutlinedButton(
                    key: const Key('jam.stop'),
                    onPressed: sel == null || !sel.isRunning
                        ? null
                        : () => actions.stop(sel.name),
                    child: const Text('Stop Job'),
                  ),
                  OutlinedButton(
                    key: const Key('jam.toggle'),
                    onPressed: sel == null
                        ? null
                        : () => actions.setEnabled(sel.name, !sel.enabled),
                    child: Text(
                      sel?.enabled == false ? 'Enable Job' : 'Disable Job',
                    ),
                  ),
                  OutlinedButton(
                    key: const Key('jam.history'),
                    onPressed: sel == null
                        ? null
                        : () => actions.history(sel.name),
                    child: const Text('View History'),
                  ),
                  OutlinedButton(
                    key: const Key('jam.properties'),
                    onPressed: sel == null
                        ? null
                        : () => actions.properties(sel.name),
                    child: const Text('Properties'),
                  ),
                ],
              ),
              if (doc.error != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Text(
                    doc.error!,
                    key: const Key('jam.error'),
                    style: TextStyle(color: scheme.error),
                  ),
                ),
              const SizedBox(height: 6),
              Expanded(
                child: SimpleGrid(
                  key: const Key('jam.jobs'),
                  columns: const [
                    'Name',
                    'Enabled',
                    'Status',
                    'Last Run Outcome',
                    'Last Run',
                    'Next Run',
                    'Category',
                  ],
                  flex: const [3, 1, 1, 2, 2, 2, 2],
                  minWidth: 900,
                  selected: selIndex,
                  onSelect: (i) => doc.select(jobs[i].name),
                  emptyText: doc.loading ? 'Loading…' : 'No jobs.',
                  leading: (i) => Icon(
                    jobs[i].isRunning
                        ? Icons.play_circle
                        : !jobs[i].enabled
                        ? Icons.pause_circle_outline
                        : jobs[i].lastOutcome == JobOutcome.failed
                        ? Icons.error
                        : Icons.check_circle_outline,
                    size: 18,
                    color: jobs[i].lastOutcome == JobOutcome.failed
                        ? scheme.error
                        : null,
                  ),
                  rows: [
                    for (final j in jobs)
                      [
                        j.name,
                        j.enabled ? 'Yes' : 'No',
                        jobStatusLabel(j),
                        j.lastRunAt == null
                            ? 'Unknown'
                            : jobOutcomeLabel(j.lastOutcome),
                        j.lastRunAt == null
                            ? 'Never'
                            : formatDateTime(j.lastRunAt),
                        j.nextRunAt == null
                            ? 'Not scheduled'
                            : formatDateTime(j.nextRunAt),
                        j.category ?? '',
                      ],
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
