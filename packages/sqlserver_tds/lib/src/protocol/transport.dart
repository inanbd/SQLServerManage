import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import '../exceptions.dart';
import 'packet.dart';

/// Moves TDS packets over TCP, optionally through TLS.
///
/// ## TLS
///
/// TDS 7.x negotiates TLS *inside* the TDS stream: handshake records travel
/// wrapped in PRELOGIN packets, and only afterwards does TLS run directly on
/// the socket. Dart's [SecureSocket] can only wrap a real socket, so TLS runs
/// on one end of a loopback socket pair and [_TlsTunnel] relays between the
/// other end and the server, wrapping/unwrapping handshake records. TDS 8.0
/// (strict) uses the same tunnel in pass-through mode.
///
/// ## One TDS packet per TLS record
///
/// SQL Server requires every TDS packet to arrive in exactly one TLS record:
/// a packet split across records, or two packets in one record, makes it
/// drop the connection. Dart encrypts whatever contiguous plaintext sits in
/// its internal ring buffer (8 KiB, starting at its midpoint), so a packet
/// that straddles the ring's end is split. The transport therefore
///  * writes one packet at a time and waits until the tunnel has seen its
///    record before writing the next one, and
///  * tracks the ring position and, between requests, realigns it with
///    "ignored" TDS messages (status IGNORE|EOM, answered by a DONE that is
///    discarded) so no packet straddles the end. Packets are capped at
///    4096 bytes so full packets tile the ring exactly.
class TdsTransport {
  TdsTransport._(this._socket) {
    _writeTarget = _socket;
    _socket.done.ignore();
    _rawSub = _socket.listen(_onRawData,
        onError: _onError, onDone: _onRawDone, cancelOnError: true);
    _sourceSub = _rawSub;
  }

  /// Opens a TCP connection to the server.
  static Future<TdsTransport> connect(
    String host,
    int port, {
    required Duration timeout,
  }) async {
    try {
      final socket = await Socket.connect(host, port, timeout: timeout);
      socket.setOption(SocketOption.tcpNoDelay, true);
      return TdsTransport._(socket);
    } on SocketException catch (e) {
      throw SqlConnectionException(
          'Could not connect to $host,$port: ${e.osError?.message ?? e.message}',
          e);
    }
  }

  final Socket _socket;
  late final StreamSubscription<Uint8List> _rawSub;
  late StreamSubscription<Uint8List> _sourceSub;
  late IOSink _writeTarget;

  final _decoder = PacketDecoder();
  final _queue = ListQueue<TdsPacket>();
  Completer<void>? _waiter;
  Object? _error;
  bool _closed = false;
  bool _paused = false;
  final _done = Completer<void>();

  _TlsTunnel? _tunnel;
  SecureSocket? _tls;
  StreamSubscription<Uint8List>? _tlsSub;

  /// Negotiated packet size; updated after login.
  int packetSize = 4096;

  /// Traffic counters (TDS packets, headers included), for statistics.
  int bytesSent = 0;
  int bytesReceived = 0;
  int packetsSent = 0;
  int packetsReceived = 0;

  static const _highWater = 64;
  static const _lowWater = 8;

  bool get isClosed => _closed;
  Future<void> get done => _done.future;

  /// Whether TLS currently protects the connection.
  bool get isEncrypted => _tls != null;

  /// DER of the server certificate while TLS is active (channel binding).
  Uint8List? get peerCertificateDer => _tls?.peerCertificate?.der;

  // ---------------------------------------------------------------- reading

  void _onRawData(Uint8List data) {
    final tunnel = _tunnel;
    if (tunnel != null) {
      tunnel.fromServer(data);
    } else {
      _onPlainData(data);
    }
  }

  void _onPlainData(Uint8List data) {
    try {
      _queue.addAll(_decoder.add(data));
    } on FormatException catch (e) {
      _fail(TdsProtocolException(e.message));
      return;
    }
    if (_queue.length > _highWater && !_paused) {
      _paused = true;
      _sourceSub.pause();
    }
    _wake();
  }

  void _onError(Object error) {
    _fail(SqlConnectionException('Connection error.', error));
  }

