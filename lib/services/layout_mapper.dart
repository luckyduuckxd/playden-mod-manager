import 'package:path/path.dart' as p;

import '../core/safety.dart';
import '../models/archive_models.dart';
import '../models/game.dart';

class MappedFile {
  const MappedFile({
    required this.staged,
    required this.remotePath,
    required this.executable,
    required this.reason,
    required this.relativeToGame,
  });

  final StagedFile staged;
  final String remotePath;

  /// True for files that need a Unix execute bit (.exe, .sh, .run, .bin).
  final bool executable;

  /// Why this destination / permission class was chosen.
  final String reason;

  /// Remote path relative to the game root (for display and safety checks).
  final String relativeToGame;
}

class LayoutMapping {
  const LayoutMapping({
    required this.loader,
    required this.files,
    required this.installRoot,
    required this.description,
    required this.warnings,
    required this.skippedMetadata,
  });

  final ModLoaderType loader;
  final List<MappedFile> files;

  /// Primary remote directory shown to the user (metadata; files may also live in the game root).
  final String installRoot;
  final String description;
  final List<String> warnings;
  final List<String> skippedMetadata;
}

/// Maps extracted archive files to remote destinations for a specific loader.
///
/// Pure and deterministic so the plan can be previewed and unit tested without
/// touching a PS5 or local staging files.
class LayoutMapper {
  static const Set<String> _metadataNames = {
    'manifest.json',
    'readme.md',
    'readme.txt',
    'changelog.md',
    'changelog.txt',
    'icon.png',
    'icon.jpg',
  };

  static const Set<String> _bepMeaningfulRoots = {
    'bepinex',
    'plugins',
    'config',
    'patchers',
    'core',
    'interop',
    'cache',
  };

  static const Set<String> _ue4ssPackRootFiles = {
    'ue4ss.dll',
    'dwmapi.dll',
    'ue4ss-settings.ini',
    'xinput1_3.dll',
    'ue4ss.lua',
  };

  static const Set<String> _executableExtensions = {'.exe', '.sh', '.run', '.bin'};

  static bool isExecutablePath(String path) {
    final lower = path.toLowerCase();
    return _executableExtensions.any(lower.endsWith);
  }

  static bool _isMetadata(String path, bool skipMetadata) {
    if (!skipMetadata) return false;
    if (path.contains('/')) return false;
    return _metadataNames.contains(path.toLowerCase());
  }

  /// Chooses the layout strategy for a package on a game.
  static ModLoaderType chooseLoader({
    required Game game,
    required ModLoaderType? gameLoader,
    required ArchiveMarkers markers,
    required String packageName,
  }) {
    if (gameLoader != null) {
      if (gameLoader.isBepInEx) return gameLoader;
      if (gameLoader == ModLoaderType.ue4ss) return ModLoaderType.ue4ss;
      if (gameLoader == ModLoaderType.melonLoader) return ModLoaderType.melonLoader;
    }
    // Installing a loader pack itself on a game that has no loader yet.
    if (markers.looksLikeBepInExPack && game.engine == GameEngine.unityIl2cpp) {
      return ModLoaderType.bepInExIl2Cpp;
    }
    if (markers.looksLikeBepInExPack) return ModLoaderType.bepInEx;
    if (markers.looksLikeUe4ssPack && (game.engine == GameEngine.unreal || markers.hasUe4ssMarkers)) {
      return ModLoaderType.ue4ss;
    }
    return ModLoaderType.manual;
  }

