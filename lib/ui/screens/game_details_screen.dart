import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../controllers/browse_controller.dart';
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
import 'plan_review_screen.dart';

class GameDetailsScreen extends StatelessWidget {
  const GameDetailsScreen({super.key, required this.gameId});

  final String gameId;

  Future<void> _browseForGame(BuildContext context, Game game) async {
    final browse = context.read<BrowseController>();
    final messenger = ScaffoldMessenger.of(context);
    final shell = HomeShellScope.maybeOf(context);
    final navigator = Navigator.of(context);
    String? identifier = game.communityId;
    String? displayName;
    if (identifier == null || identifier.isEmpty) {
      final match = await browse.matchCommunityForGame(game.name);
      identifier = match?.identifier;
      displayName = match?.name;
    }
    if (identifier == null) {
      messenger.showSnackBar(const SnackBar(content: Text('No Thunderstore community matched this game name. Pick one manually in Mod Browser.')));
      navigator.popUntil((route) => route.isFirst);
      // ignore: use_build_context_synchronously
      browse.selectCommunity(null);
      // ignore: use_build_context_synchronously
      if (shell != null) shell.open(AppDestination.browser);
      return;
    }
    await browse.selectCommunity(identifier, displayName: displayName ?? identifier);
    navigator.popUntil((route) => route.isFirst);
    shell?.open(AppDestination.browser);
  }

  @override
  Widget build(BuildContext context) {
    final game = context.select<GamesController, Game?>((g) => g.byId(gameId));
    if (game == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Game details')),
        body: const EmptyState(
          icon: Icons.search_off_rounded,
          title: 'Game not found',
          message: 'This game is no longer in your library. Scan your PS5 again from My Games.',
        ),
      );
    }
    final library = context.watch<LibraryController>();
    final install = context.watch<InstallController>();
    final mods = library.forGame(game.id);
    final backups = library.backupsFor(game.id);
    final busy = install.busy;

    Future<void> toggle(InstalledMod mod) async {
      final ok = await install.toggleMod(mod);
      if (!context.mounted) return;
      if (!ok && install.error != null) {
        showSnack(context, install.error!, isError: true);
        install.clearError();
      } else {
        showSnack(context, '${mod.fullName} ${mod.enabled ? 'disabled' : 'enabled'}.');
      }
    }