  void _onRawDone() {
    final tunnel = _tunnel;
    if (tunnel != null && _tls != null) {
      // Let TLS decrypt whatever is still in flight (e.g. a login error
      // sent right before the server hung up); its onDone reports the close.
      tunnel.serverClosed();
      return;
    }
    _onDone();
  }

  void _onDone() {
    if (!_closed) {
      _fail(const SqlConnectionException('The server closed the connection.'));
    }
  }

  void _fail(Object error) {
    _error ??= error;
    _wake();
    _shutdown();
  }

  void _wake() {
    final w = _waiter;
    if (w != null && !w.isCompleted) {
      _waiter = null;
      w.complete();
    }
  }

  /// Next packet from the server.
  Future<TdsPacket> readPacket() async {
    while (_queue.isEmpty) {
      if (_error != null) throw _error!;
      if (_closed) {
        throw const SqlConnectionException('The connection is closed.');
      }
      _waiter ??= Completer<void>();
      await _waiter!.future;
    }
    final packet = _queue.removeFirst();
    packetsReceived++;
    bytesReceived += packet.payload.length + packetHeaderLength;
    if (_paused && _queue.length <= _lowWater) {
      _paused = false;
      _sourceSub.resume();
    }
    return packet;
  }

  /// Payload of the next complete message.
  Future<Uint8List> readMessage() async {
    final builder = BytesBuilder(copy: true);
    while (true) {
      final p = await readPacket();
      builder.add(p.payload);
      if (p.isEndOfMessage) return builder.takeBytes();
    }
  }

  // ---------------------------------------------------------------- writing

  Future<void> _writeChain = Future.value();

  /// Sends one message. Completes once it has been handed to the network.
  ///
  /// With [allowRealign] (between requests, after login) the transport may
  /// first exchange "ignored" messages with the server to realign TLS
  /// records; their responses are consumed here.
  Future<void> send(int type, Uint8List payload,
      {int extraStatus = 0, bool allowRealign = true}) {
    if (_closed) {
      return Future.error(
          _error ?? const SqlConnectionException('The connection is closed.'));
    }
    final packets =
        encodeMessage(type, payload, packetSize, extraStatus: extraStatus);
    packetsSent += packets.length;
    for (final p in packets) {
      bytesSent += p.length;
    }
    if (_tls == null) {
      final b = BytesBuilder(copy: false);
      packets.forEach(b.add);
      _writeTarget.add(b.takeBytes());
      return Future.value();
    }
    return _enqueueWrite(() => _sendAligned(packets, allowRealign));
  }

  /// Sends an ATTENTION (cancel) signal after any message being written.
  void sendAttention() {
    if (_closed) return;
    final packet = Uint8List.fromList(
        [PacketType.attention, PacketStatus.endOfMessage, 0, 8, 0, 0, 1, 0]);
    if (_tls == null) {
      _writeTarget.add(packet);
    } else {
      _enqueueWrite(() => _sendAligned([packet], false)).ignore();
    }
  }

  Future<void> _enqueueWrite(Future<void> Function() write) {
    final result = _writeChain.then((_) => write());
    _writeChain = result.catchError((_) {});
    return result;
  }

  // ------------------------------------------------- TLS record alignment

  /// Size of Dart's TLS plaintext ring buffer (SSLFilter, dart:io).
  static const _ringSize = 8192;
  int _ringPos = _ringSize ~/ 2;
  final _recordWaiters = ListQueue<Completer<void>>();

  /// Largest packet size usable while TLS is active.
  static const maxTlsPacketSize = _ringSize ~/ 2;

  /// Whether [lengths] can be written starting at ring position [pos]
  /// without straddling the ring end, leaving room for an ATTENTION.
  static bool _fits(int pos, List<int> lengths) {
    var p = pos;
    for (final l in lengths) {
      if (p + l > _ringSize) return false;
      p = (p + l) % _ringSize;
    }
    final remaining = p == 0 ? _ringSize : _ringSize - p;
    return remaining == 8 || remaining >= 16;
  }

  /// Bytes to append to a single-packet LOGIN7 of [length] bytes so that it
  /// can be sent without realignment (which is not possible before login).
  int loginPadding(int length) {
    if (_tls == null) return 0;
    var pad = 0;
    while (!_fits(_ringPos, _packetLengths(length + pad))) {
      pad++;
    }
    return pad;
  }

