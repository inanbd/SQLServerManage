import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_scripting/sqlserver_scripting.dart';

import '../widgets/split_view.dart';
import 'designer_commands.dart';
import 'designer_dialogs.dart';
import 'table_designer_controller.dart';
import 'type_text.dart';

/// The table designer document: toolbar, table properties, column grid and
/// the selected column's properties.
class TableDesignerView extends ConsumerWidget {
  const TableDesignerView({super.key, required this.controller});

  final TableDesignerController controller;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final d = controller;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): () =>
            saveDesignerCommand(context, ref, d),
        const SingleActivator(LogicalKeyboardKey.keyS, meta: true): () =>
            saveDesignerCommand(context, ref, d),
      },
      child: FocusScope(
        child: ListenableBuilder(
          listenable: d,
          builder: (context, _) {
            if (d.loading) {
              return const Center(child: CircularProgressIndicator());
            }
            if (d.loadError != null) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SelectableText(
                        d.loadError!,
                        key: const Key('designer.loadError'),
                      ),
                      const SizedBox(height: 12),
                      OutlinedButton(
                        onPressed: d.load,
                        child: const Text('Retry'),
                      ),
                    ],
                  ),
                ),
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _DesignerToolbar(controller: d),
                const Divider(),
                _TableProperties(controller: d),
                const Divider(),
                Expanded(
                  child: SplitView(
                    axis: Axis.vertical,
                    initialFirstSize: 260,
                    minFirst: 120,
                    minSecond: 120,
                    first: _ColumnGrid(controller: d),
                    second: _ColumnProperties(controller: d),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _DesignerToolbar extends ConsumerWidget {
  const _DesignerToolbar({required this.controller});

  final TableDesignerController controller;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final d = controller;
    final i = d.selectedColumn;
    Widget button(
      String key,
      IconData icon,
      String tip,
      VoidCallback? onPressed,
    ) => IconButton(
      key: Key('designer.$key'),
      tooltip: tip,
      iconSize: 18,
      icon: Icon(icon),
      onPressed: onPressed,
    );
    return SizedBox(
      height: 36,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            const SizedBox(width: 4),
            button(
              'save',
              Icons.save_outlined,
              'Save (Ctrl+S)',
              d.saving ? null : () => saveDesignerCommand(context, ref, d),
            ),
            button(
              'script',
              Icons.description_outlined,
              'Generate Change Script…',
              () => showChangeScriptDialog(context, ref, d),
            ),
            const VerticalDivider(width: 12),
            button(
              'primaryKey',
              Icons.key,
              'Set Primary Key',
              i == null
                  ? null
                  : () {
                      final name = d.table.columns[i].name;
                      final pk = d.table.primaryKey;
                      final inKey =
                          pk?.columns.any(
                            (c) => c.name.toLowerCase() == name.toLowerCase(),
                          ) ??
                          false;
                      d.setPrimaryKey(
                        inKey && pk!.columns.length == 1 ? const [] : [name],
                      );
                    },
            ),
            button(
              'indexes',
              Icons.format_list_numbered,
              'Indexes/Keys…',
              () => showKeysAndIndexesDialog(context, d),
            ),
            button(
              'relationships',
              Icons.link,
              'Relationships…',
              () => showForeignKeysDialog(context, d),
            ),
            button(
              'checks',
              Icons.rule,
              'Check Constraints…',
              () => showCheckConstraintsDialog(context, d),
            ),
            const VerticalDivider(width: 12),
            button(
              'insertColumn',
              Icons.playlist_add,
              'Insert Column',
              () => d.addColumn(index: i),
            ),
            button(
              'deleteColumn',
              Icons.playlist_remove,
              'Delete Column',
              i == null ? null : () => d.removeColumn(i),
            ),
            button(
              'moveUp',
              Icons.arrow_upward,
              'Move Up',
              i == null || i == 0 ? null : () => d.moveColumn(i, i - 1),
            ),
            button(
              'moveDown',
              Icons.arrow_downward,
              'Move Down',
              i == null || i >= d.table.columns.length - 1
                  ? null
                  : () => d.moveColumn(i, i + 1),
            ),
            if (d.saving)
              const Padding(
                padding: EdgeInsets.only(left: 8),
                child: SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// A text field whose text follows the model unless the user is typing.
class _SyncedField extends StatefulWidget {
  const _SyncedField({
    super.key,
    required this.value,
    required this.onCommit,
    this.label,
    this.hint,
    this.errorText,
    this.width,
  });

  final String value;
  final ValueChanged<String> onCommit;
  final String? label;
  final String? hint;
  final String? errorText;
  final double? width;

  @override
  State<_SyncedField> createState() => _SyncedFieldState();
}

class _SyncedFieldState extends State<_SyncedField> {
  late final TextEditingController _text = TextEditingController(
    text: widget.value,
  );
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus && _text.text != widget.value) {
        widget.onCommit(_text.text);
      }
    });
  }

  @override
  void didUpdateWidget(_SyncedField old) {
    super.didUpdateWidget(old);
    if (!_focus.hasFocus && _text.text != widget.value) {
      _text.text = widget.value;
    }
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final field = TextField(
      controller: _text,
      focusNode: _focus,
      style: const TextStyle(fontSize: 12.5),
      decoration: InputDecoration(
        isDense: true,
        labelText: widget.label,
        hintText: widget.hint,
        errorText: widget.errorText,
        border: widget.label == null
            ? InputBorder.none
            : const OutlineInputBorder(),
        contentPadding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
      ),
      onSubmitted: widget.onCommit,
    );
    return widget.width == null
        ? field
        : SizedBox(width: widget.width, child: field);
  }
}

class _TableProperties extends StatelessWidget {
  const _TableProperties({required this.controller});

  final TableDesignerController controller;

  @override
  Widget build(BuildContext context) {
    final d = controller;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 6),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _SyncedField(
            key: const Key('designer.tableSchema'),
            label: 'Schema',
            width: 120,
            value: d.table.schema,
            onCommit: (v) {
              if (v.trim().isNotEmpty) d.setTableProperties(schema: v.trim());
            },
          ),
          _SyncedField(
            key: const Key('designer.tableName'),
            label: 'Table name',
            width: 220,
            value: d.table.name,
            onCommit: (v) {
              if (v.trim().isNotEmpty) d.setTableProperties(name: v.trim());
            },
          ),
          _SyncedField(
            key: const Key('designer.tableDescription'),
            label: 'Description',
            width: 320,
            value: d.table.description ?? '',
            onCommit: (v) => d.setTableProperties(description: v),
          ),
        ],
      ),
    );
  }
}

