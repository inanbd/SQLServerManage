import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_scripting/sqlserver_scripting.dart';

import '../data/database_session.dart';
import '../data/providers.dart';
import '../files/file_service.dart';
import '../workspace/connected_server.dart';
import '../workspace/workspace.dart';
import 'scripting_service.dart';
import '../widgets/dialog_size.dart';

/// Where the wizard puts the script.
enum ScriptOutput {
  newQuery('Open in new query window'),
  file('Save to file'),
  clipboard('Copy to clipboard');

  const ScriptOutput(this.label);
  final String label;
}

/// Everything the user chose in the wizard.
class GenerateScriptsChoices {
  ScriptContent content = ScriptContent.schemaOnly;
  bool ifNotExists = false;
  bool includeIndexes = true;
  bool includeForeignKeys = true;
  bool includeCheckConstraints = true;
  bool includeDefaults = true;
  bool includeTriggers = true;
  bool includeDescriptions = true;
  bool includeCollation = true;
  bool useDatabase = true;
  bool includeDrops = false;
  ScriptOutput output = ScriptOutput.newQuery;
  String? filePath;

  GenerateScriptsOptions toOptions(String database) => GenerateScriptsOptions(
    content: content,
    includeDrops: includeDrops,
    scriptOptions: ScriptOptions(
      ifNotExists: ifNotExists,
      includeIndexes: includeIndexes,
      includeForeignKeys: includeForeignKeys,
      includeCheckConstraints: includeCheckConstraints,
      includeDefaults: includeDefaults,
      includeTriggers: includeTriggers,
      includeDescriptions: includeDescriptions,
      includeCollation: includeCollation,
      useDatabase: useDatabase ? database : null,
    ),
  );
}

/// Plural group labels for the object tree.
String _groupLabel(ScriptableObjectType t) => switch (t) {
  ScriptableObjectType.table => 'Tables',
  ScriptableObjectType.view => 'Views',
  ScriptableObjectType.procedure => 'Stored Procedures',
  ScriptableObjectType.scalarFunction => 'Scalar-valued Functions',
  ScriptableObjectType.tableFunction => 'Table-valued Functions',
  ScriptableObjectType.trigger => 'DML Triggers',
  ScriptableObjectType.schema => 'Schemas',
  ScriptableObjectType.sequence => 'Sequences',
  ScriptableObjectType.synonym => 'Synonyms',
  ScriptableObjectType.userDefinedType => 'User-Defined Data Types',
};

/// Tasks → Generate Scripts… for [database].
Future<void> showGenerateScriptsWizard(
  BuildContext context,
  WidgetRef ref,
  ConnectedServer server,
  String database,
) => showDialog<void>(
  context: context,
  barrierDismissible: false,
  builder: (_) => GenerateScriptsWizard(server: server, database: database),
);

enum _Step { objects, options, summary, progress }

class GenerateScriptsWizard extends ConsumerStatefulWidget {
  const GenerateScriptsWizard({
    super.key,
    required this.server,
    required this.database,
  });

  final ConnectedServer server;
  final String database;

  @override
  ConsumerState<GenerateScriptsWizard> createState() =>
      _GenerateScriptsWizardState();
}

class _GenerateScriptsWizardState extends ConsumerState<GenerateScriptsWizard> {
  _Step step = _Step.objects;
  final choices = GenerateScriptsChoices();

  List<ObjectRef>? objects;
  String? loadError;
  bool wholeDatabase = true;
  final Set<ObjectRef> selected = {};

  // Progress.
  int done = 0;
  int total = 0;
  ObjectRef? current;
  bool running = false;
  bool finished = false;
  String? runError;
  String? resultMessage;
  GenerateScriptsCancel? _cancel;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<DatabaseSession> _session() => widget.server.databaseSession(
    ref.read(sessionFactoryProvider),
    widget.database,
  );

