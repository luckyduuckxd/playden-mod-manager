import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../controllers/browse_controller.dart';
import '../../controllers/games_controller.dart';
import '../../core/formatters.dart';
import '../../models/game.dart';
import '../../models/mod_package.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';
import 'manual_install_screen.dart';
import 'package_details_screen.dart';

class BrowserScreen extends StatefulWidget {
  const BrowserScreen({super.key});

  @override
  State<BrowserScreen> createState() => _BrowserScreenState();
}

class _BrowserScreenState extends State<BrowserScreen> {
  final TextEditingController _search = TextEditingController();
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final browse = context.read<BrowseController>();
      if (browse.communities.isEmpty && !browse.loadingCommunities) {
        browse.loadCommunities();
      }
      if (browse.community == null) {
        final games = context.read<GamesController>().games;
        if (games.length == 1) {
          _autoSelectForGame(games.first);
        }
      }
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<void> _autoSelectForGame(Game game) async {
    final browse = context.read<BrowseController>();
    if (browse.community != null) return;
    final match = await browse.matchCommunityForGame(game.name, hint: game.communityId);
    if (match != null && mounted) {
      await browse.selectCommunity(match.identifier, displayName: match.name);
    }
  }

  void _onSearchChanged(String value) {
    final browse = context.read<BrowseController>();
    browse.setQuery(value);
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 450), () {
      if (browse.community != null) browse.search();
    });
  }

  Future<void> _openPicker(BuildContext context) async {
    final browse = context.read<BrowseController>();
    if (browse.communities.isEmpty) await browse.loadCommunities();
    if (!context.mounted) return;
    final selected = await showModalBottomSheet<ThunderstoreCommunity?>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surfaceHigh,
      builder: (_) => const _CommunityPicker(),
    );
    if (selected != null) {
      _search.clear();
      await browse.selectCommunity(selected.identifier, displayName: selected.name);
    }
  }

  @override
  Widget build(BuildContext context) {
    final browse = context.watch<BrowseController>();
    final games = context.watch<GamesController>().games;
    final community = browse.community;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 40),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1240),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PageHeader(
                title: 'Mod Browser',
                subtitle: 'Search Thunderstore communities and install mods with dependency resolution.',
                actions: [
                  OutlinedButton.icon(
                    onPressed: () => _openPicker(context),
                    icon: const Icon(Icons.public_rounded, size: 18),
                    label: Text(community == null ? 'Choose community' : 'Change community'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () {
                      final game = games.isEmpty ? null : games.first;
                      if (game == null) {
                        showSnack(context, 'Scan your games first to install mods.', isError: true);
                        return;
                      }
                      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ManualInstallScreenRoute(game: game)));
                    },
                    icon: const Icon(Icons.folder_zip_outlined, size: 18),
                    label: const Text('Manual install'),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              const CalloutBox(
                kind: CalloutKind.warning,
                title: 'PS5 / PlayDen compatibility unknown',
                message: 'Thunderstore mods are built for the Windows game. PlayDen runs Windows games via Wine, so many mods work but some do not. Every install is backed up and can be rolled back; test in-game after installing.',
              ),
              const SizedBox(height: 16),
              if (browse.communityError != null) ...[
                ErrorBanner(browse.communityError!, title: 'Thunderstore communities', onDismiss: () {
                  browse.loadCommunities(forceRefresh: true);
                }),
                const SizedBox(height: 12),
              ],
              if (!browse.loadingCommunities && browse.communities.isEmpty && browse.communityError == null)
                AppCard(
                  child: EmptyState(
                    icon: Icons.public_off_rounded,
                    title: 'No communities loaded yet',
                    message: 'Load the community list from Thunderstore to start browsing.',
                    action: FilledButton.icon(
                      onPressed: () => browse.loadCommunities(forceRefresh: true),
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('Load communities'),
                    ),
                  ),
                )
              else if (community == null)
                AppCard(
                  padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Choose a game community', style: Theme.of(context).textTheme.titleLarge),
                      const SizedBox(height: 6),
                      const Text('Each Thunderstore community maps to one game. Pick one to browse its mods, or jump straight to a game in your library.',
                          style: TextStyle(color: AppColors.textMuted, fontSize: 13.5)),
                      const SizedBox(height: 16),
                      if (browse.loadingCommunities)
                        const LinearProgressIndicator()
                      else ...[
                        if (games.isNotEmpty) ...[
                          Text('Your games', style: Theme.of(context).textTheme.titleSmall),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final g in games.take(8))
                                ActionChip(
                                  avatar: const Icon(Icons.sports_esports_rounded, size: 16, color: AppColors.primary),
                                  label: Text(g.name),
                                  onPressed: () async {
                                    final match = await browse.matchCommunityForGame(g.name, hint: g.communityId);
                                    if (match != null) {
                                      await browse.selectCommunity(match.identifier, displayName: match.name);
                                    } else if (context.mounted) {
                                      showSnack(context, 'No community matched "${g.name}". Choose one from the full list.', isError: true);
                                      _openPicker(context);
                                    }
                                  },
                                ),
                            ],
                          ),
                          const SizedBox(height: 16),
                        ],
                        FilledButton.icon(
                          onPressed: () => _openPicker(context),
                          icon: const Icon(Icons.public_rounded, size: 18),
                          label: const Text('Browse all communities'),
                        ),
                      ],
                    ],
                  ),
                )
              else ...[
                AppCard(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          const IconTile(icon: Icons.public_rounded, color: AppColors.primary, size: 40),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(browse.communityName ?? community, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15), maxLines: 1, overflow: TextOverflow.ellipsis),
                                Text('Thunderstore community · $community', style: const TextStyle(color: AppColors.textMuted, fontSize: 12.5)),
                              ],
                            ),
                          ),
                          TextButton(onPressed: () => _openPicker(context), child: const Text('Switch')),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _search,
                              textInputAction: TextInputAction.search,
                              decoration: InputDecoration(
                                hintText: 'Search mods in ${browse.communityName ?? community}…',
                                prefixIcon: const Icon(Icons.search_rounded, size: 20),
                                suffixIcon: _search.text.isEmpty
                                    ? null
                                    : IconButton(
                                        tooltip: 'Clear search',
                                        icon: const Icon(Icons.close_rounded, size: 18),
                                        onPressed: () {
                                          _search.clear();
                                          _onSearchChanged('');
                                        },
                                      ),
                              ),
                              onChanged: _onSearchChanged,
                              onSubmitted: (_) => browse.search(),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        browse.loadingListings
                            ? 'Searching Thunderstore…'
                            : browse.totalCount == 0
                                ? 'No mods found'
                                : '${browse.totalCount} mod${browse.totalCount == 1 ? '' : 's'}${browse.query.trim().isEmpty ? '' : ' matching "${browse.query.trim()}"'} · showing ${browse.listings.length}',
                        style: const TextStyle(color: AppColors.textMuted, fontSize: 13),
                      ),
                    ),
                    if (browse.query.trim().isNotEmpty)
                      TextButton(
                        onPressed: () {
                          _search.clear();
                          _onSearchChanged('');
                        },
                        child: const Text('Clear search'),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                if (browse.listingsError != null) ...[
                  ErrorBanner(browse.listingsError!, title: 'Could not load mods', onDismiss: () => browse.fetchListings(reset: true)),
                  const SizedBox(height: 12),
                ],
                if (browse.listings.isEmpty && browse.loadingListings)
                  const LoadingBlock(message: 'Loading mods from Thunderstore…')
                else if (browse.listings.isEmpty)
                  AppCard(
                    child: EmptyState(
                      icon: Icons.search_off_rounded,
                      title: browse.query.trim().isEmpty ? 'No mods listed' : 'No mods match your search',
                      message: browse.query.trim().isEmpty
                          ? 'This community has no listings on Thunderstore, or it may use a different identifier.'
                          : 'Try a shorter or different search term, or check that you picked the right community.',
                      action: browse.query.trim().isEmpty
                          ? OutlinedButton(onPressed: () => _openPicker(context), child: const Text('Switch community'))
                          : OutlinedButton(
                              onPressed: () {
                                _search.clear();
                                _onSearchChanged('');
                              },
                              child: const Text('Clear search'),
                            ),
                    ),
                  )
                else
                  ResponsiveWrap(
                    minItemWidth: 320,
                    children: [
                      for (final listing in browse.listings)
                        _ListingCard(
                          listing: listing,
                          communityName: browse.communityName ?? community,
                          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                            builder: (_) => PackageDetailsScreen(namespace: listing.namespace, name: listing.name, community: community),
                          )),
                        ),
                    ],
                  ),
                if (browse.listings.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Center(
                    child: browse.hasNext
                        ? OutlinedButton.icon(
                            onPressed: browse.loadingListings ? null : () => browse.fetchListings(),
                            icon: browse.loadingListings
                                ? const SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2))
                                : const Icon(Icons.expand_more_rounded, size: 19),
                            label: Text(browse.loadingListings ? 'Loading…' : 'Load more mods'),
                          )
                        : Text('End of results · ${browse.listings.length} shown', style: const TextStyle(color: AppColors.textFaint, fontSize: 12.5)),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ListingCard extends StatelessWidget {
  const _ListingCard({required this.listing, required this.communityName, required this.onTap});

  final ThunderstoreListing listing;
  final String communityName;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      onTap: onTap,
      padding: const EdgeInsets.all(15),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              IconTile(icon: Icons.extension_rounded, color: listing.isDeprecated ? AppColors.textFaint : AppColors.primary, size: 42),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(listing.name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15), maxLines: 1, overflow: TextOverflow.ellipsis),
                    const SizedBox(height: 2),
                    Text('by ${listing.namespace}', style: const TextStyle(color: AppColors.textMuted, fontSize: 12.5), maxLines: 1, overflow: TextOverflow.ellipsis),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right_rounded, color: AppColors.textFaint, size: 20),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            listing.description.isEmpty ? 'No description provided.' : listing.description,
            style: const TextStyle(fontSize: 13, color: AppColors.textMuted, height: 1.4),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              if (listing.isDeprecated) const StatusPill(label: 'Deprecated', color: AppColors.danger, dense: true),
              if (listing.isPinned) const StatusPill(label: 'Pinned', color: AppColors.primary, dense: true),
              StatusPill(label: '${formatCount(listing.downloads)} downloads', color: AppColors.secondary, icon: Icons.download_rounded, dense: true),
              if (listing.updatedAt != null) StatusPill(label: formatShortDate(listing.updatedAt), color: AppColors.textMuted, dense: true),
              for (final c in listing.categories.take(2)) StatusPill(label: c, color: AppColors.textFaint, dense: true),
            ],
          ),
        ],
      ),
    );
  }
}

