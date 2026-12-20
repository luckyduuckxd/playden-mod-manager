import 'package:path/path.dart' as p;

import '../core/app_exception.dart';
import '../models/game.dart';
import '../models/remote_entry.dart';
import 'logger.dart';
import 'remote_file_system.dart';

/// Default PlayDen library folder on the PS5. Scanning is read-only.
const String kPlayDenGamesRoot = '/data/playden-games';

class LoaderBase {
  const LoaderBase(this.loader, this.path);

  final ModLoaderType loader;

  /// Remote directory that is the loader's base (e.g. `.../BepInEx` or `.../UE4SS`).
  final String path;
}

/// Read-only game detection over any [RemoteFileSystem].
///
/// Detection is heuristic: it never executes remote files and only looks at
/// folder structure, file names and file sizes. Users can override every
/// guess in the game details screen.
class GameDetector {
  GameDetector(this._logger);

  final AppLogger _logger;

  static const Set<String> _helperExeNames = {
    'unitycrashhandler64.exe',
    'unitycrashhandler32.exe',
    'crashreportclient.exe',
    'ue4ss.exe',
    'bepinex.exe',
    'unins000.exe',
    'uninstall.exe',
    'vcredist_x64.exe',
    'vcredist_x86.exe',
    'dxsetup.exe',
    'dxwebsetup.exe',
    'notification_helper.exe',
    'launcher.exe',
  };

  /// Entry point: lists [root] (default `/data/playden-games/`) and detects
  /// every game folder. Existing records keep manual overrides.
  Future<List<Game>> scan(
    RemoteFileSystem fs, {
    String root = kPlayDenGamesRoot,
    Map<String, Game> existing = const {},
    void Function(int done, int total, String current)? onProgress,
  }) async {
    if (!await fs.exists(root)) {
      throw RemoteOperationException(
        'Game folder $root was not found on the PS5. Make sure PlayDen is installed and has at least one game, or check the SFTP/FTP connection.',
      );
    }
    final entries = await fs.list(root);
    final folders = entries.where((e) => e.isDirectory).toList();
    final games = <Game>[];
    var index = 0;
    for (final folder in folders) {
      index++;
      onProgress?.call(index, folders.length, folder.name);
      final appId = folder.name;
      try {
        final detected = await detectGame(
          fs,
          remotePath: folder.path,
          appId: appId,
          existing: existing[appId],
        );
        if (detected != null) games.add(detected);
      } on RemoteOperationException catch (e) {
        _logger.warning('detect', 'Skipped $appId: ${e.message}');
      }
    }
    games.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    _logger.info('detect', 'Scan complete: ${games.length} game folder${games.length == 1 ? '' : 's'} in $root.');
    return games;
  }

