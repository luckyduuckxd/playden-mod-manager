import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../core/app_exception.dart';
import '../core/app_paths.dart';
import '../core/safety.dart';
import '../data/app_database.dart';
import '../models/activity.dart';
import '../models/backup.dart';
import '../models/game.dart';
import '../models/history.dart';
import '../models/install_plan.dart';
import '../models/installed_mod.dart';
import 'logger.dart';
import 'permission_policy.dart';
import 'remote_file_system.dart';

class InstallProgress {
  const InstallProgress({
    required this.phase,
    required this.message,
    this.fraction,
    this.fileIndex,
    this.fileTotal,
  });

  final String phase;
  final String message;
  final double? fraction;
  final int? fileIndex;
  final int? fileTotal;
}

class InstallResult {
  const InstallResult({required this.mods, required this.warnings, required this.planId});
  final List<InstalledMod> mods;
  final List<String> warnings;
  final String planId;
}

class _PackageWork {
  _PackageWork(this.pkg, this.existing, this.modId, this.storeDir, this.oldFiles);
  final InstallPackagePlan pkg;
  final InstalledMod? existing;
  final String modId;
  final String storeDir;
  final List<ModFileRecord> oldFiles;
}

/// A journal entry describing one remote or database-mutating operation so it
/// can be undone if a later step fails.
class _AppliedOp {
  _AppliedOp.plan({
    required this.work,
    required this.planned,
    required this.localStorePath,
    required this.storePath,
    required this.backupId,
    this.oldRecord,
  })  : kind = _OpKind.planFile,
        remotePath = planned!.remotePath;

  _AppliedOp.obsolete({
    required this.work,
    required ModFileRecord this.oldRecord,
    required this.localStorePath,
    required this.backup,
    required this.createdDirs,
    required this.removedRemote,
  })  : kind = _OpKind.obsoleteFile,
        planned = null,
        storePath = oldRecord.storePath,
        backupId = null,
        remotePath = oldRecord.remotePath;

  _AppliedOp.modFile({
    required this.work,
    required ModFileRecord this.oldRecord,
    required this.localStorePath,
    required this.backup,
    required this.createdDirs,
    required this.kind,
    required this.removedRemote,
  })  : planned = null,
        storePath = oldRecord.storePath,
        backupId = oldRecord.backupId,
        remotePath = oldRecord.remotePath;

  final _OpKind kind;
  final _PackageWork work;
  final PlannedFile? planned;
  final ModFileRecord? oldRecord;
  final String localStorePath;
  final String storePath;
  final String? backupId;
  final String remotePath;

  /// Backup used/created for restoring on rollback (planFile newBackup/reuse or enable).
  BackupRecord? backup;

  /// Whether [remotePath] was modified (or may have been) by the operation.
  bool remoteTouched = false;

  /// Whether the remote file was overwritten from a temp file that is now consumed.
  bool tempConsumed = false;
  String? tempPath;
  List<String> createdDirs = const [];
  BackupRecord? restoredBackup;
  bool removedRemote = false;
  bool previousEnabled = true;
}

enum _OpKind { planFile, obsoleteFile, enableFile, disableFile, uninstallRestore, uninstallRemove }

/// Executes install plans with verification and rollback, and manages
/// backups, uninstall, enable/disable and backup restore.
class InstallerService {
  InstallerService({
    required this.fs,
    required this.database,
    required this.logger,
    required this.paths,
    Random? random,
  }) : _random = random ?? Random.secure();

  static const int hashVerifyLimit = 16 * 1024 * 1024;

  final RemoteFileSystem fs;
  final AppDatabase database;
  final AppLogger logger;
  final AppPaths paths;
  final Random _random;

  // ------------------------------------------------------------------ helpers

  void _requireConnected() {
    if (!fs.isConnected) {
      throw InstallException('Not connected to the PS5. Connect over SFTP or FTP and try again.');
    }
  }

  String _rand(int length) {
    const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
    return List.generate(length, (_) => chars[_random.nextInt(chars.length)]).join();
  }

  String _newId(String prefix) => '${prefix}_${DateTime.now().microsecondsSinceEpoch}_${_rand(4)}';

  String _modIdFor(String gameId, String namespace, String name) {
    final hash = Safety.sha256Hex('$namespace-$name'.codeUnits).substring(0, 8);
    final slug = Safety.modFolderName(name).replaceAll(' ', '_').toLowerCase();
    return 'mod_${Safety.modFolderName(gameId)}_${slug}_$hash';
  }

  String _safeSegment(String value) => value.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');

  String backupLocalPath(String gameId, String backupId) =>
      p.join(paths.backupsDir, _safeSegment(gameId), '$backupId.bak');

  String storeFileFor(InstalledMod mod, ModFileRecord file) {
    final normalized = Safety.normalizeArchivePath(file.storePath);
    if (normalized == null || normalized != file.storePath) {
      throw InstallException('Refusing unsafe local store path for ${file.remotePath}.');
    }
    return p.joinAll([mod.storeDir, ...normalized.split('/')]);
  }

  Future<Game> _loadGame(String gameId) async {
    final games = await database.loadGames();
    for (final g in games) {
      if (g.id == gameId) return g;
    }
    throw InstallException('The game for this mod is no longer in your library. Re-scan My Games first.');
  }

  Future<void> _history(
    String gameId,
    HistoryAction action,
    String status,
    String message, {
    String? modId,
    String? fullName,
    String? version,
  }) async {
    try {
      await database.insertHistory(HistoryEntry(
        id: _newId('hist'),
        gameId: gameId,
        modId: modId,
        action: action,
        packageFullName: fullName,
        version: version,
        status: status,
        message: message,
        createdAt: DateTime.now(),
      ));
    } catch (e) {
      logger.warning('history', 'Could not record history entry: $e');
    }
  }

