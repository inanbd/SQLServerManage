import 'results.dart';

/// Base class for everything the driver throws.
sealed class SqlServerDriverException implements Exception {
  const SqlServerDriverException();
  String get message;

  @override
  String toString() => '$runtimeType: $message';
}

/// The server reported one or more errors (login failures, syntax errors,
/// constraint violations, ...).
final class SqlServerException extends SqlServerDriverException {
  SqlServerException(this.errors) : assert(errors.isNotEmpty);

  final List<SqlMessage> errors;

  /// Error number of the first error, e.g. 18456 for a failed login.
  int get number => errors.first.number;

  @override
  String get message => errors.map((e) => e.format()).join('\n');
}

/// Network-level failure: host unreachable, timeout, TLS failure, the
/// connection was closed, ...
final class SqlConnectionException extends SqlServerDriverException {
  const SqlConnectionException(this.message, [this.cause]);

  @override
  final String message;
  final Object? cause;

  @override
  String toString() => cause == null
      ? 'SqlConnectionException: $message'
      : 'SqlConnectionException: $message ($cause)';
}

/// The server sent something this driver could not understand.
final class TdsProtocolException extends SqlServerDriverException {
  const TdsProtocolException(this.message);

  @override
  final String message;
}

/// A feature this driver does not (yet) implement.
final class SqlUnsupportedException extends SqlServerDriverException {
  const SqlUnsupportedException(this.message);

  @override
  final String message;
}