  List<int> _packetLengths(int payloadLength) {
    final perPacket = packetSize - packetHeaderLength;
    final lengths = <int>[];
    var left = payloadLength;
    do {
      final chunk = left > perPacket ? perPacket : left;
      lengths.add(chunk + packetHeaderLength);
      left -= chunk;
    } while (left > 0);
    return lengths;
  }

  Future<void> _sendAligned(List<Uint8List> packets, bool allowRealign) async {
    final lengths = [for (final p in packets) p.length];
    if (!_fits(_ringPos, lengths)) {
      final target = [0, _ringSize ~/ 2]
          .firstWhere((t) => _fits(t, lengths), orElse: () => -1);
      if (!allowRealign || target < 0) {
        throw const SqlConnectionException(
            'Cannot frame this message for TLS (unsupported packet size).');
      }
      await _realignTo(target);
    }
    for (final p in packets) {
      await _writeRecord(p);
    }
  }

  /// Advances the ring to [target] with ignored filler messages.
  Future<void> _realignTo(int target) async {
    while (_ringPos != target) {
      final segmentEnd = target > _ringPos ? target : _ringSize;
      final gap = segmentEnd - _ringPos;
      if (gap < packetHeaderLength) {
        throw const SqlConnectionException('TLS record alignment failed.');
      }
      final maxChunk = packetSize;
      // Chunks of at most maxChunk bytes, none shorter than a header.
      final chunk = gap <= maxChunk
          ? gap
          : (gap - maxChunk >= packetHeaderLength
              ? maxChunk
              : gap - packetHeaderLength);
      await _writeRecord(_fillerPacket(chunk));
      // The server answers an ignored message with a DONE; discard it.
      await readMessage();
    }
  }

  static Uint8List _fillerPacket(int length) {
    final p = Uint8List(length);
    p[0] = PacketType.sqlBatch;
    p[1] = PacketStatus.endOfMessage | PacketStatus.ignore;
    p[2] = length >> 8;
    p[3] = length & 0xFF;
    p[6] = 1;
    return p;
  }

  /// Writes one packet as one TLS record and waits until it is on the wire.
  Future<void> _writeRecord(Uint8List packet) {
    final tls = _tls;
    if (tls == null || _closed) {
      return Future.error(
          _error ?? const SqlConnectionException('The connection is closed.'));
    }
    final waiter = Completer<void>();
    _recordWaiters.add(waiter);
    tls.add(packet);
    _ringPos = (_ringPos + packet.length) % _ringSize;
    return waiter.future;
  }

  /// The tunnel saw the client send an application-data record.
  void _onClientRecord() {
    if (_recordWaiters.isEmpty) {
      _fail(const SqlConnectionException(
          'TLS record framing mismatch: a TDS packet was split across TLS '
          'records. Please report this with your Dart SDK version.'));
      return;
    }
    _recordWaiters.removeFirst().complete();
  }

  // ---------------------------------------------------------------- TLS

  /// Starts TLS. [strict] is TDS 8.0 (TLS before any TDS traffic, ALPN
  /// `tds/8.0`); otherwise this is the TDS 7.x handshake inside PRELOGIN
  /// packets. With [loginOnly], TLS is dropped right after LOGIN7, as
  /// MS-TDS requires when both sides chose ENCRYPT_OFF.
  Future<void> startTls({
    required String host,
    required bool trustServerCertificate,
    bool loginOnly = false,
    bool strict = false,
  }) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    late Socket clientEnd;
    late Socket serverEnd;
    try {
      final connecting =
          Socket.connect(InternetAddress.loopbackIPv4, server.port);
      serverEnd = await server.first;
      clientEnd = await connecting;
    } finally {
      await server.close();
    }
    clientEnd.setOption(SocketOption.tcpNoDelay, true);
    serverEnd.setOption(SocketOption.tcpNoDelay, true);
    serverEnd.done.ignore();

    final tunnel = _TlsTunnel(
      server: _socket,
      pipe: serverEnd,
      packetSize: packetSize,
      loginOnly: loginOnly,
      passThrough: strict,
      onPlaintextFromServer: _onLoginOnlyPlaintext,
      onClientRecord: _onClientRecord,
      onError: (e) => _fail(SqlConnectionException('TLS tunnel error.', e)),
    );
    _tunnel = tunnel;

