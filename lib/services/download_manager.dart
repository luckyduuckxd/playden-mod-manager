import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../core/app_exception.dart';
import '../core/app_paths.dart';
import '../data/app_database.dart';
import '../models/download_task.dart';
import 'logger.dart';

/// Downloads Thunderstore packages over HTTPS with progress, cancellation,
/// retry and persistence. Files are written to a `.part` file first so a
/// failed download never looks complete.
class DownloadManager extends ChangeNotifier {
  DownloadManager({
    required this.paths,
    required this.database,
    required this.logger,
    http.Client? client,
  }) : _client = client ?? http.Client();

  static const int _maxPackageBytes = 512 * 1024 * 1024;
  static const String _userAgent = 'PlayDenModManager/1.0';

  final AppPaths paths;
  final AppDatabase database;
  final AppLogger logger;
  final http.Client _client;

  final List<DownloadTask> _tasks = [];
  final Map<String, _ActiveDownload> _active = {};
  final Map<String, Completer<DownloadTask>> _waiters = {};
  bool _loaded = false;
  bool _disposed = false;

  List<DownloadTask> get tasks => List.unmodifiable(_tasks);
  bool get hasActive => _tasks.any((t) => t.status.isActive);
  int get activeCount => _tasks.where((t) => t.status.isActive).length;

  DownloadTask? byId(String id) {
    for (final t in _tasks) {
      if (t.id == id) return t;
    }
    return null;
  }

  DownloadTask? completedFile(String gameId, String namespace, String name, String version) {
    for (final t in _tasks) {
      if (t.gameId == gameId &&
          t.namespace == namespace &&
          t.name == name &&
          t.version == version &&
          t.status == DownloadStatus.completed) {
        return t;
      }
    }
    return null;
  }

  Future<void> loadFromDatabase() async {
    if (_loaded) return;
    _loaded = true;
    final stored = await database.loadDownloads();
    final now = DateTime.now();
    for (final task in stored) {
      var restored = task;
      if (task.status.isActive) {
        // The process died mid-download; do not pretend it completed.
        restored = task.copyWith(status: DownloadStatus.failed, error: 'Interrupted — tap Retry to download again.', updatedAt: now);
        await database.saveDownload(restored);
      } else if (task.status == DownloadStatus.completed && !await File(task.filePath).exists()) {
        restored = task.copyWith(status: DownloadStatus.failed, error: 'Downloaded file was removed from disk.', updatedAt: now);
        await database.saveDownload(restored);
      }
      _tasks.add(restored);
    }
    _sort();
    _notify();
    // Resume anything left in the queue.
    for (final task in _tasks.where((t) => t.status == DownloadStatus.queued).toList()) {
      unawaited(_run(task));
    }
  }

