import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlserver_manage/src/connection/connection_profile.dart';
import 'package:sqlserver_manage/src/data/providers.dart';
import 'package:sqlserver_manage/src/registered_servers/registered_servers_controller.dart';
import 'package:sqlserver_manage/src/registered_servers/registered_servers_store.dart';
import 'package:sqlserver_manage/src/security/secret_store.dart';
import 'package:sqlserver_manage/src/shell/sidebar.dart';
import 'package:sqlserver_manage/src/workspace/workspace.dart';
import 'package:sqlserver_tds/sqlserver_tds.dart';

import 'support/fake_session.dart';
import 'support/test_app.dart';

const _p1 = ConnectionProfile(server: 'db1', userName: 'sa');
const _p2 = ConnectionProfile(server: 'db2', userName: 'sa');

void main() {
  group('controller', () {
    late MemoryRegisteredServersStore store;
    late ProviderContainer container;

    setUp(() {
      store = MemoryRegisteredServersStore();
      container = ProviderContainer(
        overrides: [registeredServersStoreProvider.overrideWithValue(store)],
      );
    });
    tearDown(() => container.dispose());

    RegisteredServersNotifier notifier() =>
        container.read(registeredServersProvider.notifier);
    Future<RegisteredServersData> data() =>
        container.read(registeredServersProvider.future);

    test('starts with a default group', () async {
      final d = await data();
      expect(d.groups.single.name, RegisteredServersNotifier.defaultGroupName);
      expect(store.saves, 0); // nothing saved until something changes
    });

    test('CRUD and moves are persisted', () async {
      final local = (await data()).groups.single.id;
      final prod = await notifier().addGroup('Production');
      final s1 = await notifier().addServer(local, _p1, name: 'Dev box');
      final s2 = await notifier().addServer(prod, _p2);
      expect(s2.name, 'db2'); // defaults to the server name

      await notifier().renameGroup(prod, 'Prod');
      await notifier().moveServer(s1.id, prod);
      await notifier().updateServer(s1.copyWith(description: 'primary'));

      var d = (await data()).groups;
      expect(d.map((g) => g.name), [
        RegisteredServersNotifier.defaultGroupName,
        'Prod',
      ]);
      expect(d.first.servers, isEmpty);
      expect(d.last.servers.map((s) => s.name), ['db2', 'Dev box']);
      expect(d.last.servers.last.description, 'primary');

      // A new container (next launch) loads the same data from the store.
      final reloaded = ProviderContainer(
        overrides: [registeredServersStoreProvider.overrideWithValue(store)],
      );
      addTearDown(reloaded.dispose);
      d = (await reloaded.read(registeredServersProvider.future)).groups;
      expect(d.last.servers.map((s) => s.profile.server), ['db2', 'db1']);

      await notifier().deleteServer(s2.id);
      await notifier().deleteGroup(prod);
      d = (await data()).groups;
      expect(d.single.name, RegisteredServersNotifier.defaultGroupName);
    });

    test('stored JSON is versioned and holds no secrets', () async {
      final local = (await data()).groups.single.id;
      await notifier().addServer(local, _p1.copyWith(rememberSecret: true));
      final json = store.data!.toJson();
      expect(json['version'], RegisteredServersData.schemaVersion);
      expect(jsonEncode(json), isNot(contains('password')));
      // Unknown future versions are not misread.
      expect(
        RegisteredServersData.fromJson({'version': 99, 'groups': []}),
        isNull,
      );
    });

    test('shared preferences store round-trips', () async {
      SharedPreferences.setMockInitialValues({});
      final prefsStore = SharedPreferencesRegisteredServersStore();
      expect(await prefsStore.load(), isNull);
      await prefsStore.save(
        RegisteredServersData([
          ServerGroup(
            id: 'g',
            name: 'G',
            servers: [const RegisteredServer(id: 's', name: 'S', profile: _p1)],
          ),
        ]),
      );
      final loaded = await prefsStore.load();
      expect(loaded!.groups.single.servers.single.profile.server, 'db1');
    });
  });

  group('panel', () {
    Future<void> openPanel(WidgetTester tester) async {
      await tester.tap(find.byKey(const Key('sidebar.registeredServers')));
      await settle(tester);
    }

    testWidgets('create a group, register a server and connect it silently '
        'with the remembered password', (tester) async {
      final factory = FakeSessionFactory();
      final secrets = MemorySecretStore();
      final store = MemoryRegisteredServersStore();
      final container = await pumpApp(
        tester,
        factory: factory,
        secrets: secrets,
        registered: store,
      );
      await openPanel(tester);
      expect(find.text('No registered servers.'), findsOneWidget);

      await tester.tap(find.byKey(const Key('registered.newGroup')));
      await settle(tester);
      await tester.enterText(find.byKey(const Key('prompt.field')), 'Prod');
      await tester.tap(find.byKey(const Key('prompt.ok')));
      await settle(tester);
      expect(find.text('Prod (0)'), findsOneWidget);

      await tester.tap(find.byKey(const Key('registered.register')));
      await settle(tester);
      expect(find.text('New Server Registration'), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('register.name')),
        'Orders DB',
      );
      await tester.enterText(
        find.byKey(const Key('connect.server')),
        'db1,1433',
      );
      await tester.enterText(find.byKey(const Key('connect.login')), 'sa');
      await tester.enterText(find.byKey(const Key('connect.password')), 'pw');
      await tester.tap(find.byKey(const Key('connect.remember')));
      // Put it in the new group.
      await tester.tap(find.byKey(const Key('register.group')));
      await settle(tester);
      await tester.tap(find.text('Prod').last);
      await settle(tester);
      await tester.tap(find.byKey(const Key('register.save')));
      await settle(tester);

      expect(factory.opened, isEmpty); // saving does not connect
      expect(find.text('Prod (1)'), findsOneWidget);
      expect(find.text('Orders DB'), findsOneWidget);
      final saved = store.data!.groups.last.servers.single;
      expect(secrets.values[saved.profile.secretKey], 'pw');

      // Double-click connects using the stored password, no dialog.
      await tester.tap(find.text('Orders DB'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.text('Orders DB'));
      await settle(tester);
      expect(find.text('Connect to Server'), findsNothing);
      final options = factory.opened.single;
      expect(options.server, 'db1,1433');
      expect(
        (options.authentication as SqlPasswordAuthentication).password,
        'pw',
      );
      expect(container.read(workspaceProvider).servers, hasLength(1));
      expect(container.read(sidebarTabProvider), SidebarTab.objectExplorer);
    });

    testWidgets(
      'without a stored password the Connect dialog opens prefilled',
      (tester) async {
        final store = MemoryRegisteredServersStore(
          RegisteredServersData([
            ServerGroup(
              id: 'g',
              name: 'Local',
              servers: [
                const RegisteredServer(id: 's', name: 'Box', profile: _p2),
              ],
            ),
          ]),
        );
        await pumpApp(tester, factory: FakeSessionFactory(), registered: store);
        await openPanel(tester);
        await tester.tap(find.text('Box'));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(find.text('Box'));
        await settle(tester);
        expect(find.text('Connect to Server'), findsOneWidget);
        final server = tester.widget<TextField>(
          find.descendant(
            of: find.byKey(const Key('connect.server')),
            matching: find.byType(TextField),
          ),
        );
        expect(server.controller!.text, 'db2');
      },
    );

    testWidgets('move between groups and delete through the menu', (
      tester,
    ) async {
      final secrets = MemorySecretStore();
      final remembered = _p1.copyWith(rememberSecret: true);
      secrets.values[remembered.secretKey] = 'pw';
      final store = MemoryRegisteredServersStore(
        RegisteredServersData([
          ServerGroup(
            id: 'a',
            name: 'Alpha',
            servers: [
              RegisteredServer(id: 's', name: 'Box', profile: remembered),
            ],
          ),
          const ServerGroup(id: 'b', name: 'Beta'),
        ]),
      );
      await pumpApp(
        tester,
        factory: FakeSessionFactory(),
        registered: store,
        secrets: secrets,
      );
      await openPanel(tester);

      Future<void> menuOf(String label) async {
        final row = find
            .ancestor(of: find.text(label), matching: find.byType(InkWell))
            .first;
        await tester.tap(
          find.descendant(of: row, matching: find.byIcon(Icons.more_vert)),
        );
        await settle(tester);
      }

      await menuOf('Box');
      await tester.tap(find.text('Move to Beta'));
      await settle(tester);
      expect(find.text('Alpha (0)'), findsOneWidget);
      expect(find.text('Beta (1)'), findsOneWidget);
      expect(store.data!.groups.last.servers.single.id, 's');

      await menuOf('Box');
      await tester.tap(find.text('Delete'));
      await settle(tester);
      await tester.tap(find.byKey(const Key('confirm.ok')));
      await settle(tester);
      expect(find.text('Box'), findsNothing);
      expect(store.data!.groups.every((g) => g.servers.isEmpty), isTrue);
      // Its remembered password is removed with it.
      expect(secrets.values, isEmpty);
    });

    testWidgets('Object Explorer "Register…" prefills the registration', (
      tester,
    ) async {
      final factory = FakeSessionFactory();
      final store = MemoryRegisteredServersStore();
      final container = await pumpApp(
        tester,
        factory: factory,
        registered: store,
      );
      await connectDirectly(container, factory, server: 'db9');
      await settle(tester);

      await tester.tap(
        find.textContaining('db9 (SQL Server'),
        buttons: kSecondaryButton,
      );
      await settle(tester);
      await tester.tap(find.text('Register…'));
      await settle(tester);
      expect(find.text('New Server Registration'), findsOneWidget);
      await tester.tap(find.byKey(const Key('register.save')));
      await settle(tester);

      final saved = store.data!.groups.single.servers.single;
      expect(
        (saved.name, saved.profile.server, saved.profile.userName),
        ('db9', 'db9', 'sa'),
      );
    });
  });
}
