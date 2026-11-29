import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// A security-token exchange used for Windows authentication during login
/// (SSPI tokens carried in LOGIN7 and SSPI messages).
abstract interface class SspiContext {
  /// First token, sent inside LOGIN7.
  Uint8List initialToken();

  /// Answers a server token; `null` when nothing more needs to be sent.
  Uint8List? respond(Uint8List serverToken);

  bool get isComplete;

  /// Releases native resources, if any.
  void dispose() {}
}

/// Service principal name SQL Server registers: `MSSQLSvc/host:port`.
String sqlServerSpn(String host, int port) => 'MSSQLSvc/$host:$port';

/// MD5 of a `gss_channel_bindings_struct` carrying the RFC 5929
/// `tls-server-end-point` binding for the server certificate [certDer].
/// Used by NTLM for Extended Protection for Authentication.
Uint8List tlsChannelBindingHash(Uint8List certDer) {
  final certHash = _certificateHash(certDer);
  final appData = [...'tls-server-end-point:'.codeUnits, ...certHash];
  // Initiator and acceptor address types/lengths are all zero.
  final b = BytesBuilder()
    ..add(Uint8List(16))
    ..add(_u32(appData.length))
    ..add(appData);
  return Uint8List.fromList(md5.convert(b.takeBytes()).bytes);
}

List<int> _u32(int v) => [v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, v >> 24];

/// Hash of the certificate per RFC 5929 4.1: the certificate's own
/// signature hash, except MD5/SHA-1 which become SHA-256.
List<int> _certificateHash(Uint8List der) {
  final oid = _signatureAlgorithmOid(der);
  final Hash hash = switch (oid) {
    '1.2.840.113549.1.1.12' || '1.2.840.10045.4.3.3' => sha384,
    '1.2.840.113549.1.1.13' || '1.2.840.10045.4.3.4' => sha512,
    _ => sha256,
  };
  return hash.convert(der).bytes;
}

/// Reads Certificate.signatureAlgorithm.algorithm from DER.
String? _signatureAlgorithmOid(Uint8List der) {
  try {
    var p = 0;
    (int tag, int start, int end) element(int at) {
      final tag = der[at];
      var len = der[at + 1];
      var start = at + 2;
      if (len & 0x80 != 0) {
        final n = len & 0x7F;
        len = 0;
        for (var i = 0; i < n; i++) {
          len = (len << 8) | der[start + i];
        }
        start += n;
      }
      return (tag, start, start + len);
    }

    final cert = element(p); // Certificate SEQUENCE
    p = cert.$2;
    final tbs = element(p); // tbsCertificate
    p = tbs.$3;
    final alg = element(p); // AlgorithmIdentifier SEQUENCE
    final oid = element(alg.$2);
    if (oid.$1 != 0x06) return null;
    final bytes = der.sublist(oid.$2, oid.$3);
    final parts = <int>[bytes[0] ~/ 40, bytes[0] % 40];
    var value = 0;
    for (final b in bytes.skip(1)) {
      value = (value << 7) | (b & 0x7F);
      if (b & 0x80 == 0) {
        parts.add(value);
        value = 0;
      }
    }
    return parts.join('.');
  } catch (_) {
    return null;
  }
}
