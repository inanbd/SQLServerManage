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

/// Where XE statements run: master for server sessions, the connected
/// database on Azure SQL Database (database-scoped sessions).
Future<(DatabaseSession, bool)> _xeSession(
  WidgetRef ref,
  ConnectedServer server,
) async {
  final caps = await ref.read(serverCapabilitiesProvider(server.id).future);
  final scoped = caps.databaseScopedXEvents;
  final db = scoped ? server.explorerSession.database : 'master';
  final s = await server.databaseSession(ref.read(sessionFactoryProvider), db);
  return (s, scoped);
}

/// Event-set templates of the New Session dialog.
enum XeTemplate {
  standard('Standard (batches and RPCs)', [
    'sqlserver.sql_batch_completed',
    'sqlserver.rpc_completed',
  ]),
  statements('T-SQL statements', [
    'sqlserver.sql_statement_completed',
    'sqlserver.sp_statement_completed',
  ]),
  errors('Errors and attentions', [
    'sqlserver.error_reported',
    'sqlserver.attention',
  ]),
  logins('Logins and logouts', ['sqlserver.login', 'sqlserver.logout']),
  locks('Deadlocks and lock timeouts', [
    'sqlserver.xml_deadlock_report',
    'sqlserver.lock_timeout_greater_than_0',
  ]);

  const XeTemplate(this.label, this.events);
  final String label;
  final List<String> events;
}

/// Events offered on the Events page.
const xeCommonEvents = [
  'sqlserver.sql_batch_starting',
  'sqlserver.sql_batch_completed',
  'sqlserver.rpc_starting',
  'sqlserver.rpc_completed',
  'sqlserver.sql_statement_completed',
  'sqlserver.sp_statement_completed',
  'sqlserver.module_end',
  'sqlserver.error_reported',
  'sqlserver.attention',
  'sqlserver.login',
  'sqlserver.logout',
  'sqlserver.xml_deadlock_report',
  'sqlserver.lock_timeout_greater_than_0',
];

/// State of the New Session dialog.
class XeSessionController extends ChangeNotifier {
  XeSessionController({required this.admin, this.databaseScoped = false});

  final AdminService admin;
  final bool databaseScoped;

  String name = '';
  XeTemplate template = XeTemplate.standard;
  Set<String> events = {...XeTemplate.standard.events};
  bool startNow = true;
  bool watchLive = true;
  String database = '';
  String minDurationMs = '';
  String sessionId = '';
  String textLike = '';
  String maxMemoryKb = '4096';

  void update(void Function() change) {
    change();
    notifyListeners();
  }

  void setTemplate(XeTemplate t) => update(() {
    template = t;
    events = {...t.events};
  });

  String? validate() {
    if (name.trim().isEmpty) return 'Enter a session name.';
    if (events.isEmpty) return 'Choose at least one event.';
    if (minDurationMs.trim().isNotEmpty &&
        (double.tryParse(minDurationMs.trim()) ?? -1) < 0) {
      return 'The duration filter must be a number of milliseconds.';
    }
    if (sessionId.trim().isNotEmpty && int.tryParse(sessionId.trim()) == null) {
      return 'The session id filter must be a number.';
    }
    final mem = int.tryParse(maxMemoryKb.trim());
    if (mem == null || mem < 200) return 'Max memory must be at least 200 KB.';
    return null;
  }

  XeSessionTemplate get sessionTemplate {
    final ms = double.tryParse(minDurationMs.trim());
    return XeSessionTemplate(
      name: name.trim(),
      events: [
        for (final e in xeCommonEvents)
          if (events.contains(e)) e,
        for (final e in events)
          if (!xeCommonEvents.contains(e)) e,
      ],
      databaseName: database.trim().isEmpty ? null : database.trim(),
      minDurationMicroseconds: ms == null ? null : (ms * 1000).round(),
      sessionId: int.tryParse(sessionId.trim()),
      textLike: textLike.trim().isEmpty ? null : textLike.trim(),
      maxMemoryKb: int.parse(maxMemoryKb.trim()),
    );
  }

  String script() {
    final create = admin.createXeSessionScript(
      sessionTemplate,
      databaseScoped: databaseScoped,
    );
    if (!startNow) return create;
    return '$create\n'
        '${admin.startXeSessionScript(name.trim(), databaseScoped: databaseScoped)}\n';
  }
}

