import 'dart:convert';

import 'package:dio/dio.dart';

import 'douban_api_credentials.dart';
import 'douban_session.dart';

/// OAuth defaults reuse the public Frodo app credentials. Each can be
/// overridden independently with a compile-time define; mobile values are
/// extractable and must not be treated as confidential secrets.
class DoubanOAuthCredentials {
  const DoubanOAuthCredentials({
    required this.clientId,
    required this.clientSecret,
  });

  const DoubanOAuthCredentials.fromEnvironment()
      : clientId = const String.fromEnvironment(
          'DOUBAN_OAUTH_CLIENT_ID',
          defaultValue: doubanApiKey,
        ),
        clientSecret = const String.fromEnvironment(
          'DOUBAN_OAUTH_CLIENT_SECRET',
          defaultValue: doubanApiSecret,
        );

  final String clientId;
  final String clientSecret;

  bool get isConfigured =>
      clientId.trim().isNotEmpty && clientSecret.trim().isNotEmpty;
}

/// In-memory state only. Cookies from the password-grant response and the
/// account-protection page are never written to disk or ordinary preferences.
class DoubanPhoneVerificationChallenge {
  const DoubanPhoneVerificationChallenge({
    required this.userId,
    this.cookies = const [],
  });

  final String userId;
  final List<String> cookies;

  DoubanPhoneVerificationChallenge withCookies(List<String> value) =>
      DoubanPhoneVerificationChallenge(userId: userId, cookies: value);
}

class DoubanPhoneVerificationRequired implements Exception {
  const DoubanPhoneVerificationRequired(this.challenge);

  final DoubanPhoneVerificationChallenge challenge;

  @override
  String toString() => 'Douban requires phone verification for this login.';
}

/// Password/token exchange and the externally tested phone-code challenge.
/// This client is UI-wired by the app but has not yet been exercised by douya
/// against a live account. The report in API notes §18 is from an external
/// script, not this application.
class DoubanAuthClient {
  DoubanAuthClient({
    required DoubanSessionStorage storage,
    required DoubanOAuthCredentials credentials,
    Dio? dio,
    Dio? accountsDio,
    DateTime Function()? clock,
    Map<String, String> deviceParameters = const {},
    String? apiKey,
    this.refreshWindow = const Duration(seconds: 60),
  })  : _storage = storage,
        _credentials = credentials,
        _dio = dio ??
            Dio(
              BaseOptions(
                baseUrl: 'https://frodo.douban.com',
                connectTimeout: const Duration(seconds: 15),
                receiveTimeout: const Duration(seconds: 15),
              ),
            ),
        _accountsDio = accountsDio ??
            Dio(
              BaseOptions(
                baseUrl: 'https://accounts.douban.com',
                connectTimeout: const Duration(seconds: 15),
                receiveTimeout: const Duration(seconds: 15),
              ),
            ),
        _clock = clock ?? DateTime.now,
        _deviceParameters = Map.unmodifiable(deviceParameters),
        _apiKey = apiKey ?? doubanApiKey;

  /// APK analysis confirms the URL; the external report exercised POST with
  /// password and refresh-token grants. douya has not run this client live.
  static const tokenEndpoint = '/service/auth2/token';
  static const _redirectUri = 'frodo://app/oauth/callback/';
  static const _passwordGrant = 'password';
  static const _refreshGrant = 'refresh_token';
  static const _requestPhoneCodePath = '/j/app/verify_phone/request_phone_code';
  static const _verifyPhoneCodePath = '/j/app/verify_phone/verify_phone_code';
  static const _verificationUserAgent =
      'api-client/1 com.douban.frodo/7.0.0(1) Android/34 product/generic vendor/Google model/sdk_gphone64_arm64 rom/android network/wifi platform/mobile nd/1';
  static const _trustedVerificationHosts = {
    'www.douban.com',
    'accounts.douban.com',
  };

  final DoubanSessionStorage _storage;
  final DoubanOAuthCredentials _credentials;
  final Dio _dio;
  final Dio _accountsDio;
  final DateTime Function() _clock;
  final Map<String, String> _deviceParameters;
  final String _apiKey;
  final Duration refreshWindow;
  Future<DoubanSession>? _refreshInFlight;

  bool get hasOAuthCredentials => _credentials.isConfigured;
  bool get canRequestPhoneCode => _apiKey.trim().isNotEmpty;

  /// Sends the password only to the documented HTTPS token endpoint. It is
  /// never written to session storage, preferences, or controller state.
  /// A code-9000 response becomes a typed in-memory challenge for the UI.
  Future<DoubanSession> loginWithPassword({
    required String username,
    required String password,
  }) async {
    _requireCredentials();
    if (username.trim().isEmpty || password.isEmpty) {
      throw ArgumentError('Username and password must not be empty.');
    }

    final payload = <String, dynamic>{
      'client_id': _credentials.clientId,
      'client_secret': _credentials.clientSecret,
      'grant_type': _passwordGrant,
      'username': username.trim(),
      'password': password,
      'redirect_uri': _redirectUri,
      'disable_account_create': 'false',
      ..._deviceParameters,
    };
    try {
      return await _requestToken(payload);
    } on DioException catch (error) {
      final challenge = _phoneChallengeFrom(error);
      if (challenge != null) {
        throw DoubanPhoneVerificationRequired(challenge);
      }
      rethrow;
    }
  }

