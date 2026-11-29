import 'dart:async';

import 'package:sqlserver_entra/sqlserver_entra.dart';
import 'package:sqlserver_manage/src/auth/entra_auth.dart';
import 'package:sqlserver_manage/src/connection/connection_profile.dart';

/// Scripted Entra authenticator: no browser, no network.
///
/// Interactive sign-in "opens" [authorizeUri] through the interaction and
/// completes when [completeInteractive] is called (or immediately when
/// [autoComplete] is set). Device code sign-in shows [deviceCode] and
/// completes on [completeDeviceCode]. Cached accounts sign in silently.
class FakeEntraAuthenticator implements EntraAuthenticator {
  FakeEntraAuthenticator({
    this.account = 'alice@contoso.com',
    this.autoComplete = false,
  });

  final String account;
  final bool autoComplete;
  final Set<String> cachedAccounts = {};
  final List<(ConnectionProfile, String clientSecret)> calls = [];
  Object? failure;

  static final authorizeUri = Uri.parse(
    'https://login.microsoftonline.com/organizations/oauth2/v2.0/authorize?x=1',
  );
  static final deviceCode = DeviceCodeInfo(
    userCode: 'FAKE-CODE',
    verificationUri: Uri.parse('https://microsoft.com/devicelogin'),
    expiresIn: const Duration(minutes: 15),
    interval: const Duration(seconds: 5),
  );

  Completer<void>? _pending;

  void completeInteractive() => _pending?.complete();
  void completeDeviceCode() => _pending?.complete();

  @override
  Future<EntraSignIn> signIn(
    ConnectionProfile profile, {
    String clientSecret = '',
    EntraInteraction? interaction,
    EntraCancellation? cancellation,
    bool silentOnly = false,
  }) async {
    calls.add((profile, clientSecret));
    final error = failure;
    if (error != null) throw error;
    if (profile.authKind == AuthKind.entraServicePrincipal) {
      return EntraSignIn(
        account: profile.clientId ?? '',
        tokenProvider: () async => 'sp-token',
      );
    }
    final hint = profile.userName.toLowerCase();
    if (cachedAccounts.contains(hint)) {
      return EntraSignIn(
        account: hint,
        tokenProvider: () async => 'cached-token',
      );
    }
    if (silentOnly) throw const EntraInteractionRequired();
    final ui = interaction ?? EntraInteraction.none;
    final pending = _pending = Completer<void>();
    cancellation?.onCancel(() {
      if (!pending.isCompleted) {
        pending.completeError(const EntraAuthCancelled());
      }
    });
    if (profile.authKind == AuthKind.entraInteractive) {
      await ui.openBrowser(authorizeUri);
    } else {
      ui.showDeviceCode(deviceCode);
    }
    if (autoComplete) pending.complete();
    await pending.future;
    cachedAccounts.add(account);
    return EntraSignIn(
      account: account,
      tokenProvider: () async => 'user-token',
    );
  }
}
