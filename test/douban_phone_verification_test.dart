import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:douya/auth/douban_api_credentials.dart';
import 'package:douya/auth/douban_auth_client.dart';
import 'package:douya/auth/douban_session.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Douban phone verification', () {
    test(
        'parses code 9000, initializes account protection, sends SMS, and saves token',
        () async {
      final frodo = _SequenceAdapter([
        const _Reply(
          400,
          {
            'code': 9000,
            'extra': {
              'solution_uri':
                  'douban://douban.com/account/login_verify_phone?user_id=12345',
            },
          },
          headers: {
            'set-cookie': [
              'login_session=from-grant; Domain=.douban.com; Path=/'
            ],
          },
        ),
      ]);
      final accounts = _SequenceAdapter([
        const _Reply(
          302,
          {},
          headers: {
            'location': [
              'https://accounts.douban.com/passport/verify_phone?user_id=12345&dark_mode=0',
            ],
            'set-cookie': [
              'protect_session=from-redirect; Domain=.douban.com; Path=/'
            ],
          },
        ),
        const _Reply(
          200,
          {'status': 'ready'},
          headers: {
            'set-cookie': ['verify_session=ready; Domain=.douban.com; Path=/'],
          },
        ),
        const _Reply(200, {'status': 'success'}),
        const _Reply(200, {
          'access_token': 'issued-access',
          'refresh_token': 'issued-refresh',
          'expires_in': 3600,
          'douban_user_id': '12345',
        }),
      ]);
      final storage = _MemorySessionStorage();
      final client = _client(frodo, accounts, storage, apiKey: null);

      late DoubanPhoneVerificationChallenge challenge;
      try {
        await client.loginWithPassword(
          username: 'account@example.test',
          password: 'not-a-real-password',
        );
        fail('password grant should return a phone verification challenge');
      } on DoubanPhoneVerificationRequired catch (required) {
        challenge = required.challenge;
      }

      expect(challenge.userId, '12345');
      expect(challenge.cookies,
          contains('login_session=from-grant; Domain=.douban.com; Path=/'));
      expect(await storage.read(), isNull);
      expect(frodo.requests.single.uri.path, DoubanAuthClient.tokenEndpoint);
      expect(frodo.forms.single['grant_type'], 'password');
      expect(frodo.forms.single['password'], 'not-a-real-password');

      final sentChallenge = await client.requestPhoneCode(challenge);
      expect(accounts.requests[0].uri.host, 'www.douban.com');
      expect(accounts.requests[0].uri.path, '/accounts/auth2_redir');
      expect(_header(accounts.requests[0], 'Cookie'),
          contains('login_session=from-grant'));
      expect(accounts.requests[1].uri.host, 'accounts.douban.com');
      expect(accounts.requests[2].uri.path,
          '/j/app/verify_phone/request_phone_code');
      expect(accounts.forms[2], {
        'user_id': '12345',
        'apikey': doubanApiKey,
      });
      expect(_header(accounts.requests[2], 'Cookie'),
          contains('verify_session=ready'));

      final session = await client.verifyPhoneCode(
        challenge: sentChallenge,
        phoneCode: '482913',
      );

      expect(accounts.requests.last.uri.path,
          '/j/app/verify_phone/verify_phone_code');
      expect(accounts.forms.last, {
        'user_id': '12345',
        'client_id': 'test-oauth-client',
        'phone_code': '482913',
      });
      expect(session.accessToken, 'issued-access');
      expect((await storage.read())?.refreshToken, 'issued-refresh');
      expect(jsonEncode(session.toJson()), isNot(contains('482913')));
      expect(
          jsonEncode(session.toJson()), isNot(contains('not-a-real-password')));
    });

    test('does not store a session when SMS code is rejected', () async {
      final frodo = _SequenceAdapter([
        _challengeReply(),
      ]);
      final accounts = _SequenceAdapter([
        const _Reply(200, {'status': 'ready'}),
        const _Reply(200, {'status': 'success'}),
        const _Reply(200, {'error': 'invalid_phone_code'}),
      ]);
      final storage = _MemorySessionStorage();
      final client = _client(frodo, accounts, storage);
      final challenge = await _getChallenge(client);
      final sent = await client.requestPhoneCode(challenge);

      await expectLater(
        client.verifyPhoneCode(challenge: sent, phoneCode: '000000'),
        throwsStateError,
      );
      expect(await storage.read(), isNull);
    });

    test('surfaces SMS send failure without storing a session', () async {
      final frodo = _SequenceAdapter([_challengeReply()]);
      final accounts = _SequenceAdapter([
        const _Reply(200, {'status': 'ready'}),
        const _Reply(400, {'error': 'failed_detect_apikey'}),
      ]);
      final storage = _MemorySessionStorage();
      final client = _client(frodo, accounts, storage);
      final challenge = await _getChallenge(client);

      await expectLater(
          client.requestPhoneCode(challenge), throwsA(isA<DioException>()));
      expect(await storage.read(), isNull);
    });

    test('requires the distinct OAuth client and API key configuration',
        () async {
      final frodo = _SequenceAdapter([]);
      final accounts = _SequenceAdapter([]);
      final client = DoubanAuthClient(
        storage: _MemorySessionStorage(),
        credentials:
            const DoubanOAuthCredentials(clientId: '', clientSecret: ''),
        dio: _dio(frodo, 'https://frodo.douban.com'),
        accountsDio: _dio(accounts, 'https://accounts.douban.com'),
        apiKey: '',
      );

      await expectLater(
        client.loginWithPassword(username: 'user', password: 'password'),
        throwsStateError,
      );
      await expectLater(
        client.requestPhoneCode(
          const DoubanPhoneVerificationChallenge(userId: '123'),
        ),
        throwsStateError,
      );
      expect(frodo.requests, isEmpty);
      expect(accounts.requests, isEmpty);
    });

    test(
        'rejects an untrusted challenge URI instead of exposing the SMS endpoints',
        () async {
      final frodo = _SequenceAdapter([
        const _Reply(400, {
          'code': 9000,
          'extra': {
            'solution_uri':
                'https://attacker.example/account/login_verify_phone?user_id=123',
          },
        }),
      ]);
      final accounts = _SequenceAdapter([]);
      final client = _client(frodo, accounts, _MemorySessionStorage());

      await expectLater(
        client.loginWithPassword(username: 'user', password: 'password'),
        throwsA(isA<DioException>()),
      );
      expect(accounts.requests, isEmpty);
    });
  });
}

