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

String _securableKey(Securable s) =>
    '${s.kind.name}:${s.schema ?? ''}:${s.name ?? ''}';

/// Explicit permissions of one principal, edited like SSMS's
/// "Securables" page: Grant / With Grant / Deny per permission.
class PermissionsModel extends ChangeNotifier {
  PermissionsModel({
    required this.admin,
    required this.grantee,
    this.serverLevel = false,
  });

  final AdminService admin;
  final String grantee;

  /// Server permissions of a login (otherwise database permissions).
  final bool serverLevel;

  final List<Securable> securables = [];
  int? selected;
  final Map<String, PermissionState?> _original = {};
  final Map<String, PermissionState?> _edited = {};
  String? error;

  String _key(Securable s, String permission) =>
      '${_securableKey(s)}|$permission';

  Future<void> load(DatabaseSession session) async {
    try {
      final list = await admin.listPermissions(
        session,
        grantee,
        serverLevel: serverLevel,
      );
      for (final p in list) {
        if (p.column != null) continue;
        if (serverLevel != (p.securable.kind == SecurableKind.server)) {
          continue;
        }
        _addSecurable(p.securable);
        _original[_key(p.securable, p.permission)] = p.state;
      }
      if (serverLevel && securables.isEmpty) {
        _addSecurable(const Securable.server());
      }
      if (securables.isNotEmpty) selected ??= 0;
    } catch (e) {
      error = describeError(e);
    }
    notifyListeners();
  }

  void _addSecurable(Securable s) {
    if (securables.any((x) => _securableKey(x) == _securableKey(s))) return;
    securables.add(s);
  }

  void addSecurable(Securable s) {
    _addSecurable(s);
    selected = securables.indexWhere(
      (x) => _securableKey(x) == _securableKey(s),
    );
    notifyListeners();
  }

  void select(int index) {
    selected = index;
    notifyListeners();
  }

  List<String> permissionsOf(Securable s) => admin.permissionsFor(s.kind);

  PermissionState? stateOf(Securable s, String permission) {
    final k = _key(s, permission);
    return _edited.containsKey(k) ? _edited[k] : _original[k];
  }

  void set(Securable s, String permission, PermissionState? state) {
    _edited[_key(s, permission)] = state;
    notifyListeners();
  }

  bool get hasChanges =>
      _edited.entries.any((e) => _original[e.key] != e.value);

  /// GRANT/DENY/REVOKE statements for the edits.
  String script() {
    final b = StringBuffer();
    for (final s in securables) {
      for (final permission in permissionsOf(s)) {
        final k = _key(s, permission);
        if (!_edited.containsKey(k)) continue;
        final before = _original[k];
        final after = _edited[k];
        if (before == after) continue;
        if (before != null) {
          b.write(
            admin.permissionScript(
              permissions: [permission],
              securable: s,
              principal: grantee,
              revoke: true,
              cascade: before == PermissionState.grantWithGrantOption,
            ),
          );
        }
        if (after != null) {
          b.write(
            admin.permissionScript(
              permissions: [permission],
              securable: s,
              principal: grantee,
              state: after,
            ),
          );
        }
      }
    }
    return b.toString();
  }
}

/// The "Securables" page of login/user/role dialogs.
class PermissionsPage extends StatefulWidget {
  const PermissionsPage({
    super.key,
    required this.model,
    required this.session,
  });

  final PermissionsModel model;

  /// Session in the principal's database (object/schema picker).
  final DatabaseSession session;

  @override
  State<PermissionsPage> createState() => _PermissionsPageState();
}

