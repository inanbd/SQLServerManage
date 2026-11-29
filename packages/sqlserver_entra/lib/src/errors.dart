/// Base class for everything this package throws.
sealed class EntraException implements Exception {
  const EntraException();
  String get message;

  @override
  String toString() => '$runtimeType: $message';
}

/// Entra ID rejected a request. [error] is the OAuth error code
/// (`invalid_grant`, `invalid_client`, ...), [aadstsCode] the `AADSTSnnnnn`
/// code from the description when present.
final class EntraAuthException extends EntraException {
  const EntraAuthException({
    required this.error,
    this.description,
    this.statusCode,
    this.correlationId,
    this.errorCodes = const [],
  });

  final String error;
  final String? description;
  final int? statusCode;
  final String? correlationId;
  final List<int> errorCodes;

  /// e.g. `AADSTS700016`, parsed from the description or error codes.
  String? get aadstsCode {
    final m = RegExp(r'AADSTS\d+').firstMatch(description ?? '');
    if (m != null) return m.group(0);
    return errorCodes.isEmpty ? null : 'AADSTS${errorCodes.first}';
  }

  /// The refresh token is no longer usable; interactive sign-in is needed.
  bool get requiresInteraction =>
      error == 'invalid_grant' || error == 'interaction_required';

  @override
  String get message {
    // Entra descriptions start with "AADSTSnnnnn: text" and end with trace
    // and correlation ids; keep the first line for display.
    final first = description?.split(RegExp(r'\r?\n')).first.trim();
    return (first == null || first.isEmpty) ? error : '$error: $first';
  }
}

/// The user (or caller) cancelled the sign-in.
final class EntraAuthCancelled extends EntraException {
  const EntraAuthCancelled();

  @override
  String get message => 'Sign-in was cancelled.';
}

/// Sign-in did not complete in time (device code expired, browser never
/// redirected back, ...).
final class EntraAuthTimeout extends EntraException {
  const EntraAuthTimeout(this.message);

  @override
  final String message;
}

/// Network failure or unexpected response from the authority.
final class EntraTransportException extends EntraException {
  const EntraTransportException(this.message, [this.cause]);

  @override
  final String message;
  final Object? cause;
}

/// Cooperative cancellation for long-running flows.
class EntraCancellation {
  bool _cancelled = false;
  final _listeners = <void Function()>[];

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final l in List.of(_listeners)) {
      l();
    }
    _listeners.clear();
  }

  /// Calls [listener] once when cancelled (immediately if already).
  void onCancel(void Function() listener) {
    if (_cancelled) {
      listener();
    } else {
      _listeners.add(listener);
    }
  }

  void throwIfCancelled() {
    if (_cancelled) throw const EntraAuthCancelled();
  }
}
