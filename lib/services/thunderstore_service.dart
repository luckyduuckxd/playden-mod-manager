import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:pub_semver/pub_semver.dart';

import '../core/app_exception.dart';
import '../models/mod_package.dart';
import 'logger.dart';

class DependencyResolution {
  const DependencyResolution({
    required this.root,
    required this.dependencies,
    required this.warnings,
    required this.missing,
  });

  final ThunderstoreVersion root;

  /// Dependencies in install order (deepest dependencies first). Does not include [root].
  final List<ResolvedDependency> dependencies;
  final List<String> warnings;
  final List<PackageRef> missing;
}

/// Client for Thunderstore's public API (communities, listings, packages).
///
/// Uses the lightweight cyberstorm + experimental endpoints instead of the
/// multi-hundred-megabyte community package dumps.
class ThunderstoreService {
  ThunderstoreService(this._logger, {http.Client? client}) : _client = client ?? http.Client();

  static const String _base = 'https://thunderstore.io';
  static const String _userAgent = 'PlayDenModManager/1.0 (+independent community mod manager)';

  final AppLogger _logger;
  final http.Client _client;

  final Map<String, ThunderstorePackageDetail> _packageCache = {};
  final Map<String, ThunderstoreVersion> _versionCache = {};
  List<ThunderstoreCommunity>? _communities;

  void dispose() => _client.close();

