/// One batch to send to the server after SQLCMD preprocessing.
class SqlcmdBatch {
  const SqlcmdBatch(this.text, {required this.startLine, this.repeat = 1});

  /// Batch text with `$(var)` substituted. SQLCMD command lines are
  /// replaced by empty lines so server line numbers still map to the
  /// editor (line `startLine + n - 1` for server line `n`).
  final String text;

  /// 0-based editor line where the batch starts.
  final int startLine;
  final int repeat;

  @override
  String toString() => 'SqlcmdBatch(line $startLine x$repeat: $text)';
}

enum SqlcmdErrorAction { ignore, exit }

class SqlcmdProblem {
  const SqlcmdProblem(this.line, this.message);

  /// 0-based editor line.
  final int line;
  final String message;

  @override
  String toString() => 'Line ${line + 1}: $message';
}

class SqlcmdScript {
  const SqlcmdScript({
    required this.batches,
    required this.problems,
    required this.onError,
    required this.variables,
  });

  final List<SqlcmdBatch> batches;

  /// Syntax errors, undefined variables, unsupported commands. When not
  /// empty, nothing should be executed.
  final List<SqlcmdProblem> problems;

  /// `:on error exit|ignore` in effect (last one wins).
  final SqlcmdErrorAction onError;

  /// Variables after all `:setvar` commands.
  final Map<String, String> variables;
}

/// Preprocesses a script in SQLCMD mode.
///
/// Supports `:setvar NAME "value"`, `$(NAME)` substitution (case
/// insensitive), `:on error exit|ignore`, `:r <file>` (via [readFile]),
/// `:exit`/`:quit` (stop), `:reset`, `GO [count]`, and treats `:out`,
/// `:error`, `:perftrace`, `:serverlist`, `:listvar`, `:connect` and `!!`
/// as unsupported (reported in [SqlcmdScript.problems]).
///
/// Lines pulled in by `:r` are attributed to the `:r` line, so server line
/// numbers after an include no longer map one-to-one to the editor.
SqlcmdScript preprocessSqlcmd(
  String script, {
  Map<String, String> variables = const {},
  String Function(String path)? readFile,
}) {
  final vars = <String, MapEntry<String, String>>{
    for (final e in variables.entries)
      e.key.toUpperCase(): MapEntry(e.key, e.value),
  };
  final problems = <SqlcmdProblem>[];
  final batches = <SqlcmdBatch>[];
  var onError = SqlcmdErrorAction.ignore;

  // Pending lines: (text, editor line).
  final work = <(String, int)>[];
  final source = script.split('\n');
  for (var i = source.length - 1; i >= 0; i--) {
    work.add((_stripCr(source[i]), i));
  }

  final current = <String>[];
  var batchStart = 0;
  var atBatchStart = true;
  final lexer = _LexState();
  var includeDepth = 0;
  final includeEnds = <int>[]; // work.length at which each include ends

  void endBatch({int repeat = 1}) {
    final text = current.join('\n');
    if (text.trim().isNotEmpty) {
      batches.add(SqlcmdBatch(text, startLine: batchStart, repeat: repeat));
    }
    current.clear();
    atBatchStart = true;
  }

  String substitute(String line, int lineNo, {bool report = true}) {
    return line.replaceAllMapped(RegExp(r'\$\(([A-Za-z_][\w]*)\)'), (m) {
      final v = vars[m[1]!.toUpperCase()];
      if (v == null) {
        if (report) {
          problems.add(SqlcmdProblem(
              lineNo, "'${m[1]}' scripting variable not defined."));
        }
        return m[0]!;
      }
      return v.value;
    });
  }

  var stopped = false;
  while (work.isNotEmpty && !stopped) {
    while (includeEnds.isNotEmpty && work.length <= includeEnds.last) {
      includeEnds.removeLast();
      includeDepth--;
    }
    final (raw, lineNo) = work.removeLast();
    if (atBatchStart) {
      batchStart = lineNo;
    }

    if (lexer.isNormal) {
      final trimmed = raw.trimLeft();
      // GO [count]
      final go = RegExp(r'^go(?:\s+(\S+))?\s*(?:--.*)?$', caseSensitive: false)
          .firstMatch(substitute(trimmed, lineNo, report: false).trimRight());
      if (go != null) {
        var repeat = 1;
        final countText = go[1];
        if (countText != null) {
          final count = int.tryParse(countText);
          if (count == null || count < 1) {
            problems
                .add(SqlcmdProblem(lineNo, 'Invalid GO count "$countText".'));
          } else {
            repeat = count;
          }
        }
        endBatch(repeat: repeat);
        batchStart = lineNo + 1;
        continue;
      }

      if (trimmed.startsWith('!!')) {
        problems.add(SqlcmdProblem(
            lineNo, 'Operating system commands (!!) are not supported.'));
        _keepBlank(current, atBatchStart);
        atBatchStart = false;
        continue;
      }

      final command =
          RegExp(r'^:([A-Za-z]+)\b\s*(.*)$').firstMatch(trimmed.trimRight());
      if (command != null) {
        final name = command[1]!.toLowerCase();
        final args = substitute(command[2]!, lineNo).trim();
        switch (name) {
          case 'setvar':
            final m =
                RegExp(r'^([A-Za-z_][\w]*)(?:\s+(.*))?$').firstMatch(args);
            if (m == null) {
              problems.add(SqlcmdProblem(lineNo, 'Invalid :setvar syntax.'));
            } else if (m[2] == null || m[2]!.trim().isEmpty) {
              vars.remove(m[1]!.toUpperCase());
            } else {
              final value = _unquote(m[2]!.trim());
              if (value == null) {
                problems
                    .add(SqlcmdProblem(lineNo, 'Unterminated quoted value.'));
              } else {
                vars[m[1]!.toUpperCase()] = MapEntry(m[1]!, value);
              }
            }
          case 'on':
            final m = RegExp(r'^error\s+(exit|ignore)$', caseSensitive: false)
                .firstMatch(args);
            if (m == null) {
              problems.add(SqlcmdProblem(
                  lineNo, 'Expected ":on error exit" or ":on error ignore".'));
            } else {
              onError = m[1]!.toLowerCase() == 'exit'
                  ? SqlcmdErrorAction.exit
                  : SqlcmdErrorAction.ignore;
            }
          case 'r':
            final path = _unquote(args);
            if (path == null || path.isEmpty) {
              problems.add(SqlcmdProblem(lineNo, ':r needs a file name.'));
            } else if (readFile == null) {
              problems.add(SqlcmdProblem(
                  lineNo, ':r is not available (no file access).'));
            } else if (includeDepth >= 16) {
              problems.add(SqlcmdProblem(lineNo, ':r nested too deeply.'));
            } else {
              try {
                final content = readFile(path).split('\n');
                includeEnds.add(work.length);
                includeDepth++;
                for (var i = content.length - 1; i >= 0; i--) {
                  work.add((_stripCr(content[i]), lineNo));
                }
              } catch (e) {
                problems.add(SqlcmdProblem(lineNo, 'Cannot read "$path": $e'));
              }
            }
          case 'exit' || 'quit':
            if (args.isNotEmpty && args != '()') {
              problems
                  .add(SqlcmdProblem(lineNo, ':exit(query) is not supported.'));
            }
            stopped = true;
          case 'reset':
            current.clear();
            atBatchStart = true;
            continue;
          case 'connect' ||
                'out' ||
                'error' ||
                'perftrace' ||
                'serverlist' ||
                'listvar' ||
                'ed' ||
                'help' ||
                'xml':
            problems.add(SqlcmdProblem(
                lineNo, 'The SQLCMD command ":$name" is not supported.'));
          default:
            problems
                .add(SqlcmdProblem(lineNo, 'Unknown SQLCMD command ":$name".'));
        }
        // The included text takes the place of an :r line.
        if (!stopped && name != 'r') {
          _keepBlank(current, atBatchStart);
          atBatchStart = false;
        }
        continue;
      }
    }

    final line = substitute(raw, lineNo);
    current.add(line);
    atBatchStart = false;
    lexer.scan(line);
  }
  endBatch();

  return SqlcmdScript(
    batches: batches,
    problems: problems,
    onError: onError,
    variables: {for (final v in vars.values) v.key: v.value},
  );
}

