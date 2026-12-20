import 'dart:convert';

import '../core/app_exception.dart';
import '../data/app_database.dart';
import '../models/game.dart';
import '../models/installed_mod.dart';
import '../models/mod_package.dart';
import '../models/profile.dart';
import 'installer_service.dart';
import 'logger.dart';
import 'package_install_service.dart';
import 'thunderstore_service.dart';

class ProfileApplyResult {
  const ProfileApplyResult({
    required this.installed,
    required this.updated,
    required this.removed,
    required this.enabled,
    required this.disabled,
    required this.warnings,
  });

  final int installed;
  final int updated;
  final int removed;
  final int enabled;
  final int disabled;
  final List<String> warnings;

  bool get changedAnything => installed + updated + removed + enabled + disabled > 0;
}

/// Profile CRUD, JSON import/export and applying a profile to a game.
class ProfileService {
  ProfileService({
    required this.database,
    required this.logger,
    required this.installer,
    required this.packageInstall,
    required this.thunderstore,
  });

  final AppDatabase database;
  final AppLogger logger;
  final InstallerService installer;
  final PackageInstallService packageInstall;
  final ThunderstoreService thunderstore;

  String _newId() => 'prof_${DateTime.now().microsecondsSinceEpoch}';

  Future<List<Profile>> listProfiles({String? gameId}) => database.loadProfiles(gameId: gameId);

