import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_scripting/sqlserver_scripting.dart';

import 'table_designer_controller.dart';
import '../widgets/dialog_size.dart';

// ------------------------------------------------------------ helpers

class _ListEditorDialog extends StatelessWidget {
  const _ListEditorDialog({
    super.key,
    required this.title,
    required this.items,
    required this.selected,
    required this.onSelect,
    required this.onAdd,
    required this.onDelete,
    required this.editor,
    required this.onOk,
  });

  final String title;
  final List<String> items;
  final int? selected;
  final ValueChanged<int> onSelect;
  final VoidCallback onAdd;
  final VoidCallback? onDelete;
  final Widget editor;
  final VoidCallback onOk;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text(title),
      contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      content: SizedBox(
        width: dialogWidth(context, 760),
        height: dialogHeight(context, 440),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: dialogWidth(context, 760) < 560 ? 130 : 220,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: Container(
                      decoration: BoxDecoration(
                        border: Border.all(color: scheme.outlineVariant),
                      ),
                      child: ListView(
                        children: [
                          for (var i = 0; i < items.length; i++)
                            ListTile(
                              key: Key('dialog.item.$i'),
                              dense: true,
                              selected: selected == i,
                              title: Text(
                                items[i],
                                overflow: TextOverflow.ellipsis,
                              ),
                              onTap: () => onSelect(i),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      OutlinedButton(
                        key: const Key('dialog.add'),
                        onPressed: onAdd,
                        child: const Text('Add'),
                      ),
                      OutlinedButton(
                        key: const Key('dialog.delete'),
                        onPressed: onDelete,
                        child: const Text('Delete'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Expanded(child: SingleChildScrollView(child: editor)),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('dialog.ok'),
          onPressed: onOk,
          child: const Text('OK'),
        ),
      ],
    );
  }
}

Widget _field(
  String key,
  String label,
  String value,
  ValueChanged<String> onChanged, {
  int maxLines = 1,
}) => Padding(
  padding: const EdgeInsets.only(bottom: 10),
  child: TextFormField(
    key: Key(key),
    initialValue: value,
    maxLines: maxLines,
    style: const TextStyle(fontSize: 13),
    decoration: InputDecoration(
      labelText: label,
      isDense: true,
      border: const OutlineInputBorder(),
    ),
    onChanged: onChanged,
  ),
);

Widget _checkbox(String key, String label, bool value, ValueChanged<bool> f) =>
    CheckboxListTile(
      key: Key(key),
      dense: true,
      contentPadding: EdgeInsets.zero,
      controlAffinity: ListTileControlAffinity.leading,
      title: Text(label),
      value: value,
      onChanged: (v) => f(v ?? false),
    );

String _uniqueName(String base, Iterable<String> taken) {
  final lower = {for (final t in taken) t.toLowerCase()};
  if (!lower.contains(base.toLowerCase())) return base;
  for (var i = 1; ; i++) {
    if (!lower.contains('${base}_$i'.toLowerCase())) return '${base}_$i';
  }
}

/// Editable list of (column, descending) pairs.
class _KeyColumnsEditor extends StatelessWidget {
  const _KeyColumnsEditor({
    required this.prefix,
    required this.available,
    required this.columns,
    required this.onChanged,
    this.withOrder = true,
  });

  final String prefix;
  final List<String> available;
  final List<IndexColumn> columns;
  final ValueChanged<List<IndexColumn>> onChanged;
  final bool withOrder;

  @override
  Widget build(BuildContext context) {
    final unused = [
      for (final a in available)
        if (!columns.any((c) => c.name.toLowerCase() == a.toLowerCase())) a,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < columns.length; i++)
          Row(
            children: [
              Expanded(
                flex: 3,
                child: Text(columns[i].name, overflow: TextOverflow.ellipsis),
              ),
              if (withOrder)
                Flexible(
                  flex: 2,
                  child: DropdownButton<bool>(
                    key: Key('$prefix.order.$i'),
                    value: columns[i].descending,
                    isDense: true,
                    isExpanded: true,
                    items: const [
                      DropdownMenuItem(value: false, child: Text('ASC')),
                      DropdownMenuItem(value: true, child: Text('DESC')),
                    ],
                    onChanged: (v) {
                      final next = [...columns];
                      next[i] = IndexColumn(
                        columns[i].name,
                        descending: v ?? false,
                      );
                      onChanged(next);
                    },
                  ),
                ),
              IconButton(
                tooltip: 'Remove',
                iconSize: 16,
                icon: const Icon(Icons.close),
                onPressed: () => onChanged([...columns]..removeAt(i)),
              ),
            ],
          ),
        if (unused.isNotEmpty)
          Align(
            alignment: Alignment.centerLeft,
            child: PopupMenuButton<String>(
              key: Key('$prefix.addColumn'),
              tooltip: 'Add column',
              itemBuilder: (_) => [
                for (final u in unused) PopupMenuItem(value: u, child: Text(u)),
              ],
              onSelected: (name) => onChanged([...columns, IndexColumn(name)]),
              child: const Padding(
                padding: EdgeInsets.symmetric(vertical: 6),
                child: Text('+ Add column'),
              ),
            ),
          ),
      ],
    );
  }
}

// ------------------------------------------------------ keys & indexes

enum _KeyKind { primaryKey, uniqueKey, plainIndex }

class _KeyItem {
  _KeyItem({
    required this.kind,
    required this.name,
    required this.columns,
    this.included = const [],
    this.clustered = false,
    this.unique = false,
    this.filter,
    this.columnstore = false,
  });

