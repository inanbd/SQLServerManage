import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_scripting/sqlserver_scripting.dart';
import 'package:sqlserver_tds/sqlserver_tds.dart'
    show quoteIdentifier, splitBatches;

import '../admin/activity_monitor.dart';
import '../admin/admin_dialog.dart' show confirmScript, runAdminScript;
import '../admin/admin_service.dart';
import '../admin/agent_ui.dart';
import '../admin/backup_dialog.dart';
import '../admin/query_store_ui.dart';
import '../admin/restore_dialog.dart';
import '../admin/security_dialogs.dart';
import '../admin/xevents_ui.dart';
import '../data/database_session.dart';
import '../data/providers.dart';
import '../files/file_service.dart';
import '../registered_servers/registered_servers_panel.dart';
import '../scripting/generate_scripts_wizard.dart';
import '../scripting/scripting_service.dart';
import '../workspace/connected_server.dart';
import '../widgets/text_prompt_dialog.dart';
import '../workspace/workspace.dart';
import 'explorer_node.dart';
import 'scripting.dart';
import '../widgets/dialog_size.dart';

/// Where "Script X as … To" sends the script.
enum ScriptDestination {
  newQuery('New Query Editor Window'),
  file('File…'),
  clipboard('Clipboard');

  const ScriptDestination(this.label);
  final String label;
}

/// The scriptable object behind [node], or null.
ObjectRef? objectRefFor(ExplorerNode node) {
  final schema = node.schema;
  final name = node.name;
  if (name == null) return null;
  return switch (node.kind) {
    ExplorerNodeKind.table => ObjectRef(
      schema!,
      name,
      ScriptableObjectType.table,
    ),
    ExplorerNodeKind.view => ObjectRef(
      schema!,
      name,
      ScriptableObjectType.view,
    ),
    ExplorerNodeKind.procedure => ObjectRef(
      schema!,
      name,
      ScriptableObjectType.procedure,
    ),
    ExplorerNodeKind.function => ObjectRef(
      schema!,
      name,
      functionTypeFor(node.detail),
    ),
    ExplorerNodeKind.trigger => ObjectRef(
      schema!,
      name,
      ScriptableObjectType.trigger,
    ),
    ExplorerNodeKind.sequence => ObjectRef(
      schema!,
      name,
      ScriptableObjectType.sequence,
    ),
    ExplorerNodeKind.synonym => ObjectRef(
      schema!,
      name,
      ScriptableObjectType.synonym,
    ),
    ExplorerNodeKind.userDefinedType => ObjectRef(
      schema!,
      name,
      ScriptableObjectType.userDefinedType,
    ),
    ExplorerNodeKind.schema => ObjectRef(
      name,
      name,
      ScriptableObjectType.schema,
    ),
    _ => null,
  };
}

