import 'dart:io';

import 'package:path/path.dart' as p;

/// All local storage locations used by the application.
///
/// Everything lives under one application-support directory so backups,
/// cached packages, staged files and logs never leak into unrelated folders.
class AppPaths {
  AppPaths(this.root);

  final String root;

  String get databaseFile => p.join(root, 'playden_mod_manager.db');
  String get downloadsDir => p.join(root, 'downloads');
  String get backupsDir => p.join(root, 'backups');
  String get stagingDir => p.join(root, 'staging');
  String get installedStoreDir => p.join(root, 'installed');
  String get profilesDir => p.join(root, 'profiles');
  String get logsDir => p.join(root, 'logs');
  String get logFile => p.join(logsDir, 'playden_mod_manager.log');

  Future<void> ensureCreated() async {
    for (final dir in [
      root,
      downloadsDir,
      backupsDir,
      stagingDir,
      installedStoreDir,
      profilesDir,
      logsDir,
    ]) {
      await Directory(dir).create(recursive: true);
    }
  }
}