  Future<void> _load() async {
    try {
      final session = await _session();
      final list = await ref
          .read(scriptingServiceProvider)
          .listObjects(session);
      if (!mounted) return;
      setState(() {
        objects = list;
        selected.addAll(list);
      });
    } catch (e) {
      if (mounted) setState(() => loadError = describeError(e));
    }
  }

  List<ObjectRef> get _chosen => wholeDatabase
      ? (objects ?? const [])
      : [
          for (final o in objects ?? const <ObjectRef>[])
            if (selected.contains(o)) o,
        ];

  Future<void> _next() async {
    switch (step) {
      case _Step.objects:
        setState(() => step = _Step.options);
      case _Step.options:
        if (choices.output == ScriptOutput.file) {
          final path = await ref.read(fileServiceProvider).pickSavePath(
            '${widget.database}.sql',
            [FileTypeFilter.sql],
          );
          if (path == null) return;
          choices.filePath = path;
        }
        setState(() => step = _Step.summary);
      case _Step.summary:
        setState(() => step = _Step.progress);
        await _run();
      case _Step.progress:
        if (mounted) Navigator.pop(context);
    }
  }

  void _back() {
    setState(() {
      step = switch (step) {
        _Step.options => _Step.objects,
        _Step.summary => _Step.options,
        _ => step,
      };
    });
  }

