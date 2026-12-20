import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/app_exception.dart';
import '../models/connection_config.dart';
import '../models/remote_entry.dart';
import 'logger.dart';
import 'remote_file_system.dart';

/// SFTP implementation backed by dartssh2 (pure Dart, works on Android and Linux).
class SftpService extends ChangeNotifier implements RemoteFileSystem {
  SftpService(
    this._logger, {
    this.onPinnedHostKeyChanged,
    this.autoReconnect = true,
    this.reconnectDelays = const [
      Duration(seconds: 1),
      Duration(seconds: 2),
      Duration(seconds: 4),
      Duration(seconds: 8),
      Duration(seconds: 12),
    ],
  });

  final AppLogger _logger;
  Future<void> Function(String pinnedHostKey)? onPinnedHostKeyChanged;
  final bool autoReconnect;
  final List<Duration> reconnectDelays;

  SSHClient? _client;
  SftpClient? _sftp;
  ConnectionConfig? _config;
  ConnectionSecrets? _secrets;
  ConnectionStateSnapshot _state = const ConnectionStateSnapshot();
  String? _activeHostKey;
  bool _manualDisconnect = true;
  Future<void>? _connectInFlight;
  Timer? _reconnectTimer;
  int _generation = 0;
  bool _disposed = false;

  ConnectionStateSnapshot get state => _state;
  ConnectionConfig? get config => _config;
  String? get activeHostKey => _activeHostKey;
  @override
  bool get isConnected => _sftp != null && _client != null && !_client!.isClosed && _state.status == ConnectionStatus.connected;

  @override
  Future<void> connect(ConnectionConfig config, ConnectionSecrets secrets) async {
    _manualDisconnect = false;
    _config = config;
    _secrets = secrets;
    _cancelReconnectTimer();
    await _connectInternal(config, secrets, reconnecting: false);
  }

  Future<void> _connectInternal(
    ConnectionConfig config,
    ConnectionSecrets secrets, {
    required bool reconnecting,
    int attempt = 0,
  }) {
    final existing = _connectInFlight;
    if (existing != null) return existing;
    final future = _doConnect(config, secrets, reconnecting: reconnecting, attempt: attempt);
    _connectInFlight = future;
    return future.whenComplete(() {
      if (identical(_connectInFlight, future)) _connectInFlight = null;
    });
  }

