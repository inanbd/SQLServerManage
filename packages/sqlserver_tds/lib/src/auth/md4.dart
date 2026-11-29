import 'dart:typed_data';

/// MD4 (RFC 1320). Only used to derive the NTLM password hash; MD4 is
/// broken and must not be used for anything else.
Uint8List md4(List<int> message) {
  final ml = message.length;
  final paddedLength = ((ml + 8) ~/ 64 + 1) * 64;
  final data = Uint8List(paddedLength)
    ..setRange(0, ml, message)
    ..[ml] = 0x80;
  final bd = ByteData.sublistView(data);
  final bitLength = ml * 8;
  bd.setUint32(paddedLength - 8, bitLength & 0xFFFFFFFF, Endian.little);
  bd.setUint32(paddedLength - 4, (bitLength >> 32) & 0xFFFFFFFF, Endian.little);

  var a = 0x67452301, b = 0xefcdab89, c = 0x98badcfe, d = 0x10325476;
  int rotl(int x, int s) => ((x << s) | (x >> (32 - s))) & 0xFFFFFFFF;
  int f(int x, int y, int z) => (x & y) | (~x & z);
  int g(int x, int y, int z) => (x & y) | (x & z) | (y & z);
  int h(int x, int y, int z) => x ^ y ^ z;

  final x = List<int>.filled(16, 0);
  for (var block = 0; block < paddedLength; block += 64) {
    for (var i = 0; i < 16; i++) {
      x[i] = bd.getUint32(block + i * 4, Endian.little);
    }
    final aa = a, bb = b, cc = c, dd = d;

    // Round 1
    for (final i in const [0, 4, 8, 12]) {
      a = rotl((a + f(b, c, d) + x[i]) & 0xFFFFFFFF, 3);
      d = rotl((d + f(a, b, c) + x[i + 1]) & 0xFFFFFFFF, 7);
      c = rotl((c + f(d, a, b) + x[i + 2]) & 0xFFFFFFFF, 11);
      b = rotl((b + f(c, d, a) + x[i + 3]) & 0xFFFFFFFF, 19);
    }
    // Round 2
    for (final i in const [0, 1, 2, 3]) {
      a = rotl((a + g(b, c, d) + x[i] + 0x5a827999) & 0xFFFFFFFF, 3);
      d = rotl((d + g(a, b, c) + x[i + 4] + 0x5a827999) & 0xFFFFFFFF, 5);
      c = rotl((c + g(d, a, b) + x[i + 8] + 0x5a827999) & 0xFFFFFFFF, 9);
      b = rotl((b + g(c, d, a) + x[i + 12] + 0x5a827999) & 0xFFFFFFFF, 13);
    }
    // Round 3
    for (final i in const [0, 2, 1, 3]) {
      a = rotl((a + h(b, c, d) + x[i] + 0x6ed9eba1) & 0xFFFFFFFF, 3);
      d = rotl((d + h(a, b, c) + x[i + 8] + 0x6ed9eba1) & 0xFFFFFFFF, 9);
      c = rotl((c + h(d, a, b) + x[i + 4] + 0x6ed9eba1) & 0xFFFFFFFF, 11);
      b = rotl((b + h(c, d, a) + x[i + 12] + 0x6ed9eba1) & 0xFFFFFFFF, 15);
    }

    a = (a + aa) & 0xFFFFFFFF;
    b = (b + bb) & 0xFFFFFFFF;
    c = (c + cc) & 0xFFFFFFFF;
    d = (d + dd) & 0xFFFFFFFF;
  }
  final out = ByteData(16)
    ..setUint32(0, a, Endian.little)
    ..setUint32(4, b, Endian.little)
    ..setUint32(8, c, Endian.little)
    ..setUint32(12, d, Endian.little);
  return out.buffer.asUint8List();
}
