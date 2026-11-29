import 'dart:convert';

import 'config.dart';
import 'token.dart';

/// Stores tokens between sign-ins so reconnects are silent.
///
/// Values are opaque JSON strings containing the access token and, for
/// user flows, the refresh token: implementations that persist them must
/// use secure storage (OS keychain), never plain files or preferences.
abstract class TokenCache {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// Process-lifetime cache (the default).
class MemoryTokenCache implements TokenCache {
  final _entries = <String, String>{};

  @override
  Future<String?> read(String key) async => _entries[key];

  @override
  Future<void> write(String key, String value) async => _entries[key] = value;

  @override
  Future<void> delete(String key) async => _entries.remove(key);

  /// Keys currently stored (for tests and diagnostics).
  Iterable<String> get keys => _entries.keys;
}

/// Cache key for a token: authority + tenant + client + account.
///
/// [account] is the user name for user flows (case-insensitive) or the
/// application id for service principals.
String tokenCacheKey(EntraConfig config, String account) => [
      'entra',
      config.authority.toLowerCase(),
      config.tenant.toLowerCase(),
      config.clientId.toLowerCase(),
      config.resourceScope,
      account.toLowerCase(),
    ].join('|');

extension TokenCacheJson on TokenCache {
  Future<EntraToken?> readToken(String key) async {
    final raw = await read(key);
    if (raw == null) return null;
    try {
      final json = jsonDecode(raw);
      return json is Map<String, Object?> ? EntraToken.fromJson(json) : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> writeToken(String key, EntraToken token) =>
      write(key, jsonEncode(token.toJson()));
}
