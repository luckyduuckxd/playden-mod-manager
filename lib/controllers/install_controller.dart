import 'package:flutter/foundation.dart';

import '../core/app_exception.dart';
import '../data/app_database.dart';
import '../models/backup.dart';
import '../models/game.dart';
import '../models/install_plan.dart';
import '../models/installed_mod.dart';
import '../models/mod_package.dart';
import '../services/installer_service.dart';
import '../services/logger.dart';
import '../services/package_install_service.dart';
import '../services/thunderstore_service.dart';

/// Drives plan building (download → extract → inspect) and plan execution.
class InstallController extends ChangeNotifier {
  InstallController({
    required this.packageInstall,
    required this.installer,
    required this.thunderstore,
    required this.database,
    required this.logger,
    this.onChanged,
  });

  final PackageInstallService packageInstall;
  final InstallerService installer;
  final ThunderstoreService thunderstore;
  final AppDatabase database;
  final AppLogger logger;

  /// Called after remote/local state changed so other controllers can refresh.
  Future<void> Function()? onChanged;

  InstallPlan? _plan;
  bool _building = false;
  String _buildPhase = '';
  String _buildMessage = '';
  bool _executing = false;
  InstallProgress? _progress;
  String? _error;
  String? _actionMessage;

  InstallPlan? get plan => _plan;
  bool get building => _building;
  String get buildPhase => _buildPhase;
  String get buildMessage => _buildMessage;
  bool get executing => _executing;
  bool get busy => _building || _executing;
  InstallProgress? get progress => _progress;
  String? get error => _error;
  String? get actionMessage => _actionMessage;

  void clearError() {
    _error = null;
    notifyListeners();
  }

  void clearActionMessage() {
    _actionMessage = null;
  }

  void _fail(String message) {
    _error = message;
    logger.warning('install', message);
    notifyListeners();
  }

  Future<void> discardPlan() async {
    final plan = _plan;
    _plan = null;
    _error = null;
    notifyListeners();
    if (plan != null) await packageInstall.cleanupPlanStaging(plan);
  }

  Future<InstallPlan?> buildRemotePlan({
    required Game game,
    required String namespace,
    required String name,
    required String version,
    ModLoaderType? loaderOverride,
    String? manualSubdir,
  }) async {
    if (busy) return null;
    _building = true;
    _error = null;
    _plan = null;
    _buildPhase = 'resolving';
    _buildMessage = 'Resolving dependencies for $namespace-$name…';
    notifyListeners();
    try {
      final plan = await packageInstall.planRemotePackage(
        game: game,
        ref: PackageRef(namespace: namespace, name: name, version: version),
        loaderOverride: loaderOverride,
        manualSubdir: manualSubdir,
        onProgress: (phase, message) {
          _buildPhase = phase;
          _buildMessage = message;
          notifyListeners();
        },
      );
      _plan = plan;
      return plan;
    } catch (e) {
      _error = e is AppException ? e.message : logger.scrub('$e');
      if (e is! AppException) logger.error('install', 'Plan generation failed', e, StackTrace.current);
      return null;
    } finally {
      _building = false;
      notifyListeners();
    }
  }

  Future<InstallPlan?> buildManualPlan({
    required Game game,
    required String archivePath,
    String? packageName,
    ModLoaderType? loaderOverride,
    String? manualSubdir,
  }) async {
    if (busy) return null;
    _building = true;
    _error = null;
    _plan = null;
    _buildPhase = 'extract';
    _buildMessage = 'Inspecting archive…';
    notifyListeners();
    try {
      final plan = await packageInstall.planManualArchive(
        game: game,
        archivePath: archivePath,
        packageName: packageName,
        loaderOverride: loaderOverride,
        manualSubdir: manualSubdir,
      );
      _plan = plan;
      return plan;
    } catch (e) {
      _error = e is AppException ? e.message : logger.scrub('$e');
      if (e is! AppException) logger.error('install', 'Manual plan generation failed', e, StackTrace.current);
      return null;
    } finally {
      _building = false;
      notifyListeners();
    }
  }

