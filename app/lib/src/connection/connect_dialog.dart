import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_tds/sqlserver_tds.dart';

import '../data/database_session.dart';
import '../data/providers.dart';
import '../workspace/connected_server.dart';
import '../workspace/workspace.dart';
import 'connection_profile.dart';

/// Shows the "Connect to Server" dialog. On success the server is added to
/// the Object Explorer and returned.
Future<ConnectedServer?> showConnectDialog(BuildContext context, WidgetRef ref) async {
  final server = await showDialog<ConnectedServer>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const ConnectDialog(),
  );
  if (server != null) ref.read(workspaceProvider.notifier).addServer(server);
  return server;
}

class ConnectDialog extends ConsumerStatefulWidget {
  const ConnectDialog({super.key});

  @override
  ConsumerState<ConnectDialog> createState() => _ConnectDialogState();
}

class _ConnectDialogState extends ConsumerState<ConnectDialog> {
  final _formKey = GlobalKey<FormState>();
  final _server = TextEditingController();
  final _login = TextEditingController();
  final _password = TextEditingController();
  final _token = TextEditingController();
  final _database = TextEditingController();
  final _timeout = TextEditingController(text: '15');

  AuthKind _auth = AuthKind.sqlServer;
  EncryptMode _encrypt = EncryptMode.mandatory;
  bool _trust = false;
  bool _connecting = false;
  String? _error;
  List<ConnectionProfile> _recent = const [];

  @override
  void initState() {
    super.initState();
    ref.read(recentConnectionsStoreProvider).load().then((recent) {
      if (!mounted) return;
      setState(() => _recent = recent);
      if (recent.isNotEmpty && _server.text.isEmpty) _apply(recent.first);
    });
  }

  @override
  void dispose() {
    for (final c in [_server, _login, _password, _token, _database, _timeout]) {
      c.dispose();
    }
    super.dispose();
  }

  void _apply(ConnectionProfile p) {
    setState(() {
      _server.text = p.server;
      _auth = p.authKind.available ? p.authKind : AuthKind.sqlServer;
      _login.text = p.userName;
      _database.text = p.database ?? '';
      _encrypt = p.encrypt;
      _trust = p.trustServerCertificate;
      _timeout.text = '${p.connectTimeoutSeconds}';
      _password.clear();
      _token.clear();
      _error = null;
    });
  }

  ConnectionProfile _profile() => ConnectionProfile(
        server: _server.text.trim(),
        authKind: _auth,
        userName: _auth.usesLogin ? _login.text.trim() : '',
        database: _database.text.trim().isEmpty ? null : _database.text.trim(),
        encrypt: _encrypt,
        trustServerCertificate: _trust,
        connectTimeoutSeconds: int.tryParse(_timeout.text.trim()) ?? 15,
      );