/// Management → Extended Events → Sessions → New Session…
Future<void> showNewXeSessionDialog(
  BuildContext context,
  WidgetRef ref,
  ConnectedServer server,
) async {
  final admin = ref.read(adminServiceProvider);
  final (session, scoped) = await _xeSession(ref, server);
  final c = XeSessionController(admin: admin, databaseScoped: scoped);
  if (!context.mounted) return;
  final ok = await showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (context) => AdminDialog(
      key: const Key('xe.dialog'),
      title: 'New Session',
      listenable: c,
      validate: c.validate,
      buildScript: () async => c.script(),
      onScriptToQuery: (script) => ref
          .read(workspaceProvider.notifier)
          .newQuery(server, database: session.database, text: script),
      execute: (script, run) async {
        await runAdminScript(session, script);
        return null;
      },
      pages: [
        AdminPage('General', (context) => _XeGeneral(c), icon: Icons.tune),
        AdminPage('Events', (context) => _XeEvents(c), icon: Icons.bolt),
        AdminPage(
          'Filters',
          (context) => _XeFilters(c),
          icon: Icons.filter_alt_outlined,
        ),
      ],
    ),
  );
  c.dispose();
  if (ok == null) return;
  await server.explorer.refreshWhere(
    (n) => n.kind == ExplorerNodeKind.xeSessionsFolder,
  );
  if (c.startNow && c.watchLive) {
    openXeLiveData(ref, server, c.name.trim());
  }
}

class _XeGeneral extends StatelessWidget {
  const _XeGeneral(this.c);
  final XeSessionController c;

  @override
  Widget build(BuildContext context) {
    return ListView(
      children: [
        FormRow(
          label: 'Session name',
          child: AdminTextField(
            key: const Key('xe.name'),
            value: c.name,
            onChanged: (v) => c.name = v,
          ),
        ),
        FormRow(
          label: 'Template',
          child: DropdownButton<XeTemplate>(
            key: const Key('xe.template'),
            isExpanded: true,
            value: c.template,
            items: [
              for (final t in XeTemplate.values)
                DropdownMenuItem(value: t, child: Text(t.label)),
            ],
            onChanged: (t) => c.setTemplate(t!),
          ),
        ),
        FormRow(
          label: 'Max memory (KB)',
          child: AdminTextField(
            key: const Key('xe.maxMemory'),
            value: c.maxMemoryKb,
            onChanged: (v) => c.maxMemoryKb = v,
          ),
        ),
        CheckboxListTile(
          key: const Key('xe.startNow'),
          dense: true,
          title: const Text(
            'Start the event session immediately after '
            'session creation',
          ),
          value: c.startNow,
          onChanged: (v) => c.update(() => c.startNow = v ?? false),
        ),
        CheckboxListTile(
          key: const Key('xe.watchLive'),
          dense: true,
          enabled: c.startNow,
          title: const Text('Watch live data on screen as it is captured'),
          value: c.startNow && c.watchLive,
          onChanged: (v) => c.update(() => c.watchLive = v ?? false),
        ),
        const Padding(
          padding: EdgeInsets.only(top: 8),
          child: Text(
            'Events are kept in a ring_buffer target in memory. Actions '
            'captured: client app and host, database, user, session id, '
            'SQL text and event sequence.',
          ),
        ),
      ],
    );
  }
}

class _XeEvents extends StatelessWidget {
  const _XeEvents(this.c);
  final XeSessionController c;

  @override
  Widget build(BuildContext context) {
    return ListView(
      children: [
        for (final e in xeCommonEvents)
          CheckboxListTile(
            key: Key('xe.event.$e'),
            dense: true,
            title: Text(e.split('.').last),
            subtitle: Text(e),
            value: c.events.contains(e),
            onChanged: (v) => c.update(
              () => v == true ? c.events.add(e) : c.events.remove(e),
            ),
          ),
      ],
    );
  }
}

class _XeFilters extends StatelessWidget {
  const _XeFilters(this.c);
  final XeSessionController c;

  @override
  Widget build(BuildContext context) {
    return ListView(
      children: [
        FormRow(
          label: 'Database name =',
          child: AdminTextField(
            key: const Key('xe.filter.database'),
            value: c.database,
            onChanged: (v) => c.database = v,
          ),
        ),
        FormRow(
          label: 'Duration ≥ (ms)',
          child: AdminTextField(
            key: const Key('xe.filter.duration'),
            value: c.minDurationMs,
            hint: 'Only *_completed events',
            onChanged: (v) => c.minDurationMs = v,
          ),
        ),
        FormRow(
          label: 'Session id =',
          child: AdminTextField(
            key: const Key('xe.filter.sessionId'),
            value: c.sessionId,
            onChanged: (v) => c.sessionId = v,
          ),
        ),
        FormRow(
          label: 'SQL text like',
          child: AdminTextField(
            key: const Key('xe.filter.text'),
            value: c.textLike,
            hint: '%Orders%',
            onChanged: (v) => c.textLike = v,
          ),
        ),
      ],
    );
  }
}

