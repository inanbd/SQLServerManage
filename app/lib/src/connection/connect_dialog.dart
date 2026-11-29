import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_entra/sqlserver_entra.dart';
import 'package:sqlserver_tds/sqlserver_tds.dart';

import '../auth/entra_auth.dart';
import '../data/database_session.dart';
import '../data/providers.dart';
import '../workspace/connected_server.dart';
import '../workspace/workspace.dart';
import 'connection_profile.dart';
import 'connection_service.dart';

/// Shows the "Connect to Server" dialog. On success the server is added to
/// the Object Explorer and returned.
///
/// [initialProfile]/[initialSecret] prefill the dialog (Registered Servers,
/// reconnects); [initialError] explains why it was shown.
Future<ConnectedServer?> showConnectDialog(
  BuildContext context,
  WidgetRef ref, {
  ConnectionProfile? initialProfile,
  String? initialSecret,
  String? initialError,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final outcome = await showDialog<ConnectOutcome>(
    context: context,
    barrierDismissible: false,
    builder: (_) => ConnectDialog(
      initialProfile: initialProfile,
      initialSecret: initialSecret,
      initialError: initialError,
    ),
  );
  if (outcome == null) return null;
  ref.read(workspaceProvider.notifier).addServer(outcome.server);
  final warning = outcome.warning;
  if (warning != null) {
    messenger?.showSnackBar(SnackBar(content: Text(warning)));
  }
  return outcome.server;
}

/// What the dialog returns in [ConnectDialogMode.register] mode.
class RegistrationResult {
  const RegistrationResult({
    required this.profile,
    required this.name,
    required this.description,
    required this.groupId,
    this.warning,
  });

  final ConnectionProfile profile;
  final String name;
  final String description;
  final String groupId;

  /// Non-fatal problem saving the secret.
  final String? warning;
}

enum ConnectDialogMode { connect, register }

/// Connect to Server / New Server Registration dialog.
class ConnectDialog extends ConsumerStatefulWidget {
  const ConnectDialog({
    super.key,
    this.mode = ConnectDialogMode.connect,
    this.initialProfile,
    this.initialSecret,
    this.initialError,
    this.registrationName,
    this.registrationDescription,
    this.groups = const [],
    this.initialGroupId,
    this.title,
  });

  final ConnectDialogMode mode;
  final ConnectionProfile? initialProfile;
  final String? initialSecret;
  final String? initialError;

  // Register mode only.
  final String? registrationName;
  final String? registrationDescription;

  /// `(id, name)` of the groups a registration can go in.
  final List<(String, String)> groups;
  final String? initialGroupId;
  final String? title;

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
  final _tenant = TextEditingController();
  final _clientId = TextEditingController();
  final _name = TextEditingController();
  final _description = TextEditingController();

  AuthKind _auth = AuthKind.sqlServer;
  EncryptMode _encrypt = EncryptMode.mandatory;
  bool _trust = false;
  bool _remember = false;
  bool _busy = false;
  String? _error;
  String? _notice;
  String? _groupId;
  List<ConnectionProfile> _recent = const [];

  // Entra sign-in progress.
  EntraCancellation? _cancellation;
  DeviceCodeInfo? _deviceCode;
  bool _waitingForBrowser = false;

  bool get _registering => widget.mode == ConnectDialogMode.register;

  @override
  void initState() {
    super.initState();
    _error = widget.initialError;
    _groupId =
        widget.initialGroupId ??
        (widget.groups.isEmpty ? null : widget.groups.first.$1);
    _name.text = widget.registrationName ?? '';
    _description.text = widget.registrationDescription ?? '';
    final initial = widget.initialProfile;
    if (initial != null) {
      _apply(initial, secret: widget.initialSecret, keepError: true);
    }
    if (!_registering) {
      ref.read(recentConnectionsStoreProvider).load().then((recent) {
        if (!mounted) return;
        setState(() => _recent = recent);
        if (initial == null && recent.isNotEmpty && _server.text.isEmpty) {
          _apply(recent.first);
        }
      });
    }
  }

  @override
  void dispose() {
    _cancellation?.cancel();
    for (final c in [
      _server,
      _login,
      _password,
      _token,
      _database,
      _timeout,
      _tenant,
      _clientId,
      _name,
      _description,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  List<AuthKind> get _availableKinds {
    final platform = ref.read(hostPlatformProvider);
    return [
      for (final k in AuthKind.values)
        if (k.isSupportedOn(platform)) k,
    ];
  }

  void _apply(ConnectionProfile p, {String? secret, bool keepError = false}) {
    setState(() {
      _server.text = p.server;
      _auth = _availableKinds.contains(p.authKind)
          ? p.authKind
          : AuthKind.sqlServer;
      _login.text = p.userName;
      _database.text = p.database ?? '';
      _encrypt = p.encrypt;
      _trust = p.trustServerCertificate;
      _timeout.text = '${p.connectTimeoutSeconds}';
      _tenant.text = p.tenant ?? '';
      _clientId.text = p.clientId ?? '';
      _remember = p.rememberSecret;
      _password.text = secret ?? '';
      _token.clear();
      if (!keepError) _error = null;
    });
    if (secret == null && p.rememberSecret) {
      ref.read(connectionServiceProvider).loadSecret(p).then((stored) {
        if (!mounted || stored == null || _server.text != p.server) return;
        setState(() => _password.text = stored);
      });
    }
  }

  ConnectionProfile _profile() {
    String? opt(TextEditingController c) =>
        c.text.trim().isEmpty ? null : c.text.trim();
    return ConnectionProfile(
      server: _server.text.trim(),
      authKind: _auth,
      userName: _auth.usesLogin ? _login.text.trim() : '',
      database: opt(_database),
      encrypt: _encrypt,
      trustServerCertificate: _trust,
      connectTimeoutSeconds: int.tryParse(_timeout.text.trim()) ?? 15,
      tenant: _auth.usesEntraConfig ? opt(_tenant) : null,
      clientId: _auth.usesEntraConfig ? opt(_clientId) : null,
      rememberSecret: _auth.hasRememberableSecret && _remember,
    );
  }

  ConnectSecrets _secrets() => ConnectSecrets(
    password: _auth.usesPassword ? _password.text : '',
    clientSecret: _auth.usesClientSecret ? _password.text : '',
    accessToken: _auth.usesToken ? _token.text : '',
  );

  EntraInteraction _interaction() => EntraInteraction(
    openBrowser: (uri) async {
      if (mounted) setState(() => _waitingForBrowser = true);
      await ref.read(browserLauncherProvider)(uri);
    },
    showDeviceCode: (info) {
      if (mounted) setState(() => _deviceCode = info);
    },
  );

  void _startBusy() {
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
      _deviceCode = null;
      _waitingForBrowser = false;
      _cancellation = EntraCancellation();
    });
  }

  void _endBusy({String? error, String? notice}) {
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = error;
      _notice = notice;
      _deviceCode = null;
      _waitingForBrowser = false;
      _cancellation = null;
    });
  }

  Future<void> _connect() async {
    if (_registering) return _save();
    if (_busy || !(_formKey.currentState?.validate() ?? false)) return;
    _startBusy();
    try {
      final outcome = await ref
          .read(connectionServiceProvider)
          .connect(
            _profile(),
            _secrets(),
            interaction: _interaction(),
            cancellation: _cancellation,
          );
      if (!mounted) {
        await outcome.server.dispose();
        return;
      }
      Navigator.of(context).pop(outcome);
    } on EntraAuthCancelled {
      _endBusy(notice: 'Sign-in cancelled.');
    } catch (e) {
      _endBusy(error: describeError(e));
    }
  }

  Future<void> _test() async {
    if (_busy || !(_formKey.currentState?.validate() ?? false)) return;
    _startBusy();
    try {
      await ref
          .read(connectionServiceProvider)
          .test(
            _profile(),
            _secrets(),
            interaction: _interaction(),
            cancellation: _cancellation,
          );
      _endBusy(notice: 'Connection test succeeded.');
    } on EntraAuthCancelled {
      _endBusy(notice: 'Sign-in cancelled.');
    } catch (e) {
      _endBusy(error: describeError(e));
    }
  }

  Future<void> _save() async {
    if (_busy || !(_formKey.currentState?.validate() ?? false)) return;
    final groupId = _groupId;
    if (groupId == null) {
      setState(() => _error = 'Choose a server group.');
      return;
    }
    final profile = _profile();
    final warning = await ref
        .read(connectionServiceProvider)
        .saveSecret(profile, _secrets().rememberable(profile.authKind));
    if (!mounted) return;
    Navigator.of(context).pop(
      RegistrationResult(
        profile: profile,
        name: _name.text.trim().isEmpty ? profile.server : _name.text.trim(),
        description: _description.text.trim(),
        groupId: groupId,
        warning: warning,
      ),
    );
  }

  void _cancel() {
    final c = _cancellation;
    if (c != null && (_deviceCode != null || _waitingForBrowser)) {
      c.cancel(); // stop the sign-in, keep the dialog open
      return;
    }
    c?.cancel();
    Navigator.of(context).pop();
  }

  String? _required(String? v, String what) =>
      (v == null || v.trim().isEmpty) ? '$what is required.' : null;

  String? _validateLogin(String? v) {
    if (!_auth.requiresLogin) return null;
    final missing = _required(
      v,
      _auth == AuthKind.ntlm ? 'User name' : 'Login',
    );
    if (missing != null) return missing;
    if (_auth == AuthKind.ntlm && !v!.contains('\\') && !v.contains('@')) {
      return r'Use DOMAIN\user or user@domain.';
    }
    return null;
  }

  String? _validateTenant(String? v) {
    if (_auth != AuthKind.entraServicePrincipal) return null;
    final t = v?.trim().toLowerCase() ?? '';
    if (t.isEmpty) return 'Tenant is required for a service principal.';
    if (t == 'organizations' || t == 'common' || t == 'consumers') {
      return 'Use the tenant id or domain, not "$t".';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    const gap = SizedBox(height: 12);
    final enabled = !_busy;

    final loginLabel = switch (_auth) {
      AuthKind.ntlm => 'User name',
      AuthKind.entraInteractive ||
      AuthKind.entraDeviceCode => 'User name (optional)',
      _ => 'Login',
    };
    final loginHint = switch (_auth) {
      AuthKind.ntlm => r'DOMAIN\user',
      AuthKind.entraInteractive ||
      AuthKind.entraDeviceCode => 'alice@contoso.com',
      _ => null,
    };

    return AlertDialog(
      title: Text(
        widget.title ??
            (_registering ? 'New Server Registration' : 'Connect to Server'),
      ),
      scrollable: true,
      content: SizedBox(
        width: 480,
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_registering) ...[
                TextFormField(
                  key: const Key('register.name'),
                  controller: _name,
                  enabled: enabled,
                  decoration: const InputDecoration(
                    labelText: 'Registered server name',
                    hintText: 'Defaults to the server name',
                  ),
                ),
                gap,
                TextFormField(
                  key: const Key('register.description'),
                  controller: _description,
                  enabled: enabled,
                  decoration: const InputDecoration(labelText: 'Description'),
                ),
                gap,
                DropdownButtonFormField<String>(
                  key: const Key('register.group'),
                  initialValue: _groupId,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Server group'),
                  items: [
                    for (final (id, name) in widget.groups)
                      DropdownMenuItem(value: id, child: Text(name)),
                  ],
                  onChanged: enabled
                      ? (v) => setState(() => _groupId = v)
                      : null,
                ),
                gap,
              ],
              TextFormField(
                key: const Key('connect.server'),
                controller: _server,
                autofocus: !_registering,
                enabled: enabled,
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
                              PopupMenuItem(
                                value: p,
                                child: Text(p.displayName),
                              ),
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
                  for (final kind in _availableKinds)
                    DropdownMenuItem(
                      value: kind,
                      child: Text(kind.label, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: enabled
                    ? (v) => setState(() {
                        _auth = v ?? AuthKind.sqlServer;
                        _error = null;
                        _notice = null;
                      })
                    : null,
              ),
              if (_auth == AuthKind.entraServicePrincipal) ...[
                gap,
                TextFormField(
                  key: const Key('connect.clientId'),
                  controller: _clientId,
                  enabled: enabled,
                  decoration: const InputDecoration(
                    labelText: 'Application (client) ID',
                  ),
                  validator: (v) => _required(v, 'Application (client) ID'),
                ),
                gap,
                TextFormField(
                  key: const Key('connect.tenant'),
                  controller: _tenant,
                  enabled: enabled,
                  decoration: const InputDecoration(
                    labelText: 'Tenant',
                    hintText: 'contoso.onmicrosoft.com or tenant id',
                  ),
                  validator: _validateTenant,
                ),
              ],
              if (_auth.usesLogin) ...[
                gap,
                TextFormField(
                  key: const Key('connect.login'),
                  controller: _login,
                  enabled: enabled,
                  decoration: InputDecoration(
                    labelText: loginLabel,
                    hintText: loginHint,
                  ),
                  validator: _validateLogin,
                ),
              ],
              if (_auth.usesPassword || _auth.usesClientSecret) ...[
                gap,
                TextFormField(
                  key: const Key('connect.password'),
                  controller: _password,
                  enabled: enabled,
                  obscureText: true,
                  decoration: InputDecoration(
                    labelText: _auth.usesClientSecret
                        ? 'Client secret'
                        : 'Password',
                  ),
                  validator: _auth.usesClientSecret
                      ? (v) => _required(v, 'Client secret')
                      : null,
                  onFieldSubmitted: (_) => _connect(),
                ),
                CheckboxListTile(
                  key: const Key('connect.remember'),
                  value: _remember,
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Text(
                    _auth.usesClientSecret
                        ? 'Remember client secret'
                        : 'Remember password',
                  ),
                  subtitle: const Text('Stored in the system keychain'),
                  onChanged: enabled
                      ? (v) => setState(() => _remember = v ?? false)
                      : null,
                ),
              ],
              if (_auth.usesToken) ...[
                gap,
                TextFormField(
                  key: const Key('connect.token'),
                  controller: _token,
                  enabled: enabled,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'Access token',
                    helperText:
                        'Token for https://database.windows.net/ '
                        '(e.g. az account get-access-token --resource '
                        'https://database.windows.net/)',
                    helperMaxLines: 3,
                  ),
                  validator: (v) =>
                      _registering ? null : _required(v, 'Access token'),
                ),
              ],
              gap,
              TextFormField(
                key: const Key('connect.database'),
                controller: _database,
                enabled: enabled,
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
                          value: EncryptMode.optional,
                          child: Text('Optional'),
                        ),
                        DropdownMenuItem(
                          value: EncryptMode.mandatory,
                          child: Text('Mandatory'),
                        ),
                        DropdownMenuItem(
                          value: EncryptMode.strict,
                          child: Text('Strict (TDS 8.0)'),
                        ),
                      ],
                      onChanged: enabled
                          ? (v) => setState(
                              () => _encrypt = v ?? EncryptMode.mandatory,
                            )
                          : null,
                    ),
                  ),
                  const SizedBox(width: 12),
                  SizedBox(
                    width: 130,
                    child: TextFormField(
                      key: const Key('connect.timeout'),
                      controller: _timeout,
                      enabled: enabled,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Timeout (s)',
                      ),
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
                onChanged: enabled
                    ? (v) => setState(() => _trust = v ?? false)
                    : null,
              ),
              if (_auth.isEntraUserFlow)
                ExpansionTile(
                  key: const Key('connect.advanced'),
                  title: const Text('Advanced (Entra ID)'),
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: const EdgeInsets.only(bottom: 8),
                  initiallyExpanded:
                      _tenant.text.isNotEmpty || _clientId.text.isNotEmpty,
                  children: [
                    TextFormField(
                      key: const Key('connect.tenant'),
                      controller: _tenant,
                      enabled: enabled,
                      decoration: const InputDecoration(
                        labelText: 'Tenant',
                        hintText: EntraConfig.defaultTenant,
                        helperText:
                            'organizations, common, a tenant id or '
                            'a domain such as contoso.com',
                      ),
                    ),
                    gap,
                    TextFormField(
                      key: const Key('connect.clientId'),
                      controller: _clientId,
                      enabled: enabled,
                      decoration: const InputDecoration(
                        labelText: 'Client ID',
                        hintText: EntraConfig.defaultClientId,
                        helperText:
                            'Public client app registration '
                            '(redirect URI http://localhost)',
                      ),
                    ),
                  ],
                ),
              if (_deviceCode != null) _DeviceCodePanel(info: _deviceCode!),
              if (_waitingForBrowser && _deviceCode == null)
                const _Banner(
                  key: Key('connect.browserWait'),
                  icon: Icons.open_in_browser,
                  text: 'Complete the sign-in in your browser…',
                  busy: true,
                ),
              if (_notice != null)
                _Banner(
                  key: const Key('connect.notice'),
                  icon: Icons.info_outline,
                  text: _notice!,
                ),
              if (_error != null)
                Container(
                  key: const Key('connect.error'),
                  margin: const EdgeInsets.only(top: 8),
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
          key: const Key('connect.cancel'),
          onPressed: _cancel,
          child: Text(
            (_deviceCode != null || _waitingForBrowser)
                ? 'Cancel sign-in'
                : 'Cancel',
          ),
        ),
        if (_registering)
          OutlinedButton(
            key: const Key('register.test'),
            onPressed: _busy ? null : _test,
            child: const Text('Test'),
          ),
        FilledButton.icon(
          key: Key(_registering ? 'register.save' : 'connect.submit'),
          onPressed: _busy ? null : _connect,
          icon: _busy && !_registering
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(_registering ? Icons.save_outlined : Icons.power),
          label: Text(
            _registering ? 'Save' : (_busy ? 'Connecting…' : 'Connect'),
          ),
        ),
      ],
    );
  }
}

