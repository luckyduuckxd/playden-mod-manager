import 'package:flutter/foundation.dart';

import '../data/app_database.dart';
import '../models/activity.dart';
import '../models/backup.dart';
import '../models/history.dart';
import '../services/logger.dart';

/// Loads dashboard activity, history and backup lists from the database.
class ActivityController extends ChangeNotifier {
  ActivityController({required this.database, required this.logger});

  final AppDatabase database;
  final AppLogger logger;

  List<ActivityEntry> _activity = [];
  List<HistoryEntry> _history = [];
  List<BackupRecord> _backups = [];
  bool _loading = false;
  String? _error;

  List<ActivityEntry> get activity => List.unmodifiable(_activity);
  List<HistoryEntry> get history => List.unmodifiable(_history);
  List<BackupRecord> get backups => List.unmodifiable(_backups);
  bool get loading => _loading;
  String? get error => _error;

  Future<void> refresh({String? gameId}) async {
    _loading = true;
    notifyListeners();
    try {
      final results = await Future.wait([
        database.loadActivity(limit: 40),
        database.loadHistory(gameId: gameId, limit: 300),
        database.loadBackups(gameId: gameId),
      ]);
      _activity = results[0] as List<ActivityEntry>;
      _history = results[1] as List<HistoryEntry>;
      _backups = results[2] as List<BackupRecord>;
      _error = null;
    } catch (e) {
      _error = 'Could not load activity: ${logger.scrub('$e')}';
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  List<HistoryEntry> historyFor(String gameId) => _history.where((h) => h.gameId == gameId).toList();
  List<BackupRecord> backupsFor(String gameId) => _backups.where((b) => b.gameId == gameId).toList();
}
