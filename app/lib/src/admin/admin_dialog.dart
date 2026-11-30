import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_tds/sqlserver_tds.dart';

import '../data/database_session.dart';
import '../widgets/dialog_size.dart';

/// Thrown when a running admin operation was cancelled by the user.
class OperationCancelled implements Exception {
  const OperationCancelled();
  @override
  String toString() => 'The operation was cancelled.';
}

/// Runs a GO-separated admin script batch by batch, failing on the first
/// error.
Future<void> runAdminScript(DatabaseSession session, String script) async {
  for (final batch in splitBatches(script)) {
    for (var i = 0; i < batch.repeat; i++) {
      await session.query(batch.text);
    }
  }
}

/// Runs a script through the streaming API so progress messages
/// (`STATS = n`) can drive a progress bar. Returns the informational
/// messages; throws [SqlServerException] on errors and [OperationCancelled]
/// when cancelled.
Future<List<SqlMessage>> runWithProgress(
  DatabaseSession session,
  String script, {
  required int? Function(SqlMessage message) parse,
  required void Function(int percent) onProgress,
}) async {
  final info = <SqlMessage>[];
  final errors = <SqlMessage>[];
  for (final batch in splitBatches(script)) {
    await for (final event in session.execute(batch.text)) {
      switch (event) {
        case MessageReceived(:final message):
          if (message.isError) {
            errors.add(message);
          } else {
            final percent = parse(message);
            if (percent != null) {
              onProgress(percent);
            } else {
              info.add(message);
            }
          }
        case QueryCancelled():
          throw const OperationCancelled();
        default:
          break;
      }
    }
    if (errors.isNotEmpty) throw SqlServerException(errors);
  }
  return info;
}

/// One page of an [AdminDialog] (General, Options, Files, ...).
class AdminPage {
  const AdminPage(this.label, this.builder, {this.icon});

  final String label;
  final IconData? icon;
  final WidgetBuilder builder;
}

/// What a running operation can report back to the dialog.
class AdminRunContext {
  final ValueNotifier<double?> progress = ValueNotifier(null);
  VoidCallback? _cancel;

  /// Registers how to stop the operation (enables the Stop button).
  void onCancel(VoidCallback cancel) => _cancel = cancel;

  bool get cancellable => _cancel != null;
  void cancel() => _cancel?.call();
}

/// SSMS-style dialog: pages on the left, Script menu, OK runs the script.
///
/// [buildScript] produces the T-SQL for the current settings (shown by the
/// Script menu and run by OK through [execute]). [execute] returns an
/// optional completion message shown to the user.
class AdminDialog extends StatefulWidget {
  const AdminDialog({
    super.key,
    required this.title,
    required this.pages,
    required this.buildScript,
    required this.execute,
    this.listenable,
    this.validate,
    this.onScriptToQuery,
    this.okLabel = 'OK',
    this.width = 820,
    this.height = 560,
    this.headerNote,
    this.displayScript,
  });

  final String title;
  final List<AdminPage> pages;

  /// Rebuilds pages when the dialog's model changes.
  final Listenable? listenable;

  /// Error text that blocks OK and Script, or null when valid.
  final String? Function()? validate;
  final Future<String> Function() buildScript;
  final Future<String?> Function(String script, AdminRunContext context)
  execute;

  /// "Script Action to New Query Window".
  final void Function(String script)? onScriptToQuery;
  final String okLabel;
  final double width;
  final double height;

  /// Shown above the pages (e.g. "Connected to X").
  final String? headerNote;

  /// Transforms the script before it leaves the dialog through the Script
  /// menu (e.g. masking passwords).
  final String Function(String script)? displayScript;

  @override
  State<AdminDialog> createState() => _AdminDialogState();
}

class _AdminDialogState extends State<AdminDialog> {
  int _page = 0;
  bool _running = false;
  String? _error;
  AdminRunContext? _run;

  String? _validationError() => widget.validate?.call();

