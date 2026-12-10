import 'dart:async';

import 'package:flutter/foundation.dart';

import 'douban_auth_client.dart';
import 'douban_login_callback.dart';
import 'douban_login_flow.dart';
import 'douban_session.dart';

typedef DoubanCurrentUserLoader = Future<Map<String, dynamic>> Function(
    String accessToken);

/// UI-facing state for the locally stored Douban session and login flow.
/// Passwords and phone codes are passed straight through a method call and
/// are never retained in this controller.
class DoubanAccountController extends ChangeNotifier {
  DoubanAccountController({
    required DoubanLoginFlow loginFlow,
    DoubanAuthClient? authClient,
    DoubanCurrentUserLoader? loadCurrentUser,
  })  : _loginFlow = loginFlow,
        _authClient = authClient,
        _loadCurrentUser = loadCurrentUser;

  final DoubanLoginFlow _loginFlow;
  final DoubanAuthClient? _authClient;
  final DoubanCurrentUserLoader? _loadCurrentUser;

  DoubanSession? _session;
  DoubanPhoneVerificationChallenge? _phoneChallenge;
  bool _isLoading = false;
  bool _isLoggingIn = false;
  bool _isVerifyingSession = false;
  bool _isRequestingPhoneCode = false;
  bool _isVerifyingPhoneCode = false;
  bool _isRefreshingSession = false;
  bool _isLoggingOut = false;
  bool _isSessionVerified = false;
  bool _phoneCodeSent = false;
  String? _errorMessage;
  String? _loginErrorMessage;
  String? _phoneVerificationMessage;
  String? _verificationMessage;
  String? _verifiedUserId;
  String? _verifiedUserName;
  Future<String?>? _tokenRefreshInFlight;

  DoubanSession? get session => _session;
  bool get isLoading => _isLoading;
  bool get isLoggingIn => _isLoggingIn;
  bool get isVerifyingSession => _isVerifyingSession;
  bool get isRequestingPhoneCode => _isRequestingPhoneCode;
  bool get isVerifyingPhoneCode => _isVerifyingPhoneCode;
  bool get isRefreshingSession => _isRefreshingSession;
  bool get isLoggingOut => _isLoggingOut;
  bool get isSessionVerified => _isSessionVerified;
  bool get isWaitingForPhoneCode => _phoneChallenge != null;
  bool get phoneCodeSent => _phoneCodeSent;
  bool get hasOAuthCredentials => _authClient?.hasOAuthCredentials ?? false;
  bool get canLoginWithPassword => hasOAuthCredentials && canVerifySession;
  bool get canRequestPhoneCode => _authClient?.canRequestPhoneCode ?? false;
  bool get canVerifySession => _loadCurrentUser != null;
  String? get errorMessage => _errorMessage;
  String? get loginErrorMessage => _loginErrorMessage;
  String? get phoneVerificationMessage => _phoneVerificationMessage;
  String? get verificationMessage => _verificationMessage;
  String? get verifiedUserId => _verifiedUserId;
  String? get verifiedUserName => _verifiedUserName;

  /// Reads only the encrypted local session; it makes no network request.
  Future<void> load() async {
    if (_isLoading) return;
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();
    try {
      var stored = await _loginFlow.readStoredSession();
      final auth = _authClient;
      if (stored != null &&
          auth != null &&
          auth.hasOAuthCredentials &&
          stored.isExpiringWithin(
            DateTime.now().toUtc(),
            auth.refreshWindow,
          )) {
        try {
          stored = await auth.refreshSession(stored);
        } catch (_) {
          // Keep the session for display; expired tokens remain unverified.
        }
      }
      _session = stored;
      _isSessionVerified = false;
      _verificationMessage =
          _session == null ? null : '仅确认设备中保存了会话；豆瓣服务器状态尚未核验。';
      _verifiedUserId = null;
      _verifiedUserName = null;
    } catch (_) {
      _session = null;
      _errorMessage = '读取本地登录状态失败';
    } finally {
      _isLoading = false;
      notifyListeners();
    }
    if (_session != null && canVerifySession) unawaited(verifySession());
  }

