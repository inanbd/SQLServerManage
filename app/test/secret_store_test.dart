import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_entra/sqlserver_entra.dart';
import 'package:sqlserver_manage/src/auth/entra_auth.dart';
import 'package:sqlserver_manage/src/connection/connection_profile.dart';
import 'package:sqlserver_manage/src/connection/recent_connections.dart';
import 'package:sqlserver_manage/src/security/secret_store.dart';
import 'package:sqlserver_tds/sqlserver_tds.dart';

import 'support/fake_session.dart';
import 'support/test_app.dart';

Future<void> connectSqlLogin(
  WidgetTester tester, {
  required String password,
  required bool remember,
}) async {
  await tester.tap(find.byKey(const Key('toolbar.connect')));
  await settle(tester);
  await tester.enterText(find.byKey(const Key('connect.server')), 'db1');
  await tester.enterText(find.byKey(const Key('connect.login')), 'sa');
  await tester.enterText(find.byKey(const Key('connect.password')), password);
  final box = tester.widget<CheckboxListTile>(
    find.byKey(const Key('connect.remember')),
  );
  if (box.value != remember) {
    await tester.tap(find.byKey(const Key('connect.remember')));
  }
  await tester.tap(find.byKey(const Key('connect.submit')));
  await settle(tester);
}

String passwordFieldText(WidgetTester tester) => tester
    .widget<TextField>(
      find.descendant(
        of: find.byKey(const Key('connect.password')),
        matching: find.byType(TextField),
      ),
    )
    .controller!
    .text;

void main() {
  const profile = ConnectionProfile(server: 'db1', userName: 'sa');

  testWidgets('"Remember password" keeps it in the keychain, not in prefs', (
    tester,
  ) async {
    final secrets = MemorySecretStore();
    final recent = MemoryRecentConnectionsStore();
    await pumpApp(
      tester,
      factory: FakeSessionFactory(),
      secrets: secrets,
      recent: recent,
    );
    await connectSqlLogin(tester, password: 'p@ss', remember: true);

    final saved = (await recent.load()).single;
    expect(saved.rememberSecret, isTrue);
    expect(jsonEncode(saved.toJson()), isNot(contains('p@ss')));
    expect(secrets.values[saved.secretKey], 'p@ss');

    // Reopening the dialog prefills the remembered password.
    await tester.tap(find.byKey(const Key('toolbar.connect')));
    await settle(tester);
    expect(passwordFieldText(tester), 'p@ss');
  });

  testWidgets('unchecking "Remember" deletes the stored password', (
    tester,
  ) async {
    final secrets = MemorySecretStore()
      ..values[profile.copyWith(rememberSecret: true).secretKey] = 'old';
    await pumpApp(tester, factory: FakeSessionFactory(), secrets: secrets);
    await connectSqlLogin(tester, password: 'new', remember: false);
    expect(secrets.values, isEmpty);
  });

  testWidgets('a locked keychain still connects and warns', (tester) async {
    final factory = FakeSessionFactory();
    await pumpApp(
      tester,
      factory: factory,
      secrets: MemorySecretStore(available: false),
    );
    await connectSqlLogin(tester, password: 'pw', remember: true);
    expect(factory.opened, hasLength(1));
    expect(find.textContaining('Password not remembered'), findsOneWidget);
  });

  group('SecretStoreTokenCache', () {
    test('persists tokens in the secret store', () async {
      final store = MemorySecretStore();
      final cache = SecretStoreTokenCache(store);
      await cache.write('k', 'v');
      expect(store.values['token|k'], 'v');
      // A fresh cache (next launch) reads it back from the store.
      expect(await SecretStoreTokenCache(store).read('k'), 'v');
      await cache.delete('k');
      expect(store.values, isEmpty);
    });

    test('falls back to memory when the keychain is unavailable', () async {
      final cache = SecretStoreTokenCache(MemorySecretStore(available: false));
      await cache.write('k', 'v');
      expect(await cache.read('k'), 'v');
    });
  });

  group('DefaultEntraAuthenticator', () {
    const entraProfile = ConnectionProfile(
      server: 's',
      authKind: AuthKind.entraInteractive,
      userName: 'Alice@Contoso.com',
    );

    test('reuses a cached sign-in without network or UI', () async {
      final cache = MemoryTokenCache();
      await cache.writeToken(
        tokenCacheKey(entraProfile.entraConfig, 'alice@contoso.com'),
        EntraToken(
          accessToken: 'cached',
          expiresAt: DateTime.now().toUtc().add(const Duration(hours: 1)),
          refreshToken: 'r',
          account: const EntraAccount(username: 'alice@contoso.com'),
        ),
      );
      final signIn = await DefaultEntraAuthenticator(cache)
          .signIn(entraProfile, silentOnly: true);
      expect(signIn.account, 'alice@contoso.com');
      expect(await signIn.tokenProvider(), 'cached');
    });

    test('silentOnly without a cached sign-in requires interaction', () async {
      await expectLater(
        DefaultEntraAuthenticator(MemoryTokenCache())
            .signIn(entraProfile, silentOnly: true),
        throwsA(isA<EntraInteractionRequired>()),
      );
    });
  });

  test('profiles build the right driver authentication', () {
    final sp = const ConnectionProfile(
      server: 's',
      authKind: AuthKind.entraServicePrincipal,
      clientId: 'app',
    ).toOptions(entraTokenProvider: () async => 't');
    expect(sp.authentication, isA<EntraTokenAuthentication>());
    final upn =
        const ConnectionProfile(
              server: 's',
              authKind: AuthKind.ntlm,
              userName: 'alice@corp.com',
            ).toOptions(password: 'p').authentication
            as NtlmAuthentication;
    expect((upn.domain, upn.userName), ('', 'alice@corp.com'));
  });
}
