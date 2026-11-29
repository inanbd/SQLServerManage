// Exercises the LOGIN7 + SSPI round trips against a minimal fake TDS server.
// With PYSPNEGO_PYTHON set, the fake server delegates NTLM to pyspnego so the
// AUTHENTICATE message is fully validated.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:sqlserver_tds/sqlserver_tds.dart';
import 'package:sqlserver_tds/src/protocol/buffer.dart';
import 'package:sqlserver_tds/src/protocol/packet.dart';
import 'package:test/test.dart';

/// NTLM acceptor the fake server uses: canned challenge or pyspnego.
abstract class _Acceptor {
  Future<Uint8List> challenge(Uint8List negotiate);
  Future<bool> verify(Uint8List authenticate);
}

class _CannedAcceptor implements _Acceptor {
  Uint8List? authenticate;

  @override
  Future<Uint8List> challenge(Uint8List negotiate) async {
    expect(ascii.decode(negotiate.sublist(0, 7)), 'NTLMSSP');
    expect(ByteData.sublistView(negotiate).getUint32(8, Endian.little), 1);
    final info = ByteWriter()
      ..u16le(2)
      ..u16le(4)
      ..ucs2('CO')
      ..u16le(0)
      ..u16le(0);
    final infoBytes = info.toBytes();
    return (ByteWriter()
          ..bytes('NTLMSSP'.codeUnits)
          ..u8(0)
          ..u32le(2)
          ..u16le(0)
          ..u16le(0)
          ..u32le(56)
          ..u32le(0xE2898215)
          ..bytes(List.filled(8, 0x11))
          ..zeros(8)
          ..u16le(infoBytes.length)
          ..u16le(infoBytes.length)
          ..u32le(56)
          ..zeros(8)
          ..bytes(infoBytes))
        .toBytes();
  }

  @override
  Future<bool> verify(Uint8List authenticate) async {
    this.authenticate = authenticate;
    return ByteData.sublistView(authenticate).getUint32(8, Endian.little) == 3;
  }
}

class _PySpnegoAcceptor implements _Acceptor {
  _PySpnegoAcceptor(this.python);
  final String python;
  late Process _proc;
  late StreamIterator<String> _lines;
  late Directory _dir;

  Future<void> start() async {
    _dir = await Directory.systemTemp.createTemp('ntlm');
    File('${_dir.path}/users').writeAsStringSync('CONTOSO:alice:Secr3t!pass\n');
    _proc = await Process.start(python, ['tool/ntlm_acceptor.py'],
        environment: {'NTLM_USER_FILE': '${_dir.path}/users'});
    _lines = StreamIterator(
        _proc.stdout.transform(utf8.decoder).transform(const LineSplitter()));
  }

  Future<String> _ask(Uint8List token) async {
    _proc.stdin
        .writeln(token.map((b) => b.toRadixString(16).padLeft(2, '0')).join());
    await _proc.stdin.flush();
    await _lines.moveNext();
    return _lines.current;
  }

  @override
  Future<Uint8List> challenge(Uint8List negotiate) async {
    final hex = await _ask(negotiate);
    return Uint8List.fromList([
      for (var i = 0; i < hex.length; i += 2)
        int.parse(hex.substring(i, i + 2), radix: 16),
    ]);
  }

  @override
  Future<bool> verify(Uint8List authenticate) async {
    final result = await _ask(authenticate);
    await _proc.stdin.close();
    await _proc.exitCode;
    await _dir.delete(recursive: true);
    return result.startsWith('OK');
  }
}

/// A fake SQL Server that speaks just enough TDS for an SSPI login.
class _FakeServer {
  _FakeServer(this.acceptor);
  final _Acceptor acceptor;
  late ServerSocket _server;
  final loginFlags = Completer<int>();
  final sspiPacketTypes = <int>[];

  int get port => _server.port;

