import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../controllers/install_controller.dart';
import '../../core/formatters.dart';
import '../../models/game.dart';
import '../../models/install_plan.dart';
import '../../models/installed_mod.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';

/// Shows the complete install plan (packages, file targets, backups, permission
/// decisions and warnings) and lets the user confirm execution.
class PlanReviewScreen extends StatelessWidget {
  const PlanReviewScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<InstallController>();
    final plan = controller.plan;
    final executing = controller.executing;

    Future<void> executePlan() async {
      final result = await controller.executeActivePlan();
      if (!context.mounted) return;
      if (result != null) {
        Navigator.of(context).pop(true);
      }
    }

    Future<void> cancelPlan() async {
      if (executing) return;
      final plan = controller.plan;
      if (plan != null) {
        final ok = await showConfirmDialog(
          context,
          title: 'Discard this plan?',
          message: 'Nothing has been written to the PS5 yet. Discarding removes the downloaded staging files for this plan.',
          confirmLabel: 'Discard plan',
        );
        if (!ok) return;
      }
      await controller.discardPlan();
      if (context.mounted) Navigator.of(context).pop(false);
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        if (executing) return;
        controller.discardPlan();
        Navigator.of(context).pop(false);
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: 'Close plan',
            onPressed: executing ? null : cancelPlan,
            icon: const Icon(Icons.close_rounded),
          ),
          title: const Text('Review install plan'),
        ),
        body: plan == null
            ? const EmptyState(
                icon: Icons.fact_check_outlined,
                title: 'No plan to review',
                message: 'Build a plan from a mod page or the manual installer first.',
              )
            : Column(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 1040),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text('${plan.primaryPackage?.fullName ?? 'Mod'} for ${plan.game.name}', style: Theme.of(context).textTheme.headlineSmall),
                              const SizedBox(height: 4),
                              Text(
                                'Nothing has been changed on the PS5 yet. Review the plan, then install.',
                                style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: AppColors.textMuted),
                              ),
                              const SizedBox(height: 16),
                              if (executing) ...[
                                AppCard(
                                  child: LinearProgressCard(
                                    label: controller.progress?.message ?? 'Working…',
                                    fraction: controller.progress?.fraction,
                                    detail: controller.progress == null
                                        ? null
                                        : 'Phase: ${_phaseLabel(controller.progress!.phase)}',
                                  ),
                                ),
                                const SizedBox(height: 14),
                              ],
                              if (controller.error != null) ...[
                                ErrorBanner(controller.error!, title: 'Install did not complete', onDismiss: controller.clearError),
                                const SizedBox(height: 14),
                              ],
                              if (plan.warnings.isNotEmpty) ...[
                                for (final w in plan.warnings)
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 8),
                                    child: CalloutBox(kind: CalloutKind.warning, message: w),
                                  ),
                                const SizedBox(height: 6),
                              ],
                              ResponsiveWrap(
                                minItemWidth: 150,
                                spacing: 10,
                                runSpacing: 10,
                                children: [
                                  _PlanStat(label: 'Packages', value: '${plan.packages.length}', icon: Icons.inventory_2_outlined),
                                  _PlanStat(label: 'New files', value: '${plan.newFileCount}', icon: Icons.note_add_outlined, color: AppColors.secondary),
                                  _PlanStat(label: 'Replaced files', value: '${plan.replaceFileCount}', icon: Icons.find_replace_rounded, color: AppColors.warning),
                                  _PlanStat(label: 'Backups to take', value: '${plan.backupCount}', icon: Icons.restore_rounded, color: const Color(0xFF63B3FF)),
                                  _PlanStat(label: 'Upload size', value: formatBytes(plan.totalUploadBytes), icon: Icons.cloud_upload_outlined),
                                ],
                              ),
                              const SizedBox(height: 20),
                              const SectionTitle('Packages'),
                              const SizedBox(height: 8),
                              for (final pkg in plan.packages)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 8),
                                  child: AppCard(
                                    padding: const EdgeInsets.all(14),
                                    child: Row(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        IconTile(
                                          icon: pkg.isDependency ? Icons.account_tree_outlined : Icons.extension_rounded,
                                          color: pkg.isDependency ? AppColors.textMuted : AppColors.primary,
                                          size: 38,
                                        ),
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
                                                  Text(pkg.fullName, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14.5)),
                                                  StatusPill(label: pkg.version, color: AppColors.primary, dense: true),
                                                  if (pkg.isDependency) const StatusPill(label: 'Dependency', color: AppColors.textMuted, dense: true),
                                                  if (pkg.isUpdate) StatusPill(label: 'Update from ${pkg.replacesVersion}', color: AppColors.warning, dense: true),
                                                  StatusPill(label: pkg.loader.label, color: AppColors.secondary, dense: true),
                                                ],
                                              ),
                                              const SizedBox(height: 5),
                                              Text(
                                                '${pkg.source.label}${pkg.requestedBy != null ? ' · required by ${pkg.requestedBy}' : ''}',
                                                style: const TextStyle(fontSize: 12.5, color: AppColors.textMuted),
                                              ),
                                              const SizedBox(height: 2),
                                              Text('Install root: ${pkg.installRoot}', style: const TextStyle(fontSize: 12, color: AppColors.textFaint, fontFamily: 'monospace')),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              const SizedBox(height: 14),
                              SectionTitle('Files to write', subtitle: '${plan.files.length} file${plan.files.length == 1 ? '' : 's'} · ${formatBytes(plan.totalUploadBytes)} total'),
                              const SizedBox(height: 8),
                              for (final f in plan.files) _PlannedFileCard(file: f, gameRoot: plan.game.remotePath),
                              if (plan.obsoleteFiles.isNotEmpty) ...[
                                const SizedBox(height: 14),
                                SectionTitle('Obsolete files from the previous version', subtitle: '${plan.obsoleteFiles.length} file${plan.obsoleteFiles.length == 1 ? '' : 's'} will be cleaned up'),
                                const SizedBox(height: 8),
                                for (final obs in plan.obsoleteFiles)
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 8),
                                    child: AppCard(
                                      padding: const EdgeInsets.all(14),
                                      child: Row(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Icon(obs.backupId != null ? Icons.restore_rounded : Icons.remove_circle_outline_rounded, color: AppColors.warning, size: 20),
                                          const SizedBox(width: 10),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                Text(obs.remotePath, style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5)),
                                                const SizedBox(height: 3),
                                                Text(
                                                  obs.backupId != null
                                                      ? 'The original game file is still backed up and will be restored in its place.'
                                                      : 'Created by the previous mod version; it will be removed.',
                                                  style: const TextStyle(fontSize: 12.5, color: AppColors.textMuted),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  Container(
                    decoration: const BoxDecoration(color: AppColors.surface, border: Border(top: BorderSide(color: AppColors.border))),
                    padding: EdgeInsets.fromLTRB(20, 12, 20, 12 + MediaQuery.of(context).padding.bottom),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 1040),
                        child: Row(
                          children: [
                            OutlinedButton(
                              onPressed: executing ? null : cancelPlan,
                              child: const Text('Cancel'),
                            ),
                            const Spacer(),
                            Flexible(
                              child: Text(
                                '${plan.files.length} file${plan.files.length == 1 ? '' : 's'} · ${plan.backupCount} backup${plan.backupCount == 1 ? '' : 's'} · verified after transfer',
                                style: const TextStyle(color: AppColors.textMuted, fontSize: 12.5),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(width: 12),
                            FilledButton.icon(
                              onPressed: executing ? null : executePlan,
                              icon: executing
                                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF0A0E17)))
                                  : const Icon(Icons.rocket_launch_rounded, size: 18),
                              label: Text(executing ? 'Installing…' : 'Install now'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  static String _phaseLabel(String phase) => switch (phase) {
        'prepare' => 'Preparing',
        'backup' => 'Backing up originals',
        'upload' => 'Uploading',
        'apply' => 'Applying',
        'verify' => 'Verifying',
        'cleanup' => 'Cleaning up old files',
        'finalize' => 'Saving records',
        'done' => 'Done',
        _ => phase,
      };
}

class _PlanStat extends StatelessWidget {
  const _PlanStat({required this.label, required this.value, required this.icon, this.color = AppColors.primary});

  final String label;
  final String value;
  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      child: Row(
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(value, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15, height: 1.15)),
                Text(label, style: const TextStyle(fontSize: 11.5, color: AppColors.textMuted), maxLines: 1, overflow: TextOverflow.ellipsis),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PlannedFileCard extends StatelessWidget {
  const _PlannedFileCard({required this.file, required this.gameRoot});

  final PlannedFile file;
  final String gameRoot;

  String get _relative {
    if (file.remotePath.startsWith('$gameRoot/')) return file.remotePath.substring(gameRoot.length + 1);
    return file.remotePath;
  }

  (String, Color) get _actionBadge {
    switch (file.action) {
      case PlannedFileAction.create:
        return ('New file', AppColors.secondary);
      case PlannedFileAction.replace:
        return switch (file.backupMode) {
          PlannedBackupMode.newBackup => ('Replace · backup original', AppColors.warning),
          PlannedBackupMode.reuseOriginalBackup => ('Replace · keeps original backup', AppColors.warning),
          PlannedBackupMode.overwriteModCreated => ('Replace mod file', AppColors.primary),
          PlannedBackupMode.none => ('Replace', AppColors.warning),
        };
    }
  }

  @override
  Widget build(BuildContext context) {
    final (badge, color) = _actionBadge;
    final modeChanged = file.changesPermissions;
    final modeText = modeChanged
        ? '${formatMode(file.originalMode!)} → ${formatMode(file.proposedMode)}'
        : formatMode(file.proposedMode);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: AppCard(
        padding: const EdgeInsets.all(13),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Icon(file.isNew ? Icons.add_circle_outline_rounded : Icons.sync_alt_rounded, size: 18, color: color),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: SelectableText(
                    _relative,
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5, height: 1.4),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                StatusPill(label: badge, color: color, dense: true),
                StatusPill(label: 'mode $modeText', color: modeChanged ? AppColors.warning : AppColors.textMuted, dense: true),
                if (file.executable) const StatusPill(label: 'executable', color: AppColors.primary, dense: true),
                StatusPill(label: formatBytes(file.size), color: AppColors.textMuted, dense: true),
                StatusPill(label: file.verifyByHash ? 'SHA-256 verified' : 'size verified', color: AppColors.textMuted, dense: true),
                StatusPill(label: 'from ${file.packageFullName}', color: AppColors.textFaint, dense: true),
              ],
            ),
            const SizedBox(height: 7),
            Text(
              'Permission: ${file.modeReason}',
              style: const TextStyle(fontSize: 12, color: AppColors.textMuted, height: 1.4),
            ),
          ],
        ),
      ),
    );
  }
}