  Future<void> _doConnect(
    ConnectionConfig config,
    ConnectionSecrets secrets, {
    required bool reconnecting,
    required int attempt,
  }) async {
    final generation = ++_generation;
    _setState(ConnectionStateSnapshot(
      status: reconnecting ? ConnectionStatus.reconnecting : ConnectionStatus.connecting,
      message: reconnecting ? 'Reconnecting to ${config.endpoint}…' : 'Connecting to ${config.endpoint}…',
      attempt: attempt,
    ));

    await _closeClients();
    if (!config.isComplete) {
      _setState(ConnectionStateSnapshot(
        status: ConnectionStatus.failed,
        message: 'Host, port and username are required.',
        attempt: attempt,
      ));
      throw ConnectionException('Host, port and username are required.');
    }

    if (secrets.hasPassword) _logger.registerSecret(secrets.password);
    _logger.registerSecret(secrets.passphrase);
    if (secrets.privateKeyPem != null) _logger.registerSecret(secrets.privateKeyPem);

    SSHSocket? socket;
    SSHClient? client;
    try {
      String? pinned = config.pinnedHostKey;
      var sawHostKey = false;
      var mismatch = false;

      List<SSHKeyPair>? identities;
      if (config.authMethod == AuthMethod.privateKey) {
        if (!secrets.hasPrivateKey) {
          throw ConnectionException('A private key is required for key authentication.');
        }
        try {
          identities = SSHKeyPair.fromPem(secrets.privateKeyPem!, secrets.passphrase);
        } on SSHKeyDecryptError {
          throw ConnectionException('The private key passphrase is incorrect, or the key format is not supported.');
        } catch (e) {
          throw ConnectionException('Could not read the private key. Supported formats: OpenSSH, RSA, EC PEM.', details: '$e');
        }
        if (identities.isEmpty) {
          throw ConnectionException('The private key file did not contain a usable key.');
        }
      }

      socket = await SSHSocket.connect(config.host.trim(), config.port, timeout: const Duration(seconds: 15));
      client = SSHClient(
        socket,
        username: config.username.trim(),
        identities: identities,
        onPasswordRequest: config.authMethod == AuthMethod.password && secrets.hasPassword
            ? () => secrets.password
            : null,
        onUserInfoRequest: config.authMethod == AuthMethod.password && secrets.hasPassword
            ? (request) async {
                // Some servers ask for the password via keyboard-interactive instead of "password".
                final answers = <String>[];
                for (final prompt in request.prompts) {
                  if (prompt.echo) return null;
                  answers.add(secrets.password!);
                }
                return answers;
              }
            : null,
        onVerifyHostKey: (type, fingerprint) async {
          sawHostKey = true;
          final value = '$type ${utf8.decode(fingerprint)}';
          final expected = pinned;
          if (expected == null || expected.isEmpty) {
            pinned = value;
            _activeHostKey = value;
            _logger.info('sftp', 'Trusted new host key for ${config.endpoint} on first contact ($type).');
            await onPinnedHostKeyChanged?.call(value);
            return true;
          }
          if (expected != value) {
            mismatch = true;
            _logger.warning('sftp', 'Rejected host key change for ${config.endpoint}.');
            return false;
          }
          _activeHostKey = value;
          return true;
        },
        keepAliveInterval: const Duration(seconds: 15),
        handshakeTimeout: const Duration(seconds: 15),
        authTimeout: const Duration(seconds: 20),
        ident: 'PlayDenModManager_1.0',
      );
      _client = client;

      try {
        await client.authenticated.timeout(const Duration(seconds: 25));
      } on SSHAuthFailError {
        throw ConnectionException('Authentication failed. Check the username and password or key.');
      } on SSHHostkeyError {
        throw ConnectionException(
          mismatch
              ? 'The PS5 host key changed. Connection refused to protect against a man-in-the-middle attack. Reset the host key only if you trust the change.'
              : 'Host key verification failed.',
        );
      } on TimeoutException {
        throw ConnectionException('Authentication timed out. Check the address, port and credentials.');
      }

      final sftp = await client.sftp();
      if (generation != _generation) {
        await sftp.close();
        return;
      }
      _sftp = sftp;
      _activeHostKey = pinned;
      _logger.info('sftp', 'Connected to ${config.endpoint} as ${config.username}${sawHostKey ? ' (host key verified)' : ''}.');

      // A single client.done listener drives status updates and automatic reconnection.
      unawaited(client.done.then((_) => _onClientDone(client!), onError: (_) => _onClientDone(client!)));

      _setState(ConnectionStateSnapshot(
        status: ConnectionStatus.connected,
        message: 'Connected to ${config.endpoint}',
        connectedAt: DateTime.now(),
      ));
    } on ConnectionException {
      await _cleanupFailedAttempt(client, socket);
      rethrow;
    } on SSHAuthFailError {
      await _cleanupFailedAttempt(client, socket);
      throw ConnectionException('Authentication failed. Check the username and password or key.');
    } on SSHHostkeyError {
      await _cleanupFailedAttempt(client, socket);
      throw ConnectionException(
        'The PS5 host key changed or was rejected. Reset the host key only if you trust the new key.',
      );
    } on TimeoutException {
      await _cleanupFailedAttempt(client, socket);
      throw ConnectionException('Connection to ${config.endpoint} timed out.');
    } on SocketException catch (e) {
      await _cleanupFailedAttempt(client, socket);
      throw ConnectionException('Could not reach ${config.endpoint}. Check the IP address, port and that SFTP is running on the PS5.', details: e.message);
    } catch (e) {
      await _cleanupFailedAttempt(client, socket);
      if (e is AppException) rethrow;
      throw ConnectionException('Could not connect to ${config.endpoint}.', details: _friendlyError(e));
    }
  }

  Future<void> _cleanupFailedAttempt(SSHClient? client, SSHSocket? socket) async {
    try {
      await client?.disconnect();
    } catch (_) {}
    try {
      socket?.destroy();
    } catch (_) {}
  }

  String _friendlyError(Object e) {
    final text = _logger.scrub(e.toString());
    if (text.contains('Connection refused')) return 'Connection refused — is an SFTP server running on that port?';
    return text;
  }

  void _onClientDone(SSHClient client) {
    if (!identical(client, _client)) return;
    if (_state.status == ConnectionStatus.connected) {
      _logger.warning('sftp', 'Connection to ${_config?.endpoint ?? 'PS5'} was lost.');
      _sftp = null;
      _client = null;
      if (_manualDisconnect) {
        _setState(const ConnectionStateSnapshot(status: ConnectionStatus.disconnected, message: 'Disconnected'));
      } else {
        _beginReconnect('Connection lost. Reconnecting…');
      }
    }
  }

