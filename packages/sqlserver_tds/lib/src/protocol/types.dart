import 'dart:convert';
import 'dart:typed_data';

import '../exceptions.dart';
import '../values.dart';
import 'buffer.dart';
import 'collation.dart';

/// TDS data type bytes, MS-TDS 2.2.5.4.
abstract final class TdsType {
  // Fixed length
  static const nullType = 0x1F;
  static const int1 = 0x30;
  static const bit = 0x32;
  static const int2 = 0x34;
  static const int4 = 0x38;
  static const datetim4 = 0x3A;
  static const flt4 = 0x3B;
  static const money = 0x3C;
  static const datetime = 0x3D;
  static const flt8 = 0x3E;
  static const money4 = 0x7A;
  static const int8 = 0x7F;
  // Variable length, 1-byte length
  static const guid = 0x24;
  static const intN = 0x26;
  static const decimal = 0x37; // legacy
  static const numeric = 0x3F; // legacy
  static const bitN = 0x68;
  static const decimalN = 0x6A;
  static const numericN = 0x6C;
  static const fltN = 0x6D;
  static const moneyN = 0x6E;
  static const datetimN = 0x6F;
  static const dateN = 0x28;
  static const timeN = 0x29;
  static const datetime2N = 0x2A;
  static const datetimeOffsetN = 0x2B;
  static const char = 0x2F; // legacy
  static const varChar = 0x27; // legacy
  static const binary = 0x2D; // legacy
  static const varBinary = 0x25; // legacy
  // Variable length, 2-byte length
  static const bigVarBinary = 0xA5;
  static const bigVarChar = 0xA7;
  static const bigBinary = 0xAD;
  static const bigChar = 0xAF;
  static const nVarChar = 0xE7;
  static const nChar = 0xEF;
  static const xml = 0xF1;
  static const udt = 0xF0;
  // Variable length, 4-byte length
  static const text = 0x23;
  static const image = 0x22;
  static const nText = 0x63;
  static const ssVariant = 0x62;
}

/// SQL Server `user_type` values that change how a type is named.
abstract final class _UserType {
  static const timestamp = 80;
}

const int _plpNull = -1; // 0xFFFFFFFFFFFFFFFF
const int _plpUnknownLength = -2; // 0xFFFFFFFFFFFFFFFE

/// Parsed TYPE_INFO for a column, return value or variant.
class TypeInfo {
  TypeInfo(this.type, {this.userType = 0});

  final int type;
  final int userType;

  /// Declared length in bytes (`-1` for `max`).
  int maxLength = 0;
  int precision = 0;
  int scale = 0;
  Collation? collation;
  bool isPlp = false;
  String? udtTypeName;
  String? xmlSchema;

  bool get isUnicode =>
      type == TdsType.nVarChar ||
      type == TdsType.nChar ||
      type == TdsType.nText;

