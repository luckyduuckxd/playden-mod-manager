import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../../app_services.dart';
import '../../controllers/games_controller.dart';
import '../../controllers/install_controller.dart';
import '../../core/formatters.dart';
import '../../core/safety.dart';
import '../../models/game.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';
import 'plan_review_screen.dart';

class ManualInstallScreen extends StatefulWidget {
  const ManualInstallScreen({super.key, this.initialGameId});

  final String? initialGameId;

  @override
  State<ManualInstallScreen> createState() => _ManualInstallScreenState();
}

class _ManualInstallScreenState extends State<ManualInstallScreen> {
  String? _gameId;
  String? _archivePath;
  String? _archiveName;
  int? _archiveSize;
  final TextEditingController _name = TextEditingController();
  final TextEditingController _subdir = TextEditingController();
  ModLoaderType? _loaderOverride;
  bool _picking = false;
  String? _localError;

  @override
  void initState() {
    super.initState();
    final games = context.read<GamesController>().games;
    if (widget.initialGameId != null && games.any((g) => g.id == widget.initialGameId)) {
      _gameId = widget.initialGameId;
    } else if (games.length == 1) {
      _gameId = games.first.id;
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _subdir.dispose();
    super.dispose();
  }

  Future<void> _pickArchive() async {
    if (_picking) return;
    setState(() {
      _picking = true;
      _localError = null;
    });
    try {
      final picked = await FilePicker.pickFile(dialogTitle: 'Choose a mod archive (.zip)');
      if (picked == null || !mounted) return;
      String? path = picked.path;
      final baseName = (picked.name.isNotEmpty) ? picked.name : (path != null ? p.basename(path) : 'archive.zip');
      if (!baseName.toLowerCase().endsWith('.zip')) {
        setState(() => _localError = 'Only .zip archives are supported. Convert .rar/.7z archives to .zip first.');
        return;
      }
      // On Android the picker returns a content URI without a filesystem path;
      // copy the bytes into our staging area so the archive service can read it.
      if (path == null) {
        final services = context.read<AppServices>();
        final bytes = await picked.readAsBytes();
        final dir = Directory(p.join(services.paths.stagingDir, 'manual_pick'));
        await dir.create(recursive: true);
        final safeName = baseName.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
        final target = File(p.join(dir.path, '${DateTime.now().microsecondsSinceEpoch}_$safeName'));
        await target.writeAsBytes(bytes, flush: true);
        path = target.path;
        _archiveSize = bytes.length;
      } else {
        _archiveSize = await File(path).length();
      }
      if (!mounted) return;
      setState(() {
        _archivePath = path;
        _archiveName = baseName;
      });
    } catch (e) {
      if (mounted) setState(() => _localError = 'Could not read the archive: $e');
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _buildPlan() async {
    final games = context.read<GamesController>();
    final install = context.read<InstallController>();
    final game = _gameId == null ? null : games.byId(_gameId!);
    if (game == null) {
      setState(() => _localError = 'Choose the game this mod is for.');
      return;
    }
    if (_archivePath == null) {
      setState(() => _localError = 'Choose a .zip archive first.');
      return;
    }
    if (_loaderOverride == ModLoaderType.manual && _subdir.text.trim().isNotEmpty && Safety.normalizeRemoteSubdirectory(_subdir.text) == null) {
      setState(() => _localError = 'The custom folder must be a safe relative path inside the game folder (for example "Mods/MyMod").');
      return;
    }
    setState(() => _localError = null);
    final plan = await install.buildManualPlan(
      game: game,
      archivePath: _archivePath!,
      packageName: _name.text.trim().isEmpty ? null : _name.text.trim(),
      loaderOverride: _loaderOverride,
      manualSubdir: _loaderOverride == ModLoaderType.manual ? _subdir.text.trim() : null,
    );
    if (!mounted) return;
    if (plan == null) {
      if (install.error != null) {
        setState(() => _localError = install.error);
        install.clearError();
      }
      return;
    }
    final installed = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => const PlanReviewScreen()));
    if (!mounted) return;
    if (installed == true) {
      showSnack(context, '${plan.primaryPackage?.fullName ?? 'Mod'} installed into ${game.name}.');
      Navigator.of(context).pop(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final games = context.watch<GamesController>();
    final install = context.watch<InstallController>();
    final list = games.sortedByName;
    final game = _gameId == null ? null : games.byId(_gameId!);
    final busy = install.building;

    return Scaffold(
      appBar: AppBar(title: const Text('Manual install')),
      body: list.isEmpty
          ? EmptyState(
              icon: Icons.sports_esports_outlined,
              title: 'No games in your library',
              message: 'Scan your PS5 first so the installer knows the game folder and loader layout.',
              action: FilledButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Back')),
            )
          : SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text('Install a mod from a .zip archive', style: Theme.of(context).textTheme.headlineSmall),
                      const SizedBox(height: 4),
                      const Text('Useful for mods that are not on Thunderstore or when you want full control over the layout.', style: TextStyle(color: AppColors.textMuted, fontSize: 13.5)),
                      const SizedBox(height: 16),
                      if (_localError != null) ...[
                        ErrorBanner(_localError!, title: 'Cannot build plan', onDismiss: () => setState(() => _localError = null)),
                        const SizedBox(height: 12),
                      ],
                      AppCard(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const SectionTitle('1. Target game'),
                            const SizedBox(height: 10),
                            DropdownButtonFormField<String>(
                              initialValue: _gameId,
                              isExpanded: true,
                              decoration: const InputDecoration(labelText: 'Game', prefixIcon: Icon(Icons.sports_esports_outlined, size: 20)),
                              dropdownColor: AppColors.surfaceHigher,
                              items: [
                                for (final g in list)
                                  DropdownMenuItem(
                                    value: g.id,
                                    child: Text('${g.name} (${g.appId}) · ${g.loaders.isEmpty ? 'no loader' : g.primaryLoader!.shortLabel}', overflow: TextOverflow.ellipsis),
                                  ),
                              ],
                              onChanged: busy ? null : (value) => setState(() => _gameId = value),
                            ),
                            if (game != null && game.loaders.isEmpty) ...[
                              const SizedBox(height: 8),
                              const CalloutBox(
                                kind: CalloutKind.warning,
                                message: 'No mod loader was detected for this game. If the archive is not a loader pack, choose a manual layout; the mod probably will not load until a loader is installed.',
                              ),
                            ],
                            const SizedBox(height: 18),
                            const SectionTitle('2. Archive'),
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                Expanded(
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                                    decoration: BoxDecoration(color: const Color(0xFF0D1422), borderRadius: BorderRadius.circular(12), border: Border.all(color: AppColors.border)),
                                    child: Row(
                                      children: [
                                        Icon(_archivePath == null ? Icons.folder_zip_outlined : Icons.inventory_2_outlined, size: 19, color: _archivePath == null ? AppColors.textFaint : AppColors.primary),
                                        const SizedBox(width: 9),
                                        Expanded(
                                          child: Text(
                                            _archivePath == null ? 'No archive selected' : '${_archiveName ?? p.basename(_archivePath!)}${_archiveSize != null ? ' · ${formatBytes(_archiveSize)}' : ''}',
                                            style: TextStyle(color: _archivePath == null ? AppColors.textMuted : AppColors.text, fontSize: 13.5, fontWeight: FontWeight.w600),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                OutlinedButton.icon(
                                  onPressed: _picking || busy ? null : _pickArchive,
                                  icon: _picking ? const SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.folder_open_rounded, size: 18),
                                  label: Text(_archivePath == null ? 'Choose .zip' : 'Change'),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            TextField(
                              controller: _name,
                              enabled: !busy,
                              decoration: const InputDecoration(labelText: 'Mod name override (optional)', hintText: 'Detected from manifest.json or the archive name'),
                            ),
                            const SizedBox(height: 18),
                            const SectionTitle('3. Layout', subtitle: 'How archive files map into the game folder.'),
                            const SizedBox(height: 10),
                            DropdownButtonFormField<ModLoaderType?>(
                              initialValue: _loaderOverride,
                              isExpanded: true,
                              decoration: const InputDecoration(labelText: 'Layout', prefixIcon: Icon(Icons.account_tree_outlined, size: 20)),
                              dropdownColor: AppColors.surfaceHigher,
                              items: [
                                DropdownMenuItem<ModLoaderType?>(
                                  value: null,
                                  child: Text(
                                    game == null || game.loaders.isEmpty ? 'Automatic (detect from archive)' : 'Automatic (${game.primaryLoader!.shortLabel})',
                                  ),
                                ),
                                for (final loader in ModLoaderType.values) DropdownMenuItem<ModLoaderType?>(value: loader, child: Text(loader.label)),
                              ],
                              onChanged: busy ? null : (value) => setState(() => _loaderOverride = value),
                            ),
                            if (_loaderOverride == ModLoaderType.manual) ...[
                              const SizedBox(height: 10),
                              TextField(
                                controller: _subdir,
                                enabled: !busy,
                                decoration: const InputDecoration(
                                  labelText: 'Custom folder inside the game folder (optional)',
                                  hintText: 'Mods/MyMod',
                                  helperText: 'Relative to the game folder. Leave empty to use "<game>/<ModName>/".',
                                  prefixIcon: Icon(Icons.drive_file_move_outline, size: 20),
                                ),
                              ),
                            ],
                            const SizedBox(height: 12),
                            const CalloutBox(
                              kind: CalloutKind.info,
                              title: 'Safe archive handling',
                              message: 'Only .zip archives are accepted. Entries with absolute paths, "..", drive letters, control characters or symlinks are rejected. Size, entry count and compression ratio limits protect against zip bombs. Nothing is executed.',
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Expanded(
                            child: FilledButton.icon(
                              onPressed: busy || _archivePath == null || _gameId == null ? null : _buildPlan,
                              icon: busy
                                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF0A0E17)))
                                  : const Icon(Icons.fact_check_outlined, size: 19),
                              label: Text(busy ? (install.buildMessage.isEmpty ? 'Inspecting…' : install.buildMessage) : 'Inspect & review plan'),
                              style: FilledButton.styleFrom(minimumSize: const Size(0, 50)),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}