  _KeyKind kind;
  String name;
  List<IndexColumn> columns;
  List<String> included;
  bool clustered;
  bool unique;
  String? filter;
  bool columnstore;

  String get label => switch (kind) {
    _KeyKind.primaryKey => '$name (Primary Key)',
    _KeyKind.uniqueKey => '$name (Unique Key)',
    _KeyKind.plainIndex => name,
  };
}

/// "Indexes/Keys": primary key, unique constraints and indexes.
Future<void> showKeysAndIndexesDialog(
  BuildContext context,
  TableDesignerController d,
) async {
  final t = d.table;
  final items = <_KeyItem>[
    if (t.primaryKey != null)
      _KeyItem(
        kind: _KeyKind.primaryKey,
        name: t.primaryKey!.name,
        columns: t.primaryKey!.columns,
        clustered: t.primaryKey!.isClustered,
      ),
    for (final u in t.uniqueConstraints)
      _KeyItem(
        kind: _KeyKind.uniqueKey,
        name: u.name,
        columns: u.columns,
        clustered: u.isClustered,
      ),
    for (final i in t.indexes)
      _KeyItem(
        kind: _KeyKind.plainIndex,
        name: i.name,
        columns: i.keyColumns,
        included: i.includedColumns,
        clustered: i.isClustered,
        unique: i.isUnique,
        filter: i.filter,
        columnstore: i.isColumnstore,
      ),
  ];
  await showDialog<void>(
    context: context,
    builder: (context) => _KeysDialog(controller: d, items: items),
  );
}

class _KeysDialog extends StatefulWidget {
  const _KeysDialog({required this.controller, required this.items});

  final TableDesignerController controller;
  final List<_KeyItem> items;

  @override
  State<_KeysDialog> createState() => _KeysDialogState();
}

class _KeysDialogState extends State<_KeysDialog> {
  late final List<_KeyItem> items = widget.items;
  late int? selected = items.isEmpty ? null : 0;
  String? error;

  List<String> get _columns => [
    for (final c in widget.controller.table.columns) c.name,
  ];

  void _add() {
    setState(() {
      items.add(
        _KeyItem(
          kind: _KeyKind.plainIndex,
          name: _uniqueName(
            'IX_${widget.controller.table.name}',
            items.map((i) => i.name),
          ),
          columns: const [],
        ),
      );
      selected = items.length - 1;
    });
  }

