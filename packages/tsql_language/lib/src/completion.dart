import 'keywords.dart';
import 'lexer.dart';
import 'schema.dart';

enum CompletionKind {
  keyword,
  database,
  schema,
  table,
  view,
  column,
  procedure,
  function,
  variable,
  alias,
  snippet,
}

class CompletionItem {
  const CompletionItem({
    required this.label,
    required this.kind,
    required this.insertText,
    this.detail,
    this.sortRank = 0,
  });

  /// Text shown in the list.
  final String label;
  final CompletionKind kind;

  /// Text that replaces [CompletionResult.replaceStart]..[replaceEnd].
  /// Names that need it are bracket-quoted (`[Order Details]`).
  final String insertText;

  /// Secondary text, e.g. a column's type or an object's schema.
  final String? detail;

  /// Lower ranks sort first.
  final int sortRank;

  @override
  String toString() => '$kind:$label';
}

class CompletionResult {
  const CompletionResult({
    required this.replaceStart,
    required this.replaceEnd,
    required this.items,
    this.pendingDatabase,
  });

  /// Range of the partially typed word that a chosen item replaces.
  final int replaceStart;
  final int replaceEnd;

  /// Candidates, best first.
  final List<CompletionItem> items;

  /// Set when the text refers to a database whose objects are not in the
  /// snapshot yet (e.g. `OtherDb.dbo.`): load it and complete again.
  final String? pendingDatabase;

  static const empty =
      CompletionResult(replaceStart: 0, replaceEnd: 0, items: []);
}

/// Completion candidates for the cursor at [offset] in [text].
///
/// Context-aware: objects after `FROM`/`JOIN`/`UPDATE`/`INTO`, columns of
/// the tables (and aliases) in scope in `SELECT`/`WHERE`/`ON`/..., members
/// after `alias.`, `schema.` or `db.schema.`, procedures after `EXEC`,
/// databases after `USE`, declared `@variables`, plus keywords.
CompletionResult completeTsql(String text, int offset, SchemaSnapshot schema) =>
    _Completer(text, offset.clamp(0, text.length), schema).run();

const _tableContext = {'FROM', 'JOIN', 'UPDATE', 'INTO', 'APPLY', 'USING', 'TABLE'};
const _expressionClauses = {
  'SELECT', 'WHERE', 'ON', 'HAVING', 'BY', 'SET', 'AND', 'OR', 'WHEN',
  'THEN', 'ELSE', 'CASE', 'NOT', 'IN', 'RETURN', 'PRINT', 'TOP', 'DISTINCT',
  'IF', 'WHILE', 'VALUES', 'BETWEEN', 'LIKE', 'IS', 'AS', 'OUTPUT',
};

class _TableRef {
  _TableRef(this.parts, this.alias);
  final List<String> parts;
  final String? alias;

  String get name => parts.last;
  String? get schemaName => parts.length >= 2 ? parts[parts.length - 2] : null;
  String? get database => parts.length >= 3 ? parts[parts.length - 3] : null;
}

class _Completer {
  _Completer(this.text, this.offset, this.schema);

  final String text;
  final int offset;
  final SchemaSnapshot schema;
  String? _pendingDatabase;

