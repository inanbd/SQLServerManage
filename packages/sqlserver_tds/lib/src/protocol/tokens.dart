import 'dart:typed_data';

import '../exceptions.dart';
import '../results.dart';
import 'buffer.dart';
import 'types.dart';

/// Token types, MS-TDS 2.2.7.
abstract final class TokenType {
  static const altMetadata = 0x88;
  static const altRow = 0xD3;
  static const colInfo = 0xA5;
  static const colMetadata = 0x81;
  static const dataClassification = 0xA3;
  static const done = 0xFD;
  static const doneInProc = 0xFF;
  static const doneProc = 0xFE;
  static const envChange = 0xE3;
  static const error = 0xAA;
  static const featureExtAck = 0xAE;
  static const fedAuthInfo = 0xEE;
  static const info = 0xAB;
  static const loginAck = 0xAD;
  static const nbcRow = 0xD2;
  static const offset = 0x78;
  static const order = 0xA9;
  static const returnStatus = 0x79;
  static const returnValue = 0xAC;
  static const row = 0xD1;
  static const sessionState = 0xE4;
  static const sspi = 0xED;
  static const tabName = 0xA4;
}

/// DONE status bits.
abstract final class DoneStatus {
  static const more = 0x0001;
  static const error = 0x0002;
  static const inTransaction = 0x0004;
  static const count = 0x0010;
  static const attention = 0x0020;
  static const serverError = 0x0100;
}

/// ENVCHANGE types.
abstract final class EnvChangeType {
  static const database = 1;
  static const language = 2;
  static const charset = 3;
  static const packetSize = 4;
  static const sqlCollation = 7;
  static const beginTransaction = 8;
  static const commitTransaction = 9;
  static const rollbackTransaction = 10;
  static const enlistDtc = 11;
  static const defectTransaction = 12;
  static const mirrorPartner = 13;
  static const transactionEnded = 17;
  static const resetConnectionAck = 18;
  static const routing = 20;
}

sealed class Token {
  const Token();
}

class ColumnInfo {
  ColumnInfo(this.type, this.flags, this.name);

  final TypeInfo type;
  final int flags;
  final String name;

  SqlColumn toSqlColumn() => SqlColumn(
        name: name,
        typeName: type.sqlName,
        tdsType: type.type,
        maxLength: type.maxLength == 0 ? null : type.maxLength,
        precision: type.precision == 0 ? null : type.precision,
        scale: (type.type == TdsType.decimalN ||
                type.type == TdsType.numericN ||
                type.type == TdsType.timeN ||
                type.type == TdsType.datetime2N ||
                type.type == TdsType.datetimeOffsetN)
            ? type.scale
            : null,
        nullable: flags & 0x0001 != 0,
        isUpdatable: (flags >> 2) & 0x3 != 0,
        isIdentity: flags & 0x0010 != 0,
        isComputed: flags & 0x0020 != 0,
      );
}

final class ColMetadataToken extends Token {
  const ColMetadataToken(this.columns);
  final List<ColumnInfo> columns;
}

final class RowToken extends Token {
  const RowToken(this.values);
  final List<Object?> values;
}

final class DoneToken extends Token {
  const DoneToken(this.tokenType, this.status, this.curCmd, this.rowCount);
  final int tokenType;
  final int status;
  final int curCmd;
  final int rowCount;

  bool get hasMore => status & DoneStatus.more != 0;
  bool get hasCount => status & DoneStatus.count != 0;
  bool get isError => status & (DoneStatus.error | DoneStatus.serverError) != 0;
  bool get isAttentionAck => status & DoneStatus.attention != 0;
}

final class MessageToken extends Token {
  const MessageToken(this.message);
  final SqlMessage message;
}

final class LoginAckToken extends Token {
  const LoginAckToken(
      this.tdsVersion, this.progName, this.major, this.minor, this.build);
  final int tdsVersion;
  final String progName;
  final int major;
  final int minor;
  final int build;
}

final class EnvChangeToken extends Token {
  const EnvChangeToken(this.type, this.newValue, this.oldValue);
  final int type;

  /// String for textual changes, Uint8List for binary ones,
  /// [RoutingInfo] for routing.
  final Object? newValue;
  final Object? oldValue;
}

