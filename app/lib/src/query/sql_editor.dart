import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:re_editor/re_editor.dart';
import 'package:re_highlight/languages/sql.dart';
import 'package:re_highlight/styles/vs.dart';
import 'package:re_highlight/styles/vs2015.dart';

import '../theme/app_theme.dart';

/// The T-SQL code editor: syntax highlighting, line numbers, find panel.
class SqlEditor extends StatelessWidget {
  const SqlEditor({super.key, required this.controller, this.focusNode});

  final CodeLineEditingController controller;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final lineNumberStyle = TextStyle(
      color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
      fontSize: 12,
      fontFamily: AppTheme.monoFamily,
      fontFamilyFallback: AppTheme.monoFallback,
    );
    return CodeEditor(
      controller: controller,
      focusNode: focusNode,
      wordWrap: false,
      autofocus: true,
      shortcutsActivatorsBuilder: const _SqlEditorShortcuts(),
      style: CodeEditorStyle(
        fontFamily: AppTheme.monoFamily,
        fontFamilyFallback: AppTheme.monoFallback,
        fontSize: 13.5,
        fontHeight: 1.35,
        backgroundColor: scheme.surface,
        textColor: scheme.onSurface,
        cursorColor: scheme.primary,
        selectionColor: scheme.primary.withValues(alpha: 0.25),
        cursorLineColor: scheme.onSurface.withValues(alpha: 0.04),
        codeTheme: CodeHighlightTheme(
          languages: {'sql': CodeHighlightThemeMode(mode: langSql)},
          theme: dark ? vs2015Theme : vsTheme,
        ),
      ),
      indicatorBuilder:
          (context, editingController, chunkController, notifier) {
            return Row(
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
  }
}

/// Default editor shortcuts minus Ctrl/Cmd+Enter, which executes the query
/// instead of inserting a line.
class _SqlEditorShortcuts extends CodeShortcutsActivatorsBuilder {
  const _SqlEditorShortcuts();

  static const _default = DefaultCodeShortcutsActivatorsBuilder();

  @override
  List<ShortcutActivator>? build(CodeShortcutType type) {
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
