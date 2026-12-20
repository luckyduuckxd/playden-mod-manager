import 'package:flutter/foundation.dart';
import 'package:pub_semver/pub_semver.dart';

import '../data/app_database.dart';
import '../models/backup.dart';
import '../models/installed_mod.dart';
import '../services/logger.dart';
import '../services/thunderstore_service.dart';

/// Installed mods, their file records, backups and update checks.
class LibraryController extends ChangeNotifier {
  LibraryController({required this.database, required this.thunderstore, required this.logger});

  final AppDatabase database;
  final ThunderstoreService thunderstore;
  final AppLogger logger;

  List<InstalledMod> _mods = [];
  List<BackupRecord> _backups = [];
  final Map<String, List<ModFileRecord>> _filesByMod = {};
  final Map<String, String> _latestVersions = {};
  final Map<String, String> _updateErrors = {};
  bool _loading = false;
  bool _checkingUpdates = false;
  String? _error;

  List<InstalledMod> get mods => List.unmodifiable(_mods);
  List<BackupRecord> get backups => List.unmodifiable(_backups);
  bool get loading => _loading;
  bool get checkingUpdates => _checkingUpdates;
  String? get error => _error;

  List<InstalledMod> forGame(String gameId) => _mods.where((m) => m.gameId == gameId).toList();
  List<BackupRecord> backupsFor(String gameId) => _backups.where((b) => b.gameId == gameId).toList();
  List<ModFileRecord> filesFor(String modId) => _filesByMod[modId] ?? const [];

  InstalledMod? findMod(String gameId, String namespace, String name) {
    final key = '$namespace-$name'.toLowerCase();
    for (final m in _mods) {
      if (m.gameId == gameId && m.fullName.toLowerCase() == key) return m;
    }
    return null;
  }

  ModFileRecord? fileByRemotePath(String remotePath) {
    for (final list in _filesByMod.values) {
      for (final f in list) {
        if (f.remotePath == remotePath) return f;
      }
    }
    return null;
  }

  String? latestVersionFor(InstalledMod mod) => _latestVersions[mod.id];
  bool hasUpdate(InstalledMod mod) {
    final latest = _latestVersions[mod.id];
    if (latest == null || latest == mod.version) return false;
    try {
      return Version.parse(latest) > Version.parse(mod.version);
    } catch (_) {
      return latest != mod.version;
    }
  }

  String? updateErrorFor(InstalledMod mod) => _updateErrors[mod.id];

  Future<void> refresh() async {
    _loading = true;
    notifyListeners();
    try {
      final results = await Future.wait([
        database.loadInstalledMods(),
        database.loadBackups(),
        database.loadModFiles(),
      ]);
      _mods = results[0] as List<InstalledMod>;
      _backups = results[1] as List<BackupRecord>;
      final files = results[2] as List<ModFileRecord>;
      _filesByMod.clear();
      for (final f in files) {
        _filesByMod.putIfAbsent(f.modId, () => []).add(f);
      }
      _error = null;
    } catch (e) {
      _error = 'Could not load installed mods: ${logger.scrub('$e')}';
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  Future<void> checkForUpdates({String? gameId}) async {
    if (_checkingUpdates) return;
    _checkingUpdates = true;
    notifyListeners();
    try {
      final targets = _mods.where((m) => m.source == ModSource.thunderstore && (gameId == null || m.gameId == gameId)).toList();
      await Future.wait(targets.map((m) async {
        _updateErrors.remove(m.id);
        try {
          final detail = await thunderstore.getPackage(m.namespace, m.name, forceRefresh: true);
          _latestVersions[m.id] = detail.latest.version;
        } catch (e) {
          _updateErrors[m.id] = logger.scrub('$e');
        }
      }));
    } finally {
      _checkingUpdates = false;
      notifyListeners();
    }
  }

  Future<void> forgetUpdateCheck() async {
    _latestVersions.clear();
    _updateErrors.clear();
    notifyListeners();
  }
}
