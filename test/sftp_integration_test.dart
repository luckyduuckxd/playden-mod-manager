import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:playden_mod_manager/core/app_exception.dart';
import 'package:playden_mod_manager/models/connection_config.dart';
import 'package:playden_mod_manager/models/remote_entry.dart';
import 'package:playden_mod_manager/services/logger.dart';
import 'package:playden_mod_manager/services/sftp_service.dart';

/// End-to-end SFTP tests against a real SSH/SFTP protocol server implemented
/// with Paramiko (see test/support/paramiko_sftp_server.py). This exercises
/// SftpService's actual dartssh2 wire calls: auth, host-key pinning, listing,
/// stat, mkdir, upload/download with progress, chmod, rename, replace and
/// removal. It is NOT a PS5 and does not test PlayDen-specific server quirks.

String? _findParamikoPython() {
  final candidates = <String>[
    if (Platform.environment['PLAYDEN_TEST_PYTHON'] != null) Platform.environment['PLAYDEN_TEST_PYTHON']!,
    '/tmp/opencode/paramiko_venv/bin/python',
    'python3',
  ];
  for (final candidate in candidates) {
    try {
      final result = Process.runSync(candidate, ['-c', 'import paramiko']);
      if (result.exitCode == 0) return candidate;
    } catch (_) {
      // Try next candidate.
    }
  }
  return null;
}

