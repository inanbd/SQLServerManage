import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../admin/activity_monitor.dart';
import '../connection/connect_dialog.dart';
import '../data/database_session.dart';
import '../designer/designer_commands.dart';
import '../designer/table_designer_controller.dart';
import '../edit_data/edit_data_controller.dart';
import '../editor/editor_commands.dart';
import '../files/file_service.dart';
import '../plans/plan_document.dart';
import '../plans/plan_view.dart';
import '../query/query_dialogs.dart';
import '../query/query_tab_controller.dart';
import '../workspace/connected_server.dart';
import '../workspace/document.dart';
import '../workspace/workspace.dart';

/// "Connect" command: shows the Connect dialog.
Future<void> connectCommand(BuildContext context, WidgetRef ref) async {
  await showConnectDialog(context, ref);
}

/// The server new tabs open on: the active tab's server, else the first
/// connected one, else ask to connect (SSMS behaviour).
Future<ConnectedServer?> _currentServer(
  BuildContext context,
  WidgetRef ref,
) async {
  final workspace = ref.read(workspaceProvider);
  // The active tab's server is reused even if it was disconnected from the
  // Object Explorer: the tab still holds the options needed to connect.
  ConnectedServer? server = workspace.activeTab?.server;
  server ??= workspace.servers.isEmpty ? null : workspace.servers.first;
  if (server == null && context.mounted) {
    server = await showConnectDialog(context, ref);
  }
  return server;
}

/// "New Query" command: opens a query tab on the current server, prompting
/// to connect when there is none.
Future<void> newQueryCommand(BuildContext context, WidgetRef ref) async {
  final workspace = ref.read(workspaceProvider);
  final server = await _currentServer(context, ref);
  if (server == null) return;
  ref
      .read(workspaceProvider.notifier)
      .newQuery(
        server,
        database: workspace.activeTab?.server == server
            ? workspace.activeTab?.database
            : null,
      );
}

/// "Activity Monitor" toolbar command: opens it for the current server.
Future<void> activityMonitorCommand(BuildContext context, WidgetRef ref) async {
  final server = await _currentServer(context, ref);
  if (server == null) return;
  openActivityMonitor(ref, server);
}

QueryTabController? _active(WidgetRef ref) =>
    ref.read(workspaceProvider).activeTab;

void _snack(BuildContext context, String text) {
  ScaffoldMessenger.maybeOf(context)
      ?.showSnackBar(SnackBar(content: Text(text)));
}

// ------------------------------------------------------------- execution

/// "Execute" (F5): asks for the target file first in Results to File mode.
Future<void> executeCommand(BuildContext context, WidgetRef ref) async {
  final tab = _active(ref);
  if (tab == null || tab.isRunning) return;
  if (tab.resultsMode == ResultsMode.file) {
    final path = await ref.read(fileServiceProvider).pickSavePath(
      '${tab.suggestedFileName.replaceAll('.sql', '')}.rpt',
      [FileTypeFilter.rpt, FileTypeFilter.csv],
    );
    if (path == null) return;
    tab.resultsFilePath = path;
  }
  await tab.execute();
}

/// "Cancel Executing Query" (Alt+Break).
void cancelCommand(WidgetRef ref) {
  _active(ref)?.cancel();
}

/// "Display Estimated Execution Plan" (Ctrl+L).
void estimatedPlanCommand(WidgetRef ref) {
  _active(ref)?.displayEstimatedPlan();
}

/// "Include Actual Execution Plan" (Ctrl+M).
void toggleActualPlanCommand(WidgetRef ref) {
  _active(ref)?.toggleActualPlan();
}

/// "Include Client Statistics" (Shift+Alt+S).
void toggleClientStatisticsCommand(WidgetRef ref) {
  _active(ref)?.toggleClientStatistics();
}

/// Results to Grid (Ctrl+D) / Text (Ctrl+T) / File (Ctrl+Shift+F).
void resultsModeCommand(WidgetRef ref, ResultsMode mode) {
  _active(ref)?.setResultsMode(mode);
}

/// "SQLCMD Mode".
void toggleSqlcmdCommand(WidgetRef ref) {
  _active(ref)?.toggleSqlcmdMode();
}

/// "Query Options…".
Future<void> queryOptionsCommand(BuildContext context, WidgetRef ref) async {
  final tab = _active(ref);
  if (tab == null) return;
  final result = await showQueryOptionsDialog(context, tab.options);
  if (result != null) tab.setOptions(result);
}

/// "Refresh IntelliSense Cache" (Ctrl+Shift+R).
void refreshIntelliSenseCommand(BuildContext context, WidgetRef ref) {
  final tab = _active(ref);
  if (tab == null) return;
  tab.refreshIntelliSense();
  _snack(context, 'IntelliSense cache refreshed.');
}

// ---------------------------------------------------------------- editor

/// Ctrl+K,C (comment: true), Ctrl+K,U (comment: false), or toggle.
void commentCommand(WidgetRef ref, {bool? comment}) {
  final tab = _active(ref);
  if (tab == null) return;
  EditorCommands.toggleComment(tab.editor, comment: comment);
}

/// Ctrl+K,D: format the selection or document.
void formatCommand(WidgetRef ref) {
  final tab = _active(ref);
  if (tab == null) return;
  EditorCommands.format(tab.editor);
}

