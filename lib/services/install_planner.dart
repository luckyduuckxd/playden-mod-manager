import 'dart:math';

import 'package:path/path.dart' as p;

import '../core/app_exception.dart';
import '../data/app_database.dart';
import '../models/archive_models.dart';
import '../models/game.dart';
import '../models/install_plan.dart';
import '../models/installed_mod.dart';
import 'game_detector.dart';
import 'layout_mapper.dart';
import 'logger.dart';
import 'permission_policy.dart';
import 'remote_file_system.dart';

class PlanPackageInput {
  const PlanPackageInput({
    required this.source,
    required this.namespace,
    required this.name,
    required this.version,
    required this.archivePath,
    required this.archive,
    this.isDependency = false,
    this.requestedBy,
  });

  final ModSource source;
  final String namespace;
  final String name;
  final String version;
  final String archivePath;
  final ExtractedArchive archive;
  final bool isDependency;
  final String? requestedBy;

  String get fullName => namespace.isEmpty ? name : '$namespace-$name';
}

/// Builds a complete, side-effect-free (apart from staging reads) install plan
/// by inspecting remote targets through [RemoteFileSystem].
class InstallPlanner {
  InstallPlanner({
    required this.fs,
    required this.database,
    required this.detector,
    required this.logger,
  });

  static const int hashVerifyLimit = 16 * 1024 * 1024;
  static const String compatibilityNote =
      'PS5/PlayDen compatibility is unverified: Thunderstore mods are built for the Windows version of games. '
      'PlayDen runs games through Wine; test in-game after installing and keep backups.';

  final RemoteFileSystem fs;
  final AppDatabase database;
  final GameDetector detector;
  final AppLogger logger;

  final Random _random = Random.secure();

