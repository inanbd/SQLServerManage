import 'package:test/test.dart';
import 'package:tsql_language/tsql_language.dart';

const _schema = SchemaSnapshot(
  currentDatabase: 'Sales',
  databases: ['master', 'Sales', 'Other DB'],
  objects: {
    'Sales': [
      SchemaObject(
          schema: 'dbo',
          name: 'Orders',
          kind: SchemaObjectKind.table,
          columns: [
            SchemaColumn('OrderId', 'int', nullable: false),
            SchemaColumn('CustomerId', 'int', nullable: false),
            SchemaColumn('Total', 'decimal(12,2)', nullable: false),
            SchemaColumn('Order Note', 'nvarchar(200)'),
          ]),
      SchemaObject(
          schema: 'dbo',
          name: 'Customers',
          kind: SchemaObjectKind.table,
          columns: [
            SchemaColumn('CustomerId', 'int', nullable: false),
            SchemaColumn('Name', 'nvarchar(100)', nullable: false),
          ]),
      SchemaObject(
          schema: 'dbo', name: 'CustomerTotals', kind: SchemaObjectKind.view),
      SchemaObject(
          schema: 'dbo',
          name: 'TopCustomers',
          kind: SchemaObjectKind.procedure,
          columns: [SchemaColumn('@n', 'int')]),
      SchemaObject(
          schema: 'report',
          name: 'Daily',
          kind: SchemaObjectKind.view,
          columns: [SchemaColumn('Day', 'date')]),
    ],
  },
);

List<String> labels(CompletionResult r, [int n = 1000]) =>
    r.items.take(n).map((i) => i.label).toList();

/// Completes at the `|` marker.
CompletionResult at(String marked) {
  final offset = marked.indexOf('|');
  final text = marked.replaceFirst('|', '');
  return completeTsql(text, offset, _schema);
}

