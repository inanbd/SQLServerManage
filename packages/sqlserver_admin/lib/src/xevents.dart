import 'package:sqlserver_tds/sqlserver_tds.dart';
import 'package:xml/xml.dart';

class XeSessionInfo {
  const XeSessionInfo({
    required this.name,
    required this.isRunning,
    required this.events,
    required this.targets,
    this.startupState = false,
  });

  final String name;
  final bool isRunning;
  final List<String> events;
  final List<String> targets;
  final bool startupState;
}

/// Extended Events sessions (server scoped, or database scoped on Azure
/// SQL Database).
Future<List<XeSessionInfo>> listXeSessions(SqlRunner run,
    {bool databaseScoped = false}) async {
  final p = databaseScoped ? 'database' : 'server';
  final running =
      databaseScoped ? 'sys.dm_xe_database_sessions' : 'sys.dm_xe_sessions';
  final r = await run('''
SELECT s.event_session_id, s.name, s.startup_state,
       CASE WHEN x.name IS NULL THEN 0 ELSE 1 END AS is_running
FROM sys.${p}_event_sessions s
LEFT JOIN $running x ON x.name = s.name
ORDER BY s.name;
SELECT event_session_id, package + N'.' + name AS name
FROM sys.${p}_event_session_events ORDER BY event_session_id, name;
SELECT event_session_id, package + N'.' + name AS name
FROM sys.${p}_event_session_targets ORDER BY event_session_id, name;''');
  Map<int, List<String>> group(ResultSet rs) {
    final out = <int, List<String>>{};
    for (final m in rs.maps) {
      (out[m['event_session_id'] as int] ??= []).add(m['name'] as String);
    }
    return out;
  }

  final events = group(r.resultSets[1]);
  final targets = group(r.resultSets[2]);
  return [
    for (final m in r.first.maps)
      XeSessionInfo(
        name: m['name'] as String,
        isRunning: m['is_running'] == 1,
        startupState: m['startup_state'] == true,
        events: events[m['event_session_id']] ?? const [],
        targets: targets[m['event_session_id']] ?? const [],
      ),
  ];
}

/// What a new session captures ("Standard"/"TSQL" profiler-like templates).
class XeSessionTemplate {
  const XeSessionTemplate({
    required this.name,
    this.events = const [
      'sqlserver.sql_batch_completed',
      'sqlserver.rpc_completed'
    ],
    this.actions = const [
      'sqlserver.client_app_name',
      'sqlserver.client_hostname',
      'sqlserver.database_name',
      'sqlserver.username',
      'sqlserver.session_id',
      'sqlserver.sql_text',
      'package0.event_sequence',
    ],
    this.databaseName,
    this.minDurationMicroseconds,
    this.sessionId,
    this.textLike,
    this.maxMemoryKb = 4096,
    this.ringBufferEvents = 5000,
  });

  final String name;
  final List<String> events;
  final List<String> actions;

  /// Filters (combined with AND); `null` means no filter.
  final String? databaseName;
  final int? minDurationMicroseconds;
  final int? sessionId;

  /// `sqlserver.like_i_sql_unicode_string(sqlserver.sql_text, N'...')`.
  final String? textLike;
  final int maxMemoryKb;
  final int ringBufferEvents;
}

/// Events that have a `duration` field (the duration filter only applies
/// to these).
const _eventsWithDuration = {
  'sqlserver.sql_batch_completed',
  'sqlserver.rpc_completed',
  'sqlserver.sql_statement_completed',
  'sqlserver.sp_statement_completed',
  'sqlserver.module_end',
  'sqlserver.attention',
};

final _xeName = RegExp(r'^[a-z0-9_]+\.[a-z0-9_]+$');

String _scope(bool databaseScoped) => databaseScoped ? 'DATABASE' : 'SERVER';

/// `CREATE EVENT SESSION ... ADD TARGET package0.ring_buffer`.
String createXeSessionScript(XeSessionTemplate template,
    {bool databaseScoped = false}) {
  if (template.events.isEmpty) {
    throw ArgumentError.value(template.events, 'events', 'empty');
  }
  for (final n in [...template.events, ...template.actions]) {
    if (!_xeName.hasMatch(n)) {
      throw ArgumentError.value(n, 'events/actions', 'Invalid name');
    }
  }
  final eventBlocks = <String>[];
  for (final e in template.events) {
    final predicates = <String>[
      if (template.databaseName != null)
        'sqlserver.database_name = ${quoteString(template.databaseName!)}',
      if (template.sessionId != null)
        'sqlserver.session_id = ${template.sessionId}',
      if (template.minDurationMicroseconds != null &&
          _eventsWithDuration.contains(e))
        'duration >= ${template.minDurationMicroseconds}',
      if (template.textLike != null)
        'sqlserver.like_i_sql_unicode_string(sqlserver.sql_text, '
            '${quoteString(template.textLike!)})',
    ];
    final b = StringBuffer('ADD EVENT $e (\n');
    if (template.actions.isNotEmpty) {
      b.write('    ACTION (${template.actions.join(', ')})');
    }
    if (predicates.isNotEmpty) {
      if (template.actions.isNotEmpty) b.write('\n');
      b.write('    WHERE (${predicates.join(' AND ')})');
    }
    b.write(')');
    eventBlocks.add(b.toString());
  }
  return 'CREATE EVENT SESSION ${quoteIdentifier(template.name)} '
      'ON ${_scope(databaseScoped)}\n'
      '${eventBlocks.join(',\n')}\n'
      'ADD TARGET package0.ring_buffer (SET max_events_limit = '
      '${template.ringBufferEvents}, max_memory = ${template.maxMemoryKb})\n'
      'WITH (MAX_MEMORY = ${template.maxMemoryKb} KB, '
      'EVENT_RETENTION_MODE = ALLOW_SINGLE_EVENT_LOSS, '
      'MAX_DISPATCH_LATENCY = 1 SECONDS, STARTUP_STATE = OFF);';
}

