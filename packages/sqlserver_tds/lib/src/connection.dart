import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'auth.dart';
import 'auth/integrated.dart';
import 'auth/ntlm.dart';
import 'auth/sspi.dart';
import 'exceptions.dart';
import 'options.dart';
import 'protocol/buffer.dart';
import 'protocol/login7.dart';
import 'protocol/packet.dart';
import 'protocol/prelogin.dart';
import 'protocol/rpc.dart';
import 'protocol/tokens.dart';
import 'protocol/transport.dart';
import 'results.dart';
import 'server_name.dart';

/// Facts about the server learned during login.
class ServerInfo {
  const ServerInfo({
    required this.productName,
    required this.majorVersion,
    required this.minorVersion,
    required this.buildNumber,
    required this.tdsVersion,
    required this.spid,
    required this.encrypted,
  });

  /// Usually `Microsoft SQL Server`.
  final String productName;
  final int majorVersion;
  final int minorVersion;
  final int buildNumber;

  /// Negotiated TDS version, e.g. `0x74000004`.
  final int tdsVersion;

  /// Server process id of this session (`@@SPID`).
  final int spid;

  /// Whether the session traffic is encrypted with TLS.
  final bool encrypted;

  /// e.g. `16.0.4135`.
  String get version => '$majorVersion.$minorVersion.$buildNumber';
}

/// A single SQL Server session over one TCP connection.
///
/// Requests on one connection run one at a time (no MARS); calls made while
/// a request is running are queued. Use one connection per query window,
/// as SSMS does.
abstract class SqlConnection {
  /// Opens a connection and logs in.
  ///
  /// Throws [SqlServerException] for server-reported login failures and
  /// [SqlConnectionException] for network/TLS failures and timeouts.
  static Future<SqlConnection> connect(ConnectionOptions options) =>
      _TdsConnection.open(options);

  ConnectionOptions get options;
  ServerInfo get serverInfo;

  /// Current database, kept up to date as `USE` statements run.
  String get database;

  /// Whether a transaction is open on this session.
  bool get inTransaction;

  /// Whether a request is currently running.
  bool get isBusy;

  /// Client statistics of the most recently completed request.
  RequestStatistics? get lastRequestStatistics;

  bool get isOpen;

  /// Completes when the connection closes for any reason.
  Future<void> get done;

  /// Runs one batch (no `GO` separators; split them with `splitBatches`)
  /// and streams its results in server order.
  ///
  /// SQL errors arrive as [MessageReceived] events with
  /// `message.isError == true` and do not end the stream, because a batch
  /// can continue after an error. The stream only errors for
  /// connection/protocol failures. Cancelling the subscription cancels the
  /// batch on the server.
  ///
  /// With [parameters], the batch runs through `sp_executesql` and refers
  /// to them as `@name` (keys may include or omit the `@`). Parameter
  /// types are inferred from the Dart values; see `buildExecuteSql`.
  Stream<QueryEvent> execute(String sql, {Map<String, Object?>? parameters});

  /// Runs one batch and collects everything it returns.
  ///
  /// Throws [SqlServerException] if the batch reported any error, unless
  /// [throwOnError] is `false`.
  Future<BatchResult> query(String sql,
      {Map<String, Object?>? parameters, bool throwOnError = true});

  /// Asks the server to stop the running request (sends ATTENTION).
  /// Completes once the server has acknowledged. No-op when idle.
  Future<void> cancel();

  /// Closes the connection. Pending requests fail.
  Future<void> close();
}

class _LoginOutcome {
  _LoginOutcome.connected(this.connection) : routing = null;
  _LoginOutcome.routed(this.routing) : connection = null;

  final _TdsConnection? connection;
  final RoutingInfo? routing;
}

/// State of the request currently on the wire.
class _Request {
  _Request(this.controller);

  final StreamController<QueryEvent> controller;
  bool listenerCancelled = false;
  bool attentionSent = false;
  bool attentionAcked = false;
  final cancelled = Completer<void>();
  Completer<void>? resume;