  /// Sends credentials directly to the HTTPS OAuth password grant. On code
  /// 9000, the client validates the fixed `solution_uri`, prepares the
  /// account-protection session, and requests the SMS code before returning.
  Future<bool> loginWithPassword({
    required String username,
    required String password,
  }) async {
    if (_isLoggingIn) return false;
    final auth = _authClient;
    if (auth == null) {
      _loginErrorMessage = '当前构建未连接账号密码登录服务。';
      notifyListeners();
      return false;
    }
    if (!auth.hasOAuthCredentials) {
      _loginErrorMessage =
          '当前构建未配置 DOUBAN_OAUTH_CLIENT_ID 和 DOUBAN_OAUTH_CLIENT_SECRET。';
      notifyListeners();
      return false;
    }
    if (_loadCurrentUser == null) {
      _loginErrorMessage =
          '当前构建未启用 Frodo API 凭据，无法核验登录会话；如使用空的 DOUBAN_API_KEY 或 DOUBAN_API_SECRET 覆盖，请移除后重新构建。';
      notifyListeners();
      return false;
    }
    if (username.trim().isEmpty || password.isEmpty) {
      _loginErrorMessage = '请输入豆瓣账号和密码。';
      notifyListeners();
      return false;
    }

    _isLoggingIn = true;
    _loginErrorMessage = null;
    _phoneVerificationMessage = null;
    _phoneChallenge = null;
    _phoneCodeSent = false;
    notifyListeners();
    try {
      final session = await auth.loginWithPassword(
        username: username,
        password: password,
      );
      await _activateSession(session);
      return true;
    } on DoubanPhoneVerificationRequired catch (required) {
      _phoneChallenge = required.challenge;
      _phoneVerificationMessage = '检测到豆瓣账号保护，正在请求短信验证码…';
      notifyListeners();
      await requestPhoneCode();
      return false;
    } on StateError catch (error) {
      _loginErrorMessage = _loginConfigurationMessage(error.message.toString());
      return false;
    } catch (_) {
      _loginErrorMessage = '账号或密码登录失败，请检查账号信息后重试。';
      return false;
    } finally {
      _isLoggingIn = false;
      notifyListeners();
    }
  }

  /// Requests or resends the code for the in-memory account-protection
  /// challenge. Cookies remain in memory and are discarded on cancel/logout.
  Future<bool> requestPhoneCode() async {
    final challenge = _phoneChallenge;
    final auth = _authClient;
    if (challenge == null || auth == null || _isRequestingPhoneCode) {
      return false;
    }
    if (!auth.canRequestPhoneCode) {
      _phoneVerificationMessage =
          '当前构建的 Frodo API key 为空，无法请求短信验证码；如使用空的 DOUBAN_API_KEY 覆盖，请移除后重新构建。';
      notifyListeners();
      return false;
    }
    _isRequestingPhoneCode = true;
    _phoneVerificationMessage = '正在向豆瓣账号绑定的手机号请求验证码…';
    notifyListeners();
    try {
      _phoneChallenge = await auth.requestPhoneCode(challenge);
      _phoneCodeSent = true;
      _phoneVerificationMessage = '验证码已发送至豆瓣账号绑定的手机号。';
      return true;
    } on StateError catch (error) {
      final detail = error.message.toString();
      _phoneVerificationMessage =
          detail.contains('图形验证码') ? detail : '发送短信验证码失败；请稍后重试或改用豆瓣官方网页登录。';
      return false;
    } catch (_) {
      _phoneVerificationMessage = '发送短信验证码失败；请稍后重试或改用豆瓣官方网页登录。';
      return false;
    } finally {
      _isRequestingPhoneCode = false;
      notifyListeners();
    }
  }

