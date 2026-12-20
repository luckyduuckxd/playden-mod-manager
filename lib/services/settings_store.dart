import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/connection_config.dart';
import 'logger.dart';

/// Non-secret preferences stored in SharedPreferences.
class AppSettings {
  const AppSettings({
    this.autoConnect = false,
    this.autoScanGames = true,
    this.warnBeforeInstallWithoutLoader = true,
    this.pollDownloadsWhileBrowsing = true,
  });

  final bool autoConnect;
  final bool autoScanGames;
  final bool warnBeforeInstallWithoutLoader;
  final bool pollDownloadsWhileBrowsing;

  AppSettings copyWith({
    bool? autoConnect,
    bool? autoScanGames,
    bool? warnBeforeInstallWithoutLoader,
    bool? pollDownloadsWhileBrowsing,
  }) {
    return AppSettings(
      autoConnect: autoConnect ?? this.autoConnect,
      autoScanGames: autoScanGames ?? this.autoScanGames,
      warnBeforeInstallWithoutLoader: warnBeforeInstallWithoutLoader ?? this.warnBeforeInstallWithoutLoader,
      pollDownloadsWhileBrowsing: pollDownloadsWhileBrowsing ?? this.pollDownloadsWhileBrowsing,
    );
  }

  Map<String, dynamic> toJson() => {
        'autoConnect': autoConnect,
        'autoScanGames': autoScanGames,
        'warnBeforeInstallWithoutLoader': warnBeforeInstallWithoutLoader,
        'pollDownloadsWhileBrowsing': pollDownloadsWhileBrowsing,
      };

  factory AppSettings.fromJson(Map<String, dynamic> json) => AppSettings(
        autoConnect: json['autoConnect'] as bool? ?? false,
        autoScanGames: json['autoScanGames'] as bool? ?? true,
        warnBeforeInstallWithoutLoader: json['warnBeforeInstallWithoutLoader'] as bool? ?? true,
        pollDownloadsWhileBrowsing: json['pollDownloadsWhileBrowsing'] as bool? ?? true,
      );
}

abstract class SettingsStore {
  Future<AppSettings> loadSettings();
  Future<void> saveSettings(AppSettings settings);
  Future<ConnectionConfig> loadConnectionConfig();
  Future<void> saveConnectionConfig(ConnectionConfig config);
}

class SharedPrefsSettingsStore implements SettingsStore {
  SharedPrefsSettingsStore(this._logger);

  static const String _settingsKey = 'app_settings_v1';
  static const String _connectionKey = 'connection_config_v1';

  final AppLogger _logger;

  Future<SharedPreferences> get _prefs async {
    try {
      return await SharedPreferences.getInstance();
    } catch (e) {
      _logger.warning('settings', 'Shared preferences are unavailable: ${_logger.scrub('$e')}');
      rethrow;
    }
  }

  @override
  Future<AppSettings> loadSettings() async {
    try {
      final prefs = await _prefs;
      final raw = prefs.getString(_settingsKey);
      if (raw == null || raw.isEmpty) return const AppSettings();
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) return AppSettings.fromJson(decoded);
      if (decoded is Map) return AppSettings.fromJson(Map<String, dynamic>.from(decoded));
    } catch (e) {
      _logger.warning('settings', 'Could not read settings, using defaults: ${_logger.scrub('$e')}');
    }
    return const AppSettings();
  }

  @override
  Future<void> saveSettings(AppSettings settings) async {
    final prefs = await _prefs;
    await prefs.setString(_settingsKey, jsonEncode(settings.toJson()));
  }

  @override
  Future<ConnectionConfig> loadConnectionConfig() async {
    try {
      final prefs = await _prefs;
      final raw = prefs.getString(_connectionKey);
      if (raw == null || raw.isEmpty) return const ConnectionConfig();
      final decoded = jsonDecode(raw);
      if (decoded is Map) return ConnectionConfig.fromJson(Map<String, dynamic>.from(decoded));
    } catch (e) {
      _logger.warning('settings', 'Could not read connection settings: ${_logger.scrub('$e')}');
    }
    return const ConnectionConfig();
  }

  @override
  Future<void> saveConnectionConfig(ConnectionConfig config) async {
    final prefs = await _prefs;
    // ConnectionConfig only holds non-secret values; secrets never reach SharedPreferences.
    await prefs.setString(_connectionKey, jsonEncode(config.toJson()));
  }
}

