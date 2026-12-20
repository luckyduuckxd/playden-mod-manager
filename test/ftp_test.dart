import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:playden_mod_manager/controllers/connection_controller.dart';
import 'package:playden_mod_manager/core/app_exception.dart';
import 'package:playden_mod_manager/models/connection_config.dart';
import 'package:playden_mod_manager/models/remote_entry.dart';
import 'package:playden_mod_manager/services/ftp_service.dart';
import 'package:playden_mod_manager/services/logger.dart';
import 'package:playden_mod_manager/services/remote_connection_service.dart';
import 'package:playden_mod_manager/services/settings_store.dart';

/// Unit tests for FTP configuration/parsing plus end-to-end FTP tests against
/// a real pyftpdlib server (see test/support/pyftpdlib_server.py). The fixture
/// is a local Python test server, not a PS5.

String? _findPyftpdlibPython() {
  final candidates = <String>[
    if (Platform.environment['PLAYDEN_TEST_PYTHON'] != null) Platform.environment['PLAYDEN_TEST_PYTHON']!,
    '/tmp/opencode/pyftpdlib_venv/bin/python',
    'python3',
  ];
  for (final candidate in candidates) {
    try {
      final result = Process.runSync(candidate, ['-c', 'import pyftpdlib']);
      if (result.exitCode == 0) return candidate;
    } catch (_) {
      // Try next candidate.
    }
  }
  return null;
}

