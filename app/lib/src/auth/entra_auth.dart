import 'package:sqlserver_entra/sqlserver_entra.dart';

import '../connection/connection_profile.dart';
import '../security/secret_store.dart';

/// UI hooks an Entra sign-in may need.
class EntraInteraction {
  const EntraInteraction({
    required this.openBrowser,
    required this.showDeviceCode,
  });

  /// Opens the sign-in page (interactive flow).
  final BrowserLauncher openBrowser;

  /// Shows the device code and URL to the user (device code flow).
  final void Function(DeviceCodeInfo info) showDeviceCode;

  /// For callers that must not show UI (e.g. reconnecting a registered
  /// server): any attempt to interact fails with [EntraInteractionRequired].
  static final none = EntraInteraction(
    openBrowser: (_) async => throw const EntraInteractionRequired(),
    showDeviceCode: (_) => throw const EntraInteractionRequired(),
  );
}

/// Silent sign-in was requested but the user has to sign in again.
class EntraInteractionRequired implements Exception {
  const EntraInteractionRequired();

  @override
  String toString() => 'Sign in to Microsoft Entra ID to continue.';
}

/// Result of a successful Entra sign-in.
class EntraSignIn {
  const EntraSignIn({required this.account, required this.tokenProvider});

  /// Signed-in user (or application id for a service principal).
  final String account;

  /// Returns a valid access token for each new physical connection,
  /// renewing silently; throws when the sign-in has expired.
  final Future<String> Function() tokenProvider;
}

/// Signs in to Entra ID for a connection profile.
abstract class EntraAuthenticator {
  /// Signs in for [profile] (an Entra kind other than access token).
  ///
  /// Uses cached tokens first. With [silentOnly], never interacts and
  /// throws [EntraInteractionRequired] if interaction would be needed.
  Future<EntraSignIn> signIn(
    ConnectionProfile profile, {
    String clientSecret = '',
    EntraInteraction? interaction,
    EntraCancellation? cancellation,
    bool silentOnly = false,
  });
}

/// Production authenticator backed by [EntraClient].
class DefaultEntraAuthenticator implements EntraAuthenticator {
  DefaultEntraAuthenticator(this.cache);

  final TokenCache cache;

  @override
  Future<EntraSignIn> signIn(
    ConnectionProfile profile, {
    String clientSecret = '',
    EntraInteraction? interaction,
    EntraCancellation? cancellation,
    bool silentOnly = false,
  }) async {
    final client = EntraClient(config: profile.entraConfig, cache: cache);
    if (profile.authKind == AuthKind.entraServicePrincipal) {
      var token = await client.acquireByClientSecret(clientSecret);
      return EntraSignIn(
        account: profile.entraConfig.clientId,
        tokenProvider: () async {
          if (!token.isValid(DateTime.now())) {
            token = await client.acquireByClientSecret(clientSecret);
          }
          return token.accessToken;
        },
      );
    }

    final hint = profile.userName.trim();
    EntraToken? token = hint.isEmpty ? null : await client.acquireSilent(hint);
    if (token == null) {
      if (silentOnly) throw const EntraInteractionRequired();
      final ui = interaction ?? EntraInteraction.none;
      token = profile.authKind == AuthKind.entraInteractive
          ? await client.acquireInteractive(
              openBrowser: ui.openBrowser,
              loginHint: hint.isEmpty ? null : hint,
              cancellation: cancellation,
            )
          : await client.acquireByDeviceCode(
              onCode: ui.showDeviceCode,
              cancellation: cancellation,
            );
    }
    final account = token.account?.username ?? hint;
    var current = token;
    return EntraSignIn(
      account: account,
      tokenProvider: () async {
        if (current.isValid(DateTime.now())) return current.accessToken;
        final renewed = account.isEmpty
            ? null
            : await client.acquireSilent(account);
        if (renewed == null) {
          throw const EntraSessionExpired();
        }
        current = renewed;
        return current.accessToken;
      },
    );
  }
}

/// The Entra sign-in behind an open server can no longer be renewed.
class EntraSessionExpired implements Exception {
  const EntraSessionExpired();

  @override
  String toString() =>
      'Your Microsoft Entra ID sign-in has expired. '
      'Reconnect the server to sign in again.';
}

/// Token cache that keeps tokens in memory and persists them (they include
/// refresh tokens) in the keychain. A missing keychain degrades to
/// memory-only caching.
class SecretStoreTokenCache implements TokenCache {
  SecretStoreTokenCache(this.store);

  final SecretStore store;
  final _memory = MemoryTokenCache();

  static String _secretKey(String key) => 'token|$key';

  @override
  Future<String?> read(String key) async {
    final cached = await _memory.read(key);
    if (cached != null) return cached;
    try {
      return await store.read(_secretKey(key));
    } on SecretStoreUnavailable {
      return null;
    }
  }

  @override
  Future<void> write(String key, String value) async {
    await _memory.write(key, value);
    try {
      await store.write(_secretKey(key), value);
    } on SecretStoreUnavailable {
      // Memory only; the user signs in again next launch.
    }
  }

  @override
  Future<void> delete(String key) async {
    await _memory.delete(key);
    try {
      await store.delete(_secretKey(key));
    } on SecretStoreUnavailable {
      // Nothing persisted.
    }
  }
}
