import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../models/activity.dart';
import '../models/backup.dart';
import '../models/download_task.dart';
import '../models/game.dart';
import '../models/history.dart';
import '../models/installed_mod.dart';
import '../models/profile.dart';

/// SQLite persistence for games, mods, files, backups, downloads, history,
/// profiles and recent activity. UI and services never issue SQL directly.
class AppDatabase {
  AppDatabase(this.filePath, {DatabaseFactory? factory}) : _factory = factory; // ignore: prefer_initializing_formals

  final String filePath;
  final DatabaseFactory? _factory;
  Database? _db;

  static void initPlatform() {
    if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) {
      sqfliteFfiInit();
    }
  }

  Future<Database> get db async {
    final existing = _db;
    if (existing != null) return existing;
    final factory = _factory ?? (Platform.isLinux || Platform.isWindows || Platform.isMacOS ? databaseFactoryFfi : databaseFactory);
    await Directory(p.dirname(filePath)).create(recursive: true);
    final opened = await factory.openDatabase(
      filePath,
      options: OpenDatabaseOptions(
        version: 1,
        onConfigure: (db) async {
          await db.execute('PRAGMA foreign_keys = ON');
        },
        onCreate: (db, version) async {
          await _createSchema(db);
        },
      ),
    );
    _db = opened;
    return opened;
  }

  Future<void> _createSchema(Database db) async {
    await db.execute('''
      CREATE TABLE games (
        id TEXT PRIMARY KEY,
        app_id TEXT NOT NULL,
        name TEXT NOT NULL,
        remote_path TEXT NOT NULL,
        engine TEXT NOT NULL,
        loaders TEXT NOT NULL,
        executable_path TEXT,
        executable_size INTEGER,
        community_id TEXT,
        engine_manual INTEGER NOT NULL DEFAULT 0,
        loader_manual INTEGER NOT NULL DEFAULT 0,
        detection_notes TEXT NOT NULL DEFAULT '',
        last_scanned INTEGER
      )
    ''');
    await db.execute('''
      CREATE TABLE backups (
        id TEXT PRIMARY KEY,
        game_id TEXT NOT NULL,
        remote_path TEXT NOT NULL,
        local_path TEXT NOT NULL,
        original_mode INTEGER NOT NULL,
        size INTEGER NOT NULL,
        sha256 TEXT NOT NULL,
        created_at INTEGER NOT NULL
      )
    ''');
    await db.execute('CREATE INDEX idx_backups_game_path ON backups(game_id, remote_path, created_at)');
    await db.execute('''
      CREATE TABLE installed_mods (
        id TEXT PRIMARY KEY,
        game_id TEXT NOT NULL,
        namespace TEXT NOT NULL,
        name TEXT NOT NULL,
        version TEXT NOT NULL,
        source TEXT NOT NULL,
        loader TEXT NOT NULL,
        install_root TEXT NOT NULL,
        store_dir TEXT NOT NULL,
        enabled INTEGER NOT NULL DEFAULT 1,
        installed_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');
    await db.execute('CREATE INDEX idx_mods_game ON installed_mods(game_id)');
    await db.execute('''
      CREATE TABLE mod_files (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        mod_id TEXT NOT NULL,
        remote_path TEXT NOT NULL,
        store_path TEXT NOT NULL,
        mode INTEGER NOT NULL,
        size INTEGER NOT NULL,
        sha256 TEXT NOT NULL,
        backup_id TEXT,
        created_dirs TEXT NOT NULL DEFAULT ''
      )
    ''');
    await db.execute('CREATE INDEX idx_mod_files_mod ON mod_files(mod_id)');
    await db.execute('CREATE INDEX idx_mod_files_path ON mod_files(remote_path)');
    await db.execute('''
      CREATE TABLE downloads (
        id TEXT PRIMARY KEY,
        game_id TEXT NOT NULL,
        namespace TEXT NOT NULL,
        name TEXT NOT NULL,
        version TEXT NOT NULL,
        url TEXT NOT NULL,
        file_path TEXT NOT NULL,
        status TEXT NOT NULL,
        total_bytes INTEGER,
        received_bytes INTEGER NOT NULL DEFAULT 0,
        error TEXT,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE history (
        id TEXT PRIMARY KEY,
        game_id TEXT NOT NULL,
        mod_id TEXT,
        action TEXT NOT NULL,
        package_full_name TEXT,
        version TEXT,
        status TEXT NOT NULL,
        message TEXT NOT NULL,
        created_at INTEGER NOT NULL
      )
    ''');
    await db.execute('CREATE INDEX idx_history_game ON history(game_id, created_at)');
    await db.execute('''
      CREATE TABLE profiles (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        game_id TEXT NOT NULL,
        description TEXT NOT NULL DEFAULT '',
        mods_json TEXT NOT NULL DEFAULT '[]',
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE activity (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        type TEXT NOT NULL,
        level TEXT NOT NULL,
        message TEXT NOT NULL,
        game_id TEXT,
        created_at INTEGER NOT NULL
      )
    ''');
  }

  Future<void> close() async {
    final db = _db;
    _db = null;
    await db?.close();
  }

  // ---------------------------------------------------------------- games

  Future<List<Game>> loadGames() async {
    final rows = await (await db).query('games', orderBy: 'name COLLATE NOCASE');
    return rows.map(Game.fromDatabase).toList();
  }

  Future<void> saveGame(Game game) async {
    await (await db).insert('games', game.toDatabase(), conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> deleteGame(String id) async {
    await (await db).delete('games', where: 'id = ?', whereArgs: [id]);
  }

  // ---------------------------------------------------------------- backups

  Future<void> insertBackup(BackupRecord backup) async {
    await (await db).insert('backups', backup.toDatabase(), conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<List<BackupRecord>> loadBackups({String? gameId}) async {
    final rows = await (await db).query(
      'backups',
      where: gameId == null ? null : 'game_id = ?',
      whereArgs: gameId == null ? null : [gameId],
      orderBy: 'created_at DESC',
    );
    return rows.map(BackupRecord.fromDatabase).toList();
  }

  Future<BackupRecord?> latestBackupFor(String gameId, String remotePath) async {
    final rows = await (await db).query(
      'backups',
      where: 'game_id = ? AND remote_path = ?',
      whereArgs: [gameId, remotePath],
      orderBy: 'created_at DESC',
      limit: 1,
    );
    return rows.isEmpty ? null : BackupRecord.fromDatabase(rows.first);
  }

  Future<BackupRecord?> backupById(String id) async {
    final rows = await (await db).query('backups', where: 'id = ?', whereArgs: [id], limit: 1);
    return rows.isEmpty ? null : BackupRecord.fromDatabase(rows.first);
  }

  Future<void> deleteBackup(String id) async {
    await (await db).delete('backups', where: 'id = ?', whereArgs: [id]);
  }

  Future<void> clearBackupReferences(String backupId) async {
    await (await db).update('mod_files', {'backup_id': null}, where: 'backup_id = ?', whereArgs: [backupId]);
  }

  // ---------------------------------------------------------------- mods

  Future<List<InstalledMod>> loadInstalledMods({String? gameId}) async {
    final rows = await (await db).query(
      'installed_mods',
      where: gameId == null ? null : 'game_id = ?',
      whereArgs: gameId == null ? null : [gameId],
      orderBy: 'name COLLATE NOCASE',
    );
    return rows.map(InstalledMod.fromDatabase).toList();
  }

  Future<InstalledMod?> findInstalledMod(String gameId, String namespace, String name) async {
    final rows = await (await db).query(
      'installed_mods',
      where: 'game_id = ? AND namespace = ? AND name = ?',
      whereArgs: [gameId, namespace, name],
      limit: 1,
    );
    return rows.isEmpty ? null : InstalledMod.fromDatabase(rows.first);
  }

  Future<InstalledMod?> installedModById(String id) async {
    final rows = await (await db).query('installed_mods', where: 'id = ?', whereArgs: [id], limit: 1);
    return rows.isEmpty ? null : InstalledMod.fromDatabase(rows.first);
  }

  Future<void> saveInstalledMod(InstalledMod mod) async {
    await (await db).insert('installed_mods', mod.toDatabase(), conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> deleteInstalledMod(String id) async {
    final db = await this.db;
    await db.transaction((txn) async {
      await txn.delete('mod_files', where: 'mod_id = ?', whereArgs: [id]);
      await txn.delete('installed_mods', where: 'id = ?', whereArgs: [id]);
    });
  }

  // ---------------------------------------------------------------- mod files

  Future<int> insertModFile(ModFileRecord file) async {
    return (await db).insert('mod_files', file.toDatabase());
  }

  Future<void> updateModFileBackup(int id, String? backupId) async {
    await (await db).update('mod_files', {'backup_id': backupId}, where: 'id = ?', whereArgs: [id]);
  }

  Future<void> updateModFileMode(int id, int mode) async {
    await (await db).update('mod_files', {'mode': mode}, where: 'id = ?', whereArgs: [id]);
  }

  Future<void> updateModFileStorePath(int id, String storePath) async {
    await (await db).update('mod_files', {'store_path': storePath}, where: 'id = ?', whereArgs: [id]);
  }

  Future<void> deleteModFile(int id) async {
    await (await db).delete('mod_files', where: 'id = ?', whereArgs: [id]);
  }

  Future<List<ModFileRecord>> loadModFiles({String? modId, String? remotePath, String? gameId}) async {
    final db = await this.db;
    if (gameId != null) {
      final rows = await db.rawQuery(
        'SELECT f.* FROM mod_files f INNER JOIN installed_mods m ON m.id = f.mod_id WHERE m.game_id = ? ORDER BY f.id',
        [gameId],
      );
      return rows.map(ModFileRecord.fromDatabase).toList();
    }
    final rows = await db.query(
      'mod_files',
      where: modId != null
          ? 'mod_id = ?'
          : remotePath != null
              ? 'remote_path = ?'
              : null,
      whereArgs: modId != null
          ? [modId]
          : remotePath != null
              ? [remotePath]
              : null,
      orderBy: 'id',
    );
    return rows.map(ModFileRecord.fromDatabase).toList();
  }

  Future<ModFileRecord?> modFileByPath(String remotePath) async {
    final rows = await (await db).query('mod_files', where: 'remote_path = ?', whereArgs: [remotePath], limit: 1);
    return rows.isEmpty ? null : ModFileRecord.fromDatabase(rows.first);
  }

  // ---------------------------------------------------------------- downloads

  Future<List<DownloadTask>> loadDownloads() async {
    final rows = await (await db).query('downloads', orderBy: 'created_at DESC');
    return rows.map(DownloadTask.fromDatabase).toList();
  }

  Future<void> saveDownload(DownloadTask task) async {
    await (await db).insert('downloads', task.toDatabase(), conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> deleteDownload(String id) async {
    await (await db).delete('downloads', where: 'id = ?', whereArgs: [id]);
  }

  // ---------------------------------------------------------------- history

  Future<List<HistoryEntry>> loadHistory({String? gameId, int limit = 300}) async {
    final rows = await (await db).query(
      'history',
      where: gameId == null ? null : 'game_id = ?',
      whereArgs: gameId == null ? null : [gameId],
      orderBy: 'created_at DESC',
      limit: limit,
    );
    return rows.map(HistoryEntry.fromDatabase).toList();
  }

  Future<void> insertHistory(HistoryEntry entry) async {
    await (await db).insert('history', entry.toDatabase(), conflictAlgorithm: ConflictAlgorithm.replace);
  }

  // ---------------------------------------------------------------- profiles

  Future<List<Profile>> loadProfiles({String? gameId}) async {
    final rows = await (await db).query(
      'profiles',
      where: gameId == null ? null : 'game_id = ?',
      whereArgs: gameId == null ? null : [gameId],
      orderBy: 'updated_at DESC',
    );
    return rows.map(Profile.fromDatabase).toList();
  }

  Future<void> saveProfile(Profile profile) async {
    await (await db).insert('profiles', profile.toDatabase(), conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> deleteProfile(String id) async {
    await (await db).delete('profiles', where: 'id = ?', whereArgs: [id]);
  }

  // ---------------------------------------------------------------- activity

  Future<void> insertActivity(ActivityEntry entry) async {
    await (await db).insert('activity', {
      'type': entry.type,
      'level': entry.level.name,
      'message': entry.message,
      'game_id': entry.gameId,
      'created_at': entry.createdAt.millisecondsSinceEpoch,
    });
    // Keep the activity feed bounded.
    await (await db).rawDelete(
      'DELETE FROM activity WHERE id NOT IN (SELECT id FROM activity ORDER BY created_at DESC LIMIT 200)',
    );
  }

  Future<List<ActivityEntry>> loadActivity({int limit = 50}) async {
    final rows = await (await db).query('activity', orderBy: 'created_at DESC', limit: limit);
    return rows.map(ActivityEntry.fromDatabase).toList();
  }
}
