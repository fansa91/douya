import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'breakpoints.dart';
import '../data/cities.dart';
import '../data/repository.dart';
import '../models/models.dart';
import 'faceted_view.dart';
import 'landing_page.dart';
import 'showing_filter.dart';
import 'subject_page.dart';
import 'widgets.dart';

/// The 推荐 category view: the recommendation sections that used to
/// live on the Discover page, stacked vertically. Each section is a
/// horizontal poster row; its 更多 button switches Browse itself to
/// that section's category/filter (no extra page is pushed).
///
/// Stateful so the sections future is created once in initState:
/// as a StatelessWidget it was created in build, and the shell's
/// LayoutBuilder rebuilds the whole tab on every resize, so every
/// window drag re-fetched the sections and flashed the spinner.
class _RecommendSections extends StatefulWidget {
  const _RecommendSections({
    required this.repository,
    required this.onOpenSection,
    required this.onOpenSubject,
  });

  final DoubanRepository repository;
  final void Function(HomeSection section) onOpenSection;
  final void Function(Subject subject) onOpenSubject;

  @override
  State<_RecommendSections> createState() => _RecommendSectionsState();
}

class _RecommendSectionsState extends State<_RecommendSections> {
  late Future<List<HomeSection>> _future = widget.repository.fetchHomeSections();

  @override
  void didUpdateWidget(covariant _RecommendSections oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.repository != widget.repository) {
      _future = widget.repository.fetchHomeSections();
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<HomeSection>>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const LoadingList();
        }
        if (snapshot.hasError) {
          return EmptyState(message: '加载失败：${snapshot.error}');
        }
        final sections = snapshot.data ?? const [];
        if (sections.isEmpty) return const EmptyState(message: '暂无推荐内容');
        // No own CenteredWidth: the outer build already centers.
        // Card width follows the window; the row height is the
        // 2:3 cover plus the title/rating text and room for the
        // scrollbar.
        return LayoutBuilder(builder: (context, c) {
          final cardW = c.maxWidth < 600 ? 120.0 : c.maxWidth < 1200 ? 140.0 : 160.0;
          final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
          final rowH = cardW * 1.5 + 8 + 2 + 2 * 20 * scale + 8;
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              for (final section in sections) ...[
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        section.title,
                        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                      ),
                    ),
                    TextButton(
                      onPressed: () => widget.onOpenSection(section),
                      child: const Text('更多 >'),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                SizedBox(
                  height: rowH,
                  // HScrollRow: mouse drag + desktop scrollbar + arrows.
                  // The global scroll behavior (main.dart) covers drag
                  // for plain rows too, but the arrows and scrollbar
                  // live here. No own padding: the outer ListView
                  // already pads 16.
                  child: HScrollRow(
                    spacing: 12,
                    children: [
                      for (final item in section.items)
                        SizedBox(
                          width: cardW,
                          child: SubjectPosterCard(
                            subject: item,
                            onTap: () => widget.onOpenSubject(item),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
              ],
            ],
          );
        });
      },
    );
  }
}

/// Browse by category + filter, paged. "正在热映" is a movie filter here,
/// not on the home page. Switching category/filter resets the list;
/// scrolling near the bottom auto-loads more until items reach the
/// API total (LoadMoreFooter, no button).
class BrowsePage extends StatefulWidget {
  const BrowsePage({super.key, required this.repository, this.initialCategory, this.initialFilter});

  final DoubanRepository repository;
  final String? initialCategory;
  final String? initialFilter;

  @override
  State<BrowsePage> createState() => _BrowsePageState();
}

class _BrowsePageState extends State<BrowsePage> {
  static const _categories = ['recommend', 'movie', 'tv', 'book', 'music', 'show'];

  late String _category;
  late String _filter;
  List<Subject> _items = [];
  int _total = 0;
  bool _loading = true;
  bool _loadingMore = false;
  bool _loadMoreFailed = false;
  String? _error;

  /// Showing (movie/正在热映) filter state. The city is persisted
  /// (SharedPreferences) and restored on start; the other filters
  /// live only for this page session.
  ShowingFilters _showing = const ShowingFilters();

