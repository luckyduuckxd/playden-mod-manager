import 'package:flutter/foundation.dart';

import '../core/app_exception.dart';
import '../data/app_database.dart';
import '../models/game.dart';
import '../models/profile.dart';
import '../services/logger.dart';
import '../services/profile_service.dart';

class ProfilesController extends ChangeNotifier {
  ProfilesController({required this.service, required this.database, required this.logger});

  final ProfileService service;
  final AppDatabase database;
  final AppLogger logger;

  List<Profile> _profiles = [];
  bool _loading = false;
  String? _error;
  bool _applying = false;
  String? _applyStatus;

  List<Profile> get profiles => List.unmodifiable(_profiles);
  bool get loading => _loading;
  String? get error => _error;
  bool get applying => _applying;
  String? get applyStatus => _applyStatus;

  Future<void> load() async {
    _loading = true;
    notifyListeners();
    try {
      _profiles = await service.listProfiles();
      _error = null;
    } catch (e) {
      _error = 'Could not load profiles: ${logger.scrub('$e')}';
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  List<Profile> forGame(String gameId) => _profiles.where((p) => p.gameId == gameId).toList();

  Future<Profile?> createFromCurrent({required Game game, required String name, String description = ''}) async {
    try {
      final profile = await service.createProfile(game: game, name: name, description: description);
      await load();
      return profile;
    } catch (e) {
      _error = e is AppException ? e.message : logger.scrub('$e');
      notifyListeners();
      return null;
    }
  }

  Future<Profile?> snapshot(Profile profile) async {
    try {
      final updated = await service.snapshotProfile(profile);
      await load();
      return updated;
    } catch (e) {
      _error = e is AppException ? e.message : logger.scrub('$e');
      notifyListeners();
      return null;
    }
  }

  Future<bool> rename(Profile profile, {String? name, String? description}) async {
    try {
      await service.updateProfile(profile, name: name, description: description);
      await load();
      return true;
    } catch (e) {
      _error = e is AppException ? e.message : logger.scrub('$e');
      notifyListeners();
      return false;
    }
  }

  Future<bool> delete(Profile profile) async {
    try {
      await service.deleteProfile(profile.id);
      await load();
      return true;
    } catch (e) {
      _error = e is AppException ? e.message : logger.scrub('$e');
      notifyListeners();
      return false;
    }
  }

  Future<Profile?> importFromJson(String json) async {
    try {
      final parsed = service.importProfile(json);
      final saved = await service.saveImportedProfile(parsed);
      await load();
      return saved;
    } catch (e) {
      _error = e is AppException ? e.message : logger.scrub('$e');
      notifyListeners();
      return null;
    }
  }

  Future<ProfileApplyResult?> apply(Profile profile, {void Function(String message)? onProgress}) async {
    if (_applying) return null;
    _applying = true;
    _error = null;
    _applyStatus = 'Preparing…';
    notifyListeners();
    try {
      final result = await service.applyProfile(profile, onProgress: (message) {
        _applyStatus = message;
        onProgress?.call(message);
        notifyListeners();
      });
      _applyStatus = 'Profile applied.';
      await load();
      return result;
    } catch (e) {
      _error = e is AppException ? e.message : logger.scrub('$e');
      _applyStatus = null;
      return null;
    } finally {
      _applying = false;
      notifyListeners();
    }
  }
}