  void _beginReconnect(String message) {
    final config = _config;
    final secrets = _secrets;
    if (config == null || secrets == null || !autoReconnect || _manualDisconnect) {
      _setState(ConnectionStateSnapshot(status: ConnectionStatus.failed, message: message));
      return;
    }
    _cancelReconnectTimer();
    _setState(ConnectionStateSnapshot(status: ConnectionStatus.reconnecting, message: message));
    unawaited(_reconnectLoop(config, secrets));
  }

  Future<void> _reconnectLoop(ConnectionConfig config, ConnectionSecrets secrets) async {
    for (var attempt = 0; attempt <= reconnectDelays.length; attempt++) {
      if (_manualDisconnect || _disposed) return;
      if (attempt > 0) {
        await Future<void>.delayed(reconnectDelays[attempt - 1]);
        if (_manualDisconnect || _disposed) return;
      }
      try {
        await _connectInFlight;
      } catch (_) {}
      if (isConnected) return;
      try {
        await _connectInternal(config, secrets, reconnecting: true, attempt: attempt + 1);
        if (isConnected) {
          _logger.info('sftp', 'Reconnected to ${config.endpoint}.');
          return;
        }
      } on ConnectionException catch (e) {
        if (attempt == reconnectDelays.length) {
          _setState(ConnectionStateSnapshot(status: ConnectionStatus.failed, message: e.message, attempt: attempt + 1));
        }
      } catch (_) {
        if (attempt == reconnectDelays.length) {
          _setState(ConnectionStateSnapshot(status: ConnectionStatus.failed, message: 'Reconnection failed.', attempt: attempt + 1));
        }
      }
    }
  }

  Future<T> _withReconnect<T>(Future<T> Function(SftpClient sftp) action) async {
    if (_manualDisconnect) {
      throw ConnectionException('Not connected. Open SFTP / FTP Connection to connect to your PS5.');
    }
    try {
      final sftp = await _requireSftp();
      return await action(sftp);
    } catch (e) {
      if (!_isConnectionFailure(e)) rethrow;
      _logger.warning('sftp', 'SFTP operation interrupted; attempting one reconnect.');
      _invalidateClients();
      final config = _config;
      final secrets = _secrets;
      if (config == null || secrets == null) rethrow;
      try {
        await _connectInFlight;
      } catch (_) {}
      await _connectInternal(config, secrets, reconnecting: true, attempt: 1);
      final sftp = await _requireSftp();
      return await action(sftp);
    }
  }

  Future<SftpClient> _requireSftp() async {
    final pending = _connectInFlight;
    if (pending != null) {
      try {
        await pending;
      } catch (_) {}
    }
    final sftp = _sftp;
    final client = _client;
    if (sftp == null || client == null || client.isClosed) {
      throw ConnectionException(_state.message ?? 'Not connected.');
    }
    return sftp;
  }

  void _invalidateClients() {
    final client = _client;
    _sftp = null;
    _client = null;
    _generation++;
    try {
      client?.disconnect().catchError((_) {});
    } catch (_) {}
  }

  bool _isConnectionFailure(Object e) {
    return e is SftpAbortError ||
        e is SSHStateError ||
        e is SSHDisconnectError ||
        e is SSHSocketError ||
        e is SocketException ||
        e is TimeoutException ||
        (e is SftpError && e is! SftpStatusError);
  }

  void _setState(ConnectionStateSnapshot value) {
    _state = value;
    if (!_disposed) notifyListeners();
  }

