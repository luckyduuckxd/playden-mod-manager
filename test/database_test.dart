import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:playden_mod_manager/models/activity.dart';
import 'package:playden_mod_manager/models/backup.dart';
import 'package:playden_mod_manager/models/connection_config.dart';
import 'package:playden_mod_manager/models/download_task.dart';
import 'package:playden_mod_manager/models/game.dart';
import 'package:playden_mod_manager/models/history.dart';
import 'package:playden_mod_manager/models/installed_mod.dart';
import 'package:playden_mod_manager/models/log_entry.dart';
import 'package:playden_mod_manager/models/profile.dart';
import 'package:playden_mod_manager/services/logger.dart';
import 'package:playden_mod_manager/services/settings_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AppDatabase round trips', () {
    late TestEnv env;

    setUp(() async {
      env = await TestEnv.create();
    });

    tearDown(() async {
      await env.dispose();
    });

    test('games: saves, loads sorted by name and deletes', () async {
      final a = Game(
        appId: '3241660',
        name: 'Zeta Game',
        remotePath: '/data/playden-games/3241660',
        engine: GameEngine.unityIl2cpp,
        loaders: const [ModLoaderType.bepInExIl2Cpp],
        executablePath: '/data/playden-games/3241660/Game.exe',
        executableSize: 123456,
        communityId: 'test-community',
        engineManual: true,
        loaderManual: true,
        detectionNotes: const ['note one', 'note two'],
        lastScanned: DateTime.fromMillisecondsSinceEpoch(1700000000000),
      );
      final b = const Game(appId: '100', name: 'Alpha Game', remotePath: '/data/playden-games/100');

      await env.database.saveGame(a);
      await env.database.saveGame(b);
      final loaded = await env.database.loadGames();

      expect(loaded.map((g) => g.appId).toList(), ['100', '3241660']);
      final stored = loaded.firstWhere((g) => g.appId == '3241660');
      expect(stored.name, 'Zeta Game');
      expect(stored.engine, GameEngine.unityIl2cpp);
      expect(stored.loaders, [ModLoaderType.bepInExIl2Cpp]);
      expect(stored.executablePath, '/data/playden-games/3241660/Game.exe');
      expect(stored.executableSize, 123456);
      expect(stored.communityId, 'test-community');
      expect(stored.engineManual, isTrue);
      expect(stored.loaderManual, isTrue);
      expect(stored.detectionNotes, ['note one', 'note two']);
      expect(stored.lastScanned, DateTime.fromMillisecondsSinceEpoch(1700000000000));

      await env.database.deleteGame('100');
      expect((await env.database.loadGames()).map((g) => g.appId).toList(), ['3241660']);
    });

    test('backups: insert, query, latest, clear references and delete', () async {
      final older = BackupRecord(
        id: 'b1',
        gameId: 'g1',
        remotePath: '/data/playden-games/g1/file.dll',
        localPath: '/local/b1.bak',
        originalMode: 0x1a4,
        size: 100,
        sha256: 'abc',
        createdAt: DateTime.fromMillisecondsSinceEpoch(1000),
      );
      final newer = BackupRecord(
        id: 'b2',
        gameId: 'g1',
        remotePath: '/data/playden-games/g1/file.dll',
        localPath: '/local/b2.bak',
        originalMode: 0x1ed,
        size: 200,
        sha256: 'def',
        createdAt: DateTime.fromMillisecondsSinceEpoch(2000),
      );
      await env.database.insertBackup(older);
      await env.database.insertBackup(newer);

      final all = await env.database.loadBackups();
      expect(all.map((b) => b.id).toList(), ['b2', 'b1']);
      final forGame = await env.database.loadBackups(gameId: 'g1');
      expect(forGame, hasLength(2));
      expect(await env.database.loadBackups(gameId: 'other'), isEmpty);

      final latest = await env.database.latestBackupFor('g1', '/data/playden-games/g1/file.dll');
      expect(latest?.id, 'b2');
      expect(latest?.originalMode, 0x1ed);

      final byId = await env.database.backupById('b1');
      expect(byId?.sha256, 'abc');
      expect(await env.database.backupById('missing'), isNull);

      // A mod file pointing to the backup loses its reference when cleared.
      final now = DateTime.now();
      final mod = InstalledMod(
        id: 'mod1',
        gameId: 'g1',
        namespace: 'A',
        name: 'B',
        version: '1.0.0',
        source: ModSource.thunderstore,
        loader: ModLoaderType.bepInExMono,
        installRoot: '/data/playden-games/g1/BepInEx',
        storeDir: '/local/store/mod1',
        enabled: true,
        installedAt: now,
        updatedAt: now,
      );
      await env.database.saveInstalledMod(mod);
      await env.database.insertModFile(const ModFileRecord(
        modId: 'mod1',
        remotePath: '/data/playden-games/g1/file.dll',
        storePath: 'file.dll',
        mode: 0x1a4,
        size: 12,
        sha256: 'ff',
        backupId: 'b1',
      ));
      await env.database.clearBackupReferences('b1');
      expect((await env.database.loadModFiles(modId: 'mod1')).single.backupId, isNull);

      await env.database.deleteBackup('b1');
      expect(await env.database.backupById('b1'), isNull);
    });

    test('installed mods and files: insert, update, join filter and cascade delete', () async {
      final now = DateTime.fromMillisecondsSinceEpoch(5000);
      final mod = InstalledMod(
        id: 'mod1',
        gameId: 'g1',
        namespace: 'Author',
        name: 'CoolMod',
        version: '1.2.3',
        source: ModSource.thunderstore,
        loader: ModLoaderType.bepInExMono,
        installRoot: 'BepInEx',
        storeDir: '/tmp/store',
        enabled: true,
        installedAt: now,
        updatedAt: now,
      );
      await env.database.saveInstalledMod(mod);

      expect((await env.database.loadInstalledMods()).single.id, 'mod1');
      expect((await env.database.loadInstalledMods(gameId: 'g1')).single.name, 'CoolMod');
      expect(await env.database.loadInstalledMods(gameId: 'other'), isEmpty);
      final found = await env.database.findInstalledMod('g1', 'Author', 'CoolMod');
      expect(found?.id, 'mod1');
      expect(await env.database.findInstalledMod('g1', 'Author', 'Nope'), isNull);
      expect((await env.database.installedModById('mod1'))?.enabled, isTrue);

      final fileId = await env.database.insertModFile(const ModFileRecord(
        modId: 'mod1',
        remotePath: '/data/playden-games/g1/BepInEx/plugins/CoolMod/CoolMod.dll',
        storePath: 'BepInEx/plugins/CoolMod/CoolMod.dll',
        mode: 0x1a4,
        size: 42,
        sha256: 'hash',
        createdDirs: ['BepInEx', 'BepInEx/plugins'],
      ));
      expect(fileId, greaterThan(0));
      final files = await env.database.loadModFiles(modId: 'mod1');
      expect(files, hasLength(1));
      expect(files.single.createdDirs, ['BepInEx', 'BepInEx/plugins']);
      expect(files.single.storePath, 'BepInEx/plugins/CoolMod/CoolMod.dll');
      expect(await env.database.loadModFiles(gameId: 'g1'), hasLength(1));
      expect((await env.database.modFileByPath(files.single.remotePath))?.modId, 'mod1');

      await env.database.updateModFileMode(fileId, 0x1ed);
      await env.database.updateModFileStorePath(fileId, 'moved.dll');
      expect((await env.database.loadModFiles(modId: 'mod1')).single.mode, 0x1ed);
      expect((await env.database.loadModFiles(modId: 'mod1')).single.storePath, 'moved.dll');

      // Saving the same mod id replaces the record.
      await env.database.saveInstalledMod(mod.copyWith(version: '2.0.0', enabled: false));
      final updated = await env.database.installedModById('mod1');
      expect(updated?.version, '2.0.0');
      expect(updated?.enabled, isFalse);

      await env.database.deleteInstalledMod('mod1');
      expect(await env.database.installedModById('mod1'), isNull);
      expect(await env.database.loadModFiles(modId: 'mod1'), isEmpty);
    });

    test('downloads, history, activity and profiles', () async {
      final now = DateTime.fromMillisecondsSinceEpoch(9000);
      final task = DownloadTask(
        id: 'dl1',
        gameId: 'g1',
        namespace: 'Author',
        name: 'CoolMod',
        version: '1.0.0',
        url: 'https://thunderstore.io/package/download/Author/CoolMod/1.0.0/',
        filePath: '/tmp/dl1.zip',
        status: DownloadStatus.failed,
        createdAt: now,
        updatedAt: now,
        totalBytes: 1000,
        receivedBytes: 400,
        error: 'network error',
      );
      await env.database.saveDownload(task);
      final downloads = await env.database.loadDownloads();
      expect(downloads.single.id, 'dl1');
      expect(downloads.single.status, DownloadStatus.failed);
      expect(downloads.single.totalBytes, 1000);
      expect(downloads.single.receivedBytes, 400);
      expect(downloads.single.error, 'network error');
      await env.database.deleteDownload('dl1');
      expect(await env.database.loadDownloads(), isEmpty);

      await env.database.insertHistory(HistoryEntry(
        id: 'h1',
        gameId: 'g1',
        modId: 'mod1',
        action: HistoryAction.install,
        packageFullName: 'Author-CoolMod',
        version: '1.0.0',
        status: 'success',
        message: 'Installed',
        createdAt: now,
      ));
      await env.database.insertHistory(HistoryEntry(
        id: 'h2',
        gameId: 'g2',
        action: HistoryAction.rollback,
        status: 'rolled_back',
        message: 'Rolled back',
        createdAt: now.add(const Duration(seconds: 5)),
      ));
      final history = await env.database.loadHistory(gameId: 'g1');
      expect(history.single.id, 'h1');
      expect(history.single.action, HistoryAction.install);
      expect(history.single.packageFullName, 'Author-CoolMod');
      expect(history.single.isFailure, isFalse);
      expect((await env.database.loadHistory(limit: 1)).single.id, 'h2');

      await env.database.insertActivity(ActivityEntry(type: 'install', level: ActivityLevel.success, message: 'Done', createdAt: now, gameId: 'g1'));
      await env.database.insertActivity(ActivityEntry(type: 'general', level: ActivityLevel.warning, message: 'Careful', createdAt: now.add(const Duration(seconds: 1))));
      final activity = await env.database.loadActivity();
      expect(activity.first.message, 'Careful');
      expect(activity.first.level, ActivityLevel.warning);
      expect(activity.last.gameId, 'g1');

      final profile = Profile(
        id: 'p1',
        name: 'My Profile',
        gameId: 'g1',
        description: 'desc',
        entries: const [
          ProfileEntry(namespace: 'Author', name: 'CoolMod', version: '1.0.0', source: ModSource.thunderstore, enabled: false),
        ],
        createdAt: now,
        updatedAt: now,
      );
      await env.database.saveProfile(profile);
      final loaded = await env.database.loadProfiles(gameId: 'g1');
      expect(loaded.single.id, 'p1');
      expect(loaded.single.entries.single.name, 'CoolMod');
      expect(loaded.single.entries.single.enabled, isFalse);
      expect(await env.database.loadProfiles(gameId: 'other'), isEmpty);
      await env.database.deleteProfile('p1');
      expect(await env.database.loadProfiles(), isEmpty);
    });
  });

  group('settings and credential stores', () {
    late Directory tempDir;
    late AppLogger logger;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('playden_settings_test_');
      logger = AppLogger(p.join(tempDir.path, 'test.log'));
      SharedPreferences.setMockInitialValues({});
    });

    tearDown(() async {
      await logger.flush();
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {}
    });

    test('AppSettings JSON defaults and copyWith', () {
      expect(const AppSettings().autoScanGames, isTrue);
      expect(const AppSettings().autoConnect, isFalse);
      final changed = const AppSettings().copyWith(autoConnect: true, pollDownloadsWhileBrowsing: false);
      expect(changed.autoConnect, isTrue);
      expect(changed.pollDownloadsWhileBrowsing, isFalse);
      expect(changed.autoScanGames, isTrue);
      final restored = AppSettings.fromJson(jsonDecode(jsonEncode(changed.toJson())) as Map<String, dynamic>);
      expect(restored.toJson(), changed.toJson());
      expect(AppSettings.fromJson(const {}).toJson(), const AppSettings().toJson());
    });

    test('SharedPrefsSettingsStore persists settings and non-secret connection config', () async {
      final store = SharedPrefsSettingsStore(logger);
      expect((await store.loadSettings()).toJson(), const AppSettings().toJson());
      expect((await store.loadConnectionConfig()).host, '');

      const settings = AppSettings(autoConnect: true, autoScanGames: false, warnBeforeInstallWithoutLoader: false);
      await store.saveSettings(settings);
      final loaded = await store.loadSettings();
      expect(loaded.toJson(), settings.toJson());

      const config = ConnectionConfig(
        label: 'Living room PS5',
        host: '192.168.1.50',
        port: 2222,
        username: 'root',
        authMethod: AuthMethod.privateKey,
        pinnedHostKey: 'ssh-ed25519 AAAA...',
        rememberCredentials: false,
      );
      await store.saveConnectionConfig(config);
      final loadedConfig = await store.loadConnectionConfig();
      expect(loadedConfig.label, 'Living room PS5');
      expect(loadedConfig.host, '192.168.1.50');
      expect(loadedConfig.port, 2222);
      expect(loadedConfig.username, 'root');
      expect(loadedConfig.authMethod, AuthMethod.privateKey);
      expect(loadedConfig.pinnedHostKey, 'ssh-ed25519 AAAA...');
      expect(loadedConfig.rememberCredentials, isFalse);

      // Only non-secret values are written to preferences.
      final raw = (await SharedPreferences.getInstance()).getString('connection_config_v1')!;
      expect(raw, isNot(contains('"password"')));
      expect(raw, isNot(contains('passphrase')));
      expect(raw, isNot(contains('pinnedHostKeyValue')));
    });

    test('SharedPrefsSettingsStore falls back to defaults on malformed data', () async {
      SharedPreferences.setMockInitialValues({
        'app_settings_v1': '{not json',
        'connection_config_v1': '{"host": 42}',
      });
      final store = SharedPrefsSettingsStore(logger);
      expect((await store.loadSettings()).toJson(), const AppSettings().toJson());
      final config = await store.loadConnectionConfig();
      expect(config.host, '');
      expect(config.port, 22);
    });

    test('MemoryCredentialStore respects rememberCredentials and clear', () async {
      final store = MemoryCredentialStore();
      final secrets = const ConnectionSecrets(password: 'pw', privateKeyPem: 'key', passphrase: 'pp');
      await store.save(secrets, config: const ConnectionConfig(rememberCredentials: false));
      expect(await store.load(), isNull);
      await store.save(secrets, config: const ConnectionConfig(rememberCredentials: true));
      final loaded = await store.load();
      expect(loaded?.password, 'pw');
      expect(loaded?.privateKeyPem, 'key');
      expect(loaded?.passphrase, 'pp');
      await store.clear();
      expect(await store.load(), isNull);
      expect(await store.storageWarning(), isNull);
    });

    test('ConnectionSecrets never reveals values in toString', () {
      const secrets = ConnectionSecrets(password: 'super-secret-pw', privateKeyPem: 'PRIVATE KEY', passphrase: 'pp');
      expect(secrets.toString(), isNot(contains('super-secret-pw')));
      expect(secrets.toString(), isNot(contains('PRIVATE KEY')));
      expect(secrets.hasPassword, isTrue);
      expect(secrets.hasPrivateKey, isTrue);
      expect(const ConnectionSecrets().hasPassword, isFalse);
    });

    test('AppLogger scrubs registered secrets and credential patterns from memory and disk', () async {
      logger.registerSecret('hunter2');
      logger.info('sftp', 'connecting with password hunter2 to host');
      logger.error('sftp', 'auth failed password=topsecret123', Exception('hunter2 leaked'));
      await logger.flush();

      expect(logger.entries, hasLength(2));
      for (final entry in logger.entries) {
        expect(entry.message, isNot(contains('hunter2')));
      }
      expect(logger.entries.last.message, isNot(contains('topsecret123')));
      expect(logger.entries.last.message, contains('••••'));
      expect(logger.scrub('passphrase: abc'), isNot(contains('abc')));

      final disk = await logger.readLogFile();
      expect(disk, contains('[INFO] [sftp]'));
      expect(disk, isNot(contains('hunter2')));
      expect(disk, isNot(contains('topsecret123')));

      // A fresh logger can load and parse the persisted lines.
      final reloaded = AppLogger(p.join(tempDir.path, 'test.log'));
      await reloaded.loadRecent();
      expect(reloaded.entries, hasLength(2));
      expect(reloaded.entries.first.level, LogLevel.info);
      expect(reloaded.entries.first.scope, 'sftp');
      expect(reloaded.entries.last.level, LogLevel.error);

      await logger.clearLogFile();
      expect(logger.entries, isEmpty);
      expect(await logger.readLogFile(), '');
    });
  });
}