  Future<void> _scriptTo({required bool clipboard}) async {
    final invalid = _validationError();
    if (invalid != null) {
      setState(() => _error = invalid);
      return;
    }
    try {
      final raw = await widget.buildScript();
      final script = widget.displayScript?.call(raw) ?? raw;
      if (clipboard) {
        await Clipboard.setData(ClipboardData(text: script));
        if (!mounted) return;
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(content: Text('Script copied to the clipboard.')),
        );
      } else {
        widget.onScriptToQuery?.call(script);
        if (mounted) Navigator.of(context).pop();
      }
    } catch (e) {
      setState(() => _error = describeError(e));
    }
  }

  Future<void> _ok() async {
    final invalid = _validationError();
    if (invalid != null) {
      setState(() => _error = invalid);
      return;
    }
    final run = AdminRunContext();
    setState(() {
      _running = true;
      _error = null;
      _run = run;
    });
    try {
      final script = await widget.buildScript();
      final message = await widget.execute(script, run);
      if (!mounted) return;
      Navigator.of(context).pop(message ?? '');
    } on OperationCancelled {
      if (mounted) setState(() => _error = 'The operation was cancelled.');
    } catch (e) {
      if (mounted) setState(() => _error = describeError(e));
    } finally {
      if (mounted) {
        setState(() {
          _running = false;
          _run = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final narrow = MediaQuery.sizeOf(context).width < 700;
    final pages = widget.pages;
    final body = widget.listenable == null
        ? Builder(builder: pages[_page].builder)
        : ListenableBuilder(
            listenable: widget.listenable!,
            builder: (context, _) => pages[_page].builder(context),
          );

    Widget pageList() => SizedBox(
      width: 170,
      child: ListView(
        children: [
          for (var i = 0; i < pages.length; i++)
            ListTile(
              key: Key('admin.page.${pages[i].label}'),
              dense: true,
              selected: i == _page,
              leading: Icon(pages[i].icon ?? Icons.chevron_right, size: 18),
              title: Text(pages[i].label),
              onTap: () => setState(() => _page = i),
            ),
        ],
      ),
    );

    return AlertDialog(
      title: Row(
        children: [
          Expanded(child: Text(widget.title)),
          MenuAnchor(
            builder: (context, controller, _) => TextButton.icon(
              key: const Key('admin.script'),
              onPressed: _running
                  ? null
                  : () => controller.isOpen
                        ? controller.close()
                        : controller.open(),
              icon: const Icon(Icons.description_outlined, size: 18),
              label: const Text('Script'),
            ),
            menuChildren: [
              MenuItemButton(
                key: const Key('admin.script.query'),
                onPressed: widget.onScriptToQuery == null
                    ? null
                    : () => _scriptTo(clipboard: false),
                child: const Text('Script Action to New Query Window'),
              ),
              MenuItemButton(
                key: const Key('admin.script.clipboard'),
                onPressed: () => _scriptTo(clipboard: true),
                child: const Text('Script Action to Clipboard'),
              ),
            ],
          ),
        ],
      ),
      contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      content: SizedBox(
        width: dialogWidth(context, widget.width),
        height: dialogHeight(context, widget.height),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.headerNote != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  widget.headerNote!,
                  style: TextStyle(color: scheme.onSurfaceVariant),
                ),
              ),
            if (pages.length > 1 && narrow)
              SizedBox(
                height: 40,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    for (var i = 0; i < pages.length; i++)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          key: Key('admin.page.${pages[i].label}'),
                          label: Text(pages[i].label),
                          selected: i == _page,
                          onSelected: (_) => setState(() => _page = i),
                        ),
                      ),
                  ],
                ),
              ),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (pages.length > 1 && !narrow) ...[
                    pageList(),
                    const VerticalDivider(width: 16),
                  ],
                  Expanded(child: body),
                ],
              ),
            ),
            if (_running && _run != null)
              ValueListenableBuilder<double?>(
                valueListenable: _run!.progress,
                builder: (context, value, _) => Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: LinearProgressIndicator(
                          key: const Key('admin.progress'),
                          value: value,
                        ),
                      ),
                      if (value != null)
                        Padding(
                          padding: const EdgeInsets.only(left: 8),
                          child: Text('${(value * 100).round()}%'),
                        ),
                    ],
                  ),
                ),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  _error!,
                  key: const Key('admin.error'),
                  style: TextStyle(color: scheme.error),
                  maxLines: 6,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
        ),
      ),
      actions: [
        if (_running && (_run?.cancellable ?? false))
          TextButton(
            key: const Key('admin.stop'),
            onPressed: () => _run?.cancel(),
            child: const Text('Stop'),
          )
        else
          TextButton(
            key: const Key('admin.cancel'),
            onPressed: _running ? null : () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
        FilledButton(
          key: const Key('admin.ok'),
          onPressed: _running ? null : _ok,
          child: _running
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(widget.okLabel),
        ),
      ],
    );
  }
}