class RoutingInfo {
  const RoutingInfo(this.server, this.port);
  final String server;
  final int port;
}

final class ReturnStatusToken extends Token {
  const ReturnStatusToken(this.value);
  final int value;
}

final class ReturnValueToken extends Token {
  const ReturnValueToken(this.ordinal, this.name, this.value);
  final int ordinal;
  final String name;
  final Object? value;
}

final class FeatureExtAckToken extends Token {
  const FeatureExtAckToken(this.features);
  final Map<int, Uint8List> features;
}

final class SspiToken extends Token {
  const SspiToken(this.data);
  final Uint8List data;
}

final class FedAuthInfoToken extends Token {
  const FedAuthInfoToken(this.data);
  final Uint8List data;
}

/// Incremental token-stream parser.
///
/// Feed packet payloads with [add]; [parse] returns every token that is
/// complete so far and keeps partial tokens buffered until more data
/// arrives.
class TokenParser {
  Uint8List _buf = Uint8List(16 * 1024);
  int _start = 0;
  int _end = 0;
  int _needUntil = 0;

  /// Metadata of the current result set (ROW tokens refer to it).
  List<ColumnInfo>? columns;

  bool get hasBufferedData => _end > _start;

  void add(Uint8List data) {
    if (_end + data.length > _buf.length) {
      final live = _end - _start;
      if (_start > 0) {
        _buf.setRange(0, live, _buf, _start);
        _needUntil -= _start;
        _start = 0;
        _end = live;
      }
      if (_end + data.length > _buf.length) {
        var cap = _buf.length * 2;
        while (cap < _end + data.length) {
          cap *= 2;
        }
        _buf = Uint8List(cap)..setRange(0, _end, _buf);
      }
    }
    _buf.setRange(_end, _end + data.length, data);
    _end += data.length;
  }

  List<Token> parse() {
    final tokens = <Token>[];
    if (_end < _needUntil) return tokens;
    final r = ByteReader(_buf, _start, _end);
    while (r.position < _end) {
      final tokenStart = r.position;
      try {
        final token = _readToken(r);
        if (token != null) tokens.add(token);
        _start = r.position;
      } on NeedMoreData catch (e) {
        r.position = tokenStart;
        _needUntil = e.requiredEnd;
        break;
      }
    }
    if (_start == _end) {
      _start = 0;
      _end = 0;
      _needUntil = 0;
    }
    return tokens;
  }

  /// Drops buffered bytes (after an attention acknowledgement).
  void reset() {
    _start = 0;
    _end = 0;
    _needUntil = 0;
    columns = null;
  }

  Token? _readToken(ByteReader r) {
    final type = r.u8();
    switch (type) {
      case TokenType.row:
        return RowToken(_readRow(r));
      case TokenType.nbcRow:
        return RowToken(_readNbcRow(r));
      case TokenType.colMetadata:
        final cols = _readColMetadata(r);
        if (cols != null) columns = cols;
        return ColMetadataToken(cols ?? const []);
      case TokenType.done || TokenType.doneProc || TokenType.doneInProc:
        final status = r.u16();
        final curCmd = r.u16();
        final count = r.i64();
        return DoneToken(type, status, curCmd, count);
      case TokenType.error || TokenType.info:
        return MessageToken(_readMessage(r, type == TokenType.error));
      case TokenType.envChange:
        return _readEnvChange(r);
      case TokenType.loginAck:
        final len = r.u16();
        final end = r.position + len;
        r.u8(); // interface
        final tds = r.u32be();
        final name = r.bVarchar().replaceAll('\u0000', '').trim();
        final major = r.u8();
        final minor = r.u8();
        final build = (r.u8() << 8) | r.u8();
        r.position = end;
        return LoginAckToken(tds, name, major, minor, build);
      case TokenType.returnStatus:
        return ReturnStatusToken(r.i32());
      case TokenType.returnValue:
        final ordinal = r.u16();
        final name = r.bVarchar();
        r.u8(); // status
        final userType = r.u32();
        r.u16(); // flags
        final t = readTypeInfo(r, userType: userType);
        return ReturnValueToken(ordinal, name, readValue(r, t));
      case TokenType.order || TokenType.tabName || TokenType.colInfo:
        r.skip(r.u16());
        return null;
      case TokenType.offset:
        r.skip(4);
        return null;
      case TokenType.sessionState:
        r.skip(r.u32());
        return null;
      case TokenType.featureExtAck:
        final features = <int, Uint8List>{};
        while (true) {
          final id = r.u8();
          if (id == 0xFF) break;
          features[id] = r.take(r.u32());
        }
        return FeatureExtAckToken(features);
      case TokenType.sspi:
        return SspiToken(r.take(r.u16()));
      case TokenType.fedAuthInfo:
        return FedAuthInfoToken(r.take(r.u32()));
      default:
        throw TdsProtocolException(
            'Unexpected token 0x${type.toRadixString(16)} in response.');
    }
  }