  Uri _httpsUri(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.scheme.toLowerCase() != 'https' || uri.host.isEmpty) {
      throw ThunderstoreException('Refused to contact a non-HTTPS Thunderstore address: $url');
    }
    return uri;
  }

  Future<dynamic> _getJson(String url, {int attempts = 2}) async {
    final uri = _httpsUri(url);
    Object? lastError;
    for (var attempt = 0; attempt < attempts; attempt++) {
      try {
        final response = await _client
            .get(uri, headers: const {'Accept': 'application/json', 'User-Agent': _userAgent})
            .timeout(const Duration(seconds: 20));
        if (response.statusCode == 200) {
          return jsonDecode(utf8.decode(response.bodyBytes));
        }
        if (response.statusCode == 404) {
          throw ThunderstoreException('Not found on Thunderstore (404).', details: uri.path);
        }
        if (response.statusCode == 429 || response.statusCode >= 500) {
          lastError = ThunderstoreException('Thunderstore is busy (HTTP ${response.statusCode}). Try again shortly.');
          await Future<void>.delayed(Duration(milliseconds: 400 * (attempt + 1)));
          continue;
        }
        throw ThunderstoreException(
          'Thunderstore returned HTTP ${response.statusCode}.',
          details: uri.path,
        );
      } on ThunderstoreException {
        rethrow;
      } on TimeoutException {
        lastError = ThunderstoreException('Thunderstore request timed out. Check your internet connection.');
      } on http.ClientException catch (e) {
        lastError = ThunderstoreException('Could not reach Thunderstore. Check your internet connection.', details: e.message);
      } catch (e) {
        lastError = ThunderstoreException('Unexpected Thunderstore response.', details: e.toString());
      }
    }
    throw lastError is ThunderstoreException ? lastError : ThunderstoreException('$lastError');
  }

  /// All Thunderstore communities, ordered by total downloads (cached for the session).
  Future<List<ThunderstoreCommunity>> getCommunities({bool forceRefresh = false}) async {
    final cached = _communities;
    if (cached != null && !forceRefresh) return cached;
    final json = await _getJson('$_base/api/cyberstorm/community/?ordering=-aggregated_fields__download_count');
    final results = json is Map<String, dynamic> ? json['results'] : json;
    if (results is! List) {
      throw ThunderstoreException('Unexpected community list from Thunderstore.');
    }
    final list = results
        .whereType<Map>()
        .map((e) => ThunderstoreCommunity.fromJson(Map<String, dynamic>.from(e)))
        .where((c) => c.identifier.isNotEmpty)
        .toList();
    _communities = list;
    _logger.info('thunderstore', 'Loaded ${list.length} Thunderstore communities.');
    return list;
  }

  Future<List<ThunderstoreCommunity>> searchCommunities(String query, {bool forceRefresh = false}) async {
    final all = await getCommunities(forceRefresh: forceRefresh);
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return all;
    final terms = q.split(RegExp(r'\s+'));
    return all.where((c) {
      final haystack = '${c.name} ${c.identifier} ${c.description ?? ''}'.toLowerCase();
      return terms.every(haystack.contains);
    }).toList();
  }

  Future<ThunderstoreListingPage> getListings(
    String community, {
    String query = '',
    int page = 1,
  }) async {
    final identifier = community.trim().toLowerCase();
    if (identifier.isEmpty) {
      throw ThunderstoreException('Choose a Thunderstore community first.');
    }
    if (page < 1) page = 1;
    final uri = Uri.https('thunderstore.io', '/api/cyberstorm/listing/$identifier/', {
      'q': query.trim(),
      'page': '$page',
    });
    final json = await _getJson(uri.toString());
    if (json is! Map<String, dynamic>) {
      throw ThunderstoreException('Unexpected listing response from Thunderstore.');
    }
    final results = (json['results'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => ThunderstoreListing.fromJson(Map<String, dynamic>.from(e)))
        .where((l) => l.namespace.isNotEmpty && l.name.isNotEmpty)
        .toList();
    return ThunderstoreListingPage(
      totalCount: (json['count'] as num?)?.toInt() ?? results.length,
      page: page,
      hasNext: json['next'] != null,
      results: results,
    );
  }

  Future<ThunderstorePackageDetail> getPackage(String namespace, String name, {bool forceRefresh = false}) async {
    final key = '${namespace.toLowerCase()}-${name.toLowerCase()}';
    final cached = _packageCache[key];
    if (cached != null && !forceRefresh) return cached;
    final json = await _getJson('$_base/api/experimental/package/${Uri.encodeComponent(namespace)}/${Uri.encodeComponent(name)}/');
    if (json is! Map<String, dynamic>) {
      throw ThunderstoreException('Unexpected package response from Thunderstore.');
    }
    try {
      final detail = ThunderstorePackageDetail.fromJson(json);
      _packageCache[key] = detail;
      return detail;
    } on FormatException catch (e) {
      throw ThunderstoreException('Could not read package information for $namespace-$name.', details: e.message);
    }
  }

  Future<ThunderstoreVersion> getVersion(String namespace, String name, String version) async {
    final key = '${namespace.toLowerCase()}-${name.toLowerCase()}-$version';
    final cached = _versionCache[key];
    if (cached != null) return cached;
    final json = await _getJson(
      '$_base/api/experimental/package/${Uri.encodeComponent(namespace)}/${Uri.encodeComponent(name)}/${Uri.encodeComponent(version)}/',
    );
    if (json is! Map<String, dynamic>) {
      throw ThunderstoreException('Unexpected version response from Thunderstore.');
    }
    final result = ThunderstoreVersion.fromJson(json);
    _versionCache[key] = result;
    return result;
  }

  /// URL that redirects to the CDN zip for a package version. Always HTTPS.
  String downloadUrlFor(String namespace, String name, String version) =>
      '$_base/package/download/${Uri.encodeComponent(namespace)}/${Uri.encodeComponent(name)}/${Uri.encodeComponent(version)}/';

  /// Resolves a package (latest or pinned version) and its transitive dependencies.
  ///
  /// - Pinned dependency versions are honoured when available; if a pinned
  ///   version has been removed a warning is recorded and the latest is used.
  /// - If two packages require different versions of the same dependency the
  ///   highest semantic version wins and a warning explains the conflict.
  /// - Missing dependencies are reported in [DependencyResolution.missing]
  ///   and as warnings; they are not silently ignored.
  Future<DependencyResolution> resolve(PackageRef ref) async {
    _logger.info('thunderstore', 'Resolving dependencies for ${ref.displayName}…');
    ThunderstoreVersion rootVersion;
    if (ref.version != null && ref.version!.isNotEmpty) {
      rootVersion = await getVersion(ref.namespace, ref.name, ref.version!);
    } else {
      rootVersion = (await getPackage(ref.namespace, ref.name)).latest;
    }

    final selected = <String, _SelectedDependency>{};
    final warnings = <String>[];
    final missing = <PackageRef>[];
    final rootKey = '${rootVersion.namespace}-${rootVersion.name}'.toLowerCase();
    final queue = <_QueueItem>[];
    for (final dep in rootVersion.dependencies) {
      queue.add(_QueueItem(dep, depth: 1, requiredBy: rootVersion.fullName));
    }

    var processed = 0;
    while (queue.isNotEmpty && processed < 200) {
      final item = queue.removeAt(0);
      processed++;
      final dep = item.requested;
      final key = '${dep.namespace}-${dep.name}'.toLowerCase();
      if (key == rootKey) continue;
      final existing = selected[key];
      if (existing != null) {
        if (!existing.requiredBy.contains(item.requiredBy)) existing.requiredBy.add(item.requiredBy);
        if (existing.version.version != (dep.version ?? existing.version.version)) {
          final current = existing.version.version;
          final incoming = dep.version ?? current;
          var chosen = current;
          try {
            chosen = Version.parse(incoming) > Version.parse(current) ? incoming : current;
          } catch (_) {
            chosen = current;
          }
          if (chosen != current) {
            final resolved = await _tryResolveVersion(dep, warnings);
            if (resolved != null) {
              existing.version = resolved;
              existing.requested = dep;
              existing.depth = item.depth;
              for (final child in resolved.dependencies) {
                queue.add(_QueueItem(child, depth: item.depth + 1, requiredBy: resolved.fullName));
              }
            }
          }
          final conflict = 'Version conflict for ${dep.namespace}-${dep.name}: '
              '${item.requiredBy} requires $incoming but $chosen is selected. '
              'Mods may not work together across incompatible versions.';
          if (!warnings.any((w) => w.startsWith('Version conflict for ${dep.namespace}-${dep.name}:'))) {
            warnings.add(conflict);
          }
          existing.note = 'Requested versions: ${existing.requested.version ?? 'latest'} and $incoming; $chosen selected.';
        }
        continue;
      }

      final resolved = await _tryResolveVersion(dep, warnings, missing: missing, requiredBy: item.requiredBy);
      if (resolved == null) continue;
      selected[key] = _SelectedDependency(
        requested: dep,
        version: resolved,
        depth: item.depth,
        requiredBy: [item.requiredBy],
      );
      for (final child in resolved.dependencies) {
        queue.add(_QueueItem(child, depth: item.depth + 1, requiredBy: resolved.fullName));
      }
    }

    final list = selected.values.toList()
      ..sort((a, b) {
        final byDepth = b.depth.compareTo(a.depth);
        if (byDepth != 0) return byDepth;
        return a.version.fullName.compareTo(b.version.fullName);
      });

    final result = DependencyResolution(
      root: rootVersion,
      dependencies: [
        for (final d in list)
          ResolvedDependency(
            requested: d.requested,
            version: d.version,
            depth: d.depth,
            requiredBy: d.requiredBy,
            note: d.note,
          ),
      ],
      warnings: warnings,
      missing: missing,
    );
    _logger.info('thunderstore', 'Resolved ${ref.displayName}: ${result.dependencies.length} dependenc'
        '${result.dependencies.length == 1 ? 'y' : 'ies'}${missing.isEmpty ? '' : ', ${missing.length} missing'}.');
    return result;
  }

  Future<ThunderstoreVersion?> _tryResolveVersion(
    PackageRef dep,
    List<String> warnings, {
    List<PackageRef>? missing,
    String? requiredBy,
  }) async {
    try {
      if (dep.version != null && dep.version!.isNotEmpty) {
        try {
          return await getVersion(dep.namespace, dep.name, dep.version!);
        } on ThunderstoreException catch (e) {
          if (!e.message.contains('404') && !e.message.contains('Not found')) rethrow;
          final latest = (await getPackage(dep.namespace, dep.name)).latest;
          warnings.add(
            'Dependency ${dep.displayName} is no longer available on Thunderstore; '
            'using latest ${latest.version} instead. The mod may need that exact version.',
          );
          return latest;
        }
      }
      return (await getPackage(dep.namespace, dep.name)).latest;
    } on ThunderstoreException catch (e) {
      final label = requiredBy == null ? dep.displayName : '${dep.displayName} (required by $requiredBy)';
      final message = 'Dependency $label could not be resolved: ${e.message}';
      if (!warnings.contains(message)) warnings.add(message);
      missing?.add(dep);
      return null;
    }
  }
}

class _QueueItem {
  _QueueItem(this.requested, {required this.depth, required this.requiredBy});

  final PackageRef requested;
  final int depth;
  final String requiredBy;
}

class _SelectedDependency {
  _SelectedDependency({
    required this.requested,
    required this.version,
    required this.depth,
    required this.requiredBy,
  });

  PackageRef requested;
  ThunderstoreVersion version;
  int depth;
  final List<String> requiredBy;
  String? note;
}
