import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../app_services.dart';
import '../../controllers/games_controller.dart';
import '../../controllers/library_controller.dart';
import '../../controllers/profiles_controller.dart';
import '../../core/formatters.dart';
import '../../models/game.dart';
import '../../models/installed_mod.dart';
import '../../models/profile.dart';
import '../../services/profile_service.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';

class ProfilesScreen extends StatefulWidget {
  const ProfilesScreen({super.key});

  @override
  State<ProfilesScreen> createState() => _ProfilesScreenState();
}

class _ProfilesScreenState extends State<ProfilesScreen> {
  Future<void> _createProfile() async {
    final games = context.read<GamesController>().games;
    if (games.isEmpty) {
      showSnack(context, 'Scan your PS5 and install some mods first — a profile captures the current mod selection of a game.', isError: true);
      return;
    }
    final result = await showDialog<_CreateProfileResult>(
      context: context,
      builder: (_) => _CreateProfileDialog(games: games),
    );
    if (result == null || !mounted) return;
    final controller = context.read<ProfilesController>();
    final profile = await controller.createFromCurrent(game: result.game, name: result.name, description: result.description);
    if (!mounted) return;
    if (profile == null) {
      showSnack(context, controller.error ?? 'Could not create profile.', isError: true);
    } else {
      showSnack(context, 'Profile "${profile.name}" saved with ${profile.entries.length} mod${profile.entries.length == 1 ? '' : 's'}.');
    }
  }

  Future<void> _import() async {
    final controller = context.read<ProfilesController>();
    try {
      final picked = await FilePicker.pickFile(dialogTitle: 'Choose a profile export (.json)');
      if (picked == null) return;
      final bytes = await picked.readAsBytes();
      String text;
      try {
        text = utf8.decode(bytes);
      } catch (_) {
        if (mounted) showSnack(context, 'The selected file is not UTF-8 text. Choose a PlayDen profile .json export.', isError: true);
        return;
      }
      final profile = await controller.importFromJson(text);
      if (!mounted) return;
      if (profile == null) {
        showSnack(context, controller.error ?? 'Import failed.', isError: true);
      } else {
        showSnack(context, 'Imported "${profile.name}" (${profile.entries.length} mod entries) for game ${profile.gameId}.');
      }
    } catch (e) {
      if (mounted) showSnack(context, 'Could not read the file: $e', isError: true);
    }
  }

