class BackupRecord {
  const BackupRecord({
    required this.id,
    required this.gameId,
    required this.remotePath,
    required this.localPath,
    required this.originalMode,
    required this.size,
    required this.sha256,
    required this.createdAt,
  });

  final String id;
  final String gameId;
  final String remotePath;

  /// Local copy of the original remote file.
  final String localPath;
  final int originalMode;
  final int size;
  final String sha256;
  final DateTime createdAt;

  Map<String, Object?> toDatabase() => {
        'id': id,
        'game_id': gameId,
        'remote_path': remotePath,
        'local_path': localPath,
        'original_mode': originalMode,
        'size': size,
        'sha256': sha256,
        'created_at': createdAt.millisecondsSinceEpoch,
      };

  factory BackupRecord.fromDatabase(Map<String, Object?> row) => BackupRecord(
        id: row['id'] as String,
        gameId: row['game_id'] as String,
        remotePath: row['remote_path'] as String,
        localPath: row['local_path'] as String,
        originalMode: row['original_mode'] as int,
        size: row['size'] as int,
        sha256: row['sha256'] as String,
        createdAt: DateTime.fromMillisecondsSinceEpoch(row['created_at'] as int),
      );
}
