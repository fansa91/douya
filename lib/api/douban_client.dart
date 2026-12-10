import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../auth/douban_api_credentials.dart';
import '../data/repository.dart';
import '../models/models.dart';

class DoubanClient {
  DoubanClient({
    Dio? dio,
    FutureOr<String?> Function()? accessTokenProvider,
    String? apiKey,
    String? apiSecret,
  })  : _dio = dio ??
            Dio(
              BaseOptions(
                baseUrl: 'https://frodo.douban.com',
                headers: const {
                  'User-Agent':
                      'api-client/1 com.douban.frodo/7.0.0(1) Android/34 product/generic vendor/Google model/sdk_gphone64_arm64 rom/android network/wifi platform/mobile nd/1',
                },
              ),
            ),
        _accessTokenProvider = accessTokenProvider,
        _apiKeyValue = apiKey ?? doubanApiKey,
        _apiSecretValue = apiSecret ?? doubanApiSecret;

  final Dio _dio;
  final FutureOr<String?> Function()? _accessTokenProvider;
  final String _apiKeyValue;
  final String _apiSecretValue;

  Future<String?> _accessToken() async {
    final token = (await _accessTokenProvider?.call())?.trim();
    return token == null || token.isEmpty ? null : token;
  }

  String _signature(String path, String timestamp, String? accessToken) {
    final encodedPath = Uri.encodeComponent(path);
    final raw = accessToken == null
        ? 'GET&$encodedPath&$timestamp'
        : 'GET&$encodedPath&$accessToken&$timestamp';
    return base64Encode(
      Hmac(sha1, utf8.encode(_apiSecretValue)).convert(utf8.encode(raw)).bytes,
    );
  }

  Map<String, String> _authorizationHeaders(String? accessToken) =>
      accessToken == null ? const {} : {'Authorization': 'Bearer $accessToken'};

  /// Signed GET. Only the path is signed, never the query string.
  /// Guest raw string: GET & url-encoded(path) & timestamp-seconds.
  /// Logged-in raw string: GET & url-encoded(path) & access-token & timestamp.
  /// A wrong signature returns code 996; a missing key returns code 131.
  Future<Map<String, dynamic>> signedGet(
    String path, [
    Map<String, dynamic>? extra,
  ]) =>
      _signedGet(path, extra);

  /// Authenticated-only Frodo GET. Unlike [signedGet], this refuses to fall
  /// back to a guest signature when the verified-token provider has no token.
  Future<Map<String, dynamic>> signedGetAuthenticated(
    String path, [
    Map<String, dynamic>? extra,
  ]) async {
    final accessToken = await _accessToken();
    if (accessToken == null) {
      throw StateError('A verified Douban session is required for $path.');
    }
    return _signedGet(path, extra, accessTokenOverride: accessToken);
  }

  Future<Map<String, dynamic>> _signedGet(
    String path,
    Map<String, dynamic>? extra, {
    String? accessTokenOverride,
  }) async {
    if (_apiKeyValue.isEmpty || _apiSecretValue.isEmpty) {
      throw StateError(
        'Frodo API credentials are empty. Remove any empty '
        '--dart-define=DOUBAN_API_KEY or --dart-define=DOUBAN_API_SECRET '
        'override, or provide a non-empty override.',
      );
    }
    final ts = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
    final accessToken = accessTokenOverride ?? await _accessToken();
    final params = <String, dynamic>{
      'apiKey': _apiKeyValue,
      '_ts': ts,
      '_sig': _signature(path, ts, accessToken),
      'os_rom': 'android',
      ...?extra,
    };
    final response = await _dio.get(
      path,
      queryParameters: params,
      options: Options(headers: _authorizationHeaders(accessToken)),
    );
    final data = response.data;
    if (data is Map<String, dynamic>) return data;
    // recommendations returns a bare List, handled by the caller.
    throw StateError('Unexpected Frodo response for $path');
  }

  Future<List<dynamic>> signedGetList(String path) async {
    if (_apiKeyValue.isEmpty || _apiSecretValue.isEmpty) {
      throw StateError(
        'Frodo API credentials are empty; check for an empty dart-define override.',
      );
    }
    final ts = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
    final accessToken = await _accessToken();
    final response = await _dio.get(
      path,
      queryParameters: {
        'apiKey': _apiKeyValue,
        '_ts': ts,
        '_sig': _signature(path, ts, accessToken),
        'os_rom': 'android',
      },
      options: Options(headers: _authorizationHeaders(accessToken)),
    );
    final data = response.data;
    if (data is List) return data;
    throw StateError('Expected a List response for $path');
  }

  /// Login identity check. Bearer + token-in-signature behavior was exercised
  /// against a real Douban account by the supplied external test report; this
  /// method itself has not been run by the douya app in this environment.
  Future<Map<String, dynamic>> fetchCurrentUser({String? accessToken}) =>
      _signedGet('/api/v2/~me', null, accessTokenOverride: accessToken);
}