  void emit(QueryEvent e) {
    if (!listenerCancelled && !attentionSent) controller.add(e);
  }
}

class _TdsConnection implements SqlConnection {
  _TdsConnection._(this.options, this._transport);

  @override
  final ConnectionOptions options;
  final TdsTransport _transport;
  final _parser = TokenParser();

  late ServerInfo _serverInfo;
  String _database = '';
  Uint8List _transactionDescriptor = Uint8List(8);

  /// Session collation (ENVCHANGE 7), sent with string parameters.
  Uint8List _collation = _defaultCollation;
  static final _defaultCollation =
      Uint8List.fromList([0x09, 0x04, 0xD0, 0x00, 0x34]);
  bool _inTransaction = false;
  int _transactionsStarted = 0;

  // DONE CurCmd values (MS-TDS 2.2.7.6).
  static const _curCmdSelect = 0xC1;
  static const _curCmdInsert = 0xC3;
  static const _curCmdDelete = 0xC4;
  static const _curCmdUpdate = 0xC5;
  _Request? _active;
  Future<void> _queueTail = Future.value();
  bool _closing = false;

  @override
  ServerInfo get serverInfo => _serverInfo;

  @override
  String get database => _database;

  @override
  bool get inTransaction => _inTransaction;

  @override
  bool get isBusy => _active != null;

  @override
  RequestStatistics? lastRequestStatistics;

  @override
  bool get isOpen => !_transport.isClosed;

  @override
  Future<void> get done => _transport.done;

  // ------------------------------------------------------------------ open

  static Future<SqlConnection> open(ConnectionOptions options) async {
    final address = ServerAddress.parse(options.server);
    final deadline = DateTime.now().add(options.connectTimeout);
    Duration remaining() {
      final left = deadline.difference(DateTime.now());
      if (left <= Duration.zero) {
        throw SqlConnectionException(
            'Connection to ${options.server} timed out after '
            '${options.connectTimeout.inSeconds} s.');
      }
      return left;
    }

    var host = address.host;
    var port = await address.resolvePort(timeout: remaining());
    // Azure SQL may redirect the client to another node (ENVCHANGE routing).
    for (var hop = 0; hop < 5; hop++) {
      final outcome = await _connectOnce(options, host, port, remaining);
      if (outcome.connection != null) {
        final conn = outcome.connection!;
        final setup = options.sessionSetupSql;
        if (setup != null && setup.trim().isNotEmpty) {
          try {
            await conn.query(setup).timeout(remaining());
          } catch (_) {
            await conn.close();
            rethrow;
          }
        }
        return conn;
      }
      host = outcome.routing!.server;
      port = outcome.routing!.port;
    }
    throw const SqlConnectionException('Too many server redirects.');
  }

  static Future<_LoginOutcome> _connectOnce(ConnectionOptions options,
      String host, int port, Duration Function() remaining) async {
    final certHost = options.hostNameInCertificate ?? host;
    final strict = options.encrypt == EncryptMode.strict;
    final transport =
        await TdsTransport.connect(host, port, timeout: remaining());
    try {
      if (strict) {
        // TDS 8.0: TLS first, then PRELOGIN inside it.
        await transport.startTls(
            host: certHost,
            trustServerCertificate: options.trustServerCertificate,
            strict: true);
      }
      return await _negotiate(options, transport, host, port, certHost)
          .timeout(remaining(), onTimeout: () {
        throw SqlConnectionException(
            'Login to ${options.server} timed out after '
            '${options.connectTimeout.inSeconds} s.');
      });
    } catch (_) {
      await transport.close();
      rethrow;
    }
  }

