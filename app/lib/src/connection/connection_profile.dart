import 'package:sqlserver_entra/sqlserver_entra.dart';
import 'package:sqlserver_tds/sqlserver_tds.dart';

import '../platform/host_platform.dart';

/// Authentication methods offered in the Connect dialog.
///
/// The enum names are persisted in saved profiles: keep them stable.
enum AuthKind {
  sqlServer('SQL Server Authentication'),
  entraInteractive('Microsoft Entra ID – Interactive'),
  entraDeviceCode('Microsoft Entra ID – Device code'),
  entraServicePrincipal('Microsoft Entra ID – Service principal'),
  entraToken('Microsoft Entra ID – Access token'),
  ntlm('Windows Authentication (NTLM)'),
  windowsIntegrated('Windows Authentication (integrated)');

  const AuthKind(this.label);

  final String label;

  /// Whether this method can be used on [platform]: the browser flow needs
  /// a desktop, integrated authentication needs Windows.
  bool isSupportedOn(HostPlatform platform) => switch (this) {
    entraInteractive => platform.isDesktop,
    windowsIntegrated => platform.isWindows,
    _ => true,
  };

  bool get isEntra =>
      this == entraInteractive ||
      this == entraDeviceCode ||
      this == entraServicePrincipal ||
      this == entraToken;

  /// Entra flows that sign a user in (and can renew silently).
  bool get isEntraUserFlow =>
      this == entraInteractive || this == entraDeviceCode;

  /// Shows a login / user name field.
  bool get usesLogin => this == sqlServer || this == ntlm || isEntraUserFlow;

  /// The login field is required (it is only a hint for Entra flows).
  bool get requiresLogin => this == sqlServer || this == ntlm;

  bool get usesPassword => this == sqlServer || this == ntlm;
  bool get usesClientSecret => this == entraServicePrincipal;
  bool get usesToken => this == entraToken;

  /// A secret the user types that "Remember" can keep in the keychain.
  bool get hasRememberableSecret => usesPassword || usesClientSecret;

  /// Shows tenant and client id settings.
  bool get usesEntraConfig => isEntraUserFlow || this == entraServicePrincipal;
}

/// The non-secret part of a connection: what the app persists.
///
/// Secrets (passwords, client secrets) live in the OS keychain under
/// [secretKey] when [rememberSecret] is set; Entra refresh tokens are kept
/// there by the token cache.
class ConnectionProfile {
  const ConnectionProfile({
    required this.server,
    this.authKind = AuthKind.sqlServer,
    this.userName = '',
    this.database,
    this.encrypt = EncryptMode.mandatory,
    this.trustServerCertificate = false,
    this.connectTimeoutSeconds = 15,
    this.tenant,
    this.clientId,
    this.rememberSecret = false,
  });

  final String server;
  final AuthKind authKind;

  /// SQL login, `DOMAIN\user` for NTLM, or the Entra account (used as the
  /// login hint and to find cached tokens).
  final String userName;

  /// `null` means the login's default database.
  final String? database;
  final EncryptMode encrypt;
  final bool trustServerCertificate;
  final int connectTimeoutSeconds;

  /// Entra tenant: `null` = `organizations`.
  final String? tenant;

  /// Entra client id: public client for user flows (`null` = default), the
  /// application id for a service principal.
  final String? clientId;

  /// The password / client secret is stored in the keychain.
  final bool rememberSecret;

  /// Identity of a profile, used to de-duplicate recents and to key secrets.
  String get key => [
    server.toLowerCase(),
    authKind.name,
    userName.toLowerCase(),
    if (authKind.usesEntraConfig) (tenant ?? '').toLowerCase(),
    if (authKind.usesEntraConfig) (clientId ?? '').toLowerCase(),
  ].join('|');

  /// Keychain entry for this profile's password or client secret.
  String get secretKey => 'secret|$key';

  EntraConfig get entraConfig => EntraConfig(
    tenant: (tenant == null || tenant!.trim().isEmpty)
        ? EntraConfig.defaultTenant
        : tenant!.trim(),
    clientId: (clientId == null || clientId!.trim().isEmpty)
        ? EntraConfig.defaultClientId
        : clientId!.trim(),
  );

  /// Who the connection is for, as shown in lists, e.g.
  /// `localhost,1433 (sa)`.
  String get displayName {
    final who = switch (authKind) {
      AuthKind.sqlServer || AuthKind.ntlm => userName,
      AuthKind.entraInteractive ||
      AuthKind.entraDeviceCode => userName.isEmpty ? 'Entra ID' : userName,
      AuthKind.entraServicePrincipal => 'app ${clientId ?? ''}'.trim(),
      AuthKind.entraToken => 'Entra ID',
      AuthKind.windowsIntegrated => 'Windows',
    };
    return who.isEmpty ? server : '$server ($who)';
  }

