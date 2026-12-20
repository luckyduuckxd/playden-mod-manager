enum GameEngine { unknown, unityMono, unityIl2cpp, unreal, other }

extension GameEngineX on GameEngine {
  String get label => switch (this) {
        GameEngine.unknown => 'Unknown engine',
        GameEngine.unityMono => 'Unity · Mono',
        GameEngine.unityIl2cpp => 'Unity · IL2CPP',
        GameEngine.unreal => 'Unreal Engine',
        GameEngine.other => 'Other / custom',
      };

  String get shortLabel => switch (this) {
        GameEngine.unknown => 'Unknown',
        GameEngine.unityMono => 'Unity Mono',
        GameEngine.unityIl2cpp => 'Unity IL2CPP',
        GameEngine.unreal => 'Unreal',
        GameEngine.other => 'Other',
      };
}

enum ModLoaderType { bepInEx, bepInExMono, bepInExIl2Cpp, ue4ss, melonLoader, manual }

extension ModLoaderTypeX on ModLoaderType {
  String get label => switch (this) {
        ModLoaderType.bepInEx => 'BepInEx',
        ModLoaderType.bepInExMono => 'BepInEx (Mono)',
        ModLoaderType.bepInExIl2Cpp => 'BepInEx (IL2CPP)',
        ModLoaderType.ue4ss => 'UE4SS',
        ModLoaderType.melonLoader => 'MelonLoader',
        ModLoaderType.manual => 'Manual / custom',
      };

  String get shortLabel => switch (this) {
        ModLoaderType.bepInEx => 'BepInEx',
        ModLoaderType.bepInExMono => 'BepInEx Mono',
        ModLoaderType.bepInExIl2Cpp => 'BepInEx IL2CPP',
        ModLoaderType.ue4ss => 'UE4SS',
        ModLoaderType.melonLoader => 'MelonLoader',
        ModLoaderType.manual => 'Manual',
      };

  bool get isBepInEx =>
      this == ModLoaderType.bepInEx || this == ModLoaderType.bepInExMono || this == ModLoaderType.bepInExIl2Cpp;

  String get description => switch (this) {
        ModLoaderType.bepInEx => 'BepInEx folder detected; Mono/IL2CPP variant could not be confirmed.',
        ModLoaderType.bepInExMono => 'BepInEx running on Unity Mono.',
        ModLoaderType.bepInExIl2Cpp => 'BepInEx running on Unity IL2CPP (Il2CppInterop).',
        ModLoaderType.ue4ss => 'UE4SS Lua/C++ mod loader for Unreal Engine games.',
        ModLoaderType.melonLoader => 'MelonLoader for Unity games.',
        ModLoaderType.manual => 'No recognised loader. Files are placed using the manual layout you choose.',
      };
}

class Game {
  const Game({
    required this.appId,
    required this.name,
    required this.remotePath,
    this.engine = GameEngine.unknown,
    this.loaders = const [],
    this.executablePath,
    this.executableSize,
    this.communityId,
    this.engineManual = false,
    this.loaderManual = false,
    this.detectionNotes = const [],
    this.lastScanned,
  });

  /// Directory name under /data/playden-games/, for example `3241660`.
  final String appId;
  final String name;
  final String remotePath;
  final GameEngine engine;
  final List<ModLoaderType> loaders;
  final String? executablePath;
  final int? executableSize;
  final String? communityId;
  final bool engineManual;
  final bool loaderManual;
  final List<String> detectionNotes;
  final DateTime? lastScanned;

  String get id => appId;

  ModLoaderType? get primaryLoader => loaders.isEmpty ? null : loaders.first;

  bool get hasLoader => loaders.isNotEmpty;

  String get executableName {
    if (executablePath == null) return 'No executable found';
    final parts = executablePath!.split('/');
    return parts.isEmpty ? executablePath! : parts.last;
  }

  Game copyWith({
    String? name,
    String? remotePath,
    GameEngine? engine,
    List<ModLoaderType>? loaders,
    String? executablePath,
    bool clearExecutable = false,
    int? executableSize,
    String? communityId,
    bool clearCommunity = false,
    bool? engineManual,
    bool? loaderManual,
    List<String>? detectionNotes,
    DateTime? lastScanned,
  }) {
    return Game(
      appId: appId,
      name: name ?? this.name,
      remotePath: remotePath ?? this.remotePath,
      engine: engine ?? this.engine,
      loaders: loaders ?? this.loaders,
      executablePath: clearExecutable ? null : (executablePath ?? this.executablePath),
      executableSize: clearExecutable ? null : (executableSize ?? this.executableSize),
      communityId: clearCommunity ? null : (communityId ?? this.communityId),
      engineManual: engineManual ?? this.engineManual,
      loaderManual: loaderManual ?? this.loaderManual,
      detectionNotes: detectionNotes ?? this.detectionNotes,
      lastScanned: lastScanned ?? this.lastScanned,
    );
  }

  Map<String, dynamic> toDatabase() => {
        'id': id,
        'app_id': appId,
        'name': name,
        'remote_path': remotePath,
        'engine': engine.name,
        'loaders': loaders.map((l) => l.name).join(','),
        'executable_path': executablePath,
        'executable_size': executableSize,
        'community_id': communityId,
        'engine_manual': engineManual ? 1 : 0,
        'loader_manual': loaderManual ? 1 : 0,
        'detection_notes': detectionNotes.join('\n'),
        'last_scanned': lastScanned?.millisecondsSinceEpoch,
      };

  factory Game.fromDatabase(Map<String, Object?> row) => Game(
        appId: row['app_id'] as String,
        name: row['name'] as String,
        remotePath: row['remote_path'] as String,
        engine: GameEngine.values.firstWhere(
          (e) => e.name == row['engine'],
          orElse: () => GameEngine.unknown,
        ),
        loaders: ((row['loaders'] as String?) ?? '')
            .split(',')
            .where((s) => s.isNotEmpty)
            .map((s) => ModLoaderType.values.firstWhere(
                  (l) => l.name == s,
                  orElse: () => ModLoaderType.manual,
                ))
            .toList(),
        executablePath: row['executable_path'] as String?,
        executableSize: (row['executable_size'] as num?)?.toInt(),
        communityId: row['community_id'] as String?,
        engineManual: (row['engine_manual'] as int? ?? 0) == 1,
        loaderManual: (row['loader_manual'] as int? ?? 0) == 1,
        detectionNotes: ((row['detection_notes'] as String?) ?? '')
            .split('\n')
            .where((s) => s.isNotEmpty)
            .toList(),
        lastScanned: row['last_scanned'] == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(row['last_scanned'] as int),
      );
}
