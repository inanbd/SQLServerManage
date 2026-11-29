import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'exceptions.dart';

/// A parsed SSMS-style server name.
class ServerAddress {
  const ServerAddress({required this.host, this.port, this.instance});

  final String host;

  /// Explicit TCP port, if given (`host,1433`).
  final int? port;

  /// Named instance (`host\SQLEXPRESS`), resolved through SQL Browser.
  final String? instance;

  static const int defaultPort = 1433;

  /// Parses `host`, `host,port`, `host\instance`, `host\instance,port`,
  /// `tcp:host,port`, `.`, `(local)` and `localhost`.
  factory ServerAddress.parse(String text) {
    var s = text.trim();
    if (s.isEmpty) {
      throw const SqlConnectionException('Server name is empty.');
    }
    if (s.toLowerCase().startsWith('tcp:')) s = s.substring(4);
    if (s.toLowerCase().startsWith('np:') ||
        s.toLowerCase().startsWith('lpc:')) {
      throw const SqlUnsupportedException(
          'Only TCP connections are supported (not named pipes or shared memory).');
    }

    int? port;
    final comma = s.lastIndexOf(',');
    if (comma >= 0) {
      port = int.tryParse(s.substring(comma + 1).trim());
      if (port == null || port <= 0 || port > 65535) {
        throw SqlConnectionException('Invalid port in server name "$text".');
      }
      s = s.substring(0, comma).trim();
    }

    String? instance;
    final slash = s.indexOf('\\');
    if (slash >= 0) {
      instance = s.substring(slash + 1).trim();
      s = s.substring(0, slash).trim();
      if (instance.isEmpty || instance.toUpperCase() == 'MSSQLSERVER') {
        instance = null;
      }
    }

    // IPv6 literal in brackets: [::1]
    if (s.startsWith('[') && s.endsWith(']')) s = s.substring(1, s.length - 1);

    final lower = s.toLowerCase();
    if (lower == '.' || lower == '(local)' || lower == '(localdb)') {
      s = 'localhost';
    }
    return ServerAddress(host: s, port: port, instance: instance);
  }

  /// Resolves the TCP port: the explicit port, the SQL Browser answer for a
  /// named instance, or 1433.
  Future<int> resolvePort(
      {Duration timeout = const Duration(seconds: 3)}) async {
    if (port != null) return port!;
    if (instance == null) return defaultPort;
    final info = await querySqlBrowser(host, instance!, timeout: timeout);
    final tcp = info['tcp'];
    final p = tcp == null ? null : int.tryParse(tcp);
    if (p == null) {
      throw SqlConnectionException(
          'Instance "$instance" on $host has TCP/IP disabled.');
    }
    return p;
  }

  @override
  String toString() {
    final b = StringBuffer(host);
    if (instance != null) b.write('\\$instance');
    if (port != null) b.write(',$port');
    return b.toString();
  }
}

/// Asks the SQL Server Browser service (UDP 1434) about [instance].
/// Returns the key/value pairs of the instance's SSRP response,
/// e.g. `{ServerName: X, InstanceName: SQLEXPRESS, tcp: 52044, ...}`.
Future<Map<String, String>> querySqlBrowser(String host, String instance,
    {Duration timeout = const Duration(seconds: 3)}) async {
  final addresses = await InternetAddress.lookup(host);
  if (addresses.isEmpty) {
    throw SqlConnectionException('Could not resolve host "$host".');
  }
  final target = addresses.first;
  final socket = await RawDatagramSocket.bind(
      target.type == InternetAddressType.IPv6
          ? InternetAddress.anyIPv6
          : InternetAddress.anyIPv4,
      0);
  final completer = Completer<Map<String, String>>();
  late final StreamSubscription<RawSocketEvent> sub;
  sub = socket.listen((event) {
    if (event != RawSocketEvent.read) return;
    final dg = socket.receive();
    if (dg == null || completer.isCompleted) return;
    try {
      completer.complete(parseSsrpResponse(dg.data, instance));
    } catch (e) {
      completer.completeError(e);
    }
  });
  try {
    // CLNT_UCAST_INST: 0x04 + instance name (MBCS) + NUL.
    final request = [0x04, ...latin1.encode(instance), 0x00];
    socket.send(request, target, 1434);
    return await completer.future.timeout(timeout, onTimeout: () {
      throw SqlConnectionException(
          'SQL Server Browser on $host did not answer for instance '
          '"$instance". Check that the Browser service is running and UDP '
          '1434 is open, or connect with host,port.');
    });
  } finally {
    await sub.cancel();
    socket.close();
  }
}

/// Parses an SVR_RESP datagram (0x05, USHORT size, ";"-separated pairs).
Map<String, String> parseSsrpResponse(List<int> data, String instance) {
  if (data.length < 3 || data[0] != 0x05) {
    throw const TdsProtocolException('Invalid SQL Server Browser response.');
  }
  final text = latin1.decode(data.sublist(3), allowInvalid: true);
  // The response may describe several instances separated by ";;".
  for (final block in text.split(';;')) {
    final parts = block.split(';');
    final map = <String, String>{};
    for (var i = 0; i + 1 < parts.length; i += 2) {
      map[parts[i]] = parts[i + 1];
    }
    final name = map['InstanceName'];
    if (name != null && name.toLowerCase() == instance.toLowerCase()) {
      return map;
    }
  }
  throw SqlConnectionException(
      'SQL Server Browser does not know instance "$instance".');
}
