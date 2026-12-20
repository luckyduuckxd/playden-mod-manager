class StagedFile {
  const StagedFile({
    required this.archivePath,
    required this.localPath,
    required this.size,
    required this.sha256,
    required this.hasUnixExecutableBit,
    required this.unixMode,
  });

  /// Normalised path inside the archive (forward slashes, no leading slash).
  final String archivePath;
  final String localPath;
  final int size;
  final String sha256;
  final bool hasUnixExecutableBit;
  final int unixMode;
}

/// Markers found while inspecting an extracted archive. These drive the layout
/// mapper and compatibility warnings; they never execute archive content.
class ArchiveMarkers {
  const ArchiveMarkers({
    this.hasManifestJson = false,
    this.hasBepInExTopLevel = false,
    this.hasBepInExCoreDll = false,
    this.hasIl2CppBepInExMarker = false,
    this.hasMonoBepInExMarker = false,
    this.hasUe4ssModsFolder = false,
    this.hasUe4ssMarkers = false,
    this.hasLuaFiles = false,
    this.hasExecutableFiles = false,
    this.hasScriptFiles = false,
    this.hasDllFiles = false,
    this.looksLikeBepInExPack = false,
    this.looksLikeUe4ssPack = false,
    this.archiveTopFolders = const [],
    this.manifestName,
    this.manifestVersion,
  });

  final bool hasManifestJson;
  final bool hasBepInExTopLevel;
  final bool hasBepInExCoreDll;
  final bool hasIl2CppBepInExMarker;
  final bool hasMonoBepInExMarker;
  final bool hasUe4ssModsFolder;
  final bool hasUe4ssMarkers;
  final bool hasLuaFiles;
  final bool hasExecutableFiles;
  final bool hasScriptFiles;
  final bool hasDllFiles;
  final bool looksLikeBepInExPack;
  final bool looksLikeUe4ssPack;
  final List<String> archiveTopFolders;
  final String? manifestName;
  final String? manifestVersion;
}

class ExtractedArchive {
  const ExtractedArchive({
    required this.archivePath,
    required this.extractionDir,
    required this.files,
    required this.markers,
    required this.skippedEntries,
    required this.warnings,
    required this.totalUncompressedBytes,
  });

  final String archivePath;
  final String extractionDir;
  final List<StagedFile> files;
  final ArchiveMarkers markers;
  final List<String> skippedEntries;
  final List<String> warnings;
  final int totalUncompressedBytes;
}
