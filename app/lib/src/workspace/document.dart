import 'package:flutter/foundation.dart';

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
