import 'package:url_launcher/url_launcher.dart';

import 'douban_login_callback.dart';
import 'douban_session.dart';

/// H5 entry point and callback-to-secure-session handoff.
///
/// The login page URL and the registration callback are present in the static
/// APK notes. Flutter now opens the H5 page and exposes [acceptCallback]; the
/// deep-link route is registered by the app, but browser dispatch and callback
/// delivery have not yet been verified in a douya device build.
class DoubanLoginFlow {
  DoubanLoginFlow({
    required DoubanSessionStorage storage,
    Future<bool> Function(Uri, {required LaunchMode mode})? launch,
    DateTime Function()? clock,
  })  : _storage = storage,
        _launch = launch ?? launchUrl,
        _clock = clock ?? DateTime.now;

  static final Uri h5LoginUri = Uri.parse('https://accounts.douban.com/app/login');

  final DoubanSessionStorage _storage;
  final Future<bool> Function(Uri, {required LaunchMode mode}) _launch;
  final DateTime Function() _clock;

  /// Opens the documented H5 page in an in-app browser. The URL is confirmed
  /// by static analysis; this launch mode has not been tested against Douban's
  /// live H5 flow in the douya app.
  Future<void> openH5Login() async {
    final launched = await _launch(h5LoginUri, mode: LaunchMode.inAppBrowserView);
    if (!launched) throw StateError('Could not open the Douban login page.');
  }

  /// Call from the app's deep-link handler. Returns null for unrelated or
  /// malformed links. A recognized callback is parsed and stored securely;
  /// callers can inspect [DoubanLoginCallback.evidence] before presenting it
  /// as a completed login.
  Future<DoubanLoginCallback?> acceptCallback(Uri uri) async {
    final callback = DoubanLoginCallback.tryParse(uri, now: _clock().toUtc());
    if (callback == null) return null;
    await _storage.write(callback.session);
    return callback;
  }

  /// Local-only logout. No unverified server-side logout call is made.
  Future<void> logout() => _storage.clear();

  /// Read the locally stored session without triggering an unverified network
  /// request. Use [DoubanAuthClient.restoreSession] when token refresh is wanted.
  Future<DoubanSession?> readStoredSession() => _storage.read();
}
