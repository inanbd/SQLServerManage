import 'package:flutter/foundation.dart';

enum IsolationLevel {
  readUncommitted('READ UNCOMMITTED'),
  readCommitted('READ COMMITTED'),
  repeatableRead('REPEATABLE READ'),
  serializable('SERIALIZABLE'),
  snapshot('SNAPSHOT');

  const IsolationLevel(this.sql);
  final String sql;
}

enum DeadlockPriority {
  low('LOW'),
  normal('NORMAL'),
  high('HIGH');

  const DeadlockPriority(this.sql);
  final String sql;
}

/// Per-tab "Query Options" (SSMS: Query > Query Options…).
///
/// The defaults match the session options the driver sets after login, so
/// a tab whose options were never changed sends no extra SET batch.
@immutable
class QueryOptions {
  const QueryOptions({
    this.nocount = false,
    this.ansiNulls = true,
    this.ansiPadding = true,
    this.ansiWarnings = true,
    this.arithAbort = true,
    this.quotedIdentifier = true,
    this.concatNullYieldsNull = true,
    this.xactAbort = false,
    this.implicitTransactions = false,
    this.statisticsIo = false,
    this.statisticsTime = false,
    this.isolationLevel = IsolationLevel.readCommitted,
    this.lockTimeout = -1,
    this.deadlockPriority = DeadlockPriority.normal,
    this.rowcount = 0,
    this.textsize = 2147483647,
    this.executionTimeoutSeconds = 0,
    this.maxCharsGrid = 65535,
    this.maxCharsText = 256,
  });

  final bool nocount;
  final bool ansiNulls;
  final bool ansiPadding;
  final bool ansiWarnings;
  final bool arithAbort;
  final bool quotedIdentifier;
  final bool concatNullYieldsNull;
  final bool xactAbort;
  final bool implicitTransactions;
  final bool statisticsIo;
  final bool statisticsTime;
  final IsolationLevel isolationLevel;

  /// Milliseconds; -1 waits forever.
  final int lockTimeout;
  final DeadlockPriority deadlockPriority;

  /// 0 = no limit.
  final int rowcount;
  final int textsize;

  /// Client-side: cancel the execution after this many seconds (0 = never).
  final int executionTimeoutSeconds;

  /// Client-side: characters shown per grid cell / text column.
  final int maxCharsGrid;
  final int maxCharsText;

  static const defaults = QueryOptions();

  /// SET statements needed to go from [from] to these options (all
  /// session options when [from] is null). Empty when nothing changed.
  String setBatch([QueryOptions? from]) {
    final lines = <String>[];
    void option<T>(T value, T Function(QueryOptions o) read, String sql) {
      if (from == null || read(from) != value) lines.add(sql);
    }

    String onOff(bool v) => v ? 'ON' : 'OFF';
    option(nocount, (o) => o.nocount, 'SET NOCOUNT ${onOff(nocount)};');
    option(
      ansiNulls,
      (o) => o.ansiNulls,
      'SET ANSI_NULLS ${onOff(ansiNulls)};',
    );
    option(
      ansiPadding,
      (o) => o.ansiPadding,
      'SET ANSI_PADDING ${onOff(ansiPadding)};',
    );
    option(
      ansiWarnings,
      (o) => o.ansiWarnings,
      'SET ANSI_WARNINGS ${onOff(ansiWarnings)};',
    );
    option(
      arithAbort,
      (o) => o.arithAbort,
      'SET ARITHABORT ${onOff(arithAbort)};',
    );
    option(
      quotedIdentifier,
      (o) => o.quotedIdentifier,
      'SET QUOTED_IDENTIFIER ${onOff(quotedIdentifier)};',
    );
    option(
      concatNullYieldsNull,
      (o) => o.concatNullYieldsNull,
      'SET CONCAT_NULL_YIELDS_NULL ${onOff(concatNullYieldsNull)};',
    );
    option(
      xactAbort,
      (o) => o.xactAbort,
      'SET XACT_ABORT ${onOff(xactAbort)};',
    );
    option(
      implicitTransactions,
      (o) => o.implicitTransactions,
      'SET IMPLICIT_TRANSACTIONS ${onOff(implicitTransactions)};',
    );
    option(
      statisticsIo,
      (o) => o.statisticsIo,
      'SET STATISTICS IO ${onOff(statisticsIo)};',
    );
    option(
      statisticsTime,
      (o) => o.statisticsTime,
      'SET STATISTICS TIME ${onOff(statisticsTime)};',
    );
    option(
      isolationLevel,
      (o) => o.isolationLevel,
      'SET TRANSACTION ISOLATION LEVEL ${isolationLevel.sql};',
    );
    option(lockTimeout, (o) => o.lockTimeout, 'SET LOCK_TIMEOUT $lockTimeout;');
    option(
      deadlockPriority,
      (o) => o.deadlockPriority,
      'SET DEADLOCK_PRIORITY ${deadlockPriority.sql};',
    );
    option(rowcount, (o) => o.rowcount, 'SET ROWCOUNT $rowcount;');
    option(textsize, (o) => o.textsize, 'SET TEXTSIZE $textsize;');
    return lines.join('\n');
  }

  QueryOptions copyWith({
    bool? nocount,
    bool? ansiNulls,
    bool? ansiPadding,
    bool? ansiWarnings,
    bool? arithAbort,
    bool? quotedIdentifier,
    bool? concatNullYieldsNull,
    bool? xactAbort,
    bool? implicitTransactions,
    bool? statisticsIo,
    bool? statisticsTime,
    IsolationLevel? isolationLevel,
    int? lockTimeout,
    DeadlockPriority? deadlockPriority,
    int? rowcount,
    int? textsize,
    int? executionTimeoutSeconds,
    int? maxCharsGrid,
    int? maxCharsText,
  }) => QueryOptions(
    nocount: nocount ?? this.nocount,
    ansiNulls: ansiNulls ?? this.ansiNulls,
    ansiPadding: ansiPadding ?? this.ansiPadding,
    ansiWarnings: ansiWarnings ?? this.ansiWarnings,
    arithAbort: arithAbort ?? this.arithAbort,
    quotedIdentifier: quotedIdentifier ?? this.quotedIdentifier,
    concatNullYieldsNull: concatNullYieldsNull ?? this.concatNullYieldsNull,
    xactAbort: xactAbort ?? this.xactAbort,
    implicitTransactions: implicitTransactions ?? this.implicitTransactions,
    statisticsIo: statisticsIo ?? this.statisticsIo,
    statisticsTime: statisticsTime ?? this.statisticsTime,
    isolationLevel: isolationLevel ?? this.isolationLevel,
    lockTimeout: lockTimeout ?? this.lockTimeout,
    deadlockPriority: deadlockPriority ?? this.deadlockPriority,
    rowcount: rowcount ?? this.rowcount,
    textsize: textsize ?? this.textsize,
    executionTimeoutSeconds:
        executionTimeoutSeconds ?? this.executionTimeoutSeconds,
    maxCharsGrid: maxCharsGrid ?? this.maxCharsGrid,
    maxCharsText: maxCharsText ?? this.maxCharsText,
  );

  @override
  bool operator ==(Object other) =>
      other is QueryOptions &&
      setBatch(other).isEmpty &&
      other.setBatch(this).isEmpty &&
      other.executionTimeoutSeconds == executionTimeoutSeconds &&
      other.maxCharsGrid == maxCharsGrid &&
      other.maxCharsText == maxCharsText;

  @override
  int get hashCode => Object.hash(
    setBatch(),
    executionTimeoutSeconds,
    maxCharsGrid,
    maxCharsText,
  );
}