  /// Declared type as T-SQL, e.g. `nvarchar(50)`.
  String get sqlName {
    String sized(String base, int len, {bool unicode = false}) {
      if (len == -1) return '$base(max)';
      return '$base(${unicode ? len ~/ 2 : len})';
    }

    switch (type) {
      case TdsType.nullType:
        return 'null';
      case TdsType.int1:
        return 'tinyint';
      case TdsType.bit || TdsType.bitN:
        return 'bit';
      case TdsType.int2:
        return 'smallint';
      case TdsType.int4:
        return 'int';
      case TdsType.int8:
        return 'bigint';
      case TdsType.intN:
        return switch (maxLength) {
          1 => 'tinyint',
          2 => 'smallint',
          8 => 'bigint',
          _ => 'int',
        };
      case TdsType.flt4:
        return 'real';
      case TdsType.flt8:
        return 'float';
      case TdsType.fltN:
        return maxLength == 4 ? 'real' : 'float';
      case TdsType.money:
        return 'money';
      case TdsType.money4:
        return 'smallmoney';
      case TdsType.moneyN:
        return maxLength == 4 ? 'smallmoney' : 'money';
      case TdsType.datetime:
        return 'datetime';
      case TdsType.datetim4:
        return 'smalldatetime';
      case TdsType.datetimN:
        return maxLength == 4 ? 'smalldatetime' : 'datetime';
      case TdsType.decimalN || TdsType.decimal:
        return 'decimal($precision,$scale)';
      case TdsType.numericN || TdsType.numeric:
        return 'numeric($precision,$scale)';
      case TdsType.guid:
        return 'uniqueidentifier';
      case TdsType.dateN:
        return 'date';
      case TdsType.timeN:
        return 'time($scale)';
      case TdsType.datetime2N:
        return 'datetime2($scale)';
      case TdsType.datetimeOffsetN:
        return 'datetimeoffset($scale)';
      case TdsType.bigVarChar || TdsType.varChar:
        return sized('varchar', maxLength);
      case TdsType.bigChar || TdsType.char:
        return sized('char', maxLength);
      case TdsType.nVarChar:
        return sized('nvarchar', maxLength, unicode: true);
      case TdsType.nChar:
        return sized('nchar', maxLength, unicode: true);
      case TdsType.bigVarBinary || TdsType.varBinary:
        return sized('varbinary', maxLength);
      case TdsType.bigBinary || TdsType.binary:
        return userType == _UserType.timestamp
            ? 'timestamp'
            : sized('binary', maxLength);
      case TdsType.text:
        return 'text';
      case TdsType.nText:
        return 'ntext';
      case TdsType.image:
        return 'image';
      case TdsType.xml:
        return 'xml';
      case TdsType.udt:
        return udtTypeName ?? 'udt';
      case TdsType.ssVariant:
        return 'sql_variant';
      default:
        return 'type 0x${type.toRadixString(16)}';
    }
  }
}

/// Reads a TYPE_INFO structure.
TypeInfo readTypeInfo(ByteReader r, {int userType = 0}) {
  final type = r.u8();
  final t = TypeInfo(type, userType: userType);
  switch (type) {
    case TdsType.nullType:
      t.maxLength = 0;
    case TdsType.int1 || TdsType.bit:
      t.maxLength = 1;
    case TdsType.int2:
      t.maxLength = 2;
    case TdsType.int4 || TdsType.datetim4 || TdsType.flt4 || TdsType.money4:
      t.maxLength = 4;
    case TdsType.money || TdsType.datetime || TdsType.flt8 || TdsType.int8:
      t.maxLength = 8;
    case TdsType.guid ||
          TdsType.intN ||
          TdsType.bitN ||
          TdsType.fltN ||
          TdsType.moneyN ||
          TdsType.datetimN ||
          TdsType.char ||
          TdsType.varChar ||
          TdsType.binary ||
          TdsType.varBinary:
      t.maxLength = r.u8();
    case TdsType.decimalN ||
          TdsType.numericN ||
          TdsType.decimal ||
          TdsType.numeric:
      t.maxLength = r.u8();
      t.precision = r.u8();
      t.scale = r.u8();
    case TdsType.dateN:
      t.maxLength = 3;
    case TdsType.timeN || TdsType.datetime2N || TdsType.datetimeOffsetN:
      t.scale = r.u8();
    case TdsType.bigVarChar || TdsType.bigChar:
      t.maxLength = r.u16();
      t.collation = Collation.fromBytes(r.view(5));
      _checkMax(t);
    case TdsType.nVarChar || TdsType.nChar:
      t.maxLength = r.u16();
      t.collation = Collation.fromBytes(r.view(5));
      _checkMax(t);
    case TdsType.bigVarBinary || TdsType.bigBinary:
      t.maxLength = r.u16();
      _checkMax(t);
    case TdsType.text || TdsType.nText:
      t.maxLength = r.i32();
      t.collation = Collation.fromBytes(r.view(5));
    case TdsType.image:
      t.maxLength = r.i32();
    case TdsType.ssVariant:
      t.maxLength = r.i32();
    case TdsType.xml:
      t.maxLength = -1;
      t.isPlp = true;
      final schemaPresent = r.u8();
      if (schemaPresent == 1) {
        final db = r.bVarchar();
        final owner = r.bVarchar();
        final collection = r.usVarchar();
        t.xmlSchema = '$db.$owner.$collection';
      }
    case TdsType.udt:
      t.maxLength = r.u16();
      if (t.maxLength == 0xFFFF) t.maxLength = -1;
      t.isPlp = true;
      r.bVarchar(); // db name
      r.bVarchar(); // schema name
      t.udtTypeName = r.bVarchar();
      r.usVarchar(); // assembly qualified name
    default:
      throw TdsProtocolException(
          'Unsupported TDS data type 0x${type.toRadixString(16)}.');
  }
  return t;
}

