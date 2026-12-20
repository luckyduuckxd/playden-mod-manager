import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'controllers/activity_controller.dart';
import 'controllers/browse_controller.dart';
import 'controllers/connection_controller.dart';
import 'controllers/games_controller.dart';
import 'controllers/install_controller.dart';
import 'controllers/library_controller.dart';
import 'controllers/profiles_controller.dart';
import 'core/app_paths.dart';
import 'data/app_database.dart';
import 'services/archive_service.dart';
import 'services/download_manager.dart';
import 'services/game_detector.dart';
import 'services/install_planner.dart';
import 'services/installer_service.dart';
import 'services/logger.dart';
import 'services/package_install_service.dart';
import 'services/profile_service.dart';
import 'services/remote_connection_service.dart';
import 'services/settings_store.dart';
import 'services/thunderstore_service.dart';

/// Composition root: wires services and controllers together. All construction
/// happens in [create] so the UI never builds singletons directly.
class AppServices {
  AppServices._({
    required this.paths,
    required this.logger,
    required this.database,
    required this.sftp,
    required this.thunderstore,
    required this.downloads,
    required this.archiveService,
    required this.detector,
    required this.planner,
    required this.installer,
    required this.packageInstall,
    required this.profileService,
    required this.connectionController,
    required this.gamesController,
    required this.browseController,
    required this.installController,
    required this.libraryController,
    required this.profilesController,
    required this.activityController,
  });

  final AppPaths paths;
  final AppLogger logger;
  final AppDatabase database;
  final RemoteConnectionService sftp;
  final ThunderstoreService thunderstore;
  final DownloadManager downloads;
  final ArchiveService archiveService;
  final GameDetector detector;
  final InstallPlanner planner;
  final InstallerService installer;
  final PackageInstallService packageInstall;
  final ProfileService profileService;

  final ConnectionController connectionController;
  final GamesController gamesController;
  final BrowseController browseController;
  final InstallController installController;
  final LibraryController libraryController;
  final ProfilesController profilesController;
  final ActivityController activityController;

  static Future<AppServices> create() async {
    String root;
    try {
      final support = await getApplicationSupportDirectory();
      root = p.join(support.path, 'PlayDenModManager');
    } catch (_) {
      final home = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? Directory.systemTemp.path;
      root = p.join(home, '.playden_mod_manager');
    }
    final paths = AppPaths(root);
    await paths.ensureCreated();

    AppDatabase.initPlatform();
    final logger = AppLogger(paths.logFile);
    await logger.loadRecent();
    final database = AppDatabase(paths.databaseFile);

    final sftp = RemoteConnectionService(logger);
    final thunderstore = ThunderstoreService(logger);
    final downloads = DownloadManager(database: database, paths: paths, logger: logger);
    final archiveService = ArchiveService(logger);
    final detector = GameDetector(logger);
    final planner = InstallPlanner(fs: sftp, database: database, detector: detector, logger: logger);
    final installer = InstallerService(fs: sftp, database: database, logger: logger, paths: paths);
    final packageInstall = PackageInstallService(
      downloads: downloads,
      archiveService: archiveService,
      planner: planner,
      thunderstore: thunderstore,
      paths: paths,
      logger: logger,
    );
    final profileService = ProfileService(
      database: database,
      logger: logger,
      installer: installer,
      packageInstall: packageInstall,
      thunderstore: thunderstore,
    );

    final settingsStore = SharedPrefsSettingsStore(logger);
    final credentials = SecureCredentialStore(logger);
    final connectionController = ConnectionController(
      sftp: sftp,
      settingsStore: settingsStore,
      credentials: credentials,
      logger: logger,
    );
    sftp.onPinnedHostKeyChanged = connectionController.setPinnedHostKey;

    final gamesController = GamesController(fs: sftp, database: database, detector: detector, logger: logger);
    final browseController = BrowseController(thunderstore: thunderstore, logger: logger);
    final libraryController = LibraryController(database: database, thunderstore: thunderstore, logger: logger);
    final activityController = ActivityController(database: database, logger: logger);
    final installController = InstallController(
      packageInstall: packageInstall,
      installer: installer,
      thunderstore: thunderstore,
      database: database,
      logger: logger,
    );
    final profilesController = ProfilesController(service: profileService, database: database, logger: logger);

    Future<void> refreshAll() async {
      await Future.wait([
        libraryController.refresh(),
        activityController.refresh(),
      ]);
    }

    installController.onChanged = refreshAll;

    await downloads.loadFromDatabase();
    await connectionController.init();
    await gamesController.loadFromDatabase();
    await libraryController.refresh();
    await activityController.refresh();
    await profilesController.load();

    return AppServices._(
      paths: paths,
      logger: logger,
      database: database,
      sftp: sftp,
      thunderstore: thunderstore,
      downloads: downloads,
      archiveService: archiveService,
      detector: detector,
      planner: planner,
      installer: installer,
      packageInstall: packageInstall,
      profileService: profileService,
      connectionController: connectionController,
      gamesController: gamesController,
      browseController: browseController,
      installController: installController,
      libraryController: libraryController,
      profilesController: profilesController,
      activityController: activityController,
    );
  }

  Future<void> refreshAfterRemoteChange() async {
    await Future.wait([
      gamesController.loadFromDatabase(),
      libraryController.refresh(),
      activityController.refresh(),
      profilesController.load(),
    ]);
  }

  void dispose() {
    downloads.dispose();
    sftp.dispose();
    thunderstore.dispose();
    logger.flush();
  }
}
