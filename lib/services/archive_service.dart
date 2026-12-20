import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' as arc;
import 'package:archive/archive_io.dart' as arc_io;
import 'package:path/path.dart' as p;

import '../core/app_exception.dart';
import '../core/safety.dart';
import '../models/archive_models.dart';
import 'logger.dart';

class ArchiveLimits {
  const ArchiveLimits({
    this.maxArchiveBytes = 512 * 1024 * 1024,
    this.maxFileBytes = 256 * 1024 * 1024,
    this.maxTotalBytes = 1536 * 1024 * 1024,
    this.maxEntries = 20000,
    this.maxCompressionRatio = 200,
  });

  final int maxArchiveBytes;
  final int maxFileBytes;
  final int maxTotalBytes;
  final int maxEntries;
  final int maxCompressionRatio;
}

/// Safely extracts zip archives into an isolated staging directory.
///
/// Protections: zip-bomb limits (entry count, per-file and total uncompressed
/// size, overall compression ratio), path traversal/absolute/drive-letter
/// rejection, symlink entries are skipped, control characters rejected, and
/// every output path is verified to be inside the staging directory.
class ArchiveService {
  ArchiveService(this._logger, {this.limits = const ArchiveLimits()});

  final AppLogger _logger;
  final ArchiveLimits limits;

  Future<ExtractedArchive> extract(String archivePath, String destinationDir) async {
    final archiveFile = File(archivePath);
    if (!await archiveFile.exists()) {
      throw ArchiveException('Archive not found: $archivePath');
    }
    final compressedSize = await archiveFile.length();
    if (compressedSize == 0) throw ArchiveException('Archive is empty.');
    if (compressedSize > limits.maxArchiveBytes) {
      throw ArchiveException('Archive is larger than the ${(limits.maxArchiveBytes / 1024 / 1024).round()} MB safety limit.');
    }

    final destination = Directory(destinationDir);
    if (await destination.exists()) {
      await destination.delete(recursive: true);
    }
    await destination.create(recursive: true);
    final destinationCanonical = await destination.resolveSymbolicLinks();

    arc.Archive? archive;
    arc_io.InputFileStream? input;
    final files = <StagedFile>[];
    final skipped = <String>[];
    final warnings = <String>[];
    var totalBytes = 0;

    // Reject non-zip files cheaply before decoding: a zip must start with a
    // local file header (or an empty-archive marker) and end with an EOCD record.
    if (!await _hasZipSignature(archiveFile, compressedSize)) {
      throw ArchiveException('The file is not a valid zip archive.');
    }

    try {
      input = arc_io.InputFileStream(archivePath);
      try {
        archive = arc.ZipDecoder().decodeStream(input);
      } on arc.ArchivePasswordException {
        throw ArchiveException('Password-protected archives are not supported.');
      } on arc.ArchiveException catch (e) {
        throw ArchiveException('The file is not a valid zip archive: ${e.message}');
      } catch (e) {
        throw ArchiveException('The file is not a valid zip archive.', details: e.toString());
      }

      if (archive.length > limits.maxEntries) {
        throw ArchiveException('Archive contains too many entries (${archive.length}); the limit is ${limits.maxEntries}.');
      }

      // First pass: validate names and declared sizes before writing anything.
      var declaredTotal = 0;
      var fileEntries = 0;
      for (final entry in archive.files) {
        final normalized = Safety.normalizeArchivePath(entry.name);
        if (normalized == null) {
          if (entry.isDirectory && Safety.normalizeArchivePath('${entry.name}x') != null) {
            // Harmless root entry like "/" — skip quietly.
            continue;
          }
          throw ArchiveException('Unsafe archive entry rejected: "${entry.name}" (path traversal or invalid name).');
        }
        if (entry.isDirectory) continue;
        if (entry.isSymbolicLink) {
          skipped.add('${entry.name} (symbolic link)');
          continue;
        }
        if (!entry.isFile) {
          skipped.add('${entry.name} (unsupported entry type)');
          continue;
        }
        if (entry.size < 0 || entry.size > limits.maxFileBytes) {
          throw ArchiveException('"${entry.name}" exceeds the per-file size limit or has an invalid size.');
        }
        declaredTotal += entry.size;
        if (declaredTotal > limits.maxTotalBytes) {
          throw ArchiveException('Archive expands beyond the ${(limits.maxTotalBytes / 1024 / 1024).round()} MB total size limit.');
        }
        fileEntries++;
      }
      if (fileEntries == 0) {
        throw ArchiveException('Archive does not contain any files.');
      }
      if (compressedSize > 0 && declaredTotal / compressedSize > limits.maxCompressionRatio) {
        throw ArchiveException('Archive has a suspicious compression ratio (${(declaredTotal / compressedSize).toStringAsFixed(0)}:1) and was rejected.');
      }

      // Second pass: extract with byte-level enforcement.
      for (final entry in archive.files) {
        if (entry.isDirectory || entry.isSymbolicLink || !entry.isFile) continue;
        final normalized = Safety.normalizeArchivePath(entry.name)!;
        if (!Safety.isSafeLocalRelative(normalized)) {
          throw ArchiveException('Unsafe archive entry rejected: "${entry.name}".');
        }
        final targetPath = p.joinAll([destination.path, ...normalized.split('/')]);
        if (!p.isWithin(destination.path, targetPath)) {
          throw ArchiveException('Unsafe archive entry rejected: "${entry.name}".');
        }
        Uint8List? bytes;
        try {
          bytes = entry.readBytes();
        } on arc.ArchiveException catch (e) {
          throw ArchiveException('Could not extract "${entry.name}": ${e.message}');
        } catch (e) {
          throw ArchiveException('Could not extract "${entry.name}".', details: e.toString());
        }
        if (bytes == null) {
          throw ArchiveException('Could not decompress "${entry.name}" (unsupported compression or encrypted entry).');
        }
        if (bytes.length != entry.size) {
          throw ArchiveException('Size mismatch while extracting "${entry.name}" — archive may be corrupt or a zip bomb.');
        }
        if (entry.crc32 != null && arc.getCrc32(bytes) != entry.crc32) {
          throw ArchiveException('CRC mismatch while extracting "${entry.name}" — the archive is corrupt.');
        }
        totalBytes += bytes.length;
        if (totalBytes > limits.maxTotalBytes) {
          throw ArchiveException('Archive expands beyond the total size limit while extracting.');
        }
        final target = File(targetPath);
        await target.parent.create(recursive: true);
        // Final containment check after directories exist.
        final resolvedParent = await target.parent.resolveSymbolicLinks();
        if (!p.isWithin(destinationCanonical, resolvedParent) && resolvedParent != destinationCanonical) {
          throw ArchiveException('Unsafe archive entry rejected: "${entry.name}".');
        }
        await target.writeAsBytes(bytes, flush: false);

        final permissions = entry.unixPermissions & 0x1ff;
        final hasUnixMode = permissions != 0;
        files.add(StagedFile(
          archivePath: normalized,
          localPath: targetPath,
          size: bytes.length,
          sha256: Safety.sha256Hex(bytes),
          hasUnixExecutableBit: hasUnixMode && (permissions & 0x49) != 0,
          unixMode: hasUnixMode ? permissions : 0x1a4,
        ));
      }
    } finally {
      try {
        for (final entry in archive?.files ?? const <arc.ArchiveFile>[]) {
          await entry.close();
        }
      } catch (_) {}
      try {
        await input?.close();
      } catch (_) {}
    }

    final markers = _inspect(files);
    warnings.addAll(_warningsFor(markers, files, skipped));
    _logger.info('archive', 'Extracted ${files.length} files (${(totalBytes / 1024).toStringAsFixed(0)} KB) from ${p.basename(archivePath)}'
        '${markers.manifestName != null ? ' — manifest ${markers.manifestName} ${markers.manifestVersion ?? ''}' : ''}.');
    return ExtractedArchive(
      archivePath: archivePath,
      extractionDir: destination.path,
      files: files,
      markers: markers,
      skippedEntries: skipped,
      warnings: warnings,
      totalUncompressedBytes: totalBytes,
    );
  }

