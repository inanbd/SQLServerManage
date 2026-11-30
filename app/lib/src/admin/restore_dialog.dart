import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_admin/sqlserver_admin.dart';

import '../data/database_session.dart';
import '../data/providers.dart';
import '../object_explorer/explorer_node.dart';
import '../workspace/connected_server.dart';
import '../workspace/workspace.dart';
import 'admin_dialog.dart';
import 'admin_service.dart';

enum RestoreSource { database, device }

/// State of the Restore Database dialog.
class RestoreController extends ChangeNotifier {
  RestoreController({
    required this.admin,
    required this.capabilities,
    String? sourceDatabase,
    this.databases = const [],
  }) : sourceDatabase = sourceDatabase,
       target = sourceDatabase ?? '';

  final AdminService admin;
  final ServerCapabilities capabilities;

  /// Databases on the server (restore sources and existing targets).
  final List<String> databases;

  RestoreSource source = RestoreSource.database;
  String? sourceDatabase;
  final List<String> devicePaths = [];
  final Map<String, List<BackupHeader>> headers = {};
  String target;
  DateTime? pointInTime;

  /// The chain proposed by the package.
  RestorePlan? plan;

  /// Which steps of [plan] to restore.
  List<bool> include = const [];
  List<BackupFileInfo> files = const [];
  Map<String, String> relocate = {};
  bool relocateAll = true;
  late String dataPath = capabilities.defaultDataPath ?? '';
  late String logPath = capabilities.defaultLogPath ?? dataPath;

  bool replace = false;
  RecoveryState recovery = RecoveryState.recovery;
  bool closeExistingConnections = false;

  bool loading = false;
  String? error;

  void update(void Function() change) {
    change();
    notifyListeners();
  }

