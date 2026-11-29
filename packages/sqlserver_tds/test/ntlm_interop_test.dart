// Cross-checks the NTLM client against an independent acceptor (pyspnego).
// Skipped unless PYSPNEGO_PYTHON points to a Python with pyspnego installed.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:sqlserver_tds/src/auth/ntlm.dart';
import 'package:sqlserver_tds/src/auth/sspi.dart';
import 'package:test/test.dart';

final _python = Platform.environment['PYSPNEGO_PYTHON'];

String _hex(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
Uint8List _unhex(String s) => Uint8List.fromList([
      for (var i = 0; i < s.length; i += 2)
        int.parse(s.substring(i, i + 2), radix: 16),
    ]);

Future<String> _exchange(NtlmContext ctx, {String? channelAppDataHex}) async {
  final dir = await Directory.systemTemp.createTemp('ntlm');
  final users = File('${dir.path}/users')
    ..writeAsStringSync('CONTOSO:alice:Secr3t!pass\n');
  final proc = await Process.start(
    _python!,
    ['tool/ntlm_acceptor.py', if (channelAppDataHex != null) channelAppDataHex],
    environment: {'NTLM_USER_FILE': users.path},
  );
  final lines =
      proc.stdout.transform(utf8.decoder).transform(const LineSplitter());
  final it = StreamIterator(lines);
  proc.stdin.writeln(_hex(ctx.initialToken()));
  await proc.stdin.flush();
  if (!await it.moveNext()) {
    throw StateError(await proc.stderr.transform(utf8.decoder).join());
  }
  final challenge = _unhex(it.current);
  proc.stdin.writeln(_hex(ctx.respond(challenge)!));
  await proc.stdin.flush();
  await it.moveNext();
  final result = it.current;
  await proc.stdin.close();
  await proc.exitCode;
  await dir.delete(recursive: true);
  return result;
}

void main() {
  final skip = _python == null ? 'Set PYSPNEGO_PYTHON to run' : null;

  test('pyspnego accepts our AUTHENTICATE (with MIC)', () async {
    final result = await _exchange(NtlmContext(
      domain: 'CONTOSO',
      userName: 'alice',
      password: 'Secr3t!pass',
      workstation: 'LAPTOP',
      targetSpn: sqlServerSpn('sql01', 1433),
    ));
    expect(result, startsWith('OK'));
    expect(result.toLowerCase(), contains('alice'));
  }, skip: skip);

  test('pyspnego rejects a wrong password', () async {
    final result = await _exchange(
        NtlmContext(domain: 'CONTOSO', userName: 'alice', password: 'wrong'));
    expect(result, startsWith('FAIL'));
  }, skip: skip);

  test('channel bindings validate against the same certificate hash', () async {
    final certDer = Uint8List.fromList(List.generate(300, (i) => i & 0xFF));
    // RFC 5929 application data, as the acceptor computes it.
    final appData = [
      ...'tls-server-end-point:'.codeUnits,
      ...sha256.convert(certDer).bytes,
    ];
    final ok = await _exchange(
      NtlmContext(
        domain: 'CONTOSO',
        userName: 'alice',
        password: 'Secr3t!pass',
        channelBindingHash: tlsChannelBindingHash(certDer),
      ),
      channelAppDataHex: _hex(appData),
    );
    expect(ok, startsWith('OK'));
    final bad = await _exchange(
      NtlmContext(
        domain: 'CONTOSO',
        userName: 'alice',
        password: 'Secr3t!pass',
        channelBindingHash: Uint8List(16)..[0] = 1,
      ),
      channelAppDataHex: _hex(appData),
    );
    expect(bad, startsWith('FAIL'));
  }, skip: skip);
}