  Future<Profile> createProfile({
    required Game game,
    required String name,
    String description = '',
    bool captureInstalled = true,
  }) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) throw InstallException('Profile name is required.');
    final entries = <ProfileEntry>[];
    if (captureInstalled) {
      final mods = await database.loadInstalledMods(gameId: game.id);
      for (final m in mods) {
        entries.add(ProfileEntry.fromInstalled(m));
      }
    }
    final now = DateTime.now();
    final profile = Profile(
      id: _newId(),
      name: trimmed,
      gameId: game.id,
      description: description.trim(),
      entries: entries,
      createdAt: now,
      updatedAt: now,
    );
    await database.saveProfile(profile);
    logger.info('profiles', 'Created profile "$trimmed" for ${game.name} with ${entries.length} mod(s).');
    return profile;
  }

  Future<Profile> updateProfile(Profile profile, {String? name, String? description}) async {
    final updated = profile.copyWith(
      name: name?.trim().isNotEmpty == true ? name!.trim() : profile.name,
      description: description?.trim(),
      updatedAt: DateTime.now(),
    );
    await database.saveProfile(updated);
    return updated;
  }

  Future<Profile> snapshotProfile(Profile profile) async {
    final mods = await database.loadInstalledMods(gameId: profile.gameId);
    final updated = profile.copyWith(
      entries: [for (final m in mods) ProfileEntry.fromInstalled(m)],
      updatedAt: DateTime.now(),
    );
    await database.saveProfile(updated);
    return updated;
  }

  Future<void> deleteProfile(String id) async {
    await database.deleteProfile(id);
  }

  String exportProfile(Profile profile) {
    const encoder = JsonEncoder.withIndent('  ');
    return encoder.convert(profile.toJson());
  }

  /// Parses an exported profile. Returns the profile with a fresh local id so
  /// imports never overwrite an existing profile.
  Profile importProfile(String jsonText) {
    final dynamic decoded;
    try {
      decoded = jsonDecode(jsonText);
    } on FormatException catch (e) {
      throw InstallException('The selected file is not valid JSON: ${e.message}');
    }
    if (decoded is! Map) {
      throw InstallException('The selected file is not a profile export.');
    }
    final Profile parsed;
    try {
      parsed = Profile.fromJson(Map<String, dynamic>.from(decoded));
    } on FormatException catch (e) {
      throw InstallException(e.message);
    }
    final now = DateTime.now();
    return Profile(
      id: _newId(),
      name: parsed.name,
      gameId: parsed.gameId,
      description: parsed.description,
      entries: parsed.entries,
      createdAt: now,
      updatedAt: now,
    );
  }

  Future<Profile> saveImportedProfile(Profile profile) async {
    await database.saveProfile(profile);
    logger.info('profiles', 'Imported profile "${profile.name}" for game ${profile.gameId}.');
    return profile;
  }

  /// Applies [profile] to its game: removes mods that are not in the profile,
  /// downloads/installs missing or different versions, then matches enabled states.
  ///
  /// [onProgress] receives a human-readable status line.
  Future<ProfileApplyResult> applyProfile(
    Profile profile, {
    void Function(String message)? onProgress,
  }) async {
    final games = await database.loadGames();
    Game? game;
    for (final g in games) {
      if (g.id == profile.gameId) game = g;
    }
    if (game == null) {
      throw InstallException('The game for this profile (${profile.gameId}) is not in My Games. Scan your PS5 first.');
    }
    if (!installer.fs.isConnected) {
      throw InstallException('Not connected to the PS5. Connect over SFTP or FTP before applying a profile.');
    }

    final warnings = <String>[];
    int installed = 0, updated = 0, removed = 0, enabled = 0, disabled = 0;

    final current = await database.loadInstalledMods(gameId: game.id);
    final currentByKey = <String, InstalledMod>{};
    for (final m in current) {
      currentByKey['${m.namespace}-${m.name}'.toLowerCase()] = m;
    }
    final targetByKey = <String, ProfileEntry>{};
    for (final e in profile.entries) {
      targetByKey[e.fullName.toLowerCase()] = e;
    }

    // 1) Remove mods not in the profile, or installed at another version.
    for (final mod in current) {
      final target = targetByKey[mod.fullName.toLowerCase()];
      if (target == null) {
        onProgress?.call('Removing ${mod.fullName} ${mod.version}…');
        try {
          await installer.uninstallMod(mod.id);
          removed++;
        } catch (e) {
          warnings.add('Could not remove ${mod.fullName}: ${_msg(e)}');
        }
      } else if (target.version != mod.version) {
        onProgress?.call('Removing ${mod.fullName} ${mod.version} to install ${target.version}…');
        try {
          await installer.uninstallMod(mod.id);
          removed++;
        } catch (e) {
          warnings.add('Could not remove ${mod.fullName} ${mod.version}: ${_msg(e)}');
        }
      }
    }

    // Reload after removals.
    final afterRemovals = await database.loadInstalledMods(gameId: game.id);
    final present = <String, InstalledMod>{
      for (final m in afterRemovals) '${m.namespace}-${m.name}'.toLowerCase(): m,
    };

    // 2) Install missing entries (including manual entries can't be auto-fetched).
    for (final entry in profile.entries) {
      final key = entry.fullName.toLowerCase();
      if (present.containsKey(key)) continue;
      if (entry.source == ModSource.manual) {
        warnings.add('${entry.fullName} was installed manually and cannot be downloaded automatically. Install its archive manually.');
        continue;
      }
      onProgress?.call('Installing ${entry.fullName} ${entry.version}…');
      try {
        final plan = await packageInstall.planRemotePackage(
          game: game,
          ref: PackageRef(namespace: entry.namespace, name: entry.name, version: entry.version),
        );
        try {
          await installer.execute(plan);
        } finally {
          await packageInstall.cleanupPlanStaging(plan);
        }
        installed++;
        final wasUpdate = plan.packages.any((p) => p.isUpdate && p.fullName.toLowerCase() == key);
        if (wasUpdate) {
          installed--;
          updated++;
        }
      } catch (e) {
        warnings.add('Could not install ${entry.fullName} ${entry.version}: ${_msg(e)}');
      }
    }

    // 3) Match enabled/disabled states.
    final finalMods = await database.loadInstalledMods(gameId: game.id);
    for (final mod in finalMods) {
      final target = targetByKey[mod.fullName.toLowerCase()];
      if (target == null) continue;
      if (target.enabled && !mod.enabled) {
        onProgress?.call('Enabling ${mod.fullName}…');
        try {
          await installer.enableMod(mod.id);
          enabled++;
        } catch (e) {
          warnings.add('Could not enable ${mod.fullName}: ${_msg(e)}');
        }
      } else if (!target.enabled && mod.enabled) {
        onProgress?.call('Disabling ${mod.fullName}…');
        try {
          await installer.disableMod(mod.id);
          disabled++;
        } catch (e) {
          warnings.add('Could not disable ${mod.fullName}: ${_msg(e)}');
        }
      }
    }

    logger.info(
      'profiles',
      'Applied profile "${profile.name}" to ${game.name}: $installed installed, $updated updated, $removed removed, '
      '$enabled enabled, $disabled disabled, ${warnings.length} warning(s).',
    );
    return ProfileApplyResult(
      installed: installed,
      updated: updated,
      removed: removed,
      enabled: enabled,
      disabled: disabled,
      warnings: warnings,
    );
  }

  String _msg(Object e) => e is AppException ? e.message : logger.scrub('$e');
}
