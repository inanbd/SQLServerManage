import 'package:sqlserver_tds/sqlserver_tds.dart';

/// Authentication methods offered in the Connect dialog.
enum AuthKind {
  sqlServer('SQL Server Authentication', available: true),
  entraToken('Microsoft Entra ID (access token)', available: true),
  ntlm('Windows Authentication (NTLM)', available: false),
  windowsIntegrated('Windows Authentication (integrated)', available: false);

  const AuthKind(this.label, {required this.available});

  final String label;

  /// `false` for methods the driver does not implement yet.
  final bool available;

  bool get usesLogin => this == sqlServer || this == ntlm;
  bool get usesPassword => this == sqlServer || this == ntlm;
  bool get usesToken => this == entraToken;
}

/// The non-secret part of a connection: what the Connect dialog remembers.
class ConnectionProfile {
  const ConnectionProfile({
    required this.server,
    this.authKind = AuthKind.sqlServer,
    this.userName = '',
    this.database,
    this.encrypt = EncryptMode.mandatory,
    this.trustServerCertificate = false,
    this.connectTimeoutSeconds = 15,
  });

  final String server;
  final AuthKind authKind;
  final String userName;

  /// `null` means the login's default database.
  final String? database;
  final EncryptMode encrypt;
  final bool trustServerCertificate;
  final int connectTimeoutSeconds;

  /// Key used to de-duplicate recent connections.
  String get key => '${server.toLowerCase()}|${authKind.name}|'
      '${userName.toLowerCase()}';

  /// What the Object Explorer shows on the server node, e.g.
  /// `localhost,1433 (sa)`.
  String get displayName {
    final who = switch (authKind) {
      AuthKind.sqlServer || AuthKind.ntlm => userName,
      AuthKind.entraToken => 'Entra ID',
      AuthKind.windowsIntegrated => 'Windows',
    };
    return who.isEmpty ? server : '$server ($who)';
  }

  /// Builds driver options. Secrets are passed in and never stored here.
  ConnectionOptions toOptions({
    String password = '',
    String accessToken = '',
    String? database,
  }) {
    final SqlAuthentication auth = switch (authKind) {
      AuthKind.sqlServer => SqlPasswordAuthentication(userName, password),
      AuthKind.entraToken => EntraTokenAuthentication(
          () async => accessToken.trim(),
          label: 'Microsoft Entra ID (access token)',
        ),
      AuthKind.ntlm => NtlmAuthentication(
          domain: _domainOf(userName),
          userName: _userOf(userName),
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
      };

  factory ConnectionProfile.fromJson(Map<String, Object?> json) {
    T byName<T extends Enum>(List<T> values, Object? name, T fallback) =>
        values.firstWhere((v) => v.name == name, orElse: () => fallback);
    return ConnectionProfile(
      server: json['server'] as String? ?? '',
      authKind: byName(AuthKind.values, json['auth'], AuthKind.sqlServer),
      userName: json['user'] as String? ?? '',
      database: json['database'] as String?,
      encrypt: byName(EncryptMode.values, json['encrypt'], EncryptMode.mandatory),
      trustServerCertificate: json['trust'] as bool? ?? false,
      connectTimeoutSeconds: (json['timeout'] as num?)?.toInt() ?? 15,
    );
  }

  static String _domainOf(String login) {
    final i = login.indexOf('\\');
    return i < 0 ? '' : login.substring(0, i);
  }

  static String _userOf(String login) {
    final i = login.indexOf('\\');
    return i < 0 ? login : login.substring(i + 1);
  }
}
