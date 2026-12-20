import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;
import 'package:playden_mod_manager/core/app_exception.dart';
import 'package:playden_mod_manager/core/app_paths.dart';
import 'package:playden_mod_manager/data/app_database.dart';
import 'package:playden_mod_manager/models/connection_config.dart';
import 'package:playden_mod_manager/models/remote_entry.dart';
import 'package:playden_mod_manager/services/logger.dart';
import 'package:playden_mod_manager/services/remote_file_system.dart';

/// Builds a zip archive on disk. Values may be:
/// * [String] or [List<int>] → regular file (0644 unless `modes` says otherwise)
/// * [ZipDir] → directory entry
/// * [ZipLink] → symlink entry
class ZipBuilder {
  ZipBuilder();

  Archive build(Map<String, Object> entries, {Map<String, int> modes = const {}}) {
    final archive = Archive();
    entries.forEach((name, value) {
      late ArchiveFile file;
      if (value is ZipDir) {
        file = ArchiveFile.directory(name);
      } else if (value is ZipLink) {
        file = ArchiveFile.symlink(name, value.target);
      } else if (value is String) {
        file = ArchiveFile.bytes(name, utf8.encode(value));
      } else if (value is List<int>) {
        file = ArchiveFile.bytes(name, value);
      } else {
        throw ArgumentError('Unsupported zip entry type: ${value.runtimeType}');
      }
      if (modes.containsKey(name)) file.mode = modes[name]!;
      archive.add(file);
    });
    return archive;
  }

  Future<File> write(String path, Map<String, Object> entries, {Map<String, int> modes = const {}}) async {
    final archive = build(entries, modes: modes);
    final bytes = ZipEncoder().encodeBytes(archive);
    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes);
    return file;
  }
}

class ZipDir {
  const ZipDir();
}

class ZipLink {
  const ZipLink(this.target);
  final String target;
}

class TestEnv {
  TestEnv(this.tempDir);

  final Directory tempDir;

  late AppPaths paths;
  late AppDatabase database;
  late AppLogger logger;

  static Future<TestEnv> create() async {
    final dir = await Directory.systemTemp.createTemp('playden_test_');
    final env = TestEnv(dir);
    AppDatabase.initPlatform();
    env.paths = AppPaths(p.join(dir.path, 'appdata'));
    await env.paths.ensureCreated();
    env.database = AppDatabase(env.paths.databaseFile);
    env.logger = AppLogger(env.paths.logFile);
    return env;
  }

  Future<void> dispose() async {
    await logger.flush();
    await database.close();
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {}
  }
}

/// Filesystem-backed fake of [RemoteFileSystem] mirrored onto a local temp
/// directory. Implements the same contract as the SFTP service and supports
/// failure injection for rollback tests.
class FakeRemoteFs implements RemoteFileSystem {
  FakeRemoteFs(this.rootDir);

  final Directory rootDir;
  bool connected = true;
  int uploads = 0;
  int replaces = 0;
  int removes = 0;
  int downloads = 0;

  String? failUploadPathContains;
  String? failReplacePathContains;
  String? failDownloadPathContains;
  final List<String> log = [];

  String _local(String remotePath) {
    final normalized = p.posix.normalize(remotePath);
    if (!normalized.startsWith('/')) throw RemoteOperationException('Relative remote path: $remotePath');
    return p.join(rootDir.path, normalized.substring(1));
  }

  void _check() {
    if (!connected) throw RemoteOperationException('Not connected.');
  }

  @override
  bool get isConnected => connected;

  @override
  Future<void> connect(ConnectionConfig config, ConnectionSecrets secrets) async {
    connected = true;
  }

  @override
  Future<void> disconnect() async {
    connected = false;
  }

