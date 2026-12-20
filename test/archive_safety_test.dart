import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:playden_mod_manager/core/app_exception.dart';
import 'package:playden_mod_manager/services/archive_service.dart';

import 'support/test_support.dart';

void main() {
  late TestEnv env;
  late ArchiveService service;
  late ZipBuilder zips;
  late String workDir;

  setUp(() async {
    env = await TestEnv.create();
    service = ArchiveService(env.logger);
    zips = ZipBuilder();
    workDir = p.join(env.tempDir.path, 'zips');
    await Directory(workDir).create();
  });

  tearDown(() async {
    await env.dispose();
  });

  test('extracts a valid archive and records hashes, sizes and modes', () async {
    final zip = await zips.write(p.join(workDir, 'ok.zip'), {
      'Mod/plugins/Test.dll': 'hello dll',
      'Mod/run.sh': '#!/bin/sh\necho hi\n',
      'Mod/empty.txt': '',
    }, modes: {
      'Mod/run.sh': 0x81ed, // 0100755
      'Mod/plugins/Test.dll': 0x81a4, // 0100644
    });
    final out = p.join(workDir, 'out_ok');
    final result = await service.extract(zip.path, out);

    expect(result.files.map((f) => f.archivePath).toSet(), {'Mod/plugins/Test.dll', 'Mod/run.sh', 'Mod/empty.txt'});
    final dll = result.files.firstWhere((f) => f.archivePath.endsWith('Test.dll'));
    final sh = result.files.firstWhere((f) => f.archivePath.endsWith('run.sh'));
    expect(dll.hasUnixExecutableBit, isFalse);
    expect(dll.unixMode, 0x1a4);
    expect(sh.hasUnixExecutableBit, isTrue);
    expect(sh.unixMode, 0x1ed);
    expect(sh.size, '#!/bin/sh\necho hi\n'.length);
    expect(await File(sh.localPath).readAsString(), '#!/bin/sh\necho hi\n');
    expect(result.warnings.any((w) => w.contains('scripts')), isTrue);
    expect(result.markers.hasScriptFiles, isTrue);
    expect(result.skippedEntries, isEmpty);
  });

  test('rejects path traversal entries and writes nothing', () async {
    final zip = await zips.write(p.join(workDir, 'traversal.zip'), {
      'good.txt': 'ok',
      '../evil.txt': 'pwned',
    });
    final out = p.join(workDir, 'out_traversal');
    await expectLater(
      service.extract(zip.path, out),
      throwsA(isA<ArchiveException>().having((e) => e.message, 'message', contains('Unsafe archive entry'))),
    );
    expect(await File(p.join(workDir, 'evil.txt')).exists(), isFalse);
    expect(await File(p.join(out, 'good.txt')).exists(), isFalse, reason: 'validation happens before extraction');
  });

  test('rejects absolute paths, nested traversal and Windows drive paths', () async {
    for (final bad in ['/etc/passwd', 'a/../../b.txt', r'..\evil.txt', 'C:/Windows/evil.txt', 'a/\u0000b.txt']) {
      final zip = await zips.write(p.join(workDir, 'bad_${bad.hashCode}.zip'), {
        bad: 'x',
      }, modes: {});
      await expectLater(
        service.extract(zip.path, p.join(workDir, 'out_bad')),
        throwsA(isA<ArchiveException>()),
        reason: 'entry "$bad" must be rejected',
      );
    }
  });

  test('skips symlink entries with a warning instead of writing them', () async {
    final zip = await zips.write(p.join(workDir, 'link.zip'), {
      'Mod/good.dll': 'data',
      'Mod/link.dll': const ZipLink('/etc/passwd'),
    });
    final result = await service.extract(zip.path, p.join(workDir, 'out_link'));
    expect(result.files.map((f) => f.archivePath), ['Mod/good.dll']);
    expect(result.skippedEntries.single, contains('symbolic link'));
    expect(result.warnings.any((w) => w.contains('symbolic link')), isTrue);
    expect(await File(p.join(workDir, 'out_link', 'Mod', 'link.dll')).exists(), isFalse);
  });

  test('rejects archives with suspicious compression ratio (zip bomb)', () async {
    final zeros = Uint8List(8 * 1024 * 1024); // 8 MiB of zeros compresses to a few KB
    final zip = await zips.write(p.join(workDir, 'bomb.zip'), {'bomb.bin': zeros});
    await expectLater(
      service.extract(zip.path, p.join(workDir, 'out_bomb')),
      throwsA(isA<ArchiveException>().having((e) => e.message, 'message', contains('compression ratio'))),
    );
  });

  test('enforces per-file, total size and entry-count limits', () async {
    final big = await zips.write(p.join(workDir, 'big.zip'), {'a.bin': List<int>.filled(6000, 7)});

    final perFile = ArchiveService(env.logger, limits: const ArchiveLimits(maxFileBytes: 1000));
    await expectLater(
      perFile.extract(big.path, p.join(workDir, 'out_big1')),
      throwsA(isA<ArchiveException>().having((e) => e.message, 'message', contains('per-file'))),
    );

    final many = await zips.write(p.join(workDir, 'many.zip'), {
      for (var i = 0; i < 12; i++) 'f$i.txt': 'content $i',
    });
    final countLimited = ArchiveService(env.logger, limits: const ArchiveLimits(maxEntries: 5));
    await expectLater(
      countLimited.extract(many.path, p.join(workDir, 'out_many')),
      throwsA(isA<ArchiveException>().having((e) => e.message, 'message', contains('too many entries'))),
    );

    final totalLimited = ArchiveService(env.logger, limits: const ArchiveLimits(maxTotalBytes: 50));
    await expectLater(
      totalLimited.extract(many.path, p.join(workDir, 'out_total')),
      throwsA(isA<ArchiveException>().having((e) => e.message, 'message', contains('total size'))),
    );
  });

  test('rejects files that are not zip archives', () async {
    final notZip = File(p.join(workDir, 'fake.zip'));
    await notZip.writeAsString('this is not a zip file at all');
    await expectLater(
      service.extract(notZip.path, p.join(workDir, 'out_fake')),
      throwsA(isA<ArchiveException>().having((e) => e.message, 'message', contains('not a valid zip'))),
    );
  });

  test('detects BepInEx pack, manifest, IL2CPP and UE4SS markers', () async {
    final bep = await zips.write(p.join(workDir, 'bep.zip'), {
      'BepInExPack/manifest.json': '{"name":"BepInExPack","version_number":"5.4.2305"}',
      'BepInExPack/BepInEx/core/BepInEx.dll': 'core',
      'BepInExPack/BepInEx/core/BepInEx.Preloader.dll': 'preloader',
      'BepInExPack/BepInEx/core/BepInEx.Unity.IL2CPP.dll': 'il2cpp',
      'BepInExPack/winhttp.dll': 'doorstop',
      'BepInExPack/doorstop_config.ini': '[General]',
      'BepInExPack/readme.md': 'readme',
    });
    final bepResult = await service.extract(bep.path, p.join(workDir, 'out_bep'));
    expect(bepResult.markers.hasManifestJson, isTrue);
    expect(bepResult.markers.manifestName, 'BepInExPack');
    expect(bepResult.markers.manifestVersion, '5.4.2305');
    expect(bepResult.markers.hasBepInExCoreDll, isTrue);
    expect(bepResult.markers.hasIl2CppBepInExMarker, isTrue);
    expect(bepResult.markers.looksLikeBepInExPack, isTrue);
    expect(bepResult.markers.looksLikeUe4ssPack, isFalse);
    expect(bepResult.markers.archiveTopFolders, ['bepinexpack']);

    final ue = await zips.write(p.join(workDir, 'ue.zip'), {
      'UE4SS/UE4SS.dll': 'dll',
      'UE4SS/UE4SS-settings.ini': 'ini',
      'UE4SS/Mods/Shared/shared.lua': 'lua',
      'dwmapi.dll': 'loader',
    });
    final ueResult = await service.extract(ue.path, p.join(workDir, 'out_ue'));
    expect(ueResult.markers.looksLikeUe4ssPack, isTrue);
    expect(ueResult.markers.hasUe4ssMarkers, isTrue);
    expect(ueResult.markers.hasLuaFiles, isTrue);
    expect(ueResult.markers.looksLikeBepInExPack, isFalse);

    final exeArchive = await zips.write(p.join(workDir, 'exe.zip'), {
      'tool/patcher.exe': 'MZ',
    });
    final exeResult = await service.extract(exeArchive.path, p.join(workDir, 'out_exe'));
    expect(exeResult.markers.hasExecutableFiles, isTrue);
    expect(exeResult.warnings.any((w) => w.contains('.exe')), isTrue);
  });
}