  CompletionResult run() {
    final tokens = tokenizeTsql(text);

    // The token the cursor is in or right after.
    TsqlToken? current;
    for (final t in tokens) {
      if (t.start < offset && offset <= t.end) {
        current = t;
        break;
      }
      if (t.start >= offset) break;
    }

    var replaceStart = offset;
    var replaceEnd = offset;
    var prefix = '';
    var bracketed = false;
    var typingVariable = false;
    if (current != null) {
      switch (current.kind) {
        case TsqlTokenKind.lineComment || TsqlTokenKind.blockComment:
          return _empty();
        case TsqlTokenKind.string:
          final closed = current.length >= 2 &&
              current.text.endsWith("'") &&
              offset == current.end &&
              !_isOpenString(current.text);
          if (!closed) return _empty();
        case TsqlTokenKind.quotedIdentifier:
          final closed = current.text.endsWith(']') && current.length > 1;
          replaceStart = current.start;
          replaceEnd = closed ? current.end : offset;
          final body = text.substring(current.start + 1,
              closed && offset == current.end ? current.end - 1 : offset);
          prefix = body;
          bracketed = true;
        case TsqlTokenKind.identifier ||
              TsqlTokenKind.keyword ||
              TsqlTokenKind.function ||
              TsqlTokenKind.dataType:
          replaceStart = current.start;
          replaceEnd = current.end;
          prefix = text.substring(current.start, offset);
        case TsqlTokenKind.variable || TsqlTokenKind.systemVariable:
          replaceStart = current.start;
          replaceEnd = current.end;
          prefix = text.substring(current.start, offset);
          typingVariable = true;
        case TsqlTokenKind.operator when current.text == '@':
          replaceStart = current.start;
          replaceEnd = current.end;
          prefix = '@';
          typingVariable = true;
        default:
          break;
      }
    }

    // Current batch (between GO lines) for scope analysis.
    final batch = _batchTokens(tokens);
    final before = [
      for (final t in batch)
        if (!t.kind.isTrivia && t.end <= replaceStart) t,
    ];
    final prev = before.isEmpty ? null : before.last;

    final items = <CompletionItem>[];

    if (typingVariable) {
      _addVariables(batch, current, items);
      return _finish(items, prefix, replaceStart, replaceEnd, bracketed);
    }

    // Qualified name: something '.' cursor.
    if (prev != null && prev.text == '.') {
      final qualifier = _qualifier(before);
      _addMembers(qualifier, batch, before, items);
      return _finish(items, prefix, replaceStart, replaceEnd, bracketed);
    }

    final refs = _tableRefs(batch);
    final ctes = _cteNames(batch);
    final prevUpper = prev?.upper ?? '';

    if (prev != null && (prevUpper == 'EXEC' || prevUpper == 'EXECUTE')) {
      _addObjects(schema.currentDatabase, null, items, procedures: true);
      _addSchemas(schema.currentDatabase, items, rank: 30);
      _addDatabases(items, rank: 40);
    } else if (prevUpper == 'USE') {
      _addDatabases(items, rank: 0);
    } else if (_isTableContext(before)) {
      for (final name in ctes) {
        items.add(CompletionItem(
            label: name,
            kind: CompletionKind.table,
            insertText: _quote(name),
            detail: 'common table expression'));
      }
      for (final t in _tempTables(batch)) {
        items.add(CompletionItem(
            label: t,
            kind: CompletionKind.table,
            insertText: t,
            detail: 'temporary table'));
      }
      _addObjects(schema.currentDatabase, null, items, tables: true);
      _addSchemas(schema.currentDatabase, items, rank: 30);
      _addDatabases(items, rank: 40);
    } else if (_isExpressionContext(before)) {
      // Columns of the tables in scope first, then aliases and functions.
      for (final ref in refs) {
        final obj = _resolve(ref);
        if (obj == null) continue;
        for (final c in obj.columns) {
          if (c.name.startsWith('@')) continue;
          items.add(CompletionItem(
            label: c.name,
            kind: CompletionKind.column,
            insertText: _quote(c.name),
            detail: '${c.type}${c.nullable ? ', null' : ', not null'}'
                ' (${ref.alias ?? obj.name})',
            sortRank: 0,
          ));
        }
      }
      for (final ref in refs) {
        final label = ref.alias ?? ref.name;
        items.add(CompletionItem(
            label: label,
            kind: CompletionKind.alias,
            insertText: _quote(label),
            detail: ref.parts.join('.'),
            sortRank: 5));
      }
      _addVariables(batch, current, items, rank: 10);
      for (final f in tsqlFunctions) {
        items.add(CompletionItem(
            label: f,
            kind: CompletionKind.function,
            insertText: f,
            detail: 'function',
            sortRank: 20));
      }
      _addKeywords(items, rank: 30);
      _addObjects(schema.currentDatabase, null, items,
          tables: true, rank: 40);
    } else {
      _addKeywords(items, rank: 0);
      _addObjects(schema.currentDatabase, null, items,
          tables: true, procedures: true, rank: 20);
    }

    return _finish(items, prefix, replaceStart, replaceEnd, bracketed);
  }

