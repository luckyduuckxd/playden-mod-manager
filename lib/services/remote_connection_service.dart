import 'package:flutter/foundation.dart';

import '../models/connection_config.dart';
import '../models/remote_entry.dart';
import 'ftp_service.dart';
import 'logger.dart';
import 'remote_file_system.dart';
import 'sftp_service.dart';

/// Facade that owns both protocol backends and routes every operation to the
/// one selected by [ConnectionConfig.protocol] (SFTP over SSH or plain FTP).
/// Exposes a single connection state to the UI and controllers.
class RemoteConnectionService extends ChangeNotifier implements RemoteFileSystem {
  RemoteConnectionService(
    AppLogger logger, {
    SftpService? sftp,
    FtpService? ftp,
  })  : _sftp = sftp ?? SftpService(logger),
        _ftp = ftp ?? FtpService(logger) {
    _sftp.addListener(_onBackendChanged);
    _ftp.addListener(_onBackendChanged);
  }

  final SftpService _sftp;
  final FtpService _ftp;
  ConnectionProtocol _protocol = ConnectionProtocol.sftp;

  set onPinnedHostKeyChanged(Future<void> Function(String pinnedHostKey)? callback) {
    _sftp.onPinnedHostKeyChanged = callback;
  }

  RemoteFileSystem get _active => _protocol == ConnectionProtocol.ftp ? _ftp : _sftp;

  ConnectionProtocol get protocol => _protocol;
  ConnectionStateSnapshot get state =>
      _protocol == ConnectionProtocol.ftp ? _ftp.state : _sftp.state;

  @override
  bool get isConnected => _active.isConnected;

  void _onBackendChanged() {
    notifyListeners();
  }

  @override
  Future<void> connect(ConnectionConfig config, ConnectionSecrets secrets) async {
    final RemoteFileSystem target = config.protocol == ConnectionProtocol.ftp ? _ftp : _sftp;
    final RemoteFileSystem other = config.protocol == ConnectionProtocol.ftp ? _sftp : _ftp;
    // Disconnect the other protocol first so only one backend is live.
    try {
      await other.disconnect();
    } catch (_) {}
    _protocol = config.protocol;
    notifyListeners();
    await target.connect(config, secrets);
    notifyListeners();
  }

  @override
  Future<void> disconnect() async {
    await _active.disconnect();
    notifyListeners();
  }

  @override
  Future<List<RemoteEntry>> list(String path) => _active.list(path);

  @override
  Future<RemoteStat?> stat(String path) => _active.stat(path);

  @override
  Future<bool> exists(String path) => _active.exists(path);

  @override
  Future<List<String>> ensureDirectory(String path, {int mode = 0x1ed}) => _active.ensureDirectory(path, mode: mode);

  @override
  Future<Uint8List> readBytes(String path, {int? maxBytes}) => _active.readBytes(path, maxBytes: maxBytes);

  @override
  Future<void> writeBytes(String path, Uint8List bytes, {int mode = 0x1a4}) => _active.writeBytes(path, bytes, mode: mode);

  @override
  Future<void> uploadFile(String localPath, String remotePath, {int mode = 0x1a4, void Function(int sent, int total)? onProgress}) =>
      _active.uploadFile(localPath, remotePath, mode: mode, onProgress: onProgress);

  @override
  Future<void> downloadFile(String remotePath, String localPath, {void Function(int received, int? total)? onProgress}) =>
      _active.downloadFile(remotePath, localPath, onProgress: onProgress);

  @override
  Future<void> setPermissions(String path, int mode) => _active.setPermissions(path, mode);

  @override
  Future<void> rename(String oldPath, String newPath) => _active.rename(oldPath, newPath);

  @override
  Future<void> replaceWithTemp(String tempPath, String remotePath) => _active.replaceWithTemp(tempPath, remotePath);

  @override
  Future<void> removeFile(String path) => _active.removeFile(path);

  @override
  Future<bool> removeDirectoryIfEmpty(String path) => _active.removeDirectoryIfEmpty(path);

  @override
  Future<bool> isDirectoryEmpty(String path) => _active.isDirectoryEmpty(path);

  @override
  void dispose() {
    _sftp.removeListener(_onBackendChanged);
    _ftp.removeListener(_onBackendChanged);
    _sftp.dispose();
    _ftp.dispose();
    super.dispose();
  }
}