  /// (Re)builds the plan for the current source, target and point in
  /// time, then reads the file list of the full backup.
  Future<void> loadPlan(DatabaseSession session) async {
    update(() {
      loading = true;
      error = null;
    });
    try {
      RestorePlan? next;
      if (source == RestoreSource.database) {
        final db = sourceDatabase;
        if (db != null) {
          next = await admin.planRestoreFromHistory(
            session,
            db,
            targetDatabase: target.isEmpty ? db : target,
            pointInTime: pointInTime,
          );
        }
      } else if (headers.isNotEmpty) {
        if (target.isEmpty) {
          target = headers.values
              .expand((h) => h)
              .map((h) => h.databaseName)
              .firstWhere((_) => true, orElse: () => '');
        }
        next = admin.planRestoreFromHeaders(
          target,
          headers,
          pointInTime: pointInTime,
        );
      }
      plan = next;
      include = [for (final _ in next?.steps ?? const []) true];
      files = const [];
      final full = next?.steps.isEmpty ?? true ? null : next!.steps.first;
      if (full != null && full.paths.isNotEmpty) {
        files = await admin.readBackupFileList(
          session,
          full.paths.first,
          position: full.position,
        );
      }
      _relocate();
    } catch (e) {
      error = describeError(e);
      plan = null;
      include = const [];
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  void _relocate() {
    if (!relocateAll || files.isEmpty || target.isEmpty) return;
    if (dataPath.isEmpty) return;
    relocate = admin.relocateFiles(files, target, dataPath, logPath);
  }

  /// Reads the backup sets in [path] (device source).
  Future<void> addDevice(DatabaseSession session, String path) async {
    final p = path.trim();
    if (p.isEmpty) return;
    update(() {
      loading = true;
      error = null;
    });
    try {
      headers[p] = await admin.readBackupHeaders(session, p);
      if (!devicePaths.contains(p)) devicePaths.add(p);
    } catch (e) {
      error = describeError(e);
    } finally {
      loading = false;
      notifyListeners();
    }
    if (error == null) await loadPlan(session);
  }

  void removeDevice(int index) => update(() {
    final p = devicePaths.removeAt(index);
    headers.remove(p);
  });

  void setTarget(String value) => update(() {
    target = value.trim();
    _relocate();
  });

  void setRelocateAll(bool value) => update(() {
    relocateAll = value;
    if (value) _relocate();
  });

  void setFolders({String? data, String? log}) => update(() {
    if (data != null) dataPath = data;
    if (log != null) logPath = log;
    _relocate();
  });

  void setFilePath(String logicalName, String physical) => update(() {
    relocateAll = false;
    relocate = {...relocate, logicalName: physical};
  });

  /// Checking a step includes everything before it; unchecking a step
  /// drops everything after it (the chain must stay unbroken).
  void toggleStep(int index, bool value) => update(() {
    final next = [...include];
    if (value) {
      for (var i = 0; i <= index; i++) {
        next[i] = true;
      }
    } else {
      for (var i = index; i < next.length; i++) {
        next[i] = false;
      }
    }
    include = next;
  });

  List<RestoreStep> get selectedSteps => [
    for (var i = 0; i < (plan?.steps.length ?? 0); i++)
      if (include[i]) plan!.steps[i],
  ];

  RestorePlan? get effectivePlan {
    final p = plan;
    if (p == null) return null;
    return RestorePlan(
      targetDatabase: target,
      steps: selectedSteps,
      relocate: relocate,
      replace: replace,
      recovery: recovery,
      stopAt: pointInTime,
      closeExistingConnections: closeExistingConnections,
      keepReplication: p.keepReplication,
      statsPercent: p.statsPercent,
    );
  }

  String? validate() {
    if (target.isEmpty) return 'Enter the destination database name.';
    final p = effectivePlan;
    if (p == null || p.steps.isEmpty) {
      return 'Select the backup sets to restore.';
    }
    if (p.steps.first.type != BackupType.full) {
      return 'The restore must start with a full database backup.';
    }
    return null;
  }

  String script() => admin.restoreScript(effectivePlan!);

  Future<String> run(
    DatabaseSession session,
    String script,
    AdminRunContext context,
  ) async {
    context.onCancel(() => session.cancel());
    context.progress.value = 0;
    await runWithProgress(
      session,
      script,
      parse: admin.parseProgress,
      onProgress: (p) => context.progress.value = p / 100,
    );
    return "Database '$target' restored successfully.";
  }
}

/// Databases → Restore Database… / Database → Tasks → Restore…
Future<void> showRestoreDialog(
  BuildContext context,
  WidgetRef ref,
  ConnectedServer server, {
  String? database,
}) async {
  final admin = ref.read(adminServiceProvider);
  final factory = ref.read(sessionFactoryProvider);
  final caps = await ref.read(serverCapabilitiesProvider(server.id).future);
  final databases = await ref.read(databaseNamesProvider(server.id).future);
  final controller = RestoreController(
    admin: admin,
    capabilities: caps,
    sourceDatabase: database,
    databases: databases,
  );
  final master = await server.databaseSession(factory, 'master');
  if (database != null) await controller.loadPlan(master);
  if (!context.mounted) return;
  final result = await showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (context) => AdminDialog(
      key: const Key('restore.dialog'),
      title: 'Restore Database',
      listenable: controller,
      validate: controller.validate,
      buildScript: () async => controller.script(),
      onScriptToQuery: (script) => ref
          .read(workspaceProvider.notifier)
          .newQuery(server, database: 'master', text: script),
      execute: (script, run) async {
        final session = await factory.open(
          server.options.copyWith(database: 'master'),
        );
        try {
          return await controller.run(session, script, run);
        } finally {
          await session.close();
        }
      },
      pages: [
        AdminPage(
          'General',
          (context) => _RestoreGeneral(controller, master),
          icon: Icons.tune,
        ),
        AdminPage(
          'Files',
          (context) => _RestoreFiles(controller),
          icon: Icons.folder_outlined,
        ),
        AdminPage(
          'Options',
          (context) => _RestoreOptions(controller),
          icon: Icons.settings_outlined,
        ),
      ],
    ),
  );
  controller.dispose();
  if (result != null && result.isNotEmpty) {
    ref.invalidate(databaseNamesProvider(server.id));
    await server.explorer.refreshWhere(
      (n) => n.kind == ExplorerNodeKind.databasesFolder,
    );
    if (context.mounted) {
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(result)));
    }
  }
}