  CompletionResult _empty() =>
      CompletionResult(replaceStart: offset, replaceEnd: offset, items: const []);

  static bool _isOpenString(String s) {
    // 'abc' is closed; 'abc'' is open (escaped quote at the end).
    final body = s.startsWith('N') || s.startsWith('n') ? s.substring(1) : s;
    if (body.length < 2) return true;
    var quotes = 0;
    for (var i = body.length - 1; i > 0 && body[i] == "'"; i--) {
      quotes++;
    }
    return quotes.isEven;
  }

  List<TsqlToken> _batchTokens(List<TsqlToken> tokens) {
    var start = 0;
    var end = tokens.length;
    for (var i = 0; i < tokens.length; i++) {
      final t = tokens[i];
      if (t.upper != 'GO' || !_atLineStart(t)) continue;
      if (t.end <= offset) {
        start = i + 1;
      } else if (t.start >= offset) {
        end = i;
        break;
      }
    }
    return tokens.sublist(start, end);
  }

  bool _atLineStart(TsqlToken t) {
    var i = t.start - 1;
    while (i >= 0 && (text[i] == ' ' || text[i] == '\t')) {
      i--;
    }
    return i < 0 || text[i] == '\n';
  }

  /// Walks back over the current clause to decide whether a table name is
  /// expected (after FROM/JOIN/... or in a FROM list after a comma).
  bool _isTableContext(List<TsqlToken> before) {
    if (before.isEmpty) return false;
    final last = before.last.upper;
    if (_tableContext.contains(last)) {
      // "DELETE FROM", "INSERT INTO", "UPDATE", "CROSS APPLY" ...
      return true;
    }
    if (last == ',') {
      // Comma inside a FROM list (same paren depth, no other clause since).
      var depth = 0;
      for (var i = before.length - 2; i >= 0; i--) {
        final u = before[i].upper;
        if (u == ')') depth++;
        if (u == '(') {
          if (depth == 0) return false;
          depth--;
        }
        if (depth > 0) continue;
        if (u == 'FROM') return true;
        if (tsqlClauseKeywords.contains(u) || u == 'ON' || u == 'SELECT') {
          return false;
        }
      }
    }
    return false;
  }

  bool _isExpressionContext(List<TsqlToken> before) {
    if (before.isEmpty) return false;
    final last = before.last;
    final u = last.upper;
    if (_expressionClauses.contains(u)) return true;
    if (last.kind == TsqlTokenKind.operator) return true;
    if (u == ',' || u == '(') {
      // Inside a SELECT list, ORDER BY, function arguments, ...
      var depth = 0;
      for (var i = before.length - 2; i >= 0; i--) {
        final w = before[i].upper;
        if (w == ')') depth++;
        if (w == '(') {
          if (depth == 0) return true; // function args / IN list
          depth--;
        }
        if (depth > 0) continue;
        if (w == 'FROM' || w == 'INTO') return false;
        if (_expressionClauses.contains(w)) return true;
      }
    }
    return false;
  }

  List<String> _qualifier(List<TsqlToken> before) {
    // before.last is '.', collect name ('.' name)* backwards.
    final parts = <String>[];
    var i = before.length - 2;
    while (i >= 0) {
      final t = before[i];
      if (t.kind == TsqlTokenKind.quotedIdentifier || t.isWord) {
        parts.insert(0, t.identifierValue);
        if (i - 1 >= 0 && before[i - 1].text == '.') {
          i -= 2;
          continue;
        }
      } else if (t.text == '.') {
        // db..table
        parts.insert(0, '');
        i -= 1;
        continue;
      }
      break;
    }
    return parts;
  }

