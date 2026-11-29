import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'cache.dart';
import 'config.dart';
import 'errors.dart';
import 'token.dart';

/// What the user must do to finish a device code sign-in.
class DeviceCodeInfo {
  const DeviceCodeInfo({
    required this.userCode,
    required this.verificationUri,
    required this.expiresIn,
    required this.interval,
    this.verificationUriComplete,
    this.message,
  });

  /// Code to type at [verificationUri], e.g. `ABCD-EFGH`.
  final String userCode;
  final Uri verificationUri;

  /// Optional URI with the code pre-filled.
  final Uri? verificationUriComplete;
  final Duration expiresIn;
  final Duration interval;

  /// Ready-made instruction text from Entra ID.
  final String? message;
}

/// Opens [uri] in the user's browser (desktop: system browser).
typedef BrowserLauncher = Future<void> Function(Uri uri);

/// Acquires Entra ID access tokens for Azure SQL.
///
/// Tokens are cached in [cache] under [tokenCacheKey] so [acquireSilent]
/// can renew them with the refresh token until it stops working.
class EntraClient {
  EntraClient({
    this.config = const EntraConfig(),
    TokenCache? cache,
    HttpClient? httpClient,
    DateTime Function()? clock,
    Future<void> Function(Duration)? delay,
    Random? random,
  })  : cache = cache ?? MemoryTokenCache(),
        _http = httpClient ?? HttpClient(),
        _clock = clock ?? DateTime.now,
        _delay = delay ?? Future<void>.delayed,
        _random = random ?? Random.secure();

  final EntraConfig config;
  final TokenCache cache;
  final HttpClient _http;
  final DateTime Function() _clock;
  final Future<void> Function(Duration) _delay;
  final Random _random;

  DateTime get _now => _clock().toUtc();

  // ------------------------------------------------------------- silent

  /// Returns a cached token for [account] if it is still valid, renewing it
  /// with the cached refresh token when needed. Returns `null` when there is
  /// nothing usable in the cache (interactive sign-in required).
  Future<EntraToken?> acquireSilent(String account) async {
    final key = tokenCacheKey(config, account);
    final cached = await cache.readToken(key);
    if (cached == null) return null;
    if (cached.isValid(_now)) return cached;
    final refresh = cached.refreshToken;
    if (refresh == null) return null;
    try {
      return await acquireByRefreshToken(refresh,
          fallbackAccount: cached.account);
    } on EntraAuthException catch (e) {
      if (e.requiresInteraction) {
        await cache.delete(key);
        return null;
      }
      rethrow;
    }
  }

  /// Redeems [refreshToken] for a new access token (and refresh token).
  Future<EntraToken> acquireByRefreshToken(String refreshToken,
      {EntraAccount? fallbackAccount}) async {
    final body = await _postForm(config.tokenEndpoint, {
      'grant_type': 'refresh_token',
      'client_id': config.clientId,
      'refresh_token': refreshToken,
      'scope': config.userScopes,
    });
    var token =
        EntraToken.fromResponse(body, _now, fallbackAccount: fallbackAccount);
    // Entra may omit a new refresh token; keep using the old one.
    if (token.refreshToken == null) {
      token = token.copyWith(refreshToken: refreshToken);
    }
    return _store(token);
  }

  /// Forgets the cached token for [account].
  Future<void> signOut(String account) =>
      cache.delete(tokenCacheKey(config, account));

  // --------------------------------------------------------- device code

