import 'game.dart';
import 'installed_mod.dart';

enum PlannedFileAction { create, replace }

enum PlannedBackupMode {
  /// Existing file is not owned by a mod: back it up before overwriting.
  newBackup,

  /// Existing file belongs to the mod version being updated and already has an original backup.
  reuseOriginalBackup,

  /// Existing file was created by the mod being updated; nothing original to back up.
  overwriteModCreated,

  /// Target does not exist yet.
  none,
}

class InstallPackagePlan {
  const InstallPackagePlan({
    required this.index,
    required this.namespace,
    required this.name,
    required this.version,
    required this.source,
    required this.archivePath,
    required this.extractionDir,
    required this.loader,
    required this.installRoot,
    this.replacesModId,
    this.replacesVersion,
    this.replacesEnabled = true,
    this.isDependency = false,
    this.requestedBy,
  });

  final int index;
  final String namespace;
  final String name;
  final String version;
  final ModSource source;
  final String archivePath;
  final String extractionDir;
  final ModLoaderType loader;
  final String installRoot;
  final String? replacesModId;
  final String? replacesVersion;
  final bool replacesEnabled;
  final bool isDependency;
  final String? requestedBy;

  bool get isUpdate => replacesModId != null;
  String get fullName => '$namespace-$name';
  String get versionedName => '$namespace-$name-$version';
  String get displayName => '$name $version';
}

class PlannedFile {
  const PlannedFile({
    required this.packageIndex,
    required this.packageFullName,
    required this.archivePath,
    required this.stagedPath,
    required this.remotePath,
    required this.action,
    required this.size,
    required this.sha256,
    required this.proposedMode,
    required this.modeReason,
    required this.backupMode,
    required this.executable,
    required this.verifyByHash,
    this.originalMode,
    this.reuseBackupId,
    this.ownershipId,
  });

  final int packageIndex;
  final String packageFullName;
  final String archivePath;
  final String stagedPath;
  final String remotePath;
  final PlannedFileAction action;
  final int size;
  final String sha256;
  final int proposedMode;

  /// Human-readable reason shown before any permission is applied.
  final String modeReason;
  final PlannedBackupMode backupMode;
  final bool executable;

  /// Hash verification is used for files up to 16 MiB; larger files use size verification.
  final bool verifyByHash;
  final int? originalMode;
  final String? reuseBackupId;

  /// Set when this path is owned by an existing mod file record.
  final String? ownershipId;

  bool get isNew => action == PlannedFileAction.create;
  bool get isReplace => action == PlannedFileAction.replace;
  bool get changesPermissions =>
      isReplace && originalMode != null && (originalMode! & 0x1ff) != proposedMode;
  bool get needsBackup =>
      backupMode == PlannedBackupMode.newBackup || backupMode == PlannedBackupMode.reuseOriginalBackup;
}

class PlannedObsoleteFile {
  const PlannedObsoleteFile({
    required this.oldModId,
    required this.oldFileId,
    required this.remotePath,
    this.backupId,
  });

  final String oldModId;
  final int oldFileId;
  final String remotePath;
  final String? backupId;
}

class InstallPlan {
  const InstallPlan({
    required this.id,
    required this.game,
    required this.packages,
    required this.files,
    required this.obsoleteFiles,
    required this.warnings,
    required this.stagingDir,
    required this.createdAt,
    this.primaryPackageIndex,
  });

  final String id;
  final Game game;
  final List<InstallPackagePlan> packages;
  final List<PlannedFile> files;
  final List<PlannedObsoleteFile> obsoleteFiles;
  final List<String> warnings;
  final String stagingDir;
  final DateTime createdAt;

  /// Index into [packages] of the mod the user explicitly chose (dependencies come first).
  final int? primaryPackageIndex;

  InstallPackagePlan? get primaryPackage {
    if (packages.isEmpty) return null;
    final idx = primaryPackageIndex;
    if (idx == null || idx < 0 || idx >= packages.length) return packages.last;
    return packages[idx];
  }

  bool get hasUpdates => packages.any((p) => p.isUpdate);
  int get newFileCount => files.where((f) => f.isNew).length;
  int get replaceFileCount => files.where((f) => f.isReplace).length;
  int get backupCount => files.where((f) => f.backupMode == PlannedBackupMode.newBackup).length;
  int get permissionChangeCount => files.where((f) => f.changesPermissions).length;
  int get totalUploadBytes => files.fold(0, (sum, f) => sum + f.size);
}
