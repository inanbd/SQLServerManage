import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/providers.dart';
import '../files/file_service.dart';
import '../intellisense/schema_cache.dart';
import '../query/query_tab_controller.dart';
import 'connected_server.dart';

/// Servers in the Object Explorer and open query tabs.
class WorkspaceState {
  const WorkspaceState({
    this.servers = const [],
    this.tabs = const [],
    this.activeTabId,
  });

  final List<ConnectedServer> servers;
  final List<QueryTabController> tabs;
  final String? activeTabId;

  QueryTabController? get activeTab {
    for (final t in tabs) {
      if (t.id == activeTabId) return t;
    }
    return null;
  }

  ConnectedServer? serverById(String id) {
    for (final s in servers) {
      if (s.id == id) return s;
    }
    return null;
  }

  WorkspaceState copyWith({
    List<ConnectedServer>? servers,
    List<QueryTabController>? tabs,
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
  /// session. Query tabs keep their own sessions, as in SSMS.
  Future<void> disconnect(String serverId) async {
    final server = state.serverById(serverId);
    if (server == null) return;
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