/// Keeps a command line as an empty line so line numbers stay aligned.
void _keepBlank(List<String> current, bool atBatchStart) => current.add('');

String _stripCr(String s) =>
    s.endsWith('\r') ? s.substring(0, s.length - 1) : s;

/// `"a ""b"""` -> `a "b"`; bare words are returned as-is.
String? _unquote(String s) {
  if (!s.startsWith('"')) return s;
  final b = StringBuffer();
  for (var i = 1; i < s.length; i++) {
    final c = s[i];
    if (c == '"') {
      if (i + 1 < s.length && s[i + 1] == '"') {
        b.write('"');
        i++;
        continue;
      }
      return b.toString();
    }
    b.write(c);
  }
  return null;
}

/// Tracks strings, bracket identifiers and block comments across lines.
class _LexState {
  int blockComment = 0;
  bool inString = false;
  bool inBracket = false;

  bool get isNormal => blockComment == 0 && !inString && !inBracket;

  void scan(String line) {
    for (var i = 0; i < line.length; i++) {
      final c = line[i];
      final next = i + 1 < line.length ? line[i + 1] : '';
      if (blockComment > 0) {
        if (c == '*' && next == '/') {
          blockComment--;
          i++;
        } else if (c == '/' && next == '*') {
          blockComment++;
          i++;
        }
      } else if (inString) {
        if (c == "'") {
          if (next == "'") {
            i++;
          } else {
            inString = false;
          }
        }
      } else if (inBracket) {
        if (c == ']') {
          if (next == ']') {
            i++;
          } else {
            inBracket = false;
          }
        }
      } else if (c == '-' && next == '-') {
        return;
      } else if (c == '/' && next == '*') {
        blockComment++;
        i++;
      } else if (c == "'") {
        inString = true;
      } else if (c == '[') {
        inBracket = true;
      }
    }
  }
}