  void _addMembers(List<String> q, List<TsqlToken> batch,
      List<TsqlToken> before, List<CompletionItem> items) {
    if (q.isEmpty) return;
    final procedureContext = before.length >= 3 &&
        {'EXEC', 'EXECUTE'}.contains(
            before[before.length - 2 - (q.length * 2 - 1)].upper);
    if (q.length == 1) {
      final name = q.first;
      // alias. / table.
      for (final ref in _tableRefs(batch)) {
        final matches = (ref.alias != null && _eq(ref.alias!, name)) ||
            (ref.alias == null && _eq(ref.name, name));
        if (!matches) continue;
        final obj = _resolve(ref);
        if (obj == null) continue;
        for (final c in obj.columns) {
          if (c.name.startsWith('@')) continue;
          items.add(CompletionItem(
            label: c.name,
            kind: CompletionKind.column,
            insertText: _quote(c.name),
            detail: '${c.type}${c.nullable ? ', null' : ', not null'}',
          ));
        }
        return;
      }
      // schema.
      final objects = schema.objectsIn(null);
      if (objects.any((o) => _eq(o.schema, name))) {
        _addObjects(null, name, items,
            tables: !procedureContext, procedures: true, functions: true);
        return;
      }
      // database.
      if (schema.databases.any((d) => _eq(d, name))) {
        _addSchemas(name, items, rank: 0);
        return;
      }
      return;
    }
    // db.schema.
    final db = q[q.length - 2];
    final owner = q.last;
    final isDb = schema.databases.any((d) => _eq(d, db));
    if (isDb) {
      _addObjects(db, owner.isEmpty ? 'dbo' : owner, items,
          tables: !procedureContext, procedures: true, functions: true);
    }
  }

  List<_TableRef> _tableRefs(List<TsqlToken> batch) {
    final sig = [for (final t in batch) if (!t.kind.isTrivia) t];
    final refs = <_TableRef>[];
    bool isName(TsqlToken t) =>
        t.kind == TsqlTokenKind.identifier ||
        t.kind == TsqlTokenKind.quotedIdentifier ||
        (t.kind == TsqlTokenKind.keyword &&
            !tsqlReservedKeywords.contains(t.upper)) ||
        t.kind == TsqlTokenKind.dataType;

    for (var i = 0; i < sig.length; i++) {
      final u = sig[i].upper;
      if (!{'FROM', 'JOIN', 'UPDATE', 'INTO', 'APPLY', 'USING'}.contains(u)) {
        continue;
      }
      var j = i + 1;
      while (true) {
        final parts = <String>[];
        while (j < sig.length && (isName(sig[j]) || sig[j].text == '.')) {
          if (sig[j].text == '.') {
            if (j + 1 < sig.length && sig[j + 1].text == '.') parts.add('');
            j++;
            continue;
          }
          parts.add(sig[j].identifierValue);
          j++;
          if (j < sig.length && sig[j].text == '.') continue;
          break;
        }
        if (parts.isEmpty) break;
        String? alias;
        if (j < sig.length && sig[j].upper == 'AS') j++;
        if (j < sig.length &&
            (sig[j].kind == TsqlTokenKind.identifier ||
                sig[j].kind == TsqlTokenKind.quotedIdentifier) &&
            !tsqlClauseKeywords.contains(sig[j].upper)) {
          alias = sig[j].identifierValue;
          j++;
        }
        refs.add(_TableRef(parts, alias));
        // FROM a, b
        if (u == 'FROM' && j < sig.length && sig[j].text == ',') {
          j++;
          continue;
        }
        break;
      }
    }
    return refs;
  }

  List<String> _cteNames(List<TsqlToken> batch) {
    final sig = [for (final t in batch) if (!t.kind.isTrivia) t];
    final names = <String>[];
    for (var i = 1; i + 1 < sig.length; i++) {
      final p = sig[i - 1].upper;
      if ((p == 'WITH' || p == ',') &&
          (sig[i].kind == TsqlTokenKind.identifier ||
              sig[i].kind == TsqlTokenKind.quotedIdentifier) &&
          (sig[i + 1].upper == 'AS' || sig[i + 1].text == '(')) {
        if (p == ',' && !_inCteList(sig, i)) continue;
        names.add(sig[i].identifierValue);
      }
    }
    return names;
  }