  Future<void> _export(Profile profile) async {
    final service = context.read<ProfileService>();
    final json = service.exportProfile(profile);
    try {
      final bytes = Uint8List.fromList(utf8.encode(json));
      final uri = await FilePicker.saveFile(
        fileName: '${profile.name.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_')}.playden-profile.json',
        bytes: bytes,
        mimeType: 'application/json',
        dialogTitle: 'Export profile "${profile.name}"',
      );
      if (!mounted) return;
      if (uri != null) {
        showSnack(context, 'Profile exported.');
      }
    } catch (e) {
      if (mounted) showSnack(context, 'Could not save export: $e', isError: true);
    }
  }

  Future<void> _apply(Profile profile, List<Game> games) async {
    final controller = context.read<ProfilesController>();
    final services = context.read<AppServices>();
    Game? game;
    for (final g in games) {
      if (g.id == profile.gameId) game = g;
    }
    final ok = await showConfirmDialog(
      context,
      title: 'Apply profile "${profile.name}"?',
      message: 'The installed mods for ${game?.name ?? profile.gameId} will be changed to match this profile. Review what the profile contains:',
      confirmLabel: 'Apply profile',
      bullets: [
        if (profile.entries.isEmpty) 'The profile has no mods: all installed mods for this game will be uninstalled (originals restored).',
        for (final e in profile.entries)
          '${e.fullName} ${e.version} · ${e.source.label} · ${e.enabled ? 'enabled' : 'disabled'}',
        'Missing Thunderstore mods are downloaded automatically. Manual mods cannot be fetched and must be installed by hand.',
        'Originals are restored for removed mods and files are backed up before replacement.',
      ],
    );
    if (!ok || !mounted) return;
    if (!services.sftp.isConnected) {
      showSnack(context, 'Not connected to the PS5. Connect over SFTP or FTP before applying a profile.', isError: true);
      return;
    }
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: Text('Applying "${profile.name}"'),
        content: Consumer<ProfilesController>(
          builder: (context, c, _) => SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const LinearProgressIndicator(),
                const SizedBox(height: 14),
                Text(c.applyStatus ?? 'Preparing…', style: const TextStyle(fontSize: 13.5, color: AppColors.textMuted)),
                const SizedBox(height: 8),
                const Text('Do not close the app. Large downloads may take a while.', style: TextStyle(fontSize: 12, color: AppColors.textFaint)),
              ],
            ),
          ),
        ),
      ),
    );
    ProfileApplyResult? result;
    String? error;
    try {
      result = await controller.apply(profile);
      if (result == null) error = controller.error;
    } catch (e) {
      error = '$e';
    }
    if (!mounted) return;
    Navigator.of(context, rootNavigator: true).pop(); // progress dialog
    await services.refreshAfterRemoteChange();
    if (!mounted) return;
    if (result == null) {
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Profile could not be applied'),
          content: Text(error ?? 'Unknown error.'),
          actions: [FilledButton(onPressed: () => Navigator.pop(context), child: const Text('OK'))],
        ),
      );
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Profile applied'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Installed: ${result!.installed} · Updated: ${result.updated} · Removed: ${result.removed} · Enabled: ${result.enabled} · Disabled: ${result.disabled}'),
              if (result.warnings.isNotEmpty) ...[
                const SizedBox(height: 14),
                const Text('Warnings', style: TextStyle(fontWeight: FontWeight.w700, color: AppColors.warning)),
                const SizedBox(height: 6),
                for (final w in result.warnings)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text('• $w', style: const TextStyle(fontSize: 13, color: AppColors.textMuted, height: 1.4)),
                  ),
              ] else ...[
                const SizedBox(height: 10),
                const Text('Everything in the profile is now in place.', style: TextStyle(fontSize: 13.5, color: AppColors.textMuted)),
              ],
            ],
          ),
        ),
        actions: [FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done'))],
      ),
    );
  }

  Future<void> _snapshot(Profile profile) async {
    final ok = await showConfirmDialog(
      context,
      title: 'Update profile snapshot?',
      message: 'The profile "${profile.name}" will be overwritten with the mods currently installed for this game, including their enabled/disabled state.',
      confirmLabel: 'Update snapshot',
    );
    if (!ok || !mounted) return;
    final controller = context.read<ProfilesController>();
    final updated = await controller.snapshot(profile);
    if (!mounted) return;
    if (updated == null) {
      showSnack(context, controller.error ?? 'Could not update profile.', isError: true);
    } else {
      showSnack(context, 'Profile updated with ${updated.entries.length} mod${updated.entries.length == 1 ? '' : 's'}.');
    }
  }

  Future<void> _rename(Profile profile) async {
    final result = await showDialog<({String name, String description})>(
      context: context,
      builder: (_) => _EditProfileDialog(profile: profile),
    );
    if (result == null || !mounted) return;
    final controller = context.read<ProfilesController>();
    final ok = await controller.rename(profile, name: result.name, description: result.description);
    if (!ok && mounted) showSnack(context, controller.error ?? 'Could not rename profile.', isError: true);
  }

  Future<void> _delete(Profile profile) async {
    final ok = await showConfirmDialog(
      context,
      title: 'Delete profile?',
      message: 'The profile "${profile.name}" will be deleted. Installed mods are not changed.',
      confirmLabel: 'Delete profile',
      danger: true,
    );
    if (!ok || !mounted) return;
    final controller = context.read<ProfilesController>();
    final done = await controller.delete(profile);
    if (!done && mounted) showSnack(context, controller.error ?? 'Could not delete profile.', isError: true);
  }

  Future<void> _copyJson(Profile profile) async {
    final service = context.read<ProfileService>();
    await Clipboard.setData(ClipboardData(text: service.exportProfile(profile)));
    if (mounted) showSnack(context, 'Profile JSON copied to clipboard.');
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<ProfilesController>();
    final games = context.watch<GamesController>().games;
    final gameNames = {for (final g in games) g.id: g.name};
    final profiles = controller.profiles;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 40),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1100),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PageHeader(
                title: 'Profiles',
                subtitle: 'Save mod loadouts per game, switch between them in one step, and move them between devices with JSON export/import.',
                actions: [
                  OutlinedButton.icon(
                    onPressed: controller.applying ? null : _import,
                    icon: const Icon(Icons.file_download_outlined, size: 18),
                    label: const Text('Import profile'),
                  ),
                  FilledButton.icon(
                    onPressed: controller.applying ? null : _createProfile,
                    icon: const Icon(Icons.add_rounded, size: 19),
                    label: const Text('New profile'),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              const CalloutBox(
                kind: CalloutKind.info,
                title: 'How profiles work',
                message: 'A profile records which mods (and exact versions) are installed for one game, plus whether each is enabled. Applying a profile uninstalls mods that are not in it, downloads missing Thunderstore mods, and matches enabled states. Manual mods must be reinstalled by hand.',
              ),
              const SizedBox(height: 16),
              if (controller.error != null) ...[
                ErrorBanner(controller.error!, onDismiss: controller.load),
                const SizedBox(height: 12),
              ],
              if (controller.loading && profiles.isEmpty)
                const LoadingBlock()
              else if (profiles.isEmpty)
                AppCard(
                  child: EmptyState(
                    icon: Icons.layers_outlined,
                    title: 'No profiles yet',
                    message: 'Install the mods you want for a game, then save them as a profile. You can switch loadouts later or import a profile exported from another device.',
                    action: FilledButton.icon(
                      onPressed: _createProfile,
                      icon: const Icon(Icons.add_rounded, size: 19),
                      label: const Text('Create your first profile'),
                    ),
                  ),
                )
              else
                for (final profile in profiles)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: AppCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const IconTile(icon: Icons.layers_rounded, color: AppColors.primary, size: 42),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(profile.name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15.5)),
                                    const SizedBox(height: 2),
                                    Wrap(
                                      spacing: 6,
                                      runSpacing: 4,
                                      children: [
                                        StatusPill(label: gameNames[profile.gameId] ?? 'Game ${profile.gameId}', color: AppColors.primary, dense: true),
                                        StatusPill(label: '${profile.entries.length} mod${profile.entries.length == 1 ? '' : 's'}', color: AppColors.secondary, dense: true),
                                        StatusPill(
                                          label: '${profile.entries.where((e) => e.enabled).length} enabled',
                                          color: AppColors.textMuted,
                                          dense: true,
                                        ),
                                        if (profile.entries.any((e) => e.source.name == 'manual'))
                                          const StatusPill(label: 'contains manual mods', color: AppColors.warning, dense: true),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                              PopupMenuButton<String>(
                                tooltip: 'Profile actions',
                                onSelected: (action) {
                                  switch (action) {
                                    case 'apply':
                                      _apply(profile, games);
                                    case 'snapshot':
                                      _snapshot(profile);
                                    case 'rename':
                                      _rename(profile);
                                    case 'delete':
                                      _delete(profile);
                                    case 'copy':
                                      _copyJson(profile);
                                    case 'export':
                                      _export(profile);
                                  }
                                },
                                itemBuilder: (_) => const [
                                  PopupMenuItem(value: 'apply', child: Text('Apply profile')),
                                  PopupMenuItem(value: 'snapshot', child: Text('Update from current mods')),
                                  PopupMenuItem(value: 'rename', child: Text('Rename / edit description')),
                                  PopupMenuItem(value: 'export', child: Text('Export to file…')),
                                  PopupMenuItem(value: 'copy', child: Text('Copy JSON to clipboard')),
                                  PopupMenuItem(value: 'delete', child: Text('Delete profile')),
                                ],
                              ),
                            ],
                          ),
                          if (profile.description.trim().isNotEmpty) ...[
                            const SizedBox(height: 8),
                            Text(profile.description, style: const TextStyle(color: AppColors.textMuted, fontSize: 13.5, height: 1.4)),
                          ],
                          const SizedBox(height: 10),
                          if (profile.entries.isEmpty)
                            const Text('No mods in this profile — applying it removes all installed mods for this game.', style: TextStyle(color: AppColors.warning, fontSize: 13))
                          else
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                for (final e in profile.entries.take(8))
                                  StatusPill(
                                    label: '${e.name} ${e.version}${e.enabled ? '' : ' (off)'}',
                                    color: e.enabled ? (e.source.name == 'manual' ? AppColors.warning : AppColors.textMuted) : AppColors.textFaint,
                                    dense: true,
                                  ),
                                if (profile.entries.length > 8) StatusPill(label: '+${profile.entries.length - 8} more', color: AppColors.textFaint, dense: true),
                              ],
                            ),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              Expanded(
                                child: Text('Updated ${formatShortDate(profile.updatedAt)}', style: const TextStyle(color: AppColors.textFaint, fontSize: 12)),
                              ),
                              OutlinedButton.icon(
                                onPressed: controller.applying ? null : () => _export(profile),
                                icon: const Icon(Icons.ios_share_rounded, size: 17),
                                label: const Text('Export'),
                              ),
                              const SizedBox(width: 8),
                              FilledButton.icon(
                                onPressed: controller.applying ? null : () => _apply(profile, games),
                                icon: controller.applying && controller.applyStatus != null
                                    ? const SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF0A0E17)))
                                    : const Icon(Icons.play_arrow_rounded, size: 19),
                                label: const Text('Apply'),
                              ),
                            ],
                          ),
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

