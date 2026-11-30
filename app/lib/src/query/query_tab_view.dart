import 'package:material_ui/material_ui.dart';

import '../editor/editor_commands.dart';

import '../results/results_pane.dart';
import '../widgets/split_view.dart';
import 'query_tab_controller.dart';
import 'sql_editor.dart';

/// A query window: editor on top, results below, with a draggable split.
class QueryTabView extends StatefulWidget {
  const QueryTabView({super.key, required this.controller});

  final QueryTabController controller;

  @override
  State<QueryTabView> createState() => _QueryTabViewState();
}

class _QueryTabViewState extends State<QueryTabView> {
  @override
  void initState() {
    super.initState();
    widget.controller.revealLine = _revealLine;
  }

  @override
  void didUpdateWidget(QueryTabView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      widget.controller.revealLine = _revealLine;
    }
  }

  @override
  void dispose() {
    if (widget.controller.revealLine == _revealLine) {
      widget.controller.revealLine = null;
    }
    super.dispose();
  }

  /// Moves the caret to a 1-based line (from a double-clicked error).
  void _revealLine(int line) {
    EditorCommands.goToLine(widget.controller.editor, line);
    widget.controller.editorFocus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    return SplitView(
      axis: Axis.vertical,
      firstFraction: 0.55,
      minFirst: 80,
      minSecond: 80,
      first: SqlEditor(
        controller: widget.controller.editor,
        findController: widget.controller.find,
        completion: widget.controller.completion,
        focusNode: widget.controller.editorFocus,
      ),
      second: ResultsPane(controller: widget.controller),
    );
  }
}