void main() {
  group('FTP connection configuration', () {
    test('FTP serializes its protocol and allows anonymous blank credentials', () {
      const config = ConnectionConfig(
        protocol: ConnectionProtocol.ftp,
        host: '192.168.1.50',
        port: 21,
        username: '',
      );
      expect(config.isComplete, isTrue);
      expect(config.effectiveUsername, 'anonymous');
      expect(config.defaultPort, 21);
      final json = config.toJson();
      expect(json['protocol'], 'ftp');
      final roundTrip = ConnectionConfig.fromJson(Map<String, dynamic>.from(jsonDecode(jsonEncode(json)) as Map));
      expect(roundTrip.protocol, ConnectionProtocol.ftp);
      expect(roundTrip.port, 21);
    });

    test('legacy configs without protocol default to SFTP and still require a username', () {
      final config = ConnectionConfig.fromJson({'host': '10.0.0.2', 'port': 22, 'username': ''});
      expect(config.protocol, ConnectionProtocol.sftp);
      expect(config.isComplete, isFalse);
      expect(config.effectiveUsername, '');
    });
  });

  group('FTP listing parsers', () {
    test('parses MLSD facts and skips cdir/pdir', () {
      const text = 'type=cdir;modify=20260102030405; /data\r\n'
          'type=dir;modify=20260102030405; playden-games\r\n'
          'type=file;size=1234;modify=20260102030405; readme.txt\r\n'
          'type=OS.unix=slink;size=7;modify=20260102030405; link name\r\n';
      final entries = FtpListingParser.parseMlsd(text, '/data');
      expect(entries.map((e) => e.name), ['playden-games', 'readme.txt', 'link name']);
      expect(entries[0].type, RemoteEntryType.directory);
      expect(entries[0].path, '/data/playden-games');
      expect(entries[1].type, RemoteEntryType.file);
      expect(entries[1].size, 1234);
      expect(entries[1].modified, DateTime.utc(2026, 1, 2, 3, 4, 5));
      expect(entries[2].type, RemoteEntryType.link);
    });

    test('parses Unix LIST output including spaces, symlinks and permissions', () {
      const text = 'total 12\n'
          'drwxr-xr-x    2 root     root         4096 Jan 02 03:04 BepInEx\n'
          '-rw-r--r--    1 root     root         1234 Jan 02 2025 Game File.dll\n'
          'lrwxrwxrwx    1 root     root            7 Jan 02 03:04 latest -> v1.2.3\n'
          '-rwxr-x---    1 root     root          420 Dec 31 23:59 start.sh\n';
      final entries = FtpListingParser.parseUnixList(text, '/data/playden-games/123');
      expect(entries.length, 4);
      expect(entries[0].name, 'BepInEx');
      expect(entries[0].isDirectory, isTrue);
      expect(entries[0].permissions, 0x1ed);
      expect(entries[1].name, 'Game File.dll');
      expect(entries[1].type, RemoteEntryType.file);
      expect(entries[1].size, 1234);
      expect(entries[1].modified!.year, 2025);
      expect(entries[2].type, RemoteEntryType.link);
      expect(entries[2].name, 'latest');
      expect(entries[3].permissions, 0x1e8);
    });

    test('parses an MLST fact line', () {
      final item = FtpListingParser.parseMlsxLine(' type=file;size=99;modify=20260708091011; /a/b.bin');
      expect(item, isNotNull);
      expect(item!.type, RemoteEntryType.file);
      expect(item.name, '/a/b.bin');
      expect(item.size, 99);
      expect(item.modified, DateTime.utc(2026, 7, 8, 9, 10, 11));
    });
  });

  final python = _findPyftpdlibPython();
  final skipReason = python == null
      ? 'pyftpdlib FTP fixture unavailable (install pyftpdlib or set PLAYDEN_TEST_PYTHON).'
      : null;

  group('FtpService against pyftpdlib FTP server', () {
    late Directory tempDir;
    late Process server;
    late int port;
    late String serverRoot;
    const user = 'ps5';
    const password = 'test-password-123';
    late AppLogger logger;

    setUpAll(() async {
      if (python == null) return;
      tempDir = await Directory.systemTemp.createTemp('playden_ftp_it_');
      serverRoot = p.join(tempDir.path, 'remote_root');
      await Directory(serverRoot).create(recursive: true);
      final script = p.join(Directory.current.path, 'test', 'support', 'pyftpdlib_server.py');
      server = await Process.start(python, [
        script,
        '--root', serverRoot,
        '--user', user,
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
          ready.completeError(StateError('pyftpdlib fixture exited with $code: $stderrBuffer'));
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
      logger = AppLogger(p.join(tempDir.path, 'ftp_test.log'));
    });

    tearDown(() async {
      await logger.flush();
    });

    ConnectionConfig ftpConfig({String? username, int? overridePort}) => ConnectionConfig(
          label: 'pyftpdlib fixture',
          protocol: ConnectionProtocol.ftp,
          host: '127.0.0.1',
          port: overridePort ?? port,
          username: username ?? '',
          rememberCredentials: false,
        );

    test('anonymous FTP connects and performs a full file lifecycle', () async {
      final ftp = FtpService(logger, autoReconnect: false);
      addTearDown(ftp.dispose);
      await ftp.connect(ftpConfig(), const ConnectionSecrets());
      expect(ftp.isConnected, isTrue);
      expect(ftp.state.status, ConnectionStatus.connected);

      const gameRoot = '/data/playden-games/3241660';
      const modDir = '$gameRoot/BepInEx/plugins/TestMod';
      final created = await ftp.ensureDirectory(modDir);
      expect(created, containsAllInOrder(['/data', '/data/playden-games', gameRoot, '$gameRoot/BepInEx', '$gameRoot/BepInEx/plugins', modDir]));
      expect(created.last, modDir);
      expect(await ftp.ensureDirectory(modDir), isEmpty);

      final dirStat = await ftp.stat(modDir);
      expect(dirStat, isNotNull);
      expect(dirStat!.isDirectory, isTrue);
      expect(await ftp.exists(modDir), isTrue);
      expect(await ftp.exists('$gameRoot/does-not-exist'), isFalse);
      expect(await ftp.stat('$gameRoot/does-not-exist'), isNull);

      final payload = Uint8List.fromList(List.generate(70000, (i) => i % 251));
      final uploadSource = File(p.join(tempDir.path, 'upload.bin'));
      await uploadSource.writeAsBytes(payload);
      const dllPath = '$modDir/TestMod.dll';
      var uploadProgress = 0;
      await ftp.uploadFile(uploadSource.path, dllPath, mode: 0x1a4, onProgress: (sent, total) {
        uploadProgress = sent;
        expect(total, payload.length);
      });
      expect(uploadProgress, payload.length);
      final stat = await ftp.stat(dllPath);
      expect(stat, isNotNull);
      expect(stat!.isFile, isTrue);
      expect(stat.size, payload.length);
      expect(await ftp.readBytes(dllPath), payload);
      await expectLater(ftp.readBytes(dllPath, maxBytes: 10), throwsA(isA<RemoteOperationException>()));

      final downloadTarget = p.join(tempDir.path, 'download.bin');
      var downloadProgress = 0;
      await ftp.downloadFile(dllPath, downloadTarget, onProgress: (received, total) {
        downloadProgress = received;
        expect(total, payload.length);
      });
      expect(downloadProgress, payload.length);
      expect(await File(downloadTarget).readAsBytes(), payload);

      const notePath = '$modDir/note.txt';
      await ftp.writeBytes(notePath, Uint8List.fromList(utf8.encode('hello ftp')));
      expect(utf8.decode(await ftp.readBytes(notePath)), 'hello ftp');
      // SITE CHMOD is best-effort on FTP; it must not fail the operation even
      // if the server does not implement it.
      await ftp.setPermissions(notePath, 0x180);

      final renamed = '$modDir/renamed.txt';
      await ftp.rename(notePath, renamed);
      expect(await ftp.exists(notePath), isFalse);
      expect(await ftp.exists(renamed), isTrue);

      // Replace an existing file via temp upload + replaceWithTemp.
      final replacement = Uint8List.fromList(utf8.encode('replacement bytes'));
      final replacementLocal = File(p.join(tempDir.path, 'replacement.bin'));
      await replacementLocal.writeAsBytes(replacement);
      const tempPath = '$modDir/.playden-tmp-test';
      await ftp.uploadFile(replacementLocal.path, tempPath, mode: 0x1a4);
      await ftp.replaceWithTemp(tempPath, dllPath);
      expect(await ftp.exists(tempPath), isFalse);
      expect(await ftp.readBytes(dllPath), replacement);

      // A missing staged file must never delete the existing destination.
      await expectLater(
        ftp.replaceWithTemp('$modDir/.does-not-exist', dllPath),
        throwsA(isA<RemoteOperationException>()),
      );
      expect(await ftp.readBytes(dllPath), replacement);

      final entries = await ftp.list(modDir);
      expect(entries.map((e) => e.name), containsAll(['TestMod.dll', 'renamed.txt']));
      expect(entries.firstWhere((e) => e.name == 'TestMod.dll').size, replacement.length);

      await ftp.removeFile('$modDir/missing.file');
      await ftp.removeFile(renamed);
      await ftp.removeFile(dllPath);
      expect(await ftp.exists(renamed), isFalse);
      expect(await ftp.isDirectoryEmpty(modDir), isTrue);
      expect(await ftp.removeDirectoryIfEmpty(modDir), isTrue);
      expect(await ftp.exists(modDir), isFalse);
      expect(await ftp.removeDirectoryIfEmpty(modDir), isFalse);

      await ftp.disconnect();
      expect(ftp.isConnected, isFalse);
      expect(ftp.state.status, ConnectionStatus.disconnected);
    }, skip: skipReason);

    test('password login works, wrong password fails clearly and secrets never reach logs', () async {
      final ftp = FtpService(logger, autoReconnect: false);
      addTearDown(ftp.dispose);
      await ftp.connect(ftpConfig(username: user), const ConnectionSecrets(password: password));
      expect(ftp.isConnected, isTrue);
      await ftp.ensureDirectory('/data/playden-games/password-login');
      final marker = '/data/playden-games/password-login/ok.txt';
      await ftp.writeBytes(marker, Uint8List.fromList(utf8.encode('authenticated')));
      expect(utf8.decode(await ftp.readBytes(marker)), 'authenticated');
      await ftp.disconnect();

      final wrong = FtpService(logger, autoReconnect: false);
      addTearDown(wrong.dispose);
      const wrongSecret = 'definitely-wrong-ftp-password';
      await expectLater(
        wrong.connect(ftpConfig(username: user), const ConnectionSecrets(password: wrongSecret)),
        throwsA(isA<ConnectionException>().having((e) => e.message, 'message', contains('Authentication failed'))),
      );
      expect(wrong.isConnected, isFalse);

      final unreachable = FtpService(logger, autoReconnect: false);
      addTearDown(unreachable.dispose);
      final closedPort = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final deadPort = closedPort.port;
      await closedPort.close();
      await expectLater(
        unreachable.connect(ftpConfig(overridePort: deadPort), const ConnectionSecrets()),
        throwsA(isA<ConnectionException>()),
      );

      await logger.flush();
      final diskLog = await logger.readLogFile();
      expect(diskLog, isNot(contains(password)));
      expect(diskLog, isNot(contains(wrongSecret)));
    }, skip: skipReason);

    test('RemoteConnectionService routes FTP connections to the FTP backend', () async {
      final connection = RemoteConnectionService(logger);
      addTearDown(connection.dispose);
      await connection.connect(ftpConfig(), const ConnectionSecrets());
      expect(connection.protocol, ConnectionProtocol.ftp);
      expect(connection.isConnected, isTrue);
      expect(connection.state.status, ConnectionStatus.connected);
      const dir = '/data/playden-games/via-facade';
      await connection.ensureDirectory(dir);
      await connection.writeBytes('$dir/facade.txt', Uint8List.fromList(utf8.encode('route works')));
      expect(utf8.decode(await connection.readBytes('$dir/facade.txt')), 'route works');
      await connection.disconnect();
      expect(connection.isConnected, isFalse);
    }, skip: skipReason);

    test('ConnectionController connects anonymously over FTP and browses directories', () async {
      final connection = RemoteConnectionService(logger);
      addTearDown(connection.dispose);
      final settings = _MemorySettingsStore();
      final credentials = _MemoryCredentialStore();
      final controller = ConnectionController(
        sftp: connection,
        settingsStore: settings,
        credentials: credentials,
        logger: logger,
      );
      addTearDown(controller.dispose);
      await controller.init();

      await controller.updateConfig(ftpConfig());
      controller.updateSecrets(const ConnectionSecrets());
      await controller.connect();

      // This is the regression for the Android crash: a successful secure
      // storage save returns a null warning, which previously hit `!`.
      expect(controller.error, isNull);
      expect(controller.isConnected, isTrue);
      expect(controller.config.protocol, ConnectionProtocol.ftp);
      expect(connection.protocol, ConnectionProtocol.ftp);

      const dir = '/data/playden-games/controller-test';
      await connection.ensureDirectory(dir);
      await connection.writeBytes('$dir/browse.txt', Uint8List.fromList(utf8.encode('browsing works')));
      final entries = await connection.list('/data/playden-games');
      expect(entries.map((e) => e.name), contains('controller-test'));
      expect(utf8.decode(await connection.readBytes('$dir/browse.txt')), 'browsing works');

      await controller.disconnect();
      expect(controller.isConnected, isFalse);

      // Switching back to SFTP must use the SFTP backend (a closed loopback
      // port gives an SFTP-specific error, not an FTP one).
      final closedPort = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final deadPort = closedPort.port;
      await closedPort.close();
      await controller.updateConfig(ConnectionConfig(
        protocol: ConnectionProtocol.sftp,
        host: '127.0.0.1',
        port: deadPort,
        username: 'root',
        rememberCredentials: false,
      ));
      controller.updateSecrets(const ConnectionSecrets(password: 'unused'));
      await controller.connect();
      expect(controller.error, isNotNull);
      expect(controller.error, contains('SFTP'));
      expect(controller.isConnected, isFalse);
      expect(connection.protocol, ConnectionProtocol.sftp);
    }, skip: skipReason);

    test('FTP connection times out with a meaningful error when the server stays silent', () async {
      final silent = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final held = <Socket>[];
      silent.listen(held.add);
      addTearDown(() async {
        for (final socket in held) {
          socket.destroy();
        }
        await silent.close();
      });

      final ftp = FtpService(
        logger,
        autoReconnect: false,
        connectTimeout: const Duration(milliseconds: 300),
        replyTimeout: const Duration(milliseconds: 300),
      );
      addTearDown(ftp.dispose);
      final started = DateTime.now();
      await expectLater(
        ftp.connect(
          ConnectionConfig(
            protocol: ConnectionProtocol.ftp,
            host: '127.0.0.1',
            port: silent.port,
            username: '',
            rememberCredentials: false,
          ),
          const ConnectionSecrets(),
        ),
        throwsA(isA<ConnectionException>().having((e) => e.message, 'message', contains('did not respond in time'))),
      );
      expect(DateTime.now().difference(started), lessThan(const Duration(seconds: 5)));
      expect(ftp.isConnected, isFalse);
      expect(ftp.state.status, ConnectionStatus.failed);
    }, skip: skipReason);
  }, skip: skipReason);
}

class _MemorySettingsStore implements SettingsStore {
  ConnectionConfig config = const ConnectionConfig();
  AppSettings settings = const AppSettings();

  @override
  Future<ConnectionConfig> loadConnectionConfig() async => config;

  @override
  Future<AppSettings> loadSettings() async => settings;

  @override
  Future<void> saveConnectionConfig(ConnectionConfig config) async {
    this.config = config;
  }

  @override
  Future<void> saveSettings(AppSettings settings) async {
    this.settings = settings;
  }
}

class _MemoryCredentialStore implements CredentialStore {
  ConnectionSecrets? secrets;

  @override
  Future<void> clear() async {
    secrets = null;
  }

  @override
  Future<ConnectionSecrets?> load() async => secrets;

  @override
  Future<void> save(ConnectionSecrets secrets, {required ConnectionConfig config}) async {
    this.secrets = secrets;
  }

  @override
  Future<String?> storageWarning() async => null;
}
