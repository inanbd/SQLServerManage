import 'dart:typed_data';

import '../exceptions.dart';
import '../values.dart';
import 'buffer.dart';
import 'types.dart';

/// Builds an RPC request that runs [sql] through `sp_executesql` with
/// [parameters] (MS-TDS 2.2.6.6).
///
/// Parameter types are inferred from the Dart values:
///
/// | Dart value | SQL type |
/// |---|---|
/// | `null` | `nvarchar(4000)` NULL |
/// | `bool` | `bit` |
/// | `int` | `int`, or `bigint` outside the 32-bit range |
/// | `double` | `float` |
/// | `String` | `nvarchar(4000)`, or `nvarchar(max)` when longer |
/// | `Uint8List` | `varbinary(8000)`, or `varbinary(max)` when longer |
/// | [SqlDecimal] | `decimal(38, scale)` |
/// | `DateTime`, [SqlDateTime] | `datetime2(7)` |
/// | [SqlDate] | `date` |
/// | [SqlTime] | `time(7)` |
/// | [SqlDateTimeOffset] | `datetimeoffset(7)` |
Uint8List buildExecuteSql(
  String sql,
  Map<String, Object?> parameters, {
  required Uint8List transactionDescriptor,
  required Uint8List collation,
}) {
  final encoded = <_Param>[];
  for (final entry in parameters.entries) {
    final name = entry.key.startsWith('@') ? entry.key : '@${entry.key}';
    if (!RegExp(r'^@[\p{L}_#@$][\p{L}\p{N}_#@$]*$', unicode: true)
        .hasMatch(name)) {
      throw ArgumentError.value(entry.key, 'parameters', 'Invalid name');
    }
    encoded.add(_Param.from(name, entry.value));
  }

  final w = ByteWriter(sql.length * 2 + 256)
    // ALL_HEADERS with a transaction descriptor header.
    ..u32le(22)
    ..u32le(18)
    ..u16le(0x0002)
    ..bytes(transactionDescriptor)
    ..u32le(1)
    // ProcIDSwitch + ProcID 10 = sp_executesql
    ..u16le(0xFFFF)
    ..u16le(10)
    ..u16le(0); // option flags

  _writeNVarChar(w, '', sql, collation);
  final declarations = [
    for (final p in encoded) '${p.name} ${p.declaration}',
  ].join(', ');
  _writeNVarChar(w, '', declarations, collation);
  for (final p in encoded) {
    p.write(w, collation);
  }
  return w.toBytes();
}

void _writeNVarChar(ByteWriter w, String name, String? value, Uint8List coll) {
  w
    ..bVarchar(name)
    ..u8(0); // status flags
  final max = value != null && value.length > 4000;
  w
    ..u8(TdsType.nVarChar)
    ..u16le(max ? 0xFFFF : 8000)
    ..bytes(coll);
  if (value == null) {
    max ? w.u64le(-1) : w.u16le(0xFFFF);
    return;
  }
  final bytes = (ByteWriter(value.length * 2)..ucs2(value)).toBytes();
  max
      ? _writePlp(w, bytes)
      : (w
        ..u16le(bytes.length)
        ..bytes(bytes));
}

void _writePlp(ByteWriter w, Uint8List bytes) {
  w.u64le(bytes.length);
  if (bytes.isNotEmpty) {
    w
      ..u32le(bytes.length)
      ..bytes(bytes);
  }
  w.u32le(0);
}

/// Encodes an SQL Server `time` value (units of 10^-scale seconds).
int _timeUnits(int nanosOfDay, int scale) {
  var units = nanosOfDay;
  for (var i = scale; i < 9; i++) {
    units ~/= 10;
  }
  return units;
}

void _writeUintN(ByteWriter w, int value, int bytes) {
  for (var i = 0; i < bytes; i++) {
    w.u8((value >> (8 * i)) & 0xFF);
  }
}

class _Param {
  _Param(this.name, this.declaration, this._writer);

  final String name;
  final String declaration;
  final void Function(ByteWriter w, Uint8List collation) _writer;

  void write(ByteWriter w, Uint8List collation) {
    w
      ..bVarchar(name)
      ..u8(0);
    _writer(w, collation);
  }

