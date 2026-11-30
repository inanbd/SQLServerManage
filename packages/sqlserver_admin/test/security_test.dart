// Security management against a real SQL Server: scripts are run, read
// back, and enforced permissions are checked by logging in as the login.
@Tags(['integration'])
library;

import 'package:sqlserver_admin/sqlserver_admin.dart';
import 'package:sqlserver_tds/sqlserver_tds.dart';
import 'package:test/test.dart';

import 'support.dart';

const _login = 'sec_test_login';
const _password = 'S3cure!Passw0rd#1';

void main() {
  late SqlConnection admin;
  late SqlConnection db;

  setUpAll(() async {
    if (skipReason != null) return;
    admin = await connect();
    await admin
        .query("IF SUSER_ID(N'$_login') IS NOT NULL DROP LOGIN [$_login];");
    await recreateDatabase(admin, 'SecTest');
    db = await connect('SecTest');
    await db.query('CREATE SCHEMA app;');
    await db.query('CREATE TABLE app.Data (v int); INSERT app.Data VALUES (1);'
        'CREATE TABLE dbo.Secret (v int); INSERT dbo.Secret VALUES (42);'
        'CREATE TABLE dbo.Visible (v int); INSERT dbo.Visible VALUES (7);');
  });

  tearDownAll(() async {
    if (skipReason != null) return;
    await db.close();
    await dropDatabase(admin, 'SecTest');
    await admin
        .query("IF SUSER_ID(N'$_login') IS NOT NULL DROP LOGIN [$_login];");
    await admin.close();
  });

  Future<SqlConnection> loginAs([String password = _password]) =>
      SqlConnection.connect(
          options(database: 'SecTest', user: _login, password: password));

  test('logins, users, roles and permissions', () async {
    // Login with a server role.
    await admin.query(createLoginScript(
      name: _login,
      kind: LoginKind.sql,
      password: _password,
      defaultDatabase: 'SecTest',
      serverRoles: ['dbcreator'],
    ));
    final login =
        (await listLogins(runnerOf(admin))).firstWhere((l) => l.name == _login);
    expect(login.type, PrincipalType.sqlLogin);
    expect(login.defaultDatabase, 'SecTest');
    expect(login.serverRoles, ['dbcreator']);
    expect(login.checkPolicy, isTrue);
    expect(login.isDisabled, isFalse);

    // User, custom role, grants and a deny.
    await db.query(createUserScript(
        name: 'sec_user',
        kind: UserKind.forLogin,
        login: _login,
        defaultSchema: 'app',
        roles: ['db_datareader']));
    await db.query(createRoleScript('app_readers'));
    await db.query(roleMembershipScript('app_readers', 'sec_user', add: true));
    await db.query(permissionScript(
        permissions: ['SELECT', 'insert'],
        securable: const Securable.schema('app'),
        principal: 'app_readers'));
    await db.query(permissionScript(
        permissions: ['SELECT'],
        securable: const Securable.object('dbo', 'Secret'),
        principal: 'sec_user',
        state: PermissionState.deny));

    final user =
        (await listUsers(runnerOf(db))).firstWhere((u) => u.name == 'sec_user');
    expect(user.login, _login);
    expect(user.defaultSchema, 'app');
    expect(user.roles, ['app_readers', 'db_datareader']);
    expect(user.isOrphaned, isFalse);
    final role = (await listDatabaseRoles(runnerOf(db)))
        .firstWhere((r) => r.name == 'app_readers');
    expect(role.members, ['sec_user']);
    expect(role.isFixed, isFalse);
    expect(
        (await listServerRoles(runnerOf(admin)))
            .firstWhere((r) => r.name == 'dbcreator')
            .members,
        contains(_login));

    final perms = await listPermissions(runnerOf(db), 'sec_user');
    expect(perms.map((p) => '${p.state.name} ${p.permission} ${p.securable}'),
        containsAll(['grant CONNECT database', 'deny SELECT dbo.Secret']));
    final rolePerms = await listPermissions(runnerOf(db), 'app_readers');
    expect(rolePerms.map((p) => '${p.permission} ${p.securable}'),
        containsAll(['SELECT schema app', 'INSERT schema app']));

    // The server enforces them.
    var as = await loginAs();
    expect((await as.query('SELECT v FROM dbo.Visible')).scalar, 7);
    expect(
        (await as.query('SELECT v FROM Data')).scalar, 1); // default schema app
    await expectLater(as.query('SELECT v FROM dbo.Secret'),
        throwsA(isA<SqlServerException>().having((e) => e.number, 'n', 229)));
    await as.close();

    // Revoke the deny.
    await db.query(permissionScript(
        permissions: ['SELECT'],
        securable: const Securable.object('dbo', 'Secret'),
        principal: 'sec_user',
        revoke: true));
    as = await loginAs();
    expect((await as.query('SELECT v FROM dbo.Secret')).scalar, 42);
    await as.close();

    // Disable, then enable with a new password and fewer roles.
    await admin.query(alterLoginScript(login, disabled: true));
    await expectLater(loginAs(),
        throwsA(isA<SqlServerException>().having((e) => e.number, 'n', 18470)));
    // Scripts describe changes relative to the current state: re-read it.
    final disabled =
        (await listLogins(runnerOf(admin))).firstWhere((l) => l.name == _login);
    expect(disabled.isDisabled, isTrue);
    final newPassword = 'N3w!Passw0rd#2';
    final alter = alterLoginScript(disabled,
        disabled: false,
        newPassword: newPassword,
        oldPassword: _password,
        checkPolicy: false,
        serverRoles: const []);
    expect(maskSecrets(alter), isNot(contains(newPassword)));
    expect(maskSecrets(alter), contains("PASSWORD = N'******'"));
    await admin.query(alter);
    as = await loginAs(newPassword);
    expect((await as.query('SELECT SUSER_NAME()')).scalar, _login);
    await as.close();
    final after =
        (await listLogins(runnerOf(admin))).firstWhere((l) => l.name == _login);
    expect(after.serverRoles, isEmpty);
    expect(after.checkPolicy, isFalse);
    // Unlock without a password change is accepted.
    await admin.query(alterLoginScript(after, unlock: true));

    // Rename the user and change roles.
    await db.query(alterUserScript(user,
        newName: 'sec_user2', roles: const ['db_datawriter']));
    final renamed = (await listUsers(runnerOf(db)))
        .firstWhere((u) => u.name == 'sec_user2');
    expect(renamed.roles, ['db_datawriter']);

    // Dropping the login orphans the user.
    await admin.query(dropLoginScript(_login));
    final orphan = (await listUsers(runnerOf(db)))
        .firstWhere((u) => u.name == 'sec_user2');
    expect(orphan.isOrphaned, isTrue);
    await db.query(dropUserScript('sec_user2'));
    await db.query(dropRoleScript('app_readers'));
    expect((await listDatabaseRoles(runnerOf(db))).map((r) => r.name),
        isNot(contains('app_readers')));
  }, skip: skipReason);

  test('script shapes', () {
    expect(
        createLoginScript(
            name: r'CORP\ann', kind: LoginKind.windows, defaultDatabase: 'x'),
        'CREATE LOGIN [CORP\\ann] FROM WINDOWS WITH DEFAULT_DATABASE = [x];\n');
    expect(createLoginScript(name: 'a@b.com', kind: LoginKind.entra),
        'CREATE LOGIN [a@b.com] FROM EXTERNAL PROVIDER;\n');
    expect(
        createUserScript(
            name: 'u', kind: UserKind.withPassword, password: "p'w"),
        "CREATE USER [u] WITH PASSWORD = N'p''w';\n");
    expect(
        permissionScript(
            permissions: ['VIEW SERVER STATE'],
            securable: const Securable.server(),
            principal: 'x',
            state: PermissionState.grantWithGrantOption),
        'GRANT VIEW SERVER STATE TO [x] WITH GRANT OPTION;\n');
    expect(
        () => permissionScript(
            permissions: ['SELECT; DROP TABLE t'],
            securable: const Securable.database(),
            principal: 'x'),
        throwsArgumentError);
    expect(permissionsFor(SecurableKind.object), contains('EXECUTE'));
  });
}
