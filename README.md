# PlayDen Mod Manager

An independent Flutter/Dart app for Linux Mint and Android that remotely manages
mods for games in a PlayDen PS5 library over **FTP** or **SFTP**.

It does not modify PlayDen or any other project. It talks only to
`/data/playden-games/` on the PS5 (the folder it scans) and to the public
Thunderstore API over HTTPS.

> **Status:** self-contained source project with automated tests (unit,
> integration-style fakes, a real SFTP protocol test against a local
> Paramiko/OpenSSH-compatible server, and a real FTP protocol test against a
> local pyftpdlib server). It has **not** been tested against a real PS5
> because none was available. See [Tested vs. untested](#tested-vs-untested).

## Features

- **FTP or SFTP connection** — pick the protocol on the connection screen.
  - **FTP:** host/IP address, port (default 21), optional username and password
    (leave both empty for anonymous FTP), passive mode (EPSV with PASV
    fallback), MLSD/MLST listing with Unix LIST fallback, reconnect, status
    indicator. Plain FTP is **unencrypted**; use it only on a trusted local
    network.
  - **SFTP:** host, port (default 22), username, password or SSH private key
    (with optional passphrase), connection test, reconnect, status indicator.
- **Host-key pinning (TOFU, SFTP only)** — the first SFTP connection pins the
  server key; later connections reject a changed key to protect against MITM.
  Can be reset from the connection screen. FTP has no host-key pinning.
- **Secure credential storage** — passwords/keys/passphrases are stored only in
  the platform secure store (`flutter_secure_storage`: Android Keystore /
  libsecret on Linux). Non-secret settings live in `SharedPreferences`. Secrets
  are registered with the logger and redacted from memory and disk logs.
- **Game scanning** — lists `/data/playden-games/`, identifies games by app-ID
  folder, executables, engine (Unity Mono, Unity IL2CPP, Unreal, other) and
  loaders (BepInEx, BepInEx IL2CPP, UE4SS, MelonLoader). Manual corrections of
  name, engine, loader, executable and Thunderstore community are preserved on
  rescan.
- **Thunderstore browser** — communities, search, listing pages, package
  details, latest/selected version resolution, dependency graph resolution,
  missing/conflicting/unknown-compatibility warnings, HTTPS-only downloads.
- **Install pipeline** — download → archive safety validation → layout planning
  → dependency resolution → backup → upload to a temp name (FTP or SFTP) →
  size/SHA-256 verification → atomic replace → DB commit, with rollback of
  everything a failed install touched.
- **Safe archive handling** — zip signature and CRC checks, rejects absolute
  paths, `..` traversal, symlinks, zip bombs, excessive entry counts and
  oversized extracts.
- **Permissions** — never `0777`; new files are `0644` or `0755` (executables
  only), replacements keep the original mode and only add the owner-exec bit
  when needed, directories are `0755`, and every change is explained per file
  in the plan. On FTP, permissions are applied with a best-effort
  `SITE CHMOD` command; if the server does not support it, the app logs the
  limitation and continues (FTP servers often do not expose Unix modes).
- **Backups & recovery** — originals are copied locally before first overwrite
  with their remote path, mode and hash; restore, rollback and delete-original
  actions always require explicit confirmation. Original game files are never
  deleted without confirmation.
- **Profiles** — snapshot installed mods, apply a profile (install, update,
  remove, enable/disable), export/import JSON with schema validation.
- **Manual install** — pick a local archive, choose loader/override target,
  review the plan and install.
- **UI** — dark responsive Material UI: desktop sidebar, mobile bottom
  navigation plus a "More" hub; Dashboard, My Games, game details, Mod Browser,
  package details, Installed Mods, Downloads, Profiles, SFTP/FTP Connection,
  Settings & Logs, plan review, progress/errors, search/filter, history and
  activity log.
- **Local storage** — SQLite database for games, mods, files, backups,
  downloads, history, profiles and activity; everything under one app-support
  folder.

## Project layout

```
lib/
  main.dart                 app bootstrap and providers
  app_services.dart         composition root (wires everything together)
  core/                     exceptions, paths, formatters, safety checks
  models/                   plain data models
  data/app_database.dart    SQLite persistence
  services/
    sftp_service.dart       dartssh2 SFTP + host-key pinning + reconnect
    ftp_service.dart        pure-Dart FTP client (EPSV/PASV, MLSD/LIST)
    remote_connection_service.dart  selects SFTP or FTP via ConnectionConfig
    remote_file_system.dart abstract remote FS used by planner/installer/tests
    game_detector.dart      engine / loader / executable detection
    thunderstore_service.dart  HTTPS API client, dependency resolution
    download_manager.dart   HTTPS streaming downloads + persistence
    archive_service.dart    safe zip inspection and extraction
    layout_mapper.dart      archive entries -> remote target mapping
    permission_policy.dart  mode decisions and explanations
    install_planner.dart    turns a package into a reviewable plan
    installer_service.dart  backup, upload, verify, replace, rollback, DB
    package_install_service.dart  download+extract+plan orchestration
    profile_service.dart    profile JSON + apply orchestration
    logger.dart             redacting logger (memory + disk)
    settings_store.dart     settings/credentials abstractions
  controllers/              ChangeNotifier controllers per screen
  ui/                       shell, screens, theme, shared widgets
test/
  installer_test.dart       planner/installer/backups/update/conflicts/rollback
  archive_safety_test.dart  archive attack and validation cases
  layout_mapper_test.dart   BepInEx / UE4SS / manual layout rules
  thunderstore_test.dart    dependency resolution and API parsing
  game_detector_test.dart   engine/loader/scan heuristics
  profile_test.dart         profile JSON round-trip and apply flow
  database_test.dart        DB round-trips, settings, logger redaction
  sftp_integration_test.dart  real SFTP protocol test (Paramiko fixture)
  ftp_test.dart             FTP config/parsing + pyftpdlib integration tests
  support/                  fakes, zip builder, Paramiko/pyftpdlib fixtures
```

## Requirements

- Flutter 3.50+ / Dart 3.14+ (developed with Flutter 3.50.3, Dart 3.14.3).
- Android build: Android SDK Platform 36, Build-Tools 36, Java 17, ADB, and an
  installed Android NDK (the project pins `ndkVersion = "27.2.12479018"`; the
  current Flutter plugin set requires `compileSdk = 36`).
- Linux build: CMake, Ninja, a C++ toolchain, GTK 3 development headers,
  `pkg-config`, and the usual Flutter Linux desktop dependencies. On Linux,
  `flutter_secure_storage` needs a Secret Service provider (e.g. GNOME Keyring
  / KWallet) at runtime; if unavailable the app reports a storage warning and
  keeps credentials only for the session where possible.
- SFTP integration test (optional): Python 3 with `paramiko`, or set
  `PLAYDEN_TEST_PYTHON` to a Python interpreter that can import `paramiko`.
  The test is skipped automatically when Paramiko is not available.
- FTP integration test (optional): Python 3 with `pyftpdlib` in the same
  interpreter (or set `PLAYDEN_TEST_PYTHON`). The test is skipped automatically
  when `pyftpdlib` is not available.

## Build and run

```bash
flutter pub get

# Android (universal APK: arm64-v8a, armeabi-v7a and x86_64)
flutter build apk --release
adb install -r build/app/outputs/flutter-apk/app-release.apk

# Linux desktop
flutter build linux --release
./build/linux/x64/release/bundle/playden_mod_manager
```

### Release signing

Android release builds are signed with the keystore configured in
`android/key.properties` (git-ignored; see `android/key.properties.example`).
If that file is absent, the build falls back to the debug key so source builds
still work; do not publish an APK signed with the debug key. The `v1.0.0`
APK was debug-signed; `v1.1.0` and `v1.1.1` are signed with a dedicated release
keystore kept outside this repository.

### Packaged artifacts

GitHub releases provide:

- `playden-mod-manager-v1.1.1-android.apk` — universal release APK (Android 7.0+).
- `playden-mod-manager-v1.1.1-linux-x64.tar.gz` — portable Linux x64 bundle
  (extract and run `playden_mod_manager`).
- `playden-mod-manager-v1.1.1-linux-amd64.deb` — Debian/Ubuntu/Linux Mint
  package (installs to `/opt/playden-mod-manager` with a desktop entry and
  `/usr/bin/playden-mod-manager` launcher).
- `SHA256SUMS.txt` — SHA-256 checksums for the artifacts.

`v1.1.0` added the FTP backend (anonymous or user/password) alongside SFTP.
`v1.1.1` is a bug-fix release: connecting no longer crashes with
`Null check operator used on a null value` when secure storage has no warning;
FTP socket/reply/data timeouts are configurable with clearer errors, FTP reply
parsing avoids unsafe null assertions, and unexpected connection errors are
shown as readable messages. `v1.0.0` (SFTP-only, debug-signed APK) remains
available on the releases page.

The Linux desktop app requires GTK 3 and libsecret (for `flutter_secure_storage`);
the `.deb` declares those dependencies.

On a machine without `sudo` for Linux toolchain libraries, the build used a
local sysroot: `.deb` packages unpacked under a user directory, `.pc` files
rewritten to point at it, and environment variables (`PKG_CONFIG_PATH`,
`LD_LIBRARY_PATH`, `CMAKE_PREFIX_PATH`, etc.) exported before running Flutter.
See `development/env.sh` in the build environment for the exact variables; no
system packages were installed.

## Tests

```bash
flutter analyze lib test
flutter test
```

`test/sftp_integration_test.dart` starts `test/support/paramiko_sftp_server.py`
on `127.0.0.1` and drives the real `SftpService` over the SSH/SFTP wire protocol.
The fixture emulates an OpenSSH-style server (password + public-key auth,
read/write, stat/lstat, mkdir/rmdir, chmod, rename, posix-rename) sandboxed
under a temp directory. It is **not** a PS5.

`test/ftp_test.dart` starts `test/support/pyftpdlib_server.py` on `127.0.0.1`
and drives the real `FtpService` (and `RemoteConnectionService` routing) over
the FTP wire protocol: anonymous login, user/password login, wrong-password
and unreachable-port errors, MLSD listing, mkdir, upload/download with
progress, SITE CHMOD (best-effort), rename, replace, delete, rmdir, and log
redaction. It is **not** a PS5 either.

## Security notes

- No credentials are hardcoded; nothing in the app connects anywhere until the
  user configures an endpoint.
- SFTP host keys are pinned on first use and mismatches are rejected.
- Plain FTP is unencrypted and does not verify the server identity. The UI
  warns about this; use FTP only on a trusted local network. Prefer SFTP when
  available.
- Thunderstore and download URLs must be `https`.
- Credentials and private keys are registered as secrets with the redacting
  logger; error details shown to the user are scrubbed too. `ConnectionSecrets`
  never prints values in `toString`.
- Archives are inspected before extraction: zip signature, per-entry CRC,
  path traversal/symlink/absolute path rejection, entry-count and size limits,
  and extraction confined to a staging folder.
- Remote targets are always checked to stay inside the selected game folder
  before any write.
- Mod executables are never run by the app.
- Destructive actions (restore backup, delete originals, uninstall, rollback,
  disconnect-and-clear) require explicit confirmation in the UI.

## Known limitations and untested areas

### Tested

- 87 Flutter tests pass (`flutter test`) when both Paramiko and pyftpdlib are
  available (without those fixtures the 2 SFTP and 5 FTP integration tests
  skip and 80 pass), covering: archive safety, layout mapping,
  installer/planner/backup/rollback/update/permission flows against a fake
  remote filesystem, Thunderstore dependency resolution (pinned, missing,
  conflicting, HTTP 404, HTTPS), game detection heuristics, profile JSON and
  apply orchestration, database round-trips, settings stores, logger
  redaction, a real SFTP protocol session against the local Paramiko fixture
  (password auth, RSA key auth, host-key pin/mismatch, mkdir, upload with
  progress, download, chmod, rename, replace, remove, errors, no secret
  leakage in logs), and a real FTP protocol session against the local
  pyftpdlib fixture (anonymous and password login, listing parsing,
  mkdir/upload/download/rename/replace/remove with progress, best-effort SITE
  CHMOD, connection routing, `ConnectionController` anonymous login and
  directory browsing, silent-server timeout, errors, no secret leakage in
  logs).
- `flutter analyze lib test` reports no issues.
- **Android:** `flutter build apk --release --target-platform android-arm64`
  produced `build/app/outputs/flutter-apk/app-release.apk` (22.9 MB). It was
  installed with `adb install -r` on the connected device and launched. After
  unlocking the device the UI was interacted with on-device: Dashboard, My
  Games empty state, Mod Browser (live Thunderstore communities loaded over
  HTTPS, Valheim selected, live listings and package details loaded),
  Profiles, More hub, SFTP Connection (including empty-field validation
  error), and Settings & Logs all rendered and responded without Flutter or
  Android runtime errors in logcat. The release build launched with the
  Android Keystore initialising flutter_secure_storage.
- **Android `v1.1.1` (ADB on a Samsung SM-A057M, Android 15):** installed with
  `adb install -r`. Pressing Connect for the existing FTP profile no longer
  produced the Dart null-check error; with no FTP server on the configured
  port it showed `Could not reach <endpoint>. Check the IP address, port and
  that FTP is running on the PS5.` Anonymous FTP was then tested end-to-end
  against a local pyftpdlib fixture forwarded over `adb reverse`: the app
  connected as `anonymous`, reported the connected endpoint, listed
  `/data/playden-games/` and detected the fixture game (Unity IL2CPP +
  BepInEx IL2CPP, `Game.exe`). A second scan against an empty
  `/data/playden-games/` reported no games. No Flutter or Android runtime
  errors appeared in logcat during these flows.
- **Linux desktop:** `flutter build linux --release` produced
  `build/linux/x64/release/bundle/playden_mod_manager`. The binary was launched
  on `DISPLAY=:0` and the dashboard rendered correctly (dark sidebar, cards and
  status area visible); the app created its SQLite database and storage folders
  under `~/.local/share/dev.playden.playden_mod_manager/PlayDenModManager/`.
- **Build environment notes:** the Android project pins
  `ndkVersion = "27.2.12479018"` (already installed) and overrides
  `path_provider_android` / `shared_preferences_android` to the last releases
  that do not pull in `jni`, avoiding a very slow NDK 28 download. Current
  Flutter plugins require `compileSdk = 36` and Build-Tools 36, which were
  installed into the local SDK during the build. Gradle heap was lowered in
  `android/gradle.properties` to avoid OOM on a 3.4 GiB RAM machine.
- **Linux sysroot build:** the build used the local user-owned sysroot; one
  `.pc` file (`dbus-1.pc`) was corrected so its `libdir` points into the sysroot
  rather than a non-existent host path.

### Not tested (honest list)

- **No real PS5 / PlayDen installation was available.** Real-world behavior
  of PlayDen's SFTP and FTP servers (OpenSSH version, FTP server software,
  anonymous vs. user/password login, passive-mode firewall rules,
  `posix-rename` / `RNTO` overwrite support, chroot or permission quirks,
  `SITE CHMOD` support, symbol links, actual folder layout beyond
  `/data/playden-games/`, Wine/Proton prefix paths, how PlayDen launches games
  and whether it picks up BepInEx/UE4SS/MelonLoader) is unverified. The FTP
  port and whether PlayDen uses plain/anonymous FTP were not confirmed by a
  real console; the connection screen lets you set host, port, username and
  password.