  /// Detects a single game folder. Returns null when the folder does not look
  /// like a game at all (no executable and no recognisable loader or engine),
  /// unless an existing (user-confirmed) record exists for it.
  Future<Game?> detectGame(
    RemoteFileSystem fs, {
    required String remotePath,
    required String appId,
    Game? existing,
  }) async {
    final notes = <String>[];
    List<RemoteEntry> entries;
    try {
      entries = await fs.list(remotePath);
    } catch (e) {
      throw RemoteOperationException('Could not read $remotePath: $e');
    }
    if (entries.isEmpty) return null;

    final lowerByName = <String, RemoteEntry>{};
    for (final e in entries) {
      lowerByName[e.name.toLowerCase()] = e;
    }

    var executables = entries.where((e) => e.isFile && e.name.toLowerCase().endsWith('.exe')).toList();

    // Some Unreal/Unity builds keep the exe in a subfolder. Look one level deep
    // only when no root executable exists.
    if (executables.isEmpty) {
      final subdirs = entries.where((e) => e.isDirectory).take(8).toList();
      for (final dir in subdirs) {
        try {
          final sub = await fs.list(dir.path);
          final found = sub.where((e) => e.isFile && e.name.toLowerCase().endsWith('.exe')).toList();
          if (found.isNotEmpty) {
            executables = found;
            break;
          }
          // Unreal layout: <Project>/Binaries/Win64/*.exe
          final binaries = sub.where((e) => e.isDirectory && e.name.toLowerCase() == 'binaries').toList();
          for (final b in binaries) {
            final win64 = await fs.list(b.path);
            final nested = win64.where((e) => e.isDirectory && e.name.toLowerCase().startsWith('win64')).toList();
            if (nested.isEmpty) continue;
            final exes = (await fs.list(nested.first.path))
                .where((e) => e.isFile && e.name.toLowerCase().endsWith('.exe'))
                .toList();
            if (exes.isNotEmpty) {
              executables = exes;
              break;
            }
          }
          if (executables.isNotEmpty) break;
        } on RemoteOperationException {
          // Ignore unreadable subfolders.
        }
      }
    }

    String? exePath;
    int? exeSize;
    if (executables.isNotEmpty) {
      final primary = _pickPrimaryExecutable(executables);
      exePath = primary.entry.path;
      exeSize = primary.entry.size;
      if (primary.exclude) notes.add('No clear game executable; using ${primary.entry.name}.');
    }

    // ---- Engine markers -------------------------------------------------
    var isIl2Cpp = false;
    var isMono = false;
    var isUnreal = false;

    final gameAssembly = lowerByName['gameassembly.dll'];
    if (gameAssembly != null && gameAssembly.isFile) isIl2Cpp = true;

    final monoDir = lowerByName['monobleedingedge'];
    if (monoDir != null && monoDir.isDirectory) isMono = true;

    final dataDirs = entries.where((e) => e.isDirectory && e.name.toLowerCase().endsWith('_data')).toList();
    for (final dataDir in dataDirs.take(3)) {
      try {
        final dataEntries = await fs.list(dataDir.path);
        final dataNames = dataEntries.map((e) => e.name.toLowerCase()).toSet();
        if (dataNames.contains('il2cpp_data')) isIl2Cpp = true;
        if (dataNames.contains('managed') || dataNames.contains('resources.assets') || dataNames.contains('globalgamemanagers')) {
          isMono = isMono || dataNames.contains('managed') || dataNames.contains('globalgamemanagers');
        }
        if (dataNames.contains('managed')) {
          try {
            final managed = await fs.list(p.posix.join(dataDir.path, dataEntries.firstWhere((e) => e.name.toLowerCase() == 'managed').name));
            if (managed.any((e) => e.name.toLowerCase() == 'assembly-csharp.dll')) isMono = true;
          } on RemoteOperationException {
            // Optional.
          }
        }
      } on RemoteOperationException {
        // Optional.
      }
    }
    final unityPlayer = lowerByName['unityplayer.dll'];
    if (unityPlayer != null && unityPlayer.isFile && !isIl2Cpp) isMono = true;

    final engineDir = lowerByName['engine'];
    final contentDir = lowerByName['content'];
    if (engineDir != null && engineDir.isDirectory && contentDir != null && contentDir.isDirectory) {
      isUnreal = true;
    }
    if (entries.any((e) => e.isFile && e.name.toLowerCase().endsWith('.uproject'))) isUnreal = true;
    final binariesDir = lowerByName['binaries'];
    if (binariesDir != null && binariesDir.isDirectory && contentDir != null && contentDir.isDirectory) {
      isUnreal = true;
    }

    // ---- Loader markers ---------------------------------------------------
    final loaders = <ModLoaderType>[];
    final bepDir = entries.where((e) => e.isDirectory && e.name.toLowerCase() == 'bepinex').toList();
    if (bepDir.isNotEmpty) {
      final bepPath = bepDir.first.path;
      var hasCore = false;
      var bepIl2Cpp = false;
      var bepMono = false;
      try {
        final bepEntries = await fs.list(bepPath);
        final names = bepEntries.map((e) => e.name.toLowerCase()).toSet();
        hasCore = names.contains('core');
        for (final n in names) {
          if (n.contains('il2cpp') || n.contains('interop')) bepIl2Cpp = true;
        }
        final coreDir = bepEntries.where((e) => e.isDirectory && e.name.toLowerCase() == 'core').toList();
        if (coreDir.isNotEmpty) {
          final coreEntries = await fs.list(coreDir.first.path);
          final coreNames = coreEntries.map((e) => e.name.toLowerCase()).toList();
          for (final n in coreNames) {
            if (n.contains('il2cpp') || n.contains('interop')) bepIl2Cpp = true;
            if (n == 'bepinex.preloader.dll' || n == 'bepinex.dll') bepMono = true;
          }
        }
      } on RemoteOperationException {
        // Optional.
      }
      if (!hasCore) notes.add('BepInEx folder found but no BepInEx/core directory was detected.');
      if (bepIl2Cpp || isIl2Cpp) {
        loaders.add(ModLoaderType.bepInExIl2Cpp);
      } else if (bepMono || isMono) {
        loaders.add(ModLoaderType.bepInExMono);
      } else {
        loaders.add(ModLoaderType.bepInEx);
      }
    }

    var hasUe4ss = false;
    final ue4ssDir = entries.where((e) => e.isDirectory && e.name.toLowerCase() == 'ue4ss').toList();
    if (ue4ssDir.isNotEmpty) hasUe4ss = true;
    if (lowerByName.containsKey('dwmapi.dll') &&
        (lowerByName.containsKey('ue4ss.dll') || lowerByName.containsKey('ue4ss-settings.ini') || lowerByName.containsKey('mods'))) {
      hasUe4ss = true;
    }
    if (lowerByName.containsKey('ue4ss.dll') || lowerByName.containsKey('ue4ss-settings.ini')) {
      hasUe4ss = true;
    }
    if (hasUe4ss) loaders.add(ModLoaderType.ue4ss);

    final melonDir = lowerByName['melonloader'];
    if (melonDir != null && melonDir.isDirectory) {
      loaders.add(ModLoaderType.melonLoader);
    }

    // ---- Engine decision --------------------------------------------------
    GameEngine engine;
    if (isIl2Cpp) {
      engine = GameEngine.unityIl2cpp;
      isMono = false;
    } else if (isMono) {
      engine = GameEngine.unityMono;
    } else if (isUnreal) {
      engine = GameEngine.unreal;
    } else if (hasUe4ss) {
      engine = GameEngine.unreal;
      notes.add('Unreal Engine inferred from UE4SS files.');
    } else if (exePath == null && loaders.isEmpty && dataDirs.isEmpty) {
      // A folder with nothing recognisable is probably not a game.
      if (existing == null) return null;
      engine = GameEngine.unknown;
      notes.add('No executable, engine markers or mod loader were detected.');
    } else {
      engine = GameEngine.unknown;
      notes.add('Engine could not be determined automatically.');
    }

    if (exePath == null) {
      notes.add('No .exe was found; the game may use a launcher or a non-standard layout.');
    }
    if (executables.length > 1) {
      notes.add('${executables.length} executables found; selected ${p.posix.basename(exePath ?? '')}.');
    }

    // Apply manual corrections from the existing record.
    final engineManual = existing?.engineManual ?? false;
    final loaderManual = existing?.loaderManual ?? false;
    final finalEngine = engineManual && existing != null ? existing.engine : engine;
    final finalLoaders = loaderManual && existing != null ? existing.loaders : loaders;

    String name;
    if (existing != null) {
      name = existing.name;
    } else {
      name = _guessName(appId, exePath);
    }

    return Game(
      appId: appId,
      name: name,
      remotePath: remotePath,
      engine: finalEngine,
      loaders: finalLoaders,
      executablePath: exePath,
      executableSize: exeSize,
      communityId: existing?.communityId,
      engineManual: engineManual,
      loaderManual: loaderManual,
      detectionNotes: notes,
      lastScanned: DateTime.now(),
    );
  }