  void _ok() {
    final pks = items.where((i) => i.kind == _KeyKind.primaryKey).toList();
    String? problem;
    if (pks.length > 1) problem = 'A table can have only one primary key.';
    if (items.where((i) => i.clustered).length > 1) {
      problem = 'A table can have only one clustered index.';
    }
    for (final i in items) {
      if (i.name.trim().isEmpty) problem = 'Every key and index needs a name.';
      if (i.columns.isEmpty && !i.columnstore) {
        problem = '"${i.name}" needs at least one column.';
      }
    }
    if (problem != null) {
      setState(() => error = problem);
      return;
    }
    KeyConstraint key(_KeyItem i) => KeyConstraint(
      name: i.name.trim(),
      columns: i.columns,
      isPrimaryKey: i.kind == _KeyKind.primaryKey,
      isClustered: i.clustered,
    );
    final d = widget.controller;
    final pk = pks.isEmpty ? null : key(pks.first);
    d.setKeysAndIndexes(
      primaryKey: pk,
      uniqueConstraints: [
        for (final i in items)
          if (i.kind == _KeyKind.uniqueKey) key(i),
      ],
      indexes: [
        for (final i in items)
          if (i.kind == _KeyKind.plainIndex)
            IndexDefinition(
              name: i.name.trim(),
              keyColumns: i.columns,
              includedColumns: i.included,
              isUnique: i.unique,
              isClustered: i.clustered,
              isColumnstore: i.columnstore,
              filter: (i.filter ?? '').trim().isEmpty ? null : i.filter!.trim(),
            ),
      ],
    );
    if (pk != null) d.setPrimaryKey([for (final c in pk.columns) c.name]);
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final s = selected;
    final item = s == null ? null : items[s];
    return _ListEditorDialog(
      key: const Key('designer.keysDialog'),
      title: 'Indexes/Keys',
      items: [for (final i in items) i.label],
      selected: selected,
      onSelect: (i) => setState(() => selected = i),
      onAdd: _add,
      onDelete: s == null
          ? null
          : () => setState(() {
              items.removeAt(s);
              selected = items.isEmpty ? null : 0;
            }),
      onOk: _ok,
      editor: item == null
          ? const Text('Add an index or key.')
          : Column(
              key: ValueKey(item),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                _field(
                  'keys.name',
                  '(Name)',
                  item.name,
                  (v) => setState(() => item.name = v),
                ),
                DropdownButtonFormField<_KeyKind>(
                  key: const Key('keys.type'),
                  isExpanded: true,
                  initialValue: item.kind,
                  decoration: const InputDecoration(
                    labelText: 'Type',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  items: const [
                    DropdownMenuItem(
                      value: _KeyKind.primaryKey,
                      child: Text('Primary Key'),
                    ),
                    DropdownMenuItem(
                      value: _KeyKind.uniqueKey,
                      child: Text('Unique Key'),
                    ),
                    DropdownMenuItem(
                      value: _KeyKind.plainIndex,
                      child: Text('Index'),
                    ),
                  ],
                  onChanged: (v) => setState(() => item.kind = v ?? item.kind),
                ),
                const SizedBox(height: 10),
                const Text('Columns'),
                _KeyColumnsEditor(
                  prefix: 'keys.columns',
                  available: _columns,
                  columns: item.columns,
                  onChanged: (v) => setState(() => item.columns = v),
                ),
                if (item.kind == _KeyKind.plainIndex) ...[
                  const SizedBox(height: 10),
                  const Text('Included columns'),
                  _KeyColumnsEditor(
                    prefix: 'keys.included',
                    available: [
                      for (final c in _columns)
                        if (!item.columns.any(
                          (k) => k.name.toLowerCase() == c.toLowerCase(),
                        ))
                          c,
                    ],
                    withOrder: false,
                    columns: [for (final c in item.included) IndexColumn(c)],
                    onChanged: (v) => setState(
                      () => item.included = [for (final c in v) c.name],
                    ),
                  ),
                  _checkbox(
                    'keys.unique',
                    'Is Unique',
                    item.unique,
                    (v) => setState(() => item.unique = v),
                  ),
                  _field(
                    'keys.filter',
                    'Filter expression',
                    item.filter ?? '',
                    (v) => item.filter = v,
                  ),
                ],
                _checkbox(
                  'keys.clustered',
                  'Create As Clustered',
                  item.clustered,
                  (v) => setState(() => item.clustered = v),
                ),
              ],
            ),
    );
  }
}

// ------------------------------------------------------- foreign keys

class _FkItem {
  _FkItem({
    required this.name,
    required this.columns,
    required this.referencedSchema,
    required this.referencedTable,
    required this.referencedColumns,
    this.onDelete = ReferentialAction.noAction,
    this.onUpdate = ReferentialAction.noAction,
    this.enforced = true,
  });

  String name;
  List<String> columns;
  String referencedSchema;
  String referencedTable;
  List<String> referencedColumns;
  ReferentialAction onDelete;
  ReferentialAction onUpdate;
  bool enforced;
}

/// "Foreign Key Relationships".
Future<void> showForeignKeysDialog(
  BuildContext context,
  TableDesignerController d,
) async {
  final items = [
    for (final f in d.table.foreignKeys)
      _FkItem(
        name: f.name,
        columns: [...f.columns],
        referencedSchema: f.referencedSchema,
        referencedTable: f.referencedTable,
        referencedColumns: [...f.referencedColumns],
        onDelete: f.onDelete,
        onUpdate: f.onUpdate,
        enforced: !f.isDisabled,
      ),
  ];
  await showDialog<void>(
    context: context,
    builder: (context) => _FkDialog(controller: d, items: items),
  );
}

class _FkDialog extends StatefulWidget {
  const _FkDialog({required this.controller, required this.items});