- Game detection is heuristic. Engine/loader identification may be wrong for
  unusual folder layouts; the UI lets you correct it manually. MelonLoader
  layout mapping is basic.
- Thunderstore API endpoints were checked against the current public API
  shape during development; live responses can change. No reachable endpoint
  for listing all versions of a package was found, so version management is
  "latest by default, or type an explicit version which is verified against
  `getVersion`".
- Compatibility of a Thunderstore package with PlayDen/PS5 is unknown; the UI
  shows warnings rather than guarantees.
- Automatic updates only offer the latest known version; there is no background
  update daemon.
- SFTP integration was tested only against the Paramiko fixture and local
  loopback, not against OpenSSH `sshd` or the PS5 server. FTP integration was
  tested only against the pyftpdlib fixture (loopback on Linux and via
  `adb reverse` on Android; EPSV, MLSD/MLST, SIZE, RNFR+RNTO, SITE CHMOD), not
  against a PS5 FTP server or a server that only speaks LIST. On the Android
  test, the configured PS5 address responded to ping but refused TCP port 21,
  so a real PS5 FTP session could not be completed; the app showed the
  readable unreachable-endpoint error. Reconnect backoff is implemented for
  both protocols but not exercised against a flaky real network.
- Android behavior with the real Keystore and Linux behavior with a real
  Secret Service keyring were not verified beyond launch: on Android the
  Keystore created the plugin key during startup (no crash), on Linux no
  connection was configured. If secure storage is unavailable, the app
  surfaces a warning instead of crashing.
- Installing a package and writing to a PS5 could not be exercised on-device
  because no PS5/SFTP or PS5/FTP endpoint exists on the test network; only
  empty-state, validation and Thunderstore browsing flows were exercised on
  the phone.
- The Profile creation dialog path that requires at least one scanned game,
  plan review, manual archive import, download, and installed-mod screens were
  not reached in on-device interaction (they are covered by unit tests or code
  paths only, and the manual-install/plan flow remains untested on a real PS5).
- `file_picker` behavior on the connected Android device and on Linux Mint was
  not verified for actual file selections.
- Large-file verification falls back to size-only when a file exceeds the
  SHA-256 in-memory threshold (16 MiB), for both FTP and SFTP.
- No live end-to-end download from Thunderstore followed by install on a real
  PS5 was possible.
