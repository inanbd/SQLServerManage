import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_admin/sqlserver_admin.dart';

import '../data/database_session.dart';
import '../data/providers.dart';
import '../workspace/connected_server.dart';
import '../workspace/workspace.dart';
import 'admin_dialog.dart';
import 'admin_service.dart';

/// Joins a server-side folder and file name with the server's separator.
String serverPath(String folder, String file) {
  final sep = folder.contains('\\') ? '\\' : '/';
  return folder.endsWith(sep) ? '$folder$file' : '$folder$sep$file';
}

/// State of the Back Up Database dialog.
class BackupController extends ChangeNotifier {
  BackupController({
    required this.admin,
    required this.database,
    required this.capabilities,
    this.databases = const [],
  }) {
    final folder = capabilities.defaultBackupPath;
    if (!urlOnly && folder != null) {
      destinations = [serverPath(folder, '$database.bak')];
    }
    name = '$database-Full Database Backup';
  }

  final AdminService admin;
  final ServerCapabilities capabilities;
  final List<String> databases;

  String database;
  BackupType type = BackupType.full;
  bool copyOnly = false;
  List<String> destinations = [];
  bool overwrite = false;

  /// `null`: server default.
  bool? compression;
  bool checksum = true;
  bool verify = false;
  String name = '';
  String description = '';
  int? expireDays;
  List<BackupSetInfo> history = const [];
  String? historyError;

  /// Managed Instance only backs up to URL.
  bool get urlOnly => capabilities.isManagedInstance;

  void update(void Function() change) {
    change();
    notifyListeners();
  }

  void setType(BackupType t) => update(() {
    type = t;
    final label = switch (t) {
      BackupType.full => 'Full Database Backup',
      BackupType.differential => 'Differential Database Backup',
      BackupType.log => 'Transaction Log Backup',
    };
    name = '$database-$label';
    final folder = capabilities.defaultBackupPath;
    if (!urlOnly && folder != null && destinations.length == 1) {
      final ext = t == BackupType.log ? 'trn' : 'bak';
      destinations = [serverPath(folder, '$database.$ext')];
    }
  });

  void addDestination(String path) => update(() {
    final p = path.trim();
    if (p.isNotEmpty && !destinations.contains(p)) {
      destinations = [...destinations, p];
    }
  });

  void removeDestination(int index) =>
      update(() => destinations = [...destinations]..removeAt(index));

  BackupOptions get options => BackupOptions(
    database: database,
    destinations: destinations,
    type: type,
    copyOnly: copyOnly,
    compression: compression,
    checksum: checksum,
    verify: verify,
    overwrite: overwrite,
    name: name.trim().isEmpty ? null : name.trim(),
    description: description.trim().isEmpty ? null : description.trim(),
    expireDays: expireDays,
  );

  String? validate() {
    if (destinations.isEmpty) return 'Add at least one backup destination.';
    if (urlOnly && destinations.any((d) => !d.startsWith('https://'))) {
      return 'Azure SQL Managed Instance only backs up to URL '
          '(https://...).';
    }
    return null;
  }

  String script() => admin.backupScript(options);

  Future<void> loadHistory(DatabaseSession session) async {
    try {
      history = await admin.backupHistory(session, database, limit: 20);
      historyError = null;
    } catch (e) {
      historyError = describeError(e);
    }
    notifyListeners();
  }

  /// Runs [script] on [session] with progress; returns the completion text.
  Future<String> run(
    DatabaseSession session,
    String script,
    AdminRunContext context,
  ) async {
    context.onCancel(() => session.cancel());
    context.progress.value = 0;
    final info = await runWithProgress(
      session,
      script,
      parse: admin.parseProgress,
      onProgress: (p) => context.progress.value = p / 100,
    );
    final detail = info.isEmpty ? '' : '\n${info.last.message}';
    return "The backup of database '$database' completed successfully.$detail";
  }
}

/// Database → Tasks → Back Up…
Future<void> showBackupDialog(
  BuildContext context,
  WidgetRef ref,
  ConnectedServer server,
  String database,
) async {
  final admin = ref.read(adminServiceProvider);
  final factory = ref.read(sessionFactoryProvider);
  final caps = await ref.read(serverCapabilitiesProvider(server.id).future);
  final databases = await ref.read(databaseNamesProvider(server.id).future);
  final controller = BackupController(
    admin: admin,
    database: database,
    capabilities: caps,
    databases: databases.where((d) => d != 'tempdb').toList(),
  );
  final master = await server.databaseSession(factory, 'master');
  unawaited(controller.loadHistory(master));
  if (!context.mounted) return;
  final result = await showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (context) => AdminDialog(
      key: const Key('backup.dialog'),
      title: 'Back Up Database - $database',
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
          (context) => _BackupGeneral(controller),
          icon: Icons.tune,
        ),
        AdminPage(
          'Media Options',
          (context) => _BackupMedia(controller),
          icon: Icons.album_outlined,
        ),
        AdminPage(
          'Backup Options',
          (context) => _BackupOptionsPage(controller),
          icon: Icons.settings_outlined,
        ),
        AdminPage(
          'History',
          (context) => _BackupHistory(controller),
          icon: Icons.history,
        ),
      ],
    ),
  );
  controller.dispose();
  if (result != null && result.isNotEmpty && context.mounted) {
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(result.split('\n').first)));
  }
}

class _BackupGeneral extends StatefulWidget {
  const _BackupGeneral(this.c);
  final BackupController c;

  @override
  State<_BackupGeneral> createState() => _BackupGeneralState();
}

