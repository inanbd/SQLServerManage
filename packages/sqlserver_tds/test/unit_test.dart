import 'dart:convert';
import 'dart:typed_data';

import 'package:sqlserver_tds/sqlserver_tds.dart';
import 'package:sqlserver_tds/src/protocol/buffer.dart';
import 'package:sqlserver_tds/src/protocol/collation.dart';
import 'package:sqlserver_tds/src/protocol/login7.dart';
import 'package:sqlserver_tds/src/protocol/packet.dart';
import 'package:sqlserver_tds/src/protocol/prelogin.dart';
import 'package:sqlserver_tds/src/protocol/tokens.dart';
import 'package:sqlserver_tds/src/protocol/types.dart';
import 'package:sqlserver_tds/src/server_name.dart';
import 'package:test/test.dart';

void main() {
  group('values', () {
    test('SqlDate day numbers round-trip', () {
      expect(const SqlDate(1, 1, 1).dayNumber, 0);
      expect(SqlDate.fromDayNumber(0), const SqlDate(1, 1, 1));
      expect(const SqlDate(1900, 1, 1).dayNumber, 693595);
      for (final d in [
        const SqlDate(2000, 2, 29),
        const SqlDate(1752, 9, 14),
        const SqlDate(9999, 12, 31),
        const SqlDate(2024, 3, 1),
      ]) {
        expect(SqlDate.fromDayNumber(d.dayNumber), d);
      }
      // Every day of a leap-year span is consecutive.
      var prev = const SqlDate(2023, 12, 31).dayNumber;
      for (var i = 1; i <= 366; i++) {
        final d = SqlDate.fromDayNumber(prev + 1);
        expect(d.dayNumber, prev + 1);
        prev = d.dayNumber;
      }
      expect(SqlDate.fromDayNumber(prev), const SqlDate(2024, 12, 31));
    });

    test('SqlDecimal formatting and comparison', () {
      expect(SqlDecimal(BigInt.from(12345), 2).toString(), '123.45');
      expect(SqlDecimal(BigInt.from(-5), 3).toString(), '-0.005');
      expect(SqlDecimal(BigInt.from(7), 0).toString(), '7');
      expect(SqlDecimal.parse('-0.50'), SqlDecimal(BigInt.from(-5), 1));
      expect(
          SqlDecimal.parse('1.10').hashCode, SqlDecimal.parse('1.1').hashCode);
      expect(SqlDecimal.parse('2').compareTo(SqlDecimal.parse('1.99')), 1);
    });

    test('time and datetimeoffset formatting', () {
      expect(const SqlTime(1, 2, 3, nanosecond: 120000000, scale: 2).toString(),
          '01:02:03.12');
      expect(const SqlTime(1, 2, 3, scale: 0).toString(), '01:02:03');
      final dto = SqlDateTimeOffset(
          SqlDateTime(
              const SqlDate(2024, 1, 2), const SqlTime(3, 4, 5, scale: 0)),
          -90);
      expect(dto.toString(), '2024-01-02 03:04:05 -01:30');
      expect(dto.toUtc(), DateTime.utc(2024, 1, 2, 4, 34, 5));
    });
  });

  group('sql text', () {
    test('quoting', () {
      expect(quoteIdentifier('a]b'), '[a]]b]');
      expect(quoteString("O'Brien"), "N'O''Brien'");
    });

    test('splitBatches handles GO, counts, comments and strings', () {
      final batches = splitBatches('''
SELECT 1
GO
/* GO inside
GO
comment */ SELECT 2
go 3
SELECT 'x
GO
' AS s
  GO -- trailing comment
SELECT 4''');
      expect(batches.map((b) => b.text.trim()).toList(), [
        'SELECT 1',
        '/* GO inside\nGO\ncomment */ SELECT 2',
        "SELECT 'x\nGO\n' AS s",
        'SELECT 4',
      ]);
      expect(batches[1].repeat, 3);
      // Leading blank lines are kept so error line numbers map correctly.
      final b = splitBatches('PRINT 1\nGO\n\nSELECT 1;\nSELECT 2;');
      expect(b[1].startLine, 2);
      expect(b[1].text, '\nSELECT 1;\nSELECT 2;');
      expect(batches.map((b) => b.startLine).toList(), [0, 2, 6, 10]);
    });
  });

  group('server names', () {
    test('parse variants', () {
      final a = ServerAddress.parse('tcp:db.example.com,14330');
      expect((a.host, a.port, a.instance), ('db.example.com', 14330, null));
      final b = ServerAddress.parse(r'.\SQLEXPRESS');
      expect((b.host, b.port, b.instance), ('localhost', null, 'SQLEXPRESS'));
      final c = ServerAddress.parse(r'host\MSSQLSERVER');
      expect(c.instance, isNull);
      expect(() => ServerAddress.parse('np:pipe'),
          throwsA(isA<SqlUnsupportedException>()));
      expect(() => ServerAddress.parse('host,abc'),
          throwsA(isA<SqlConnectionException>()));
    });

    test('SSRP response parsing', () {
      const text = 'ServerName;BOX;InstanceName;SQLEXPRESS;IsClustered;No;'
          'Version;16.0.1000.6;tcp;52044;;ServerName;BOX;InstanceName;DEV;'
          'IsClustered;No;Version;15.0.2000.5;tcp;1500;;';
      final data = [
        0x05,
        text.length & 0xFF,
        text.length >> 8,
        ...latin1.encode(text)
      ];
      expect(parseSsrpResponse(data, 'dev')['tcp'], '1500');
      expect(parseSsrpResponse(data, 'SQLEXPRESS')['tcp'], '52044');
      expect(() => parseSsrpResponse(data, 'nope'),
          throwsA(isA<SqlConnectionException>()));
    });
  });

  group('packets', () {
    test('encode splits by packet size and decode reassembles any chunking',
        () {
      final payload = Uint8List.fromList(List.generate(1000, (i) => i & 0xFF));
      final packets = encodeMessage(PacketType.sqlBatch, payload, 512);
      expect(packets.length, 2);
      expect(packets[0][1], 0); // not EOM
      expect(packets[1][1], PacketStatus.endOfMessage);
      expect(packets[0][6], 1);
      expect(packets[1][6], 2);
      final stream = Uint8List.fromList(packets.expand((p) => p).toList());
      for (final chunk in [1, 3, 7, 100, stream.length]) {
        final decoder = PacketDecoder();
        final out = <TdsPacket>[];
        for (var i = 0; i < stream.length; i += chunk) {
          out.addAll(decoder.add(Uint8List.sublistView(
              stream, i, (i + chunk).clamp(0, stream.length))));
        }
        expect(out.length, 2);
        expect(out.expand((p) => p.payload).toList(), payload);
        expect(out.last.isEndOfMessage, isTrue);
      }
    });
  });

  group('prelogin & login7', () {
    test('prelogin round trip', () {
      final p = buildPrelogin(
          encryption: PreloginEncryption.on, fedAuthRequired: true);
      final parsed = parsePrelogin(p);
      expect(parsed.encryption, PreloginEncryption.on);
      expect(parsed.fedAuthRequired, isTrue);
    });

    test('password obfuscation', () {
      expect(obfuscatePassword('a'), [0xB3, 0xA5]);
    });

    test('login7 layout', () {
      final msg = buildLogin7(const Login7Request(
        hostName: 'HOST',
        appName: 'APP',
        serverName: 'srv',
        userName: 'sa',
        password: 'a',
        database: 'db',
      ));
      final r = ByteReader(msg);
      expect(r.u32(), msg.length);
      expect(r.u32(), tdsVersion74);
      r.position = 36;
      String field() {
        final off = r.u16();
        final len = r.u16();
        return decodeUcs2(msg, off, len * 2);
      }

      expect(field(), 'HOST');
      expect(field(), 'sa');
      r.skip(4); // password
      expect(field(), 'APP');
      expect(field(), 'srv');
      r.skip(4); // extension
      expect(field(), 'sqlserver_tds');
      expect(field(), ''); // language
      expect(field(), 'db');
    });

    test('login7 with an Entra token carries a FEDAUTH feature', () {
      final msg = buildLogin7(const Login7Request(
          hostName: 'h', appName: 'a', serverName: 's', fedAuthToken: 'tok'));
      expect(msg[27] & 0x10, 0x10); // fExtension
      final r = ByteReader(msg)..position = 36 + 5 * 4;
      final extOffset = r.u16();
      final featureOffset = ByteReader(msg, extOffset).u32();
      final f = ByteReader(msg, featureOffset);
      expect(f.u8(), FeatureId.fedAuth);
      expect(f.u32(), 1 + 4 + 6);
      expect(f.u8(), 0x02);
      expect(f.u32(), 6);
      expect(f.ucs2(3), 'tok');
      expect(f.u8(), 0xFF);
    });
  });

  group('collations', () {
    test('code pages', () {
      final latin = Collation(0x0409, 0, 0, 52); // SQL_Latin1_General_CP1_CI_AS
      expect(latin.codePage, 1252);
      expect(latin.decode(Uint8List.fromList([0x63, 0xE9, 0x80])), 'cé€');
      expect(Collation(0x0419, 0, 0, 0).codePage, 1251); // Cyrillic
      expect(
          Collation(0x0419, 0, 0, 0).decode(Uint8List.fromList([0xC4])), 'Д');
      final utf8Coll = Collation(0x0409, 0x40, 0, 0);
      expect(utf8Coll.codePage, 65001);
      expect(utf8Coll.decode(Uint8List.fromList(utf8.encode('✓'))), '✓');
      final bytes = latin.toBytes();
      final back = Collation.fromBytes(bytes);
      expect((back.lcid, back.sortId), (0x0409, 52));
    });
  });

  group('double-byte code pages', () {
    test('decode Japanese, Chinese and Korean', () {
      String d(int cp, List<int> b) =>
          decodeCodePage(Uint8List.fromList(b), cp);
      expect(d(932, [147, 250, 150, 123, 140, 234, 177, 65]), '日本語ｱA');
      expect(d(936, [214, 208, 206, 196, 188, 242, 204, 229]), '中文简体');
      expect(d(949, [199, 209, 177, 185, 190, 238]), '한국어');
      expect(d(950, [193, 99, 197, 233, 164, 164, 164, 229]), '繁體中文');
    });

    test('truncated and invalid sequences become U+FFFD', () {
      expect(decodeCodePage(Uint8List.fromList([0x41, 147]), 932), 'A\uFFFD');
      expect(decodeCodePage(Uint8List.fromList([147, 0x20, 0x42]), 932),
          '\uFFFD B');
    });

    test('collations pick the right code page', () {
      expect(Collation(0x0411, 0, 0, 0).codePage, 932); // Japanese
      expect(Collation(0x0804, 0, 0, 0).codePage, 936); // Chinese PRC
      expect(Collation(0x0412, 0, 0, 0).codePage, 949); // Korean
      expect(Collation(0x0404, 0, 0, 0).codePage, 950); // Chinese Taiwan
    });
  });

  group('token parser', () {
    Uint8List sampleStream() {
      final w = ByteWriter();
      // COLMETADATA: id int NOT NULL, name nvarchar(10) NULL
      w
        ..u8(TokenType.colMetadata)
        ..u16le(2)
        ..u32le(0)
        ..u16le(0x0000)
        ..u8(TdsType.int4)
        ..bVarchar('id')
        ..u32le(0)
        ..u16le(0x0001)
        ..u8(TdsType.nVarChar)
        ..u16le(20)
        ..bytes([0x09, 0x04, 0xD0, 0x00, 0x34])
        ..bVarchar('name');
      // ROW (1, 'héllo')
      w
        ..u8(TokenType.row)
        ..i32le(1)
        ..u16le(10)
        ..ucs2('héllo');
      // NBCROW (2, NULL)
      w
        ..u8(TokenType.nbcRow)
        ..u8(0x02)
        ..i32le(2);
      // INFO message
      final info = ByteWriter()
        ..i32le(0)
        ..u8(1)
        ..u8(0)
        ..usVarchar('hi')
        ..bVarchar('srv')
        ..bVarchar('')
        ..i32le(3);
      w
        ..u8(TokenType.info)
        ..u16le(info.length)
        ..bytes(info.toBytes());
      // DONE with count 2
      w
        ..u8(TokenType.done)
        ..u16le(DoneStatus.count)
        ..u16le(0xC1)
        ..u64le(2);
      return w.toBytes();
    }

    void checkTokens(List<Token> tokens) {
      expect(tokens.length, 5);
      final meta = tokens[0] as ColMetadataToken;
      expect(meta.columns.map((c) => c.toSqlColumn().typeName),
          ['int', 'nvarchar(10)']);
      expect((tokens[1] as RowToken).values, [1, 'héllo']);
      expect((tokens[2] as RowToken).values, [2, null]);
      final msg = (tokens[3] as MessageToken).message;
      expect((msg.message, msg.serverName, msg.lineNumber, msg.isError),
          ('hi', 'srv', 3, false));
      final done = tokens[4] as DoneToken;
      expect((done.hasCount, done.rowCount), (true, 2));
    }

    test('parses a stream in one piece', () {
      final p = TokenParser()..add(sampleStream());
      checkTokens(p.parse());
      expect(p.hasBufferedData, isFalse);
    });

    test('parses a stream fed one byte at a time', () {
      final stream = sampleStream();
      final p = TokenParser();
      final tokens = <Token>[];
      for (var i = 0; i < stream.length; i++) {
        p.add(Uint8List.fromList([stream[i]]));
        tokens.addAll(p.parse());
      }
      checkTokens(tokens);
    });

    test('PLP values split across many chunks', () {
      final w = ByteWriter()
        ..u8(TokenType.colMetadata)
        ..u16le(1)
        ..u32le(0)
        ..u16le(1)
        ..u8(TdsType.bigVarBinary)
        ..u16le(0xFFFF)
        ..bVarchar('blob')
        ..u8(TokenType.row)
        ..u64le(300000);
      for (var i = 0; i < 300; i++) {
        w
          ..u32le(1000)
          ..bytes(List.filled(1000, i & 0xFF));
      }
      w.u32le(0);
      final bytes = w.toBytes();
      final p = TokenParser();
      final tokens = <Token>[];
      for (var i = 0; i < bytes.length; i += 4088) {
        p.add(
            Uint8List.sublistView(bytes, i, (i + 4088).clamp(0, bytes.length)));
        tokens.addAll(p.parse());
      }
      final value = (tokens[1] as RowToken).values.single as Uint8List;
      expect(value.length, 300000);
      expect(value[299999], 299 & 0xFF);
    });
  });
}