void _checkMax(TypeInfo t) {
  if (t.maxLength == 0xFFFF) {
    t.maxLength = -1;
    t.isPlp = true;
  }
}

/// Whether TYPE_INFO is followed by a table name in COLMETADATA.
bool hasTableName(TypeInfo t) =>
    t.type == TdsType.text ||
    t.type == TdsType.nText ||
    t.type == TdsType.image;

/// Reads one value encoded as [t] (ROW/NBCROW/RETURNVALUE data).
Object? readValue(ByteReader r, TypeInfo t) {
  final type = t.type;
  switch (type) {
    case TdsType.nullType:
      return null;
    case TdsType.int1:
      return r.u8();
    case TdsType.bit:
      return r.u8() != 0;
    case TdsType.int2:
      return r.i16();
    case TdsType.int4:
      return r.i32();
    case TdsType.int8:
      return r.i64();
    case TdsType.flt4:
      return r.f32();
    case TdsType.flt8:
      return r.f64();
    case TdsType.money:
      return _readMoney8(r);
    case TdsType.money4:
      return SqlDecimal(BigInt.from(r.i32()), 4);
    case TdsType.datetime:
      return _readDateTime8(r);
    case TdsType.datetim4:
      return _readDateTime4(r);
  }

  if (t.isPlp) {
    final bytes = _readPlp(r);
    if (bytes == null) return null;
    return _decodeBytes(t, bytes);
  }

  switch (type) {
    case TdsType.bigVarChar ||
          TdsType.bigChar ||
          TdsType.nVarChar ||
          TdsType.nChar ||
          TdsType.bigVarBinary ||
          TdsType.bigBinary:
      final len = r.u16();
      if (len == 0xFFFF) return null;
      return _decodeBytes(t, r.view(len));
    case TdsType.text || TdsType.nText || TdsType.image:
      final ptrLen = r.u8();
      if (ptrLen == 0) return null;
      r.skip(ptrLen + 8); // text pointer + timestamp
      final len = r.i32();
      return _decodeBytes(t, r.view(len));
    case TdsType.ssVariant:
      final len = r.i32();
      if (len == 0) return null;
      return _readVariant(r, len);
  }

  // Remaining types have a 1-byte length prefix; 0 means NULL.
  final len = r.u8();
  if (len == 0) return null;
  return readFixedValue(r, type, len, t.scale, t.collation);
}

