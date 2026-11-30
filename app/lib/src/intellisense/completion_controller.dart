import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:re_editor/re_editor.dart';
import 'package:tsql_language/tsql_language.dart';

import '../editor/editor_commands.dart';

/// Where completion gets its data: the editor and the tab's metadata.
abstract class CompletionHost {
  CodeLineEditingController get editor;
  SchemaSnapshot get schemaSnapshot;

  /// Loads metadata for the current database, or [otherDatabase].
  Future<void> loadIntelliSense({String? otherDatabase});
}

/// IntelliSense state for one editor: when to pop up, which items, which
/// is selected, and accepting an item.
///
/// Pops up automatically after typing an identifier character, `.`, `@` or
/// `[`, and on demand (Ctrl+Space). Metadata loads in the background; the
/// list refreshes when it arrives.
class CompletionController extends ChangeNotifier {
  CompletionController(
    this.host, {
    this.debounce = const Duration(milliseconds: 60),
  }) {
    _lastText = host.editor.text;
    _lastCaret = EditorCommands.caretOffset(host.editor);
    host.editor.addListener(_onEditorChanged);
  }

  final CompletionHost host;
  final Duration debounce;

  CompletionResult? _result;
  int selected = 0;
  Timer? _timer;
  late String _lastText;
  late int _lastCaret;
  bool _applying = false;
  bool _disposed = false;
  bool _loadRequested = false;

  /// Items currently offered (empty when hidden).
  List<CompletionItem> get items => _result?.items ?? const [];
  bool get isVisible => items.isNotEmpty;

  CompletionItem? get selectedItem =>
      isVisible ? items[selected.clamp(0, items.length - 1)] : null;

  /// Caret offset the popup belongs to.
  int get anchorOffset => _result?.replaceStart ?? 0;

  static bool _isWordChar(String c) =>
      RegExp(r'[A-Za-z0-9_#$@\u0080-￿]').hasMatch(c);

  void _onEditorChanged() {
    if (_applying || _disposed) return;
    final editor = host.editor;
    final text = editor.text;
    final caret = EditorCommands.caretOffset(editor);
    final previousText = _lastText;
    final previousCaret = _lastCaret;
    _lastText = text;
    _lastCaret = caret;

    if (text == previousText) {
      // Caret moved: keep the popup only while inside the word.
      final r = _result;
      if (r != null && (caret < r.replaceStart || caret > r.replaceEnd + 1)) {
        dismiss();
      }
      return;
    }
    final collapsed = editor.selection.isCollapsed;
    final typed =
        collapsed &&
        text.length == previousText.length + 1 &&
        caret == previousCaret + 1;
    final deleted =
        collapsed &&
        text.length == previousText.length - 1 &&
        caret == previousCaret - 1;
    if (typed) {
      final c = text[caret - 1];
      if (_isWordChar(c) || c == '.' || c == '[') {
        _schedule();
        return;
      }
    } else if (deleted && isVisible) {
      _schedule();
      return;
    }
    dismiss();
  }

  void _schedule() {
    _timer?.cancel();
    _timer = Timer(debounce, () => _compute(manual: false));
  }

  /// Ctrl+Space.
  void trigger() {
    _timer?.cancel();
    _compute(manual: true);
  }

  void _compute({required bool manual}) {
    if (_disposed) return;
    final editor = host.editor;
    if (!editor.selection.isCollapsed) return dismiss();
    final text = editor.text;
    final caret = EditorCommands.caretOffset(editor);
    _lastText = text;
    _lastCaret = caret;
    final result = completeTsql(text, caret, host.schemaSnapshot);

    if (!_loadRequested || result.pendingDatabase != null) {
      _loadRequested = true;
      final pending = result.pendingDatabase;
      host
          .loadIntelliSense(otherDatabase: pending)
          .then((_) {
            // Refresh the list with the newly loaded metadata.
            if (!_disposed && (isVisible || manual)) _refresh();
          })
          .catchError((_) {});
    }

    // Typing a plain word only pops up when something matches what was
    // typed; Ctrl+Space and member access always show what there is.
    if (result.items.isEmpty) {
      if (isVisible) dismiss();
      return;
    }
    _result = result;
    selected = 0;
    notifyListeners();
  }

  void _refresh() {
    final editor = host.editor;
    final caret = EditorCommands.caretOffset(editor);
    final r = _result;
    // Only refresh while the caret is still where the popup was opened.
    if (r != null && (caret < r.replaceStart || caret > r.replaceEnd + 1)) {
      return;
    }
    _compute(manual: true);
  }

  void move(int delta) {
    if (!isVisible) return;
    final n = items.length;
    selected = ((selected + delta) % n + n) % n;
    notifyListeners();
  }

  void select(int index) {
    if (!isVisible) return;
    selected = index.clamp(0, items.length - 1);
    notifyListeners();
  }

  /// Replaces the typed word with the selected item.
  void accept([CompletionItem? item]) {
    final r = _result;
    final choice = item ?? selectedItem;
    if (r == null || choice == null) return;
    _applying = true;
    try {
      final editor = host.editor;
      final caret = EditorCommands.caretOffset(editor);
      final end = r.replaceEnd < caret ? caret : r.replaceEnd;
      final newEnd = EditorCommands.replaceRange(
        editor,
        r.replaceStart,
        end,
        choice.insertText,
      );
      EditorCommands.select(editor, newEnd, newEnd);
      _lastText = editor.text;
      _lastCaret = newEnd;
    } finally {
      _applying = false;
    }
    dismiss();
  }

  void dismiss() {
    _timer?.cancel();
    if (_result == null) return;
    _result = null;
    selected = 0;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    host.editor.removeListener(_onEditorChanged);
    super.dispose();
  }
}
