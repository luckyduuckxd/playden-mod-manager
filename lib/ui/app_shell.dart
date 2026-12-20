import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app_services.dart';
import '../controllers/connection_controller.dart';
import '../models/connection_config.dart';
import '../services/download_manager.dart';
import 'screens/browser_screen.dart';
import 'screens/connection_screen.dart';
import 'screens/dashboard_screen.dart';
import 'screens/downloads_screen.dart';
import 'screens/games_screen.dart';
import 'screens/installed_screen.dart';
import 'screens/more_screen.dart';
import 'screens/profiles_screen.dart';
import 'screens/settings_screen.dart';
import 'theme/app_theme.dart';

enum AppDestination { dashboard, games, browser, installed, downloads, profiles, connection, settings, more }

class HomeShellScope extends InheritedWidget {
  const HomeShellScope({super.key, required this.open, required super.child});

  final void Function(AppDestination destination) open;

  static HomeShellScope? maybeOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<HomeShellScope>();

  static void go(BuildContext context, AppDestination destination) {
    maybeOf(context)?.open(destination);
  }

  @override
  bool updateShouldNotify(HomeShellScope oldWidget) => false;
}

class _NavItem {
  const _NavItem(this.destination, this.label, this.icon, this.selectedIcon);
  final AppDestination destination;
  final String label;
  final IconData icon;
  final IconData selectedIcon;
}

const _sidebarItems = <_NavItem>[
  _NavItem(AppDestination.dashboard, 'Dashboard', Icons.space_dashboard_outlined, Icons.space_dashboard_rounded),
  _NavItem(AppDestination.games, 'My Games', Icons.sports_esports_outlined, Icons.sports_esports_rounded),
  _NavItem(AppDestination.browser, 'Mod Browser', Icons.travel_explore_outlined, Icons.travel_explore_rounded),
  _NavItem(AppDestination.installed, 'Installed Mods', Icons.extension_outlined, Icons.extension_rounded),
  _NavItem(AppDestination.downloads, 'Downloads', Icons.download_outlined, Icons.download_rounded),
  _NavItem(AppDestination.profiles, 'Profiles', Icons.layers_outlined, Icons.layers_rounded),
  _NavItem(AppDestination.connection, 'SFTP / FTP', Icons.lan_outlined, Icons.lan_rounded),
  _NavItem(AppDestination.settings, 'Settings & Logs', Icons.tune_outlined, Icons.tune_rounded),
];

class HomeShell extends StatefulWidget {
  const HomeShell({super.key, required this.services});

  final AppServices services;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  AppDestination _current = AppDestination.dashboard;
  final Set<AppDestination> _visited = {AppDestination.dashboard};
  ConnectionController? _connection;
  bool _wasConnected = false;
  bool _autoScanStarted = false;

  @override
  void initState() {
    super.initState();
    _connection = widget.services.connectionController;
    _wasConnected = _connection!.isConnected;
    _connection!.addListener(_onConnectionChanged);
  }

  @override
  void dispose() {
    _connection?.removeListener(_onConnectionChanged);
    super.dispose();
  }

  void _onConnectionChanged() {
    final connected = _connection?.isConnected ?? false;
    if (connected && !_wasConnected) {
      _wasConnected = true;
      _afterConnected();
    } else if (!connected) {
      _wasConnected = false;
    }
  }

  Future<void> _afterConnected() async {
    final services = widget.services;
    if (_autoScanStarted) return;
    final settings = services.connectionController.settings;
    if (!settings.autoScanGames) return;
    if (services.gamesController.games.isEmpty) {
      _autoScanStarted = true;
      await services.gamesController.scan();
      if (mounted) await services.refreshAfterRemoteChange();
    }
    // Refresh game-specific data that may be stale.
    await services.libraryController.refresh();
  }

  void _open(AppDestination destination) {
    setState(() {
      _current = destination;
      _visited.add(destination);
    });
  }

  Widget _screenFor(AppDestination destination) {
    if (!_visited.contains(destination)) return const SizedBox.shrink();
    return switch (destination) {
      AppDestination.dashboard => const DashboardScreen(),
      AppDestination.games => const GamesScreen(),
      AppDestination.browser => const BrowserScreen(),
      AppDestination.installed => const InstalledScreen(),
      AppDestination.downloads => const DownloadsScreen(),
      AppDestination.profiles => const ProfilesScreen(),
      AppDestination.connection => const ConnectionScreen(),
      AppDestination.settings => const SettingsScreen(),
      AppDestination.more => const MoreScreen(),
    };
  }

  @override
  Widget build(BuildContext context) {
    final downloads = context.watch<DownloadManager>();
    return HomeShellScope(
      open: _open,
      child: LayoutBuilder(builder: (context, constraints) {
        final wide = constraints.maxWidth >= 1000;
        final body = IndexedStack(
          index: _current.index,
          children: [for (final d in AppDestination.values) _screenFor(d)],
        );
        if (wide) {
          return Scaffold(
            body: Row(
              children: [
                _DesktopSidebar(current: _current, onSelect: _open, activeDownloads: downloads.activeCount),
                const VerticalDivider(width: 1),
                Expanded(child: body),
              ],
            ),
          );
        }
        return Scaffold(
          appBar: AppBar(
            titleSpacing: 16,
            title: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _BrandMark(size: 30),
                SizedBox(width: 10),
                Text('PlayDen', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, letterSpacing: -0.2)),
                Text(' Mod Manager', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w400, color: AppColors.textMuted)),
              ],
            ),
            actions: [
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: _ConnectionChip(onTap: () => _open(AppDestination.connection)),
              ),
            ],
          ),
          body: body,
          bottomNavigationBar: NavigationBar(
            selectedIndex: _mobileIndex(_current),
            onDestinationSelected: (index) {
              switch (index) {
                case 0:
                  _open(AppDestination.dashboard);
                case 1:
                  _open(AppDestination.games);
                case 2:
                  _open(AppDestination.browser);
                case 3:
                  _open(AppDestination.installed);
                default:
                  _open(AppDestination.more);
              }
            },
            destinations: [
              for (final item in _sidebarItems.take(4))
                NavigationDestination(icon: Icon(item.icon), selectedIcon: Icon(item.selectedIcon), label: item.label == 'Installed Mods' ? 'Installed' : (item.label == 'Mod Browser' ? 'Browse' : item.label)),
              const NavigationDestination(icon: Icon(Icons.grid_view_outlined), selectedIcon: Icon(Icons.grid_view_rounded), label: 'More'),
            ],
          ),
        );
      }),
    );
  }

  int _mobileIndex(AppDestination d) => switch (d) {
        AppDestination.dashboard => 0,
        AppDestination.games => 1,
        AppDestination.browser => 2,
        AppDestination.installed => 3,
        _ => 4,
      };
}

