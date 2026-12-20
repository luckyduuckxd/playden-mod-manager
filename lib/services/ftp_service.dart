import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/app_exception.dart';
import '../models/connection_config.dart';
import '../models/remote_entry.dart';
import 'logger.dart';
import 'remote_file_system.dart';

/// Pure-Dart plain FTP client (passive mode) implementing [RemoteFileSystem].
///
/// Supports anonymous / password login, MLSD/MLST with fallback to Unix LIST,
/// passive data transfers, upload/download with progress, rename, delete,
/// mkdir/rmdir and best-effort `SITE CHMOD`. Plain FTP is unencrypted; use it
/// only on a trusted local network.
class FtpService extends ChangeNotifier implements RemoteFileSystem {
  FtpService(
    this._logger, {
    this.autoReconnect = true,
    this.reconnectDelays = const [
      Duration(seconds: 1),
      Duration(seconds: 2),
      Duration(seconds: 4),
      Duration(seconds: 8),
      Duration(seconds: 12),
    ],
    this.connectTimeout = const Duration(seconds: 15),
    this.replyTimeout = const Duration(seconds: 30),
    this.transferTimeout = const Duration(seconds: 120),
  });

  final AppLogger _logger;
  final bool autoReconnect;
  final List<Duration> reconnectDelays;
  final Duration connectTimeout;
  final Duration replyTimeout;
  final Duration transferTimeout;

  Socket? _control;
  StreamSubscription<String>? _lineSub;
  final List<FtpReply> _replies = [];
  Completer<FtpReply>? _replyCompleter;
  int? _multiCode;
  final List<String> _multiLines = [];
  bool _socketClosed = true;
  String? _controlHost;
  ConnectionConfig? _config;
  ConnectionSecrets? _secrets;
  ConnectionStateSnapshot _state = const ConnectionStateSnapshot();
  bool _manualDisconnect = true;
  Future<void>? _connectInFlight;
  Timer? _reconnectTimer;
  Future<void> _commandTail = Future.value();
  int _generation = 0;
  bool _disposed = false;

  // Capability cache, reset on every new connection.
  bool? _mlsdSupported;
  bool? _mlstSupported;
  bool? _epsvSupported;
  bool? _siteChmodSupported;

  ConnectionStateSnapshot get state => _state;
  ConnectionConfig? get config => _config;

  @override
  bool get isConnected => _control != null && !_socketClosed && _state.status == ConnectionStatus.connected;

  // ------------------------------------------------------------------ connect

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
    _invalidateControl();

    if (config.host.trim().isEmpty || config.port <= 0 || config.port > 65535) {
      const message = 'Host and port are required.';
      _setState(ConnectionStateSnapshot(status: ConnectionStatus.failed, message: message, attempt: attempt));
      throw ConnectionException(message);
    }

    final user = config.effectiveUsername;
    final password = secrets.password ?? '';
    if (user.contains('\r') || user.contains('\n') || user.contains('\x00') ||
        password.contains('\r') || password.contains('\n')) {
      throw ConnectionException('The FTP username or password contains unsupported control characters.');
    }
    if (secrets.hasPassword) _logger.registerSecret(secrets.password);
    _logger.registerSecret(secrets.passphrase);
    if (secrets.privateKeyPem != null) _logger.registerSecret(secrets.privateKeyPem);

