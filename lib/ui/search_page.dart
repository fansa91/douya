import 'dart:async';

import 'package:flutter/material.dart';

import '../api/deep_link.dart';
import '../data/repository.dart';
import '../data/settings.dart';
import '../models/models.dart';
import 'breakpoints.dart';
import 'group_topics_view.dart';
import 'subject_page.dart';
import 'topic_detail_view.dart';
import 'user_page.dart';
import 'widgets.dart';

/// Search page, modeled on c001apk's search flow but with douya's
/// verified Frodo endpoints:
/// - empty query: hot search (Frodo /search/hots) + history chips
/// - typing (300 ms debounce): Frodo /search/suggestion words + cards
/// - submit: tabs for subjects / content / groups / users, each with
///   API-backed load-more pagination.
/// Never use Frodo /search: it returns 403 code 103 for guests.
class SearchPage extends StatefulWidget {
  const SearchPage({super.key, required this.repository});

  final DoubanRepository repository;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage>
    with SingleTickerProviderStateMixin {
  static const _searchPageSize = 20;
  final _controller = TextEditingController();
  final _scrollController = ScrollController();
  late final _tabController = TabController(length: 4, vsync: this);
  Timer? _debounce;
  List<String> _suggestWords = const [];
  List<Subject> _suggestSubjects = const [];
  List<Subject> _hots = const [];
  bool _hotsLoaded = false;

  /// Hot search board (primary hot list). The old Frodo hots are only
  /// the fallback, loaded when the board fails or comes back empty.
  List<HotSearchBoardItem> _board = const [];
  bool _boardLoaded = false;
  bool _boardExpanded = false;

  String? _submitted;
  int _tab = 0;
  String? _selectedType;
  SearchSubjectsResult? _subjectsResult;
  List<Subject> _subjects = const [];
  int _subjectsStart = 0;
  bool _loadingMore = false;
  bool _loading = false;
  bool _tabLoaded = false;
  int _requestId = 0;
  List<SearchContentItem> _contents = const [];
  int _contentsStart = 0;
  bool _contentsHasMore = false;
  bool _contentsLoaded = false;
  SearchGroupResult? _groupsResult;
  int _groupsStart = 0;
  bool _groupsHasMore = false;
  bool _groupsLoaded = false;
  List<SearchUser> _users = const [];
  int _usersStart = 0;
  bool _usersHasMore = false;
  bool _usersLoaded = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _loadBoard();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    _scrollController.dispose();
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _loadBoard() async {
    try {
      final board = await widget.repository.fetchHotSearchBoard();
      if (mounted) setState(() => _board = board);
    } catch (_) {
      // The board is a nice-to-have; the old hot-search chips below
      // are the fallback.
    } finally {
      if (mounted) setState(() => _boardLoaded = true);
    }
    if (_board.isEmpty) _loadHots();
  }

  Future<void> _loadHots() async {
    try {
      final hots = await widget.repository.fetchSearchHots();
      if (mounted) setState(() => _hots = hots);
    } catch (_) {
      // Hot search is a nice-to-have; an empty list is fine.
    } finally {
      if (mounted) setState(() => _hotsLoaded = true);
    }
  }

  /// Handles a hot-board deep link through the shared parser: a
  /// search link runs the search with its keyword; a subject link
  /// opens the subject page. Anything else is ignored (no dead
  /// button).
  void _openBoardLink(HotSearchBoardItem item) {
    final link = parseDeepLink(item.uri);
    if (link is SearchLink) {
      _controller.text = link.keyword;
      _submit(link.keyword);
    } else if (link is SubjectLink) {
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (context) => SubjectPage(
              repository: widget.repository, type: link.type, id: link.id),
        ),
      );
    }
  }

  void _onScroll() {
    if (_submitted == null || _loading || _loadingMore || _error != null) {
      return;
    }
    if (!_scrollController.hasClients || !_hasMoreForTab(_tab)) return;
    if (_scrollController.position.pixels <
        _scrollController.position.maxScrollExtent - 200) {
      return;
    }
    if (_tab == 0) {
      _loadSubjectsPage(append: true);
    } else {
      _loadSearchPage(_tab, append: true);
    }
  }

  bool _hasMoreForTab(int tab) => switch (tab) {
        0 =>
          _subjectsResult != null && _subjects.length < _subjectsResult!.total,
        1 => _contentsHasMore,
        2 => _groupsHasMore,
        _ => _usersHasMore,
      };

  Future<void> _onChanged(String value) async {
    _debounce?.cancel();
    if (value.isEmpty) {
      setState(() {
        _suggestWords = const [];
        _suggestSubjects = const [];
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 300), () async {
      try {
        final result = await widget.repository.fetchSearchSuggestion(value);
        if (mounted) {
          setState(() {
            _suggestWords = result.words;
            _suggestSubjects = result.subjects;
          });
        }
      } catch (_) {
        // Suggest degrades silently, like the Web suggest before it.
      }
    });
  }

  Future<void> _submit(String value) async {
    final query = value.trim();
    if (query.isEmpty) return;
    _debounce?.cancel();
    SettingsStore.instance.addSearchHistory(query);
    _tabController.index = 0;
    setState(() {
      _submitted = query;
      _tab = 0;
      _selectedType = null;
      _subjectsResult = null;
      _subjects = const [];
      _subjectsStart = 0;
      _tabLoaded = false;
      _contents = const [];
      _contentsStart = 0;
      _contentsHasMore = false;
      _contentsLoaded = false;
      _groupsResult = null;
      _groupsStart = 0;
      _groupsHasMore = false;
      _groupsLoaded = false;
      _users = const [];
      _usersStart = 0;
      _usersHasMore = false;
      _usersLoaded = false;
      _error = null;
    });
    await _loadTab(0);
  }

  Future<void> _loadTab(int tab) async {
    final query = _submitted;
    if (query == null) return;
    final requestId = ++_requestId;
    if (_tabController.index != tab) _tabController.index = tab;
    final alreadyLoaded = switch (tab) {
      1 => _contentsLoaded,
      2 => _groupsLoaded,
      3 => _usersLoaded,
      _ => false,
    };
    setState(() {
      _tab = tab;
      _loading = !alreadyLoaded;
      _loadingMore = false;
      _tabLoaded = alreadyLoaded;
      _error = null;
    });
    if (alreadyLoaded) return;
    try {
      switch (tab) {
        case 0:
          await _loadSubjectsPage(requestId: requestId);
        case 1:
          await _loadSearchPage(tab, requestId: requestId);
        case 2:
          await _loadSearchPage(tab, requestId: requestId);
        case 3:
          await _loadSearchPage(tab, requestId: requestId);
      }
      if (mounted && requestId == _requestId && tab != 0) {
        setState(() => _tabLoaded = true);
      }
    } catch (e) {
      if (mounted && requestId == _requestId) setState(() => _error = '$e');
    } finally {
      if (mounted && requestId == _requestId) setState(() => _loading = false);
    }
  }

  Future<void> _loadSearchPage(
    int tab, {
    bool append = false,
    int? requestId,
  }) async {
    final query = _submitted;
    if (query == null || tab == 0) return;
    final loadId = requestId ?? ++_requestId;
    final start = switch (tab) {
      1 => append ? _contentsStart : 0,
      2 => append ? _groupsStart : 0,
      _ => append ? _usersStart : 0,
    };
    setState(() {
      if (append) {
        _loadingMore = true;
        _error = null;
      } else {
        _loading = true;
        _tabLoaded = false;
        _error = null;
      }
    });
    try {
      switch (tab) {
        case 1:
          final page = await widget.repository.fetchSearchContent(
            query,
            start: start,
            count: _searchPageSize,
          );
          if (!mounted || loadId != _requestId) return;
          setState(() {
            _contents =
                append ? _appendContent(_contents, page.items) : page.items;
            _contentsStart = start + _searchPageSize;
            _contentsHasMore = _pageHasMore(
              total: page.total,
              nextStart: _contentsStart,
              returnedCount: page.items.length,
            );
            _contentsLoaded = true;
            if (!append) _tabLoaded = true;
          });
        case 2:
          final page = await widget.repository.fetchSearchGroups(
            query,
            start: start,
            count: _searchPageSize,
          );
          if (!mounted || loadId != _requestId) return;
          setState(() {
            final old = append ? _groupsResult : null;
            _groupsResult = SearchGroupResult(
              groups: _appendGroups(old?.groups ?? const [], page.groups),
              topics: _appendContent(old?.topics ?? const [], page.topics),
              groupsTotal: page.groupsTotal,
              topicsTotal: page.topicsTotal,
            );
            _groupsStart = start + _searchPageSize;
            final total = page.groupsTotal > page.topicsTotal
                ? page.groupsTotal
                : page.topicsTotal;
            final returnedCount = page.groups.length > page.topics.length
                ? page.groups.length
                : page.topics.length;
            _groupsHasMore = _pageHasMore(
              total: total,
              nextStart: _groupsStart,
              returnedCount: returnedCount,
            );
            _groupsLoaded = true;
            if (!append) _tabLoaded = true;
          });
        case 3:
          final page = await widget.repository.fetchSearchUsers(
            query,
            start: start,
            count: _searchPageSize,
          );
          if (!mounted || loadId != _requestId) return;
          setState(() {
            _users = append ? _appendUsers(_users, page.users) : page.users;
            _usersStart = start + _searchPageSize;
            _usersHasMore = _pageHasMore(
              total: page.total,
              nextStart: _usersStart,
              returnedCount: page.users.length,
            );
            _usersLoaded = true;
            if (!append) _tabLoaded = true;
          });
      }
    } catch (e) {
      if (mounted && loadId == _requestId) setState(() => _error = '$e');
    } finally {
      if (mounted && loadId == _requestId) {
        setState(() {
          if (append) {
            _loadingMore = false;
          } else {
            _loading = false;
          }
        });
      }
    }
  }

  bool _pageHasMore({
    required int total,
    required int nextStart,
    required int returnedCount,
  }) {
    if (returnedCount == 0) return false;
    return total > 0 ? nextStart < total : returnedCount >= _searchPageSize;
  }

  List<SearchContentItem> _appendContent(
    List<SearchContentItem> current,
    List<SearchContentItem> next,
  ) {
    final seen = current
        .where((item) => item.id.isNotEmpty)
        .map((item) => '${item.targetType}|${item.id}')
        .toSet();
    return [
      ...current,
      ...next.where((item) =>
          item.id.isEmpty || seen.add('${item.targetType}|${item.id}')),
    ];
  }

  List<SearchGroup> _appendGroups(
    List<SearchGroup> current,
    List<SearchGroup> next,
  ) {
    final seen =
        current.map((group) => group.id).where((id) => id.isNotEmpty).toSet();
    return [
      ...current,
      ...next.where((group) => group.id.isEmpty || seen.add(group.id)),
    ];
  }

  List<SearchUser> _appendUsers(
    List<SearchUser> current,
    List<SearchUser> next,
  ) {
    final seen =
        current.map((user) => user.id).where((id) => id.isNotEmpty).toSet();
    return [
      ...current,
      ...next.where((user) => user.id.isEmpty || seen.add(user.id)),
    ];
  }

  Future<void> _loadSubjectsPage({bool append = false, int? requestId}) async {
    final query = _submitted;
    if (query == null) return;
    final loadId = requestId ?? ++_requestId;
    final start = append ? _subjectsStart : 0;
    setState(() {
      if (append) {
        _loadingMore = true;
      } else {
        _loading = true;
        _tabLoaded = false;
        _error = null;
      }
    });
    try {
      final result = await widget.repository.fetchSearchSubjects(
        query,
        type: _selectedType,
        start: start,
        count: 20,
      );
      if (!mounted || loadId != _requestId) return;
      setState(() {
        // A type-filtered response carries types: [], so keep the
        // previous type chips instead of dropping them.
        final types = result.types.isNotEmpty
            ? result.types
            : (_subjectsResult?.types ?? result.types);
        _subjectsResult = SearchSubjectsResult(
            types: types, items: result.items, total: result.total);
        _subjects = append ? [..._subjects, ...result.items] : result.items;
        _subjectsStart = start + result.items.length;
        if (!append) _tabLoaded = true;
      });
    } catch (e) {
      if (mounted && loadId == _requestId) setState(() => _error = '$e');
    } finally {
      if (mounted && loadId == _requestId) {
        setState(() {
          if (append) {
            _loadingMore = false;
          } else {
            _loading = false;
          }
        });
      }
    }
  }

  void _selectType(String? type) {
    if (type == _selectedType) return;
    setState(() {
      _selectedType = type;
      _subjects = const [];
      _subjectsStart = 0;
      _tabLoaded = false;
    });
    _loadSubjectsPage();
  }

  bool get _hasCurrentTabResults => switch (_tab) {
        0 => _subjects.isNotEmpty,
        1 => _contents.isNotEmpty,
        2 => _groupsResult != null,
        _ => _users.isNotEmpty,
      };

  Future<void> _retryCurrentTab() async {
    if (_hasCurrentTabResults && _hasMoreForTab(_tab)) {
      if (_tab == 0) {
        await _loadSubjectsPage(append: true);
      } else {
        await _loadSearchPage(_tab, append: true);
      }
    } else {
      await _loadTab(_tab);
    }
  }

  Widget _tabContent(Widget content, {required bool hasResults}) {
    if (!hasResults && _loading) return const LoadingList();
    if (!hasResults && _error != null) {
      return RetryState(
        message: '搜索失败，请检查网络后重试。',
        onRetry: _retryCurrentTab,
      );
    }
    if (!hasResults && !_tabLoaded) return const LoadingList();
    return content;
  }

  void _openSubject(Subject subject) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SubjectPage(
            repository: widget.repository, type: subject.type, id: subject.id),
      ),
    );
  }

  bool _canOpenContent(SearchContentItem item) {
    if (item.id.trim().isEmpty) return false;
    return const {
      'topic',
      'group_topic',
      'group',
      'user',
      'movie',
      'tv',
      'book',
      'music',
    }.contains(item.targetType.trim().toLowerCase());
  }

  void _openContent(SearchContentItem item) {
    if (!_canOpenContent(item)) return;
    final id = item.id.trim();
    switch (item.targetType.trim().toLowerCase()) {
      case 'topic':
      case 'group_topic':
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => TopicDetailPage(
              repository: widget.repository,
              topicId: id,
            ),
          ),
        );
        return;
      case 'group':
        _openGroup(id, item.title);
        return;
      case 'user':
        _openUser(id, item.title);
        return;
      case 'movie':
      case 'tv':
      case 'book':
      case 'music':
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => SubjectPage(
              repository: widget.repository,
              type: item.targetType.trim().toLowerCase(),
              id: id,
            ),
          ),
        );
        return;
    }
  }

  void _openGroup(String id, String name) {
    if (id.trim().isEmpty) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => GroupTopicsPage(
          repository: widget.repository,
          groupId: id,
          groupName: name,
        ),
      ),
    );
  }

  void _openTopic(SearchContentItem topic) {
    if (topic.id.trim().isEmpty) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => TopicDetailPage(
          repository: widget.repository,
          topicId: topic.id.trim(),
        ),
      ),
    );
  }

  void _openUser(String id, String name) {
    if (id.trim().isEmpty) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(title: Text(name)),
          body: UserPage(
            repository: widget.repository,
            initialUserId: id.trim(),
          ),
        ),
      ),
    );
  }

  Widget _chipSection(
      String title, List<String> items, void Function(String) onTap,
      {Widget? trailing}) {
    if (items.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Row(
            children: [
              Expanded(
                  child: Text(title,
                      style: const TextStyle(fontWeight: FontWeight.bold))),
              if (trailing != null) trailing,
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final item in items)
                ActionChip(label: Text(item), onPressed: () => onTap(item)),
            ],
          ),
        ),
      ],
    );
  }

  /// Hot search board: ranked rows (rank, name, heat score). Mobile
  /// shows the first 10 with a "查看全部" expander; desktop shows all
  /// in two columns. The trend flag is not rendered: its meaning is
  /// unverified (see HotSearchBoardItem).
  Widget _boardSection() {
    final compact =
        Breakpoints.of(MediaQuery.sizeOf(context).width) == WindowSize.compact;
    final shown =
        compact && !_boardExpanded && _board.length > 10 ? 10 : _board.length;
    final rows = [for (var i = 0; i < shown; i++) _boardRow(_board[i], i + 1)];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Text('热搜榜', style: TextStyle(fontWeight: FontWeight.bold)),
        ),
        if (compact)
          ...rows
        else
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                  child: Column(
                      children: rows.sublist(0, (rows.length + 1) ~/ 2))),
              Expanded(
                  child:
                      Column(children: rows.sublist((rows.length + 1) ~/ 2))),
            ],
          ),
        if (compact && !_boardExpanded && _board.length > 10)
          Center(
            child: TextButton(
              onPressed: () => setState(() => _boardExpanded = true),
              child: Text('查看全部（${_board.length} 条）'),
            ),
          ),
      ],
    );
  }

  Widget _boardRow(HotSearchBoardItem item, int rank) {
    final colorScheme = Theme.of(context).colorScheme;
    final top3 = rank <= 3;
    return InkWell(
      onTap: () => _openBoardLink(item),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          children: [
            SizedBox(
              width: 24,
              child: Text(
                '$rank',
                style: TextStyle(
                  fontWeight: top3 ? FontWeight.bold : FontWeight.normal,
                  color:
                      top3 ? colorScheme.primary : colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            Expanded(
                child: Text(item.name,
                    maxLines: 1, overflow: TextOverflow.ellipsis)),
            const SizedBox(width: 8),
            Text(item.scoreLabel, style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
      ),
    );
  }

  Widget _emptyState() {
    final settings = SettingsStore.instance;
    return AnimatedBuilder(
      animation: settings,
      builder: (context, _) {
        final currentHistory = settings.searchHistoryEnabled
            ? settings.searchHistory
            : const <String>[];
        return CenteredWidth(
          child: ListView(
            children: [
              if (_board.isNotEmpty) _boardSection(),
              if (_boardLoaded && _board.isEmpty && _hots.isNotEmpty)
                _chipSection(
                    '热搜',
                    _hots
                        .map((s) => s.title)
                        .where((t) => t.isNotEmpty)
                        .toList(), (title) {
                  _controller.text = title;
                  _submit(title);
                }),
              if (_boardLoaded &&
                  _hotsLoaded &&
                  _board.isEmpty &&
                  _hots.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('热搜暂不可用，输入关键词仍可搜索。'),
                ),
              _chipSection(
                '搜索历史',
                currentHistory,
                (text) {
                  _controller.text = text;
                  _submit(text);
                },
                trailing: currentHistory.isEmpty
                    ? null
                    : IconButton(
                        tooltip: '清除全部',
                        icon: const Icon(Icons.clear_all),
                        onPressed: () async {
                          final confirmed = await showDialog<bool>(
                            context: context,
                            builder: (context) => AlertDialog(
                              title: const Text('确定清除全部搜索历史？'),
                              actions: [
                                TextButton(
                                    onPressed: () =>
                                        Navigator.of(context).pop(false),
                                    child: const Text('取消')),
                                TextButton(
                                    onPressed: () =>
                                        Navigator.of(context).pop(true),
                                    child: const Text('确定')),
                              ],
                            ),
                          );
                          if (confirmed == true) {
                            SettingsStore.instance.clearSearchHistory();
                          }
                        },
                      ),
              ),
              if (currentHistory.isEmpty && _board.isEmpty && _hots.isEmpty)
                const EmptyState(message: '输入关键词，先看联想结果；回车进入完整搜索。'),
            ],
          ),
        );
      },
    );
  }

  Widget _suggestState() {
    return CenteredWidth(
      child: ListView(
        children: [
          if (_suggestWords.isNotEmpty)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final word in _suggestWords)
                    ActionChip(
                      label: Text(word),
                      onPressed: () {
                        _controller.text = word;
                        _submit(word);
                      },
                    ),
                ],
              ),
            ),
          for (final subject in _suggestSubjects)
            SubjectRow(subject: subject, onTap: () => _openSubject(subject)),
          if (_suggestWords.isEmpty && _suggestSubjects.isEmpty)
            const EmptyState(message: '没有联想结果，回车进入完整搜索。'),
        ],
      ),
    );
  }

  Widget _subjectsTab() {
    final types = _subjectsResult?.types ?? const [];
    final total = _subjectsResult?.total ?? 0;
    return Column(
      children: [
        if (types.isNotEmpty)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              children: [
                ChoiceChip(
                  label: const Text('全部'),
                  selected: _selectedType == null,
                  onSelected: (_) => _selectType(null),
                ),
                const SizedBox(width: 8),
                for (final type in types)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text('${type.typeName} ${type.total}'),
                      selected: _selectedType == type.type,
                      onSelected: (_) => _selectType(type.type),
                    ),
                  ),
              ],
            ),
          ),
        Expanded(
          child: _tabContent(
            _subjects.isEmpty
                ? EmptyState(message: total == 0 ? '没有找到条目' : '该类型下没有结果')
                : ListView.builder(
                    controller: _scrollController,
                    itemCount: _subjects.length + (_loadingMore ? 1 : 0),
                    itemBuilder: (_, i) {
                      if (i >= _subjects.length) {
                        return const Padding(
                          padding: EdgeInsets.all(16),
                          child: Center(child: CircularProgressIndicator()),
                        );
                      }
                      return SubjectRow(
                          subject: _subjects[i],
                          onTap: () => _openSubject(_subjects[i]));
                    },
                  ),
            hasResults: _subjects.isNotEmpty,
          ),
        ),
      ],
    );
  }

  Widget _resultsState() {
    const tabs = ['条目', '帖子', '小组', '用户'];
    return Column(
      children: [
        TabBar(
          controller: _tabController,
          isScrollable: true,
          tabAlignment: TabAlignment.start,
          onTap: (index) {
            if (index == _tab && _tabLoaded) return;
            _loadTab(index);
          },
          tabs: [for (final label in tabs) Tab(text: label)],
        ),
        if (_loading) const LinearProgressIndicator(),
        if (_error != null && _hasCurrentTabResults)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Row(
              children: [
                const Expanded(child: Text('加载失败，已有结果仍可查看。')),
                TextButton.icon(
                  onPressed: _retryCurrentTab,
                  icon: const Icon(Icons.refresh),
                  label: const Text('重试'),
                ),
              ],
            ),
          ),
        Expanded(
          child: CenteredWidth(
            child: switch (_tab) {
              0 => _subjectsTab(),
              1 => _tabContent(
                  _contents.isEmpty
                      ? const EmptyState(message: '没有找到帖子内容')
                      : ListView.builder(
                          controller: _scrollController,
                          itemCount: _contents.length + (_loadingMore ? 1 : 0),
                          itemBuilder: (_, i) {
                            if (i >= _contents.length) {
                              return const Padding(
                                padding: EdgeInsets.all(16),
                                child:
                                    Center(child: CircularProgressIndicator()),
                              );
                            }
                            final item = _contents[i];
                            return ListTile(
                              title: Text(item.title,
                                  maxLines: 2, overflow: TextOverflow.ellipsis),
                              subtitle: item.subtitle.isEmpty
                                  ? null
                                  : Text(item.subtitle,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis),
                              onTap: _canOpenContent(item)
                                  ? () => _openContent(item)
                                  : null,
                            );
                          },
                        ),
                  hasResults: _contents.isNotEmpty,
                ),
              2 => _tabContent(
                  _groupsResult == null ||
                          (_groupsResult!.groups.isEmpty &&
                              _groupsResult!.topics.isEmpty)
                      ? const EmptyState(message: '没有找到小组或话题')
                      : ListView(
                          controller: _scrollController,
                          children: [
                            if (_groupsResult!.groups.isNotEmpty)
                              const Padding(
                                padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
                                child: Text('小组',
                                    style:
                                        TextStyle(fontWeight: FontWeight.bold)),
                              ),
                            for (final group in _groupsResult!.groups)
                              ListTile(
                                leading: group.avatar == null
                                    ? null
                                    : CircleAvatar(
                                        backgroundImage:
                                            doubanImageProvider(group.avatar!)),
                                title: Text(group.name),
                                subtitle: Text('${group.memberCount} 成员'),
                                onTap: group.id.trim().isEmpty
                                    ? null
                                    : () => _openGroup(group.id, group.name),
                              ),
                            if (_groupsResult!.topics.isNotEmpty)
                              const Padding(
                                padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
                                child: Text('话题',
                                    style:
                                        TextStyle(fontWeight: FontWeight.bold)),
                              ),
                            for (final topic in _groupsResult!.topics)
                              ListTile(
                                title: Text(topic.title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis),
                                subtitle: topic.subtitle.isEmpty
                                    ? null
                                    : Text(topic.subtitle,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis),
                                onTap: topic.id.trim().isEmpty
                                    ? null
                                    : () => _openTopic(topic),
                              ),
                            if (_loadingMore)
                              const Padding(
                                padding: EdgeInsets.all(16),
                                child:
                                    Center(child: CircularProgressIndicator()),
                              ),
                          ],
                        ),
                  hasResults: _groupsResult != null,
                ),
              _ => _tabContent(
                  _users.isEmpty
                      ? const EmptyState(message: '没有找到用户')
                      : ListView.builder(
                          controller: _scrollController,
                          itemCount: _users.length + (_loadingMore ? 1 : 0),
                          itemBuilder: (_, i) {
                            if (i >= _users.length) {
                              return const Padding(
                                padding: EdgeInsets.all(16),
                                child:
                                    Center(child: CircularProgressIndicator()),
                              );
                            }
                            final user = _users[i];
                            return ListTile(
                              leading: user.avatar == null
                                  ? null
                                  : CircleAvatar(
                                      backgroundImage:
                                          doubanImageProvider(user.avatar!)),
                              title: Text(user.name),
                              subtitle: user.abstractText.isEmpty
                                  ? null
                                  : Text(user.abstractText,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis),
                              onTap: user.id.trim().isEmpty
                                  ? null
                                  : () => _openUser(user.id, user.name),
                            );
                          },
                        ),
                  hasResults: _users.isNotEmpty,
                ),
            },
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('搜索')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: TextField(
              controller: _controller,
              autofocus: true,
              decoration: InputDecoration(
                hintText: '搜索电影、图书、音乐…',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _controller.text.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.clear),
                        onPressed: () {
                          _controller.clear();
                          _onChanged('');
                          setState(() => _submitted = null);
                        },
                      ),
                border: const OutlineInputBorder(
                    borderRadius: BorderRadius.all(Radius.circular(999))),
              ),
              onChanged: (value) {
                setState(() {});
                _onChanged(value);
              },
              onSubmitted: _submit,
            ),
          ),
          Expanded(
            child: _submitted == null
                ? (_controller.text.isEmpty ? _emptyState() : _suggestState())
                : _resultsState(),
          ),
        ],
      ),
    );
  }
}