    Future<void> uninstall(InstalledMod mod) async {
      final restore = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Uninstall mod'),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Choose how to remove ${mod.fullName} ${mod.version} from ${game.name}.'),
                const SizedBox(height: 12),
                const Text(
                  'Restore originals (recommended): files the mod replaced are restored from backup, mod-created files are removed, and the used backups are deleted.',
                  style: TextStyle(fontSize: 13.5),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Remove mod files only: files that replaced original game files stay in place and their backups remain available here for manual restore.',
                  style: TextStyle(fontSize: 13.5, color: AppColors.textMuted),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Remove mod files only'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppColors.danger, foregroundColor: const Color(0xFF22070B)),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Restore originals & remove'),
            ),
          ],
        ),
      );
      if (restore == null) return;
      final ok = await install.uninstallMod(mod, restoreOriginals: restore);
      if (!context.mounted) return;
      if (!ok && install.error != null) {
        showSnack(context, install.error!, isError: true);
        install.clearError();
      } else {
        showSnack(context, '${mod.fullName} uninstalled.');
      }
    }

    Future<void> update(InstalledMod mod) async {
      final plan = await install.buildUpdatePlan(game, mod);
      if (!context.mounted) return;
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
      final installed = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => const _PlanRouteHost()));
      if (installed == true && context.mounted) showSnack(context, '${mod.fullName} updated.');
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(game.name, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            tooltip: 'Edit game details',
            onPressed: () => showDialog<void>(context: context, builder: (_) => _EditGameDialog(game: game)),
            icon: const Icon(Icons.edit_outlined, size: 21),
          ),
          const SizedBox(width: 6),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 40),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1080),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AppCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          IconTile(
                            icon: game.engine == GameEngine.unreal ? Icons.videogame_asset_rounded : Icons.sports_esports_rounded,
                            color: AppColors.primary,
                            size: 58,
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(game.name, style: Theme.of(context).textTheme.headlineSmall),
                                const SizedBox(height: 6),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    StatusPill(label: 'App ID ${game.appId}', color: AppColors.primary, dense: true),
                                    StatusPill(
                                      label: game.engine.label,
                                      color: switch (game.engine) {
                                        GameEngine.unityMono || GameEngine.unityIl2cpp => const Color(0xFF63B3FF),
                                        GameEngine.unreal => const Color(0xFFB48CFF),
                                        GameEngine.other => AppColors.warning,
                                        GameEngine.unknown => AppColors.textMuted,
                                      },
                                      dense: true,
                                    ),
                                    for (final l in game.loaders) StatusPill(label: l.label, color: AppColors.secondary, dense: true),
                                    if (game.engineManual || game.loaderManual) const StatusPill(label: 'Edited manually', color: AppColors.warning, dense: true),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(color: const Color(0xFF0D1422), borderRadius: BorderRadius.circular(12), border: Border.all(color: AppColors.border)),
                        child: Column(
                          children: [
                            InfoRow(label: 'PS5 folder', value: game.remotePath, monospace: true),
                            InfoRow(label: 'Executable', value: game.executablePath ?? 'Not detected', monospace: true),
                            InfoRow(label: 'Last scanned', value: formatDateTime(game.lastScanned)),
                            if (game.communityId != null) InfoRow(label: 'Thunderstore', value: game.communityId!),
                          ],
                        ),
                      ),
                      if (game.detectionNotes.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        CalloutBox(
                          kind: CalloutKind.info,
                          title: 'Detection notes',
                          message: game.detectionNotes.map((n) => '• $n').join('\n'),
                        ),
                      ],
                      if (game.loaders.isEmpty) ...[
                        const SizedBox(height: 12),
                        const CalloutBox(
                          kind: CalloutKind.warning,
                          title: 'No mod loader detected',
                          message: 'Install a loader pack first (for example BepInExPack for Unity games or UE4SS for Unreal games) from Thunderstore, or choose a manual layout. Mods installed without a loader usually will not load.',
                        ),
                      ],
                      const SizedBox(height: 16),
                      Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        children: [
                          FilledButton.icon(
                            onPressed: () => _browseForGame(context, game),
                            icon: const Icon(Icons.travel_explore_rounded, size: 18),
                            label: const Text('Browse mods for this game'),
                          ),
                          OutlinedButton.icon(
                            onPressed: () => showDialog<void>(context: context, builder: (_) => _EditGameDialog(game: game)),
                            icon: const Icon(Icons.edit_outlined, size: 18),
                            label: const Text('Edit details'),
                          ),
                          OutlinedButton.icon(
                            onPressed: busy || library.checkingUpdates
                                ? null
                                : () async {
                                    await library.checkForUpdates(gameId: game.id);
                                    if (!context.mounted) return;
                                    final updates = mods.where(library.hasUpdate).length;
                                    showSnack(
                                      context,
                                      updates == 0 ? 'All Thunderstore mods for ${game.name} are up to date.' : '$updates update${updates == 1 ? '' : 's'} available for ${game.name}.',
                                    );
                                  },
                            icon: library.checkingUpdates
                                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                                : const Icon(Icons.system_update_alt_rounded, size: 18),
                            label: Text(library.checkingUpdates ? 'Checking…' : 'Check for updates'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 22),
                SectionTitle('Installed mods', subtitle: mods.isEmpty ? 'No mods installed for ${game.name} yet.' : '${mods.where((m) => m.enabled).length} of ${mods.length} enabled'),
                const SizedBox(height: 10),
                if (mods.isEmpty)
                  AppCard(
                    child: EmptyState(
                      icon: Icons.extension_outlined,
                      title: 'No mods installed',
                      message: 'Browse Thunderstore for ${game.name} or install an archive manually. Every change is planned, backed up and verified before it touches the PS5.',
                      action: FilledButton.icon(
                        onPressed: () => _browseForGame(context, game),
                        icon: const Icon(Icons.travel_explore_rounded, size: 18),
                        label: const Text('Find mods'),
                      ),
                    ),
                  )
                else
                  for (final mod in mods)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _InstalledModCard(
                        mod: mod,
                        filesCount: library.filesFor(mod.id).length,
                        updateVersion: library.hasUpdate(mod) ? library.latestVersionFor(mod) : null,
                        busy: busy,
                        onToggle: () => toggle(mod),
                        onUninstall: () => uninstall(mod),
                        onUpdate: () => update(mod),
                      ),
                    ),
                const SizedBox(height: 22),
                SectionTitle('Backups', subtitle: backups.isEmpty ? 'No original files backed up for ${game.name}.' : '${backups.length} original file${backups.length == 1 ? '' : 's'} stored locally'),
                const SizedBox(height: 10),
                if (backups.isEmpty)
                  const AppCard(
                    padding: EdgeInsets.all(16),
                    child: Text('When a mod has to replace an existing game file, the original is downloaded here first so it can be restored later.', style: TextStyle(color: AppColors.textMuted, fontSize: 13.5)),
                  )
                else
                  for (final backup in backups)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: _BackupTile(
                        backup: backup,
                        referenced: mods.any((m) => library.filesFor(m.id).any((f) => f.backupId == backup.id)),
                        busy: busy,
                        onRestore: () async {
                          final ok = await showConfirmDialog(
                            context,
                            title: 'Restore original file?',
                            message: 'This uploads the backed-up original back to the PS5 and removes the backup.\n\n${backup.remotePath}',
                            confirmLabel: 'Restore original',
                            danger: true,
                          );
                          if (!ok) return;
                          final done = await install.restoreBackup(backup);
                          if (!context.mounted) return;
                          if (!done) {
                            showSnack(context, install.error ?? 'Restore failed.', isError: true);
                            install.clearError();
                          } else {
                            showSnack(context, 'Original file restored.');
                          }
                        },
                        onDelete: () async {
                          final ok = await showConfirmDialog(
                            context,
                            title: 'Delete backup?',
                            message: 'The local copy of the original file will be deleted. This cannot be undone.',
                            confirmLabel: 'Delete backup',
                            danger: true,
                          );
                          if (!ok) return;
                          final done = await install.deleteBackup(backup);
                          if (!context.mounted) return;
                          if (!done) {
                            showSnack(context, install.error ?? 'Delete failed.', isError: true);
                            install.clearError();
                          }
                        },
                      ),
                    ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _InstalledModCard extends StatelessWidget {
  const _InstalledModCard({
    required this.mod,
    required this.filesCount,
    required this.updateVersion,
    required this.busy,
    required this.onToggle,
    required this.onUninstall,
    required this.onUpdate,
  });

  final InstalledMod mod;
  final int filesCount;
  final String? updateVersion;
  final bool busy;
  final VoidCallback onToggle;
  final VoidCallback onUninstall;
  final VoidCallback onUpdate;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
      child: Row(
        children: [
          IconTile(icon: Icons.extension_rounded, color: mod.enabled ? AppColors.secondary : AppColors.textFaint, size: 42),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(child: Text(mod.fullName, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14.5), overflow: TextOverflow.ellipsis)),
                    const SizedBox(width: 8),
                    StatusPill(label: mod.version, color: AppColors.primary, dense: true),
                    if (updateVersion != null) ...[
                      const SizedBox(width: 6),
                      StatusPill(label: 'Update $updateVersion', color: AppColors.warning, dense: true),
                    ],
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  '${mod.loader.shortLabel} · ${mod.source.label} · $filesCount file${filesCount == 1 ? '' : 's'} · ${mod.enabled ? 'Enabled' : 'Disabled'}',
                  style: const TextStyle(color: AppColors.textMuted, fontSize: 12.5),
                ),
                const SizedBox(height: 2),
                Text('Installed ${formatShortDate(mod.installedAt)} · root ${mod.installRoot}', style: const TextStyle(color: AppColors.textFaint, fontSize: 11.5), maxLines: 1, overflow: TextOverflow.ellipsis),
              ],
            ),
          ),
          if (updateVersion != null)
            IconButton(
              tooltip: 'Update to $updateVersion',
              onPressed: busy ? null : onUpdate,
              icon: const Icon(Icons.system_update_alt_rounded, color: AppColors.warning, size: 21),
            ),
          IconButton(
            tooltip: 'Uninstall',
            onPressed: busy ? null : onUninstall,
            icon: const Icon(Icons.delete_outline_rounded, color: AppColors.danger, size: 21),
          ),
          Switch(value: mod.enabled, onChanged: busy ? null : (_) => onToggle()),
        ],
      ),
    );
  }
}

