import 'dart:typed_data';

import '../models/connection_config.dart';
import '../models/remote_entry.dart';

/// Platform-independent remote filesystem contract used by all mod logic.
///
/// The real implementation is SFTP; tests can supply an in-memory or local
/// SFTP-backed implementation without touching UI or install code.
abstract class RemoteFileSystem {
  bool get isConnected;

  Future<void> connect(ConnectionConfig config, ConnectionSecrets secrets);
  Future<void> disconnect();

  Future<List<RemoteEntry>> list(String path);
  Future<RemoteStat?> stat(String path);
  Future<bool> exists(String path);

  /// Creates [path] (and parents) if needed. Returns the directories that were created.
  Future<List<String>> ensureDirectory(String path, {int mode = 0x1ed});

  Future<Uint8List> readBytes(String path, {int? maxBytes});
  Future<void> writeBytes(String path, Uint8List bytes, {int mode = 0x1a4});
  Future<void> uploadFile(String localPath, String remotePath, {int mode = 0x1a4, void Function(int sent, int total)? onProgress});
  Future<void> downloadFile(String remotePath, String localPath, {void Function(int received, int? total)? onProgress});

  Future<void> setPermissions(String path, int mode);
  Future<void> rename(String oldPath, String newPath);

  /// Replaces [remotePath] with already-uploaded [tempPath] as safely as the server allows.
  Future<void> replaceWithTemp(String tempPath, String remotePath);

  Future<void> removeFile(String path);

  /// Removes a directory only when empty. Returns true if removed.
  Future<bool> removeDirectoryIfEmpty(String path);

  /// Returns true when the directory has no entries. Returns false if missing or non-empty.
  Future<bool> isDirectoryEmpty(String path);
}

/// Local file that backs up a remote file before modification.
class RemoteWriteException implements Exception {
  RemoteWriteException(this.message);
  final String message;
  @override
  String toString() => message;
}