Future<DoubanPhoneVerificationChallenge> _getChallenge(
  DoubanAuthClient client,
) async {
  try {
    await client.loginWithPassword(
        username: 'account', password: 'test-password');
  } on DoubanPhoneVerificationRequired catch (required) {
    return required.challenge;
  }
  throw StateError('Expected the phone verification challenge.');
}

_Reply _challengeReply() => const _Reply(
      400,
      {
        'code': 9000,
        'extra': {
          'solution_uri':
              'douban://douban.com/account/login_verify_phone?user_id=12345',
        },
      },
    );

DoubanAuthClient _client(
  _SequenceAdapter frodo,
  _SequenceAdapter accounts,
  DoubanSessionStorage storage, {
  String? apiKey = 'unit-api-key',
}) =>
    DoubanAuthClient(
      storage: storage,
      credentials: const DoubanOAuthCredentials(
        clientId: 'test-oauth-client',
        clientSecret: 'test-oauth-secret',
      ),
      apiKey: apiKey,
      dio: _dio(frodo, 'https://frodo.douban.com'),
      accountsDio: _dio(accounts, 'https://accounts.douban.com'),
      clock: () => DateTime.utc(2026, 12, 10),
    );

Dio _dio(_SequenceAdapter adapter, String baseUrl) => Dio(
      BaseOptions(baseUrl: baseUrl),
    )..httpClientAdapter = adapter;

String _header(RequestOptions options, String name) {
  final value = options.headers[name] ?? options.headers[name.toLowerCase()];
  return value?.toString() ?? '';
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

class _Reply {
  const _Reply(this.status, this.data, {this.headers = const {}});

  final int status;
  final dynamic data;
  final Map<String, List<String>> headers;
}

class _SequenceAdapter implements HttpClientAdapter {
  _SequenceAdapter(this.replies);

  final List<_Reply> replies;
  final List<RequestOptions> requests = [];
  final List<Map<String, String>> forms = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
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

    if (replies.isEmpty) throw StateError('No fake HTTP reply was configured.');
    final reply = replies.removeAt(0);
    final responseHeaders = <String, List<String>>{
      Headers.contentTypeHeader: [Headers.jsonContentType],
      ...reply.headers,
    };
    final body =
        reply.data is String ? reply.data as String : jsonEncode(reply.data);
    return ResponseBody.fromString(
      body,
      reply.status,
      headers: responseHeaders,
    );
  }

  @override
  void close({bool force = false}) {}
}
