import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_manage/src/connection/connection_profile.dart';
import 'package:sqlserver_manage/src/connection/recent_connections.dart';
import 'package:sqlserver_manage/src/workspace/workspace.dart';
import 'package:sqlserver_tds/sqlserver_tds.dart';

import 'support/fake_session.dart';
import 'support/test_app.dart';

void main() {
  testWidgets('validates required fields before connecting', (tester) async {
    final factory = FakeSessionFactory();
    await pumpApp(tester, factory: factory);

    await tester.tap(find.byKey(const Key('toolbar.connect')));
    await settle(tester);
    expect(find.text('Connect to Server'), findsOneWidget);

    await tester.tap(find.byKey(const Key('connect.submit')));
    await settle(tester);

    expect(find.text('Server name is required.'), findsOneWidget);
    expect(find.text('Login is required.'), findsOneWidget);
    expect(factory.opened, isEmpty);
  });

  testWidgets('shows server errors inline and keeps the dialog open', (
    tester,
  ) async {
    final factory = FakeSessionFactory(
      failure: SqlServerException([
        const SqlMessage(
          number: 18456,
          state: 1,
          severity: 14,
          message: "Login failed for user 'sa'.",
          isError: true,
        ),
      ]),
    );
    await pumpApp(tester, factory: factory);
    await tester.tap(find.byKey(const Key('toolbar.connect')));
    await settle(tester);

    await tester.enterText(
      find.byKey(const Key('connect.server')),
      'localhost,1433',
    );
    await tester.enterText(find.byKey(const Key('connect.login')), 'sa');
    await tester.enterText(find.byKey(const Key('connect.password')), 'wrong');
    await tester.tap(find.byKey(const Key('connect.submit')));
    await settle(tester);

    expect(find.byKey(const Key('connect.error')), findsOneWidget);
    expect(find.textContaining("Login failed for user 'sa'."), findsOneWidget);
    expect(find.text('Connect to Server'), findsOneWidget);
    expect(factory.opened.single.server, 'localhost,1433');
  });

  testWidgets('connects, adds the server to Object Explorer and remembers it '
      'without the password', (tester) async {
    final factory = FakeSessionFactory();
    final recent = MemoryRecentConnectionsStore();
    final container = await pumpApp(tester, factory: factory, recent: recent);
    await tester.tap(find.byKey(const Key('toolbar.connect')));
    await settle(tester);

    await tester.enterText(
      find.byKey(const Key('connect.server')),
      'db.example.com,1433',
    );
    await tester.enterText(find.byKey(const Key('connect.login')), 'sa');
    await tester.enterText(find.byKey(const Key('connect.password')), 's3cret');
    await tester.tap(find.byKey(const Key('connect.trust')));
    await tester.tap(find.byKey(const Key('connect.submit')));
    await settle(tester);

    expect(find.text('Connect to Server'), findsNothing);
    final servers = container.read(workspaceProvider).servers;
    expect(servers, hasLength(1));
    expect(
      find.text('db.example.com,1433 (SQL Server 16.0.4135 - sa)'),
      findsOneWidget,
    );

    final options = factory.opened.single;
    expect(options.trustServerCertificate, isTrue);
    expect(
      (options.authentication as SqlPasswordAuthentication).password,
      's3cret',
    );

    final saved = await recent.load();
    expect(saved.single.server, 'db.example.com,1433');
    expect(saved.single.toJson().values, isNot(contains('s3cret')));
  });

  test('ConnectionProfile round-trips through JSON', () {
    const profile = ConnectionProfile(
      server: r'host\SQLEXPRESS',
      authKind: AuthKind.entraToken,
      database: 'Sales',
      encrypt: EncryptMode.strict,
      trustServerCertificate: true,
      connectTimeoutSeconds: 30,
    );
    final copy = ConnectionProfile.fromJson(profile.toJson());
    expect(copy.server, profile.server);
    expect(copy.authKind, AuthKind.entraToken);
    expect(copy.database, 'Sales');
    expect(copy.encrypt, EncryptMode.strict);
    expect(copy.trustServerCertificate, isTrue);
    expect(copy.connectTimeoutSeconds, 30);
  });
}
