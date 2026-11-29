import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_entra/sqlserver_entra.dart';
import 'package:sqlserver_manage/src/connection/connection_profile.dart';
import 'package:sqlserver_manage/src/connection/recent_connections.dart';
import 'package:sqlserver_manage/src/platform/host_platform.dart';
import 'package:sqlserver_manage/src/workspace/workspace.dart';
import 'package:sqlserver_tds/sqlserver_tds.dart';

import 'support/fake_entra.dart';
import 'support/fake_session.dart';
import 'support/test_app.dart';

Future<void> openDialog(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('toolbar.connect')));
  await settle(tester);
}

Future<void> chooseAuth(WidgetTester tester, AuthKind kind) async {
  await tester.tap(find.byKey(const Key('connect.auth')));
  await settle(tester);
  await tester.tap(find.text(kind.label).last);
  await settle(tester);
}

List<String> offeredAuthLabels(WidgetTester tester) {
  final dropdown = tester.widget<DropdownButtonFormField<AuthKind>>(
    find.byKey(const Key('connect.auth')),
  );
  // The items are rebuilt from AuthKind.isSupportedOn: read them back.
  final button = tester.widget<DropdownButton<AuthKind>>(
    find.descendant(
      of: find.byWidget(dropdown),
      matching: find.byType(DropdownButton<AuthKind>),
    ),
  );
  return [for (final i in button.items!) (i.value!).label];
}