  /// Verifies a one-time SMS code. The code is not kept after this call.
  Future<bool> verifyPhoneCode(String phoneCode) async {
    final challenge = _phoneChallenge;
    final auth = _authClient;
    if (challenge == null || auth == null || _isVerifyingPhoneCode) {
      return false;
    }
    if (phoneCode.trim().isEmpty) {
      _phoneVerificationMessage = '请输入短信验证码。';
      notifyListeners();
      return false;
    }
    _isVerifyingPhoneCode = true;
    _phoneVerificationMessage = '正在验证短信验证码…';
    notifyListeners();
    try {
      final session = await auth.verifyPhoneCode(
        challenge: challenge,
        phoneCode: phoneCode,
      );
      _phoneChallenge = null;
      _phoneCodeSent = false;
      _phoneVerificationMessage = null;
      await _activateSession(session);
      return true;
    } on StateError catch (error) {
      final detail = error.message.toString();
      _phoneVerificationMessage =
          detail.contains('图形验证码') ? detail : '验证码无效、已过期或豆瓣暂时未能验证，请检查后重试。';
      return false;
    } catch (_) {
      _phoneVerificationMessage = '验证码无效、已过期或豆瓣暂时未能验证，请检查后重试。';
      return false;
    } finally {
      _isVerifyingPhoneCode = false;
      notifyListeners();
    }
  }

  void cancelPhoneVerification() {
    _phoneChallenge = null;
    _phoneCodeSent = false;
    _phoneVerificationMessage = null;
    notifyListeners();
  }

  /// Opens the official Douban H5 page as an optional fallback. Credentials
  /// are entered on Douban, not in douya.
  Future<bool> beginLogin() async {
    if (_isLoggingIn) return false;
    _isLoggingIn = true;
    _loginErrorMessage = null;
    notifyListeners();
    try {
      await _loginFlow.openH5Login();
      return true;
    } catch (_) {
      _loginErrorMessage = '无法打开豆瓣登录页，请检查网络或浏览器设置';
      return false;
    } finally {
      _isLoggingIn = false;
      notifyListeners();
    }
  }

  Future<void> _activateSession(DoubanSession session) async {
    _session = session;
    _isSessionVerified = false;
    _verifiedUserId = null;
    _verifiedUserName = null;
    _verificationMessage = canVerifySession
        ? '登录凭据已安全保存，正在向豆瓣验证会话…'
        : '登录凭据已安全保存；当前构建未配置 Frodo API 凭据，无法核验服务端登录态。';
    _errorMessage = null;
    notifyListeners();
    if (canVerifySession) await verifySession();
  }

  /// Stores a recognized callback in OS-backed secure storage, then validates
  /// the new token when this build supports `/api/v2/~me`.
  Future<DoubanLoginCallback?> acceptLoginCallback(Uri uri) async {
    final callback = await _loginFlow.acceptCallback(uri);
    if (callback == null) return null;
    await _activateSession(callback.session);
    return callback;
  }

  /// Makes an explicit `/api/v2/~me` request. A failure does not erase the
  /// saved session; the UI continues to label it unverified.
  Future<bool> verifySession() async {
    final loader = _loadCurrentUser;
    final activeToken = _session?.accessToken;
    if (loader == null || activeToken == null || activeToken.isEmpty) {
      _verificationMessage =
          loader == null ? '当前构建未配置 API 凭据，无法核验服务端登录态。' : '当前没有可验证的本地登录会话。';
      _isSessionVerified = false;
      notifyListeners();
      return false;
    }
    if (_isVerifyingSession) return false;

    _isVerifyingSession = true;
    _verificationMessage = '正在向豆瓣验证登录会话…';
    notifyListeners();
    try {
      final profile = await loader(activeToken);
      if (_session?.accessToken != activeToken) return false;
      _isSessionVerified = true;
      _verifiedUserId =
          _readProfileField(profile, const ['id', 'user_id', 'uid']);
      _verifiedUserName =
          _readProfileField(profile, const ['name', 'display_name']);
      _verificationMessage = '豆瓣已确认当前登录会话。';
      return true;
    } catch (_) {
      if (_session?.accessToken != activeToken) return false;
      _isSessionVerified = false;
      _verificationMessage = '会话已安全保存，但暂时无法向豆瓣确认有效性。';
      return false;
    } finally {
      _isVerifyingSession = false;
      notifyListeners();
    }
  }

