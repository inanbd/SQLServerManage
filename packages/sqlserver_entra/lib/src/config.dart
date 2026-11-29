/// Where and as whom to request tokens.
class EntraConfig {
  const EntraConfig({
    this.authority = defaultAuthority,
    this.tenant = defaultTenant,
    this.clientId = defaultClientId,
    this.resourceScope = azureSqlScope,
  });

  /// Entra ID cloud endpoint, e.g. `https://login.microsoftonline.com`
  /// (public cloud), `https://login.microsoftonline.us` (US Gov) or
  /// `https://login.chinacloudapi.cn` (China).
  final String authority;

  /// `organizations` (any work/school account), `common` (also personal
  /// accounts), or a tenant id / verified domain such as `contoso.com`.
  final String tenant;

  /// Public client (application) id for interactive and device code flows,
  /// or the service principal's application id for client credentials.
  final String clientId;

  /// The `.default` scope of the target resource.
  final String resourceScope;

  static const defaultAuthority = 'https://login.microsoftonline.com';
  static const defaultTenant = 'organizations';

  /// The public client id Microsoft.Data.SqlClient uses for its
  /// interactive and device code flows. Organisations can register their
  /// own public client (redirect URI `http://localhost`) and use that id.
  static const defaultClientId = '2fd908ad-0664-4344-b9be-cd3e8b574c38';

  /// Scope for Azure SQL Database / Managed Instance / Synapse SQL.
  /// The double slash is intentional: the resource URI ends with `/`.
  static const azureSqlScope = 'https://database.windows.net//.default';

  Uri endpoint(String path) {
    final base = authority.endsWith('/')
        ? authority.substring(0, authority.length - 1)
        : authority;
    return Uri.parse('$base/${Uri.encodeComponent(tenant)}/oauth2/v2.0/$path');
  }

  Uri get tokenEndpoint => endpoint('token');
  Uri get deviceCodeEndpoint => endpoint('devicecode');
  Uri get authorizeEndpoint => endpoint('authorize');

  /// Scopes for user flows: the resource plus a refresh token and
  /// basic profile claims for labelling the account.
  String get userScopes => '$resourceScope offline_access openid profile';

  EntraConfig copyWith({
    String? authority,
    String? tenant,
    String? clientId,
    String? resourceScope,
  }) =>
      EntraConfig(
        authority: authority ?? this.authority,
        tenant: tenant ?? this.tenant,
        clientId: clientId ?? this.clientId,
        resourceScope: resourceScope ?? this.resourceScope,
      );

  @override
  bool operator ==(Object other) =>
      other is EntraConfig &&
      other.authority == authority &&
      other.tenant == tenant &&
      other.clientId == clientId &&
      other.resourceScope == resourceScope;

  @override
  int get hashCode => Object.hash(authority, tenant, clientId, resourceScope);
}
