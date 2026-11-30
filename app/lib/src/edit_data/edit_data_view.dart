import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../results/value_format.dart';
import 'edit_data_controller.dart';

/// The "Edit Top 200 Rows" document: toolbar, optional SQL pane and an
/// editable grid.
class EditDataView extends StatefulWidget {
  const EditDataView({super.key, required this.controller, this.onClose});

  final EditDataController controller;

  /// "Stop editing" (closes the document).
  final VoidCallback? onClose;

  @override
  State<EditDataView> createState() => _EditDataViewState();
}

class _EditDataViewState extends State<EditDataView> {
  late final TextEditingController _sql = TextEditingController(
    text: widget.controller.sql,
  );

  EditDataController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    c.addListener(_syncSql);
  }

  @override
  void dispose() {
    c.removeListener(_syncSql);
    _sql.dispose();
    super.dispose();
  }

  void _syncSql() {
    if (!c.loading && _sql.text.isEmpty && c.sql.isNotEmpty) {
      _sql.text = c.sql;
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Toolbar(controller: c, onClose: widget.onClose),
            const Divider(),
            if (!c.loading && c.loadError == null && !c.hasKey)
              _Banner(
                key: const Key('edit.noKeyBanner'),
                icon: Icons.warning_amber,
                color: scheme.tertiaryContainer,
                text:
                    '${c.qualifiedName} has no primary or unique key. Rows are '
                    'matched by all their values; a change fails if it would '
                    'affect more than one row.',
              ),
            if (c.lastError != null)
              _Banner(
                key: const Key('edit.errorBanner'),
                icon: Icons.error_outline,
                color: scheme.errorContainer,
                text: c.lastError!,
                onDismiss: c.dismissError,
              ),
            if (c.showSqlPane)
              Container(
                height: 120,
                padding: const EdgeInsets.all(6),
                color: scheme.surfaceContainerLowest,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: TextField(
                        key: const Key('edit.sqlPane'),
                        controller: _sql,
                        maxLines: null,
                        expands: true,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 12.5,
                        ),
                        decoration: const InputDecoration(
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Column(
                      children: [
                        FilledButton.icon(
                          key: const Key('edit.runSql'),
                          onPressed: c.loading
                              ? null
                              : () => c.runSql(_sql.text),
                          icon: const Icon(Icons.play_arrow, size: 16),
                          label: const Text('Execute SQL'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            Expanded(child: _body(context)),
          ],
        );
      },
    );
  }

  Widget _body(BuildContext context) {
    if (c.loading && c.columns.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (c.loadError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.error_outline,
                color: Theme.of(context).colorScheme.error,
                size: 36,
              ),
              const SizedBox(height: 8),
              SelectableText(
                c.loadError!,
                key: const Key('edit.loadError'),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              OutlinedButton(onPressed: c.refresh, child: const Text('Retry')),
            ],
          ),
        ),
      );
    }
    return EditGrid(controller: c);
  }
}

class _Toolbar extends StatelessWidget {
  const _Toolbar({required this.controller, this.onClose});

  final EditDataController controller;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final style = Theme.of(context).textTheme.bodySmall;
    return SizedBox(
      height: 34,
      child: Row(
        children: [
          const SizedBox(width: 4),
          IconButton(
            key: const Key('edit.refresh'),
            tooltip: 'Refresh (discards pending changes)',
            iconSize: 18,
            icon: const Icon(Icons.refresh),
            onPressed: c.loading ? null : c.refresh,
          ),
          IconButton(
            key: const Key('edit.toggleSql'),
            tooltip: 'Show SQL pane',
            iconSize: 18,
            isSelected: c.showSqlPane,
            icon: const Icon(Icons.code),
            onPressed: c.toggleSqlPane,
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              '${c.qualifiedName} on ${c.database}',
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
          const Spacer(),
          if (c.loading)
            const Padding(
              padding: EdgeInsets.only(right: 8),
              child: SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          Text(
            '${c.dataRowCount} rows',
            key: const Key('edit.rowCount'),
            style: style,
          ),
          const SizedBox(width: 8),
          TextButton.icon(
            key: const Key('edit.stop'),
            onPressed: onClose,
            icon: const Icon(Icons.stop_circle_outlined, size: 16),
            label: const Text('Stop editing'),
          ),
          const SizedBox(width: 4),
        ],
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({
    super.key,
    required this.icon,
    required this.color,
    required this.text,
    this.onDismiss,
  });

  final IconData icon;
  final Color color;
  final String text;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: color,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: Row(
        children: [
          Icon(icon, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: SelectableText(text, style: const TextStyle(fontSize: 12.5)),
          ),
          if (onDismiss != null)
            IconButton(
              tooltip: 'Dismiss',
              iconSize: 16,
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.close),
              onPressed: onDismiss,
            ),
        ],
      ),
    );
  }
}

/// Editable grid: a header, data rows and the new-row line.
///
/// Keys: arrows move, Enter commits the row (or ends editing), F2 or typing
/// starts editing, Esc cancels the cell edit or reverts the row, Ctrl+0
/// sets NULL, Delete deletes the row (after confirmation).
class EditGrid extends StatefulWidget {
  const EditGrid({super.key, required this.controller});