String startXeSessionScript(String name, {bool databaseScoped = false}) =>
    'ALTER EVENT SESSION ${quoteIdentifier(name)} ON ${_scope(databaseScoped)} '
    'STATE = START;';
String stopXeSessionScript(String name, {bool databaseScoped = false}) =>
    'ALTER EVENT SESSION ${quoteIdentifier(name)} ON ${_scope(databaseScoped)} '
    'STATE = STOP;';
String dropXeSessionScript(String name, {bool databaseScoped = false}) =>
    'DROP EVENT SESSION ${quoteIdentifier(name)} ON ${_scope(databaseScoped)};';

/// One captured event.
class XeEvent {
  const XeEvent({
    required this.name,
    required this.timestamp,
    required this.fields,
    required this.actions,
  });

  final String name;
  final DateTime timestamp;

  /// Event data fields (`duration`, `cpu_time`, `logical_reads`,
  /// `batch_text`, `statement`, `result`, ...), values as text.
  final Map<String, String> fields;

  /// Action values (`sql_text`, `client_app_name`, `database_name`, ...)
  /// keyed by short name.
  final Map<String, String> actions;

  /// `package0.event_sequence` when captured (used to skip duplicates).
  int? get sequence => int.tryParse(actions['event_sequence'] ?? '');
}

/// Parses ring_buffer target XML (`<RingBufferTarget><event ...>`).
List<XeEvent> parseRingBuffer(String xml) {
  final doc = XmlDocument.parse(xml);
  String valueOf(XmlElement e) {
    // Map fields carry a <text> description next to the raw <value>.
    final text = e.getElement('text')?.innerText;
    if (text != null && text.isNotEmpty) return text;
    return e.getElement('value')?.innerText ?? '';
  }

  return [
    for (final e in doc.findAllElements('event'))
      XeEvent(
        name: e.getAttribute('name') ?? '?',
        timestamp:
            DateTime.tryParse(e.getAttribute('timestamp') ?? '')?.toUtc() ??
                DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
        fields: {
          for (final d in e.findElements('data'))
            d.getAttribute('name') ?? '?': valueOf(d),
        },
        actions: {
          for (final a in e.findElements('action'))
            a.getAttribute('name') ?? '?': valueOf(a),
        },
      ),
  ];
}

/// Live view helper: reads a running session's ring buffer and returns
/// only events not returned by previous calls.
class XeLiveReader {
  XeLiveReader(this.run, this.sessionName, {this.databaseScoped = false});

  final SqlRunner run;
  final String sessionName;
  final bool databaseScoped;

  int? _lastSequence;
  DateTime? _lastTimestamp;
  final _seenAtLastTimestamp = <String>{};

  Future<List<XeEvent>> poll() async {
    final prefix = databaseScoped ? 'sys.dm_xe_database_' : 'sys.dm_xe_';
    final r = await run('''
SELECT CAST(t.target_data AS nvarchar(max))
FROM ${prefix}session_targets t
JOIN ${prefix}sessions s ON s.address = t.event_session_address
WHERE s.name = @name AND t.target_name = N'ring_buffer';''',
        parameters: {'name': sessionName});
    final xml = r.scalar as String?;
    if (xml == null || xml.isEmpty) return const [];
    final events = parseRingBuffer(xml)
      ..sort((a, b) {
        final s = (a.sequence ?? 0).compareTo(b.sequence ?? 0);
        return s != 0 ? s : a.timestamp.compareTo(b.timestamp);
      });
    final fresh = <XeEvent>[];
    for (final e in events) {
      final seq = e.sequence;
      if (seq != null) {
        if (_lastSequence != null && seq <= _lastSequence!) continue;
        _lastSequence = seq;
        fresh.add(e);
        continue;
      }
      // Without event_sequence: newer timestamps, or unseen events at the
      // last timestamp.
      final key = '${e.name}|${e.fields}|${e.actions}';
      final last = _lastTimestamp;
      if (last != null && e.timestamp.isBefore(last)) continue;
      if (last != null && e.timestamp == last) {
        if (!_seenAtLastTimestamp.add(key)) continue;
      } else {
        _lastTimestamp = e.timestamp;
        _seenAtLastTimestamp
          ..clear()
          ..add(key);
      }
      fresh.add(e);
    }
    return fresh;
  }
}
