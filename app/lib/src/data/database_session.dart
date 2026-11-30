import 'package:sqlserver_entra/sqlserver_entra.dart';
import 'package:sqlserver_tds/sqlserver_tds.dart';

import '../security/secret_store.dart';

/// The app's view of one SQL Server session.
///
/// Everything in the UI talks to this interface rather than to
/// [SqlConnection] directly, so widget tests can run against an in-memory
/// fake and the driver can evolve without touching the UI.
abstract class DatabaseSession {
  ServerInfo get serverInfo;

  /// Current database of the session (follows `USE` statements).
  String get database;

  bool get isOpen;
  bool get isBusy;

  /// Completes when the session closes for any reason.
  Future<void> get done;

  /// Streams the results of one batch (no `GO` separators). With
  /// [parameters] the batch runs through `sp_executesql`.
  Stream<QueryEvent> execute(String sql, {Map<String, Object?>? parameters});

  /// Runs one batch and collects its results.
  Future<BatchResult> query(
    String sql, {
    Map<String, Object?>? parameters,
    bool throwOnError = true,
  });

  /// Client statistics of the most recently completed request.
  RequestStatistics? get lastRequestStatistics;

  /// Cancels the running request, if any.
  Future<void> cancel();

  Future<void> close();
}

/// Opens [DatabaseSession]s. Overridden in tests with a fake.
abstract class SessionFactory {
  const SessionFactory();

  Future<DatabaseSession> open(ConnectionOptions options);
}

/// Production factory backed by the pure-Dart TDS driver.
class TdsSessionFactory extends SessionFactory {
  const TdsSessionFactory();

  @override
  Future<DatabaseSession> open(ConnectionOptions options) async =>
      TdsDatabaseSession(await SqlConnection.connect(options));
}

/// Thin adapter from [SqlConnection] to [DatabaseSession].
class TdsDatabaseSession implements DatabaseSession {
  TdsDatabaseSession(this._connection);

  final SqlConnection _connection;

  @override
  ServerInfo get serverInfo => _connection.serverInfo;

  @override
  String get database => _connection.database;

  @override
  bool get isOpen => _connection.isOpen;

  @override
  bool get isBusy => _connection.isBusy;

  @override
  Future<void> get done => _connection.done;

  @override
  Stream<QueryEvent> execute(String sql, {Map<String, Object?>? parameters}) =>
      _connection.execute(sql, parameters: parameters);

  @override
  Future<BatchResult> query(
    String sql, {
    Map<String, Object?>? parameters,
    bool throwOnError = true,
  }) => _connection.query(
    sql,
    parameters: parameters,
    throwOnError: throwOnError,
  );

  @override
  RequestStatistics? get lastRequestStatistics =>
      _connection.lastRequestStatistics;

  @override
  Future<void> cancel() => _connection.cancel();

  @override
  Future<void> close() => _connection.close();
}

/// Turns any error thrown while connecting or querying into text fit for
/// the UI.
String describeError(Object error) {
  return switch (error) {
    SqlServerDriverException e => e.message,
    EntraAuthException e => 'Microsoft Entra ID sign-in failed: ${e.message}',
    EntraException e => e.message,
    SecretStoreUnavailable e => e.message,
    _ => error.toString(),
  };
}
