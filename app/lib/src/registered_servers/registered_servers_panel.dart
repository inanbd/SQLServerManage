import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../auth/entra_auth.dart';
import '../connection/connect_dialog.dart';
import '../connection/connection_profile.dart';
import '../connection/connection_service.dart';
import '../data/database_session.dart';
import '../shell/sidebar.dart';
import '../workspace/connected_server.dart';
import '../workspace/workspace.dart';
import 'registered_servers_controller.dart';
import 'registered_servers_store.dart';

/// Opens the New/Edit Server Registration dialog and saves the result.
Future<void> showRegisterServerDialog(
  BuildContext context,
  WidgetRef ref, {
  ConnectionProfile? profile,
  String? groupId,
  RegisteredServer? editing,
}) async {
  final notifier = ref.read(registeredServersProvider.notifier);
  final data = await ref.read(registeredServersProvider.future);
  if (!context.mounted) return;
  final currentGroup = editing == null
      ? groupId
      : notifier.groupOf(editing.id) ?? groupId;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final result = await showDialog<RegistrationResult>(
    context: context,
    barrierDismissible: false,
    builder: (_) => ConnectDialog(
      mode: ConnectDialogMode.register,
      title: editing == null ? null : 'Edit Server Registration',
      initialProfile: editing?.profile ?? profile,
      registrationName: editing?.name,
      registrationDescription: editing?.description,
      groups: [for (final g in data.groups) (g.id, g.name)],
      initialGroupId: currentGroup,
    ),
  );
  if (result == null) return;
  if (editing == null) {
    await notifier.addServer(
      result.groupId,
      result.profile,
      name: result.name,
      description: result.description,
    );
  } else {
    // A changed identity leaves the old secret orphaned: remove it.
    if (editing.profile.secretKey != result.profile.secretKey) {
      await ref.read(connectionServiceProvider).forgetSecret(editing.profile);
    }
    await notifier.updateServer(
      editing.copyWith(
        name: result.name,
        description: result.description,
        profile: result.profile,
      ),
    );
    if (currentGroup != result.groupId) {
      await notifier.moveServer(editing.id, result.groupId);
    }
  }
  final warning = result.warning;
  if (warning != null) {
    messenger?.showSnackBar(SnackBar(content: Text(warning)));
  }
}

/// Connects a registered server: silently when the saved secret or cached
/// Entra sign-in suffices, otherwise through the prefilled Connect dialog.
Future<ConnectedServer?> connectRegistered(
  BuildContext context,
  WidgetRef ref,
  RegisteredServer registration,
) async {
  final service = ref.read(connectionServiceProvider);
  final profile = registration.profile;
  final secret = await service.loadSecret(profile);
  if (!context.mounted) return null;

  Future<ConnectedServer?> viaDialog([String? message]) async {
    final server = await showConnectDialog(
      context,
      ref,
      initialProfile: profile,
      initialSecret: secret,
      initialError: message,
    );
    if (server != null) {
      ref.read(sidebarTabProvider.notifier).show(SidebarTab.objectExplorer);
    }
    return server;
  }

  final needsInput =
      profile.authKind.usesToken ||
      (profile.authKind.hasRememberableSecret && secret == null);
  if (needsInput) return viaDialog();

  final messenger = ScaffoldMessenger.maybeOf(context);
  messenger?.showSnackBar(
    SnackBar(
      content: Text('Connecting to ${registration.name}…'),
      duration: const Duration(seconds: 2),
    ),
  );
  try {
    final outcome = await service.connect(
      profile,
      ConnectSecrets.forKind(profile.authKind, secret ?? ''),
      interaction: EntraInteraction.none,
      silentOnly: true,
    );
    ref.read(workspaceProvider.notifier).addServer(outcome.server);
    ref.read(sidebarTabProvider.notifier).show(SidebarTab.objectExplorer);
    final warning = outcome.warning;
    if (warning != null) {
      messenger?.showSnackBar(SnackBar(content: Text(warning)));
    }
    return outcome.server;
  } on EntraInteractionRequired {
    if (!context.mounted) return null;
    return viaDialog('Sign in to Microsoft Entra ID to connect.');
  } catch (e) {
    if (!context.mounted) return null;
    return viaDialog(describeError(e));
  }
}

/// SSMS-style Registered Servers: saved connections in groups.
class RegisteredServersPanel extends ConsumerStatefulWidget {
  const RegisteredServersPanel({super.key, this.onCommandRun});

  /// Called after a command connected or opened something (closes the
  /// drawer on narrow layouts).
  final VoidCallback? onCommandRun;

