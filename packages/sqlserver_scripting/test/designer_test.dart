// Table designer change scripts applied to a real SQL Server.
// Skipped unless MSSQL_SERVER and MSSQL_PASSWORD are set.
@Tags(['integration'])
library;

import 'package:sqlserver_scripting/sqlserver_scripting.dart';
import 'package:sqlserver_tds/sqlserver_tds.dart';
import 'package:test/test.dart';

import 'support.dart';

/// Runs the statements one by one in a transaction, like the app does.
Future<void> apply(SqlConnection c, TableChangeScript change) async {
  await c.query('BEGIN TRANSACTION');
  try {
    for (final s in change.statements) {
      await c.query(s);
    }
    await c.query('COMMIT TRANSACTION');
  } catch (_) {
    await c.query('IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION');
    rethrow;
  }
}

const _seed = r'''
CREATE SCHEMA archive;
GO
CREATE TABLE dbo.Parent (Id int PRIMARY KEY);
INSERT dbo.Parent VALUES (1), (2);
GO
CREATE TABLE dbo.Product (
  Id int IDENTITY(100, 1) NOT NULL CONSTRAINT PK_Product PRIMARY KEY,
  Name nvarchar(50) NULL,
  Price decimal(10, 2) NOT NULL CONSTRAINT DF_Product_Price DEFAULT ((0)),
  Old int NULL,
  Code varchar(10) NULL,
  ParentId int NULL
);
CREATE INDEX IX_Product_Code ON dbo.Product (Code);
GO
CREATE TRIGGER dbo.trg_Product ON dbo.Product AFTER INSERT AS SET NOCOUNT ON;
GO
INSERT dbo.Product (Name, Price, Old, Code) VALUES
  (N'Alpha', 1.50, 7, 'A1'), (N'Beta', 2.25, NULL, 'B2'), (NULL, 0, 1, NULL);
''';

