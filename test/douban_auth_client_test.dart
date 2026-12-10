import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:douya/auth/douban_api_credentials.dart';
import 'package:douya/auth/douban_auth_client.dart';
import 'package:douya/auth/douban_session.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime.utc(2026, 12, 10, 8);

  test('OAuth defaults reuse Frodo credentials and explicit defines override',
      () {
    const credentials = DoubanOAuthCredentials.fromEnvironment();
    const hasClientIdOverride = bool.hasEnvironment('DOUBAN_OAUTH_CLIENT_ID');
    const hasClientSecretOverride =
        bool.hasEnvironment('DOUBAN_OAUTH_CLIENT_SECRET');
    const clientIdOverride = String.fromEnvironment('DOUBAN_OAUTH_CLIENT_ID');
    const clientSecretOverride =
        String.fromEnvironment('DOUBAN_OAUTH_CLIENT_SECRET');

    expect(
      credentials.clientId,
      hasClientIdOverride ? clientIdOverride : doubanApiKey,
    );
    expect(
      credentials.clientSecret,
      hasClientSecretOverride ? clientSecretOverride : doubanApiSecret,
    );
  });

  group('DoubanAuthClient', () {
    test(
        'password grant posts the explicitly unverified fields and stores only the session',
        () async {
      final adapter = _ReplyAdapter([
        {
          'access_token': 'access-issued',
          'refresh_token': 'refresh-issued',
          'expires_in': 3600,
          'douban_user_id': 'user-1',
        },
      ]);
      final storage = _MemorySessionStorage();
      final client = _client(adapter, storage, now: () => now);

      final session = await client.loginWithPassword(
        username: 'person@example.test',
        password: 'test-password-not-real',
      );

      expect(adapter.calls, 1);
      expect(adapter.requests.single.method, 'POST');
      expect(adapter.requests.single.path, DoubanAuthClient.tokenEndpoint);
      expect(adapter.forms.single['grant_type'], 'password');
      expect(adapter.forms.single['client_id'], 'test-client-id');
      expect(adapter.forms.single['client_secret'], 'test-client-secret');
      expect(adapter.forms.single['username'], 'person@example.test');
      expect(adapter.forms.single['password'], 'test-password-not-real');
      expect(
          adapter.forms.single['redirect_uri'], 'frodo://app/oauth/callback/');
      expect(adapter.forms.single['disable_account_create'], 'false');
      expect(adapter.forms.single['apikey'], 'test-api-key');
      expect(adapter.forms.single['os_rom'], 'android');
      final deviceId = adapter.forms.single['udid']!;
      expect(deviceId, matches(RegExp(r'^[0-9a-f]{40}$')));
      expect(adapter.forms.single['device_id'], deviceId);
      expect(
        adapter.forms.single['douban_udid'],
        sha1.convert(utf8.encode(deviceId)).toString(),
      );
      expect(
          adapter.forms.single['_ts'], '${now.millisecondsSinceEpoch ~/ 1000}');
      final signatureInput =
          'POST&${Uri.encodeComponent(DoubanAuthClient.tokenEndpoint)}&${now.millisecondsSinceEpoch ~/ 1000}';
      final expectedSignature = base64Encode(
        Hmac(sha1, utf8.encode('test-api-secret'))
            .convert(utf8.encode(signatureInput))
            .bytes,
      );
      expect(adapter.forms.single['_sig'], expectedSignature);
      expect(adapter.forms.single['client_id'], 'test-client-id');
      expect(adapter.forms.single['client_secret'], 'test-client-secret');
      expect(adapter.requests.single.headers['User-Agent'],
          'api-client/1 com.douban.frodo/7.136.0(100) Android/22');
      expect(
          adapter.requests.single.headers[Headers.contentTypeHeader].toString(),
          contains('application/x-www-form-urlencoded'));
      expect(session.accessToken, 'access-issued');
      expect((await storage.read())?.refreshToken, 'refresh-issued');
      expect(jsonEncode(session.toJson()),
          isNot(contains('test-password-not-real')));
    });

    test(
        'restore refreshes a session within the 60-second window and saves rotated tokens',
        () async {
      final adapter = _ReplyAdapter([
        {
          'access_token': 'rotated-access',
          'refresh_token': 'rotated-refresh',
          'expires_in': 3600,
          'user_id': 88,
        },
      ]);
      final storage = _MemorySessionStorage()
        ..value = DoubanSession(
          accessToken: 'old-access',
          refreshToken: 'old-refresh',
          expiresIn: 3600,
          createdAt: now.subtract(const Duration(seconds: 3540)),
          userId: '88',
        );
      final client = _client(adapter, storage, now: () => now);

      final restored = await client.restoreSession();

      expect(adapter.calls, 1);
      expect(adapter.forms.single['grant_type'], 'refresh_token');
      expect(adapter.forms.single['refresh_token'], 'old-refresh');
      expect(adapter.forms.single['apikey'], 'test-api-key');
      expect(adapter.forms.single['_sig'], isNotEmpty);
      expect(restored?.accessToken, 'rotated-access');
      expect((await storage.read())?.refreshToken, 'rotated-refresh');
      expect(restored?.userId, '88');
    });

    test('returns a fresh stored session without a request', () async {
      final storage = _MemorySessionStorage()
        ..value = DoubanSession(
          accessToken: 'current-access',
          refreshToken: 'current-refresh',
          expiresIn: 3600,
          createdAt: now,
        );
      final adapter = _ReplyAdapter([]);
      final client = _client(adapter, storage, now: () => now);

      expect((await client.restoreSession())?.accessToken, 'current-access');
      expect(adapter.calls, 0);
    });

    test('does not send a request when OAuth client values are not configured',
        () async {
      final adapter = _ReplyAdapter([]);
      final client = DoubanAuthClient(
        storage: _MemorySessionStorage(),
        credentials:
            const DoubanOAuthCredentials(clientId: '', clientSecret: ''),
        dio: _dio(adapter),
        clock: () => now,
      );

      await expectLater(
        client.loginWithPassword(username: 'user', password: 'password'),
        throwsStateError,
      );
      expect(adapter.calls, 0);
    });

    test('local logout clears storage without attempting a server request',
        () async {
      final adapter = _ReplyAdapter([]);
      final storage = _MemorySessionStorage()
        ..value = DoubanSession(
          accessToken: 'a',
          refreshToken: 'r',
          expiresIn: 60,
          createdAt: now,
        );
      final client = _client(adapter, storage, now: () => now);

      await client.logout();

      expect(await storage.read(), isNull);
      expect(adapter.calls, 0);
    });

    test('a malformed token reply does not replace an existing session',
        () async {
      final adapter = _ReplyAdapter([
        {'error': 'unverified server reply'},
      ]);
      final storage = _MemorySessionStorage()
        ..value = DoubanSession(
          accessToken: 'keep-access',
          refreshToken: 'keep-refresh',
          expiresIn: 3600,
          createdAt: now,
        );
      final client = _client(adapter, storage, now: () => now);

      await expectLater(
        client.loginWithPassword(username: 'user', password: 'pass'),
        throwsStateError,
      );
      expect((await storage.read())?.accessToken, 'keep-access');
    });
  });
}