  final TableDesignerController controller;
  final List<_FkItem> items;

  @override
  State<_FkDialog> createState() => _FkDialogState();
}

class _FkDialogState extends State<_FkDialog> {
  late final List<_FkItem> items = widget.items;
  late int? selected = items.isEmpty ? null : 0;
  String? error;

  List<String> get _columns => [
    for (final c in widget.controller.table.columns) c.name,
  ];

  void _ok() {
    for (final f in items) {
      if (f.name.trim().isEmpty || f.referencedTable.trim().isEmpty) {
        setState(() => error = 'Every relationship needs a name and a table.');
        return;
      }
      if (f.columns.isEmpty ||
          f.columns.length != f.referencedColumns.length ||
          f.referencedColumns.any((c) => c.trim().isEmpty)) {
        setState(
          () => error =
              '"${f.name}": map each foreign key column to a primary key '
              'column.',
        );
        return;
      }
    }
    widget.controller.setForeignKeys([
      for (final f in items)
        ForeignKeyDefinition(
          name: f.name.trim(),
          columns: f.columns,
          referencedSchema: f.referencedSchema.trim().isEmpty
              ? 'dbo'
              : f.referencedSchema.trim(),
          referencedTable: f.referencedTable.trim(),
          referencedColumns: [for (final c in f.referencedColumns) c.trim()],
          onDelete: f.onDelete,
          onUpdate: f.onUpdate,
          isDisabled: !f.enforced,
        ),
    ]);
    Navigator.pop(context);
  }