class _PermissionsPageState extends State<PermissionsPage> {
  Future<void> _add() async {
    final securable = await showDialog<Securable>(
      context: context,
      builder: (context) => _SecurablePicker(session: widget.session),
    );
    if (securable != null) widget.model.addSecurable(securable);
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.model;
    return ListenableBuilder(
      listenable: m,
      builder: (context, _) {
        final sel = m.selected == null ? null : m.securables[m.selected!];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Securables',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
                if (!m.serverLevel)
                  TextButton.icon(
                    key: const Key('perm.addSecurable'),
                    onPressed: _add,
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('Add…'),
                  ),
              ],
            ),
            if (m.error != null) Text(m.error!),
            SizedBox(
              height: 120,
              child: SimpleGrid(
                key: const Key('perm.securables'),
                columns: const ['Securable', 'Type'],
                flex: const [3, 1],
                emptyText: 'No explicit permissions. Add a securable.',
                selected: m.selected,
                onSelect: m.select,
                rows: [
                  for (final s in m.securables) [s.toString(), s.kind.name],
                ],
              ),
            ),
            const SizedBox(height: 8),
            if (sel != null) ...[
              Text(
                'Permissions for $sel',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              Row(
                children: const [
                  Expanded(flex: 3, child: Text('Permission')),
                  SizedBox(width: 70, child: Text('Grant')),
                  SizedBox(width: 80, child: Text('With Grant')),
                  SizedBox(width: 60, child: Text('Deny')),
                ],
              ),
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      for (final p in m.permissionsOf(sel))
                        _PermissionRow(model: m, securable: sel, permission: p),
                    ],
                  ),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

class _PermissionRow extends StatelessWidget {
  const _PermissionRow({
    required this.model,
    required this.securable,
    required this.permission,
  });

  final PermissionsModel model;
  final Securable securable;
  final String permission;

  @override
  Widget build(BuildContext context) {
    final state = model.stateOf(securable, permission);
    final key = permission.replaceAll(' ', '_');
    return SizedBox(
      height: 32,
      child: Row(
        children: [
          Expanded(flex: 3, child: Text(permission)),
          SizedBox(
            width: 70,
            child: Checkbox(
              key: Key('perm.grant.$key'),
              value:
                  state == PermissionState.grant ||
                  state == PermissionState.grantWithGrantOption,
              onChanged: (v) => model.set(
                securable,
                permission,
                v == true ? PermissionState.grant : null,
              ),
            ),
          ),
          SizedBox(
            width: 80,
            child: Checkbox(
              key: Key('perm.withGrant.$key'),
              value: state == PermissionState.grantWithGrantOption,
              onChanged: (v) => model.set(
                securable,
                permission,
                v == true
                    ? PermissionState.grantWithGrantOption
                    : PermissionState.grant,
              ),
            ),
          ),
          SizedBox(
            width: 60,
            child: Checkbox(
              key: Key('perm.deny.$key'),
              value: state == PermissionState.deny,
              onChanged: (v) => model.set(
                securable,
                permission,
                v == true ? PermissionState.deny : null,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Picks the database, a schema or an object as a securable.
class _SecurablePicker extends StatefulWidget {
  const _SecurablePicker({required this.session});
  final DatabaseSession session;

  @override
  State<_SecurablePicker> createState() => _SecurablePickerState();
}

class _SecurablePickerState extends State<_SecurablePicker> {
  SecurableKind _kind = SecurableKind.object;
  List<(String, String)> _objects = const [];
  List<String> _schemas = const [];
  int? _selected;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await widget.session.query('''
SELECT name FROM sys.schemas
WHERE schema_id = 1 OR (schema_id >= 5 AND schema_id < 16384) ORDER BY name;
SELECT s.name AS schema_name, o.name
FROM sys.objects AS o JOIN sys.schemas AS s ON s.schema_id = o.schema_id
WHERE o.is_ms_shipped = 0 AND o.type IN ('U','V','P','FN','IF','TF','SN','SO')
ORDER BY s.name, o.name;''');
      setState(() {
        _schemas = [
          for (final row in r.resultSets.first.rows) row[0] as String,
        ];
        _objects = [
          if (r.resultSets.length > 1)
            for (final row in r.resultSets[1].rows)
              (row[0] as String, row[1] as String),
        ];
      });
    } catch (e) {
      setState(() => _error = describeError(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = switch (_kind) {
      SecurableKind.schema => [for (final s in _schemas) s],
      SecurableKind.object => [for (final (s, o) in _objects) '$s.$o'],
      _ => const <String>[],
    };
    return AlertDialog(
      key: const Key('perm.picker'),
      title: const Text('Add Securable'),
      content: SizedBox(
        width: 420,
        height: 360,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SegmentedButton<SecurableKind>(
              segments: const [
                ButtonSegment(
                  value: SecurableKind.database,
                  label: Text('Database'),
                ),
                ButtonSegment(
                  value: SecurableKind.schema,
                  label: Text('Schema'),
                ),
                ButtonSegment(
                  value: SecurableKind.object,
                  label: Text('Object'),
                ),
              ],
              selected: {_kind},
              onSelectionChanged: (s) => setState(() {
                _kind = s.first;
                _selected = null;
              }),
            ),
            if (_error != null) Text(_error!),
            const SizedBox(height: 8),
            Expanded(
              child: _kind == SecurableKind.database
                  ? const Text('The current database.')
                  : ListView.builder(
                      itemCount: items.length,
                      itemBuilder: (context, i) => ListTile(
                        key: Key('perm.pick.${items[i]}'),
                        dense: true,
                        selected: i == _selected,
                        title: Text(items[i]),
                        onTap: () => setState(() => _selected = i),
                      ),
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('perm.pickOk'),
          onPressed: _kind != SecurableKind.database && _selected == null
              ? null
              : () => Navigator.pop(context, switch (_kind) {
                  SecurableKind.schema => Securable.schema(
                    _schemas[_selected!],
                  ),
                  SecurableKind.object => Securable.object(
                    _objects[_selected!].$1,
                    _objects[_selected!].$2,
                  ),
                  _ => const Securable.database(),
                }),
          child: const Text('OK'),
        ),
      ],
    );
  }
}

// ------------------------------------------------------------------ logins

LoginKind _loginKindOf(PrincipalType t) => switch (t) {
  PrincipalType.windowsLogin || PrincipalType.windowsGroup => LoginKind.windows,
  PrincipalType.externalUser || PrincipalType.externalGroup => LoginKind.entra,
  _ => LoginKind.sql,
};

/// State of the Login Properties / Login - New dialog.
class LoginController extends ChangeNotifier {
  LoginController({
    required this.admin,
    this.before,
    this.serverRoleNames = const [],
    this.databases = const [],
  }) {
    final b = before;
    if (b != null) {
      name = b.name;
      kind = _loginKindOf(b.type);
      checkPolicy = b.checkPolicy ?? true;
      checkExpiration = b.checkExpiration ?? false;
      defaultDatabase = b.defaultDatabase ?? 'master';
      defaultLanguage = b.defaultLanguage ?? '';
      serverRoles = {...b.serverRoles};
      disabled = b.isDisabled;
    }
  }

  final AdminService admin;
  final LoginInfo? before;
  final List<String> serverRoleNames;
  final List<String> databases;

  bool get isNew => before == null;

  String name = '';
  LoginKind kind = LoginKind.sql;
  String password = '';
  String confirm = '';
  String oldPassword = '';
  bool checkPolicy = true;
  bool checkExpiration = false;
  bool mustChange = false;
  String defaultDatabase = 'master';
  String defaultLanguage = '';
  Set<String> serverRoles = {};
  bool disabled = false;
  bool unlock = false;

  void update(void Function() change) {
    change();
    notifyListeners();
  }

  String? validate() {
    if (name.trim().isEmpty) return 'Enter a login name.';
    if (kind == LoginKind.sql) {
      if (isNew && password.isEmpty) return 'Enter a password.';
      if (password != confirm) return 'The passwords do not match.';
      if (mustChange && (!checkPolicy || !checkExpiration)) {
        return 'User must change password requires password policy and '
            'expiration to be enforced.';
      }
    }
    return null;
  }

  String script() {
    final roles = serverRoles.where((r) => r != 'public').toList()..sort();
    if (isNew) {
      return admin.createLoginScript(
        name: name.trim(),
        kind: kind,
        password: kind == LoginKind.sql ? password : null,
        defaultDatabase: defaultDatabase,
        defaultLanguage: defaultLanguage.trim().isEmpty
            ? null
            : defaultLanguage.trim(),
        checkPolicy: checkPolicy,
        checkExpiration: checkExpiration,
        mustChange: mustChange,
        disabled: disabled,
        serverRoles: roles,
      );
    }
    final sql = kind == LoginKind.sql;
    return admin.alterLoginScript(
      before!,
      newPassword: sql && password.isNotEmpty ? password : null,
      oldPassword: sql && oldPassword.isNotEmpty ? oldPassword : null,
      disabled: disabled,
      defaultDatabase: defaultDatabase,
      defaultLanguage: defaultLanguage.trim().isEmpty
          ? null
          : defaultLanguage.trim(),
      checkPolicy: sql ? checkPolicy : null,
      checkExpiration: sql ? checkExpiration : null,
      unlock: unlock,
      serverRoles: roles,
    );
  }
}

Future<void> _refreshExplorer(
  ConnectedServer server,
  ExplorerNodeKind kind, {
  String? database,
}) => server.explorer.refreshWhere(
  (n) => n.kind == kind && (database == null || n.database == database),
);

/// Security → Logins → New Login… / Properties.
Future<void> showLoginDialog(
  BuildContext context,
  WidgetRef ref,
  ConnectedServer server, {
  String? loginName,
}) async {
  final admin = ref.read(adminServiceProvider);
  final factory = ref.read(sessionFactoryProvider);
  final master = await server.databaseSession(factory, 'master');
  LoginInfo? before;
  if (loginName != null) {
    final logins = await admin.listLogins(master);
    before = logins.where((l) => l.name == loginName).firstOrNull;
  }
  final roles = await admin.listServerRoles(master);
  final databases = await ref.read(databaseNamesProvider(server.id).future);
  final c = LoginController(
    admin: admin,
    before: before,
    serverRoleNames: [for (final r in roles) r.name],
    databases: databases,
  );
  final perms = PermissionsModel(
    admin: admin,
    grantee: loginName ?? '',
    serverLevel: true,
  );
  if (loginName != null) await perms.load(master);
  if (!context.mounted) return;
  final listenable = Listenable.merge([c, perms]);
  final ok = await showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (context) => AdminDialog(
      key: const Key('login.dialog'),
      title: c.isNew ? 'Login - New' : 'Login Properties - ${c.name}',
      listenable: listenable,
      validate: c.validate,
      buildScript: () async => c.script() + (c.isNew ? '' : perms.script()),
      displayScript: admin.maskSecrets,
      onScriptToQuery: (script) => ref
          .read(workspaceProvider.notifier)
          .newQuery(server, database: 'master', text: script),
      execute: (script, run) async {
        await runAdminScript(master, script);
        return null;
      },
      pages: [
        AdminPage('General', (context) => _LoginGeneral(c), icon: Icons.tune),
        AdminPage(
          'Server Roles',
          (context) => _RoleChecklist(
            keyPrefix: 'login.role',
            names: c.serverRoleNames,
            selected: c.serverRoles,
            fixed: const {'public'},
            onChanged: (r, v) => c.update(
              () => v ? c.serverRoles.add(r) : c.serverRoles.remove(r),
            ),
          ),
          icon: Icons.groups_outlined,
        ),
        if (!c.isNew)
          AdminPage(
            'Securables',
            (context) => PermissionsPage(model: perms, session: master),
            icon: Icons.lock_outline,
          ),
        AdminPage(
          'Status',
          (context) => _LoginStatus(c),
          icon: Icons.toggle_on,
        ),
      ],
    ),
  );
  c.dispose();
  perms.dispose();
  if (ok != null) {
    await _refreshExplorer(server, ExplorerNodeKind.loginsFolder);
    await _refreshExplorer(server, ExplorerNodeKind.serverRolesFolder);
  }
}

class _LoginGeneral extends StatelessWidget {
  const _LoginGeneral(this.c);
  final LoginController c;

  @override
  Widget build(BuildContext context) {
    final sql = c.kind == LoginKind.sql;
    return ListView(
      children: [
        FormRow(
          label: 'Login name',
          child: AdminTextField(
            key: const Key('login.name'),
            value: c.name,
            enabled: c.isNew,
            hint: c.kind == LoginKind.windows ? r'DOMAIN\user' : null,
            onChanged: (v) => c.name = v,
          ),
        ),
        RadioGroup<LoginKind>(
          groupValue: c.kind,
          onChanged: (v) {
            if (c.isNew) c.update(() => c.kind = v!);
          },
          child: Column(
            children: [
              RadioListTile<LoginKind>(
                key: const Key('login.kind.windows'),
                dense: true,
                enabled: c.isNew,
                value: LoginKind.windows,
                title: const Text('Windows authentication'),
              ),
              RadioListTile<LoginKind>(
                key: const Key('login.kind.sql'),
                dense: true,
                enabled: c.isNew,
                value: LoginKind.sql,
                title: const Text('SQL Server authentication'),
              ),
              RadioListTile<LoginKind>(
                key: const Key('login.kind.entra'),
                dense: true,
                enabled: c.isNew,
                value: LoginKind.entra,
                title: const Text('Microsoft Entra ID'),
              ),
            ],
          ),
        ),
        if (sql) ...[
          FormRow(
            label: c.isNew ? 'Password' : 'New password',
            child: AdminTextField(
              key: const Key('login.password'),
              value: c.password,
              obscure: true,
              onChanged: (v) => c.password = v,
            ),
          ),
          FormRow(
            label: 'Confirm password',
            child: AdminTextField(
              key: const Key('login.confirm'),
              value: c.confirm,
              obscure: true,
              onChanged: (v) => c.confirm = v,
            ),
          ),
          if (!c.isNew)
            FormRow(
              label: 'Old password',
              child: AdminTextField(
                key: const Key('login.oldPassword'),
                value: c.oldPassword,
                obscure: true,
                hint: 'Only needed for your own login',
                onChanged: (v) => c.oldPassword = v,
              ),
            ),
          CheckboxListTile(
            key: const Key('login.checkPolicy'),
            dense: true,
            title: const Text('Enforce password policy'),
            value: c.checkPolicy,
            onChanged: (v) => c.update(() => c.checkPolicy = v ?? false),
          ),
          CheckboxListTile(
            key: const Key('login.checkExpiration'),
            dense: true,
            title: const Text('Enforce password expiration'),
            value: c.checkExpiration,
            onChanged: (v) => c.update(() => c.checkExpiration = v ?? false),
          ),
          if (c.isNew)
            CheckboxListTile(
              key: const Key('login.mustChange'),
              dense: true,
              title: const Text('User must change password at next login'),
              value: c.mustChange,
              onChanged: (v) => c.update(() => c.mustChange = v ?? false),
            ),
        ],
        FormRow(
          label: 'Default database',
          child: DropdownButton<String>(
            key: const Key('login.defaultDatabase'),
            isExpanded: true,
            value: c.databases.contains(c.defaultDatabase)
                ? c.defaultDatabase
                : null,
            hint: Text(c.defaultDatabase),
            items: [
              for (final d in c.databases)
                DropdownMenuItem(value: d, child: Text(d)),
            ],
            onChanged: (v) => c.update(() => c.defaultDatabase = v!),
          ),
        ),
        FormRow(
          label: 'Default language',
          child: AdminTextField(
            key: const Key('login.defaultLanguage'),
            value: c.defaultLanguage,
            hint: '<default>',
            onChanged: (v) => c.defaultLanguage = v,
          ),
        ),
      ],
    );
  }
}

class _LoginStatus extends StatelessWidget {
  const _LoginStatus(this.c);
  final LoginController c;

  @override
  Widget build(BuildContext context) {
    return ListView(
      children: [
        Text('Login', style: Theme.of(context).textTheme.titleSmall),
        RadioGroup<bool>(
          groupValue: c.disabled,
          onChanged: (v) => c.update(() => c.disabled = v ?? false),
          child: const Column(
            children: [
              RadioListTile<bool>(
                key: Key('login.enabled'),
                dense: true,
                value: false,
                title: Text('Enabled'),
              ),
              RadioListTile<bool>(
                key: Key('login.disabled'),
                dense: true,
                value: true,
                title: Text('Disabled'),
              ),
            ],
          ),
        ),
        if (!c.isNew && (c.before?.isLocked ?? false))
          CheckboxListTile(
            key: const Key('login.unlock'),
            dense: true,
            title: const Text('Login is locked out — unlock'),
            value: c.unlock,
            onChanged: (v) => c.update(() => c.unlock = v ?? false),
          ),
      ],
    );
  }
}

class _RoleChecklist extends StatelessWidget {
  const _RoleChecklist({
    required this.keyPrefix,
    required this.names,
    required this.selected,
    required this.onChanged,
    this.fixed = const {},
  });

  final String keyPrefix;
  final List<String> names;
  final Set<String> selected;
  final Set<String> fixed;
  final void Function(String name, bool value) onChanged;

  @override
  Widget build(BuildContext context) {
    if (names.isEmpty) return const Text('No roles.');
    return ListView(
      children: [
        for (final n in names)
          CheckboxListTile(
            key: Key('$keyPrefix.$n'),
            dense: true,
            title: Text(n),
            value: fixed.contains(n) || selected.contains(n),
            onChanged: fixed.contains(n)
                ? null
                : (v) => onChanged(n, v ?? false),
          ),
      ],
    );
  }
}

// ------------------------------------------------------------------- users

UserKind _userKindOf(DatabaseUserInfo u) {
  if (u.login != null) return UserKind.forLogin;
  return switch (u.authentication?.toUpperCase()) {
    'DATABASE' => UserKind.withPassword,
    'EXTERNAL' => UserKind.external,
    _ => UserKind.withoutLogin,
  };
}

/// State of the Database User dialog.
class UserController extends ChangeNotifier {
  UserController({
    required this.admin,
    this.before,
    this.logins = const [],
    this.roleNames = const [],
  }) {
    final b = before;
    if (b != null) {
      name = b.name;
      kind = _userKindOf(b);
      login = b.login;
      defaultSchema = b.defaultSchema ?? '';
      roles = {...b.roles};
    }
  }

  final AdminService admin;
  final DatabaseUserInfo? before;
  final List<String> logins;
  final List<String> roleNames;

  bool get isNew => before == null;

  String name = '';
  UserKind kind = UserKind.forLogin;
  String? login;
  String password = '';
  String confirm = '';
  String defaultSchema = 'dbo';
  Set<String> roles = {};

  void update(void Function() change) {
    change();
    notifyListeners();
  }

  String? validate() {
    if (name.trim().isEmpty) return 'Enter a user name.';
    if (kind == UserKind.forLogin && (login == null || login!.isEmpty)) {
      return 'Select the login to map the user to.';
    }
    if (isNew && kind == UserKind.withPassword) {
      if (password.isEmpty) return 'Enter a password.';
      if (password != confirm) return 'The passwords do not match.';
    }
    return null;
  }

  String script() {
    final roleList = roles.where((r) => r != 'public').toList()..sort();
    final schema = defaultSchema.trim().isEmpty ? null : defaultSchema.trim();
    if (isNew) {
      return admin.createUserScript(
        name: name.trim(),
        kind: kind,
        login: kind == UserKind.forLogin ? login : null,
        password: kind == UserKind.withPassword ? password : null,
        defaultSchema: schema,
        roles: roleList,
      );
    }
    final b = before!;
    return admin.alterUserScript(
      b,
      newName: name.trim() == b.name ? null : name.trim(),
      defaultSchema: schema,
      login: kind == UserKind.forLogin && login != b.login ? login : null,
      roles: roleList,
    );
  }
}

/// Database → Security → Users → New User… / Properties.
Future<void> showUserDialog(
  BuildContext context,
  WidgetRef ref,
  ConnectedServer server,
  String database, {
  String? userName,
}) async {
  final admin = ref.read(adminServiceProvider);
  final factory = ref.read(sessionFactoryProvider);
  final session = await server.databaseSession(factory, database);
  DatabaseUserInfo? before;
  if (userName != null) {
    final users = await admin.listUsers(session);
    before = users.where((u) => u.name == userName).firstOrNull;
  }
  final caps = await ref.read(serverCapabilitiesProvider(server.id).future);
  final logins = caps.hasServerSecurity
      ? await admin.listLogins(await server.databaseSession(factory, 'master'))
      : const <LoginInfo>[];
  final roles = await admin.listDatabaseRoles(session);
  final c = UserController(
    admin: admin,
    before: before,
    logins: [for (final l in logins) l.name],
    roleNames: [for (final r in roles) r.name],
  );
  final perms = PermissionsModel(admin: admin, grantee: userName ?? '');
  if (userName != null) await perms.load(session);
  if (!context.mounted) return;
  final ok = await showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (context) => AdminDialog(
      key: const Key('user.dialog'),
      title: c.isNew ? 'Database User - New' : 'Database User - ${c.name}',
      headerNote: 'Database: $database',
      listenable: Listenable.merge([c, perms]),
      validate: c.validate,
      buildScript: () async => c.script() + (c.isNew ? '' : perms.script()),
      displayScript: admin.maskSecrets,
      onScriptToQuery: (script) => ref
          .read(workspaceProvider.notifier)
          .newQuery(server, database: database, text: script),
      execute: (script, run) async {
        await runAdminScript(session, script);
        return null;
      },
      pages: [
        AdminPage('General', (context) => _UserGeneral(c), icon: Icons.tune),
        AdminPage(
          'Membership',
          (context) => _RoleChecklist(
            keyPrefix: 'user.role',
            names: c.roleNames,
            selected: c.roles,
            fixed: const {'public'},
            onChanged: (r, v) =>
                c.update(() => v ? c.roles.add(r) : c.roles.remove(r)),
          ),
          icon: Icons.groups_outlined,
        ),
        if (!c.isNew)
          AdminPage(
            'Securables',
            (context) => PermissionsPage(model: perms, session: session),
            icon: Icons.lock_outline,
          ),
      ],
    ),
  );
  c.dispose();
  perms.dispose();
  if (ok != null) {
    await _refreshExplorer(
      server,
      ExplorerNodeKind.usersFolder,
      database: database,
    );
    await _refreshExplorer(
      server,
      ExplorerNodeKind.databaseRolesFolder,
      database: database,
    );
  }
}

class _UserGeneral extends StatelessWidget {
  const _UserGeneral(this.c);
  final UserController c;

  @override
  Widget build(BuildContext context) {
    return ListView(
      children: [
        FormRow(
          label: 'User type',
          child: DropdownButton<UserKind>(
            key: const Key('user.kind'),
            isExpanded: true,
            value: c.kind,
            items: const [
              DropdownMenuItem(
                value: UserKind.forLogin,
                child: Text('SQL user with login'),
              ),
              DropdownMenuItem(
                value: UserKind.withPassword,
                child: Text('SQL user with password (contained)'),
              ),
              DropdownMenuItem(
                value: UserKind.withoutLogin,
                child: Text('SQL user without login'),
              ),
              DropdownMenuItem(
                value: UserKind.external,
                child: Text('Microsoft Entra ID user'),
              ),
            ],
            onChanged: c.isNew ? (v) => c.update(() => c.kind = v!) : null,
          ),
        ),
        FormRow(
          label: 'User name',
          child: AdminTextField(
            key: const Key('user.name'),
            value: c.name,
            onChanged: (v) => c.name = v,
          ),
        ),
        if (c.kind == UserKind.forLogin)
          FormRow(
            label: 'Login name',
            child: DropdownButton<String>(
              key: const Key('user.login'),
              isExpanded: true,
              value: c.logins.contains(c.login) ? c.login : null,
              hint: Text(c.login ?? 'Select a login'),
              items: [
                for (final l in c.logins)
                  DropdownMenuItem(value: l, child: Text(l)),
              ],
              onChanged: (v) => c.update(() {
                c.login = v;
                if (c.isNew && c.name.isEmpty) c.name = v ?? '';
              }),
            ),
          ),
        if (c.kind == UserKind.withPassword && c.isNew) ...[
          FormRow(
            label: 'Password',
            child: AdminTextField(
              key: const Key('user.password'),
              value: c.password,
              obscure: true,
              onChanged: (v) => c.password = v,
            ),
          ),
          FormRow(
            label: 'Confirm password',
            child: AdminTextField(
              key: const Key('user.confirm'),
              value: c.confirm,
              obscure: true,
              onChanged: (v) => c.confirm = v,
            ),
          ),
        ],
        FormRow(
          label: 'Default schema',
          child: AdminTextField(
            key: const Key('user.defaultSchema'),
            value: c.defaultSchema,
            onChanged: (v) => c.defaultSchema = v,
          ),
        ),
        if (c.before?.isOrphaned ?? false)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
              'This user is orphaned: its login no longer exists. Pick a '
              'login to map it again.',
            ),
          ),
      ],
    );
  }
}

// ------------------------------------------------------------------- roles

/// State of the server/database role dialog.
class RoleController extends ChangeNotifier {
  RoleController({
    required this.admin,
    required this.server,
    this.before,
    this.candidates = const [],
  }) {
    final b = before;
    if (b != null) {
      name = b.name;
      owner = b.owner ?? '';
      members = {...b.members};
    }
  }

  final AdminService admin;

  /// Server role (otherwise a database role).
  final bool server;
  final RoleInfo? before;

  /// Possible members: logins (server roles) or users and roles.
  final List<String> candidates;

  bool get isNew => before == null;
  bool get isFixed => before?.isFixed ?? false;

  String name = '';
  String owner = '';
  Set<String> members = {};

  void update(void Function() change) {
    change();
    notifyListeners();
  }

  String? validate() => name.trim().isEmpty ? 'Enter a role name.' : null;

  String script() {
    final b = StringBuffer();
    final role = isNew ? name.trim() : before!.name;
    if (isNew) {
      b.write(
        admin.createRoleScript(
          role,
          server: server,
          owner: owner.trim().isEmpty ? null : owner.trim(),
        ),
      );
    }
    final had = {...?before?.members};
    for (final m in members.difference(had).toList()..sort()) {
      b.write(admin.roleMembershipScript(role, m, add: true, server: server));
    }
    for (final m in had.difference(members).toList()..sort()) {
      b.write(admin.roleMembershipScript(role, m, add: false, server: server));
    }
    return b.toString();
  }
}

/// Server Roles / Database Roles → New… / Properties.
Future<void> showRoleDialog(
  BuildContext context,
  WidgetRef ref,
  ConnectedServer server, {
  String? database,
  String? roleName,
}) async {
  final admin = ref.read(adminServiceProvider);
  final factory = ref.read(sessionFactoryProvider);
  final isServer = database == null;
  final session = await server.databaseSession(factory, database ?? 'master');
  final roles = isServer
      ? await admin.listServerRoles(session)
      : await admin.listDatabaseRoles(session);
  final before = roleName == null
      ? null
      : roles.where((r) => r.name == roleName).firstOrNull;
  final candidates = isServer
      ? [for (final l in await admin.listLogins(session)) l.name]
      : [
          for (final u in await admin.listUsers(session)) u.name,
          for (final r in roles)
            if (r.name != roleName && r.name != 'public' && !r.isFixed) r.name,
        ];
  final c = RoleController(
    admin: admin,
    server: isServer,
    before: before,
    candidates: candidates,
  );
  final perms = PermissionsModel(admin: admin, grantee: roleName ?? '');
  if (!isServer && roleName != null) await perms.load(session);
  if (!context.mounted) return;
  final kind = isServer ? 'Server Role' : 'Database Role';
  final ok = await showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (context) => AdminDialog(
      key: const Key('role.dialog'),
      title: c.isNew ? '$kind - New' : '$kind Properties - ${c.name}',
      headerNote: isServer ? null : 'Database: $database',
      listenable: Listenable.merge([c, perms]),
      validate: c.validate,
      buildScript: () async => c.script() + perms.script(),
      onScriptToQuery: (script) => ref
          .read(workspaceProvider.notifier)
          .newQuery(server, database: database ?? 'master', text: script),
      execute: (script, run) async {
        await runAdminScript(session, script);
        return null;
      },
      pages: [
        AdminPage('General', (context) => _RoleGeneral(c), icon: Icons.tune),
        if (!isServer && !c.isNew && !c.isFixed)
          AdminPage(
            'Securables',
            (context) => PermissionsPage(model: perms, session: session),
            icon: Icons.lock_outline,
          ),
      ],
    ),
  );
  c.dispose();
  perms.dispose();
  if (ok != null) {
    await _refreshExplorer(
      server,
      isServer
          ? ExplorerNodeKind.serverRolesFolder
          : ExplorerNodeKind.databaseRolesFolder,
      database: database,
    );
  }
}

class _RoleGeneral extends StatelessWidget {
  const _RoleGeneral(this.c);
  final RoleController c;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FormRow(
          label: 'Role name',
          child: AdminTextField(
            key: const Key('role.name'),
            value: c.name,
            enabled: c.isNew,
            onChanged: (v) => c.name = v,
          ),
        ),
        if (!c.server && c.isNew)
          FormRow(
            label: 'Owner',
            child: AdminTextField(
              key: const Key('role.owner'),
              value: c.owner,
              hint: 'dbo',
              onChanged: (v) => c.owner = v,
            ),
          ),
        const SizedBox(height: 8),
        Text('Members', style: Theme.of(context).textTheme.titleSmall),
        Expanded(
          child: ListView(
            children: [
              for (final m in c.candidates)
                CheckboxListTile(
                  key: Key('role.member.$m'),
                  dense: true,
                  title: Text(m),
                  value: c.members.contains(m),
                  onChanged: (v) => c.update(
                    () => v == true ? c.members.add(m) : c.members.remove(m),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
