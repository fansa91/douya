import 'package:douya/api/douban_client.dart';
import 'package:douya/data/fake_repository.dart';
import 'package:douya/models/models.dart';
import 'package:douya/ui/group_topics_view.dart';
import 'package:douya/ui/search_page.dart';
import 'package:douya/ui/topic_detail_view.dart';
import 'package:douya/ui/user_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _PagedSearchRepository extends FakeDoubanRepository {
  final contentStarts = <int>[];
  final groupStarts = <int>[];
  final userStarts = <int>[];

  @override
  Future<SearchContentResult> fetchSearchContent(
    String query, {
    int start = 0,
    int count = 20,
  }) async {
    contentStarts.add(start);
    final end = (start + count).clamp(0, 21);
    return SearchContentResult(
      items: [
        for (var i = start; i < end; i++)
          SearchContentItem(id: 'content-$i', title: '帖子分页$i'),
      ],
      total: 21,
    );
  }

  @override
  Future<SearchGroupResult> fetchSearchGroups(
    String query, {
    int start = 0,
    int count = 20,
  }) async {
    groupStarts.add(start);
    final end = (start + count).clamp(0, 21);
    return SearchGroupResult(
      groups: [
        for (var i = start; i < end; i++)
          SearchGroup(id: 'group-$i', name: '分页小组$i'),
      ],
      topics: [
        for (var i = start; i < end; i++)
          SearchContentItem(
            id: 'topic-$i',
            title: '分页话题$i',
            targetType: 'topic',
          ),
      ],
      groupsTotal: 21,
      topicsTotal: 21,
    );
  }

  @override
  Future<SearchUserResult> fetchSearchUsers(
    String query, {
    int start = 0,
    int count = 20,
  }) async {
    userStarts.add(start);
    final end = (start + count).clamp(0, 21);
    return SearchUserResult(
      users: [
        for (var i = start; i < end; i++)
          SearchUser(id: 'user-$i', name: '分页用户$i'),
      ],
      total: 21,
    );
  }
}

class _NavigationRepository extends FakeDoubanRepository {
  @override
  Future<SearchContentResult> fetchSearchContent(
    String query, {
    int start = 0,
    int count = 20,
  }) async =>
      const SearchContentResult(items: [
        SearchContentItem(
            id: '504122375', title: '明确话题', targetType: 'group_topic'),
        SearchContentItem(id: 'some-id', title: '类型缺失的帖子'),
      ], total: 2);

  @override
  Future<SearchGroupResult> fetchSearchGroups(
    String query, {
    int start = 0,
    int count = 20,
  }) async =>
      const SearchGroupResult(
        groups: [SearchGroup(id: '48007', name: '明确小组')],
        topics: [SearchContentItem(id: '504122375', title: '小组话题')],
        groupsTotal: 1,
        topicsTotal: 1,
      );

  @override
  Future<SearchUserResult> fetchSearchUsers(
    String query, {
    int start = 0,
    int count = 20,
  }) async =>
      const SearchUserResult(
        users: [SearchUser(id: '2870956', name: '明确用户')],
        total: 1,
      );
}

Future<void> _openSearchTab(
  WidgetTester tester,
  FakeDoubanRepository repository,
  String tab,
) async {
  await tester
      .pumpWidget(MaterialApp(home: SearchPage(repository: repository)));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField), '分页查询');
  tester.widget<TextField>(find.byType(TextField)).onSubmitted!('分页查询');
  await tester.pumpAndSettle();
  await tester.tap(find.text(tab));
  await tester.pumpAndSettle();
}

