enum ConnectionProtocol { sftp, ftp }

enum AuthMethod { password, privateKey }

/// Non-secret connection settings. Secrets are kept separately in [ConnectionSecrets].
class ConnectionConfig {
  const ConnectionConfig({
    this.label = 'My PS5',
    this.protocol = ConnectionProtocol.sftp,
    this.host = '',
    this.port = 22,
    this.username = '',
    this.authMethod = AuthMethod.password,
    this.pinnedHostKey,
    this.rememberCredentials = true,
  });

  final String label;
  final ConnectionProtocol protocol;
  final String host;
  final int port;
  final String username;
  final AuthMethod authMethod;
  final String? pinnedHostKey;
  final bool rememberCredentials;

  int get defaultPort => protocol == ConnectionProtocol.ftp ? 21 : 22;

  /// Username actually sent to the server. FTP allows an optional username
  /// and falls back to the standard anonymous login.
  String get effectiveUsername {
    final trimmed = username.trim();
    if (trimmed.isNotEmpty) return trimmed;
    return protocol == ConnectionProtocol.ftp ? 'anonymous' : '';
  }

  bool get isComplete {
    if (host.trim().isEmpty || port <= 0 || port > 65535) return false;
    if (protocol == ConnectionProtocol.ftp) return true;
    return username.trim().isNotEmpty;
  }

  String get endpoint => '$host:$port';

  String get protocolLabel => protocol == ConnectionProtocol.ftp ? 'FTP' : 'SFTP';

  ConnectionConfig copyWith({
    String? label,
    ConnectionProtocol? protocol,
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
      protocol: protocol ?? this.protocol,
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
        'protocol': protocol.name,
        'host': host,
        'port': port,
        'username': username,
        'authMethod': authMethod.name,
        'pinnedHostKey': pinnedHostKey,
        'rememberCredentials': rememberCredentials,
      };

  factory ConnectionConfig.fromJson(Map<String, dynamic> json) => ConnectionConfig(
        label: json['label'] as String? ?? 'My PS5',
        protocol: ConnectionProtocol.values.firstWhere(
          (p) => p.name == json['protocol'],
          orElse: () => ConnectionProtocol.sftp,
        ),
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
