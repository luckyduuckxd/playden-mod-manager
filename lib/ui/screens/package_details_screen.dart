import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../controllers/browse_controller.dart';
import '../../controllers/games_controller.dart';
import '../../controllers/install_controller.dart';
import '../../controllers/library_controller.dart';
import '../../core/formatters.dart';
import '../../core/safety.dart';
import '../../models/game.dart';
import '../../models/mod_package.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';
import 'plan_review_screen.dart';

class PackageDetailsScreen extends StatefulWidget {
  const PackageDetailsScreen({super.key, required this.namespace, required this.name, this.community});

  final String namespace;
  final String name;
  final String? community;

  @override
  State<PackageDetailsScreen> createState() => _PackageDetailsScreenState();
}

class _PackageDetailsScreenState extends State<PackageDetailsScreen> {
  bool _started = false;
  String? _gameId;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final browse = context.read<BrowseController>();
    if (!_started) {
      _started = true;
      browse.loadDetail(widget.namespace, widget.name);
      final games = context.read<GamesController>().games;
      // Preselect the only game, or a game explicitly mapped to this community.
      final community = widget.community;
      if (games.length == 1) {
        _gameId = games.first.id;
      } else if (community != null) {
        for (final g in games) {
          if (g.communityId == community) _gameId = g.id;
        }
      }
    }
  }

  Future<void> _install(ThunderstorePackageDetail detail, Game game) async {
    final choice = await showModalBottomSheet<({String version, ModLoaderType? loader, String? subdir})>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _InstallOptionsSheet(detail: detail, game: game, initialVersion: detail.latest.version),
    );
    if (choice == null || !mounted) return;
    final install = context.read<InstallController>();
    final plan = await install.buildRemotePlan(
      game: game,
      namespace: widget.namespace,
      name: widget.name,
      version: choice.version,
      loaderOverride: choice.loader,
      manualSubdir: choice.subdir,
    );
    if (!mounted) return;
    if (plan == null) {
      if (install.error != null) {
        showSnack(context, install.error!, isError: true);
        install.clearError();
      }
      return;
    }
    final done = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => const PlanReviewScreen()));
    if (!mounted) return;
    if (done == true) {
      showSnack(context, '${detail.fullName} ${choice.version} installed into ${game.name}.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final browse = context.watch<BrowseController>();
    final games = context.watch<GamesController>().games;
    final library = context.watch<LibraryController>();
    final install = context.watch<InstallController>();
    final detail = browse.detailFor(widget.namespace, widget.name);
    final error = browse.detailErrorFor(widget.namespace, widget.name);
    final game = _gameId == null ? null : context.read<GamesController>().byId(_gameId!);
    final installed = game == null ? null : library.findMod(game.id, widget.namespace, widget.name);

    return Scaffold(
      appBar: AppBar(title: Text('${widget.namespace}-${widget.name}', overflow: TextOverflow.ellipsis)),
      body: detail == null
          ? (error != null
              ? EmptyState(
                  icon: Icons.cloud_off_rounded,
                  title: 'Could not load package',
                  message: error,
                  action: FilledButton.icon(
                    onPressed: () => browse.loadDetail(widget.namespace, widget.name, force: true),
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Retry'),
                  ),
                )
              : const LoadingBlock(message: 'Loading package details from Thunderstore…'))
          : SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 920),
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
                                const IconTile(icon: Icons.extension_rounded, color: AppColors.primary, size: 54),
                                const SizedBox(width: 14),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(detail.name, style: Theme.of(context).textTheme.headlineSmall),
                                      const SizedBox(height: 3),
                                      Text('by ${detail.owner.isEmpty ? detail.namespace : detail.owner} · ${detail.namespace}', style: const TextStyle(color: AppColors.textMuted, fontSize: 13.5)),
                                    ],
                                  ),
                                ),
                                IconButton(
                                  tooltip: 'Refresh from Thunderstore',
                                  onPressed: () => browse.loadDetail(widget.namespace, widget.name, force: true),
                                  icon: const Icon(Icons.refresh_rounded, size: 20),
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                if (detail.isDeprecated) const StatusPill(label: 'Deprecated', color: AppColors.danger, dense: true),
                                StatusPill(label: 'Latest ${detail.latest.version}', color: AppColors.primary, dense: true),
                                StatusPill(label: '${formatCount(detail.totalDownloads)} downloads', color: AppColors.secondary, dense: true),
                                if (detail.ratingScore > 0) StatusPill(label: 'Rating ${detail.ratingScore.toStringAsFixed(1)}', color: AppColors.warning, dense: true),
                                if (detail.updatedAt != null) StatusPill(label: 'Updated ${formatShortDate(detail.updatedAt)}', color: AppColors.textMuted, dense: true),
                              ],
                            ),
                            if (detail.communityListings.isNotEmpty) ...[
                              const SizedBox(height: 12),
                              Text('Listed in communities', style: Theme.of(context).textTheme.titleSmall),
                              const SizedBox(height: 6),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: [
                                  for (final c in detail.communityListings.take(12)) StatusPill(label: c, color: AppColors.textMuted, dense: true),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                      if (detail.isDeprecated) ...[
                        const CalloutBox(
                          kind: CalloutKind.danger,
                          title: 'Deprecated package',
                          message: 'The author marked this package as deprecated. It may be broken, outdated or replaced by another mod.',
                        ),
                        const SizedBox(height: 12),
                      ],
                      const CalloutBox(
                        kind: CalloutKind.warning,
                        title: 'Compatibility warning',
                        message: 'This package targets the Windows release of the game. PS5/PlayDen compatibility is unknown — PlayDen runs games through Wine. Backups are taken automatically before existing files are replaced.',
                      ),
                      const SizedBox(height: 16),
                      AppCard(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const SectionTitle('Install for', subtitle: 'Choose which game on your PS5 should receive this mod.'),
                            const SizedBox(height: 10),
                            if (games.isEmpty)
                              const Text('No games in your library yet. Close this screen, scan your PS5 from My Games, then come back.',
                                  style: TextStyle(color: AppColors.textMuted, fontSize: 13.5))
                            else ...[
                              DropdownButtonFormField<String>(
                                initialValue: _gameId != null && games.any((g) => g.id == _gameId) ? _gameId : null,
                                isExpanded: true,
                                decoration: const InputDecoration(labelText: 'Target game', prefixIcon: Icon(Icons.sports_esports_outlined, size: 20)),
                                dropdownColor: AppColors.surfaceHigher,
                                hint: const Text('Select a game'),
                                items: [
                                  for (final g in games)
                                    DropdownMenuItem(
                                      value: g.id,
                                      child: Text('${g.name} (${g.appId}) · ${g.loaders.isEmpty ? 'no loader detected' : g.primaryLoader!.label}', overflow: TextOverflow.ellipsis),
                                    ),
                                ],
                                onChanged: install.busy ? null : (value) => setState(() => _gameId = value),
                              ),
                              if (game != null) ...[
                                const SizedBox(height: 10),
                                if (installed != null)
                                  CalloutBox(
                                    kind: CalloutKind.info,
                                    message: 'Installed for ${game.name}: version ${installed.version} (${installed.enabled ? 'enabled' : 'disabled'}). '
                                        '${VersionCompare.isNewer(detail.latest.version, installed.version) ? 'A newer version is available.' : 'This is the latest version.'}',
                                  )
                                else if (game.loaders.isEmpty)
                                  const CalloutBox(
                                    kind: CalloutKind.warning,
                                    message: 'No mod loader is installed for this game yet. Install the loader pack first (e.g. BepInExPack or UE4SS from Thunderstore), otherwise this mod probably will not load.',
                                  ),
                              ],
                              const SizedBox(height: 10),
                              if (install.building) ...[
                                LinearProgressCard(label: install.buildMessage.isEmpty ? 'Preparing plan…' : install.buildMessage),
                                const SizedBox(height: 10),
                              ],
                              FilledButton.icon(
                                onPressed: game == null || install.busy ? null : () => _install(detail, game),
                                icon: install.building
                                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF0A0E17)))
                                    : const Icon(Icons.download_rounded, size: 19),
                                label: Text(
                                  installed == null
                                      ? 'Choose version & install'
                                      : VersionCompare.isNewer(detail.latest.version, installed.version)
                                          ? 'Update to ${detail.latest.version}…'
                                          : 'Choose version & install',
                                ),
                                style: FilledButton.styleFrom(minimumSize: const Size(0, 50)),
                              ),
                              const SizedBox(height: 8),
                              const Text(
                                'The app resolves dependencies, downloads the packages and shows a full plan (files, backups, permissions) before anything is written to the PS5.',
                                style: TextStyle(fontSize: 12, color: AppColors.textMuted, height: 1.4),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: 16),
                      AppCard(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const SectionTitle('Description'),
                            const SizedBox(height: 10),
                            SelectableText(
                              detail.latest.description.trim().isEmpty ? 'The author did not provide a description for this package.' : detail.latest.description.trim(),
                              style: const TextStyle(fontSize: 14, height: 1.55),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 16),
                      AppCard(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SectionTitle('Dependencies', subtitle: detail.latest.dependencies.isEmpty ? 'This package has no dependencies.' : 'Resolved automatically and pinned to compatible versions where possible.'),
                            if (detail.latest.dependencies.isNotEmpty) ...[
                              const SizedBox(height: 10),
                              for (final dep in detail.latest.dependencies)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 8),
                                  child: Row(
                                    children: [
                                      const Icon(Icons.account_tree_outlined, size: 17, color: AppColors.primary),
                                      const SizedBox(width: 9),
                                      Expanded(
                                        child: Text(
                                          '${dep.namespace}-${dep.name}${dep.version == null ? '' : '  (${dep.version})'}',
                                          style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5),
                                        ),
                                      ),
                                      StatusPill(label: dep.version == null ? 'latest' : 'pinned', color: dep.version == null ? AppColors.textMuted : AppColors.primary, dense: true),
                                    ],
                                  ),
                                ),
                              const SizedBox(height: 4),
                              Text(
                                'Transitive dependencies are resolved through Thunderstore. If two mods need different versions of the same dependency, the highest compatible version is used and the plan shows a warning.',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ],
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

class VersionCompare {
  static bool isNewer(String candidate, String current) {
    if (candidate == current) return false;
    final a = _parse(candidate);
    final b = _parse(current);
    final length = a.length > b.length ? a.length : b.length;
    for (var i = 0; i < length; i++) {
      final left = i < a.length ? a[i] : 0;
      final right = i < b.length ? b[i] : 0;
      if (left != right) return left > right;
    }
    return false;
  }

  static List<int> _parse(String v) {
    final core = v.split('-').first.split('+').first;
    return core.split('.').map((e) => int.tryParse(e) ?? 0).toList();
  }
}

class _InstallOptionsSheet extends StatefulWidget {
  const _InstallOptionsSheet({required this.detail, required this.game, required this.initialVersion});

  final ThunderstorePackageDetail detail;
  final Game game;
  final String initialVersion;

  @override
  State<_InstallOptionsSheet> createState() => _InstallOptionsSheetState();
}

class _InstallOptionsSheetState extends State<_InstallOptionsSheet> {
  late final TextEditingController _version;
  final TextEditingController _subdir = TextEditingController();
  ModLoaderType? _loader;
  String? _error;

  @override
  void initState() {
    super.initState();
    _version = TextEditingController(text: widget.initialVersion);
  }

  @override
  void dispose() {
    _version.dispose();
    _subdir.dispose();
    super.dispose();
  }

  void _submit() {
    final version = _version.text.trim();
    if (version.isEmpty) {
      setState(() => _error = 'Enter a version number.');
      return;
    }
    if (_loader == ModLoaderType.manual && _subdir.text.trim().isNotEmpty && Safety.normalizeRemoteSubdirectory(_subdir.text) == null) {
      setState(() => _error = 'The custom folder must be a safe relative path inside the game folder.');
      return;
    }
    Navigator.of(context).pop<({String version, ModLoaderType? loader, String? subdir})>((
      version: version,
      loader: _loader,
      subdir: _loader == ModLoaderType.manual ? _subdir.text.trim() : null,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final insets = MediaQuery.of(context).viewInsets.bottom;
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 4, 20, 16 + insets),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Install ${widget.detail.fullName}', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 4),
              Text('for ${widget.game.name} (${widget.game.appId})', style: const TextStyle(color: AppColors.textMuted, fontSize: 13)),
              const SizedBox(height: 16),
              TextField(
                controller: _version,
                decoration: InputDecoration(
                  labelText: 'Version',
                  hintText: widget.detail.latest.version,
                  prefixIcon: const Icon(Icons.sell_outlined, size: 20),
                  helperText: 'Latest is ${widget.detail.latest.version}. You can enter an older version to downgrade, as long as it exists on Thunderstore.',
                ),
                autocorrect: false,
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                children: [
                  ActionChip(
                    label: Text('Latest (${widget.detail.latest.version})'),
                    onPressed: () => setState(() => _version.text = widget.detail.latest.version),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<ModLoaderType?>(
                initialValue: _loader,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Layout override', prefixIcon: Icon(Icons.account_tree_outlined, size: 20)),
                dropdownColor: AppColors.surfaceHigher,
                items: [
                  DropdownMenuItem<ModLoaderType?>(
                    value: null,
                    child: Text(widget.game.loaders.isEmpty ? 'Automatic (detect from archive)' : 'Automatic (${widget.game.primaryLoader!.label})'),
                  ),
                  for (final loader in ModLoaderType.values) DropdownMenuItem<ModLoaderType?>(value: loader, child: Text(loader.label)),
                ],
                onChanged: (value) => setState(() => _loader = value),
              ),
              if (_loader == ModLoaderType.manual) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: _subdir,
                  decoration: const InputDecoration(
                    labelText: 'Custom folder inside the game folder (optional)',
                    hintText: 'Mods/MyMod',
                    prefixIcon: Icon(Icons.drive_file_move_outline, size: 20),
                  ),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(_error!, style: const TextStyle(color: AppColors.danger, fontSize: 13)),
              ],
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _submit,
                icon: const Icon(Icons.fact_check_outlined, size: 19),
                label: const Text('Resolve, download & review plan'),
                style: FilledButton.styleFrom(minimumSize: const Size(0, 50)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
