import 'package:douya/auth/douban_account_controller.dart';
import 'package:douya/auth/douban_auth_client.dart';
import 'package:douya/auth/douban_login_flow.dart';
import 'package:douya/auth/douban_session.dart';
import 'package:douya/data/fake_repository.dart';
import 'package:douya/models/models.dart';
import 'package:douya/ui/adaptive_scaffold.dart';
import 'package:douya/ui/settings_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('guest account opens the in-app password form and keeps H5 fallback',
      (tester) async {
    final storage = _MemorySessionStorage();
    var launchCalls = 0;
    Uri? launchedUri;
    final account = DoubanAccountController(
      loginFlow: DoubanLoginFlow(
        storage: storage,
        launch: (uri, {required mode}) async {
          launchCalls++;
          launchedUri = uri;
          return true;
        },
      ),
    );
    await account.load();
    await _pumpSettings(tester, account);

    expect(find.text('未登录（访客模式）'), findsOneWidget);
    expect(find.text('账号密码登录'), findsOneWidget);
    await tester.tap(find.text('账号密码登录'));
    await tester.pumpAndSettle();

    expect(launchCalls, 0);
    expect(find.text('使用豆瓣账号密码登录'), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(2));
    expect(find.textContaining('DOUBAN_OAUTH_CLIENT_ID'), findsOneWidget);
    expect(find.text('改用豆瓣官方网页登录'), findsOneWidget);

    await tester.tap(find.text('改用豆瓣官方网页登录'));
    await tester.pumpAndSettle();
    expect(launchCalls, 1);
    expect(launchedUri, DoubanLoginFlow.h5LoginUri);
    expect(find.textContaining('已打开豆瓣官方网页登录页'), findsOneWidget);
    expect(storage.clearCalls, 0);
  });

  testWidgets('code-9000 challenge moves to SMS form and verifies the saved session',
      (tester) async {
    final storage = _MemorySessionStorage();
    final auth = _ChallengeAuthClient(storage);
    final account = DoubanAccountController(
      loginFlow: DoubanLoginFlow(storage: storage),
      authClient: auth,
      loadCurrentUser: (accessToken) async => {
        'id': accessToken == 'verified-access' ? 'verified-123' : 'wrong',
        'name': '豆瓣测试用户',
      },
    );
    await account.load();
    await _pumpSettings(tester, account);

    await tester.tap(find.text('账号密码登录'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), 'account@example.test');
    await tester.enterText(find.byType(TextField).at(1), 'test-password');
    await tester.tap(find.text('登录'));
    await tester.pumpAndSettle();

    expect(find.text('完成短信验证'), findsOneWidget);
    expect(find.text('验证码已发送至豆瓣账号绑定的手机号。'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '123456');
    await tester.tap(find.text('验证并登录'));
    await tester.pumpAndSettle();

    expect(account.session?.accessToken, 'verified-access');
    expect((await storage.read())?.accessToken, 'verified-access');
    expect(account.isSessionVerified, isTrue);
    expect(account.verifiedUserId, 'verified-123');
    expect(find.text('豆瓣登录已验证'), findsOneWidget);
  });

  test('automatically refreshes a near-expiry verified session before API use',
      () async {
    final storage = _MemorySessionStorage();
    final auth = _RefreshAuthClient(storage);
    final verifiedTokens = <String>[];
    final account = DoubanAccountController(
      loginFlow: DoubanLoginFlow(storage: storage),
      authClient: auth,
      loadCurrentUser: (accessToken) async {
        verifiedTokens.add(accessToken);
        return {'id': 'user-1', 'name': '豆瓣用户'};
      },
    );

    expect(
      await account.loginWithPassword(username: 'account', password: 'password'),
      isTrue,
    );
    expect(account.isSessionVerified, isTrue);
    expect(verifiedTokens, ['near-expiry-access']);

    final tokens = await Future.wait([
      account.getAccessTokenForApi(),
      account.getAccessTokenForApi(),
    ]);

    expect(auth.refreshCalls, 1);
    expect(tokens, ['rotated-access', 'rotated-access']);
    expect(verifiedTokens, ['near-expiry-access', 'rotated-access']);
    expect(account.session?.accessToken, 'rotated-access');
    expect((await storage.read())?.refreshToken, 'rotated-refresh');
    expect(account.isSessionVerified, isTrue);
  });

  test('password login is blocked when the session cannot be server-verified',
      () async {
    final storage = _MemorySessionStorage();
    final account = DoubanAccountController(
      loginFlow: DoubanLoginFlow(storage: storage),
      authClient: _ChallengeAuthClient(storage),
    );

    expect(account.hasOAuthCredentials, isTrue);
    expect(account.canLoginWithPassword, isFalse);
    expect(
      await account.loginWithPassword(username: 'account', password: 'password'),
      isFalse,
    );
    expect(account.loginErrorMessage, contains('DOUBAN_API_KEY'));
    expect(account.isWaitingForPhoneCode, isFalse);
    expect(account.session, isNull);
    expect(await storage.read(), isNull);
  });

  testWidgets('saved local session is shown and logout clears only local state',
      (tester) async {
    final session = DoubanSession.fromPayload(
      {
        'access_token': 'test-access-token',
        'refresh_token': 'test-refresh-token',
        'expires_in': 3600,
        'douban_user_id': 'user-123',
      },
      now: DateTime.now().toUtc(),
    );
    final storage = _MemorySessionStorage(session);
    var launchCalls = 0;
    final account = DoubanAccountController(
      loginFlow: DoubanLoginFlow(
        storage: storage,
        launch: (uri, {required mode}) async {
          launchCalls++;
          return true;
        },
      ),
    );
    await account.load();
    await _pumpSettings(tester, account);

    expect(find.text('本地会话待验证'), findsOneWidget);
    expect(find.textContaining('豆瓣用户 ID：user-123'), findsOneWidget);
    expect(find.textContaining('豆瓣服务器状态尚未核验'), findsOneWidget);

    await tester.tap(find.text('退出登录'));
    await tester.pumpAndSettle();
    expect(find.text('退出登录？'), findsOneWidget);
    expect(find.textContaining('不会调用豆瓣退出接口'), findsOneWidget);
    await tester.tap(find.text('退出登录').last);
    await tester.pumpAndSettle();

    expect(storage.clearCalls, 1);
    expect(storage.value, isNull);
    expect(account.session, isNull);
    expect(find.text('未登录（访客模式）'), findsOneWidget);
    expect(find.text('账号密码登录'), findsOneWidget);
    expect(launchCalls, 0);
  });

  test('callback session is securely stored and verified via the current-user loader',
      () async {
    final storage = _MemorySessionStorage();
    final account = DoubanAccountController(
      loginFlow: DoubanLoginFlow(storage: storage),
      loadCurrentUser: (accessToken) async => {
        'id': accessToken == 'access' ? 'verified-42' : 'wrong-token',
        'name': '豆瓣用户',
      },
    );
    final uri = Uri(
      scheme: 'douban',
      host: 'douban.com',
      path: '/account/register/success',
      queryParameters: {
        'oauth': '{"access_token":"access","refresh_token":"refresh","expires_in":3600}',
      },
    );

    final callback = await account.acceptLoginCallback(uri);

    expect(callback, isNotNull);
    expect((await storage.read())?.accessToken, 'access');
    expect(account.isSessionVerified, isTrue);
    expect(account.verifiedUserId, 'verified-42');
    expect(account.verifiedUserName, '豆瓣用户');
    expect(account.verificationMessage, '豆瓣已确认当前登录会话。');
  });

  testWidgets('verified login switches to home timeline and logout restores guest feed',
      (tester) async {
    final account = DoubanAccountController(
      loginFlow: DoubanLoginFlow(storage: _MemorySessionStorage()),
      loadCurrentUser: (accessToken) async => {
        'id': 'verified-user',
        'name': '豆瓣用户',
      },
    );
    await account.acceptLoginCallback(
      Uri(
        scheme: 'douban',
        host: 'douban.com',
        path: '/account/register/success',
        queryParameters: {
          'oauth':
              '{"access_token":"verified-access","refresh_token":"verified-refresh","expires_in":3600}',
        },
      ),
    );
    final repository = _TimelineTrackingRepo();
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: AdaptiveScaffold(
          repository: repository,
          accountController: account,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(repository.timelineCalls, 1);
    expect(repository.guestCalls, 0);
    expect(find.text('暂无首页动态'), findsOneWidget);

    await account.logout();
    await tester.pumpAndSettle();

    expect(repository.guestCalls, 1);
    expect(find.text('暂无推荐动态'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('desktop shell reflects the locally stored session state',
      (tester) async {
    final storage = _MemorySessionStorage(
      DoubanSession.fromPayload(
        {
          'access_token': 'test-access-token',
          'refresh_token': 'test-refresh-token',
          'expires_in': 3600,
          'douban_user_id': 'user-123',
        },
        now: DateTime.now().toUtc(),
      ),
    );
    final account = DoubanAccountController(
      loginFlow: DoubanLoginFlow(storage: storage),
    );
    await account.load();
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: AdaptiveScaffold(
          repository: const FakeDoubanRepository(),
          accountController: account,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('本地会话待验证'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

Future<void> _pumpSettings(
  WidgetTester tester,
  DoubanAccountController account,
) async {
  tester.view.physicalSize = const Size(390, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(home: SettingsPage(accountController: account)),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('账号'));
  await tester.pumpAndSettle();
}

class _MemorySessionStorage implements DoubanSessionStorage {
  _MemorySessionStorage([this.value]);

  DoubanSession? value;
  int clearCalls = 0;

  @override
  Future<DoubanSession?> read() async => value;

  @override
  Future<void> write(DoubanSession session) async => value = session;

  @override
  Future<void> clear() async {
    clearCalls++;
    value = null;
  }
}

class _TimelineTrackingRepo extends FakeDoubanRepository {
  int guestCalls = 0;
  int timelineCalls = 0;

  @override
  Future<FeedResult> fetchRecommendFeed({int start = 0, int count = 20}) async {
    guestCalls++;
    return const FeedResult();
  }

  @override
  Future<FeedResult> fetchHomeTimeline({int start = 0, int count = 5}) async {
    timelineCalls++;
    return const FeedResult();
  }
}

class _ChallengeAuthClient extends DoubanAuthClient {
  _ChallengeAuthClient(this.storage)
      : super(
          storage: storage,
          credentials: const DoubanOAuthCredentials(
            clientId: 'test-client',
            clientSecret: 'test-secret',
          ),
          apiKey: 'test-api-key',
        );

  final _MemorySessionStorage storage;

  @override
  Future<DoubanSession> loginWithPassword({
    required String username,
    required String password,
  }) async {
    throw const DoubanPhoneVerificationRequired(
      DoubanPhoneVerificationChallenge(userId: '12345'),
    );
  }

  @override
  Future<DoubanPhoneVerificationChallenge> requestPhoneCode(
    DoubanPhoneVerificationChallenge challenge,
  ) async =>
      challenge;

  @override
  Future<DoubanSession> verifyPhoneCode({
    required DoubanPhoneVerificationChallenge challenge,
    required String phoneCode,
  }) async {
    if (phoneCode != '123456') throw StateError('Invalid verification code');
    final session = DoubanSession.fromPayload({
      'access_token': 'verified-access',
      'refresh_token': 'verified-refresh',
      'expires_in': 3600,
      'douban_user_id': challenge.userId,
    });
    await storage.write(session);
    return session;
  }
}

class _RefreshAuthClient extends DoubanAuthClient {
  _RefreshAuthClient(this.storage)
      : super(
          storage: storage,
          credentials: const DoubanOAuthCredentials(
            clientId: 'test-client',
            clientSecret: 'test-secret',
          ),
          apiKey: 'test-api-key',
        );

  final _MemorySessionStorage storage;
  int refreshCalls = 0;

  @override
  Future<DoubanSession> loginWithPassword({
    required String username,
    required String password,
  }) async {
    final session = DoubanSession(
      accessToken: 'near-expiry-access',
      refreshToken: 'near-expiry-refresh',
      expiresIn: 3600,
      createdAt: DateTime.now().toUtc().subtract(const Duration(seconds: 3590)),
      userId: 'user-1',
    );
    await storage.write(session);
    return session;
  }

  @override
  Future<DoubanSession> refreshSession([DoubanSession? session]) async {
    refreshCalls++;
    final rotated = DoubanSession(
      accessToken: 'rotated-access',
      refreshToken: 'rotated-refresh',
      expiresIn: 3600,
      createdAt: DateTime.now().toUtc(),
      userId: 'user-1',
    );
    await storage.write(rotated);
    return rotated;
  }
}
