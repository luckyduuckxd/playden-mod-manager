enum AuthMethod { password, privateKey }

/// Non-secret connection settings. Secrets are kept separately in [ConnectionSecrets].
class ConnectionConfig {
  const ConnectionConfig({
    this.label = 'My PS5',
    this.host = '',
    this.port = 22,
    this.username = '',
    this.authMethod = AuthMethod.password,
    this.pinnedHostKey,
    this.rememberCredentials = true,
  });

  final String label;
  final String host;
  final int port;
  final String username;
  final AuthMethod authMethod;
  final String? pinnedHostKey;
  final bool rememberCredentials;

  bool get isComplete => host.trim().isNotEmpty && port > 0 && port <= 65535 && username.trim().isNotEmpty;

  String get endpoint => '$host:$port';

  ConnectionConfig copyWith({
    String? label,
    String? host,
    int? port,
    String? username,
    AuthMethod? authMethod,
    String? pinnedHostKey,
    bool clearPinnedHostKey = false,
    bool? rememberCredentials,
  }) {
    return ConnectionConfig(
      label: label ?? this.label,
      host: host ?? this.host,
      port: port ?? this.port,
      username: username ?? this.username,
      authMethod: authMethod ?? this.authMethod,
      pinnedHostKey: clearPinnedHostKey ? null : (pinnedHostKey ?? this.pinnedHostKey),
      rememberCredentials: rememberCredentials ?? this.rememberCredentials,
    );
  }

  Map<String, dynamic> toJson() => {
        'label': label,
        'host': host,
        'port': port,
        'username': username,
        'authMethod': authMethod.name,
        'pinnedHostKey': pinnedHostKey,
        'rememberCredentials': rememberCredentials,
      };

  factory ConnectionConfig.fromJson(Map<String, dynamic> json) => ConnectionConfig(
        label: json['label'] as String? ?? 'My PS5',
        host: json['host'] as String? ?? '',
        port: (json['port'] as num?)?.toInt() ?? 22,
        username: json['username'] as String? ?? '',
        authMethod: AuthMethod.values.firstWhere(
          (m) => m.name == json['authMethod'],
          orElse: () => AuthMethod.password,
        ),
        pinnedHostKey: json['pinnedHostKey'] as String?,
        rememberCredentials: json['rememberCredentials'] as bool? ?? true,
      );
}

/// Sensitive authentication material. Never log, serialize into preferences, or display.
class ConnectionSecrets {
  const ConnectionSecrets({this.password, this.privateKeyPem, this.passphrase});

  final String? password;
  final String? privateKeyPem;
  final String? passphrase;

  bool get hasPassword => password != null && password!.isNotEmpty;
  bool get hasPrivateKey => privateKeyPem != null && privateKeyPem!.trim().isNotEmpty;

  @override
  String toString() => 'ConnectionSecrets(redacted)';
}

enum ConnectionStatus { disconnected, connecting, connected, reconnecting, failed }

class ConnectionStateSnapshot {
  const ConnectionStateSnapshot({
    this.status = ConnectionStatus.disconnected,
    this.message,
    this.connectedAt,
    this.attempt = 0,
  });

  final ConnectionStatus status;
  final String? message;
  final DateTime? connectedAt;
  final int attempt;

  bool get isConnected => status == ConnectionStatus.connected;
  bool get isBusy => status == ConnectionStatus.connecting || status == ConnectionStatus.reconnecting;
}
