import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_manage/src/admin/admin_service.dart';
import 'package:sqlserver_manage/src/app/app.dart';
import 'package:sqlserver_manage/src/connection/connection_profile.dart';
import 'package:sqlserver_manage/src/connection/recent_connections.dart';
import 'package:sqlserver_manage/src/auth/entra_auth.dart';
import 'package:sqlserver_manage/src/data/providers.dart';
import 'package:sqlserver_manage/src/files/file_service.dart';
import 'package:sqlserver_manage/src/platform/host_platform.dart';
import 'package:sqlserver_manage/src/registered_servers/registered_servers_store.dart';
import 'package:sqlserver_manage/src/scripting/scripting_service.dart';
import 'package:sqlserver_manage/src/security/secret_store.dart';
import 'package:sqlserver_manage/src/shell/main_window.dart';
import 'package:sqlserver_manage/src/workspace/connected_server.dart';
import 'package:sqlserver_manage/src/workspace/workspace.dart';

import 'fake_admin.dart';
import 'fake_entra.dart';
import 'fake_files.dart';
import 'fake_scripting.dart';
import 'fake_session.dart';

/// Pumps the whole app with a fake session factory and in-memory storage.
Future<ProviderContainer> pumpApp(
  WidgetTester tester, {
  required FakeSessionFactory factory,
  RecentConnectionsStore? recent,
  SecretStore? secrets,
  RegisteredServersStore? registered,
  EntraAuthenticator? entra,
  HostPlatform platform = HostPlatform.linux,
  List<Uri>? openedUrls,
  FakeFileService? files,
  ScriptingService? scripting,
  AdminService? admin,
  Size size = const Size(1400, 900),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sessionFactoryProvider.overrideWithValue(factory),
        recentConnectionsStoreProvider.overrideWithValue(
          recent ?? MemoryRecentConnectionsStore(),
        ),
        secretStoreProvider.overrideWithValue(secrets ?? MemorySecretStore()),
        registeredServersStoreProvider.overrideWithValue(
          registered ?? MemoryRegisteredServersStore(),
        ),
        entraAuthenticatorProvider.overrideWithValue(
          entra ?? FakeEntraAuthenticator(),
        ),
        hostPlatformProvider.overrideWithValue(platform),
        fileServiceProvider.overrideWithValue(files ?? FakeFileService()),
        scriptingServiceProvider.overrideWithValue(
          scripting ?? FakeScriptingService(),
        ),
        adminServiceProvider.overrideWithValue(admin ?? FakeAdminService()),
        browserLauncherProvider.overrideWithValue(
          (uri) async => openedUrls?.add(uri),
        ),
      ],
      child: const SqlServerManageApp(),
    ),
  );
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