  List<ColumnInfo>? _readColMetadata(ByteReader r) {
    final count = r.u16();
    if (count == 0xFFFF) return null;
    final cols = <ColumnInfo>[];
    for (var i = 0; i < count; i++) {
      final userType = r.u32();
      final flags = r.u16();
      if (flags & 0x0800 != 0) {
        throw const SqlUnsupportedException(
            'Always Encrypted columns are not supported yet.');
      }
      final t = readTypeInfo(r, userType: userType);
      if (hasTableName(t)) {
        final parts = r.u8();
        for (var p = 0; p < parts; p++) {
          r.usVarchar();
        }
      }
      cols.add(ColumnInfo(t, flags, r.bVarchar()));
    }
    return cols;
  }

  List<Object?> _readRow(ByteReader r) {
    final cols = columns;
    if (cols == null) {
      throw const TdsProtocolException('ROW token without COLMETADATA.');
    }
    final values = List<Object?>.filled(cols.length, null);
    for (var i = 0; i < cols.length; i++) {
      values[i] = readValue(r, cols[i].type);
    }
    return values;
  }

  List<Object?> _readNbcRow(ByteReader r) {
    final cols = columns;
    if (cols == null) {
      throw const TdsProtocolException('NBCROW token without COLMETADATA.');
    }
    final bitmap = r.view((cols.length + 7) >> 3);
    final values = List<Object?>.filled(cols.length, null);
    for (var i = 0; i < cols.length; i++) {
      if (bitmap[i >> 3] & (1 << (i & 7)) != 0) continue;
      values[i] = readValue(r, cols[i].type);
    }
    return values;
  }

  SqlMessage _readMessage(ByteReader r, bool isError) {
    final len = r.u16();
    final end = r.position + len;
    r.need(len);
    final number = r.i32();
    final state = r.u8();
    final severity = r.u8();
    final text = r.usVarchar();
    final server = r.bVarchar();
    final proc = r.bVarchar();
    final line = r.i32();
    r.position = end;
    return SqlMessage(
      number: number,
      state: state,
      severity: severity,
      message: text,
      serverName: server,
      procedureName: proc,
      lineNumber: line,
      isError: isError,
    );
  }

  EnvChangeToken? _readEnvChange(ByteReader r) {
    final len = r.u16();
    r.need(len);
    final end = r.position + len;
    final type = r.u8();
    Object? newValue;
    Object? oldValue;
    switch (type) {
      case EnvChangeType.database ||
            EnvChangeType.language ||
            EnvChangeType.charset ||
            EnvChangeType.packetSize ||
            5 ||
            6 ||
            EnvChangeType.mirrorPartner ||
            19:
        newValue = r.bVarchar();
        oldValue = r.bVarchar();
      case EnvChangeType.sqlCollation ||
            EnvChangeType.beginTransaction ||
            EnvChangeType.commitTransaction ||
            EnvChangeType.rollbackTransaction ||
            EnvChangeType.enlistDtc ||
            EnvChangeType.defectTransaction ||
            EnvChangeType.transactionEnded:
        newValue = r.bVarbyte();
        oldValue = r.bVarbyte();
      case EnvChangeType.routing:
        r.u16(); // routing data length
        r.u8(); // protocol (0 = TCP)
        final port = r.u16();
        final server = r.usVarchar();
        newValue = RoutingInfo(server, port);
      default:
        break;
    }
    r.position = end;
    return EnvChangeToken(type, newValue, oldValue);
  }
}