  /// Initializes the official account-protection page, follows at most five
  /// HTTPS redirects within Douban's two expected hosts, then requests SMS.
  /// Request fields/path are from the externally tested API notes §18.
  Future<DoubanPhoneVerificationChallenge> requestPhoneCode(
    DoubanPhoneVerificationChallenge challenge,
  ) async {
    _requireApiKey();
    final cookies = await _initializePhoneVerification(challenge);
    final response = await _accountsDio.post<dynamic>(
      '$_verifyHost$_requestPhoneCodePath',
      data: {'user_id': challenge.userId, 'apikey': _apiKey},
      options: Options(
        contentType: Headers.formUrlEncodedContentType,
        responseType: ResponseType.json,
        headers: _verificationHeaders(cookies),
      ),
    );
    _throwIfVerificationApiError(response.data);
    return challenge.withCookies(
      _mergeCookies(cookies, response.headers['set-cookie'] ?? const []),
    );
  }

  /// Exchanges the user's one-time phone code for a session. The code remains
  /// only in this HTTPS request and is never persisted by the app.
  Future<DoubanSession> verifyPhoneCode({
    required DoubanPhoneVerificationChallenge challenge,
    required String phoneCode,
  }) async {
    _requireCredentials();
    if (phoneCode.trim().isEmpty) {
      throw ArgumentError('Phone verification code must not be empty.');
    }
    final response = await _accountsDio.post<dynamic>(
      '$_verifyHost$_verifyPhoneCodePath',
      data: {
        'user_id': challenge.userId,
        'client_id': _credentials.clientId,
        'phone_code': phoneCode.trim(),
      },
      options: Options(
        contentType: Headers.formUrlEncodedContentType,
        responseType: ResponseType.json,
        headers: _verificationHeaders(challenge.cookies),
      ),
    );
    _throwIfVerificationApiError(response.data);
    return _parseAndStoreSession(response.data);
  }

  static const _verifyHost = 'https://accounts.douban.com';

  Future<List<String>> _initializePhoneVerification(
    DoubanPhoneVerificationChallenge challenge,
  ) async {
    final returnPath =
        'passport/verify_phone?user_id=${challenge.userId}&dark_mode=0';
    var current = Uri.https(
      'www.douban.com',
      '/accounts/auth2_redir',
      {'url': returnPath},
    );
    var cookies = List<String>.from(challenge.cookies);

    for (var redirects = 0; redirects <= 5; redirects++) {
      final response = await _accountsDio.getUri<dynamic>(
        current,
        options: Options(
          followRedirects: false,
          validateStatus: (status) =>
              status != null && status >= 200 && status < 400,
          responseType: ResponseType.json,
          headers: _verificationHeaders(cookies),
        ),
      );
      cookies =
          _mergeCookies(cookies, response.headers['set-cookie'] ?? const []);
      final status = response.statusCode ?? 0;
      if (status >= 200 && status < 300) return cookies;
      if (status < 300 || redirects == 5) {
        throw StateError('豆瓣账号保护页面跳转失败');
      }

      final location = response.headers.value('location');
      if (location == null || location.isEmpty) {
        throw StateError('豆瓣账号保护页面缺少跳转地址');
      }
      final next = current.resolve(location);
      if (next.scheme != 'https' ||
          !_trustedVerificationHosts.contains(next.host)) {
        throw StateError('豆瓣账号保护页跳转到不受信任的地址，已停止登录');
      }
      current = next;
    }
    throw StateError('豆瓣账号保护页面跳转次数过多');
  }

  Map<String, String> _verificationHeaders(List<String> cookies) => {
        'User-Agent': _verificationUserAgent,
        'X-Requested-With': 'com.douban.frodo',
        if (cookies.isNotEmpty) 'Cookie': _cookieHeader(cookies),
      };

  static String _cookieHeader(List<String> cookies) {
    final values = <String, String>{};
    for (final raw in cookies) {
      final first = raw.split(';').first.trim();
      final separator = first.indexOf('=');
      if (separator <= 0) continue;
      values[first.substring(0, separator).trim()] =
          first.substring(separator + 1).trim();
    }
    return values.entries
        .map((entry) => '${entry.key}=${entry.value}')
        .join('; ');
  }

  static List<String> _mergeCookies(
    List<String> existing,
    List<String> setCookieHeaders,
  ) {
    final values = <String, String>{};
    for (final raw in [...existing, ...setCookieHeaders]) {
      final first = raw.split(';').first.trim();
      final separator = first.indexOf('=');
      if (separator <= 0) continue;
      values[first.substring(0, separator).trim()] =
          first.substring(separator + 1).trim();
    }
    return values.entries
        .map((entry) => '${entry.key}=${entry.value}')
        .toList();
  }

