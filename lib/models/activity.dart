enum ActivityLevel { info, success, warning, error }

class ActivityEntry {
  const ActivityEntry({
    this.id,
    required this.type,
    required this.level,
    required this.message,
    required this.createdAt,
    this.gameId,
  });

  final int? id;
  final String type;
  final ActivityLevel level;
  final String message;
  final DateTime createdAt;
  final String? gameId;

  factory ActivityEntry.fromDatabase(Map<String, Object?> row) => ActivityEntry(
        id: row['id'] as int?,
        type: row['type'] as String? ?? 'general',
        level: ActivityLevel.values.firstWhere(
          (l) => l.name == row['level'],
          orElse: () => ActivityLevel.info,
        ),
        message: row['message'] as String? ?? '',
        createdAt: DateTime.fromMillisecondsSinceEpoch(row['created_at'] as int),
        gameId: row['game_id'] as String?,
      );
}