    try {
      final tls = await SecureSocket.secure(
        clientEnd,
        host: host,
        supportedProtocols: strict ? const ['tds/8.0'] : null,
        onBadCertificate: (_) => trustServerCertificate,
      );
      tls.done.ignore();
      _tls = tls;
      _writeTarget = tls;
      final sub = tls.listen(_onPlainData,
          onError: _onError, onDone: _onTlsDone, cancelOnError: true);
      _tlsSub = sub;
      _sourceSub = sub;
    } on HandshakeException catch (e) {
      tunnel.close();
      _tunnel = null;
      throw SqlConnectionException(
          'TLS handshake failed. ${_certHint(trustServerCertificate)}', e);
    } on SocketException catch (e) {
      tunnel.close();
      _tunnel = null;
      throw SqlConnectionException(
          'The server closed the connection during the TLS handshake.'
          '${strict ? ' Strict (TDS 8.0) encryption needs SQL Server 2022+ '
              'with a valid certificate.' : ''}',
          e);
    }
  }

  void _onTlsDone() {
    // In login-only mode TLS is torn down on purpose.
    if (_tunnel?.droppedTls ?? false) return;
    _onDone();
  }

  /// Login-only encryption: the server answered LOGIN7 in plaintext, so stop
  /// using TLS in both directions.
  void _onLoginOnlyPlaintext(Uint8List firstPlainBytes) {
    final tls = _tls;
    _tunnel = null;
    _tls = null;
    _writeTarget = _socket;
    _sourceSub = _rawSub;
    _paused = false;
    while (_recordWaiters.isNotEmpty) {
      _recordWaiters.removeFirst().complete();
    }
    _tlsSub?.cancel();
    _tlsSub = null;
    tls?.destroy();
    _onPlainData(firstPlainBytes);
  }

  // ---------------------------------------------------------------- close

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _wake();
    _shutdown();
  }

  void _shutdown() {
    _closed = true;
    while (_recordWaiters.isNotEmpty) {
      _recordWaiters.removeFirst().completeError(
          _error ?? const SqlConnectionException('The connection is closed.'));
    }
    _tunnel?.close();
    _tlsSub?.cancel();
    _tls?.destroy();
    _rawSub.cancel();
    _socket.destroy();
    if (!_done.isCompleted) _done.complete();
  }
}

String _certHint(bool trusted) => trusted
    ? ''
    : 'If the server uses a self-signed certificate, enable '
        '"Trust server certificate".';

/// Relays TLS between the loopback pipe (where [SecureSocket] runs) and the
/// server socket, wrapping TDS 7.x handshake records in PRELOGIN packets.
class _TlsTunnel {
  _TlsTunnel({
    required this.server,
    required this.pipe,
    required this.packetSize,
    required this.loginOnly,
    required bool passThrough,
    required this.onPlaintextFromServer,
    required this.onClientRecord,
    required this.onError,
  }) : _wrapHandshake = !passThrough {
    _pipeSub = pipe.listen(_fromClient,
        onError: onError, onDone: () {}, cancelOnError: true);
  }

  final Socket server;
  final Socket pipe;
  final int packetSize;
  final bool loginOnly;
  final void Function(Uint8List) onPlaintextFromServer;
  final void Function() onClientRecord;
  final void Function(Object) onError;
  late final StreamSubscription<Uint8List> _pipeSub;

  final _clientBuf = BytesBuilder(copy: true);
  final _serverBuf = BytesBuilder(copy: true);

  /// TDS 7.x: handshake records travel inside PRELOGIN packets.
  /// TDS 8.0: everything is sent as-is.
  final bool _wrapHandshake;

  /// The client finished its side of the TLS handshake.
  bool _clientHandshakeDone = false;

  /// The server sent encrypted records during the handshake (TLS 1.3).
  bool _serverTls13 = false;

  /// Login-only mode: the client has sent its (encrypted) LOGIN7.
  bool _loginSent = false;
  bool droppedTls = false;
  bool _closed = false;

  static const _recordApplicationData = 23;

