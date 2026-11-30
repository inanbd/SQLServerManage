import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/providers.dart';
import '../designer/table_designer_controller.dart';
import '../edit_data/edit_data_controller.dart';
import '../files/file_service.dart';
import '../intellisense/schema_cache.dart';
import '../query/query_tab_controller.dart';
import '../scripting/scripting_service.dart';
import 'connected_server.dart';
import 'document.dart';

/// Servers in the Object Explorer and open documents (query windows,
/// Edit Top 200 Rows grids, table designers).
class WorkspaceState {
  const WorkspaceState({
    this.servers = const [],
    this.tabs = const [],
    this.activeTabId,
  });

  final List<ConnectedServer> servers;
  final List<WorkspaceDocument> tabs;
  final String? activeTabId;

  /// The active document of any kind.
  WorkspaceDocument? get activeDocument {
    for (final t in tabs) {
      if (t.id == activeTabId) return t;
    }
    return null;
  }

  /// The active document when it is a query window (query commands apply).
  QueryTabController? get activeTab => switch (activeDocument) {
    final QueryTabController q => q,
    _ => null,
  };

  /// Open query windows only.
  Iterable<QueryTabController> get queryTabs =>
      tabs.whereType<QueryTabController>();

  ConnectedServer? serverById(String id) {
    for (final s in servers) {
      if (s.id == id) return s;
    }
    return null;
  }

  WorkspaceState copyWith({
    List<ConnectedServer>? servers,
    List<WorkspaceDocument>? tabs,
    String? activeTabId,
    bool clearActiveTab = false,
  }) {
    return WorkspaceState(
      servers: servers ?? this.servers,
      tabs: tabs ?? this.tabs,
      activeTabId: clearActiveTab ? null : (activeTabId ?? this.activeTabId),
    );
  }
}

class WorkspaceNotifier extends Notifier<WorkspaceState> {
  int _nextQueryNumber = 1;
  int _nextServerNumber = 1;
  int _nextDocumentNumber = 1;

  /// Mirror of [state] for the dispose callback, where reading `state` is
  /// not allowed.
  WorkspaceState _current = const WorkspaceState();

  void _set(WorkspaceState value) {
    _current = value;
    state = value;
  }

  @override
  WorkspaceState build() {
    ref.onDispose(() {
      for (final t in _current.tabs) {
        t.dispose();
      }
      for (final s in _current.servers) {
        unawaited(s.dispose());
      }
    });
    return _current = const WorkspaceState();
  }

  String newServerId() => 's${_nextServerNumber++}';

  void addServer(ConnectedServer server) {
    _set(state.copyWith(servers: [...state.servers, server]));
  }

  /// Removes the server from the Object Explorer and closes its explorer
  /// session. Query tabs keep their own sessions, as in SSMS; tool
  /// documents (Activity Monitor, reports, live data) close.
  Future<void> disconnect(String serverId) async {
    final server = state.serverById(serverId);
    if (server == null) return;
    for (final t in state.tabs.whereType<ToolDocument>().toList()) {
      if (t.server == server) closeTab(t.id);
    }
    _set(
      state.copyWith(
        servers: [
          for (final s in state.servers)
            if (s.id != serverId) s,
        ],
      ),
    );
    await server.dispose();
  }

  /// Opens a new query tab on [server]. When [execute] is set the text runs
  /// immediately (used by "Select Top 1000 Rows").
  QueryTabController newQuery(
    ConnectedServer server, {
    String? database,
    String text = '',
    bool execute = false,
    String? filePath,
  }) {
    final tab = QueryTabController(
      id: 'q$_nextQueryNumber',
      title: 'SQLQuery${_nextQueryNumber++}.sql',
      server: server,
      sessionFactory: ref.read(sessionFactoryProvider),
      database: database,
      initialText: text,
      filePath: filePath,
      intelliSense: ref.read(intelliSenseCacheProvider),
      fileService: ref.read(fileServiceProvider),
    );
    _set(state.copyWith(tabs: [...state.tabs, tab], activeTabId: tab.id));
    if (execute) {
      unawaited(tab.execute());
    } else {
      // Connect eagerly so the status bar reflects the tab's session.
      unawaited(tab.ensureConnected());
    }
    return tab;
  }

