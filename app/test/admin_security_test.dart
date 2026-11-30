import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_admin/sqlserver_admin.dart';
import 'package:sqlserver_manage/src/workspace/workspace.dart';

import 'support/fake_admin.dart';
import 'support/fake_session.dart';
import 'support/test_app.dart';

Future<void> _rightClick(WidgetTester tester, String text) async {
  await tester.tap(find.text(text).first, buttons: kSecondaryButton);
  await settle(tester, frames: 4);
}

Future<void> _menu(WidgetTester tester, List<String> path) async {
  for (final label in path) {
    await tester.tap(find.text(label).last);
    await settle(tester, frames: 4);
  }
}

Iterable<String> _executed(FakeSessionFactory f) =>
    f.sessions.expand((s) => s.executed);

Future<(dynamic, FakeSessionFactory, FakeAdminService)> _start(
  WidgetTester tester,
) async {
  final factory = FakeSessionFactory();
  final admin = FakeAdminService();
  final container = await pumpApp(tester, factory: factory, admin: admin);
  await connectDirectly(container, factory);
  await settle(tester);
  return (container, factory, admin);
}

void main() {
  testWidgets('Security tree: logins and server roles; New Login', (
    tester,
  ) async {
    final (container, factory, _) = await _start(tester);
    await tester.tap(find.text('Security'));
    await settle(tester);
    expect(find.text('Logins'), findsOneWidget);
    expect(find.text('Server Roles'), findsOneWidget);
    await tester.tap(find.text('Server Roles'));
    await settle(tester);
    expect(find.text('sysadmin'), findsOneWidget);
    expect(find.text('dbcreator'), findsOneWidget);
    await tester.tap(find.text('Logins'));
    await settle(tester);
    expect(find.text('sa'), findsOneWidget);

    await _rightClick(tester, 'Logins');
    await _menu(tester, ['New Login…']);
    await settle(tester);
    expect(find.byKey(const Key('login.dialog')), findsOneWidget);
    await tester.enterText(find.byKey(const Key('login.name')), 'reporter');
    await tester.enterText(find.byKey(const Key('login.password')), 'S3cret!x');
    await tester.enterText(find.byKey(const Key('login.confirm')), 'nope');
    await tester.tap(find.byKey(const Key('admin.ok')));
    await settle(tester, frames: 4);
    expect(find.text('The passwords do not match.'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('login.confirm')), 'S3cret!x');

    await tester.tap(find.byKey(const Key('admin.page.Server Roles')));
    await settle(tester, frames: 4);
    await tester.tap(find.byKey(const Key('login.role.dbcreator')));
    await settle(tester, frames: 4);

    // The displayed script masks the password.
    await tester.tap(find.byKey(const Key('admin.script')));
    await settle(tester, frames: 4);
    await tester.tap(find.byKey(const Key('admin.script.query')));
    await settle(tester);
    final text = container.read(workspaceProvider).activeTab!.editor.text;
    expect(text, contains('CREATE LOGIN [reporter]'));
    expect(text, contains("PASSWORD = N'******'"));
    expect(text, isNot(contains('S3cret!x')));
    expect(
      text,
      contains('ALTER SERVER ROLE [dbcreator] ADD MEMBER [reporter]'),
    );

    // Again, and run it: the real password is sent.
    await _rightClick(tester, 'Logins');
    await _menu(tester, ['New Login…']);
    await settle(tester);
    await tester.enterText(find.byKey(const Key('login.name')), 'reporter');
    await tester.enterText(find.byKey(const Key('login.password')), 'S3cret!x');
    await tester.enterText(find.byKey(const Key('login.confirm')), 'S3cret!x');
    await tester.tap(find.byKey(const Key('admin.ok')));
    await settle(tester);
    expect(find.byKey(const Key('login.dialog')), findsNothing);
    expect(
      _executed(factory).any(
        (s) =>
            s.contains('CREATE LOGIN [reporter]') &&
            s.contains("PASSWORD = N'S3cret!x'"),
      ),
      isTrue,
    );
  });

  testWidgets('Login properties: disable, server securables, delete', (
    tester,
  ) async {
    final (_, factory, admin) = await _start(tester);
    admin.permissions = const [
      PermissionInfo(
        permission: 'VIEW SERVER STATE',
        state: PermissionState.grant,
        securable: Securable.server(),
        grantee: 'sa',
      ),
    ];
    await tester.tap(find.text('Security'));
    await settle(tester);
    await tester.tap(find.text('Logins'));
    await settle(tester);

    await _rightClick(tester, 'sa');
    await _menu(tester, ['Properties']);
    await settle(tester);
    expect(find.text('Login Properties - sa'), findsOneWidget);
    expect(admin.calls, contains('listPermissions:sa:true'));

    await tester.tap(find.byKey(const Key('admin.page.Securables')));
    await settle(tester, frames: 4);
    final viewState = find.byKey(const Key('perm.grant.VIEW_SERVER_STATE'));
    await tester.ensureVisible(viewState);
    expect(tester.widget<Checkbox>(viewState).value, isTrue);
    final shutdown = find.byKey(const Key('perm.deny.SHUTDOWN'));
    await tester.ensureVisible(shutdown);
    await tester.tap(shutdown);
    await settle(tester, frames: 4);

    await tester.tap(find.byKey(const Key('admin.page.Status')));
    await settle(tester, frames: 4);
    await tester.tap(find.byKey(const Key('login.disabled')));
    await settle(tester, frames: 4);
    await tester.tap(find.byKey(const Key('admin.ok')));
    await settle(tester);
    final run = _executed(factory).join('\n');
    expect(run, contains('ALTER LOGIN [sa] DISABLE'));
    expect(run, contains('DENY SHUTDOWN TO [sa]'));

    await _rightClick(tester, 'sa');
    await _menu(tester, ['Delete']);
    expect(find.byKey(const Key('confirm.dialog')), findsOneWidget);
    expect(find.text('DROP LOGIN [sa];'), findsOneWidget);
    await tester.tap(find.byKey(const Key('confirm.ok')));
    await settle(tester);
    expect(_executed(factory), contains('DROP LOGIN [sa];\n'));
  });

  testWidgets('Database users and roles: membership, permissions, members', (
    tester,
  ) async {
    final (_, factory, admin) = await _start(tester);
    await tester.tap(find.text('Databases'));
    await settle(tester);
    await tester.tap(find.text('SalesDb'));
    await settle(tester);
    // The database's Security folder comes before the server's.
    await tester.tap(find.text('Security').first);
    await settle(tester);
    expect(find.text('Users'), findsOneWidget);
    expect(find.text('Roles'), findsOneWidget);
    await tester.tap(find.text('Users'));
    await settle(tester);
    expect(find.text('app_user'), findsOneWidget);
    expect(find.text('guest'), findsOneWidget);

    // User properties: add to db_datawriter and grant SELECT on a schema.
    await _rightClick(tester, 'app_user');
    await _menu(tester, ['Properties']);
    await settle(tester);
    expect(find.text('Database User - app_user'), findsOneWidget);
    expect(admin.calls, contains('listUsers:SalesDb'));
    await tester.tap(find.byKey(const Key('admin.page.Membership')));
    await settle(tester, frames: 4);
    expect(
      tester
          .widget<CheckboxListTile>(
            find.byKey(const Key('user.role.db_datareader')),
          )
          .value,
      isTrue,
    );
    await tester.tap(find.byKey(const Key('user.role.db_datawriter')));
    await settle(tester, frames: 4);

    await tester.tap(find.byKey(const Key('admin.page.Securables')));
    await settle(tester, frames: 4);
    await tester.tap(find.byKey(const Key('perm.addSecurable')));
    await settle(tester);
    expect(find.byKey(const Key('perm.picker')), findsOneWidget);
    await tester.tap(find.text('Schema'));
    await settle(tester, frames: 4);
    await tester.tap(find.byKey(const Key('perm.pick.sales')));
    await settle(tester, frames: 4);
    await tester.tap(find.byKey(const Key('perm.pickOk')));
    await settle(tester);
    final select = find.byKey(const Key('perm.grant.SELECT'));
    await tester.ensureVisible(select);
    await tester.tap(select);
    await settle(tester, frames: 4);
    await tester.tap(find.byKey(const Key('admin.ok')));
    await settle(tester);
    final userRun = _executed(factory).join('\n');
    expect(
      userRun,
      contains('ALTER ROLE [db_datawriter] ADD MEMBER [app_user]'),
    );
    expect(userRun, contains('GRANT SELECT ON SCHEMA::[sales] TO [app_user]'));

    // Role members.
    await tester.tap(find.text('Roles'));
    await settle(tester);
    await _rightClick(tester, 'reporting');
    await _menu(tester, ['Properties']);
    await settle(tester);
    expect(find.text('Database Role Properties - reporting'), findsOneWidget);
    await tester.tap(find.byKey(const Key('role.member.app_user')));
    await settle(tester, frames: 4);
    await tester.tap(find.byKey(const Key('admin.ok')));
    await settle(tester);
    expect(
      _executed(factory).join('\n'),
      contains('ALTER ROLE [reporting] ADD MEMBER [app_user]'),
    );

    // Fixed roles have no Delete.
    await _rightClick(tester, 'db_datareader');
    expect(find.byKey(const Key('oe.menu.deletePrincipal')), findsNothing);
    await tester.tapAt(Offset.zero);
    await settle(tester, frames: 4);

    // New user for a login.
    await _rightClick(tester, 'Users');
    await _menu(tester, ['New User…']);
    await settle(tester);
    await tester.tap(find.byKey(const Key('user.login')));
    await settle(tester, frames: 4);
    await tester.tap(find.text('app_login').last);
    await settle(tester, frames: 4);
    await tester.tap(find.byKey(const Key('admin.ok')));
    await settle(tester);
    expect(
      _executed(factory).join('\n'),
      contains('CREATE USER [app_login] FOR LOGIN [app_login]'),
    );
  });
}