class _ColumnGrid extends StatelessWidget {
  const _ColumnGrid({required this.controller});

  final TableDesignerController controller;

  static const _rowHeight = 32.0;

  @override
  Widget build(BuildContext context) {
    final d = controller;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final header = theme.textTheme.bodySmall?.copyWith(
      fontWeight: FontWeight.w600,
    );
    final pk = {
      for (final c in d.table.primaryKey?.columns ?? const <IndexColumn>[])
        c.name.toLowerCase(),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: 28,
          color: scheme.surfaceContainer,
          child: Row(
            children: [
              const SizedBox(width: 30),
              Expanded(flex: 3, child: Text('Column Name', style: header)),
              Expanded(flex: 2, child: Text('Data Type', style: header)),
              SizedBox(width: 90, child: Text('Allow Nulls', style: header)),
            ],
          ),
        ),
        Expanded(
          child: ListView.builder(
            itemCount: d.table.columns.length + 1,
            itemExtent: _rowHeight,
            itemBuilder: (context, i) {
              if (i == d.table.columns.length) {
                return _NewColumnRow(controller: d);
              }
              final c = d.table.columns[i];
              final id = d.columnIds[i];
              final selected = d.selectedColumn == i;
              return Material(
                key: ValueKey('designer.column.$id'),
                color: selected
                    ? scheme.secondaryContainer
                    : Colors.transparent,
                child: InkWell(
                  onTap: () => d.selectColumn(i),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 30,
                        child: pk.contains(c.name.toLowerCase())
                            ? const Icon(
                                Icons.key,
                                size: 14,
                                color: Color(0xFFC9A227),
                              )
                            : (selected
                                  ? const Icon(Icons.play_arrow, size: 14)
                                  : null),
                      ),
                      Expanded(
                        flex: 3,
                        child: _SyncedField(
                          key: Key('designer.name.$i'),
                          value: c.name,
                          onCommit: (v) {
                            if (v.trim().isNotEmpty && v.trim() != c.name) {
                              d.renameColumn(i, v.trim());
                            }
                          },
                        ),
                      ),
                      Expanded(
                        flex: 2,
                        child: _TypeCell(controller: d, index: i),
                      ),
                      SizedBox(
                        width: 90,
                        child: Checkbox(
                          key: Key('designer.nullable.$i'),
                          value: c.isNullable,
                          onChanged: (v) => d.updateColumn(
                            i,
                            c.copyWith(isNullable: v ?? true),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// Data type cell: free text (`nvarchar(50)`) plus a list of common types.
class _TypeCell extends StatefulWidget {
  const _TypeCell({required this.controller, required this.index});

  final TableDesignerController controller;
  final int index;

  @override
  State<_TypeCell> createState() => _TypeCellState();
}

class _TypeCellState extends State<_TypeCell> {
  String? _error;

  void _apply(String text) {
    final d = widget.controller;
    final c = d.table.columns[widget.index];
    try {
      final updated = applyTypeText(c, text);
      setState(() => _error = null);
      if (typeText(updated) != typeText(c) ||
          updated.typeSchema != c.typeSchema) {
        d.updateColumn(widget.index, updated);
      }
    } on FormatException catch (e) {
      setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller.table.columns[widget.index];
    return Row(
      children: [
        Expanded(
          child: Tooltip(
            message: _error ?? '',
            child: _SyncedField(
              key: Key('designer.type.${widget.index}'),
              value: typeText(c),
              onCommit: _apply,
              errorText: _error == null ? null : '',
            ),
          ),
        ),
        PopupMenuButton<String>(
          tooltip: 'Data types',
          iconSize: 18,
          icon: const Icon(Icons.arrow_drop_down),
          itemBuilder: (_) => [
            for (final t in designerTypeChoices)
              PopupMenuItem(value: t, height: 30, child: Text(t)),
          ],
          onSelected: _apply,
        ),
      ],
    );
  }
}

/// Trailing empty row: typing a name adds a column.
class _NewColumnRow extends StatefulWidget {
  const _NewColumnRow({required this.controller});

  final TableDesignerController controller;

  @override
  State<_NewColumnRow> createState() => _NewColumnRowState();
}

class _NewColumnRowState extends State<_NewColumnRow> {
  final _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        const SizedBox(width: 30, child: Icon(Icons.add, size: 14)),
        Expanded(
          flex: 3,
          child: TextField(
            key: const Key('designer.newColumn'),
            controller: _text,
            style: const TextStyle(fontSize: 12.5),
            decoration: const InputDecoration(
              isDense: true,
              border: InputBorder.none,
              hintText: 'New column name',
              contentPadding: EdgeInsets.symmetric(horizontal: 6, vertical: 8),
            ),
            onSubmitted: (v) {
              if (v.trim().isEmpty) return;
              widget.controller.addColumn(name: v.trim());
              _text.clear();
            },
          ),
        ),
        const Expanded(flex: 2, child: SizedBox()),
        const SizedBox(width: 90),
      ],
    );
  }
}

class _ColumnProperties extends StatelessWidget {
  const _ColumnProperties({required this.controller});

  final TableDesignerController controller;

  @override
  Widget build(BuildContext context) {
    final d = controller;
    final i = d.selectedColumn;
    final c = d.selected;
    final theme = Theme.of(context);
    if (i == null || c == null) {
      return Center(
        child: Text(
          'Select a column to see its properties.',
          style: theme.textTheme.bodySmall,
        ),
      );
    }
    final id = d.columnIds[i];
    void update(ColumnDefinition updated) => d.updateColumn(i, updated);
    final identity = c.identity;

    Widget section(String title) => Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 4),
      child: Text(title, style: theme.textTheme.titleSmall),
    );

    return ListView(
      key: ValueKey('designer.props.$id'),
      padding: const EdgeInsets.all(10),
      children: [
        Text('Column Properties', style: theme.textTheme.titleSmall),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _SyncedField(
              key: Key('designer.prop.name.$id'),
              label: 'Name',
              width: 220,
              value: c.name,
              onCommit: (v) {
                if (v.trim().isNotEmpty && v.trim() != c.name) {
                  d.renameColumn(i, v.trim());
                }
              },
            ),
            _SyncedField(
              key: Key('designer.prop.default.$id'),
              label: 'Default Value or Binding',
              width: 260,
              value: c.defaultConstraint?.definition ?? '',
              onCommit: (v) {
                final text = v.trim();
                if (text.isEmpty) {
                  update(c.copyWith(clearDefault: true));
                } else if (text != c.defaultConstraint?.definition) {
                  update(
                    c.copyWith(
                      defaultConstraint: DefaultConstraint(
                        name: c.defaultConstraint?.name,
                        definition: _parenthesize(text),
                      ),
                    ),
                  );
                }
              },
            ),
            _SyncedField(
              key: Key('designer.prop.collation.$id'),
              label: 'Collation',
              width: 260,
              hint: '<database default>',
              value: c.collation ?? '',
              onCommit: (v) => update(
                v.trim().isEmpty
                    ? c.copyWith(clearCollation: true)
                    : c.copyWith(collation: v.trim()),
              ),
            ),
            _SyncedField(
              key: Key('designer.prop.description.$id'),
              label: 'Description',
              width: 360,
              value: c.description ?? '',
              onCommit: (v) => update(
                v.isEmpty
                    ? c.copyWith(clearDescription: true)
                    : c.copyWith(description: v),
              ),
            ),
          ],
        ),
        Wrap(
          spacing: 16,
          children: [
            _check(
              'designer.prop.nullable.$id',
              'Allow Nulls',
              c.isNullable,
              (v) => update(c.copyWith(isNullable: v)),
            ),
            _check(
              'designer.prop.rowguid.$id',
              'RowGuidCol',
              c.isRowGuidCol,
              (v) => update(c.copyWith(isRowGuidCol: v)),
            ),
            _check(
              'designer.prop.sparse.$id',
              'Is Sparse',
              c.isSparse,
              (v) => update(c.copyWith(isSparse: v)),
            ),
          ],
        ),
        section('Identity Specification'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _check(
              'designer.prop.identity.$id',
              '(Is Identity)',
              identity != null,
              (v) => update(
                v
                    ? c.copyWith(
                        identity: const IdentitySpec(),
                        isNullable: false,
                      )
                    : c.copyWith(clearIdentity: true),
              ),
            ),
            if (identity != null) ...[
              _SyncedField(
                key: Key('designer.prop.seed.$id'),
                label: 'Identity Seed',
                width: 130,
                value: '${identity.seed}',
                onCommit: (v) {
                  final n = int.tryParse(v.trim());
                  if (n != null) {
                    update(
                      c.copyWith(
                        identity: IdentitySpec(
                          seed: n,
                          increment: identity.increment,
                        ),
                      ),
                    );
                  }
                },
              ),
              _SyncedField(
                key: Key('designer.prop.increment.$id'),
                label: 'Identity Increment',
                width: 150,
                value: '${identity.increment}',
                onCommit: (v) {
                  final n = int.tryParse(v.trim());
                  if (n != null && n != 0) {
                    update(
                      c.copyWith(
                        identity: IdentitySpec(
                          seed: identity.seed,
                          increment: n,
                        ),
                      ),
                    );
                  }
                },
              ),
            ],
          ],
        ),
        section('Computed Column Specification'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _SyncedField(
              key: Key('designer.prop.formula.$id'),
              label: '(Formula)',
              width: 360,
              value: c.computedExpression ?? '',
              onCommit: (v) => update(
                v.trim().isEmpty
                    ? c.copyWith(clearComputed: true, isPersisted: false)
                    : c.copyWith(computedExpression: v.trim()),
              ),
            ),
            if (c.isComputed)
              _check(
                'designer.prop.persisted.$id',
                'Is Persisted',
                c.isPersisted,
                (v) => update(c.copyWith(isPersisted: v)),
              ),
          ],
        ),
      ],
    );
  }

  static String _parenthesize(String text) =>
      text.startsWith('(') && text.endsWith(')') ? text : '($text)';

  static Widget _check(
    String key,
    String label,
    bool value,
    ValueChanged<bool> onChanged,
  ) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Checkbox(
        key: Key(key),
        value: value,
        onChanged: (v) => onChanged(v ?? false),
      ),
      Text(label, style: const TextStyle(fontSize: 12.5)),
    ],
  );
}