  /// Opens "Edit Top 200 Rows" for [schema].[name] in [database], or
  /// activates the grid already open for it.
  EditDataController editTopRows(
    ConnectedServer server, {
    required String database,
    required String schema,
    required String name,
  }) {
    for (final d in state.tabs.whereType<EditDataController>()) {
      if (d.server == server &&
          d.database == database &&
          d.schema == schema &&
          d.name == name) {
        activate(d.id);
        return d;
      }
    }
    final doc = EditDataController(
      id: 'e${_nextDocumentNumber++}',
      server: server,
      database: database,
      schema: schema,
      name: name,
      sessionFactory: ref.read(sessionFactoryProvider),
      scripting: ref.read(scriptingServiceProvider),
    );
    _set(state.copyWith(tabs: [...state.tabs, doc], activeTabId: doc.id));
    unawaited(doc.load());
    return doc;
  }

  /// Opens the table designer for an existing table, or for a new table
  /// when [name] is null.
  TableDesignerController designTable(
    ConnectedServer server, {
    required String database,
    String? schema,
    String? name,
  }) {
    if (name != null) {
      for (final d in state.tabs.whereType<TableDesignerController>()) {
        if (d.server == server &&
            d.database == database &&
            d.originalSchema == schema &&
            d.originalName == name) {
          activate(d.id);
          return d;
        }
      }
    }
    final number = _nextDocumentNumber++;
    final doc = TableDesignerController(
      id: 'd$number',
      server: server,
      database: database,
      schema: schema,
      name: name,
      newTableName: 'Table_$number',
      sessionFactory: ref.read(sessionFactoryProvider),
      scripting: ref.read(scriptingServiceProvider),
    );
    _set(state.copyWith(tabs: [...state.tabs, doc], activeTabId: doc.id));
    unawaited(doc.load());
    return doc;
  }

  /// Opens the tool document [toolKey] on [server], or activates the one
  /// already open.
  T openTool<T extends ToolDocument>(
    ConnectedServer server,
    String toolKey,
    T Function(String id) create,
  ) {
    for (final d in state.tabs.whereType<T>()) {
      if (d.server == server && d.toolKey == toolKey) {
        activate(d.id);
        return d;
      }
    }
    final doc = create('t${_nextDocumentNumber++}');
    _set(state.copyWith(tabs: [...state.tabs, doc], activeTabId: doc.id));
    doc.start();
    return doc;
  }

  void activate(String tabId) {
    if (state.activeTabId == tabId) return;
    _set(state.copyWith(activeTabId: tabId));
  }

  void closeTab(String tabId) {
    final index = state.tabs.indexWhere((t) => t.id == tabId);
    if (index < 0) return;
    final tab = state.tabs[index];
    final remaining = [...state.tabs]..removeAt(index);
    String? nextActive = state.activeTabId;
    if (nextActive == tabId) {
      nextActive = remaining.isEmpty
          ? null
          : remaining[index.clamp(0, remaining.length - 1)].id;
    }
    _set(
      WorkspaceState(
        servers: state.servers,
        tabs: remaining,
        activeTabId: nextActive,
      ),
    );
    tab.dispose();
  }
}

final workspaceProvider = NotifierProvider<WorkspaceNotifier, WorkspaceState>(
  WorkspaceNotifier.new,
);

/// Database names on a server, for the toolbar's database dropdown.
final databaseNamesProvider = FutureProvider.family<List<String>, String>((
  ref,
  serverId,
) async {
  final server = ref.read(workspaceProvider).serverById(serverId);
  if (server == null) return const [];
  final result = await server.explorerSession.query(
    'SELECT name FROM sys.databases ORDER BY name;',
  );
  return [for (final row in result.first.rows) row[0] as String];
});
