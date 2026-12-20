/// A pinned Thunderstore package coordinate, e.g. `BepInEx-BepInExPack-5.4.2305`.
class PackageRef {
  const PackageRef({required this.namespace, required this.name, this.version});

  final String namespace;
  final String name;
  final String? version;

  String get fullName => '$namespace-$name';
  String get id => fullName;

  String get displayName => '$fullName${version == null ? '' : '-$version'}';

  /// Thunderstore dependency strings look like `Namespace-PackageName-1.2.3`.
  /// Namespaces and package names may contain hyphens, so split from the right.
  static PackageRef? tryParseDependency(String value) {
    final trimmed = value.trim();
    final first = trimmed.indexOf('-');
    final last = trimmed.lastIndexOf('-');
    if (first <= 0 || last <= first + 1 || last == trimmed.length - 1) return null;
    return PackageRef(
      namespace: trimmed.substring(0, first),
      name: trimmed.substring(first + 1, last),
      version: trimmed.substring(last + 1),
    );
  }

  factory PackageRef.parseDependency(String value) {
    final ref = tryParseDependency(value);
    if (ref == null) {
      throw FormatException('Invalid Thunderstore dependency: $value');
    }
    return ref;
  }

  @override
  bool operator ==(Object other) =>
      other is PackageRef && other.namespace == namespace && other.name == name && other.version == version;

  @override
  int get hashCode => Object.hash(namespace, name, version);

  @override
  String toString() => displayName;
}

class ThunderstoreCommunity {
  const ThunderstoreCommunity({
    required this.identifier,
    required this.name,
    this.description,
    this.iconUrl,
    this.downloads = 0,
    this.packageCount = 0,
  });

  final String identifier;
  final String name;
  final String? description;
  final String? iconUrl;
  final int downloads;
  final int packageCount;

  factory ThunderstoreCommunity.fromJson(Map<String, dynamic> json) => ThunderstoreCommunity(
        identifier: json['identifier'] as String? ?? '',
        name: json['name'] as String? ?? json['identifier'] as String? ?? '',
        description: json['short_description'] as String? ?? json['description'] as String?,
        iconUrl: json['community_icon_url'] as String? ?? json['icon_url'] as String?,
        downloads: (json['total_download_count'] as num?)?.toInt() ?? 0,
        packageCount: (json['total_package_count'] as num?)?.toInt() ?? 0,
      );
}

class ThunderstoreListing {
  const ThunderstoreListing({
    required this.namespace,
    required this.name,
    required this.description,
    required this.communityIdentifier,
    this.downloads = 0,
    this.ratingCount = 0,
    this.iconUrl,
    this.size,
    this.updatedAt,
    this.isDeprecated = false,
    this.isPinned = false,
    this.isNsfw = false,
    this.categories = const [],
  });

  final String namespace;
  final String name;
  final String description;
  final String communityIdentifier;
  final int downloads;
  final int ratingCount;
  final String? iconUrl;
  final int? size;
  final DateTime? updatedAt;
  final bool isDeprecated;
  final bool isPinned;
  final bool isNsfw;
  final List<String> categories;

  String get fullName => '$namespace-$name';

  factory ThunderstoreListing.fromJson(Map<String, dynamic> json) => ThunderstoreListing(
        namespace: json['namespace'] as String? ?? '',
        name: json['name'] as String? ?? '',
        description: json['description'] as String? ?? '',
        communityIdentifier: json['community_identifier'] as String? ?? '',
        downloads: (json['download_count'] as num?)?.toInt() ?? 0,
        ratingCount: (json['rating_count'] as num?)?.toInt() ?? 0,
        iconUrl: json['icon_url'] as String?,
        size: (json['size'] as num?)?.toInt(),
        updatedAt: DateTime.tryParse(json['last_updated'] as String? ?? ''),
        isDeprecated: json['is_deprecated'] as bool? ?? false,
        isPinned: json['is_pinned'] as bool? ?? false,
        isNsfw: json['is_nsfw'] as bool? ?? false,
        categories: ((json['categories'] as List?) ?? const [])
            .whereType<Map>()
            .map((c) => c['name'] as String? ?? '')
            .where((s) => s.isNotEmpty)
            .toList(),
      );
}

