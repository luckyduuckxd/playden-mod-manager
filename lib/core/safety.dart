import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// Path and name validation shared by archive extraction, layout mapping and
/// remote operations. Everything here is pure and unit-testable.
class Safety {
  Safety._();

  /// Normalises an archive entry path to forward slashes with no leading `./`.
  ///
  /// Returns `null` for anything unsafe: absolute paths, drive letters, `..`
  /// traversal, NUL/control characters or empty names.
  static String? normalizeArchivePath(String raw) {
    var value = raw.replaceAll('\\', '/');
    if (value.contains('\u0000')) return null;
    if (RegExp(r'[\x00-\x1f\x7f]').hasMatch(value)) return null;
    while (value.startsWith('./')) {
      value = value.substring(2);
    }
    if (value.startsWith('/')) return null;
    if (RegExp(r'^[A-Za-z]:').hasMatch(value)) return null;
    final parts = <String>[];
    for (final segment in value.split('/')) {
      if (segment.isEmpty || segment == '.') continue;
      if (segment == '..') return null;
      parts.add(segment);
    }
    if (parts.isEmpty) return null;
    return parts.join('/');
  }

  /// Conservative filename segment for mod folders created on the remote.
  static String modFolderName(String input) {
    var value = input.replaceAll(RegExp(r'[^A-Za-z0-9._ -]'), '_').trim();
    value = value.replaceAll(RegExp(r'\.+$'), '');
    if (value.isEmpty) value = 'Mod';
    if (value == '.' || value == '..') value = 'Mod';
    return value;
  }

  /// True when [path] is an absolute normalised POSIX path and [root] is an
  /// ancestor-or-equal directory of it (no `..` escape).
  static bool isWithinRemote(String path, String root) {
    if (!p.posix.isAbsolute(path) || !p.posix.isAbsolute(root)) return false;
    final normalizedRoot = p.posix.normalize(root);
    final normalizedPath = p.posix.normalize(path);
    if (normalizedPath == normalizedRoot) return true;
    final prefix = normalizedRoot == '/' ? '/' : '$normalizedRoot/';
    return normalizedPath.startsWith(prefix);
  }

  /// Validates a user supplied remote installation directory under the game root.
  static String? normalizeRemoteSubdirectory(String input) {
    var value = input.trim().replaceAll('\\', '/');
    while (value.startsWith('/')) {
      value = value.substring(1);
    }
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    if (value.isEmpty) return null;
    final parts = <String>[];
    for (final segment in value.split('/')) {
      if (segment.isEmpty || segment == '.') continue;
      if (segment == '..' || RegExp(r'[\x00-\x1f\x7f]').hasMatch(segment)) return null;
      parts.add(segment);
    }
    if (parts.isEmpty) return null;
    return parts.join('/');
  }

  /// Rejects path strings that could escape a staging directory.
  static bool isSafeLocalRelative(String relative) => normalizeArchivePath(relative) == relative && relative.isNotEmpty;

  static String sha256Hex(List<int> bytes) => sha256.convert(bytes).toString();

  static Future<String> sha256File(String path) async {
    final digest = await sha256.bind(File(path).openRead()).first;
    return digest.toString();
  }

  static Future<String> sha256Bytes(Stream<List<int>> stream) async {
    final digest = await sha256.bind(stream).first;
    return digest.toString();
  }

  /// Encodes bytes as a lowercase hex string (used in tests/tools).
  static String hex(List<int> bytes) {
    final buffer = StringBuffer();
    for (final b in bytes) {
      buffer.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  static Uint8List? emptyBytes() => Uint8List(0);
}