  /// Builds driver options. Secrets are passed in and never stored here.
  ///
  /// Entra flows (other than a pasted token) need [entraTokenProvider],
  /// which returns a valid access token each time a connection is opened.
  ConnectionOptions toOptions({
    String password = '',
    String accessToken = '',
    Future<String> Function()? entraTokenProvider,
    String? database,
  }) {
    Future<String> missingToken() async =>
        throw StateError('No Entra ID sign-in for this connection.');
    final SqlAuthentication auth = switch (authKind) {
      AuthKind.sqlServer => SqlPasswordAuthentication(userName, password),
      AuthKind.entraToken => EntraTokenAuthentication(
        () async => accessToken.trim(),
        label: authKind.label,
      ),
      AuthKind.entraInteractive ||
      AuthKind.entraDeviceCode ||
      AuthKind.entraServicePrincipal => EntraTokenAuthentication(
        entraTokenProvider ?? missingToken,
        label: authKind.label,
      ),
      AuthKind.ntlm => NtlmAuthentication(
        domain: ntlmDomain(userName),
        userName: ntlmUser(userName),
        password: password,
      ),
      AuthKind.windowsIntegrated => const WindowsIntegratedAuthentication(),
    };
    final db = database ?? this.database;
    return ConnectionOptions(
      server: server,
      authentication: auth,
      database: (db == null || db.isEmpty) ? null : db,
      encrypt: encrypt,
      trustServerCertificate: trustServerCertificate,
      connectTimeout: Duration(seconds: connectTimeoutSeconds),
    );
  }

  ConnectionProfile copyWith({
    String? server,
    AuthKind? authKind,
    String? userName,
    String? database,
    bool clearDatabase = false,
    EncryptMode? encrypt,
    bool? trustServerCertificate,
    int? connectTimeoutSeconds,
    String? tenant,
    String? clientId,
    bool? rememberSecret,
  }) {
    return ConnectionProfile(
      server: server ?? this.server,
      authKind: authKind ?? this.authKind,
      userName: userName ?? this.userName,
      database: clearDatabase ? null : (database ?? this.database),
      encrypt: encrypt ?? this.encrypt,
      trustServerCertificate:
          trustServerCertificate ?? this.trustServerCertificate,
      connectTimeoutSeconds:
          connectTimeoutSeconds ?? this.connectTimeoutSeconds,
      tenant: tenant ?? this.tenant,
      clientId: clientId ?? this.clientId,
      rememberSecret: rememberSecret ?? this.rememberSecret,
    );
  }

  Map<String, Object?> toJson() => {
    'server': server,
    'auth': authKind.name,
    'user': userName,
    'database': database,
    'encrypt': encrypt.name,
    'trust': trustServerCertificate,
    'timeout': connectTimeoutSeconds,
    if (tenant != null) 'tenant': tenant,
    if (clientId != null) 'clientId': clientId,
    'remember': rememberSecret,
  };

  factory ConnectionProfile.fromJson(Map<String, Object?> json) {
    T byName<T extends Enum>(List<T> values, Object? name, T fallback) =>
        values.firstWhere((v) => v.name == name, orElse: () => fallback);
    return ConnectionProfile(
      server: json['server'] as String? ?? '',
      authKind: byName(AuthKind.values, json['auth'], AuthKind.sqlServer),
      userName: json['user'] as String? ?? '',
      database: json['database'] as String?,
      encrypt: byName(
        EncryptMode.values,
        json['encrypt'],
        EncryptMode.mandatory,
      ),
      trustServerCertificate: json['trust'] as bool? ?? false,
      connectTimeoutSeconds: (json['timeout'] as num?)?.toInt() ?? 15,
      tenant: json['tenant'] as String?,
      clientId: json['clientId'] as String?,
      rememberSecret: json['remember'] as bool? ?? false,
    );
  }

  /// `CONTOSO\alice` → `CONTOSO`; `alice@contoso.com` → `` (UPN form).
  static String ntlmDomain(String login) {
    final i = login.indexOf('\\');
    return i < 0 ? '' : login.substring(0, i);
  }

  /// `CONTOSO\alice` → `alice`; `alice@contoso.com` stays as is.
  static String ntlmUser(String login) {
    final i = login.indexOf('\\');
    return i < 0 ? login : login.substring(i + 1);
  }
}
