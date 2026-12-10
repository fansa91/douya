import 'dart:io';
import 'dart:typed_data';

import 'package:douya/data/image_cache.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestPathProviderPlatform extends PathProviderPlatform {
  _TestPathProviderPlatform(this.temporaryPath, this.supportPath);

  final String temporaryPath;
  final String supportPath;

  @override
  Future<String?> getTemporaryPath() async => temporaryPath;

  @override
  Future<String?> getApplicationSupportPath() async => supportPath;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temporaryRoot;
  late Directory supportRoot;
  late PathProviderPlatform originalPathProvider;

  setUp(() async {
    originalPathProvider = PathProviderPlatform.instance;
    temporaryRoot = await Directory.systemTemp.createTemp('douya-cache-test-');
    supportRoot = await Directory.systemTemp.createTemp('douya-support-test-');
    PathProviderPlatform.instance = _TestPathProviderPlatform(
      temporaryRoot.path,
      supportRoot.path,
    );
    SharedPreferences.setMockInitialValues({
      'favorite_groups': '[{"id":"group-1","name":"本地收藏"}]',
      'favorite_topics': '[{"id":"topic-1","title":"收藏话题"}]',
      'search_history': ['豆瓣搜索'],
      'my_user_id': 'user-123',
    });
  });

  tearDown(() async {
    PathProviderPlatform.instance = originalPathProvider;
    await temporaryRoot.delete(recursive: true);
    await supportRoot.delete(recursive: true);
  });

  test(
      'clears only image cache and preserves user data and unrelated temp files',
      () async {
    final sharedImage = File('${temporaryRoot.path}/shared-image.jpg');
    await sharedImage.writeAsBytes([7, 8, 9]);

    final cachedImage = await DefaultCacheManager().putFile(
      'https://images.example.test/poster.jpg',
      Uint8List.fromList([1, 2, 3, 4, 5, 6]),
      fileExtension: 'jpg',
    );
    expect(await cachedImage.exists(), isTrue);
    expect(await ImageCacheService.sizeBytes(), 6);

    final prefs = await SharedPreferences.getInstance();
    final freed = await ImageCacheService.clear();

    expect(freed, 6);
    expect(await cachedImage.exists(), isFalse);
    expect(await sharedImage.exists(), isTrue);
    expect(await sharedImage.readAsBytes(), [7, 8, 9]);
    expect(
        prefs.getString('favorite_groups'), '[{"id":"group-1","name":"本地收藏"}]');
    expect(prefs.getString('favorite_topics'),
        '[{"id":"topic-1","title":"收藏话题"}]');
    expect(prefs.getStringList('search_history'), ['豆瓣搜索']);
    expect(prefs.getString('my_user_id'), 'user-123');
    expect(await ImageCacheService.sizeBytes(), 0);
  });
}