  /// Maps [archive] files into [game] using [loader].
  static LayoutMapping map({
    required Game game,
    required ModLoaderType loader,
    required ExtractedArchive archive,
    required String packageNamespace,
    required String packageName,
    String? bepInExBase,
    String? ue4ssBase,
    String? melonLoaderBase,
    String? manualSubdir,
    bool skipMetadata = true,
  }) {
    final warnings = <String>[];
    final normalized = <_RelFile>[];
    for (final f in archive.files) {
      normalized.add(_RelFile(f, f.archivePath));
    }
    if (normalized.isEmpty) {
      return LayoutMapping(
        loader: loader,
        files: const [],
        installRoot: game.remotePath,
        description: 'No files to install.',
        warnings: const ['Archive contains no installable files.'],
        skippedMetadata: const [],
      );
    }

    final stripped = _stripWrapper(normalized, loader, archive.markers);
    final modFolder = Safety.modFolderName(packageName);

    final mapped = <MappedFile>[];
    final metadata = <String>[];
    final modRoot = p.posix.normalize(game.remotePath);
    final bepBase = p.posix.normalize(bepInExBase ?? p.posix.join(modRoot, 'BepInEx'));
    final ueBase = p.posix.normalize(ue4ssBase ?? p.posix.join(modRoot, 'UE4SS'));
    final melonBase = p.posix.normalize(melonLoaderBase ?? p.posix.join(modRoot, 'MelonLoader'));

    String decoded(StagedFile f) => f.archivePath;
    for (final rel in stripped) {
      final path = rel.path;
      if (_isMetadata(path, skipMetadata)) {
        metadata.add(path);
        continue;
      }
      String target;
      String reason;
      switch (loader) {
        case ModLoaderType.bepInEx:
        case ModLoaderType.bepInExMono:
        case ModLoaderType.bepInExIl2Cpp:
          final segments = path.split('/');
          final first = segments.first.toLowerCase();
          if (first == 'bepinex') {
            final rest = segments.skip(1).join('/');
            if (rest.isEmpty) {
              metadata.add(path);
              continue;
            }
            target = p.posix.join(bepBase, rest);
            reason = 'BepInEx folder → BepInEx base directory';
          } else if (const {'plugins', 'config', 'patchers', 'core', 'interop', 'cache'}.contains(first)) {
            target = p.posix.join(bepBase, path);
            reason = 'BepInEx $first folder → BepInEx base directory';
          } else if (archive.markers.looksLikeBepInExPack && _isBepInExPackRootEntry(segments)) {
            target = p.posix.join(modRoot, path);
            reason = 'BepInEx loader pack file → game root';
          } else if (first == 'dotnet' && archive.markers.looksLikeBepInExPack) {
            target = p.posix.join(modRoot, path);
            reason = 'BepInEx loader pack runtime → game root';
          } else {
            target = p.posix.join(bepBase, 'plugins', modFolder, path);
            reason = 'Mod file → BepInEx plugins/$modFolder';
          }
        case ModLoaderType.ue4ss:
          final segments = path.split('/');
          final first = segments.first.toLowerCase();
          if (first == 'mods') {
            final rest = segments.skip(1).join('/');
            if (rest.isEmpty) {
              metadata.add(path);
              continue;
            }
            target = p.posix.join(ueBase, 'Mods', rest);
            reason = 'Mods folder → UE4SS/Mods';
          } else if (first == 'ue4ss') {
            final rest = segments.skip(1).join('/');
            if (rest.isEmpty) {
              metadata.add(path);
              continue;
            }
            target = p.posix.join(ueBase, rest);
            reason = 'UE4SS folder → UE4SS base directory';
          } else if (archive.markers.looksLikeUe4ssPack && _ue4ssPackRootFiles.contains(first) && segments.length == 1) {
            target = p.posix.join(ueBase, path);
            reason = 'UE4SS loader file → UE4SS base directory';
          } else {
            target = p.posix.join(ueBase, 'Mods', modFolder, path);
            reason = 'Mod file → UE4SS/Mods/$modFolder';
          }
        case ModLoaderType.melonLoader:
          final segments = path.split('/');
          final first = segments.first.toLowerCase();
          if (const {'mods', 'plugins', 'userdata', 'melonloader'}.contains(first)) {
            target = p.posix.join(modRoot, path);
            reason = 'MelonLoader $first folder → game root';
          } else {
            target = p.posix.join(modRoot, 'Mods', modFolder, path);
            reason = 'Mod file → MelonLoader Mods/$modFolder';
          }
        case ModLoaderType.manual:
          final override = manualSubdir == null ? null : Safety.normalizeRemoteSubdirectory(manualSubdir);
          final base = override == null ? p.posix.join(modRoot, modFolder) : p.posix.join(modRoot, override);
          target = p.posix.join(base, path);
          reason = override == null
              ? 'Manual layout → dedicated folder $modFolder'
              : 'Manual layout → chosen folder $override';
      }

      target = p.posix.normalize(target);
      if (!Safety.isWithinRemote(target, modRoot)) {
        warnings.add('Skipped "${decoded(rel.file)}" because it would be placed outside the game folder.');
        continue;
      }
      final executable = isExecutablePath(path);
      if (rel.file.hasUnixExecutableBit && !executable) {
        warnings.add('Archive execute bit on "${decoded(rel.file)}" is ignored because it is not a required executable.');
      }
      mapped.add(MappedFile(
        staged: rel.file,
        remotePath: target,
        executable: executable,
        reason: reason,
        relativeToGame: p.posix.relative(target, from: modRoot),
      ));
    }

    if (metadata.isNotEmpty) {
      warnings.add('Skipped package metadata (not installed): ${metadata.join(', ')}');
    }
    if (mapped.isEmpty) {
      return LayoutMapping(
        loader: loader,
        files: const [],
        installRoot: modRoot,
        description: 'Nothing to install.',
        warnings: [...warnings, 'No installable files remained after applying the layout.'],
        skippedMetadata: metadata,
      );
    }

    // ---- Layout specific compatibility warnings ---------------------------
    final m = archive.markers;
    switch (loader) {
      case ModLoaderType.bepInEx:
      case ModLoaderType.bepInExMono:
      case ModLoaderType.bepInExIl2Cpp:
        if (loader == ModLoaderType.bepInExIl2Cpp && m.hasMonoBepInExMarker && !m.hasIl2CppBepInExMarker) {
          warnings.add('This package looks like a Mono BepInEx build, but the game uses IL2CPP. Install the IL2CPP (BepInEx 6 / Il2CppInterop) build instead.');
        }
        if (loader == ModLoaderType.bepInExMono && m.hasIl2CppBepInExMarker) {
          warnings.add('This package contains IL2CPP BepInEx components, but the game uses Unity Mono. Install the Mono build instead.');
        }
        if (loader == ModLoaderType.bepInEx && m.looksLikeBepInExPack && m.hasMonoBepInExMarker) {
          warnings.add('This BepInEx pack is for Unity Mono games; double-check the variant matches the game engine.');
        }
        if (game.engine == GameEngine.unityIl2cpp && !m.looksLikeBepInExPack) {
          warnings.add('IL2CPP games need mods built against Il2CppInterop; Mono mods will not load.');
        }
        if (game.engine != GameEngine.unityMono && game.engine != GameEngine.unityIl2cpp && !m.looksLikeBepInExPack) {
          warnings.add('BepInEx is a Unity mod loader; this game was detected as ${game.engine.shortLabel}. Verify the mod supports it.');
        }
      case ModLoaderType.ue4ss:
        if (m.looksLikeBepInExPack) {
          warnings.add('This package is a BepInEx pack, not a UE4SS mod. Check the mod loader required by this game.');
        }
        if (game.engine != GameEngine.unreal) {
          warnings.add('UE4SS only works with Unreal Engine games; this game was detected as ${game.engine.shortLabel}.');
        }
        if (ue4ssBase == null && (game.loaderManual && game.loaders.contains(ModLoaderType.ue4ss))) {
          warnings.add('UE4SS base directory could not be located; files will be placed in ${p.posix.join(modRoot, 'UE4SS')}.');
        }
      case ModLoaderType.melonLoader:
        if (m.looksLikeBepInExPack || m.looksLikeUe4ssPack) {
          warnings.add('This package is a BepInEx/UE4SS package, not a MelonLoader mod.');
        }
        if (game.engine != GameEngine.unityMono && game.engine != GameEngine.unityIl2cpp) {
          warnings.add('MelonLoader is a Unity mod loader; this game was detected as ${game.engine.shortLabel}.');
        }
      case ModLoaderType.manual:
        warnings.add('No matching mod loader was detected for this game. Files are placed in a dedicated folder; the mod will probably not load until a loader is installed or you choose a custom directory.');
    }

    final installRoot = _commonInstallRoot(mapped, modRoot, loader, bepBase, ueBase, melonBase, modFolder, manualSubdir);
    final description = _describe(loader, mapped, modRoot, bepBase, ueBase, modFolder);

    return LayoutMapping(
      loader: loader,
      files: mapped,
      installRoot: installRoot,
      description: description,
      warnings: warnings,
      skippedMetadata: metadata,
    );
  }

