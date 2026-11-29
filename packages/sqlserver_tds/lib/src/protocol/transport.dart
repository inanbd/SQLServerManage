import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import '../exceptions.dart';
import 'packet.dart';

/// Moves TDS packets over TCP, optionally through TLS.
///
/// TDS 7.x negotiates TLS *inside* the TDS stream: handshake records travel
/// wrapped in PRELOGIN packets, and only afterwards does TLS run directly on
/// the socket. Dart's [SecureSocket] can only wrap a real socket, so the
/// handshake goes through a loopback socket pair and [_TlsTunnel] does the
/// wrapping/unwrapping between that pair and the server connection.
class TdsTransport {
  TdsTransport._(this._socket) {
    _writeTarget = _socket;
    _rawSub = _socket.listen(_onRawData,
        onError: _onError, onDone: _onRawDone, cancelOnError: true);
    _sourceSub = _rawSub;
  }

  /// Opens a TCP connection. With [strictTls] (TDS 8.0) TLS is established
  /// immediately with ALPN `tds/8.0`.
  static Future<TdsTransport> connect(
    String host,
    int port, {
    required Duration timeout,
    bool strictTls = false,
    String? certificateHost,
    bool trustServerCertificate = false,
  }) async {
    try {
      final Socket socket;
      if (strictTls) {
        socket = await SecureSocket.connect(
          host,
          port,
          timeout: timeout,
          supportedProtocols: const ['tds/8.0'],
          onBadCertificate: (_) => trustServerCertificate,
        );
      } else {
        socket = await Socket.connect(host, port, timeout: timeout);
      }
      socket.setOption(SocketOption.tcpNoDelay, true);
      return TdsTransport._(socket);
    } on HandshakeException catch (e) {
      throw SqlConnectionException(
          'TLS handshake with $host,$port failed. ${_certHint(trustServerCertificate)}',
          e);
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

  static const _highWater = 64;
  static const _lowWater = 8;

  bool get isClosed => _closed;
  Future<void> get done => _done.future;

  /// Whether TLS currently protects the connection.
  bool get isEncrypted => _tls != null || _socket is SecureSocket;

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

  void send(int type, Uint8List payload, {int extraStatus = 0}) {
    if (_closed) {
      throw _error ?? const SqlConnectionException('The connection is closed.');
    }
    final packets =
        encodeMessage(type, payload, packetSize, extraStatus: extraStatus);
    if (packets.length == 1) {
      _writeTarget.add(packets.first);
    } else {
      final b = BytesBuilder(copy: false);
      packets.forEach(b.add);
      _writeTarget.add(b.takeBytes());
    }
  }

  void sendAttention() {
    if (_closed) return;
    _writeTarget.add(Uint8List.fromList(
        [PacketType.attention, PacketStatus.endOfMessage, 0, 8, 0, 0, 1, 0]));
  }

  // ---------------------------------------------------------------- TLS

  /// Runs the TDS 7.x TLS handshake. With [loginOnly], TLS is dropped again
  /// right after the LOGIN7 message, as MS-TDS requires for ENCRYPT_OFF.
  Future<void> startTls({
    required String host,
    required bool trustServerCertificate,
    required bool loginOnly,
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

    final tunnel = _TlsTunnel(
      server: _socket,
      pipe: serverEnd,
      packetSize: packetSize,
      loginOnly: loginOnly,
      onPlaintextFromServer: _onLoginOnlyPlaintext,
      onError: (e) => _fail(SqlConnectionException('TLS tunnel error.', e)),
    );
    _tunnel = tunnel;

    try {
      final tls = await SecureSocket.secure(
        clientEnd,
        host: host,
        onBadCertificate: (_) => trustServerCertificate,
      );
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
    if (_paused) {
      _paused = false;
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
/// server socket, wrapping handshake records in PRELOGIN packets.
class _TlsTunnel {
  _TlsTunnel({
    required this.server,
    required this.pipe,
    required this.packetSize,
    required this.loginOnly,
    required this.onPlaintextFromServer,
    required this.onError,
  }) {
    _pipeSub = pipe.listen(_fromClient,
        onError: onError, onDone: () {}, cancelOnError: true);
  }

  final Socket server;
  final Socket pipe;
  final int packetSize;
  final bool loginOnly;
  final void Function(Uint8List) onPlaintextFromServer;
  final void Function(Object) onError;
  late final StreamSubscription<Uint8List> _pipeSub;

  final _clientBuf = BytesBuilder(copy: true);
  final _serverBuf = BytesBuilder(copy: true);

  /// Client records now go to the server unwrapped.
  bool _clientRaw = false;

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
    var buf = _clientBuf.takeBytes();
    var offset = 0;
    final wrapped = BytesBuilder(copy: false);
    while (buf.length - offset >= 5) {
      final recordLength = 5 + ((buf[offset + 3] << 8) | buf[offset + 4]);
      if (buf.length - offset < recordLength) break;
      final record = Uint8List.sublistView(buf, offset, offset + recordLength);
      final type = buf[offset];
      offset += recordLength;

      if (!_clientRaw) {
        if (type == _recordApplicationData) {
          if (_serverTls13) {
            // TLS 1.3: the client's Finished is the first encrypted record.
            wrapped.add(record);
            _clientRaw = true;
            continue;
          }
          // TLS 1.2: handshake is over; this is application data.
          _clientRaw = true;
        } else {
          wrapped.add(record);
          continue;
        }
      }
      // Raw (post-handshake) record.
      _flushWrapped(wrapped);
      server.add(Uint8List.fromList(record));
      if (loginOnly && type == _recordApplicationData) _loginSent = true;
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
    if (!_clientRaw) {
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