/// Context-menu entries for [node] (empty when the node has no menu).
List<Widget> explorerMenuItems(
  BuildContext context,
  WidgetRef ref,
  ConnectedServer server,
  ExplorerNode node, {
  VoidCallback? onCommandRun,
}) {
  final actions = ExplorerActions(context, ref, server, onCommandRun);
  Widget item(String id, String label, VoidCallback? onPressed) =>
      MenuItemButton(
        key: Key('oe.menu.$id'),
        onPressed: onPressed,
        child: Text(label),
      );
  const divider = Divider(height: 8);
  final refresh = item('refresh', 'Refresh', () => actions.refresh(node));

  final object = objectRefFor(node);
  final scriptAs = object == null
      ? null
      : SubmenuButton(
          key: const Key('oe.menu.scriptAs'),
          menuChildren: [
            for (final action
                in ref.read(scriptingServiceProvider).actionsFor(object.type))
              SubmenuButton(
                key: Key('oe.menu.script.${action.name}'),
                menuChildren: [
                  for (final dest in ScriptDestination.values)
                    item(
                      'script.${action.name}.${dest.name}',
                      dest.label,
                      () => actions.scriptAs(node, object, action, dest),
                    ),
                ],
                child: Text(scriptActionLabel(action)),
              ),
          ],
          child: Text('Script ${scriptableTypeLabel(object.type)} as'),
        );
  final delete = object == null
      ? null
      : item('delete', 'Delete', () => actions.delete(node, object));

  final features = server.explorer.loadedFeatures;
  final fixed = node.detail == 'fixed';
  final jobs = JobActions(context, ref, server);
  final xe = XeActions(context, ref, server);

  switch (node.kind) {
    case ExplorerNodeKind.server:
      return [
        item('newQuery', 'New Query', () => actions.newQuery(node)),
        item(
          'activityMonitor',
          'Activity Monitor',
          () => actions.activityMonitor(),
        ),
        divider,
        refresh,
        item('register', 'Register…', () => actions.register()),
        item('disconnect', 'Disconnect', () => actions.disconnect()),
      ];
    case ExplorerNodeKind.databasesFolder:
      return [
        if (features.supportsBackup)
          item(
            'restoreDatabase',
            'Restore Database…',
            () => actions.restore(null),
          ),
        if (features.supportsBackup) divider,
        refresh,
      ];
    case ExplorerNodeKind.database:
      return [
        item('newQuery', 'New Query', () => actions.newQuery(node)),
        divider,
        SubmenuButton(
          key: const Key('oe.menu.tasks'),
          menuChildren: [
            if (features.supportsBackup) ...[
              item('backup', 'Back Up…', () => actions.backup(node)),
              SubmenuButton(
                key: const Key('oe.menu.restore'),
                menuChildren: [
                  item(
                    'restoreDb',
                    'Database…',
                    () => actions.restore(node.database),
                  ),
                ],
                child: const Text('Restore'),
              ),
              divider,
            ],
            item(
              'generateScripts',
              'Generate Scripts…',
              () => actions.generateScripts(node),
            ),
          ],
          child: const Text('Tasks'),
        ),
        divider,
        refresh,
      ];
    case ExplorerNodeKind.tablesFolder:
      return [
        item('newTable', 'New Table…', () => actions.newTable(node)),
        divider,
        refresh,
      ];
    case ExplorerNodeKind.table:
      return [
        item(
          'selectTop',
          'Select Top 1000 Rows',
          () => actions.selectTop(node),
        ),
        item('editTop', 'Edit Top 200 Rows', () => actions.editTop(node)),
        item('design', 'Design', () => actions.design(node)),
        divider,
        scriptAs!,
        divider,
        item('rename', 'Rename', () => actions.rename(node)),
        delete!,
        divider,
        refresh,
      ];
    case ExplorerNodeKind.view:
      return [
        item(
          'selectTop',
          'Select Top 1000 Rows',
          () => actions.selectTop(node),
        ),
        divider,
        scriptAs!,
        divider,
        delete!,
        divider,
        refresh,
      ];
    case ExplorerNodeKind.column:
      return [item('rename', 'Rename', () => actions.rename(node))];

    // ---- security
    case ExplorerNodeKind.loginsFolder:
      return [
        item('newLogin', 'New Login…', () => actions.loginDialog(null)),
        divider,
        refresh,
      ];
    case ExplorerNodeKind.login:
      return [
        item('properties', 'Properties', () => actions.loginDialog(node.name)),
        divider,
        item('deletePrincipal', 'Delete', () => actions.deletePrincipal(node)),
      ];
    case ExplorerNodeKind.serverRolesFolder:
      return [
        item(
          'newServerRole',
          'New Server Role…',
          () => actions.roleDialog(null, null),
        ),
        divider,
        refresh,
      ];
    case ExplorerNodeKind.serverRole:
      return [
        item(
          'properties',
          'Properties',
          () => actions.roleDialog(null, node.name),
        ),
        if (!fixed) ...[
          divider,
          item(
            'deletePrincipal',
            'Delete',
            () => actions.deletePrincipal(node),
          ),
        ],
      ];
    case ExplorerNodeKind.usersFolder:
      return [
        item(
          'newUser',
          'New User…',
          () => actions.userDialog(node.database!, null),
        ),
        divider,
        refresh,
      ];
    case ExplorerNodeKind.user:
      return [
        item(
          'properties',
          'Properties',
          () => actions.userDialog(node.database!, node.name),
        ),
        divider,
        item('deletePrincipal', 'Delete', () => actions.deletePrincipal(node)),
      ];
    case ExplorerNodeKind.databaseRolesFolder:
      return [
        item(
          'newDatabaseRole',
          'New Database Role…',
          () => actions.roleDialog(node.database, null),
        ),
        divider,
        refresh,
      ];
    case ExplorerNodeKind.databaseRole:
      return [
        item(
          'properties',
          'Properties',
          () => actions.roleDialog(node.database, node.name),
        ),
        if (!fixed) ...[
          divider,
          item(
            'deletePrincipal',
            'Delete',
            () => actions.deletePrincipal(node),
          ),
        ],
      ];

    // ---- agent
    case ExplorerNodeKind.agent:
      return [
        item('newJob', 'New Job…', () => jobs.properties(null)),
        item(
          'jobActivityMonitor',
          'View Job Activity',
          () => actions.jobActivityMonitor(),
        ),
        divider,
        refresh,
      ];
    case ExplorerNodeKind.jobsFolder:
      return [
        item('newJob', 'New Job…', () => jobs.properties(null)),
        divider,
        refresh,
      ];
    case ExplorerNodeKind.job:
      final name = node.name!;
      final running = node.detail == 'running';
      final disabled = node.detail == 'disabled';
      return [
        item(
          'startJob',
          'Start Job at Step…',
          running ? null : () => jobs.start(name),
        ),
        item('stopJob', 'Stop Job', running ? () => jobs.stop(name) : null),
        item(
          disabled ? 'enableJob' : 'disableJob',
          disabled ? 'Enable' : 'Disable',
          () => jobs.setEnabled(name, disabled),
        ),
        item('jobHistory', 'View History', () => jobs.history(name)),
        divider,
        item('properties', 'Properties', () => jobs.properties(name)),
        item('deleteJob', 'Delete', () => jobs.delete(name)),
      ];
    case ExplorerNodeKind.jobActivityMonitor:
      return [
        item(
          'jobActivityMonitor',
          'View Job Activity',
          () => actions.jobActivityMonitor(),
        ),
      ];

    // ---- extended events
    case ExplorerNodeKind.xeSessionsFolder:
      return [
        item('newXeSession', 'New Session…', () => actions.newXeSession()),
        divider,
        refresh,
      ];
    case ExplorerNodeKind.xeSession:
      final name = node.name!;
      final running = node.detail == 'running';
      return [
        if (running)
          item('stopXeSession', 'Stop Session', () => xe.stop(name))
        else
          item('startXeSession', 'Start Session', () => xe.start(name)),
        item(
          'watchLiveData',
          'Watch Live Data',
          running ? () => actions.watchLiveData(name) : null,
        ),
        divider,
        item('deleteXeSession', 'Delete', () => xe.delete(name)),
      ];

    // ---- query store
    case ExplorerNodeKind.queryStoreFolder:
      return [
        item(
          'queryStoreProperties',
          'Properties',
          () => actions.queryStoreProperties(node.database!),
        ),
        divider,
        refresh,
      ];
    case ExplorerNodeKind.queryStoreReport:
      return [
        item('openReport', 'View Report', () => actions.openDefault(node)),
      ];

    case ExplorerNodeKind.message:
      return const [];
    default:
      if (object != null) return [scriptAs!, divider, delete!];
      return node.kind.isExpandable ? [refresh] : const [];
  }
}

