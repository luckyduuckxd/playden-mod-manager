import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/log_entry.dart';

/// File + in-memory logger. Secrets registered with [registerSecret] are
/// redacted from every message, detail and error before they reach memory or disk.
class AppLogger extends ChangeNotifier {
  AppLogger(this.logFile, {this.maxBytes = 2 * 1024 * 1024, this.memoryLimit = 600});

  final String logFile;
  final int maxBytes;
  final int memoryLimit;

  final List<LogEntry> _entries = [];
  final Set<String> _secrets = {};
  Future<void> _writeQueue = Future.value();
  bool _loaded = false;

  List<LogEntry> get entries => List.unmodifiable(_entries);

  void registerSecret(String? secret) {
    if (secret != null && secret.trim().isNotEmpty) {
      _secrets.add(secret);
    }
  }

  void unregisterSecret(String? secret) {
    if (secret != null) _secrets.remove(secret);
  }

  void clearSecrets() => _secrets.clear();

  String scrub(String input) {
    var result = input;
    for (final secret in _secrets) {
      if (secret.isNotEmpty) result = result.replaceAll(secret, '••••••••');
    }
    // Defensive redaction for common accidental credential patterns.
    result = result.replaceAll(
      RegExp(r'(password|passphrase)\s*[=:]\s*\S+', caseSensitive: false),
      '••••',
    );
    return result;
  }

  Future<void> loadRecent() async {
    if (_loaded) return;
    _loaded = true;
    final file = File(logFile);
    if (!await file.exists()) return;
    try {
      final lines = await file.readAsLines();
      final tail = lines.length > memoryLimit ? lines.sublist(lines.length - memoryLimit) : lines;
      final parsed = <LogEntry>[];
      for (final line in tail) {
        final entry = _parseLine(line);
        if (entry != null) parsed.add(entry);
      }
      _entries
        ..clear()
        ..addAll(parsed);
      notifyListeners();
    } catch (_) {
      // Logging must never crash the app.
    }
  }

  LogEntry? _parseLine(String line) {
    final match = RegExp(r'^(\S+) \[(\w+)\] \[([^\]]+)\] (.*)$').firstMatch(line);
    if (match == null) return null;
    return LogEntry(
      timestamp: DateTime.tryParse(match.group(1)!)?.toLocal() ?? DateTime.now(),
      level: LogLevel.values.firstWhere((l) => l.label == match.group(2), orElse: () => LogLevel.info),
      scope: match.group(3)!,
      message: match.group(4)!,
    );
  }

  void debug(String scope, String message) => _log(LogLevel.debug, scope, message);
  void info(String scope, String message) => _log(LogLevel.info, scope, message);
  void warning(String scope, String message) => _log(LogLevel.warning, scope, message);

  void error(String scope, String message, [Object? error, StackTrace? stackTrace]) {
    final buffer = StringBuffer(message);
    if (error != null) buffer.write(' | ${error.runtimeType}: $error');
    if (stackTrace != null) {
      final frames = stackTrace.toString().split('\n').take(8).join(' <- ');
      buffer.write(' | $frames');
    }
    _log(LogLevel.error, scope, buffer.toString());
  }

  void _log(LogLevel level, String scope, String message) {
    final cleanMessage = scrub(message.replaceAll('\n', ' ⏎ '));
    final entry = LogEntry(
      timestamp: DateTime.now(),
      level: level,
      scope: scope,
      message: cleanMessage,
    );
    _entries.add(entry);
    if (_entries.length > memoryLimit) {
      _entries.removeRange(0, _entries.length - memoryLimit);
    }
    notifyListeners();
    _writeQueue = _writeQueue.then((_) => _append(entry)).catchError((_) {});
  }

  Future<void> _append(LogEntry entry) async {
    try {
      final file = File(logFile);
      await file.parent.create(recursive: true);
      await file.writeAsString('${entry.toLine()}\n', mode: FileMode.append, flush: false);
      if (await file.length() > maxBytes) {
        final rotated = File('$logFile.1');
        if (await rotated.exists()) await rotated.delete();
        await file.rename(rotated.path);
      }
    } catch (_) {
      // Disk full or read-only storage: keep in-memory logs only.
    }
  }

  Future<void> flush() => _writeQueue;

  Future<String> readLogFile() async {
    final file = File(logFile);
    if (!await file.exists()) return '';
    return file.readAsString();
  }

  Future<void> clearLogFile() async {
    _entries.clear();
    notifyListeners();
    try {
      final file = File(logFile);
      if (await file.exists()) await file.writeAsString('');
      final rotated = File('$logFile.1');
      if (await rotated.exists()) await rotated.delete();
    } catch (_) {}
  }
}