  static DoubanPhoneVerificationChallenge? _phoneChallengeFrom(
    DioException error,
  ) {
    final response = error.response;
    if (response == null) return null;
    final payload = _asJsonMap(response.data);
    if (payload == null || _findErrorCode(payload) != '9000') return null;
    final extra = payload['extra'];
    final rawSolution = extra is Map ? extra['solution_uri'] : null;
    if (rawSolution == null) return null;
    final solution = Uri.tryParse('$rawSolution');
    if (solution == null ||
        solution.scheme != 'douban' ||
        solution.host != 'douban.com' ||
        solution.path != '/account/login_verify_phone') {
      return null;
    }
    final userId = solution.queryParameters['user_id'] ?? '';
    if (!RegExp(r'^\d+$').hasMatch(userId)) return null;
    return DoubanPhoneVerificationChallenge(
      userId: userId,
      cookies: List.unmodifiable(response.headers['set-cookie'] ?? const []),
    );
  }

  static String? _findErrorCode(Map<String, dynamic> value) {
    for (final key in const ['code', 'error_code', 'errcode']) {
      final code = value[key];
      if (code != null && '$code'.trim().isNotEmpty) return '$code'.trim();
    }
    for (final key in const ['data', 'error', 'extra']) {
      final nested = value[key];
      if (nested is Map) {
        final found = _findErrorCode(nested.cast<String, dynamic>());
        if (found != null) return found;
      }
    }
    return null;
  }

  static Map<String, dynamic>? _asJsonMap(dynamic value) {
    if (value is Map) return value.cast<String, dynamic>();
    if (value is String) {
      try {
        final decoded = jsonDecode(value);
        if (decoded is Map) return decoded.cast<String, dynamic>();
      } on FormatException {
        return null;
      }
    }
    return null;
  }

  static void _throwIfVerificationApiError(dynamic responseData) {
    final data = _asJsonMap(responseData);
    if (data == null) return;
    final captcha = data['captcha_required'];
    if (captcha == true || '$captcha' == '1') {
      throw StateError('豆瓣要求图形验证码，请改用豆瓣官方登录页面完成验证');
    }
    final error = data['error'] ?? data['error_message'] ?? data['err_msg'];
    if (error != null && '$error'.trim().isNotEmpty && '$error' != '0') {
      throw StateError('豆瓣短信验证接口返回错误');
    }
  }

  Future<DoubanSession> refreshSession([DoubanSession? session]) async {
    final active = session ?? await _storage.read();
    if (active == null || active.refreshToken.isEmpty) {
      throw StateError('No refresh token is available.');
    }
    final current = _refreshInFlight;
    if (current != null) return current;

    final future = _refreshOnce(active);
    _refreshInFlight = future;
    try {
      return await future;
    } finally {
      if (identical(_refreshInFlight, future)) _refreshInFlight = null;
    }
  }

  /// Restores the secure session and refreshes it before it is near expiry.
  /// The UI does not yet invoke this method automatically.
  Future<DoubanSession?> restoreSession() async {
    final session = await _storage.read();
    if (session == null) return null;
    if (!session.isExpiringWithin(_clock().toUtc(), refreshWindow)) {
      return session;
    }
    if (session.refreshToken.isEmpty) {
      await _storage.clear();
      return null;
    }
    return refreshSession(session);
  }

  /// Local-only logout; no unconfirmed server-side logout call is made.
  Future<void> logout() => _storage.clear();

  Future<DoubanSession> _refreshOnce(DoubanSession session) async {
    _requireCredentials();
    final payload = <String, dynamic>{
      'client_id': _credentials.clientId,
      'client_secret': _credentials.clientSecret,
      'grant_type': _refreshGrant,
      'refresh_token': session.refreshToken,
      'redirect_uri': _redirectUri,
      'disable_account_create': 'false',
      ..._deviceParameters,
    };
    return _requestToken(payload);
  }

  Future<DoubanSession> _requestToken(Map<String, dynamic> payload) async {
    final response = await _dio.post<dynamic>(
      tokenEndpoint,
      data: payload,
      options: Options(
        contentType: Headers.formUrlEncodedContentType,
        responseType: ResponseType.json,
      ),
    );
    return _parseAndStoreSession(response.data);
  }

  Future<DoubanSession> _parseAndStoreSession(dynamic responseData) async {
    final data = _asJsonMap(responseData);
    if (data == null) {
      throw const FormatException(
          'Douban token response is not a JSON object.');
    }
    final session = DoubanSession.fromPayload(data, now: _clock().toUtc());
    await _storage.write(session);
    return session;
  }

  void _requireCredentials() {
    if (!_credentials.isConfigured) {
      throw StateError(
        'DOUBAN_OAUTH_CLIENT_ID and DOUBAN_OAUTH_CLIENT_SECRET are not configured.',
      );
    }
  }

  void _requireApiKey() {
    if (_apiKey.trim().isEmpty) {
      throw StateError(
        'The Frodo API key is empty; remove an empty '
        '--dart-define=DOUBAN_API_KEY override or provide a non-empty override.',
      );
    }
  }
}