class _BackupTile extends StatelessWidget {
  const _BackupTile({required this.backup, required this.referenced, required this.busy, required this.onRestore, required this.onDelete});

  final BackupRecord backup;
  final bool referenced;
  final bool busy;
  final VoidCallback onRestore;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return AppCard(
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
                  '${formatBytes(backup.size)} · mode ${formatMode(backup.originalMode)} · saved ${formatShortDate(backup.createdAt)}${referenced ? ' · in use by a mod' : ''}',
                  style: const TextStyle(color: AppColors.textMuted, fontSize: 12),
                ),
              ],
            ),
          ),
          IconButton(tooltip: 'Restore original', onPressed: busy ? null : onRestore, icon: const Icon(Icons.settings_backup_restore_rounded, size: 21)),
          IconButton(tooltip: 'Delete backup', onPressed: busy ? null : onDelete, icon: const Icon(Icons.delete_outline_rounded, color: AppColors.danger, size: 21)),
          const SizedBox(width: 4),
        ],
      ),
    );
  }
}

class _PlanRouteHost extends StatelessWidget {
  const _PlanRouteHost();

  @override
  Widget build(BuildContext context) => const PlanReviewScreen();
}

class _EditGameDialog extends StatefulWidget {
  const _EditGameDialog({required this.game});
  final Game game;