/// Decodes a non-PLP value of known byte length [len] for byte-length types.
Object? readFixedValue(
    ByteReader r, int type, int len, int scale, Collation? collation) {
  switch (type) {
    case TdsType.intN:
      return switch (len) {
        1 => r.u8(),
        2 => r.i16(),
        4 => r.i32(),
        8 => r.i64(),
        _ => throw TdsProtocolException('Bad INTN length $len'),
      };
    case TdsType.bitN:
      return r.u8() != 0;
    case TdsType.fltN:
      return len == 4 ? r.f32() : r.f64();
    case TdsType.moneyN:
      return len == 4 ? SqlDecimal(BigInt.from(r.i32()), 4) : _readMoney8(r);
    case TdsType.datetimN:
      return len == 4 ? _readDateTime4(r) : _readDateTime8(r);
    case TdsType.decimalN ||
          TdsType.numericN ||
          TdsType.decimal ||
          TdsType.numeric:
      final sign = r.u8();
      var magnitude = BigInt.zero;
      final bytes = r.view(len - 1);
      for (var i = bytes.length - 1; i >= 0; i--) {
        magnitude = (magnitude << 8) | BigInt.from(bytes[i]);
      }
      return SqlDecimal(sign == 1 ? magnitude : -magnitude, scale);
    case TdsType.guid:
      return formatGuid(r.view(16));
    case TdsType.dateN:
      return SqlDate.fromDayNumber(r.uintN(3));
    case TdsType.timeN:
      return _readTime(r, len, scale);
    case TdsType.datetime2N:
      final time = _readTime(r, len - 3, scale);
      final date = SqlDate.fromDayNumber(r.uintN(3));
      return SqlDateTime(date, time);
    case TdsType.datetimeOffsetN:
      final time = _readTime(r, len - 5, scale);
      final date = SqlDate.fromDayNumber(r.uintN(3));
      final offset = r.i16();
      // Stored as UTC; shift to the value's own offset (max ±14h) for display.
      var nanosOfDay = time.nanosecondsOfDay + offset * 60 * 1000000000;
      var day = date.dayNumber;
      if (nanosOfDay < 0) {
        nanosOfDay += _nanosPerDay;
        day--;
      } else if (nanosOfDay >= _nanosPerDay) {
        nanosOfDay -= _nanosPerDay;
        day++;
      }
      return SqlDateTimeOffset(
          SqlDateTime(SqlDate.fromDayNumber(day),
              SqlTime.fromNanosecondsOfDay(nanosOfDay, scale: scale)),
          offset);
    case TdsType.char || TdsType.varChar:
      final bytes = r.view(len);
      return collation == null
          ? latin1.decode(bytes, allowInvalid: true)
          : collation.decode(bytes);
    case TdsType.binary || TdsType.varBinary:
      return r.take(len);
    default:
      throw TdsProtocolException(
          'Unsupported TDS data type 0x${type.toRadixString(16)}.');
  }
}

const int _nanosPerDay = 86400 * 1000000000;

SqlDecimal _readMoney8(ByteReader r) {
  final hi = r.i32();
  final lo = r.u32();
  return SqlDecimal(BigInt.from((hi << 32) | lo), 4);
}

/// `datetime`: days since 1900-01-01 + 1/300 s ticks.
SqlDateTime _readDateTime8(ByteReader r) {
  final days = r.i32();
  final ticks = r.u32();
  // SQL Server rounds 1/300 s ticks to .000/.003/.007 ms.
  final ms = (ticks * 10 + 1) ~/ 3;
  return SqlDateTime(
    SqlDate.fromDayNumber(_day1900 + days),
    SqlTime.fromNanosecondsOfDay(ms * 1000000, scale: 3),
  );
}

/// `smalldatetime`: days since 1900-01-01 + minutes.
SqlDateTime _readDateTime4(ByteReader r) {
  final days = r.u16();
  final minutes = r.u16();
  return SqlDateTime(
    SqlDate.fromDayNumber(_day1900 + days),
    SqlTime.fromNanosecondsOfDay(minutes * 60 * 1000000000, scale: 0),
  );
}

final int _day1900 = const SqlDate(1900, 1, 1).dayNumber;

SqlTime _readTime(ByteReader r, int len, int scale) {
  final units = r.uintN(len);
  var nanos = units;
  for (var i = scale; i < 9; i++) {
    nanos *= 10;
  }
  return SqlTime.fromNanosecondsOfDay(nanos, scale: scale);
}

