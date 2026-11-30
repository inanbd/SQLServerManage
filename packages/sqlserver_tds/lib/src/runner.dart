import 'results.dart';

/// Runs one (optionally parameterized) batch and returns its results.
///
/// The common way for higher-level packages to issue queries without
/// depending on a particular session type. Adapt a `SqlConnection` with
/// `(sql, {parameters}) => conn.query(sql, parameters: parameters)`.
typedef SqlRunner = Future<BatchResult> Function(String sql,
    {Map<String, Object?>? parameters});