/// What a tap on a non-expandable node opens (Query Store reports, Job
/// Activity Monitor), or null.
VoidCallback? explorerDefaultAction(
  BuildContext context,
  WidgetRef ref,
  ConnectedServer server,
  ExplorerNode node, {
  VoidCallback? onCommandRun,
}) {
  final actions = ExplorerActions(context, ref, server, onCommandRun);
  return switch (node.kind) {
    ExplorerNodeKind.queryStoreReport ||
    ExplorerNodeKind.jobActivityMonitor => () => actions.openDefault(node),
    _ => null,
  };
}

/// The commands behind the Object Explorer context menu.
class ExplorerActions {
  ExplorerActions(this.context, this.ref, this.server, this.onCommandRun);

  final BuildContext context;
  final WidgetRef ref;
  final ConnectedServer server;
  final VoidCallback? onCommandRun;

  WorkspaceNotifier get _workspace => ref.read(workspaceProvider.notifier);

  Future<DatabaseSession> _session(String database) =>
      server.databaseSession(ref.read(sessionFactoryProvider), database);

  void _snack(String text) {
    if (!context.mounted) return;
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _guard(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      _snack(describeError(e));
    }
  }

  void newQuery(ExplorerNode node) {
    _workspace.newQuery(server, database: node.database);
    onCommandRun?.call();
  }