/// Device code instructions with copy/open buttons.
class _DeviceCodePanel extends ConsumerWidget {
  const _DeviceCodePanel({required this.info});

  final DeviceCodeInfo info;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final page = info.verificationUri.toString();
    return Container(
      key: const Key('connect.deviceCode'),
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'On any device, open',
            style: TextStyle(color: scheme.onSecondaryContainer),
          ),
          SelectableText(
            page,
            style: TextStyle(
              color: scheme.onSecondaryContainer,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'and enter the code',
            style: TextStyle(color: scheme.onSecondaryContainer),
          ),
          Row(
            children: [
              SelectableText(
                info.userCode,
                key: const Key('connect.userCode'),
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                  fontFamily: 'monospace',
                  letterSpacing: 2,
                  color: scheme.onSecondaryContainer,
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                key: const Key('connect.copyCode'),
                tooltip: 'Copy code',
                icon: const Icon(Icons.copy, size: 18),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: info.userCode));
                  ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                    const SnackBar(content: Text('Code copied.')),
                  );
                },
              ),
              IconButton(
                tooltip: 'Open sign-in page',
                icon: const Icon(Icons.open_in_new, size: 18),
                onPressed: () => ref
                    .read(browserLauncherProvider)(info.verificationUri)
                    .catchError((_) {}),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Waiting for you to finish signing in…',
                  style: TextStyle(color: scheme.onSecondaryContainer),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({
    super.key,
    required this.icon,
    required this.text,
    this.busy = false,
  });

  final IconData icon;
  final String text;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        children: [
          busy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(icon, size: 18),
          const SizedBox(width: 8),
          Expanded(child: Text(text)),
        ],
      ),
    );
  }
}
