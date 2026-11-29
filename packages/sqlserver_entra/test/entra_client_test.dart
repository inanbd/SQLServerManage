import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:sqlserver_entra/sqlserver_entra.dart';
import 'package:test/test.dart';

/// Builds an unsigned JWT with [claims] (good enough for claim parsing).
String jwt(Map<String, Object?> claims) =>
    '${base64UrlNoPad(utf8.encode('{"alg":"none"}'))}.'
    '${base64UrlNoPad(utf8.encode(jsonEncode(claims)))}.sig';

/// A scripted stand-in for login.microsoftonline.com.
class MockAuthority {
  late HttpServer _server;
  final requests = <(String path, Map<String, String> form)>[];

  /// Responses for POST /token, consumed in order (status, body).
  final tokenResponses = <(int, Map<String, Object?>)>[];
  Map<String, Object?> deviceCodeResponse = {
    'device_code': 'dev-123',
    'user_code': 'ABCD-EFGH',
    'verification_uri': 'https://microsoft.com/devicelogin',
    'expires_in': 900,
    'interval': 1,
    'message': 'To sign in, use a web browser to open the page '
        'https://microsoft.com/devicelogin and enter the code ABCD-EFGH.',
  };

  String get authority => 'http://127.0.0.1:${_server.port}';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((req) async {
      final body = await utf8.decoder.bind(req).join();
      final form = Uri.splitQueryString(body);
      requests.add((req.uri.path, form));
      final (int status, Map<String, Object?> json) =
          switch (req.uri.path.split('/').last) {
        'devicecode' => (200, deviceCodeResponse),
        'token' => tokenResponses.isEmpty
            ? (500, <String, Object?>{'error': 'no_scripted_response'})
            : tokenResponses.removeAt(0),
        _ => (404, <String, Object?>{'error': 'not_found'}),
      };
      req.response
        ..statusCode = status
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(json));
      await req.response.close();
    });
  }

  Future<void> stop() => _server.close(force: true);

  List<Map<String, String>> formsFor(String endpoint) => [
        for (final (path, form) in requests)
          if (path.endsWith('/$endpoint')) form,
      ];
}

Map<String, Object?> tokenBody({
  String access = 'access-1',
  String? refresh = 'refresh-1',
  int expiresIn = 3600,
  String user = 'alice@contoso.com',
}) =>
    {
      'token_type': 'Bearer',
      'access_token': access,
      'expires_in': expiresIn,
      if (refresh != null) 'refresh_token': refresh,
      'id_token': jwt({
        'preferred_username': user,
        'tid': 'tenant-guid',
        'oid': 'object-guid',
        'name': 'Alice',
      }),
    };

(int, Map<String, Object?>) oauthError(String error,
        [String description = '', int status = 400]) =>
    (
      status,
      {
        'error': error,
        'error_description': description,
        'error_codes': [70000]
      }
    );