  _ExecutableChoice _pickPrimaryExecutable(List<RemoteEntry> executables) {
    final normal = executables.where((e) => !_helperExeNames.contains(e.name.toLowerCase())).toList();
    final pool = normal.isNotEmpty ? normal : executables;
    pool.sort((a, b) => (b.size ?? 0).compareTo(a.size ?? 0));
    return _ExecutableChoice(pool.first, exclude: normal.isEmpty);
  }

  String _guessName(String appId, String? exePath) {
    if (exePath != null) {
      final base = p.posix.basenameWithoutExtension(exePath);
      final cleaned = base
          .replaceAll(RegExp(r'[-_]+'), ' ')
          .replaceAllMapped(RegExp(r'(?<=[a-z0-9])(?=[A-Z])'), (_) => ' ')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      final lower = cleaned.toLowerCase();
      if (cleaned.isNotEmpty &&
          !const {'game', 'launcher', 'start', 'play', 'client', 'shipping', 'win64', 'main'}.contains(lower) &&
          !RegExp(r'^\d+$').hasMatch(cleaned)) {
        return cleaned;
      }
    }
    if (RegExp(r'^\d+$').hasMatch(appId)) return 'Game $appId';
    return appId;
  }

  /// Finds the BepInEx base directory (case-insensitive) directly under the game root.
  Future<String?> findBepInExBase(RemoteFileSystem fs, Game game) async {
    try {
      final entries = await fs.list(game.remotePath);
      for (final e in entries) {
        if (e.isDirectory && e.name.toLowerCase() == 'bepinex') return e.path;
      }
    } on RemoteOperationException {
      return null;
    }
    return null;
  }