  static Future<_LoginOutcome> _negotiate(ConnectionOptions options,
      TdsTransport transport, String host, int port, String certHost) async {
    final auth = options.authentication;
    final isFedAuth = auth is EntraTokenAuthentication;

    // ---- PRELOGIN
    final clientEncryption = switch (options.encrypt) {
      EncryptMode.optional => PreloginEncryption.off,
      EncryptMode.mandatory => PreloginEncryption.on,
      EncryptMode.strict => PreloginEncryption.notSupported,
    };
    await transport.send(PacketType.prelogin,
        buildPrelogin(encryption: clientEncryption, fedAuthRequired: isFedAuth),
        allowRealign: false);
    final prelogin = parsePrelogin(await transport.readMessage());

    // ---- TLS (TDS 7.x)
    if (options.encrypt != EncryptMode.strict) {
      final server = prelogin.encryption;
      if (options.encrypt == EncryptMode.mandatory) {
        if (server == PreloginEncryption.notSupported) {
          throw const SqlConnectionException(
              'Encryption is required but the server does not support it.');
        }
        await transport.startTls(
            host: certHost,
            trustServerCertificate: options.trustServerCertificate,
            loginOnly: false);
      } else {
        switch (server) {
          case PreloginEncryption.off:
            await transport.startTls(
                host: certHost, trustServerCertificate: true, loginOnly: true);
          case PreloginEncryption.on || PreloginEncryption.required:
            await transport.startTls(
                host: certHost, trustServerCertificate: true, loginOnly: false);
          default:
            break; // no encryption at all
        }
      }
    }

    // ---- LOGIN7
    String? token;
    SspiContext? sspi;
    final workstation = options.workstationId ?? _localHostName();
    switch (auth) {
      case EntraTokenAuthentication():
        token = await auth.tokenProvider();
      case NtlmAuthentication():
        final cert = transport.peerCertificateDer;
        sspi = NtlmContext(
          domain: auth.domain,
          userName: auth.userName,
          password: auth.password,
          workstation: workstation,
          targetSpn: sqlServerSpn(host, port),
          channelBindingHash: cert == null ? null : tlsChannelBindingHash(cert),
        );
      case WindowsIntegratedAuthentication():
        sspi = createIntegratedSspiContext(await _canonicalHost(host), port);
      case SqlPasswordAuthentication():
        break;
    }
    // Under TLS, packets must fit Dart's TLS buffer (see TdsTransport).
    final requestedPacketSize = transport.isEncrypted
        ? options.packetSize.clamp(512, TdsTransport.maxTlsPacketSize)
        : options.packetSize.clamp(512, 32767);
    var login = buildLogin7(Login7Request(
      hostName: workstation,
      appName: options.applicationName,
      serverName: host,
      userName: auth is SqlPasswordAuthentication ? auth.userName : '',
      password: auth is SqlPasswordAuthentication ? auth.password : '',
      database: options.database ?? '',
      packetSize: requestedPacketSize,
      clientPid: pid,
      readOnlyIntent: options.applicationIntent == ApplicationIntent.readOnly,
      fedAuthToken: token,
      sspi: sspi?.initialToken(),
      fedAuthEcho: prelogin.fedAuthRequired,
    ));
    final padding = transport.loginPadding(login.length);
    if (padding > 0) {
      // Trailing bytes after the variable data are ignored by the server.
      login = (BytesBuilder(copy: false)
            ..add(login)
            ..add(Uint8List(padding)))
          .takeBytes();
      ByteData.sublistView(login).setUint32(0, login.length, Endian.little);
    }
    await transport.send(PacketType.login7, login, allowRealign: false);

    // ---- Login response
    final parser = TokenParser();
    final errors = <SqlMessage>[];
    LoginAckToken? ack;
    RoutingInfo? routing;
    var database = '';
    Uint8List? collation;
    var packetSize = transport.packetSize;
    var spid = 0;
    var fedAuthAcked = false;
    Uint8List? sspiChallenge;
    try {
      while (true) {
        final packet = await transport.readPacket();
        spid = packet.spid;
        parser.add(packet.payload);
        for (final t in parser.parse()) {
          switch (t) {
            case LoginAckToken():
              ack = t;
            case MessageToken(:final message) when message.isError:
              errors.add(message);
            case EnvChangeToken(type: EnvChangeType.database):
              database = t.newValue as String;
            case EnvChangeToken(type: EnvChangeType.sqlCollation):
              final value = t.newValue as Uint8List;
              if (value.length == 5) collation = value;
            case EnvChangeToken(type: EnvChangeType.packetSize):
              packetSize = int.tryParse(t.newValue as String) ?? packetSize;
            case EnvChangeToken(type: EnvChangeType.routing):
              routing = t.newValue as RoutingInfo?;
            case FeatureExtAckToken():
              fedAuthAcked = t.features.containsKey(FeatureId.fedAuth);
            case SspiToken():
              if (sspi == null) {
                throw const TdsProtocolException(
                    'The server sent an SSPI token to a non-SSPI login.');
              }
              sspiChallenge = t.data;
            default:
              break;
          }
        }
        if (!packet.isEndOfMessage) continue;
        // End of a message: answer an SSPI challenge, or we are done.
        final challenge = sspiChallenge;
        sspiChallenge = null;
        if (ack != null || errors.isNotEmpty || challenge == null) break;
        final reply = sspi!.respond(challenge);
        if (reply == null) break;
        await transport.send(PacketType.sspi, reply, allowRealign: false);
      }
    } finally {
      sspi?.dispose();
    }

    if (ack == null) {
      if (errors.isNotEmpty) throw SqlServerException(errors);
      throw const TdsProtocolException('Login failed without an error.');
    }
    if (isFedAuth && !fedAuthAcked) {
      throw const TdsProtocolException(
          'The server did not acknowledge Entra ID authentication.');
    }
    if (routing != null) {
      await transport.close();
      return _LoginOutcome.routed(routing);
    }

    transport.packetSize = packetSize;
    final conn = _TdsConnection._(options, transport)
      .._database = database
      .._collation = collation ?? _defaultCollation
      .._serverInfo = ServerInfo(
        productName: ack.progName,
        majorVersion: ack.major,
        minorVersion: ack.minor,
        buildNumber: ack.build,
        tdsVersion: ack.tdsVersion,
        spid: spid,
        encrypted: transport.isEncrypted,
      );
    return _LoginOutcome.connected(conn);
  }

