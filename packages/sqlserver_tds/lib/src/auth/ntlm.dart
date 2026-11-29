import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../exceptions.dart';
import '../protocol/buffer.dart';
import 'md4.dart';
import 'sspi.dart';

/// NTLM negotiate flags (MS-NLMP 2.2.2.5).
abstract final class NtlmFlags {
  static const unicode = 0x00000001;
  static const requestTarget = 0x00000004;
  static const ntlm = 0x00000200;
  static const alwaysSign = 0x00008000;
  static const extendedSessionSecurity = 0x00080000;
  static const targetInfo = 0x00800000;
  static const version = 0x02000000;
  static const bits128 = 0x20000000;
  static const bits56 = 0x80000000;
}

abstract final class _AvId {
  static const eol = 0;
  static const flags = 6;
  static const timestamp = 7;
  static const targetName = 9;
  static const channelBindings = 10;
}

const _signature = [0x4E, 0x54, 0x4C, 0x4D, 0x53, 0x53, 0x50, 0x00];

/// NTLMv2 client (MS-NLMP), in pure Dart.
///
/// Produces NEGOTIATE, then answers the server's CHALLENGE with an
/// AUTHENTICATE message carrying an NTLMv2 response, a MIC, the target SPN
/// and (when available) TLS channel bindings for Extended Protection.
class NtlmContext implements SspiContext {
  NtlmContext({
    required this.domain,
    required this.userName,
    required this.password,
    this.workstation = '',
    this.targetSpn,
    this.channelBindingHash,
    Random? random,
    DateTime Function()? clock,
  })  : _random = random ?? Random.secure(),
        _clock = clock ?? DateTime.now;

  final String domain;
  final String userName;
  final String password;
  final String workstation;

  /// e.g. `MSSQLSvc/sql01.contoso.com:1433`.
  final String? targetSpn;

  /// MD5 of the gss_channel_bindings_struct, see [tlsChannelBindingHash].
  final Uint8List? channelBindingHash;

  final Random _random;
  final DateTime Function() _clock;

  static const int negotiateFlags = NtlmFlags.unicode |
      NtlmFlags.requestTarget |
      NtlmFlags.ntlm |
      NtlmFlags.alwaysSign |
      NtlmFlags.extendedSessionSecurity |
      NtlmFlags.targetInfo |
      NtlmFlags.version |
      NtlmFlags.bits128 |
      NtlmFlags.bits56;

  Uint8List? _negotiate;
  bool _done = false;

  @override
  bool get isComplete => _done;

  @override
  void dispose() {}

  @override
  Uint8List initialToken() {
    final w = ByteWriter(40)
      ..bytes(_signature)
      ..u32le(1)
      ..u32le(negotiateFlags)
      ..zeros(8) // domain name fields
      ..zeros(8); // workstation fields
    _writeVersion(w);
    return _negotiate = w.toBytes();
  }

  @override
  Uint8List? respond(Uint8List challenge) {
    final negotiate = _negotiate ?? initialToken();
    final c = NtlmChallenge.parse(challenge);
    final clientChallenge =
        Uint8List.fromList(List.generate(8, (_) => _random.nextInt(256)));
    final timestamp = c.timestamp ?? _fileTime(_clock());
    final auth = buildAuthenticate(
      negotiate: negotiate,
      challengeMessage: challenge,
      challenge: c,
      clientChallenge: clientChallenge,
      timestamp: timestamp,
    );
    _done = true;
    return auth;
  }

  /// Builds AUTHENTICATE_MESSAGE. Exposed for deterministic tests.
  Uint8List buildAuthenticate({
    required Uint8List negotiate,
    required Uint8List challengeMessage,
    required NtlmChallenge challenge,
    required Uint8List clientChallenge,
    required Uint8List timestamp,
  }) {
    final responseKey = ntowfv2(password, userName, domain);

    // Target info sent back to the server, with our additions.
    final hasTimestamp = challenge.timestamp != null;
    final pairs = <int, Uint8List>{...challenge.targetInfo};
    var avFlags = 0;
    if (pairs[_AvId.flags] case final f? when f.length == 4) {
      avFlags = ByteData.sublistView(f).getUint32(0, Endian.little);
    }
    if (hasTimestamp) avFlags |= 0x2; // MIC present
    pairs[_AvId.flags] = (ByteData(4)..setUint32(0, avFlags, Endian.little))
        .buffer
        .asUint8List();
    pairs[_AvId.channelBindings] = channelBindingHash ?? Uint8List(16);
    if (targetSpn != null && targetSpn!.isNotEmpty) {
      pairs[_AvId.targetName] = (ByteWriter()..ucs2(targetSpn!)).toBytes();
    }
    final info = ByteWriter();
    for (final MapEntry(:key, :value) in pairs.entries) {
      if (key == _AvId.eol) continue;
      info
        ..u16le(key)
        ..u16le(value.length)
        ..bytes(value);
    }
    info
      ..u16le(_AvId.eol)
      ..u16le(0);

    final (:ntProofStr, :ntResponse, :sessionBaseKey) = ntlmv2Response(
        responseKey,
        challenge.serverChallenge,
        clientChallenge,
        timestamp,
        info.toBytes());
    final lmResponse = hasTimestamp
        ? Uint8List(24)
        : lmv2Response(responseKey, challenge.serverChallenge, clientChallenge);

    final flags = challenge.flags & negotiateFlags;
    final domainBytes = (ByteWriter()..ucs2(domain)).toBytes();
    final userBytes = (ByteWriter()..ucs2(userName)).toBytes();
    final wsBytes = (ByteWriter()..ucs2(workstation)).toBytes();

    const headerLength = 88;
    final payload = ByteWriter();
    final w = ByteWriter(headerLength + 512)
      ..bytes(_signature)
      ..u32le(3);
    var offset = headerLength;
    void field(Uint8List data) {
      w
        ..u16le(data.length)
        ..u16le(data.length)
        ..u32le(offset);
      payload.bytes(data);
      offset += data.length;
    }

    field(lmResponse);
    field(ntResponse);
    field(domainBytes);
    field(userBytes);
    field(wsBytes);
    field(Uint8List(0)); // encrypted random session key (no KEY_EXCH)
    w.u32le(flags);
    _writeVersion(w);
    final micOffset = w.length;
    w.zeros(16); // MIC, filled below
    assert(w.length == headerLength);
    w.bytes(payload.toBytes());
    final message = w.toBytes();

    if (hasTimestamp) {
      // ExportedSessionKey == SessionBaseKey without KEY_EXCH.
      final mic = _hmac(
          sessionBaseKey, [...negotiate, ...challengeMessage, ...message]);
      message.setRange(micOffset, micOffset + 16, mic);
    }
    return message;
  }