  Future<bool> _hasZipSignature(File file, int length) async {
    if (length < 22) return false;
    final raf = await file.open();
    try {
      final head = await raf.read(4);
      final headOk = head.length == 4 &&
          head[0] == 0x50 &&
          head[1] == 0x4b &&
          ((head[2] == 0x03 && head[3] == 0x04) || (head[2] == 0x05 && head[3] == 0x06) || (head[2] == 0x07 && head[3] == 0x08));
      if (!headOk) return false;
      final tailLength = length < 66560 ? length : 66560;
      await raf.setPosition(length - tailLength);
      final tail = await raf.read(tailLength);
      // End of central directory signature: 50 4b 05 06 (zip64 uses 50 4b 06 06).
      for (var i = tail.length - 22; i >= 0; i--) {
        if (tail[i] == 0x50 && tail[i + 1] == 0x4b && tail[i + 2] == 0x05 && tail[i + 3] == 0x06) return true;
        if (tail[i] == 0x50 && tail[i + 1] == 0x4b && tail[i + 2] == 0x06 && tail[i + 3] == 0x06) return true;
      }
      return false;
    } finally {
      await raf.close();
    }
  }

  ArchiveMarkers _inspect(List<StagedFile> files) {
    bool hasBepInExTop = false;
    bool hasBepInExCoreDll = false;
    bool hasIl2Cpp = false;
    bool hasMono = false;
    bool hasUe4ssMods = false;
    bool hasUe4ssMarkers = false;
    bool hasLua = false;
    bool hasExe = false;
    bool hasScript = false;
    bool hasDll = false;
    bool hasManifest = false;
    String? manifestName;
    String? manifestVersion;
    final topFolders = <String>{};

    // Markers can be behind a single wrapper directory; check by suffix.
    for (final file in files) {
      final path = file.archivePath;
      final lower = path.toLowerCase();
      final segments = lower.split('/');
      final base = segments.last;
      if (segments.length > 1) topFolders.add(segments.first);
      if (lower.endsWith('.dll')) hasDll = true;
      if (lower.endsWith('.lua')) hasLua = true;
      if (lower.endsWith('.exe')) hasExe = true;
      if (lower.endsWith('.bat') || lower.endsWith('.cmd') || lower.endsWith('.ps1') || lower.endsWith('.vbs') || lower.endsWith('.sh')) {
        hasScript = true;
      }
      final hasBepInExSegment = segments.contains('bepinex');
      if (hasBepInExSegment && path.length <= 64) hasBepInExTop = true;
      if (hasBepInExSegment && base == 'bepinex.dll') hasBepInExCoreDll = true;
      if (hasBepInExSegment &&
          (base.contains('il2cpp') || base.contains('interop') || base == 'bepinex.unity.il2cpp.dll')) {
        hasIl2Cpp = true;
      }
      if (hasBepInExSegment && (base == 'bepinex.preloader.dll' || base == 'bepinex.dll')) hasMono = true;
      if (segments.contains('mods') && (hasLua || base.endsWith('.dll'))) hasUe4ssMods = true;
      if (base == 'ue4ss.dll' || base == 'dwmapi.dll' || base == 'ue4ss-settings.ini' || base == 'ue4ss.lua' || base == 'xinput1_3.dll') {
        hasUe4ssMarkers = true;
      }
      if (base == 'manifest.json' && segments.length <= 3) {
        hasManifest = true;
        try {
          final size = File(file.localPath).lengthSync();
          if (size <= 256 * 1024) {
            final json = jsonDecode(File(file.localPath).readAsStringSync());
            if (json is Map) {
              manifestName = json['name'] as String? ?? manifestName;
              manifestVersion = json['version_number'] as String? ?? json['version'] as String? ?? manifestVersion;
            }
          }
        } catch (_) {
          // A malformed manifest only disables the name check.
        }
      }
    }

    return ArchiveMarkers(
      hasManifestJson: hasManifest,
      hasBepInExTopLevel: hasBepInExTop,
      hasBepInExCoreDll: hasBepInExCoreDll,
      hasIl2CppBepInExMarker: hasIl2Cpp || (hasBepInExCoreDll && hasUe4ssMarkers == false && _hasIl2CppHint(files)),
      hasMonoBepInExMarker: hasMono && !hasIl2Cpp,
      hasUe4ssModsFolder: hasUe4ssMods,
      hasUe4ssMarkers: hasUe4ssMarkers,
      hasLuaFiles: hasLua,
      hasExecutableFiles: hasExe,
      hasScriptFiles: hasScript,
      hasDllFiles: hasDll,
      looksLikeBepInExPack: hasBepInExCoreDll || (hasBepInExTop && hasDll && files.any((f) => f.archivePath.toLowerCase().contains('winhttp.dll') || f.archivePath.toLowerCase().contains('doorstop_config.ini'))),
      looksLikeUe4ssPack: hasUe4ssMarkers || hasUe4ssMods,
      archiveTopFolders: topFolders.toList()..sort(),
      manifestName: manifestName,
      manifestVersion: manifestVersion,
    );
  }

  bool _hasIl2CppHint(List<StagedFile> files) {
    return files.any((f) {
      final lower = f.archivePath.toLowerCase();
      return lower.contains('il2cppinterop') || lower.contains('bepinex.unity.il2cpp') || lower.contains('interop.dll');
    });
  }

  List<String> _warningsFor(ArchiveMarkers m, List<StagedFile> files, List<String> skipped) {
    final warnings = <String>[];
    for (final s in skipped) {
      warnings.add('Skipped unsafe or unsupported archive entry: $s');
    }
    if (m.hasScriptFiles) {
      warnings.add('This archive contains scripts (.bat/.cmd/.ps1/.sh/.vbs). They are stored as files only and will never be executed.');
    }
    if (m.hasExecutableFiles && !m.looksLikeBepInExPack && !m.looksLikeUe4ssPack) {
      warnings.add('This archive contains .exe files. Check that they are legitimate game components before enabling the mod.');
    }
    if (files.any((f) => f.hasUnixExecutableBit)) {
      warnings.add('Archive marks some files as executable; the install plan lists every permission change.');
    }
    return warnings;
  }
}
