import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:douya/api/douban_client.dart';
import 'package:douya/auth/douban_api_credentials.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('logged-in Frodo request uses Bearer and a token-bound signature',
      () async {
    final adapter = _ReplyAdapter();
    final client = DoubanClient(
      dio: _dio(adapter),
      apiKey: 'test-api-key',
      apiSecret: 'test-api-secret',
      accessTokenProvider: () => 'test-access-token',
    );

    final profile = await client.fetchCurrentUser();
    final request = adapter.request!;
    final query = request.queryParameters;
    final timestamp = '${query['_ts']}';
    final raw =
        'GET&${Uri.encodeComponent('/api/v2/~me')}&test-access-token&$timestamp';
    final expectedSignature = base64Encode(
      Hmac(sha1, utf8.encode('test-api-secret'))
          .convert(utf8.encode(raw))
          .bytes,
    );

    expect(profile['id'], 'user-42');
    expect(request.headers['Authorization'], 'Bearer test-access-token');
    expect(query['_sig'], expectedSignature);
    expect(query['apiKey'], 'test-api-key');
    expect(query.containsKey('access_token'), isFalse);
    expect(query.containsKey('token'), isFalse);
  });

  test('awaits an asynchronous verified-token provider', () async {
    final adapter = _ReplyAdapter();
    final client = DoubanClient(
      dio: _dio(adapter),
      apiKey: 'test-api-key',
      apiSecret: 'test-api-secret',
      accessTokenProvider: () async => 'refreshed-and-verified-token',
    );

    await client.fetchCurrentUser();

    expect(adapter.request?.headers['Authorization'],
        'Bearer refreshed-and-verified-token');
  });

  test('guest Frodo request keeps the existing no-token signature format',
      () async {
    final adapter = _ReplyAdapter();
    final client = DoubanClient(
      dio: _dio(adapter),
      apiKey: 'test-api-key',
      apiSecret: 'test-api-secret',
    );

    await client.fetchCurrentUser();
    final request = adapter.request!;
    final query = request.queryParameters;
    final timestamp = '${query['_ts']}';
    final raw = 'GET&${Uri.encodeComponent('/api/v2/~me')}&$timestamp';
    final expectedSignature = base64Encode(
      Hmac(sha1, utf8.encode('test-api-secret'))
          .convert(utf8.encode(raw))
          .bytes,
    );

    expect(request.headers.containsKey('Authorization'), isFalse);
    expect(query['_sig'], expectedSignature);
  });

  test('default Frodo app credentials are sent and used for HMAC signing',
      () async {
    final adapter = _ReplyAdapter();
    final client = DoubanClient(dio: _dio(adapter));

    await client.fetchCurrentUser();

    final request = adapter.request!;
    final query = request.queryParameters;
    final timestamp = '${query['_ts']}';
    final raw = 'GET&${Uri.encodeComponent('/api/v2/~me')}&$timestamp';
    final expectedSignature = base64Encode(
      Hmac(sha1, utf8.encode(doubanApiSecret)).convert(utf8.encode(raw)).bytes,
    );

    expect(publicDoubanApiKey, '0dad551ec0f84ed02907ff5c42e8ec70');
    expect(publicDoubanApiSecret, 'bf7dddc7c9cfe6f7');
    expect(query['apiKey'], doubanApiKey);
    expect(query['_sig'], expectedSignature);
  });

  test('dart-define values override the public Frodo app defaults', () {
    const hasApiKeyOverride = bool.hasEnvironment('DOUBAN_API_KEY');
    const hasApiSecretOverride = bool.hasEnvironment('DOUBAN_API_SECRET');
    const apiKeyOverride = String.fromEnvironment('DOUBAN_API_KEY');
    const apiSecretOverride = String.fromEnvironment('DOUBAN_API_SECRET');

    expect(
        doubanApiKey, hasApiKeyOverride ? apiKeyOverride : publicDoubanApiKey);
    expect(doubanApiSecret,
        hasApiSecretOverride ? apiSecretOverride : publicDoubanApiSecret);
  });

  test(
      'home timeline requires a verified token and does not infer paging from count',
      () async {
    final items = List.generate(
      24,
      (index) => {
        'id': 'timeline-$index',
        'type': 'topic',
        'content': {
          'title': '动态 $index',
          'abstract': '只读动态内容',
          'author': {'name': '豆瓣用户'},
        },
      },
    );
    final adapter = _ReplyAdapter(
      body: jsonEncode({'items': items}),
    );
    final repository = RealDoubanRepository(
      DoubanClient(
        dio: _dio(adapter),
        apiKey: 'test-api-key',
        apiSecret: 'test-api-secret',
        accessTokenProvider: () => 'verified-access-token',
      ),
    );

    final result = await repository.fetchHomeTimeline();

    expect(adapter.request?.uri.path, '/api/v2/elendil/home_timeline');
    expect(adapter.request?.queryParameters['for_mobile'], 1);
    expect(adapter.request?.queryParameters['count'], 5);
    expect(adapter.request?.queryParameters.containsKey('start'), isFalse);
    expect(adapter.request?.headers['Authorization'],
        'Bearer verified-access-token');
    expect(result.items, hasLength(24));
    expect(result.items.first.title, '动态 0');
    expect(result.hasMore, isFalse);
  });

  test('home timeline uses only explicit paging metadata and adds start later',
      () async {
    final item = {
      'id': 'timeline-0',
      'type': 'topic',
      'content': {'title': '动态'},
    };
    final totalAdapter = _ReplyAdapter(
      body: jsonEncode({
        'items': [item],
        'total': 2
      }),
    );
    final totalRepository = RealDoubanRepository(
      DoubanClient(
        dio: _dio(totalAdapter),
        apiKey: 'test-api-key',
        apiSecret: 'test-api-secret',
        accessTokenProvider: () => 'verified-access-token',
      ),
    );

    final page = await totalRepository.fetchHomeTimeline();

    expect(page.hasMore, isTrue);
    expect(totalAdapter.request?.queryParameters.containsKey('start'), isFalse);

    final nextAdapter = _ReplyAdapter(
      body: jsonEncode({'items': [], 'has_more': false, 'total': 100}),
    );
    final nextRepository = RealDoubanRepository(
      DoubanClient(
        dio: _dio(nextAdapter),
        apiKey: 'test-api-key',
        apiSecret: 'test-api-secret',
        accessTokenProvider: () => 'verified-access-token',
      ),
    );

    final nextPage = await nextRepository.fetchHomeTimeline(start: 1);

    expect(nextAdapter.request?.queryParameters['start'], 1);
    expect(nextPage.hasMore, isFalse);
  });

  test('home timeline never silently falls back to a guest request', () async {
    final adapter = _ReplyAdapter();
    final repository = RealDoubanRepository(
      DoubanClient(
        dio: _dio(adapter),
        apiKey: 'test-api-key',
        apiSecret: 'test-api-secret',
        accessTokenProvider: () => null,
      ),
    );

    await expectLater(repository.fetchHomeTimeline(), throwsStateError);
    expect(adapter.request, isNull);
  });
}

Dio _dio(_ReplyAdapter adapter) => Dio(
      BaseOptions(baseUrl: 'https://frodo.douban.com'),
    )..httpClientAdapter = adapter;

class _ReplyAdapter implements HttpClientAdapter {
  _ReplyAdapter({this.body = '{"id":"user-42","name":"Test User"}'});

  final String body;
  RequestOptions? request;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    request = options;
    return ResponseBody.fromString(
      body,
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType]
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
