import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/app_exception.dart';
import '../models/connection_config.dart';
import '../services/logger.dart';
import '../services/remote_connection_service.dart';
import '../services/settings_store.dart';

/// Owns the editable connection form, secure credential handling and exposes
/// the live [RemoteConnectionService] state to the UI.
class ConnectionController extends ChangeNotifier {
  ConnectionController({
    required this.sftp,
    required this.settingsStore,
    required this.credentials,
    required this.logger,
  }) {
    sftp.addListener(_onSftpChanged);
  }

  final RemoteConnectionService sftp;
  final SettingsStore settingsStore;
  final CredentialStore credentials;
  final AppLogger logger;

  ConnectionConfig _config = const ConnectionConfig();
  ConnectionSecrets _secrets = const ConnectionSecrets();
  AppSettings _settings = const AppSettings();
  bool _initialized = false;
  bool _busy = false;
  String? _error;
  String? _storageWarning;
  bool _hasStoredCredentials = false;

  ConnectionConfig get config => _config;
  ConnectionSecrets get secrets => _secrets;
  AppSettings get settings => _settings;
  bool get initialized => _initialized;
  bool get busy => _busy;
  String? get error => _error;
  String? get storageWarning => _storageWarning;
  bool get hasStoredCredentials => _hasStoredCredentials;
  ConnectionStateSnapshot get state => sftp.state;
  bool get isConnected => sftp.isConnected;
  ConnectionStatus get status => sftp.state.status;

  void _onSftpChanged() => notifyListeners();

  Future<void> init() async {
    _config = await settingsStore.loadConnectionConfig();
    _settings = await settingsStore.loadSettings();
    final stored = await credentials.load();
    _hasStoredCredentials = stored != null;
    _secrets = stored ?? const ConnectionSecrets();
    _storageWarning = await credentials.storageWarning();
    _initialized = true;
    notifyListeners();
    if (_settings.autoConnect && _config.isComplete) {
      unawaited(connect(silent: true));
    }
  }

  /// Updates the non-secret connection draft. Changing host or port drops the
  /// pinned host key because it belongs to the previous endpoint.
  Future<void> updateConfig(ConnectionConfig next) async {
    final endpointChanged = next.host.trim() != _config.host.trim() ||
        next.port != _config.port;
    _config = endpointChanged ? next.copyWith(clearPinnedHostKey: true) : next;
    _error = null;
    await _saveConfig();
    notifyListeners();
  }

  void updateSecrets(ConnectionSecrets next) {
    _secrets = next;
    _hasStoredCredentials = false;
    logger.registerSecret(next.password);
    logger.registerSecret(next.privateKeyPem);
    logger.registerSecret(next.passphrase);
    notifyListeners();
  }

  Future<void> setPinnedHostKey(String pinned) async {
    _config = _config.copyWith(pinnedHostKey: pinned);
    await _saveConfig();
    notifyListeners();
  }

  Future<void> _saveConfig() async {
    try {
      await settingsStore.saveConnectionConfig(_config);
    } catch (e) {
      logger.warning('settings', 'Could not save connection settings: ${logger.scrub('$e')}');
    }
  }

  Future<void> saveSettings(AppSettings next) async {
    _settings = next;
    try {
      await settingsStore.saveSettings(next);
    } catch (e) {
      logger.warning('settings', 'Could not save settings: ${logger.scrub('$e')}');
    }
    notifyListeners();
  }

  Future<void> connect({bool silent = false}) async {
    if (_busy) return;
    _error = null;
    _busy = true;
    if (!silent) notifyListeners();
    final config = _config;
    final secrets = _secrets;
    try {
      if (!config.isComplete) {
        throw ConnectionException(config.protocol == ConnectionProtocol.ftp
            ? 'Enter the PS5 host/IP address and FTP port first.'
            : 'Enter the PS5 host/IP address, port and username first.');
      }
      if (config.protocol == ConnectionProtocol.sftp) {
        if (config.authMethod == AuthMethod.password && !secrets.hasPassword) {
          throw ConnectionException('Enter the SFTP password (or switch to private key authentication).');
        }
        if (config.authMethod == AuthMethod.privateKey && !secrets.hasPrivateKey) {
          throw ConnectionException('Paste or load a private key (or switch to password authentication).');
        }
      }
      await settingsStore.saveConnectionConfig(config);
      await credentials.save(secrets, config: config);
      final storageWarning = await credentials.storageWarning();
      _storageWarning = storageWarning;
      _hasStoredCredentials = config.rememberCredentials &&
          (storageWarning == null || !storageWarning.contains('Could not save'));
      await sftp.connect(config, secrets);
      _error = null;
    } catch (e) {
      // Only AppException messages are written for users. Anything else is an
      // unexpected bug: log the scrubbed detail but show a stable message
      // instead of a raw Dart error such as a null-check failure.
      if (e is AppException) {
        _error = e.message;
      } else {
        logger.warning('connection', 'Unexpected ${config.protocolLabel} connection error: ${logger.scrub('$e')}');
        _error = 'Could not connect to the PS5 over ${config.protocolLabel}. '
            'Check the address, port and credentials, then try again.';
      }
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> disconnect() async {
    _error = null;
    _busy = true;
    notifyListeners();
    try {
      await sftp.disconnect();
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> clearPinnedHostKey() async {
    _config = _config.copyWith(clearPinnedHostKey: true);
    await _saveConfig();
    notifyListeners();
  }

  Future<void> forgetCredentials() async {
    await credentials.clear();
    _secrets = const ConnectionSecrets();
    _hasStoredCredentials = false;
    notifyListeners();
  }

  void clearError() {
    _error = null;
    notifyListeners();
  }

  @override
  void dispose() {
    sftp.removeListener(_onSftpChanged);
    super.dispose();
  }
}