class _CreateProfileResult {
  const _CreateProfileResult(this.game, this.name, this.description);
  final Game game;
  final String name;
  final String description;
}

class _CreateProfileDialog extends StatefulWidget {
  const _CreateProfileDialog({required this.games});
  final List<Game> games;

  @override
  State<_CreateProfileDialog> createState() => _CreateProfileDialogState();
}

class _CreateProfileDialogState extends State<_CreateProfileDialog> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _description = TextEditingController();
  late String _gameId;
  String? _error;

  @override
  void initState() {
    super.initState();
    _gameId = widget.games.first.id;
  }

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryController>();
    return AlertDialog(
      title: const Text('New profile from current mods'),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DropdownButtonFormField<String>(
              initialValue: _gameId,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Game'),
              dropdownColor: AppColors.surfaceHigher,
              items: [
                for (final g in widget.games)
                  DropdownMenuItem(value: g.id, child: Text('${g.name} (${library.forGame(g.id).length} mods installed)', overflow: TextOverflow.ellipsis)),
              ],
              onChanged: (value) => setState(() => _gameId = value ?? _gameId),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _name,
              autofocus: true,
              decoration: InputDecoration(labelText: 'Profile name', hintText: 'Vanilla+', errorText: _error),
              textCapitalization: TextCapitalization.sentences,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _description,
              maxLines: 2,
              decoration: const InputDecoration(labelText: 'Description (optional)', hintText: 'Stable mod set for co-op', alignLabelWithHint: true),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () {
            final name = _name.text.trim();
            if (name.isEmpty) {
              setState(() => _error = 'Enter a profile name.');
              return;
            }
            Game? game;
            for (final g in widget.games) {
              if (g.id == _gameId) game = g;
            }
            if (game == null) return;
            Navigator.pop(context, _CreateProfileResult(game, name, _description.text.trim()));
          },
          child: const Text('Save profile'),
        ),
      ],
    );
  }
}

class _EditProfileDialog extends StatefulWidget {
  const _EditProfileDialog({required this.profile});
  final Profile profile;

  @override
  State<_EditProfileDialog> createState() => _EditProfileDialogState();
}

class _EditProfileDialogState extends State<_EditProfileDialog> {
  late final TextEditingController _name = TextEditingController(text: widget.profile.name);
  late final TextEditingController _description = TextEditingController(text: widget.profile.description);
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Edit profile'),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: _name, autofocus: true, decoration: InputDecoration(labelText: 'Name', errorText: _error)),
            const SizedBox(height: 12),
            TextField(controller: _description, maxLines: 2, decoration: const InputDecoration(labelText: 'Description', alignLabelWithHint: true)),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () {
            final name = _name.text.trim();
            if (name.isEmpty) {
              setState(() => _error = 'Enter a profile name.');
              return;
            }
            Navigator.pop(context, (name: name, description: _description.text.trim()));
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}