  /// Finds the directory that holds UE4SS (`UE4SS.dll`, `dwmapi.dll`, `Mods/`).
  /// This can be the game root or a `UE4SS/` subfolder.
  Future<String?> findUe4ssBase(RemoteFileSystem fs, Game game) async {
    try {
      final entries = await fs.list(game.remotePath);
      final names = entries.map((e) => e.name.toLowerCase()).toSet();
      final dirs = entries.where((e) => e.isDirectory).toList();
      final ueDir = dirs.where((e) => e.name.toLowerCase() == 'ue4ss').toList();
      if (ueDir.isNotEmpty) {
        try {
          final sub = await fs.list(ueDir.first.path);
          if (sub.any((e) => e.name.toLowerCase() == 'ue4ss.dll' || e.name.toLowerCase() == 'mods')) {
            return ueDir.first.path;
          }
          // Some packages put the content in UE4SS/UE4SS/ or UE4SS/Mods directly.
          final nested = sub.where((e) => e.isDirectory && e.name.toLowerCase() == 'mods').toList();
          if (nested.isNotEmpty) return ueDir.first.path;
        } on RemoteOperationException {
          // Fall through.
        }
      }
      if (names.contains('ue4ss.dll') || names.contains('dwmapi.dll') || names.contains('mods')) {
        return game.remotePath;
      }
    } on RemoteOperationException {
      return null;
    }
    return null;
  }

  /// Finds the MelonLoader base directory, when present.
  Future<String?> findMelonLoaderBase(RemoteFileSystem fs, Game game) async {
    try {
      final entries = await fs.list(game.remotePath);
      for (final e in entries) {
        if (e.isDirectory && e.name.toLowerCase() == 'melonloader') return e.path;
      }
    } on RemoteOperationException {
      return null;
    }
    return null;
  }
}

class _ExecutableChoice {
  const _ExecutableChoice(this.entry, {required this.exclude});
  final RemoteEntry entry;
  final bool exclude;
}
