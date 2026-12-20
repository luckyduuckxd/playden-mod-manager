import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app_services.dart';
import '../../controllers/activity_controller.dart';
import '../../controllers/connection_controller.dart';
import '../../controllers/games_controller.dart';
import '../../controllers/library_controller.dart';
import '../../core/formatters.dart';
import '../../models/activity.dart';
import '../../models/connection_config.dart';
import '../../models/download_task.dart';
import '../../models/game.dart';
import '../../services/download_manager.dart';
import '../app_shell.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';
import 'game_details_screen.dart';
import 'manual_install_screen.dart';

class DashboardScreen extends StatelessWidget {
  const DashboardScreen({super.key});

  Future<void> _scan(BuildContext context) async {
    final games = context.read<GamesController>();
    final services = Provider.of<AppServices>(context, listen: false);
    await games.scan();
    if (context.mounted) {
      if (games.error != null) {
        showSnack(context, games.error!, isError: true);
      } else if (games.scanStatus != null) {
        showSnack(context, games.scanStatus!);
      }
    }
    await services.refreshAfterRemoteChange();
  }

  @override
  Widget build(BuildContext context) {
    final connection = context.watch<ConnectionController>();
    final games = context.watch<GamesController>();
    final library = context.watch<LibraryController>();
    final activity = context.watch<ActivityController>();
    final downloads = context.watch<DownloadManager>();
    final connected = connection.isConnected;
    final installed = library.mods;
    final enabled = installed.where((m) => m.enabled).length;
    final backupBytes = library.backups.fold<int>(0, (sum, b) => sum + b.size);

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 40),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1240),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PageHeader(
                title: 'Dashboard',
                subtitle: connected
                    ? 'Connected to ${connection.config.label} at ${connection.config.endpoint}.'
                    : 'Manage PlayDen mods on your PS5 from your phone or desktop.',
                actions: [
                  if (connected)
                    FilledButton.icon(
                      onPressed: games.scanning ? null : () => _scan(context),
                      icon: games.scanning
                          ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF0A0E17)))
                          : const Icon(Icons.radar_rounded, size: 18),
                      label: Text(games.scanning ? 'Scanning…' : 'Scan games'),
                    ),
                  OutlinedButton.icon(
                    onPressed: () => HomeShellScope.go(context, AppDestination.browser),
                    icon: const Icon(Icons.travel_explore_rounded, size: 18),
                    label: const Text('Browse mods'),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              if (!connected) ...[
                _OnboardingCard(connection: connection),
                const SizedBox(height: 16),
              ],
              if (games.error != null && connected) ...[
                ErrorBanner(games.error!, title: 'Game scan', onDismiss: games.clearError),
                const SizedBox(height: 12),
              ],
              if (games.scanning) ...[
                AppCard(
                  child: LinearProgressCard(label: 'Scanning /data/playden-games/', detail: games.scanStatus),
                ),
                const SizedBox(height: 16),
              ],
              ResponsiveWrap(
                minItemWidth: 210,
                children: [
                  _StatCard(
                    icon: Icons.sports_esports_rounded,
                    color: AppColors.primary,
                    label: 'Games detected',
                    value: '${games.games.length}',
                    caption: games.games.isEmpty ? 'Scan your PS5 to find games' : 'in /data/playden-games',
                    onTap: () => HomeShellScope.go(context, AppDestination.games),
                  ),
                  _StatCard(
                    icon: Icons.extension_rounded,
                    color: AppColors.secondary,
                    label: 'Installed mods',
                    value: '${installed.length}',
                    caption: installed.isEmpty ? 'Nothing installed yet' : '$enabled enabled · ${installed.length - enabled} disabled',
                    onTap: () => HomeShellScope.go(context, AppDestination.installed),
                  ),
                  _StatCard(
                    icon: Icons.restore_rounded,
                    color: AppColors.warning,
                    label: 'Backups',
                    value: '${library.backups.length}',
                    caption: '${formatBytes(backupBytes)} of original files',
                    onTap: () => HomeShellScope.go(context, AppDestination.installed),
                  ),
                  _StatCard(
                    icon: Icons.download_rounded,
                    color: const Color(0xFF63B3FF),
                    label: 'Downloads',
                    value: '${downloads.activeCount}',
                    caption: downloads.activeCount == 0 ? 'No active downloads' : 'active right now',
                    onTap: () => HomeShellScope.go(context, AppDestination.downloads),
                  ),
                ],
              ),
              const SizedBox(height: 22),
              if (downloads.tasks.any((t) => t.status.isActive)) ...[
                const SectionTitle('Active downloads', subtitle: 'Downloads continue while you browse other screens.'),
                const SizedBox(height: 10),
                for (final task in downloads.tasks.where((t) => t.status.isActive).take(3))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: AppCard(
                      padding: const EdgeInsets.all(14),
                      child: LinearProgressCard(
                        label: '${task.namespace}-${task.name} ${task.version}',
                        fraction: task.effectiveProgress,
                        detail: task.status == DownloadStatus.downloading
                            ? '${formatBytes(task.receivedBytes)} of ${formatBytes(task.totalBytes)}${task.bytesPerSecond != null ? ' · ${formatBytes(task.bytesPerSecond)}/s' : ''}'
                            : 'Queued',
                      ),
                    ),
                  ),
                const SizedBox(height: 12),
              ],
              LayoutBuilder(builder: (context, constraints) {
                final wide = constraints.maxWidth >= 900;
                final left = Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SectionTitle(
                      'Your games',
                      subtitle: games.games.isEmpty ? 'No games scanned yet' : '${games.games.length} in your PlayDen library',
                      trailing: TextButton(
                        onPressed: () => HomeShellScope.go(context, AppDestination.games),
                        child: const Text('View all'),
                      ),
                    ),
                    const SizedBox(height: 10),
                    if (games.games.isEmpty)
                      AppCard(
                        child: EmptyState(
                          icon: Icons.sports_esports_outlined,
                          title: 'No games yet',
                          message: connected
                              ? 'Scan /data/playden-games/ on your PS5 to detect installed games and their mod loaders.'
                              : 'Connect to your PS5 over SFTP or FTP, then scan /data/playden-games/ to get started.',
                          action: connected
                              ? FilledButton.icon(
                                  onPressed: games.scanning ? null : () => _scan(context),
                                  icon: const Icon(Icons.radar_rounded, size: 18),
                                  label: const Text('Scan games'),
                                )
                              : FilledButton.icon(
                                  onPressed: () => HomeShellScope.go(context, AppDestination.connection),
                                  icon: const Icon(Icons.lan_rounded, size: 18),
                                  label: const Text('Set up connection'),
                                ),
                        ),
                      )
                    else
                      ...games.sortedByName.take(4).map((game) => Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: _GameTile(game: game),
                          )),
                    const SizedBox(height: 10),
                    AppCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const SectionTitle('Quick actions'),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 10,
                            runSpacing: 10,
                            children: [
                              OutlinedButton.icon(
                                onPressed: () => HomeShellScope.go(context, AppDestination.browser),
                                icon: const Icon(Icons.travel_explore_rounded, size: 18),
                                label: const Text('Browse Thunderstore'),
                              ),
                              OutlinedButton.icon(
                                onPressed: () {
                                  final game = games.games.isEmpty ? null : games.games.first;
                                  if (game == null) {
                                    showSnack(context, 'Scan your games first so manual installs know where to place files.', isError: true);
                                    return;
                                  }
                                  Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ManualInstallScreen()));
                                },
                                icon: const Icon(Icons.folder_zip_outlined, size: 18),
                                label: const Text('Manual install from archive'),
                              ),
                              OutlinedButton.icon(
                                onPressed: () => HomeShellScope.go(context, AppDestination.profiles),
                                icon: const Icon(Icons.layers_outlined, size: 18),
                                label: const Text('Manage profiles'),
                              ),
                              OutlinedButton.icon(
                                onPressed: () => HomeShellScope.go(context, AppDestination.settings),
                                icon: const Icon(Icons.receipt_long_outlined, size: 18),
                                label: const Text('View logs'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                );
                final right = Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SectionTitle(
                      'Recent activity',
                      subtitle: 'Installs, updates and backups',
                      trailing: activity.loading
                          ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                          : IconButton(
                              tooltip: 'Refresh activity',
                              onPressed: () => activity.refresh(),
                              icon: const Icon(Icons.refresh_rounded, size: 20),
                            ),
                    ),
                    const SizedBox(height: 10),
                    AppCard(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      child: activity.activity.isEmpty
                          ? const EmptyState(
                              icon: Icons.history_rounded,
                              title: 'No activity yet',
                              message: 'Installs, updates, backups and profile changes will appear here.',
                            )
                          : Column(
                              children: [
                                for (final entry in activity.activity.take(10)) _ActivityRow(entry: entry),
                              ],
                            ),
                    ),
                    const SizedBox(height: 14),
                    const CalloutBox(
                      kind: CalloutKind.warning,
                      title: 'PS5 / PlayDen compatibility is not guaranteed',
                      message: 'Thunderstore mods are built for the Windows version of each game. PlayDen runs games through Wine, so test every mod in-game after installing and keep the automatic backups until you are happy.',
                    ),
                  ],
                );
                if (!wide) {
                  return Column(children: [left, const SizedBox(height: 22), right]);
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 5, child: left),
                    const SizedBox(width: 20),
                    Expanded(flex: 4, child: right),
                  ],
                );
              }),
            ],
          ),
        ),
      ),
    );
  }
}