// ------------------------------------------------------------ form widgets

/// A labelled row for admin forms: label on the left (wide) or above.
class FormRow extends StatelessWidget {
  const FormRow({super.key, required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth < 420) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: Theme.of(context).textTheme.labelMedium),
                const SizedBox(height: 2),
                child,
              ],
            );
          }
          return Row(
            children: [
              SizedBox(width: 170, child: Text(label)),
              Expanded(child: child),
            ],
          );
        },
      ),
    );
  }
}

/// Compact text field for admin forms.
class AdminTextField extends StatefulWidget {
  const AdminTextField({
    super.key,
    required this.value,
    required this.onChanged,
    this.obscure = false,
    this.hint,
    this.maxLines = 1,
    this.monospace = false,
    this.enabled = true,
  });

  final String value;
  final ValueChanged<String> onChanged;
  final bool obscure;
  final String? hint;
  final int maxLines;
  final bool monospace;
  final bool enabled;

  @override
  State<AdminTextField> createState() => _AdminTextFieldState();
}

class _AdminTextFieldState extends State<AdminTextField> {
  late final TextEditingController _text = TextEditingController(
    text: widget.value,
  );

  @override
  void didUpdateWidget(covariant AdminTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != _text.text) {
      _text.value = TextEditingValue(
        text: widget.value,
        selection: TextSelection.collapsed(offset: widget.value.length),
      );
    }
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: _text,
      enabled: widget.enabled,
      obscureText: widget.obscure,
      maxLines: widget.obscure ? 1 : widget.maxLines,
      style: widget.monospace
          ? const TextStyle(fontFamily: 'monospace', fontSize: 13)
          : null,
      decoration: InputDecoration(
        isDense: true,
        hintText: widget.hint,
        border: const OutlineInputBorder(),
      ),
      onChanged: widget.onChanged,
    );
  }
}

/// A read-only grid for admin pages (header row + rows of text cells).
class SimpleGrid extends StatelessWidget {
  const SimpleGrid({
    super.key,
    required this.columns,
    required this.rows,
    this.flex,
    this.selected,
    this.onSelect,
    this.onDoubleTap,
    this.rowColor,
    this.leading,
    this.emptyText = 'No items.',
    this.sortColumn,
    this.sortAscending = true,
    this.onSort,
    this.minWidth,
  });

  final List<String> columns;
  final List<List<String>> rows;
  final List<int>? flex;
  final int? selected;
  final ValueChanged<int>? onSelect;
  final ValueChanged<int>? onDoubleTap;
  final Color? Function(int row)? rowColor;

  /// Optional widget in front of each row (checkbox, icon).
  final Widget Function(int row)? leading;
  final String emptyText;

  /// Column the rows are sorted by (shows an arrow in its header).
  final int? sortColumn;
  final bool sortAscending;

  /// Header taps (sortable grids).
  final ValueChanged<int>? onSort;