  static String _loginConfigurationMessage(String detail) {
    if (detail.contains('DOUBAN_OAUTH_CLIENT_ID')) {
      return '当前构建未配置 DOUBAN_OAUTH_CLIENT_ID 和 DOUBAN_OAUTH_CLIENT_SECRET。';
    }
    return '账号或密码登录失败，请检查账号信息后重试。';
  }

  /// Used by the API client just before an authenticated request. Near expiry,
  /// the refreshed session is persisted by [DoubanAuthClient], and its new
  /// access token is returned only after `/~me` confirms that it is valid.
  Future<String?> getAccessTokenForApi() async {
    final active = _session;
    if (!_isSessionVerified || active == null) return null;
    final now = DateTime.now().toUtc();
    final auth = _authClient;
    if (auth == null || !auth.hasOAuthCredentials) {
      return active.isExpiredAt(now) ? null : active.accessToken;
    }
    if (!active.isExpiringWithin(now, auth.refreshWindow)) {
      return active.accessToken;
    }

    final inFlight = _tokenRefreshInFlight;
    if (inFlight != null) return inFlight;
    final refresh = _refreshAndVerify(active, auth);
    _tokenRefreshInFlight = refresh;
    try {
      return await refresh;
    } finally {
      if (identical(_tokenRefreshInFlight, refresh)) {
        _tokenRefreshInFlight = null;
      }
    }
  }

  Future<String?> _refreshAndVerify(
    DoubanSession previous,
    DoubanAuthClient auth,
  ) async {
    _isRefreshingSession = true;
    _verificationMessage = '会话即将到期，正在自动刷新凭证…';
    notifyListeners();
    try {
      final refreshed = await auth.refreshSession(previous);
      if (_session?.accessToken != previous.accessToken) return null;
      _session = refreshed;
      _isSessionVerified = false;
      _verifiedUserId = null;
      _verifiedUserName = null;
      _verificationMessage = '凭证已刷新，正在向豆瓣核验新会话…';
      notifyListeners();
      if (!await verifySession()) return null;
      return _session?.accessToken;
    } catch (_) {
      if (_session?.accessToken == previous.accessToken &&
          !previous.isExpiredAt(DateTime.now().toUtc())) {
        _isSessionVerified = true;
        _verificationMessage = '自动刷新暂时失败，继续使用尚未过期的已核验会话。';
        return previous.accessToken;
      }
      _isSessionVerified = false;
      _verificationMessage = '自动刷新失败；会话尚未确认有效，请稍后重试。';
      return null;
    } finally {
      _isRefreshingSession = false;
      notifyListeners();
    }
  }

  static String? _readProfileField(
    Map<String, dynamic> profile,
    List<String> keys,
  ) {
    for (final key in keys) {
      final value = profile[key];
      if (value != null && '$value'.trim().isNotEmpty) return '$value';
    }
    return null;
  }

  /// Clears only the locally stored encrypted session. No server logout call.
  Future<void> logout() async {
    if (_isLoggingOut) return;
    _isLoggingOut = true;
    _errorMessage = null;
    notifyListeners();
    try {
      final refresh = _tokenRefreshInFlight;
      if (refresh != null) await refresh;
      await _loginFlow.logout();
      _session = null;
      _phoneChallenge = null;
      _phoneCodeSent = false;
      _phoneVerificationMessage = null;
      _loginErrorMessage = null;
      _isSessionVerified = false;
      _verificationMessage = null;
      _verifiedUserId = null;
      _verifiedUserName = null;
    } catch (_) {
      _errorMessage = '清除本地登录状态失败';
    } finally {
      _isLoggingOut = false;
      notifyListeners();
    }
  }
}