/// Secure credential storage abstraction. Secrets are never persisted in
/// SharedPreferences, the SQLite database or logs.
abstract class CredentialStore {
  Future<ConnectionSecrets?> load();
  Future<void> save(ConnectionSecrets secrets, {required ConnectionConfig config});
  Future<void> clear();
  Future<String?> storageWarning();
}

class SecureCredentialStore implements CredentialStore {
  SecureCredentialStore(this._logger, {FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  static const String _passwordKey = 'playden.sftp.password';
  static const String _privateKeyKey = 'playden.sftp.privateKeyPem';
  static const String _passphraseKey = 'playden.sftp.passphrase';

  final AppLogger _logger;
  final FlutterSecureStorage _storage;
  String? _warning;

  @override
  Future<String?> storageWarning() async => _warning;

  @override
  Future<ConnectionSecrets?> load() async {
    try {
      final password = await _storage.read(key: _passwordKey);
      final key = await _storage.read(key: _privateKeyKey);
      final passphrase = await _storage.read(key: _passphraseKey);
      if (password == null && key == null && passphrase == null) return null;
      final secrets = ConnectionSecrets(password: password, privateKeyPem: key, passphrase: passphrase);
      if (password != null) _logger.registerSecret(password);
      if (key != null) _logger.registerSecret(key);
      if (passphrase != null) _logger.registerSecret(passphrase);
      _warning = null;
      return secrets;
    } catch (e) {
      _warning = 'Secure storage is unavailable on this system (${_logger.scrub('$e')}). '
          'Credentials will not be saved and must be entered each time.';
      _logger.warning('settings', _warning!);
      return null;
    }
  }

  @override
  Future<void> save(ConnectionSecrets secrets, {required ConnectionConfig config}) async {
    try {
      if (!config.rememberCredentials) {
        await clear();
        return;
      }
      if (secrets.password != null && secrets.password!.isNotEmpty) {
        await _storage.write(key: _passwordKey, value: secrets.password);
        _logger.registerSecret(secrets.password);
      } else {
        await _storage.delete(key: _passwordKey);
      }
      if (secrets.privateKeyPem != null && secrets.privateKeyPem!.trim().isNotEmpty) {
        await _storage.write(key: _privateKeyKey, value: secrets.privateKeyPem);
        _logger.registerSecret(secrets.privateKeyPem);
      } else {
        await _storage.delete(key: _privateKeyKey);
      }
      if (secrets.passphrase != null && secrets.passphrase!.isNotEmpty) {
        await _storage.write(key: _passphraseKey, value: secrets.passphrase);
        _logger.registerSecret(secrets.passphrase);
      } else {
        await _storage.delete(key: _passphraseKey);
      }
      _warning = null;
    } catch (e) {
      _warning = 'Could not save credentials to secure storage (${_logger.scrub('$e')}). '
          'Enable a system keyring (e.g. gnome-keyring) to remember credentials.';
      _logger.warning('settings', _warning!);
    }
  }

  @override
  Future<void> clear() async {
    try {
      await _storage.delete(key: _passwordKey);
      await _storage.delete(key: _privateKeyKey);
      await _storage.delete(key: _passphraseKey);
    } catch (e) {
      _logger.warning('settings', 'Could not clear secure storage: ${_logger.scrub('$e')}');
    }
  }
}

/// In-memory credential store used in tests and as a fallback.
class MemoryCredentialStore implements CredentialStore {
  ConnectionSecrets? _secrets;

  @override
  Future<ConnectionSecrets?> load() async => _secrets;

  @override
  Future<void> save(ConnectionSecrets secrets, {required ConnectionConfig config}) async {
    _secrets = config.rememberCredentials ? secrets : null;
  }

  @override
  Future<void> clear() async {
    _secrets = null;
  }

  @override
  Future<String?> storageWarning() async => null;
}