  /// Scrolls horizontally when narrower than this.
  final double? minWidth;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget cell(int i, String value, {bool header = false}) {
      final text = Text(
        value,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: header ? const TextStyle(fontWeight: FontWeight.w600) : null,
      );
      Widget child = Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: header && i == sortColumn
            ? Row(
                children: [
                  Flexible(child: text),
                  Icon(
                    sortAscending ? Icons.arrow_upward : Icons.arrow_downward,
                    size: 12,
                  ),
                ],
              )
            : text,
      );
      if (header && onSort != null) {
        child = InkWell(
          key: Key('grid.header.$i'),
          onTap: () => onSort!(i),
          child: child,
        );
      }
      return Expanded(flex: flex?[i] ?? 1, child: child);
    }

    Widget cells(List<String> values, {bool header = false}) => Row(
      children: [
        for (var i = 0; i < values.length; i++)
          cell(i, values[i], header: header),
      ],
    );
    final grid = Container(
      decoration: BoxDecoration(
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            color: scheme.surfaceContainerHigh,
            child: Row(
              children: [
                if (leading != null) const SizedBox(width: 40),
                Expanded(child: cells(columns, header: true)),
              ],
            ),
          ),
          Expanded(
            child: rows.isEmpty
                ? Center(child: Text(emptyText))
                : ListView.builder(
                    itemCount: rows.length,
                    itemExtent: 30,
                    itemBuilder: (context, i) => Material(
                      color: i == selected
                          ? scheme.primaryContainer
                          : rowColor?.call(i),
                      child: InkWell(
                        key: Key('grid.row.$i'),
                        onTap: onSelect == null ? null : () => onSelect!(i),
                        onDoubleTap: onDoubleTap == null
                            ? null
                            : () => onDoubleTap!(i),
                        child: Row(
                          children: [
                            if (leading != null)
                              SizedBox(width: 40, child: leading!(i)),
                            Expanded(child: cells(rows[i])),
                          ],
                        ),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
    final min = minWidth;
    if (min == null) return grid;
    return LayoutBuilder(
      builder: (context, constraints) => constraints.maxWidth >= min
          ? grid
          : SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SizedBox(width: min, child: grid),
            ),
    );
  }
}

/// Sort helper for grids: compares nulls first, numbers numerically.
int compareCells(Object? a, Object? b) {
  if (a == null) return b == null ? 0 : -1;
  if (b == null) return 1;
  if (a is num && b is num) return a.compareTo(b);
  if (a is DateTime && b is DateTime) return a.compareTo(b);
  if (a is bool && b is bool) return a == b ? 0 : (a ? 1 : -1);
  return a.toString().toLowerCase().compareTo(b.toString().toLowerCase());
}

/// Short local date/time text for grids.
String formatDateTime(DateTime? t) {
  if (t == null) return '';
  final l = t.toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${l.year}-${two(l.month)}-${two(l.day)} '
      '${two(l.hour)}:${two(l.minute)}:${two(l.second)}';
}

/// Human-readable byte size.
String formatBytes(num bytes) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return unit == 0
      ? '${bytes.toInt()} B'
      : '${value.toStringAsFixed(value >= 100 ? 0 : 1)} ${units[unit]}';
}

/// `h:mm:ss` for durations.
String formatDuration(Duration? d) {
  if (d == null) return '';
  String two(int v) => v.toString().padLeft(2, '0');
  return '${d.inHours}:${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)}';
}

/// Asks to run [script] (shown read-only) — used by Delete, Kill, Start and
/// Stop. Returns true when confirmed.
Future<bool> confirmScript(
  BuildContext context, {
  required String title,
  required String message,
  required String script,
  String okLabel = 'OK',
  bool destructive = false,
}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) {
      final scheme = Theme.of(context).colorScheme;
      return AlertDialog(
        key: const Key('confirm.dialog'),
        title: Text(title),
        content: SizedBox(
          width: dialogWidth(context, 520),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(message),
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                constraints: const BoxConstraints(maxHeight: 240),
                padding: const EdgeInsets.all(8),
                color: scheme.surfaceContainerHighest,
                child: SingleChildScrollView(
                  child: SelectableText(
                    script.trim(),
                    key: const Key('confirm.script'),
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            key: const Key('confirm.cancel'),
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('confirm.ok'),
            style: destructive
                ? FilledButton.styleFrom(backgroundColor: scheme.error)
                : null,
            onPressed: () => Navigator.pop(context, true),
            child: Text(okLabel),
          ),
        ],
      );
    },
  );
  return ok ?? false;
}

void showAdminSnack(BuildContext context, String text) {
  if (!context.mounted) return;
  ScaffoldMessenger.maybeOf(context)
      ?.showSnackBar(SnackBar(content: Text(text)));
}