  Future<void> selectTop(ExplorerNode node) => _guard(() async {
    final script = await ExplorerScripts(server.explorerSession)
        .selectTopRows(node);
    _workspace.newQuery(
      server,
      database: node.database,
      text: script,
      execute: true,
    );
    onCommandRun?.call();
  });

  void editTop(ExplorerNode node) {
    _workspace.editTopRows(
      server,
      database: node.database!,
      schema: node.schema!,
      name: node.name!,
    );
    onCommandRun?.call();
  }

  void design(ExplorerNode node) {
    _workspace.designTable(
      server,
      database: node.database!,
      schema: node.schema,
      name: node.name,
    );
    onCommandRun?.call();
  }

  void newTable(ExplorerNode node) {
    _workspace.designTable(server, database: node.database!);
    onCommandRun?.call();
  }

  Future<void> refresh(ExplorerNode node) async {
    await server.explorer.refresh(node);
    if (node.kind == ExplorerNodeKind.server ||
        node.kind == ExplorerNodeKind.databasesFolder) {
      ref.invalidate(databaseNamesProvider(server.id));
    }
  }

  Future<void> register() =>
      showRegisterServerDialog(context, ref, profile: server.profile);

  Future<void> disconnect() => _workspace.disconnect(server.id);

  /// "Script X as … To …".
  Future<void> scriptAs(
    ExplorerNode node,
    ObjectRef object,
    ScriptAction action,
    ScriptDestination destination,
  ) => _guard(() async {
    final db = node.database!;
    final session = await _session(db);
    final script = await ref
        .read(scriptingServiceProvider)
        .scriptObject(
          session,
          object,
          action,
          options: ScriptOptions(useDatabase: db),
        );
    switch (destination) {
      case ScriptDestination.newQuery:
        _workspace.newQuery(server, database: db, text: script);
        onCommandRun?.call();
      case ScriptDestination.file:
        final files = ref.read(fileServiceProvider);
        final path = await files.pickSavePath('${object.name}.sql', [
          FileTypeFilter.sql,
        ]);
        if (path == null) return;
        await files.writeText(path, script);
        _snack('Script saved to ${baseName(path)}.');
      case ScriptDestination.clipboard:
        await Clipboard.setData(ClipboardData(text: script));
        _snack('Script copied to the clipboard.');
    }
  });

