import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:playden_mod_manager/core/app_exception.dart';
import 'package:playden_mod_manager/models/archive_models.dart';
import 'package:playden_mod_manager/models/game.dart';
import 'package:playden_mod_manager/models/history.dart';
import 'package:playden_mod_manager/models/install_plan.dart';
import 'package:playden_mod_manager/models/installed_mod.dart';
import 'package:playden_mod_manager/services/archive_service.dart';
import 'package:playden_mod_manager/services/game_detector.dart';
import 'package:playden_mod_manager/services/install_planner.dart';
import 'package:playden_mod_manager/services/installer_service.dart';

import 'support/test_support.dart';

class _Fixture {
  _Fixture(this.env, this.fs, this.zipPath, this.extractDir, this.archive);
  final TestEnv env;
  final FakeRemoteFs fs;
  final String zipPath;
  final String extractDir;
  final ExtractedArchive archive;
}

void main() {
  late TestEnv env;
  late FakeRemoteFs fs;
  late ArchiveService archiveService;
  late GameDetector detector;
  late InstallPlanner planner;
  late InstallerService installer;
  late String workDir;
  final zips = ZipBuilder();
  var counter = 0;

  const game = Game(
    appId: '3241660',
    name: 'Test Game',
    remotePath: '/data/playden-games/3241660',
    engine: GameEngine.unityMono,
    loaders: [ModLoaderType.bepInExMono],
  );

  setUp(() async {
    env = await TestEnv.create();
    fs = FakeRemoteFs(Directory(p.join(env.tempDir.path, 'remote')));
    await fs.rootDir.create(recursive: true);
    workDir = p.join(env.tempDir.path, 'work');
    await Directory(workDir).create();
    archiveService = ArchiveService(env.logger);
    detector = GameDetector(env.logger);
    planner = InstallPlanner(fs: fs, database: env.database, detector: detector, logger: env.logger);
    installer = InstallerService(fs: fs, database: env.database, logger: env.logger, paths: env.paths);
    await env.database.saveGame(game);
  });

  tearDown(() async {
    await env.dispose();
  });

  Future<_Fixture> stagePackage(String name, String version, Map<String, Object> entries, {ModSource source = ModSource.thunderstore}) async {
    counter++;
    final zipPath = p.join(workDir, 'pkg_$counter.zip');
    await zips.write(zipPath, entries);
    final outDir = p.join(workDir, 'extract_$counter');
    final archive = await archiveService.extract(zipPath, outDir);
    return _Fixture(env, fs, zipPath, outDir, archive);
  }

  PlanPackageInput inputOf(_Fixture f, String ns, String name, String version, {bool dep = false, String? requestedBy, ModSource source = ModSource.thunderstore}) {
    return PlanPackageInput(
      source: source,
      namespace: ns,
      name: name,
      version: version,
      archivePath: f.zipPath,
      archive: f.archive,
      isDependency: dep,
      requestedBy: requestedBy,
    );
  }

  test('installs a BepInEx mod, enables/disables and uninstalls cleanly', () async {
    final f = await stagePackage('mymod', '1.0.0', {
      'MyMod-1.0.0/manifest.json': jsonEncode({'name': 'MyMod', 'version_number': '1.0.0'}),
      'MyMod-1.0.0/MyMod.dll': 'dll-bytes',
      'MyMod-1.0.0/README.md': 'readme',
    });
    final plan = await planner.plan(game: game, packages: [inputOf(f, 'Author', 'MyMod', '1.0.0')]);

    expect(plan.files, hasLength(1));
    final pf = plan.files.single;
    expect(pf.remotePath, '/data/playden-games/3241660/BepInEx/plugins/MyMod/MyMod.dll');
    expect(pf.action, PlannedFileAction.create);
    expect(pf.proposedMode, 0x1a4);
    expect(pf.backupMode, PlannedBackupMode.none);
    expect(plan.warnings.any((w) => w.contains('PS5/PlayDen compatibility')), isTrue);
    expect(plan.packages.single.loader, ModLoaderType.bepInExMono);

    final result = await installer.execute(plan);
    expect(result.mods, hasLength(1));
    expect(await fs.readRemoteString(pf.remotePath), 'dll-bytes');
    expect(await fs.modeOf(pf.remotePath), 0x1a4);

    final mods = await env.database.loadInstalledMods(gameId: game.id);
    expect(mods.single.enabled, isTrue);
    expect(mods.single.version, '1.0.0');
    final files = await env.database.loadModFiles(modId: mods.single.id);
    expect(files.single.remotePath, pf.remotePath);
    expect(File(p.joinAll([mods.single.storeDir, ...files.single.storePath.split('/')])).existsSync(), isTrue);

    // Disable removes the mod-created file.
    await installer.disableMod(mods.single.id);
    expect(await fs.stat(pf.remotePath), isNull);
    expect((await env.database.installedModById(mods.single.id))!.enabled, isFalse);

    // Enable restores it with the same content and mode.
    await installer.enableMod(mods.single.id);
    expect(await fs.readRemoteString(pf.remotePath), 'dll-bytes');
    expect(await fs.modeOf(pf.remotePath), 0x1a4);
    expect((await env.database.installedModById(mods.single.id))!.enabled, isTrue);

    // Uninstall removes the file and the record.
    await installer.uninstallMod(mods.single.id);
    expect(await fs.stat(pf.remotePath), isNull);
    expect(await env.database.loadInstalledMods(gameId: game.id), isEmpty);
    final history = await env.database.loadHistory(gameId: game.id);
    expect(history.map((h) => h.action), containsAll([HistoryAction.install, HistoryAction.disable, HistoryAction.enable, HistoryAction.uninstall]));
  });

  test('backs up an original file before overwriting, and restores it on disable and uninstall', () async {
    const target = '/data/playden-games/3241660/BepInEx/plugins/Shared.dll';
    await fs.seedFile(target, utf8.encode('ORIGINAL'), mode: 0x1a4);

    final f = await stagePackage('patch', '1.0.0', {
      'plugins/Shared.dll': 'MODDED',
    });
    final plan = await planner.plan(game: game, packages: [inputOf(f, 'Author', 'Patch', '1.0.0')]);
    final pf = plan.files.single;
    expect(pf.remotePath, target);
    expect(pf.action, PlannedFileAction.replace);
    expect(pf.backupMode, PlannedBackupMode.newBackup);
    expect(plan.backupCount, 1);

    final result = await installer.execute(plan);
    expect(await fs.readRemoteString(target), 'MODDED');
    final mod = result.mods.single;
    final backups = await env.database.loadBackups(gameId: game.id);
    expect(backups, hasLength(1));
    expect(await File(backups.single.localPath).readAsString(), 'ORIGINAL');
    final rec = (await env.database.loadModFiles(modId: mod.id)).single;
    expect(rec.backupId, backups.single.id);

    // Disable restores the original.
    await installer.disableMod(mod.id);
    expect(await fs.readRemoteString(target), 'ORIGINAL');
    // Enable re-applies the mod and reuses the original backup.
    await installer.enableMod(mod.id);
    expect(await fs.readRemoteString(target), 'MODDED');
    expect(await env.database.loadBackups(gameId: game.id), hasLength(1));

    // Uninstall with restore restores original and consumes the backup.
    await installer.uninstallMod(mod.id);
    expect(await fs.readRemoteString(target), 'ORIGINAL');
    expect(await env.database.loadBackups(gameId: game.id), isEmpty);
    expect(File(backups.single.localPath).existsSync(), isFalse);
  });

  test('uninstall without restoring keeps replaced files and leaves backups available', () async {
    const target = '/data/playden-games/3241660/BepInEx/plugins/Shared.dll';
    await fs.seedFile(target, utf8.encode('ORIGINAL'));
    final f = await stagePackage('patch', '1.0.0', {'plugins/Shared.dll': 'MODDED'});
    final plan = await planner.plan(game: game, packages: [inputOf(f, 'Author', 'Patch', '1.0.0')]);
    final result = await installer.execute(plan);
    await installer.uninstallMod(result.mods.single.id, restoreOriginals: false);
    expect(await fs.readRemoteString(target), 'MODDED');
    expect(await env.database.loadInstalledMods(gameId: game.id), isEmpty);
    final backups = await env.database.loadBackups(gameId: game.id);
    expect(backups, hasLength(1));

    // The backup can now be restored manually.
    await installer.restoreBackup(backups.single.id);
    expect(await fs.readRemoteString(target), 'ORIGINAL');
    expect(await env.database.loadBackups(gameId: game.id), isEmpty);
  });

  test('updates a mod in place: reuses original backup, removes obsolete files, restores originals for them', () async {
    const replaced = '/data/playden-games/3241660/BepInEx/plugins/Shared.dll';
    const obsolete = '/data/playden-games/3241660/BepInEx/plugins/old.dll';
    await fs.seedFile(replaced, utf8.encode('ORIGINAL-SHARED'));
    await fs.seedFile(obsolete, utf8.encode('ORIGINAL-OLD'));
    const createTarget = '/data/playden-games/3241660/BepInEx/plugins/MyMod/new.dll';

    final v1 = {
      'manifest.json': jsonEncode({'name': 'MyMod', 'version_number': '1.0.0'}),
      'plugins/Shared.dll': 'v1-shared',
      'plugins/old.dll': 'v1-old',
      'plugins/MyMod/new.dll': 'v1-new',
    };
    final p1 = await stagePackage('mymod1', '1.0.0', v1);
    final plan1 = await planner.plan(game: game, packages: [inputOf(p1, 'Author', 'MyMod', '1.0.0')]);
    expect(plan1.files.map((f) => f.backupMode).toSet(), containsAll([PlannedBackupMode.newBackup, PlannedBackupMode.none]));
    final r1 = await installer.execute(plan1);
    final modId = r1.mods.single.id;
    final backupsAfterV1 = await env.database.loadBackups(gameId: game.id);
    expect(backupsAfterV1, hasLength(2));
    expect(await fs.readRemoteString(replaced), 'v1-shared');
    expect(await fs.readRemoteString(obsolete), 'v1-old');

    final p2 = await stagePackage('mymod2', '2.0.0', {
      'manifest.json': jsonEncode({'name': 'MyMod', 'version_number': '2.0.0'}),
      'plugins/Shared.dll': 'v2-shared',
      'plugins/MyMod/new.dll': 'v2-new',
    });
    final plan2 = await planner.plan(game: game, packages: [inputOf(p2, 'Author', 'MyMod', '2.0.0')]);
    expect(plan2.packages.single.isUpdate, isTrue);
    expect(plan2.packages.single.replacesModId, modId);
    final shared = plan2.files.firstWhere((f) => f.remotePath == replaced);
    expect(shared.backupMode, PlannedBackupMode.reuseOriginalBackup);
    final newFile = plan2.files.firstWhere((f) => f.remotePath == createTarget);
    expect(newFile.backupMode, PlannedBackupMode.overwriteModCreated);
    final obs = plan2.obsoleteFiles.single;
    expect(obs.remotePath, obsolete);
    expect(obs.backupId, isNotNull);

    final r2 = await installer.execute(plan2);
    expect(r2.mods.single.id, modId);
    expect(r2.mods.single.version, '2.0.0');
    expect(await fs.readRemoteString(replaced), 'v2-shared');
    expect(await fs.readRemoteString(createTarget), 'v2-new');
    // Obsolete file: original restored and its backup consumed.
    expect(await fs.readRemoteString(obsolete), 'ORIGINAL-OLD');
    final backupsAfterV2 = await env.database.loadBackups(gameId: game.id);
    expect(backupsAfterV2, hasLength(1));
    expect(backupsAfterV2.single.remotePath, replaced);
    final recs = await env.database.loadModFiles(modId: modId);
    expect(recs, hasLength(2));
    expect(recs.firstWhere((r) => r.remotePath == replacePath()).backupId, backupsAfterV2.single.id);

    // Uninstall restores the original game file for the replaced path.
    await installer.uninstallMod(modId);
    expect(await fs.readRemoteString(replaced), 'ORIGINAL-SHARED');
    expect(await fs.stat(createTarget), isNull, reason: 'mod-created file removed');
  });

  test('rejects file conflicts with a different installed mod', () async {
    final a = await stagePackage('a', '1.0.0', {'plugins/Shared.dll': 'from-a'});
    final b = await stagePackage('b', '1.0.0', {'plugins/Shared.dll': 'from-b'});
    final planA = await planner.plan(game: game, packages: [inputOf(a, 'Author', 'A', '1.0.0')]);
    await installer.execute(planA);
    await expectLater(
      planner.plan(game: game, packages: [inputOf(b, 'Author', 'B', '1.0.0')]),
      throwsA(isA<InstallException>().having((e) => e.message, 'message', contains('File conflict'))),
    );
  });

  test('rejects conflicting files within the same plan transaction', () async {
    final a = await stagePackage('a', '1.0.0', {'plugins/Shared.dll': 'from-a'});
    final b = await stagePackage('b', '1.0.0', {'plugins/Shared.dll': 'from-b'});
    await expectLater(
      planner.plan(game: game, packages: [inputOf(a, 'Author', 'A', '1.0.0'), inputOf(b, 'Author', 'B', '1.0.0')]),
      throwsA(isA<InstallException>().having((e) => e.message, 'message', contains('File conflict'))),
    );
  });

  test('rolls back a failed install: remote files restored and no DB records remain', () async {
    const existing = '/data/playden-games/3241660/BepInEx/plugins/a.dll';
    await fs.seedFile(existing, utf8.encode('ORIGINAL-A'));
    final f = await stagePackage('fail', '1.0.0', {
      'plugins/a.dll': 'NEW-A',
      'plugins/b.dll': 'NEW-B',
    });
    final plan = await planner.plan(game: game, packages: [inputOf(f, 'Author', 'Fail Mod', '1.0.0')]);
    final bPath = '/data/playden-games/3241660/BepInEx/plugins/b.dll';
    fs.failReplacePathContains = 'b.dll';

    await expectLater(
      installer.execute(plan),
      throwsA(isA<InstallException>().having((e) => e.message, 'message', contains('rolled back'))),
    );

    // a.dll was restored from backup, b.dll never landed, backup for the failed attempt is gone.
    expect(await fs.readRemoteString(existing), 'ORIGINAL-A');
    expect(await fs.stat(bPath), isNull);
    expect(await env.database.loadInstalledMods(gameId: game.id), isEmpty);
    expect(await env.database.loadBackups(gameId: game.id), isEmpty);
    expect(await env.database.loadModFiles(gameId: game.id), isEmpty);
    final history = await env.database.loadHistory(gameId: game.id);
    expect(history.single.status, 'failed');
    // No leftover temp files.
    final leftovers = fs.log.where((l) => l.startsWith('upload ') && l.contains('.playden-tmp-')).toList();
    expect(leftovers, isNotEmpty);
    for (final line in leftovers) {
      final remote = line.substring('upload '.length);
      expect(await fs.exists(remote), isFalse, reason: 'temp file $remote should be cleaned up');
    }
  });

  test('plans dependencies before the primary package and maps each with its own loader', () async {
    final dep = await stagePackage('dep', '1.2.0', {'Dep.dll': 'dep'});
    final main = await stagePackage('main', '3.0.0', {'Main.dll': 'main'});
    final plan = await planner.plan(game: game, packages: [
      inputOf(dep, 'Lib', 'Dep', '1.2.0', dep: true, requestedBy: 'Author-Main-3.0.0'),
      inputOf(main, 'Author', 'Main', '3.0.0'),
    ]);
    expect(plan.packages.map((p) => p.fullName), ['Lib-Dep', 'Author-Main']);
    expect(plan.primaryPackage!.fullName, 'Author-Main');
    expect(plan.packages.first.isDependency, isTrue);
    final result = await installer.execute(plan);
    expect(result.mods, hasLength(2));

    // Re-planning the same package now sees the existing install and plans an update.
    final main2 = await stagePackage('main2', '3.1.0', {'Main.dll': 'main2'});
    final plan2 = await planner.plan(game: game, packages: [
      inputOf(dep, 'Lib', 'Dep', '1.2.0', dep: true, requestedBy: 'Author-Main-3.1.0'),
      inputOf(main2, 'Author', 'Main', '3.1.0'),
    ]);
    expect(plan2.packages.every((p) => p.isUpdate), isTrue);
    expect(plan2.files.every((f) => f.backupMode == PlannedBackupMode.overwriteModCreated), isTrue);
  });

  test('marker from archive EOCD validates zip; executable new files get 0755', () async {
    final f = await stagePackage('tool', '1.0.0', {
      'tool.exe': 'MZ',
      'data.txt': 'hi',
    });
    final plan = await planner.plan(
      game: const Game(appId: '3241660', name: 'Test Game', remotePath: '/data/playden-games/3241660'),
      packages: [inputOf(f, '', 'Tool', '1.0.0', source: ModSource.manual)],
    );
    expect(plan.files.map((x) => x.proposedMode).toSet(), {0x1ed, 0x1a4});
    final exe = plan.files.firstWhere((x) => x.remotePath.endsWith('tool.exe'));
    expect(exe.proposedMode, 0x1ed);
    expect(exe.modeReason, contains('0755'));
    expect(plan.warnings.any((w) => w.contains('No mod loader')), isTrue);
  });
}

String replacePath() => '/data/playden-games/3241660/BepInEx/plugins/Shared.dll';