void main() {
  group('search result parsers', () {
    test('retain nested totals, explicit types, and stable target IDs', () {
      final content = RealDoubanRepository.parseSearchContent({
        'contents': {
          'total': '21',
          'items': [
            {
              'target_id': 'content-1',
              'target_type': 'group_topic',
              'target': {'id': 'nested-id', 'title': '可识别帖子'},
            },
            {
              'target': {'id': 'content-2', 'title': '未分类帖子'},
            },
          ],
        },
      });
      expect(content.total, 21);
      expect(content.items[0].id, 'content-1');
      expect(content.items[0].targetType, 'group_topic');
      expect(content.items[1].targetType, isEmpty);

      final groups = RealDoubanRepository.parseSearchGroups({
        'groups': {
          'total': 31,
          'items': [
            {
              'target_id': 'group-1',
              'target': {'name': '小组一'}
            },
          ],
        },
        'topics': {
          'total': 42,
          'items': [
            {
              'target_id': 'topic-1',
              'target': {'abstract': '话题一'}
            },
          ],
        },
      });
      expect(groups.groupsTotal, 31);
      expect(groups.groups.single.id, 'group-1');
      expect(groups.topicsTotal, 42);
      expect(groups.topics.single.id, 'topic-1');
      expect(groups.topics.single.targetType, 'topic');

      final users = RealDoubanRepository.parseSearchUsers({
        'total': 51,
        'items': [
          {
            'target_id': 'user-1',
            'target': {'name': '用户一'},
          },
        ],
      });
      expect(users.total, 51);
      expect(users.users.single.id, 'user-1');
    });
  });

  group('search pagination', () {
    testWidgets('posts request the next page when scrolled to the end',
        (tester) async {
      final repository = _PagedSearchRepository();
      await _openSearchTab(tester, repository, '帖子');
      expect(repository.contentStarts, [0]);
      await tester.drag(find.byType(ListView).last, const Offset(0, -5000));
      await tester.pumpAndSettle();
      expect(repository.contentStarts, [0, 20]);
      await tester.drag(find.byType(ListView).last, const Offset(0, -500));
      await tester.pumpAndSettle();
      expect(find.text('帖子分页20'), findsOneWidget);
    });

    testWidgets('groups and topics share the search endpoint paging cursor',
        (tester) async {
      final repository = _PagedSearchRepository();
      await _openSearchTab(tester, repository, '小组');
      expect(repository.groupStarts, [0]);
      await tester.drag(find.byType(ListView).last, const Offset(0, -8000));
      await tester.pumpAndSettle();
      expect(repository.groupStarts, [0, 20]);
      await tester.drag(find.byType(ListView).last, const Offset(0, -800));
      await tester.pumpAndSettle();
      expect(find.text('分页话题20'), findsOneWidget);
    });

    testWidgets('users request the next page when scrolled to the end',
        (tester) async {
      final repository = _PagedSearchRepository();
      await _openSearchTab(tester, repository, '用户');
      expect(repository.userStarts, [0]);
      await tester.drag(find.byType(ListView).last, const Offset(0, -5000));
      await tester.pumpAndSettle();
      expect(repository.userStarts, [0, 20]);
      await tester.drag(find.byType(ListView).last, const Offset(0, -500));
      await tester.pumpAndSettle();
      expect(find.text('分页用户20'), findsOneWidget);
    });
  });

  group('search result navigation', () {
    testWidgets('only typed results with IDs open supported destinations',
        (tester) async {
      await _openSearchTab(tester, _NavigationRepository(), '帖子');
      await tester.tap(find.text('类型缺失的帖子'));
      await tester.pumpAndSettle();
      expect(find.byType(TopicDetailPage), findsNothing);
      final typedTile = find.ancestor(
        of: find.text('明确话题'),
        matching: find.byType(ListTile),
      );
      final onTap = tester.widget<ListTile>(typedTile).onTap;
      expect(onTap, isNotNull);
      onTap!();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(TopicDetailPage), findsOneWidget);
    });

    testWidgets('group-tab group, topic, and user rows open existing pages',
        (tester) async {
      final repository = _NavigationRepository();
      await _openSearchTab(tester, repository, '小组');
      await tester.tap(find.text('明确小组'));
      await tester.pumpAndSettle();
      expect(find.byType(GroupDetailPage), findsOneWidget);
      Navigator.of(tester.element(find.byType(GroupDetailPage))).pop();
      await tester.pumpAndSettle();
      final topicTile = find.ancestor(
        of: find.text('小组话题'),
        matching: find.byType(ListTile),
      );
      final onTap = tester.widget<ListTile>(topicTile).onTap;
      expect(onTap, isNotNull);
      onTap!();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(TopicDetailPage), findsOneWidget);
      Navigator.of(tester.element(find.byType(TopicDetailPage))).pop();
      await tester.pumpAndSettle();
      await tester.tap(find.text('用户'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('明确用户'));
      await tester.pumpAndSettle();
      expect(find.byType(UserPage), findsOneWidget);
    });
  });
}
