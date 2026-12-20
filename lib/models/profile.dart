import 'dart:convert';

import 'installed_mod.dart';
import 'mod_package.dart';

class ProfileEntry {
  const ProfileEntry({
    required this.namespace,
    required this.name,
    required this.version,
    required this.source,
    required this.enabled,
  });

  final String namespace;
  final String name;
  final String version;
  final ModSource source;
  final bool enabled;

  PackageRef get ref => PackageRef(namespace: namespace, name: name, version: version);
  String get fullName => namespace.isEmpty ? name : '$namespace-$name';
  String get versionedName => '$fullName-$version';

  factory ProfileEntry.fromInstalled(InstalledMod mod) => ProfileEntry(
        namespace: mod.namespace,
        name: mod.name,
        version: mod.version,
        source: mod.source,
        enabled: mod.enabled,
      );

  Map<String, dynamic> toJson() => {
        'namespace': namespace,
        'name': name,
        'version': version,
        'source': source.name,
        'enabled': enabled,
      };

  factory ProfileEntry.fromJson(Map<String, dynamic> json) {
    final namespace = json['namespace'] as String? ?? '';
    final name = json['name'] as String? ?? '';
    final version = json['version'] as String? ?? '';
    final source = ModSource.values.firstWhere(
      (s) => s.name == json['source'],
      orElse: () => ModSource.thunderstore,
    );
    // Manual mods have no Thunderstore namespace, so only Thunderstore
    // entries require one.
    if (name.isEmpty || version.isEmpty || (source == ModSource.thunderstore && namespace.isEmpty)) {
      throw const FormatException('Profile entry is missing namespace, name or version.');
    }
    return ProfileEntry(
      namespace: namespace,
      name: name,
      version: version,
      source: source,
      enabled: json['enabled'] as bool? ?? true,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ProfileEntry &&
      other.namespace == namespace &&
      other.name == name &&
      other.version == version &&
      other.enabled == enabled;

  @override
  int get hashCode => Object.hash(namespace, name, version, enabled);
}

class Profile {
  const Profile({
    required this.id,
    required this.name,
    required this.gameId,
    required this.description,
    required this.entries,
    required this.createdAt,
    required this.updatedAt,
  });

  static const int schemaVersion = 1;
  static const String schemaId = 'playden-mod-profile';

  final String id;
  final String name;
  final String gameId;
  final String description;
  final List<ProfileEntry> entries;
  final DateTime createdAt;
  final DateTime updatedAt;

  Profile copyWith({
    String? name,
    String? gameId,
    String? description,
    List<ProfileEntry>? entries,
    DateTime? updatedAt,
  }) {
    return Profile(
      id: id,
      name: name ?? this.name,
      gameId: gameId ?? this.gameId,
      description: description ?? this.description,
      entries: entries ?? this.entries,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'schema': schemaId,
        'schemaVersion': schemaVersion,
        'id': id,
        'name': name,
        'gameId': gameId,
        'description': description,
        'entries': entries.map((e) => e.toJson()).toList(),
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
      };

  /// Parses an exported profile or a database row. Throws [FormatException] for invalid data.
  factory Profile.fromJson(Map<String, dynamic> json) {
    if (json['schema'] != schemaId) {
      throw const FormatException('Not a PlayDen mod profile export.');
    }
    final version = (json['schemaVersion'] as num?)?.toInt();
    if (version == null || version > schemaVersion) {
      throw FormatException('Unsupported profile schema version: $version');
    }
    final name = (json['name'] as String? ?? '').trim();
    final gameId = (json['gameId'] as String? ?? '').trim();
    final rawEntries = json['entries'];
    if (name.isEmpty || gameId.isEmpty || rawEntries is! List) {
      throw const FormatException('Profile export is missing a name, game ID or mod list.');
    }
    final entries = rawEntries.map((e) {
      if (e is! Map) throw const FormatException('Profile entry is not an object.');
      return ProfileEntry.fromJson(Map<String, dynamic>.from(e));
    }).toList();
    final now = DateTime.now();
    return Profile(
      id: json['id'] as String? ?? '',
      name: name,
      gameId: gameId,
      description: json['description'] as String? ?? '',
      entries: entries,
      createdAt: DateTime.tryParse(json['createdAt'] as String? ?? '') ?? now,
      updatedAt: DateTime.tryParse(json['updatedAt'] as String? ?? '') ?? now,
    );
  }

  Map<String, Object?> toDatabase() => {
        'id': id,
        'name': name,
        'game_id': gameId,
        'description': description,
        'mods_json': _entriesToJsonString(entries),
        'created_at': createdAt.millisecondsSinceEpoch,
        'updated_at': updatedAt.millisecondsSinceEpoch,
      };

  factory Profile.fromDatabase(Map<String, Object?> row) => Profile(
        id: row['id'] as String,
        name: row['name'] as String,
        gameId: row['game_id'] as String,
        description: row['description'] as String? ?? '',
        entries: entriesFromJsonString(row['mods_json'] as String? ?? '[]'),
        createdAt: DateTime.fromMillisecondsSinceEpoch(row['created_at'] as int),
        updatedAt: DateTime.fromMillisecondsSinceEpoch(row['updated_at'] as int),
      );
}

String _entriesToJsonString(List<ProfileEntry> entries) =>
    jsonEncode(entries.map((e) => e.toJson()).toList());

List<ProfileEntry> entriesFromJsonString(String raw) {
  if (raw.trim().isEmpty) return const [];
  final decoded = jsonDecode(raw);
  if (decoded is! List) {
    throw const FormatException('Profile entries are not a list.');
  }
  return decoded
      .map((e) => ProfileEntry.fromJson(Map<String, dynamic>.from(e as Map)))
      .toList();
}