class _RestoreGeneral extends StatefulWidget {
  const _RestoreGeneral(this.c, this.session);
  final RestoreController c;
  final DatabaseSession session;

  @override
  State<_RestoreGeneral> createState() => _RestoreGeneralState();
}

class _RestoreGeneralState extends State<_RestoreGeneral> {
  String _device = '';
  late String _pointText = widget.c.pointInTime == null
      ? ''
      : formatDateTime(widget.c.pointInTime);

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final steps = c.plan?.steps ?? const <RestoreStep>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Source', style: Theme.of(context).textTheme.titleSmall),
        RadioGroup<RestoreSource>(
          groupValue: c.source,
          onChanged: (v) {
            c.update(() => c.source = v!);
            c.loadPlan(widget.session);
          },
          child: const Row(
            children: [
              Expanded(
                child: RadioListTile<RestoreSource>(
                  key: Key('restore.source.database'),
                  dense: true,
                  value: RestoreSource.database,
                  title: Text('Database'),
                ),
              ),
              Expanded(
                child: RadioListTile<RestoreSource>(
                  key: Key('restore.source.device'),
                  dense: true,
                  value: RestoreSource.device,
                  title: Text('Device'),
                ),
              ),
            ],
          ),
        ),
        if (c.source == RestoreSource.database)
          FormRow(
            label: 'Database',
            child: DropdownButton<String>(
              key: const Key('restore.sourceDatabase'),
              isExpanded: true,
              value: c.databases.contains(c.sourceDatabase)
                  ? c.sourceDatabase
                  : null,
              items: [
                for (final d in c.databases)
                  DropdownMenuItem(value: d, child: Text(d)),
              ],
              onChanged: (d) {
                c.update(() {
                  c.sourceDatabase = d;
                  c.target = d ?? '';
                });
                c.loadPlan(widget.session);
              },
            ),
          )
        else ...[
          for (var i = 0; i < c.devicePaths.length; i++)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.album_outlined, size: 18),
              title: Text(c.devicePaths[i]),
              trailing: IconButton(
                icon: const Icon(Icons.close, size: 18),
                onPressed: () {
                  c.removeDevice(i);
                  c.loadPlan(widget.session);
                },
              ),
            ),
          Row(
            children: [
              Expanded(
                child: AdminTextField(
                  key: const Key('restore.devicePath'),
                  value: _device,
                  hint: 'Server-side backup file, e.g. /var/opt/mssql/backup/db.bak',
                  onChanged: (v) => _device = v,
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                key: const Key('restore.addDevice'),
                onPressed: () {
                  final path = _device;
                  setState(() => _device = '');
                  c.addDevice(widget.session, path);
                },
                child: const Text('Add'),
              ),
            ],
          ),
        ],
        const SizedBox(height: 8),
        Text('Destination', style: Theme.of(context).textTheme.titleSmall),
        FormRow(
          label: 'Database',
          child: AdminTextField(
            key: const Key('restore.target'),
            value: c.target,
            onChanged: c.setTarget,
          ),
        ),
        FormRow(
          label: 'Restore to',
          child: Row(
            children: [
              Expanded(
                child: AdminTextField(
                  key: const Key('restore.pointInTime'),
                  value: _pointText,
                  hint: 'The last backup taken (or yyyy-mm-dd hh:mm:ss)',
                  onChanged: (v) => _pointText = v,
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                key: const Key('restore.applyPointInTime'),
                onPressed: () {
                  final text = _pointText.trim();
                  c.update(
                    () => c.pointInTime = text.isEmpty
                        ? null
                        : DateTime.tryParse(text),
                  );
                  c.loadPlan(widget.session);
                },
                child: const Text('Apply'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Text(
          'Backup sets to restore',
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 4),
        if (c.loading) const LinearProgressIndicator(),
        if (c.error != null)
          Text(
            c.error!,
            key: const Key('restore.planError'),
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        Expanded(
          child: SimpleGrid(
            key: const Key('restore.steps'),
            columns: const ['Type', 'Finished', 'Position', 'Path'],
            flex: const [2, 3, 1, 5],
            emptyText: 'No backup sets found.',
            leading: (i) => Checkbox(
              key: Key('restore.step.$i'),
              value: c.include[i],
              onChanged: (v) => c.toggleStep(i, v ?? false),
            ),
            rows: [
              for (final s in steps)
                [
                  switch (s.type) {
                    BackupType.full => 'Full',
                    BackupType.differential => 'Differential',
                    BackupType.log => 'Transaction Log',
                  },
                  formatDateTime(s.finish),
                  '${s.position}',
                  s.paths.join(', '),
                ],
            ],
          ),
        ),
      ],
    );
  }
}

class _RestoreFiles extends StatelessWidget {
  const _RestoreFiles(this.c);
  final RestoreController c;

  @override
  Widget build(BuildContext context) {
    return ListView(
      children: [
        CheckboxListTile(
          key: const Key('restore.relocateAll'),
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('Relocate all files to folder'),
          value: c.relocateAll,
          onChanged: (v) => c.setRelocateAll(v ?? false),
        ),
        FormRow(
          label: 'Data file folder',
          child: AdminTextField(
            key: const Key('restore.dataFolder'),
            value: c.dataPath,
            enabled: c.relocateAll,
            onChanged: (v) => c.setFolders(data: v),
          ),
        ),
        FormRow(
          label: 'Log file folder',
          child: AdminTextField(
            key: const Key('restore.logFolder'),
            value: c.logPath,
            enabled: c.relocateAll,
            onChanged: (v) => c.setFolders(log: v),
          ),
        ),
        const SizedBox(height: 8),
        if (c.files.isEmpty)
          const Text('Select a full backup to see its files.')
        else
          for (final f in c.files)
            FormRow(
              label: '${f.logicalName} (${f.isLog ? 'log' : 'data'})',
              child: AdminTextField(
                key: Key('restore.file.${f.logicalName}'),
                value: c.relocate[f.logicalName] ?? f.physicalName,
                onChanged: (v) => c.setFilePath(f.logicalName, v),
              ),
            ),
      ],
    );
  }
}

class _RestoreOptions extends StatelessWidget {
  const _RestoreOptions(this.c);
  final RestoreController c;

  @override
  Widget build(BuildContext context) {
    return ListView(
      children: [
        CheckboxListTile(
          key: const Key('restore.replace'),
          dense: true,
          title: const Text('Overwrite the existing database (WITH REPLACE)'),
          value: c.replace,
          onChanged: (v) => c.update(() => c.replace = v ?? false),
        ),
        CheckboxListTile(
          key: const Key('restore.closeConnections'),
          dense: true,
          title: const Text(
            'Close existing connections to destination database',
          ),
          value: c.closeExistingConnections,
          onChanged: (v) =>
              c.update(() => c.closeExistingConnections = v ?? false),
        ),
        const Divider(),
        RadioGroup<RecoveryState>(
          groupValue: c.recovery,
          onChanged: (v) => c.update(() => c.recovery = v!),
          child: const Column(
            children: [
              RadioListTile<RecoveryState>(
                key: Key('restore.recovery'),
                dense: true,
                value: RecoveryState.recovery,
                title: Text('RESTORE WITH RECOVERY'),
                subtitle: Text('Leave the database ready to use.'),
              ),
              RadioListTile<RecoveryState>(
                key: Key('restore.noRecovery'),
                dense: true,
                value: RecoveryState.noRecovery,
                title: Text('RESTORE WITH NORECOVERY'),
                subtitle: Text(
                  'Leave the database non-operational so more logs can be '
                  'restored.',
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
