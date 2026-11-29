import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../connection/connect_dialog.dart';
import '../workspace/connected_server.dart';
import '../workspace/workspace.dart';

/// "Connect" command: shows the Connect dialog.
Future<void> connectCommand(BuildContext context, WidgetRef ref) async {
  await showConnectDialog(context, ref);
}

/// "New Query" command: opens a query tab on the current server (the active
/// tab's server, else the first connected server), prompting to connect
/// when there is none — the same behaviour as SSMS.
Future<void> newQueryCommand(BuildContext context, WidgetRef ref) async {
  final workspace = ref.read(workspaceProvider);
  // The active tab's server is reused even if it was disconnected from the
  // Object Explorer: the tab still holds the options needed to connect.
  ConnectedServer? server = workspace.activeTab?.server;
  server ??= workspace.servers.isEmpty ? null : workspace.servers.first;
  if (server == null) {
    server = await showConnectDialog(context, ref);
    if (server == null) return;
  }
  ref
      .read(workspaceProvider.notifier)
      .newQuery(
        server,
        database: workspace.activeTab?.server == server
            ? workspace.activeTab?.database
            : null,
      );
}

/// "Execute" command for the active tab.
void executeCommand(WidgetRef ref) {
  ref.read(workspaceProvider).activeTab?.execute();
}

/// "Cancel" command for the active tab.
void cancelCommand(WidgetRef ref) {
  ref.read(workspaceProvider).activeTab?.cancel();
}
