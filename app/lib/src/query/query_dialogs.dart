import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'query_options.dart';

enum SaveChoice { save, discard, cancel }

/// "Save changes to the following items?" (SSMS asks this on close/exit).
Future<SaveChoice> showSaveChangesDialog(
  BuildContext context,
  List<String> names,
) async {
  final choice = await showDialog<SaveChoice>(
    context: context,
    builder: (context) => AlertDialog(
      key: const Key('dialog.saveChanges'),
      title: const Text('Save changes?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Save changes to the following items?'),
          const SizedBox(height: 8),
          for (final n in names) Text('• $n'),
        ],
      ),
      actions: [
        TextButton(
          key: const Key('dialog.saveChanges.cancel'),
          onPressed: () => Navigator.pop(context, SaveChoice.cancel),
          child: const Text('Cancel'),
        ),
        TextButton(
          key: const Key('dialog.saveChanges.discard'),
          onPressed: () => Navigator.pop(context, SaveChoice.discard),
          child: const Text("Don't Save"),
        ),
        FilledButton(
          key: const Key('dialog.saveChanges.save'),
          onPressed: () => Navigator.pop(context, SaveChoice.save),
          child: const Text('Save'),
        ),
      ],
    ),
  );
  return choice ?? SaveChoice.cancel;
}

/// "Go To Line" (Ctrl+G). Returns the 1-based line or null.
Future<int?> showGoToLineDialog(
  BuildContext context, {
  required int lineCount,
  required int current,
}) {
  final controller = TextEditingController(text: '$current');
  return showDialog<int>(
    context: context,
    builder: (context) {
      void submit() {
        final line = int.tryParse(controller.text.trim());
        if (line == null || line < 1 || line > lineCount) return;
        Navigator.pop(context, line);
      }

      return AlertDialog(
        title: const Text('Go To Line'),
        content: TextField(
          key: const Key('dialog.goToLine.input'),
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: InputDecoration(
            labelText: 'Line number (1 - $lineCount)',
          ),
          onSubmitted: (_) => submit(),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('dialog.goToLine.ok'),
            onPressed: submit,
            child: const Text('OK'),
          ),
        ],
      );
    },
  ).whenComplete(controller.dispose);
}

/// Query > Query Options… for one tab.
Future<QueryOptions?> showQueryOptionsDialog(
  BuildContext context,
  QueryOptions initial,
) {
  return showDialog<QueryOptions>(
    context: context,
    builder: (context) => _QueryOptionsDialog(initial: initial),
  );
}

class _QueryOptionsDialog extends StatefulWidget {
  const _QueryOptionsDialog({required this.initial});

  final QueryOptions initial;

  @override
  State<_QueryOptionsDialog> createState() => _QueryOptionsDialogState();
}

class _QueryOptionsDialogState extends State<_QueryOptionsDialog> {
  late QueryOptions _o = widget.initial;
  late final _lockTimeout = TextEditingController(
    text: '${widget.initial.lockTimeout}',
  );
  late final _rowcount = TextEditingController(
    text: '${widget.initial.rowcount}',
  );
  late final _textsize = TextEditingController(
    text: '${widget.initial.textsize}',
  );
  late final _timeout = TextEditingController(
    text: '${widget.initial.executionTimeoutSeconds}',
  );
  late final _maxGrid = TextEditingController(
    text: '${widget.initial.maxCharsGrid}',
  );
  late final _maxText = TextEditingController(
    text: '${widget.initial.maxCharsText}',
  );