  final EditDataController controller;

  static const double rowHeight = 26;
  static const double headerWidth = 30;

  @override
  State<EditGrid> createState() => _EditGridState();
}

class _EditGridState extends State<EditGrid> {
  final _focus = FocusNode(debugLabel: 'EditGrid');
  final _editorFocus = FocusNode(debugLabel: 'EditGridCell');
  final _editor = TextEditingController();
  final _horizontal = ScrollController();
  final _vertical = ScrollController();

  /// Cell being edited.
  (int, int)? _editing;

  EditDataController get c => widget.controller;

  @override
  void dispose() {
    _focus.dispose();
    _editorFocus.dispose();
    _editor.dispose();
    _horizontal.dispose();
    _vertical.dispose();
    super.dispose();
  }

  /// Column widths from the header and a sample of the values.
  List<double> get _widths {
    final sample = c.rows.take(50).toList();
    return [
      for (var i = 0; i < c.columns.length; i++)
        () {
          var chars = math.max(c.columns[i].name.length, 4);
          for (final r in sample) {
            final v = r.valueAt(i);
            final len = v == null ? 4 : ValueFormat.cell(v).length;
            if (len > chars) chars = len;
          }
          return (chars * 7.5 + 20).clamp(60.0, 320.0);
        }(),
    ];
  }

  // ------------------------------------------------------------- editing

  void _startEdit(int row, int col, {String? initial}) {
    if (!c.canEdit(row, col)) return;
    setState(() => _editing = (row, col));
    final text =
        initial ?? EditDataController.editText(c.rows[row].valueAt(col));
    _editor.value = TextEditingValue(
      text: text,
      selection: initial == null
          ? TextSelection(baseOffset: 0, extentOffset: text.length)
          : TextSelection.collapsed(offset: text.length),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _editorFocus.requestFocus();
    });
  }

  /// Ends the cell edit, recording the value as a pending change.
  void _endEdit({bool keep = true}) {
    final e = _editing;
    if (e == null) return;
    if (keep) c.setCell(e.$1, e.$2, _editor.text);
    setState(() => _editing = null);
    _focus.requestFocus();
  }

  Future<void> _move(int row, int col) async {
    if (c.rows.isEmpty || c.columns.isEmpty) return;
    final r = row.clamp(0, c.rows.length - 1);
    final k = col.clamp(0, c.columns.length - 1);
    await c.select(r, k);
    _scrollToRow(r);
  }

  void _scrollToRow(int row) {
    if (!_vertical.hasClients) return;
    final top = row * EditGrid.rowHeight;
    final view = _vertical.position.viewportDimension;
    final offset = _vertical.offset;
    if (top < offset) {
      _vertical.jumpTo(top);
    } else if (top + EditGrid.rowHeight > offset + view) {
      _vertical.jumpTo(top + EditGrid.rowHeight - view);
    }
  }

  Future<void> _commitCurrentRow() async {
    final row = c.currentRow;
    if (row != null) await c.commitRow(row);
  }

