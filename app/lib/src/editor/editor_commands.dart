import 'package:re_editor/re_editor.dart';
import 'package:tsql_language/tsql_language.dart';

/// Text-level editor commands (comment, format, case, go to line) on a
/// re_editor controller. Every change is a single undoable edit.
abstract final class EditorCommands {
  /// Absolute character offset of [position] in the document.
  static int offsetOf(CodeLineEditingController c, CodeLinePosition position) {
    final lines = c.codeLines;
    var offset = 0;
    final index = position.index.clamp(0, lines.length - 1);
    for (var i = 0; i < index; i++) {
      offset += lines[i].text.length + 1;
    }
    return offset + position.offset.clamp(0, lines[index].text.length);
  }

  /// Line/column of an absolute [offset] in [text].
  static CodeLinePosition positionOf(String text, int offset) {
    final clamped = offset.clamp(0, text.length);
    var line = 0;
    var lineStart = 0;
    for (var i = 0; i < clamped; i++) {
      if (text.codeUnitAt(i) == 0x0A) {
        line++;
        lineStart = i + 1;
      }
    }
    return CodeLinePosition(index: line, offset: clamped - lineStart);
  }

  /// Absolute `[start, end)` of the selection.
  static (int, int) selectionRange(CodeLineEditingController c) {
    final s = c.selection;
    final a = offsetOf(c, s.base);
    final b = offsetOf(c, s.extent);
    return a <= b ? (a, b) : (b, a);
  }

  /// Absolute caret offset.
  static int caretOffset(CodeLineEditingController c) =>
      offsetOf(c, c.selection.extent);

  /// Selects absolute `[start, end)`.
  static void select(CodeLineEditingController c, int start, int end) {
    final text = c.text;
    final a = positionOf(text, start);
    final b = positionOf(text, end);
    c.selection = CodeLineSelection(
      baseIndex: a.index,
      baseOffset: a.offset,
      extentIndex: b.index,
      extentOffset: b.offset,
    );
  }

  /// Replaces absolute `[start, end)` with [replacement] (undoable) and
  /// returns the end offset of the inserted text.
  static int replaceRange(
    CodeLineEditingController c,
    int start,
    int end,
    String replacement,
  ) {
    select(c, start, end);
    c.replaceSelection(replacement);
    return start + replacement.length;
  }

  /// Replaces the whole document (undoable) and selects
  /// `[selectionStart, selectionEnd)` in the new text.
  static void replaceDocument(
    CodeLineEditingController c,
    String text,
    int selectionStart,
    int selectionEnd,
  ) {
    if (text == c.text) {
      select(c, selectionStart, selectionEnd);
      return;
    }
    c.selectAll();
    c.replaceSelection(text);
    select(c, selectionStart, selectionEnd);
  }

  /// SSMS Ctrl+K,C (comment: true), Ctrl+K,U (comment: false) or toggle.
  static void toggleComment(CodeLineEditingController c, {bool? comment}) {
    final (start, end) = selectionRange(c);
    final edit = toggleLineComment(c.text, start, end, comment: comment);
    replaceDocument(c, edit.text, edit.selectionStart, edit.selectionEnd);
  }

  /// Formats the selection, or the whole document when nothing is selected.
  static void format(
    CodeLineEditingController c, {
    TsqlFormatOptions options = const TsqlFormatOptions(),
  }) {
    final (start, end) = selectionRange(c);
    if (end > start) {
      final selected = c.text.substring(start, end);
      final formatted = formatTsql(selected, options: options);
      if (formatted == selected) return;
      final newEnd = replaceRange(c, start, end, formatted);
      select(c, start, newEnd);
    } else {
      final formatted = formatTsql(c.text, options: options);
      if (formatted == c.text) return;
      replaceDocument(c, formatted, 0, 0);
    }
  }

  /// Upper- or lower-cases the selection (SSMS Ctrl+Shift+U / Ctrl+Shift+L).
  static void changeCase(CodeLineEditingController c, {required bool upper}) {
    final (start, end) = selectionRange(c);
    if (end <= start) return;
    final selected = c.text.substring(start, end);
    final changed = upper ? selected.toUpperCase() : selected.toLowerCase();
    if (changed == selected) return;
    final newEnd = replaceRange(c, start, end, changed);
    select(c, start, newEnd);
  }

  /// Moves the caret to the start of 1-based [line].
  static void goToLine(CodeLineEditingController c, int line) {
    final index = (line - 1).clamp(0, c.codeLines.length - 1);
    c.selection = CodeLineSelection.collapsed(index: index, offset: 0);
    c.makeCursorCenterIfInvisible();
  }
}
