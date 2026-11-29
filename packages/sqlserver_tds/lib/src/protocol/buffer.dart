import 'dart:typed_data';

/// Growable little-endian byte writer for building TDS messages.
class ByteWriter {
  ByteWriter([int initialCapacity = 256])
      : _bytes = Uint8List(initialCapacity) {
    _data = ByteData.sublistView(_bytes);
  }

  Uint8List _bytes;
  late ByteData _data;
  int _length = 0;

  int get length => _length;

  void _ensure(int extra) {
    final needed = _length + extra;
    if (needed <= _bytes.length) return;
    var cap = _bytes.length * 2;
    while (cap < needed) {
      cap *= 2;
    }
    final next = Uint8List(cap)..setRange(0, _length, _bytes);
    _bytes = next;
    _data = ByteData.sublistView(_bytes);
  }

  void u8(int v) {
    _ensure(1);
    _bytes[_length++] = v & 0xFF;
  }

  void u16le(int v) {
    _ensure(2);
    _data.setUint16(_length, v & 0xFFFF, Endian.little);
    _length += 2;
  }

  void u16be(int v) {
    _ensure(2);
    _data.setUint16(_length, v & 0xFFFF, Endian.big);
    _length += 2;
  }

  void u32le(int v) {
    _ensure(4);
    _data.setUint32(_length, v & 0xFFFFFFFF, Endian.little);
    _length += 4;
  }

  void u32be(int v) {
    _ensure(4);
    _data.setUint32(_length, v & 0xFFFFFFFF, Endian.big);
    _length += 4;
  }

  void i32le(int v) {
    _ensure(4);
    _data.setInt32(_length, v, Endian.little);
    _length += 4;
  }

  void u64le(int v) {
    _ensure(8);
    _data.setUint32(_length, v & 0xFFFFFFFF, Endian.little);
    _data.setUint32(_length + 4, (v >> 32) & 0xFFFFFFFF, Endian.little);
    _length += 8;
  }

  void bytes(List<int> b) {
    _ensure(b.length);
    _bytes.setRange(_length, _length + b.length, b);
    _length += b.length;
  }

  void zeros(int n) {
    _ensure(n);
    _bytes.fillRange(_length, _length + n, 0);
    _length += n;
  }

  /// UTF-16LE without length prefix.
  void ucs2(String s) {
    _ensure(s.length * 2);
    for (var i = 0; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      _bytes[_length++] = c & 0xFF;
      _bytes[_length++] = c >> 8;
    }
  }

  /// B_VARCHAR: 1-byte character count + UTF-16LE.
  void bVarchar(String s) {
    u8(s.length);
    ucs2(s);
  }

  /// US_VARCHAR: 2-byte character count + UTF-16LE.
  void usVarchar(String s) {
    u16le(s.length);
    ucs2(s);
  }

  /// Overwrites 2 bytes at [offset] (for back-patching lengths).
  void setU16le(int offset, int v) =>
      _data.setUint16(offset, v & 0xFFFF, Endian.little);

  void setU32le(int offset, int v) =>
      _data.setUint32(offset, v & 0xFFFFFFFF, Endian.little);

  Uint8List toBytes() => Uint8List.sublistView(_bytes, 0, _length);
}

/// Thrown by [ByteReader] when the buffer ends before a value does.
/// [requiredEnd] is a lower bound on the buffer end needed to make progress.
class NeedMoreData implements Exception {
  const NeedMoreData(this.requiredEnd);
  final int requiredEnd;

  @override
  String toString() => 'NeedMoreData($requiredEnd)';
}

/// Little-endian reader over a byte range that throws [NeedMoreData]
/// instead of reading past [end], so callers can retry when more bytes
/// arrive.
class ByteReader {
  ByteReader(this.bytes, [this.position = 0, int? end])
      : end = end ?? bytes.length,
        _data = ByteData.sublistView(bytes);

  final Uint8List bytes;
  final ByteData _data;
  int position;
  final int end;

  int get remaining => end - position;
  bool get isAtEnd => position >= end;

  void need(int n) {
    if (position + n > end) throw NeedMoreData(position + n);
  }

  int u8() {
    need(1);
    return bytes[position++];
  }

  int i8() {
    need(1);
    return _data.getInt8(position++);
  }

  int u16() {
    need(2);
    final v = _data.getUint16(position, Endian.little);
    position += 2;
    return v;
  }

  int i16() {
    need(2);
    final v = _data.getInt16(position, Endian.little);
    position += 2;
    return v;
  }

  int u16be() {
    need(2);
    final v = _data.getUint16(position, Endian.big);
    position += 2;
    return v;
  }

  int u32() {
    need(4);
    final v = _data.getUint32(position, Endian.little);
    position += 4;
    return v;
  }

  int i32() {
    need(4);
    final v = _data.getInt32(position, Endian.little);
    position += 4;
    return v;
  }

  int u32be() {
    need(4);
    final v = _data.getUint32(position, Endian.big);
    position += 4;
    return v;
  }

  /// Signed 64-bit (Dart ints are 64-bit on native platforms).
  int i64() {
    need(8);
    final lo = _data.getUint32(position, Endian.little);
    final hi = _data.getInt32(position + 4, Endian.little);
    position += 8;
    return (hi << 32) | lo;
  }

  /// Unsigned 64-bit; values >= 2^63 come back negative (two's complement),
  /// which callers compare against sentinel constants.
  int u64() => i64();

  double f32() {
    need(4);
    final v = _data.getFloat32(position, Endian.little);
    position += 4;
    return v;
  }

  double f64() {
    need(8);
    final v = _data.getFloat64(position, Endian.little);
    position += 8;
    return v;
  }

  /// Unsigned little-endian integer of [n] bytes (n <= 7).
  int uintN(int n) {
    need(n);
    var v = 0;
    for (var i = n - 1; i >= 0; i--) {
      v = (v << 8) | bytes[position + i];
    }
    position += n;
    return v;
  }

  Uint8List take(int n) {
    need(n);
    final out = Uint8List.fromList(
        Uint8List.sublistView(bytes, position, position + n));
    position += n;
    return out;
  }

  /// Zero-copy view; only valid while the underlying buffer is unchanged.
  Uint8List view(int n) {
    need(n);
    final out = Uint8List.sublistView(bytes, position, position + n);
    position += n;
    return out;
  }

  void skip(int n) {
    need(n);
    position += n;
  }

  /// [chars] UTF-16LE code units.
  String ucs2(int chars) {
    final n = chars * 2;
    need(n);
    final s = decodeUcs2(bytes, position, n);
    position += n;
    return s;
  }

  String bVarchar() => ucs2(u8());
  String usVarchar() => ucs2(u16());

  Uint8List bVarbyte() => take(u8());
}

/// Decodes UTF-16LE bytes.
String decodeUcs2(Uint8List bytes, int offset, int byteLength) {
  final count = byteLength ~/ 2;
  if (count == 0) return '';
  final absolute = bytes.offsetInBytes + offset;
  if (absolute.isEven && Endian.host == Endian.little) {
    return String.fromCharCodes(Uint16List.view(bytes.buffer, absolute, count));
  }
  final units = Uint16List(count);
  for (var i = 0; i < count; i++) {
    units[i] = bytes[offset + 2 * i] | (bytes[offset + 2 * i + 1] << 8);
  }
  return String.fromCharCodes(units);
}