  /// "Delete": shows the DROP script, runs it after confirmation and
  /// refreshes the parent folder.
  Future<void> delete(ExplorerNode node, ObjectRef object) => _guard(() async {
    final db = node.database!;
    final session = await _session(db);
    final script = await ref
        .read(scriptingServiceProvider)
        .scriptObject(
          session,
          object,
          ScriptAction.drop,
          options: const ScriptOptions(header: false),
        );
    if (!context.mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        key: const Key('oe.deleteDialog'),
        title: const Text('Delete Object'),
        content: SizedBox(
          width: dialogWidth(context, 520),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Delete ${node.label} from $db? This cannot be undone.'),
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                child: SelectableText(
                  script.trim(),
                  key: const Key('oe.deleteScript'),
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('oe.confirmDelete'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    for (final batch in splitBatches(script)) {
      await session.query(batch.text);
    }
    final parent = server.explorer.parentOf(node);
    if (parent != null) await server.explorer.refresh(parent);
    _snack('${node.label} was deleted.');
  });

  /// "Rename" for tables and columns (sp_rename).
  Future<void> rename(ExplorerNode node) => _guard(() async {
    final isColumn = node.kind == ExplorerNodeKind.column;
    final parent = server.explorer.parentOf(node);
    final tableName = isColumn ? parent?.name : node.name;
    if (tableName == null) return;
    final newName = await _askName(
      isColumn ? 'Rename Column' : 'Rename Table',
      node.name!,
    );
    if (newName == null || newName == node.name) return;
    final objectName = isColumn
        ? '${quoteIdentifier(node.schema!)}.${quoteIdentifier(tableName)}'
              '.${quoteIdentifier(node.name!)}'
        : '${quoteIdentifier(node.schema!)}.${quoteIdentifier(node.name!)}';
    final session = await _session(node.database!);
    await session.query(
      isColumn
          ? "EXEC sp_rename @objname = @o, @newname = @n, @objtype = N'COLUMN';"
          : 'EXEC sp_rename @objname = @o, @newname = @n;',
      parameters: {'o': objectName, 'n': newName},
    );
    if (parent != null) await server.explorer.refresh(parent);
  });

  Future<String?> _askName(String title, String current) => showTextPrompt(
    context,
    title: title,
    label: 'New name',
    initial: current,
    okLabel: 'Rename',
    note:
        'Caution: Changing any part of an object name could break scripts '
        'and stored procedures.',
    dialogKey: const Key('oe.renameDialog'),
    fieldKey: const Key('oe.renameField'),
    okKey: const Key('oe.renameOk'),
  );

  Future<void> generateScripts(ExplorerNode node) async {
    await showGenerateScriptsWizard(context, ref, server, node.database!);
  }

  // ------------------------------------------------------------- admin

  Future<void> _adminGuard(Future<void> Function() action) => _guard(action);

  void activityMonitor() {
    openActivityMonitor(ref, server);
    onCommandRun?.call();
  }

  Future<void> backup(ExplorerNode node) =>
      _adminGuard(() => showBackupDialog(context, ref, server, node.database!));

  Future<void> restore(String? database) => _adminGuard(
    () => showRestoreDialog(context, ref, server, database: database),
  );

  Future<void> loginDialog(String? name) =>
      _adminGuard(() => showLoginDialog(context, ref, server, loginName: name));

  Future<void> userDialog(String database, String? name) => _adminGuard(
    () => showUserDialog(context, ref, server, database, userName: name),
  );

  Future<void> roleDialog(String? database, String? name) => _adminGuard(
    () => showRoleDialog(
      context,
      ref,
      server,
      database: database,
      roleName: name,
    ),
  );

  /// Delete for logins, users and roles: shows the DROP script first.
  Future<void> deletePrincipal(ExplorerNode node) => _adminGuard(() async {
    final admin = ref.read(adminServiceProvider);
    final name = node.name!;
    final (script, db, what) = switch (node.kind) {
      ExplorerNodeKind.login => (
        admin.dropLoginScript(name),
        'master',
        'login',
      ),
      ExplorerNodeKind.serverRole => (
        admin.dropRoleScript(name, server: true),
        'master',
        'server role',
      ),
      ExplorerNodeKind.user => (
        admin.dropUserScript(name),
        node.database!,
        'user',
      ),
      _ => (admin.dropRoleScript(name), node.database!, 'database role'),
    };
    final ok = await confirmScript(
      context,
      title: 'Delete Object',
      message:
          'Delete the $what $name${node.database == null ? '' : ' from ${node.database}'}? '
          'This cannot be undone.',
      script: script,
      okLabel: 'Delete',
      destructive: true,
    );
    if (!ok) return;
    await runAdminScript(await _session(db), script);
    final parent = server.explorer.parentOf(node);
    if (parent != null) await server.explorer.refresh(parent);
    _snack('${node.label} was deleted.');
  });

  void jobActivityMonitor() {
    openJobActivityMonitor(ref, server);
    onCommandRun?.call();
  }

  Future<void> newXeSession() =>
      _adminGuard(() => showNewXeSessionDialog(context, ref, server));

  void watchLiveData(String sessionName) {
    openXeLiveData(ref, server, sessionName);
    onCommandRun?.call();
  }

  Future<void> queryStoreProperties(String database) => _adminGuard(
    () => showQueryStoreProperties(context, ref, server, database),
  );

  /// Opens a report/monitor leaf.
  void openDefault(ExplorerNode node) {
    switch (node.kind) {
      case ExplorerNodeKind.queryStoreReport:
        openQueryStoreReport(
          ref,
          server,
          node.database!,
          node.detail == 'regressed'
              ? QueryStoreReportKind.regressed
              : QueryStoreReportKind.top,
        );
      case ExplorerNodeKind.jobActivityMonitor:
        openJobActivityMonitor(ref, server);
      default:
        return;
    }
    onCommandRun?.call();
  }
}