class _OnboardingCard extends StatelessWidget {
  const _OnboardingCard({required this.connection});

  final ConnectionController connection;

  @override
  Widget build(BuildContext context) {
    final failed = connection.state.status == ConnectionStatus.failed;
    return AppCard(
      padding: const EdgeInsets.all(22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const IconTile(icon: Icons.rocket_launch_rounded, color: AppColors.primary, size: 46),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Welcome to PlayDen Mod Manager', style: Theme.of(context).textTheme.titleLarge),
                    const SizedBox(height: 3),
                    const Text('An independent companion for installing, updating and backing up mods on PlayDen PS5 games over SFTP or FTP.', style: TextStyle(color: AppColors.textMuted, fontSize: 13.5, height: 1.4)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: const [
              _Step(number: '1', title: 'Connect to your PS5', text: 'Choose SFTP or FTP, enter the PS5 IP and credentials. SFTP pins the host key on first connect.'),
              _Step(number: '2', title: 'Scan your games', text: 'Folders in /data/playden-games/ are inspected for executables, engine and mod loaders.'),
              _Step(number: '3', title: 'Install mods safely', text: 'Browse Thunderstore or pick an archive. Review backups and permissions before anything is written.'),
            ],
          ),
          if (failed && connection.error != null) ...[
            const SizedBox(height: 14),
            ErrorBanner(connection.error!, title: 'Connection error', onDismiss: connection.clearError),
          ],
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: () => HomeShellScope.go(context, AppDestination.connection),
            icon: const Icon(Icons.lan_rounded, size: 19),
            label: Text(failed ? 'Review connection settings' : 'Set up connection'),
          ),
        ],
      ),
    );
  }
}