class _BrandMark extends StatelessWidget {
  const _BrandMark({this.size = 38});
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: const LinearGradient(colors: [AppColors.primary, AppColors.secondary], begin: Alignment.topLeft, end: Alignment.bottomRight),
        borderRadius: BorderRadius.circular(size * 0.28),
        boxShadow: [BoxShadow(color: AppColors.primary.withValues(alpha: 0.3), blurRadius: 14, offset: const Offset(0, 4))],
      ),
      child: Icon(Icons.widgets_rounded, size: size * 0.56, color: const Color(0xFF08101C)),
    );
  }
}

class _DesktopSidebar extends StatelessWidget {
  const _DesktopSidebar({required this.current, required this.onSelect, required this.activeDownloads});

  final AppDestination current;
  final void Function(AppDestination) onSelect;
  final int activeDownloads;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 252,
      color: AppColors.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 18),
            child: Row(
              children: [
                const _BrandMark(),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('PlayDen', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, letterSpacing: -0.3, height: 1.1)),
                      Text('Mod Manager', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: AppColors.primary.withValues(alpha: 0.95), height: 1.3)),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                for (final item in _sidebarItems) ...[
                  _SidebarTile(
                    item: item,
                    selected: current == item.destination || (item.destination == AppDestination.downloads && current == AppDestination.downloads),
                    badge: item.destination == AppDestination.downloads && activeDownloads > 0 ? '$activeDownloads' : null,
                    onTap: () => onSelect(item.destination),
                  ),
                  const SizedBox(height: 3),
                ],
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: _ConnectionChip(expanded: true, onTap: () => onSelect(AppDestination.connection)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
            child: Text(
              'Independent community tool · not affiliated with PlayDen',
              style: TextStyle(fontSize: 10.5, color: AppColors.textFaint.withValues(alpha: 0.95), height: 1.35),
            ),
          ),
        ],
      ),
    );
  }
}

class _SidebarTile extends StatelessWidget {
  const _SidebarTile({required this.item, required this.selected, required this.onTap, this.badge});

  final _NavItem item;
  final bool selected;
  final VoidCallback onTap;
  final String? badge;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? AppColors.primary.withValues(alpha: 0.14) : Colors.transparent,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          child: Row(
            children: [
              Icon(selected ? item.selectedIcon : item.icon, size: 20, color: selected ? AppColors.primary : AppColors.textMuted),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  item.label,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: selected ? AppColors.text : AppColors.textMuted,
                  ),
                ),
              ),
              if (badge != null)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(color: AppColors.primary, borderRadius: BorderRadius.circular(10)),
                  child: Text(badge!, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: Color(0xFF080C15))),
                )
              else if (selected)
                Container(width: 6, height: 6, decoration: const BoxDecoration(color: AppColors.primary, shape: BoxShape.circle)),
            ],
          ),
        ),
      ),
    );
  }
}

class _ConnectionChip extends StatelessWidget {
  const _ConnectionChip({this.expanded = false, this.onTap});

  final bool expanded;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.watch<ConnectionController>();
    final status = c.state.status;
    final connected = status == ConnectionStatus.connected;
    final busy = status == ConnectionStatus.connecting || status == ConnectionStatus.reconnecting;
    final color = connected ? AppColors.secondary : (busy ? AppColors.warning : (status == ConnectionStatus.failed ? AppColors.danger : AppColors.textMuted));
    final label = connected
        ? c.config.endpoint
        : busy
            ? 'Connecting…'
            : status == ConnectionStatus.failed
                ? 'Connection failed'
                : 'Not connected';
    return Material(
      color: AppColors.surfaceHigh,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: expanded ? 14 : 12, vertical: expanded ? 12 : 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: color.withValues(alpha: 0.3)),
          ),
          child: expanded
              ? Row(
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(color: color.withValues(alpha: 0.14), shape: BoxShape.circle),
                      child: busy
                          ? Padding(padding: const EdgeInsets.all(9), child: CircularProgressIndicator(strokeWidth: 2, color: color))
                          : Icon(connected ? Icons.lan_rounded : Icons.lan_outlined, size: 18, color: color),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(connected ? '${c.config.protocolLabel} connected' : (busy ? '${c.config.protocolLabel} connecting' : '${c.config.protocolLabel} offline'), style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                          Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11.5, color: connected ? AppColors.textMuted : color)),
                        ],
                      ),
                    ),
                    Icon(Icons.chevron_right_rounded, size: 18, color: AppColors.textFaint),
                  ],
                )
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
                    const SizedBox(width: 7),
                    Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: connected ? AppColors.text : color)),
                  ],
                ),
        ),
      ),
    );
  }
}
