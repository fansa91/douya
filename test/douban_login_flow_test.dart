import 'dart:convert';

import 'package:douya/auth/douban_login_callback.dart';
import 'package:douya/auth/douban_login_flow.dart';
import 'package:douya/auth/douban_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:url_launcher/url_launcher.dart';

void main() {
  final now = DateTime.utc(2026, 12, 10, 8);
  final payload = <String, dynamic>{
    'access_token': 'access-test',
    'refresh_token': 'refresh-test',
    'expires_in': 3600,
    'douban_user_id': 'user-123',
  };

  group('DoubanSession', () {
    test('parses the documented OAuth JSON field names', () {
      final session = DoubanSession.fromPayload(payload, now: now);

      expect(session.accessToken, 'access-test');
      expect(session.refreshToken, 'refresh-test');
      expect(session.expiresIn, 3600);
      expect(session.userId, 'user-123');
      expect(session.expiresAt, now.add(const Duration(hours: 1)));
    });

    test('accepts string expires_in and app-style token field names', () {
      final session = DoubanSession.fromPayload({
        'accessToken': 'a',
        'refreshToken': 'r',
        'expiresIn': '90',
        'user_id': 42,
      }, now: now);

      expect(session.expiresIn, 90);
      expect(session.userId, '42');
    });

    test('secure-storage serialization round-trips token and expiry metadata', () {
      final original = DoubanSession.fromPayload(payload, now: now);
      final restored = DoubanSession.fromStoredJson(jsonEncode(original.toJson()));

      expect(restored.accessToken, original.accessToken);
      expect(restored.refreshToken, original.refreshToken);
      expect(restored.userId, original.userId);
      expect(restored.createdAt, original.createdAt);
      expect(original.toJson().containsKey('password'), isFalse);
    });

    test('rejects incomplete token payloads', () {
      expect(
        () => DoubanSession.fromPayload({'access_token': 'a'}, now: now),
        throwsFormatException,
      );
      expect(
        () => DoubanSession.fromPayload({
          'access_token': 'a',
          'refresh_token': 'r',
          'expires_in': 0,
        }, now: now),
        throwsFormatException,
      );
    });
  });

  group('DoubanLoginCallback', () {
    Uri callbackUri(String path) => Uri(
          scheme: 'douban',
          host: 'douban.com',
          path: path,
          queryParameters: {'oauth': jsonEncode(payload)},
        );

    test('marks registration success as the callback with a confirmed handler', () {
      final callback = DoubanLoginCallback.tryParse(
        callbackUri('/account/register/success'),
        now: now,
      );

      expect(callback, isNotNull);
      expect(callback!.session.accessToken, 'access-test');
      expect(callback.evidence, DoubanLoginCallbackEvidence.registrationHandlerConfirmed);
    });

    test('marks login success as a recognized pattern whose handler is unverified', () {
      final callback = DoubanLoginCallback.tryParse(
        callbackUri('/account/login/success'),
        now: now,
      );

      expect(callback, isNotNull);
      expect(callback!.evidence, DoubanLoginCallbackEvidence.loginHandlerPatternOnly);
    });

    test('rejects unrelated scheme, host, path, and malformed oauth JSON', () {
      expect(DoubanLoginCallback.tryParse(Uri.parse('https://douban.com/account/register/success')), isNull);
      expect(DoubanLoginCallback.tryParse(Uri.parse('douban://other.test/account/register/success?oauth={}')), isNull);
      expect(DoubanLoginCallback.tryParse(Uri.parse('douban://douban.com/account/logout?oauth={}')), isNull);
      expect(
        DoubanLoginCallback.tryParse(
          Uri.parse('douban://douban.com/account/register/success?oauth=%7Bbad'),
        ),
        isNull,
      );
    });

    test('normalizes Flutter path routes back to the documented callback URI', () {
      final routeName = Uri(
        path: '/account/register/success',
        queryParameters: {'oauth': jsonEncode(payload)},
      ).toString();

      final callbackUri = DoubanLoginCallback.uriFromFlutterRoute(routeName);

      expect(callbackUri?.scheme, 'douban');
      expect(callbackUri?.host, 'douban.com');
      expect(
        DoubanLoginCallback.tryParse(callbackUri!)?.session.accessToken,
        'access-test',
      );
      expect(
        DoubanLoginCallback.uriFromFlutterRoute(
          '/account/register/success?oauth=%7B%22access_token%22%3A%22x%22%7D',
        ),
        isNotNull,
      );
      expect(
        DoubanLoginCallback.uriFromFlutterRoute(
          'https://example.com/account/register/success?oauth={}',
        ),
        isNull,
      );
    });
  });

  test('login flow opens the documented H5 URL and securely stores a valid callback', () async {
    final storage = _MemorySessionStorage();
    Uri? openedUri;
    LaunchMode? openedMode;
    final flow = DoubanLoginFlow(
      storage: storage,
      clock: () => now,
      launch: (uri, {required mode}) async {
        openedUri = uri;
        openedMode = mode;
        return true;
      },
    );

    await flow.openH5Login();
    expect(openedUri, DoubanLoginFlow.h5LoginUri);
    expect(openedUri.toString(), 'https://accounts.douban.com/app/login');
    expect(openedMode, LaunchMode.inAppBrowserView);

    final callback = await flow.acceptCallback(
      Uri(
        scheme: 'douban',
        host: 'douban.com',
        path: '/account/register/success',
        queryParameters: {'oauth': jsonEncode(payload)},
      ),
    );
    expect(callback?.evidence, DoubanLoginCallbackEvidence.registrationHandlerConfirmed);
    expect((await flow.readStoredSession())?.accessToken, 'access-test');

    await flow.logout();
    expect(await flow.readStoredSession(), isNull);
  });
}

class _MemorySessionStorage implements DoubanSessionStorage {
  DoubanSession? value;

  @override
  Future<DoubanSession?> read() async => value;

  @override
  Future<void> write(DoubanSession session) async => value = session;

  @override
  Future<void> clear() async => value = null;
}
