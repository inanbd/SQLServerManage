import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_manage/src/app/app.dart';
import 'package:sqlserver_manage/src/connection/connection_profile.dart';
import 'package:sqlserver_manage/src/connection/recent_connections.dart';
import 'package:sqlserver_manage/src/data/providers.dart';
import 'package:sqlserver_manage/src/shell/main_window.dart';
import 'package:sqlserver_manage/src/workspace/connected_server.dart';
import 'package:sqlserver_manage/src/workspace/workspace.dart';

import 'fake_session.dart';

/// Pumps the whole app with a fake session factory and in-memory storage.
Future<ProviderContainer> pumpApp(
  WidgetTester tester, {
  required FakeSessionFactory factory,
  RecentConnectionsStore? recent,
  Size size = const Size(1400, 900),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(ProviderScope(
    overrides: [
      sessionFactoryProvider.overrideWithValue(factory),
      recentConnectionsStoreProvider
          .overrideWithValue(recent ?? MemoryRecentConnectionsStore()),
    ],
    child: const SqlServerManageApp(),
  ));
  await tester.pump();
  return ProviderScope.containerOf(tester.element(find.byType(MainWindow)));
}

/// Registers a server in the workspace without going through the dialog.
Future<ConnectedServer> connectDirectly(
  ProviderContainer container,
  FakeSessionFactory factory, {
  String server = 'localhost,1433',
}) async {
  final profile = ConnectionProfile(server: server, userName: 'sa');
  final options = profile.toOptions(password: 'secret');
  final session = await factory.open(options);
  final connected = ConnectedServer(
    id: container.read(workspaceProvider.notifier).newServerId(),
    profile: profile,
    options: options,
    explorerSession: session,
  );
  container.read(workspaceProvider.notifier).addServer(connected);
  return connected;
}

/// Pumps frames until async fake work has settled. `pumpAndSettle` can't be
/// used while a progress indicator animates, so pump a bounded number of
/// frames instead.
Future<void> settle(WidgetTester tester, {int frames = 20}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}
