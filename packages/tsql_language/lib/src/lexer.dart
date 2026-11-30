import 'keywords.dart';

enum TsqlTokenKind {
  whitespace,
  lineComment,
  blockComment,

  /// `'...'` or `N'...'`.
  string,

  /// `[...]` or `"..."`.
  quotedIdentifier,
  identifier,
  keyword,

  /// Built-in function name followed by `(`.
  function,
  dataType,

  /// `@name`.
  variable,

  /// `@@name`.
  systemVariable,

  /// Integer, decimal, float (`1e5`) or binary (`0x1F`) literal.
  number,
  operator,

  /// `,` `;` `(` `)` `.`
  punctuation,
  unknown;

  bool get isTrivia =>
      this == whitespace || this == lineComment || this == blockComment;
}

class TsqlToken {
  const TsqlToken(this.kind, this.start, this.end, this.source);

  final TsqlTokenKind kind;

  /// Offsets into [source]: `[start, end)`.
  final int start;
  final int end;
  final String source;

  String get text => source.substring(start, end);
  int get length => end - start;

  /// Upper-cased text for keyword comparisons.
  String get upper => text.toUpperCase();

  /// Identifier value without brackets/quotes (`[a]]b]` -> `a]b`).
  String get identifierValue {
    final t = text;
    if (kind != TsqlTokenKind.quotedIdentifier || t.length < 2) return t;
    final close = t[0] == '[' ? ']' : '"';
    final inner =
        t.endsWith(close) ? t.substring(1, t.length - 1) : t.substring(1);
    return inner.replaceAll('$close$close', close);
  }

  /// Whether the token is a word (identifier, keyword, function or type).
  bool get isWord =>
      kind == TsqlTokenKind.identifier ||
      kind == TsqlTokenKind.keyword ||
      kind == TsqlTokenKind.function ||
      kind == TsqlTokenKind.dataType;

  bool isKeyword(String upperWord) =>
      (kind == TsqlTokenKind.keyword ||
          kind == TsqlTokenKind.function ||
          kind == TsqlTokenKind.dataType) &&
      upper == upperWord;

  @override
  String toString() => '$kind(${text.replaceAll('\n', r'\n')})';
}

