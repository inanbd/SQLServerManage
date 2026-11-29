import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sqlserver_entra/sqlserver_entra.dart';

import '../auth/entra_auth.dart';
import '../data/providers.dart';
import '../security/secret_store.dart';
import '../workspace/connected_server.dart';
import '../workspace/workspace.dart';
import 'connection_profile.dart';

/// Secrets typed by the user for one connection attempt.
class ConnectSecrets {
  const ConnectSecrets({
    this.password = '',
    this.clientSecret = '',
    this.accessToken = '',
  });

  final String password;
  final String clientSecret;
  final String accessToken;

  /// The secret "Remember" applies to for [kind], if any.
  String rememberable(AuthKind kind) => switch (kind) {
    AuthKind.sqlServer || AuthKind.ntlm => password,
    AuthKind.entraServicePrincipal => clientSecret,
    _ => '',
  };

  static ConnectSecrets forKind(AuthKind kind, String secret) => switch (kind) {
    AuthKind.entraServicePrincipal => ConnectSecrets(clientSecret: secret),
    AuthKind.entraToken => ConnectSecrets(accessToken: secret),
    _ => ConnectSecrets(password: secret),
  };
}

/// A successful connection, plus a non-fatal warning to show (e.g. the
/// keychain was unavailable so the password was not remembered).
class ConnectOutcome {
  const ConnectOutcome(this.server, {this.warning});

  final ConnectedServer server;
  final String? warning;
}

/// Connects profiles: Entra sign-in, session, recents and keychain.
/// Shared by the Connect dialog and Registered Servers.
class ConnectionService {
  ConnectionService(this._ref);

  final Ref _ref;

  SecretStore get _secrets => _ref.read(secretStoreProvider);

  /// Signs in if needed, opens the Object Explorer session, remembers the
  /// profile, and stores or forgets its secret per
  /// [ConnectionProfile.rememberSecret]. The returned server is not yet
  /// added to the workspace.
  Future<ConnectOutcome> connect(
    ConnectionProfile profile,
    ConnectSecrets secrets, {
    EntraInteraction? interaction,
    EntraCancellation? cancellation,
    bool silentOnly = false,
  }) async {
    var effective = profile;
    String? account;
    Future<String> Function()? tokenProvider;
    if (profile.authKind.usesEntraConfig) {
      final signIn = await _ref
          .read(entraAuthenticatorProvider)
          .signIn(
            profile,
            clientSecret: secrets.clientSecret,
            interaction: interaction,
            cancellation: cancellation,
            silentOnly: silentOnly,
          );
      account = signIn.account;
      tokenProvider = signIn.tokenProvider;
      // Remember which account signed in so the next connect is silent.
      if (profile.authKind.isEntraUserFlow && account.isNotEmpty) {
        effective = profile.copyWith(userName: account);
      }
    }

    final options = effective.toOptions(
      password: secrets.password,
      accessToken: secrets.accessToken,
      entraTokenProvider: tokenProvider,
    );
    final session = await _ref.read(sessionFactoryProvider).open(options);
    final warning = await saveSecret(
      effective,
      secrets.rememberable(effective.authKind),
    );
    await _ref.read(recentConnectionsStoreProvider).remember(effective);
    final server = ConnectedServer(
      id: _ref.read(workspaceProvider.notifier).newServerId(),
      profile: effective,
      options: options,
      explorerSession: session,
      accountName: account,
    );
    return ConnectOutcome(server, warning: warning);
  }

  /// Stores [secret] for [profile] if it asks to be remembered, otherwise
  /// removes any stored one. Returns a warning when the keychain failed.
  Future<String?> saveSecret(ConnectionProfile profile, String secret) async {
    if (!profile.authKind.hasRememberableSecret) return null;
    try {
      if (profile.rememberSecret && secret.isNotEmpty) {
        await _secrets.write(profile.secretKey, secret);
      } else {
        await _secrets.delete(profile.secretKey);
      }
      return null;
    } on SecretStoreUnavailable catch (e) {
      return profile.rememberSecret
          ? 'Password not remembered: ${e.message}'
          : null;
    }
  }

  /// The remembered secret for [profile], or `null`.
  Future<String?> loadSecret(ConnectionProfile profile) async {
    if (!profile.rememberSecret || !profile.authKind.hasRememberableSecret) {
      return null;
    }
    try {
      return await _secrets.read(profile.secretKey);
    } on SecretStoreUnavailable {
      return null;
    }
  }

  /// Forgets the stored secret of [profile] (e.g. registration deleted).
  Future<void> forgetSecret(ConnectionProfile profile) async {
    try {
      await _secrets.delete(profile.secretKey);
    } on SecretStoreUnavailable {
      // Nothing to do.
    }
  }

  /// Opens and closes a session to check the settings ("Test" button).
  Future<void> test(
    ConnectionProfile profile,
    ConnectSecrets secrets, {
    EntraInteraction? interaction,
    EntraCancellation? cancellation,
  }) async {
    Future<String> Function()? provider;
    if (profile.authKind.usesEntraConfig) {
      final signIn = await _ref
          .read(entraAuthenticatorProvider)
          .signIn(
            profile,
            clientSecret: secrets.clientSecret,
            interaction: interaction,
            cancellation: cancellation,
          );
      provider = signIn.tokenProvider;
    }
    final options = profile.toOptions(
      password: secrets.password,
      accessToken: secrets.accessToken,
      entraTokenProvider: provider,
    );
    final session = await _ref.read(sessionFactoryProvider).open(options);
    await session.close();
  }
}

final connectionServiceProvider = Provider<ConnectionService>(
  ConnectionService.new,
);