/// Ctrl+Shift+U / Ctrl+Shift+L.
void changeCaseCommand(WidgetRef ref, {required bool upper}) {
  final tab = _active(ref);
  if (tab == null) return;
  EditorCommands.changeCase(tab.editor, upper: upper);
}

/// Ctrl+F / Ctrl+H.
void findCommand(WidgetRef ref, {bool replace = false}) {
  final tab = _active(ref);
  if (tab == null) return;
  replace ? tab.find.replaceMode() : tab.find.findMode();
}

/// Ctrl+Space.
void completionCommand(WidgetRef ref) {
  _active(ref)?.completion.trigger();
}

/// Ctrl+G.
Future<void> goToLineCommand(BuildContext context, WidgetRef ref) async {
  final tab = _active(ref);
  if (tab == null) return;
  final line = await showGoToLineDialog(
    context,
    lineCount: tab.editor.codeLines.length,
    current: tab.editor.selection.extentIndex + 1,
  );
  if (line != null) tab.revealLine?.call(line);
}

// ----------------------------------------------------------------- files

/// "Open File" (Ctrl+O): `.sql` opens in a new query tab, `.sqlplan` in
/// the plan viewer.
Future<void> openFileCommand(BuildContext context, WidgetRef ref) async {
  final files = ref.read(fileServiceProvider);
  final path = await files.pickOpenPath([
    FileTypeFilter.sql,
    FileTypeFilter.plan,
    FileTypeFilter.all,
  ]);
  if (path == null || !context.mounted) return;
  try {
    final text = await files.readText(path);
    if (!context.mounted) return;
    if (path.toLowerCase().endsWith('.sqlplan')) {
      final doc = PlanDocument(text);
      if (doc.plan == null) {
        _snack(context, 'Not an execution plan file: ${doc.error}');
        return;
      }
      await showPlanViewerDialog(context, baseName(path), doc);
      return;
    }
    // Reuse an open tab for the same file.
    final workspace = ref.read(workspaceProvider);
    for (final t in workspace.queryTabs) {
      if (t.filePath == path) {
        ref.read(workspaceProvider.notifier).activate(t.id);
        return;
      }
    }
    final server = await _currentServer(context, ref);
    if (server == null) return;
    ref
        .read(workspaceProvider.notifier)
        .newQuery(server, text: text, filePath: path);
  } catch (e) {
    if (context.mounted) _snack(context, describeError(e));
  }
}

/// "Save" (Ctrl+S) / "Save As". Returns whether the tab was saved.
Future<bool> saveCommand(
  BuildContext context,
  WidgetRef ref, {
  QueryTabController? tab,
  bool saveAs = false,
}) async {
  final target = tab ?? _active(ref);
  if (target == null) return false;
  final files = ref.read(fileServiceProvider);
  var path = target.filePath;
  if (path == null || saveAs) {
    path = await files.pickSavePath(target.suggestedFileName, [
      FileTypeFilter.sql,
    ]);
    if (path == null) return false;
    if (!path.contains('.')) path = '$path.sql';
  }
  try {
    final text = target.editor.text;
    await files.writeText(path, text);
    target.markSaved(path, text);
    return true;
  } catch (e) {
    if (context.mounted) _snack(context, describeError(e));
    return false;
  }
}

/// Saves any kind of document: a query file, a table design, or the
/// pending row of an edit grid. Returns whether it is clean afterwards.
Future<bool> saveDocumentCommand(
  BuildContext context,
  WidgetRef ref,
  WorkspaceDocument doc,
) async {
  return switch (doc) {
    final QueryTabController q => saveCommand(context, ref, tab: q),
    final TableDesignerController d => saveDesignerCommand(context, ref, d),
    final EditDataController e => _commitPendingRows(e),
    _ => Future.value(true),
  };
}

Future<bool> _commitPendingRows(EditDataController e) async {
  for (var i = 0; i < e.rows.length; i++) {
    if (e.rows[i].isModified && !await e.commitRow(i)) return false;
  }
  return true;
}

/// Closes [tab], asking to save unsaved changes first.
Future<void> closeTabCommand(
  BuildContext context,
  WidgetRef ref,
  WorkspaceDocument tab,
) async {
  if (tab.isDirty) {
    final choice = await showSaveChangesDialog(context, [tab.displayTitle]);
    if (choice == SaveChoice.cancel || !context.mounted) return;
    if (choice == SaveChoice.save &&
        !await saveDocumentCommand(context, ref, tab)) {
      return;
    }
  }
  ref.read(workspaceProvider.notifier).closeTab(tab.id);
}

/// Asks about unsaved documents before quitting. Returns whether to quit.
Future<bool> confirmExitCommand(BuildContext context, WidgetRef ref) async {
  final dirty = [
    for (final t in ref.read(workspaceProvider).tabs)
      if (t.isDirty) t,
  ];
  if (dirty.isEmpty) return true;
  final choice = await showSaveChangesDialog(context, [
    for (final t in dirty) t.displayTitle,
  ]);
  if (choice == SaveChoice.cancel) return false;
  if (choice == SaveChoice.save) {
    for (final t in dirty) {
      if (!context.mounted) return false;
      if (!await saveDocumentCommand(context, ref, t)) return false;
    }
  }
  return true;
}
