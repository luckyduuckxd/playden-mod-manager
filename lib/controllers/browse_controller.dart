import 'package:flutter/foundation.dart';

import '../core/app_exception.dart';
import '../models/mod_package.dart';
import '../services/logger.dart';
import '../services/thunderstore_service.dart';

/// Thunderstore browsing state: communities, listings (search + pagination)
/// and per-package details.
class BrowseController extends ChangeNotifier {
  BrowseController({required this.thunderstore, required this.logger});

  final ThunderstoreService thunderstore;
  final AppLogger logger;

  List<ThunderstoreCommunity> _communities = [];
  bool _loadingCommunities = false;
  String? _communityError;

  String? _community;
  String? _communityName;
  String _query = '';
  final List<ThunderstoreListing> _listings = [];
  int _totalCount = 0;
  int _page = 0;
  bool _hasNext = false;
  bool _loadingListings = false;
  String? _listingsError;

  final Map<String, ThunderstorePackageDetail> _details = {};
  final Map<String, String> _detailErrors = {};

  List<ThunderstoreCommunity> get communities => List.unmodifiable(_communities);
  bool get loadingCommunities => _loadingCommunities;
  String? get communityError => _communityError;
  String? get community => _community;
  String? get communityName => _communityName;
  String get query => _query;
  List<ThunderstoreListing> get listings => List.unmodifiable(_listings);
  int get totalCount => _totalCount;
  bool get hasNext => _hasNext;
  bool get loadingListings => _loadingListings;
  String? get listingsError => _listingsError;

  ThunderstorePackageDetail? detailFor(String namespace, String name) =>
      _details['${namespace.toLowerCase()}-${name.toLowerCase()}'];
  String? detailErrorFor(String namespace, String name) =>
      _detailErrors['${namespace.toLowerCase()}-${name.toLowerCase()}'];

  Future<void> loadCommunities({bool forceRefresh = false}) async {
    _loadingCommunities = true;
    _communityError = null;
    notifyListeners();
    try {
      _communities = await thunderstore.getCommunities(forceRefresh: forceRefresh);
    } catch (e) {
      _communityError = e is AppException ? e.message : logger.scrub('$e');
    } finally {
      _loadingCommunities = false;
      notifyListeners();
    }
  }

  /// Finds the best Thunderstore community for a game by name / identifier / description.
  Future<ThunderstoreCommunity?> matchCommunityForGame(String gameName, {String? hint}) async {
    try {
      if (_communities.isEmpty) await loadCommunities();
      if (hint != null && hint.isNotEmpty) {
        for (final c in _communities) {
          if (c.identifier.toLowerCase() == hint.toLowerCase()) return c;
        }
      }
      final q = gameName.toLowerCase().trim();
      if (q.isEmpty) return null;
      ThunderstoreCommunity? best;
      var bestScore = 0;
      for (final c in _communities) {
        final name = c.name.toLowerCase();
        final id = c.identifier.toLowerCase();
        final desc = (c.description ?? '').toLowerCase();
        var score = 0;
        if (name == q || id == q) {
          score = 100;
        } else if (name.contains(q) || q.contains(name) || id.contains(q) || q.contains(id)) {
          score = 60;
        } else if (desc.contains(q)) {
          score = 25;
        }
        if (score > bestScore) {
          bestScore = score;
          best = c;
        }
      }
      return bestScore >= 25 ? best : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> selectCommunity(String? identifier, {String? displayName, bool reload = true}) async {
    _community = identifier;
    _communityName = displayName ?? identifier;
    _listings.clear();
    _totalCount = 0;
    _page = 0;
    _hasNext = false;
    _listingsError = null;
    notifyListeners();
    if (identifier != null && reload) {
      await fetchListings(reset: true);
    }
  }

  Future<void> setQuery(String query) async {
    _query = query;
    notifyListeners();
  }

  Future<void> search() => fetchListings(reset: true);

  Future<void> fetchListings({bool reset = false}) async {
    final community = _community;
    if (community == null) return;
    if (_loadingListings) return;
    if (!reset && !_hasNext && _page > 0) return;
    final nextPage = reset ? 1 : _page + 1;
    _loadingListings = true;
    _listingsError = null;
    if (reset) {
      _listings.clear();
      _page = 0;
      _hasNext = false;
    }
    notifyListeners();
    try {
      final result = await thunderstore.getListings(community, query: _query, page: nextPage);
      if (_community != community) return; // community changed mid-request
      if (reset) _listings.clear();
      _listings.addAll(result.results);
      _totalCount = result.totalCount;
      _page = result.page;
      _hasNext = result.hasNext;
    } catch (e) {
      _listingsError = e is AppException ? e.message : logger.scrub('$e');
    } finally {
      _loadingListings = false;
      notifyListeners();
    }
  }

  Future<ThunderstorePackageDetail?> loadDetail(String namespace, String name, {bool force = false}) async {
    final key = '${namespace.toLowerCase()}-${name.toLowerCase()}';
    if (!force && _details.containsKey(key)) return _details[key];
    _detailErrors.remove(key);
    notifyListeners();
    try {
      final detail = await thunderstore.getPackage(namespace, name, forceRefresh: force);
      _details[key] = detail;
      notifyListeners();
      return detail;
    } catch (e) {
      _detailErrors[key] = e is AppException ? e.message : logger.scrub('$e');
      notifyListeners();
      return null;
    }
  }

  Future<void> loadVersionDetail(String namespace, String name, String version) async {
    try {
      await thunderstore.getVersion(namespace, name, version);
    } catch (_) {}
  }
}
