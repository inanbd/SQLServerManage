import 'dart:typed_data';

/// TDS packet (message) types, MS-TDS 2.2.3.1.1.
abstract final class PacketType {
  static const sqlBatch = 0x01;
  static const rpc = 0x03;
  static const tabularResult = 0x04;
  static const attention = 0x06;
  static const bulkLoad = 0x07;
  static const fedAuthToken = 0x08;
  static const transactionManager = 0x0E;
  static const login7 = 0x10;
  static const sspi = 0x11;
  static const prelogin = 0x12;
}

abstract final class PacketStatus {
  static const endOfMessage = 0x01;
  static const ignore = 0x02;
  static const resetConnection = 0x08;
  static const resetConnectionSkipTran = 0x10;
}

const int packetHeaderLength = 8;

/// One TDS packet as received from the server.
class TdsPacket {
  const TdsPacket(this.type, this.status, this.payload, [this.spid = 0]);

  final int type;
  final int status;
  final Uint8List payload;

  /// Server process id of the session (set by the server).
  final int spid;

  bool get isEndOfMessage => status & PacketStatus.endOfMessage != 0;
}

/// Splits [payload] into packets of at most [packetSize] bytes.
List<Uint8List> encodeMessage(int type, Uint8List payload, int packetSize,
    {int extraStatus = 0}) {
  final maxData = packetSize - packetHeaderLength;
  final packets = <Uint8List>[];
  var offset = 0;
  var id = 1;
  do {
    final chunk =
        (payload.length - offset) > maxData ? maxData : payload.length - offset;
    final last = offset + chunk >= payload.length;
    final packet = Uint8List(packetHeaderLength + chunk);
    packet[0] = type;
    packet[1] =
        (last ? PacketStatus.endOfMessage : 0) | (id == 1 ? extraStatus : 0);
    final total = packetHeaderLength + chunk;
    packet[2] = total >> 8;
    packet[3] = total & 0xFF;
    // bytes 4-5 SPID (0 from client), 6 packet id, 7 window (0)
    packet[6] = id & 0xFF;
    packet.setRange(packetHeaderLength, total, payload, offset);
    packets.add(packet);
    offset += chunk;
    id++;
  } while (offset < payload.length);
  return packets;
}

/// Reassembles packets from an arbitrary chunking of the byte stream.
class PacketDecoder {
  final _pending = BytesBuilder(copy: false);
  Uint8List _buffer = Uint8List(0);
  int _offset = 0;

  /// Feeds raw bytes; returns every packet completed by them.
  List<TdsPacket> add(Uint8List data) {
    if (_offset >= _buffer.length) {
      _buffer = data;
      _offset = 0;
    } else {
      _pending
        ..add(Uint8List.sublistView(_buffer, _offset))
        ..add(data);
      _buffer = _pending.takeBytes();
      _offset = 0;
    }
    final out = <TdsPacket>[];
    while (_buffer.length - _offset >= packetHeaderLength) {
      final length = (_buffer[_offset + 2] << 8) | _buffer[_offset + 3];
      if (length < packetHeaderLength) {
        throw FormatException('Invalid TDS packet length $length');
      }
      if (_buffer.length - _offset < length) break;
      out.add(TdsPacket(
        _buffer[_offset],
        _buffer[_offset + 1],
        Uint8List.sublistView(
            _buffer, _offset + packetHeaderLength, _offset + length),
        (_buffer[_offset + 4] << 8) | _buffer[_offset + 5],
      ));
      _offset += length;
    }
    return out;
  }

  bool get hasPartialPacket => _offset < _buffer.length;
}
