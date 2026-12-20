import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/app_exception.dart';
import '../core/app_paths.dart';
import '../models/download_task.dart';
import '../models/game.dart';
import '../models/install_plan.dart';
import '../models/installed_mod.dart';
import '../models/mod_package.dart';
import 'archive_service.dart';
import 'download_manager.dart';
import 'install_planner.dart';
import 'logger.dart';
import 'thunderstore_service.dart';

/// High-level orchestration: resolve dependencies → download → extract → plan.
///
/// The returned [InstallPlan] is only a proposal; nothing is written to the
/// PS5 until [InstallerService.execute] is called.
class PackageInstallService {
  PackageInstallService({
    required this.downloads,
    required this.archiveService,
    required this.planner,
    required this.thunderstore,
    required this.paths,
    required this.logger,
  });

  final DownloadManager downloads;
  final ArchiveService archiveService;
  final InstallPlanner planner;
  final ThunderstoreService thunderstore;
  final AppPaths paths;
  final AppLogger logger;

  Future<InstallPlan> planRemotePackage({
    required Game game,
    required PackageRef ref,
    ModLoaderType? loaderOverride,
    String? manualSubdir,
    void Function(String phase, String message)? onProgress,
  }) async {
    if (!ref.hasVersion) {
      throw InstallException('Choose a specific package version before installing.');
    }
    final resolution = await thunderstore.resolve(ref);
    final stagingRoot = await _newStagingDir(game.id);
    try {
      final deps = resolution.dependencies;
      final total = deps.length + 1;
      final inputs = <PlanPackageInput>[];

      // Download and extract every dependency in parallel, then the requested package.
      final packages = <({ResolvedDependency? dep, ThunderstoreVersion version})>[
        for (final d in deps) (dep: d, version: d.version),
        (dep: null, version: resolution.root),
      ];
      final downloadTasks = await Future.wait([
        for (final entry in packages)
          downloads.enqueue(
            gameId: game.id,
            namespace: entry.version.namespace,
            name: entry.version.name,
            version: entry.version.version,
            url: thunderstore.downloadUrlFor(entry.version.namespace, entry.version.name, entry.version.version),
          ),
      ]);
      for (final t in downloadTasks) {
        onProgress?.call('download', 'Waiting for download of ${t.name} ${t.version}…');
      }
      final finished = await Future.wait([for (final t in downloadTasks) downloads.waitFor(t.id)]);
      for (var i = 0; i < finished.length; i++) {
        final task = finished[i];
        if (task.status != DownloadStatus.completed) {
          throw DownloadException(
            'Download failed for ${task.namespace}-${task.name} ${task.version}: ${task.error ?? task.status.label}. '
            'Open Downloads to retry.',
          );
        }
        if (!await File(task.filePath).exists()) {
          throw DownloadException('Downloaded archive for ${task.namespace}-${task.name} is missing. Retry the download.');
        }
        final version = packages[i].version;
        final dep = packages[i].dep;
        onProgress?.call('extract', 'Inspecting ${version.name} ${version.version} (${i + 1} of $total)…');
        final extractDir = p.join(stagingRoot, 'pkg_$i');
        final archive = await archiveService.extract(task.filePath, extractDir);
        inputs.add(PlanPackageInput(
          source: ModSource.thunderstore,
          namespace: version.namespace,
          name: version.name,
          version: version.version,
          archivePath: task.filePath,
          archive: archive,
          isDependency: dep != null,
          requestedBy: dep?.requiredBy.join(', '),
        ));
      }
      for (final w in resolution.warnings) {
        logger.warning('resolver', w);
      }
      if (resolution.missing.isNotEmpty) {
        throw InstallException(
          'Some dependencies could not be found on Thunderstore: ${resolution.missing.map((m) => m.displayName).join(', ')}. '
          'Install is blocked because missing dependencies would leave the mod broken.',
        );
      }
      onProgress?.call('plan', 'Checking remote files and building install plan…');
      return await planner.plan(
        game: game,
        packages: inputs,
        primaryPackageIndex: inputs.length - 1,
        loaderOverride: loaderOverride,
        manualSubdir: manualSubdir,
      );
    } catch (e) {
      await cleanupStaging(stagingRoot);
      rethrow;
    }
  }

  Future<InstallPlan> planManualArchive({
    required Game game,
    required String archivePath,
    String? packageName,
    ModLoaderType? loaderOverride,
    String? manualSubdir,
    bool skipMetadata = true,
  }) async {
    final file = File(archivePath);
    if (!await file.exists()) {
      throw InstallException('The selected archive no longer exists.');
    }
    final stagingRoot = await _newStagingDir(game.id);
    try {
      final extractDir = p.join(stagingRoot, 'pkg_0');
      final archive = await archiveService.extract(archivePath, extractDir);
      if (archive.files.isEmpty) {
        throw ArchiveException('The archive does not contain any installable files.');
      }
      final manifestName = archive.markers.manifestName?.trim();
      final manifestVersion = archive.markers.manifestVersion?.trim();
      var name = (packageName ?? manifestName ?? p.basenameWithoutExtension(archivePath)).trim();
      if (name.isEmpty) name = 'Manual mod';
      // Strip trailing version numbers such as "CoolMod-1.2.3" for a tidy folder name.
      name = name.replaceAll(RegExp(r'[-_ ]v?\d+(\.\d+){1,3}$'), '').trim();
      if (name.isEmpty) name = 'Manual mod';
      final version = (manifestVersion == null || manifestVersion.isEmpty) ? 'manual' : manifestVersion;
      final input = PlanPackageInput(
        source: ModSource.manual,
        namespace: '',
        name: name,
        version: version,
        archivePath: archivePath,
        archive: archive,
      );
      return await planner.plan(
        game: game,
        packages: [input],
        primaryPackageIndex: 0,
        loaderOverride: loaderOverride,
        manualSubdir: manualSubdir,
        skipMetadata: skipMetadata,
      );
    } catch (e) {
      await cleanupStaging(stagingRoot);
      rethrow;
    }
  }

  Future<void> cleanupStaging(String stagingRoot) async {
    try {
      final dir = Directory(stagingRoot);
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (e) {
      logger.warning('installer', 'Could not remove staging directory: ${logger.scrub('$e')}');
    }
  }

  Future<void> cleanupPlanStaging(InstallPlan plan) async {
    await cleanupStaging(plan.stagingDir);
  }

  Future<String> _newStagingDir(String gameId) async {
    final safeGame = gameId.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final dir = p.join(paths.stagingDir, safeGame, 'plan_${DateTime.now().microsecondsSinceEpoch}');
    await Directory(dir).create(recursive: true);
    return dir;
  }
}

extension on PackageRef {
  bool get hasVersion => version != null && version!.isNotEmpty;
}