  Future<InstallPlan> plan({
    required Game game,
    required List<PlanPackageInput> packages,
    int? primaryPackageIndex,
    ModLoaderType? loaderOverride,
    String? manualSubdir,
    bool skipMetadata = true,
  }) async {
    if (packages.isEmpty) throw InstallException('No packages to install.');
    final gameId = game.id;

    // Pre-existing state.
    final allMods = await database.loadInstalledMods(gameId: gameId);
    final backups = await database.loadBackups(gameId: gameId);
    final backupsById = {for (final b in backups) b.id: b};
    final allFiles = await database.loadModFiles(gameId: gameId);
    final ownerByPath = <String, ModFileRecord>{};
    for (final f in allFiles) {
      ownerByPath[f.remotePath] = f;
    }
    final modById = {for (final m in allMods) m.id: m};

    final warnings = <String>[];
    final seenWarning = <String>{};
    void addWarning(String w) {
      if (seenWarning.add(w)) warnings.add(w);
    }

    // Cache loader bases.
    final bepBase = await detector.findBepInExBase(fs, game);
    final ueBase = await detector.findUe4ssBase(fs, game);
    final melonBase = await detector.findMelonLoaderBase(fs, game);

    final packagePlans = <InstallPackagePlan>[];
    final plannedFiles = <PlannedFile>[];
    final plannedPaths = <String>{};
    final obsolete = <PlannedObsoleteFile>[];
    final planSuffix = _randomSuffix();

    var anyThunderstore = false;
    var anyLoaderPackOnUnloadedGame = false;

    for (var i = 0; i < packages.length; i++) {
      final pkg = packages[i];
      final archive = pkg.archive;
      final markers = archive.markers;
      if (pkg.source == ModSource.thunderstore) anyThunderstore = true;

      final existingMod = await database.findInstalledMod(gameId, pkg.namespace, pkg.name);

      // ---- Loader selection -----------------------------------------------
      ModLoaderType? gameLoader;
      if (game.loaders.isNotEmpty) {
        if (markers.looksLikeBepInExPack && game.loaders.any((l) => l.isBepInEx)) {
          gameLoader = game.loaders.firstWhere((l) => l.isBepInEx);
        } else if (markers.looksLikeUe4ssPack && game.loaders.contains(ModLoaderType.ue4ss)) {
          gameLoader = ModLoaderType.ue4ss;
        } else {
          gameLoader = game.loaders.first;
        }
      }
      var loader = loaderOverride ?? LayoutMapper.chooseLoader(
        game: game,
        gameLoader: gameLoader,
        markers: markers,
        packageName: pkg.name,
      );
      if (loaderOverride != null && loaderOverride.isBepInEx && markers.looksLikeUe4ssPack && !markers.looksLikeBepInExPack) {
        addWarning('You chose a BepInEx layout but ${pkg.fullName} looks like a UE4SS package. Check the layout selection.');
      }
      if (loader == ModLoaderType.manual && game.loaders.isEmpty && !markers.looksLikeBepInExPack && !markers.looksLikeUe4ssPack) {
        addWarning('No mod loader was detected for ${game.name}. ${pkg.fullName} will be placed in a dedicated folder and probably will not load until a loader is installed.');
      }
      if (existingMod != null && !existingMod.enabled) {
        addWarning('${existingMod.fullName} is currently disabled. Updating it will install and enable version ${pkg.version}.');
      }

      // ---- Layout mapping ---------------------------------------------------
      final mapping = LayoutMapper.map(
        game: game,
        loader: loader,
        archive: archive,
        packageNamespace: pkg.namespace,
        packageName: pkg.name,
        bepInExBase: bepBase,
        ue4ssBase: ueBase,
        melonLoaderBase: melonBase,
        manualSubdir: loader == ModLoaderType.manual ? manualSubdir : null,
        skipMetadata: skipMetadata,
      );
      loader = mapping.loader;
      for (final w in archive.warnings) {
        addWarning('${pkg.displayLabel}: $w');
      }
      for (final w in mapping.warnings) {
        addWarning('${pkg.displayLabel}: $w');
      }
      if (mapping.files.isEmpty) {
        throw InstallException('${pkg.fullName} does not contain any installable files for the selected layout.');
      }
      if (markers.looksLikeBepInExPack || markers.looksLikeUe4ssPack) {
        if (game.loaders.isEmpty) anyLoaderPackOnUnloadedGame = true;
      }

      // Manifest sanity check.
      final mName = markers.manifestName;
      final mVersion = markers.manifestVersion;
      if (mName != null && mName.toLowerCase() != pkg.name.toLowerCase()) {
        addWarning('Manifest name "$mName" in the archive does not match package "${pkg.name}". Make sure this is the right download.');
      }
      if (mVersion != null && pkg.version != 'manual' && mVersion != pkg.version) {
        addWarning('Manifest version "$mVersion" in the archive does not match the requested version "${pkg.version}".');
      }

      // ---- Target inspection ------------------------------------------------
      final filesForPackage = <PlannedFile>[];
      final packagesPaths = <String>{};
      for (final mapped in mapping.files) {
        final remotePath = mapped.remotePath;
        if (!plannedPaths.add(remotePath)) {
          final earlier = plannedFiles.firstWhere((f) => f.remotePath == remotePath);
          if (earlier.sha256 == mapped.staged.sha256 && earlier.size == mapped.staged.size) {
            addWarning('Skipped duplicate file $remotePath from ${pkg.fullName} (identical to ${earlier.packageFullName}).');
            continue;
          }
          throw InstallException(
            'File conflict: ${earlier.packageFullName} and ${pkg.fullName} both install different versions of $remotePath. '
            'Installing both would break one of them.',
          );
        }
        packagesPaths.add(remotePath);

        final owner = ownerByPath[remotePath];
        if (owner != null && owner.modId != existingMod?.id) {
          final ownerMod = modById[owner.modId];
          throw InstallException(
            'File conflict: $remotePath is already installed by ${ownerMod?.fullName ?? owner.modId}. '
            'Uninstall that mod first or choose a different layout directory.',
          );
        }

        final stat = await fs.stat(remotePath);
        if (stat != null && stat.isDirectory) {
          throw InstallException('Cannot install ${pkg.name}: target $remotePath is a directory, expected a file.');
        }
        if (stat != null && stat.isLink) {
          throw InstallException('Refusing to overwrite symbolic link $remotePath. Remove it manually on the PS5 if it is safe to do so.');
        }
        final exists = stat != null && stat.isFile;
        final oldRecord = existingMod == null ? null : owner; // owner is same mod or null

        PlannedFileAction action;
        PlannedBackupMode backupMode;
        String? reuseBackupId;
        int? originalMode;
        final proposed = PermissionPolicy.forFile(
          isNew: !exists,
          executable: mapped.executable,
          originalMode: exists ? (stat.mode == null ? 0x1a4 : stat.mode! & 0x1ff) : null,
        );
        if (!exists) {
          action = PlannedFileAction.create;
          backupMode = PlannedBackupMode.none;
        } else {
          action = PlannedFileAction.replace;
          originalMode = stat.mode == null ? 0x1a4 : stat.mode! & 0x1ff;
          if (oldRecord != null) {
            final backupId = oldRecord.backupId;
            if (backupId != null && backupsById.containsKey(backupId)) {
              backupMode = PlannedBackupMode.reuseOriginalBackup;
              reuseBackupId = backupId;
            } else if (backupId != null) {
              backupMode = PlannedBackupMode.newBackup;
              addWarning('The original backup for $remotePath was missing; the current file will be backed up before overwriting.');
            } else {
              backupMode = PlannedBackupMode.overwriteModCreated;
            }
          } else {
            backupMode = PlannedBackupMode.newBackup;
          }
        }

        final planned = PlannedFile(
          packageIndex: i,
          packageFullName: pkg.fullName,
          archivePath: mapped.staged.archivePath,
          stagedPath: mapped.staged.localPath,
          remotePath: remotePath,
          action: action,
          size: mapped.staged.size,
          sha256: mapped.staged.sha256,
          proposedMode: proposed.mode,
          modeReason: proposed.reason,
          backupMode: backupMode,
          executable: mapped.executable,
          verifyByHash: mapped.staged.size <= hashVerifyLimit,
          originalMode: originalMode,
          reuseBackupId: reuseBackupId,
          ownershipId: oldRecord == null ? null : '${oldRecord.id}',
        );
        filesForPackage.add(planned);
        plannedFiles.add(planned);
      }

      // Obsolete files for an update: old mod files not present in the new package.
      if (existingMod != null) {
        final oldFiles = allFiles.where((f) => f.modId == existingMod.id).toList();
        for (final old in oldFiles) {
          if (!packagesPaths.contains(old.remotePath)) {
            obsolete.add(PlannedObsoleteFile(
              oldModId: existingMod.id,
              oldFileId: old.id!,
              remotePath: old.remotePath,
              backupId: old.backupId,
            ));
          }
        }
      }

      packagePlans.add(InstallPackagePlan(
        index: packagePlans.length,
        namespace: pkg.namespace,
        name: pkg.name,
        version: pkg.version,
        source: pkg.source,
        archivePath: pkg.archivePath,
        extractionDir: archive.extractionDir,
        loader: loader,
        installRoot: mapping.installRoot,
        replacesModId: existingMod?.id,
        replacesVersion: existingMod?.version,
        replacesEnabled: existingMod?.enabled ?? true,
        isDependency: pkg.isDependency,
        requestedBy: pkg.requestedBy,
      ));
    }

    if (anyThunderstore) addWarning(compatibilityNote);
    if (anyLoaderPackOnUnloadedGame) {
      addWarning('A mod loader pack is included. Make sure it matches the game engine and architecture (64-bit Windows).');
    }
    if (primaryPackageIndex == null && packages.length > 1) {
      // Default: the last package is the user-chosen mod; dependencies come first.
      primaryPackageIndex = packages.length - 1;
    }

    final plan = InstallPlan(
      id: 'plan_${DateTime.now().microsecondsSinceEpoch}_$planSuffix',
      game: game,
      packages: packagePlans,
      files: plannedFiles,
      obsoleteFiles: obsolete,
      warnings: warnings,
      stagingDir: p.dirname(packages.first.archive.extractionDir),
      createdAt: DateTime.now(),
      primaryPackageIndex: primaryPackageIndex,
    );
    logger.info(
      'planner',
      'Plan ${plan.id} for ${game.name}: ${plan.packages.length} package(s), ${plan.newFileCount} new, ${plan.replaceFileCount} replaced, '
      '${plan.backupCount} backup(s), ${plan.obsoleteFiles.length} obsolete, ${plan.warnings.length} warning(s).',
    );
    return plan;
  }

  String _randomSuffix() {
    const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
    return List.generate(6, (_) => chars[_random.nextInt(chars.length)]).join();
  }
}

extension on PlanPackageInput {
  String get displayLabel => version == 'manual' ? fullName : '$fullName $version';
}
