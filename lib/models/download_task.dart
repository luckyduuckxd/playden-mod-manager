enum DownloadStatus { queued, downloading, completed, failed, canceled }

extension DownloadStatusX on DownloadStatus {
  bool get isActive => this == DownloadStatus.queued || this == DownloadStatus.downloading;
  bool get isTerminal => !isActive;
  String get label => switch (this) {
        DownloadStatus.queued => 'Queued',
        DownloadStatus.downloading => 'Downloading',
        DownloadStatus.completed => 'Completed',
        DownloadStatus.failed => 'Failed',
        DownloadStatus.canceled => 'Canceled',
      };
}

class DownloadTask {
  const DownloadTask({
    required this.id,
    required this.gameId,
    required this.namespace,
    required this.name,
    required this.version,
    required this.url,
    required this.filePath,
    required this.status,
    required this.createdAt,
    required this.updatedAt,
    this.totalBytes,
    this.receivedBytes = 0,
    this.error,
    this.progress,
    this.bytesPerSecond,
  });

  final String id;
  final String gameId;
  final String namespace;
  final String name;
  final String version;
  final String url;
  final String filePath;
  final DownloadStatus status;
  final DateTime createdAt;
  final DateTime updatedAt;
  final int? totalBytes;
  final int receivedBytes;
  final String? error;

  /// Runtime-only progress fields (0..1) and transfer speed.
  final double? progress;
  final double? bytesPerSecond;

  String get fullName => '$namespace-$name';
  String get versionedName => '$namespace-$name-$version';

  double get effectiveProgress {
    if (progress != null) return progress!.clamp(0, 1);
    if (status == DownloadStatus.completed) return 1;
    if (totalBytes != null && totalBytes! > 0) return (receivedBytes / totalBytes!).clamp(0, 1);
    return 0;
  }

  DownloadTask copyWith({
    DownloadStatus? status,
    int? totalBytes,
    int? receivedBytes,
    String? error,
    bool clearError = false,
    double? progress,
    double? bytesPerSecond,
    DateTime? updatedAt,
    String? filePath,
  }) {
    return DownloadTask(
      id: id,
      gameId: gameId,
      namespace: namespace,
      name: name,
      version: version,
      url: url,
      filePath: filePath ?? this.filePath,
      status: status ?? this.status,
      createdAt: createdAt,
      updatedAt: updatedAt ?? DateTime.now(),
      totalBytes: totalBytes ?? this.totalBytes,
      receivedBytes: receivedBytes ?? this.receivedBytes,
      error: clearError ? null : (error ?? this.error),
      progress: progress ?? this.progress,
      bytesPerSecond: bytesPerSecond ?? this.bytesPerSecond,
    );
  }

  Map<String, Object?> toDatabase() => {
        'id': id,
        'game_id': gameId,
        'namespace': namespace,
        'name': name,
        'version': version,
        'url': url,
        'file_path': filePath,
        'status': status.name,
        'total_bytes': totalBytes,
        'received_bytes': receivedBytes,
        'error': error,
        'created_at': createdAt.millisecondsSinceEpoch,
        'updated_at': updatedAt.millisecondsSinceEpoch,
      };

  factory DownloadTask.fromDatabase(Map<String, Object?> row) => DownloadTask(
        id: row['id'] as String,
        gameId: row['game_id'] as String,
        namespace: row['namespace'] as String,
        name: row['name'] as String,
        version: row['version'] as String,
        url: row['url'] as String,
        filePath: row['file_path'] as String,
        status: DownloadStatus.values.firstWhere(
          (s) => s.name == row['status'],
          orElse: () => DownloadStatus.failed,
        ),
        createdAt: DateTime.fromMillisecondsSinceEpoch(row['created_at'] as int),
        updatedAt: DateTime.fromMillisecondsSinceEpoch(row['updated_at'] as int),
        totalBytes: (row['total_bytes'] as int?) ?? (row['total_bytes'] as num?)?.toInt(),
        receivedBytes: (row['received_bytes'] as int?) ?? 0,
        error: row['error'] as String?,
      );
}
