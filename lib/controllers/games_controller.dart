import 'package:flutter/foundation.dart';

import '../core/app_exception.dart';
import '../data/app_database.dart';
import '../models/game.dart';
import '../services/game_detector.dart';
import '../services/logger.dart';
import '../services/remote_file_system.dart';

class GamesController extends ChangeNotifier {
  GamesController({
    required this.fs,
    required this.database,
    required this.detector,
    required this.logger,
  });

  final RemoteFileSystem fs;
  final AppDatabase database;
  final GameDetector detector;
  final AppLogger logger;

  List<Game> _games = [];
  bool _loading = false;
  bool _scanning = false;
  String? _error;
  String? _scanStatus;

  List<Game> get games => List.unmodifiable(_games);
  bool get loading => _loading;
  bool get scanning => _scanning;
  String? get error => _error;
  String? get scanStatus => _scanStatus;

  Game? byId(String id) {
    for (final g in _games) {
      if (g.id == id) return g;
    }
    return null;
  }

  List<Game> get sortedByName {
    final list = [..._games];
    list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return list;
  }

  void clearError() {
    _error = null;
    notifyListeners();
  }

  Future<void> loadFromDatabase() async {
    _loading = true;
    notifyListeners();
    try {
      _games = await database.loadGames();
      _error = null;
    } catch (e) {
      _error = 'Could not load games: ${logger.scrub('$e')}';
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  Future<void> scan() async {
    if (_scanning) return;
    if (!fs.isConnected) {
      _error = 'Not connected to the PS5. Set up the SFTP/FTP connection first, then scan.';
      notifyListeners();
      return;
    }
    _scanning = true;
    _error = null;
    _scanStatus = 'Looking for /data/playden-games/…';
    notifyListeners();
    try {
      final existing = {for (final g in _games) g.id: g};
      final found = await detector.scan(
        fs,
        existing: existing,
        onProgress: (done, total, current) {
          _scanStatus = 'Inspecting $current ($done of $total)…';
          notifyListeners();
        },
      );
      for (final g in found) {
        await database.saveGame(g);
      }
      // Remove games whose folders vanished from the PS5, unless a manual entry still exists?
      final foundIds = found.map((g) => g.id).toSet();
      final removed = _games.where((g) => !foundIds.contains(g.id) && !g.engineManual && !g.loaderManual).toList();
      for (final g in removed) {
        await database.deleteGame(g.id);
      }
      _games = found;
      _scanStatus = found.isEmpty
          ? 'No games found in /data/playden-games/.'
          : 'Found ${found.length} game${found.length == 1 ? '' : 's'}.';
      logger.info('games', _scanStatus!);
    } catch (e) {
      _error = e is AppException ? e.message : logger.scrub('$e');
      _scanStatus = null;
    } finally {
      _scanning = false;
      notifyListeners();
    }
  }

  Future<void> saveGame(Game game) async {
    await database.saveGame(game);
    final index = _games.indexWhere((g) => g.id == game.id);
    if (index >= 0) {
      _games[index] = game;
    } else {
      _games.add(game);
    }
    notifyListeners();
  }

  Future<void> updateGame(
    String id, {
    String? name,
    GameEngine? engine,
    List<ModLoaderType>? loaders,
    String? communityId,
    bool clearCommunity = false,
  }) async {
    final current = byId(id);
    if (current == null) return;
    final updated = current.copyWith(
      name: name?.trim().isNotEmpty == true ? name!.trim() : current.name,
      engine: engine ?? current.engine,
      engineManual: engine != null ? true : current.engineManual,
      loaders: loaders ?? current.loaders,
      loaderManual: loaders != null ? true : current.loaderManual,
      communityId: communityId,
      clearCommunity: clearCommunity,
    );
    await saveGame(updated);
    logger.info('games', 'Updated metadata for ${updated.name} (${updated.appId}).');
  }

  Future<void> removeGame(String id) async {
    await database.deleteGame(id);
    _games.removeWhere((g) => g.id == id);
    notifyListeners();
  }
}
