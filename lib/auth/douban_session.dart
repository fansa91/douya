import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// A Douban OAuth session. The snake_case token fields match the supplied API
/// notes and external real-account report; this model's parsing and secure
/// persistence have only been covered by local tests, not by a douya device run.
class DoubanSession {
  const DoubanSession({
    required this.accessToken,
    required this.refreshToken,
    required this.expiresIn,
    required this.createdAt,
    this.userId,
  });

  final String accessToken;
  final String refreshToken;
  final int expiresIn;
  final DateTime createdAt;
  final String? userId;

  DateTime get expiresAt => createdAt.add(Duration(seconds: expiresIn));

  bool isExpiredAt(DateTime now) => !expiresAt.isAfter(now);

  bool isExpiringWithin(DateTime now, Duration window) =>
      !expiresAt.isAfter(now.add(window));

  /// Parses an OAuth callback's `oauth` JSON or a token endpoint response.
  /// `expires_in` and user-id spellings are taken from the source notes, but
  /// the field types are not confirmed by the APK analysis.
  factory DoubanSession.fromPayload(
    Map<String, dynamic> payload, {
    DateTime? now,
  }) {
    final accessToken = _readString(payload, const ['access_token', 'accessToken']);
    final refreshToken = _readString(payload, const ['refresh_token', 'refreshToken']);
    final rawExpiresIn = _firstValue(payload, const ['expires_in', 'expiresIn']);
    final expiresIn = rawExpiresIn is int
        ? rawExpiresIn
        : int.tryParse('$rawExpiresIn');

    if (accessToken == null || accessToken.isEmpty) {
      throw const FormatException('OAuth session is missing access_token.');
    }
    if (refreshToken == null || refreshToken.isEmpty) {
      throw const FormatException('OAuth session is missing refresh_token.');
    }
    if (expiresIn == null || expiresIn <= 0) {
      throw const FormatException('OAuth session has an invalid expires_in.');
    }

    final rawUserId = _firstValue(payload, const ['douban_user_id', 'user_id', 'userId']);
    final userId = rawUserId == null || '$rawUserId'.isEmpty ? null : '$rawUserId';

    return DoubanSession(
      accessToken: accessToken,
      refreshToken: refreshToken,
      expiresIn: expiresIn,
      createdAt: (now ?? DateTime.now()).toUtc(),
      userId: userId,
    );
  }

  Map<String, dynamic> toJson() => {
        'access_token': accessToken,
        'refresh_token': refreshToken,
        'expires_in': expiresIn,
        'created_at_ms': createdAt.toUtc().millisecondsSinceEpoch,
        if (userId != null) 'douban_user_id': userId,
      };

  factory DoubanSession.fromStoredJson(String value) {
    final decoded = jsonDecode(value);
    if (decoded is! Map) {
      throw const FormatException('Stored Douban session is not a JSON object.');
    }
    final payload = decoded.cast<String, dynamic>();
    final rawCreatedAt = payload['created_at_ms'];
    final createdAtMs = rawCreatedAt is int ? rawCreatedAt : int.tryParse('$rawCreatedAt');
    if (createdAtMs == null) {
      throw const FormatException('Stored Douban session has no creation time.');
    }
    final session = DoubanSession.fromPayload(
      payload,
      now: DateTime.fromMillisecondsSinceEpoch(createdAtMs, isUtc: true),
    );
    return session;
  }

  static dynamic _firstValue(Map<String, dynamic> json, List<String> keys) {
    for (final key in keys) {
      if (json.containsKey(key) && json[key] != null) return json[key];
    }
    return null;
  }

  static String? _readString(Map<String, dynamic> json, List<String> keys) {
    final value = _firstValue(json, keys);
    return value == null ? null : '$value';
  }
}

/// Storage contract makes the auth flow testable without using a platform
/// plugin or touching the user's keychain/keystore during unit tests.
abstract interface class DoubanSessionStorage {
  Future<DoubanSession?> read();
  Future<void> write(DoubanSession session);
  Future<void> clear();
}

/// Native encrypted storage: Android values are encrypted with key material
/// protected by Android Keystore; iOS/macOS use Apple Keychain; Windows uses
/// its secure-storage backend. Application code never puts tokens in ordinary
/// Flutter SharedPreferences; the Android plugin's own backend may persist
/// ciphertext in its private platform store. Never copy tokens to settings or
/// ordinary preferences.
class FlutterSecureDoubanSessionStorage implements DoubanSessionStorage {
  FlutterSecureDoubanSessionStorage({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  static const storageKey = 'douya.auth.session.v1';
  final FlutterSecureStorage _storage;

  @override
  Future<DoubanSession?> read() async {
    final value = await _storage.read(key: storageKey);
    if (value == null || value.isEmpty) return null;
    return DoubanSession.fromStoredJson(value);
  }

  @override
  Future<void> write(DoubanSession session) =>
      _storage.write(key: storageKey, value: jsonEncode(session.toJson()));

  @override
  Future<void> clear() => _storage.delete(key: storageKey);
}
