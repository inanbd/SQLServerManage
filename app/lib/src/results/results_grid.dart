import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:two_dimensional_scrollables/two_dimensional_scrollables.dart';

import '../theme/app_theme.dart';
import 'result_models.dart';
import 'value_format.dart';

/// A virtualized, SSMS-style grid for one result set: pinned header row,
/// pinned row-number column, NULLs in muted italics, rectangular cell
/// selection and Ctrl+C copy (tab-separated).
class ResultsGrid extends StatefulWidget {
  const ResultsGrid({
    super.key,
    required this.data,
    this.onExport,
    this.maxCellChars = ValueFormat.maxCellChars,
  });

  final ResultSetBuffer data;

  /// "Save Results As…" / "Copy as INSERT statements" from the context
  /// menu; [format] is `csv`, `tsv`, `json` or `insert`.
  final void Function(ResultSetBuffer data, String format)? onExport;

  /// Characters shown per cell (Query Options).
  final int maxCellChars;

  @override
  State<ResultsGrid> createState() => ResultsGridState();
}

/// A rectangular selection in data coordinates (inclusive).
@immutable
class GridSelection {
  const GridSelection(
    this.anchorRow,
    this.anchorCol,
    this.focusRow,
    this.focusCol,
  );

  final int anchorRow;
  final int anchorCol;
  final int focusRow;
  final int focusCol;

  int get top => math.min(anchorRow, focusRow);
  int get bottom => math.max(anchorRow, focusRow);
  int get left => math.min(anchorCol, focusCol);
  int get right => math.max(anchorCol, focusCol);

  bool contains(int row, int col) =>
      row >= top && row <= bottom && col >= left && col <= right;
}

class ResultsGridState extends State<ResultsGrid> {
  static const double _rowHeight = 22;

  final _vertical = ScrollController();
  final _horizontal = ScrollController();
  final _focusNode = FocusNode(debugLabel: 'ResultsGrid');
  List<double> _columnWidths = const [];
  ResultSetBuffer? _measuredFor;
  int _measuredRows = 0;
  GridSelection? selection;