  @override
  ConsumerState<RegisteredServersPanel> createState() =>
      _RegisteredServersPanelState();
}

class _RegisteredServersPanelState
    extends ConsumerState<RegisteredServersPanel> {
  final _collapsed = <String>{};
  String? _selected;

  RegisteredServersNotifier get _notifier =>
      ref.read(registeredServersProvider.notifier);

  Future<String?> _prompt(String title, String label, [String initial = '']) =>
      showDialog<String>(
        context: context,
        builder: (_) =>
            _PromptDialog(title: title, label: label, initial: initial),
      );

  Future<bool> _confirm(String title, String text) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('confirm.ok'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  Future<void> _newGroup() async {
    final name = await _prompt('New Server Group', 'Group name');
    if (name != null && name.trim().isNotEmpty) await _notifier.addGroup(name);
  }

  Future<void> _connect(RegisteredServer s) async {
    final server = await connectRegistered(context, ref, s);
    if (server != null) widget.onCommandRun?.call();
  }

  Future<void> _groupMenu(ServerGroup g, Offset at) async {
    final choice = await _menu(at, [
      ('register', 'New Server Registration…'),
      ('newGroup', 'New Server Group…'),
      null,
      ('rename', 'Rename'),
      ('delete', 'Delete'),
    ]);
    if (!mounted) return;
    switch (choice) {
      case 'register':
        await showRegisterServerDialog(context, ref, groupId: g.id);
      case 'newGroup':
        await _newGroup();
      case 'rename':
        final name = await _prompt('Rename Group', 'Group name', g.name);
        if (name != null && name.trim().isNotEmpty) {
          await _notifier.renameGroup(g.id, name);
        }
      case 'delete':
        final ok = await _confirm(
          'Delete Group',
          'Delete "${g.name}" and its ${g.servers.length} registration(s)?',
        );
        if (ok) {
          for (final s in g.servers) {
            await ref.read(connectionServiceProvider).forgetSecret(s.profile);
          }
          await _notifier.deleteGroup(g.id);
        }
    }
  }

  Future<void> _serverMenu(
    RegisteredServer s,
    List<ServerGroup> groups,
    Offset at,
  ) async {
    final currentGroup = _notifier.groupOf(s.id);
    final choice = await _menu(at, [
      ('connect', 'Connect (Object Explorer)'),
      ('query', 'New Query'),
      null,
      ('edit', 'Properties…'),
      for (final g in groups)
        if (g.id != currentGroup) ('move:${g.id}', 'Move to ${g.name}'),
      null,
      ('delete', 'Delete'),
    ]);
    if (!mounted || choice == null) return;
    if (choice.startsWith('move:')) {
      await _notifier.moveServer(s.id, choice.substring(5));
      return;
    }
    switch (choice) {
      case 'connect':
        await _connect(s);
      case 'query':
        final server = await connectRegistered(context, ref, s);
        if (server != null) {
          ref.read(workspaceProvider.notifier).newQuery(server);
          widget.onCommandRun?.call();
        }
      case 'edit':
        await showRegisterServerDialog(context, ref, editing: s);
      case 'delete':
        final ok = await _confirm(
          'Delete Registration',
          'Delete the registration "${s.name}"?',
        );
        if (ok) {
          await ref.read(connectionServiceProvider).forgetSecret(s.profile);
          await _notifier.deleteServer(s.id);
        }
    }
  }

  Future<String?> _menu(Offset at, List<(String, String)?> items) {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    return showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        at & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      items: [
        for (final item in items)
          if (item == null)
            const PopupMenuDivider()
          else
            PopupMenuItem(value: item.$1, height: 32, child: Text(item.$2)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(registeredServersProvider);
    final scheme = Theme.of(context).colorScheme;
    final textStyle = Theme.of(context).textTheme.bodySmall
        ?.copyWith(fontSize: 12.5);

    Widget toolbar = Padding(
      padding: const EdgeInsets.fromLTRB(4, 2, 4, 2),
      child: Row(
        children: [
          IconButton(
            key: const Key('registered.newGroup'),
            tooltip: 'New server group',
            icon: const Icon(Icons.create_new_folder_outlined, size: 18),
            onPressed: _newGroup,
          ),
          IconButton(
            key: const Key('registered.register'),
            tooltip: 'New server registration',
            icon: const Icon(Icons.add_link, size: 18),
            onPressed: () => showRegisterServerDialog(context, ref),
          ),
        ],
      ),
    );

    final body = async.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(child: Text(describeError(e))),
      data: (data) {
        final rows = <Widget>[];
        for (final g in data.groups) {
          final collapsed = _collapsed.contains(g.id);
          rows.add(
            _Row(
              key: ValueKey('group:${g.id}'),
              depth: 0,
              icon: collapsed ? Icons.folder : Icons.folder_open,
              iconColor: const Color(0xFFDCA94A),
              chevron: collapsed ? Icons.chevron_right : Icons.expand_more,
              label: '${g.name} (${g.servers.length})',
              style: textStyle,
              selected: false,
              onTap: () => setState(
                () =>
                    collapsed ? _collapsed.remove(g.id) : _collapsed.add(g.id),
              ),
              onMenu: (at) => _groupMenu(g, at),
            ),
          );
          if (collapsed) continue;
          for (final s in g.servers) {
            rows.add(
              _Row(
                key: ValueKey('server:${s.id}'),
                depth: 1,
                icon: Icons.dns,
                iconColor: scheme.primary,
                label: s.name,
                tooltip: [
                  s.profile.displayName,
                  if (s.description.isNotEmpty) s.description,
                ].join('\n'),
                style: textStyle,
                selected: _selected == s.id,
                onTap: () => setState(() => _selected = s.id),
                onDoubleTap: () => _connect(s),
                onMenu: (at) {
                  setState(() => _selected = s.id);
                  _serverMenu(s, data.groups, at);
                },
              ),
            );
          }
        }
        if (data.groups.every((g) => g.servers.isEmpty)) {
          rows.add(
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  Text(
                    'No registered servers.',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: () => showRegisterServerDialog(context, ref),
                    icon: const Icon(Icons.add_link),
                    label: const Text('Register server…'),
                  ),
                ],
              ),
            ),
          );
        }
        return ListView(
          padding: const EdgeInsets.symmetric(vertical: 4),
          children: rows,
        );
      },
    );

    return Material(
      color: scheme.surfaceContainerLow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          toolbar,
          const Divider(),
          Expanded(child: body),
        ],
      ),
    );
  }
}

