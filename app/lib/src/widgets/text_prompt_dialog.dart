import 'package:material_ui/material_ui.dart';

/// Asks for one line of text (names). Returns the trimmed text, or null
/// when cancelled or empty.
Future<String?> showTextPrompt(
  BuildContext context, {
  required String title,
  required String label,
  String initial = '',
  String okLabel = 'OK',
  String? note,
  Key? dialogKey,
  Key? fieldKey,
  Key? okKey,
}) async {
  final result = await showDialog<String>(
    context: context,
    builder: (_) => _TextPromptDialog(
      key: dialogKey,
      title: title,
      label: label,
      initial: initial,
      okLabel: okLabel,
      note: note,
      fieldKey: fieldKey,
      okKey: okKey,
    ),
  );
  final text = result?.trim();
  return text == null || text.isEmpty ? null : text;
}

class _TextPromptDialog extends StatefulWidget {
  const _TextPromptDialog({
    super.key,
    required this.title,
    required this.label,
    required this.initial,
    required this.okLabel,
    this.note,
    this.fieldKey,
    this.okKey,
  });

  final String title;
  final String label;
  final String initial;
  final String okLabel;
  final String? note;
  final Key? fieldKey;
  final Key? okKey;

  @override
  State<_TextPromptDialog> createState() => _TextPromptDialogState();
}

class _TextPromptDialogState extends State<_TextPromptDialog> {
  late final TextEditingController _text = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              key: widget.fieldKey,
              controller: _text,
              autofocus: true,
              decoration: InputDecoration(labelText: widget.label),
              onSubmitted: (v) => Navigator.pop(context, v),
            ),
            if (widget.note != null) ...[
              const SizedBox(height: 10),
              Text(widget.note!, style: Theme.of(context).textTheme.bodySmall),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: widget.okKey,
          onPressed: () => Navigator.pop(context, _text.text),
          child: Text(widget.okLabel),
        ),
      ],
    );
  }
}