void main() {
  group('lexer', () {
    test('covers every character and classifies tokens', () {
      const sql = "SELECT [a]]b], N'x''y', @v, @@ROWCOUNT, 0x1F, 1.5e3 "
          "/* c /* nested */ */ -- end\nFROM dbo.t WHERE LEFT(x, 1) = 'z'";
      final tokens = tokenizeTsql(sql);
      expect(tokens.map((t) => t.text).join(), sql);
      TsqlToken find(String text) => tokens.firstWhere((t) => t.text == text);
      expect(find('SELECT').kind, TsqlTokenKind.keyword);
      expect(find('[a]]b]').kind, TsqlTokenKind.quotedIdentifier);
      expect(find('[a]]b]').identifierValue, 'a]b');
      expect(find("N'x''y'").kind, TsqlTokenKind.string);
      expect(find('@v').kind, TsqlTokenKind.variable);
      expect(find('@@ROWCOUNT').kind, TsqlTokenKind.systemVariable);
      expect(find('0x1F').kind, TsqlTokenKind.number);
      expect(find('1.5e3').kind, TsqlTokenKind.number);
      expect(find('/* c /* nested */ */').kind, TsqlTokenKind.blockComment);
      expect(find('-- end').kind, TsqlTokenKind.lineComment);
      expect(find('LEFT').kind, TsqlTokenKind.function);
      expect(find('t').kind, TsqlTokenKind.identifier);
    });

    test('unterminated strings and comments run to the end', () {
      final t = tokenizeTsql("SELECT 'abc");
      expect(t.last.kind, TsqlTokenKind.string);
      expect(tokenizeTsql('/* open').single.kind, TsqlTokenKind.blockComment);
    });

    test('data types and LEFT as join keyword', () {
      final t = tokenizeTsql('DECLARE @d datetime2; SELECT 1 FROM a LEFT JOIN b');
      expect(t.firstWhere((x) => x.text == 'datetime2').kind,
          TsqlTokenKind.dataType);
      expect(t.firstWhere((x) => x.text == 'LEFT').kind, TsqlTokenKind.keyword);
    });
  });

  group('toggleLineComment', () {
    test('comments at the common indentation and uncomments back', () {
      const text = 'SELECT 1\n    FROM t\n\n    WHERE x = 1';
      final c = toggleLineComment(text, 0, text.length);
      expect(c.text, '--SELECT 1\n--    FROM t\n\n--    WHERE x = 1');
      final u = toggleLineComment(c.text, 0, c.text.length);
      expect(u.text, text);
    });

    test('selection ending at column 0 excludes that line', () {
      const text = 'a\nb\nc';
      final c = toggleLineComment(text, 0, 2); // "a\n"
      expect(c.text, '--a\nb\nc');
    });

    test('forced direction and mixed lines', () {
      const text = '--a\nb';
      expect(toggleLineComment(text, 0, text.length).text, '----a\n--b');
      expect(toggleLineComment(text, 0, text.length, comment: false).text,
          'a\nb');
    });
  });

  group('sqlcmd', () {
    test('setvar, substitution, GO count and line mapping', () {
      final r = preprocessSqlcmd(r'''
:setvar Table "dbo.Orders"
:setvar Top 5
SELECT TOP ($(Top)) * FROM $(table)
GO 2
:on error exit
PRINT '$(TABLE)'
''');
      expect(r.problems, isEmpty);
      expect(r.batches.length, 2);
      expect(r.batches[0].text, '\n\nSELECT TOP (5) * FROM dbo.Orders');
      expect(r.batches[0].startLine, 0);
      expect(r.batches[0].repeat, 2);
      expect(r.batches[1].startLine, 4);
      expect(r.batches[1].text.trim(), "PRINT 'dbo.Orders'");
      expect(r.onError, SqlcmdErrorAction.exit);
      expect(r.variables['Table'], 'dbo.Orders');
    });

    test('undefined variables and unsupported commands are problems', () {
      final r = preprocessSqlcmd('SELECT \$(Missing)\n:connect srv\n!! dir');
      expect(r.problems.map((p) => p.line), [0, 1, 2]);
      expect(r.problems.first.message, contains('Missing'));
    });

    test(':r includes files; commands inside comments are ignored', () {
      final r = preprocessSqlcmd(
        ':r "inc.sql"\n/*\n:setvar X 1\n*/\nSELECT 2',
        readFile: (p) => p == 'inc.sql' ? 'SELECT 1\nGO' : throw 'nope',
      );
      expect(r.problems, isEmpty);
      expect(r.batches.length, 2);
      expect(r.batches[0].text, 'SELECT 1');
      expect(r.batches[1].text.contains(':setvar X 1'), isTrue);
      expect(r.variables.containsKey('X'), isFalse);
    });

    test(':exit stops processing', () {
      final r = preprocessSqlcmd('SELECT 1\n:exit\nSELECT 2');
      expect(r.batches.single.text.trim(), 'SELECT 1');
    });
  });

  group('formatter', () {
    const samples = [
      "select o.OrderId, c.Name as Customer, sum(o.Total) total from dbo.Orders o inner join dbo.Customers c on c.CustomerId = o.CustomerId and c.Name like 'A%' where o.Total between 10 and 20 group by o.OrderId, c.Name having count(*) > 1 order by total desc;",
      "declare @x int = -1; set nocount on; if @x > 0 begin select case when @x = 1 then 'a' else 'b' end as v; end else print 'no'\nGO\nupdate t set a = 1, b = -@x where id in (select id from u where u.x = 2)",
      "-- lead\nwith cte as (select 1 as n union all select n + 1 from cte where n < 10) select * from cte option (maxrecursion 100) /* tail */",
      "insert into dbo.T (a, b) values (1, 'x'), (2, 'y'); select a.*, cast(b as varchar(10)) from dbo.T a with (nolock) cross apply dbo.f(a.id) f",
      'begin try select 1/0 end try begin catch select error_message() end catch',
      'SELECT a - -1, b--comment\n, c FROM t',
      'select [select], "from", type, level from dbo.[order details] where [date] > getdate()',
    ];

    test('preserves every token (only whitespace and keyword case change)',
        () {
      for (final s in samples) {
        final f = formatTsql(s);
        final a = tokenizeTsql(s).where((t) => !t.kind.isTrivia || t.kind != TsqlTokenKind.whitespace);
        final b = tokenizeTsql(f).where((t) => t.kind != TsqlTokenKind.whitespace);
        expect(b.map((t) => t.upper).toList(),
            a.where((t) => t.kind != TsqlTokenKind.whitespace).map((t) => t.upper).toList(),
            reason: s);
      }
    });

    test('is idempotent', () {
      for (final s in samples) {
        final once = formatTsql(s);
        expect(formatTsql(once), once, reason: s);
      }
    });

    test('lays out clauses and keeps identifiers as typed', () {
      final f = formatTsql(samples[0]);
      expect(f, startsWith('SELECT o.OrderId,\n    c.Name AS Customer,'));
      expect(f, contains('\nFROM dbo.Orders o\nINNER JOIN dbo.Customers c\n'
          '    ON c.CustomerId = o.CustomerId\n    AND c.Name LIKE'));
      expect(f, contains('BETWEEN 10 AND 20'));
      final g = formatTsql(samples.last);
      expect(g, contains('[select],'));
      expect(g, contains('"from",'));
      expect(g, contains('    type,\n    level'));
      expect(g, contains('[order details]'));
      expect(g, contains('GETDATE()'));
    });

    test('never glues tokens into comments', () {
      expect(formatTsql('SELECT a - -1'), 'SELECT a - -1');
    });
  });

  group('completion', () {
    test('tables after FROM, with schema-qualified insert text', () {
      final r = at('SELECT * FROM Ord|');
      expect(labels(r, 1), ['dbo.Orders']);
      expect(r.items.first.insertText, 'dbo.Orders');
      expect(r.replaceStart, 14);
      expect(r.replaceEnd, 17);
    });

    test('columns of aliased tables in SELECT and WHERE', () {
      final r = at('SELECT o.| FROM dbo.Orders o JOIN dbo.Customers c ON 1=1');
      expect(labels(r), containsAll(['OrderId', 'Total', 'Order Note']));
      expect(labels(r), isNot(contains('Name')));
      expect(r.items.firstWhere((i) => i.label == 'Order Note').insertText,
          '[Order Note]');
      final w = at('SELECT * FROM dbo.Customers AS c WHERE c.Na|');
      expect(labels(w), ['Name']);
      final s = at('SELECT Cust| FROM dbo.Orders o');
      expect(labels(s, 1), ['CustomerId']);
    });

    test('schema. and db.schema. members', () {
      expect(labels(at('SELECT * FROM report.|')), ['Daily']);
      expect(labels(at('EXEC dbo.Top|')), ['TopCustomers']);
      final r = at('SELECT * FROM [Other DB].dbo.|');
      expect(r.items, isEmpty);
      expect(r.pendingDatabase, 'Other DB');
    });

    test('procedures after EXEC, databases after USE', () {
      expect(labels(at('EXEC Top|'), 1), ['dbo.TopCustomers']);
      expect(labels(at('USE Sa|')), ['Sales']);
      expect(at('USE Oth|').items.single.insertText, '[Other DB]');
    });

    test('variables and keywords', () {
      final r = at('DECLARE @total int; SELECT @to|');
      expect(labels(r, 1), ['@total']);
      expect(labels(at('SEL|')).first, 'SELECT');
    });

    test('nothing inside strings or comments', () {
      expect(at("SELECT 'Ord|'").items, isEmpty);
      expect(at('-- FROM Ord|').items, isEmpty);
    });

    test('bracketed prefix keeps brackets', () {
      final r = at('SELECT * FROM dbo.[Ord|');
      expect(r.items.single.insertText, '[Orders]');
    });

    test('CTEs and temp tables are table candidates', () {
      final r = at('WITH recent AS (SELECT 1 AS x) SELECT * INTO #tmp '
          'FROM recent; SELECT * FROM |');
      expect(labels(r), containsAll(['recent', '#tmp', 'dbo.Orders']));
    });

    test('scope is limited to the current GO batch', () {
      final r = at('SELECT * FROM dbo.Orders o\nGO\nSELECT o.| FROM dbo.Customers c');
      expect(r.items, isEmpty);
    });
  });
}
