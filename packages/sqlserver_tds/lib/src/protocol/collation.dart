import 'dart:convert';
import 'dart:typed_data';

import 'codepages.g.dart';

/// A TDS COLLATION (5 bytes), used to decode non-Unicode (`varchar`,
/// `char`, `text`) data. MS-TDS 2.2.5.1.2.
class Collation {
  const Collation(this.lcid, this.flags, this.version, this.sortId);

  factory Collation.fromBytes(Uint8List b, [int offset = 0]) {
    final info = b[offset] |
        (b[offset + 1] << 8) |
        (b[offset + 2] << 16) |
        (b[offset + 3] << 24);
    return Collation(
      info & 0xFFFFF,
      (info >> 20) & 0xFF,
      (info >> 28) & 0x0F,
      b[offset + 4],
    );
  }

  final int lcid;

  /// IgnoreCase, IgnoreAccent, IgnoreKana, IgnoreWidth, Binary, Binary2,
  /// UTF8 (bit 6).
  final int flags;
  final int version;

  /// Non-zero for SQL collations (`SQL_Latin1_General_CP1_CI_AS` = 52).
  final int sortId;

  bool get isUtf8 => flags & 0x40 != 0;

  /// Windows code page used for non-Unicode data, 65001 for UTF-8.
  int get codePage {
    if (isUtf8) return 65001;
    if (sortId != 0) return _codePageForSortId(sortId) ?? 1252;
    return _codePageForLcid(lcid);
  }

  /// Decodes non-Unicode bytes stored under this collation.
  String decode(Uint8List bytes) => decodeCodePage(bytes, codePage);

  Uint8List toBytes() {
    final info =
        (lcid & 0xFFFFF) | ((flags & 0xFF) << 20) | ((version & 0xF) << 28);
    return Uint8List.fromList([
      info & 0xFF,
      (info >> 8) & 0xFF,
      (info >> 16) & 0xFF,
      (info >> 24) & 0xFF,
      sortId,
    ]);
  }
}

/// Decodes [bytes] in Windows/OEM code page [codePage]. Double-byte Asian
/// code pages (932, 936, 949, 950) are not yet supported: their ASCII range
/// decodes correctly and other bytes become U+FFFD.
String decodeCodePage(Uint8List bytes, int codePage) {
  if (codePage == 65001) return utf8.decode(bytes, allowMalformed: true);
  var ascii = true;
  for (final b in bytes) {
    if (b >= 0x80) {
      ascii = false;
      break;
    }
  }
  if (ascii) return String.fromCharCodes(bytes);
  final table = singleByteCodePages[codePage];
  final out = StringBuffer();
  if (table == null) {
    // Unsupported (DBCS) code page.
    for (final b in bytes) {
      out.writeCharCode(b < 0x80 ? b : 0xFFFD);
    }
    return out.toString();
  }
  for (final b in bytes) {
    if (b < 0x80) {
      out.writeCharCode(b);
    } else {
      out.write(table[b - 0x80]);
    }
  }
  return out.toString();
}

int? _codePageForSortId(int id) {
  if (id >= 30 && id <= 34) return 437;
  if ((id >= 40 && id <= 44) || id == 49 || (id >= 55 && id <= 61)) {
    return 850;
  }
  if ((id >= 50 && id <= 54) || (id >= 71 && id <= 75)) return 1252;
  if (id >= 80 && id <= 96) return 1250;
  if (id >= 104 && id <= 108) return 1251;
  if ((id >= 112 && id <= 114) || (id >= 120 && id <= 124)) return 1253;
  if (id >= 128 && id <= 130) return 1254;
  if (id >= 136 && id <= 138) return 1255;
  if (id >= 144 && id <= 146) return 1256;
  if (id >= 152 && id <= 160) return 1257;
  if (id >= 183 && id <= 186) return 1252;
  if (id == 192 || id == 193 || id == 200) return 932;
  if (id == 194 || id == 195 || id == 201) return 949;
  if (id == 196 || id == 197 || id == 202) return 950;
  if (id == 198 || id == 199 || id == 203) return 936;
  if (id >= 204 && id <= 206) return 874;
  if (id >= 210 && id <= 217) return 1252;
  return null;
}

int _codePageForLcid(int lcid) {
  switch (lcid) {
    case 0x0804 || 0x1004 || 0x0004 || 0x7804:
      return 936;
    case 0x0404 || 0x0C04 || 0x1404 || 0x7C04:
      return 950;
    case 0x0C1A || 0x201A || 0x082C || 0x0843:
      return 1251;
  }
  switch (lcid & 0x3FF) {
    case 0x01 || 0x20 || 0x29 || 0x80 || 0x8C:
      return 1256;
    case 0x02 ||
          0x19 ||
          0x22 ||
          0x23 ||
          0x2F ||
          0x3F ||
          0x40 ||
          0x44 ||
          0x50 ||
          0x6D ||
          0x85:
      return 1251;
    case 0x05 || 0x0E || 0x15 || 0x18 || 0x1A || 0x1B || 0x1C || 0x24:
      return 1250;
    case 0x08:
      return 1253;
    case 0x0D:
      return 1255;
    case 0x11:
      return 932;
    case 0x12:
      return 949;
    case 0x1E:
      return 874;
    case 0x1F || 0x2C || 0x43:
      return 1254;
    case 0x25 || 0x26 || 0x27:
      return 1257;
    case 0x2A:
      return 1258;
    default:
      return 1252;
  }
}