/// Start / Stop / Delete of an XE session.
class XeActions {
  XeActions(this.context, this.ref, this.server);

  final BuildContext context;
  final WidgetRef ref;
  final ConnectedServer server;

  AdminService get _admin => ref.read(adminServiceProvider);

  Future<void> _run(
    String Function(bool scoped) script,
    String done, {
    String? confirmTitle,
    String? confirmMessage,
  }) async {
    try {
      final (session, scoped) = await _xeSession(ref, server);
      final sql = script(scoped);
      if (confirmTitle != null &&
          (!context.mounted ||
              !await confirmScript(
                context,
                title: confirmTitle,
                message: confirmMessage ?? '',
                script: sql,
                okLabel: 'Delete',
                destructive: true,
              ))) {
        return;
      }
      await runAdminScript(session, sql);
      if (context.mounted) showAdminSnack(context, done);
      await server.explorer.refreshWhere(
        (n) => n.kind == ExplorerNodeKind.xeSessionsFolder,
      );
    } catch (e) {
      if (context.mounted) showAdminSnack(context, describeError(e));
    }
  }

  Future<void> start(String name) => _run(
    (scoped) => _admin.startXeSessionScript(name, databaseScoped: scoped),
    "Session '$name' was started.",
  );

  Future<void> stop(String name) => _run(
    (scoped) => _admin.stopXeSessionScript(name, databaseScoped: scoped),
    "Session '$name' was stopped.",
  );

  Future<void> delete(String name) => _run(
    (scoped) => _admin.dropXeSessionScript(name, databaseScoped: scoped),
    "Session '$name' was deleted.",
    confirmTitle: 'Delete Session',
    confirmMessage: "Delete the event session '$name'?",
  );
}

// ------------------------------------------------------- Watch Live Data

/// Grid columns of the live view: (title, value of an event).
final xeLiveColumns = <(String, String Function(XeEvent))>[
  ('name', (e) => e.name),
  ('timestamp', (e) => formatDateTime(e.timestamp)),
  ('duration (µs)', (e) => e.fields['duration'] ?? ''),
  ('cpu_time', (e) => e.fields['cpu_time'] ?? ''),
  ('logical_reads', (e) => e.fields['logical_reads'] ?? ''),
  ('database_name', (e) => e.actions['database_name'] ?? ''),
  ('client_app_name', (e) => e.actions['client_app_name'] ?? ''),
  ('username', (e) => e.actions['username'] ?? ''),
  ('session_id', (e) => e.actions['session_id'] ?? ''),
  ('text', xeEventText),
];