void main() {
  late MockAuthority authority;
  late MemoryTokenCache cache;
  var now = DateTime.utc(2026, 1, 1, 12);

  EntraClient client({EntraConfig? config}) => EntraClient(
        config: config ??
            EntraConfig(authority: authority.authority, tenant: 'contoso.com'),
        cache: cache,
        clock: () => now,
        delay: (_) async {},
      );

  setUp(() async {
    authority = MockAuthority();
    await authority.start();
    cache = MemoryTokenCache();
    now = DateTime.utc(2026, 1, 1, 12);
  });

  tearDown(() => authority.stop());

  test('config builds v2 endpoints and the Azure SQL scope', () {
    const c = EntraConfig();
    expect(c.tokenEndpoint.toString(),
        'https://login.microsoftonline.com/organizations/oauth2/v2.0/token');
    expect(c.userScopes,
        'https://database.windows.net//.default offline_access openid profile');
    expect(c.clientId, EntraConfig.defaultClientId);
  });

  group('device code', () {
    test('happy path with pending and slow_down', () async {
      authority.tokenResponses.addAll([
        oauthError('authorization_pending'),
        oauthError('slow_down'),
        oauthError('authorization_pending'),
        (200, tokenBody()),
      ]);
      DeviceCodeInfo? shown;
      final delays = <Duration>[];
      final c = EntraClient(
        config:
            EntraConfig(authority: authority.authority, tenant: 'contoso.com'),
        cache: cache,
        clock: () => now,
        delay: (d) async => delays.add(d),
      );
      final token = await c.acquireByDeviceCode(onCode: (i) => shown = i);

      expect(shown!.userCode, 'ABCD-EFGH');
      expect(shown!.verificationUri.host, 'microsoft.com');
      expect(token.accessToken, 'access-1');
      expect(token.account!.username, 'alice@contoso.com');
      expect(token.account!.tenantId, 'tenant-guid');
      // slow_down adds 5 s to the interval for the following polls.
      expect(delays, [
        const Duration(seconds: 1),
        const Duration(seconds: 1),
        const Duration(seconds: 6),
        const Duration(seconds: 6),
      ]);
      final start = authority.formsFor('devicecode').single;
      expect(start['client_id'], EntraConfig.defaultClientId);
      expect(
          start['scope'], contains('https://database.windows.net//.default'));
      final poll = authority.formsFor('token').last;
      expect(
          poll['grant_type'], 'urn:ietf:params:oauth:grant-type:device_code');
      expect(poll['device_code'], 'dev-123');
      // Cached under the signed-in account.
      expect((await c.acquireSilent('ALICE@contoso.com'))!.accessToken,
          'access-1');
    });

    test('expired_token becomes EntraAuthTimeout', () async {
      authority.tokenResponses.add(oauthError('expired_token'));
      await expectLater(client().acquireByDeviceCode(onCode: (_) {}),
          throwsA(isA<EntraAuthTimeout>()));
    });

    test('declined becomes EntraAuthCancelled', () async {
      authority.tokenResponses.add(oauthError('authorization_declined'));
      await expectLater(client().acquireByDeviceCode(onCode: (_) {}),
          throwsA(isA<EntraAuthCancelled>()));
    });

    test('deadline passes while pending', () async {
      authority.deviceCodeResponse = {
        ...authority.deviceCodeResponse,
        'expires_in': 10,
        'interval': 5,
      };
      for (var i = 0; i < 10; i++) {
        authority.tokenResponses.add(oauthError('authorization_pending'));
      }
      final c = EntraClient(
        config: EntraConfig(authority: authority.authority),
        cache: cache,
        clock: () => now,
        delay: (d) async => now = now.add(d),
      );
      await expectLater(c.acquireByDeviceCode(onCode: (_) {}),
          throwsA(isA<EntraAuthTimeout>()));
    });

    test('can be cancelled while polling', () async {
      for (var i = 0; i < 100; i++) {
        authority.tokenResponses.add(oauthError('authorization_pending'));
      }
      final cancel = EntraCancellation();
      final c = EntraClient(
        config: EntraConfig(authority: authority.authority),
        cache: cache,
        delay: (d) => Future<void>.delayed(const Duration(seconds: 30)),
      );
      final future =
          c.acquireByDeviceCode(onCode: (_) {}, cancellation: cancel);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      cancel.cancel();
      await expectLater(future, throwsA(isA<EntraAuthCancelled>()));
    });
  });

  group('interactive (PKCE)', () {
    /// Plays the browser: checks the authorize URL, then follows the
    /// redirect back to the loopback server with [state] (or the real one).
    BrowserLauncher browser(
        {String? overrideState, String? error, void Function(Uri)? inspect}) {
      return (Uri authorize) async {
        inspect?.call(authorize);
        final q = authorize.queryParameters;
        final redirect = Uri.parse(q['redirect_uri']!).replace(
          queryParameters: error != null
              ? {
                  'error': error,
                  'error_description': 'AADSTS50126: Bad.',
                  'state': q['state']!
                }
              : {'code': 'auth-code-1', 'state': overrideState ?? q['state']!},
        );
        // Like a browser, resolve localhost and follow the redirect.
        final http = HttpClient();
        final req = await http.getUrl(redirect.replace(host: '127.0.0.1'));
        final res = await req.close();
        await res.drain<void>();
        http.close();
      };
    }

    test('redeems the code with the PKCE verifier', () async {
      authority.tokenResponses.add((200, tokenBody(access: 'interactive-1')));
      late Uri seen;
      final token = await client().acquireInteractive(
        openBrowser: browser(inspect: (u) => seen = u),
        loginHint: 'alice@contoso.com',
      );
      expect(token.accessToken, 'interactive-1');

      final q = seen.queryParameters;
      expect(seen.path, '/contoso.com/oauth2/v2.0/authorize');
      expect(q['response_type'], 'code');
      expect(q['code_challenge_method'], 'S256');
      expect(q['login_hint'], 'alice@contoso.com');
      expect(q['redirect_uri'], startsWith('http://localhost:'));

      final redeem = authority.formsFor('token').single;
      expect(redeem['grant_type'], 'authorization_code');
      expect(redeem['code'], 'auth-code-1');
      expect(redeem['redirect_uri'], q['redirect_uri']);
      // The challenge is the S256 hash of the verifier we sent.
      final verifier = redeem['code_verifier']!;
      expect(verifier.length, greaterThanOrEqualTo(43));
      expect(q['code_challenge'], s256(verifier));
    });

    test('rejects a mismatched state', () async {
      await expectLater(
        client()
            .acquireInteractive(openBrowser: browser(overrideState: 'evil')),
        throwsA(isA<EntraAuthException>()
            .having((e) => e.error, 'error', 'state_mismatch')),
      );
      expect(authority.formsFor('token'), isEmpty);
    });

    test('surfaces errors returned to the redirect', () async {
      await expectLater(
        client()
            .acquireInteractive(openBrowser: browser(error: 'access_denied')),
        throwsA(isA<EntraAuthException>()
            .having((e) => e.aadstsCode, 'aadsts', 'AADSTS50126')),
      );
    });

    test('times out and can be cancelled', () async {
      await expectLater(
        client().acquireInteractive(
            openBrowser: (_) async {},
            timeout: const Duration(milliseconds: 200)),
        throwsA(isA<EntraAuthTimeout>()),
      );
      final cancel = EntraCancellation();
      final f = client()
          .acquireInteractive(openBrowser: (_) async {}, cancellation: cancel);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      cancel.cancel();
      await expectLater(f, throwsA(isA<EntraAuthCancelled>()));
    });
  });

  group('client credentials', () {
    test('acquires and caches a service principal token', () async {
      authority.tokenResponses.add((
        200,
        {
          'access_token': jwt({'appid': 'app-id-1', 'tid': 't1'}),
          'expires_in': '3599',
        }
      ));
      final c = client(
          config: EntraConfig(
              authority: authority.authority,
              tenant: 't1',
              clientId: 'app-id-1'));
      final token = await c.acquireByClientSecret('s3cret');
      expect(token.account!.username, 'app-id-1');
      expect(token.refreshToken, isNull);
      final form = authority.formsFor('token').single;
      expect(form['grant_type'], 'client_credentials');
      expect(form['client_secret'], 's3cret');
      expect(form['scope'], 'https://database.windows.net//.default');

      // Second call is served from the cache.
      await c.acquireByClientSecret('s3cret');
      expect(authority.formsFor('token'), hasLength(1));
    });

    test('maps AADSTS errors', () async {
      authority.tokenResponses.add(oauthError(
          'invalid_client',
          'AADSTS7000215: Invalid client secret provided.\r\nTrace ID: x',
          401));
      final c = client(
          config: EntraConfig(
              authority: authority.authority, tenant: 't1', clientId: 'a'));
      await expectLater(
        c.acquireByClientSecret('bad'),
        throwsA(isA<EntraAuthException>()
            .having((e) => e.aadstsCode, 'code', 'AADSTS7000215')
            .having((e) => e.statusCode, 'status', 401)
            .having((e) => e.message, 'message',
                'invalid_client: AADSTS7000215: Invalid client secret provided.')),
      );
    });
  });

  group('silent / refresh', () {
    test('renews an expired token with the refresh token', () async {
      authority.tokenResponses
        ..add((200, tokenBody(access: 'a1', refresh: 'r1')))
        ..add((200, tokenBody(access: 'a2', refresh: null)));
      final c = client();
      await c.acquireByDeviceCode(onCode: (_) {});

      // Still valid: no network.
      expect((await c.acquireSilent('alice@contoso.com'))!.accessToken, 'a1');
      expect(authority.formsFor('token'), hasLength(1));

      now = now.add(const Duration(minutes: 58)); // inside the 5 min margin
      final renewed = await c.acquireSilent('alice@contoso.com');
      expect(renewed!.accessToken, 'a2');
      // Entra omitted a new refresh token, so the old one is kept.
      expect(renewed.refreshToken, 'r1');
      final form = authority.formsFor('token').last;
      expect(form['grant_type'], 'refresh_token');
      expect(form['refresh_token'], 'r1');
    });

    test('invalid_grant clears the cache and returns null', () async {
      authority.tokenResponses
        ..add((200, tokenBody(expiresIn: 60)))
        ..add(oauthError(
            'invalid_grant', 'AADSTS700082: The refresh token has expired.'));
      final c = client();
      await c.acquireByDeviceCode(onCode: (_) {});
      expect(await c.acquireSilent('alice@contoso.com'), isNull);
      expect(cache.keys, isEmpty);
    });

    test('nothing cached returns null without network', () async {
      expect(await client().acquireSilent('bob@contoso.com'), isNull);
      expect(authority.requests, isEmpty);
    });

    test('network failure is a transport error', () async {
      final c = EntraClient(
          config: const EntraConfig(authority: 'http://127.0.0.1:1'),
          cache: cache);
      await expectLater(c.acquireByClientSecret('x'),
          throwsA(isA<EntraTransportException>()));
    });
  });

  test('token JSON round trip and JWT claim parsing', () {
    final t = EntraToken(
      accessToken: 'a',
      expiresAt: DateTime.utc(2026),
      refreshToken: 'r',
      account: const EntraAccount(username: 'u@x', tenantId: 't'),
    );
    final back = EntraToken.fromJson(t.toJson());
    expect((back.accessToken, back.refreshToken, back.account!.username),
        ('a', 'r', 'u@x'));
    expect(decodeJwtClaims('garbage'), isEmpty);
    expect(decodeJwtClaims(jwt({'upn': 'x@y'}))['upn'], 'x@y');
  });
}

/// RFC 7636 S256 challenge, computed independently of the client.
String s256(String verifier) => base64Url
    .encode(sha256.convert(ascii.encode(verifier)).bytes)
    .replaceAll('=', '');