  @override
  void dispose() {
    for (final c in [
      _lockTimeout,
      _rowcount,
      _textsize,
      _timeout,
      _maxGrid,
      _maxText,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Widget _check(String label, bool value, QueryOptions Function(bool) set) =>
      CheckboxListTile(
        key: Key('options.$label'),
        dense: true,
        controlAffinity: ListTileControlAffinity.leading,
        contentPadding: EdgeInsets.zero,
        title: Text(label),
        value: value,
        onChanged: (v) => setState(() => _o = set(v ?? false)),
      );

  Widget _number(
    String label,
    TextEditingController c, {
    bool signed = false,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: TextField(
      key: Key('options.$label'),
      controller: c,
      decoration: InputDecoration(labelText: label, isDense: true),
      inputFormatters: [
        FilteringTextInputFormatter.allow(RegExp(signed ? r'^-?\d*' : r'\d*')),
      ],
    ),
  );

  QueryOptions _result() {
    int parse(TextEditingController c, int fallback) =>
        int.tryParse(c.text.trim()) ?? fallback;
    return _o.copyWith(
      lockTimeout: parse(_lockTimeout, -1),
      rowcount: parse(_rowcount, 0),
      textsize: parse(_textsize, 2147483647),
      executionTimeoutSeconds: parse(_timeout, 0),
      maxCharsGrid: parse(_maxGrid, 65535).clamp(1, 65535),
      maxCharsText: parse(_maxText, 256).clamp(1, 8192),
    );
  }

  @override
  Widget build(BuildContext context) {
    final o = _o;
    return AlertDialog(
      key: const Key('dialog.queryOptions'),
      title: const Text('Query Options'),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Wrap(
            spacing: 24,
            children: [
              SizedBox(
                width: 260,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Execution',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    _check(
                      'SET NOCOUNT',
                      o.nocount,
                      (v) => o.copyWith(nocount: v),
                    ),
                    _check(
                      'SET ARITHABORT',
                      o.arithAbort,
                      (v) => o.copyWith(arithAbort: v),
                    ),
                    _check(
                      'SET XACT_ABORT',
                      o.xactAbort,
                      (v) => o.copyWith(xactAbort: v),
                    ),
                    _check(
                      'SET IMPLICIT_TRANSACTIONS',
                      o.implicitTransactions,
                      (v) => o.copyWith(implicitTransactions: v),
                    ),
                    _check(
                      'SET STATISTICS IO',
                      o.statisticsIo,
                      (v) => o.copyWith(statisticsIo: v),
                    ),
                    _check(
                      'SET STATISTICS TIME',
                      o.statisticsTime,
                      (v) => o.copyWith(statisticsTime: v),
                    ),
                    const SizedBox(height: 8),
                    DropdownButtonFormField<IsolationLevel>(
                      key: const Key('options.isolation'),
                      isExpanded: true,
                      initialValue: o.isolationLevel,
                      decoration: const InputDecoration(
                        labelText: 'SET TRANSACTION ISOLATION LEVEL',
                        isDense: true,
                      ),
                      items: [
                        for (final l in IsolationLevel.values)
                          DropdownMenuItem(value: l, child: Text(l.sql)),
                      ],
                      onChanged: (v) =>
                          setState(() => _o = _o.copyWith(isolationLevel: v)),
                    ),
                    const SizedBox(height: 8),
                    DropdownButtonFormField<DeadlockPriority>(
                      isExpanded: true,
                      initialValue: o.deadlockPriority,
                      decoration: const InputDecoration(
                        labelText: 'SET DEADLOCK_PRIORITY',
                        isDense: true,
                      ),
                      items: [
                        for (final p in DeadlockPriority.values)
                          DropdownMenuItem(value: p, child: Text(p.sql)),
                      ],
                      onChanged: (v) =>
                          setState(() => _o = _o.copyWith(deadlockPriority: v)),
                    ),
                    const SizedBox(height: 8),
                    _number(
                      'SET LOCK_TIMEOUT (ms)',
                      _lockTimeout,
                      signed: true,
                    ),
                    _number('SET ROWCOUNT', _rowcount),
                    _number('SET TEXTSIZE', _textsize),
                  ],
                ),
              ),
              SizedBox(
                width: 260,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('ANSI', style: Theme.of(context).textTheme.titleSmall),
                    _check(
                      'SET ANSI_NULLS',
                      o.ansiNulls,
                      (v) => o.copyWith(ansiNulls: v),
                    ),
                    _check(
                      'SET ANSI_PADDING',
                      o.ansiPadding,
                      (v) => o.copyWith(ansiPadding: v),
                    ),
                    _check(
                      'SET ANSI_WARNINGS',
                      o.ansiWarnings,
                      (v) => o.copyWith(ansiWarnings: v),
                    ),
                    _check(
                      'SET QUOTED_IDENTIFIER',
                      o.quotedIdentifier,
                      (v) => o.copyWith(quotedIdentifier: v),
                    ),
                    _check(
                      'SET CONCAT_NULL_YIELDS_NULL',
                      o.concatNullYieldsNull,
                      (v) => o.copyWith(concatNullYieldsNull: v),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Client',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    const SizedBox(height: 8),
                    _number('Execution time-out (seconds, 0 = none)', _timeout),
                    _number('Maximum characters per grid cell', _maxGrid),
                    _number('Maximum characters per text column', _maxText),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => setState(() {
            _o = QueryOptions.defaults;
            _lockTimeout.text = '-1';
            _rowcount.text = '0';
            _textsize.text = '2147483647';
            _timeout.text = '0';
            _maxGrid.text = '65535';
            _maxText.text = '256';
          }),
          child: const Text('Reset'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('dialog.queryOptions.ok'),
          onPressed: () => Navigator.pop(context, _result()),
          child: const Text('OK'),
        ),
      ],
    );
  }
}