  /// Device code flow (RFC 8628): works on any device, including phones and
  /// machines without a browser. [onCode] tells the user what to do; the
  /// future completes once they finish signing in elsewhere.
  Future<EntraToken> acquireByDeviceCode({
    required void Function(DeviceCodeInfo info) onCode,
    EntraCancellation? cancellation,
  }) async {
    final start = await _postForm(config.deviceCodeEndpoint, {
      'client_id': config.clientId,
      'scope': config.userScopes,
    });
    final deviceCode = start['device_code'] as String?;
    final userCode = start['user_code'] as String?;
    final verification =
        (start['verification_uri'] ?? start['verification_url']) as String?;
    if (deviceCode == null || userCode == null || verification == null) {
      throw const EntraTransportException(
          'Unexpected device code response from Entra ID.');
    }
    int seconds(Object? v, int fallback) => switch (v) {
          final int i => i,
          final String s => int.tryParse(s) ?? fallback,
          final num n => n.toInt(),
          _ => fallback,
        };
    final expiresIn = Duration(seconds: seconds(start['expires_in'], 900));
    var interval = Duration(seconds: seconds(start['interval'], 5));
    final complete = start['verification_uri_complete'] as String?;
    onCode(DeviceCodeInfo(
      userCode: userCode,
      verificationUri: Uri.parse(verification),
      verificationUriComplete: complete == null ? null : Uri.parse(complete),
      expiresIn: expiresIn,
      interval: interval,
      message: start['message'] as String?,
    ));

    final deadline = _now.add(expiresIn);
    while (true) {
      cancellation?.throwIfCancelled();
      await _cancellableDelay(interval, cancellation);
      cancellation?.throwIfCancelled();
      if (!_now.isBefore(deadline)) {
        throw const EntraAuthTimeout(
            'The device code expired before sign-in completed.');
      }
      try {
        final body = await _postForm(config.tokenEndpoint, {
          'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
          'client_id': config.clientId,
          'device_code': deviceCode,
        });
        return await _store(EntraToken.fromResponse(body, _now));
      } on EntraAuthException catch (e) {
        switch (e.error) {
          case 'authorization_pending':
            continue;
          case 'slow_down':
            interval += const Duration(seconds: 5);
            continue;
          case 'expired_token' || 'code_expired':
            throw const EntraAuthTimeout(
                'The device code expired before sign-in completed.');
          case 'authorization_declined' || 'access_denied':
            throw const EntraAuthCancelled();
          default:
            rethrow;
        }
      }
    }
  }

  Future<void> _cancellableDelay(Duration d, EntraCancellation? cancellation) {
    if (cancellation == null) return _delay(d);
    final done = Completer<void>();
    cancellation.onCancel(() {
      if (!done.isCompleted) done.complete();
    });
    _delay(d).then((_) {
      if (!done.isCompleted) done.complete();
    });
    return done.future;
  }

  // ------------------------------------------------------ interactive

  /// Authorization code flow with PKCE and a loopback redirect: listens on
  /// `http://localhost:<port>`, opens the sign-in page with
  /// [openBrowser], and waits for Entra ID to redirect back.
  ///
  /// Desktop only (needs a browser on the same machine).
  Future<EntraToken> acquireInteractive({
    required BrowserLauncher openBrowser,
    String? loginHint,
    String prompt = 'select_account',
    Duration timeout = const Duration(minutes: 5),
    EntraCancellation? cancellation,
  }) async {
    final verifier = _randomString(32);
    final challenge =
        base64UrlNoPad(sha256.convert(ascii.encode(verifier)).bytes);
    final state = _randomString(16);

    final server = await _LoopbackServer.start();
    try {
      final redirectUri = 'http://localhost:${server.port}';
      final authorize = config.authorizeEndpoint.replace(queryParameters: {
        'client_id': config.clientId,
        'response_type': 'code',
        'redirect_uri': redirectUri,
        'response_mode': 'query',
        'scope': config.userScopes,
        'state': state,
        'code_challenge': challenge,
        'code_challenge_method': 'S256',
        'prompt': prompt,
        if (loginHint != null && loginHint.isNotEmpty) 'login_hint': loginHint,
      });

      final callback = server.waitForCallback(state)
        // The redirect may fail while openBrowser is still running; mark the
        // error handled here, it is rethrown by the await below.
        ..ignore();
      cancellation?.onCancel(() => server.cancel());
      await openBrowser(authorize);
      final code = await callback.timeout(timeout, onTimeout: () {
        throw const EntraAuthTimeout(
            'The browser did not return to the app in time.');
      });

      final body = await _postForm(config.tokenEndpoint, {
        'grant_type': 'authorization_code',
        'client_id': config.clientId,
        'code': code,
        'redirect_uri': redirectUri,
        'code_verifier': verifier,
        'scope': config.userScopes,
      });
      return await _store(EntraToken.fromResponse(body, _now));
    } finally {
      await server.close();
    }
  }

  // --------------------------------------------- client credentials

  /// Service principal sign-in with a client secret. [config.clientId] is the
  /// application id and [config.tenant] must be a real tenant (not
  /// `organizations`/`common`).
  Future<EntraToken> acquireByClientSecret(String clientSecret) async {
    final key = tokenCacheKey(config, config.clientId);
    final cached = await cache.readToken(key);
    if (cached != null && cached.isValid(_now)) return cached;
    final body = await _postForm(config.tokenEndpoint, {
      'grant_type': 'client_credentials',
      'client_id': config.clientId,
      'client_secret': clientSecret,
      'scope': config.resourceScope,
    });
    final token = EntraToken.fromResponse(body, _now,
        fallbackAccount: EntraAccount(username: config.clientId));
    // Service principals are cached under their application id.
    await cache.writeToken(key, token);
    return token;
  }

