import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:playden_mod_manager/core/app_exception.dart';
import 'package:playden_mod_manager/models/game.dart';
import 'package:playden_mod_manager/models/installed_mod.dart';
import 'package:playden_mod_manager/models/mod_package.dart';
import 'package:playden_mod_manager/models/profile.dart';
import 'package:playden_mod_manager/services/archive_service.dart';
import 'package:playden_mod_manager/services/download_manager.dart';
import 'package:playden_mod_manager/services/game_detector.dart';
import 'package:playden_mod_manager/services/install_planner.dart';
import 'package:playden_mod_manager/services/installer_service.dart';
import 'package:playden_mod_manager/services/package_install_service.dart';
import 'package:playden_mod_manager/services/profile_service.dart';
import 'package:playden_mod_manager/services/thunderstore_service.dart';

import 'support/test_support.dart';

const _game = Game(
  appId: '3241660',
  name: 'Test Game',
  remotePath: '/data/playden-games/3241660',
  engine: GameEngine.unityMono,
  loaders: [ModLoaderType.bepInExMono],
);

List<int> _zipFor(String name, String version) {
  final archive = ZipBuilder().build({
    '$name-$version/$name.dll': '$name-$version-bytes',
  });
  return ZipEncoder().encodeBytes(archive);
}

void main() {
  group('profile JSON import/export', () {
    final now = DateTime.utc(2026, 1, 2, 3, 4, 5);
    final profile = Profile(
      id: 'prof_original',
      name: 'Co-op Night',
      gameId: '3241660',
      description: 'Stable mod set',
      entries: const [
        ProfileEntry(namespace: 'SomeAuthor', name: 'CoolMod', version: '1.2.3', source: ModSource.thunderstore, enabled: true),
        ProfileEntry(namespace: '', name: 'LocalFix', version: 'manual', source: ModSource.manual, enabled: false),
      ],
      createdAt: now,
      updatedAt: now,
    );

    test('round-trips through JSON', () {
      final json = profile.toJson();
      expect(json['schema'], Profile.schemaId);
      expect(json['schemaVersion'], Profile.schemaVersion);
      final decoded = Profile.fromJson(Map<String, dynamic>.from(jsonDecode(jsonEncode(json)) as Map));
      expect(decoded.id, profile.id);
      expect(decoded.name, profile.name);
      expect(decoded.gameId, profile.gameId);
      expect(decoded.description, profile.description);
      expect(decoded.entries, profile.entries);
    });

    test('rejects invalid profile data', () {
      expect(() => Profile.fromJson({'schema': 'something-else'}), throwsFormatException);
      expect(
        () => Profile.fromJson({'schema': Profile.schemaId, 'schemaVersion': 99, 'name': 'X', 'gameId': '1', 'entries': []}),
        throwsFormatException,
      );
      expect(
        () => Profile.fromJson({'schema': Profile.schemaId, 'schemaVersion': 1, 'name': '', 'gameId': '1', 'entries': []}),
        throwsFormatException,
      );
      expect(
        () => Profile.fromJson({
          'schema': Profile.schemaId,
          'schemaVersion': 1,
          'name': 'X',
          'gameId': '1',
          'entries': [
            {'namespace': 'A'},
          ],
        }),
        throwsFormatException,
      );
    });

    test('ProfileEntry defaults unknown source to thunderstore and enabled to true', () {
      final entry = ProfileEntry.fromJson({'namespace': 'A', 'name': 'B', 'version': '1.0.0'});
      expect(entry.source, ModSource.thunderstore);
      expect(entry.enabled, isTrue);
      expect(() => ProfileEntry.fromJson({'namespace': 'A', 'name': '', 'version': '1.0.0'}), throwsFormatException);
    });
  });

  group('ProfileService', () {
    late TestEnv env;
    late FakeRemoteFs fs;
    late ThunderstoreService thunderstore;
    late DownloadManager downloads;
    late PackageInstallService packageInstall;
    late InstallerService installer;
    late ProfileService profileService;

    Map<String, dynamic> versionJson(String ns, String name, String version) => {
          'namespace': ns,
          'name': name,
          'version_number': version,
          'description': 'Test package',
          'dependencies': <String>[],
          'download_url': 'https://thunderstore.io/package/download/$ns/$name/$version/',
        };

    Map<String, dynamic> detailJson(String ns, String name, String version) => {
          'namespace': ns,
          'name': name,
          'owner': ns,
          'package_url': 'https://thunderstore.io/package/download/$ns/$name/$version/',
          'latest': versionJson(ns, name, version),
        };

    MockClient buildClient() => MockClient((request) async {
          final segments = request.url.pathSegments.where((s) => s.isNotEmpty).toList();
          if (request.url.path.startsWith('/package/download/') && segments.length >= 5) {
            // package/download/<ns>/<name>/<version>/
            final name = segments[3];
            final version = segments[4];
            final bytes = _zipFor(name, version);
            return http.Response.bytes(bytes, 200, headers: {'content-length': '${bytes.length}'});
          }
          if (segments.length == 5 && segments[0] == 'api' && segments[1] == 'experimental' && segments[2] == 'package') {
            // api/experimental/package/<ns>/<name>/
            final ns = segments[3];
            final name = segments[4];
            return http.Response(jsonEncode(detailJson(ns, name, '1.0.0')), 200);
          }
          if (segments.length == 6 && segments[0] == 'api' && segments[1] == 'experimental' && segments[2] == 'package') {
            // api/experimental/package/<ns>/<name>/<version>/
            final ns = segments[3];
            final name = segments[4];
            final version = segments[5];
            return http.Response(jsonEncode(versionJson(ns, name, version)), 200);
          }
          return http.Response('not found', 404);
        });

    setUp(() async {
      env = await TestEnv.create();
      fs = FakeRemoteFs(Directory(p.join(env.tempDir.path, 'remote')));
      await fs.rootDir.create(recursive: true);
      await fs.ensureDirectory('${_game.remotePath}/BepInEx');
      await env.database.saveGame(_game);
      final logger = env.logger;
      final archiveService = ArchiveService(logger);
      final detector = GameDetector(logger);
      final planner = InstallPlanner(fs: fs, database: env.database, detector: detector, logger: logger);
      installer = InstallerService(fs: fs, database: env.database, logger: logger, paths: env.paths);
      thunderstore = ThunderstoreService(logger, client: buildClient());
      downloads = DownloadManager(paths: env.paths, database: env.database, logger: logger, client: buildClient());
      packageInstall = PackageInstallService(
        downloads: downloads,
        archiveService: archiveService,
        planner: planner,
        thunderstore: thunderstore,
        paths: env.paths,
        logger: logger,
      );
      profileService = ProfileService(
        database: env.database,
        logger: logger,
        installer: installer,
        packageInstall: packageInstall,
        thunderstore: thunderstore,
      );
      await downloads.loadFromDatabase();
    });

    tearDown(() async {
      downloads.dispose();
      thunderstore.dispose();
      await env.dispose();
    });

    Future<void> installPackage(String ns, String name) async {
      final plan = await packageInstall.planRemotePackage(
        game: _game,
        ref: PackageRef(namespace: ns, name: name, version: '1.0.0'),
      );
      try {
        await installer.execute(plan);
      } finally {
        await packageInstall.cleanupPlanStaging(plan);
      }
    }

    test('exports, imports with a fresh id and persists profiles', () async {
      final created = await profileService.createProfile(game: _game, name: '  Speedrun  ', description: 'Low mods', captureInstalled: false);
      expect(created.name, 'Speedrun');
      expect(created.entries, isEmpty);

      final exported = profileService.exportProfile(created);
      expect(exported, contains('playden-mod-profile'));

      final imported = profileService.importProfile(exported);
      expect(imported.id, isNot(created.id));
      expect(imported.name, created.name);
      expect(imported.gameId, created.gameId);
      expect(imported.description, created.description);
      expect(imported.entries, created.entries);

      await profileService.saveImportedProfile(imported);
      final listed = await profileService.listProfiles(gameId: _game.id);
      expect(listed.map((p) => p.id).toSet(), {created.id, imported.id});

      final renamed = await profileService.updateProfile(created, name: 'Renamed', description: 'New desc');
      expect(renamed.name, 'Renamed');
      expect(renamed.description, 'New desc');
      expect(renamed.id, created.id);

      await profileService.deleteProfile(created.id);
      final after = await profileService.listProfiles(gameId: _game.id);
      expect(after.map((p) => p.id).toList(), [imported.id]);
    });

    test('rejects malformed imports with InstallException', () {
      expect(() => profileService.importProfile('not json'), throwsA(isA<InstallException>()));
      expect(() => profileService.importProfile('[]'), throwsA(isA<InstallException>()));
      expect(() => profileService.importProfile(jsonEncode({'schema': 'nope'})), throwsA(isA<InstallException>()));
      expect(
        () => profileService.importProfile(jsonEncode({'schema': Profile.schemaId, 'schemaVersion': 42, 'name': 'X', 'gameId': '1', 'entries': []})),
        throwsA(isA<InstallException>()),
      );
    });

    test('createProfile requires a name', () async {
      await expectLater(
        profileService.createProfile(game: _game, name: '   '),
        throwsA(isA<InstallException>()),
      );
    });

    test('applies a profile: removes, installs, disables and matches enabled state', () async {
      await installPackage('Keep', 'Keep');
      await installPackage('Remove', 'Remove');
      final before = await env.database.loadInstalledMods(gameId: _game.id);
      expect(before.map((m) => m.name).toSet(), {'Keep', 'Remove'}, reason: 'fixture packages should install');

      await fs.seedFile('${_game.remotePath}/Remove-original-check.txt', utf8.encode('keep me'));

      final base = await profileService.createProfile(game: _game, name: 'Target', captureInstalled: false);
      final target = base.copyWith(
        entries: const [
          ProfileEntry(namespace: 'Keep', name: 'Keep', version: '1.0.0', source: ModSource.thunderstore, enabled: false),
          ProfileEntry(namespace: 'NewMod', name: 'NewMod', version: '1.0.0', source: ModSource.thunderstore, enabled: true),
          ProfileEntry(namespace: '', name: 'ManualMod', version: 'manual', source: ModSource.manual, enabled: true),
        ],
      );

      final progress = <String>[];
      final result = await profileService.applyProfile(target, onProgress: progress.add);

      expect(result.installed, 1);
      expect(result.updated, 0);
      expect(result.removed, 1);
      expect(result.enabled, 0);
      expect(result.disabled, 1);
      expect(result.warnings, hasLength(1));
      expect(result.warnings.single, contains('ManualMod'));
      expect(result.warnings.single, contains('cannot be downloaded automatically'));
      expect(result.changedAnything, isTrue);
      expect(progress, isNotEmpty);

      final mods = await env.database.loadInstalledMods(gameId: _game.id);
      expect(mods.map((m) => m.name).toSet(), {'Keep', 'NewMod'});
      final keep = mods.firstWhere((m) => m.name == 'Keep');
      expect(keep.enabled, isFalse);
      final added = mods.firstWhere((m) => m.name == 'NewMod');
      expect(added.enabled, isTrue);

      expect(await fs.exists('${_game.remotePath}/BepInEx/plugins/Keep/Keep.dll'), isFalse, reason: 'disabled mod files are removed');
      expect(await fs.exists('${_game.remotePath}/BepInEx/plugins/NewMod/NewMod.dll'), isTrue);
      expect(await fs.exists('${_game.remotePath}/BepInEx/plugins/Remove/Remove.dll'), isFalse);
      expect(await fs.readRemoteString('${_game.remotePath}/Remove-original-check.txt'), 'keep me');

      // Second apply: flip enabled states only.
      final flipped = base.copyWith(
        entries: const [
          ProfileEntry(namespace: 'Keep', name: 'Keep', version: '1.0.0', source: ModSource.thunderstore, enabled: true),
          ProfileEntry(namespace: 'NewMod', name: 'NewMod', version: '1.0.0', source: ModSource.thunderstore, enabled: false),
        ],
      );
      final second = await profileService.applyProfile(flipped);
      expect(second.installed, 0);
      expect(second.updated, 0);
      expect(second.removed, 0);
      expect(second.enabled, 1);
      expect(second.disabled, 1);
      expect(second.warnings, isEmpty);
      expect(await fs.exists('${_game.remotePath}/BepInEx/plugins/Keep/Keep.dll'), isTrue);
      expect(await fs.exists('${_game.remotePath}/BepInEx/plugins/NewMod/NewMod.dll'), isFalse);
    });

    test('snapshotProfile captures current installed mods and enabled states', () async {
      await installPackage('Keep', 'Keep');
      await installPackage('Remove', 'Remove');
      final mods = await env.database.loadInstalledMods(gameId: _game.id);
      final remove = mods.firstWhere((m) => m.name == 'Remove');
      await installer.disableMod(remove.id);

      final profile = await profileService.createProfile(game: _game, name: 'Snapshot', captureInstalled: false);
      expect(profile.entries, isEmpty);
      final updated = await profileService.snapshotProfile(profile);

      expect(updated.entries, hasLength(2));
      final keepEntry = updated.entries.firstWhere((e) => e.name == 'Keep');
      final removeEntry = updated.entries.firstWhere((e) => e.name == 'Remove');
      expect(keepEntry.enabled, isTrue);
      expect(removeEntry.enabled, isFalse);
      expect(keepEntry.source, ModSource.thunderstore);
      expect(keepEntry.version, '1.0.0');

      // Snapshot persisted to the database.
      final stored = await profileService.listProfiles(gameId: _game.id);
      expect(stored.single.entries, hasLength(2));
    });

    test('applyProfile fails clearly when offline or when the game is unknown', () async {
      final profile = await profileService.createProfile(game: _game, name: 'X', captureInstalled: false);
      fs.connected = false;
      await expectLater(
        profileService.applyProfile(profile),
        throwsA(isA<InstallException>().having((e) => e.message, 'message', contains('Not connected'))),
      );
      fs.connected = true;

      final missing = profile.copyWith(gameId: 'does-not-exist');
      await expectLater(
        profileService.applyProfile(missing),
        throwsA(isA<InstallException>().having((e) => e.message, 'message', contains('not in My Games'))),
      );
    });
  });
}