  /// Fully qualified name for Kerberos SPNs (`MSSQLSvc/fqdn:port`).
  static Future<String> _canonicalHost(String host) async {
    try {
      final addresses = await InternetAddress.lookup(host);
      if (addresses.isEmpty) return host;
      final reverse = await addresses.first.reverse();
      final name = reverse.host;
      // Keep the given name when the reverse lookup yields nothing better.
      return name.contains('.') && !name.contains(':') ? name : host;
    } catch (_) {
      return host;
    }
  }

  static String _localHostName() {
    try {
      return Platform.localHostname;
    } catch (_) {
      return 'localhost';
    }
  }

  // --------------------------------------------------------------- execute

  @override
  Stream<QueryEvent> execute(String sql, {Map<String, Object?>? parameters}) {
    late final StreamController<QueryEvent> controller;
    late final _Request request;
    // Encode eagerly so bad parameters fail fast, before anything is sent.
    final Uint8List Function() payload;
    final int packetType;
    if (parameters == null || parameters.isEmpty) {
      packetType = PacketType.sqlBatch;
      payload = () => _batchPayload(sql);
    } else {
      packetType = PacketType.rpc;
      // Validate now; the transaction descriptor is read when sending.
      buildExecuteSql(sql, parameters,
          transactionDescriptor: _transactionDescriptor, collation: _collation);
      payload = () => buildExecuteSql(sql, parameters,
          transactionDescriptor: _transactionDescriptor, collation: _collation);
    }
    controller = StreamController<QueryEvent>(
      onListen: () {
        request = _Request(controller);
        _enqueue(() => _run(packetType, payload, request));
      },
      onPause: () {
        request.resume ??= Completer<void>();
      },
      onResume: () {
        final r = request.resume;
        request.resume = null;
        r?.complete();
      },
      onCancel: () {
        request.listenerCancelled = true;
        final r = request.resume;
        request.resume = null;
        r?.complete();
        if (identical(_active, request)) return _cancelRequest(request);
        return null;
      },
    );
    return controller.stream;
  }

