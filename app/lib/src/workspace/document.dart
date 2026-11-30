import 'package:flutter/widgets.dart';

import 'connected_server.dart';

/// A document tab in the workspace: a query window, an "Edit Top 200 Rows"
/// grid or a table designer.
abstract interface class WorkspaceDocument implements Listenable {
  String get id;
  ConnectedServer get server;

  /// Database the document works in.
  String get database;

  /// Tab title, with `*` when there are unsaved changes.
  String get displayTitle;

  /// Longer description for the tab tooltip.
  String get tooltip;

  /// Unsaved changes (closing asks first).
  bool get isDirty;

  /// Work in progress (shows a spinner on the tab).
  bool get isBusy;

  void dispose();
}

/// A self-rendering tool document: Activity Monitor, Job Activity Monitor,
/// Query Store reports, Extended Events live data.
abstract interface class ToolDocument implements WorkspaceDocument {
  /// Identifies the tool on its server, so opening it again activates the
  /// existing tab (e.g. `activity`, `qs:top:SalesDb`).
  String get toolKey;

  /// Tab icon.
  IconData get icon;

  /// Starts loading/polling after the tab opens.
  void start();

  Widget buildView(BuildContext context);
}
