import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:playden_mod_manager/core/app_exception.dart';
import 'package:playden_mod_manager/models/mod_package.dart';
import 'package:playden_mod_manager/services/logger.dart';
import 'package:playden_mod_manager/services/thunderstore_service.dart';

Map<String, dynamic> versionJson(
  String ns,
  String name,
  String version, {
  List<String> deps = const [],
}) =>
    {
      'namespace': ns,
      'name': name,
      'version_number': version,
      'description': 'Test package',
      'dependencies': deps,
      'download_url': 'https://g-0.thunderstore.io/$ns/$name/$version.zip',
      'downloads': 1234,
      'is_active': true,
    };

Map<String, dynamic> detailJson(
  String ns,
  String name,
  String version, {
  List<String> deps = const [],
}) =>
    {
      'namespace': ns,
      'name': name,
      'owner': ns,
      'package_url': 'https://thunderstore.io/c/test/p/$ns-$name/',
      'latest': versionJson(ns, name, version, deps: deps),
      'rating_score': 0,
      'total_downloads': 5000,
      'is_deprecated': false,
      'community_listings': [
        {'community': 'test'},
      ],
    };

void main() {
  late Directory tempDir;
  late AppLogger logger;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('playden_ts_test_');
    logger = AppLogger(p.join(tempDir.path, 'test.log'));
  });

  tearDown(() async {
    await logger.flush();
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {}
  });

  group('PackageRef.tryParseDependency', () {
    test('parses namespace, name and version', () {
      final ref = PackageRef.tryParseDependency('BepInEx-BepInExPack-5.4.2100');
      expect(ref, isNotNull);
      expect(ref!.namespace, 'BepInEx');
      expect(ref.name, 'BepInExPack');
      expect(ref.version, '5.4.2100');
    });

    test('splits from the first and last hyphen so names may contain hyphens', () {
      final ref = PackageRef.tryParseDependency('SomeAuthor-My-Cool-Mod-1.2.3');
      expect(ref, isNotNull);
      expect(ref!.namespace, 'SomeAuthor');
      expect(ref.name, 'My-Cool-Mod');
      expect(ref.version, '1.2.3');
    });

    test('trims surrounding whitespace', () {
      final ref = PackageRef.tryParseDependency('  A-B-1.0.0  ');
      expect(ref, const PackageRef(namespace: 'A', name: 'B', version: '1.0.0'));
    });

    test('rejects malformed dependency strings', () {
      expect(PackageRef.tryParseDependency(''), isNull);
      expect(PackageRef.tryParseDependency('NoHyphens'), isNull);
      expect(PackageRef.tryParseDependency('-Name-1.0.0'), isNull);
      expect(PackageRef.tryParseDependency('Namespace--1.0.0'), isNull);
      expect(PackageRef.tryParseDependency('Namespace-Name-'), isNull);
      expect(PackageRef.tryParseDependency('Only-One'), isNull);
      expect(() => PackageRef.parseDependency('broken'), throwsFormatException);
    });
  });

  group('ThunderstoreService.resolve', () {
    test('resolves pinned transitive dependencies and orders deepest first', () async {
      final routes = <String, Object>{
        '/api/experimental/package/Root/Mod/': detailJson('Root', 'Mod', '2.0.0', deps: ['DepA-DepA-1.0.0']),
        '/api/experimental/package/DepA/DepA/1.0.0/': versionJson('DepA', 'DepA', '1.0.0', deps: ['DepB-DepB-2.0.0']),
        '/api/experimental/package/DepB/DepB/2.0.0/': versionJson('DepB', 'DepB', '2.0.0'),
      };
      final requested = <String>[];
      final client = MockClient((request) async {
        requested.add(request.url.path);
        expect(request.url.scheme, 'https');
        final body = routes[request.url.path];
        if (body == null) return http.Response('not found', 404);
        return http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json'});
      });
      final service = ThunderstoreService(logger, client: client);

      final result = await service.resolve(const PackageRef(namespace: 'Root', name: 'Mod'));

      expect(result.root.version, '2.0.0');
      expect(result.warnings, isEmpty);
      expect(result.missing, isEmpty);
      expect(result.dependencies.map((d) => d.version.fullName).toList(), ['DepB-DepB-2.0.0', 'DepA-DepA-1.0.0']);
      // Deepest dependency first (depth 2 then depth 1).
      expect(result.dependencies[0].depth, 2);
      expect(result.dependencies[1].depth, 1);
      expect(result.dependencies[0].requiredBy, ['DepA-DepA-1.0.0']);
      expect(result.dependencies[1].requiredBy, ['Root-Mod-2.0.0']);
      expect(requested, contains('/api/experimental/package/DepA/DepA/1.0.0/'));
      // Uses the version endpoint for pinned dependency, not the latest endpoint.
      expect(requested, isNot(contains('/api/experimental/package/DepA/DepA/')));
    });

    test('uses an explicitly requested root version', () async {
      final routes = <String, Object>{
        '/api/experimental/package/Root/Mod/1.0.0/': versionJson('Root', 'Mod', '1.0.0'),
      };
      final client = MockClient((request) async {
        final body = routes[request.url.path];
        if (body == null) return http.Response('not found', 404);
        return http.Response(jsonEncode(body), 200);
      });
      final service = ThunderstoreService(logger, client: client);

      final result = await service.resolve(const PackageRef(namespace: 'Root', name: 'Mod', version: '1.0.0'));
      expect(result.root.version, '1.0.0');
      expect(result.dependencies, isEmpty);
    });

    test('falls back to latest with a warning when a pinned dependency version is gone', () async {
      final routes = <String, Object>{
        '/api/experimental/package/Root/Mod/': detailJson('Root', 'Mod', '1.0.0', deps: ['DepA-DepA-9.9.9']),
        '/api/experimental/package/DepA/DepA/': detailJson('DepA', 'DepA', '1.0.0'),
      };
      final client = MockClient((request) async {
        final body = routes[request.url.path];
        if (body == null) return http.Response('not found', 404);
        return http.Response(jsonEncode(body), 200);
      });
      final service = ThunderstoreService(logger, client: client);

      final result = await service.resolve(const PackageRef(namespace: 'Root', name: 'Mod'));

      expect(result.missing, isEmpty);
      expect(result.dependencies, hasLength(1));
      expect(result.dependencies.single.version.version, '1.0.0');
      expect(result.warnings, hasLength(1));
      expect(result.warnings.single, contains('DepA-DepA-9.9.9'));
      expect(result.warnings.single, contains('using latest 1.0.0 instead'));
    });

    test('picks the highest requested version on a conflict and reports a warning', () async {
      final routes = <String, Object>{
        '/api/experimental/package/Root/Mod/': detailJson('Root', 'Mod', '1.0.0', deps: ['Author-A-1.0.0', 'Other-C-1.0.0']),
        '/api/experimental/package/Author/A/1.0.0/': versionJson('Author', 'A', '1.0.0'),
        '/api/experimental/package/Author/A/2.0.0/': versionJson('Author', 'A', '2.0.0'),
        '/api/experimental/package/Other/C/1.0.0/': versionJson('Other', 'C', '1.0.0', deps: ['Author-A-2.0.0']),
      };
      final client = MockClient((request) async {
        final body = routes[request.url.path];
        if (body == null) return http.Response('not found', 404);
        return http.Response(jsonEncode(body), 200);
      });
      final service = ThunderstoreService(logger, client: client);

      final result = await service.resolve(const PackageRef(namespace: 'Root', name: 'Mod'));

      final a = result.dependencies.firstWhere((d) => d.version.fullName == 'Author-A-2.0.0');
      expect(a.version.version, '2.0.0');
      expect(a.depth, 2);
      expect(a.requiredBy, containsAll(['Root-Mod-1.0.0', 'Other-C-1.0.0']));
      expect(a.note, isNotNull);
      expect(a.note, contains('Requested versions'));
      expect(result.dependencies.any((d) => d.version.fullName == 'Author-A-1.0.0'), isFalse);
      expect(result.warnings.any((w) => w.startsWith('Version conflict for Author-A:')), isTrue);
      expect(result.warnings.single, contains('Other-C-1.0.0 requires 2.0.0'));
    });

    test('reports missing dependencies without silently dropping them', () async {
      final routes = <String, Object>{
        '/api/experimental/package/Root/Mod/': detailJson('Root', 'Mod', '1.0.0', deps: ['Ghost-Missing-1.0.0', 'Real-One-1.0.0']),
        '/api/experimental/package/Real/One/1.0.0/': versionJson('Real', 'One', '1.0.0'),
      };
      final client = MockClient((request) async {
        final body = routes[request.url.path];
        if (body == null) return http.Response('not found', 404);
        return http.Response(jsonEncode(body), 200);
      });
      final service = ThunderstoreService(logger, client: client);

      final result = await service.resolve(const PackageRef(namespace: 'Root', name: 'Mod'));

      expect(result.missing.map((m) => m.displayName).toList(), ['Ghost-Missing-1.0.0']);
      expect(result.dependencies.map((d) => d.version.fullName).toList(), ['Real-One-1.0.0']);
      expect(result.warnings.any((w) => w.contains('Dependency Ghost-Missing-1.0.0 (required by Root-Mod-1.0.0) could not be resolved')), isTrue);
    });

    test('does not recurse into the root package itself', () async {
      final routes = <String, Object>{
        '/api/experimental/package/Root/Mod/': detailJson('Root', 'Mod', '1.0.0', deps: ['Root-Mod-1.0.0']),
      };
      final client = MockClient((request) async {
        final body = routes[request.url.path];
        if (body == null) return http.Response('not found', 404);
        return http.Response(jsonEncode(body), 200);
      });
      final service = ThunderstoreService(logger, client: client);
      final result = await service.resolve(const PackageRef(namespace: 'Root', name: 'Mod'));
      expect(result.dependencies, isEmpty);
      expect(result.missing, isEmpty);
    });
  });

  group('catalog endpoints', () {
    test('parses communities, listings and package details', () async {
      final client = MockClient((request) async {
        if (request.url.path.startsWith('/api/cyberstorm/community')) {
          return http.Response(
            jsonEncode({
              'count': 2,
              'results': [
                {'identifier': 'riskofrain2', 'name': 'Risk of Rain 2', 'short_description': 'Co-op roguelike', 'total_download_count': 100},
                {'identifier': 'lethal-company', 'name': 'Lethal Company', 'short_description': 'Scary co-op', 'total_download_count': 50},
              ],
            }),
            200,
          );
        }
        if (request.url.path.startsWith('/api/cyberstorm/listing/lethal-company/')) {
          expect(request.url.queryParameters['q'], 'moon');
          expect(request.url.queryParameters['page'], '2');
          return http.Response(
            jsonEncode({
              'count': 1,
              'next': null,
              'results': [
                {
                  'namespace': 'Author',
                  'name': 'MoonMod',
                  'description': 'Does moon things',
                  'community_identifier': 'lethal-company',
                  'download_count': 42,
                  'categories': [
                    {'name': 'Tools'},
                  ],
                },
              ],
            }),
            200,
          );
        }
        if (request.url.path == '/api/experimental/package/Author/MoonMod/') {
          return http.Response(jsonEncode(detailJson('Author', 'MoonMod', '1.2.3')), 200);
        }
        return http.Response('not found', 404);
      });
      final service = ThunderstoreService(logger, client: client);

      final communities = await service.getCommunities();
      expect(communities, hasLength(2));
      expect(communities.first.name, 'Risk of Rain 2');
      final filtered = await service.searchCommunities('scary');
      expect(filtered.map((c) => c.identifier).toList(), ['lethal-company']);

      final page = await service.getListings('lethal-company', query: 'moon', page: 2);
      expect(page.totalCount, 1);
      expect(page.hasNext, isFalse);
      expect(page.results.single.fullName, 'Author-MoonMod');
      expect(page.results.single.downloads, 42);
      expect(page.results.single.categories, ['Tools']);

      final detail = await service.getPackage('Author', 'MoonMod');
      expect(detail.latest.version, '1.2.3');
      expect(detail.communityListings, ['test']);

      expect(
        service.downloadUrlFor('Author', 'MoonMod', '1.2.3'),
        'https://thunderstore.io/package/download/Author/MoonMod/1.2.3/',
      );
    });

    test('package detail falls back to latest version downloads when total_downloads is -1', () {
      final json = detailJson('Author', 'Mod', '1.0.0');
      json['total_downloads'] = -1;
      (json['latest'] as Map<String, dynamic>)['downloads'] = 4321;
      final parsed = ThunderstorePackageDetail.fromJson(json);
      expect(parsed.totalDownloads, 4321);

      final normal = ThunderstorePackageDetail.fromJson(detailJson('Author', 'Mod', '1.0.0'));
      expect(normal.totalDownloads, 5000);
    });

    test('returns a clear error for HTTP 404', () async {
      final client = MockClient((request) async => http.Response('nope', 404));
      final service = ThunderstoreService(logger, client: client);
      await expectLater(
        service.getPackage('Author', 'Missing'),
        throwsA(isA<ThunderstoreException>().having((e) => e.message, 'message', contains('404'))),
      );
    });
  });
}