/// The statement/batch text of an event, flattened to one line.
String xeEventText(XeEvent e) =>
    (e.fields['batch_text'] ??
            e.fields['statement'] ??
            e.actions['sql_text'] ??
            e.fields['message'] ??
            '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

/// "Watch Live Data" for one XE session.
class XeLiveDocument extends ChangeNotifier implements ToolDocument {
  XeLiveDocument({
    required this.id,
    required this.server,
    required this.sessionName,
    required this.open,
    this.interval = const Duration(seconds: 1),
    this.maxEvents = 10000,
  });

  @override
  final String id;
  @override
  final ConnectedServer server;
  final String sessionName;

  /// Opens the reader (and the session it polls on).
  final Future<XeEventSource> Function() open;
  final Duration interval;
  final int maxEvents;

  @override
  String get toolKey => 'xe:$sessionName';
  @override
  IconData get icon => Icons.stream;
  @override
  String get database => 'master';
  @override
  String get displayTitle => '$sessionName: Live Data';
  @override
  String get tooltip => '$displayTitle - ${server.profile.server}';
  @override
  bool get isDirty => false;
  @override
  bool get isBusy => false;

  final List<XeEvent> events = [];
  XeEventSource? _source;
  Timer? _timer;
  bool paused = false;
  bool _polling = false;
  bool _disposed = false;
  String filter = '';
  String? error;
  XeEvent? selected;

  @override
  void start() => unawaited(poll());

  Future<void> poll() async {
    if (_polling || _disposed) return;
    _polling = true;
    _timer?.cancel();
    try {
      final source = _source ??= await open();
      final fresh = await source.poll();
      if (fresh.isNotEmpty && !paused) {
        events.addAll(fresh);
        if (events.length > maxEvents) {
          events.removeRange(0, events.length - maxEvents);
        }
      }
      error = null;
    } catch (e) {
      error = describeError(e);
    } finally {
      _polling = false;
      if (!_disposed && !paused) _timer = Timer(interval, poll);
      _notify();
    }
  }

  /// "Stop Data Feed" / resume.
  void togglePause() {
    paused = !paused;
    if (paused) {
      _timer?.cancel();
    } else {
      unawaited(poll());
    }
    _notify();
  }

  void clear() {
    events.clear();
    selected = null;
    _notify();
  }

  void setFilter(String text) {
    filter = text;
    _notify();
  }

  void select(XeEvent? e) {
    selected = e;
    _notify();
  }

  /// Events matching the filter, newest last.
  List<XeEvent> get visible {
    final f = filter.trim().toLowerCase();
    if (f.isEmpty) return events;
    return [
      for (final e in events)
        if (e.name.toLowerCase().contains(f) ||
            e.fields.values.any((v) => v.toLowerCase().contains(f)) ||
            e.actions.values.any((v) => v.toLowerCase().contains(f)))
          e,
    ];
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  Widget buildView(BuildContext context) => _XeLiveView(doc: this);

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}

/// Opens (or activates) Watch Live Data for [sessionName].
XeLiveDocument openXeLiveData(
  WidgetRef ref,
  ConnectedServer server,
  String sessionName,
) {
  final admin = ref.read(adminServiceProvider);
  return ref
      .read(workspaceProvider.notifier)
      .openTool(
        server,
        'xe:$sessionName',
        (id) => XeLiveDocument(
          id: id,
          server: server,
          sessionName: sessionName,
          open: () async {
            final (session, scoped) = await _xeSession(ref, server);
            return admin.liveReader(
              session,
              sessionName,
              databaseScoped: scoped,
            );
          },
        ),
      );
}

class _XeLiveView extends StatelessWidget {
  const _XeLiveView({required this.doc});
  final XeLiveDocument doc;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: doc,
      builder: (context, _) {
        final theme = Theme.of(context);
        final rows = doc.visible;
        final selIndex = doc.selected == null
            ? -1
            : rows.indexOf(doc.selected!);
        final sel = doc.selected;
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
                  OutlinedButton.icon(
                    key: const Key('xe.live.pause'),
                    onPressed: doc.togglePause,
                    icon: Icon(doc.paused ? Icons.play_arrow : Icons.pause),
                    label: Text(
                      doc.paused ? 'Start Data Feed' : 'Stop Data Feed',
                    ),
                  ),
                  OutlinedButton.icon(
                    key: const Key('xe.live.clear'),
                    onPressed: doc.clear,
                    icon: const Icon(Icons.clear_all),
                    label: const Text('Clear Data'),
                  ),
                  SizedBox(
                    width: 240,
                    child: TextField(
                      key: const Key('xe.live.filter'),
                      decoration: const InputDecoration(
                        isDense: true,
                        prefixIcon: Icon(Icons.filter_list, size: 18),
                        hintText: 'Filter events',
                      ),
                      onChanged: doc.setFilter,
                    ),
                  ),
                  Text(
                    '${rows.length} of ${doc.events.length} events'
                    '${doc.paused ? ' (paused)' : ''}',
                    key: const Key('xe.live.count'),
                  ),
                ],
              ),
              if (doc.error != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Text(
                    doc.error!,
                    key: const Key('xe.live.error'),
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
              const SizedBox(height: 6),
              Expanded(
                flex: 3,
                child: SimpleGrid(
                  key: const Key('xe.live.grid'),
                  columns: [for (final c in xeLiveColumns) c.$1],
                  flex: const [3, 3, 1, 1, 1, 2, 2, 2, 1, 6],
                  minWidth: 1300,
                  selected: selIndex < 0 ? null : selIndex,
                  onSelect: (i) => doc.select(rows[i]),
                  emptyText: doc.paused
                      ? 'The data feed is stopped.'
                      : 'Waiting for events…',
                  rows: [
                    for (final e in rows)
                      [for (final c in xeLiveColumns) c.$2(e)],
                  ],
                ),
              ),
              const SizedBox(height: 6),
              Expanded(
                flex: 2,
                child: Container(
                  key: const Key('xe.live.details'),
                  decoration: BoxDecoration(
                    border: Border.all(color: theme.colorScheme.outlineVariant),
                  ),
                  child: sel == null
                      ? const Center(child: Text('Select an event.'))
                      : ListView(
                          padding: const EdgeInsets.all(6),
                          children: [
                            Text(
                              'Event: ${sel.name}',
                              style: theme.textTheme.titleSmall,
                            ),
                            for (final f in sel.fields.entries)
                              _DetailRow(name: f.key, value: f.value),
                            for (final a in sel.actions.entries)
                              _DetailRow(
                                name: a.key,
                                value: a.value,
                                action: true,
                              ),
                          ],
                        ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({
    required this.name,
    required this.value,
    this.action = false,
  });

  final String name;
  final String value;
  final bool action;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 180,
            child: Text(
              action ? '$name (action)' : name,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }
}
