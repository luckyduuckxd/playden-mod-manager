import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../app_services.dart';
import '../../controllers/connection_controller.dart';
import '../../models/log_entry.dart';
import '../../services/logger.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  LogLevel? _levelFilter;
  String _scopeFilter = 'all';
  String _logText = '';
  bool _loadingLog = false;

  Future<void> _toggle(ConnectionController c, {bool? autoConnect, bool? autoScanGames, bool? warnBeforeInstallWithoutLoader, bool? pollDownloadsWhileBrowsing}) async {
    final next = c.settings.copyWith(
      autoConnect: autoConnect,
      autoScanGames: autoScanGames,
      warnBeforeInstallWithoutLoader: warnBeforeInstallWithoutLoader,
      pollDownloadsWhileBrowsing: pollDownloadsWhileBrowsing,
    );
    await c.saveSettings(next);
  }

  Future<void> _refreshLogText(AppLogger logger) async {
    setState(() => _loadingLog = true);
    try {
      final text = await logger.readLogFile();
      if (!mounted) return;
      setState(() => _logText = text);
    } finally {
      if (mounted) setState(() => _loadingLog = false);
    }
  }

  Future<void> _clearLogs(AppLogger logger) async {
    final ok = await showConfirmDialog(
      context,
      title: 'Clear logs?',
      message: 'In-memory and on-disk log entries will be deleted. This does not affect mods, backups or profiles.',
      confirmLabel: 'Clear logs',
      danger: true,
    );
    if (!ok || !mounted) return;
    await logger.clearLogFile();
    if (!mounted) return;
    setState(() => _logText = '');
    showSnack(context, 'Logs cleared.');
  }

  @override
  Widget build(BuildContext context) {
    final services = context.watch<AppServices>();
    final connection = context.watch<ConnectionController>();
    final logger = context.watch<AppLogger>();
    final settings = connection.settings;
    final entries = logger.entries;
    final scopes = <String>{for (final e in entries) e.scope}.toList()..sort();
    final filtered = entries.where((e) {
      if (_levelFilter != null && e.level != _levelFilter) return false;
      if (_scopeFilter != 'all' && e.scope != _scopeFilter) return false;
      return true;
    }).toList().reversed.toList();

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 40),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1040),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const PageHeader(
                title: 'Settings & Logs',
                subtitle: 'Preferences, local storage locations, live activity log and security notes.',
              ),
              const SizedBox(height: 16),
              if (connection.storageWarning != null) ...[
                CalloutBox(
                  kind: CalloutKind.warning,
                  title: 'Secure credential storage',
                  message: connection.storageWarning!,
                ),
                const SizedBox(height: 16),
              ],
              SectionTitle('Preferences'),
              const SizedBox(height: 10),
              AppCard(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Column(
                  children: [
                    _SwitchRow(
                      title: 'Auto-connect on launch',
                      subtitle: 'Connect to the last PS5 endpoint automatically when credentials are remembered.',
                      value: settings.autoConnect,
                      onChanged: (v) => _toggle(connection, autoConnect: v),
                    ),
                    const Divider(height: 1),
                    _SwitchRow(
                      title: 'Scan games automatically after connecting',
                      subtitle: 'Scan /data/playden-games/ the first time a session connects.',
                      value: settings.autoScanGames,
                      onChanged: (v) => _toggle(connection, autoScanGames: v),
                    ),
                    const Divider(height: 1),
                    _SwitchRow(
                      title: 'Warn when installing without a mod loader',
                      subtitle: 'Highlight packages that do not include BepInEx, UE4SS or MelonLoader on a game that has no known loader.',
                      value: settings.warnBeforeInstallWithoutLoader,
                      onChanged: (v) => _toggle(connection, warnBeforeInstallWithoutLoader: v),
                    ),
                    const Divider(height: 1),
                    _SwitchRow(
                      title: 'Show download progress while browsing',
                      subtitle: 'Keep the download indicator updated on the Mod Browser screen.',
                      value: settings.pollDownloadsWhileBrowsing,
                      onChanged: (v) => _toggle(connection, pollDownloadsWhileBrowsing: v),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 22),
              SectionTitle('Local storage', subtitle: 'Everything this app creates lives in one folder on this device.'),
              const SizedBox(height: 10),
              AppCard(
                child: Column(
                  children: [
                    InfoRow(label: 'Data folder', value: services.paths.root, monospace: true),
                    InfoRow(label: 'Database', value: services.paths.databaseFile, monospace: true),
                    InfoRow(label: 'Downloads', value: services.paths.downloadsDir, monospace: true),
                    InfoRow(label: 'Backups', value: services.paths.backupsDir, monospace: true),
                    InfoRow(label: 'Installed cache', value: services.paths.installedStoreDir, monospace: true),
                    InfoRow(label: 'Log file', value: services.paths.logFile, monospace: true),
                    const SizedBox(height: 8),
                    const Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'Mod archives and backups stay on this device; only files you install are uploaded to the PS5 over SFTP or FTP.',
                        style: TextStyle(color: AppColors.textMuted, fontSize: 12.5, height: 1.4),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 22),
              SectionTitle(
                'Activity log',
                subtitle: '${filtered.length} of ${entries.length} entries shown · newest first · secrets are redacted',
                trailing: Wrap(
                  spacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: logger.entries.isEmpty ? null : () async {
                        await Clipboard.setData(ClipboardData(text: filtered.map((e) => e.toLine()).join('\n')));
                        if (context.mounted) showSnack(context, 'Visible log entries copied to clipboard.');
                      },
                      icon: const Icon(Icons.copy_rounded, size: 16),
                      label: const Text('Copy'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _loadingLog ? null : () => _refreshLogText(logger),
                      icon: _loadingLog
                          ? const SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.refresh_rounded, size: 17),
                      label: const Text('Reload file'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _clearLogs(logger),
                      icon: const Icon(Icons.delete_outline_rounded, size: 17, color: AppColors.danger),
                      label: const Text('Clear'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              AppCard(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        ChoiceChip(
                          label: const Text('All levels'),
                          selected: _levelFilter == null,
                          onSelected: (_) => setState(() => _levelFilter = null),
                        ),
                        for (final level in LogLevel.values)
                          ChoiceChip(
                            label: Text(level.label),
                            selected: _levelFilter == level,
                            onSelected: (_) => setState(() => _levelFilter = level),
                          ),
                        const SizedBox(width: 4),
                        SizedBox(
                          width: 190,
                          child: DropdownButtonFormField<String>(
                            initialValue: _scopeFilter,
                            isDense: true,
                            decoration: const InputDecoration(labelText: 'Scope', isDense: true),
                            dropdownColor: AppColors.surfaceHigher,
                            items: [
                              const DropdownMenuItem(value: 'all', child: Text('All scopes')),
                              for (final scope in scopes) DropdownMenuItem(value: scope, child: Text(scope, overflow: TextOverflow.ellipsis)),
                            ],
                            onChanged: (value) => setState(() => _scopeFilter = value ?? 'all'),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    if (filtered.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 24),
                        child: Center(
                          child: Text(
                            entries.isEmpty ? 'No log entries yet. Actions you take in the app are recorded here.' : 'No log entries match the current filters.',
                            style: const TextStyle(color: AppColors.textMuted, fontSize: 13),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      )
                    else
                      Container(
                        constraints: const BoxConstraints(maxHeight: 380),
                        decoration: BoxDecoration(
                          color: AppColors.bg,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: AppColors.border),
                        ),
                        child: ListView.separated(
                          shrinkWrap: true,
                          padding: const EdgeInsets.all(10),
                          itemCount: filtered.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 6),
                          itemBuilder: (context, index) {
                            final entry = filtered[index];
                            final color = switch (entry.level) {
                              LogLevel.debug => AppColors.textMuted,
                              LogLevel.info => AppColors.primary,
                              LogLevel.warning => AppColors.warning,
                              LogLevel.error => AppColors.danger,
                            };
                            return Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SizedBox(
                                  width: 64,
                                  child: Text(entry.timestamp.toLocal().toString().substring(11, 19),
                                      style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5, color: AppColors.textFaint)),
                                ),
                                SizedBox(
                                  width: 60,
                                  child: Text(entry.level.label, style: TextStyle(fontFamily: 'monospace', fontSize: 11, fontWeight: FontWeight.w700, color: color)),
                                ),
                                SizedBox(
                                  width: 86,
                                  child: Text(entry.scope, overflow: TextOverflow.ellipsis, style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5, color: AppColors.textMuted)),
                                ),
                                Expanded(
                                  child: SelectableText(entry.message, style: const TextStyle(fontSize: 12.5, height: 1.4)),
                                ),
                              ],
                            );
                          },
                        ),
                      ),
                    if (_logText.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      ExpansionTile(
                        tilePadding: EdgeInsets.zero,
                        title: const Text('On-disk log file (raw text)', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                        subtitle: Text('${_logText.length} characters in ${services.paths.logFile}', style: const TextStyle(fontSize: 11.5, color: AppColors.textMuted)),
                        children: [
                          Container(
                            width: double.infinity,
                            constraints: const BoxConstraints(maxHeight: 260),
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(color: AppColors.bg, borderRadius: BorderRadius.circular(10)),
                            child: SingleChildScrollView(
                              child: SelectableText(_logText, style: const TextStyle(fontFamily: 'monospace', fontSize: 11, height: 1.4)),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 22),
              SectionTitle('Security & privacy'),
              const SizedBox(height: 10),
              const AppCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _Bullet('SFTP and FTP', 'SFTP uses SSH with host-key pinning (trust on first use). Plain FTP is available for PlayDen FTP servers, supports anonymous login, and is unencrypted — use it only on a trusted local network.'),
                    _Bullet('Credentials', 'Passwords, private keys and passphrases are kept in the operating system secure store (Android Keystore, libsecret/keyring on desktop), never in plain preferences, the database or logs.'),
                    _Bullet('HTTPS only', 'Thunderstore metadata and downloads are fetched over HTTPS from thunderstore.io. Downloads are size-checked and archives are verified and extracted with zip-slip, symlink, bomb and CRC protection.'),
                    _Bullet('No execution', 'Mod files are only inspected, copied and uploaded. Nothing downloaded is ever executed on this device or on the PS5.'),
                    _Bullet('Scoped changes', 'Remote writes are limited to /data/playden-games/. Original game files are backed up before being replaced, and destructive actions always ask for confirmation.'),
                    _Bullet('Permissions', 'Existing file modes are preserved. New non-executable files get 0644, executables get 0755, and replaced files only gain the owner-execute bit when they need it. No group/world write bits are ever set.'),
                  ],
                ),
              ),
              const SizedBox(height: 22),
              const SectionTitle('About'),
              const SizedBox(height: 10),
              AppCard(
                child: Column(
                  children: [
                    const InfoRow(label: 'Application', value: 'PlayDen Mod Manager'),
                    const InfoRow(label: 'Affiliation', value: 'Independent community tool — not affiliated with PlayDen or Thunderstore'),
                    const InfoRow(label: 'PS5 scope', value: '/data/playden-games/  (games run via Wine / prospero-win)'),
                    InfoRow(label: 'Games scanned', value: '${services.gamesController.games.length}'),
                    InfoRow(label: 'Installed mods', value: '${services.libraryController.mods.length}'),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SwitchRow extends StatelessWidget {
  const _SwitchRow({required this.title, required this.subtitle, required this.value, required this.onChanged});

  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                const SizedBox(height: 2),
                Text(subtitle, style: const TextStyle(color: AppColors.textMuted, fontSize: 12.5, height: 1.35)),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Switch(value: value, onChanged: onChanged),
        ],
      ),
    );
  }
}

class _Bullet extends StatelessWidget {
  const _Bullet(this.title, this.body);
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(padding: EdgeInsets.only(top: 2), child: Icon(Icons.verified_user_outlined, size: 17, color: AppColors.secondary)),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
                const SizedBox(height: 2),
                Text(body, style: const TextStyle(color: AppColors.textMuted, fontSize: 13, height: 1.42)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
