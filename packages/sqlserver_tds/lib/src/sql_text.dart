/// Helpers for building T-SQL text safely on the client.
library;

/// Quotes an identifier like `QUOTENAME()`: `my]table` → `[my]]table]`.
String quoteIdentifier(String name) => '[${name.replaceAll(']', ']]')}]';

/// Quotes a Unicode string literal: `O'Brien` → `N'O''Brien'`.
String quoteString(String value) => "N'${value.replaceAll("'", "''")}'";

/// Splits a script into batches on `GO` separator lines, the way SSMS and
/// sqlcmd do. `GO n` repeats the batch n times.
///
/// `GO` is only recognised on a line of its own (optionally followed by a
/// count and/or a `--` comment) and not inside block comments or string
/// literals.
List<SqlBatch> splitBatches(String script) {
  final batches = <SqlBatch>[];
  final current = StringBuffer();
  var batchStartLine = 0;
  // Keep leading blank lines so server line numbers stay correct.
  var atBatchStart = true;
  var inBlockComment = 0;
  var inString = false;
  var inBracket = false;
  final lines = script.split('\n');
  final goPattern =
      RegExp(r'^\s*go(?:\s+(\d+))?\s*(?:--.*)?$', caseSensitive: false);

  for (var lineNo = 0; lineNo < lines.length; lineNo++) {
    final rawLine = lines[lineNo];
    final line = rawLine.endsWith('\r')
        ? rawLine.substring(0, rawLine.length - 1)
        : rawLine;
    final match = (inBlockComment == 0 && !inString && !inBracket)
        ? goPattern.firstMatch(line)
        : null;
    if (match != null) {
      final text = current.toString();
      final count = int.tryParse(match.group(1) ?? '') ?? 1;
      if (text.trim().isNotEmpty) {
        batches.add(SqlBatch(text, startLine: batchStartLine, repeat: count));
      }
      current.clear();
      batchStartLine = lineNo + 1;
      atBatchStart = true;
      continue;
    }
    if (!atBatchStart) current.write('\n');
    atBatchStart = false;
    current.write(line);

    // Track lexical state across lines.
    for (var i = 0; i < line.length; i++) {
      final c = line[i];
      final next = i + 1 < line.length ? line[i + 1] : '';
      if (inBlockComment > 0) {
        if (c == '*' && next == '/') {
          inBlockComment--;
          i++;
        } else if (c == '/' && next == '*') {
          inBlockComment++;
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
        break; // rest of line is a comment
      } else if (c == '/' && next == '*') {
        inBlockComment++;
        i++;
      } else if (c == "'") {
        inString = true;
      } else if (c == '[') {
        inBracket = true;
      }
    }
  }
  final tail = current.toString();
  if (tail.trim().isNotEmpty) {
    batches.add(SqlBatch(tail, startLine: batchStartLine));
  }
  return batches;
}

/// One batch of a script, with the 0-based line it starts on so that
/// server line numbers can be mapped back to the editor.
class SqlBatch {
  const SqlBatch(this.text, {this.startLine = 0, this.repeat = 1});

  final String text;
  final int startLine;
  final int repeat;

  @override
  String toString() => text;
}
