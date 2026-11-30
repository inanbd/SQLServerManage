import 'keywords.dart';
import 'lexer.dart';

/// Options for [formatTsql].
class TsqlFormatOptions {
  const TsqlFormatOptions({
    this.indent = '    ',
    this.uppercaseKeywords = true,
    this.commaFirst = false,
  });

  final String indent;

  /// Upper-case reserved keywords and built-in function names. Contextual
  /// keywords and data types keep their case: they can be identifiers,
  /// which are case-sensitive under case-sensitive collations.
  final bool uppercaseKeywords;

  /// Put commas at the start of list lines instead of the end.
  final bool commaFirst;
}

/// Reformats [sql]: clause-per-line layout, indentation and keyword case.
///
/// Only whitespace and keyword case change: comments, strings, identifiers
/// and token order are preserved, so the script means exactly the same.
/// (The result is re-tokenized and compared; if anything other than
/// whitespace and keyword case differs, [sql] is returned unchanged.)
String formatTsql(String sql,
    {TsqlFormatOptions options = const TsqlFormatOptions()}) {
  final formatted = _Formatter(sql, options).run();
  return _sameTokens(sql, formatted) ? formatted : sql;
}

const _statementStarts = {
  'SELECT',
  'INSERT',
  'UPDATE',
  'DELETE',
  'MERGE',
  'DECLARE',
  'SET',
  'IF',
  'ELSE',
  'WHILE',
  'BEGIN',
  'END',
  'EXEC',
  'EXECUTE',
  'PRINT',
  'RETURN',
  'USE',
  'CREATE',
  'ALTER',
  'DROP',
  'TRUNCATE',
  'WITH',
  'THROW',
  'RAISERROR',
  'GRANT',
  'DENY',
  'REVOKE',
  'BACKUP',
  'RESTORE',
  'DBCC',
  'COMMIT',
  'ROLLBACK',
  'SAVE',
  'OPEN',
  'CLOSE',
  'FETCH',
  'DEALLOCATE',
  'WAITFOR',
  'BREAK',
  'CONTINUE',
  'GOTO',
  'KILL',
  'GO',
};

const _clauseStarts = {
  'FROM',
  'WHERE',
  'GROUP',
  'HAVING',
  'ORDER',
  'UNION',
  'EXCEPT',
  'INTERSECT',
  'VALUES',
  'OUTPUT',
  'OPTION',
  'INTO',
  'OFFSET',
  'FETCH',
  'INNER',
  'LEFT',
  'RIGHT',
  'FULL',
  'CROSS',
  'OUTER',
  'JOIN',
  'SET',
};

const _sessionOptions = {
  'NOCOUNT',
  'XACT_ABORT',
  'ANSI_NULLS',
  'ANSI_PADDING',
  'ANSI_WARNINGS',
  'ARITHABORT',
  'QUOTED_IDENTIFIER',
  'CONCAT_NULL_YIELDS_NULL',
  'IMPLICIT_TRANSACTIONS',
  'SHOWPLAN_XML',
  'SHOWPLAN_ALL',
  'SHOWPLAN_TEXT',
  'NUMERIC_ROUNDABORT',
  'ANSI_NULL_DFLT_ON',
  'FMTONLY',
  'PARSEONLY',
  'NOEXEC',
  'FORCEPLAN',
  'IO',
  'TIME',
  'XML',
  'PROFILE',
};

const _joinPrefixes = {'INNER', 'LEFT', 'RIGHT', 'FULL', 'CROSS', 'OUTER'};

class _Level {
  _Level(this.indent, {required this.subquery});
  final int indent;
  final bool subquery;

  /// Current clause at this level: SELECT, FROM, JOIN, WHERE, ON, ...
  String clause = '';

  /// Statement being formatted at this level (UPDATE makes SET a clause).
  String statement = '';
  bool betweenPending = false;
}

class _Formatter {
  _Formatter(this.source, this.options) : tokens = tokenizeTsql(source);

  final String source;
  final TsqlFormatOptions options;
  final List<TsqlToken> tokens;

