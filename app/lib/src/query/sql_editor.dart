import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:re_editor/re_editor.dart';
import 'package:tsql_language/tsql_language.dart';

import '../editor/editor_commands.dart';
import '../editor/find_panel.dart';
import '../intellisense/completion_controller.dart';
import '../theme/app_theme.dart';

/// The T-SQL code editor: T-SQL highlighting (via the controller's span
/// builder), line numbers, find/replace and IntelliSense.
class SqlEditor extends StatefulWidget {
  const SqlEditor({
    super.key,
    required this.controller,
    this.findController,
    this.completion,
    this.focusNode,
  });

  final CodeLineEditingController controller;
  final CodeFindController? findController;
  final CompletionController? completion;
  final FocusNode? focusNode;

  static const double fontSize = 13.5;
  static const double fontHeight = 1.35;

  @override
  State<SqlEditor> createState() => _SqlEditorState();
}

class _SqlEditorState extends State<SqlEditor> {
  final _scroll = CodeScrollController();
  final _gutterKey = GlobalKey();
  final _link = LayerLink();
  final _portal = OverlayPortalController();

  @override
  void initState() {
    super.initState();
    widget.completion?.addListener(_onCompletion);
  }

  @override
  void didUpdateWidget(SqlEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.completion, widget.completion)) {
      oldWidget.completion?.removeListener(_onCompletion);
      widget.completion?.addListener(_onCompletion);
    }
  }

  @override
  void dispose() {
    widget.completion?.removeListener(_onCompletion);
    _scroll.dispose();
    super.dispose();
  }

  void _onCompletion() {
    final visible = widget.completion?.isVisible ?? false;
    if (visible && !_portal.isShowing) {
      _portal.show();
    } else if (!visible && _portal.isShowing) {
      _portal.hide();
    }
    if (mounted) setState(() {});
  }

  TextStyle _textStyle() => TextStyle(
    fontFamily: AppTheme.monoFamily,
    fontFamilyFallback: AppTheme.monoFallback,
    fontSize: SqlEditor.fontSize,
    height: SqlEditor.fontHeight,
  );

  /// Where the popup goes: just below the start of the word being
  /// completed, computed from the editor's font metrics.
  Offset _popupOffset() {
    final completion = widget.completion;
    if (completion == null) return Offset.zero;
    final text = widget.controller.text;
    final pos = EditorCommands.positionOf(text, completion.anchorOffset);
    final painter = TextPainter(
      text: TextSpan(text: 'MMMMMMMMMM', style: _textStyle()),
      textDirection: TextDirection.ltr,
    )..layout();
    final charWidth = painter.width / 10;
    final lineHeight = painter.height;
    painter.dispose();
    // Laid out in the previous frame (BuildContext.size can't be read
    // during build, the render box can).
    final box = _gutterKey.currentContext?.findRenderObject() as RenderBox?;
    final gutter = box != null && box.hasSize ? box.size.width : 40.0;
    final find = widget.findController?.value;
    final findHeight = find == null
        ? 0.0
        : (find.replaceMode ? FindPanel.rowHeight * 2 : FindPanel.rowHeight);
    final h = _scroll.horizontalScroller.hasClients
        ? _scroll.horizontalScroller.offset
        : 0.0;
    final v = _scroll.verticalScroller.hasClients
        ? _scroll.verticalScroller.offset
        : 0.0;
    return Offset(
      5 + gutter + 1 + pos.offset * charWidth - h,
      5 + findHeight + (pos.index + 1) * lineHeight - v,
    );
  }

  Map<Type, Action<Intent>> _overrideActions() {
    final completion = widget.completion;
    final editor = widget.controller;
    final find = widget.findController;
    bool popup() => completion?.isVisible ?? false;
    return {
      CodeShortcutCursorMoveIntent:
          CallbackAction<CodeShortcutCursorMoveIntent>(
            onInvoke: (intent) {
              final d = intent.direction;
              if (popup() &&
                  (d == AxisDirection.up || d == AxisDirection.down)) {
                completion!.move(d == AxisDirection.up ? -1 : 1);
              } else {
                editor.moveCursor(d);
              }
              return null;
            },
          ),
      CodeShortcutNewLineIntent: CallbackAction<CodeShortcutNewLineIntent>(
        onInvoke: (_) {
          if (popup()) {
            completion!.accept();
          } else {
            editor.applyNewLine();
          }
          return null;
        },
      ),
      CodeShortcutIndentIntent: CallbackAction<CodeShortcutIndentIntent>(
        onInvoke: (_) {
          if (popup()) {
            completion!.accept();
          } else {
            editor.applyIndent();
          }
          return null;
        },
      ),
      // Ctrl+/ toggles T-SQL line comments (re_editor has no SQL default).
      CodeShortcutCommentIntent: CallbackAction<CodeShortcutCommentIntent>(
        onInvoke: (_) {
          EditorCommands.toggleComment(editor);
          return null;
        },
      ),
      CodeShortcutEscIntent: _EscAction(
        isActive: () =>
            popup() || find?.value != null || !editor.selection.isCollapsed,
        onInvoke: () {
          if (popup()) {
            completion!.dismiss();
          } else if (find?.value != null) {
            find!.close();
          } else {
            editor.cancelSelection();
          }
        },
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final lineNumberStyle = TextStyle(
      color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
      fontSize: 12,
      fontFamily: AppTheme.monoFamily,
      fontFamilyFallback: AppTheme.monoFallback,
    );
    final editor = CodeEditor(
      controller: widget.controller,
      findController: widget.findController,
      scrollController: _scroll,
      focusNode: widget.focusNode,
      wordWrap: false,
      autofocus: true,
      chunkAnalyzer: const NonCodeChunkAnalyzer(),
      findBuilder: widget.findController == null
          ? null
          : (context, controller, readOnly) =>
                FindPanel(controller: controller, readOnly: readOnly),
      shortcutsActivatorsBuilder: const _SqlEditorShortcuts(),
      shortcutOverrideActions: _overrideActions(),
      style: CodeEditorStyle(
        fontFamily: AppTheme.monoFamily,
        fontFamilyFallback: AppTheme.monoFallback,
        fontSize: SqlEditor.fontSize,
        fontHeight: SqlEditor.fontHeight,
        backgroundColor: scheme.surface,
        textColor: scheme.onSurface,
        cursorColor: scheme.primary,
        selectionColor: scheme.primary.withValues(alpha: 0.25),
        cursorLineColor: scheme.onSurface.withValues(alpha: 0.04),
      ),
      indicatorBuilder:
          (context, editingController, chunkController, notifier) {
            return Row(
              key: _gutterKey,
              children: [
                DefaultCodeLineNumber(
                  controller: editingController,
                  notifier: notifier,
                  textStyle: lineNumberStyle,
                  focusedTextStyle: lineNumberStyle.copyWith(
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(width: 6),
              ],
            );
          },
      leadingDivider: Container(width: 1, color: scheme.outlineVariant),
    );

    final completion = widget.completion;
    if (completion == null) return editor;
    return CompositedTransformTarget(
      link: _link,
      child: OverlayPortal(
        controller: _portal,
        overlayChildBuilder: (context) => CompositedTransformFollower(
          link: _link,
          showWhenUnlinked: false,
          offset: _popupOffset(),
          child: Align(
            alignment: Alignment.topLeft,
            child: CompletionPopup(completion: completion),
          ),
        ),
        child: editor,
      ),
    );
  }
}

class _EscAction extends Action<CodeShortcutEscIntent> {
  _EscAction({required this.isActive, required this.onInvoke});

  final bool Function() isActive;
  final void Function() onInvoke;

  @override
  bool isEnabled(CodeShortcutEscIntent intent) => isActive();

  @override
  Object? invoke(CodeShortcutEscIntent intent) {
    onInvoke();
    return null;
  }
}

/// The IntelliSense list.
class CompletionPopup extends StatelessWidget {
  const CompletionPopup({super.key, required this.completion});

  final CompletionController completion;

  static IconData iconFor(CompletionKind kind) => switch (kind) {
    CompletionKind.keyword => Icons.text_fields,
    CompletionKind.database => Icons.storage,
    CompletionKind.schema => Icons.folder_outlined,
    CompletionKind.table => Icons.table_chart_outlined,
    CompletionKind.view => Icons.view_list_outlined,
    CompletionKind.column => Icons.view_column_outlined,
    CompletionKind.procedure => Icons.play_arrow_outlined,
    CompletionKind.function => Icons.functions,
    CompletionKind.variable => Icons.alternate_email,
    CompletionKind.alias => Icons.label_outline,
    CompletionKind.snippet => Icons.short_text,
  };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mono = AppTheme.mono(context, size: 12.5);
    return ListenableBuilder(
      listenable: completion,
      builder: (context, _) {
        final items = completion.items;
        if (items.isEmpty) return const SizedBox.shrink();
        const rowHeight = 22.0;
        final height = (items.length * rowHeight + 4).clamp(0.0, 242.0);
        return Material(
          key: const Key('completion.popup'),
          elevation: 6,
          color: scheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(4),
          child: SizedBox(
            width: 380,
            height: height,
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(vertical: 2),
              itemExtent: rowHeight,
              itemCount: items.length,
              itemBuilder: (context, i) {
                final item = items[i];
                final selected = i == completion.selected;
                return InkWell(
                  key: Key('completion.item.${item.label}'),
                  onTap: () => completion.accept(item),
                  child: Container(
                    color: selected
                        ? scheme.primary.withValues(alpha: 0.2)
                        : null,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Row(
                      children: [
                        Icon(
                          iconFor(item.kind),
                          size: 14,
                          color: scheme.tertiary,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            item.label,
                            style: mono,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (item.detail != null)
                          Flexible(
                            child: Text(
                              item.detail!,
                              style: mono.copyWith(
                                fontSize: 11,
                                color: scheme.onSurfaceVariant,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }
}

/// re_editor's default shortcuts, minus the ones SSMS uses for other
/// commands (Ctrl/Cmd+Enter execute, Ctrl+L estimated plan, Ctrl+D results
/// to grid, Ctrl+T results to text, Ctrl+S save), plus Ctrl+H for replace.
class _SqlEditorShortcuts extends CodeShortcutsActivatorsBuilder {
  const _SqlEditorShortcuts();

  static const _default = DefaultCodeShortcutsActivatorsBuilder();

  @override
  List<ShortcutActivator>? build(CodeShortcutType type) {
    switch (type) {
      case CodeShortcutType.lineSelect ||
          CodeShortcutType.lineDelete ||
          CodeShortcutType.transposeCharacters ||
          CodeShortcutType.save:
        return const [];
      case CodeShortcutType.replace:
        return [
          ...?_default.build(type),
          const SingleActivator(LogicalKeyboardKey.keyH, control: true),
          const SingleActivator(LogicalKeyboardKey.keyH, meta: true),
        ];
      default:
        break;
    }
    final activators = _default.build(type);
    if (type != CodeShortcutType.newLine || activators == null) {
      return activators;
    }
    return [
      for (final a in activators)
        if (!(a is SingleActivator &&
            (a.trigger == LogicalKeyboardKey.enter ||
                a.trigger == LogicalKeyboardKey.numpadEnter) &&
            (a.control || a.meta)))
          a,
    ];
  }
}