  Future<DownloadTask> enqueue({
    required String gameId,
    required String namespace,
    required String name,
    required String version,
    String? url,
  }) async {
    final existing = completedFile(gameId, namespace, name, version);
    if (existing != null && await File(existing.filePath).exists()) {
      return existing;
    }
    final activeExisting = _tasks.where((t) =>
        t.gameId == gameId &&
        t.namespace == namespace &&
        t.name == name &&
        t.version == version &&
        t.status.isActive);
    if (activeExisting.isNotEmpty) return activeExisting.first;

    final id = 'dl_${DateTime.now().microsecondsSinceEpoch}_${_tasks.length}';
    final task = DownloadTask(
      id: id,
      gameId: gameId,
      namespace: namespace,
      name: name,
      version: version,
      url: url ?? 'https://thunderstore.io/package/download/$namespace/$name/$version/',
      filePath: p.join(paths.downloadsDir, _safeSegment(gameId), '$namespace-$name-$version.zip'),
      status: DownloadStatus.queued,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
    _tasks.insert(0, task);
    await database.saveDownload(task);
    _notify();
    unawaited(_run(task));
    return task;
  }

  /// Waits until the task reaches a terminal state.
  Future<DownloadTask> waitFor(String taskId) {
    final task = byId(taskId);
    if (task == null) return Future.error(DownloadException('Unknown download task.'));
    if (task.status.isTerminal) return Future.value(task);
    final completer = _waiters.putIfAbsent(taskId, Completer<DownloadTask>.new);
    return completer.future;
  }

  Future<void> retry(String taskId) async {
    final task = byId(taskId);
    if (task == null || task.status.isActive) return;
    final reset = task.copyWith(
      status: DownloadStatus.queued,
      error: null,
      clearError: true,
      receivedBytes: 0,
      progress: 0,
      bytesPerSecond: 0,
      updatedAt: DateTime.now(),
    );
    _replace(reset);
    await database.saveDownload(reset);
    _notify();
    unawaited(_run(reset));
  }

  void cancel(String taskId) {
    _active[taskId]?.cancel();
  }

  Future<void> remove(String taskId, {bool deleteFile = true}) async {
    final task = byId(taskId);
    if (task == null) return;
    if (task.status.isActive) {
      cancel(taskId);
      // Give the cancelled stream a moment to unwind before removing the record.
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    _tasks.removeWhere((t) => t.id == taskId);
    await database.deleteDownload(taskId);
    if (deleteFile) {
      try {
        final file = File(task.filePath);
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
    _completeWaiters(taskId, byId(taskId));
    _notify();
  }

  Future<void> clearFinished() async {
    for (final task in _tasks.where((t) => t.status.isTerminal).toList()) {
      await remove(task.id, deleteFile: false);
    }
  }

  String _safeSegment(String value) => value.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');

  void _replace(DownloadTask task) {
    final idx = _tasks.indexWhere((t) => t.id == task.id);
    if (idx >= 0) {
      _tasks[idx] = task;
    } else {
      _tasks.insert(0, task);
    }
  }

  Future<void> _run(DownloadTask task) async {
    if (_active.containsKey(task.id)) return;
    final active = _ActiveDownload();
    _active[task.id] = active;
    final startedAt = DateTime.now();
    IOSink? sink;
    File? partFile;
    try {
      final uri = Uri.tryParse(task.url);
      if (uri == null || uri.scheme.toLowerCase() != 'https' || uri.host.isEmpty) {
        throw DownloadException('Refusing to download from a non-HTTPS address.');
      }
      var current = task.copyWith(status: DownloadStatus.downloading, progress: 0, bytesPerSecond: 0, updatedAt: DateTime.now());
      _replace(current);
      _notify();

      final request = http.Request('GET', uri)
        ..followRedirects = true
        ..maxRedirects = 6
        ..headers.addAll({'User-Agent': _userAgent, 'Accept': 'application/octet-stream'});
      final response = await _client.send(request).timeout(const Duration(seconds: 30));
      if (response.statusCode != 200) {
        await response.stream.drain<void>();
        throw DownloadException('Download server returned HTTP ${response.statusCode}.');
      }
      final finalUrl = response.request?.url;
      if (finalUrl != null && finalUrl.scheme.toLowerCase() != 'https') {
        throw DownloadException('Download was redirected to an insecure address.');
      }
      final total = response.contentLength ?? (task.totalBytes ?? -1);
      if (total > _maxPackageBytes) {
        await response.stream.drain<void>();
        throw DownloadException('Package is larger than the 512 MB safety limit.');
      }

      partFile = File('${task.filePath}.part');
      await partFile.parent.create(recursive: true);
      if (await partFile.exists()) await partFile.delete();
      sink = partFile.openWrite();
      var received = 0;
      var lastNotify = DateTime.now();
      var lastBytes = 0;
      var lastBytesAt = DateTime.now();
      final done = Completer<void>();
      active.doneCompleter = done;
      active.subscription = response.stream.listen(
        (chunk) {
          if (active.cancelled) return;
          received += chunk.length;
          if (received > _maxPackageBytes) {
            active.cancelled = true;
            active.subscription?.cancel();
            if (!done.isCompleted) done.completeError(DownloadException('Package exceeded the 512 MB safety limit.'));
            return;
          }
          sink!.add(chunk);
          final now = DateTime.now();
          if (now.difference(lastNotify).inMilliseconds >= 200) {
            final elapsed = now.difference(lastBytesAt).inMilliseconds;
            final speed = elapsed > 0 ? (received - lastBytes) * 1000 / elapsed : null;
            final fraction = total > 0 ? received / total : null;
            current = current.copyWith(
              receivedBytes: received,
              totalBytes: total > 0 ? total : null,
              progress: fraction,
              bytesPerSecond: speed,
              updatedAt: now,
            );
            _replace(current);
            lastNotify = now;
            lastBytes = received;
            lastBytesAt = now;
            _notify();
          }
        },
        onError: (Object error) {
          if (!done.isCompleted) done.completeError(error);
        },
        onDone: () {
          if (!done.isCompleted) done.complete();
        },
        cancelOnError: true,
      );
      await done.future.timeout(const Duration(minutes: 20));

      if (active.cancelled) throw CancelledException();
      await sink.flush();
      await sink.close();
      sink = null;

      if (total > 0 && received != total) {
        throw DownloadException('Download was incomplete ($received of $total bytes).');
      }
      final target = File(task.filePath);
      if (await target.exists()) await target.delete();
      await partFile.rename(task.filePath);
      partFile = null;

      current = current.copyWith(
        status: DownloadStatus.completed,
        receivedBytes: received,
        totalBytes: total > 0 ? total : null,
        progress: 1,
        clearError: true,
        updatedAt: DateTime.now(),
      );
      _replace(current);
      await database.saveDownload(current);
      final seconds = DateTime.now().difference(startedAt).inMilliseconds / 1000;
      logger.info('download', 'Downloaded ${task.namespace}-${task.name}-${task.version} (${(received / 1024).toStringAsFixed(0)} KB in ${seconds.toStringAsFixed(1)} s).');
      _completeWaiters(task.id, current);
    } on CancelledException {
      await _safeClose(sink);
      await _safeDelete(partFile);
      final cancelled = (byId(task.id) ?? task).copyWith(
        status: DownloadStatus.canceled,
        error: 'Canceled.',
        progress: 0,
        bytesPerSecond: 0,
        updatedAt: DateTime.now(),
      );
      _replace(cancelled);
      await database.saveDownload(cancelled);
      _completeWaiters(task.id, cancelled);
    } catch (e) {
      await _safeClose(sink);
      await _safeDelete(partFile);
      if (active.cancelled) {
        final cancelled = (byId(task.id) ?? task).copyWith(
          status: DownloadStatus.canceled,
          error: 'Canceled.',
          progress: 0,
          bytesPerSecond: 0,
          updatedAt: DateTime.now(),
        );
        _replace(cancelled);
        await database.saveDownload(cancelled);
        _completeWaiters(task.id, cancelled);
      } else {
        final message = e is AppException ? e.message : 'Download failed: $e';
        logger.warning('download', 'Failed to download ${task.namespace}-${task.name}-${task.version}: $message');
        final failed = (byId(task.id) ?? task).copyWith(
          status: DownloadStatus.failed,
          error: message,
          bytesPerSecond: 0,
          updatedAt: DateTime.now(),
        );
        _replace(failed);
        await database.saveDownload(failed);
        _completeWaiters(task.id, failed);
      }
    } finally {
      _active.remove(task.id);
      _notify();
    }
  }

  Future<void> _safeClose(IOSink? sink) async {
    try {
      await sink?.close();
    } catch (_) {}
  }

  Future<void> _safeDelete(File? file) async {
    try {
      if (file != null && await file.exists()) await file.delete();
    } catch (_) {}
  }

  void _completeWaiters(String taskId, DownloadTask? task) {
    final waiter = _waiters.remove(taskId);
    if (waiter != null && !waiter.isCompleted) {
      if (task == null) {
        waiter.completeError(DownloadException('Download was removed.'));
      } else {
        waiter.complete(task);
      }
    }
  }

  void _sort() {
    _tasks.sort((a, b) => b.createdAt.compareTo(a.createdAt));
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final a in _active.values) {
      a.cancel();
    }
    super.dispose();
  }
}

class _ActiveDownload {
  bool cancelled = false;
  StreamSubscription<List<int>>? subscription;
  Completer<void>? doneCompleter;

  void cancel() {
    cancelled = true;
    final done = doneCompleter;
    if (done != null && !done.isCompleted) done.complete();
    subscription?.cancel();
  }
}
