/// How a connection proves its identity to SQL Server.
///
/// The driver is pure Dart, so every method here is implemented without
/// platform libraries. See `docs/ROADMAP.md` for the status of each one.
sealed class SqlAuthentication {
  const SqlAuthentication();

  /// A short human-readable label (used in UIs and error messages).
  String get displayName;
}

/// SQL Server authentication: a login and password stored in SQL Server.
final class SqlPasswordAuthentication extends SqlAuthentication {
  const SqlPasswordAuthentication(this.userName, this.password);

  final String userName;
  final String password;

  @override
  String get displayName => 'SQL Server Authentication';
}

/// Microsoft Entra ID (Azure AD) authentication using an OAuth access token
/// for the `https://database.windows.net/` resource.
///
/// The driver does not talk to Entra itself: [tokenProvider] is called once
/// per physical connection (including Azure redirects) and must return a
/// valid bearer token. The app layer implements the interactive/device-code
/// flows and hands the token to the driver.
final class EntraTokenAuthentication extends SqlAuthentication {
  const EntraTokenAuthentication(this.tokenProvider, {this.label});

  final Future<String> Function() tokenProvider;

  /// Optional description of how the token was obtained, for display.
  final String? label;

  @override
  String get displayName => label ?? 'Microsoft Entra ID';
}

/// Windows authentication with explicit credentials, using NTLMv2.
/// Works from any operating system.
final class NtlmAuthentication extends SqlAuthentication {
  const NtlmAuthentication({
    required this.domain,
    required this.userName,
    required this.password,
  });

  final String domain;
  final String userName;
  final String password;

  @override
  String get displayName => 'Windows Authentication (NTLM)';
}

/// Windows integrated authentication as the current Windows user
/// (Kerberos/NTLM through SSPI). Only meaningful on Windows.
final class WindowsIntegratedAuthentication extends SqlAuthentication {
  const WindowsIntegratedAuthentication();

  @override
  String get displayName => 'Windows Authentication (integrated)';
}