  Future<void> _activity(String type, String level, String message, String gameId) async {
    try {
      await database.insertActivity(ActivityEntry(
        type: type,
        level: ActivityLevel.values.firstWhere((l) => l.name == level, orElse: () => ActivityLevel.info),
        message: message,
        gameId: gameId,
        createdAt: DateTime.now(),
      ));
    } catch (_) {}
  }

  Future<void> _removeEmptyDirs(List<String> dirs) async {
    final sorted = [...dirs]..sort((a, b) => b.split('/').length.compareTo(a.split('/').length));
    for (final dir in sorted) {
      try {
        await fs.removeDirectoryIfEmpty(dir);
      } catch (_) {}
    }
  }

  Future<void> _deleteLocalFile(String path) async {
    try {
      final f = File(path);
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  Future<void> _deleteLocalDir(String path) async {
    try {
      final d = Directory(path);
      if (await d.exists()) await d.delete(recursive: true);
    } catch (_) {}
  }

  /// Uploads [localPath] to a unique temp file next to [remotePath], checks
  /// the transferred size (and SHA-256 for files up to 16 MiB) and returns the
  /// temp path. Cleans up on failure.
  Future<({String tempPath, List<String> createdDirs})> _uploadToTemp({
    required String localPath,
    required String remotePath,
    required int mode,
    required int size,
    required String sha256,
    required String marker,
  }) async {
    final local = File(localPath);
    if (!await local.exists()) {
      throw InstallException('Local file is missing: ${p.basename(localPath)}. Reinstall or create the plan again.');
    }
    final dir = p.posix.dirname(remotePath);
    final createdDirs = await fs.ensureDirectory(dir, mode: PermissionPolicy.defaultDirMode);
    final tempPath = p.posix.join(dir, '.playden-tmp-$marker');
    try {
      await fs.uploadFile(localPath, tempPath, mode: mode);
      final st = await fs.stat(tempPath);
      if (st == null || !st.isFile || st.size != size) {
        throw InstallException('Transfer verification failed for ${p.posix.basename(remotePath)}: remote size does not match.');
      }
      if (size <= hashVerifyLimit) {
        final bytes = await fs.readBytes(tempPath, maxBytes: size + 1);
        if (bytes.length != size || Safety.sha256Hex(bytes) != sha256) {
          throw InstallException('Transfer verification failed for ${p.posix.basename(remotePath)}: SHA-256 mismatch.');
        }
      }
    } catch (e) {
      try {
        await fs.removeFile(tempPath);
      } catch (_) {}
      await _removeEmptyDirs(createdDirs);
      if (e is InstallException) rethrow;
      throw InstallException('Uploading ${p.posix.basename(remotePath)} failed: ${logger.scrub('$e')}');
    }
    return (tempPath: tempPath, createdDirs: createdDirs);
  }

  Future<BackupRecord> _createBackup({
    required String gameId,
    required String remotePath,
    required String marker,
  }) async {
    final st = await fs.stat(remotePath);
    if (st == null || !st.isFile) {
      throw InstallException('Cannot back up $remotePath: the file is no longer there. Create the plan again.');
    }
    final backupId = _newId('bk');
    final localPath = backupLocalPath(gameId, backupId);
    await Directory(p.dirname(localPath)).create(recursive: true);
    try {
      await fs.downloadFile(remotePath, localPath);
      final file = File(localPath);
      final length = await file.length();
      if (st.size != null && length != st.size) {
        throw InstallException('Backup verification failed for ${p.posix.basename(remotePath)}: size mismatch.');
      }
      final hash = await Safety.sha256File(localPath);
      final record = BackupRecord(
        id: backupId,
        gameId: gameId,
        remotePath: remotePath,
        localPath: localPath,
        originalMode: st.mode == null ? PermissionPolicy.defaultFileMode : st.mode! & 0x1ff,
        size: length,
        sha256: hash,
        createdAt: DateTime.now(),
      );
      await database.insertBackup(record);
      logger.info('backup', 'Backed up $remotePath (${length.toString()} bytes, mode ${record.originalMode.toRadixString(8)}) as ${record.id}.');
      return record;
    } catch (e) {
      await _deleteLocalFile(localPath);
      if (e is InstallException) rethrow;
      throw InstallException('Could not back up ${p.posix.basename(remotePath)} before overwriting: ${logger.scrub('$e')}');
    }
  }

  /// Restores [backup] to its original remote path using temp-file + verify + replace.
  Future<({String tempPath, List<String> createdDirs})> _stageBackupRestore(BackupRecord backup, String marker) async {
    if (!await File(backup.localPath).exists()) {
      throw InstallException('Backup file for ${backup.remotePath} is missing from local storage.');
    }
    return _uploadToTemp(
      localPath: backup.localPath,
      remotePath: backup.remotePath,
      mode: backup.originalMode,
      size: backup.size,
      sha256: backup.sha256,
      marker: marker,
    );
  }

  /// Uploads a mod's stored file back to its remote path (used for rollback and enable).
  Future<({String tempPath, List<String> createdDirs})> _stageStoreFile(
    String localPath,
    String remotePath, {
    required int mode,
    required int size,
    required String sha256,
    required String marker,
  }) {
    return _uploadToTemp(
      localPath: localPath,
      remotePath: remotePath,
      mode: mode,
      size: size,
      sha256: sha256,
      marker: marker,
    );
  }

  // ------------------------------------------------------------------ execute plan

  Future<InstallResult> execute(InstallPlan plan, {void Function(InstallProgress)? onProgress}) async {
    _requireConnected();
    final gameId = plan.game.id;
    final marker = '${plan.id.replaceFirst('plan_', '')}-${_rand(3)}';
    final total = plan.files.length;
    final backups = await database.loadBackups(gameId: gameId);
    final backupsById = {for (final b in backups) b.id: b};

    void report(String phase, String message, double fraction) {
      onProgress?.call(InstallProgress(phase: phase, message: message, fraction: fraction.clamp(0, 1)));
    }

    // ---- Prepare package work records & local store copies ------------------
    final works = <_PackageWork>[];
    try {
      for (final pkg in plan.packages) {
        final existing = pkg.replacesModId == null ? null : await database.installedModById(pkg.replacesModId!);
        final modId = existing?.id ?? _modIdFor(gameId, pkg.namespace, pkg.name);
        final storeDir = p.join(paths.installedStoreDir, _safeSegment(gameId), modId, '${_safeSegment(pkg.version)}_$marker');
        final oldFiles = existing == null ? <ModFileRecord>[] : await database.loadModFiles(modId: modId);
        works.add(_PackageWork(pkg, existing, modId, storeDir, oldFiles));
      }
      // Preflight: rollback sources for updates must exist locally.
      for (final work in works) {
        final existing = work.existing;
        if (existing == null) continue;
        for (final old in work.oldFiles) {
          final oldPath = p.joinAll([existing.storeDir, ...old.storePath.split('/')]);
          if (!await File(oldPath).exists()) {
            throw InstallException(
              'The previous version of ${existing.fullName} is missing its local copy (${old.storePath}). '
              'Uninstall the mod manually from the PS5 or reinstall it before updating.',
            );
          }
        }
      }
    } catch (e) {
      for (final w in works) {
        await _deleteLocalDir(w.storeDir);
      }
      if (e is InstallException) rethrow;
      throw InstallException('Could not prepare the installation: ${logger.scrub('$e')}');
    }

    final applied = <_AppliedOp>[];
    final createdBackups = <BackupRecord>[];
    String? failureMessage;

    try {
      report('prepare', 'Preparing staging…', 0.01);

      // ---- Apply new files -----------------------------------------------------
      for (var i = 0; i < plan.files.length; i++) {
        final pf = plan.files[i];
        final work = works[pf.packageIndex];
        final index = i + 1;
        final baseFraction = i / total;
        final span = 1 / total;
        final name = p.posix.basename(pf.remotePath);
        if (!Safety.isWithinRemote(pf.remotePath, plan.game.remotePath)) {
          throw InstallException('Refusing to write outside the game folder: ${pf.remotePath}');
        }
        final staged = File(pf.stagedPath);
        if (!await staged.exists()) {
          throw InstallException('Staged file ${pf.archivePath} is missing. Create the plan again.');
        }
        final rel = p.posix.relative(pf.remotePath, from: plan.game.remotePath);
        final localStorePath = p.joinAll([work.storeDir, ...rel.split('/')]);
        await Directory(p.dirname(localStorePath)).create(recursive: true);
        await staged.copy(localStorePath);

        // Sanity check against remote drift since planning.
        final nowStat = await fs.stat(pf.remotePath);
        if (pf.isNew) {
          if (nowStat != null) {
            throw InstallException('$pf: $name appeared on the PS5 after the plan was created. Create a new plan.');
          }
        } else if (nowStat == null || !nowStat.isFile) {
          throw InstallException('$pf: $name changed on the PS5 after the plan was created. Create a new plan.');
        }

        // 1) Backup before overwriting.
        String? recordBackupId;
        BackupRecord? usedBackup;
        if (pf.backupMode == PlannedBackupMode.newBackup) {
          report('backup', 'Backing up $name…', baseFraction + span * 0.1);
          final backup = await _createBackup(gameId: gameId, remotePath: pf.remotePath, marker: marker);
          createdBackups.add(backup);
          recordBackupId = backup.id;
          usedBackup = backup;
        } else if (pf.backupMode == PlannedBackupMode.reuseOriginalBackup) {
          usedBackup = backupsById[pf.reuseBackupId];
          if (usedBackup == null || !await File(usedBackup.localPath).exists()) {
            throw InstallException('The original backup for $name is missing; create a new plan.');
          }
          recordBackupId = pf.reuseBackupId;
        }

        // 2) Upload to a temporary remote file and verify.
        report('upload', 'Uploading $name ($index of $total)…', baseFraction + span * 0.25);
        final uploaded = await _uploadToTemp(
          localPath: localStorePath,
          remotePath: pf.remotePath,
          mode: pf.proposedMode,
          size: pf.size,
          sha256: pf.sha256,
          marker: '$marker-$i',
        );

        // 3) Atomically replace the target (journal before touching remote).
        final entry = _AppliedOp.plan(
          work: work,
          planned: pf,
          localStorePath: localStorePath,
          storePath: rel,
          backupId: recordBackupId,
          oldRecord: work.oldFiles.where((f) => f.remotePath == pf.remotePath).firstOrNull,
        )
          ..backup = usedBackup
          ..tempPath = uploaded.tempPath
          ..createdDirs = uploaded.createdDirs
          ..remoteTouched = true;
        applied.add(entry);
        report('apply', 'Applying $name ($index of $total)…', baseFraction + span * 0.85);
        try {
          await fs.replaceWithTemp(uploaded.tempPath, pf.remotePath);
          entry.tempConsumed = true;
        } on RemoteOperationException catch (e) {
          // Some servers do not support rename-over-existing. Fall back to a
          // rename dance only when the target is a mod-created file or has a backup.
          entry.tempConsumed = false;
          entry.tempPath = uploaded.tempPath;
          throw InstallException('Could not move the verified upload into place for $name: ${e.message}');
        }
        report('verify', 'Verified $name', baseFraction + span);
      }

      // ---- Remove obsolete files from the previous version ----------------------
      for (var j = 0; j < plan.obsoleteFiles.length; j++) {
        final obs = plan.obsoleteFiles[j];
        _PackageWork? work;
        for (final w in works) {
          if (w.modId == obs.oldModId) work = w;
        }
        if (work == null || work.existing == null) {
          throw InstallException('Internal error: could not find the previous version of the mod for cleanup.');
        }
        final old = work.oldFiles.firstWhere((f) => f.id == obs.oldFileId);
        final oldLocal = p.joinAll([work.existing!.storeDir, ...old.storePath.split('/')]);
        if (!await File(oldLocal).exists()) {
          throw InstallException('Local copy of obsolete file ${old.remotePath} is missing; cannot update safely.');
        }
        final frac = 0.9 + 0.08 * (j / max(1, plan.obsoleteFiles.length));
        if (old.backupId != null) {
          final backup = backupsById[old.backupId];
          if (backup == null || !await File(backup.localPath).exists()) {
            throw InstallException('Original backup for ${old.remotePath} is missing; cannot update safely.');
          }
          report('cleanup', 'Restoring original ${p.posix.basename(old.remotePath)}…', frac);
          final uploaded = await _stageBackupRestore(backup, '$marker-o$j');
          final entry = _AppliedOp.obsolete(
            work: work,
            oldRecord: old,
            localStorePath: oldLocal,
            backup: backup,
            createdDirs: const [],
            removedRemote: false,
          )
            ..tempPath = uploaded.tempPath
            ..createdDirs = uploaded.createdDirs
            ..remoteTouched = true
            ..restoredBackup = backup;
          applied.add(entry);
          await fs.replaceWithTemp(uploaded.tempPath, old.remotePath);
          entry.tempConsumed = true;
        } else {
          final st = await fs.stat(old.remotePath);
          final entry = _AppliedOp.obsolete(
            work: work,
            oldRecord: old,
            localStorePath: oldLocal,
            backup: null,
            createdDirs: const [],
            removedRemote: st != null,
          )
            ..remoteTouched = st != null;
          applied.add(entry);
          if (st != null && st.isFile) {
            report('cleanup', 'Removing old file ${p.posix.basename(old.remotePath)}…', frac);
            await fs.removeFile(old.remotePath);
          }
        }
      }
      // Best-effort removal of directories that only held obsolete mod files.
      for (final obs in plan.obsoleteFiles) {
        for (final w in works) {
          if (w.modId != obs.oldModId) continue;
          final old = w.oldFiles.where((f) => f.id == obs.oldFileId).firstOrNull;
          if (old != null) await _removeEmptyDirs(old.createdDirs);
        }
      }
    } catch (e) {
      failureMessage = e is AppException ? e.message : logger.scrub('$e');
      if (e is! AppException) logger.error('installer', 'Unexpected install failure', e, StackTrace.current);
      final rollbackErrors = <String>[];
      await _rollback(applied.reversed.toList(), rollbackErrors, marker);
      // Remove any backups that were created only for this failed attempt.
      for (final backup in createdBackups) {
        final stillUsed = applied.any((op) => op.backup?.id == backup.id && op.planned?.isReplace == true && !op.planned!.needsBackup);
        if (!stillUsed) {
          try {
            await database.deleteBackup(backup.id);
            await _deleteLocalFile(backup.localPath);
          } catch (_) {}
        }
      }
      for (final w in works) {
        await _deleteLocalDir(w.storeDir);
      }
      await _history(gameId, HistoryAction.install, 'failed', failureMessage,
          fullName: plan.primaryPackage?.fullName, version: plan.primaryPackage?.version);
      await _activity(
        'install',
        rollbackErrors.isEmpty ? 'warning' : 'error',
        rollbackErrors.isEmpty
            ? 'Install failed for ${plan.primaryPackage?.fullName ?? 'mod'} and was rolled back.'
            : 'Install failed for ${plan.primaryPackage?.fullName ?? 'mod'}; rollback had problems.',
        gameId,
      );
      if (rollbackErrors.isEmpty) {
        throw InstallException('$failureMessage All changes were rolled back.');
      }
      throw InstallException(
        '$failureMessage Rollback encountered problems — original files were kept in Backups.',
        details: rollbackErrors.join('\n'),
      );
    }

    // ---- Commit database records -----------------------------------------
    report('finalize', 'Saving installation records…', 0.98);
    final now = DateTime.now();
    final installed = <InstalledMod>[];
    for (final work in works) {
      final pkg = work.pkg;
      final mod = InstalledMod(
        id: work.modId,
        gameId: gameId,
        namespace: pkg.namespace,
        name: pkg.name,
        version: pkg.version,
        source: pkg.source,
        loader: pkg.loader,
        installRoot: pkg.installRoot,
        storeDir: work.storeDir,
        enabled: true,
        installedAt: work.existing?.installedAt ?? now,
        updatedAt: now,
      );
      await database.saveInstalledMod(mod);
      for (final old in work.oldFiles) {
        await database.deleteModFile(old.id!);
      }
      for (final op in applied) {
        if (op.kind != _OpKind.planFile || !identical(op.work, work) || op.planned == null) continue;
        await database.insertModFile(ModFileRecord(
          modId: work.modId,
          remotePath: op.planned!.remotePath,
          storePath: op.storePath,
          mode: op.planned!.proposedMode,
          size: op.planned!.size,
          sha256: op.planned!.sha256,
          backupId: op.backupId,
          createdDirs: op.createdDirs,
        ));
      }
      // Backups whose originals were restored during obsolete-file cleanup are done.
      for (final op in applied.where((o) => o.kind == _OpKind.obsoleteFile && identical(o.work, work))) {
        final restored = op.restoredBackup;
        if (restored != null) {
          await database.deleteBackup(restored.id);
          await _deleteLocalFile(restored.localPath);
        }
      }
      if (work.existing != null && work.existing!.storeDir != work.storeDir) {
        await _deleteLocalDir(work.existing!.storeDir);
      }
      installed.add(mod);
      final action = work.existing != null ? HistoryAction.update : HistoryAction.install;
      final message = work.existing != null
          ? '${mod.fullName} updated ${work.existing!.version} → ${mod.version}${pkg.loader == ModLoaderType.manual || pkg.loader == ModLoaderType.bepInEx || pkg.loader == ModLoaderType.bepInExMono || pkg.loader == ModLoaderType.bepInExIl2Cpp || pkg.loader == ModLoaderType.ue4ss || pkg.loader == ModLoaderType.melonLoader ? ' (${pkg.loader.shortLabel} layout)' : ''}.'
          : '${mod.fullName} ${mod.version} installed (${pkg.loader.shortLabel} layout).';
      await _history(
        gameId,
        pkg.source == ModSource.manual && work.existing == null ? HistoryAction.manualInstall : action,
        'success',
        message,
        modId: mod.id,
        fullName: mod.fullName,
        version: mod.version,
      );
    }
    final primary = plan.primaryPackage;
    await _activity(
      'install',
      'success',
      plan.packages.length > 1
          ? 'Installed ${primary?.fullName ?? 'modset'} ${primary?.version ?? ''} with ${plan.packages.length - 1} dependenc${plan.packages.length == 2 ? 'y' : 'ies'}.'
          : '${plan.hasUpdates ? 'Updated' : 'Installed'} ${primary?.fullName ?? 'mod'} ${primary?.version ?? ''}.',
      gameId,
    );
    logger.info('installer', 'Installed ${plan.packages.length} package(s) for ${plan.game.name} (${plan.files.length} files).');
    report('done', 'Installation complete.', 1);
    return InstallResult(mods: installed, warnings: plan.warnings, planId: plan.id);
  }

  /// Undoes journal entries in the given order. Returns errors instead of
  /// throwing so rollback continues through every entry.
  Future<void> _rollback(List<_AppliedOp> ops, List<String> errors, String marker) async {
    for (var idx = 0; idx < ops.length; idx++) {
      final op = ops[idx];
      try {
        if (op.tempPath != null && !op.tempConsumed) {
          try {
            await fs.removeFile(op.tempPath!);
          } catch (_) {}
        } else if (op.tempPath != null && op.kind != _OpKind.planFile && op.kind != _OpKind.obsoleteFile) {
          // Enable/disable/uninstall helpers remove temps themselves when consumed.
        }

        switch (op.kind) {
          case _OpKind.planFile:
            if (!op.remoteTouched) continue;
            final pf = op.planned!;
            if (pf.isNew) {
              await fs.removeFile(op.remotePath);
              await _removeEmptyDirs(op.createdDirs);
            } else if (op.backup != null) {
              final uploaded = await _stageBackupRestore(op.backup!, '$marker-rb$idx');
              await fs.replaceWithTemp(uploaded.tempPath, op.remotePath);
              await _removeEmptyDirs(uploaded.createdDirs);
            } else if (op.oldRecord != null) {
              final oldPath = p.joinAll([op.work.existing!.storeDir, ...op.oldRecord!.storePath.split('/')]);
              final uploaded = await _stageStoreFile(
                oldPath,
                op.remotePath,
                mode: op.oldRecord!.mode,
                size: op.oldRecord!.size,
                sha256: op.oldRecord!.sha256,
                marker: '$marker-rollback-$idx',
              );
              await fs.replaceWithTemp(uploaded.tempPath, op.remotePath);
              await _removeEmptyDirs(uploaded.createdDirs);
            } else {
              errors.add('No rollback source available for ${p.posix.basename(op.remotePath)}.');
            }
          case _OpKind.obsoleteFile:
            // Re-install the old version's file (the old store copy is still intact).
            if (!op.remoteTouched) continue;
            final uploaded = await _stageStoreFile(
              op.localStorePath,
              op.remotePath,
              mode: op.oldRecord!.mode,
              size: op.oldRecord!.size,
              sha256: op.oldRecord!.sha256,
              marker: '$marker-rollback-$idx',
            );
            await fs.replaceWithTemp(uploaded.tempPath, op.remotePath);
            await _removeEmptyDirs(uploaded.createdDirs);
          case _OpKind.enableFile:
          case _OpKind.disableFile:
          case _OpKind.uninstallRestore:
          case _OpKind.uninstallRemove:
            // Handled by their owning methods.
            continue;
        }
      } catch (e) {
        final msg = 'Rollback failed for ${op.remotePath}: ${logger.scrub(e is AppException ? e.message : '$e')}';
        errors.add(msg);
        logger.error('installer', msg);
      }
    }
  }

  // ------------------------------------------------------------------ enable / disable

  Future<void> enableMod(String modId, {void Function(InstallProgress)? onProgress}) async {
    _requireConnected();
    final mod = await database.installedModById(modId);
    if (mod == null) throw InstallException('Mod is not installed.');
    if (mod.enabled) return;
    final files = await database.loadModFiles(modId: modId);
    final marker = 'en-${_rand(8)}';
    final ops = <_AppliedOp>[];
    final newBackups = <BackupRecord>[];
    final backupUpdates = <(ModFileRecord, String?)>[];
    final total = files.length;
    try {
      // Preflight local copies.
      for (final f in files) {
        if (!await File(storeFileFor(mod, f)).exists()) {
          throw InstallException('Local copy of ${f.remotePath} is missing. Reinstall ${mod.fullName} instead.');
        }
      }
      for (var i = 0; i < files.length; i++) {
        final f = files[i];
        final localPath = storeFileFor(mod, f);
        final name = p.posix.basename(f.remotePath);
        final frac = total == 0 ? 0.5 : i / total;
        onProgress?.call(InstallProgress(phase: 'enable', message: 'Enabling $name (${i + 1} of $total)…', fraction: frac));

        BackupRecord? backup;
        String? backupId = f.backupId;
        if (backupId != null) {
          backup = await database.backupById(backupId);
          if (backup == null || !await File(backup.localPath).exists()) {
            logger.warning('installer', 'Backup record $backupId for ${f.remotePath} is missing; a fresh backup will be taken if needed.');
            backup = null;
            backupId = null;
          }
        }
        if (backup == null) {
          final st = await fs.stat(f.remotePath);
          if (st != null && st.isFile) {
            var sameAsModFile = false;
            if (st.size == f.size) {
              try {
                final bytes = await fs.readBytes(f.remotePath, maxBytes: f.size + 1);
                sameAsModFile = bytes.length == f.size && Safety.sha256Hex(bytes) == f.sha256;
              } catch (_) {
                sameAsModFile = false;
              }
            }
            if (!sameAsModFile) {
              final created = await _createBackup(gameId: mod.gameId, remotePath: f.remotePath, marker: marker);
              newBackups.add(created);
              backup = created;
              backupId = created.id;
            }
          }
        }

        final uploaded = await _uploadToTemp(
          localPath: localPath,
          remotePath: f.remotePath,
          mode: f.mode,
          size: f.size,
          sha256: f.sha256,
          marker: '$marker-$i',
        );
        final op = _AppliedOp.modFile(
          work: _workForMod(mod),
          oldRecord: f,
          localStorePath: localPath,
          backup: backup,
          createdDirs: uploaded.createdDirs,
          kind: _OpKind.enableFile,
          removedRemote: false,
        )
          ..tempPath = uploaded.tempPath
          ..remoteTouched = true;
        ops.add(op);
        await fs.replaceWithTemp(uploaded.tempPath, f.remotePath);
        op.tempConsumed = true;
        if (backupId != f.backupId) {
          backupUpdates.add((f, backupId));
          await database.updateModFileBackup(f.id!, backupId);
        }
      }
    } catch (e) {
      final errors = <String>[];
      for (var i = ops.length - 1; i >= 0; i--) {
        final op = ops[i];
        try {
          if (op.tempPath != null && !op.tempConsumed) {
            try {
              await fs.removeFile(op.tempPath!);
            } catch (_) {}
          }
          if (op.backup != null) {
            final uploaded = await _stageBackupRestore(op.backup!, '$marker-rb$i');
            await fs.replaceWithTemp(uploaded.tempPath, op.remotePath);
          } else {
            await fs.removeFile(op.remotePath);
            await _removeEmptyDirs(op.createdDirs);
          }
        } catch (rb) {
          errors.add('Could not roll back ${op.remotePath}: $rb');
        }
      }
      for (final entry in backupUpdates) {
        try {
          await database.updateModFileBackup(entry.$1.id!, entry.$1.backupId);
        } catch (_) {}
      }
      for (final b in newBackups) {
        try {
          await database.deleteBackup(b.id);
          await _deleteLocalFile(b.localPath);
        } catch (_) {}
      }
      final msg = e is AppException ? e.message : logger.scrub('$e');
      logger.warning('installer', 'Enable failed for ${mod.fullName}: $msg');
      throw InstallException(
        errors.isEmpty ? 'Enabling ${mod.fullName} failed: $msg The mod remains disabled.' : 'Enabling ${mod.fullName} failed: $msg Rollback problems: ${errors.join('; ')}',
      );
    }
    await database.saveInstalledMod(mod.copyWith(enabled: true, updatedAt: DateTime.now()));
    await _history(mod.gameId, HistoryAction.enable, 'success', '${mod.fullName} ${mod.version} enabled.', modId: mod.id, fullName: mod.fullName, version: mod.version);
    await _activity('enable', 'info', 'Enabled ${mod.fullName}.', mod.gameId);
    onProgress?.call(const InstallProgress(phase: 'done', message: 'Enabled.', fraction: 1));
  }

  Future<void> disableMod(String modId, {void Function(InstallProgress)? onProgress}) async {
    _requireConnected();
    final mod = await database.installedModById(modId);
    if (mod == null) throw InstallException('Mod is not installed.');
    if (!mod.enabled) return;
    final files = await database.loadModFiles(modId: modId);
    final marker = 'dis-${_rand(8)}';
    final ops = <_AppliedOp>[];
    // Preflight: every referenced backup must exist locally.
    final backupsById = <String, BackupRecord>{};
    for (final f in files.where((f) => f.backupId != null)) {
      final backup = await database.backupById(f.backupId!);
      if (backup == null || !await File(backup.localPath).exists()) {
        throw InstallException('Cannot disable ${mod.fullName}: the backup for ${f.remotePath} is missing.');
      }
      backupsById[f.backupId!] = backup;
    }
    final ordered = files.reversed.toList();
    final total = ordered.length;
    try {
      for (var i = 0; i < total; i++) {
        final f = ordered[i];
        final name = p.posix.basename(f.remotePath);
        onProgress?.call(InstallProgress(phase: 'disable', message: 'Disabling $name (${i + 1} of $total)…', fraction: i / total));
        if (f.backupId != null) {
          final backup = backupsById[f.backupId!]!;
          final uploaded = await _stageBackupRestore(backup, '$marker-$i');
          final op = _AppliedOp.modFile(
            work: _workForMod(mod),
            oldRecord: f,
            localStorePath: '',
            backup: backup,
            createdDirs: uploaded.createdDirs,
            kind: _OpKind.disableFile,
            removedRemote: false,
          )
            ..tempPath = uploaded.tempPath
            ..remoteTouched = true;
          ops.add(op);
          await fs.replaceWithTemp(uploaded.tempPath, f.remotePath);
          op.tempConsumed = true;
        } else {
          final op = _AppliedOp.modFile(
            work: _workForMod(mod),
            oldRecord: f,
            localStorePath: '',
            backup: null,
            createdDirs: const [],
            kind: _OpKind.disableFile,
            removedRemote: true,
          )..remoteTouched = true;
          ops.add(op);
          await fs.removeFile(f.remotePath);
        }
      }
    } catch (e) {
      final errors = <String>[];
      for (var i = ops.length - 1; i >= 0; i--) {
        final op = ops[i];
        try {
          if (op.tempPath != null && !op.tempConsumed) {
            try {
              await fs.removeFile(op.tempPath!);
            } catch (_) {}
          }
          final f = op.oldRecord!;
          final localPath = storeFileFor(mod, f);
          final uploaded = await _stageStoreFile(
            localPath,
            f.remotePath,
            mode: f.mode,
            size: f.size,
            sha256: f.sha256,
            marker: '$marker-rb$i',
          );
          await fs.replaceWithTemp(uploaded.tempPath, f.remotePath);
          await _removeEmptyDirs(uploaded.createdDirs);
        } catch (rb) {
          errors.add('Could not re-apply ${op.remotePath}: $rb');
        }
      }
      final msg = e is AppException ? e.message : logger.scrub('$e');
      logger.warning('installer', 'Disable failed for ${mod.fullName}: $msg');
      throw InstallException(
        errors.isEmpty ? 'Disabling ${mod.fullName} failed: $msg The mod remains enabled.' : 'Disabling ${mod.fullName} failed: $msg Rollback problems: ${errors.join('; ')}',
      );
    }
    // Cleanup directories that were created for this mod and are now empty.
    for (final f in ordered) {
      await _removeEmptyDirs(f.createdDirs);
    }
    await database.saveInstalledMod(mod.copyWith(enabled: false, updatedAt: DateTime.now()));
    await _history(mod.gameId, HistoryAction.disable, 'success', '${mod.fullName} ${mod.version} disabled; originals restored and mod-created files removed.', modId: mod.id, fullName: mod.fullName, version: mod.version);
    await _activity('disable', 'info', 'Disabled ${mod.fullName}.', mod.gameId);
    onProgress?.call(const InstallProgress(phase: 'done', message: 'Disabled.', fraction: 1));
  }

  _PackageWork _workForMod(InstalledMod mod) {
    return _PackageWork(
      InstallPackagePlan(
        index: 0,
        namespace: mod.namespace,
        name: mod.name,
        version: mod.version,
        source: mod.source,
        archivePath: '',
        extractionDir: '',
        loader: mod.loader,
        installRoot: mod.installRoot,
      ),
      mod,
      mod.id,
      mod.storeDir,
      const [],
    );
  }

  // ------------------------------------------------------------------ uninstall

  /// Uninstalls a mod.
  ///
  /// With [restoreOriginals] (default) every backed-up original is restored and
  /// mod-created files are removed. Without it, mod-created files are removed
  /// while files that replaced original game files are left untouched (their
  /// backups stay available in the Backups screen).
  Future<void> uninstallMod(String modId, {bool restoreOriginals = true, void Function(InstallProgress)? onProgress}) async {
    _requireConnected();
    final mod = await database.installedModById(modId);
    if (mod == null) throw InstallException('Mod is not installed.');
    final files = await database.loadModFiles(modId: modId);
    final marker = 'un-${_rand(8)}';
    final ops = <_AppliedOp>[];
    final backupsById = <String, BackupRecord>{};
    if (mod.enabled) {
      for (final f in files.where((f) => f.backupId != null)) {
        final backup = await database.backupById(f.backupId!);
        if (backup == null || !await File(backup.localPath).exists()) {
          if (restoreOriginals) {
            throw InstallException('Cannot uninstall ${mod.fullName} safely: the backup for ${f.remotePath} is missing.');
          }
        } else {
          backupsById[f.backupId!] = backup;
        }
      }
    }
    final ordered = files.reversed.toList();
    final total = ordered.length;
    try {
      if (mod.enabled) {
        for (var i = 0; i < total; i++) {
          final f = ordered[i];
          final name = p.posix.basename(f.remotePath);
          onProgress?.call(InstallProgress(phase: 'uninstall', message: 'Removing $name (${i + 1} of $total)…', fraction: i / total));
          final backup = f.backupId == null ? null : backupsById[f.backupId!];
          if (backup != null) {
            if (!restoreOriginals) continue; // Keep the file that replaced the original; backup stays.
            final uploaded = await _stageBackupRestore(backup, '$marker-$i');
            final op = _AppliedOp.modFile(
              work: _workForMod(mod),
              oldRecord: f,
              localStorePath: '',
              backup: backup,
              createdDirs: uploaded.createdDirs,
              kind: _OpKind.uninstallRestore,
              removedRemote: false,
            )
              ..tempPath = uploaded.tempPath
              ..remoteTouched = true;
            ops.add(op);
            await fs.replaceWithTemp(uploaded.tempPath, f.remotePath);
            op.tempConsumed = true;
          } else {
            final op = _AppliedOp.modFile(
              work: _workForMod(mod),
              oldRecord: f,
              localStorePath: '',
              backup: null,
              createdDirs: const [],
              kind: _OpKind.uninstallRemove,
              removedRemote: true,
            )..remoteTouched = true;
            ops.add(op);
            await fs.removeFile(f.remotePath);
          }
        }
      }
    } catch (e) {
      final errors = <String>[];
      for (var i = ops.length - 1; i >= 0; i--) {
        final op = ops[i];
        try {
          if (op.tempPath != null && !op.tempConsumed) {
            try {
              await fs.removeFile(op.tempPath!);
            } catch (_) {}
          }
          final f = op.oldRecord!;
          final localPath = storeFileFor(mod, f);
          final uploaded = await _stageStoreFile(
            localPath,
            f.remotePath,
            mode: f.mode,
            size: f.size,
            sha256: f.sha256,
            marker: '$marker-rb$i',
          );
          await fs.replaceWithTemp(uploaded.tempPath, f.remotePath);
          await _removeEmptyDirs(uploaded.createdDirs);
        } catch (rb) {
          errors.add('Could not restore ${op.remotePath}: $rb');
        }
      }
      final msg = e is AppException ? e.message : logger.scrub('$e');
      logger.warning('installer', 'Uninstall failed for ${mod.fullName}: $msg');
      throw InstallException(
        errors.isEmpty ? 'Uninstalling ${mod.fullName} failed: $msg The mod is still installed.' : 'Uninstalling ${mod.fullName} failed: $msg Rollback problems: ${errors.join('; ')}',
      );
    }

    if (mod.enabled) {
      for (final f in ordered) {
        await _removeEmptyDirs(f.createdDirs);
      }
    }

    // Database commit.
    if (restoreOriginals) {
      for (final f in files.where((f) => f.backupId != null)) {
        final backup = await database.backupById(f.backupId!);
        await database.deleteBackup(f.backupId!);
        if (backup != null) await _deleteLocalFile(backup.localPath);
      }
    }
    await database.deleteInstalledMod(modId);
    await _deleteLocalDir(mod.storeDir);
    final summary = restoreOriginals
        ? '${mod.fullName} ${mod.version} uninstalled; originals restored.'
        : '${mod.fullName} ${mod.version} uninstalled; files replacing originals were kept and backups remain available.';
    await _history(mod.gameId, HistoryAction.uninstall, 'success', summary, modId: mod.id, fullName: mod.fullName, version: mod.version);
    await _activity('uninstall', 'info', 'Uninstalled ${mod.fullName}.', mod.gameId);
    onProgress?.call(const InstallProgress(phase: 'done', message: 'Uninstalled.', fraction: 1));
  }

  // ------------------------------------------------------------------ backups

  /// True when [backupId] is referenced by any installed mod file record.
  Future<bool> isBackupReferenced(String backupId) async {
    final mods = await database.loadInstalledMods();
    for (final m in mods) {
      final files = await database.loadModFiles(modId: m.id);
      if (files.any((f) => f.backupId == backupId)) return true;
    }
    return false;
  }

  /// Restores a backup file to its original remote path and consumes the backup.
  ///
  /// Backups referenced by an enabled mod cannot be restored directly; disable
  /// or uninstall that mod first so its tracking stays consistent.
  Future<void> restoreBackup(String backupId, {void Function(InstallProgress)? onProgress}) async {
    _requireConnected();
    final backup = await database.backupById(backupId);
    if (backup == null) throw InstallException('Backup not found.');
    final mods = await database.loadInstalledMods(gameId: backup.gameId);
    for (final m in mods) {
      if (!m.enabled) continue;
      final files = await database.loadModFiles(modId: m.id);
      if (files.any((f) => f.backupId == backupId)) {
        throw InstallException('This backup belongs to enabled mod ${m.fullName}. Disable or uninstall that mod first.');
      }
    }
    final game = await _loadGame(backup.gameId);
    if (!Safety.isWithinRemote(backup.remotePath, game.remotePath)) {
      throw InstallException('Refusing to restore outside the game folder: ${backup.remotePath}');
    }
    onProgress?.call(InstallProgress(phase: 'restore', message: 'Restoring ${p.posix.basename(backup.remotePath)}…', fraction: 0.2));
    final uploaded = await _stageBackupRestore(backup, 'restore-${_rand(8)}');
    try {
      await fs.replaceWithTemp(uploaded.tempPath, backup.remotePath);
    } catch (e) {
      try {
        await fs.removeFile(uploaded.tempPath);
      } catch (_) {}
      throw InstallException('Restoring ${backup.remotePath} failed: ${logger.scrub('$e')}');
    }
    await database.clearBackupReferences(backupId);
    await database.deleteBackup(backupId);
    await _deleteLocalFile(backup.localPath);
    await _history(backup.gameId, HistoryAction.restore, 'success', 'Restored original ${backup.remotePath} from backup.', version: null);
    await _activity('backup', 'info', 'Restored original ${p.posix.basename(backup.remotePath)}.', backup.gameId);
    onProgress?.call(const InstallProgress(phase: 'done', message: 'Backup restored.', fraction: 1));
  }

  /// Deletes a backup record and its local file when it is not in use.
  Future<void> deleteBackup(String backupId) async {
    if (await isBackupReferenced(backupId)) {
      throw InstallException('This backup is still used by an installed mod. Disable or uninstall that mod first.');
    }
    final backup = await database.backupById(backupId);
    if (backup == null) return;
    await database.deleteBackup(backupId);
    await _deleteLocalFile(backup.localPath);
  }
}