/// GUIDs are stored with the first three groups little-endian.
String formatGuid(Uint8List b) {
  String hex(int i) => b[i].toRadixString(16).padLeft(2, '0');
  final order = [
    3,
    2,
    1,
    0,
    -1,
    5,
    4,
    -1,
    7,
    6,
    -1,
    8,
    9,
    -1,
    10,
    11,
    12,
    13,
    14,
    15
  ];
  final sb = StringBuffer();
  for (final i in order) {
    sb.write(i < 0 ? '-' : hex(i));
  }
  return sb.toString().toUpperCase();
}

/// Reads a PLP (partially length-prefixed) value; `null` for PLP_NULL.
Uint8List? _readPlp(ByteReader r) {
  final start = r.position;
  final total = r.u64();
  if (total == _plpNull) return null;
  final builder = BytesBuilder(copy: true);
  var received = 0;
  while (true) {
    try {
      final chunk = r.u32();
      if (chunk == 0) break;
      builder.add(r.view(chunk));
      received += chunk;
    } on NeedMoreData catch (e) {
      // Ask for at least the rest of the value so a huge value is not
      // re-parsed once per network packet.
      if (total != _plpUnknownLength && total > received) {
        final atLeast = start + 8 + total + 4;
        throw NeedMoreData(atLeast > e.requiredEnd ? atLeast : e.requiredEnd);
      }
      rethrow;
    }
  }
  return builder.takeBytes();
}

Object _decodeBytes(TypeInfo t, Uint8List bytes) {
  switch (t.type) {
    case TdsType.nVarChar || TdsType.nChar || TdsType.nText || TdsType.xml:
      return decodeUcs2(bytes, 0, bytes.length);
    case TdsType.bigVarChar ||
          TdsType.bigChar ||
          TdsType.text ||
          TdsType.char ||
          TdsType.varChar:
      final c = t.collation;
      return c == null
          ? latin1.decode(bytes, allowInvalid: true)
          : c.decode(bytes);
    default:
      // binary, varbinary, image, udt (raw CLR serialization)
      return Uint8List.fromList(bytes);
  }
}

/// `sql_variant`: base type, property bytes, then the value.
Object? _readVariant(ByteReader r, int totalLength) {
  final end = r.position + totalLength;
  final baseType = r.u8();
  final propLength = r.u8();
  final dataLength = totalLength - 2 - propLength;
  Object? value;
  switch (baseType) {
    case TdsType.int1:
      value = r.u8();
    case TdsType.bit:
      value = r.u8() != 0;
    case TdsType.int2:
      value = r.i16();
    case TdsType.int4:
      value = r.i32();
    case TdsType.int8:
      value = r.i64();
    case TdsType.flt4:
      value = r.f32();
    case TdsType.flt8:
      value = r.f64();
    case TdsType.money:
      value = _readMoney8(r);
    case TdsType.money4:
      value = SqlDecimal(BigInt.from(r.i32()), 4);
    case TdsType.datetime:
      value = _readDateTime8(r);
    case TdsType.datetim4:
      value = _readDateTime4(r);
    case TdsType.guid:
      value = formatGuid(r.view(16));
    case TdsType.dateN:
      value = SqlDate.fromDayNumber(r.uintN(3));
    case TdsType.decimalN || TdsType.numericN:
      r.u8(); // precision
      final scale = r.u8();
      value = readFixedValue(r, baseType, dataLength, scale, null);
    case TdsType.timeN || TdsType.datetime2N || TdsType.datetimeOffsetN:
      final scale = r.u8();
      value = readFixedValue(r, baseType, dataLength, scale, null);
    case TdsType.bigVarBinary || TdsType.bigBinary:
      r.u16(); // max length
      value = r.take(dataLength);
    case TdsType.bigVarChar || TdsType.bigChar:
      final collation = Collation.fromBytes(r.view(5));
      r.u16();
      value = collation.decode(r.view(dataLength));
    case TdsType.nVarChar || TdsType.nChar:
      r.skip(5);
      r.u16();
      value = r.ucs2(dataLength ~/ 2);
    default:
      throw TdsProtocolException(
          'Unsupported sql_variant base type 0x${baseType.toRadixString(16)}.');
  }
  r.position = end;
  return value;
}