/// Splits [source] into tokens covering every character exactly once
/// (concatenating the token texts gives back [source]). Unterminated
/// strings and comments extend to the end of the input.
List<TsqlToken> tokenizeTsql(String source) {
  final tokens = <TsqlToken>[];
  final n = source.length;
  var i = 0;

  int cu(int at) => at < n ? source.codeUnitAt(at) : -1;
  bool isDigit(int c) => c >= 0x30 && c <= 0x39;
  bool isIdentStart(int c) =>
      (c >= 0x41 && c <= 0x5A) ||
      (c >= 0x61 && c <= 0x7A) ||
      c == 0x5F ||
      c == 0x23 || // #
      c > 0x7F;
  bool isIdentPart(int c) =>
      isIdentStart(c) || isDigit(c) || c == 0x40 || c == 0x24; // @ $

  void add(TsqlTokenKind kind, int start) =>
      tokens.add(TsqlToken(kind, start, i, source));

  while (i < n) {
    final start = i;
    final c = cu(i);

    // Whitespace
    if (c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x0C) {
      while (i < n) {
        final d = cu(i);
        if (d != 0x20 && d != 0x09 && d != 0x0A && d != 0x0D && d != 0x0C) {
          break;
        }
        i++;
      }
      add(TsqlTokenKind.whitespace, start);
      continue;
    }

    // -- line comment
    if (c == 0x2D && cu(i + 1) == 0x2D) {
      while (i < n && cu(i) != 0x0A) {
        i++;
      }
      add(TsqlTokenKind.lineComment, start);
      continue;
    }

    // /* block comment */ (nests in T-SQL)
    if (c == 0x2F && cu(i + 1) == 0x2A) {
      var depth = 0;
      while (i < n) {
        if (cu(i) == 0x2F && cu(i + 1) == 0x2A) {
          depth++;
          i += 2;
        } else if (cu(i) == 0x2A && cu(i + 1) == 0x2F) {
          depth--;
          i += 2;
          if (depth == 0) break;
        } else {
          i++;
        }
      }
      add(TsqlTokenKind.blockComment, start);
      continue;
    }

    // N'...' and '...'
    if (c == 0x27 || ((c == 0x4E || c == 0x6E) && cu(i + 1) == 0x27)) {
      i += c == 0x27 ? 1 : 2;
      while (i < n) {
        if (cu(i) == 0x27) {
          if (cu(i + 1) == 0x27) {
            i += 2;
            continue;
          }
          i++;
          break;
        }
        i++;
      }
      add(TsqlTokenKind.string, start);
      continue;
    }

    // [quoted] and "quoted" identifiers
    if (c == 0x5B || c == 0x22) {
      final close = c == 0x5B ? 0x5D : 0x22;
      i++;
      while (i < n) {
        if (cu(i) == close) {
          if (cu(i + 1) == close) {
            i += 2;
            continue;
          }
          i++;
          break;
        }
        i++;
      }
      add(TsqlTokenKind.quotedIdentifier, start);
      continue;
    }

    // Variables
    if (c == 0x40) {
      final system = cu(i + 1) == 0x40;
      i += system ? 2 : 1;
      while (i < n && isIdentPart(cu(i))) {
        i++;
      }
      add(system ? TsqlTokenKind.systemVariable : TsqlTokenKind.variable,
          start);
      continue;
    }

    // Numbers: 0x.., 123, 1.5, .5, 1e-3
    if (isDigit(c) || (c == 0x2E && isDigit(cu(i + 1)))) {
      if (c == 0x30 && (cu(i + 1) == 0x78 || cu(i + 1) == 0x58)) {
        i += 2;
        while (i < n) {
          final d = cu(i);
          final hex = isDigit(d) ||
              (d >= 0x41 && d <= 0x46) ||
              (d >= 0x61 && d <= 0x66);
          if (!hex) break;
          i++;
        }
      } else {
        while (isDigit(cu(i))) {
          i++;
        }
        if (cu(i) == 0x2E) {
          i++;
          while (isDigit(cu(i))) {
            i++;
          }
        }
        if ((cu(i) == 0x65 || cu(i) == 0x45) &&
            (isDigit(cu(i + 1)) ||
                ((cu(i + 1) == 0x2B || cu(i + 1) == 0x2D) &&
                    isDigit(cu(i + 2))))) {
          i += 2;
          while (isDigit(cu(i))) {
            i++;
          }
        }
      }
      add(TsqlTokenKind.number, start);
      continue;
    }

    // Words
    if (isIdentStart(c)) {
      while (i < n && isIdentPart(cu(i))) {
        i++;
      }
      final word = source.substring(start, i).toUpperCase();
      var kind = TsqlTokenKind.identifier;
      if (tsqlFunctions.contains(word) && _nextNonSpaceIs(source, i, 0x28)) {
        kind = TsqlTokenKind.function;
      } else if (tsqlDataTypes.contains(word) && !tsqlKeywords.contains(word)) {
        kind = TsqlTokenKind.dataType;
      } else if (tsqlKeywords.contains(word)) {
        kind = TsqlTokenKind.keyword;
      }
      add(kind, start);
      continue;
    }

    // Punctuation
    if (c == 0x2C || c == 0x3B || c == 0x28 || c == 0x29 || c == 0x2E) {
      i++;
      add(TsqlTokenKind.punctuation, start);
      continue;
    }

    // Operators (longest match)
    const two = {
      '<=',
      '>=',
      '<>',
      '!=',
      '!<',
      '!>',
      '+=',
      '-=',
      '*=',
      '/=',
      '%=',
      '&=',
      '|=',
      '^=',
      '::'
    };
    if (i + 1 < n && two.contains(source.substring(i, i + 2))) {
      i += 2;
      add(TsqlTokenKind.operator, start);
      continue;
    }
    if ('+-*/%=<>!&|^~:'.codeUnits.contains(c)) {
      i++;
      add(TsqlTokenKind.operator, start);
      continue;
    }

    i++;
    add(TsqlTokenKind.unknown, start);
  }
  return tokens;
}

bool _nextNonSpaceIs(String s, int from, int codeUnit) {
  for (var i = from; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    if (c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D) continue;
    return c == codeUnit;
  }
  return false;
}