void main() {
  final python = _findParamikoPython();
  final skipReason = python == null
      ? 'Paramiko SFTP fixture unavailable (install paramiko or set PLAYDEN_TEST_PYTHON).'
      : null;

  group('SftpService against Paramiko SFTP server', () {
    late Directory tempDir;
    late Process server;
    late int port;
    late String clientKeyPath;
    late String serverRoot;
    const password = 'test-password-123';
    late AppLogger logger;

    setUpAll(() async {
      if (python == null) return;
      tempDir = await Directory.systemTemp.createTemp('playden_sftp_it_');
      clientKeyPath = p.join(tempDir.path, 'client_rsa.pem');
      serverRoot = p.join(tempDir.path, 'remote_root');
      final script = p.join(Directory.current.path, 'test', 'support', 'paramiko_sftp_server.py');
      server = await Process.start(python, [
        script,
        '--root', serverRoot,
        '--host-key', p.join(tempDir.path, 'host_rsa.pem'),
        '--client-key-out', clientKeyPath,
        '--password', password,
      ]);
      final ready = Completer<int>();
      final stderrBuffer = StringBuffer();
      server.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
        if (line.startsWith('READY ') && !ready.isCompleted) {
          ready.complete(int.parse(line.substring(6).trim()));
        }
      });
      server.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen(stderrBuffer.writeln);
      server.exitCode.then((code) {
        if (!ready.isCompleted) {
          ready.completeError(StateError('Paramiko fixture exited with $code: $stderrBuffer'));
        }
      });
      port = await ready.future.timeout(const Duration(seconds: 30));
    });

    tearDownAll(() async {
      if (python == null) return;
      server.kill(ProcessSignal.sigterm);
      try {
        await server.exitCode.timeout(const Duration(seconds: 5));
      } catch (_) {
        server.kill(ProcessSignal.sigkill);
      }
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {}
    });

    setUp(() async {
      logger = AppLogger(p.join(tempDir.path, 'sftp_test.log'));
    });

    tearDown(() async {
      await logger.flush();
    });

    ConnectionConfig passwordConfig({String? pinnedHostKey, int? overridePort}) => ConnectionConfig(
          label: 'Paramiko fixture',
          host: '127.0.0.1',
          port: overridePort ?? port,
          username: 'root',
          authMethod: AuthMethod.password,
          pinnedHostKey: pinnedHostKey,
          rememberCredentials: false,
        );

    test('connects, pins host key and performs full file lifecycle over SFTP', () async {
      String? pinned;
      final sftp = SftpService(logger, autoReconnect: false, onPinnedHostKeyChanged: (value) async => pinned = value);
      addTearDown(sftp.dispose);

      await sftp.connect(passwordConfig(), const ConnectionSecrets(password: password));
      expect(sftp.isConnected, isTrue);
      expect(sftp.state.status, ConnectionStatus.connected);
      expect(pinned, isNotNull);
      expect(pinned, matches(RegExp(r'^(ssh-rsa|rsa-sha2-\d+) \S+$')));
      expect(sftp.activeHostKey, pinned);
      expect(logger.entries.any((e) => e.message.contains(password)), isFalse);

      const gameRoot = '/data/playden-games/3241660';
      const modDir = '$gameRoot/BepInEx/plugins/TestMod';

      // mkdir -p semantics, existing directories are not recreated.
      final created = await sftp.ensureDirectory(modDir);
      expect(
        created,
        containsAllInOrder([gameRoot, '$gameRoot/BepInEx', '$gameRoot/BepInEx/plugins', modDir]),
      );
      expect(created.last, modDir);
      expect(await sftp.ensureDirectory(modDir), isEmpty);
      final dirStat = await sftp.stat(modDir);
      expect(dirStat?.type, RemoteEntryType.directory);
      expect(await sftp.exists(modDir), isTrue);
      expect(await sftp.exists('$gameRoot/does-not-exist'), isFalse);
      expect(await sftp.stat('$gameRoot/does-not-exist'), isNull);

      // Upload a 200 KiB file with progress, verify size/mode/content, download it back.
      final payload = Uint8List.fromList(List<int>.generate(200 * 1024, (i) => (i * 7 + 13) % 251));
      final localSource = File(p.join(tempDir.path, 'payload.dll'));
      await localSource.writeAsBytes(payload);
      const dllPath = '$modDir/TestMod.dll';
      var uploadSent = 0;
      await sftp.uploadFile(localSource.path, dllPath, mode: 0x1a4, onProgress: (sent, total) {
        uploadSent = sent;
        expect(total, payload.length);
      });
      expect(uploadSent, payload.length);
      final dllStat = await sftp.stat(dllPath);
      expect(dllStat?.type, RemoteEntryType.file);
      expect(dllStat?.size, payload.length);
      expect(dllStat?.mode, isNotNull);
      expect(dllStat!.mode! & 0x1ff, 0x1a4, reason: 'non-executable file must be 0644');

      final downloaded = p.join(tempDir.path, 'downloaded.dll');
      var lastReceived = 0;
      await sftp.downloadFile(dllPath, downloaded, onProgress: (received, total) {
        lastReceived = received;
        expect(total, payload.length);
      });
      expect(lastReceived, payload.length);
      expect(await File(downloaded).readAsBytes(), payload);
      expect(await sftp.readBytes(dllPath), payload);
      await expectLater(sftp.readBytes(dllPath, maxBytes: 10), throwsA(isA<RemoteOperationException>()));

      // Executable mode.
      const exePath = '$modDir/tool.sh';
      final exeSource = File(p.join(tempDir.path, 'tool.sh'))..writeAsStringSync('#!/bin/sh\necho ok\n');
      await sftp.uploadFile(exeSource.path, exePath, mode: 0x1ed);
      expect((await sftp.stat(exePath))!.mode! & 0x1ff, 0x1ed, reason: 'executable file must be 0755');

      // writeBytes / setPermissions / rename.
      const notePath = '$modDir/note.txt';
      await sftp.writeBytes(notePath, Uint8List.fromList(utf8.encode('hello sftp')));
      expect(utf8.decode(await sftp.readBytes(notePath)), 'hello sftp');
      expect((await sftp.stat(notePath))!.mode! & 0x1ff, 0x1a4);
      await sftp.setPermissions(notePath, 0x180);
      expect((await sftp.stat(notePath))!.mode! & 0x1ff, 0x180);
      const noteRenamed = '$modDir/note-renamed.txt';
      await sftp.rename(notePath, noteRenamed);
      expect(await sftp.exists(notePath), isFalse);
      expect(await sftp.exists(noteRenamed), isTrue);

      // Listing reports names, types, sizes and modes.
      final entries = await sftp.list(modDir);
      expect(entries.map((e) => e.name).toList(), ['note-renamed.txt', 'TestMod.dll', 'tool.sh']);
      expect(entries.every((e) => e.isFile), isTrue);
      final listedDll = entries.firstWhere((e) => e.name == 'TestMod.dll');
      expect(listedDll.path, dllPath);
      expect(listedDll.size, payload.length);
      expect(listedDll.mode! & 0x1ff, 0x1a4);

      // Atomic replace (posix-rename / fallback) overwrites an existing file.
      final replacement = Uint8List.fromList(utf8.encode('replacement-content'));
      final replacementLocal = File(p.join(tempDir.path, 'replacement.bin'));
      await replacementLocal.writeAsBytes(replacement);
      const tempPath = '$dllPath.playden-tmp-1';
      await sftp.uploadFile(replacementLocal.path, tempPath, mode: 0x1a4);
      await sftp.replaceWithTemp(tempPath, dllPath);
      expect(await sftp.exists(tempPath), isFalse);
      expect(await sftp.readBytes(dllPath), replacement);
      expect((await sftp.stat(dllPath))!.mode! & 0x1ff, 0x1a4);

      // Removing a missing file is a no-op.
      await sftp.removeFile('$modDir/missing.file');
      await sftp.removeFile(noteRenamed);
      await sftp.removeFile(exePath);
      expect(await sftp.exists(noteRenamed), isFalse);

      // Directory helpers.
      expect(await sftp.isDirectoryEmpty(modDir), isFalse);
      expect(await sftp.removeDirectoryIfEmpty(modDir), isFalse);
      await sftp.removeFile(dllPath);
      expect(await sftp.isDirectoryEmpty(modDir), isTrue);
      expect(await sftp.removeDirectoryIfEmpty(modDir), isTrue);
      expect(await sftp.exists(modDir), isFalse);
      expect(await sftp.removeDirectoryIfEmpty(modDir), isFalse);

      // Host key pinning: the captured key is accepted, a different key is rejected.
      await sftp.disconnect();
      expect(sftp.isConnected, isFalse);

      final pinnedOk = SftpService(logger, autoReconnect: false);
      addTearDown(pinnedOk.dispose);
      await pinnedOk.connect(passwordConfig(pinnedHostKey: pinned), const ConnectionSecrets(password: password));
      expect(pinnedOk.isConnected, isTrue);
      await pinnedOk.disconnect();

      final pinnedBad = SftpService(logger, autoReconnect: false);
      addTearDown(pinnedBad.dispose);
      await expectLater(
        pinnedBad.connect(passwordConfig(pinnedHostKey: 'ssh-rsa AAAAdifferenthostkey'), const ConnectionSecrets(password: password)),
        throwsA(isA<ConnectionException>()),
      );
      expect(pinnedBad.isConnected, isFalse);

      // Wrong password and unreachable port produce clear errors and no leaked secrets.
      final wrongPass = SftpService(logger, autoReconnect: false);
      addTearDown(wrongPass.dispose);
      const wrongSecret = 'definitely-not-the-password';
      await expectLater(
        wrongPass.connect(passwordConfig(), const ConnectionSecrets(password: wrongSecret)),
        throwsA(isA<ConnectionException>().having((e) => e.message, 'message', contains('Authentication failed'))),
      );

      final wrongPort = SftpService(logger, autoReconnect: false);
      addTearDown(wrongPort.dispose);
      final closedPort = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final deadPort = closedPort.port;
      await closedPort.close();
      await expectLater(
        wrongPort.connect(passwordConfig(overridePort: deadPort), const ConnectionSecrets(password: password)),
        throwsA(isA<ConnectionException>()),
      );

      await logger.flush();
      final diskLog = await logger.readLogFile();
      expect(diskLog, isNot(contains(password)));
      expect(diskLog, isNot(contains(wrongSecret)));
    }, skip: skipReason);

    test('authenticates with an RSA private key over SFTP', () async {
      final pem = await File(clientKeyPath).readAsString();
      expect(pem, contains('PRIVATE KEY'));
      String? pinned;
      final sftp = SftpService(logger, autoReconnect: false, onPinnedHostKeyChanged: (value) async => pinned = value);
      addTearDown(sftp.dispose);

      final config = passwordConfig().copyWith(authMethod: AuthMethod.privateKey);
      await sftp.connect(config, ConnectionSecrets(privateKeyPem: pem));
      expect(sftp.isConnected, isTrue);
      expect(pinned, matches(RegExp(r'^(ssh-rsa|rsa-sha2-\d+) \S+$')));

      const dir = '/data/playden-games/keyauth';
      await sftp.ensureDirectory(dir);
      await sftp.writeBytes('$dir/hello.txt', Uint8List.fromList(utf8.encode('key auth works')));
      expect(utf8.decode(await sftp.readBytes('$dir/hello.txt')), 'key auth works');
      await sftp.disconnect();

      // The private key is registered as a secret and never appears in logs.
      await logger.flush();
      expect(logger.scrub(pem), '••••••••');
      final diskLog = await logger.readLogFile();
      expect(diskLog, isNot(contains('BEGIN RSA PRIVATE KEY')));
      expect(logger.entries.any((e) => e.message.contains('BEGIN RSA PRIVATE KEY')), isFalse);

      // Invalid key material fails before connecting.
      final badKey = SftpService(logger, autoReconnect: false);
      addTearDown(badKey.dispose);
      await expectLater(
        badKey.connect(config, const ConnectionSecrets(privateKeyPem: 'not a key')),
        throwsA(isA<ConnectionException>()),
      );
    }, skip: skipReason);
  }, skip: skipReason);
}
