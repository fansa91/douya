import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:douya/data/fake_repository.dart';
import 'package:douya/data/local_lists.dart';
import 'package:douya/data/repository.dart';
import 'package:douya/main.dart';
import 'package:douya/models/models.dart';
import 'package:douya/ui/adaptive_scaffold.dart';
import 'package:douya/ui/breakpoints.dart';
import 'package:douya/ui/browse_page.dart';
import 'package:douya/ui/celebrity_page.dart';
import 'package:douya/ui/faceted_view.dart';
import 'package:douya/ui/group_page.dart';
import 'package:douya/ui/group_topics_view.dart';
import 'package:douya/ui/home_page.dart';
import 'package:douya/ui/image_preview_page.dart';
import 'package:douya/ui/landing_page.dart';
import 'package:douya/ui/rankings_page.dart';
import 'package:douya/ui/search_page.dart';
import 'package:douya/ui/settings_page.dart';
import 'package:douya/ui/topic_detail_view.dart';
import 'package:douya/ui/subject_page.dart';
import 'package:douya/ui/user_page.dart';
import 'package:douya/ui/widgets.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photo_view/photo_view_gallery.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Widget smoke tests for the adaptive layouts (task 7): each of the
/// five main pages is pumped at four window sizes and must build
/// without throwing. A RenderFlex overflow throws during layout, so
/// a passing test means no overflow at that size. The tests use
/// FakeDoubanRepository (immediate futures, no network, no secrets)
/// and never pump DouyaApp itself: that widget needs
/// SettingsStore.init() plus the DynamicColorBuilder, while the pages
/// only read SettingsStore defaults, which work without init.
///
/// Images are stubbed at the HttpClient level: every request returns
/// a 1x1 transparent PNG, so no test ever touches the douban CDN
/// (which would 418/403 bare requests and be slow even with headers).
/// The stub only implements what package:http's IOClient actually
/// touches (openUrl, headers.set, contentLength, close, listen,
/// statusCode, contentLength, redirects, headers.forEach); everything
/// else falls through to noSuchMethod.

// 1x1 transparent PNG.
final _transparentPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

class _MockHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => _MockHttpClient();
}

class _MockHttpClient implements HttpClient {
  @override
  Future<HttpClientRequest> getUrl(Uri url) async => _MockHttpClientRequest();

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async =>
      _MockHttpClientRequest();

