import 'game.dart';

enum ModSource { thunderstore, manual }

extension ModSourceX on ModSource {
  String get label => this == ModSource.thunderstore ? 'Thunderstore' : 'Manual';
}

class InstalledMod {
  const InstalledMod({
    required this.id,
    required this.gameId,
    required this.namespace,
    required this.name,
    required this.version,
    required this.source,
    required this.loader,
    required this.installRoot,
    required this.storeDir,
    required this.enabled,
    required this.installedAt,
    required this.updatedAt,
  });

  final String id;
  final String gameId;
  final String namespace;
  final String name;
  final String version;
  final ModSource source;
  final ModLoaderType loader;

  /// Remote directory that mod files were placed into (metadata only).
  final String installRoot;

  /// Local directory holding copies of this mod's files for enable/disable.
  final String storeDir;
  final bool enabled;
  final DateTime installedAt;
  final DateTime updatedAt;

  String get fullName => namespace.isEmpty ? name : '$namespace-$name';
  String get displayName => name;
  String get versionedName => '$fullName-$version';
  String get packageKey => fullName;

  InstalledMod copyWith({
    String? version,
    ModLoaderType? loader,
    String? installRoot,
    String? storeDir,
    bool? enabled,
    DateTime? updatedAt,
  }) {
    return InstalledMod(
      id: id,
      gameId: gameId,
      namespace: namespace,
      name: name,
      version: version ?? this.version,
      source: source,
      loader: loader ?? this.loader,
      installRoot: installRoot ?? this.installRoot,
      storeDir: storeDir ?? this.storeDir,
      enabled: enabled ?? this.enabled,
      installedAt: installedAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, Object?> toDatabase() => {
        'id': id,
        'game_id': gameId,
        'namespace': namespace,
        'name': name,
        'version': version,
        'source': source.name,
        'loader': loader.name,
        'install_root': installRoot,
        'store_dir': storeDir,
        'enabled': enabled ? 1 : 0,
        'installed_at': installedAt.millisecondsSinceEpoch,
        'updated_at': updatedAt.millisecondsSinceEpoch,
      };

  factory InstalledMod.fromDatabase(Map<String, Object?> row) => InstalledMod(
        id: row['id'] as String,
        gameId: row['game_id'] as String,
        namespace: row['namespace'] as String,
        name: row['name'] as String,
        version: row['version'] as String,
        source: ModSource.values.firstWhere(
          (s) => s.name == row['source'],
          orElse: () => ModSource.manual,
        ),
        loader: ModLoaderType.values.firstWhere(
          (l) => l.name == row['loader'],
          orElse: () => ModLoaderType.manual,
        ),
        installRoot: row['install_root'] as String,
        storeDir: row['store_dir'] as String,
        enabled: (row['enabled'] as int? ?? 1) == 1,
        installedAt: DateTime.fromMillisecondsSinceEpoch(row['installed_at'] as int),
        updatedAt: DateTime.fromMillisecondsSinceEpoch(row['updated_at'] as int),
      );
}

class ModFileRecord {
  const ModFileRecord({
    this.id,
    required this.modId,
    required this.remotePath,
    required this.storePath,
    required this.mode,
    required this.size,
    required this.sha256,
    this.backupId,
    this.createdDirs = const [],
  });

  final int? id;
  final String modId;
  final String remotePath;

  /// Path relative to the mod's local store directory.
  final String storePath;
  final int mode;
  final int size;
  final String sha256;
  final String? backupId;
  final List<String> createdDirs;

  Map<String, Object?> toDatabase() => {
        if (id != null) 'id': id,
        'mod_id': modId,
        'remote_path': remotePath,
        'store_path': storePath,
        'mode': mode,
        'size': size,
        'sha256': sha256,
        'backup_id': backupId,
        'created_dirs': createdDirs.join('\n'),
      };

  factory ModFileRecord.fromDatabase(Map<String, Object?> row) => ModFileRecord(
        id: row['id'] as int?,
        modId: row['mod_id'] as String,
        remotePath: row['remote_path'] as String,
        storePath: row['store_path'] as String,
        mode: row['mode'] as int,
        size: row['size'] as int,
        sha256: row['sha256'] as String,
        backupId: row['backup_id'] as String?,
        createdDirs: ((row['created_dirs'] as String?) ?? '')
            .split('\n')
            .where((s) => s.isNotEmpty)
            .toList(),
      );
}