  /// Sequence of the currently valid request: bumping it in _load
  /// invalidates every in-flight request, so a slow old response
  /// can never overwrite a newer list.
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _category = _categories.contains(widget.initialCategory) ? widget.initialCategory! : 'recommend';
    if (_category == 'recommend') {
      // The 推荐 category renders the sections view, which drives
      // its own fetchHomeSections; there is no filter or list load.
      _filter = '';
      _loading = false;
      return;
    }
    final filters = browseFilters[_category]!;
    _filter = filters.any((f) => f.id == widget.initialFilter) ? widget.initialFilter! : filters.first.id;
    _initShowing();
  }

  /// Restores the saved showing city, then loads the list. The
  /// first load waits for the city so a saved city goes straight
  /// to the city list instead of flashing the national list.
  Future<void> _initShowing() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getInt('showing_city_id');
      if (saved != null && showingCityById(saved) != null) {
        _showing = _showing.copyWith(cityId: saved);
      }
    } catch (_) {
      // Storage failure: fall back to no city (national list).
    }
    if (!mounted) return;
    _load();
  }

  Future<void> _load() async {
    final seq = ++_seq; // any older request is invalid from here on
    // The 推荐 category, the 多维筛选 filter and the 找片 filter do
    // not use fetchBrowse at all; they render their own views, which
    // drive their own searches.
    if (_category == 'recommend' || _filter == 'filter' || _filter == 'landing') {
      setState(() {
        _loading = false;
        _error = null;
        _items = [];
        _total = 0;
        _loadingMore = false;
        _loadMoreFailed = false;
      });
      return;
    }
    // Showing with a city: the Rexxar showing endpoint, all pages
    // up front (the list is small), then the client-side area
    // filter. Without a city the existing national list is used.
    if (_category == 'movie' && _filter == 'showing' && _showing.cityId != null) {
      return _loadShowing(seq);
    }
    setState(() {
      _loading = true;
      _error = null;
      _items = [];
      _total = 0;
      _loadingMore = false;
      _loadMoreFailed = false;
    });
    try {
      final result = await widget.repository.fetchBrowse(_category, _filter, start: 0, count: 20);
      if (!mounted || seq != _seq) return;
      setState(() {
        _items = result.items;
        _total = result.total;
        _loading = false;
      });
    } catch (e) {
      debugPrint('browse load failed: $e');
      if (!mounted || seq != _seq) return;
      // No finally block: an old request must not be able to turn
      // _loading back off after a newer one started.
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  /// Loads every page of the city showing list, then applies the
  /// client-side area filter. All pages are fetched because the
  /// filtered count ("共 N 部") is only exact on the full set, and
  /// the list is small (at most ~86 films, ~5 pages).
  Future<void> _loadShowing(int seq) async {
    setState(() {
      _loading = true;
      _error = null;
      _items = [];
      _total = 0;
      _loadingMore = false;
      _loadMoreFailed = false;
    });
    try {
      var all = <Subject>[];
      var total = 0;
      var start = 0;
      while (true) {
        final page = await widget.repository.fetchMovieShowing(
          sort: _showing.sort,
          playable: _showing.playable,
          scoreRange: _showing.scoreRange,
          locId: _showing.cityId!,
          start: start,
          count: 20,
        );
        if (!mounted || seq != _seq) return;
        total = page.total;
        all = [...all, ...page.items];
        start += page.items.length;
        if (page.items.isEmpty || all.length >= total) break;
      }
      final filtered = all.where((s) => subjectMatchesArea(s, _showing.area)).toList();
      if (!mounted || seq != _seq) return;
      setState(() {
        _items = filtered;
        _total = filtered.length;
        _loading = false;
      });
    } catch (e) {
      debugPrint('showing load failed: $e');
      if (!mounted || seq != _seq) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  /// Applies a showing filter change: updates the state, persists
  /// the city, and reloads. The city is the only filter stored.
  Future<void> _applyShowing(ShowingFilters next) async {
    final cityChanged = next.cityId != _showing.cityId;
    setState(() => _showing = next);
    if (cityChanged) {
      try {
        final prefs = await SharedPreferences.getInstance();
        if (next.cityId == null) {
          await prefs.remove('showing_city_id');
        } else {
          await prefs.setInt('showing_city_id', next.cityId!);
        }
      } catch (_) {
        // Storage failure: the city still works for this session.
      }
      if (!mounted) return;
    }
    _load();
  }

  Future<void> _loadMore() async {
    // Showing with a city loads every page up front, so there is
    // nothing more to load.
    if (_category == 'movie' && _filter == 'showing' && _showing.cityId != null) return;
    if (_loadingMore || _items.length >= _total) return;
    final seq = _seq;
    setState(() {
      _loadingMore = true;
      _loadMoreFailed = false;
    });
    try {
      final result = await widget.repository.fetchBrowse(_category, _filter, start: _items.length, count: 20);
      if (!mounted || seq != _seq) return; // category changed meanwhile: drop it
      setState(() {
        _items = [..._items, ...result.items];
        if (result.total > 0) _total = result.total;
        // An empty page with items still outstanding means the
        // list is exhausted; without this the auto-load footer
        // below would re-trigger forever.
        if (result.items.isEmpty) _total = _items.length;
        _loadingMore = false;
      });
    } catch (e) {
      debugPrint('browse loadMore failed: $e');
      if (!mounted || seq != _seq) return;
      // No SnackBar: the footer's retry button takes over.
      setState(() {
        _loadingMore = false;
        _loadMoreFailed = true;
      });
    }
  }

  void _selectCategory(String category) {
    if (category == _category) return;
    setState(() {
      _category = category;
      _filter = category == 'recommend' ? '' : browseFilters[category]!.first.id;
    });
    _load();
  }

  /// A section's 更多 button: switch Browse itself to that section's
  /// category/filter instead of pushing another page.
  void _openSection(HomeSection section) {
    setState(() {
      _category = section.category;
      _filter = section.filter;
    });
    _load();
  }

  void _selectFilter(String filter) {
    if (filter == _filter) return;
    setState(() => _filter = filter);
    _load();
  }

  void _openSubject(Subject subject) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SubjectPage(repository: widget.repository, type: subject.type, id: subject.id),
      ),
    );
  }

  static const _pad = 16.0;

  @override
  Widget build(BuildContext context) {
    final filters = browseFilters[_category]!;
    final facet = filters.any((f) => f.id == 'filter');
    final listFilters = filters.where((f) => f.id != 'filter').toList();
    return CenteredWidth(
      maxWidth: Breakpoints.gridMaxWidth,
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(_pad, 16, _pad, 4),
          child: HScrollRow(children: [
            for (final c in _categories)
              ChoiceChip(
                label: Text(browseCategoryLabels[c]!),
                selected: _category == c,
                onSelected: (_) => _selectCategory(c),
              ),
          ]),
        ),
        if (_category != 'recommend')
          Padding(
            padding: const EdgeInsets.fromLTRB(_pad, 4, _pad, 8),
            child: Row(children: [
              Expanded(
                child: HScrollRow(children: [
                  for (final f in listFilters)
                    ChoiceChip(
                      label: Text(f.label),
                      selected: _filter == f.id,
                      onSelected: (_) => _selectFilter(f.id),
                    ),
                ]),
              ),
              if (facet) ...[
                // The 找片 entry (movie/tv only: those are the
                // categories with a landing) sits before the faceted
                // filter, pinned at the right end of the row instead
                // of scrolling away with the other chips.
                const SizedBox(width: 8),
                ChoiceChip(
                  avatar: const Icon(Icons.explore_outlined, size: 18),
                  label: const Text('找片'),
                  selected: _filter == 'landing',
                  onSelected: (_) => _selectFilter('landing'),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  avatar: const Icon(Icons.tune, size: 18),
                  label: const Text('多维筛选'),
                  selected: _filter == 'filter',
                  onSelected: (_) => _selectFilter('filter'),
                ),
              ],
            ]),
          ),
        // Showing filter bar (movie/正在热映 only). Without a city
        // the existing national list is shown with a prompt; with
        // one, the city list is filtered by the bar.
        if (_category == 'movie' && _filter == 'showing')
          LayoutBuilder(builder: (context, c) {
            final compact = Breakpoints.of(c.maxWidth) == WindowSize.compact;
            return Padding(
              padding: const EdgeInsets.fromLTRB(_pad, 0, _pad, 8),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (_showing.cityId == null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      '选择城市查看本地热映并筛选',
                      style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
                    ),
                  ),
                ShowingFilterBar(
                  filters: _showing,
                  compact: compact,
                  total: _total,
                  onChanged: _applyShowing,
                ),
              ]),
            );
          }),
        Expanded(child: _body()),
      ]),
    );
  }

  Widget _body() {
    if (_category == 'recommend') {
      return _RecommendSections(
          repository: widget.repository,
          onOpenSection: _openSection,
          onOpenSubject: _openSubject);
    }
    if (_filter == 'filter') {
      return FacetedView(
          key: ValueKey(_category),
          repository: widget.repository,
          endpoint: _category);
    }
    if (_filter == 'landing') {
      return LandingPage(
          key: ValueKey('landing-$_category'),
          repository: widget.repository,
          endpoint: _category);
    }
    if (_loading) return const LoadingList();
    if (_error != null) return RetryState(message: '加载失败', onRetry: _load);
    if (_items.isEmpty) return const EmptyState(message: '该分类暂无内容');

    final hasMore = _total > 0 && _items.length < _total;
    final footer = LoadMoreFooter(
      countText: _total > 0 ? '已加载 ${_items.length} / $_total' : null,
      failed: _loadMoreFailed,
      loading: _loadingMore,
      canLoadMore: () => !_loadingMore && hasMore,
      onLoadMore: _loadMore,
    );

    return LayoutBuilder(builder: (context, c) {
      if (Breakpoints.of(c.maxWidth) == WindowSize.compact) {
        return ListView.builder(
          itemCount: _items.length + 1,
          itemBuilder: (_, i) => i >= _items.length
              ? footer
              : SubjectRow(subject: _items[i], onTap: () => _openSubject(_items[i])),
        );
      }
      return CustomScrollView(slivers: [
        SliverLayoutBuilder(builder: (context, sc) {
          final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
          final spec = PosterGridSpec.fit(sc.crossAxisExtent - _pad * 2, scale);
          return SliverPadding(
            padding: const EdgeInsets.fromLTRB(_pad, 8, _pad, 16),
            sliver: SliverGrid.builder(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: spec.columns,
                mainAxisSpacing: PosterGridSpec.gap,
                crossAxisSpacing: PosterGridSpec.gap,
                mainAxisExtent: spec.cellHeight, // the cover area is exactly 2:3
              ),
              itemCount: _items.length,
              itemBuilder: (_, i) => SubjectPosterCard(
                  subject: _items[i], onTap: () => _openSubject(_items[i])),
            ),
          );
        }),
        SliverToBoxAdapter(child: footer),
      ]);
    });
  }
}