  Future<void> _enqueue(Future<void> Function() action) {
    final previous = _queueTail;
    final completer = Completer<void>();
    _queueTail = completer.future;
    return previous.then((_) async {
      try {
        await action();
      } finally {
        completer.complete();
      }
    });
  }

  Future<void> _run(
      int packetType, Uint8List Function() payload, _Request request) async {
    final controller = request.controller;
    if (request.listenerCancelled) {
      await controller.close();
      return;
    }
    if (!isOpen) {
      controller
          .addError(const SqlConnectionException('The connection is closed.'));
      await controller.close();
      return;
    }

    _active = request;
    _parser.reset();
    // Client statistics.
    final t = _transport;
    final bytesSent0 = t.bytesSent, bytesReceived0 = t.bytesReceived;
    final packetsSent0 = t.packetsSent, packetsReceived0 = t.packetsReceived;
    final clock = Stopwatch()..start();
    Duration? firstReply;
    var selects = 0, rowsReturned = 0, dml = 0, rowsAffected = 0;
    final transactions0 = _transactionsStarted;
    final pendingRows = <List<Object?>>[];
    void flushRows() {
      if (pendingRows.isEmpty) return;
      request.emit(RowsReceived(List.of(pendingRows)));
      pendingRows.clear();
    }

    try {
      await _transport.send(packetType, payload());
      while (true) {
        final packet = await _transport.readPacket();
        firstReply ??= clock.elapsed;
        _parser.add(packet.payload);
        for (final token in _parser.parse()) {
          if (token is DoneToken && token.hasCount) {
            switch (token.curCmd) {
              case _curCmdSelect:
                selects++;
                rowsReturned += token.rowCount;
              case _curCmdInsert || _curCmdDelete || _curCmdUpdate:
                dml++;
                rowsAffected += token.rowCount;
            }
          }
          if (request.attentionSent && !request.attentionAcked) {
            if (token is DoneToken && token.isAttentionAck) {
              request.attentionAcked = true;
            }
            _trackSessionState(token, null);
            continue;
          }
          switch (token) {
            case RowToken(:final values):
              pendingRows.add(values);
            case ColMetadataToken(:final columns):
              flushRows();
              if (columns.isNotEmpty) {
                request.emit(ResultSetStarted(
                    [for (final c in columns) c.toSqlColumn()]));
              }
            case DoneToken():
              flushRows();
              request.emit(StatementCompleted(
                rowCount: token.hasCount ? token.rowCount : null,
                hasError: token.isError,
                isFinal:
                    !token.hasMore && token.tokenType != TokenType.doneInProc,
              ));
            case MessageToken(:final message):
              flushRows();
              request.emit(MessageReceived(message));
            case ReturnStatusToken(:final value):
              flushRows();
              request.emit(ReturnStatusReceived(value));
            default:
              flushRows();
              _trackSessionState(token, request);
          }
        }
        flushRows();

        if (packet.isEndOfMessage) {
          if (_parser.hasBufferedData) {
            throw const TdsProtocolException(
                'Response ended in the middle of a token.');
          }
          if (!request.attentionSent || request.attentionAcked) break;
        }
        final resume = request.resume;
        if (resume != null && !request.listenerCancelled) await resume.future;
      }
      if (request.attentionSent && !request.listenerCancelled) {
        controller.add(const QueryCancelled());
      }
    } catch (e, st) {
      if (!request.listenerCancelled) controller.addError(e, st);
      if (e is SqlConnectionException || e is TdsProtocolException) {
        await _transport.close();
      }
    } finally {
      final elapsed = clock.elapsed;
      lastRequestStatistics = RequestStatistics(
        selectStatements: selects,
        rowsReturned: rowsReturned,
        dmlStatements: dml,
        rowsAffected: rowsAffected,
        transactions: _transactionsStarted - transactions0,
        serverRoundtrips: 1,
        packetsSent: t.packetsSent - packetsSent0,
        packetsReceived: t.packetsReceived - packetsReceived0,
        bytesSent: t.bytesSent - bytesSent0,
        bytesReceived: t.bytesReceived - bytesReceived0,
        totalExecutionTime: elapsed,
        waitTimeOnServerReplies: firstReply ?? elapsed,
      );
      _active = null;
      if (!request.cancelled.isCompleted) request.cancelled.complete();
      await controller.close();
    }
  }