  // ----------------------------------------------------------- helpers

  Future<EntraToken> _store(EntraToken token) async {
    final account = token.account?.username;
    if (account != null && account.isNotEmpty) {
      await cache.writeToken(tokenCacheKey(config, account), token);
    }
    return token;
  }

  String _randomString(int bytes) =>
      base64UrlNoPad(List<int>.generate(bytes, (_) => _random.nextInt(256)));

  Future<Map<String, Object?>> _postForm(
      Uri uri, Map<String, String> fields) async {
    final HttpClientResponse response;
    final String text;
    try {
      final request = await _http.postUrl(uri);
      request.headers.contentType =
          ContentType('application', 'x-www-form-urlencoded', charset: 'utf-8');
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      request.write(Uri(queryParameters: fields).query);
      response = await request.close();
      text = await response.transform(utf8.decoder).join();
    } on SocketException catch (e) {
      throw EntraTransportException(
          'Could not reach ${uri.host}: ${e.message}', e);
    } on HttpException catch (e) {
      throw EntraTransportException('HTTP error talking to ${uri.host}.', e);
    }
    Map<String, Object?> body;
    try {
      final decoded = text.isEmpty ? const {} : jsonDecode(text);
      body = decoded is Map<String, Object?> ? decoded : const {};
    } on FormatException {
      body = const {};
    }
    final error = body['error'];
    if (response.statusCode >= 400 || error is String) {
      throw EntraAuthException(
        error: error is String ? error : 'http_${response.statusCode}',
        description: body['error_description'] as String? ??
            (body.isEmpty && text.isNotEmpty ? text : null),
        statusCode: response.statusCode,
        correlationId: body['correlation_id'] as String?,
        errorCodes: [
          for (final c in (body['error_codes'] as List<Object?>? ?? const []))
            if (c is int) c,
        ],
      );
    }
    return body;
  }

  void close() => _http.close(force: true);
}

String base64UrlNoPad(List<int> bytes) =>
    base64Url.encode(bytes).replaceAll('=', '');

/// One-shot loopback HTTP server that receives the authorization code.
class _LoopbackServer {
  _LoopbackServer._(this._v4, this._v6);

  static Future<_LoopbackServer> start() async {
    final v4 = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    HttpServer? v6;
    try {
      // Browsers may resolve "localhost" to ::1; listen there too.
      v6 = await HttpServer.bind(InternetAddress.loopbackIPv6, v4.port,
          v6Only: true);
    } catch (_) {
      v6 = null;
    }
    return _LoopbackServer._(v4, v6);
  }

  final HttpServer _v4;
  final HttpServer? _v6;
  final _result = Completer<String>();
  bool _closed = false;

  int get port => _v4.port;

  Future<String> waitForCallback(String expectedState) {
    void handle(HttpRequest request) {
      final q = request.uri.queryParameters;
      if (request.uri.path != '/' ||
          (!q.containsKey('code') && !q.containsKey('error'))) {
        request.response
          ..statusCode = HttpStatus.notFound
          ..close();
        return;
      }
      String page(String title, String text) => '<!doctype html><html><head>'
          '<meta charset="utf-8"><title>$title</title><style>body{font-family:'
          'system-ui,sans-serif;display:flex;align-items:center;justify-content:'
          'center;height:90vh;margin:0}main{max-width:28rem;text-align:center}'
          '</style></head><body><main><h1>$title</h1><p>$text</p></main></body>'
          '</html>';
      final error = q['error'];
      final ok = error == null && q['state'] == expectedState;
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.html
        ..write(ok
            ? page(
                'Signed in',
                'You can close this tab and return to '
                    'SQLServerManage.')
            : page('Sign-in failed', 'Return to SQLServerManage for details.'))
        ..close();
      if (_result.isCompleted) return;
      if (error != null) {
        _result.completeError(EntraAuthException(
            error: error, description: q['error_description']));
      } else if (q['state'] != expectedState) {
        _result.completeError(const EntraAuthException(
            error: 'state_mismatch',
            description: 'The sign-in response did not match this request.'));
      } else {
        _result.complete(q['code']!);
      }
    }

    _v4.listen(handle);
    _v6?.listen(handle);
    return _result.future;
  }

  void cancel() {
    if (!_closed && !_result.isCompleted) {
      _result.completeError(const EntraAuthCancelled());
    }
  }

  Future<void> close() async {
    _closed = true;
    await _v4.close(force: true);
    await _v6?.close(force: true);
  }
}
