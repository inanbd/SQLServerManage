import 'package:material_ui/material_ui.dart';
import 'package:re_editor/re_editor.dart';

/// Find (Ctrl+F) and Find & Replace (Ctrl+H) bar shown above the editor.
class FindPanel extends StatelessWidget implements PreferredSizeWidget {
  const FindPanel({super.key, required this.controller, this.readOnly = false});

  final CodeFindController controller;
  final bool readOnly;

  static const double rowHeight = 36;

  @override
  Size get preferredSize {
    final value = controller.value;
    if (value == null) return Size.zero;
    return Size(double.infinity, value.replaceMode ? rowHeight * 2 : rowHeight);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final value = controller.value;
    if (value == null) return const SizedBox.shrink();
    final result = value.result;
    final count = result == null
        ? ''
        : (result.matches.isEmpty
              ? 'No results'
              : '${result.index + 1} of ${result.matches.length}');

    Widget field(
      TextEditingController text,
      FocusNode focus,
      String hint,
      Key key,
    ) => SizedBox(
      width: 260,
      height: 28,
      child: TextField(
        key: key,
        controller: text,
        focusNode: focus,
        style: const TextStyle(fontSize: 13),
        decoration: InputDecoration(
          isDense: true,
          hintText: hint,
          border: const OutlineInputBorder(),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 8,
            vertical: 7,
          ),
        ),
        onSubmitted: (_) => controller.nextMatch(),
      ),
    );

    Widget toggle(String label, String tip, bool on, VoidCallback onTap) =>
        Tooltip(
          message: tip,
          child: InkWell(
            onTap: onTap,
            child: Container(
              width: 26,
              height: 24,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: on ? scheme.primary.withValues(alpha: 0.18) : null,
                borderRadius: BorderRadius.circular(3),
              ),
              child: Text(label, style: const TextStyle(fontSize: 12)),
            ),
          ),
        );

    return Material(
      color: scheme.surfaceContainerHigh,
      child: SizedBox(
        height: preferredSize.height,
        child: Column(
          children: [
            SizedBox(
              height: rowHeight,
              child: Row(
                children: [
                  IconButton(
                    tooltip: value.replaceMode ? 'Hide replace' : 'Replace',
                    iconSize: 16,
                    icon: Icon(
                      value.replaceMode
                          ? Icons.expand_more
                          : Icons.chevron_right,
                    ),
                    onPressed: readOnly ? null : controller.toggleMode,
                  ),
                  field(
                    controller.findInputController,
                    controller.findInputFocusNode,
                    'Find',
                    const Key('find.input'),
                  ),
                  const SizedBox(width: 4),
                  toggle(
                    'Aa',
                    'Match case',
                    value.option.caseSensitive,
                    controller.toggleCaseSensitive,
                  ),
                  toggle(
                    '.*',
                    'Use regular expressions',
                    value.option.regex,
                    controller.toggleRegex,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    count,
                    key: const Key('find.count'),
                    style: const TextStyle(fontSize: 12),
                  ),
                  IconButton(
                    tooltip: 'Previous match (Shift+F3)',
                    iconSize: 16,
                    icon: const Icon(Icons.arrow_upward),
                    onPressed: controller.previousMatch,
                  ),
                  IconButton(
                    tooltip: 'Next match (F3)',
                    iconSize: 16,
                    icon: const Icon(Icons.arrow_downward),
                    onPressed: controller.nextMatch,
                  ),
                  IconButton(
                    tooltip: 'Close (Esc)',
                    iconSize: 16,
                    icon: const Icon(Icons.close),
                    onPressed: controller.close,
                  ),
                ],
              ),
            ),
            if (value.replaceMode)
              SizedBox(
                height: rowHeight,
                child: Row(
                  children: [
                    const SizedBox(width: 40),
                    field(
                      controller.replaceInputController,
                      controller.replaceInputFocusNode,
                      'Replace',
                      const Key('find.replace'),
                    ),
                    const SizedBox(width: 4),
                    TextButton(
                      key: const Key('find.replaceOne'),
                      onPressed: controller.replaceMatch,
                      child: const Text('Replace'),
                    ),
                    TextButton(
                      key: const Key('find.replaceAll'),
                      onPressed: controller.replaceAllMatches,
                      child: const Text('Replace All'),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