  void _fromClient(Uint8List data) {
    if (_closed) return;
    _clientBuf.add(data);
    final buf = _clientBuf.takeBytes();
    var offset = 0;
    final wrapped = BytesBuilder(copy: false);
    while (buf.length - offset >= 5) {
      final recordLength = 5 + ((buf[offset + 3] << 8) | buf[offset + 4]);
      if (buf.length - offset < recordLength) break;
      final record = Uint8List.sublistView(buf, offset, offset + recordLength);
      final type = buf[offset];
      offset += recordLength;

      if (!_clientHandshakeDone) {
        var isHandshake = true;
        if (type == _recordApplicationData) {
          // TLS 1.3: the first encrypted client record is its Finished.
          // TLS 1.2: the first one is already application data.
          _clientHandshakeDone = true;
          isHandshake = _serverTls13;
        }
        if (isHandshake) {
          if (_wrapHandshake) {
            wrapped.add(record);
          } else {
            server.add(Uint8List.fromList(record));
          }
          continue;
        }
      }
      // Raw (post-handshake) record.
      _flushWrapped(wrapped);
      server.add(Uint8List.fromList(record));
      if (type == _recordApplicationData) {
        if (loginOnly) _loginSent = true;
        onClientRecord();
      }
    }
    _flushWrapped(wrapped);
    if (offset < buf.length) {
      _clientBuf.add(Uint8List.sublistView(buf, offset));
    }
  }

  void _flushWrapped(BytesBuilder wrapped) {
    if (wrapped.isEmpty) return;
    final payload = wrapped.takeBytes();
    final packets = encodeMessage(PacketType.prelogin, payload, packetSize);
    for (final p in packets) {
      server.add(p);
    }
  }

  /// Bytes from the server socket.
  void fromServer(Uint8List data) {
    if (_closed) return;
    if (loginOnly && _loginSent) {
      // The server answered LOGIN7 in plaintext: TLS is over.
      droppedTls = true;
      final pending = _serverBuf.takeBytes();
      close();
      onPlaintextFromServer(pending.isEmpty
          ? data
          : (BytesBuilder(copy: false)
                ..add(pending)
                ..add(data))
              .takeBytes());
      return;
    }
    _serverBuf.add(data);
    final buf = _serverBuf.takeBytes();
    var offset = 0;
    while (buf.length - offset >= 5) {
      final first = buf[offset];
      if (first == PacketType.prelogin) {
        // TDS packet carrying handshake records: forward the payload.
        if (buf.length - offset < packetHeaderLength) break;
        final length = (buf[offset + 2] << 8) | buf[offset + 3];
        if (buf.length - offset < length) break;
        _forwardToClient(Uint8List.sublistView(
            buf, offset + packetHeaderLength, offset + length));
        offset += length;
      } else if (first >= 20 && first <= 23) {
        // A TLS record sent directly on the socket.
        final length = 5 + ((buf[offset + 3] << 8) | buf[offset + 4]);
        if (buf.length - offset < length) break;
        _forwardToClient(Uint8List.sublistView(buf, offset, offset + length));
        offset += length;
      } else {
        onError(StateError(
            'Unexpected byte 0x${first.toRadixString(16)} during TLS.'));
        close();
        return;
      }
    }
    if (offset < buf.length) {
      _serverBuf.add(Uint8List.sublistView(buf, offset));
    }
  }

  // Tracks server TLS record boundaries during the handshake so encrypted
  // handshake records (TLS 1.3) can be recognised.
  final _recordHeader = <int>[];
  int _recordRemaining = 0;

  void _forwardToClient(Uint8List bytes) {
    if (!_clientHandshakeDone) {
      var i = 0;
      while (i < bytes.length) {
        if (_recordRemaining > 0) {
          final n = bytes.length - i < _recordRemaining
              ? bytes.length - i
              : _recordRemaining;
          i += n;
          _recordRemaining -= n;
          continue;
        }
        _recordHeader.add(bytes[i++]);
        if (_recordHeader.length == 5) {
          if (_recordHeader[0] == _recordApplicationData) _serverTls13 = true;
          _recordRemaining = (_recordHeader[3] << 8) | _recordHeader[4];
          _recordHeader.clear();
        }
      }
    }
    pipe.add(Uint8List.fromList(bytes));
  }

  /// The server closed its socket: half-close the pipe after flushing.
  void serverClosed() {
    if (_closed) return;
    pipe.close().ignore();
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _pipeSub.cancel();
    pipe.destroy();
  }
}