  bool _inCteList(List<TsqlToken> sig, int i) {
    var depth = 0;
    for (var k = i - 1; k >= 0; k--) {
      final u = sig[k].upper;
      if (u == ')') depth++;
      if (u == '(') depth--;
      if (depth < 0) return false;
      if (depth == 0 && u == 'WITH') return true;
      if (depth == 0 && u == 'SELECT') return false;
    }
    return false;
  }

  Iterable<String> _tempTables(List<TsqlToken> batch) => {
        for (final t in batch)
          if (t.kind == TsqlTokenKind.identifier && t.text.startsWith('#'))
            t.text,
      };

  SchemaObject? _resolve(_TableRef ref) {
    final db = ref.database;
    if (db != null && db.isNotEmpty && !schema.objects.keys.any((k) => _eq(k, db))) {
      _pendingDatabase ??= db;
      return null;
    }
    final objects =
        schema.objectsIn(db == null || db.isEmpty ? null : db);
    SchemaObject? fallback;
    for (final o in objects) {
      if (!_eq(o.name, ref.name)) continue;
      final owner = ref.schemaName;
      if (owner != null && owner.isNotEmpty) {
        if (_eq(o.schema, owner)) return o;
        continue;
      }
      if (_eq(o.schema, 'dbo')) return o;
      fallback ??= o;
    }
    return fallback;
  }

  void _addObjects(String? database, String? owner, List<CompletionItem> items,
      {bool tables = false,
      bool procedures = false,
      bool functions = false,
      int rank = 0}) {
    if (database != null &&
        schema.currentDatabase != null &&
        !_eq(database, schema.currentDatabase!) &&
        !schema.objects.keys.any((k) => _eq(k, database))) {
      _pendingDatabase ??= database;
      return;
    }
    for (final o in schema.objectsIn(database)) {
      if (owner != null && !_eq(o.schema, owner)) continue;
      final include = switch (o.kind) {
        SchemaObjectKind.table ||
        SchemaObjectKind.view ||
        SchemaObjectKind.synonym =>
          tables,
        SchemaObjectKind.tableFunction => tables || functions,
        SchemaObjectKind.procedure => procedures,
        SchemaObjectKind.scalarFunction => functions,
      };
      if (!include) continue;
      final kind = switch (o.kind) {
        SchemaObjectKind.table || SchemaObjectKind.synonym => CompletionKind.table,
        SchemaObjectKind.view => CompletionKind.view,
        SchemaObjectKind.procedure => CompletionKind.procedure,
        _ => CompletionKind.function,
      };
      final insert = owner != null
          ? _quote(o.name)
          : '${_quote(o.schema)}.${_quote(o.name)}';
      items.add(CompletionItem(
        label: owner != null ? o.name : o.qualifiedName,
        kind: kind,
        insertText: insert,
        detail: switch (o.kind) {
          SchemaObjectKind.procedure ||
          SchemaObjectKind.scalarFunction ||
          SchemaObjectKind.tableFunction =>
            o.columns
                .where((c) => c.name.startsWith('@'))
                .map((c) => '${c.name} ${c.type}')
                .join(', '),
          _ => o.kind.name,
        },
        sortRank: rank,
      ));
    }
  }

  void _addSchemas(String? database, List<CompletionItem> items,
      {required int rank}) {
    if (database != null && !schema.objects.keys.any((k) => _eq(k, database))) {
      _pendingDatabase ??= database;
      return;
    }
    final schemas = <String>{
      for (final o in schema.objectsIn(database)) o.schema,
    };
    for (final s in schemas) {
      items.add(CompletionItem(
          label: s,
          kind: CompletionKind.schema,
          insertText: _quote(s),
          detail: 'schema',
          sortRank: rank));
    }
  }

  void _addDatabases(List<CompletionItem> items, {required int rank}) {
    for (final d in schema.databases) {
      items.add(CompletionItem(
          label: d,
          kind: CompletionKind.database,
          insertText: _quote(d),
          detail: 'database',
          sortRank: rank));
    }
  }