/// Live implementation of the UI repository. Search is wired to the
/// verified Frodo /search/subjects endpoint; suggest still uses the
/// Web endpoint until it is moved to Frodo /search/suggestion.
class RealDoubanRepository implements DoubanRepository {
  RealDoubanRepository(this._client, {Dio? rexxarDio})
      : _rexxarDio = rexxarDio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 15),
                receiveTimeout: const Duration(seconds: 15),
              ),
            );

  final DoubanClient _client;

  /// Shared Dio for unsigned Rexxar calls. A test may inject its own
  /// (e.g. with a counting adapter) through the constructor.
  final Dio _rexxarDio;

  /// Referer for subject routes (movie/recent/recommend/collection).
  static const _movieReferer = 'https://movie.douban.com/';

  /// Referer for group/rank/chart/landing routes.
  static const _mReferer = 'https://m.douban.com/';

  /// Short in-memory cache: key -> response. Only calls that pass a
  /// [cacheTtl] are stored here.
  final Map<String, _CachedRexxar> _rexxarCache = {};

  /// In-flight identical requests, so concurrent callers share one
  /// network call instead of firing the same request twice.
  final Map<String, Future<dynamic>> _rexxarInflight = {};

  @override
  void clearTransientCache() {
    _rexxarCache.clear();
  }

  static List<T> _parseList<T>(
      dynamic raw, T Function(Map<String, dynamic>) fromJson) {
    if (raw is! List) return const [];
    return raw
        .whereType<Map<String, dynamic>>()
        .map(fromJson)
        .toList()
        .cast<T>();
  }

  /// Shared Rexxar (unsigned) request helper (verified 2026-11-21).
  ///
  /// Every unsigned m.douban.com/rexxar call goes through here instead
  /// of a hand-written Dio(): one place for the Referer, the timeouts
  /// and the debug log. Network errors throw (DioException); a response
  /// whose shape is not what the caller expects is the caller's problem
  /// (it falls back to empty, never a crash), per the existing
  /// convention. The decoded JSON is returned as-is (Map or List).
  ///
  /// [cacheTtl] opts a call into the short in-memory cache: identical
  /// requests within the TTL return the cached response. Concurrent
  /// identical requests always share one in-flight call, so
  /// fetchHotGroups + fetchGroupExplore (the same /group/explore
  /// request) do not hit the network twice. Callers sharing one
  /// request should pass the same TTL.
  Future<dynamic> _rexxarGet(
    String path,
    Map<String, dynamic> params, {
    String referer = _movieReferer,
    Duration? cacheTtl,
  }) async {
    final sortedKeys = params.keys.toList()..sort();
    final key =
        '$referer|$path|${sortedKeys.map((k) => '$k=${params[k]}').join('&')}';
    final now = DateTime.now();
    final cached = _rexxarCache[key];
    if (cacheTtl != null &&
        cached != null &&
        now.difference(cached.fetchedAt) < cacheTtl) {
      debugPrint('[rexxar] cache hit $path');
      return cached.data;
    }
    final inflight = _rexxarInflight[key];
    if (inflight != null) {
      debugPrint('[rexxar] sharing in-flight $path');
      return inflight;
    }
    debugPrint('[rexxar] GET $path');
    final future = _rexxarDio
        .get(
          'https://m.douban.com/rexxar/api/v2/$path',
          queryParameters: params,
          options: Options(headers: {'Referer': referer}),
        )
        .then<dynamic>((response) => response.data);
    _rexxarInflight[key] = future;
    try {
      final data = await future;
      if (cacheTtl != null) _rexxarCache[key] = _CachedRexxar(data, now);
      return data;
    } finally {
      _rexxarInflight.remove(key);
    }
  }

  @override
  Future<List<Subject>> fetchHot() async {
    final data = await _client.signedGet(
      '/api/v2/subject_collection/movie_showing/items',
      {'start': 0, 'count': 20},
    );
    return _parseList(
        data['subject_collection_items'], (j) => Subject.fromJson(j));
  }

  @override
  Future<List<Subject>> fetchRecentHot() async {
    // Rexxar needs no signature; unsigned, via the shared helper.
    final data =
        await _rexxarGet('subject/recent_hot/movie', {'start': 0, 'limit': 20});
    if (data is Map<String, dynamic>) {
      return _parseList(
          data['items'], (j) => Subject.fromJson(j, fallbackType: 'movie'));
    }
    return const [];
  }

  @override
  Future<List<Subject>> fetchTrending() => fetchHot();

  // --- Browse / home (v0.2) -------------------------------------------------
  // Frodo collections are signed; Rexxar collections / recent / recommend
  // are unsigned. Both collection shapes carry subject_collection_items
  // + total; recent/recommend carry items + total.
  Future<BrowseResult> _frodoCollection(
      String name, int start, int count) async {
    final data = await _client.signedGet(
      '/api/v2/subject_collection/$name/items',
      {'start': start, 'count': count},
    );
    return BrowseResult(
      items: _parseList(
          data['subject_collection_items'], (j) => Subject.fromJson(j)),
      total: (data['total'] as num?)?.toInt() ?? 0,
    );
  }

  Future<BrowseResult> _rexxarCollection(
      String name, int start, int count) async {
    final data = await _rexxarGet(
      'subject_collection/$name/items',
      {'start': start, 'count': count, 'items_only': 1, 'for_mobile': 1},
    );
    if (data is! Map<String, dynamic>) return const BrowseResult();
    return BrowseResult(
      items: _parseList(
          data['subject_collection_items'], (j) => Subject.fromJson(j)),
      total: (data['total'] as num?)?.toInt() ?? 0,
    );
  }

  Future<BrowseResult> _rexxarRecent(String type, int start, int count) async {
    final data = await _rexxarGet(
      'subject/recent_hot/$type',
      {'start': start, 'limit': count},
    );
    if (data is! Map<String, dynamic>) return const BrowseResult();
    return BrowseResult(
      items: _parseList(
          data['items'], (j) => Subject.fromJson(j, fallbackType: type)),
      total: (data['total'] as num?)?.toInt() ?? 0,
    );
  }

  // Recommend endpoints mix subject items with chart/readlist cards;
  // only flat subject items (movie/tv/book/music with an id) are kept.
  Future<BrowseResult> _rexxarRecommend(
      String type, int start, int count) async {
    final data =
        await _rexxarGet('$type/recommend', {'start': start, 'count': count});
    if (data is! Map<String, dynamic>) return const BrowseResult();
    final raw = data['items'];
    if (raw is! List) return const BrowseResult();
    final items = raw
        .whereType<Map<String, dynamic>>()
        .where((j) {
          final t = j['type'] as String?;
          final layout = j['layout'] as String?;
          return (t == 'movie' || t == 'tv' || t == 'book' || t == 'music') &&
              layout != 'chart' &&
              layout != 'readlist' &&
              '${j['id'] ?? ''}'.isNotEmpty;
        })
        .map((j) => Subject.fromJson(j, fallbackType: type))
        .toList();
    return BrowseResult(
        items: items, total: (data['total'] as num?)?.toInt() ?? items.length);
  }

  /// Rexxar /movie/{name} (flat items + total, not
  /// subject_collection_items): used for 豆瓣热门 (hot_gaia, 309).
  /// The H5 movie_collections page whitelists only hot_gaia and
  /// movie_showing here; movie_showing additionally requires loc_id
  /// and is left on the Frodo route in fetchBrowse.
  Future<BrowseResult> _rexxarMovie(String name, int start, int count) async {
    final data =
        await _rexxarGet('movie/$name', {'start': start, 'count': count});
    if (data is! Map<String, dynamic>) return const BrowseResult();
    return BrowseResult(
      items: _parseList(data['items'], (j) => Subject.fromJson(j)),
      total: (data['total'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  Future<BrowseResult> fetchBrowse(String category, String filter,
      {int start = 0, int count = 20}) async {
    switch ('$category/$filter') {
      case 'movie/showing':
        return _frodoCollection('movie_showing', start, count);
      case 'movie/soon':
        return _frodoCollection('movie_soon', start, count);
      case 'movie/hot_gaia':
        return _rexxarMovie('hot_gaia', start, count);
      case 'show/hot':
        return _rexxarCollection('show_hot', start, count);
      case 'show/domestic':
        return _rexxarCollection('show_domestic', start, count);
      case 'show/foreign':
        return _rexxarCollection('show_foreign', start, count);
      case 'movie/recent':
        return _rexxarRecent('movie', start, count);
      case 'movie/top250':
        return _rexxarCollection('movie_top250', start, count);
      case 'movie/recommend':
        return _rexxarRecommend('movie', start, count);
      case 'tv/recent':
        return _rexxarRecent('tv', start, count);
      case 'tv/hot':
        return _rexxarCollection('tv_hot', start, count);
      case 'tv/recommend':
        return _rexxarRecommend('tv', start, count);
      case 'book/hot':
        return _frodoCollection('book_hot', start, count);
      case 'book/bestseller':
        return _rexxarCollection('book_bestseller', start, count);
      case 'book/top250':
        return _rexxarCollection('book_top250', start, count);
      case 'music/hot':
        return _frodoCollection('music_hot', start, count);
      default:
        return const BrowseResult();
    }
  }

  @override
  Future<List<HomeSection>> fetchHomeSections() async {
    // The app's own home feed is NOT guest-usable: Frodo
    // /elendil/recommend_feed returns 200 with 0 items and toast 暂无更新
    // for a guest signature, and /elendil/home_timeline needs login
    // (403 code 103). So the guest home is assembled from the verified
    // guest-usable recommendation sources below; one failing source
    // only drops its own section, never the whole home page.
    Future<HomeSection?> section(
        String title, String category, String filter, int count) async {
      try {
        final result =
            await fetchBrowse(category, filter, start: 0, count: count);
        if (result.items.isEmpty) return null;
        return HomeSection(
            title: title,
            items: result.items,
            category: category,
            filter: filter);
      } catch (_) {
        return null;
      }
    }

    final sections = await Future.wait([
      section('电影推荐', 'movie', 'recommend', 10),
      section('近期热门电影', 'movie', 'recent', 10),
      section('热门剧集', 'tv', 'recent', 10),
      section('热门图书', 'book', 'hot', 10),
      section('热门音乐', 'music', 'hot', 10),
    ]);
    return sections.whereType<HomeSection>().toList();
  }

  /// Tolerant sub-calls for fetchSubject. The detail call itself
  /// stays strict (a dead detail is a real error), but every other
  /// section degrades to empty on failure: music and book have no
  /// photos or celebrities endpoint at all (both 404 traversal_error,
  /// probed 2026-10-31), and the old Future.wait over all 7 calls
  /// made those two detail pages fail outright. A missing section
  /// now shows its empty state instead of killing the whole page.
  Future<Map<String, dynamic>> _safeGet(String path,
      [Map<String, dynamic>? params]) async {
    try {
      return await _client.signedGet(path, params);
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  Future<List<dynamic>> _safeGetList(String path) async {
    try {
      return await _client.signedGetList(path);
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<SubjectDetail> fetchSubject(String type, String id) async {
    final detail = await _client.signedGet('/api/v2/$type/$id');
    final results = await Future.wait([
      _safeGet('/api/v2/$type/$id/interests',
          {'status': 'done', 'start': 0, 'count': 10}),
      _safeGet('/api/v2/$type/$id/reviews', {'start': 0, 'count': 10}),
      _safeGet('/api/v2/$type/$id/photos', {'start': 0, 'count': 10}),
      _safeGetList('/api/v2/$type/$id/recommendations'),
      _safeGet('/api/v2/$type/$id/related_doulists', {'start': 0, 'count': 10}),
      // Celebrities do NOT page: start is ignored (start=10 returns
      // the same first actors) and count caps the response at 1
      // director + 13 actors (verified 2026-10-31 for movie 1292052:
      // total says 68, but count=100 and count=200 return the same
      // 14 people). So fetchSubject takes the largest useful page
      // once, and the celebrity list has no load-more: what the
      // endpoint returns IS the full available cast list.
      _safeGet('/api/v2/$type/$id/celebrities', {'start': 0, 'count': 100}),
    ]);
    final interests = results[0] as Map<String, dynamic>;
    final reviews = results[1] as Map<String, dynamic>;
    final photos = results[2] as Map<String, dynamic>;
    final recommendations = results[3] as List<dynamic>;
    final doulists = results[4] as Map<String, dynamic>;
    final celebrities = results[5] as Map<String, dynamic>;
    String nameOf(dynamic person) {
      if (person is Map) return (person['name'] as String?) ?? '';
      return '$person';
    }

    return SubjectDetail(
      subject: Subject.fromJson(detail, fallbackType: type),
      // Frodo movie detail carries 'intro', not 'summary' (probe 2026-10-31).
      summary:
          (detail['summary'] as String?) ?? (detail['intro'] as String?) ?? '',
      trailers: _parseList(detail['trailers'], Trailer.fromJson),
      directors: ((detail['directors'] as List?) ?? []).map(nameOf).toList(),
      actors: ((detail['actors'] as List?) ?? []).map(nameOf).toList(),
      // Book: detail['author'] is a list of strings. Music:
      // detail['singer'] is a list of {name}. Movie/tv have neither,
      // so authors stays empty there and directors/actors are used.
      authors: [
        ...((detail['author'] as List?) ?? []).map((e) => '$e'),
        ...((detail['singer'] as List?) ?? []).map(nameOf),
      ],
      episodesCount: (detail['episodes_count'] as num?)?.toInt() ?? 0,
      episodesInfo: detail['episodes_info'] is String
          ? detail['episodes_info'] as String
          : '',
      commentsTotal: (interests['total'] as num?)?.toInt() ?? 0,
      reviewsTotal: (reviews['total'] as num?)?.toInt() ?? 0,
      photosTotal: (photos['total'] as num?)?.toInt() ?? 0,
      genres: ((detail['genres'] as List?) ?? []).map((e) => '$e').toList(),
      comments: _parseList(interests['interests'], ShortComment.fromJson),
      reviews: _parseList(reviews['reviews'], Review.fromJson),
      photos: _parseList(photos['photos'], Photo.fromJson),
      recommendations: recommendations
          .whereType<Map<String, dynamic>>()
          .map((j) => Subject.fromJson(j))
          .toList(),
      doulists: _parseList(doulists['doulists'], (j) => Subject.fromJson(j)),
      celebrities: _parseList(
        [
          ...(celebrities['directors'] as List? ?? []),
          ...(celebrities['actors'] as List? ?? [])
        ],
        Celebrity.fromJson,
      ),
      songs: _parseList(detail['songs'], Song.fromJson),
      publisher:
          detail['publisher'] is String ? detail['publisher'] as String? : null,
      pubdate:
          detail['pubdate'] is String ? detail['pubdate'] as String? : null,
      media: ((detail['media'] as List?) ?? []).map((e) => '$e').toList(),
    );
  }

  /// Card-shaped search item -> Subject. Shared by /search/subjects,
  /// /search/suggestion cards and /search/hots subjects (the latter
  /// are already flat, so the target branch is skipped for them).
  static Subject _subjectFromSearchItem(Map<String, dynamic> item) {
    final target = item['target'];
    final base = target is Map<String, dynamic>
        ? Map<String, dynamic>.from(target)
        : Map<String, dynamic>.from(item);
    base['id'] = item['target_id'] ?? base['id'] ?? '';
    final targetType = item['target_type'] as String?;
    if (targetType != null) base['item_type'] = targetType;
    return Subject.fromJson(base, fallbackType: targetType ?? 'movie');
  }

  static List<Subject> _subjectsFromItems(dynamic raw) {
    if (raw is! List) return const [];
    return raw
        .whereType<Map<String, dynamic>>()
        .map(_subjectFromSearchItem)
        .where((subject) => subject.id.isNotEmpty)
        .toList();
  }

  static int _asInt(dynamic value) => int.tryParse('$value') ?? 0;

  @override
  Future<List<Subject>> fetchSuggest(String query) async {
    final result = await fetchSearchSuggestion(query);
    return result.subjects;
  }

  @override
  Future<List<Subject>> fetchSearch(String query) async {
    final result = await fetchSearchSubjects(query);
    return result.items;
  }

  @override
  Future<SearchSubjectsResult> fetchSearchSubjects(
    String query, {
    String? type,
    int start = 0,
    int count = 20,
  }) async {
    // Verified 2026-10-31 from official com.douban.frodo 7.136.0 APK +
    // signed guest probe (see DOUBAN_GUEST_API.md §2.6/2.7):
    // /search/subjects is the guest-usable subject search (200 for 肖申克,
    // first item 1292052). Do NOT use /search here: it returns 403
    // code 103 need_login for guests.
    final data = await _client.signedGet(
      '/api/v2/search/subjects',
      {
        'q': query,
        if (type != null) 'type': type,
        'start': start,
        'count': count,
      },
    );
    return parseSearchSubjects(data);
  }

  /// Parse a /search/subjects response. Two shapes exist: the
  /// documented 2026-10-31 shape (subjects: {items, total}) and the
  /// shape the endpoint actually returns now (top-level items,
  /// total and types; the subjects key is absent, with or without
  /// a type filter — verified live 2026-10-31). Reading only the
  /// old shape made every subject search return empty.
  static SearchSubjectsResult parseSearchSubjects(Map<String, dynamic> data) {
    final subjects = data['subjects'];
    if (subjects is Map<String, dynamic>) {
      return SearchSubjectsResult(
        types: _parseList(data['types'], SearchTypeCount.fromJson),
        items: _subjectsFromItems(subjects['items']),
        total: _asInt(subjects['total']),
      );
    }
    return SearchSubjectsResult(
      types: _parseList(data['types'], SearchTypeCount.fromJson),
      items: _subjectsFromItems(data['items']),
      total: _asInt(data['total']),
    );
  }

  @override
  Future<SuggestionResult> fetchSearchSuggestion(String query) async {
    // Frodo /search/suggestion (guest 200, 2026-10-31): cards[0] is the
    // top subject, words are plain suggestion strings. This replaces
    // the old Web j/subject_suggest, which had become unstable (empty
    // results / 403 code 008) in the 2026-10-31 recheck.
    final data =
        await _client.signedGet('/api/v2/search/suggestion', {'q': query});
    final words = (data['words'] as List?) ?? const [];
    return SuggestionResult(
      words: words.map((w) => '$w').toList(),
      subjects: _subjectsFromItems(data['cards']),
    );
  }

  /// Parses the Rexxar /chart/hot_search_board response (a bare list
  /// of 15 {name, score, trend_flag, uri}) into board items. Lenient:
  /// a missing or misshaped list yields an empty list, never a throw.
  /// Fixture: test/fixtures/hot_search_board.json (real response,
  /// 2026-11-21).
  static List<HotSearchBoardItem> parseHotSearchBoard(dynamic data) {
    if (data is! List) return const [];
    return data
        .whereType<Map<String, dynamic>>()
        .map(HotSearchBoardItem.fromJson)
        .where((item) => item.name.isNotEmpty)
        .toList();
  }

  @override
  Future<List<HotSearchBoardItem>> fetchHotSearchBoard() async {
    // Rexxar /chart/hot_search_board (unsigned, guest 200,
    // 2026-11-21). 5-minute cache: a hot list is slow-changing, and
    // the search page reads it on every empty state.
    final data = await _rexxarGet(
      'chart/hot_search_board',
      {},
      referer: _mReferer,
      cacheTtl: const Duration(minutes: 5),
    );
    return parseHotSearchBoard(data);
  }

  /// Parses the Rexxar /{movie|tv}/landing response ({tags:
  /// [{name, items}]}) into landing groups. Lenient: a missing or
  /// misshaped list yields an empty list, never a throw. Fixtures:
  /// test/fixtures/movie_landing.json and tv_landing.json (real
  /// responses, 2026-11-21).
  static List<LandingGroup> parseLanding(dynamic data) {
    if (data is! Map<String, dynamic>) return const [];
    final tags = data['tags'];
    if (tags is! List) return const [];
    return tags
        .whereType<Map<String, dynamic>>()
        .map(LandingGroup.fromJson)
        .where((group) => group.name.isNotEmpty && group.items.isNotEmpty)
        .toList();
  }

  @override
  Future<List<LandingGroup>> fetchLanding(String type) async {
    // Rexxar /{movie|tv}/landing (unsigned, guest 200, 2026-11-21).
    // 5-minute cache: the landing is slow-changing, and the browse
    // page reads it on every 找片 tap.
    final data = await _rexxarGet(
      '$type/landing',
      {},
      referer: _mReferer,
      cacheTtl: const Duration(minutes: 5),
    );
    return parseLanding(data);
  }

  /// Parses the Rexxar /movie/movie_showing response ({start, count,
  /// total, items}) into a page of subjects. Lenient: a missing or
  /// misshaped response yields an empty page, never a throw. Fixture:
  /// test/fixtures/movie_showing.json (real response, loc_id 108288,
  /// 2026-11-21).
  static BrowseResult parseMovieShowing(dynamic data) {
    if (data is! Map<String, dynamic>) return const BrowseResult();
    return BrowseResult(
      items: _parseList(data['items'], (j) => Subject.fromJson(j)),
      total: (data['total'] as num?)?.toInt() ?? 0,
    );
  }

  /// Parses the Frodo /{type}/{id}/rating response. Lenient: a
  /// missing or misshaped response yields empty stats, never a
  /// throw. Fixture: rating_stats_1292052.json (real response,
  /// 2026-11-21; stats sums to 1.0).
  static RatingStats parseRatingStats(dynamic data) {
    if (data is! Map<String, dynamic>) return const RatingStats();
    return RatingStats.fromJson(data);
  }

  /// Parses the Frodo /{type}/{id}/awards response ({start, count,
  /// total, awards}). Lenient: a missing or misshaped response
  /// yields an empty result, never a throw. Fixture:
  /// awards_1291546.json (real response, total 15, 2026-11-21).
  static AwardsResult parseAwards(dynamic data) {
    if (data is! Map<String, dynamic>) return const AwardsResult();
    return AwardsResult(
      awards: _parseList(data['awards'], Award.fromJson),
      total: (data['total'] as num?)?.toInt() ?? 0,
    );
  }

  /// Parses the Frodo /celebrity/{id}/photos response ({start,
  /// count, total, uri, photos}). Lenient: a missing or misshaped
  /// response yields an empty result, never a throw. Fixture:
  /// celebrity_photos_1054521.json (real response, total 120,
  /// 2026-11-21).
  static CelebrityPhotosResult parseCelebrityPhotos(dynamic data) {
    if (data is! Map<String, dynamic>) return const CelebrityPhotosResult();
    return CelebrityPhotosResult(
      photos: _parseList(data['photos'], CelebrityPhoto.fromJson),
      total: (data['total'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  Future<RatingStats> fetchRatingStats(String type, String id) async {
    final data = await _client.signedGet('/api/v2/$type/$id/rating', {});
    return parseRatingStats(data);
  }

  @override
  Future<AwardsResult> fetchAwards(String type, String id,
      {int start = 0, int count = 20}) async {
    final data = await _client.signedGet(
        '/api/v2/$type/$id/awards', {'start': start, 'count': count});
    return parseAwards(data);
  }

  @override
  Future<CelebrityPhotosResult> fetchCelebrityPhotos(String id,
      {int start = 0, int count = 20}) async {
    final data = await _client.signedGet(
        '/api/v2/celebrity/$id/photos', {'start': start, 'count': count});
    return parseCelebrityPhotos(data);
  }

  @override
  Future<BrowseResult> fetchMovieShowing({
    String? sort,
    bool playable = false,
    String? scoreRange,
    required int locId,
    int start = 0,
    int count = 20,
  }) async {
    // Rexxar /movie/movie_showing (unsigned, guest 200, 2026-11-21).
    // loc_id is required by the server. The movie referer matches
    // the probe; playable is only honoured as the string 'true'.
    final params = <String, dynamic>{
      'loc_id': locId,
      'start': start,
      'count': count
    };
    if (sort != null) params['sort'] = sort;
    if (playable) params['playable'] = 'true';
    if (scoreRange != null) params['score_range'] = scoreRange;
    final data = await _rexxarGet('movie/movie_showing', params);
    return parseMovieShowing(data);
  }

  @override
  Future<List<Subject>> fetchSearchHots() async {
    // Frodo /search/hots (guest 200, 2026-10-31): subjects[10] are
    // flat subject objects, not card-wrapped.
    final data = await _client.signedGet('/api/v2/search/hots');
    final raw = data['subjects'];
    if (raw is! List) return const [];
    return raw
        .whereType<Map<String, dynamic>>()
        .map((j) => Subject.fromJson(j))
        .where((subject) => subject.id.isNotEmpty)
        .toList();
  }

  @override
  Future<SearchContentResult> fetchSearchContent(
    String query, {
    int start = 0,
    int count = 20,
  }) async {
    // Frodo /search/content_tab (guest 200, 2026-10-31):
    // contents: {items: [{layout, target: {title|name, card_subtitle, id}}]}.
    final data = await _client.signedGet(
      '/api/v2/search/content_tab',
      {'q': query, 'start': start, 'count': count},
    );
    return parseSearchContent(data);
  }

  static SearchContentResult parseSearchContent(Map<String, dynamic> data) {
    final contents = data['contents'];
    if (contents is! Map<String, dynamic>) return const SearchContentResult();
    final items = contents['items'];
    if (items is! List) return const SearchContentResult();
    final parsedItems = items
        .whereType<Map<String, dynamic>>()
        .map((item) {
          final target = item['target'];
          final t = target is Map<String, dynamic> ? target : item;
          final targetId = item['target_id'] ?? t['id'] ?? '';
          return SearchContentItem(
            id: '$targetId',
            title: (t['title'] as String?) ?? (t['name'] as String?) ?? '',
            subtitle: (t['card_subtitle'] as String?) ?? '',
            targetType: (item['target_type'] as String?) ??
                (t['target_type'] as String?) ??
                '',
          );
        })
        .where((item) => item.title.isNotEmpty)
        .toList();
    return SearchContentResult(
      items: parsedItems,
      total: _asInt(contents['total'] ?? data['total']),
    );
  }

  @override
  Future<SearchGroupResult> fetchSearchGroups(
    String query, {
    int start = 0,
    int count = 20,
  }) async {
    // Frodo /search/group_tab (guest 200, 2026-10-31):
    // groups: {items: [{target: {id, name, avatar, member_count, desc_abstract}}]},
    // topics: {items: [{target: {abstract, card_subtitle}}]}.
    final data = await _client.signedGet(
      '/api/v2/search/group_tab',
      {'q': query, 'start': start, 'count': count},
    );
    return parseSearchGroups(data);
  }

  static SearchGroupResult parseSearchGroups(Map<String, dynamic> data) {
    final groupsRaw = data['groups'];
    final topicsRaw = data['topics'];
    final groups = <SearchGroup>[];
    if (groupsRaw is Map<String, dynamic> && groupsRaw['items'] is List) {
      for (final item
          in (groupsRaw['items'] as List).whereType<Map<String, dynamic>>()) {
        final target = item['target'];
        final t = target is Map<String, dynamic> ? target : item;
        final id = '${item['target_id'] ?? t['id'] ?? ''}';
        if (id.isEmpty) continue;
        groups.add(SearchGroup.fromJson({...t, 'id': id}));
      }
    }
    final topics = <SearchContentItem>[];
    if (topicsRaw is Map<String, dynamic> && topicsRaw['items'] is List) {
      for (final item
          in (topicsRaw['items'] as List).whereType<Map<String, dynamic>>()) {
        final target = item['target'];
        final t = target is Map<String, dynamic> ? target : item;
        final title = (t['abstract'] as String?) ?? '';
        if (title.isEmpty) continue;
        topics.add(SearchContentItem(
          id: '${item['target_id'] ?? t['id'] ?? ''}',
          title: title,
          subtitle: (t['card_subtitle'] as String?) ?? '',
          targetType: (item['target_type'] as String?) ??
              (t['target_type'] as String?) ??
              'topic',
        ));
      }
    }
    return SearchGroupResult(
      groups: groups,
      topics: topics,
      groupsTotal:
          groupsRaw is Map<String, dynamic> ? _asInt(groupsRaw['total']) : 0,
      topicsTotal:
          topicsRaw is Map<String, dynamic> ? _asInt(topicsRaw['total']) : 0,
    );
  }

  @override
  Future<SearchUserResult> fetchSearchUsers(
    String query, {
    int start = 0,
    int count = 20,
  }) async {
    // Frodo /search/user (guest 200, total 648 for 肖申克, 2026-10-31):
    // items: [{layout: user, target_id, target: {avatar, abstract, name|display_name|uid}}].
    final data = await _client.signedGet(
      '/api/v2/search/user',
      {'q': query, 'start': start, 'count': count},
    );
    return parseSearchUsers(data);
  }

  static SearchUserResult parseSearchUsers(Map<String, dynamic> data) {
    final items = data['items'];
    if (items is! List) return const SearchUserResult();
    final users = <SearchUser>[];
    for (final item in items.whereType<Map<String, dynamic>>()) {
      final target = item['target'];
      final t = target is Map<String, dynamic> ? target : item;
      final id = '${item['target_id'] ?? t['id'] ?? ''}';
      if (id.isEmpty) continue;
      users.add(SearchUser(
        id: id,
        name: (t['name'] as String?) ??
            (t['display_name'] as String?) ??
            (t['uid'] as String?) ??
            '',
        avatar: t['avatar'] as String?,
        abstractText: (t['abstract'] as String?) ?? '',
      ));
    }
    return SearchUserResult(users: users, total: _asInt(data['total']));
  }

  @override
  Future<UserProfile> fetchUser(String id) async {
    final data = await _client.signedGet('/api/v2/user/$id');
    return UserProfile.fromJson(data);
  }

  @override
  Future<InterestListResult> fetchInterests(
    String userId,
    String type,
    String status, {
    int start = 0,
    int count = 50,
  }) async {
    final data = await _client.signedGet(
      '/api/v2/user/$userId/interests',
      {'type': type, 'status': status, 'start': start, 'count': count},
    );
    final items = _parseList(data['interests'], Interest.fromJson);
    // The response carries a `total` (verified 2026-10-30: user
    // 2870956 book-done total 1). If it is ever absent, fall back to
    // the page size so the list stops instead of paging forever.
    return InterestListResult(
      items: items,
      total: (data['total'] as num?)?.toInt() ?? items.length,
    );
  }

  /// Parses the Rexxar /group/explore response's top_groups module
  /// (本周热门趋势榜Top20) into group summaries. Lenient: a missing or
  /// misshaped module yields an empty list, never a throw. Fixture:
  /// test/fixtures/group_explore.json (real response, 2026-11-21).
  static List<SearchGroup> parseHotGroups(Map<String, dynamic> data) {
    final feed = data['feed'];
    if (feed is! List) return const [];
    for (final module in feed.whereType<Map<String, dynamic>>()) {
      if (module['type'] != 'top_groups') continue;
      return _parseList(module['groups'], SearchGroup.fromJson)
          .where((group) => group.id.isNotEmpty && group.name.isNotEmpty)
          .toList();
    }
    return const [];
  }

  @override
  Future<List<SearchGroup>> fetchHotGroups() async {
    // Rexxar /group/explore (unsigned, guest 200, 2026-10-31):
    // {"feed": [...]} with a top_groups module (本周热门趋势榜Top20,
    // 20 full group objects). This is the web-API equivalent of web
    // /group/explore/hot_groups, verified by matching first entry +
    // member count across both sources. The other modules
    // (category_tags, groups_sets, groups/更多小组） are parsed by
    // fetchGroupExplore from the same response; the 5-minute cache
    // keeps both callers on one request. Referer matches the probe
    // (m.douban.com), not the movie referer used by the subject
    // Rexxar calls.
    final data = await _rexxarGet(
      'group/explore',
      {'start': 0, 'count': 20},
      referer: _mReferer,
      cacheTtl: const Duration(minutes: 5),
    );
    if (data is! Map<String, dynamic>) return const [];
    return parseHotGroups(data);
  }

  /// Parses one groups module (the "更多小组" list) into its entries
  /// plus the API's total. Entries without a usable group are
  /// dropped. Fixture: test/fixtures/group_explore.json (real
  /// response, 2026-11-21).
  static RecommendedGroupsResult _parseGroupsModule(
      Map<String, dynamic> module) {
    final groups = _parseList(module['groups'], RecommendedGroup.fromJson)
        .where(
            (entry) => entry.group.id.isNotEmpty && entry.group.name.isNotEmpty)
        .toList();
    return RecommendedGroupsResult(
      groups: groups,
      total: (module['total'] as num?)?.toInt() ?? groups.length,
    );
  }

  /// Parses the whole Rexxar /group/explore response into its four
  /// modules. Lenient: a missing or misshaped feed yields an empty
  /// GroupExplore, never a throw. Fixture:
  /// test/fixtures/group_explore.json (real response, 2026-11-21).
  static GroupExplore parseGroupExplore(Map<String, dynamic> data) {
    final feed = data['feed'];
    if (feed is! List) return const GroupExplore();
    var hot = const <SearchGroup>[];
    var tags = const <GroupCategoryTag>[];
    var sets = const <GroupsSet>[];
    var recommended = const <RecommendedGroup>[];
    var total = 0;
    for (final module in feed.whereType<Map<String, dynamic>>()) {
      switch (module['type']) {
        case 'top_groups':
          hot = _parseList(module['groups'], SearchGroup.fromJson)
              .where((group) => group.id.isNotEmpty && group.name.isNotEmpty)
              .toList();
        case 'category_tags':
          tags = _parseList(module['category_tags'], GroupCategoryTag.fromJson)
              .where((tag) => tag.name.isNotEmpty)
              .toList();
        case 'groups_sets':
          sets = _parseList(module['groups_sets'], GroupsSet.fromJson)
              .where((set) => set.title.isNotEmpty)
              .toList();
        case 'groups':
          final result = _parseGroupsModule(module);
          recommended = result.groups;
          total = result.total;
      }
    }
    return GroupExplore(
      hotGroups: hot,
      categoryTags: tags,
      groupsSets: sets,
      recommendedGroups: recommended,
      recommendedTotal: total,
    );
  }

  /// Parses just the groups module of a /group/explore response into
  /// one page of the "更多小组" list. Lenient: a missing module yields
  /// an empty page, never a throw.
  static RecommendedGroupsResult parseRecommendedGroups(
      Map<String, dynamic> data) {
    final feed = data['feed'];
    if (feed is! List) {
      return const RecommendedGroupsResult(groups: [], total: 0);
    }
    for (final module in feed.whereType<Map<String, dynamic>>()) {
      if (module['type'] == 'groups') return _parseGroupsModule(module);
    }
    return const RecommendedGroupsResult(groups: [], total: 0);
  }

  @override
  Future<GroupExplore> fetchGroupExplore() async {
    // Rexxar /group/explore (unsigned, guest 200, 2026-11-21), the
    // same request fetchHotGroups makes; the 5-minute cache keeps
    // both on one response. One response is one snapshot: the
    // category order rotates and the sets change between requests.
    final data = await _rexxarGet(
      'group/explore',
      {'start': 0, 'count': 20},
      referer: _mReferer,
      cacheTtl: const Duration(minutes: 5),
    );
    if (data is! Map<String, dynamic>) return const GroupExplore();
    return parseGroupExplore(data);
  }

  @override
  Future<RecommendedGroupsResult> fetchRecommendedGroups(
      {int start = 0, int count = 20}) async {
    // The groups module of the same /group/explore request, paged by
    // start/count. Pages overlap (5 of 20 shared between page 1 and
    // page 2 in the 2026-11-21 probe), so the UI dedupes by group id.
    final data = await _rexxarGet(
      'group/explore',
      {'start': start, 'count': count},
      referer: _mReferer,
      cacheTtl: const Duration(minutes: 5),
    );
    if (data is! Map<String, dynamic>) {
      return const RecommendedGroupsResult(groups: [], total: 0);
    }
    return parseRecommendedGroups(data);
  }

  /// Parses the Rexxar /tag/{tagId}/subject_collection_boards
  /// response into boards with their preview subjects. Lenient: a
  /// missing or misshaped list yields an empty list, never a throw.
  /// Fixture: test/fixtures/rank_boards_tag49.json (real response,
  /// 2026-11-21).
  static List<RankBoard> parseRankBoards(Map<String, dynamic> data) {
    final boards = data['subject_collection_boards'];
    if (boards is! List) return const [];
    return boards
        .whereType<Map<String, dynamic>>()
        .map((b) {
          final sc = b['subject_collection'];
          if (sc is! Map<String, dynamic>) return null;
          final board = RankBoard.fromJson(sc);
          if (board.id.isEmpty || board.name.isEmpty) return null;
          return RankBoard(
            id: board.id,
            name: board.name,
            description: board.description,
            subjectCount: board.subjectCount,
            showRank: board.showRank,
            previewSubjects:
                _parseList(b['subjects'], (j) => Subject.fromJson(j)),
          );
        })
        .whereType<RankBoard>()
        .toList();
  }

  @override
  Future<List<RankBoard>> fetchRankBoards(String tagId) async {
    // Rexxar /tag/{tagId}/subject_collection_boards (unsigned,
    // guest 200, 2026-10-31). Referer matches the probe
    // (m.douban.com), as in fetchHotGroups. Tag ids are numeric:
    // 49 = 影视, 2 = 音乐, 3 = 图书, 42 = 游戏; a tag NAME here 404s.
    final data = await _rexxarGet(
      'tag/$tagId/subject_collection_boards',
      {'start': 0, 'count': 50},
      referer: _mReferer,
    );
    if (data is! Map<String, dynamic>) return const [];
    return parseRankBoards(data);
  }

  @override
  Future<BrowseResult> fetchBoardItems(String boardId,
      {int start = 0, int count = 20}) async {
    // Rexxar /subject_collection/{boardId}/items (unsigned, guest
    // 200, 2026-10-31), called exactly as probed: start/count only,
    // no items_only/for_mobile extras. Items carry rank/rank_value,
    // parsed into Subject.rank.
    final data = await _rexxarGet(
      'subject_collection/$boardId/items',
      {'start': start, 'count': count},
      referer: _mReferer,
    );
    if (data is! Map<String, dynamic>) return const BrowseResult();
    return BrowseResult(
      items: _parseList(
          data['subject_collection_items'], (j) => Subject.fromJson(j)),
      total: (data['total'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  Future<TagSearchResult> fetchTagSearch(
    String endpoint, {
    String q = '',
    String sort = 'U',
    bool playable = false,
    int start = 0,
    int count = 20,
  }) async {
    // Rexxar /{movie|tv}/tag (unsigned, guest 200, 2026-10-31).
    // Referer matches the probe (m.douban.com). playable is only
    // honoured as the string 'true'; playable=1 leaves the total
    // unchanged, so it is omitted entirely when off.
    final params = <String, dynamic>{
      'q': q,
      'sort': sort,
      'start': start,
      'count': count
    };
    if (playable) params['playable'] = 'true';
    final data = await _rexxarGet('$endpoint/tag', params, referer: _mReferer);
    if (data is! Map<String, dynamic>) return const TagSearchResult();
    return TagSearchResult(
      items: _parseList(
        data['data'],
        (j) => Subject.fromJson(j,
            fallbackType: endpoint == 'tv' ? 'tv' : 'movie'),
      ),
      total: (data['total'] as num?)?.toInt() ?? 0,
      groups: _parseList(data['tags'], TagGroup.fromJson),
      sorts: _parseList(data['sorts'], TagSort.fromJson),
    );
  }

  @override
  Future<PhotoListResult> fetchSubjectPhotos(String type, String id,
      {int start = 0, int count = 20}) async {
    final data = await _client.signedGet(
      '/api/v2/$type/$id/photos',
      {'start': start, 'count': count},
    );
    return PhotoListResult(
      items: _parseList(data['photos'], Photo.fromJson),
      total: (data['total'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  Future<FeedResult> fetchRecommendFeed({int start = 0, int count = 20}) async {
    final data = await _client.signedGet(
      '/api/v2/elendil/recommend_feed',
      {'for_mobile': 1, 'start': start, 'count': count},
    );
    final items = _parseList(data['items'], FeedItem.fromJson);
    return FeedResult(items: items, hasMore: items.length >= count);
  }

  @override
  Future<FeedResult> fetchHomeTimeline({int start = 0, int count = 5}) async {
    final params = <String, dynamic>{'for_mobile': 1, 'count': count};
    if (start > 0) params['start'] = start;
    final data = await _client.signedGetAuthenticated(
      '/api/v2/elendil/home_timeline',
      params,
    );
    final items = _parseList(data['items'], FeedItem.fromJson);
    final rawHasMore = data['has_more'] ?? data['has_next'] ?? data['hasMore'];
    final explicitHasMore = rawHasMore == true ||
        rawHasMore == 1 ||
        '$rawHasMore'.toLowerCase() == 'true' ||
        '$rawHasMore' == '1';
    final total = int.tryParse('${data['total'] ?? ''}');
    final hasMore = rawHasMore != null
        ? explicitHasMore
        : total != null && start + items.length < total;
    return FeedResult(items: items, hasMore: hasMore);
  }

  @override
  Future<List<GroupTopic>> fetchGroupTopics(String groupId) async {
    final result =
        await fetchGroupTopicsPaged(groupId, 'new', start: 0, count: 20);
    return result.items;
  }

  @override
  Future<TopicListResult> fetchGroupTopicsPaged(String groupId, String sort,
      {int start = 0, int count = 20}) async {
    final data = await _client.signedGet(
      '/api/v2/group/$groupId/topics',
      {'sortby': sort, 'start': start, 'count': count},
    );
    return TopicListResult(
      items: _parseList(data['topics'], GroupTopic.fromJson),
      total: (data['total'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  Future<SearchGroup> fetchGroupDetail(String groupId) async {
    final data = await _client.signedGet('/api/v2/group/$groupId');
    return SearchGroup.fromJson(data);
  }

  @override
  Future<TopicCommentsResult> fetchTopicComments(String topicId,
      {int start = 0, int count = 20}) async {
    final data = await _client.signedGet(
      '/api/v2/group/topic/$topicId/comments',
      {'start': start, 'count': count},
    );
    return TopicCommentsResult(
      comments: _parseList(data['comments'], TopicComment.fromJson),
      total: (data['total'] as num?)?.toInt() ?? 0,
      popularComments:
          _parseList(data['popular_comments'], TopicComment.fromJson),
    );
  }

  @override
  Future<TopicDetail> fetchTopic(String topicId) async {
    final results = await Future.wait([
      _client.signedGet('/api/v2/group/topic/$topicId'),
      fetchTopicComments(topicId, start: 0, count: 20),
    ]);
    final detail = results[0] as Map<String, dynamic>;
    final commentsPage = results[1] as TopicCommentsResult;
    final group = detail['group'] is Map<String, dynamic>
        ? detail['group'] as Map<String, dynamic>
        : null;
    final rawContent = (detail['content'] as String?) ?? '';
    // Pictures: the structured photos array first; the <img> URLs
    // embedded in the HTML content are the same images (verified
    // 2026-10-31) and serve as fallback when the array is empty.
    var photos = _parseList(detail['photos'], (j) => Photo.fromJson(j));
    if (photos.isEmpty) {
      photos = htmlImageUrls(rawContent)
          .map((src) => Photo(id: '', url: src))
          .toList();
    }
    String? videoUrl;
    String? videoCoverUrl;
    String? videoDuration;
    final videoInfo = detail['video_info'];
    if (videoInfo is Map<String, dynamic>) {
      videoUrl = videoInfo['video_url'] as String? ??
          videoInfo['play_url'] as String? ??
          videoInfo['url'] as String?;
      videoCoverUrl =
          videoInfo['cover_url'] as String? ?? videoInfo['cover'] as String?;
      final duration = videoInfo['video_duration'] ?? videoInfo['duration'];
      videoDuration = duration == null ? null : '$duration';
    } else if (videoInfo is String && videoInfo.isNotEmpty) {
      videoUrl = videoInfo;
    }
    return TopicDetail(
      topic: GroupTopic.fromJson(detail),
      // Topic content arrives as HTML; shown raw it leaks literal
      // tags into the detail page (reported 2026-10-31). The raw
      // HTML is kept for the block parser (paragraphs and images
      // in original order); `content` is the plain-text fallback.
      content: htmlToPlainText(rawContent),
      contentHtml: rawContent,
      comments: commentsPage.comments,
      commentsTotal: commentsPage.total,
      popularComments: commentsPage.popularComments,
      sharingUrl: (detail['sharing_url'] as String?) ?? '',
      ipLocation: detail['ip_location'] as String?,
      groupId: '${group?['id'] ?? ''}',
      groupName: (group?['name'] as String?) ?? '',
      photos: photos,
      videoUrl: videoUrl,
      videoCoverUrl: videoCoverUrl,
      videoDuration: videoDuration,
    );
  }

  @override
  Future<CommentListResult> fetchSubjectComments(String type, String id,
      {int start = 0, int count = 20}) async {
    final data = await _client.signedGet(
      '/api/v2/$type/$id/interests',
      {'status': 'done', 'start': start, 'count': count},
    );
    return CommentListResult(
      items: _parseList(data['interests'], ShortComment.fromJson),
      total: (data['total'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  Future<ReviewListResult> fetchSubjectReviews(String type, String id,
      {int start = 0, int count = 20}) async {
    final data = await _client.signedGet(
      '/api/v2/$type/$id/reviews',
      {'start': start, 'count': count},
    );
    return ReviewListResult(
      items: _parseList(data['reviews'], Review.fromJson),
      total: (data['total'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  Future<ReviewDetail> fetchReview(String reviewId) async {
    final data = await _client.signedGet('/api/v2/review/$reviewId');
    return ReviewDetail.fromJson(data);
  }

  @override
  Future<CelebrityDetail> fetchCelebrity(String id) async {
    final results = await Future.wait([
      _client.signedGet('/api/v2/celebrity/$id'),
      fetchCelebrityWorks(id, start: 0, count: 20),
    ]);
    final detail = results[0] as Map<String, dynamic>;
    final works = results[1] as CelebrityWorksResult;
    return CelebrityDetail(
      celebrity: Celebrity.fromDetailJson(detail),
      works: works.works,
      worksTotal: works.total,
    );
  }

  @override
  Future<CelebrityWorksResult> fetchCelebrityWorks(String id,
      {int start = 0, int count = 20}) async {
    final data = await _client.signedGet(
        '/api/v2/celebrity/$id/works', {'start': start, 'count': count});
    return CelebrityWorksResult(
      // Pages overlap by one entry (probed 2026-11-21: start=0 and
      // start=20 share one work), so callers dedupe by subject id.
      works: _parseList(data['works'], CelebrityWork.fromJson),
      total: (data['total'] as num?)?.toInt() ?? 0,
    );
  }
}

/// One cached Rexxar response with the time it was fetched, for the
/// helper's short in-memory cache.
class _CachedRexxar {
  const _CachedRexxar(this.data, this.fetchedAt);

  final dynamic data;
  final DateTime fetchedAt;
}