class ThunderstoreListingPage {
  const ThunderstoreListingPage({
    required this.totalCount,
    required this.page,
    required this.hasNext,
    required this.results,
  });

  final int totalCount;
  final int page;
  final bool hasNext;
  final List<ThunderstoreListing> results;
}

class ThunderstoreVersion {
  const ThunderstoreVersion({
    required this.namespace,
    required this.name,
    required this.version,
    required this.description,
    required this.dependencies,
    required this.downloadUrl,
    this.downloads = 0,
    this.iconUrl,
    this.websiteUrl,
    this.dateCreated,
    this.isActive = true,
  });

  final String namespace;
  final String name;
  final String version;
  final String description;
  final List<PackageRef> dependencies;
  final String downloadUrl;
  final int downloads;
  final String? iconUrl;
  final String? websiteUrl;
  final DateTime? dateCreated;
  final bool isActive;

  String get fullName => '$namespace-$name-$version';

  PackageRef get ref => PackageRef(namespace: namespace, name: name, version: version);

  factory ThunderstoreVersion.fromJson(Map<String, dynamic> json) => ThunderstoreVersion(
        namespace: json['namespace'] as String? ?? '',
        name: json['name'] as String? ?? '',
        version: json['version_number'] as String? ?? '',
        description: json['description'] as String? ?? '',
        dependencies: ((json['dependencies'] as List?) ?? const [])
            .whereType<String>()
            .map(PackageRef.tryParseDependency)
            .whereType<PackageRef>()
            .toList(),
        downloadUrl: json['download_url'] as String? ?? '',
        downloads: (json['downloads'] as num?)?.toInt() ?? 0,
        iconUrl: json['icon'] as String?,
        websiteUrl: json['website_url'] as String?,
        dateCreated: DateTime.tryParse(json['date_created'] as String? ?? ''),
        isActive: json['is_active'] as bool? ?? true,
      );
}

class ThunderstorePackageDetail {
  const ThunderstorePackageDetail({
    required this.namespace,
    required this.name,
    required this.owner,
    required this.packageUrl,
    required this.latest,
    this.ratingScore = 0,
    this.totalDownloads = 0,
    this.updatedAt,
    this.isDeprecated = false,
    this.communityListings = const [],
  });

  final String namespace;
  final String name;
  final String owner;
  final String packageUrl;
  final ThunderstoreVersion latest;
  final double ratingScore;
  final int totalDownloads;
  final DateTime? updatedAt;
  final bool isDeprecated;
  final List<String> communityListings;

  String get fullName => '$namespace-$name';

  factory ThunderstorePackageDetail.fromJson(Map<String, dynamic> json) {
    final latestJson = json['latest'];
    if (latestJson is! Map<String, dynamic>) {
      throw const FormatException('Thunderstore package response did not include a latest version.');
    }
    final latest = ThunderstoreVersion.fromJson(latestJson);
    final totalDownloads = (json['total_downloads'] as num?)?.toInt() ?? 0;
    return ThunderstorePackageDetail(
      namespace: json['namespace'] as String? ?? '',
      name: json['name'] as String? ?? '',
      owner: json['owner'] as String? ?? '',
      packageUrl: json['package_url'] as String? ?? '',
      latest: latest,
      ratingScore: (json['rating_score'] as num?)?.toDouble() ?? 0,
      // The API reports total_downloads as -1 for some packages; fall back to
      // the latest version's own download counter in that case.
      totalDownloads: totalDownloads < 0 ? latest.downloads : totalDownloads,
      updatedAt: DateTime.tryParse(json['date_updated'] as String? ?? ''),
      isDeprecated: json['is_deprecated'] as bool? ?? false,
      communityListings: ((json['community_listings'] as List?) ?? const [])
          .whereType<Map>()
          .map((c) => c['community'] as String? ?? '')
          .where((s) => s.isNotEmpty)
          .toList(),
    );
  }
}

class ResolvedDependency {
  const ResolvedDependency({
    required this.requested,
    required this.version,
    required this.depth,
    required this.requiredBy,
    this.note,
  });

  final PackageRef requested;
  final ThunderstoreVersion version;
  final int depth;
  final List<String> requiredBy;
  final String? note;

  String get key => '${version.namespace}-${version.name}';
}
