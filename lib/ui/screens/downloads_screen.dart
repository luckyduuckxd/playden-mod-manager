import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../controllers/games_controller.dart';
import '../../core/formatters.dart';
import '../../models/download_task.dart';
import '../../services/download_manager.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';

class DownloadsScreen extends StatelessWidget {
  const DownloadsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final manager = context.watch<DownloadManager>();
    final games = context.watch<GamesController>().games;
    final gameNames = {for (final g in games) g.id: g.name};
    final tasks = manager.tasks;
    final active = tasks.where((t) => t.status.isActive).length;
    final finished = tasks.where((t) => t.status.isTerminal).length;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 40),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1040),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PageHeader(
                title: 'Downloads',
                subtitle: 'Package archives downloaded from Thunderstore (HTTPS only). Up to 3 downloads run at once.',
                actions: [
                  if (finished > 0)
                    OutlinedButton.icon(
                      onPressed: manager.hasActive ? null : () async {
                        final ok = await showConfirmDialog(
                          context,
                          title: 'Clear finished downloads?',
                          message: 'Completed, failed and canceled entries are removed from this list. Cached archives of completed downloads are kept so installs do not need to download again.',
                          confirmLabel: 'Clear finished',
                        );
                        if (ok) await manager.clearFinished();
                      },
                      icon: const Icon(Icons.cleaning_services_outlined, size: 18),
                      label: Text('Clear finished ($finished)'),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              CalloutBox(
                kind: CalloutKind.info,
                title: active == 0 ? 'No downloads in progress' : '$active active download${active == 1 ? '' : 's'}',
                message: 'Archives are cached locally and re-verified when extracted. Nothing downloaded is ever executed — only game mod files are copied to the PS5.',
              ),
              const SizedBox(height: 16),
              if (tasks.isEmpty)
                const AppCard(
                  child: EmptyState(
                    icon: Icons.download_outlined,
                    title: 'No downloads yet',
                    message: 'Choose a mod in Mod Browser and start an install — its archive and dependencies will appear here with live progress.',
                  ),
                )
              else
                for (final task in tasks)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _DownloadCard(
                      task: task,
                      gameName: gameNames[task.gameId] ?? task.gameId,
                      onRetry: () => manager.retry(task.id),
                      onCancel: () => manager.cancel(task.id),
                      onRemove: () async {
                        final ok = await showConfirmDialog(
                          context,
                          title: 'Remove download entry?',
                          message: task.status == DownloadStatus.completed
                              ? 'The cached archive file and this entry will be deleted. Reinstalling this version will download it again.'
                              : 'This download entry will be removed from the list.',
                          confirmLabel: 'Remove',
                          danger: task.status == DownloadStatus.completed,
                        );
                        if (ok) await manager.remove(task.id, deleteFile: true);
                      },
                    ),
                  ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DownloadCard extends StatelessWidget {
  const _DownloadCard({required this.task, required this.gameName, required this.onRetry, required this.onCancel, required this.onRemove});

  final DownloadTask task;
  final String gameName;
  final VoidCallback onRetry;
  final VoidCallback onCancel;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final (color, icon) = switch (task.status) {
      DownloadStatus.queued => (AppColors.textMuted, Icons.schedule_rounded),
      DownloadStatus.downloading => (AppColors.primary, Icons.downloading_rounded),
      DownloadStatus.completed => (AppColors.secondary, Icons.check_circle_rounded),
      DownloadStatus.failed => (AppColors.danger, Icons.error_rounded),
      DownloadStatus.canceled => (AppColors.warning, Icons.cancel_rounded),
    };
    final active = task.status.isActive;
    return AppCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IconTile(icon: icon, color: color, size: 40),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${task.namespace}-${task.name} ${task.version}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14.5), maxLines: 1, overflow: TextOverflow.ellipsis),
                    const SizedBox(height: 2),
                    Text('For $gameName · added ${formatShortDate(task.createdAt)}', style: const TextStyle(color: AppColors.textMuted, fontSize: 12.5), maxLines: 1, overflow: TextOverflow.ellipsis),
                  ],
                ),
              ),
              StatusPill(label: task.status.label, color: color, dense: true),
              const SizedBox(width: 4),
            ],
          ),
          const SizedBox(height: 12),
          if (active)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: LinearProgressCard(
                label: task.status == DownloadStatus.downloading
                    ? '${formatBytes(task.receivedBytes)}${task.totalBytes != null ? ' of ${formatBytes(task.totalBytes)}' : ''}'
                    : 'Waiting for a free slot…',
                fraction: task.totalBytes == null && task.progress == null ? null : task.effectiveProgress,
                detail: task.bytesPerSecond != null ? '${formatBytes(task.bytesPerSecond)}/s' : null,
              ),
            ),
          if (task.error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(task.error!, style: const TextStyle(color: AppColors.danger, fontSize: 12.5, height: 1.4)),
            ),
          if (task.status == DownloadStatus.completed)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: SelectableText(task.filePath, style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5, color: AppColors.textMuted)),
            ),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              if (active)
                OutlinedButton.icon(onPressed: onCancel, icon: const Icon(Icons.stop_rounded, size: 17), label: const Text('Cancel'))
              else ...[
                if (task.status == DownloadStatus.failed || task.status == DownloadStatus.canceled)
                  OutlinedButton.icon(onPressed: onRetry, icon: const Icon(Icons.refresh_rounded, size: 17), label: const Text('Retry')),
                const SizedBox(width: 8),
                OutlinedButton.icon(onPressed: onRemove, icon: const Icon(Icons.delete_outline_rounded, size: 17, color: AppColors.danger), label: const Text('Remove')),
              ],
            ],
          ),
        ],
      ),
    );
  }
}