  Future<void> _connect() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final profile = _profile();
    final options = profile.toOptions(
      password: _password.text,
      accessToken: _token.text,
    );
    setState(() {
      _connecting = true;
      _error = null;
    });
    try {
      final session = await ref.read(sessionFactoryProvider).open(options);
      await ref.read(recentConnectionsStoreProvider).remember(profile);
      if (!mounted) {
        await session.close();
        return;
      }
      final server = ConnectedServer(
        id: ref.read(workspaceProvider.notifier).newServerId(),
        profile: profile,
        options: options,
        explorerSession: session,
      );
      Navigator.of(context).pop(server);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _connecting = false;
        _error = describeError(e);
      });
    }
  }

  String? _required(String? v, String what) =>
      (v == null || v.trim().isEmpty) ? '$what is required.' : null;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    const gap = SizedBox(height: 12);

    return AlertDialog(
      title: const Text('Connect to Server'),
      scrollable: true,
      content: SizedBox(
        width: 460,
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                key: const Key('connect.server'),
                controller: _server,
                autofocus: true,
                enabled: !_connecting,
                decoration: InputDecoration(
                  labelText: 'Server name',
                  hintText: r'host, host,port or host\instance',
                  suffixIcon: _recent.isEmpty
                      ? null
                      : PopupMenuButton<ConnectionProfile>(
                          tooltip: 'Recent connections',
                          icon: const Icon(Icons.history),
                          onSelected: _apply,
                          itemBuilder: (_) => [
                            for (final p in _recent)
                              PopupMenuItem(value: p, child: Text(p.displayName)),
                          ],
                        ),
                ),
                validator: (v) => _required(v, 'Server name'),
                onFieldSubmitted: (_) => _connect(),
              ),
              gap,
              DropdownButtonFormField<AuthKind>(
                key: const Key('connect.auth'),
                initialValue: _auth,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Authentication'),
                items: [
                  for (final kind in AuthKind.values)
                    DropdownMenuItem(
                      value: kind,
                      enabled: kind.available,
                      child: Text(
                        kind.available ? kind.label : '${kind.label} — coming soon',
                        overflow: TextOverflow.ellipsis,
                        style: kind.available
                            ? null
                            : TextStyle(color: theme.disabledColor),
                      ),
                    ),
                ],
                onChanged: _connecting
                    ? null
                    : (v) => setState(() => _auth = v ?? AuthKind.sqlServer),
              ),
              if (_auth.usesLogin) ...[
                gap,
                TextFormField(
                  key: const Key('connect.login'),
                  controller: _login,
                  enabled: !_connecting,
                  decoration: const InputDecoration(labelText: 'Login'),
                  validator: (v) => _required(v, 'Login'),
                ),
              ],
              if (_auth.usesPassword) ...[
                gap,
                TextFormField(
                  key: const Key('connect.password'),
                  controller: _password,
                  enabled: !_connecting,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: 'Password'),
                  onFieldSubmitted: (_) => _connect(),
                ),
              ],
              if (_auth.usesToken) ...[
                gap,
                TextFormField(
                  key: const Key('connect.token'),
                  controller: _token,
                  enabled: !_connecting,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'Access token',
                    helperText: 'Token for https://database.windows.net/ '
                        '(e.g. az account get-access-token --resource '
                        'https://database.windows.net/)',
                    helperMaxLines: 3,
                  ),
                  validator: (v) => _required(v, 'Access token'),
                ),
              ],
              gap,
              TextFormField(
                key: const Key('connect.database'),
                controller: _database,
                enabled: !_connecting,
                decoration: const InputDecoration(
                  labelText: 'Database',
                  hintText: '<default>',
                ),
              ),
              gap,
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<EncryptMode>(
                      key: const Key('connect.encrypt'),
                      initialValue: _encrypt,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Encrypt'),
                      items: const [
                        DropdownMenuItem(
                            value: EncryptMode.optional, child: Text('Optional')),
                        DropdownMenuItem(
                            value: EncryptMode.mandatory, child: Text('Mandatory')),
                        DropdownMenuItem(
                            value: EncryptMode.strict,
                            child: Text('Strict (TDS 8.0)')),
                      ],
                      onChanged: _connecting
                          ? null
                          : (v) => setState(() => _encrypt = v ?? EncryptMode.mandatory),
                    ),
                  ),
                  const SizedBox(width: 12),
                  SizedBox(
                    width: 130,
                    child: TextFormField(
                      key: const Key('connect.timeout'),
                      controller: _timeout,
                      enabled: !_connecting,
                      keyboardType: TextInputType.number,
                      decoration:
                          const InputDecoration(labelText: 'Timeout (s)'),
                      validator: (v) {
                        final n = int.tryParse(v?.trim() ?? '');
                        return (n == null || n < 1 || n > 600)
                            ? '1–600 seconds'
                            : null;
                      },
                    ),
                  ),
                ],
              ),
              CheckboxListTile(
                key: const Key('connect.trust'),
                value: _trust,
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text('Trust server certificate'),
                onChanged:
                    _connecting ? null : (v) => setState(() => _trust = v ?? false),
              ),
              if (_error != null)
                Container(
                  key: const Key('connect.error'),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: scheme.errorContainer,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: SelectableText(
                    _error!,
                    style: TextStyle(color: scheme.onErrorContainer),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          key: const Key('connect.submit'),
          onPressed: _connecting ? null : _connect,
          icon: _connecting
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.power),
          label: Text(_connecting ? 'Connecting…' : 'Connect'),
        ),
      ],
    );
  }
}