void main() {
  late SqlConnection admin;
  late SqlConnection db;
  late SchemaReader reader;

  setUpAll(() async {
    if (skipReason != null) return;
    admin = await connect();
  });
  tearDownAll(() async {
    if (skipReason != null) return;
    await admin.close();
  });

  setUp(() async {
    if (skipReason != null) return;
    await admin.query("IF DB_ID('DesignerTest') IS NOT NULL BEGIN "
        'ALTER DATABASE DesignerTest SET SINGLE_USER WITH ROLLBACK IMMEDIATE; '
        'DROP DATABASE DesignerTest; END; CREATE DATABASE DesignerTest;');
    db = await connect('DesignerTest');
    await runScript(db, _seed);
    reader = SchemaReader(runnerOf(db));
  });
  tearDown(() async {
    if (skipReason != null) return;
    await db.close();
  });

  test('creates a new table', () async {
    const table = TableDefinition(
      schema: 'dbo',
      name: 'Fresh',
      description: 'Created by the designer',
      columns: [
        ColumnDefinition(
            name: 'Id',
            dataType: 'bigint',
            isNullable: false,
            identity: IdentitySpec(seed: 5, increment: 5)),
        ColumnDefinition(
            name: 'Email',
            dataType: 'varchar',
            maxLength: 200,
            isNullable: false,
            description: 'Login'),
        ColumnDefinition(
            name: 'Score',
            dataType: 'decimal',
            precision: 5,
            scale: 2,
            defaultConstraint: DefaultConstraint(
                name: 'DF_Fresh_Score', definition: '((1.5))')),
        ColumnDefinition(name: 'ParentId', dataType: 'int'),
        ColumnDefinition(
            name: 'Twice',
            dataType: 'decimal',
            computedExpression: '([Score]*(2))'),
      ],
      primaryKey: KeyConstraint(
          name: 'PK_Fresh',
          isPrimaryKey: true,
          isClustered: true,
          columns: [IndexColumn('Id')]),
      uniqueConstraints: [
        KeyConstraint(name: 'UQ_Fresh_Email', columns: [IndexColumn('Email')]),
      ],
      checkConstraints: [
        CheckConstraintDefinition(
            name: 'CK_Fresh_Score', definition: '([Score]>=(0))'),
      ],
      foreignKeys: [
        ForeignKeyDefinition(
            name: 'FK_Fresh_Parent',
            columns: ['ParentId'],
            referencedSchema: 'dbo',
            referencedTable: 'Parent',
            referencedColumns: ['Id'],
            onDelete: ReferentialAction.setNull),
      ],
      indexes: [
        IndexDefinition(
            name: 'IX_Fresh_Score',
            keyColumns: [IndexColumn('Score', descending: true)],
            includedColumns: ['Email'],
            filter: '([Score]>(0))'),
      ],
    );
    final change = diffTables(null, table);
    expect(change.requiresRebuild, isFalse);
    await apply(db, change);
    final back = await reader.readTable('dbo', 'Fresh');
    // The server reports the computed column's type; ignore it.
    expectSameTable(
        table.copyWith(columns: [
          ...table.columns.take(4),
          back.columns[4],
        ]),
        back);
  }, skip: skipReason);

  test(
      'alters in place: rename, widen indexed column, defaults, drop, add, '
      'constraints and descriptions — data preserved', () async {
    final original = await reader.readTable('dbo', 'Product');
    ColumnDefinition col(String n) => original.column(n)!;
    final updated = original.copyWith(
      description: 'Things we sell',
      columns: [
        col('Id'),
        col('Name').copyWith(name: 'FullName', description: 'Display name'),
        col('Price').copyWith(
            defaultConstraint: const DefaultConstraint(
                name: 'DF_Product_Price', definition: '((1))')),
        // Old is dropped.
        col('Code').copyWith(maxLength: 20),
        col('ParentId'),
        const ColumnDefinition(
            name: 'Stock',
            dataType: 'int',
            isNullable: false,
            defaultConstraint: DefaultConstraint(
                name: 'DF_Product_Stock', definition: '((5))')),
      ],
      checkConstraints: const [
        CheckConstraintDefinition(
            name: 'CK_Product_Price', definition: '([Price]>=(0))'),
      ],
      foreignKeys: const [
        ForeignKeyDefinition(
            name: 'FK_Product_Parent',
            columns: ['ParentId'],
            referencedSchema: 'dbo',
            referencedTable: 'Parent',
            referencedColumns: ['Id']),
      ],
      uniqueConstraints: const [
        KeyConstraint(name: 'UQ_Product_Code', columns: [IndexColumn('Code')]),
      ],
      indexes: [
        original.indexes.single, // IX_Product_Code on the widened column
        const IndexDefinition(
            name: 'IX_Product_FullName', keyColumns: [IndexColumn('FullName')]),
      ],
    );
    final change = diffTables(original, updated);
    expect(change.requiresRebuild, isFalse);
    expect(change.warnings.join(), contains('Old is dropped'));
    expect(change.statements.join('\n'), contains("sp_rename"));
    await apply(db, change);

    final back = await reader.readTable('dbo', 'Product');
    expectSameTable(updated, back);
    final rows = await db.query(
        'SELECT Id, FullName, Price, Code, Stock FROM dbo.Product ORDER BY Id');
    expect(rows.first.rows.map((r) => r.join('|')),
        ['100|Alpha|1.50|A1|5', '101|Beta|2.25|B2|5', '102|null|0.00|null|5']);
  }, skip: skipReason);

  test(
      'reorders columns by rebuilding the table, keeping identity values, '
      'constraints, indexes and triggers', () async {
    final original = await reader.readTable('dbo', 'Product');
    ColumnDefinition col(String n) => original.column(n)!;
    final updated = original.copyWith(columns: [
      col('Id'),
      col('Code'),
      col('Price'),
      col('Name').copyWith(maxLength: 80),
      col('Old'),
      col('ParentId'),
    ]);
    final change = diffTables(original, updated);
    expect(change.requiresRebuild, isTrue);
    // Run the generated script text (GO batches, NOEXEC guard).
    await runScript(db, change.script);
    final back = await reader.readTable('dbo', 'Product');
    expectSameTable(updated, back);
    final rows =
        await db.query('SELECT Id, Code, Name FROM dbo.Product ORDER BY Id');
    expect(rows.first.rows.map((r) => r.join('|')),
        ['100|A1|Alpha', '101|B2|Beta', '102|null|null']);
    // Identity continues where it was.
    await db.query("INSERT dbo.Product (Name, Price) VALUES (N'Gamma', 3)");
    expect(
        (await db.query("SELECT Id FROM dbo.Product WHERE Name = N'Gamma'"))
            .scalar,
        103);
  }, skip: skipReason);

  test('a failing change leaves the table untouched', () async {
    final original = await reader.readTable('dbo', 'Product');
    final updated = original.copyWith(columns: [
      for (final c in original.columns)
        c.name == 'Name'
            ? c.copyWith(name: 'Title')
            : c.name == 'Code'
                ? c.copyWith(isNullable: false) // has a NULL: fails
                : c,
    ]);
    final change = diffTables(original, updated);
    expect(change.warnings.join(), contains('NOT NULL'));
    await runScript(db, change.script).catchError((_) {});
    expect((await db.query('SELECT @@TRANCOUNT')).scalar, 0);
    final back = await reader.readTable('dbo', 'Product');
    expectSameTable(original, back); // the rename was rolled back too
  }, skip: skipReason);

  test('renames a table and moves it to another schema', () async {
    final original = await reader.readTable('dbo', 'Product');
    final updated = original.copyWith(schema: 'archive', name: 'OldProduct');
    await apply(db, diffTables(original, updated));
    expect((await db.query("SELECT OBJECT_ID('archive.OldProduct')")).scalar,
        isNotNull);
    expect((await db.query("SELECT OBJECT_ID('dbo.Product')")).scalar, isNull);
  }, skip: skipReason);

  test('no changes, no statements', () async {
    final original = await reader.readTable('dbo', 'Product');
    final change = diffTables(original, original);
    expect(change.isEmpty, isTrue, reason: change.statements.join('\n'));
  }, skip: skipReason);

  test(
      'renaming a column used by a computed column, a check and a filtered '
      'index rewrites them (rebuild)', () async {
    await db.query(
        'ALTER TABLE dbo.Product ADD Label AS (CONCAT([Code], N\'-\', [Name]));'
        ' ALTER TABLE dbo.Product ADD CONSTRAINT CK_Product_Code CHECK ([Code] <> \'\');'
        ' CREATE INDEX IX_Product_Coded ON dbo.Product (Price) WHERE ([Code] IS NOT NULL);');
    final original = await reader.readTable('dbo', 'Product');
    final updated = original.copyWith(columns: [
      for (final c in original.columns)
        c.name == 'Code' ? c.copyWith(name: 'Sku') : c,
    ]);
    final change = diffTables(original, updated);
    expect(change.requiresRebuild, isTrue);
    await apply(db, change);
    final back = await reader.readTable('dbo', 'Product');
    expect(back.column('Sku'), isNotNull);
    expect(back.column('Label')!.computedExpression, contains('[Sku]'));
    expect(back.checkConstraints.single.definition, contains('[Sku]'));
    expect(back.indexes.firstWhere((i) => i.name == 'IX_Product_Coded').filter,
        contains('[Sku]'));
    final rows = await db.query('SELECT Label FROM dbo.Product ORDER BY Id');
    expect(rows.first.rows.first.single, 'A1-Alpha');
  }, skip: skipReason);
}
