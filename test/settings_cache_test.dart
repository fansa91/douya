import 'package:douya/ui/settings_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('storage settings clear temporary caches and show clear feedback',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    var clearedRepositoryCache = false;
    await tester.binding.setSurfaceSize(const Size(390, 800));

    await tester.pumpWidget(
      MaterialApp(
        home: SettingsPage(
          onClearTransientCache: () => clearedRepositoryCache = true,
          clearImageCache: () async => 0,
        ),
      ),
    );
    await tester.tap(find.text('存储'));
    await tester.pumpAndSettle();

    expect(find.text('应用临时缓存'), findsOneWidget);
    expect(find.text('清理临时缓存'), findsOneWidget);
    expect(find.textContaining('不会删除本地收藏、搜索历史、账号信息'), findsOneWidget);

    await tester.tap(find.text('清理临时缓存'));
    await tester.pumpAndSettle();

    expect(clearedRepositoryCache, isTrue);
    expect(find.textContaining('已清理临时缓存，释放'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.binding.setSurfaceSize(null);
  });
}
