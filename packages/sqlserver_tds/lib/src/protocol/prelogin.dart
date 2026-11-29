import 'dart:typed_data';

import '../exceptions.dart';
import 'buffer.dart';

/// PRELOGIN encryption option values, MS-TDS 2.2.6.5.
abstract final class PreloginEncryption {
  static const off = 0x00;
  static const on = 0x01;
  static const notSupported = 0x02;
  static const required = 0x03;
}

abstract final class _Option {
  static const version = 0x00;
  static const encryption = 0x01;
  static const instOpt = 0x02;
  static const threadId = 0x03;
  static const mars = 0x04;
  static const fedAuthRequired = 0x06;
  static const terminator = 0xFF;
}

/// Builds the client PRELOGIN payload.
Uint8List buildPrelogin({
  required int encryption,
  bool fedAuthRequired = false,
  String instance = '',
  int threadId = 0,
}) {
  final options = <(int, List<int>)>[
    // Client version 0.1.0.0, sub-build 0.
    (_Option.version, [0x00, 0x01, 0x00, 0x00, 0x00, 0x00]),
    (_Option.encryption, [encryption]),
    (_Option.instOpt, [...instance.codeUnits.map((c) => c & 0xFF), 0x00]),
    (
      _Option.threadId,
      [threadId >> 24, threadId >> 16, threadId >> 8, threadId]
          .map((b) => b & 0xFF)
          .toList()
    ),
    (_Option.mars, [0x00]),
    if (fedAuthRequired) (_Option.fedAuthRequired, [0x01]),
  ];
  final headerSize = options.length * 5 + 1;
  final w = ByteWriter();
  var offset = headerSize;
  for (final (token, data) in options) {
    w.u8(token);
    w.u16be(offset);
    w.u16be(data.length);
    offset += data.length;
  }
  w.u8(_Option.terminator);
  for (final (_, data) in options) {
    w.bytes(data);
  }
  return w.toBytes();
}

/// Server answer to PRELOGIN.
class PreloginResponse {
  const PreloginResponse({
    required this.encryption,
    required this.versionMajor,
    required this.versionMinor,
    required this.versionBuild,
    required this.fedAuthRequired,
  });

  final int encryption;
  final int versionMajor;
  final int versionMinor;
  final int versionBuild;
  final bool fedAuthRequired;
}

PreloginResponse parsePrelogin(Uint8List payload) {
  int? encryption;
  var major = 0, minor = 0, build = 0;
  var fedAuth = false;
  var i = 0;
  while (i < payload.length && payload[i] != _Option.terminator) {
    if (i + 5 > payload.length) {
      throw const TdsProtocolException('Truncated PRELOGIN response.');
    }
    final token = payload[i];
    final offset = (payload[i + 1] << 8) | payload[i + 2];
    final length = (payload[i + 3] << 8) | payload[i + 4];
    i += 5;
    if (offset + length > payload.length) {
      throw const TdsProtocolException('Invalid PRELOGIN option offset.');
    }
    switch (token) {
      case _Option.version when length >= 4:
        major = payload[offset];
        minor = payload[offset + 1];
        build = (payload[offset + 2] << 8) | payload[offset + 3];
      case _Option.encryption when length >= 1:
        encryption = payload[offset];
      case _Option.fedAuthRequired when length >= 1:
        fedAuth = payload[offset] == 0x01;
    }
  }
  if (encryption == null) {
    throw const TdsProtocolException(
        'PRELOGIN response has no ENCRYPTION option.');
  }
  return PreloginResponse(
    encryption: encryption & 0x0F,
    versionMajor: major,
    versionMinor: minor,
    versionBuild: build,
    fedAuthRequired: fedAuth,
  );
}