  static bool _isBepInExPackRootEntry(List<String> segments) {
    final first = segments.first.toLowerCase();
    if (const {'winhttp.dll', 'doorstop_config.ini', '.doorstop_version', 'dotnet'}.contains(first)) return true;
    return false;
  }

  /// Removes a single wrapper directory that is not meaningful to the loader.
  static List<_RelFile> _stripWrapper(List<_RelFile> files, ModLoaderType loader, ArchiveMarkers markers) {
    final tops = <String>{};
    for (final f in files) {
      final segments = f.path.split('/');
      if (segments.length == 1) return files; // a file directly at archive root
      tops.add(segments.first.toLowerCase());
      if (tops.length > 1) return files;
    }
    if (tops.length != 1) return files;
    final top = tops.single;
    final meaningful = switch (loader) {
      ModLoaderType.bepInEx || ModLoaderType.bepInExMono || ModLoaderType.bepInExIl2Cpp => _bepMeaningfulRoots.contains(top) || top == 'dotnet',
      ModLoaderType.ue4ss => top == 'mods' || top == 'ue4ss' || _ue4ssPackRootFiles.contains(top),
      ModLoaderType.melonLoader => const {'mods', 'plugins', 'userdata', 'melonloader'}.contains(top),
      ModLoaderType.manual => false,
    };
    if (meaningful) return files;
    final stripped = <_RelFile>[];
    for (final f in files) {
      final idx = f.path.indexOf('/');
      final rest = f.path.substring(idx + 1);
      if (rest.isEmpty) continue;
      stripped.add(_RelFile(f.file, rest));
    }
    return stripped;
  }

