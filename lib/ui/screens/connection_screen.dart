import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../controllers/connection_controller.dart';
import '../../models/connection_config.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';

class ConnectionScreen extends StatefulWidget {
  const ConnectionScreen({super.key});

  @override
  State<ConnectionScreen> createState() => _ConnectionScreenState();
}

class _ConnectionScreenState extends State<ConnectionScreen> {
  late final TextEditingController _label;
  late final TextEditingController _host;
  late final TextEditingController _port;
  late final TextEditingController _username;
  late final TextEditingController _password;
  late final TextEditingController _privateKey;
  late final TextEditingController _passphrase;
  bool _seeded = false;
  bool _obscurePassword = true;
  bool _obscurePassphrase = true;
  bool _remember = true;
  AuthMethod _authMethod = AuthMethod.password;
  ConnectionProtocol _protocol = ConnectionProtocol.sftp;

  static int _defaultPort(ConnectionProtocol protocol) => protocol == ConnectionProtocol.ftp ? 21 : 22;

  @override
  void initState() {
    super.initState();
    _label = TextEditingController();
    _host = TextEditingController();
    _port = TextEditingController(text: '22');
    _username = TextEditingController();
    _password = TextEditingController();
    _privateKey = TextEditingController();
    _passphrase = TextEditingController();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_seeded) return;
    _seeded = true;
    final c = context.read<ConnectionController>();
    final cfg = c.config;
    _label.text = cfg.label;
    _host.text = cfg.host;
    _protocol = cfg.protocol;
    _port.text = '${cfg.port}';
    _username.text = cfg.username;
    _authMethod = cfg.authMethod;
    _remember = cfg.rememberCredentials;
    _password.text = c.secrets.password ?? '';
    _privateKey.text = c.secrets.privateKeyPem ?? '';
    _passphrase.text = c.secrets.passphrase ?? '';
  }

  @override
  void dispose() {
    _label.dispose();
    _host.dispose();
    _port.dispose();
    _username.dispose();
    _password.dispose();
    _privateKey.dispose();
    _passphrase.dispose();
    super.dispose();
  }

  ConnectionConfig _buildConfig() {
    final port = int.tryParse(_port.text.trim()) ?? _defaultPort(_protocol);
    return ConnectionConfig(
      label: _label.text.trim().isEmpty ? 'My PS5' : _label.text.trim(),
      protocol: _protocol,
      host: _host.text.trim(),
      port: port.clamp(1, 65535),
      username: _username.text.trim(),
      authMethod: _protocol == ConnectionProtocol.ftp ? AuthMethod.password : _authMethod,
      pinnedHostKey: context.read<ConnectionController>().config.pinnedHostKey,
      rememberCredentials: _remember,
    );
  }

  void _selectProtocol(ConnectionController c, ConnectionProtocol next) {
    if (_protocol == next) return;
    final oldDefault = _defaultPort(_protocol).toString();
    setState(() {
      _protocol = next;
      if (_port.text.trim().isEmpty || _port.text.trim() == oldDefault) {
        _port.text = _defaultPort(next).toString();
      }
    });
    _pushDraft(c);
  }

  void _pushDraft(ConnectionController c) {
    final next = _buildConfig();
    c.updateConfig(next);
    c.updateSecrets(ConnectionSecrets(
      password: _password.text.isEmpty ? null : _password.text,
      privateKeyPem: _privateKey.text.trim().isEmpty ? null : _privateKey.text,
      passphrase: _passphrase.text.isEmpty ? null : _passphrase.text,
    ));
  }

  Future<void> _pickKeyFile(ConnectionController c) async {
    try {
      final picked = await FilePicker.pickFile(dialogTitle: 'Choose an SSH private key (OpenSSH / PEM)');
      if (picked == null) return;
      final bytes = await picked.readAsBytes();
      final text = utf8.decode(bytes, allowMalformed: false);
      if (!mounted) return;
      setState(() {
        _privateKey.text = text;
        _authMethod = AuthMethod.privateKey;
      });
      _pushDraft(c);
    } catch (e) {
      if (mounted) showSnack(context, 'Could not read the selected key file: $e', isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.watch<ConnectionController>();
    final state = c.state;
    final status = state.status;
    final statusColor = switch (status) {
      ConnectionStatus.connected => AppColors.secondary,
      ConnectionStatus.connecting || ConnectionStatus.reconnecting => AppColors.warning,
      ConnectionStatus.failed => AppColors.danger,
      ConnectionStatus.disconnected => AppColors.textMuted,
    };
    final statusLabel = switch (status) {
      ConnectionStatus.connected => 'Connected',
      ConnectionStatus.connecting => 'Connecting…',
      ConnectionStatus.reconnecting => 'Reconnecting… (attempt ${state.attempt})',
      ConnectionStatus.failed => 'Connection failed',
      ConnectionStatus.disconnected => 'Disconnected',
    };

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 40),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 980),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const PageHeader(
                title: 'SFTP / FTP Connection',
                subtitle: 'Connect to your PS5 over SFTP (SSH) or plain FTP to scan games and manage mods. Credentials stay on this device.',
              ),
              const SizedBox(height: 18),
              AppCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        IconTile(
                          icon: status == ConnectionStatus.connected ? Icons.lan_rounded : Icons.lan_outlined,
                          color: statusColor,
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Flexible(child: Text(c.config.label, style: Theme.of(context).textTheme.titleMedium, overflow: TextOverflow.ellipsis)),
                                  const SizedBox(width: 10),
                                  StatusPill(label: statusLabel, color: statusColor),
                                ],
                              ),
                              const SizedBox(height: 4),
                              Text(
                                c.config.isComplete
                                    ? '${c.config.effectiveUsername}@${c.config.endpoint} · ${c.config.protocolLabel}'
                                    : 'No endpoint configured yet',
                                style: const TextStyle(color: AppColors.textMuted, fontSize: 13),
                              ),
                            ],
                          ),
                        ),
                        if (c.config.isComplete)
                          status == ConnectionStatus.connected
                              ? OutlinedButton.icon(
                                  onPressed: c.busy ? null : () => c.disconnect(),
                                  icon: const Icon(Icons.link_off_rounded, size: 18),
                                  label: const Text('Disconnect'),
                                )
                              : FilledButton.icon(
                                  onPressed: c.busy ? null : () => c.connect(),
                                  icon: c.busy
                                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF0A0E17)))
                                      : const Icon(Icons.link_rounded, size: 18),
                                  label: Text(c.busy ? 'Connecting…' : 'Connect'),
                                ),
                      ],
                    ),
                    if (state.message != null && (status == ConnectionStatus.connected || status == ConnectionStatus.connecting || status == ConnectionStatus.reconnecting || status == ConnectionStatus.failed)) ...[
                      const SizedBox(height: 14),
                      CalloutBox(
                        message: state.message!,
                        kind: status == ConnectionStatus.connected
                            ? CalloutKind.success
                            : status == ConnectionStatus.failed
                                ? CalloutKind.danger
                                : CalloutKind.info,
                      ),
                    ],
                    if (c.error != null) ...[
                      const SizedBox(height: 12),
                      ErrorBanner(c.error!, title: 'Connection error', onDismiss: c.clearError),
                    ],
                    if (c.storageWarning != null) ...[
                      const SizedBox(height: 12),
                      CalloutBox(kind: CalloutKind.warning, title: 'Secure storage warning', message: c.storageWarning!),
                    ],
                    const SizedBox(height: 14),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        if (c.config.protocol == ConnectionProtocol.sftp && c.config.pinnedHostKey != null)
                          StatusPill(label: 'Host key pinned', color: AppColors.secondary, icon: Icons.verified_user_outlined),
                        if (c.config.protocol == ConnectionProtocol.sftp && c.config.pinnedHostKey != null)
                          TextButton.icon(
                            onPressed: () async {
                              final ok = await showConfirmDialog(
                                context,
                                title: 'Reset pinned host key?',
                                message: 'The next connection will trust whatever host key the PS5 presents. Only do this if you changed the PS5 or its SSH host keys.',
                                confirmLabel: 'Reset host key',
                                danger: true,
                              );
                              if (ok) await c.clearPinnedHostKey();
                            },
                            icon: const Icon(Icons.restart_alt_rounded, size: 17),
                            label: const Text('Reset pinned host key'),
                          ),
                        if (c.hasStoredCredentials)
                          TextButton.icon(
                            onPressed: () async {
                              final ok = await showConfirmDialog(
                                context,
                                title: 'Forget saved credentials?',
                                message: 'The password / private key stored in the system secure storage will be deleted from this device.',
                                confirmLabel: 'Forget credentials',
                                danger: true,
                              );
                              if (ok) {
                                await c.forgetCredentials();
                                _password.clear();
                                _privateKey.clear();
                                _passphrase.clear();
                              }
                            },
                            icon: const Icon(Icons.key_off_rounded, size: 17),
                            label: const Text('Forget saved credentials'),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              LayoutBuilder(builder: (context, constraints) {
                final wide = constraints.maxWidth >= 760;
                final form = _buildForm(c);
                final help = _buildHelp(c);
                if (!wide) {
                  return Column(children: [form, const SizedBox(height: 16), help]);
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 3, child: form),
                    const SizedBox(width: 16),
                    Expanded(flex: 2, child: help),
                  ],
                );
              }),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildForm(ConnectionController c) {
    final busy = c.busy || c.state.isConnected;
    final isFtp = _protocol == ConnectionProtocol.ftp;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Protocol', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 8),
          SegmentedButton<ConnectionProtocol>(
            segments: const [
              ButtonSegment(value: ConnectionProtocol.sftp, label: Text('SFTP (SSH)'), icon: Icon(Icons.terminal_rounded, size: 17)),
              ButtonSegment(value: ConnectionProtocol.ftp, label: Text('FTP'), icon: Icon(Icons.folder_shared_outlined, size: 17)),
            ],
            selected: {_protocol},
            onSelectionChanged: busy ? null : (selection) => _selectProtocol(c, selection.first),
            style: ButtonStyle(
              visualDensity: VisualDensity.compact,
              side: WidgetStateProperty.all(const BorderSide(color: AppColors.border)),
            ),
          ),
          const SizedBox(height: 18),
          SectionTitle(
            'Connection details',
            subtitle: isFtp
                ? 'Use the PS5 IP address and the FTP port (default 21). Leave username and password empty for anonymous FTP.'
                : 'Use the PS5 IP address and the SFTP (SSH) port (default 22).',
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                flex: 3,
                child: TextField(
                  controller: _host,
                  enabled: !busy,
                  decoration: const InputDecoration(labelText: 'Host / IP address', hintText: '192.168.1.50', prefixIcon: Icon(Icons.dns_outlined, size: 20)),
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  onChanged: (_) => _pushDraft(c),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _port,
                  enabled: !busy,
                  decoration: InputDecoration(labelText: 'Port', hintText: isFtp ? '21' : '22'),
                  keyboardType: TextInputType.number,
                  onChanged: (_) => _pushDraft(c),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _username,
            enabled: !busy,
            decoration: InputDecoration(
              labelText: isFtp ? 'Username (optional)' : 'Username',
              hintText: isFtp ? 'anonymous' : 'root',
              prefixIcon: const Icon(Icons.person_outline_rounded, size: 20),
            ),
            autocorrect: false,
            onChanged: (_) => _pushDraft(c),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _label,
            enabled: !busy,
            decoration: const InputDecoration(labelText: 'Profile label (optional)', hintText: 'Living room PS5', prefixIcon: Icon(Icons.label_outline_rounded, size: 20)),
            onChanged: (_) => _pushDraft(c),
          ),
          if (isFtp) ...[
            const SizedBox(height: 14),
            const CalloutBox(
              kind: CalloutKind.warning,
              title: 'Plain FTP is not encrypted',
              message: 'Credentials and files are sent in clear text on this connection. Use it only on your trusted local network. Leave username and password empty for anonymous FTP.',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _password,
              enabled: !busy,
              obscureText: _obscurePassword,
              decoration: InputDecoration(
                labelText: 'Password (optional)',
                hintText: 'Leave empty for anonymous FTP',
                prefixIcon: const Icon(Icons.lock_outline_rounded, size: 20),
                suffixIcon: IconButton(
                  tooltip: _obscurePassword ? 'Show password' : 'Hide password',
                  icon: Icon(_obscurePassword ? Icons.visibility_outlined : Icons.visibility_off_outlined, size: 20),
                  onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
                ),
              ),
              autocorrect: false,
              enableSuggestions: false,
              onChanged: (_) => _pushDraft(c),
            ),
          ] else ...[
            const SizedBox(height: 18),
            Text('Authentication', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 8),
            SegmentedButton<AuthMethod>(
              segments: const [
                ButtonSegment(value: AuthMethod.password, label: Text('Password'), icon: Icon(Icons.password_rounded, size: 17)),
                ButtonSegment(value: AuthMethod.privateKey, label: Text('SSH key'), icon: Icon(Icons.key_rounded, size: 17)),
              ],
              selected: {_authMethod},
              onSelectionChanged: busy
                  ? null
                  : (selection) {
                      setState(() => _authMethod = selection.first);
                      _pushDraft(c);
                    },
              style: ButtonStyle(
                visualDensity: VisualDensity.compact,
                side: WidgetStateProperty.all(const BorderSide(color: AppColors.border)),
              ),
            ),
            const SizedBox(height: 14),
            if (_authMethod == AuthMethod.password)
              TextField(
                controller: _password,
                enabled: !busy,
                obscureText: _obscurePassword,
                decoration: InputDecoration(
                  labelText: 'Password',
                  prefixIcon: const Icon(Icons.lock_outline_rounded, size: 20),
                  suffixIcon: IconButton(
                    tooltip: _obscurePassword ? 'Show password' : 'Hide password',
                    icon: Icon(_obscurePassword ? Icons.visibility_outlined : Icons.visibility_off_outlined, size: 20),
                    onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
                  ),
                ),
                autocorrect: false,
                enableSuggestions: false,
                onChanged: (_) => _pushDraft(c),
              )
            else ...[
              TextField(
                controller: _privateKey,
                enabled: !busy,
                obscureText: _obscurePassword,
                maxLines: 5,
                minLines: 4,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5),
                decoration: InputDecoration(
                  labelText: 'Private key (OpenSSH or PEM)',
                  alignLabelWithHint: true,
                  hintText: '-----BEGIN OPENSSH PRIVATE KEY-----',
                  suffixIcon: IconButton(
                    tooltip: _obscurePassword ? 'Show key' : 'Hide key',
                    icon: Icon(_obscurePassword ? Icons.visibility_outlined : Icons.visibility_off_outlined, size: 20),
                    onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
                  ),
                ),
                autocorrect: false,
                enableSuggestions: false,
                onChanged: (_) => _pushDraft(c),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  OutlinedButton.icon(
                    onPressed: busy ? null : () => _pickKeyFile(c),
                    icon: const Icon(Icons.folder_open_rounded, size: 17),
                    label: const Text('Load key file…'),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'The key never leaves this device and is stored only in the OS secure storage.',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _passphrase,
                enabled: !busy,
                obscureText: _obscurePassphrase,
                decoration: InputDecoration(
                  labelText: 'Key passphrase (if encrypted)',
                  prefixIcon: const Icon(Icons.lock_outline_rounded, size: 20),
                  suffixIcon: IconButton(
                    tooltip: _obscurePassphrase ? 'Show passphrase' : 'Hide passphrase',
                    icon: Icon(_obscurePassphrase ? Icons.visibility_outlined : Icons.visibility_off_outlined, size: 20),
                    onPressed: () => setState(() => _obscurePassphrase = !_obscurePassphrase),
                  ),
                ),
                autocorrect: false,
                enableSuggestions: false,
                onChanged: (_) => _pushDraft(c),
              ),
            ],
          ],
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Remember credentials', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
            subtitle: const Text('Store the password/key in the system secure storage (Android Keystore / libsecret).', style: TextStyle(fontSize: 12.5, color: AppColors.textMuted)),
            value: _remember,
            onChanged: busy
                ? null
                : (value) {
                    setState(() => _remember = value);
                    _pushDraft(c);
                  },
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: c.busy
                      ? null
                      : () async {
                          _pushDraft(c);
                          await c.connect();
                        },
                  icon: c.busy
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF0A0E17)))
                      : const Icon(Icons.link_rounded, size: 19),
                  label: Text(c.busy ? 'Connecting…' : 'Connect & test'),
                ),
              ),
              if (c.state.status != ConnectionStatus.disconnected) ...[
                const SizedBox(width: 10),
                OutlinedButton(
                  onPressed: c.busy ? null : () => c.disconnect(),
                  child: const Text('Disconnect'),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildHelp(ConnectionController c) {
    final isFtp = c.config.protocol == ConnectionProtocol.ftp;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionTitle('How it works'),
          const SizedBox(height: 12),
          const _HelpPoint(icon: Icons.folder_open_rounded, text: 'Mods are uploaded only into /data/playden-games/<app-id>/ on the PS5; no other folders are modified.'),
          if (isFtp) ...[
            const _HelpPoint(icon: Icons.lock_open_rounded, text: 'Plain FTP uses passive data connections (EPSV, falling back to PASV). No SSH host-key pinning applies.'),
            const _HelpPoint(icon: Icons.wifi_tethering_rounded, text: 'FTP is unencrypted; use it only on a trusted local network. Anonymous login needs no username or password.'),
            const _HelpPoint(icon: Icons.key_off_rounded, text: 'Passwords are kept in the operating system secure storage, never in preferences, the database or logs.'),
          ] else ...[
            const _HelpPoint(icon: Icons.verified_user_outlined, text: 'On first connect the SSH host key is pinned (trust on first use). If it changes later, the connection is refused until you reset the pin.'),
            const _HelpPoint(icon: Icons.key_off_rounded, text: 'Passwords and keys are kept in the operating system secure storage, never in preferences, the database or logs.'),
            const _HelpPoint(icon: Icons.wifi_tethering_rounded, text: 'If the link drops, the app reconnects automatically.'),
          ],
          const SizedBox(height: 6),
          const Divider(),
          const SizedBox(height: 10),
          Text('Troubleshooting', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 6),
          Text(
            isFtp
                ? '• Connection refused: make sure the PS5 FTP server is running and reachable on the same network, and that the port is right (default 21).\n'
                    '• Login failed: leave username and password empty for anonymous FTP, or use the FTP user/password from your payload.\n'
                    '• Data transfer failed: make sure the FTP server supports passive mode (EPSV or PASV).'
                : '• Connection refused: make sure the PS5 SFTP server is running and reachable on the same network.\n'
                    '• Authentication failed: the SSH user is supplied by your payload; check the password or private key.\n'
                    '• Host key changed: only reset the pin if you reinstalled the payload or changed the console.',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(height: 1.55),
          ),
          if (!isFtp && c.config.pinnedHostKey != null) ...[
            const SizedBox(height: 12),
            const Divider(),
            const SizedBox(height: 10),
            Text('Pinned host key fingerprint', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 6),
            SelectableText(
              c.config.pinnedHostKey!,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5, color: AppColors.textMuted, height: 1.4),
            ),
          ],
        ],
      ),
    );
  }
}

class _HelpPoint extends StatelessWidget {
  const _HelpPoint({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: AppColors.primary),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 13.5, height: 1.45, color: AppColors.text))),
        ],
      ),
    );
  }
}
