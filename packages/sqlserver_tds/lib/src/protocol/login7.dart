import 'dart:typed_data';

import 'buffer.dart';

/// TDS 7.4, the version used for SQL Server 2012 and later.
const int tdsVersion74 = 0x74000004;

/// Inputs for a LOGIN7 message, MS-TDS 2.2.6.4.
class Login7Request {
  const Login7Request({
    required this.hostName,
    required this.appName,
    required this.serverName,
    this.userName = '',
    this.password = '',
    this.database = '',
    this.language = '',
    this.libraryName = 'sqlserver_tds',
    this.packetSize = 8000,
    this.clientPid = 0,
    this.readOnlyIntent = false,
    this.sspi,
    this.fedAuthToken,
    this.fedAuthEcho = false,
    this.clientLcid = 0x0409,
  });

  final String hostName;
  final String appName;
  final String serverName;
  final String userName;
  final String password;
  final String database;
  final String language;
  final String libraryName;
  final int packetSize;
  final int clientPid;
  final bool readOnlyIntent;

  /// Initial SSPI token (integrated/NTLM authentication).
  final Uint8List? sspi;

  /// Entra ID access token (FEDAUTH feature, SECURITYTOKEN library).
  final String? fedAuthToken;

  /// Echo of the server's FEDAUTHREQUIRED PRELOGIN answer.
  final bool fedAuthEcho;
  final int clientLcid;
}

abstract final class FeatureId {
  static const sessionRecovery = 0x01;
  static const fedAuth = 0x02;
  static const columnEncryption = 0x04;
  static const globalTransactions = 0x05;
  static const azureSqlSupport = 0x08;
  static const dataClassification = 0x09;
  static const utf8Support = 0x0A;
  static const terminator = 0xFF;
}

/// Password obfuscation from MS-TDS 2.2.6.4: swap nibbles, XOR 0xA5.
Uint8List obfuscatePassword(String password) {
  final out = Uint8List(password.length * 2);
  for (var i = 0; i < password.length; i++) {
    final c = password.codeUnitAt(i);
    out[2 * i] = _scramble(c & 0xFF);
    out[2 * i + 1] = _scramble(c >> 8);
  }
  return out;
}

int _scramble(int b) => (((b & 0x0F) << 4) | (b >> 4)) ^ 0xA5;

Uint8List buildLogin7(Login7Request r) {
  // Feature extension block (only when needed).
  Uint8List? featureExt;
  if (r.fedAuthToken != null) {
    final token = ByteWriter()..ucs2(r.fedAuthToken!);
    final tokenBytes = token.toBytes();
    final fx = ByteWriter()
      ..u8(FeatureId.fedAuth)
      ..u32le(1 + 4 + tokenBytes.length)
      // bFedAuthLibrary = SECURITYTOKEN (0x01) in bits 1-7, echo in bit 0.
      ..u8((0x01 << 1) | (r.fedAuthEcho ? 1 : 0))
      ..u32le(tokenBytes.length)
      ..bytes(tokenBytes)
      ..u8(FeatureId.terminator);
    featureExt = fx.toBytes();
  }

  const fixedLength = 94;
  final variable = ByteWriter();
  final offsets = <(int, int)>[];
  var cursor = fixedLength;

  void addString(String s, {Uint8List? raw}) {
    final bytes = raw ?? (ByteWriter()..ucs2(s)).toBytes();
    offsets.add((cursor, raw != null ? s.length : s.length));
    variable.bytes(bytes);
    cursor += bytes.length;
  }

  addString(r.hostName);
  addString(r.userName);
  addString(r.password, raw: obfuscatePassword(r.password));
  addString(r.appName);
  addString(r.serverName);
  // ibExtension: points at a DWORD holding the FeatureExt offset.
  final extensionOffsetPos = cursor;
  if (featureExt != null) {
    offsets.add((cursor, 4));
    variable.u32le(0); // patched below
    cursor += 4;
  } else {
    offsets.add((cursor, 0));
  }
  addString(r.libraryName);
  addString(r.language);
  addString(r.database);
  final sspiOffset = cursor;
  final sspi = r.sspi ?? Uint8List(0);
  variable.bytes(sspi);
  cursor += sspi.length;
  final attachDbOffset = cursor; // empty
  final changePasswordOffset = cursor; // empty
  var featureExtOffset = 0;
  if (featureExt != null) {
    featureExtOffset = cursor;
    variable.bytes(featureExt);
    cursor += featureExt.length;
  }
  final total = cursor;

  final w = ByteWriter(total);
  w.u32le(total);
  w.u32le(tdsVersion74);
  w.u32le(r.packetSize);
  w.u32le(0x00000007); // client program version
  w.u32le(r.clientPid);
  w.u32le(0); // connection id
  // OptionFlags1: fUseDB | fDatabase (fatal) | fSetLang
  w.u8(0x20 | 0x40 | 0x80);
  // OptionFlags2: fLanguage (fatal) | fODBC | fIntSecurity (SSPI)
  w.u8(0x01 | 0x02 | (r.sspi != null ? 0x80 : 0));
  // TypeFlags: fReadOnlyIntent
  w.u8(r.readOnlyIntent ? 0x20 : 0);
  // OptionFlags3: fUnknownCollationHandling | fExtension
  w.u8(0x08 | (featureExt != null ? 0x10 : 0));
  w.i32le(0); // client time zone
  w.u32le(r.clientLcid);
  for (final (offset, length) in offsets) {
    w.u16le(offset);
    w.u16le(length);
  }
  w.zeros(6); // ClientID (MAC address)
  w.u16le(sspiOffset);
  w.u16le(sspi.length > 0xFFFF ? 0xFFFF : sspi.length);
  w.u16le(attachDbOffset);
  w.u16le(0);
  w.u16le(changePasswordOffset);
  w.u16le(0);
  w.u32le(sspi.length > 0xFFFF ? sspi.length : 0); // cbSSPILong
  assert(w.length == fixedLength);
  w.bytes(variable.toBytes());
  if (featureExt != null) {
    w.setU32le(extensionOffsetPos, featureExtOffset);
  }
  return w.toBytes();
}
