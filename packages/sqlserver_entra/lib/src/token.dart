import 'dart:convert';

/// Who a token was issued to, read from the id token (or access token)
/// claims. The claims are **not** verified: use them for display only.
class EntraAccount {
  const EntraAccount({
    required this.username,
    this.tenantId,
    this.objectId,
    this.name,
  });

  /// `preferred_username`/`upn`/`email` for users, the application id for
  /// service principals.
  final String username;
  final String? tenantId;
  final String? objectId;
  final String? name;

  /// Builds an account from JWT claims, or `null` if none identify one.
  static EntraAccount? fromClaims(Map<String, Object?> claims) {
    String? str(String key) {
      final v = claims[key];
      return v is String && v.isNotEmpty ? v : null;
    }

    final username = str('preferred_username') ??
        str('upn') ??
        str('email') ??
        str('unique_name') ??
        str('appid') ??
        str('azp');
    if (username == null) return null;
    return EntraAccount(
      username: username,
      tenantId: str('tid'),
      objectId: str('oid'),
      name: str('name'),
    );
  }

  Map<String, Object?> toJson() => {
        'username': username,
        if (tenantId != null) 'tid': tenantId,
        if (objectId != null) 'oid': objectId,
        if (name != null) 'name': name,
      };

  static EntraAccount fromJson(Map<String, Object?> json) => EntraAccount(
        username: json['username'] as String? ?? '',
        tenantId: json['tid'] as String?,
        objectId: json['oid'] as String?,
        name: json['name'] as String?,
      );

  @override
  String toString() => username;
}

/// An access token for the resource, with what is needed to renew it.
class EntraToken {
  const EntraToken({
    required this.accessToken,
    required this.expiresAt,
    this.refreshToken,
    this.account,
  });

  final String accessToken;

  /// UTC expiry of [accessToken].
  final DateTime expiresAt;

  /// Present for user flows that requested `offline_access`.
  final String? refreshToken;
  final EntraAccount? account;

  /// Whether the access token is still usable for at least [margin].
  bool isValid(DateTime now, {Duration margin = const Duration(minutes: 5)}) =>
      now.toUtc().add(margin).isBefore(expiresAt);

  EntraToken copyWith({String? refreshToken, EntraAccount? account}) =>
      EntraToken(
        accessToken: accessToken,
        expiresAt: expiresAt,
        refreshToken: refreshToken ?? this.refreshToken,
        account: account ?? this.account,
      );

  Map<String, Object?> toJson() => {
        'access_token': accessToken,
        'expires_at': expiresAt.toUtc().toIso8601String(),
        if (refreshToken != null) 'refresh_token': refreshToken,
        if (account != null) 'account': account!.toJson(),
      };

  static EntraToken fromJson(Map<String, Object?> json) {
    final account = json['account'];
    return EntraToken(
      accessToken: json['access_token'] as String? ?? '',
      expiresAt:
          DateTime.tryParse(json['expires_at'] as String? ?? '')?.toUtc() ??
              DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      refreshToken: json['refresh_token'] as String?,
      account: account is Map<String, Object?>
          ? EntraAccount.fromJson(account)
          : null,
    );
  }

  /// Builds a token from a successful token-endpoint response.
  static EntraToken fromResponse(Map<String, Object?> body, DateTime now,
      {EntraAccount? fallbackAccount}) {
    final access = body['access_token'];
    if (access is! String || access.isEmpty) {
      throw const FormatException('Token response has no access_token.');
    }
    final expiresIn = switch (body['expires_in']) {
      final int v => v,
      final String v => int.tryParse(v) ?? 3600,
      final num v => v.toInt(),
      _ => 3600,
    };
    final idToken = body['id_token'];
    final account = (idToken is String
            ? EntraAccount.fromClaims(decodeJwtClaims(idToken))
            : null) ??
        EntraAccount.fromClaims(decodeJwtClaims(access)) ??
        fallbackAccount;
    final refresh = body['refresh_token'];
    return EntraToken(
      accessToken: access,
      expiresAt: now.toUtc().add(Duration(seconds: expiresIn)),
      refreshToken: refresh is String && refresh.isNotEmpty ? refresh : null,
      account: account,
    );
  }
}

/// Decodes the payload of a JWT without verifying it. Returns an empty map
/// for anything that is not a well-formed JWT.
Map<String, Object?> decodeJwtClaims(String jwt) {
  final parts = jwt.split('.');
  if (parts.length < 2) return const {};
  try {
    final normalized = base64Url.normalize(parts[1]);
    final json = jsonDecode(utf8.decode(base64Url.decode(normalized)));
    return json is Map<String, Object?> ? json : const {};
  } catch (_) {
    return const {};
  }
}