  static void _writeVersion(ByteWriter w) {
    w
      ..u8(10) // major
      ..u8(0) // minor
      ..u16le(19041) // build
      ..zeros(3)
      ..u8(0x0F); // NTLMSSP_REVISION_W2K3
  }
}

/// Parsed CHALLENGE_MESSAGE.
class NtlmChallenge {
  NtlmChallenge(this.flags, this.serverChallenge, this.targetInfo);

  final int flags;
  final Uint8List serverChallenge;

  /// AV pairs keyed by AvId, in server order.
  final Map<int, Uint8List> targetInfo;

  Uint8List? get timestamp => targetInfo[_AvId.timestamp];

  factory NtlmChallenge.parse(Uint8List m) {
    if (m.length < 48 ||
        !_startsWith(m, _signature) ||
        ByteData.sublistView(m).getUint32(8, Endian.little) != 2) {
      throw const TdsProtocolException('Invalid NTLM CHALLENGE message.');
    }
    final r = ByteReader(m);
    r.position = 20;
    final flags = r.u32();
    final serverChallenge = r.take(8);
    r.position = 40;
    final infoLength = r.u16();
    r.u16();
    final infoOffset = r.u32();
    final pairs = <int, Uint8List>{};
    if (infoLength > 0 && infoOffset + infoLength <= m.length) {
      final ir = ByteReader(m, infoOffset, infoOffset + infoLength);
      while (ir.remaining >= 4) {
        final id = ir.u16();
        final len = ir.u16();
        if (id == _AvId.eol) break;
        pairs[id] = ir.take(len);
      }
    }
    return NtlmChallenge(flags, serverChallenge, pairs);
  }
}

bool _startsWith(Uint8List data, List<int> prefix) {
  for (var i = 0; i < prefix.length; i++) {
    if (data[i] != prefix[i]) return false;
  }
  return true;
}

Uint8List _hmac(List<int> key, List<int> data) =>
    Uint8List.fromList(Hmac(md5, key).convert(data).bytes);

/// NTLMv2 response (MS-NLMP 3.3.2) for the given target info AV pairs.
({Uint8List ntProofStr, Uint8List ntResponse, Uint8List sessionBaseKey})
    ntlmv2Response(Uint8List responseKey, Uint8List serverChallenge,
        Uint8List clientChallenge, Uint8List timestamp, Uint8List targetInfo) {
  final temp = (ByteWriter()
        ..u8(1)
        ..u8(1)
        ..zeros(6)
        ..bytes(timestamp)
        ..bytes(clientChallenge)
        ..zeros(4)
        ..bytes(targetInfo)
        ..zeros(4))
      .toBytes();
  final ntProofStr = _hmac(responseKey, [...serverChallenge, ...temp]);
  return (
    ntProofStr: ntProofStr,
    ntResponse: Uint8List.fromList([...ntProofStr, ...temp]),
    sessionBaseKey: _hmac(responseKey, ntProofStr),
  );
}

/// LMv2 response (MS-NLMP 3.3.2).
Uint8List lmv2Response(Uint8List responseKey, Uint8List serverChallenge,
        Uint8List clientChallenge) =>
    Uint8List.fromList([
      ..._hmac(responseKey, [...serverChallenge, ...clientChallenge]),
      ...clientChallenge,
    ]);

/// NT hash: MD4 of the UTF-16LE password.
Uint8List ntowfv1(String password) =>
    md4((ByteWriter()..ucs2(password)).toBytes());

/// NTOWFv2 (MS-NLMP 3.3.2).
Uint8List ntowfv2(String password, String user, String domain) => _hmac(
    ntowfv1(password),
    (ByteWriter()..ucs2(user.toUpperCase() + domain)).toBytes());

/// Windows FILETIME (100 ns since 1601-01-01 UTC) as 8 little-endian bytes.
Uint8List _fileTime(DateTime t) {
  final ticks = t.toUtc().microsecondsSinceEpoch * 10 + 116444736000000000;
  final b = ByteData(8)
    ..setUint32(0, ticks & 0xFFFFFFFF, Endian.little)
    ..setUint32(4, (ticks >> 32) & 0xFFFFFFFF, Endian.little);
  return b.buffer.asUint8List();
}