  @override
  State<_EditGameDialog> createState() => _EditGameDialogState();
}

class _EditGameDialogState extends State<_EditGameDialog> {
  late final TextEditingController _name;
  late GameEngine _engine;
  late Set<ModLoaderType> _loaders;
  String? _communityId;
  bool _loadedCommunities = false;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.game.name);
    _engine = widget.game.engine;
    _loaders = widget.game.loaders.toSet();
    _communityId = widget.game.communityId;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final browse = context.read<BrowseController>();
      if (browse.communities.isEmpty) await browse.loadCommunities();
      if (mounted) setState(() => _loadedCommunities = true);
    });
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final browse = context.watch<BrowseController>();
    final communities = browse.communities;
    return AlertDialog(
      title: const Text('Edit game details'),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _name,
                decoration: const InputDecoration(labelText: 'Display name'),
                textCapitalization: TextCapitalization.words,
              ),
              const SizedBox(height: 14),
              DropdownButtonFormField<GameEngine>(
                initialValue: _engine,
                decoration: const InputDecoration(labelText: 'Game engine'),
                dropdownColor: AppColors.surfaceHigher,
                items: [for (final e in GameEngine.values) DropdownMenuItem(value: e, child: Text(e.label))],
                onChanged: (value) => setState(() => _engine = value ?? _engine),
              ),
              const SizedBox(height: 16),
              Text('Mod loaders detected / used', style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final loader in ModLoaderType.values)
                    FilterChip(
                      label: Text(loader.label),
                      selected: _loaders.contains(loader),
                      onSelected: (selected) {
                        setState(() {
                          if (selected) {
                            _loaders.add(loader);
                          } else {
                            _loaders.remove(loader);
                          }
                        });
                      },
                    ),
                ],
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<String?>(
                initialValue: _communityId != null && communities.any((c) => c.identifier == _communityId) ? _communityId : null,
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: 'Thunderstore community',
                  helperText: browse.communityError != null
                      ? 'Could not load communities: ${browse.communityError}'
                      : (_loadedCommunities ? 'Used by "Browse mods for this game". Empty = match by game name.' : 'Loading communities…'),
                  helperMaxLines: 2,
                ),
                dropdownColor: AppColors.surfaceHigher,
                items: [
                  const DropdownMenuItem<String?>(value: null, child: Text('Auto (match by name)')),
                  for (final c in communities) DropdownMenuItem<String?>(value: c.identifier, child: Text('${c.name} (${c.identifier})', overflow: TextOverflow.ellipsis)),
                ],
                onChanged: (value) => setState(() => _communityId = value),
              ),
              const SizedBox(height: 10),
              const Text(
                'Loader selection controls where mods are installed. Use the full loader names only when you know the game uses them.',
                style: TextStyle(fontSize: 12, color: AppColors.textMuted, height: 1.4),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () async {
            final games = context.read<GamesController>();
            final nextLoaders = _loaders.toList();
            await games.updateGame(
              widget.game.id,
              name: _name.text.trim(),
              engine: _engine,
              loaders: nextLoaders,
              communityId: _communityId,
              clearCommunity: _communityId == null,
            );
            if (context.mounted) Navigator.pop(context);
          },
          child: const Text('Save changes'),
        ),
      ],
    );
  }
}