  void _cancelReconnectTimer() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
  }

  Future<void> _closeClients() async {
    final sftp = _sftp;
    final client = _client;
    _sftp = null;
    _client = null;
    try {
      await sftp?.close();
    } catch (_) {}
    try {
      await client?.disconnect();
    } catch (_) {}
  }

  @override
  Future<void> disconnect() async {
    _manualDisconnect = true;
    _cancelReconnectTimer();
    _generation++;
    await _closeClients();
    _logger.info('sftp', 'Disconnected from ${_config?.endpoint ?? 'PS5'}.');
    _setState(const ConnectionStateSnapshot(status: ConnectionStatus.disconnected, message: 'Disconnected'));
  }

  RemoteOperationException _remoteError(String action, Object e) {
    if (e is SftpStatusError) {
      if (e.code == 2) return RemoteOperationException('$action: path does not exist.');
      if (e.code == 3) return RemoteOperationException('$action: permission denied by the PS5.');
      return RemoteOperationException('$action failed: ${e.message}');
    }
    if (e is RemoteOperationException) return e;
    if (e is ConnectionException) return RemoteOperationException('$action failed: ${e.message}');
    return RemoteOperationException('$action failed.', details: _logger.scrub(e.toString()));
  }

  RemoteEntryType _typeOf(SftpFileAttrs attrs) {
    switch (attrs.mode?.type) {
      case SftpFileType.directory:
        return RemoteEntryType.directory;
      case SftpFileType.regularFile:
        return RemoteEntryType.file;
      case SftpFileType.symbolicLink:
        return RemoteEntryType.link;
      default:
        return RemoteEntryType.other;
    }
  }

  @override
  Future<List<RemoteEntry>> list(String path) async {
    try {
      return await _withReconnect((sftp) async {
        final items = await sftp.listdir(path);
        final result = <RemoteEntry>[];
        for (final item in items) {
          final name = item.filename;
          if (name == '.' || name == '..') continue;
          final attrs = item.attr;
          result.add(RemoteEntry(
            name: name,
            path: p.posix.join(path, name),
            type: _typeOf(attrs),
            size: attrs.size,
            mode: attrs.mode?.value,
            modified: attrs.modifyTime == null
                ? null
                : DateTime.fromMillisecondsSinceEpoch(attrs.modifyTime! * 1000, isUtc: true),
          ));
        }
        result.sort((a, b) {
          if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
          return a.name.toLowerCase().compareTo(b.name.toLowerCase());
        });
        return result;
      });
    } catch (e) {
      throw _remoteError('Listing $path', e);
    }
  }

  @override
  Future<RemoteStat?> stat(String path) async {
    try {
      return await _withReconnect((sftp) async {
        try {
          final attrs = await sftp.stat(path, followLink: false);
          return RemoteStat(
            path: path,
            type: _typeOf(attrs),
            size: attrs.size,
            mode: attrs.mode?.value,
            modified: attrs.modifyTime == null
                ? null
                : DateTime.fromMillisecondsSinceEpoch(attrs.modifyTime! * 1000, isUtc: true),
          );
        } on SftpStatusError catch (e) {
          if (e.code == 2) return null;
          rethrow;
        }
      });
    } catch (e) {
      throw _remoteError('Checking $path', e);
    }
  }

  @override
  Future<bool> exists(String path) async => (await stat(path)) != null;

  @override
  Future<List<String>> ensureDirectory(String path, {int mode = 0x1ed}) async {
    final normalized = p.posix.normalize(path);
    if (!normalized.startsWith('/')) {
      throw RemoteOperationException('Refusing to create a relative remote directory: $path');
    }
    final segments = normalized.split('/').where((s) => s.isNotEmpty).toList();
    final created = <String>[];
    var current = '';
    try {
      await _withReconnect((sftp) async {
        for (final segment in segments) {
          current = '$current/$segment';
          try {
            final attrs = await sftp.stat(current, followLink: false);
            if (attrs.mode?.type != SftpFileType.directory) {
              throw RemoteOperationException('$current exists but is not a directory.');
            }
          } on SftpStatusError catch (e) {
            if (e.code != 2) rethrow;
            try {
              await sftp.mkdir(current, SftpFileAttrs(mode: SftpFileMode.value(mode)));
              created.add(current);
            } on SftpStatusError catch (mkdirError) {
              // Another request (or a concurrent app) may have created it.
              final attrs = await sftp.stat(current, followLink: false);
              if (attrs.mode?.type != SftpFileType.directory) rethrow;
              if (mkdirError.code != 4) rethrow;
            }
          }
        }
      });
      return created;
    } catch (e) {
      throw _remoteError('Creating directory $path', e);
    }
  }

  @override
  Future<Uint8List> readBytes(String path, {int? maxBytes}) async {
    try {
      return await _withReconnect((sftp) async {
        if (maxBytes != null) {
          final attrs = await sftp.stat(path);
          final size = attrs.size;
          if (size != null && size > maxBytes) {
            throw RemoteOperationException('File is too large to read into memory (${size.toString()} bytes).');
          }
        }
        final file = await sftp.open(path, mode: SftpFileOpenMode.read);
        try {
          return await file.readBytes(length: maxBytes);
        } finally {
          await file.close();
        }
      });
    } catch (e) {
      throw _remoteError('Reading $path', e);
    }
  }

  @override
  Future<void> writeBytes(String path, Uint8List bytes, {int mode = 0x1a4}) async {
    try {
      await _withReconnect((sftp) async {
        final file = await sftp.open(
          path,
          mode: SftpFileOpenMode.write | SftpFileOpenMode.create | SftpFileOpenMode.truncate,
        );
        try {
          await file.writeBytes(bytes);
        } finally {
          await file.close();
        }
        await sftp.setStat(path, SftpFileAttrs(mode: SftpFileMode.value(mode)));
      });
    } catch (e) {
      throw _remoteError('Writing $path', e);
    }
  }

  @override
  Future<void> uploadFile(
    String localPath,
    String remotePath, {
    int mode = 0x1a4,
    void Function(int sent, int total)? onProgress,
  }) async {
    final file = File(localPath);
    if (!await file.exists()) {
      throw RemoteOperationException('Local file to upload does not exist: $localPath');
    }
    final total = await file.length();
    try {
      await _withReconnect((sftp) async {
        final remote = await sftp.open(
          remotePath,
          mode: SftpFileOpenMode.write | SftpFileOpenMode.create | SftpFileOpenMode.truncate,
        );
        try {
          final stream = file.openRead().map<Uint8List>(
                (chunk) => chunk is Uint8List ? chunk : Uint8List.fromList(chunk),
              );
          final writer = remote.write(stream, onProgress: (sent) => onProgress?.call(sent, total));
          await writer.done;
        } finally {
          await remote.close();
        }
        await sftp.setStat(remotePath, SftpFileAttrs(mode: SftpFileMode.value(mode)));
      });
    } catch (e) {
      throw _remoteError('Uploading to $remotePath', e);
    }
  }

  @override
  Future<void> downloadFile(
    String remotePath,
    String localPath, {
    void Function(int received, int? total)? onProgress,
  }) async {
    final target = File(localPath);
    await target.parent.create(recursive: true);
    final part = File('$localPath.part');
    try {
      await _withReconnect((sftp) async {
        final attrs = await sftp.stat(remotePath);
        final total = attrs.size;
        final sink = part.openWrite();
        var closed = false;
        try {
          await sftp.download(
            remotePath,
            sink,
            length: total,
            onProgress: (received) => onProgress?.call(received, total),
            closeDestination: true,
          );
          closed = true;
        } finally {
          if (!closed) {
            try {
              await sink.close();
            } catch (_) {}
          }
        }
      });
      if (await target.exists()) await target.delete();
      await part.rename(localPath);
    } catch (e) {
      try {
        if (await part.exists()) await part.delete();
      } catch (_) {}
      throw _remoteError('Downloading $remotePath', e);
    }
  }

  @override
  Future<void> setPermissions(String path, int mode) async {
    try {
      await _withReconnect((sftp) async {
        await sftp.setStat(path, SftpFileAttrs(mode: SftpFileMode.value(mode)));
      });
    } catch (e) {
      throw _remoteError('Changing permissions on $path', e);
    }
  }

  @override
  Future<void> rename(String oldPath, String newPath) async {
    try {
      await _withReconnect((sftp) async {
        await sftp.rename(oldPath, newPath);
      });
    } catch (e) {
      throw _remoteError('Renaming $oldPath', e);
    }
  }

  @override
  Future<void> replaceWithTemp(String tempPath, String remotePath) async {
    try {
      await _withReconnect((sftp) async {
        try {
          // dartssh2 uses the OpenSSH posix-rename extension when available, which atomically replaces.
          await sftp.rename(tempPath, remotePath);
        } on SftpStatusError {
          // Fallback for servers without POSIX rename overwrite semantics.
          try {
            await sftp.remove(remotePath);
          } on SftpStatusError catch (e) {
            if (e.code != 2) rethrow;
          }
          await sftp.rename(tempPath, remotePath);
        }
      });
    } catch (e) {
      throw _remoteError('Replacing $remotePath', e);
    }
  }

  @override
  Future<void> removeFile(String path) async {
    try {
      await _withReconnect((sftp) async {
        try {
          await sftp.remove(path);
        } on SftpStatusError catch (e) {
          if (e.code != 2) rethrow;
        }
      });
    } catch (e) {
      throw _remoteError('Removing $path', e);
    }
  }

  @override
  Future<bool> removeDirectoryIfEmpty(String path) async {
    try {
      return await _withReconnect((sftp) async {
        try {
          await sftp.rmdir(path);
          return true;
        } on SftpStatusError catch (e) {
          // Not empty or already gone: both are non-fatal for cleanup.
          if (e.code == 2 || e.code == 4 || e.code == 3) return false;
          rethrow;
        }
      });
    } catch (e) {
      throw _remoteError('Removing directory $path', e);
    }
  }

  @override
  Future<bool> isDirectoryEmpty(String path) async {
    try {
      final entries = await list(path);
      return entries.isEmpty;
    } on RemoteOperationException {
      return false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _manualDisconnect = true;
    _cancelReconnectTimer();
    final sftp = _sftp;
    final client = _client;
    _sftp = null;
    _client = null;
    try {
      sftp?.close().catchError((_) {});
    } catch (_) {}
    try {
      client?.disconnect().catchError((_) {});
    } catch (_) {}
    super.dispose();
  }
}
