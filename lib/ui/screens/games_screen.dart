import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app_services.dart';
import '../../controllers/connection_controller.dart';
import '../../controllers/games_controller.dart';
import '../../controllers/library_controller.dart';
import '../../core/formatters.dart';
import '../../models/game.dart';
import '../app_shell.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';
import 'game_details_screen.dart';

class GamesScreen extends StatelessWidget {
  const GamesScreen({super.key});

  Future<void> _scan(BuildContext context) async {
    final games = context.read<GamesController>();
    final services = context.read<AppServices>();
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
    final games = context.watch<GamesController>();
    final connection = context.watch<ConnectionController>();
    final library = context.watch<LibraryController>();
    final connected = connection.isConnected;
    final list = games.sortedByName;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 40),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1240),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PageHeader(
                title: 'My Games',
                subtitle: 'Games found under /data/playden-games/ on the PS5. You can correct names, engines and loaders manually.',
                actions: [
                  if (connected)
                    FilledButton.icon(
                      onPressed: games.scanning ? null : () => _scan(context),
                      icon: games.scanning
                          ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF0A0E17)))
                          : const Icon(Icons.radar_rounded, size: 18),
                      label: Text(games.scanning ? 'Scanning…' : 'Scan PS5'),
                    )
                  else
                    FilledButton.icon(
                      onPressed: () => HomeShellScope.go(context, AppDestination.connection),
                      icon: const Icon(Icons.lan_rounded, size: 18),
                      label: const Text('Connect first'),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              if (games.error != null) ...[
                ErrorBanner(games.error!, title: 'Scan problem', onDismiss: games.clearError),
                const SizedBox(height: 12),
              ],
              if (games.scanning) ...[
                AppCard(child: LinearProgressCard(label: 'Scanning game folders', detail: games.scanStatus)),
                const SizedBox(height: 14),
              ] else if (games.scanStatus != null && connected) ...[
                CalloutBox(message: games.scanStatus!, kind: CalloutKind.info),
                const SizedBox(height: 14),
              ],
              if (!connected && list.isEmpty)
                AppCard(
                  child: EmptyState(
                    icon: Icons.lan_outlined,
                    title: 'Connect to your PS5',
                    message: 'Game detection reads /data/playden-games/ over SFTP or FTP. Set up your connection, then scan.',
                    action: FilledButton.icon(
                      onPressed: () => HomeShellScope.go(context, AppDestination.connection),
                      icon: const Icon(Icons.lan_rounded, size: 18),
                      label: const Text('Set up connection'),
                    ),
                  ),
                )
              else if (list.isEmpty && !games.scanning)
                AppCard(
                  child: EmptyState(
                    icon: Icons.sports_esports_outlined,
                    title: 'No games detected',
                    message: 'No game folders with executables were found in /data/playden-games/. Make sure PlayDen has at least one game installed, then scan again.',
                    action: connected
                        ? FilledButton.icon(
                            onPressed: () => _scan(context),
                            icon: const Icon(Icons.radar_rounded, size: 18),
                            label: const Text('Scan again'),
                          )
                        : null,
                  ),
                )
              else
                ResponsiveWrap(
                  minItemWidth: 330,
                  children: [
                    for (final game in list) _GameCard(game: game, installedCount: library.forGame(game.id).length),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _GameCard extends StatelessWidget {
  const _GameCard({required this.game, required this.installedCount});

  final Game game;
  final int installedCount;

  @override
  Widget build(BuildContext context) {
    final engineColor = switch (game.engine) {
      GameEngine.unityMono || GameEngine.unityIl2cpp => const Color(0xFF63B3FF),
      GameEngine.unreal => const Color(0xFFB48CFF),
      GameEngine.other => AppColors.warning,
      GameEngine.unknown => AppColors.textMuted,
    };
    return AppCard(
      onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => GameDetailsScreen(gameId: game.id))),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              IconTile(
                icon: game.engine == GameEngine.unreal ? Icons.videogame_asset_rounded : Icons.sports_esports_rounded,
                color: engineColor,
                size: 46,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(game.name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15.5), maxLines: 2, overflow: TextOverflow.ellipsis),
                    const SizedBox(height: 3),
                    Text('App ID ${game.appId}', style: const TextStyle(color: AppColors.textMuted, fontSize: 12.5)),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right_rounded, color: AppColors.textFaint),
            ],
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              StatusPill(label: game.engine.label, color: engineColor, dense: true),
              if (game.loaders.isEmpty)
                const StatusPill(label: 'No mod loader', color: AppColors.warning, dense: true)
              else
                for (final loader in game.loaders) StatusPill(label: loader.shortLabel, color: AppColors.secondary, dense: true),
              if (installedCount > 0) StatusPill(label: '$installedCount mod${installedCount == 1 ? '' : 's'}', color: AppColors.primary, dense: true),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              const Icon(Icons.terminal_rounded, size: 14, color: AppColors.textFaint),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  game.executableName,
                  style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (game.lastScanned != null) Text(formatShortDate(game.lastScanned), style: const TextStyle(fontSize: 11.5, color: AppColors.textFaint)),
            ],
          ),
        ],
      ),
    );
  }
}