  final _out = StringBuffer();
  final _levels = <_Level>[_Level(0, subquery: true)];
  int _block = 0; // BEGIN/END nesting
  int _case = 0; // CASE nesting
  String _lastText = '';
  TsqlToken? _last;
  bool _atLineStart = true;
  bool _forceNewline = false;

  _Level get _top => _levels.last;
  bool get _clauseLevel => _top.subquery && _case == 0;
  int get _stmtIndent => _top.indent + _block;

  String run() {
    final sig = <(TsqlToken, int)>[]; // token, newlines before it
    var newlines = 0;
    for (final t in tokens) {
      if (t.kind == TsqlTokenKind.whitespace) {
        newlines += '\n'.allMatches(t.text).length;
      } else {
        sig.add((t, newlines));
        newlines = 0;
      }
    }

    for (var i = 0; i < sig.length; i++) {
      final (t, nlBefore) = sig[i];
      final next = i + 1 < sig.length ? sig[i + 1].$1 : null;
      final next2 = i + 2 < sig.length ? sig[i + 2].$1 : null;
      _emit(t, nlBefore, next, next2);
      _history.add(t);
    }
    return _out.toString().trimRight();
  }

  String _caseOf(TsqlToken t, TsqlToken? next) {
    if (!options.uppercaseKeywords) return t.text;
    final prevIsDot = _lastText == '.';
    final prevUpper = _last?.upper ?? '';
    if (t.kind == TsqlTokenKind.keyword &&
        tsqlReservedKeywords.contains(t.upper)) {
      return t.upper;
    }
    // Contextual keywords in positions where they cannot be identifiers.
    if (t.kind == TsqlTokenKind.keyword && !prevIsDot) {
      final u = t.upper;
      final unambiguous = ((u == 'TRY' || u == 'CATCH') &&
              (prevUpper == 'BEGIN' || prevUpper == 'END')) ||
          (u == 'APPLY' && (prevUpper == 'CROSS' || prevUpper == 'OUTER')) ||
          ((prevUpper == 'SET' || prevUpper == ',') &&
              _sessionOptions.contains(u) &&
              (next?.upper == 'ON' ||
                  next?.upper == 'OFF' ||
                  next?.upper == ','));
      if (unambiguous) return u;
    }
    if (t.kind == TsqlTokenKind.function && !prevIsDot) return t.upper;
    return t.text;
  }

  void _newline(int indent, {bool blank = false}) {
    if (_out.isEmpty) return;
    final current = _out.toString();
    // Avoid trailing spaces.
    if (current.endsWith(' ')) {
      final trimmed = current.trimRight();
      _out
        ..clear()
        ..write(trimmed);
    }
    _out.write(blank ? '\n\n' : '\n');
    _out.write(options.indent * (indent < 0 ? 0 : indent));
    _atLineStart = true;
    _forceNewline = false;
  }

  void _write(String text, {required bool space}) {
    if (!_atLineStart && space) {
      _out.write(' ');
    } else if (!_atLineStart && !space && _wouldMerge(_lastText, text)) {
      _out.write(' ');
    }
    _out.write(text);
    _lastText = text;
    _atLineStart = false;
  }

