enum HistoryAction { install, update, uninstall, enable, disable, rollback, restore, manualInstall, profileApply }

extension HistoryActionX on HistoryAction {
  String get label => switch (this) {
        HistoryAction.install => 'Installed',
        HistoryAction.update => 'Updated',
        HistoryAction.uninstall => 'Uninstalled',
        HistoryAction.enable => 'Enabled',
        HistoryAction.disable => 'Disabled',
        HistoryAction.rollback => 'Rolled back',
        HistoryAction.restore => 'Restored backup',
        HistoryAction.manualInstall => 'Manual install',
        HistoryAction.profileApply => 'Applied profile',
      };
}

class HistoryEntry {
  const HistoryEntry({
    required this.id,
    required this.gameId,
    required this.action,
    required this.status,
    required this.message,
    required this.createdAt,
    this.modId,
    this.packageFullName,
    this.version,
  });

  final String id;
  final String gameId;
  final String? modId;
  final HistoryAction action;
  final String? packageFullName;
  final String? version;
  final String status; // success | failed | rolled_back | info
  final String message;
  final DateTime createdAt;

  bool get isFailure => status == 'failed';

  Map<String, Object?> toDatabase() => {
        'id': id,
        'game_id': gameId,
        'mod_id': modId,
        'action': action.name,
        'package_full_name': packageFullName,
        'version': version,
        'status': status,
        'message': message,
        'created_at': createdAt.millisecondsSinceEpoch,
      };

  factory HistoryEntry.fromDatabase(Map<String, Object?> row) => HistoryEntry(
        id: row['id'] as String,
        gameId: row['game_id'] as String,
        modId: row['mod_id'] as String?,
        action: HistoryAction.values.firstWhere(
          (a) => a.name == row['action'],
          orElse: () => HistoryAction.install,
        ),
        packageFullName: row['package_full_name'] as String?,
        version: row['version'] as String?,
        status: row['status'] as String? ?? 'info',
        message: row['message'] as String? ?? '',
        createdAt: DateTime.fromMillisecondsSinceEpoch(row['created_at'] as int),
      );
}