  /// Plans an update to the latest Thunderstore version of [mod].
  Future<InstallPlan?> buildUpdatePlan(Game game, InstalledMod mod) async {
    if (mod.source != ModSource.thunderstore) {
      _fail('${mod.fullName} was installed manually. To update it, download the new archive and use Manual Install.');
      return null;
    }
    if (busy) return null;
    _building = true;
    _error = null;
    _plan = null;
    _buildPhase = 'resolving';
    _buildMessage = 'Checking the latest version of ${mod.name}…';
    notifyListeners();
    ThunderstoreVersion latest;
    try {
      final detail = await thunderstore.getPackage(mod.namespace, mod.name, forceRefresh: true);
      latest = detail.latest;
    } catch (e) {
      _building = false;
      _fail(e is AppException ? e.message : logger.scrub('$e'));
      return null;
    }
    _building = false;
    if (latest.version == mod.version) {
      _actionMessage = '${mod.fullName} is already at the latest version (${mod.version}).';
      notifyListeners();
      return null;
    }
    return buildRemotePlan(
      game: game,
      namespace: mod.namespace,
      name: mod.name,
      version: latest.version,
    );
  }

  /// Executes the active plan. Returns the result on success, otherwise null
  /// and sets [error].
  Future<InstallResult?> executeActivePlan() async {
    final plan = _plan;
    if (plan == null || busy) return null;
    _executing = true;
    _error = null;
    _progress = const InstallProgress(phase: 'prepare', message: 'Preparing…', fraction: 0);
    notifyListeners();
    try {
      final result = await installer.execute(plan, onProgress: (p) {
        _progress = p;
        notifyListeners();
      });
      _plan = null;
      await packageInstall.cleanupPlanStaging(plan);
      _actionMessage = 'Installed ${plan.packages.length} package${plan.packages.length == 1 ? '' : 's'} for ${plan.game.name}.';
      _executing = false;
      notifyListeners();
      await onChanged?.call();
      return result;
    } catch (e) {
      _error = e is AppException ? e.message : logger.scrub('$e');
      if (e is AppException && e.details != null) {
        _error = '$_error\n${e.details}';
      }
      _executing = false;
      notifyListeners();
      await onChanged?.call();
      return null;
    }
  }

  Future<bool> toggleMod(InstalledMod mod) async {
    if (busy) return false;
    _executing = true;
    _error = null;
    _progress = InstallProgress(phase: mod.enabled ? 'disable' : 'enable', message: '${mod.enabled ? 'Disabling' : 'Enabling'} ${mod.fullName}…', fraction: 0);
    notifyListeners();
    try {
      if (mod.enabled) {
        await installer.disableMod(mod.id, onProgress: (p) => _progress = p);
      } else {
        await installer.enableMod(mod.id, onProgress: (p) => _progress = p);
      }
      _actionMessage = '${mod.fullName} ${mod.enabled ? 'disabled' : 'enabled'}.';
      return true;
    } catch (e) {
      _error = e is AppException ? e.message : logger.scrub('$e');
      return false;
    } finally {
      _executing = false;
      _progress = null;
      notifyListeners();
      await onChanged?.call();
    }
  }

  Future<bool> uninstallMod(InstalledMod mod, {bool restoreOriginals = true}) async {
    if (busy) return false;
    _executing = true;
    _error = null;
    _progress = InstallProgress(phase: 'uninstall', message: 'Uninstalling ${mod.fullName}…', fraction: 0);
    notifyListeners();
    try {
      await installer.uninstallMod(mod.id, restoreOriginals: restoreOriginals, onProgress: (p) => _progress = p);
      _actionMessage = '${mod.fullName} uninstalled.';
      return true;
    } catch (e) {
      _error = e is AppException ? e.message : logger.scrub('$e');
      return false;
    } finally {
      _executing = false;
      _progress = null;
      notifyListeners();
      await onChanged?.call();
    }
  }

  Future<bool> restoreBackup(BackupRecord backup) async {
    if (busy) return false;
    _executing = true;
    _error = null;
    notifyListeners();
    try {
      await installer.restoreBackup(backup.id);
      _actionMessage = 'Original file restored to ${backup.remotePath}.';
      return true;
    } catch (e) {
      _error = e is AppException ? e.message : logger.scrub('$e');
      return false;
    } finally {
      _executing = false;
      notifyListeners();
      await onChanged?.call();
    }
  }

  Future<bool> deleteBackup(BackupRecord backup) async {
    try {
      await installer.deleteBackup(backup.id);
      _actionMessage = 'Backup deleted.';
      return true;
    } catch (e) {
      _error = e is AppException ? e.message : logger.scrub('$e');
      return false;
    } finally {
      notifyListeners();
      await onChanged?.call();
    }
  }
}