  void _emit(TsqlToken t, int nlBefore, TsqlToken? next, TsqlToken? next2) {
    final upper = t.upper;
    final kind = t.kind;
    final isKw = kind == TsqlTokenKind.keyword;
    final prev = _last;
    final prevUpper = prev?.upper ?? '';
    final blank = nlBefore >= 2;

    // Comments keep their own line placement.
    if (kind == TsqlTokenKind.lineComment ||
        kind == TsqlTokenKind.blockComment) {
      if (_forceNewline || (nlBefore > 0 && _out.isNotEmpty)) {
        _newline(_stmtIndent + (_clauseLevel ? 0 : 1), blank: blank);
      }
      _write(t.text, space: true);
      _last = t;
      if (kind == TsqlTokenKind.lineComment) _forceNewline = true;
      return;
    }

    // GO on its own line, followed by a blank line.
    if (upper == 'GO' && nlBefore > 0 || (upper == 'GO' && _out.isEmpty)) {
      _levels
        ..clear()
        ..add(_Level(0, subquery: true));
      _block = 0;
      _case = 0;
      _newline(0, blank: _out.isNotEmpty);
      _write(t.text.toUpperCase(), space: false);
      _last = t;
      _forceNewline = true;
      return;
    }

    var breakIndent = -1; // >= 0: newline at this indent before the token
    var space = true;

    // Closing parenthesis: leave the level; subqueries close on their own
    // line at the outer indent.
    if (upper == ')' && _levels.length > 1) {
      final closed = _levels.removeLast();
      if (closed.subquery) breakIndent = _stmtIndent;
    }

    if (_forceNewline) breakIndent = _stmtIndent;

    if (kind == TsqlTokenKind.punctuation) {
      space = false;
    }

    // Statement and clause layout (only outside CASE and expression parens).
    if (isKw && _clauseLevel) {
      final level = _top;
      final atStatementStart = prev == null ||
          prevUpper == ';' ||
          _forceNewline ||
          prevUpper == 'GO';
      var isStatement = _statementStarts.contains(upper);
      if (upper == 'SELECT' &&
          ({'UNION', 'ALL', 'EXCEPT', 'INTERSECT', '('}.contains(prevUpper))) {
        isStatement = prevUpper != '(';
      }
      if (upper == 'SET' && level.statement == 'UPDATE') isStatement = false;
      if (upper == 'UPDATE' && prevUpper == 'FOR') isStatement = false;
      if (upper == 'WITH' && !atStatementStart) isStatement = false;
      if (upper == 'FETCH' && level.clause == 'OFFSET') isStatement = false;
      if (upper == 'ELSE' || upper == 'END') isStatement = _case == 0;
      if (upper == 'BEGIN' &&
          {'TRAN', 'TRANSACTION', 'DISTRIBUTED'}.contains(next?.upper)) {
        isStatement = true;
      }
      if ({'TRY', 'CATCH', 'TRAN', 'TRANSACTION'}.contains(upper)) {
        isStatement = false;
      }

      if (isStatement) {
        if (upper == 'END') {
          _block = _block > 0 ? _block - 1 : 0;
        }
        breakIndent = _stmtIndent;
        level.statement = upper;
        level.clause = upper;
      } else if (_clauseStarts.contains(upper)) {
        var clause = upper;
        var doBreak = true;
        if (_joinPrefixes.contains(prevUpper) &&
            (upper == 'JOIN' || upper == 'OUTER' || upper == 'APPLY')) {
          doBreak = false;
        }
        if (upper == 'INTO' && {'INSERT', 'MERGE'}.contains(prevUpper)) {
          doBreak = false;
        }
        if (upper == 'SET' && level.statement != 'UPDATE') doBreak = false;
        if (upper == 'OUTER' &&
            prevUpper != 'CROSS' &&
            !{'APPLY'}.contains(next?.upper)) {
          doBreak = !_joinPrefixes.contains(prevUpper);
        }
        if (_joinPrefixes.contains(upper) || upper == 'JOIN') clause = 'JOIN';
        if (doBreak) breakIndent = _stmtIndent;
        level.clause = clause;
        level.betweenPending = false;
      } else if (upper == 'ON' && level.clause == 'JOIN') {
        breakIndent = _stmtIndent + 1;
        level.clause = 'ON';
      } else if (upper == 'BETWEEN') {
        level.betweenPending = true;
      } else if ((upper == 'AND' || upper == 'OR') &&
          {'WHERE', 'ON', 'HAVING'}.contains(level.clause)) {
        if (upper == 'AND' && level.betweenPending) {
          level.betweenPending = false;
        } else {
          breakIndent = _stmtIndent + 1;
        }
      }
    }

    // CASE ... END
    if (isKw && upper == 'CASE') _case++;
    if (isKw && upper == 'END' && _case > 0) _case--;

    // Spacing around punctuation and operators.
    if (kind == TsqlTokenKind.punctuation) {
      if (upper == '(') {
        // Function call or type size: no space; otherwise a space.
        space = !(prev != null &&
            (prev.kind == TsqlTokenKind.identifier ||
                prev.kind == TsqlTokenKind.quotedIdentifier ||
                prev.kind == TsqlTokenKind.function ||
                prev.kind == TsqlTokenKind.dataType ||
                (prev.kind == TsqlTokenKind.keyword &&
                    tsqlFunctions.contains(prevUpper))));
        if (prev != null && prevUpper == '(') space = false;
      }
    } else if (prevUpper == '(' || prevUpper == '.' || prevUpper == '::') {
      space = false;
    } else if (kind == TsqlTokenKind.operator && upper == '::') {
      space = false;
    } else if (prev != null &&
        prev.kind == TsqlTokenKind.operator &&
        (prevUpper == '-' || prevUpper == '+' || prevUpper == '~') &&
        _isUnaryContext()) {
      space = false;
    }

    if (breakIndent >= 0 && _out.isNotEmpty) {
      _newline(breakIndent, blank: blank);
    }

    // Comma-first lists.
    final listComma = upper == ',' &&
        _clauseLevel &&
        {'SELECT', 'GROUP', 'ORDER', 'SET', 'VALUES', 'OUTPUT'}
            .contains(_top.clause);
    if (listComma && options.commaFirst) {
      _newline(_stmtIndent + 1);
      _write(',', space: false);
      _last = t;
      return;
    }

    _write(_caseOf(t, next), space: space);
    _last = t;

    // After-token effects.
    if (listComma && !options.commaFirst) {
      _newline(_stmtIndent + 1);
    } else if (upper == ';') {
      _forceNewline = true;
      _top.statement = '';
      _top.clause = '';
    } else if (upper == '(') {
      final subquery = next != null &&
          (next.upper == 'SELECT' ||
              (next.upper == 'WITH' &&
                  next2?.kind != TsqlTokenKind.punctuation));
      _levels.add(_Level(_top.indent + (subquery ? 1 : 0), subquery: subquery));
      if (subquery) _newline(_stmtIndent);
    } else if (isKw &&
        _clauseLevel &&
        upper == 'BEGIN' &&
        !{'TRAN', 'TRANSACTION', 'DISTRIBUTED'}.contains(next?.upper)) {
      if (next?.upper != 'TRY' && next?.upper != 'CATCH') {
        _block++;
        _forceNewline = true;
      }
    } else if (isKw &&
        (upper == 'TRY' || upper == 'CATCH') &&
        prevUpper == 'BEGIN') {
      _block++;
      _forceNewline = true;
    }
  }