  @override
  Future<List<RemoteEntry>> list(String path) async {
    _check();
    final dir = Directory(_local(path));
    if (!await dir.exists()) throw RemoteOperationException('Listing $path: path does not exist.');
    final result = <RemoteEntry>[];
    await for (final entity in dir.list(followLinks: false)) {
      final stat = await entity.stat();
      final type = stat.type == FileSystemEntityType.directory
          ? RemoteEntryType.directory
          : stat.type == FileSystemEntityType.link
              ? RemoteEntryType.link
              : stat.type == FileSystemEntityType.file
                  ? RemoteEntryType.file
                  : RemoteEntryType.other;
      result.add(RemoteEntry(
        name: p.basename(entity.path),
        path: p.posix.join(path, p.basename(entity.path)),
        type: type,
        size: stat.size,
        mode: stat.mode,
        modified: stat.modified,
      ));
    }
    result.sort((a, b) {
      if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return result;
  }

  @override
  Future<RemoteStat?> stat(String path) async {
    _check();
    final type = await FileSystemEntity.type(_local(path), followLinks: false);
    if (type == FileSystemEntityType.notFound) return null;
    final stat = await FileStat.stat(_local(path));
    return RemoteStat(
      path: path,
      type: type == FileSystemEntityType.directory
          ? RemoteEntryType.directory
          : type == FileSystemEntityType.link
              ? RemoteEntryType.link
              : type == FileSystemEntityType.file
                  ? RemoteEntryType.file
                  : RemoteEntryType.other,
      size: stat.size,
      mode: stat.mode,
      modified: stat.modified,
    );
  }

  @override
  Future<bool> exists(String path) async => (await stat(path)) != null;

  @override
  Future<List<String>> ensureDirectory(String path, {int mode = 0x1ed}) async {
    _check();
    final normalized = p.posix.normalize(path);
    final segments = normalized.split('/').where((s) => s.isNotEmpty).toList();
    final created = <String>[];
    var current = '';
    for (final segment in segments) {
      current = '$current/$segment';
      final dir = Directory(_local(current));
      if (!await dir.exists()) {
        await dir.create();
        created.add(current);
      }
    }
    return created;
  }

  @override
  Future<Uint8List> readBytes(String path, {int? maxBytes}) async {
    _check();
    final file = File(_local(path));
    if (!await file.exists()) throw RemoteOperationException('Reading $path: path does not exist.');
    final size = await file.length();
    if (maxBytes != null && size > maxBytes) {
      throw RemoteOperationException('File is too large to read into memory ($size bytes).');
    }
    return file.readAsBytes();
  }

  @override
  Future<void> writeBytes(String path, Uint8List bytes, {int mode = 0x1a4}) async {
    _check();
    final file = File(_local(path));
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes);
    await Process.run('chmod', [mode.toRadixString(8), file.path]);
  }

  @override
  Future<void> uploadFile(String localPath, String remotePath, {int mode = 0x1a4, void Function(int sent, int total)? onProgress}) async {
    _check();
    log.add('upload $remotePath');
    if (failUploadPathContains != null && remotePath.contains(failUploadPathContains!)) {
      throw RemoteOperationException('Injected upload failure for $remotePath');
    }
    final source = File(localPath);
    if (!await source.exists()) throw RemoteOperationException('Local file to upload does not exist: $localPath');
    final target = File(_local(remotePath));
    if (!await target.parent.exists()) throw RemoteOperationException('No such directory for upload: $remotePath');
    final bytes = await source.readAsBytes();
    await target.writeAsBytes(bytes);
    await Process.run('chmod', [mode.toRadixString(8), target.path]);
    uploads++;
    onProgress?.call(bytes.length, bytes.length);
  }

  @override
  Future<void> downloadFile(String remotePath, String localPath, {void Function(int received, int? total)? onProgress}) async {
    _check();
    log.add('download $remotePath');
    if (failDownloadPathContains != null && remotePath.contains(failDownloadPathContains!)) {
      throw RemoteOperationException('Injected download failure for $remotePath');
    }
    final source = File(_local(remotePath));
    if (!await source.exists()) throw RemoteOperationException('Downloading $remotePath: path does not exist.');
    final target = File(localPath);
    await target.parent.create(recursive: true);
    final bytes = await source.readAsBytes();
    await target.writeAsBytes(bytes);
    downloads++;
    onProgress?.call(bytes.length, bytes.length);
  }

  @override
  Future<void> setPermissions(String path, int mode) async {
    _check();
    final result = await Process.run('chmod', [mode.toRadixString(8), _local(path)]);
    if (result.exitCode != 0) throw RemoteOperationException('chmod failed for $path');
  }

  @override
  Future<void> rename(String oldPath, String newPath) async {
    _check();
    log.add('rename $oldPath -> $newPath');
    await File(_local(oldPath)).rename(_local(newPath));
  }

  @override
  Future<void> replaceWithTemp(String tempPath, String remotePath) async {
    _check();
    log.add('replace $remotePath');
    if (failReplacePathContains != null && remotePath.contains(failReplacePathContains!)) {
      throw RemoteOperationException('Injected replace failure for $remotePath');
    }
    final source = File(_local(tempPath));
    if (!await source.exists()) throw RemoteOperationException('Temp file missing: $tempPath');
    final target = File(_local(remotePath));
    await source.rename(target.path);
    replaces++;
  }

  @override
  Future<void> removeFile(String path) async {
    _check();
    log.add('remove $path');
    final file = File(_local(path));
    if (await file.exists()) {
      await file.delete();
      removes++;
    }
  }

  @override
  Future<bool> removeDirectoryIfEmpty(String path) async {
    _check();
    final dir = Directory(_local(path));
    if (!await dir.exists()) return false;
    if ((await dir.list(followLinks: false).toList()).isNotEmpty) return false;
    await dir.delete();
    return true;
  }

  @override
  Future<bool> isDirectoryEmpty(String path) async {
    final dir = Directory(_local(path));
    if (!await dir.exists()) return false;
    return (await dir.list(followLinks: false).toList()).isEmpty;
  }

  // ---- test helpers -------------------------------------------------------
  String remoteFile(String remotePath) => _local(remotePath);
  Future<File> seedFile(String remotePath, List<int> bytes, {int mode = 0x1a4}) async {
    final file = File(_local(remotePath));
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes);
    await Process.run('chmod', [mode.toRadixString(8), file.path]);
    return file;
  }

  Future<String> readRemoteString(String remotePath) => File(_local(remotePath)).readAsString();
  Future<int> modeOf(String remotePath) async => (await FileStat.stat(_local(remotePath))).mode & 0x1ff;
}