  /// Applies ENVCHANGE side effects (database, transaction, packet size).
  void _trackSessionState(Token token, _Request? request) {
    if (token is! EnvChangeToken) return;
    switch (token.type) {
      case EnvChangeType.database:
        final previous = _database;
        _database = token.newValue as String;
        request?.emit(DatabaseChanged(_database, previous));
      case EnvChangeType.beginTransaction:
        _transactionsStarted++;
        final value = token.newValue as Uint8List;
        if (value.length == 8) _transactionDescriptor = value;
        _inTransaction = true;
        request?.emit(const TransactionStateChanged(true));
      case EnvChangeType.commitTransaction ||
            EnvChangeType.rollbackTransaction ||
            EnvChangeType.transactionEnded ||
            EnvChangeType.defectTransaction:
        _transactionDescriptor = Uint8List(8);
        _inTransaction = false;
        request?.emit(const TransactionStateChanged(false));
      case EnvChangeType.sqlCollation:
        final value = token.newValue as Uint8List;
        if (value.length == 5) _collation = value;
      case EnvChangeType.packetSize:
        final size = int.tryParse(token.newValue as String);
        if (size != null) _transport.packetSize = size;
    }
  }

  Uint8List _batchPayload(String sql) {
    final w = ByteWriter(sql.length * 2 + 32)
      // ALL_HEADERS with a transaction descriptor header (MS-TDS 2.2.5.3).
      ..u32le(22)
      ..u32le(18)
      ..u16le(0x0002)
      ..bytes(_transactionDescriptor)
      ..u32le(1)
      ..ucs2(sql);
    return w.toBytes();
  }

  @override
  Future<BatchResult> query(String sql,
      {Map<String, Object?>? parameters, bool throwOnError = true}) async {
    final sets = <ResultSet>[];
    final messages = <SqlMessage>[];
    final counts = <int>[];
    int? returnStatus;
    var cancelled = false;
    await for (final e in execute(sql, parameters: parameters)) {
      switch (e) {
        case ResultSetStarted(:final columns):
          sets.add(ResultSet(columns));
        case RowsReceived(:final rows):
          if (sets.isNotEmpty) sets.last.rows.addAll(rows);
        case StatementCompleted(:final rowCount):
          if (rowCount != null) counts.add(rowCount);
        case MessageReceived(:final message):
          messages.add(message);
        case ReturnStatusReceived(:final value):
          returnStatus = value;
        case QueryCancelled():
          cancelled = true;
        case DatabaseChanged() || TransactionStateChanged():
          break;
      }
    }
    final result = BatchResult(
      resultSets: sets,
      messages: messages,
      rowCounts: counts,
      returnStatus: returnStatus,
      cancelled: cancelled,
    );
    if (throwOnError && result.hasErrors) {
      throw SqlServerException(result.errors);
    }
    return result;
  }

  // ---------------------------------------------------------------- cancel

  @override
  Future<void> cancel() {
    final request = _active;
    if (request == null) return Future.value();
    return _cancelRequest(request);
  }

  Future<void> _cancelRequest(_Request request) {
    if (!request.attentionSent) {
      request.attentionSent = true;
      _transport.sendAttention();
    }
    return request.cancelled.future;
  }

  // ----------------------------------------------------------------- close

  @override
  Future<void> close() async {
    if (_closing) return;
    _closing = true;
    await _transport.close();
  }
}