class _CommunityPicker extends StatefulWidget {
  const _CommunityPicker();

  @override
  State<_CommunityPicker> createState() => _CommunityPickerState();
}

class _CommunityPickerState extends State<_CommunityPicker> {
  String _filter = '';

  @override
  Widget build(BuildContext context) {
    final browse = context.watch<BrowseController>();
    final q = _filter.trim().toLowerCase();
    final list = browse.communities.where((c) {
      if (q.isEmpty) return true;
      return '${c.name} ${c.identifier} ${c.description ?? ''}'.toLowerCase().contains(q);
    }).toList();
    final height = MediaQuery.of(context).size.height * 0.82;
    return SizedBox(
      height: height,
      child: SafeArea(
        top: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 12, 10),
              child: Row(
                children: [
                  Expanded(child: Text('Choose a Thunderstore community', style: Theme.of(context).textTheme.titleLarge)),
                  IconButton(
                    tooltip: 'Reload communities',
                    onPressed: browse.loadingCommunities ? null : () => browse.loadCommunities(forceRefresh: true),
                    icon: browse.loadingCommunities
                        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.refresh_rounded),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: TextField(
                autofocus: false,
                decoration: const InputDecoration(hintText: 'Filter communities (e.g. risk of rain, valheim, lethal company)…', prefixIcon: Icon(Icons.search_rounded, size: 20)),
                onChanged: (value) => setState(() => _filter = value),
              ),
            ),
            const SizedBox(height: 10),
            Expanded(
              child: browse.loadingCommunities && browse.communities.isEmpty
                  ? const LoadingBlock(message: 'Loading communities from Thunderstore…')
                  : browse.communityError != null && browse.communities.isEmpty
                      ? EmptyState(
                          icon: Icons.cloud_off_rounded,
                          title: 'Could not load communities',
                          message: browse.communityError!,
                          action: FilledButton(onPressed: () => browse.loadCommunities(forceRefresh: true), child: const Text('Retry')),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(12, 0, 12, 20),
                          itemCount: list.length,
                          separatorBuilder: (_, _) => const Divider(height: 1, indent: 62),
                          itemBuilder: (context, index) {
                            final c = list[index];
                            final selected = browse.community == c.identifier;
                            return ListTile(
                              selected: selected,
                              selectedTileColor: AppColors.primary.withValues(alpha: 0.1),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                              leading: IconTile(icon: Icons.public_rounded, color: selected ? AppColors.primary : AppColors.textMuted, size: 38),
                              title: Text(c.name, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5)),
                              subtitle: Text(
                                '${c.identifier}${c.packageCount > 0 ? ' · ${formatCount(c.packageCount)} packages' : ''}${c.downloads > 0 ? ' · ${formatCount(c.downloads)} downloads' : ''}',
                                style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
                              ),
                              trailing: selected ? const Icon(Icons.check_circle_rounded, color: AppColors.primary, size: 20) : null,
                              onTap: () => Navigator.of(context).pop(c),
                            );
                          },
                        ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Adapter so the browser's "Manual install" button opens [ManualInstallScreen]
/// with the first game preselected.
class ManualInstallScreenRoute extends StatelessWidget {
  const ManualInstallScreenRoute({super.key, required this.game});
  final Game game;

  @override
  Widget build(BuildContext context) => ManualInstallScreen(initialGameId: game.id);
}