void main() {
  group('auth methods offered per platform', () {
    testWidgets('Linux desktop: interactive yes, integrated no', (
      tester,
    ) async {
      await pumpApp(tester, factory: FakeSessionFactory());
      await openDialog(tester);
      final labels = offeredAuthLabels(tester);
      expect(labels, contains(AuthKind.entraInteractive.label));
      expect(labels, contains(AuthKind.entraDeviceCode.label));
      expect(labels, contains(AuthKind.ntlm.label));
      expect(labels, isNot(contains(AuthKind.windowsIntegrated.label)));
    });

    testWidgets('Windows offers integrated authentication', (tester) async {
      await pumpApp(
        tester,
        factory: FakeSessionFactory(),
        platform: HostPlatform.windows,
      );
      await openDialog(tester);
      expect(
        offeredAuthLabels(tester),
        contains(AuthKind.windowsIntegrated.label),
      );
    });

    testWidgets('phones get device code but not the browser flow', (
      tester,
    ) async {
      await pumpApp(
        tester,
        factory: FakeSessionFactory(),
        platform: HostPlatform.mobile,
      );
      await openDialog(tester);
      final labels = offeredAuthLabels(tester);
      expect(labels, isNot(contains(AuthKind.entraInteractive.label)));
      expect(labels, contains(AuthKind.entraDeviceCode.label));
    });
  });

  testWidgets('interactive sign-in opens the browser and connects with the '
      'token', (tester) async {
    final factory = FakeSessionFactory();
    final entra = FakeEntraAuthenticator();
    final opened = <Uri>[];
    final recent = MemoryRecentConnectionsStore();
    final container = await pumpApp(
      tester,
      factory: factory,
      entra: entra,
      openedUrls: opened,
      recent: recent,
    );
    await openDialog(tester);
    await tester.enterText(
      find.byKey(const Key('connect.server')),
      'contoso.database.windows.net',
    );
    await chooseAuth(tester, AuthKind.entraInteractive);

    // Tenant/client id live under Advanced.
    await tester.tap(find.text('Advanced (Entra ID)'));
    await settle(tester);
    await tester.enterText(
      find.byKey(const Key('connect.tenant')),
      'contoso.com',
    );

    await tester.tap(find.byKey(const Key('connect.submit')));
    await settle(tester);
    expect(opened, [FakeEntraAuthenticator.authorizeUri]);
    expect(find.byKey(const Key('connect.browserWait')), findsOneWidget);
    expect(find.text('Cancel sign-in'), findsOneWidget);

    entra.completeInteractive();
    await settle(tester);

    expect(find.text('Connect to Server'), findsNothing);
    final server = container.read(workspaceProvider).servers.single;
    expect(server.loginName, 'alice@contoso.com');
    expect(find.textContaining('- alice@contoso.com)'), findsOneWidget);

    final auth =
        factory.opened.single.authentication as EntraTokenAuthentication;
    expect(await auth.tokenProvider(), 'user-token');
    final (profile, _) = entra.calls.single;
    expect(profile.entraConfig.tenant, 'contoso.com');
    expect(profile.entraConfig.clientId, EntraConfig.defaultClientId);

    // The signed-in account is remembered (for silent reconnects).
    final saved = (await recent.load()).single;
    expect(saved.userName, 'alice@contoso.com');
    expect(saved.tenant, 'contoso.com');
  });

  testWidgets('device code shows the code, can be cancelled and retried', (
    tester,
  ) async {
    final factory = FakeSessionFactory();
    final entra = FakeEntraAuthenticator();
    await pumpApp(tester, factory: factory, entra: entra);
    await openDialog(tester);
    await tester.enterText(
      find.byKey(const Key('connect.server')),
      'sql.example',
    );
    await chooseAuth(tester, AuthKind.entraDeviceCode);

    await tester.tap(find.byKey(const Key('connect.submit')));
    await settle(tester);
    expect(find.byKey(const Key('connect.deviceCode')), findsOneWidget);
    expect(find.text('FAKE-CODE'), findsOneWidget);
    expect(find.text('https://microsoft.com/devicelogin'), findsOneWidget);

    String? clipboard;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    await tester.tap(find.byKey(const Key('connect.copyCode')));
    await settle(tester);
    expect(clipboard, 'FAKE-CODE');

    // Cancel stops the sign-in but keeps the dialog.
    await tester.tap(find.byKey(const Key('connect.cancel')));
    await settle(tester);
    expect(find.byKey(const Key('connect.deviceCode')), findsNothing);
    expect(find.text('Sign-in cancelled.'), findsOneWidget);
    expect(find.text('Connect to Server'), findsOneWidget);
    expect(factory.opened, isEmpty);

    await tester.tap(find.byKey(const Key('connect.submit')));
    await settle(tester);
    entra.completeDeviceCode();
    await settle(tester);
    expect(find.text('Connect to Server'), findsNothing);
    expect(factory.opened, hasLength(1));
  });

  testWidgets('service principal requires a real tenant and uses the secret', (
    tester,
  ) async {
    final factory = FakeSessionFactory();
    final entra = FakeEntraAuthenticator();
    final container = await pumpApp(tester, factory: factory, entra: entra);
    await openDialog(tester);
    await tester.enterText(
      find.byKey(const Key('connect.server')),
      'sql.example',
    );
    await chooseAuth(tester, AuthKind.entraServicePrincipal);

    await tester.enterText(
      find.byKey(const Key('connect.clientId')),
      'app-123',
    );
    await tester.enterText(
      find.byKey(const Key('connect.tenant')),
      'organizations',
    );
    await tester.tap(find.byKey(const Key('connect.submit')));
    await settle(tester);
    expect(
      find.text('Use the tenant id or domain, not "organizations".'),
      findsOneWidget,
    );
    expect(find.text('Client secret is required.'), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('connect.tenant')),
      'contoso.com',
    );
    await tester.enterText(
      find.byKey(const Key('connect.password')),
      'sp-secret',
    );
    await tester.tap(find.byKey(const Key('connect.submit')));
    await settle(tester);

    final (profile, secret) = entra.calls.single;
    expect(secret, 'sp-secret');
    expect(profile.clientId, 'app-123');
    expect(
      container.read(workspaceProvider).servers.single.loginName,
      'app app-123',
    );
    final auth =
        factory.opened.single.authentication as EntraTokenAuthentication;
    expect(await auth.tokenProvider(), 'sp-token');
  });

  testWidgets('Entra errors are shown in the dialog', (tester) async {
    final entra = FakeEntraAuthenticator()
      ..failure = const EntraAuthException(
        error: 'invalid_client',
        description: 'AADSTS700016: Application not found in the directory.',
      );
    await pumpApp(tester, factory: FakeSessionFactory(), entra: entra);
    await openDialog(tester);
    await tester.enterText(
      find.byKey(const Key('connect.server')),
      'sql.example',
    );
    await chooseAuth(tester, AuthKind.entraDeviceCode);
    await tester.tap(find.byKey(const Key('connect.submit')));
    await settle(tester);
    expect(
      find.text(
        'Microsoft Entra ID sign-in failed: invalid_client: '
        'AADSTS700016: Application not found in the directory.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('NTLM takes DOMAIN\\user and passes domain and user apart', (
    tester,
  ) async {
    final factory = FakeSessionFactory();
    await pumpApp(tester, factory: factory);
    await openDialog(tester);
    await tester.enterText(find.byKey(const Key('connect.server')), 'sql.corp');
    await chooseAuth(tester, AuthKind.ntlm);

    await tester.enterText(find.byKey(const Key('connect.login')), 'alice');
    await tester.tap(find.byKey(const Key('connect.submit')));
    await settle(tester);
    expect(find.text(r'Use DOMAIN\user or user@domain.'), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('connect.login')),
      r'CORP\alice',
    );
    await tester.enterText(find.byKey(const Key('connect.password')), 'pw');
    await tester.tap(find.byKey(const Key('connect.submit')));
    await settle(tester);

    final auth = factory.opened.single.authentication as NtlmAuthentication;
    expect(
      (auth.domain, auth.userName, auth.password),
      ('CORP', 'alice', 'pw'),
    );
  });

  test('profile JSON keeps Entra settings and the remember flag', () {
    const p = ConnectionProfile(
      server: 's',
      authKind: AuthKind.entraServicePrincipal,
      tenant: 'contoso.com',
      clientId: 'app',
      rememberSecret: true,
    );
    final back = ConnectionProfile.fromJson(p.toJson());
    expect(
      (back.authKind, back.tenant, back.clientId, back.rememberSecret),
      (AuthKind.entraServicePrincipal, 'contoso.com', 'app', true),
    );
    expect(back.secretKey, p.secretKey);
    expect(p.toJson().toString(), isNot(contains('secret|')));
  });
}