/// Single text field dialog. Owns its controller so it outlives the
/// route's exit animation.
class _PromptDialog extends StatefulWidget {
  const _PromptDialog({
    required this.title,
    required this.label,
    required this.initial,
  });

  final String title;
  final String label;
  final String initial;

  @override
  State<_PromptDialog> createState() => _PromptDialogState();
}

class _PromptDialogState extends State<_PromptDialog> {
  late final _controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        key: const Key('prompt.field'),
        controller: _controller,
        autofocus: true,
        decoration: InputDecoration(labelText: widget.label),
        onSubmitted: (v) => Navigator.of(context).pop(v),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('prompt.ok'),
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: const Text('OK'),
        ),
      ],
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    super.key,
    required this.depth,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    required this.onMenu,
    this.iconColor,
    this.chevron,
    this.style,
    this.tooltip,
    this.onDoubleTap,
  });

  final int depth;
  final IconData icon;
  final Color? iconColor;
  final IconData? chevron;
  final String label;
  final String? tooltip;
  final TextStyle? style;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onDoubleTap;
  final void Function(Offset globalPosition) onMenu;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget row = Container(
      height: 26,
      color: selected ? scheme.secondaryContainer : null,
      padding: EdgeInsets.only(left: 6.0 + depth * 18, right: 4),
      child: Row(
        children: [
          SizedBox(
            width: 16,
            child: chevron == null ? null : Icon(chevron, size: 16),
          ),
          const SizedBox(width: 4),
          Icon(icon, size: 16, color: iconColor),
          const SizedBox(width: 6),
          Expanded(
            child: Text(label, overflow: TextOverflow.ellipsis, style: style),
          ),
          Builder(
            builder: (context) => InkWell(
              customBorder: const CircleBorder(),
              onTap: () {
                final box = context.findRenderObject() as RenderBox;
                onMenu(box.localToGlobal(box.size.center(Offset.zero)));
              },
              child: const Padding(
                padding: EdgeInsets.all(2),
                child: Icon(Icons.more_vert, size: 16),
              ),
            ),
          ),
        ],
      ),
    );
    if (tooltip != null) {
      row = Tooltip(
        message: tooltip!,
        waitDuration: const Duration(seconds: 1),
        child: row,
      );
    }
    return GestureDetector(
      onSecondaryTapDown: (d) => onMenu(d.globalPosition),
      onLongPressStart: (d) => onMenu(d.globalPosition),
      child: InkWell(onTap: onTap, onDoubleTap: onDoubleTap, child: row),
    );
  }
}
