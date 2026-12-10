import 'dart:convert';

import 'douban_session.dart';

/// Evidence level for the callback dispatch itself, not for whether the
/// returned session is accepted by a live server.
enum DoubanLoginCallbackEvidence {
  /// Static APK analysis found the callback handler calling loginFromSession.
  registrationHandlerConfirmed,

  /// The APK contains this URI pattern, but the handler was not found.
  loginHandlerPatternOnly,
}

class DoubanLoginCallback {
  const DoubanLoginCallback({required this.session, required this.evidence});

  final DoubanSession session;
  final DoubanLoginCallbackEvidence evidence;

  /// Parses the account callback formats listed in the supplied notes.
  /// Registration success is the only one whose dispatch into the account
  /// manager was confirmed. Login success is recognized as a URI pattern only.
  ///
  /// Flutter's built-in deep-link router may deliver only the URI path and
  /// query (for example `/account/register/success?oauth=...`), so the route
  /// helper also accepts that form and restores the documented scheme/host.
  static Uri? uriFromFlutterRoute(String? routeName) {
    if (routeName == null || routeName.isEmpty) return null;
    final parsed = Uri.tryParse(routeName);
    if (parsed == null) return null;
    if (parsed.hasScheme &&
        (parsed.scheme != 'douban' || parsed.host != 'douban.com')) {
      return null;
    }
    if (!parsed.hasScheme && parsed.hasAuthority) return null;

    final normalized = parsed.hasScheme
        ? parsed
        : Uri(
            scheme: 'douban',
            host: 'douban.com',
            path: parsed.path,
            queryParameters: parsed.queryParameters,
          );
    if (_evidenceFor(normalized) == null) return null;
    return normalized;
  }

  static DoubanLoginCallback? tryParse(Uri uri, {DateTime? now}) {
    if (uri.scheme != 'douban' || uri.host != 'douban.com') return null;
    final evidence = _evidenceFor(uri);
    if (evidence == null) return null;

    final rawOAuth = uri.queryParameters['oauth'];
    if (rawOAuth == null || rawOAuth.isEmpty) return null;
    try {
      final decoded = jsonDecode(rawOAuth);
      if (decoded is! Map) return null;
      return DoubanLoginCallback(
        session: DoubanSession.fromPayload(
          decoded.cast<String, dynamic>(),
          now: now,
        ),
        evidence: evidence,
      );
    } on FormatException {
      return null;
    }
  }

  static DoubanLoginCallbackEvidence? _evidenceFor(Uri uri) =>
      switch (uri.pathSegments.join('/')) {
        'account/register/success' =>
          DoubanLoginCallbackEvidence.registrationHandlerConfirmed,
        'account/login/success' =>
          DoubanLoginCallbackEvidence.loginHandlerPatternOnly,
        _ => null,
      };
}