    Socket? socket;
    try {
      socket = await Socket.connect(
        config.host.trim(),
        config.port,
        timeout: connectTimeout,
      );
      if (generation != _generation) {
        socket.destroy();
        return;
      }
      _control = socket;
      _socketClosed = false;
      _controlHost = socket.remoteAddress.address;
      _replies.clear();
      _multiCode = null;
      _multiLines.clear();
      _mlsdSupported = null;
      _mlstSupported = null;
      _epsvSupported = null;
      _siteChmodSupported = null;

      final controlSocket = socket;
      _lineSub = controlSocket
          .cast<List<int>>()
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen(
        _onControlLine,
        onError: (Object _) => _handleControlClosed(controlSocket),
        onDone: () => _handleControlClosed(controlSocket),
        cancelOnError: false,
      );

      var greeting = await _readReply(timeout: connectTimeout);
      if (greeting.code == 120) {
        greeting = await _readReply(timeout: connectTimeout);
      }
      if (greeting.code != 220) {
        throw ConnectionException('FTP server refused the connection: ${_replyText(greeting)}');
      }

      var reply = await _sendControl('USER $user', timeout: replyTimeout);
      if (reply.code == 331 || reply.code == 332) {
        final effectivePassword = password.isNotEmpty ? password : (user == 'anonymous' ? 'anonymous@' : '');
        reply = await _sendControl('PASS $effectivePassword', timeout: replyTimeout);
      }
      if (reply.code != 230 && reply.code != 202) {
        throw ConnectionException(
          'Authentication failed over FTP. Check the username and password, or leave them empty for anonymous FTP.',
        );
      }

      reply = await _sendControl('TYPE I');
      if (reply.code < 200 || reply.code >= 300) {
        throw ConnectionException('FTP server rejected binary transfer mode: ${_replyText(reply)}');
      }

      // Best-effort feature negotiation; failure is non-fatal.
      try {
        final feat = await _sendControl('FEAT');
        if (feat.code == 211 && feat.lines.any((line) => line.toUpperCase().contains('UTF8'))) {
          try {
            await _sendControl('OPTS UTF8 ON');
          } catch (_) {}
        }
      } catch (_) {}

      if (generation != _generation) return;
      _logger.info('ftp', 'Connected to ${config.endpoint} as $user (plain FTP).');
      _setState(ConnectionStateSnapshot(
        status: ConnectionStatus.connected,
        message: 'Connected to ${config.endpoint} (FTP)',
        connectedAt: DateTime.now(),
      ));
    } on ConnectionException catch (e) {
      if (generation == _generation) {
        _invalidateControl();
        _setState(ConnectionStateSnapshot(status: ConnectionStatus.failed, message: e.message, attempt: attempt));
      }
      rethrow;
    } on TimeoutException {
      if (generation == _generation) _invalidateControl();
      final e = ConnectionException('Connection to ${config.endpoint} timed out.');
      if (generation == _generation) {
        _setState(ConnectionStateSnapshot(status: ConnectionStatus.failed, message: e.message, attempt: attempt));
      }
      throw e;
    } on SocketException catch (e) {
      if (generation == _generation) _invalidateControl();
      final error = ConnectionException(
        'Could not reach ${config.endpoint}. Check the IP address, port and that FTP is running on the PS5.',
        details: e.message,
      );
      if (generation == _generation) {
        _setState(ConnectionStateSnapshot(status: ConnectionStatus.failed, message: error.message, attempt: attempt));
      }
      throw error;
    } catch (e) {
      if (generation == _generation) _invalidateControl();
      final error = e is ConnectionException
          ? e
          : ConnectionException('Could not connect to ${config.endpoint} over FTP.', details: _logger.scrub('$e'));
      if (generation == _generation) {
        _setState(ConnectionStateSnapshot(status: ConnectionStatus.failed, message: error.message, attempt: attempt));
      }
      throw error;
    }
  }

  // ----------------------------------------------------------- control channel

  void _onControlLine(String line) {
    final multiCode = _multiCode;
    if (multiCode != null) {
      _multiLines.add(line);
      final prefix = multiCode.toString().padLeft(3, '0');
      if (line.startsWith('$prefix ')) {
        final reply = FtpReply(multiCode, List.unmodifiable(_multiLines));
        _multiCode = null;
        _multiLines.clear();
        _deliverReply(reply);
      }
      return;
    }
    if (line.length < 3) return;
    final code = int.tryParse(line.substring(0, 3));
    if (code == null) return;
    final separator = line.length > 3 ? line[3] : ' ';
    if (separator == '-') {
      _multiCode = code;
      _multiLines
        ..clear()
        ..add(line);
    } else {
      _deliverReply(FtpReply(code, [line]));
    }
  }

  void _deliverReply(FtpReply reply) {
    final waiter = _replyCompleter;
    if (waiter != null && !waiter.isCompleted) {
      _replyCompleter = null;
      waiter.complete(reply);
    } else {
      _replies.add(reply);
    }
  }

  Future<FtpReply> _readReply({Duration? timeout}) async {
    final effectiveTimeout = timeout ?? replyTimeout;
    if (_replies.isNotEmpty) return _replies.removeAt(0);
    if (_socketClosed || _control == null) {
      throw ConnectionException('FTP connection is closed.');
    }
    final completer = Completer<FtpReply>();
    _replyCompleter = completer;
    try {
      return await completer.future.timeout(effectiveTimeout);
    } on TimeoutException {
      if (identical(_replyCompleter, completer)) _replyCompleter = null;
      _invalidateControl();
      throw ConnectionException('FTP server at ${_config?.endpoint ?? 'PS5'} did not respond in time.');
    } finally {
      if (identical(_replyCompleter, completer)) _replyCompleter = null;
    }
  }

  Future<FtpReply> _sendControl(String command, {Duration? timeout}) async {
    final socket = _control;
    if (socket == null || _socketClosed) {
      throw ConnectionException('Not connected to the PS5.');
    }
    if (command.contains('\r') || command.contains('\n')) {
      throw RemoteOperationException('Refusing to send an FTP command containing control characters.');
    }
    try {
      socket.write('$command\r\n');
      await socket.flush();
    } catch (e) {
      throw ConnectionException('FTP connection failed while sending a command.', details: _logger.scrub('$e'));
    }
    return _readReply(timeout: timeout ?? replyTimeout);
  }

  void _failPending(Object error) {
    final waiter = _replyCompleter;
    _replyCompleter = null;
    if (waiter != null && !waiter.isCompleted) waiter.completeError(error);
  }

  void _handleControlClosed(Socket socket) {
    if (!identical(socket, _control)) return;
    _control = null;
    _socketClosed = true;
    _lineSub?.cancel();
    _lineSub = null;
    _replies.clear();
    _failPending(ConnectionException('FTP connection closed by the remote host.'));
    if (_state.status == ConnectionStatus.connected) {
      _logger.warning('ftp', 'Connection to ${_config?.endpoint ?? 'PS5'} was lost.');
      if (_manualDisconnect) {
        _setState(const ConnectionStateSnapshot(status: ConnectionStatus.disconnected, message: 'Disconnected'));
      } else {
        _beginReconnect('Connection lost. Reconnecting…');
      }
    }
  }

  void _invalidateControl() {
    final socket = _control;
    _control = null;
    _socketClosed = true;
    _lineSub?.cancel();
    _lineSub = null;
    _replies.clear();
    _multiCode = null;
    _multiLines.clear();
    _failPending(ConnectionException('FTP connection lost.'));
    try {
      socket?.destroy();
    } catch (_) {}
  }

  // --------------------------------------------------------------- reconnect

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
          _logger.info('ftp', 'Reconnected to ${config.endpoint}.');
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

  Future<T> _withReconnect<T>(Future<T> Function() action) async {
    if (_manualDisconnect) {
      throw ConnectionException('Not connected. Open Connection to connect to your PS5.');
    }
    final pending = _connectInFlight;
    if (pending != null) {
      try {
        await pending;
      } catch (_) {}
    }
    if (!isConnected) {
      throw ConnectionException(_state.message ?? 'Not connected.');
    }
    try {
      return await _serialize(action);
    } catch (e) {
      if (!_isConnectionFailure(e)) rethrow;
      _logger.warning('ftp', 'FTP operation interrupted; attempting one reconnect.');
      _invalidateControl();
      final config = _config;
      final secrets = _secrets;
      if (config == null || secrets == null) rethrow;
      try {
        await _connectInFlight;
      } catch (_) {}
      await _connectInternal(config, secrets, reconnecting: true, attempt: 1);
      return await _serialize(action);
    }
  }

  bool _isConnectionFailure(Object e) {
    return e is ConnectionException || e is SocketException || e is TimeoutException;
  }

  Future<T> _serialize<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    final previous = _commandTail;
    _commandTail = previous.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  RemoteOperationException _remoteError(String action, Object e) {
    if (e is FtpCommandError) {
      final message = _cleanMessage(e.message);
      if (e.code == 550) {
        return RemoteOperationException('$action failed: path does not exist or permission was denied${message.isEmpty ? '' : ' ($message)'}.');
      }
      return RemoteOperationException('$action failed (FTP ${e.code})${message.isEmpty ? '' : ': $message'}.');
    }
    if (e is RemoteOperationException) return e;
    if (e is ConnectionException) return RemoteOperationException('$action failed: ${e.message}');
    return RemoteOperationException('$action failed.', details: _logger.scrub('$e'));
  }

  String _cleanMessage(String value) {
    var text = value.replaceAll('\r', ' ').replaceAll('\n', ' ').trim();
    if (text.length > 180) text = '${text.substring(0, 180)}…';
    return text;
  }

  String _replyText(FtpReply reply) => _cleanMessage(reply.message);

  String _arg(String value) {
    if (value.contains('\r') || value.contains('\n') || value.contains('\x00')) {
      throw RemoteOperationException('Refusing to send a path containing control characters over FTP.');
    }
    return value;
  }

  String _normalize(String path) => p.posix.normalize(path.isEmpty ? '/' : path);

  // ----------------------------------------------------------- data transfers

  Future<Socket> _openPassive() async {
    final control = _control;
    if (control == null) throw ConnectionException('Not connected to the PS5.');
    final host = _controlHost ?? control.remoteAddress.address;

    int? port;
    if (_epsvSupported != false) {
      final epsv = await _sendControl('EPSV');
      if (epsv.code == 229) {
        final match = RegExp(r'\(([^)]*)\)').firstMatch(epsv.message);
        final inside = match?.group(1);
        if (inside != null && inside.isNotEmpty) {
          final delimiter = inside[0];
          final parts = inside.split(delimiter);
          if (parts.length >= 4) port = int.tryParse(parts[3]);
          if (port == null || port <= 0 || port > 65535) port = null;
        }
        if (port != null) {
          _epsvSupported = true;
        } else {
          _epsvSupported = false;
        }
      } else if (const [500, 501, 502, 504, 522].contains(epsv.code)) {
        _epsvSupported = false;
      } else {
        throw FtpCommandError(epsv.code, _replyText(epsv), 'Opening passive data connection');
      }
    }

    if (port == null) {
      final pasv = await _sendControl('PASV');
      if (pasv.code != 227) throw FtpCommandError(pasv.code, _replyText(pasv), 'Opening passive data connection');
      final match = RegExp(r'(\d{1,3}),\s*(\d{1,3}),\s*(\d{1,3}),\s*(\d{1,3}),\s*(\d{1,3}),\s*(\d{1,3})')
          .firstMatch(pasv.message);
      if (match == null) {
        throw RemoteOperationException('FTP server returned an invalid PASV response.');
      }
      final p1 = int.tryParse(match.group(5) ?? '');
      final p2 = int.tryParse(match.group(6) ?? '');
      if (p1 == null || p2 == null) {
        throw RemoteOperationException('FTP server returned an invalid PASV response.');
      }
      port = p1 * 256 + p2;
    }

    try {
      return await Socket.connect(host, port, timeout: connectTimeout);
    } on SocketException catch (e) {
      throw ConnectionException(
        'Could not open the FTP data connection (passive mode may be blocked).',
        details: e.message,
      );
    } on TimeoutException {
      throw ConnectionException('The FTP data connection timed out.');
    }
  }

  Future<T> _withDataConnection<T>(String command, Future<T> Function(Socket data) use) async {
    final data = await _openPassive();
    FtpReply first;
    try {
      first = await _sendControl(command, timeout: replyTimeout);
    } catch (e) {
      data.destroy();
      rethrow;
    }
    if (first.code < 100 || first.code >= 200) {
      data.destroy();
      throw FtpCommandError(first.code, _replyText(first), command.split(' ').first);
    }
    T result;
    try {
      result = await use(data).timeout(transferTimeout);
    } on TimeoutException {
      data.destroy();
      _invalidateControl();
      throw ConnectionException('The FTP data transfer timed out. Check the network and try again.');
    } catch (_) {
      data.destroy();
      // Consume the final reply when possible so the control channel stays in sync.
      try {
        await _readReply(timeout: const Duration(seconds: 5));
      } catch (_) {
        _invalidateControl();
      }
      rethrow;
    }
    try {
      if (first.code == 125 || first.code == 150) {
        final last = await _readReply(timeout: transferTimeout);
        if (last.code < 200 || last.code >= 300) {
          throw FtpCommandError(last.code, _replyText(last), command.split(' ').first);
        }
      }
    } finally {
      data.destroy();
    }
    return result;
  }

  Future<Uint8List> _readAllData(Socket data, {int maxBytes = 32 * 1024 * 1024}) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in data) {
      if (builder.length + chunk.length > maxBytes) {
        throw RemoteOperationException('FTP response is too large to read into memory.');
      }
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  // -------------------------------------------------------------------- list

  @override
  Future<List<RemoteEntry>> list(String path) async {
    final normalized = _normalize(path);
    try {
      return await _withReconnect(() async {
        final entries = await _listUnlocked(normalized);
        entries.sort((a, b) {
          if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
          return a.name.toLowerCase().compareTo(b.name.toLowerCase());
        });
        return entries;
      });
    } catch (e) {
      throw _remoteError('Listing $path', e);
    }
  }

  Future<List<RemoteEntry>> _listUnlocked(String path) async {
    final arg = _arg(path);
    if (_mlsdSupported != false) {
      try {
        final data = await _withDataConnection('MLSD $arg', _readAllData);
        _mlsdSupported = true;
        return FtpListingParser.parseMlsd(utf8.decode(data, allowMalformed: true), path);
      } on FtpCommandError catch (e) {
        if (!_isUnsupportedCode(e.code)) rethrow;
        _mlsdSupported = false;
      }
    }
    final data = await _withDataConnection('LIST $arg', _readAllData);
    return FtpListingParser.parseUnixList(utf8.decode(data, allowMalformed: true), path);
  }

  bool _isUnsupportedCode(int code) => code == 500 || code == 501 || code == 502 || code == 504;

  // -------------------------------------------------------------------- stat

  @override
  Future<RemoteStat?> stat(String path) async {
    final normalized = _normalize(path);
    try {
      return await _withReconnect(() => _statUnlocked(normalized));
    } catch (e) {
      throw _remoteError('Checking $path', e);
    }
  }

  Future<RemoteStat?> _statUnlocked(String path) async {
    final normalized = _normalize(path);
    if (normalized == '/') {
      return const RemoteStat(path: '/', type: RemoteEntryType.directory);
    }
    if (_mlstSupported != false) {
      final reply = await _sendControl('MLST ${_arg(normalized)}');
      if (reply.code == 250) {
        _mlstSupported = true;
        String? factsLine;
        for (final line in reply.lines) {
          if (line.startsWith(' ')) {
            factsLine = line.substring(1);
            break;
          }
        }
        if (factsLine != null) {
          final item = FtpListingParser.parseMlsxLine(factsLine);
          if (item != null) {
            return RemoteStat(
              path: normalized,
              type: item.type,
              size: item.size,
              mode: item.mode,
              modified: item.modified,
            );
          }
        }
      } else if (_isUnsupportedCode(reply.code)) {
        _mlstSupported = false;
      } else if (reply.code == 550) {
        return null;
      } else {
        throw FtpCommandError(reply.code, _replyText(reply), 'Checking path');
      }
    }

    final parent = p.posix.dirname(normalized);
    final name = p.posix.basename(normalized);
    List<RemoteEntry> entries;
    try {
      entries = await _listUnlocked(parent);
    } on FtpCommandError catch (e) {
      if (e.code == 550) return null;
      rethrow;
    }
    for (final entry in entries) {
      if (entry.name == name) {
        return RemoteStat(
          path: normalized,
          type: entry.type,
          size: entry.size,
          mode: entry.mode,
          modified: entry.modified,
        );
      }
    }
    return null;
  }

  @override
  Future<bool> exists(String path) async => (await stat(path)) != null;

  // --------------------------------------------------------------- directories

  @override
  Future<List<String>> ensureDirectory(String path, {int mode = 0x1ed}) async {
    final normalized = _normalize(path);
    if (!normalized.startsWith('/')) {
      throw RemoteOperationException('Refusing to create a relative remote directory: $path');
    }
    final segments = normalized.split('/').where((s) => s.isNotEmpty).toList();
    try {
      return await _withReconnect(() async {
        final created = <String>[];
        var current = '';
        for (final segment in segments) {
          current = '$current/$segment';
          final existing = await _statUnlocked(current);
          if (existing != null) {
            if (!existing.isDirectory) {
              throw RemoteOperationException('$current exists but is not a directory.');
            }
            continue;
          }
          final reply = await _sendControl('MKD ${_arg(current)}');
          if (reply.code >= 200 && reply.code < 300) {
            created.add(current);
          } else {
            // Some servers report an error if it appeared concurrently or already exists.
            final after = await _statUnlocked(current);
            if (after == null || !after.isDirectory) {
              throw FtpCommandError(reply.code, _replyText(reply), 'Creating directory $current');
            }
          }
        }
        return created;
      });
    } catch (e) {
      throw _remoteError('Creating directory $path', e);
    }
  }

  // -------------------------------------------------------------------- reads

  @override
  Future<Uint8List> readBytes(String path, {int? maxBytes}) async {
    try {
      return await _withReconnect(() async {
        if (maxBytes != null) {
          final sizeReply = await _sendControl('SIZE ${_arg(path)}');
          if (sizeReply.code == 213) {
            final size = int.tryParse(sizeReply.message.replaceAll('"', '').trim());
            if (size != null && size > maxBytes) {
              throw RemoteOperationException('File is too large to read into memory (${size.toString()} bytes).');
            }
          }
        }
        return await _withDataConnection('RETR ${_arg(path)}', (data) async {
          final builder = BytesBuilder(copy: false);
          await for (final chunk in data) {
            if (maxBytes != null && builder.length + chunk.length > maxBytes) {
              throw RemoteOperationException('File is too large to read into memory (more than ${maxBytes.toString()} bytes).');
            }
            builder.add(chunk);
          }
          return builder.takeBytes();
        });
      });
    } catch (e) {
      throw _remoteError('Reading $path', e);
    }
  }

  // ------------------------------------------------------------------- writes

  @override
  Future<void> writeBytes(String path, Uint8List bytes, {int mode = 0x1a4}) async {
    try {
      await _withReconnect(() async {
        await _withDataConnection('STOR ${_arg(path)}', (data) async {
          data.add(bytes);
          await data.flush();
          await data.close();
        });
        await _siteChmod(path, mode);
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
      await _withReconnect(() async {
        await _withDataConnection('STOR ${_arg(remotePath)}', (data) async {
          var sent = 0;
          await for (final chunk in file.openRead()) {
            data.add(chunk);
            sent += chunk.length;
            onProgress?.call(sent, total);
            await data.flush();
          }
          await data.close();
        });
        await _siteChmod(remotePath, mode);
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
      await _withReconnect(() async {
        int? total;
        final sizeReply = await _sendControl('SIZE ${_arg(remotePath)}');
        if (sizeReply.code == 213) {
          total = int.tryParse(sizeReply.message.replaceAll('"', '').trim());
        }
        final sink = part.openWrite();
        var closed = false;
        try {
          await _withDataConnection('RETR ${_arg(remotePath)}', (data) async {
            var received = 0;
            await for (final chunk in data) {
              sink.add(chunk);
              received += chunk.length;
              onProgress?.call(received, total);
            }
            await sink.flush();
            await sink.close();
            closed = true;
          });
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

  Future<void> _siteChmod(String path, int mode) async {
    if (_siteChmodSupported == false) return;
    final octal = (mode & 0x1ff).toRadixString(8).padLeft(3, '0');
    final reply = await _sendControl('SITE CHMOD $octal ${_arg(path)}');
    if (reply.code >= 200 && reply.code < 300) {
      _siteChmodSupported = true;
      return;
    }
    if (_isUnsupportedCode(reply.code)) {
      _siteChmodSupported = false;
    }
    _logger.info('ftp', 'FTP server refused SITE CHMOD (${reply.code}); permissions were not changed.');
  }

  @override
  Future<void> setPermissions(String path, int mode) async {
    try {
      await _withReconnect(() => _siteChmod(path, mode));
    } catch (e) {
      throw _remoteError('Changing permissions on $path', e);
    }
  }

  // -------------------------------------------------------------- rename/remove

  @override
  Future<void> rename(String oldPath, String newPath) async {
    try {
      await _withReconnect(() async {
        final rnfr = await _sendControl('RNFR ${_arg(oldPath)}');
        if (rnfr.code < 300 || rnfr.code >= 400) {
          throw FtpCommandError(rnfr.code, _replyText(rnfr), 'Renaming $oldPath');
        }
        final rnto = await _sendControl('RNTO ${_arg(newPath)}');
        if (rnto.code < 200 || rnto.code >= 300) {
          throw FtpCommandError(rnto.code, _replyText(rnto), 'Renaming $oldPath');
        }
      });
    } catch (e) {
      throw _remoteError('Renaming $oldPath', e);
    }
  }

  @override
  Future<void> replaceWithTemp(String tempPath, String remotePath) async {
    try {
      await _withReconnect(() async {
        final rnfr = await _sendControl('RNFR ${_arg(tempPath)}');
        if (rnfr.code < 300 || rnfr.code >= 400) {
          // The staged file must exist before we touch the destination.
          throw FtpCommandError(rnfr.code, _replyText(rnfr), 'Renaming $tempPath');
        }
        final rnto = await _sendControl('RNTO ${_arg(remotePath)}');
        if (rnto.code >= 200 && rnto.code < 300) return;
        // Some FTP servers refuse RNTO when the destination exists. Remove
        // the destination and retry; the installer's journal/backup covers
        // rollback if this still fails.
        final del = await _sendControl('DELE ${_arg(remotePath)}');
        if (del.code != 250 && del.code != 200) {
          // If it vanished concurrently, renaming may still work.
          if (await _statUnlocked(remotePath) != null) {
            throw FtpCommandError(del.code, _replyText(del), 'Removing existing $remotePath');
          }
        }
        await _renameUnlocked(tempPath, remotePath);
      });
    } catch (e) {
      throw _remoteError('Replacing $remotePath', e);
    }
  }

  Future<void> _renameUnlocked(String from, String to) async {
    final rnfr = await _sendControl('RNFR ${_arg(from)}');
    if (rnfr.code < 300 || rnfr.code >= 400) {
      throw FtpCommandError(rnfr.code, _replyText(rnfr), 'Renaming $from');
    }
    final rnto = await _sendControl('RNTO ${_arg(to)}');
    if (rnto.code < 200 || rnto.code >= 300) {
      throw FtpCommandError(rnto.code, _replyText(rnto), 'Renaming $from');
    }
  }

  @override
  Future<void> removeFile(String path) async {
    try {
      await _withReconnect(() async {
        final reply = await _sendControl('DELE ${_arg(path)}');
        if (reply.code >= 200 && reply.code < 300) return;
        // Missing files are not an error for cleanup logic, matching SFTP.
        final existing = await _statUnlocked(path);
        if (existing == null) return;
        throw FtpCommandError(reply.code, _replyText(reply), 'Removing $path');
      });
    } catch (e) {
      throw _remoteError('Removing $path', e);
    }
  }

  @override
  Future<bool> removeDirectoryIfEmpty(String path) async {
    try {
      return await _withReconnect(() async {
        final reply = await _sendControl('RMD ${_arg(path)}');
        if (reply.code >= 200 && reply.code < 300) return true;
        if (reply.code == 550) return false;
        throw FtpCommandError(reply.code, _replyText(reply), 'Removing directory $path');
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

  // ------------------------------------------------------------------ lifecycle

  @override
  Future<void> disconnect() async {
    _manualDisconnect = true;
    _cancelReconnectTimer();
    _generation++;
    final socket = _control;
    if (socket != null && !_socketClosed) {
      try {
        socket.write('QUIT\r\n');
        await socket.flush();
      } catch (_) {}
    }
    _invalidateControl();
    _logger.info('ftp', 'Disconnected from ${_config?.endpoint ?? 'PS5'}.');
    _setState(const ConnectionStateSnapshot(status: ConnectionStatus.disconnected, message: 'Disconnected'));
  }

  void _setState(ConnectionStateSnapshot value) {
    _state = value;
    if (!_disposed) notifyListeners();
  }

  void _cancelReconnectTimer() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _manualDisconnect = true;
    _cancelReconnectTimer();
    _invalidateControl();
    super.dispose();
  }
}

class FtpReply {
  const FtpReply(this.code, this.lines);

  final int code;
  final List<String> lines;

  String get message {
    final buffer = StringBuffer();
    for (final line in lines) {
      if (line.length > 4) {
        if (buffer.isNotEmpty) buffer.writeln();
        buffer.write(line.substring(4));
      }
    }
    return buffer.toString().trim();
  }
}

class FtpCommandError implements Exception {
  FtpCommandError(this.code, this.message, this.action);
  final int code;
  final String message;
  final String action;

  @override
  String toString() => 'FTP $code during $action: $message';
}

class FtpListedItem {
  const FtpListedItem({
    required this.type,
    required this.name,
    this.size,
    this.mode,
    this.modified,
  });

  final RemoteEntryType type;
  final String name;
  final int? size;
  final int? mode;
  final DateTime? modified;
}

/// Parsers for MLSD/MLST and Unix `ls -l` style LIST responses.
class FtpListingParser {
  FtpListingParser._();

  static List<RemoteEntry> parseMlsd(String text, String basePath) {
    final entries = <RemoteEntry>[];
    for (final rawLine in const LineSplitter().convert(text)) {
      if (rawLine.trim().isEmpty) continue;
      final item = parseMlsxLine(rawLine);
      if (item == null) continue;
      if (item.name == '.' || item.name == '..') continue;
      entries.add(RemoteEntry(
        name: item.name,
        path: p.posix.join(basePath, item.name),
        type: item.type,
        size: item.size,
        mode: item.mode,
        modified: item.modified,
      ));
    }
    return entries;
  }

  static FtpListedItem? parseMlsxLine(String rawLine) {
    var line = rawLine.trim();
    if (line.isEmpty) return null;
    final space = line.indexOf(' ');
    if (space <= 0) return null;
    final factsText = line.substring(0, space);
    final name = line.substring(space + 1).trim();
    if (name.isEmpty) return null;
    final facts = <String, String>{};
    for (final part in factsText.split(';')) {
      if (part.isEmpty) continue;
      final eq = part.indexOf('=');
      if (eq <= 0) continue;
      facts[part.substring(0, eq).toLowerCase()] = part.substring(eq + 1);
    }
    final typeValue = (facts['type'] ?? '').toLowerCase();
    if (typeValue == 'cdir' || typeValue == 'pdir') return null;
    RemoteEntryType type;
    if (typeValue == 'file') {
      type = RemoteEntryType.file;
    } else if (typeValue == 'dir') {
      type = RemoteEntryType.directory;
    } else if (typeValue == 'link' || typeValue.contains('slink')) {
      type = RemoteEntryType.link;
    } else {
      type = RemoteEntryType.other;
    }
    final size = int.tryParse(facts['size'] ?? '');
    final modify = facts['modify'];
    DateTime? modified;
    if (modify != null && modify.length >= 14) {
      final y = int.tryParse(modify.substring(0, 4));
      final mo = int.tryParse(modify.substring(4, 6));
      final d = int.tryParse(modify.substring(6, 8));
      final h = int.tryParse(modify.substring(8, 10));
      final mi = int.tryParse(modify.substring(10, 12));
      final s = int.tryParse(modify.substring(12, 14));
      if (y != null && mo != null && d != null && h != null && mi != null && s != null) {
        modified = DateTime.utc(y, mo, d, h, mi, s);
      }
    }
    return FtpListedItem(type: type, name: name, size: size, modified: modified);
  }

  static List<RemoteEntry> parseUnixList(String text, String basePath) {
    final entries = <RemoteEntry>[];
    final monthNames = const {
      'jan': 1, 'feb': 2, 'mar': 3, 'apr': 4, 'may': 5, 'jun': 6,
      'jul': 7, 'aug': 8, 'sep': 9, 'oct': 10, 'nov': 11, 'dec': 12,
    };
    final pattern = RegExp(
      r'^([\-dlbcps])([rwxstST\-]{9})[+@.]?\s+\d+\s+\S+\s+\S+\s+(\d+)\s+([A-Za-z]{3})\s+(\d{1,2})\s+(\d{2}:\d{2}|\d{4})\s+(.+)$',
    );
    final now = DateTime.now();
    for (final rawLine in const LineSplitter().convert(text)) {
      final line = rawLine.trimRight();
      if (line.isEmpty) continue;
      final match = pattern.firstMatch(line);
      if (match == null) continue;
      final kind = match.group(1) ?? '';
      final perms = match.group(2) ?? '---------';
      final size = int.tryParse(match.group(3) ?? '');
      final month = monthNames[(match.group(4) ?? '').toLowerCase()];
      final day = int.tryParse(match.group(5) ?? '') ?? 1;
      final timeOrYear = match.group(6) ?? '';
      var name = match.group(7) ?? '';
      if (kind.isEmpty || name.isEmpty) continue;
      if (name == '.' || name == '..') continue;

      RemoteEntryType type;
      var modeTypeBits = 0x8000;
      if (kind == 'd') {
        type = RemoteEntryType.directory;
        modeTypeBits = 0x4000;
      } else if (kind == 'l') {
        type = RemoteEntryType.link;
        modeTypeBits = 0xa000;
        final arrow = name.indexOf(' -> ');
        if (arrow >= 0) name = name.substring(0, arrow);
      } else if (kind == '-') {
        type = RemoteEntryType.file;
      } else {
        type = RemoteEntryType.other;
      }

      int hour = 0;
      int minute = 0;
      int year;
      if (timeOrYear.contains(':')) {
        final hm = timeOrYear.split(':');
        hour = int.tryParse(hm[0]) ?? 0;
        minute = int.tryParse(hm[1]) ?? 0;
        year = now.year;
        if (month != null) {
          final candidate = DateTime(year, month, day, hour, minute);
          if (candidate.difference(now).inHours > 24) year -= 1;
        }
      } else {
        year = int.tryParse(timeOrYear) ?? now.year;
      }
      final modified = month == null ? null : DateTime(year, month, day, hour, minute);
      entries.add(RemoteEntry(
        name: name,
        path: p.posix.join(basePath, name),
        type: type,
        size: size,
        mode: modeTypeBits | _permissionBits(perms),
        modified: modified,
      ));
    }
    return entries;
  }

  static int _permissionBits(String perms) {
    var bits = 0;
    int bit(int index, int value) => perms[index] == '-' ? 0 : value;
    bits |= bit(0, 0x100);
    bits |= bit(1, 0x80);
    bits |= bit(2, 0x40);
    bits |= bit(3, 0x20);
    bits |= bit(4, 0x10);
    bits |= bit(5, 0x8);
    bits |= bit(6, 0x4);
    bits |= bit(7, 0x2);
    bits |= bit(8, 0x1);
    return bits;
  }
}
