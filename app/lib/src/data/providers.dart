import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sqlserver_entra/sqlserver_entra.dart';
import 'package:url_launcher/url_launcher.dart';

import '../auth/entra_auth.dart';
import '../connection/recent_connections.dart';
import '../platform/host_platform.dart';
import '../registered_servers/registered_servers_store.dart';
import '../security/secret_store.dart';
import 'database_session.dart';

/// Opens database sessions. Tests override this with a fake.
final sessionFactoryProvider = Provider<SessionFactory>(
  (ref) => const TdsSessionFactory(),
);

/// Persists recently used connections (never passwords or tokens).
final recentConnectionsStoreProvider = Provider<RecentConnectionsStore>(
  (ref) => SharedPreferencesRecentConnectionsStore(),
);

/// Persists Registered Servers (never passwords or tokens).
final registeredServersStoreProvider = Provider<RegisteredServersStore>(
  (ref) => SharedPreferencesRegisteredServersStore(),
);

/// OS keychain for passwords, client secrets and refresh tokens.
final secretStoreProvider = Provider<SecretStore>(
  (ref) => KeychainSecretStore(),
);

/// Platform facts that decide which features are offered.
final hostPlatformProvider = Provider<HostPlatform>(
  (ref) => HostPlatform.current(),
);

/// Opens a URL in the system browser (Entra sign-in, device login page).
final browserLauncherProvider = Provider<BrowserLauncher>(
  (ref) => (uri) async {
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok) throw StateError('Could not open a browser for $uri');
  },
);

/// Entra ID sign-in, with tokens cached in the keychain.
final entraAuthenticatorProvider = Provider<EntraAuthenticator>(
  (ref) => DefaultEntraAuthenticator(
    SecretStoreTokenCache(ref.watch(secretStoreProvider)),
  ),
);