class _Step extends StatelessWidget {
  const _Step({required this.number, required this.title, required this.text});
  final String number;
  final String title;
  final String text;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 250),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 26,
            height: 26,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: AppColors.primary.withValues(alpha: 0.16), shape: BoxShape.circle),
            child: Text(number, style: const TextStyle(color: AppColors.primary, fontWeight: FontWeight.w800, fontSize: 12.5)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
                const SizedBox(height: 2),
                Text(text, style: const TextStyle(color: AppColors.textMuted, fontSize: 12.5, height: 1.4)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({required this.icon, required this.color, required this.label, required this.value, required this.caption, this.onTap});

  final IconData icon;
  final Color color;
  final String label;
  final String value;
  final String caption;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      onTap: onTap,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IconTile(icon: icon, color: color, size: 38),
              const Spacer(),
              Icon(Icons.chevron_right_rounded, color: AppColors.textFaint, size: 20),
            ],
          ),
          const SizedBox(height: 14),
          Text(value, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w800, letterSpacing: -0.6, height: 1)),
          const SizedBox(height: 5),
          Text(label, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
          const SizedBox(height: 1),
          Text(caption, style: const TextStyle(fontSize: 12, color: AppColors.textMuted), maxLines: 1, overflow: TextOverflow.ellipsis),
        ],
      ),
    );
  }
}

class _GameTile extends StatelessWidget {
  const _GameTile({required this.game});
  final Game game;

  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryController>();
    final mods = library.forGame(game.id);
    return AppCard(
      onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => GameDetailsScreen(gameId: game.id))),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          IconTile(icon: game.engine == GameEngine.unreal ? Icons.videogame_asset_rounded : Icons.sports_esports_rounded, color: AppColors.primary, size: 42),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(game.name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14.5), maxLines: 1, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 2),
                Text('App ID ${game.appId} · ${game.engine.shortLabel}${game.loaders.isEmpty ? '' : ' · ${game.primaryLoader!.shortLabel}'}',
                    style: const TextStyle(color: AppColors.textMuted, fontSize: 12.5), maxLines: 1, overflow: TextOverflow.ellipsis),
              ],
            ),
          ),
          if (mods.isNotEmpty) ...[
            StatusPill(label: '${mods.length} mod${mods.length == 1 ? '' : 's'}', color: AppColors.secondary, dense: true),
            const SizedBox(width: 8),
          ],
          const Icon(Icons.chevron_right_rounded, color: AppColors.textFaint, size: 20),
        ],
      ),
    );
  }
}

class _ActivityRow extends StatelessWidget {
  const _ActivityRow({required this.entry});
  final ActivityEntry entry;

  @override
  Widget build(BuildContext context) {
    final (icon, color) = switch (entry.level) {
      ActivityLevel.success => (Icons.check_circle_rounded, AppColors.secondary),
      ActivityLevel.warning => (Icons.warning_amber_rounded, AppColors.warning),
      ActivityLevel.error => (Icons.error_rounded, AppColors.danger),
      ActivityLevel.info => (Icons.bolt_rounded, AppColors.primary),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(padding: const EdgeInsets.only(top: 1), child: Icon(icon, size: 18, color: color)),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(entry.message, style: const TextStyle(fontSize: 13.5, height: 1.4)),
                const SizedBox(height: 2),
                Text(formatShortDate(entry.createdAt), style: const TextStyle(fontSize: 11.5, color: AppColors.textFaint)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