  Future<void> _deleteRow(int row) async {
    if (row >= c.rows.length || c.rows[row].isNew) {
      c.revertRow(row);
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete row'),
        content: const Text(
          'You are about to delete 1 row. This cannot be undone. '
          'Delete it?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('No'),
          ),
          FilledButton(
            key: const Key('edit.confirmDelete'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Yes'),
          ),
        ],
      ),
    );
    if (ok == true) await c.deleteRow(row);
  }

  void _setNull() {
    final row = c.currentRow, col = c.currentColumn;
    if (row == null || col == null) return;
    if (_editing != null) setState(() => _editing = null);
    c.setCell(row, col, null);
    _focus.requestFocus();
  }

  KeyEventResult _onGridKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    final primary = keys.isControlPressed || keys.isMetaPressed;
    final row = c.currentRow ?? 0;
    final col = c.currentColumn ?? 0;
    final key = event.logicalKey;
    if (primary && key == LogicalKeyboardKey.digit0) {
      _setNull();
      return KeyEventResult.handled;
    }
    switch (key) {
      case LogicalKeyboardKey.arrowDown:
        _move(row + 1, col);
      case LogicalKeyboardKey.arrowUp:
        _move(row - 1, col);
      case LogicalKeyboardKey.arrowLeft:
        _move(row, col - 1);
      case LogicalKeyboardKey.arrowRight || LogicalKeyboardKey.tab:
        _move(row, col + 1);
      case LogicalKeyboardKey.enter:
        _commitCurrentRow();
      case LogicalKeyboardKey.f2:
        _startEdit(row, col);
      case LogicalKeyboardKey.escape:
        c.revertRow(row);
      case LogicalKeyboardKey.delete:
        if (c.currentRow != null) _deleteRow(row);
      default:
        final char = event.character;
        if (!primary &&
            char != null &&
            char.isNotEmpty &&
            char.codeUnitAt(0) >= 0x20 &&
            c.currentRow != null) {
          _startEdit(row, col, initial: char);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  KeyEventResult _onEditorKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final keys = HardwareKeyboard.instance;
    final primary = keys.isControlPressed || keys.isMetaPressed;
    final e = _editing;
    if (e == null) return KeyEventResult.ignored;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.escape:
        _endEdit(keep: false);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.tab:
        _endEdit();
        _move(e.$1, e.$2 + 1);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowDown:
        _endEdit();
        _move(e.$1 + 1, e.$2);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowUp:
        _endEdit();
        _move(e.$1 - 1, e.$2);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.digit0 when primary:
        _setNull();
        return KeyEventResult.handled;
      default:
        return KeyEventResult.ignored;
    }
  }

  // ------------------------------------------------------------- menu

  Future<void> _showMenu(Offset position, int row, int col) async {
    await _move(row, col);
    if (!mounted) return;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final r = c.rows[row];
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        position & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      items: [
        PopupMenuItem(
          value: 'null',
          enabled: c.canEdit(row, col),
          height: 32,
          child: const Text('Set to NULL\tCtrl+0'),
        ),
        PopupMenuItem(
          value: 'commit',
          enabled: r.isModified,
          height: 32,
          child: const Text('Commit row'),
        ),
        PopupMenuItem(
          value: 'revert',
          enabled: r.isModified,
          height: 32,
          child: const Text('Revert row\tEsc'),
        ),
        const PopupMenuDivider(),
        PopupMenuItem(
          value: 'copy',
          height: 32,
          child: const Text('Copy cell'),
        ),
        PopupMenuItem(
          value: 'delete',
          enabled: !r.isNew,
          height: 32,
          child: const Text('Delete row\tDel'),
        ),
      ],
    );
    switch (choice) {
      case 'null':
        _setNull();
      case 'commit':
        await c.commitRow(row);
      case 'revert':
        c.revertRow(row);
      case 'copy':
        await Clipboard.setData(
          ClipboardData(text: ValueFormat.copy(r.valueAt(col))),
        );
      case 'delete':
        await _deleteRow(row);
    }
  }

  // -------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final widths = _widths;
    final total =
        EditGrid.headerWidth + widths.fold<double>(0, (a, b) => a + b);
    final headerStyle = theme.textTheme.bodySmall?.copyWith(
      fontWeight: FontWeight.w600,
    );

    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _onGridKey,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = math.max(total, constraints.maxWidth);
          return Scrollbar(
            controller: _horizontal,
            child: SingleChildScrollView(
              controller: _horizontal,
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                width: width,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      height: EditGrid.rowHeight,
                      color: scheme.surfaceContainer,
                      child: Row(
                        children: [
                          const SizedBox(width: EditGrid.headerWidth),
                          for (var i = 0; i < c.columns.length; i++)
                            Tooltip(
                              message:
                                  '${c.columns[i].typeName}'
                                  '${c.columns[i].readOnlyReason == null ? '' : ' — ${c.columns[i].readOnlyReason} (read-only)'}',
                              child: Container(
                                width: widths[i],
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                ),
                                alignment: Alignment.centerLeft,
                                decoration: BoxDecoration(
                                  border: Border(
                                    right: BorderSide(
                                      color: scheme.outlineVariant,
                                    ),
                                  ),
                                ),
                                child: Text(
                                  c.columns[i].name,
                                  overflow: TextOverflow.ellipsis,
                                  style: headerStyle?.copyWith(
                                    color: c.columns[i].isReadOnly
                                        ? scheme.onSurfaceVariant
                                        : null,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: ListView.builder(
                        controller: _vertical,
                        itemExtent: EditGrid.rowHeight,
                        itemCount: c.rows.length,
                        itemBuilder: (context, row) =>
                            _row(context, row, widths),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _row(BuildContext context, int row, List<double> widths) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final r = c.rows[row];
    final current = c.currentRow == row;

    final Widget marker;
    if (r.committing) {
      marker = const SizedBox(
        width: 12,
        height: 12,
        child: CircularProgressIndicator(strokeWidth: 1.5),
      );
    } else if (r.error != null) {
      marker = Tooltip(
        message: r.error!,
        child: Icon(
          Icons.error,
          key: Key('edit.rowError.$row'),
          size: 15,
          color: scheme.error,
        ),
      );
    } else if (r.isModified) {
      marker = Icon(Icons.edit, key: Key('edit.rowModified.$row'), size: 14);
    } else if (r.isNew) {
      marker = const Text('*', style: TextStyle(fontWeight: FontWeight.bold));
    } else if (current) {
      marker = const Icon(Icons.play_arrow, size: 14);
    } else {
      marker = const SizedBox.shrink();
    }

    return Container(
      key: Key('edit.row.$row'),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: scheme.outlineVariant)),
      ),
      child: Row(
        children: [
          GestureDetector(
            onSecondaryTapDown: (d) =>
                _showMenu(d.globalPosition, row, c.currentColumn ?? 0),
            child: Container(
              width: EditGrid.headerWidth,
              color: scheme.surfaceContainer,
              alignment: Alignment.center,
              child: marker,
            ),
          ),
          for (var col = 0; col < c.columns.length; col++)
            _cell(context, row, col, widths[col]),
        ],
      ),
    );
  }

  Widget _cell(BuildContext context, int row, int col, double width) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final r = c.rows[row];
    final column = c.columns[col];
    final selected = c.currentRow == row && c.currentColumn == col;
    final editing = _editing == (row, col);
    final value = r.valueAt(col);
    final pending = r.pending.containsKey(col);

    Widget content;
    if (editing) {
      content = Focus(
        onKeyEvent: _onEditorKey,
        child: TextField(
          key: const Key('edit.editor'),
          controller: _editor,
          focusNode: _editorFocus,
          style: const TextStyle(fontSize: 12.5),
          decoration: const InputDecoration(
            isDense: true,
            border: InputBorder.none,
            contentPadding: EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          ),
          onSubmitted: (_) {
            _endEdit();
            _commitCurrentRow();
          },
          onTapOutside: (_) {
            if (_editing != null) _endEdit();
          },
        ),
      );
    } else {
      final isNull = value == null && !(r.isNew && !pending);
      final text = r.isNew && !pending
          ? ''
          : (value == null ? 'NULL' : ValueFormat.cell(value));
      content = Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              fontSize: 12.5,
              fontStyle: isNull ? FontStyle.italic : null,
              color: isNull
                  ? scheme.onSurfaceVariant
                  : (column.isReadOnly ? scheme.onSurfaceVariant : null),
              fontWeight: pending ? FontWeight.w600 : null,
            ),
          ),
        ),
      );
    }

    return GestureDetector(
      key: Key('edit.cell.$row.$col'),
      behavior: HitTestBehavior.opaque,
      onTap: () {
        if (_editing != null && _editing != (row, col)) _endEdit();
        _move(row, col);
        _focus.requestFocus();
      },
      onDoubleTap: () async {
        await _move(row, col);
        _startEdit(row, col);
      },
      onSecondaryTapDown: (d) => _showMenu(d.globalPosition, row, col),
      onLongPressStart: (d) => _showMenu(d.globalPosition, row, col),
      child: Container(
        width: width,
        decoration: BoxDecoration(
          color: selected
              ? scheme.primaryContainer.withValues(alpha: 0.6)
              : (column.isReadOnly
                    ? scheme.surfaceContainerHighest.withValues(alpha: 0.5)
                    : (pending
                          ? scheme.tertiaryContainer.withValues(alpha: 0.35)
                          : null)),
          border: Border(right: BorderSide(color: scheme.outlineVariant)),
        ),
        child: content,
      ),
    );
  }
}
