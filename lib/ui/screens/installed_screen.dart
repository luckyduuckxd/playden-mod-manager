import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../controllers/games_controller.dart';
import '../../controllers/install_controller.dart';
import '../../controllers/library_controller.dart';
import '../../core/formatters.dart';
import '../../models/backup.dart';
import '../../models/game.dart';
import '../../models/installed_mod.dart';
import '../app_shell.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';
import 'manual_install_screen.dart';
import 'plan_review_screen.dart';

class InstalledScreen extends StatefulWidget {
  const InstalledScreen({super.key});

  @override
  State<InstalledScreen> createState() => _InstalledScreenState();
}

class _InstalledScreenState extends State<InstalledScreen> {
  String? _gameFilter;
  String _statusFilter = 'all';
  String _search = '';

  Future<void> _toggle(InstalledMod mod) async {
    final install = context.read<InstallController>();
    final ok = await install.toggleMod(mod);
    if (!mounted) return;
    if (!ok) {
      showSnack(context, install.error ?? 'Action failed.', isError: true);
      install.clearError();
    } else {
      showSnack(context, '${mod.fullName} ${mod.enabled ? 'disabled' : 'enabled'}.');
    }
  }

  Future<void> _update(InstalledMod mod, Game game) async {
    final install = context.read<InstallController>();
    final plan = await install.buildUpdatePlan(game, mod);
    if (!mounted) return;
    if (plan == null) {
      if (install.error != null) {
        showSnack(context, install.error!, isError: true);
        install.clearError();
      } else if (install.actionMessage != null) {
        showSnack(context, install.actionMessage!);
        install.clearActionMessage();
      }
      return;
    }
    final done = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => const PlanReviewScreen()));
    if (done == true && mounted) showSnack(context, '${mod.fullName} updated to ${plan.primaryPackage?.version ?? ''}.');
  }

  Future<void> _uninstall(InstalledMod mod, Game? game) async {
    final install = context.read<InstallController>();
    final choice = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Uninstall mod'),
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Remove ${mod.fullName} ${mod.version}${game == null ? '' : ' from ${game.name}'}?'),
              const SizedBox(height: 12),
              const Text('Restore originals (recommended): backed-up game files are restored and mod-created files are removed.',
                  style: TextStyle(fontSize: 13.5)),
              const SizedBox(height: 8),
              const Text('Remove mod files only: files that replaced original game files stay in place; their backups stay available for manual restore.',
                  style: TextStyle(fontSize: 13.5, color: AppColors.textMuted)),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Remove mod files only')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger, foregroundColor: const Color(0xFF22070B)),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Restore originals & remove'),
          ),
        ],
      ),
    );
    if (choice == null) return;
    final ok = await install.uninstallMod(mod, restoreOriginals: choice);
    if (!mounted) return;
    if (!ok) {
      showSnack(context, install.error ?? 'Uninstall failed.', isError: true);
      install.clearError();
    } else {
      showSnack(context, '${mod.fullName} uninstalled.');
    }
  }

  Future<void> _restoreBackup(BackupRecord backup) async {
    final install = context.read<InstallController>();
    final ok = await showConfirmDialog(
      context,
      title: 'Restore original file?',
      message: 'This uploads the backed-up original back to the PS5 and removes the backup.\n\n${backup.remotePath}',
      confirmLabel: 'Restore original',
      danger: true,
    );
    if (!ok) return;
    final done = await install.restoreBackup(backup);
    if (!mounted) return;
    if (!done) {
      showSnack(context, install.error ?? 'Restore failed.', isError: true);
      install.clearError();
    } else {
      showSnack(context, 'Original file restored.');
    }
  }

  Future<void> _deleteBackup(BackupRecord backup) async {
    final install = context.read<InstallController>();
    final ok = await showConfirmDialog(
      context,
      title: 'Delete backup?',
      message: 'The local copy of the original file will be deleted. This cannot be undone.\n\n${backup.remotePath}',
      confirmLabel: 'Delete backup',
      danger: true,
    );
    if (!ok) return;
    final done = await install.deleteBackup(backup);
    if (!mounted) return;
    if (!done) {
      showSnack(context, install.error ?? 'Delete failed.', isError: true);
      install.clearError();
    }
  }

  void _showFiles(InstalledMod mod, List<ModFileRecord> files) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        maxChildSize: 0.9,
        builder: (context, scrollController) => Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 10),
              child: Row(
                children: [
                  Expanded(child: Text('${mod.fullName} ${mod.version} · files', style: Theme.of(context).textTheme.titleLarge)),
                ],
              ),
            ),
            Expanded(
              child: ListView.separated(
                controller: scrollController,
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                itemCount: files.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  final f = files[index];
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SelectableText(f.remotePath, style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5, height: 1.4)),
                        const SizedBox(height: 5),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            StatusPill(label: 'mode ${formatMode(f.mode)}', color: AppColors.textMuted, dense: true),
                            StatusPill(label: formatBytes(f.size), color: AppColors.textMuted, dense: true),
                            StatusPill(
                              label: f.backupId != null ? 'original backed up' : 'new file (removed on disable)',
                              color: f.backupId != null ? AppColors.warning : AppColors.secondary,
                              dense: true,
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryController>();
    final games = context.watch<GamesController>().games;
    final install = context.watch<InstallController>();
    final gameById = {for (final g in games) g.id: g};
    final busy = install.busy;

    var mods = library.mods;
    if (_gameFilter != null) mods = mods.where((m) => m.gameId == _gameFilter).toList();
    if (_statusFilter == 'enabled') mods = mods.where((m) => m.enabled).toList();
    if (_statusFilter == 'disabled') mods = mods.where((m) => !m.enabled).toList();
    if (_statusFilter == 'updates') mods = mods.where(library.hasUpdate).toList();
    final q = _search.trim().toLowerCase();
    if (q.isNotEmpty) mods = mods.where((m) => '${m.fullName} ${m.name} ${m.namespace}'.toLowerCase().contains(q)).toList();
    final backups = _gameFilter == null ? library.backups : library.backupsFor(_gameFilter!);

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 40),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1180),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PageHeader(
                title: 'Installed Mods',
                subtitle: 'Enable, disable, update or remove mods. Disabling restores original files; enabling re-applies the mod from its local copy.',
                actions: [
                  OutlinedButton.icon(
                    onPressed: library.checkingUpdates || busy ? null : () => library.checkForUpdates(gameId: _gameFilter),
                    icon: library.checkingUpdates
                        ? const SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.system_update_alt_rounded, size: 18),
                    label: Text(library.checkingUpdates ? 'Checking…' : 'Check updates'),
                  ),
                  OutlinedButton.icon(
                    onPressed: busy || games.isEmpty ? null : () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ManualInstallScreen())),
                    icon: const Icon(Icons.folder_zip_outlined, size: 18),
                    label: const Text('Manual install'),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              if (library.error != null) ...[
                ErrorBanner(library.error!, onDismiss: library.refresh),
                const SizedBox(height: 12),
              ],
              if (install.error != null) ...[
                ErrorBanner(install.error!, title: 'Last action failed', onDismiss: install.clearError),
                const SizedBox(height: 12),
              ],
              AppCard(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      decoration: const InputDecoration(hintText: 'Filter by mod name…', prefixIcon: Icon(Icons.search_rounded, size: 20)),
                      onChanged: (value) => setState(() => _search = value),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        SizedBox(
                          width: 260,
                          child: DropdownButtonFormField<String?>(
                            initialValue: _gameFilter,
                            isExpanded: true,
                            decoration: const InputDecoration(labelText: 'Game', isDense: true),
                            dropdownColor: AppColors.surfaceHigher,
                            items: [
                              const DropdownMenuItem<String?>(value: null, child: Text('All games')),
                              for (final g in games) DropdownMenuItem<String?>(value: g.id, child: Text(g.name, overflow: TextOverflow.ellipsis)),
                            ],
                            onChanged: (value) => setState(() => _gameFilter = value),
                          ),
                        ),
                        for (final entry in const [('all', 'All'), ('enabled', 'Enabled'), ('disabled', 'Disabled'), ('updates', 'Updates')])
                          ChoiceChip(
                            label: Text(entry.$2),
                            selected: _statusFilter == entry.$1,
                            onSelected: (_) => setState(() => _statusFilter = entry.$1),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              if (library.mods.isEmpty && !library.loading)
                AppCard(
                  child: EmptyState(
                    icon: Icons.extension_outlined,
                    title: 'No mods installed yet',
                    message: 'Browse Thunderstore to install your first mod, or use Manual Install for a .zip archive from elsewhere.',
                    action: FilledButton.icon(
                      onPressed: () => HomeShellScope.go(context, AppDestination.browser),
                      icon: const Icon(Icons.travel_explore_rounded, size: 18),
                      label: const Text('Open Mod Browser'),
                    ),
                  ),
                )
              else if (mods.isEmpty)
                const AppCard(
                  padding: EdgeInsets.all(20),
                  child: Text('No installed mods match the current filters.', style: TextStyle(color: AppColors.textMuted)),
                )
              else
                for (final mod in mods) ...[
                  Builder(builder: (context) {
                    final game = gameById[mod.gameId];
                    final files = library.filesFor(mod.id);
                    final latest = library.latestVersionFor(mod);
                    final hasUpdate = library.hasUpdate(mod);
                    final updateError = library.updateErrorFor(mod);
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: AppCard(
                        padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                IconTile(icon: Icons.extension_rounded, color: mod.enabled ? AppColors.secondary : AppColors.textFaint, size: 42),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Wrap(
                                        spacing: 6,
                                        runSpacing: 4,
                                        crossAxisAlignment: WrapCrossAlignment.center,
                                        children: [
                                          Text(mod.fullName, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14.5)),
                                          StatusPill(label: mod.version, color: AppColors.primary, dense: true),
                                          if (hasUpdate) StatusPill(label: 'Update $latest', color: AppColors.warning, dense: true),
                                          StatusPill(label: mod.enabled ? 'Enabled' : 'Disabled', color: mod.enabled ? AppColors.secondary : AppColors.textMuted, dense: true),
                                        ],
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        '${game?.name ?? mod.gameId} · ${mod.loader.shortLabel} · ${mod.source.label} · ${files.length} file${files.length == 1 ? '' : 's'}',
                                        style: const TextStyle(color: AppColors.textMuted, fontSize: 12.5),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      if (updateError != null)
                                        Padding(
                                          padding: const EdgeInsets.only(top: 3),
                                          child: Text('Update check failed: $updateError', style: const TextStyle(color: AppColors.warning, fontSize: 11.5)),
                                        ),
                                    ],
                                  ),
                                ),
                                IconButton(
                                  tooltip: 'Show installed files',
                                  onPressed: () => _showFiles(mod, files),
                                  icon: const Icon(Icons.description_outlined, size: 20),
                                ),
                                if (hasUpdate)
                                  IconButton(
                                    tooltip: 'Update to $latest',
                                    onPressed: busy || game == null ? null : () => _update(mod, game),
                                    icon: const Icon(Icons.system_update_alt_rounded, color: AppColors.warning, size: 21),
                                  ),
                                IconButton(
                                  tooltip: 'Uninstall',
                                  onPressed: busy ? null : () => _uninstall(mod, game),
                                  icon: const Icon(Icons.delete_outline_rounded, color: AppColors.danger, size: 21),
                                ),
                                Switch(value: mod.enabled, onChanged: busy ? null : (_) => _toggle(mod)),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Padding(
                              padding: const EdgeInsets.only(left: 54, right: 8),
                              child: Text('Installed ${formatShortDate(mod.installedAt)} · updated ${formatShortDate(mod.updatedAt)} · root ${mod.installRoot}',
                                  style: const TextStyle(color: AppColors.textFaint, fontSize: 11.5), maxLines: 1, overflow: TextOverflow.ellipsis),
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
                ],
              const SizedBox(height: 22),
              SectionTitle('Backups', subtitle: backups.isEmpty ? 'No backup files match the current game filter.' : '${backups.length} original file${backups.length == 1 ? '' : 's'} saved locally'),
              const SizedBox(height: 10),
              if (backups.isEmpty)
                const AppCard(
                  padding: EdgeInsets.all(16),
                  child: Text(
                    'Nothing has needed a backup yet. When a mod overwrites an existing game file, the original is downloaded here first and restored automatically when you disable or uninstall the mod.',
                    style: TextStyle(color: AppColors.textMuted, fontSize: 13.5, height: 1.45),
                  ),
                )
              else
                for (final backup in backups)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: AppCard(
                      padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
                      child: Row(
                        children: [
                          const IconTile(icon: Icons.restore_rounded, color: AppColors.warning, size: 38),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(backup.remotePath, style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5), maxLines: 1, overflow: TextOverflow.ellipsis),
                                const SizedBox(height: 3),
                                Text(
                                  '${gameById[backup.gameId]?.name ?? backup.gameId} · ${formatBytes(backup.size)} · mode ${formatMode(backup.originalMode)} · saved ${formatShortDate(backup.createdAt)}',
                                  style: const TextStyle(color: AppColors.textMuted, fontSize: 12),
                                ),
                              ],
                            ),
                          ),
                          IconButton(tooltip: 'Restore original', onPressed: busy ? null : () => _restoreBackup(backup), icon: const Icon(Icons.settings_backup_restore_rounded, size: 21)),
                          IconButton(tooltip: 'Delete backup', onPressed: busy ? null : () => _deleteBackup(backup), icon: const Icon(Icons.delete_outline_rounded, color: AppColors.danger, size: 21)),
                          const SizedBox(width: 4),
                        ],
                      ),
                    ),
                  ),
            ],
          ),
        ),
      ),
    );
  }
}