  factory _Param.from(String name, Object? v) {
    switch (v) {
      case null:
        return _Param(name, 'nvarchar(4000)', (w, c) {
          w
            ..u8(TdsType.nVarChar)
            ..u16le(8000)
            ..bytes(c)
            ..u16le(0xFFFF);
        });
      case bool():
        return _Param(name, 'bit', (w, _) {
          w
            ..u8(TdsType.bitN)
            ..u8(1)
            ..u8(1)
            ..u8(v ? 1 : 0);
        });
      case int():
        final small = v >= -2147483648 && v <= 2147483647;
        return _Param(name, small ? 'int' : 'bigint', (w, _) {
          w
            ..u8(TdsType.intN)
            ..u8(small ? 4 : 8)
            ..u8(small ? 4 : 8);
          small ? w.i32le(v) : w.u64le(v);
        });
      case double():
        return _Param(name, 'float', (w, _) {
          final b = ByteData(8)..setFloat64(0, v, Endian.little);
          w
            ..u8(TdsType.fltN)
            ..u8(8)
            ..u8(8)
            ..bytes(b.buffer.asUint8List());
        });
      case String():
        final max = v.length > 4000;
        return _Param(name, max ? 'nvarchar(max)' : 'nvarchar(4000)', (w, c) {
          w
            ..u8(TdsType.nVarChar)
            ..u16le(max ? 0xFFFF : 8000)
            ..bytes(c);
          final bytes = (ByteWriter(v.length * 2)..ucs2(v)).toBytes();
          max
              ? _writePlp(w, bytes)
              : (w
                ..u16le(bytes.length)
                ..bytes(bytes));
        });
      case Uint8List():
        final max = v.length > 8000;
        return _Param(name, max ? 'varbinary(max)' : 'varbinary(8000)', (w, _) {
          w
            ..u8(TdsType.bigVarBinary)
            ..u16le(max ? 0xFFFF : 8000);
          max
              ? _writePlp(w, v)
              : (w
                ..u16le(v.length)
                ..bytes(v));
        });
      case SqlDecimal():
        if (v.scale > 38) {
          throw const SqlUnsupportedException('Decimal scale exceeds 38.');
        }
        final magnitude = v.unscaled.abs();
        if (magnitude.bitLength > 127) {
          throw const SqlUnsupportedException(
              'Decimal value exceeds 38 digits of precision.');
        }
        return _Param(name, 'decimal(38,${v.scale})', (w, _) {
          w
            ..u8(TdsType.decimalN)
            ..u8(17)
            ..u8(38)
            ..u8(v.scale)
            ..u8(17)
            ..u8(v.unscaled.isNegative ? 0 : 1);
          var m = magnitude;
          for (var i = 0; i < 16; i++) {
            w.u8((m & BigInt.from(0xFF)).toInt());
            m >>= 8;
          }
        });
      case SqlDate():
        return _Param(name, 'date', (w, _) {
          w
            ..u8(TdsType.dateN)
            ..u8(3);
          _writeUintN(w, v.dayNumber, 3);
        });
      case SqlTime():
        return _Param(name, 'time(7)', (w, _) {
          w
            ..u8(TdsType.timeN)
            ..u8(7)
            ..u8(5);
          _writeUintN(w, _timeUnits(v.nanosecondsOfDay, 7), 5);
        });
      case DateTime():
        return _Param.from(name, SqlDateTime.fromDateTime(v));
      case SqlDateTime():
        return _Param(name, 'datetime2(7)', (w, _) {
          w
            ..u8(TdsType.datetime2N)
            ..u8(7)
            ..u8(8);
          _writeUintN(w, _timeUnits(v.time.nanosecondsOfDay, 7), 5);
          _writeUintN(w, v.date.dayNumber, 3);
        });
      case SqlDateTimeOffset():
        return _Param(name, 'datetimeoffset(7)', (w, _) {
          // Stored as UTC plus the offset.
          const nanosPerDay = 86400 * 1000000000;
          var nanos =
              v.local.time.nanosecondsOfDay - v.offsetMinutes * 60 * 1000000000;
          var day = v.local.date.dayNumber;
          if (nanos < 0) {
            nanos += nanosPerDay;
            day--;
          } else if (nanos >= nanosPerDay) {
            nanos -= nanosPerDay;
            day++;
          }
          w
            ..u8(TdsType.datetimeOffsetN)
            ..u8(7)
            ..u8(10);
          _writeUintN(w, _timeUnits(nanos, 7), 5);
          _writeUintN(w, day, 3);
          w.u16le(v.offsetMinutes & 0xFFFF);
        });
      default:
        throw ArgumentError.value(
            v, name, 'Unsupported parameter type ${v.runtimeType}');
    }
  }
}
