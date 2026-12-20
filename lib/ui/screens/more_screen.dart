import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../controllers/connection_controller.dart';
import '../../services/download_manager.dart';
import '../app_shell.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';

class MoreScreen extends StatelessWidget {
  const MoreScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final downloads = context.watch<DownloadManager>();
    final connection = context.watch<ConnectionController>();

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 40),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const PageHeader(
                title: 'More',
                subtitle: 'Downloads, profiles, connection settings and logs.',
              ),
              const SizedBox(height: 8),
              _MoreTile(
                icon: Icons.download_rounded,
                title: 'Downloads',
                subtitle: downloads.activeCount > 0
                    ? '${downloads.activeCount} active download${downloads.activeCount == 1 ? '' : 's'}'
                    : '${downloads.tasks.length} download entr${downloads.tasks.length == 1 ? 'y' : 'ies'}',
                badge: downloads.activeCount > 0 ? '${downloads.activeCount}' : null,
                onTap: () => HomeShellScope.go(context, AppDestination.downloads),
              ),
              _MoreTile(
                icon: Icons.layers_rounded,
                title: 'Profiles',
                subtitle: 'Save and switch mod loadouts per game, import/export JSON.',
                onTap: () => HomeShellScope.go(context, AppDestination.profiles),
              ),
              _MoreTile(
                icon: Icons.lan_rounded,
                title: 'SFTP / FTP Connection',
                subtitle: connection.isConnected
                    ? 'Connected to ${connection.config.endpoint}'
                    : 'Not connected — enter PS5 host, port and credentials.',
                badge: connection.isConnected ? 'Online' : null,
                onTap: () => HomeShellScope.go(context, AppDestination.connection),
              ),
              _MoreTile(
                icon: Icons.tune_rounded,
                title: 'Settings & Logs',
                subtitle: 'App preferences, storage locations, activity log and privacy notes.',
                onTap: () => HomeShellScope.go(context, AppDestination.settings),
              ),
              const SizedBox(height: 18),
              const CalloutBox(
                kind: CalloutKind.info,
                title: 'PlayDen Mod Manager',
                message: 'Independent community tool for managing mods on PlayDen PS5 game folders over SFTP or FTP. Not affiliated with PlayDen or Thunderstore.',
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MoreTile extends StatelessWidget {
  const _MoreTile({required this.icon, required this.title, required this.subtitle, required this.onTap, this.badge});

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final String? badge;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: AppCard(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        onTap: onTap,
        child: Row(
          children: [
            IconTile(icon: icon, color: AppColors.primary, size: 44),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                      ),
                      if (badge != null) ...[
                        const SizedBox(width: 8),
                        StatusPill(label: badge!, color: AppColors.secondary, dense: true),
                      ],
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(subtitle, style: const TextStyle(color: AppColors.textMuted, fontSize: 12.5, height: 1.35)),
                ],
              ),
            ),
            const SizedBox(width: 8),
            const Icon(Icons.chevron_right_rounded, color: AppColors.textFaint),
          ],
        ),
      ),
    );
  }
}
