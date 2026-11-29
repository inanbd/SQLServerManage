# sqlserver_entra

Microsoft Entra ID (Azure AD) token acquisition for **Azure SQL**, in pure
Dart (`dart:io` + `package:crypto`, no Flutter, no MSAL). The tokens are
meant for `EntraTokenAuthentication` in `packages/sqlserver_tds`.

| Flow | Method | Where it works |
|---|---|---|
| Interactive (authorization code + PKCE, loopback redirect `http://localhost:<port>`) | `acquireInteractive` | Desktop (needs a browser on the same machine) |
| Device code (RFC 8628) | `acquireByDeviceCode` | Anywhere, including phones |
| Service principal (client credentials + secret) | `acquireByClientSecret` | Anywhere |
| Refresh token / silent | `acquireByRefreshToken`, `acquireSilent` | Anywhere |

```dart
final client = EntraClient(
  config: const EntraConfig(tenant: 'contoso.com'), // default: organizations
  cache: myKeychainBackedCache,                     // default: in memory
);

// Reuse a previous sign-in if possible, otherwise ask the user.
final token = await client.acquireSilent('alice@contoso.com') ??
    await client.acquireByDeviceCode(onCode: (info) => print(info.message));

final conn = await SqlConnection.connect(ConnectionOptions(
  server: 'contoso.database.windows.net',
  authentication: EntraTokenAuthentication(() async =>
      (await client.acquireSilent(token.account!.username))!.accessToken),
));
```

## Configuration

- **Scope:** `https://database.windows.net//.default` (the double slash is
  correct), plus `offline_access openid profile` for user flows so a
  refresh token and the account name come back.
- **Authority:** `https://login.microsoftonline.com` by default; set
  `EntraConfig.authority` for sovereign clouds.
- **Tenant:** `organizations` by default (any work or school account).
  `common`, a tenant id, or a verified domain also work. A service principal
  needs a real tenant.
- **Client ID:** defaults to `2fd908ad-0664-4344-b9be-cd3e8b574c38`, the
  public client Microsoft.Data.SqlClient uses for its interactive and device
  code flows. Organisations that prefer their own app registration can
  create a *public client* with redirect URI `http://localhost` and the
  Azure SQL Database `user_impersonation` permission, then set
  `EntraConfig.clientId`.

## Token cache

`TokenCache` stores JSON entries keyed by authority, tenant, client, scope
and account (`tokenCacheKey`). Entries contain refresh tokens, so a
persistent implementation must use secure storage (the app uses the OS
keychain). `acquireSilent` returns a cached access token while it has more
than 5 minutes left, renews it with the refresh token otherwise, and
returns `null`, clearing the entry, when Entra answers
`invalid_grant`/`interaction_required`.

## Errors

- `EntraAuthException`: Entra rejected the request. It carries `error`,
  `description`, `statusCode`, `correlationId` and `aadstsCode` (for example
  `AADSTS7000215`).
- `EntraAuthCancelled`: cancelled through `EntraCancellation`, or the user
  declined.
- `EntraAuthTimeout`: the device code expired, or the browser never
  redirected back.
- `EntraTransportException`: a network failure.

Claims are read from the id token (or access token) **without verifying
the signature**, for display only. The token itself is validated by
SQL Server.

## Tests

```bash
dart test
```

All flows are tested against a local mock authority (no network). They
cover:
- device code: pending, slow_down, expiry, decline and cancel;
- PKCE: verifier/challenge pair, state mismatch, errors and timeout;
- client credentials and AADSTS error mapping;
- refresh and silent renewal.

Against the real `login.microsoftonline.com`, only these steps were
checked: the device code request is accepted, and the authorize URL
(loopback redirect, scopes, PKCE) loads without an error. A complete
sign-in has **not** been tested against Azure.