DoubanAuthClient _client(
  _ReplyAdapter adapter,
  DoubanSessionStorage storage, {
  required DateTime Function() now,
}) =>
    DoubanAuthClient(
      storage: storage,
      credentials: const DoubanOAuthCredentials(
        clientId: 'test-client-id',
        clientSecret: 'test-client-secret',
      ),
      apiKey: 'test-api-key',
      apiSecret: 'test-api-secret',
      dio: _dio(adapter),
      clock: now,
    );

Dio _dio(_ReplyAdapter adapter) => Dio(
      BaseOptions(baseUrl: 'https://frodo.douban.com'),
    )..httpClientAdapter = adapter;

class _MemorySessionStorage implements DoubanSessionStorage {
  DoubanSession? value;

  @override
  Future<DoubanSession?> read() async => value;

  @override
  Future<void> write(DoubanSession session) async => value = session;

  @override
  Future<void> clear() async => value = null;
}

class _ReplyAdapter implements HttpClientAdapter {
  _ReplyAdapter(this.replies);

  final List<Map<String, dynamic>> replies;
  final List<RequestOptions> requests = [];
  final List<Map<String, String>> forms = [];
  int calls = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    calls++;
    requests.add(options);
    final bytes = await requestStream?.fold<List<int>>(
      <int>[],
      (all, chunk) => all..addAll(chunk),
    );
    final data = options.data;
    if (data is Map) {
      forms.add(data.map((key, value) => MapEntry('$key', '$value')));
    } else if (data is String && data.isNotEmpty) {
      forms.add(Uri.splitQueryString(data));
    } else if (bytes != null && bytes.isNotEmpty) {
      forms.add(Uri.splitQueryString(utf8.decode(bytes)));
    } else {
      forms.add(const {});
    }

    final reply = replies.isEmpty ? <String, dynamic>{} : replies.removeAt(0);
    return ResponseBody.fromString(
      jsonEncode(reply),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType]
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