  @override
  Future<HttpClientRequest> get(String host, int port, String path) async =>
      _MockHttpClientRequest();

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MockHttpClientRequest implements HttpClientRequest {
  @override
  HttpHeaders get headers => _MockHttpHeaders();

  @override
  int contentLength = -1;

  @override
  Future<HttpClientResponse> close() async => _MockHttpClientResponse();

  @override
  Future<void> addStream(Stream<List<int>> stream) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MockHttpClientResponse implements HttpClientResponse {
  @override
  int get statusCode => HttpStatus.ok;

  @override
  int get contentLength => _transparentPng.length;

  @override
  HttpHeaders get headers => _MockHttpHeaders();

  @override
  List<RedirectInfo> get redirects => const [];

  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.value(_transparentPng).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MockHttpHeaders implements HttpHeaders {
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}

  @override
  void forEach(void Function(String name, List<String> values) action) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _repository = FakeDoubanRepository();

const _sizes = <(String, Size)>[
  ('phone 360x800', Size(360, 800)),
  ('phone-land 800x360', Size(800, 360)),
  ('tablet 768x1024', Size(768, 1024)),
  ('desktop 1440x900', Size(1440, 900)),
];

Widget _scaffolded(Widget child) => Scaffold(body: child);

Future<void> _pumpPage(WidgetTester tester, Widget page, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(home: page));
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

/// A browse repo whose one subject carries a pic URL, so the
/// poster card renders a real CachedNetworkImage (the test
/// HttpClient stub serves a 1x1 PNG for any URL).
class _PicBrowseRepo extends FakeDoubanRepository {
  @override
  Future<BrowseResult> fetchBrowse(String category, String filter,
          {int start = 0, int count = 20}) async =>
      const BrowseResult(items: [
        Subject(
            id: '1292052',
            type: 'movie',
            title: '肖申克的救赎',
            pic: 'https://example.com/p.jpg'),
      ], total: 1);
}

/// A faceted-search response with enough dimensions to overflow a
/// tablet-sized horizontal filter row and exercise its scroll hint.
class _ManyTagGroupsRepo extends FakeDoubanRepository {
  @override
  Future<TagSearchResult> fetchTagSearch(
    String endpoint, {
    String q = '',
    String sort = 'U',
    bool playable = false,
    int start = 0,
    int count = 20,
  }) async =>
      TagSearchResult(
        items: const [Subject(id: 'tag-test', type: 'movie', title: '筛选测试条目')],
        total: 1,
        groups: [
          for (var i = 1; i <= 10; i++)
            TagGroup(
              type: '额外筛选维度$i',
              values: const ['全部选项', '测试选项'],
            ),
        ],
        sorts: const [
          TagSort(name: 'U', text: '默认'),
          TagSort(name: 'T', text: '热度'),
        ],
      );
}

/// A browse repo whose responses only complete when the test says
/// so, keyed by category/filter/start.
class _SlowBrowseRepo extends FakeDoubanRepository {
  _SlowBrowseRepo();
  final calls = <String, Completer<BrowseResult>>{};
  @override
  Future<BrowseResult> fetchBrowse(String category, String filter,
          {int start = 0, int count = 20}) =>
      (calls['$category/$filter/$start'] = Completer<BrowseResult>()).future;
}

/// A repo whose hot search board is empty, so the search page falls
/// back to the old hot-search chips.
class _NoBoardRepo extends FakeDoubanRepository {
  @override
  Future<List<HotSearchBoardItem>> fetchHotSearchBoard() async => const [];
}

/// A repo with 12 board items, for the mobile "查看全部" expander.
class _ManyBoardRepo extends FakeDoubanRepository {
  @override
  Future<List<HotSearchBoardItem>> fetchHotSearchBoard() async => [
        for (var i = 1; i <= 12; i++)
          HotSearchBoardItem(
            name: '热搜$i',
            score: 20000 - i * 1000,
            uri:
                'douban://douban.com/search/result?q=%23%E7%83%AD%E6%90%9C$i%23',
          ),
      ];
}

/// A music subject detail with a track list, for the music page test.
class _MusicSubjectRepo extends FakeDoubanRepository {
  @override
  Future<SubjectDetail> fetchSubject(String type, String id) async {
    return const SubjectDetail(
      subject: Subject(
          id: '38681100',
          type: 'music',
          title: '示例专辑',
          year: '2024',
          rating: Rating(value: 8.1, max: 10, count: 1000)),
      summary: '这是一张示例专辑。',
      authors: ['示例歌手'],
      genres: ['民谣'],
      publisher: '示例唱片',
      pubdate: '2024-01-01',
      media: ['数字(Digital)'],
      songs: [
        Song(title: '大船', trackNumber: 1, durationSeconds: 245),
        Song(title: '要去什么地方', trackNumber: 2, durationSeconds: 0),
        Song(title: '云', trackNumber: 3, durationSeconds: 183),
      ],
    );
  }
}

/// A celebrity repo with 25 works: the first page (20) comes from
/// fetchCelebrity, the rest through fetchCelebrityWorks.
class _PagedCelebrityRepo extends FakeDoubanRepository {
  static List<CelebrityWork> get _works25 {
    return List<CelebrityWork>.generate(25, (i) {
      return CelebrityWork(
        subject: Subject(
            id: 'w$i', type: 'movie', title: '作品$i', year: '200${i % 10}'),
        roles: const ['演员'],
      );
    });
  }

  @override
  Future<CelebrityWorksResult> fetchCelebrityWorks(String id,
      {int start = 0, int count = 20}) async {
    final all = _works25;
    final page = start < all.length
        ? all.sublist(start, (start + count).clamp(0, all.length))
        : const <CelebrityWork>[];
    return CelebrityWorksResult(works: page, total: all.length);
  }
}

/// A topic repo with 100 replies and no popular_comments. Votes
/// fall with the index (路人1 has 99); the author has 30.
class _BigTopicRepo extends FakeDoubanRepository {
  static List<TopicComment> get _comments100 {
    final comments = <TopicComment>[];
    for (var i = 0; i < 100; i++) {
      final isAuthor = i == 0;
      comments.add(TopicComment(
        authorName: isAuthor ? '房东' : '路人$i',
        authorId: isAuthor ? 'u-landlord' : 'u-$i',
        text: isAuthor ? '我是房东，房子还在' : '回复内容$i',
        voteCount: isAuthor ? 30 : 100 - i,
        createTime: '2026-11-20 10:00',
        ipLocation: i % 3 == 0 ? '上海' : null,
      ));
    }
    return comments;
  }

  @override
  Future<TopicCommentsResult> fetchTopicComments(String topicId,
      {int start = 0, int count = 20}) async {
    final all = _comments100;
    final page = start < all.length
        ? all.sublist(start, (start + count).clamp(0, all.length))
        : const <TopicComment>[];
    return TopicCommentsResult(comments: page, total: all.length);
  }
}

/// A repo whose board-items endpoint always fails.
class _NoFullBoards extends FakeDoubanRepository {
  const _NoFullBoards();
  @override
  Future<BrowseResult> fetchBoardItems(String boardId,
          {int start = 0, int count = 20}) async =>
      throw Exception('404');
}

/// A feed repo returning a scripted sequence of pages; each call
/// consumes the next entry, and the last entry repeats. Models the
/// real feed's rotation: the same ids can come back on a later call.
class _ScriptedFeedRepo extends FakeDoubanRepository {
  _ScriptedFeedRepo(this.pages);

  final List<List<FeedItem>> pages;
  var calls = 0;

  @override
  Future<FeedResult> fetchRecommendFeed({int start = 0, int count = 20}) async {
    final page = pages[calls < pages.length ? calls : pages.length - 1];
    calls++;
    return FeedResult(items: page);
  }
}

/// A feed repo whose first page never arrives: the skeleton must
/// show instead of a spinner or an empty page.
class _NeverFeedRepo extends FakeDoubanRepository {
  final _gate = Completer<FeedResult>();

  @override
  Future<FeedResult> fetchRecommendFeed({int start = 0, int count = 20}) =>
      _gate.future;
}

/// A feed repo whose second call fails and whose later calls return
/// one fresh item: the footer retry must recover.
class _FlakyFeedRepo extends FakeDoubanRepository {
  var calls = 0;

  @override
  Future<FeedResult> fetchRecommendFeed({int start = 0, int count = 20}) async {
    calls++;
    if (calls == 2) throw Exception('boom');
    if (calls >= 3) {
      return const FeedResult(items: [
        FeedItem(id: 'new1', type: 'topic', title: '新来的一条', authorName: '新人'),
      ]);
    }
    return const FeedResult(items: [
      FeedItem(id: 'a', type: 'topic', title: '第一条', authorName: '甲'),
      FeedItem(id: 'b', type: 'topic', title: '第二条', authorName: '乙'),
    ]);
  }
}

/// A feed repo that serves one page until the test flips
/// [serveFresh], then serves a fresh page: the refresh banner
/// needs a mostly-new list. (A call-count switch would be
/// consumed by the footer's auto-load retries instead.)
class _RefreshFeedRepo extends FakeDoubanRepository {
  var serveFresh = false;

  @override
  Future<FeedResult> fetchRecommendFeed({int start = 0, int count = 20}) async {
    if (serveFresh) {
      return const FeedResult(items: [
        FeedItem(id: 'c', type: 'topic', title: '第三条', authorName: '丙'),
        FeedItem(id: 'd', type: 'review', title: '第四条', authorName: '丁'),
      ]);
    }
    return const FeedResult(items: [
      FeedItem(id: 'a', type: 'topic', title: '第一条', authorName: '甲'),
      FeedItem(id: 'b', type: 'topic', title: '第二条', authorName: '乙'),
    ]);
  }
}

void main() {
  setUpAll(() {
    HttpOverrides.global = _MockHttpOverrides();
    // The user page binds ids and records recent users through
    // LocalLists (SharedPreferences); the mock keeps those calls
    // off the real platform channel.
    SharedPreferences.setMockInitialValues({});
  });
  tearDownAll(() => HttpOverrides.global = null);

  for (final (name, size) in _sizes) {
    testWidgets('shell renders at $name', (tester) async {
      await _pumpPage(
        tester,
        const AdaptiveScaffold(repository: _repository),
        size,
      );
    });

    testWidgets('browse (recommend) renders at $name', (tester) async {
      await _pumpPage(
        tester,
        _scaffolded(const BrowsePage(repository: _repository)),
        size,
      );
    });

    testWidgets('subject detail renders at $name', (tester) async {
      await _pumpPage(
        tester,
        const SubjectPage(
          repository: _repository,
          type: 'movie',
          id: '1292052',
        ),
        size,
      );
    });

    testWidgets('group renders at $name', (tester) async {
      await _pumpPage(
        tester,
        _scaffolded(const GroupPage(repository: _repository)),
        size,
      );
    });

    // Step 5: the pushed group detail (mobile slivers / desktop
    // split with placeholder) and the restyled topic detail.
    testWidgets('group detail renders at $name', (tester) async {
      await _pumpPage(
        tester,
        _scaffolded(
          const GroupTopicsPage(repository: _repository, groupId: '146409'),
        ),
        size,
      );
    });

    testWidgets('topic detail renders at $name', (tester) async {
      await _pumpPage(
        tester,
        _scaffolded(
          const TopicDetailPage(repository: _repository, topicId: '504122375'),
        ),
        size,
      );
    });

    // Step 5: the user page, bound (profile + interests) and
    // unbound (bind guide).
    testWidgets('user page (bound) renders at $name', (tester) async {
      await _pumpPage(
        tester,
        _scaffolded(
          const UserPage(repository: _repository, initialUserId: '2870956'),
        ),
        size,
      );
    });

    testWidgets('user page (guide) renders at $name', (tester) async {
      await LocalLists.instance.setMyUserId(null);
      await _pumpPage(
        tester,
        _scaffolded(const UserPage(repository: _repository)),
        size,
      );
    });

    testWidgets('rankings renders at $name', (tester) async {
      await _pumpPage(
        tester,
        _scaffolded(const RankingsPage(repository: _repository)),
        size,
      );
    });

    testWidgets('settings renders at $name', (tester) async {
      await _pumpPage(tester, const SettingsPage(), size);
    });
  }

  testWidgets('shell page title follows the selected tab on phone and desktop',
      (tester) async {
    await _pumpPage(
      tester,
      const AdaptiveScaffold(repository: _repository),
      const Size(390, 800),
    );
    expect(
      tester
          .widget<Text>(
              find.byKey(const ValueKey('adaptiveScaffoldMobilePageTitle')))
          .data,
      '发现',
    );
    await tester.tap(find.text('书影音'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<Text>(
              find.byKey(const ValueKey('adaptiveScaffoldMobilePageTitle')))
          .data,
      '书影音',
    );

    await _pumpPage(
      tester,
      const AdaptiveScaffold(
          key: ValueKey('desktop-shell'), repository: _repository),
      const Size(1440, 900),
    );
    expect(
      tester
          .widget<Text>(
              find.byKey(const ValueKey('adaptiveScaffoldDesktopPageTitle')))
          .data,
      '发现',
    );
    await tester.tap(find.byIcon(Icons.movie_outlined));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<Text>(
              find.byKey(const ValueKey('adaptiveScaffoldDesktopPageTitle')))
          .data,
      '书影音',
    );
  });

  testWidgets('shell switches at 600 and extends the rail at 1024',
      (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(599, 800);
    await tester.pumpWidget(
      const MaterialApp(home: AdaptiveScaffold(repository: _repository)),
    );
    await tester.pumpAndSettle();
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byType(NavigationRail), findsNothing);

    tester.view.physicalSize = const Size(600, 800);
    await tester.pumpAndSettle();
    expect(find.byType(NavigationBar), findsNothing);
    expect(tester.widget<NavigationRail>(find.byType(NavigationRail)).extended,
        isFalse);

    tester.view.physicalSize = const Size(1023, 800);
    await tester.pumpAndSettle();
    expect(tester.widget<NavigationRail>(find.byType(NavigationRail)).extended,
        isFalse);
    tester.view.physicalSize = const Size(1024, 800);
    await tester.pumpAndSettle();
    expect(tester.widget<NavigationRail>(find.byType(NavigationRail)).extended,
        isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('subject detail switches to split layout at 900', (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(899, 800);
    await tester.pumpWidget(
      const MaterialApp(
        home:
            SubjectPage(repository: _repository, type: 'movie', id: '1292052'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(NestedScrollView), findsOneWidget);

    tester.view.physicalSize = const Size(900, 800);
    await tester.pumpAndSettle();
    expect(find.byType(NestedScrollView), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('group detail switches to split layout at 900', (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(899, 800);
    await tester.pumpWidget(
      const MaterialApp(
        home: GroupTopicsPage(repository: _repository, groupId: '146409'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(CustomScrollView), findsOneWidget);
    expect(find.text('选择左侧话题'), findsNothing);

    tester.view.physicalSize = const Size(900, 800);
    await tester.pumpAndSettle();
    expect(find.byType(CustomScrollView), findsNothing);
    expect(find.text('选择左侧话题'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // Step 4 (feed redo): dedupe, filter, read state, skeleton,
  // footer retry, new-content banner. The fake feed returns the
  // same two items on every call, which is exactly the rotation
  // the dedupe logic must survive.
  testWidgets('feed dedupes rotated pages and stops when nothing new arrives',
      (tester) async {
    const a = FeedItem(id: 'a', type: 'topic', title: '第一条', authorName: '甲');
    const b = FeedItem(id: 'b', type: 'topic', title: '第二条', authorName: '乙');
    const c = FeedItem(id: 'c', type: 'topic', title: '第三条', authorName: '丙');
    const d = FeedItem(id: 'd', type: 'review', title: '第四条', authorName: '丁');
    final repo = _ScriptedFeedRepo([
      [a, b],
      [c, d],
      [a, b],
    ]);
    await _pumpPage(
      tester,
      _scaffolded(HomePage(repository: repo)),
      const Size(390, 3000),
    );
    expect(find.text('第一条'), findsOneWidget);
    expect(find.text('第二条'), findsOneWidget);
    expect(find.text('第三条'), findsOneWidget);
    expect(find.text('第四条'), findsOneWidget);
    expect(find.text('已全部加载'), findsOneWidget);
  });

  testWidgets('feed filter shows only matching types', (tester) async {
    await _pumpPage(
      tester,
      _scaffolded(const HomePage(repository: _repository)),
      const Size(390, 800),
    );
    await tester.tap(find.text('讨论'));
    await tester.pumpAndSettle();
    expect(find.text('假数据示例话题：周末重看了一遍老电影，还是开头那段最耐看。'), findsOneWidget);
    expect(find.text('标题这句话我放这了，过几年回头看看是不是这样。'), findsNothing);
    await tester.tap(find.text('长评'));
    await tester.pumpAndSettle();
    expect(find.text('假数据示例话题：周末重看了一遍老电影，还是开头那段最耐看。'), findsNothing);
    expect(find.text('标题这句话我放这了，过几年回头看看是不是这样。'), findsOneWidget);
  });

  testWidgets('opening a feed card marks it read', (tester) async {
    await _pumpPage(
      tester,
      _scaffolded(const HomePage(repository: _repository)),
      const Size(390, 800),
    );
    await tester.tap(find.text('假数据示例话题：周末重看了一遍老电影，还是开头那段最耐看。'));
    await tester.pumpAndSettle();
    expect(find.text('8号线杨思民用水电 押一付一'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(LocalLists.instance.isFeedRead('503570060'), isTrue);
  });

  testWidgets('feed shows a skeleton while the first page loads',
      (tester) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(home: _scaffolded(HomePage(repository: _NeverFeedRepo()))),
    );
    await tester.pump();
    expect(find.byType(FeedSkeleton), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('feed load-more failure shows a footer retry', (tester) async {
    await _pumpPage(
      tester,
      _scaffolded(HomePage(repository: _FlakyFeedRepo())),
      const Size(390, 3000),
    );
    expect(find.text('加载失败，点击重试'), findsOneWidget);
    await tester.tap(find.text('加载失败，点击重试'));
    await tester.pumpAndSettle();
    expect(find.text('新来的一条'), findsOneWidget);
    expect(find.text('加载失败，点击重试'), findsNothing);
  });

  testWidgets('feed refresh with mostly new items shows a banner',
      (tester) async {
    final repo = _RefreshFeedRepo();
    final ticks = ValueNotifier<int>(0);
    await _pumpPage(
      tester,
      _scaffolded(HomePage(repository: repo, refreshListenable: ticks)),
      const Size(390, 800),
    );
    repo.serveFresh = true;
    ticks.value++;
    await tester.pumpAndSettle();
    expect(find.text('有 2 条新内容'), findsOneWidget);
    expect(find.text('第三条'), findsOneWidget);
    expect(find.text('第一条'), findsNothing);
  });

  // Browse's other two layouts: poster grid (desktop) and list (phone).
  testWidgets('browse grid renders at desktop 1440x900', (tester) async {
    await _pumpPage(
      tester,
      _scaffolded(
        const BrowsePage(repository: _repository, initialCategory: 'movie'),
      ),
      const Size(1440, 900),
    );
  });

  testWidgets('browse list renders at phone 360x800', (tester) async {
    await _pumpPage(
      tester,
      _scaffolded(
        const BrowsePage(repository: _repository, initialCategory: 'movie'),
      ),
      const Size(360, 800),
    );
  });

  // Task 5: the group split appears at expanded widths (list 360),
  // i.e. at a ~1100 window the split is already showing.
  testWidgets('group splits at 1100x800 (expanded, 360 list)', (tester) async {
    await _pumpPage(
      tester,
      _scaffolded(const GroupPage(repository: _repository)),
      const Size(1100, 800),
    );
  });

  // 130% text scaling on the shell, at the two sizes that matter most.
  for (final size in [const Size(360, 800), const Size(1440, 900)]) {
    testWidgets('shell renders at $size with 130% text scaling',
        (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              final mediaQuery = MediaQuery.of(context);
              return MediaQuery(
                data: mediaQuery.copyWith(
                  textScaler: const TextScaler.linear(1.3),
                ),
                child: const AdaptiveScaffold(repository: _repository),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }

  // 130% text scaling on the rankings page, at the two sizes that
  // matter most.
  for (final size in [const Size(360, 800), const Size(1440, 900)]) {
    testWidgets('rankings renders at $size with 130% text scaling',
        (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              final mediaQuery = MediaQuery.of(context);
              return MediaQuery(
                data: mediaQuery.copyWith(
                  textScaler: const TextScaler.linear(1.3),
                ),
                child: _scaffolded(const RankingsPage(repository: _repository)),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }

  // The shared poster grid stays between two and five columns, keeps
  // its columns when the desktop rail expands, and caps the row at
  // 1440px. Two-column cells can grow to ~352px before a third fits.
  test('poster grid never loses columns as the window widens', () {
    var last = 0;
    for (var w = 600.0; w <= 2560; w += 4) {
      final rawContent = w < 1024 ? w - 81 : w - 257; // rail width estimate
      final content = rawContent > 1440 ? 1440.0 : rawContent;
      final spec = PosterGridSpec.fit(content - 32, 1.0);
      expect(spec.columns, greaterThanOrEqualTo(last), reason: 'window $w');
      expect(spec.columns, inInclusiveRange(2, 5), reason: 'window $w');
      expect(spec.cellWidth, inInclusiveRange(220, 355), reason: 'window $w');
      last = spec.columns;
    }
    expect(PosterGridSpec.fit(1408, 1.0).columns, 5);
    expect(PosterGridSpec.fit(5000, 1.0).columns, 5);
  });

  // Step 7: the poster's image area is close to 2:3. The fake's
  // subjects have no pic, so this repo returns one with a pic URL
  // (the test HttpClient stub serves a 1x1 PNG for any URL).
  testWidgets('browse poster is close to 2:3', (tester) async {
    await _pumpPage(
      tester,
      _scaffolded(
          BrowsePage(repository: _PicBrowseRepo(), initialCategory: 'movie')),
      const Size(1440, 900),
    );
    final grid = tester.widget<SliverGrid>(find.byType(SliverGrid).first);
    expect(
      (grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount)
          .crossAxisCount,
      5,
    );
    final s = tester.getSize(find.byType(CachedNetworkImage).first);
    expect(s.width / s.height, inInclusiveRange(0.64, 0.70));
  });

  // Step 7: a slow old response must not overwrite a newer list.
  //
  // Not _pumpPage: the slow repo never completes on its own, so the
  // loading spinner would make pumpAndSettle time out. Pump by hand
  // until the results arrive.
  testWidgets('browse ignores a stale response after switching filter',
      (tester) async {
    final repo = _SlowBrowseRepo();
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
          home: _scaffolded(
              BrowsePage(repository: repo, initialCategory: 'movie'))),
    );
    await tester.pump();
    await tester.tap(find.text('即将上映'));
    await tester.pump();
    repo.calls['movie/soon/0']!.complete(const BrowseResult(
        items: [Subject(id: '2', type: 'movie', title: '新结果')], total: 1));
    await tester.pump();
    repo.calls['movie/showing/0']!.complete(const BrowseResult(
        items: [Subject(id: '1', type: 'movie', title: '旧结果')], total: 1));
    await tester.pump();
    expect(find.text('新结果'), findsOneWidget);
    expect(find.text('旧结果'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  // Step 7: when the full board list is unavailable, the detail
  // page keeps its previews and shows no spinner.
  testWidgets('board detail falls back to previews quietly', (tester) async {
    const board = RankBoard(
      id: '1818',
      name: '测试榜',
      showRank: true,
      previewSubjects: [
        Subject(id: '1', type: 'movie', title: '预览一'),
        Subject(id: '2', type: 'movie', title: '预览二'),
      ],
    );
    await _pumpPage(
      tester,
      const BoardDetailPage(repository: _NoFullBoards(), board: board),
      const Size(390, 800),
    );
    expect(find.text('预览一'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.textContaining('完整榜单'), findsOneWidget);
  });

  testWidgets('footer keeps auto-loading on desktop', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const _FooterHarness());
    // Each auto-load needs a pump for the post-frame callback and
    // one for the harness rebuild.
    for (var i = 0; i < 10; i++) {
      await tester.pump();
    }
    final state =
        tester.state<_FooterHarnessState>(find.byType(_FooterHarness));
    expect(state.loads, greaterThan(3));
    expect(find.text('加载更多'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('idle footer shows no spinning progress indicator', (tester) async {
    var loads = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LoadMoreFooter(
            canLoadMore: () => true,
            onLoadMore: () => loads++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(loads, 1);
    expect(find.text('继续滚动以加载更多'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('footer waits until scrolling near the end', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var loads = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CustomScrollView(
            slivers: [
              const SliverToBoxAdapter(child: SizedBox(height: 1400)),
              SliverToBoxAdapter(
                child: LoadMoreFooter(
                  canLoadMore: () => loads == 0,
                  onLoadMore: () => loads++,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    expect(loads, 0);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -800));
    await tester.pump();
    expect(loads, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('footer keeps auto-loading on mobile', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const _FooterHarness());
    for (var i = 0; i < 10; i++) {
      await tester.pump();
    }
    final state =
        tester.state<_FooterHarnessState>(find.byType(_FooterHarness));
    expect(state.loads, greaterThan(3));
    expect(find.text('加载更多'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  // Task 1 (new plan): a resize must not re-fetch. The counting
  // repository lives in the test, not in lib/data (which the plan
  // forbids touching).
  testWidgets('recommend sections do not refetch on resize', (tester) async {
    final repository = _CountingRepository();
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    // Pump the shell: its LayoutBuilder rebuilds the whole tab on
    // resize, which is the real-app path that re-creates the
    // sections widget (and its future) on every resize.
    await tester.pumpWidget(
      MaterialApp(
        home: AdaptiveScaffold(repository: repository),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('书影音'));
    await tester.pumpAndSettle();
    expect(repository.homeSectionsCalls, 1);
    tester.view.physicalSize = const Size(800, 600);
    await tester.pump();
    await tester.pump();
    expect(repository.homeSectionsCalls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('topic detail refetches only on topic change', (tester) async {
    final repository = _CountingRepository();
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    // The LayoutBuilder stands in for the ancestors that rebuild
    // the detail view on resize in the real app (the shell's
    // LayoutBuilder in the group tab, main.dart's MediaQuery
    // builder for a pushed page): without it a resize only
    // re-lays out, it does not rebuild the widget.
    Widget page(String topicId) => MaterialApp(
          home: _scaffolded(
            LayoutBuilder(
              builder: (context, constraints) => TopicDetailView(
                repository: repository,
                topicId: topicId,
              ),
            ),
          ),
        );
    await tester.pumpWidget(page('504122375'));
    await tester.pumpAndSettle();
    expect(repository.topicCalls, 1);
    tester.view.physicalSize = const Size(800, 600);
    await tester.pump();
    await tester.pump();
    expect(repository.topicCalls, 1);
    await tester.pumpWidget(page('503570060'));
    await tester.pumpAndSettle();
    expect(repository.topicCalls, 2);
    expect(tester.takeException(), isNull);
  });

  // Task 2 (new plan): switching tabs keeps the page's state —
  // no re-fetch, and the same State object survives the round trip.
  testWidgets('switching tabs keeps browse state', (tester) async {
    final repository = _CountingRepository();
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: AdaptiveScaffold(repository: repository),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('书影音'));
    await tester.pumpAndSettle();
    expect(repository.homeSectionsCalls, 1);
    final stateBefore =
        tester.state<State>(find.byType(BrowsePage, skipOffstage: false));
    await tester.tap(find.text('小组'));
    await tester.pumpAndSettle();
    expect(repository.hotGroupsCalls, 1);
    await tester.tap(find.text('书影音'));
    await tester.pumpAndSettle();
    expect(repository.homeSectionsCalls, 1);
    final stateAfter =
        tester.state<State>(find.byType(BrowsePage, skipOffstage: false));
    expect(identical(stateBefore, stateAfter), isTrue);
    expect(tester.takeException(), isNull);
  });

  // Task 3 (new plan): the global scroll behavior adds mouse drag.
  test('AppScrollBehavior includes mouse drag', () {
    const behavior = AppScrollBehavior();
    expect(behavior.dragDevices, contains(PointerDeviceKind.mouse));
    expect(behavior.dragDevices, contains(PointerDeviceKind.touch));
    expect(behavior.dragDevices, contains(PointerDeviceKind.trackpad));
  });

  testWidgets('global scroll behavior lets the mouse drag a plain row',
      (tester) async {
    tester.view.physicalSize = const Size(400, 200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        scrollBehavior: const AppScrollBehavior(),
        home: Scaffold(
          body: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var i = 0; i < 10; i++)
                  SizedBox(width: 120, height: 100, child: Text('box$i')),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final before = tester.getTopLeft(find.text('box0'));
    await tester.timedDrag(
      find.text('box0'),
      const Offset(-300, 0),
      const Duration(milliseconds: 300),
      buttons: kPrimaryMouseButton,
    );
    await tester.pumpAndSettle();
    final after = tester.getTopLeft(find.text('box0'));
    expect(after.dx, lessThan(before.dx));
    expect(tester.takeException(), isNull);
  });

  testWidgets('HScrollRow arrows scroll the row', (tester) async {
    tester.view.physicalSize = const Size(800, 200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 800,
            height: 120,
            child: HScrollRow(
              children: [
                for (var i = 0; i < 10; i++)
                  SizedBox(width: 120, height: 100, child: Text('card$i')),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // The arrows are hover-only now: move a mouse over the row
    // before the arrow becomes hittable.
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(find.byType(HScrollRow)));
    await mouse.moveTo(tester.getCenter(find.byType(HScrollRow)));
    await tester.pumpAndSettle();
    expect(find.byTooltip('向右滚动'), findsOneWidget);
    final before = tester.getTopLeft(find.text('card0'));
    await tester.tap(find.byTooltip('向右滚动'));
    await tester.pumpAndSettle();
    final after = tester.getTopLeft(find.text('card0'));
    expect(after.dx, lessThan(before.dx - 200));
    await mouse.removePointer();
    expect(tester.takeException(), isNull);
  });

  for (final (name, size, useSheet) in <(String, Size, bool)>[
    ('360px phone', const Size(360, 800), true),
    ('700px tablet', const Size(700, 900), true),
    ('900px wide tablet', const Size(900, 900), false),
  ]) {
    testWidgets('faceted filters fit at $name', (tester) async {
      await _pumpPage(
        tester,
        _scaffolded(const FacetedView(
          repository: _repository,
          endpoint: 'movie',
        )),
        size,
      );
      if (useSheet) {
        expect(find.widgetWithText(OutlinedButton, '筛选'), findsOneWidget);
        await tester.tap(find.widgetWithText(OutlinedButton, '筛选'));
        await tester.pumpAndSettle();
        expect(find.text('地区'), findsOneWidget);
      } else {
        expect(find.byType(HScrollRow), findsOneWidget);
        expect(find.widgetWithText(OutlinedButton, '筛选'), findsNothing);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('faceted horizontal filters explain how to reveal overflow',
      (tester) async {
    await _pumpPage(
      tester,
      _scaffolded(FacetedView(
        repository: _ManyTagGroupsRepo(),
        endpoint: 'movie',
      )),
      const Size(900, 900),
    );
    expect(find.byType(HScrollRow), findsOneWidget);
    expect(find.text('左右滑动查看更多筛选项'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final size in [
    const Size(360, 800),
    const Size(700, 900),
    const Size(900, 900),
  ]) {
    testWidgets('faceted filters fit at $size with 160% text scaling',
        (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              final mediaQuery = MediaQuery.of(context);
              return MediaQuery(
                data: mediaQuery.copyWith(
                  textScaler: const TextScaler.linear(1.6),
                ),
                child: _scaffolded(const FacetedView(
                  repository: _repository,
                  endpoint: 'movie',
                )),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('仅看可播放'), findsOneWidget);
      if (size.width < 900) {
        await tester.tap(find.widgetWithText(OutlinedButton, '筛选'));
        await tester.pumpAndSettle();
        expect(find.text('地区'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });
  }

  // Task 5 (new plan): desktop detail at 900/1024/1440/1920. The
  // right column is 28% of the page width clamped to 340–440,
  // measured through the TabBar that sits inside it; the mobile
  // layout's TabBar spans the full width instead.
  testWidgets('subject desktop right column follows the 28% rule',
      (tester) async {
    Future<double> tabBarWidth(Size size) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      await tester.pumpWidget(
        const MaterialApp(
          home: SubjectPage(
            repository: _repository,
            type: 'movie',
            id: '1292052',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      return tester.getSize(find.byType(TabBar).first).width;
    }

    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    expect(await tabBarWidth(const Size(900, 800)), closeTo(340, 1));
    expect(await tabBarWidth(const Size(1024, 800)), closeTo(340, 1));
    expect(await tabBarWidth(const Size(1440, 900)), closeTo(403, 1));
    expect(await tabBarWidth(const Size(1920, 1080)), closeTo(440, 1));
  });

  testWidgets(
      'subject mobile tabs follow the summary before the remaining info',
      (tester) async {
    await _pumpPage(
      tester,
      const SubjectPage(repository: _repository, type: 'movie', id: '1292052'),
      const Size(390, 1200),
    );
    final summaryY = tester
        .getTopLeft(
          find.text('希望放在心里，永远不会褪色。这是一部关于自由与希望的电影。'),
        )
        .dy;
    final tabsY = tester.getTopLeft(find.text('评论')).dy;
    final castY = tester.getTopLeft(find.text('影人')).dy;
    expect(summaryY, lessThan(tabsY));
    expect(tabsY, lessThan(castY));
  });

  testWidgets('no hard-coded grey placeholder in dark mode', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: const SubjectPage(
          repository: _repository,
          type: 'movie',
          id: '1292052',
        ),
      ),
    );
    await tester.pumpAndSettle();
    final grey = tester.widgetList<Container>(find.byType(Container)).where(
          (c) =>
              c.decoration is BoxDecoration &&
              (c.decoration as BoxDecoration).color == Colors.grey.shade300,
        );
    expect(grey, isEmpty);
    expect(tester.takeException(), isNull);
  });

  // Task 6 (new plan): group split at pane 900, list 340 below a
  // 1280 pane and 420 at/above it. The shell's rail takes 240 at
  // these widths, so window 1100 -> pane 860 (no split), window
  // 1440 -> pane 1200 (split, list 340), window 1600 -> pane 1360
  // (split, list 420). Pumped once and resized between checks: a
  // second pumpWidget would reuse the shell's state instead of
  // starting fresh.
  testWidgets('group split and list width follow the new plan', (tester) async {
    (bool, double) measure() {
      final hasDetail = find.byType(TopicDetailView).evaluate().isNotEmpty;
      final listWidth =
          hasDetail ? tester.getSize(find.byType(ListView).first).width : 0.0;
      return (hasDetail, listWidth);
    }

    tester.view.physicalSize = const Size(1100, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const MaterialApp(
        home: AdaptiveScaffold(repository: _repository),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('小组'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('热门榜'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('后会友期').first);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    // The pushed page splits at 1100, but nothing is selected yet:
    // the right pane is the placeholder, not a detail view.
    expect(measure(), const (false, 0.0));
    // The pushed page has no rail, so its content width IS the
    // window width: 1200 is below the 1280 list-wide threshold
    // (list 340), 1440 is above it (list 420).
    tester.view.physicalSize = const Size(1200, 900);
    await tester.pump();
    await tester.pump();
    await tester.tap(find.text('8号线杨思民用水电 押一付一'));
    await tester.pumpAndSettle();
    expect(measure(), const (true, 340.0));
    tester.view.physicalSize = const Size(1440, 900);
    await tester.pump();
    await tester.pump();
    expect(measure(), const (true, 420.0));
    expect(tester.takeException(), isNull);
  });

  // Task 8 (new plan): at short heights the rail's leading loses
  // its vertical padding (labelType none was already done).
  testWidgets('short rail drops the leading padding', (tester) async {
    Future<Widget?> leadingAt(Size size) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      await tester.pumpWidget(
        const MaterialApp(
          home: AdaptiveScaffold(repository: _repository),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      return tester.widget<NavigationRail>(find.byType(NavigationRail)).leading;
    }

    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    expect(await leadingAt(const Size(800, 360)), isA<Text>());
    expect(await leadingAt(const Size(1440, 900)), isA<Padding>());
  });

  // Task 9 (new plan): posters decode at display size, not full
  // original size. At dpr 2 a 120-wide poster card decodes at 240
  // and a 56-wide row cover at 112.
  testWidgets('poster card decodes at display width', (tester) async {
    const subject = Subject(
      id: '1292052',
      type: 'movie',
      title: '肖申克的救赎',
      pic:
          'https://img3.doubanio.com/view/photo/m_ratio_poster/public/p2930565623.jpg',
    );
    tester.view.physicalSize = const Size(400, 400);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 120,
            height: 220,
            child: SubjectPosterCard(subject: subject),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final image = tester.widget<CachedNetworkImage>(
      find.byType(CachedNetworkImage),
    );
    expect(image.memCacheWidth, 240);
    expect(tester.takeException(), isNull);
  });

  testWidgets('subject row cover decodes at 56 wide', (tester) async {
    const subject = Subject(
      id: '1292052',
      type: 'movie',
      title: '肖申克的救赎',
      pic:
          'https://img3.doubanio.com/view/photo/m_ratio_poster/public/p2930565623.jpg',
    );
    tester.view.physicalSize = const Size(400, 400);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SubjectRow(subject: subject),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final image = tester.widget<CachedNetworkImage>(
      find.byType(CachedNetworkImage),
    );
    expect(image.memCacheWidth, 112);
    expect(tester.takeException(), isNull);
  });

  // Step 4: entering a group pushes a real route (system back
  // works); backing out returns to the hot list. This replaces the
  // step-1 in-tab back handling, which died with _selectedGroupId.
  testWidgets('group detail is a pushed route with system back',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const MaterialApp(
        home: AdaptiveScaffold(repository: _repository),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('小组'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('热门榜'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('后会友期').first);
    await tester.pumpAndSettle();
    expect(find.byType(GroupDetailPage), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(GroupDetailPage), findsNothing);
    expect(find.text('后会友期'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // Step 4: on a wide window the detail page shows a placeholder
  // instead of auto-opening the first topic; tapping a topic fills
  // the right pane.
  testWidgets('group detail shows a placeholder until a topic is picked',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: _scaffolded(
          const GroupTopicsPage(repository: _repository, groupId: '146409'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('选择左侧话题'), findsOneWidget);
    expect(find.byType(TopicDetailView), findsNothing);
    await tester.tap(find.text('8号线杨思民用水电 押一付一'));
    await tester.pumpAndSettle();
    expect(find.text('选择左侧话题'), findsNothing);
    expect(find.byType(TopicDetailView), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // Step 4: the topic detail shows loaded-vs-total replies, and
  // the reply row carries the author and the like count. A tall
  // viewport is used because the body image block pushes the
  // replies below the fold at phone height.
  testWidgets('topic detail shows loaded reply count', (tester) async {
    await _pumpPage(
      tester,
      const TopicDetailPage(repository: _repository, topicId: '504122375'),
      const Size(390, 3000),
    );
    // The fake topic now has 25 replies (20 on the first page);
    // the header shows the total, and the footer the loaded count.
    expect(find.text('回应 25'), findsOneWidget);
    // 路人5 is not a hot reply (the fake's hot replies are 路人3
    // and 路人4), so its nickname appears once; the meta line is
    // a separate "时间 · IP属地" text.
    expect(find.text('路人5'), findsOneWidget);
    expect(find.text('19'), findsOneWidget);
    final title = tester.widget<Text>(find.text('8号线杨思民用水电 押一付一'));
    expect(title.style?.fontSize, 20);
    expect(tester.takeException(), isNull);
  });

  // Step 3: 楼主 badge, IP 属地， quoted reply, hot replies, and
  // the floor number. A tall viewport shows the whole page.
  // Item 1: the hot section became a 热门 tab; the default 最新
  // tab holds the quote and the floors, the 热门 tab the API's
  // popular replies (路人3/路人4) with no floor numbers.
  testWidgets(
      'topic detail shows author badge, ip location, quote, hot replies',
      (tester) async {
    await _pumpPage(
      tester,
      const TopicDetailPage(repository: _repository, topicId: '504122375'),
      const Size(390, 3000),
    );
    expect(find.text('楼主'), findsOneWidget);
    expect(find.text('路人1：请问还可以看房吗？'), findsOneWidget);
    expect(find.text('1楼'), findsOneWidget);
    // Step 5: 只看楼主 moved into the 筛选 menu; the row keeps
    // only the tabs and the menu entry.
    expect(find.byIcon(Icons.filter_list), findsOneWidget);
    await tester.tap(find.text('热门'));
    await tester.pumpAndSettle();
    expect(find.text('路人3'), findsOneWidget);
    expect(find.text('路人4'), findsOneWidget);
    expect(find.text('路人5'), findsNothing);
    expect(find.text('1楼'), findsNothing);
  });

  // Item 1: with no popular_comments from the API, the 热门 tab
  // falls back to the most-liked loaded replies and shows a note that
  // only the first page is loaded; its footer stays on the 最新 tab.
  testWidgets('topic detail hot tab falls back to most-liked loaded replies',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
          home: _scaffolded(TopicDetailPage(
              repository: _BigTopicRepo(), topicId: '504122375'))),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('热门'));
    await tester.pumpAndSettle();
    expect(find.text('已加载中最赞'), findsOneWidget);
    // Votes fall with the index (路人1 has 99), so the top of the
    // loaded ranking is 路人1. Scroll the hot list to its loaded-only note.
    expect(find.text('路人1'), findsOneWidget);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -1200));
    await tester.pumpAndSettle();
    expect(find.textContaining('仅按已加载的 20 条回应排序'), findsOneWidget);
  });

  // Item 1: on mobile the tab row pins once the body has scrolled
  // away; before scrolling it sits below the fold. (390x500: the
  // compact flat header is short enough that the row would already
  // be in view at 800 tall.)
  testWidgets('topic detail tab row pins on mobile', (tester) async {
    tester.view.physicalSize = const Size(390, 500);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
          home: _scaffolded(const TopicDetailPage(
              repository: _repository, topicId: '504122375'))),
    );
    await tester.pumpAndSettle();
    expect(find.text('热门').hitTestable(), findsNothing);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -1200));
    await tester.pumpAndSettle();
    expect(find.text('热门').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // Step 3: 只看楼主 keeps only the topic author's replies.
  // '房东' appears twice: the header's author line and the author's
  // own reply (the header used to merge the name into one string).
  // Step 5: the toggle lives in the 筛选 menu now.
  testWidgets('topic detail only-author filter', (tester) async {
    await _pumpPage(
      tester,
      const TopicDetailPage(repository: _repository, topicId: '504122375'),
      const Size(390, 3000),
    );
    await tester.tap(find.byIcon(Icons.filter_list));
    await tester.pumpAndSettle();
    await tester.tap(find.text('只看楼主'));
    await tester.pumpAndSettle();
    expect(find.text('房东'), findsNWidgets(2));
    expect(find.text('路人3'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  // Step 3: the AppBar star bookmarks the topic, and the menu
  // offers copy-link / open-in-browser. (The copy tap itself is
  // not exercised: Clipboard goes through the platform channel,
  // which has no stub in widget tests.)
  testWidgets('topic detail star and menu', (tester) async {
    await _pumpPage(
      tester,
      const TopicDetailPage(repository: _repository, topicId: '504122375'),
      const Size(390, 800),
    );
    expect(find.byIcon(Icons.star_border), findsOneWidget);
    await tester.tap(find.byIcon(Icons.star_border));
    await tester.pumpAndSettle();
    expect(LocalLists.instance.isFavoriteTopic('504122375'), isTrue);
    expect(find.byIcon(Icons.star), findsOneWidget);
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    expect(find.text('复制链接'), findsOneWidget);
    expect(find.text('浏览器打开'), findsOneWidget);
    // Dismiss the menu before tapping the star again.
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.star));
    await tester.pumpAndSettle();
    expect(LocalLists.instance.isFavoriteTopic('504122375'), isFalse);
    expect(tester.takeException(), isNull);
  });

  // Step 3: while the detail loads, a skeleton replaces the spinner.
  testWidgets('topic detail shows a skeleton while loading', (tester) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
          home: _scaffolded(TopicDetailPage(
              repository: _NeverTopicRepo(), topicId: '504122375'))),
    );
    await tester.pump();
    expect(find.byType(TopicDetailSkeleton), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // Step 3: a failed load offers a retry, which reloads the topic.
  testWidgets('topic detail retry after failure', (tester) async {
    await _pumpPage(
      tester,
      TopicDetailPage(repository: _FlakyTopicRepo(), topicId: '504122375'),
      const Size(390, 800),
    );
    expect(find.text('加载失败'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('回应 25'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // Step 3: on desktop the replies header stays pinned while the
  // body column scrolls.
  testWidgets('topic detail desktop replies header stays pinned',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
          home: _scaffolded(const TopicDetailPage(
              repository: _repository, topicId: '504122375'))),
    );
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView).first, const Offset(0, -600));
    await tester.pumpAndSettle();
    expect(find.text('回应 25').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // Step 2: the reply footer auto-loads the next page when it
  // appears (the fake topic has 25 replies: 20 + 5). A tall
  // viewport makes the footer visible without scrolling; it has
  // to be very tall because the body image and hot section push
  // the last replies down.
  testWidgets('topic detail loads more comments', (tester) async {
    await _pumpPage(
      tester,
      const TopicDetailPage(repository: _repository, topicId: '504122375'),
      const Size(390, 4200),
    );
    expect(find.text('回复内容24'), findsOneWidget);
    expect(find.text('已加载 25 / 25'), findsOneWidget);
  });

  // Step 2: the fake comments endpoint pages by start/count and
  // reports the total.
  test('fake fetchTopicComments pages and totals', () async {
    final first =
        await _repository.fetchTopicComments('504122375', start: 0, count: 20);
    expect(first.comments.length, 20);
    expect(first.total, 25);
    final second =
        await _repository.fetchTopicComments('504122375', start: 20, count: 20);
    expect(second.comments.length, 5);
    expect(second.total, 25);
    final pastEnd =
        await _repository.fetchTopicComments('504122375', start: 25, count: 20);
    expect(pastEnd.comments, isEmpty);
  });

  // Item 2: the celebrity page shows the bio (photo header, English
  // name, short info, info rows) and works with their roles.
  testWidgets('celebrity page shows bio and works with roles', (tester) async {
    await _pumpPage(
      tester,
      const CelebrityPage(repository: _repository, id: '1054521'),
      const Size(390, 3000),
    );
    expect(find.text('蒂姆·罗宾斯'), findsOneWidget);
    expect(find.text('Tim Robbins'), findsOneWidget);
    expect(find.text('演员 导演 制片人 / 肖申克的救赎'), findsOneWidget);
    expect(find.text('性别'), findsOneWidget);
    expect(find.text('男'), findsOneWidget);
    expect(find.text('出生日期'), findsOneWidget);
    expect(find.text('1958年10月16日'), findsOneWidget);
    expect(find.text('肖申克的救赎'), findsOneWidget);
    expect(find.text('演员 (饰 安迪·杜佛兰 Andy Dufresne) · 1994'), findsOneWidget);
    expect(find.text('绿里奇迹'), findsOneWidget);
    expect(find.text('作品（2）'), findsOneWidget);
  });

  // Item 2: works page through fetchCelebrityWorks (25 works: 20 on
  // the first page, 5 more on load-more).
  testWidgets('celebrity page loads more works', (tester) async {
    await _pumpPage(
      tester,
      CelebrityPage(repository: _PagedCelebrityRepo(), id: '1054521'),
      const Size(390, 3000),
    );
    expect(find.text('作品24'), findsOneWidget);
    expect(find.text('已加载 25 / 25'), findsOneWidget);
  });

  // Item 4: the music detail shows the track list (number, title,
  // duration when known) and the release info in the header.
  testWidgets('music detail shows tracks and release info', (tester) async {
    await _pumpPage(
      tester,
      SubjectPage(
          repository: _MusicSubjectRepo(), type: 'music', id: '38681100'),
      const Size(390, 3000),
    );
    expect(find.text('曲目'), findsOneWidget);
    expect(find.text('大船'), findsOneWidget);
    expect(find.text('4:05'), findsOneWidget);
    expect(find.text('要去什么地方'), findsOneWidget);
    expect(find.text('云'), findsOneWidget);
    expect(find.text('3:03'), findsOneWidget);
    expect(find.text('0:00'), findsNothing);
    expect(find.text('发行时间：2024-01-01'), findsOneWidget);
    expect(find.text('出版方：示例唱片'), findsOneWidget);
    expect(find.text('介质：数字(Digital)'), findsOneWidget);
  });

  // Step 2: the search page's empty state shows the hot search board
  // (rank, name, abbreviated score) from the fake repository.
  testWidgets('search page shows the hot search board', (tester) async {
    await _pumpPage(
        tester,
        const SearchPage(repository: FakeDoubanRepository()),
        const Size(390, 3000));
    expect(find.text('热搜榜'), findsOneWidget);
    expect(find.text('示例热搜一'), findsOneWidget);
    expect(find.text('2.7万'), findsOneWidget);
    expect(find.text('示例热搜三'), findsOneWidget);
    expect(find.text('9200'), findsOneWidget);
    expect(find.text('热搜'), findsNothing);
  });

  // Step 2: tapping a board row runs the search with its keyword.
  testWidgets('tapping a board row searches its keyword', (tester) async {
    await _pumpPage(
        tester,
        const SearchPage(repository: FakeDoubanRepository()),
        const Size(390, 3000));
    await tester.tap(find.text('示例热搜一'));
    await tester.pumpAndSettle();
    expect(find.text('肖申克的救赎'), findsWidgets);
    expect(find.text('热搜榜'), findsNothing);
  });

  // Step 2: when the board fails, the old hot-search chips are the
  // fallback instead of an empty board.
  testWidgets('search page falls back to hot chips when the board is empty',
      (tester) async {
    await _pumpPage(
        tester, SearchPage(repository: _NoBoardRepo()), const Size(390, 3000));
    expect(find.text('热搜榜'), findsNothing);
    expect(find.text('热搜'), findsOneWidget);
    expect(find.text('肖申克的救赎'), findsWidgets);
  });

  testWidgets('search shows loading before an empty or failed result',
      (tester) async {
    final repository = _DeferredSubjectsRepo();
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester
        .pumpWidget(MaterialApp(home: SearchPage(repository: repository)));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '等待中的搜索');
    tester.widget<TextField>(find.byType(TextField)).onSubmitted!('等待中的搜索');
    await tester.pump();
    expect(find.byType(LoadingList), findsOneWidget);
    expect(find.text('没有找到条目'), findsNothing);

    repository.result.complete(const SearchSubjectsResult(
      items: [Subject(id: 'done', type: 'movie', title: '加载完成')],
      total: 1,
    ));
    await tester.pumpAndSettle();
    expect(find.text('加载完成'), findsOneWidget);
    expect(find.byType(LoadingList), findsNothing);
  });

  testWidgets(
      'search shows a distinct empty state after a successful empty response',
      (tester) async {
    await _pumpPage(tester, SearchPage(repository: _EmptySubjectsRepo()),
        const Size(390, 800));
    await tester.enterText(find.byType(TextField), '没有命中');
    tester.widget<TextField>(find.byType(TextField)).onSubmitted!('没有命中');
    await tester.pumpAndSettle();

    expect(find.text('没有找到条目'), findsOneWidget);
    expect(find.byType(RetryState), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('search failure offers retry and recovers', (tester) async {
    final repository = _RetrySubjectsRepo();
    await _pumpPage(
        tester, SearchPage(repository: repository), const Size(390, 800));
    await tester.enterText(find.byType(TextField), '可重试搜索');
    tester.widget<TextField>(find.byType(TextField)).onSubmitted!('可重试搜索');
    await tester.pumpAndSettle();

    expect(find.text('搜索失败，请检查网络后重试。'), findsOneWidget);
    expect(find.byType(RetryState), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();

    expect(repository.calls, 2);
    expect(find.text('重试后找到'), findsOneWidget);
    expect(find.byType(RetryState), findsNothing);
    expect(tester.takeException(), isNull);
  });

  // Step 2: on mobile only the first 10 board rows show until
  // "查看全部" expands the list.
  testWidgets('board shows 10 rows on mobile until expanded', (tester) async {
    await _pumpPage(tester, SearchPage(repository: _ManyBoardRepo()),
        const Size(390, 3000));
    expect(find.text('热搜10'), findsOneWidget);
    expect(find.text('热搜11'), findsNothing);
    expect(find.text('查看全部（12 条）'), findsOneWidget);
    await tester.tap(find.text('查看全部（12 条）'));
    await tester.pumpAndSettle();
    expect(find.text('热搜11'), findsOneWidget);
    expect(find.text('热搜12'), findsOneWidget);
    expect(find.text('查看全部（12 条）'), findsNothing);
  });

  // Step 3: the group page opens on 发现 with the "更多小组" grid;
  // its footer automatically fetches the next page when visible.
  testWidgets('group page discover tab auto-loads groups', (tester) async {
    await _pumpPage(tester, const GroupPage(repository: FakeDoubanRepository()),
        const Size(390, 800));
    expect(find.text('发现'), findsOneWidget);
    expect(find.text('更多小组一'), findsOneWidget);
    expect(find.text('更多小组二'), findsOneWidget);
    expect(find.text('更多小组三'), findsOneWidget);
    expect(find.text('已加载 3 / 3'), findsOneWidget);
    expect(find.text('加载更多'), findsNothing);
    expect(find.text('已全部加载'), findsOneWidget);
  });

  // Step 3: the 热门榜 segment still shows the hot groups.
  testWidgets('group page hot segment shows hot groups', (tester) async {
    await _pumpPage(tester, const GroupPage(repository: FakeDoubanRepository()),
        const Size(390, 800));
    await tester.tap(find.text('热门榜'));
    await tester.pumpAndSettle();
    expect(find.text('后会友期'), findsOneWidget);
    expect(find.text('更多小组一'), findsNothing);
  });

  // Step 4: the landing page sections the groups (boards as cards,
  // tags as chips) and a tag chip opens the filter preselected.
  testWidgets('landing page opens the filter with the tag preselected',
      (tester) async {
    await _pumpPage(
      tester,
      const LandingPage(repository: FakeDoubanRepository(), endpoint: 'movie'),
      const Size(390, 3000),
    );
    expect(find.text('专题'), findsOneWidget);
    expect(find.text('豆瓣热门'), findsOneWidget);
    expect(find.text('类型'), findsOneWidget);
    expect(find.text('喜剧'), findsOneWidget);
    await tester.tap(find.text('喜剧'));
    await tester.pumpAndSettle();
    expect(find.text('类型：喜剧'), findsOneWidget);
    expect(find.text('肖申克的救赎'), findsWidgets);
  });

  // Step 4: a landing board card opens the board detail with the
  // full list (a slug board, not just the 3-subject preview).
  testWidgets('landing board card opens the board detail', (tester) async {
    await _pumpPage(
      tester,
      const LandingPage(repository: FakeDoubanRepository(), endpoint: 'movie'),
      const Size(390, 3000),
    );
    await tester.tap(find.text('豆瓣热门'));
    await tester.pumpAndSettle();
    expect(find.byType(BoardDetailPage), findsOneWidget);
    expect(find.text('肖申克的救赎'), findsWidgets);
  });

  // Step 4: the browse page's 找片 chip opens the landing page.
  testWidgets('browse page find chip opens the landing page', (tester) async {
    await _pumpPage(
      tester,
      _scaffolded(const BrowsePage(
          repository: FakeDoubanRepository(), initialCategory: 'movie')),
      const Size(390, 800),
    );
    expect(find.text('找片'), findsOneWidget);
    await tester.tap(find.text('找片'));
    await tester.pumpAndSettle();
    // 专题 is the landing page's section title; 豆瓣热门 appears
    // twice (the browse filter chip and the landing board card).
    expect(find.text('专题'), findsOneWidget);
    expect(find.text('豆瓣热门'), findsWidgets);
  });

  // Item 3: a long swipe down dismisses the preview; a short slow
  // drag snaps back and the preview stays. These tests pump manually
  // instead of pumpAndSettle: the preview's image never resolves in
  // tests (the cached-network provider does not complete against the
  // HttpClient stub), so its loading spinner spins forever.
  testWidgets('image preview swipe down dismisses', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const ImagePreviewPage(
                      urls: [
                        'https://img.example/a.jpg',
                        'https://img.example/b.jpg'
                      ],
                    ),
                  ),
                );
              },
              child: const Text('open preview'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open preview'));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('1/2'), findsOneWidget);
    await tester.timedDrag(find.byType(PhotoViewGallery), const Offset(0, 300),
        const Duration(milliseconds: 300));
    // Let the dismiss animation (200ms) and the pop transition run.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('1/2'), findsNothing);
    expect(find.text('open preview'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('image preview short drag snaps back', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const ImagePreviewPage(
                        urls: ['https://img.example/a.jpg']),
                  ),
                );
              },
              child: const Text('open preview'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open preview'));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('1/1'), findsOneWidget);
    await tester.timedDrag(find.byType(PhotoViewGallery), const Offset(0, 50),
        const Duration(milliseconds: 500));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('1/1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // Step 4: the group tab has 热门 | 已收藏 segments; the favorites
  // tab is empty until a group is starred.
  testWidgets('group tab segments and empty favorites', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: _scaffolded(const GroupPage(repository: _repository)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('发现'), findsOneWidget);
    expect(find.text('热门榜'), findsOneWidget);
    expect(find.text('已收藏'), findsOneWidget);
    expect(find.text('更多小组一'), findsOneWidget);
    await tester.tap(find.text('热门榜'));
    await tester.pumpAndSettle();
    expect(find.text('后会友期'), findsOneWidget);
    await tester.tap(find.text('已收藏'));
    await tester.pumpAndSettle();
    expect(find.textContaining('还没有收藏的小组'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // Step 1: user page labels are Chinese, followers/following are
  // the right way round (fake profile: followers 120, following 80).
  testWidgets('user page shows Chinese labels and correct counts',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: _scaffolded(
          const UserPage(repository: _repository, initialUserId: '2870956'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('图书'), findsOneWidget);
    expect(find.text('电影'), findsOneWidget);
    expect(find.text('音乐'), findsOneWidget);
    expect(find.text('想读'), findsOneWidget);
    expect(find.text('在读'), findsOneWidget);
    expect(find.text('读过'), findsOneWidget);
    expect(find.text('book'), findsNothing);
    // Step 3: the header shows 粉丝 first; the interest row shows
    // the user's own comment and date.
    expect(find.text('粉丝 120 · 关注 80'), findsOneWidget);
    expect(find.text('读过，很好。'), findsOneWidget);
    expect(find.text('2026-03-21'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // Step 1: the desktop poster grid opens the subject detail now.
  testWidgets('user page desktop grid poster opens the subject',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: _scaffolded(
          const UserPage(repository: _repository, initialUserId: '2870956'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(SubjectPosterCard), findsWidgets);
    final grid = tester.widget<SliverGrid>(find.byType(SliverGrid).first);
    expect(
      (grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount)
          .crossAxisCount,
      4,
    );
    expect(
      tester.getSize(find.byType(SubjectPosterCard).first).width,
      closeTo(255.75, 1),
    );
    await tester.tap(find.byType(SubjectPosterCard).first);
    await tester.pumpAndSettle();
    expect(find.byType(SubjectPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // Step 1: a profile avatar is used instead of the initial letter.
  testWidgets('user page shows the profile avatar', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: _scaffolded(
          UserPage(repository: _AvatarRepository(), initialUserId: '2870956'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final avatar = tester.widget<CircleAvatar>(find.byType(CircleAvatar));
    expect(avatar.backgroundImage, isNotNull);
    expect(tester.takeException(), isNull);
  });

  // Step 3: with no bound id and no initialUserId, the user page
  // shows the bind guide instead of someone else's interests.
  testWidgets('user page shows the bind guide when unbound', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: _scaffolded(const UserPage(repository: _repository)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('我的公开收藏'), findsOneWidget);
    expect(find.text('绑定并查看'), findsOneWidget);
    // No interests are loaded (earlier tests may have left a
    // 'River' row in 最近查看 — that is the guide's own section).
    expect(find.text('红楼梦'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  // Step 3: binding an id from the guide loads that user's profile
  // and interests, and stores the binding in LocalLists.
  testWidgets('user page binds an id from the guide', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(() => LocalLists.instance.setMyUserId(null));
    addTearDown(() => LocalLists.instance.clearRecentUsers());
    await tester.pumpWidget(
      MaterialApp(
        home: _scaffolded(const UserPage(repository: _repository)),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '2870956');
    await tester.tap(find.text('绑定并查看'));
    await tester.pumpAndSettle();
    expect(find.text('River'), findsOneWidget);
    expect(find.text('红楼梦'), findsOneWidget);
    expect(LocalLists.instance.myUserId, '2870956');
    expect(tester.takeException(), isNull);
  });

  testWidgets('viewing another user does not replace the bound profile',
      (tester) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(() => LocalLists.instance.setMyUserId(null));
    await LocalLists.instance.setMyUserId('my-bound-id');
    final repository = _ProfileSwitchRepo();
    await tester.pumpWidget(
      MaterialApp(
        home: _scaffolded(
            UserPage(repository: repository, initialUserId: 'first-viewed-id')),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('查看其他用户'));
    await tester.pumpAndSettle();
    expect(find.text('查看其他用户'), findsNWidgets(2));
    await tester.enterText(find.byType(TextField), 'other-user-id');
    await tester.tap(find.widgetWithText(FilledButton, '查看'));
    await tester.pumpAndSettle();

    expect(repository.requestedUserIds, contains('other-user-id'));
    expect(LocalLists.instance.myUserId, 'my-bound-id');
    expect(find.text('用户 other-user-id'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // Step 3: switching back to a visited (type, status) tab reuses
  // the cache instead of fetching again.
  testWidgets('user page caches interests per type and status', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final repository = _CountingRepository();
    await tester.pumpWidget(
      MaterialApp(
        home: _scaffolded(
          UserPage(repository: repository, initialUserId: '2870956'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(repository.interestsCalls, 1);
    await tester.tap(find.text('电影'));
    await tester.pumpAndSettle();
    expect(repository.interestsCalls, 2);
    await tester.tap(find.text('图书'));
    await tester.pumpAndSettle();
    expect(repository.interestsCalls, 2);
    expect(tester.takeException(), isNull);
  });
}

/// Counts how often the two refetch-prone calls run, so the task-1
/// tests can tell a rebuild from a re-fetch. Extends the fake
/// repository instead of touching lib/data (forbidden by the plan).
class _CountingRepository extends FakeDoubanRepository {
  int homeSectionsCalls = 0;
  int topicCalls = 0;
  int hotGroupsCalls = 0;
  int interestsCalls = 0;

  @override
  Future<List<HomeSection>> fetchHomeSections() {
    homeSectionsCalls++;
    return super.fetchHomeSections();
  }

  @override
  Future<TopicDetail> fetchTopic(String topicId) {
    topicCalls++;
    return super.fetchTopic(topicId);
  }

  @override
  Future<List<SearchGroup>> fetchHotGroups() {
    hotGroupsCalls++;
    return super.fetchHotGroups();
  }

  @override
  Future<InterestListResult> fetchInterests(
    String userId,
    String type,
    String status, {
    int start = 0,
    int count = 50,
  }) {
    interestsCalls++;
    return super
        .fetchInterests(userId, type, status, start: start, count: count);
  }
}

class _DeferredSubjectsRepo extends FakeDoubanRepository {
  final result = Completer<SearchSubjectsResult>();

  @override
  Future<SearchSubjectsResult> fetchSearchSubjects(String query,
          {String? type, int start = 0, int count = 20}) =>
      result.future;
}

class _EmptySubjectsRepo extends FakeDoubanRepository {
  @override
  Future<SearchSubjectsResult> fetchSearchSubjects(String query,
          {String? type, int start = 0, int count = 20}) async =>
      const SearchSubjectsResult();
}

class _RetrySubjectsRepo extends FakeDoubanRepository {
  var calls = 0;

  @override
  Future<SearchSubjectsResult> fetchSearchSubjects(String query,
      {String? type, int start = 0, int count = 20}) async {
    calls++;
    if (calls == 1) throw StateError('offline');
    return const SearchSubjectsResult(
      items: [Subject(id: 'retry', type: 'movie', title: '重试后找到')],
      total: 1,
    );
  }
}

class _ProfileSwitchRepo extends FakeDoubanRepository {
  final requestedUserIds = <String>[];

  @override
  Future<UserProfile> fetchUser(String id) async {
    requestedUserIds.add(id);
    return UserProfile(
      id: id,
      name: '用户 $id',
      followersCount: 0,
      followingCount: 0,
    );
  }
}

/// Step 3: a repository whose topic never resolves, so the
/// skeleton stays on screen.
class _NeverTopicRepo extends FakeDoubanRepository {
  @override
  Future<TopicDetail> fetchTopic(String topicId) =>
      Completer<TopicDetail>().future;
}

/// Step 3: a repository whose first topic fetch fails, then
/// succeeds, so the retry button can be exercised.
class _FlakyTopicRepo extends FakeDoubanRepository {
  var _failed = false;

  @override
  Future<TopicDetail> fetchTopic(String topicId) async {
    if (!_failed) {
      _failed = true;
      throw StateError('boom');
    }
    return super.fetchTopic(topicId);
  }
}

/// Step 1: the fake profile has no avatar, so the avatar branch is
/// covered with a repository that returns one.
class _AvatarRepository extends FakeDoubanRepository {
  @override
  Future<UserProfile> fetchUser(String id) async => const UserProfile(
        id: '2870956',
        name: 'River',
        avatar:
            'https://img3.doubanio.com/view/photo/m_ratio_poster/public/p2930565623.jpg',
        followersCount: 120,
        followingCount: 80,
      );
}

/// The footer auto-loads continuously on both desktop and mobile.
class _FooterHarness extends StatefulWidget {
  const _FooterHarness();

  @override
  State<_FooterHarness> createState() => _FooterHarnessState();
}

class _FooterHarnessState extends State<_FooterHarness> {
  int loads = 0;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: LoadMoreFooter(
          countText: '已加载 $loads',
          canLoadMore: () => true,
          onLoadMore: () => setState(() => loads++),
        ),
      ),
    );
  }
}