class _BackupGeneralState extends State<_BackupGeneral> {
  String _newPath = '';

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    return ListView(
      children: [
        FormRow(
          label: 'Database',
          child: DropdownButton<String>(
            key: const Key('backup.database'),
            isExpanded: true,
            value: c.databases.contains(c.database) ? c.database : null,
            hint: Text(c.database),
            items: [
              for (final d in c.databases)
                DropdownMenuItem(value: d, child: Text(d)),
            ],
            onChanged: (d) => c.update(() => c.database = d!),
          ),
        ),
        FormRow(
          label: 'Backup type',
          child: SegmentedButton<BackupType>(
            key: const Key('backup.type'),
            segments: const [
              ButtonSegment(value: BackupType.full, label: Text('Full')),
              ButtonSegment(
                value: BackupType.differential,
                label: Text('Differential'),
              ),
              ButtonSegment(value: BackupType.log, label: Text('Log')),
            ],
            selected: {c.type},
            onSelectionChanged: (s) => c.setType(s.first),
          ),
        ),
        CheckboxListTile(
          key: const Key('backup.copyOnly'),
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('Copy-only backup'),
          value: c.copyOnly,
          onChanged: (v) => c.update(() => c.copyOnly = v ?? false),
        ),
        const SizedBox(height: 8),
        Text(
          c.urlOnly ? 'Back up to URL' : 'Back up to disk',
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 4),
        for (var i = 0; i < c.destinations.length; i++)
          ListTile(
            key: Key('backup.destination.$i'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.save_alt, size: 18),
            title: Text(c.destinations[i]),
            trailing: IconButton(
              key: Key('backup.removeDestination.$i'),
              tooltip: 'Remove',
              icon: const Icon(Icons.close, size: 18),
              onPressed: () => c.removeDestination(i),
            ),
          ),
        Row(
          children: [
            Expanded(
              child: AdminTextField(
                key: const Key('backup.newDestination'),
                value: _newPath,
                hint: c.urlOnly
                    ? 'https://account.blob.core.windows.net/container/db.bak'
                    : 'Server-side path, e.g. /var/opt/mssql/backup/db.bak',
                onChanged: (v) => _newPath = v,
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton(
              key: const Key('backup.addDestination'),
              onPressed: () {
                c.addDestination(_newPath);
                setState(() => _newPath = '');
              },
              child: const Text('Add'),
            ),
          ],
        ),
      ],
    );
  }
}

class _BackupMedia extends StatelessWidget {
  const _BackupMedia(this.c);
  final BackupController c;

  @override
  Widget build(BuildContext context) {
    return ListView(
      children: [
        RadioGroup<bool>(
          groupValue: c.overwrite,
          onChanged: (v) => c.update(() => c.overwrite = v ?? false),
          child: const Column(
            children: [
              RadioListTile<bool>(
                key: Key('backup.append'),
                dense: true,
                value: false,
                title: Text('Append to the existing backup set'),
              ),
              RadioListTile<bool>(
                key: Key('backup.overwrite'),
                dense: true,
                value: true,
                title: Text('Overwrite all existing backup sets'),
              ),
            ],
          ),
        ),
        const Divider(),
        CheckboxListTile(
          key: const Key('backup.verify'),
          dense: true,
          title: const Text('Verify backup when finished'),
          value: c.verify,
          onChanged: (v) => c.update(() => c.verify = v ?? false),
        ),
        CheckboxListTile(
          key: const Key('backup.checksum'),
          dense: true,
          title: const Text('Perform checksum before writing to media'),
          value: c.checksum,
          onChanged: (v) => c.update(() => c.checksum = v ?? false),
        ),
      ],
    );
  }
}

class _BackupOptionsPage extends StatelessWidget {
  const _BackupOptionsPage(this.c);
  final BackupController c;

  @override
  Widget build(BuildContext context) {
    return ListView(
      children: [
        FormRow(
          label: 'Name',
          child: AdminTextField(
            key: const Key('backup.name'),
            value: c.name,
            onChanged: (v) => c.name = v,
          ),
        ),
        FormRow(
          label: 'Description',
          child: AdminTextField(
            key: const Key('backup.description'),
            value: c.description,
            onChanged: (v) => c.description = v,
          ),
        ),
        FormRow(
          label: 'Expires after (days)',
          child: AdminTextField(
            key: const Key('backup.expireDays'),
            value: c.expireDays?.toString() ?? '',
            hint: 'Never',
            onChanged: (v) => c.expireDays = int.tryParse(v.trim()),
          ),
        ),
        FormRow(
          label: 'Compression',
          child: DropdownButton<bool?>(
            key: const Key('backup.compression'),
            isExpanded: true,
            value: c.compression,
            items: const [
              DropdownMenuItem(
                value: null,
                child: Text('Use the default server setting'),
              ),
              DropdownMenuItem(value: true, child: Text('Compress backup')),
              DropdownMenuItem(
                value: false,
                child: Text('Do not compress backup'),
              ),
            ],
            onChanged: (v) => c.update(() => c.compression = v),
          ),
        ),
      ],
    );
  }
}

class _BackupHistory extends StatelessWidget {
  const _BackupHistory(this.c);
  final BackupController c;

  @override
  Widget build(BuildContext context) {
    if (c.historyError != null) return Text(c.historyError!);
    return SimpleGrid(
      key: const Key('backup.history'),
      columns: const ['Finished', 'Type', 'Size', 'Copy-only', 'Path'],
      flex: const [3, 2, 2, 2, 5],
      emptyText: 'No backups recorded for this database.',
      rows: [
        for (final b in c.history)
          [
            formatDateTime(b.finish),
            b.type.name,
            formatBytes(b.compressedSizeBytes ?? b.sizeBytes),
            b.isCopyOnly ? 'yes' : '',
            b.paths.join(', '),
          ],
      ],
    );
  }
}