  Widget _action(
    String key,
    String label,
    ReferentialAction value,
    ValueChanged<ReferentialAction> onChanged,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: DropdownButtonFormField<ReferentialAction>(
        key: Key(key),
        isExpanded: true,
        initialValue: value,
        decoration: InputDecoration(
          labelText: label,
          isDense: true,
          border: const OutlineInputBorder(),
        ),
        items: [
          for (final a in ReferentialAction.values)
            DropdownMenuItem(value: a, child: Text(a.sql)),
        ],
        onChanged: (v) => onChanged(v ?? value),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = selected;
    final item = s == null ? null : items[s];
    return _ListEditorDialog(
      key: const Key('designer.fkDialog'),
      title: 'Foreign Key Relationships',
      items: [for (final f in items) f.name],
      selected: selected,
      onSelect: (i) => setState(() => selected = i),
      onAdd: () => setState(() {
        items.add(
          _FkItem(
            name: _uniqueName(
              'FK_${widget.controller.table.name}',
              items.map((f) => f.name),
            ),
            columns: [],
            referencedSchema: 'dbo',
            referencedTable: '',
            referencedColumns: [],
          ),
        );
        selected = items.length - 1;
      }),
      onDelete: s == null
          ? null
          : () => setState(() {
              items.removeAt(s);
              selected = items.isEmpty ? null : 0;
            }),
      onOk: _ok,
      editor: item == null
          ? const Text('Add a relationship.')
          : Column(
              key: ValueKey(item),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                _field('fk.name', '(Name)', item.name, (v) => item.name = v),
                Row(
                  children: [
                    SizedBox(
                      width: 110,
                      child: _field(
                        'fk.refSchema',
                        'Primary schema',
                        item.referencedSchema,
                        (v) => item.referencedSchema = v,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _field(
                        'fk.refTable',
                        'Primary key table',
                        item.referencedTable,
                        (v) => item.referencedTable = v,
                      ),
                    ),
                  ],
                ),
                const Text('Columns (foreign key → primary key)'),
                for (var i = 0; i < item.columns.length; i++)
                  Row(
                    children: [
                      Expanded(child: Text(item.columns[i])),
                      const Text('→  '),
                      Expanded(
                        child: TextFormField(
                          key: Key('fk.refColumn.$i'),
                          initialValue: i < item.referencedColumns.length
                              ? item.referencedColumns[i]
                              : '',
                          decoration: const InputDecoration(
                            isDense: true,
                            hintText: 'Primary key column',
                          ),
                          onChanged: (v) {
                            while (item.referencedColumns.length <= i) {
                              item.referencedColumns.add('');
                            }
                            item.referencedColumns[i] = v;
                          },
                        ),
                      ),
                      IconButton(
                        iconSize: 16,
                        icon: const Icon(Icons.close),
                        onPressed: () => setState(() {
                          item.columns.removeAt(i);
                          if (i < item.referencedColumns.length) {
                            item.referencedColumns.removeAt(i);
                          }
                        }),
                      ),
                    ],
                  ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: PopupMenuButton<String>(
                    key: const Key('fk.addColumn'),
                    tooltip: 'Add column',
                    itemBuilder: (_) => [
                      for (final c in _columns)
                        if (!item.columns.contains(c))
                          PopupMenuItem(value: c, child: Text(c)),
                    ],
                    onSelected: (c) => setState(() {
                      item.columns.add(c);
                      item.referencedColumns.add('');
                    }),
                    child: const Padding(
                      padding: EdgeInsets.symmetric(vertical: 6),
                      child: Text('+ Add column'),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                _action(
                  'fk.onDelete',
                  'Delete Rule',
                  item.onDelete,
                  (v) => item.onDelete = v,
                ),
                _action(
                  'fk.onUpdate',
                  'Update Rule',
                  item.onUpdate,
                  (v) => item.onUpdate = v,
                ),
                _checkbox(
                  'fk.enforce',
                  'Enforce Foreign Key Constraint',
                  item.enforced,
                  (v) => setState(() => item.enforced = v),
                ),
              ],
            ),
    );
  }
}

// --------------------------------------------------- check constraints

class _CheckItem {
  _CheckItem(this.name, this.definition, this.enabled);
  String name;
  String definition;
  bool enabled;
}

/// "Check Constraints".
Future<void> showCheckConstraintsDialog(
  BuildContext context,
  TableDesignerController d,
) async {
  final items = [
    for (final c in d.table.checkConstraints)
      _CheckItem(c.name, c.definition, !c.isDisabled),
  ];
  await showDialog<void>(
    context: context,
    builder: (context) => _ChecksDialog(controller: d, items: items),
  );
}

class _ChecksDialog extends StatefulWidget {
  const _ChecksDialog({required this.controller, required this.items});

  final TableDesignerController controller;
  final List<_CheckItem> items;

  @override
  State<_ChecksDialog> createState() => _ChecksDialogState();
}

class _ChecksDialogState extends State<_ChecksDialog> {
  late final List<_CheckItem> items = widget.items;
  late int? selected = items.isEmpty ? null : 0;
  String? error;

  void _ok() {
    for (final c in items) {
      if (c.name.trim().isEmpty || c.definition.trim().isEmpty) {
        setState(
          () =>
              error = 'Every check constraint needs a name and an expression.',
        );
        return;
      }
    }
    widget.controller.setCheckConstraints([
      for (final c in items)
        CheckConstraintDefinition(
          name: c.name.trim(),
          definition: _parenthesize(c.definition.trim()),
          isDisabled: !c.enabled,
        ),
    ]);
    Navigator.pop(context);
  }

  static String _parenthesize(String text) =>
      text.startsWith('(') && text.endsWith(')') ? text : '($text)';

  @override
  Widget build(BuildContext context) {
    final s = selected;
    final item = s == null ? null : items[s];
    return _ListEditorDialog(
      key: const Key('designer.checksDialog'),
      title: 'Check Constraints',
      items: [for (final c in items) c.name],
      selected: selected,
      onSelect: (i) => setState(() => selected = i),
      onAdd: () => setState(() {
        items.add(
          _CheckItem(
            _uniqueName(
              'CK_${widget.controller.table.name}',
              items.map((c) => c.name),
            ),
            '',
            true,
          ),
        );
        selected = items.length - 1;
      }),
      onDelete: s == null
          ? null
          : () => setState(() {
              items.removeAt(s);
              selected = items.isEmpty ? null : 0;
            }),
      onOk: _ok,
      editor: item == null
          ? const Text('Add a check constraint.')
          : Column(
              key: ValueKey(item),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                _field('check.name', '(Name)', item.name, (v) => item.name = v),
                _field(
                  'check.expression',
                  'Expression',
                  item.definition,
                  (v) => item.definition = v,
                  maxLines: 3,
                ),
                _checkbox(
                  'check.enabled',
                  'Enforce For INSERTs And UPDATEs',
                  item.enabled,
                  (v) => setState(() => item.enabled = v),
                ),
              ],
            ),
    );
  }
}
