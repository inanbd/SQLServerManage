import 'package:sqlserver_tds/sqlserver_tds.dart';

import '../connection/connection_profile.dart';
import '../data/database_session.dart';
import '../object_explorer/explorer_controller.dart';

/// A server registered in the Object Explorer.
///
/// Holds the full [options] (including secrets, in memory only) so query
/// tabs can open their own sessions, and a dedicated [explorerSession] used
/// only for Object Explorer metadata queries, as SSMS does.
class ConnectedServer {
  ConnectedServer({
    required this.id,
    required this.profile,
    required this.options,
    required this.explorerSession,
    this.accountName,
  });

  final String id;
  final ConnectionProfile profile;
  final ConnectionOptions options;
  final DatabaseSession explorerSession;

  /// Signed-in Entra account (or service principal application id).
  final String? accountName;

  late final ExplorerController explorer = ExplorerController(this);

  ServerInfo get info => explorerSession.serverInfo;

  /// The login shown in the status bar.
  String get loginName => switch (profile.authKind) {
    AuthKind.entraInteractive ||
    AuthKind.entraDeviceCode ||
    AuthKind.entraToken => accountName ?? 'Entra ID',
    AuthKind.entraServicePrincipal =>
      'app ${accountName ?? profile.clientId ?? ''}'.trim(),
    AuthKind.windowsIntegrated => 'Windows',
    _ => profile.userName,
  };

  /// Server node label: `localhost,1433 (SQL Server 16.0.4135 - sa)`.
  String get explorerLabel =>
      '${profile.server} (SQL Server ${info.version} - $loginName)';

  Future<void> dispose() async {
    explorer.dispose();
    await explorerSession.close();
  }
}