  static String _commonInstallRoot(
    List<MappedFile> files,
    String modRoot,
    ModLoaderType loader,
    String bepBase,
    String ueBase,
    String melonBase,
    String modFolder,
    String? manualSubdir,
  ) {
    if (loader == ModLoaderType.bepInEx || loader == ModLoaderType.bepInExMono || loader == ModLoaderType.bepInExIl2Cpp) {
      final pluginPrefix = p.posix.join(bepBase, 'plugins', modFolder);
      if (files.every((f) => f.remotePath == pluginPrefix || f.remotePath.startsWith('$pluginPrefix/'))) {
        return pluginPrefix;
      }
      return bepBase;
    }
    if (loader == ModLoaderType.ue4ss) {
      final prefix = p.posix.join(ueBase, 'Mods', modFolder);
      if (files.every((f) => f.remotePath == prefix || f.remotePath.startsWith('$prefix/'))) return prefix;
      return ueBase;
    }
    if (loader == ModLoaderType.melonLoader) {
      final prefix = p.posix.join(modRoot, 'Mods', modFolder);
      if (files.every((f) => f.remotePath == prefix || f.remotePath.startsWith('$prefix/'))) return prefix;
      return modRoot;
    }
    final override = manualSubdir == null ? null : Safety.normalizeRemoteSubdirectory(manualSubdir);
    return override == null ? p.posix.join(modRoot, modFolder) : p.posix.join(modRoot, override);
  }

  static String _describe(ModLoaderType loader, List<MappedFile> files, String modRoot, String bepBase, String ueBase, String modFolder) {
    return switch (loader) {
      ModLoaderType.bepInEx || ModLoaderType.bepInExMono || ModLoaderType.bepInExIl2Cpp =>
        'BepInEx layout: files are placed under ${bepBase.replaceFirst(modRoot, '<game>')}; package files go to plugins/$modFolder.',
      ModLoaderType.ue4ss =>
        'UE4SS layout: mods are placed under ${ueBase.replaceFirst(modRoot, '<game>')}/Mods; Lua mods go to Mods/$modFolder.',
      ModLoaderType.melonLoader =>
        'MelonLoader layout: mods are placed in <game>/Mods (package files in Mods/$modFolder).',
      ModLoaderType.manual =>
        'Manual layout: files are placed in a dedicated folder inside the game directory.',
    };
  }
}

class _RelFile {
  const _RelFile(this.file, this.path);
  final StagedFile file;
  final String path;
}
