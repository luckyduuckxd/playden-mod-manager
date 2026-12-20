enum LogLevel { debug, info, warning, error }

extension LogLevelX on LogLevel {
  String get label => name.toUpperCase();
}

class LogEntry {
  const LogEntry({
    required this.timestamp,
    required this.level,
    required this.scope,
    required this.message,
  });

  final DateTime timestamp;
  final LogLevel level;
  final String scope;
  final String message;

  String toLine() =>
      '${timestamp.toUtc().toIso8601String()} [${level.label}] [$scope] $message';

  @override
  String toString() => toLine();
}