  @override
  void dispose() {
    _vertical.dispose();
    _horizontal.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  int get _rowCount => widget.data.rows.length;
  int get _colCount => widget.data.columns.length;

  /// Sizes columns to fit the header and the first rows (measured with the
  /// real fonts). Done once per result set, plus once more when its first
  /// rows arrive.
  void _measure(TextStyle cellStyle, TextStyle headerStyle) {
    final rows = widget.data.rows;
    if (identical(_measuredFor, widget.data) &&
        _columnWidths.length == _colCount &&
        (_measuredRows > 0 || rows.isEmpty)) {
      return;
    }
    _measuredFor = widget.data;
    final sample = rows.take(50).toList();
    _measuredRows = sample.length;
    final painter = TextPainter(textDirection: TextDirection.ltr, maxLines: 1);
    double width(String text, TextStyle style) {
      // Long values are clipped anyway; don't measure past ~60 chars.
      painter.text = TextSpan(
        text: text.length > 60 ? text.substring(0, 60) : text,
        style: style,
      );
      painter.layout();
      return painter.width;
    }

    _columnWidths = [
      for (var c = 0; c < _colCount; c++)
        () {
          var w = width(_headerText(c), headerStyle);
          for (final row in sample) {
            final cell = width(ValueFormat.cell(row[c]), cellStyle);
            if (cell > w) w = cell;
          }
          return (w + 18).clamp(48.0, 420.0);
        }(),
    ];
    _rowNumberWidth =
        width('${math.max(widget.data.totalRows, 999)}', cellStyle) + 18;
    painter.dispose();
  }

  String _clip(String text) => text.length > widget.maxCellChars
      ? text.substring(0, widget.maxCellChars)
      : text;

  String _headerText(int c) => widget.data.columns[c].name.isEmpty
      ? '(No column name)'
      : widget.data.columns[c].name;

  double _rowNumberWidth = 40;

  void _select(int row, int col, {bool extend = false}) {
    setState(() {
      final current = selection;
      selection = extend && current != null
          ? GridSelection(current.anchorRow, current.anchorCol, row, col)
          : GridSelection(row, col, row, col);
    });
    _focusNode.requestFocus();
  }

  void selectAll() {
    if (_rowCount == 0 || _colCount == 0) return;
    setState(
      () => selection = GridSelection(0, 0, _rowCount - 1, _colCount - 1),
    );
  }

  /// Tab-separated text of the selection (or nothing).
  String selectionText({bool withHeaders = false}) {
    final sel = selection;
    if (sel == null || _rowCount == 0) return '';
    final buffer = StringBuffer();
    if (withHeaders) {
      buffer.writeln(
        [
          for (var c = sel.left; c <= sel.right; c++)
            widget.data.columns[c].name,
        ].join('\t'),
      );
    }
    final bottom = math.min(sel.bottom, _rowCount - 1);
    for (var r = sel.top; r <= bottom; r++) {
      final row = widget.data.rows[r];
      buffer.write(
        [for (var c = sel.left; c <= sel.right; c++) ValueFormat.copy(row[c])]
            .join('\t'),
      );
      if (r < bottom) buffer.write('\n');
    }
    return buffer.toString();
  }

  Future<void> copySelection({bool withHeaders = false}) async {
    final text = selectionText(withHeaders: withHeaders);
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    final primary = keys.isControlPressed || keys.isMetaPressed;
    final key = event.logicalKey;
    if (primary && key == LogicalKeyboardKey.keyC) {
      copySelection(withHeaders: keys.isShiftPressed);
      return KeyEventResult.handled;
    }
    if (primary && key == LogicalKeyboardKey.keyA) {
      selectAll();
      return KeyEventResult.handled;
    }
    final sel = selection;
    if (sel == null || _rowCount == 0) return KeyEventResult.ignored;
    var (row, col) = (sel.focusRow, sel.focusCol);
    if (key == LogicalKeyboardKey.arrowDown) {
      row++;
    } else if (key == LogicalKeyboardKey.arrowUp) {
      row--;
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      col--;
    } else if (key == LogicalKeyboardKey.arrowRight) {
      col++;
    } else {
      return KeyEventResult.ignored;
    }
    _select(
      row.clamp(0, _rowCount - 1),
      col.clamp(0, _colCount - 1),
      extend: keys.isShiftPressed,
    );
    return KeyEventResult.handled;
  }

  Future<void> _showContextMenu(Offset position) async {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        position & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      items: [
        const PopupMenuItem(value: 'copy', height: 32, child: Text('Copy')),
        const PopupMenuItem(
          value: 'copyHeaders',
          height: 32,
          child: Text('Copy with Headers'),
        ),
        const PopupMenuItem(
          value: 'all',
          height: 32,
          child: Text('Select All'),
        ),
        if (widget.onExport != null) ...const [
          PopupMenuDivider(),
          PopupMenuItem(
            value: 'csv',
            height: 32,
            child: Text('Save Results As CSV…'),
          ),
          PopupMenuItem(
            value: 'tsv',
            height: 32,
            child: Text('Save Results As Tab-separated…'),
          ),
          PopupMenuItem(
            value: 'json',
            height: 32,
            child: Text('Save Results As JSON…'),
          ),
          PopupMenuItem(
            value: 'insert',
            height: 32,
            child: Text('Copy as INSERT Statements'),
          ),
        ],
      ],
    );
    switch (choice) {
      case 'copy':
        await copySelection();
      case 'copyHeaders':
        await copySelection(withHeaders: true);
      case 'all':
        selectAll();
      case 'csv' || 'tsv' || 'json' || 'insert':
        widget.onExport?.call(widget.data, choice!);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mono = AppTheme.mono(context, size: 12.5);
    final headerStyle = mono.copyWith(fontWeight: FontWeight.w600);
    _measure(mono, headerStyle);
    final nullStyle = mono.copyWith(
      fontStyle: FontStyle.italic,
      color: scheme.nullCell,
    );
    final rowNumberStyle = mono.copyWith(color: scheme.onSurfaceVariant);
    final border = BorderSide(color: scheme.gridLine);
    final sel = selection;

    Widget cell(
      Widget child, {
      Color? color,
      Alignment align = Alignment.centerLeft,
    }) => Container(
      color: color,
      alignment: align,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: child,
    );

    final grid = TableView.builder(
      verticalDetails: ScrollableDetails.vertical(controller: _vertical),
      horizontalDetails: ScrollableDetails.horizontal(controller: _horizontal),
      diagonalDragBehavior: DiagonalDragBehavior.free,
      pinnedRowCount: 1,
      pinnedColumnCount: 1,
      rowCount: _rowCount + 1,
      columnCount: _colCount + 1,
      columnBuilder: (index) => TableSpan(
        extent: FixedTableSpanExtent(
          index == 0 ? _rowNumberWidth : _columnWidths[index - 1],
        ),
        foregroundDecoration: TableSpanDecoration(
          border: TableSpanBorder(trailing: border),
        ),
      ),
      rowBuilder: (index) => TableSpan(
        extent: const FixedTableSpanExtent(_rowHeight),
        foregroundDecoration: TableSpanDecoration(
          border: TableSpanBorder(trailing: border),
        ),
      ),
      cellBuilder: (context, vicinity) {
        final r = vicinity.row - 1;
        final c = vicinity.column - 1;
        if (r < 0 && c < 0) {
          // Corner: select all.
          return TableViewCell(
            child: GestureDetector(
              onTap: selectAll,
              child: Container(color: scheme.gridHeader),
            ),
          );
        }
        if (r < 0) {
          return TableViewCell(
            child: GestureDetector(
              onTap: () {
                if (_rowCount == 0) return;
                setState(
                  () => selection = GridSelection(0, c, _rowCount - 1, c),
                );
                _focusNode.requestFocus();
              },
              child: cell(
                Text(
                  _headerText(c),
                  style: headerStyle,
                  overflow: TextOverflow.ellipsis,
                ),
                color: scheme.gridHeader,
              ),
            ),
          );
        }
        if (c < 0) {
          final rowSelected = sel != null && r >= sel.top && r <= sel.bottom;
          return TableViewCell(
            child: GestureDetector(
              onTap: () {
                setState(
                  () => selection = GridSelection(r, 0, r, _colCount - 1),
                );
                _focusNode.requestFocus();
              },
              child: cell(
                Text('${r + 1}', style: rowNumberStyle),
                color: rowSelected
                    ? Color.alphaBlend(scheme.gridSelection, scheme.gridHeader)
                    : scheme.gridHeader,
                align: Alignment.centerRight,
              ),
            ),
          );
        }
        final value = widget.data.rows[r][c];
        final selected = sel != null && sel.contains(r, c);
        return TableViewCell(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (_) =>
                _select(r, c, extend: HardwareKeyboard.instance.isShiftPressed),
            onSecondaryTapDown: (d) {
              if (!(sel?.contains(r, c) ?? false)) _select(r, c);
              _showContextMenu(d.globalPosition);
            },
            child: cell(
              Text(
                _clip(ValueFormat.cell(value)),
                style: value == null ? nullStyle : mono,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                softWrap: false,
              ),
              color: selected ? scheme.gridSelection : null,
            ),
          ),
        );
      },
    );

    return Focus(
      focusNode: _focusNode,
      onKeyEvent: _onKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Scrollbar(
              controller: _vertical,
              child: Scrollbar(controller: _horizontal, child: grid),
            ),
          ),
          if (widget.data.truncated)
            Container(
              color: scheme.tertiaryContainer,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              child: Text(
                'Showing the first ${widget.data.rows.length} of '
                '${widget.data.totalRows} rows.',
                style: TextStyle(
                  color: scheme.onTertiaryContainer,
                  fontSize: 12,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
