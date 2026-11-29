import 'dart:convert';
import 'dart:typed_data';

import 'package:sqlserver_tds/src/auth/md4.dart';
import 'package:sqlserver_tds/src/auth/ntlm.dart';
import 'package:sqlserver_tds/src/auth/sspi.dart';
import 'package:sqlserver_tds/src/auth/windows_sspi.dart';
import 'package:sqlserver_tds/src/protocol/buffer.dart';
import 'package:test/test.dart';

String hex(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
Uint8List unhex(String s) => Uint8List.fromList([
      for (var i = 0; i < s.length; i += 2)
        int.parse(s.substring(i, i + 2), radix: 16),
    ]);

/// Target info from MS-NLMP 4.2.4: NbDomainName "Domain",
/// NbComputerName "Server", EOL.
Uint8List specTargetInfo() {
  final w = ByteWriter();
  void av(int id, String v) {
    final b = (ByteWriter()..ucs2(v)).toBytes();
    w
      ..u16le(id)
      ..u16le(b.length)
      ..bytes(b);
  }

  av(2, 'Domain');
  av(1, 'Server');
  w
    ..u16le(0)
    ..u16le(0);
  return w.toBytes();
}

void main() {
  test('MD4 matches RFC 1320 test suite', () {
    expect(hex(md4([])), '31d6cfe0d16ae931b73c59d7e0c089c0');
    expect(hex(md4(ascii.encode('a'))), 'bde52cb31de33e46245e05fbdbd6fb24');
    expect(hex(md4(ascii.encode('abc'))), 'a448017aaf21d8525fc10ae87aa6729d');
    expect(hex(md4(ascii.encode('message digest'))),
        'd9130a8164549fe818874806e1c7014b');
    expect(
        hex(md4(ascii.encode(
            '12345678901234567890123456789012345678901234567890123456789012345678901234567890'))),
        'e33b4ddc9c38f2199c3e7b164fcc0536');
  });

  group('MS-NLMP 4.2.4 NTLMv2 test vectors', () {
    final serverChallenge = unhex('0123456789abcdef');
    final clientChallenge = unhex('aaaaaaaaaaaaaaaa');
    final time = Uint8List(8);

    test('NTOWFv1 and NTOWFv2', () {
      expect(hex(ntowfv1('Password')), 'a4f49c406510bdcab6824ee7c30fd852');
      expect(hex(ntowfv2('Password', 'User', 'Domain')),
          '0c868a403bfd7a93a3001ef22ef02e3f');
    });

    test('LMv2 response', () {
      final key = ntowfv2('Password', 'User', 'Domain');
      expect(hex(lmv2Response(key, serverChallenge, clientChallenge)),
          '86c35097ac9cec102554764a57cccc19aaaaaaaaaaaaaaaa');
    });

    test('NTProofStr and session base key', () {
      final key = ntowfv2('Password', 'User', 'Domain');
      final r = ntlmv2Response(
          key, serverChallenge, clientChallenge, time, specTargetInfo());
      expect(hex(r.ntProofStr), '68cd0ab851e51c96aabc927bebef6a1c');
      expect(hex(r.sessionBaseKey), '8de40ccadbc14a82f15cb0ad0de95ca3');
    });
  });

  group('NTLM messages', () {
    Uint8List challengeMessage({bool withTimestamp = true}) {
      final info = ByteWriter();
      void av(int id, List<int> v) => info
        ..u16le(id)
        ..u16le(v.length)
        ..bytes(v);
      av(2, (ByteWriter()..ucs2('CONTOSO')).toBytes());
      av(1, (ByteWriter()..ucs2('SQL01')).toBytes());
      if (withTimestamp) av(7, List.filled(8, 1));
      info
        ..u16le(0)
        ..u16le(0);
      final infoBytes = info.toBytes();
      final w = ByteWriter()
        ..bytes('NTLMSSP'.codeUnits)
        ..u8(0)
        ..u32le(2)
        ..u16le(0)
        ..u16le(0)
        ..u32le(56) // target name (empty)
        ..u32le(NtlmContext.negotiateFlags)
        ..bytes(unhex('0123456789abcdef'))
        ..zeros(8)
        ..u16le(infoBytes.length)
        ..u16le(infoBytes.length)
        ..u32le(56)
        ..zeros(8) // version
        ..bytes(infoBytes);
      return w.toBytes();
    }

    test('negotiate message layout', () {
      final ctx = NtlmContext(domain: 'D', userName: 'u', password: 'p');
      final m = ctx.initialToken();
      expect(m.length, 40);
      expect(ascii.decode(m.sublist(0, 7)), 'NTLMSSP');
      expect(ByteReader(m, 8).u32(), 1);
      expect(ByteReader(m, 12).u32(), NtlmContext.negotiateFlags);
    });

    test('authenticate carries user, domain, SPN, channel bindings and MIC',
        () {
      final ctx = NtlmContext(
        domain: 'CONTOSO',
        userName: 'alice',
        password: 'Secret1!',
        workstation: 'LAPTOP',
        targetSpn: sqlServerSpn('sql01.contoso.com', 1433),
        channelBindingHash: Uint8List.fromList(List.filled(16, 7)),
      );
      ctx.initialToken();
      final auth = ctx.respond(challengeMessage())!;
      expect(ctx.isComplete, isTrue);
      final r = ByteReader(auth);
      expect(ascii.decode(auth.sublist(0, 7)), 'NTLMSSP');
      expect((r..position = 8).u32(), 3);

      (int, int) field(int at) {
        final fr = ByteReader(auth, at);
        final len = fr.u16();
        fr.u16();
        return (fr.u32(), len);
      }

      String text(int at) {
        final (off, len) = field(at);
        return decodeUcs2(auth, off, len);
      }

      expect(text(28), 'CONTOSO');
      expect(text(36), 'alice');
      expect(text(44), 'LAPTOP');
      // LM response is zeros when the server sent a timestamp.
      final (lmOff, lmLen) = field(12);
      expect(lmLen, 24);
      expect(auth.sublist(lmOff, lmOff + 24), everyElement(0));
      // MIC is present (non-zero).
      expect(auth.sublist(72, 88).any((b) => b != 0), isTrue);
      // The NT response embeds our AV pairs.
      final (ntOff, ntLen) = field(20);
      final nt = auth.sublist(ntOff, ntOff + ntLen);
      final ntText = String.fromCharCodes(nt);
      expect(
          ntText.contains(String.fromCharCodes((ByteWriter()
                ..ucs2('MSSQLSvc/sql01.contoso.com:1433'))
              .toBytes())),
          isTrue);
      expect(hex(nt).contains('0a001000${'07' * 16}'), isTrue);
    });

    test('without a server timestamp: LMv2 response and no MIC', () {
      final ctx = NtlmContext(domain: 'D', userName: 'u', password: 'p');
      ctx.initialToken();
      final auth = ctx.respond(challengeMessage(withTimestamp: false))!;
      expect(auth.sublist(72, 88), everyElement(0));
      final lmLen = ByteReader(auth, 12).u16();
      expect(lmLen, 24);
    });

    test('rejects garbage challenges', () {
      final ctx = NtlmContext(domain: 'D', userName: 'u', password: 'p');
      expect(() => ctx.respond(Uint8List(60)), throwsA(anything));
    });
  });

  test('SSPI structs match the Windows x64 layout', () {
    final sizes = sspiStructSizes();
    expect(sizes.secHandle, 16);
    expect(sizes.secBuffer, 16);
    expect(sizes.secBufferDesc, 16);
  });

  test('channel binding hash is deterministic and 16 bytes', () {
    final h1 = tlsChannelBindingHash(Uint8List.fromList([0x30, 0x03, 1, 2, 3]));
    final h2 = tlsChannelBindingHash(Uint8List.fromList([0x30, 0x03, 1, 2, 3]));
    expect(h1.length, 16);
    expect(h1, h2);
  });
}