  void _addVariables(
      List<TsqlToken> batch, TsqlToken? current, List<CompletionItem> items,
      {int rank = 0}) {
    final seen = <String>{};
    for (final t in batch) {
      if (t.kind != TsqlTokenKind.variable || identical(t, current)) continue;
      if (t.start <= offset && offset <= t.end) continue;
      if (seen.add(t.text.toLowerCase())) {
        items.add(CompletionItem(
            label: t.text,
            kind: CompletionKind.variable,
            insertText: t.text,
            detail: 'variable',
            sortRank: rank));
      }
    }
    for (final v in const [
      '@@ROWCOUNT', '@@ERROR', '@@IDENTITY', '@@TRANCOUNT', '@@SPID',
      '@@VERSION', '@@SERVERNAME', '@@FETCH_STATUS', '@@DBTS', '@@LANGUAGE',
    ]) {
      items.add(CompletionItem(
          label: v,
          kind: CompletionKind.variable,
          insertText: v,
          detail: 'system variable',
          sortRank: rank + 5));
    }
  }

  void _addKeywords(List<CompletionItem> items, {required int rank}) {
    for (final k in tsqlKeywords) {
      items.add(CompletionItem(
          label: k, kind: CompletionKind.keyword, insertText: k, sortRank: rank));
    }
    for (final k in tsqlDataTypes) {
      if (tsqlKeywords.contains(k)) continue;
      items.add(CompletionItem(
          label: k.toLowerCase(),
          kind: CompletionKind.keyword,
          insertText: k.toLowerCase(),
          detail: 'data type',
          sortRank: rank + 1));
    }
  }

  CompletionResult _finish(List<CompletionItem> items, String prefix,
      int replaceStart, int replaceEnd, bool bracketed) {
    final p = prefix.toLowerCase();
    final scored = <(int, CompletionItem)>[];
    final seen = <String>{};
    for (final item in items) {
      final key = '${item.kind.index}:${item.label.toLowerCase()}';
      if (!seen.add(key)) continue;
      final label = item.label.toLowerCase();
      // Match the full label or its last part (schema.name -> name).
      final last = label.contains('.') ? label.split('.').last : label;
      int score;
      if (p.isEmpty || label.startsWith(p) || last.startsWith(p)) {
        score = item.sortRank;
      } else if (p.length >= 2 && label.contains(p)) {
        score = item.sortRank + 1000;
      } else {
        continue;
      }
      var insert = item.insertText;
      if (bracketed && !insert.startsWith('[') && !insert.startsWith('@')) {
        insert = '[${_unquoted(item.insertText).replaceAll(']', ']]')}]';
      }
      scored.add((
        score,
        insert == item.insertText
            ? item
            : CompletionItem(
                label: item.label,
                kind: item.kind,
                insertText: insert,
                detail: item.detail,
                sortRank: item.sortRank),
      ));
    }
    scored.sort((a, b) {
      final c = a.$1.compareTo(b.$1);
      if (c != 0) return c;
      return a.$2.label.toLowerCase().compareTo(b.$2.label.toLowerCase());
    });
    return CompletionResult(
      replaceStart: replaceStart,
      replaceEnd: replaceEnd,
      items: [for (final s in scored.take(300)) s.$2],
      pendingDatabase: _pendingDatabase,
    );
  }

  static String _unquoted(String s) =>
      s.startsWith('[') && s.endsWith(']') ? s.substring(1, s.length - 1) : s;

  static bool _eq(String a, String b) => a.toLowerCase() == b.toLowerCase();
}

final _plainIdentifier = RegExp(r'^[A-Za-z_#@][A-Za-z0-9_@$#]*$');

/// Bracket-quotes [name] when it is not a valid regular identifier or is a
/// reserved keyword.
String _quote(String name) {
  if (_plainIdentifier.hasMatch(name) &&
      !tsqlReservedKeywords.contains(name.toUpperCase())) {
    return name;
  }
  return '[${name.replaceAll(']', ']]')}]';
}
