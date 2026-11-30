import 'package:sqlserver_tds/sqlserver_tds.dart';

/// One execution's client statistics, summed over its batches
/// ("Trial N" in SSMS's Client Statistics tab).
class ClientStatisticsTrial {
  ClientStatisticsTrial(this.time);

  final DateTime time;
  int dmlStatements = 0;
  int rowsAffected = 0;
  int selectStatements = 0;
  int rowsReturned = 0;
  int transactions = 0;
  int serverRoundtrips = 0;
  int packetsSent = 0;
  int packetsReceived = 0;
  int bytesSent = 0;
  int bytesReceived = 0;
  Duration clientProcessingTime = Duration.zero;
  Duration totalExecutionTime = Duration.zero;
  Duration waitTimeOnServerReplies = Duration.zero;

  void add(RequestStatistics s) {
    dmlStatements += s.dmlStatements;
    rowsAffected += s.rowsAffected;
    selectStatements += s.selectStatements;
    rowsReturned += s.rowsReturned;
    transactions += s.transactions;
    serverRoundtrips += s.serverRoundtrips;
    packetsSent += s.packetsSent;
    packetsReceived += s.packetsReceived;
    bytesSent += s.bytesSent;
    bytesReceived += s.bytesReceived;
    clientProcessingTime += s.clientProcessingTime;
    totalExecutionTime += s.totalExecutionTime;
    waitTimeOnServerReplies += s.waitTimeOnServerReplies;
  }
}

/// A row of the Client Statistics table.
class ClientStatisticsRow {
  const ClientStatisticsRow(this.label, this.value, {this.isTime = false});

  final String label;
  final num Function(ClientStatisticsTrial t) value;

  /// Values are milliseconds.
  final bool isTime;
}

/// Sections and rows as SSMS lays them out.
const clientStatisticsSections = <(String, List<ClientStatisticsRow>)>[
  (
    'Query Profile Statistics',
    [
      ClientStatisticsRow(
        'Number of INSERT, DELETE and UPDATE statements',
        _dml,
      ),
      ClientStatisticsRow(
        'Rows affected by INSERT, DELETE, or UPDATE statements',
        _rowsAffected,
      ),
      ClientStatisticsRow('Number of SELECT statements', _selects),
      ClientStatisticsRow('Rows returned by SELECT statements', _rowsReturned),
      ClientStatisticsRow('Number of transactions', _transactions),
    ],
  ),
  (
    'Network Statistics',
    [
      ClientStatisticsRow('Number of server roundtrips', _roundtrips),
      ClientStatisticsRow('TDS packets sent from client', _packetsSent),
      ClientStatisticsRow('TDS packets received from server', _packetsReceived),
      ClientStatisticsRow('Bytes sent from client', _bytesSent),
      ClientStatisticsRow('Bytes received from server', _bytesReceived),
    ],
  ),
  (
    'Time Statistics',
    [
      ClientStatisticsRow('Client processing time', _clientTime, isTime: true),
      ClientStatisticsRow('Total execution time', _totalTime, isTime: true),
      ClientStatisticsRow(
        'Wait time on server replies',
        _waitTime,
        isTime: true,
      ),
    ],
  ),
];

num _dml(ClientStatisticsTrial t) => t.dmlStatements;
num _rowsAffected(ClientStatisticsTrial t) => t.rowsAffected;
num _selects(ClientStatisticsTrial t) => t.selectStatements;
num _rowsReturned(ClientStatisticsTrial t) => t.rowsReturned;
num _transactions(ClientStatisticsTrial t) => t.transactions;
num _roundtrips(ClientStatisticsTrial t) => t.serverRoundtrips;
num _packetsSent(ClientStatisticsTrial t) => t.packetsSent;
num _packetsReceived(ClientStatisticsTrial t) => t.packetsReceived;
num _bytesSent(ClientStatisticsTrial t) => t.bytesSent;
num _bytesReceived(ClientStatisticsTrial t) => t.bytesReceived;
num _clientTime(ClientStatisticsTrial t) =>
    t.clientProcessingTime.inMilliseconds;
num _totalTime(ClientStatisticsTrial t) => t.totalExecutionTime.inMilliseconds;
num _waitTime(ClientStatisticsTrial t) =>
    t.waitTimeOnServerReplies.inMilliseconds;

/// Average of [row] over [trials], formatted like SSMS (4 decimals).
String averageText(
  ClientStatisticsRow row,
  List<ClientStatisticsTrial> trials,
) {
  if (trials.isEmpty) return '';
  final sum = trials.fold<num>(0, (s, t) => s + row.value(t));
  return (sum / trials.length).toStringAsFixed(4);
}