  Future<void> _run() async {
    final objectsToScript = _chosen;
    final cancel = _cancel = GenerateScriptsCancel();
    setState(() {
      running = true;
      finished = false;
      runError = null;
      done = 0;
      total = objectsToScript.length;
    });
    try {
      final session = await _session();
      final script = await ref
          .read(scriptingServiceProvider)
          .generateScripts(
            session,
            objectsToScript,
            options: choices.toOptions(widget.database),
            cancel: cancel,
            onProgress: (d, t, o) {
              if (!mounted) return;
              setState(() {
                done = d;
                total = t;
                current = o;
              });
            },
          );
      if (cancel.isCancelled) throw const ScriptingCancelled();
      switch (choices.output) {
        case ScriptOutput.newQuery:
          ref
              .read(workspaceProvider.notifier)
              .newQuery(widget.server, database: widget.database, text: script);
          resultMessage = 'The script was opened in a new query window.';
        case ScriptOutput.file:
          await ref
              .read(fileServiceProvider)
              .writeText(choices.filePath!, script);
          resultMessage = 'The script was saved to ${choices.filePath}.';
        case ScriptOutput.clipboard:
          await Clipboard.setData(ClipboardData(text: script));
          resultMessage = 'The script was copied to the clipboard.';
      }
      done = total;
    } on ScriptingCancelled {
      runError = 'Scripting was cancelled.';
    } catch (e) {
      runError = describeError(e);
    } finally {
      if (mounted) {
        setState(() {
          running = false;
          finished = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = switch (step) {
      _Step.objects => 'Choose Objects',
      _Step.options => 'Set Scripting Options',
      _Step.summary => 'Summary',
      _Step.progress => 'Save Scripts',
    };
    return AlertDialog(
      key: const Key('gs.dialog'),
      title: Text('Generate Scripts – ${widget.database}: $title'),
      content: SizedBox(
        width: dialogWidth(context, 640),
        height: dialogHeight(context, 440),
        child: _content(context),
      ),
      actions: [
        if (step == _Step.options || step == _Step.summary)
          TextButton(
            key: const Key('gs.back'),
            onPressed: _back,
            child: const Text('< Previous'),
          ),
        if (step != _Step.progress)
          FilledButton(
            key: const Key('gs.next'),
            onPressed: _canAdvance ? _next : null,
            child: Text(step == _Step.summary ? 'Next >' : 'Next >'),
          ),
        if (step == _Step.progress && running)
          TextButton(
            key: const Key('gs.stop'),
            onPressed: () => _cancel?.cancel(),
            child: const Text('Cancel'),
          ),
        if (step == _Step.progress && !running)
          FilledButton(
            key: const Key('gs.finish'),
            onPressed: () => Navigator.pop(context),
            child: const Text('Finish'),
          ),
        if (step != _Step.progress)
          TextButton(
            key: const Key('gs.cancel'),
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
      ],
    );
  }

  bool get _canAdvance {
    if (step == _Step.objects) {
      return objects != null && _chosen.isNotEmpty;
    }
    return true;
  }

  Widget _content(BuildContext context) => switch (step) {
    _Step.objects => _objectsStep(context),
    _Step.options => _optionsStep(context),
    _Step.summary => _summaryStep(context),
    _Step.progress => _progressStep(context),
  };

  Widget _objectsStep(BuildContext context) {
    if (loadError != null) {
      return Center(
        child: SelectableText(loadError!, key: const Key('gs.loadError')),
      );
    }
    final list = objects;
    if (list == null) return const Center(child: CircularProgressIndicator());
    final groups = <ScriptableObjectType, List<ObjectRef>>{};
    for (final o in list) {
      groups.putIfAbsent(o.type, () => []).add(o);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RadioGroup<bool>(
          groupValue: wholeDatabase,
          onChanged: (v) => setState(() => wholeDatabase = v ?? true),
          child: const Column(
            children: [
              RadioListTile<bool>(
                key: Key('gs.whole'),
                dense: true,
                value: true,
                title: Text('Script entire database and all database objects'),
              ),
              RadioListTile<bool>(
                key: Key('gs.specific'),
                dense: true,
                value: false,
                title: Text('Select specific database objects'),
              ),
            ],
          ),
        ),
        const Divider(),
        Expanded(
          child: wholeDatabase
              ? Center(
                  child: Text(
                    '${list.length} objects will be scripted.',
                    key: const Key('gs.wholeCount'),
                  ),
                )
              : ListView(
                  children: [
                    for (final entry in groups.entries)
                      ExpansionTile(
                        key: Key('gs.group.${entry.key.name}'),
                        dense: true,
                        initiallyExpanded: true,
                        leading: Checkbox(
                          key: Key('gs.groupCheck.${entry.key.name}'),
                          tristate: true,
                          value: entry.value.every(selected.contains)
                              ? true
                              : (entry.value.any(selected.contains)
                                    ? null
                                    : false),
                          onChanged: (v) => setState(() {
                            final all = entry.value.every(selected.contains);
                            if (all) {
                              selected.removeAll(entry.value);
                            } else {
                              selected.addAll(entry.value);
                            }
                          }),
                        ),
                        title: Text(_groupLabel(entry.key)),
                        children: [
                          for (final o in entry.value)
                            CheckboxListTile(
                              key: Key('gs.object.${o.schema}.${o.name}'),
                              dense: true,
                              controlAffinity: ListTileControlAffinity.leading,
                              title: Text(
                                o.type == ScriptableObjectType.schema
                                    ? o.name
                                    : '${o.schema}.${o.name}',
                              ),
                              value: selected.contains(o),
                              onChanged: (v) => setState(() {
                                if (v ?? false) {
                                  selected.add(o);
                                } else {
                                  selected.remove(o);
                                }
                              }),
                            ),
                        ],
                      ),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _optionsStep(BuildContext context) {
    final c = choices;
    Widget check(String key, String label, bool value, ValueChanged<bool> f) =>
        CheckboxListTile(
          key: Key('gs.opt.$key'),
          dense: true,
          controlAffinity: ListTileControlAffinity.leading,
          title: Text(label),
          value: value,
          onChanged: (v) => setState(() => f(v ?? false)),
        );
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DropdownButtonFormField<ScriptContent>(
            key: const Key('gs.content'),
            isExpanded: true,
            initialValue: c.content,
            decoration: const InputDecoration(
              labelText: 'Types of data to script',
              border: OutlineInputBorder(),
              isDense: true,
            ),
            items: const [
              DropdownMenuItem(
                value: ScriptContent.schemaOnly,
                child: Text('Schema only'),
              ),
              DropdownMenuItem(
                value: ScriptContent.dataOnly,
                child: Text('Data only'),
              ),
              DropdownMenuItem(
                value: ScriptContent.schemaAndData,
                child: Text('Schema and data'),
              ),
            ],
            onChanged: (v) => setState(() => c.content = v ?? c.content),
          ),
          const SizedBox(height: 8),
          check(
            'ifNotExists',
            'Check for object existence (IF NOT EXISTS)',
            c.ifNotExists,
            (v) => c.ifNotExists = v,
          ),
          check(
            'drops',
            'Script DROP before CREATE',
            c.includeDrops,
            (v) => c.includeDrops = v,
          ),
          check(
            'useDatabase',
            'Script USE DATABASE',
            c.useDatabase,
            (v) => c.useDatabase = v,
          ),
          check(
            'indexes',
            'Script indexes',
            c.includeIndexes,
            (v) => c.includeIndexes = v,
          ),
          check(
            'foreignKeys',
            'Script foreign keys',
            c.includeForeignKeys,
            (v) => c.includeForeignKeys = v,
          ),
          check(
            'checks',
            'Script check constraints',
            c.includeCheckConstraints,
            (v) => c.includeCheckConstraints = v,
          ),
          check(
            'defaults',
            'Script defaults',
            c.includeDefaults,
            (v) => c.includeDefaults = v,
          ),
          check(
            'triggers',
            'Script triggers',
            c.includeTriggers,
            (v) => c.includeTriggers = v,
          ),
          check(
            'descriptions',
            'Script extended properties (descriptions)',
            c.includeDescriptions,
            (v) => c.includeDescriptions = v,
          ),
          check(
            'collation',
            'Script collation',
            c.includeCollation,
            (v) => c.includeCollation = v,
          ),
          const Divider(),
          const Text('Output'),
          RadioGroup<ScriptOutput>(
            groupValue: c.output,
            onChanged: (v) => setState(() => c.output = v ?? c.output),
            child: Column(
              children: [
                for (final o in ScriptOutput.values)
                  RadioListTile<ScriptOutput>(
                    key: Key('gs.output.${o.name}'),
                    dense: true,
                    value: o,
                    title: Text(o.label),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _summaryStep(BuildContext context) {
    final c = choices;
    final chosen = _chosen;
    final content = switch (c.content) {
      ScriptContent.schemaOnly => 'Schema only',
      ScriptContent.dataOnly => 'Data only',
      ScriptContent.schemaAndData => 'Schema and data',
    };
    final lines = [
      'Server: ${widget.server.profile.server}',
      'Database: ${widget.database}',
      'Objects: ${wholeDatabase ? 'entire database' : ''}(${chosen.length})',
      'Types of data to script: $content',
      if (c.ifNotExists) 'Check for object existence',
      if (c.includeDrops) 'Script DROP before CREATE',
      if (c.useDatabase) 'Script USE DATABASE',
      'Output: ${c.output.label}${c.filePath == null || c.output != ScriptOutput.file ? '' : ' (${c.filePath})'}',
    ];
    return ListView(
      key: const Key('gs.summary'),
      children: [
        for (final l in lines)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Text(l),
          ),
        const SizedBox(height: 8),
        const Text('Click Next to generate the script.'),
      ],
    );
  }

  Widget _progressStep(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final value = total == 0 ? null : done / total;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LinearProgressIndicator(
          key: const Key('gs.progress'),
          value: finished ? 1 : value,
        ),
        const SizedBox(height: 10),
        Text(
          running
              ? 'Scripting ${current == null ? '' : '${current!.schema}.${current!.name}'} '
                    '($done of $total)'
              : (runError == null ? 'Done.' : 'Stopped.'),
          key: const Key('gs.status'),
        ),
        const SizedBox(height: 10),
        if (runError != null)
          SelectableText(
            runError!,
            key: const Key('gs.error'),
            style: TextStyle(color: scheme.error),
          ),
        if (resultMessage != null && runError == null)
          Text(resultMessage!, key: const Key('gs.result')),
      ],
    );
  }
}