  Future<void> start() async {
    _server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_serve);
  }

  Future<void> close() => _server.close();

  Future<void> _serve(Socket socket) async {
    final decoder = PacketDecoder();
    final messages = StreamController<(int, Uint8List)>();
    final builder = BytesBuilder();
    socket.listen((data) {
      for (final p in decoder.add(data)) {
        builder.add(p.payload);
        if (p.isEndOfMessage) messages.add((p.type, builder.takeBytes()));
      }
    });
    final it = StreamIterator(messages.stream);

    void send(Uint8List payload) {
      for (final p in encodeMessage(PacketType.tabularResult, payload, 4096)) {
        socket.add(p);
      }
    }

    // PRELOGIN -> answer "encryption not supported".
    await it.moveNext();
    send(Uint8List.fromList([
      0x00, 0, 11, 0, 6, //
      0x01, 0, 17, 0, 1, //
      0xFF,
      16, 0, 0x10, 0x7F, 0, 0, // version
      0x02, // ENCRYPT_NOT_SUP
    ]));

    // LOGIN7 with an SSPI token.
    await it.moveNext();
    final login = it.current.$2;
    final r = ByteReader(login);
    loginFlags.complete(login[25]); // OptionFlags2
    r.position = 78;
    final sspiOffset = r.u16();
    final sspiLength = r.u16();
    final negotiate = login.sublist(sspiOffset, sspiOffset + sspiLength);
    final challenge = await acceptor.challenge(negotiate);
    send((ByteWriter()
          ..u8(0xED)
          ..u16le(challenge.length)
          ..bytes(challenge))
        .toBytes());

    // SSPI message with AUTHENTICATE.
    await it.moveNext();
    sspiPacketTypes.add(it.current.$1);
    final ok = await acceptor.verify(it.current.$2);
    final w = ByteWriter();
    if (ok) {
      final name = (ByteWriter()..bVarchar('Microsoft SQL Server')).toBytes();
      w
        ..u8(0xAD)
        ..u16le(1 + 4 + name.length + 4)
        ..u8(1)
        ..u32be(0x74000004)
        ..bytes(name)
        ..bytes([16, 0, 0x10, 0xE5]);
    } else {
      final err = ByteWriter()
        ..i32le(18456)
        ..u8(1)
        ..u8(14)
        ..usVarchar('Login failed.')
        ..bVarchar('fake')
        ..bVarchar('')
        ..i32le(1);
      w
        ..u8(0xAA)
        ..u16le(err.length)
        ..bytes(err.toBytes());
    }
    w
      ..u8(0xFD)
      ..u16le(ok ? 0 : 2)
      ..u16le(0)
      ..u64le(0);
    send(w.toBytes());
    await it.cancel();
    await socket.close();
  }
}

ConnectionOptions _options(int port, SqlAuthentication auth) =>
    ConnectionOptions(
      server: '127.0.0.1,$port',
      authentication: auth,
      encrypt: EncryptMode.optional,
      sessionSetupSql: null,
      workstationId: 'LAPTOP',
    );

void main() {
  test('NTLM login: NEGOTIATE in LOGIN7, AUTHENTICATE in an SSPI message',
      () async {
    final acceptor = _CannedAcceptor();
    final server = _FakeServer(acceptor);
    await server.start();
    addTearDown(server.close);
    final conn = await SqlConnection.connect(_options(
        server.port,
        const NtlmAuthentication(
            domain: 'CONTOSO', userName: 'alice', password: 'pw')));
    expect(conn.serverInfo.productName, 'Microsoft SQL Server');
    expect(await server.loginFlags.future & 0x80, 0x80); // fIntSecurity
    expect(server.sspiPacketTypes, [PacketType.sspi]);
    final auth = acceptor.authenticate!;
    final user = ByteReader(auth, 36);
    final len = user.u16();
    user.u16();
    expect(decodeUcs2(auth, user.u32(), len), 'alice');
    await conn.close();
  });

  final python = Platform.environment['PYSPNEGO_PYTHON'];
  final skip = python == null ? 'Set PYSPNEGO_PYTHON to run' : null;

  test('NTLM login validated by pyspnego', () async {
    final acceptor = _PySpnegoAcceptor(python!);
    await acceptor.start();
    final server = _FakeServer(acceptor);
    await server.start();
    addTearDown(server.close);
    final conn = await SqlConnection.connect(_options(
        server.port,
        const NtlmAuthentication(
            domain: 'CONTOSO', userName: 'alice', password: 'Secr3t!pass')));
    expect(conn.isOpen, isTrue);
    await conn.close();
  }, skip: skip);

  test('NTLM login with a wrong password surfaces the server error', () async {
    final acceptor = _PySpnegoAcceptor(python!);
    await acceptor.start();
    final server = _FakeServer(acceptor);
    await server.start();
    addTearDown(server.close);
    await expectLater(
      SqlConnection.connect(_options(
          server.port,
          const NtlmAuthentication(
              domain: 'CONTOSO', userName: 'alice', password: 'nope'))),
      throwsA(
          isA<SqlServerException>().having((e) => e.number, 'number', 18456)),
    );
  }, skip: skip);

  test('integrated auth explains itself off Windows', () async {
    if (Platform.isWindows) return;
    final server = _FakeServer(_CannedAcceptor());
    await server.start();
    addTearDown(server.close);
    await expectLater(
      SqlConnection.connect(
          _options(server.port, const WindowsIntegratedAuthentication())),
      throwsA(isA<SqlUnsupportedException>()),
    );
  });
}
