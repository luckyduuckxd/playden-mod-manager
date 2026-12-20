import 'package:flutter_test/flutter_test.dart';
import 'package:playden_mod_manager/models/archive_models.dart';
import 'package:playden_mod_manager/models/game.dart';
import 'package:playden_mod_manager/services/layout_mapper.dart';
import 'package:playden_mod_manager/services/permission_policy.dart';

ExtractedArchive archiveOf(List<String> paths, {ArchiveMarkers markers = const ArchiveMarkers()}) {
  return ExtractedArchive(
    archivePath: '/tmp/fake.zip',
    extractionDir: '/tmp/extract',
    files: [
      for (final path in paths)
        StagedFile(
          archivePath: path,
          localPath: '/tmp/extract/$path',
          size: 10,
          sha256: 'hash-$path',
          hasUnixExecutableBit: false,
          unixMode: 0x1a4,
        ),
    ],
    markers: markers,
    skippedEntries: const [],
    warnings: const [],
    totalUncompressedBytes: paths.length * 10,
  );
}

const game = Game(
  appId: '3241660',
  name: 'Test Game',
  remotePath: '/data/playden-games/3241660',
  engine: GameEngine.unityMono,
  loaders: [ModLoaderType.bepInExMono],
);

void main() {
  group('LayoutMapper BepInEx', () {
    test('BepInEx pack: wrapper stripped, BepInEx files under base, doorstop files at game root, metadata skipped', () {
      final archive = archiveOf([
        'BepInExPack/manifest.json',
        'BepInExPack/README.md',
        'BepInExPack/winhttp.dll',
        'BepInExPack/doorstop_config.ini',
        'BepInExPack/BepInEx/core/BepInEx.dll',
        'BepInExPack/BepInEx/core/BepInEx.Preloader.dll',
        'BepInExPack/BepInEx/plugins/README.txt',
      ], markers: const ArchiveMarkers(hasBepInExCoreDll: true, looksLikeBepInExPack: true, hasManifestJson: true));
      final mapping = LayoutMapper.map(
        game: game,
        loader: ModLoaderType.bepInExMono,
        archive: archive,
        packageNamespace: 'BepInEx',
        packageName: 'BepInExPack',
      );
      final targets = {for (final f in mapping.files) f.staged.archivePath: f.remotePath};
      expect(targets['BepInExPack/BepInEx/core/BepInEx.dll'], '/data/playden-games/3241660/BepInEx/core/BepInEx.dll');
      expect(targets['BepInExPack/BepInEx/plugins/README.txt'], '/data/playden-games/3241660/BepInEx/plugins/README.txt');
      expect(targets['BepInExPack/winhttp.dll'], '/data/playden-games/3241660/winhttp.dll');
      expect(targets['BepInExPack/doorstop_config.ini'], '/data/playden-games/3241660/doorstop_config.ini');
      expect(targets.containsKey('BepInExPack/manifest.json'), isFalse);
      expect(targets.containsKey('BepInExPack/README.md'), isFalse);
      expect(mapping.installRoot, '/data/playden-games/3241660/BepInEx');
      expect(mapping.skippedMetadata, containsAll(['manifest.json', 'README.md']));
      expect(mapping.loader, ModLoaderType.bepInExMono);
    });

    test('bare mod DLLs go into plugins/<ModFolder>; plugins/config prefixes map to BepInEx base', () {
      final archive = archiveOf([
        'CoolMod-1.2.0/CoolMod.dll',
        'CoolMod-1.2.0/CoolMod.pdb',
        'CoolMod-1.2.0/plugins/Extra.dll',
        'CoolMod-1.2.0/config/CoolMod.cfg',
        'CoolMod-1.2.0/manifest.json',
      ], markers: const ArchiveMarkers(hasManifestJson: true, hasDllFiles: true));
      final mapping = LayoutMapper.map(
        game: game,
        loader: ModLoaderType.bepInExMono,
        archive: archive,
        packageNamespace: 'Author',
        packageName: 'Cool Mod',
        bepInExBase: '/data/playden-games/3241660/bepinex',
      );
      final targets = {for (final f in mapping.files) f.staged.archivePath: f.remotePath};
      expect(targets['CoolMod-1.2.0/CoolMod.dll'], '/data/playden-games/3241660/bepinex/plugins/Cool Mod/CoolMod.dll');
      expect(targets['CoolMod-1.2.0/plugins/Extra.dll'], '/data/playden-games/3241660/bepinex/plugins/Extra.dll');
      expect(targets['CoolMod-1.2.0/config/CoolMod.cfg'], '/data/playden-games/3241660/bepinex/config/CoolMod.cfg');
      expect(targets.containsKey('CoolMod-1.2.0/manifest.json'), isFalse);
      // Mixed locations: installRoot reports the BepInEx base.
      expect(mapping.installRoot, '/data/playden-games/3241660/bepinex');
    });

    test('plugin folder root is reported when all files land in plugins/<ModFolder>', () {
      final archive = archiveOf(['MyMod.dll', 'assets.bundle'], markers: const ArchiveMarkers(hasDllFiles: true));
      final mapping = LayoutMapper.map(
        game: game,
        loader: ModLoaderType.bepInExMono,
        archive: archive,
        packageNamespace: 'A',
        packageName: 'MyMod',
      );
      expect(mapping.installRoot, '/data/playden-games/3241660/BepInEx/plugins/MyMod');
      expect(mapping.files.map((f) => f.remotePath), [
        '/data/playden-games/3241660/BepInEx/plugins/MyMod/MyMod.dll',
        '/data/playden-games/3241660/BepInEx/plugins/MyMod/assets.bundle',
      ]);
    });

    test('warns on Mono package for IL2CPP game and vice versa', () {
      const il2cppGame = Game(
        appId: '1',
        name: 'IL2CPP Game',
        remotePath: '/data/playden-games/1',
        engine: GameEngine.unityIl2cpp,
        loaders: [ModLoaderType.bepInExIl2Cpp],
      );
      final monoPack = archiveOf(['BepInEx/core/BepInEx.dll', 'BepInEx/core/BepInEx.Preloader.dll'],
          markers: const ArchiveMarkers(hasBepInExCoreDll: true, hasMonoBepInExMarker: true, looksLikeBepInExPack: true));
      final mapping = LayoutMapper.map(
        game: il2cppGame,
        loader: ModLoaderType.bepInExIl2Cpp,
        archive: monoPack,
        packageNamespace: 'BepInEx',
        packageName: 'BepInExPack',
      );
      expect(mapping.warnings.any((w) => w.contains('Mono BepInEx build')), isTrue);

      final il2cppMod = archiveOf(['Mod.dll'], markers: const ArchiveMarkers(hasDllFiles: true));
      final mapping2 = LayoutMapper.map(
        game: il2cppGame,
        loader: ModLoaderType.bepInExIl2Cpp,
        archive: il2cppMod,
        packageNamespace: 'A',
        packageName: 'Mod',
      );
      expect(mapping2.warnings.any((w) => w.contains('IL2CPP games need mods built against Il2CppInterop')), isTrue);
    });
  });

  group('LayoutMapper UE4SS', () {
    const ueGame = Game(
      appId: '2',
      name: 'UE Game',
      remotePath: '/data/playden-games/2',
      engine: GameEngine.unreal,
      loaders: [ModLoaderType.ue4ss],
    );

    test('regular Lua mod goes to UE4SS/Mods/<package>; Mods/ prefix maps directly', () {
      final archive = archiveOf([
        'MyLuaMod/enabled.txt',
        'MyLuaMod/main.lua',
        'MyLuaMod/scripts/helper.lua',
      ], markers: const ArchiveMarkers(hasLuaFiles: true));
      final mapping = LayoutMapper.map(
        game: ueGame,
        loader: ModLoaderType.ue4ss,
        archive: archive,
        packageNamespace: 'Author',
        packageName: 'MyLuaMod',
      );
      expect(mapping.files.map((f) => f.remotePath).toSet(), {
        '/data/playden-games/2/UE4SS/Mods/MyLuaMod/enabled.txt',
        '/data/playden-games/2/UE4SS/Mods/MyLuaMod/main.lua',
        '/data/playden-games/2/UE4SS/Mods/MyLuaMod/scripts/helper.lua',
      });
      expect(mapping.installRoot, '/data/playden-games/2/UE4SS/Mods/MyLuaMod');

      final prefixed = archiveOf(['Mods/OtherMod/enabled.txt', 'Mods/OtherMod/main.lua'], markers: const ArchiveMarkers(hasLuaFiles: true));
      final mapping2 = LayoutMapper.map(
        game: ueGame,
        loader: ModLoaderType.ue4ss,
        archive: prefixed,
        packageNamespace: 'A',
        packageName: 'OtherMod',
        ue4ssBase: '/data/playden-games/2/UE4SS',
      );
      expect(mapping2.files.map((f) => f.remotePath).toSet(), {
        '/data/playden-games/2/UE4SS/Mods/OtherMod/enabled.txt',
        '/data/playden-games/2/UE4SS/Mods/OtherMod/main.lua',
      });
      expect(mapping2.installRoot, '/data/playden-games/2/UE4SS/Mods/OtherMod');
    });

    test('UE4SS pack installs into the UE4SS base directory, never crudely at game root', () {
      final archive = archiveOf([
        'dwmapi.dll',
        'UE4SS/UE4SS.dll',
        'UE4SS/UE4SS-settings.ini',
        'UE4SS/Mods/Shared/shared.lua',
        'manifest.json',
      ], markers: const ArchiveMarkers(hasUe4ssMarkers: true, looksLikeUe4ssPack: true, hasManifestJson: true));
      final mapping = LayoutMapper.map(
        game: ueGame,
        loader: ModLoaderType.ue4ss,
        archive: archive,
        packageNamespace: 'UE4SS',
        packageName: 'UE4SS',
      );
      final targets = {for (final f in mapping.files) f.staged.archivePath: f.remotePath};
      expect(targets['dwmapi.dll'], '/data/playden-games/2/UE4SS/dwmapi.dll');
      expect(targets['UE4SS/UE4SS.dll'], '/data/playden-games/2/UE4SS/UE4SS.dll');
      expect(targets['UE4SS/Mods/Shared/shared.lua'], '/data/playden-games/2/UE4SS/Mods/Shared/shared.lua');
      expect(targets.containsKey('manifest.json'), isFalse);
      expect(mapping.installRoot, '/data/playden-games/2/UE4SS');
    });

    test('warns when UE4SS layout is used on a non-Unreal game', () {
      final archive = archiveOf(['main.lua'], markers: const ArchiveMarkers(hasLuaFiles: true));
      final mapping = LayoutMapper.map(
        game: game,
        loader: ModLoaderType.ue4ss,
        archive: archive,
        packageNamespace: 'A',
        packageName: 'LuaMod',
      );
      expect(mapping.warnings.any((w) => w.contains('only works with Unreal Engine games')), isTrue);
    });
  });

  group('LayoutMapper manual and safety', () {
    test('manual layout uses a dedicated folder and honours a safe custom subdirectory', () {
      final archive = archiveOf(['CoolThing-1.0/CoolThing.dll', 'CoolThing-1.0/assets/data.bin']);
      final mapping = LayoutMapper.map(
        game: const Game(appId: '9', name: 'Plain', remotePath: '/data/playden-games/9'),
        loader: ModLoaderType.manual,
        archive: archive,
        packageNamespace: '',
        packageName: 'Cool Thing',
      );
      expect(mapping.files.map((f) => f.remotePath).toSet(), {
        '/data/playden-games/9/Cool Thing/CoolThing.dll',
        '/data/playden-games/9/Cool Thing/assets/data.bin',
      });
      expect(mapping.warnings.any((w) => w.contains('No matching mod loader')), isTrue);

      final custom = LayoutMapper.map(
        game: const Game(appId: '9', name: 'Plain', remotePath: '/data/playden-games/9'),
        loader: ModLoaderType.manual,
        archive: archive,
        packageNamespace: '',
        packageName: 'Cool Thing',
        manualSubdir: 'Custom/Dir',
      );
      expect(custom.files.first.remotePath, '/data/playden-games/9/Custom/Dir/CoolThing.dll');
      expect(custom.installRoot, '/data/playden-games/9/Custom/Dir');
    });

    test('unsafe manual subdirectories are ignored and nothing escapes the game root', () {
      final archive = archiveOf(['Wrapper/file.dll']);
      final custom = LayoutMapper.map(
        game: const Game(appId: '9', name: 'Plain', remotePath: '/data/playden-games/9'),
        loader: ModLoaderType.manual,
        archive: archive,
        packageNamespace: '',
        packageName: 'Mod',
        manualSubdir: '../../etc',
      );
      expect(custom.files.single.remotePath, '/data/playden-games/9/Mod/file.dll');
    });

    test('marks executables and warns about ignored archive execute bits', () {
      final archive = ExtractedArchive(
        archivePath: '/tmp/a.zip',
        extractionDir: '/tmp/e',
        files: const [
          StagedFile(archivePath: 'tool.exe', localPath: '/tmp/e/tool.exe', size: 3, sha256: 'a', hasUnixExecutableBit: true, unixMode: 0x1ed),
          StagedFile(archivePath: 'data.dat', localPath: '/tmp/e/data.dat', size: 3, sha256: 'b', hasUnixExecutableBit: true, unixMode: 0x1ed),
        ],
        markers: const ArchiveMarkers(),
        skippedEntries: const [],
        warnings: const [],
        totalUncompressedBytes: 6,
      );
      final mapping = LayoutMapper.map(
        game: const Game(appId: '9', name: 'Plain', remotePath: '/data/playden-games/9'),
        loader: ModLoaderType.manual,
        archive: archive,
        packageNamespace: '',
        packageName: 'Tool',
      );
      final exe = mapping.files.firstWhere((f) => f.staged.archivePath == 'tool.exe');
      final dat = mapping.files.firstWhere((f) => f.staged.archivePath == 'data.dat');
      expect(exe.executable, isTrue);
      expect(dat.executable, isFalse);
      expect(mapping.warnings.any((w) => w.contains('data.dat') && w.contains('ignored')), isTrue);
    });
  });

  group('LayoutMapper.chooseLoader', () {
    test('uses game loader, or loader pack detection when no loader is installed', () {
      const noLoader = Game(appId: '1', name: 'X', remotePath: '/data/playden-games/1', engine: GameEngine.unityMono);
      expect(
        LayoutMapper.chooseLoader(game: noLoader, gameLoader: null, markers: const ArchiveMarkers(looksLikeBepInExPack: true), packageName: 'BepInExPack'),
        ModLoaderType.bepInEx,
      );
      expect(
        LayoutMapper.chooseLoader(game: const Game(appId: '1', name: 'X', remotePath: '/r', engine: GameEngine.unityIl2cpp), gameLoader: null, markers: const ArchiveMarkers(looksLikeBepInExPack: true), packageName: 'BepInExPack'),
        ModLoaderType.bepInExIl2Cpp,
      );
      expect(
        LayoutMapper.chooseLoader(game: noLoader, gameLoader: null, markers: const ArchiveMarkers(hasDllFiles: true), packageName: 'SomeMod'),
        ModLoaderType.manual,
      );
      expect(
        LayoutMapper.chooseLoader(game: game, gameLoader: ModLoaderType.bepInExMono, markers: const ArchiveMarkers(hasDllFiles: true), packageName: 'SomeMod'),
        ModLoaderType.bepInExMono,
      );
    });
  });

  group('PermissionPolicy', () {
    test('new files are 0644 and new executables 0755 — never world-writable', () {
      final file = PermissionPolicy.forFile(isNew: true, executable: false);
      final exe = PermissionPolicy.forFile(isNew: true, executable: true);
      expect(file.mode, 0x1a4);
      expect(exe.mode, 0x1ed);
      expect(file.mode & 0x12, 0, reason: 'no group/other write bits');
      expect(exe.mode & 0x12, 0, reason: 'no group/other write bits');
      expect(file.mode == 0x1ff || exe.mode == 0x1ff, isFalse);
      expect(file.reason, isNotEmpty);
      expect(exe.reason, contains('0755'));
    });

    test('existing modes are preserved; only executables gain the owner execute bit', () {
      expect(PermissionPolicy.forFile(isNew: false, executable: false, originalMode: 0x180).mode, 0x180); // 0600 kept
      expect(PermissionPolicy.forFile(isNew: false, executable: false, originalMode: 0x1ed).mode, 0x1ed); // 0755 kept
      expect(PermissionPolicy.forFile(isNew: false, executable: true, originalMode: 0x1ed).mode, 0x1ed);

      final added = PermissionPolicy.forFile(isNew: false, executable: true, originalMode: 0x1a4);
      expect(added.mode, 0x1e4); // 0644 -> 0744
      expect(added.reason, contains('owner execute bit added'));

      // Group/other execute bits are never added.
      expect(added.mode & 0x49, 0x40, reason: 'only owner execute bit is added');
      // Never 0777.
      expect(added.mode, isNot(0x1ff));
    });
  });
}
