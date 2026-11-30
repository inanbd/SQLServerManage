/// Result of a text transformation with the new selection.
class TextEdit {
  const TextEdit(this.text, this.selectionStart, this.selectionEnd);

  final String text;
  final int selectionStart;
  final int selectionEnd;

  @override
  String toString() => 'TextEdit($selectionStart..$selectionEnd, $text)';
}

/// Comments (`--`) or uncomments the lines touched by the selection,
/// like SSMS's Ctrl+K,C / Ctrl+K,U. When every non-blank line is already
/// commented the lines are uncommented, otherwise they are commented.
/// Pass [comment] to force a direction.
///
/// `--` is inserted at the smallest indentation of the selected lines, so
/// the block keeps its shape. The new selection covers the affected lines.
TextEdit toggleLineComment(String text, int selectionStart, int selectionEnd,
    {bool? comment}) {
  var start = selectionStart.clamp(0, text.length);
  var end = selectionEnd.clamp(0, text.length);
  if (end < start) (start, end) = (end, start);

  // Line start offsets.
  final lineStarts = <int>[0];
  for (var i = 0; i < text.length; i++) {
    if (text.codeUnitAt(i) == 0x0A) lineStarts.add(i + 1);
  }
  int lineOf(int offset) {
    var lo = 0, hi = lineStarts.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (lineStarts[mid] <= offset) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  final first = lineOf(start);
  var last = lineOf(end);
  // A selection ending at column 0 does not include that line.
  if (end > start && last > first && lineStarts[last] == end) last--;

  final lines = text.split('\n');
  bool isBlank(String l) => l.trim().isEmpty;
  bool isCommented(String l) => l.trimLeft().startsWith('--');

  final selected = [for (var i = first; i <= last; i++) lines[i]];
  final nonBlank = selected.where((l) => !isBlank(l)).toList();
  if (nonBlank.isEmpty) return TextEdit(text, selectionStart, selectionEnd);
  final doComment = comment ?? !nonBlank.every(isCommented);

  if (doComment) {
    var indent = 1 << 30;
    for (final l in nonBlank) {
      final lead = l.length - l.trimLeft().length;
      if (lead < indent) indent = lead;
    }
    for (var i = first; i <= last; i++) {
      final l = lines[i];
      if (isBlank(l)) continue;
      lines[i] = '${l.substring(0, indent)}--${l.substring(indent)}';
    }
  } else {
    for (var i = first; i <= last; i++) {
      final l = lines[i];
      if (!isCommented(l)) continue;
      final at = l.indexOf('--');
      lines[i] = l.substring(0, at) + l.substring(at + 2);
    }
  }

  final result = lines.join('\n');
  var newStart = 0;
  for (var i = 0; i < first; i++) {
    newStart += lines[i].length + 1;
  }
  var newEnd = newStart;
  for (var i = first; i <= last; i++) {
    newEnd += lines[i].length + (i < last ? 1 : 0);
  }
  return TextEdit(result, newStart, newEnd);
}
