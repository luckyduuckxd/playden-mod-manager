import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:playden_mod_manager/core/app_exception.dart';
import 'package:playden_mod_manager/models/game.dart';
import 'package:playden_mod_manager/services/game_detector.dart';
import 'package:playden_mod_manager/services/logger.dart';

import 'support/test_support.dart';

void main() {
  late Directory tempDir;
  late FakeRemoteFs fs;
  late AppLogger logger;
  late GameDetector detector;

  const root = '/data/playden-games';

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('playden_detect_test_');
    fs = FakeRemoteFs(Directory(p.join(tempDir.path, 'remote')));
    await fs.rootDir.create(recursive: true);
    logger = AppLogger(p.join(tempDir.path, 'test.log'));
    detector = GameDetector(logger);
  });

  tearDown(() async {
    await logger.flush();
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {}
  });

  Future<void> seedFile(String path, [int size = 16]) async {
    await fs.seedFile(path, List<int>.filled(size, 7));
  }

  test('detects Unity IL2CPP game with BepInEx IL2CPP loader', () async {
    const game = '$root/3241660';
    await seedFile('$game/MyGame.exe', 500);
    await seedFile('$game/GameAssembly.dll', 2000);
    await fs.ensureDirectory('$game/MyGame_Data/il2cpp_data');
    await fs.ensureDirectory('$game/BepInEx/core');
    await seedFile('$game/BepInEx/core/BepInEx.Preloader.dll');

    final result = await detector.detectGame(fs, remotePath: game, appId: '3241660');

    expect(result, isNotNull);
    expect(result!.appId, '3241660');
    expect(result.name, 'My Game');
    expect(result.engine, GameEngine.unityIl2cpp);
    expect(result.loaders, [ModLoaderType.bepInExIl2Cpp]);
    expect(result.executablePath, '$game/MyGame.exe');
    expect(result.hasLoader, isTrue);
    expect(result.engineManual, isFalse);
    expect(result.loaderManual, isFalse);
  });

  test('detects Unity Mono game with BepInEx Mono loader', () async {
    const game = '$root/555';
    await seedFile('$game/HollowKnight.exe', 800);
    await seedFile('$game/UnityPlayer.dll', 2000);
    await seedFile('$game/HollowKnight_Data/globalgamemanagers', 50);
    await seedFile('$game/HollowKnight_Data/Managed/Assembly-CSharp.dll', 50);
    await fs.ensureDirectory('$game/BepInEx/core');
    await seedFile('$game/BepInEx/core/BepInEx.dll');

    final result = await detector.detectGame(fs, remotePath: game, appId: '555');

    expect(result, isNotNull);
    expect(result!.name, 'Hollow Knight');
    expect(result.engine, GameEngine.unityMono);
    expect(result.loaders, [ModLoaderType.bepInExMono]);
  });

  test('detects Unreal Engine game and UE4SS loader', () async {
    const game = '$root/ue';
    await seedFile('$game/MyGame.exe', 900);
    await fs.ensureDirectory('$game/Engine');
    await fs.ensureDirectory('$game/Content');
    await fs.ensureDirectory('$game/Binaries');
    await fs.ensureDirectory('$game/UE4SS');
    await seedFile('$game/UE4SS/UE4SS.dll', 32);
    await seedFile('$game/dwmapi.dll', 8);

    final result = await detector.detectGame(fs, remotePath: game, appId: 'ue');

    expect(result, isNotNull);
    expect(result!.name, 'My Game');
    expect(result.engine, GameEngine.unreal);
    expect(result.loaders, [ModLoaderType.ue4ss]);
  });

  test('detects MelonLoader and reports an unknown engine', () async {
    const game = '$root/999';
    await seedFile('$game/CoolGame.exe', 900);
    await fs.ensureDirectory('$game/MelonLoader');

    final result = await detector.detectGame(fs, remotePath: game, appId: '999');

    expect(result, isNotNull);
    expect(result!.name, 'Cool Game');
    expect(result.engine, GameEngine.unknown);
    expect(result.loaders, [ModLoaderType.melonLoader]);
    expect(result.detectionNotes.any((n) => n.contains('Engine could not be determined')), isTrue);
  });

  test('prefers a real game executable over crash handlers and helper tools', () async {
    const game = '$root/42';
    await seedFile('$game/UnityCrashHandler64.exe', 5);
    await seedFile('$game/BigGame.exe', 900);
    await seedFile('$game/UnityPlayer.dll', 2000);

    final result = await detector.detectGame(fs, remotePath: game, appId: '42');

    expect(result, isNotNull);
    expect(result!.executablePath, '$game/BigGame.exe');
    expect(result.name, 'Big Game');
    expect(result.detectionNotes.any((n) => n.contains('2 executables found')), isTrue);
  });

  test('falls back to helper executable with a note when nothing else exists', () async {
    const game = '$root/123456';
    await seedFile('$game/Launcher.exe', 500);

    final result = await detector.detectGame(fs, remotePath: game, appId: '123456');

    expect(result, isNotNull);
    expect(result!.executablePath, '$game/Launcher.exe');
    expect(result.name, 'Game 123456', reason: 'generic executable names fall back to the app id');
    expect(result.detectionNotes.any((n) => n.contains('No clear game executable')), isTrue);
  });

  test('finds an executable nested in a subfolder', () async {
    const game = '$root/nested';
    await fs.ensureDirectory('$game/GameFolder');
    await seedFile('$game/GameFolder/SomeGame.exe', 700);
    await seedFile('$game/GameFolder/UnityPlayer.dll', 100);

    final result = await detector.detectGame(fs, remotePath: game, appId: 'nested');
    expect(result, isNotNull);
    expect(result!.executablePath, '$game/GameFolder/SomeGame.exe');
    expect(result.name, 'Some Game');
  });

  test('returns null for folders that do not look like a game', () async {
    const game = '$root/emptydir';
    await fs.ensureDirectory(game);
    expect(await detector.detectGame(fs, remotePath: game, appId: 'emptydir'), isNull);

    const notesDir = '$root/notagame';
    await fs.ensureDirectory(notesDir);
    await seedFile('$notesDir/readme.txt', 10);
    expect(await detector.detectGame(fs, remotePath: notesDir, appId: 'notagame'), isNull);
  });

  test('keeps manual engine and loader corrections during rescan', () async {
    const game = '$root/3241660';
    await seedFile('$game/MyGame.exe', 500);
    await seedFile('$game/GameAssembly.dll', 2000);
    const existing = Game(
      appId: '3241660',
      name: 'My Custom Title',
      remotePath: game,
      engine: GameEngine.unreal,
      loaders: [ModLoaderType.manual],
      communityId: 'riskofrain2',
      engineManual: true,
      loaderManual: true,
    );

    final result = await detector.detectGame(fs, remotePath: game, appId: '3241660', existing: existing);

    expect(result, isNotNull);
    expect(result!.name, 'My Custom Title');
    expect(result.engine, GameEngine.unreal);
    expect(result.loaders, [ModLoaderType.manual]);
    expect(result.engineManual, isTrue);
    expect(result.loaderManual, isTrue);
    expect(result.communityId, 'riskofrain2');
  });

  test('scans every game folder, sorts by name and skips non-game folders', () async {
    await seedFile('$root/200/Zeta Game.exe', 600);
    await seedFile('$root/100/AlphaGame.exe', 600);
    await seedFile('$root/300/readme.txt', 20);
    await fs.ensureDirectory('$root/400');
    await seedFile('$root/loose-file.txt', 10);

    final progress = <String>[];
    final games = await detector.scan(fs, onProgress: (done, total, current) {
      progress.add('$done/$total:$current');
    });

    expect(games.map((g) => g.name).toList(), ['Alpha Game', 'Zeta Game']);
    expect(games.map((g) => g.appId).toList(), ['100', '200']);
    expect(progress, hasLength(4));
  });

  test('scan throws a clear error when the PlayDen games root is missing', () async {
    await expectLater(
      detector.scan(fs),
      throwsA(isA<RemoteOperationException>().having((e) => e.message, 'message', contains('/data/playden-games'))),
    );
  });

  test('finds loader base directories', () async {
    const game = '$root/base';
    await seedFile('$game/Game.exe', 500);
    await fs.ensureDirectory('$game/BepInEx/core');
    await fs.ensureDirectory('$game/UE4SS');
    await seedFile('$game/UE4SS/UE4SS.dll', 10);
    await fs.ensureDirectory('$game/MelonLoader');

    const model = Game(appId: 'base', name: 'Base', remotePath: game);
    expect(await detector.findBepInExBase(fs, model), '$game/BepInEx');
    expect(await detector.findUe4ssBase(fs, model), '$game/UE4SS');
    expect(await detector.findMelonLoaderBase(fs, model), '$game/MelonLoader');
  });

  test('returns the game root as UE4SS base when UE4SS files are at the root', () async {
    const game = '$root/ue-root';
    await seedFile('$game/Game.exe', 500);
    await seedFile('$game/UE4SS.dll', 10);
    await fs.ensureDirectory('$game/Mods');

    const model = Game(appId: 'ue-root', name: 'UE Root', remotePath: game);
    expect(await detector.findUe4ssBase(fs, model), game);
  });
}