  bool _isUnaryContext() {
    // The operator before the current token was unary if the token before
    // it was an operator, keyword, '(' or ',' (or nothing).
    final idx = _history.length - 2;
    if (idx < 0) return true;
    final before = _history[idx];
    return before.kind == TsqlTokenKind.operator ||
        (before.kind == TsqlTokenKind.keyword &&
            !{'END'}.contains(before.upper)) ||
        before.upper == '(' ||
        before.upper == ',';
  }

  final _history = <TsqlToken>[];

  /// Whether writing [b] right after [a] without a space would lex
  /// differently (e.g. `-` followed by `-1` becoming a comment).
  bool _wouldMerge(String a, String b) {
    if (a.isEmpty || b.isEmpty) return false;
    final joined = tokenizeTsql(a + b);
    return joined.length != 2 || joined[0].text != a || joined[1].text != b;
  }
}

/// True when [a] and [b] have the same non-whitespace tokens, ignoring the
/// case of keywords and functions.
bool _sameTokens(String a, String b) {
  final ta = tokenizeTsql(a).where((t) => t.kind != TsqlTokenKind.whitespace);
  final tb = tokenizeTsql(b).where((t) => t.kind != TsqlTokenKind.whitespace);
  final la = ta.toList(), lb = tb.toList();
  if (la.length != lb.length) return false;
  for (var i = 0; i < la.length; i++) {
    final x = la[i], y = lb[i];
    if (x.text == y.text) continue;
    final caseOnly = x.upper == y.upper &&
        (x.kind == TsqlTokenKind.keyword || x.kind == TsqlTokenKind.function);
    if (!caseOnly) return false;
  }
  return true;
}
